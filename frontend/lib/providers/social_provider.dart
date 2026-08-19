import 'package:flutter/foundation.dart';

import '../core/coordinator/coordinator.dart';
import '../core/logging/app_logger.dart';
import '../core/message/messgae.dart';
import '../core/message/message_constants.dart';

class SocialProvider extends ChangeNotifier implements MessageHandler {
  SocialProvider({required AppCoordinator coordinator})
    : _coordinator = coordinator {
    _coordinator.registerHandler(this);
  }

  final AppCoordinator _coordinator;
  List<SocialUser> _searchResults = const [];
  List<FriendSummary> _friends = const [];
  List<FriendshipDetail> _incomingFriendRequests = const [];
  List<FriendshipDetail> _outgoingFriendRequests = const [];
  List<ShareDetail> _incomingShares = const [];
  List<ShareDetail> _outgoingShares = const [];
  bool _busy = false;
  String? _message;

  @override
  String get domain => MessageDomains.social;

  List<SocialUser> get searchResults => _searchResults;
  List<FriendSummary> get friends => _friends;
  List<FriendshipDetail> get incomingFriendRequests => _incomingFriendRequests;
  List<FriendshipDetail> get outgoingFriendRequests => _outgoingFriendRequests;
  List<ShareDetail> get incomingShares => _incomingShares;
  List<ShareDetail> get outgoingShares => _outgoingShares;
  bool get busy => _busy;
  String? get message => _message;

  Future<void> refresh() {
    return _send(SocialActions.refresh, const {});
  }

  Future<void> searchUsers(String query) {
    return _send(SocialActions.searchUsers, {'query': query});
  }

  Future<void> addFriend(int userId, {String? message}) {
    return _send(SocialActions.addFriend, {
      'target_user_id': userId,
      if (message != null && message.trim().isNotEmpty)
        'message': message.trim(),
    });
  }

  Future<void> acceptFriend(int friendshipId) {
    return _send(SocialActions.acceptFriend, {'friendship_id': friendshipId});
  }

  Future<void> rejectFriend(int friendshipId) {
    return _send(SocialActions.rejectFriend, {'friendship_id': friendshipId});
  }

  Future<void> shareClipboard({
    required int itemId,
    required int targetUserId,
    String? message,
  }) {
    return _send(SocialActions.shareClipboard, {
      'item_id': itemId,
      'target_user_id': targetUserId,
      if (message != null && message.trim().isNotEmpty)
        'message': message.trim(),
    });
  }

  Future<void> acceptShare(int shareId) {
    return _send(SocialActions.acceptShare, {'share_id': shareId});
  }

  Future<void> rejectShare(int shareId) {
    return _send(SocialActions.rejectShare, {'share_id': shareId});
  }

  @override
  void handleMessage(Message message) {
    if (message.action != SocialActions.socialUpdated) {
      return;
    }

    AppLogger.debug('Handling social update', name: 'social_provider');
    final payload = message.payload;
    if (payload.containsKey('search_results')) {
      _searchResults = _list(payload['search_results'], SocialUser.fromJson);
    }
    if (payload.containsKey('friends')) {
      _friends = _list(payload['friends'], FriendSummary.fromJson);
    }
    if (payload.containsKey('incoming_friend_requests')) {
      _incomingFriendRequests = _list(
        payload['incoming_friend_requests'],
        FriendshipDetail.fromJson,
      );
    }
    if (payload.containsKey('outgoing_friend_requests')) {
      _outgoingFriendRequests = _list(
        payload['outgoing_friend_requests'],
        FriendshipDetail.fromJson,
      );
    }
    if (payload.containsKey('incoming_shares')) {
      _incomingShares = _list(payload['incoming_shares'], ShareDetail.fromJson);
    }
    if (payload.containsKey('outgoing_shares')) {
      _outgoingShares = _list(payload['outgoing_shares'], ShareDetail.fromJson);
    }
    _message = payload['message'] as String?;
    _busy = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _coordinator.unregisterHandler(domain);
    super.dispose();
  }

  Future<void> _send(String action, Map<String, dynamic> payload) async {
    _busy = true;
    notifyListeners();
    try {
      await _coordinator.send(
        Message(
          domain: MessageDomains.social,
          action: action,
          payload: payload,
        ),
      );
    } catch (error) {
      _message = error.toString();
      _busy = false;
      notifyListeners();
    }
  }

  List<T> _list<T>(
    Object? value,
    T Function(Map<String, dynamic> json) fromJson,
  ) {
    return (value as List?)
            ?.whereType<Map>()
            .map((item) => fromJson(item.cast<String, dynamic>()))
            .toList(growable: false) ??
        <T>[];
  }
}

class SocialUser {
  const SocialUser({required this.id, required this.username, this.createdAt});

  final int id;
  final String username;
  final String? createdAt;

  factory SocialUser.fromJson(Map<String, dynamic> json) {
    return SocialUser(
      id: (json['id'] as num?)?.toInt() ?? 0,
      username: json['username'] as String? ?? '',
      createdAt: json['created_at'] as String?,
    );
  }
}

class FriendshipRecord {
  const FriendshipRecord({
    required this.id,
    required this.requesterId,
    required this.addresseeId,
    required this.status,
    this.message,
    this.createdAt,
    this.respondedAt,
  });

  final int id;
  final int requesterId;
  final int addresseeId;
  final String status;
  final String? message;
  final String? createdAt;
  final String? respondedAt;

  factory FriendshipRecord.fromJson(Map<String, dynamic> json) {
    return FriendshipRecord(
      id: (json['id'] as num?)?.toInt() ?? 0,
      requesterId: (json['requester_id'] as num?)?.toInt() ?? 0,
      addresseeId: (json['addressee_id'] as num?)?.toInt() ?? 0,
      status: json['status'] as String? ?? '',
      message: json['message'] as String?,
      createdAt: json['created_at'] as String?,
      respondedAt: json['responded_at'] as String?,
    );
  }
}

class FriendshipDetail {
  const FriendshipDetail({
    required this.friendship,
    required this.requester,
    required this.addressee,
  });

  final FriendshipRecord friendship;
  final SocialUser requester;
  final SocialUser addressee;

  factory FriendshipDetail.fromJson(Map<String, dynamic> json) {
    return FriendshipDetail(
      friendship: FriendshipRecord.fromJson(
        (json['friendship'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      requester: SocialUser.fromJson(
        (json['requester'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      addressee: SocialUser.fromJson(
        (json['addressee'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
    );
  }
}

class FriendSummary {
  const FriendSummary({required this.friendship, required this.friend});

  final FriendshipRecord friendship;
  final SocialUser friend;

  factory FriendSummary.fromJson(Map<String, dynamic> json) {
    return FriendSummary(
      friendship: FriendshipRecord.fromJson(
        (json['friendship'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      friend: SocialUser.fromJson(
        (json['friend'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
    );
  }
}

class ShareRecord {
  const ShareRecord({
    required this.id,
    required this.itemId,
    required this.fromUserId,
    required this.targetUserId,
    required this.status,
    this.message,
    this.createdAt,
    this.respondedAt,
  });

  final int id;
  final int itemId;
  final int fromUserId;
  final int targetUserId;
  final String status;
  final String? message;
  final String? createdAt;
  final String? respondedAt;

  factory ShareRecord.fromJson(Map<String, dynamic> json) {
    return ShareRecord(
      id: (json['id'] as num?)?.toInt() ?? 0,
      itemId: (json['item_id'] as num?)?.toInt() ?? 0,
      fromUserId: (json['from_user_id'] as num?)?.toInt() ?? 0,
      targetUserId: (json['target_user_id'] as num?)?.toInt() ?? 0,
      status: json['status'] as String? ?? '',
      message: json['message'] as String?,
      createdAt: json['created_at'] as String?,
      respondedAt: json['responded_at'] as String?,
    );
  }
}

class SharedClipboardItem {
  const SharedClipboardItem({
    required this.id,
    required this.contentType,
    this.textContent,
    this.filename,
    this.contentHash,
  });

  final int id;
  final String contentType;
  final String? textContent;
  final String? filename;
  final String? contentHash;

  String get summary {
    final text = textContent?.trim();
    if (text != null && text.isNotEmpty) {
      return text.length > 80 ? '${text.substring(0, 80)}...' : text;
    }
    return filename ?? contentHash ?? contentType;
  }

  factory SharedClipboardItem.fromJson(Map<String, dynamic> json) {
    return SharedClipboardItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      contentType: json['content_type'] as String? ?? '',
      textContent: json['text_content'] as String?,
      filename: json['filename'] as String?,
      contentHash:
          json['content_hash'] as String? ?? json['object_hash'] as String?,
    );
  }
}

class ShareDetail {
  const ShareDetail({
    required this.share,
    required this.fromUser,
    required this.targetUser,
    required this.item,
  });

  final ShareRecord share;
  final SocialUser fromUser;
  final SocialUser targetUser;
  final SharedClipboardItem item;

  factory ShareDetail.fromJson(Map<String, dynamic> json) {
    return ShareDetail(
      share: ShareRecord.fromJson(
        (json['share'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      fromUser: SocialUser.fromJson(
        (json['from_user'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      targetUser: SocialUser.fromJson(
        (json['target_user'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      item: SharedClipboardItem.fromJson(
        (json['item'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
    );
  }
}
