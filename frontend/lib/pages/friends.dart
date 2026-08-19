import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/clipboard_content.dart';
import '../providers/auth_provider.dart';
import '../providers/clipboart_data.dart';
import '../providers/social_provider.dart';

class FriendsPage extends StatefulWidget {
  const FriendsPage({super.key});

  @override
  State<FriendsPage> createState() => _FriendsPageState();
}

class _FriendsPageState extends State<FriendsPage> {
  final _searchController = TextEditingController();
  bool _requestedInitialRefresh = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final authenticated = context.watch<AuthProvider>().authenticated;
    if (authenticated && !_requestedInitialRefresh) {
      _requestedInitialRefresh = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          context.read<SocialProvider>().refresh();
        }
      });
    }
    if (!authenticated) {
      _requestedInitialRefresh = false;
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final social = context.watch<SocialProvider>();
    final cloud = context.watch<ClipboardTextProvider>().cloude;

    if (!auth.authenticated) {
      return const Center(child: Text('请先在 User 页面登录后使用好友与分享功能'));
    }

    return RefreshIndicator(
      onRefresh: () => context.read<SocialProvider>().refresh(),
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _StatusCard(message: social.message, busy: social.busy),
          const SizedBox(height: 12),
          _SearchCard(
            controller: _searchController,
            busy: social.busy,
            onSearch: () => context.read<SocialProvider>().searchUsers(
              _searchController.text.trim(),
            ),
          ),
          const SizedBox(height: 12),
          _UserResults(
            users: social.searchResults,
            onAdd: (user) => _run(
              context,
              () => context.read<SocialProvider>().addFriend(user.id),
            ),
          ),
          const SizedBox(height: 12),
          _FriendsList(
            friends: social.friends,
            cloud: cloud,
            onShare: (friend) => _shareWithFriend(context, friend, cloud),
          ),
          const SizedBox(height: 12),
          _IncomingFriendRequests(
            requests: social.incomingFriendRequests,
            onAccept: (request) => _run(
              context,
              () => context.read<SocialProvider>().acceptFriend(
                request.friendship.id,
              ),
            ),
            onReject: (request) => _run(
              context,
              () => context.read<SocialProvider>().rejectFriend(
                request.friendship.id,
              ),
            ),
          ),
          const SizedBox(height: 12),
          _OutgoingFriendRequests(requests: social.outgoingFriendRequests),
          const SizedBox(height: 12),
          _IncomingShares(
            shares: social.incomingShares,
            onAccept: (share) async {
              await _run(
                context,
                () =>
                    context.read<SocialProvider>().acceptShare(share.share.id),
              );
              if (context.mounted) {
                await context.read<ClipboardTextProvider>().requestSyncCloud();
              }
            },
            onReject: (share) => _run(
              context,
              () => context.read<SocialProvider>().rejectShare(share.share.id),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _shareWithFriend(
    BuildContext context,
    FriendSummary friend,
    ClipboardContent cloud,
  ) async {
    final itemId = cloud.id;
    final messenger = ScaffoldMessenger.of(context);
    if (itemId == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('请先同步云端剪切板，再分享一条云端记录')),
      );
      return;
    }

    final messageController = TextEditingController();
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) {
          return AlertDialog(
            title: Text('分享给 ${friend.friend.username}'),
            content: TextField(
              controller: messageController,
              decoration: const InputDecoration(
                labelText: '留言，可选',
                border: OutlineInputBorder(),
              ),
              maxLines: 3,
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('发送'),
              ),
            ],
          );
        },
      );

      if (confirmed != true || !context.mounted) {
        return;
      }
      await _run(
        context,
        () => context.read<SocialProvider>().shareClipboard(
          itemId: itemId,
          targetUserId: friend.friend.id,
          message: messageController.text,
        ),
      );
    } finally {
      messageController.dispose();
    }
  }

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
    } catch (error) {
      if (context.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.message, required this.busy});

  final String? message;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            if (busy)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              const Icon(Icons.people),
            const SizedBox(width: 10),
            Expanded(child: Text(message ?? '好友与分享状态已同步')),
            IconButton(
              onPressed: busy
                  ? null
                  : () => context.read<SocialProvider>().refresh(),
              icon: const Icon(Icons.refresh),
              tooltip: '刷新',
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchCard extends StatelessWidget {
  const _SearchCard({
    required this.controller,
    required this.busy,
    required this.onSearch,
  });

  final TextEditingController controller;
  final bool busy;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                decoration: const InputDecoration(
                  labelText: '搜索用户名',
                  border: OutlineInputBorder(),
                ),
                onSubmitted: (_) => onSearch(),
              ),
            ),
            const SizedBox(width: 12),
            ElevatedButton(
              onPressed: busy ? null : onSearch,
              child: const Text('搜索'),
            ),
          ],
        ),
      ),
    );
  }
}

class _UserResults extends StatelessWidget {
  const _UserResults({required this.users, required this.onAdd});

  final List<SocialUser> users;
  final ValueChanged<SocialUser> onAdd;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      title: '搜索结果',
      emptyText: '输入用户名后搜索可添加好友',
      isEmpty: users.isEmpty,
      children: users
          .map((user) {
            return ListTile(
              leading: const Icon(Icons.person_add_alt_1),
              title: Text(user.username),
              subtitle: Text('ID ${user.id}'),
              trailing: OutlinedButton(
                onPressed: () => onAdd(user),
                child: const Text('加好友'),
              ),
            );
          })
          .toList(growable: false),
    );
  }
}

class _FriendsList extends StatelessWidget {
  const _FriendsList({
    required this.friends,
    required this.cloud,
    required this.onShare,
  });

  final List<FriendSummary> friends;
  final ClipboardContent cloud;
  final ValueChanged<FriendSummary> onShare;

  @override
  Widget build(BuildContext context) {
    final itemId = cloud.id;
    return _SectionCard(
      title: '好友',
      emptyText: '还没有好友，先搜索用户并等待对方接受',
      isEmpty: friends.isEmpty,
      footer: itemId == null
          ? const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text('提示：先在 Home 页面同步云端剪切板，才能分享当前云端记录。'),
            )
          : null,
      children: friends
          .map((friend) {
            return ListTile(
              leading: const Icon(Icons.people),
              title: Text(friend.friend.username),
              subtitle: Text('好友关系 #${friend.friendship.id}'),
              trailing: ElevatedButton.icon(
                onPressed: itemId == null ? null : () => onShare(friend),
                icon: const Icon(Icons.send),
                label: const Text('分享'),
              ),
            );
          })
          .toList(growable: false),
    );
  }
}

class _IncomingFriendRequests extends StatelessWidget {
  const _IncomingFriendRequests({
    required this.requests,
    required this.onAccept,
    required this.onReject,
  });

  final List<FriendshipDetail> requests;
  final ValueChanged<FriendshipDetail> onAccept;
  final ValueChanged<FriendshipDetail> onReject;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      title: '收到的好友请求',
      emptyText: '暂无待处理好友请求',
      isEmpty: requests.isEmpty,
      children: requests
          .map((request) {
            return ListTile(
              leading: const Icon(Icons.mark_email_unread),
              title: Text(request.requester.username),
              subtitle: Text(request.friendship.message ?? '请求添加你为好友'),
              trailing: Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => onReject(request),
                    child: const Text('拒绝'),
                  ),
                  ElevatedButton(
                    onPressed: () => onAccept(request),
                    child: const Text('接受'),
                  ),
                ],
              ),
            );
          })
          .toList(growable: false),
    );
  }
}

class _OutgoingFriendRequests extends StatelessWidget {
  const _OutgoingFriendRequests({required this.requests});

  final List<FriendshipDetail> requests;

  @override
  Widget build(BuildContext context) {
    return _SectionCard(
      title: '发出的好友请求',
      emptyText: '暂无等待对方接受的好友请求',
      isEmpty: requests.isEmpty,
      children: requests
          .map((request) {
            return ListTile(
              leading: const Icon(Icons.outgoing_mail),
              title: Text(request.addressee.username),
              subtitle: const Text('等待对方接受'),
            );
          })
          .toList(growable: false),
    );
  }
}

class _IncomingShares extends StatelessWidget {
  const _IncomingShares({
    required this.shares,
    required this.onAccept,
    required this.onReject,
  });

  final List<ShareDetail> shares;
  final ValueChanged<ShareDetail> onAccept;
  final ValueChanged<ShareDetail> onReject;

  @override
  Widget build(BuildContext context) {
    final pending = shares
        .where((share) => share.share.status == 'pending')
        .toList(growable: false);
    return _SectionCard(
      title: '收到的剪切板分享',
      emptyText: '暂无待处理分享',
      isEmpty: pending.isEmpty,
      children: pending
          .map((share) {
            return ListTile(
              leading: const Icon(Icons.content_paste_go),
              title: Text(
                '${share.fromUser.username} 分享了 ${share.item.contentType}',
              ),
              subtitle: Text(
                [
                  share.item.summary,
                  if (share.share.message != null) '留言：${share.share.message}',
                ].join('\n'),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Wrap(
                spacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => onReject(share),
                    child: const Text('拒绝'),
                  ),
                  ElevatedButton(
                    onPressed: () => onAccept(share),
                    child: const Text('接收'),
                  ),
                ],
              ),
            );
          })
          .toList(growable: false),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.emptyText,
    required this.isEmpty,
    required this.children,
    this.footer,
  });

  final String title;
  final String emptyText;
  final bool isEmpty;
  final List<Widget> children;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
          if (isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Text(emptyText),
            )
          else
            ...children,
          ?footer,
        ],
      ),
    );
  }
}
