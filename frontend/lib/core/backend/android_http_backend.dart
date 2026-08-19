import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../logging/app_logger.dart';
import '../message/messgae.dart';
import '../message/message_constants.dart';
import 'message_backend.dart';

part 'android_http_models.dart';
part 'backend_messages.dart';

const String _defaultBaseUrl = 'http://127.0.0.1:3100/api/v1';
const int _tokenRefreshSkewSeconds = 60;
const MethodChannel _sessionStore = MethodChannel(
  'more_clipboard/session_store',
);

class AndroidHttpBackend implements MessageBackend, RealtimeMessageBackend {
  AndroidHttpBackend({String baseUrl = _defaultBaseUrl}) : _baseUrl = baseUrl;

  final HttpClient _client = HttpClient();
  final StreamController<Message> _messageController =
      StreamController<Message>.broadcast();
  HttpClient _eventClient = HttpClient();
  String _baseUrl;
  _CloudSession? _session;
  String? _deviceId;
  String? _lastCloudItemHash;
  int _eventGeneration = 0;

  @override
  Stream<Message> get messageStream => _messageController.stream;

  @override
  Future<List<Message>> start() async {
    final messages = <Message>[];
    final restoredSession = await _restoreSavedSession();
    try {
      messages.add(await _localClipboardMessage());
    } catch (error, stackTrace) {
      AppLogger.error(
        'Android local clipboard read failed on start',
        name: 'android_http_backend',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (restoredSession) {
      _restartRealtime();
    }
    messages.add(
      _authStatusMessage(message: restoredSession ? '已恢复登录状态' : null),
    );
    return messages;
  }

  @override
  Future<List<Message>> handle(Message message) async {
    try {
      return switch ((message.domain, message.action)) {
        (MessageDomains.auth, AuthActions.status) => [_authStatusMessage()],
        (MessageDomains.auth, AuthActions.login) => [await _login(message)],
        (MessageDomains.auth, AuthActions.register) => [
          await _register(message),
        ],
        (MessageDomains.auth, AuthActions.logout) => [await _logout()],
        (MessageDomains.clipboard, ClipboardActions.syncLocal) => [
          await _localClipboardMessage(),
        ],
        (MessageDomains.clipboard, ClipboardActions.syncCloud) => [
          ...await _syncCloud(),
        ],
        (MessageDomains.clipboard, ClipboardActions.uploadLocalToCloud) => [
          await _uploadLocalToCloud(),
        ],
        (MessageDomains.clipboard, ClipboardActions.applyCloudToLocal) => [
          await _applyCloudToLocal(message),
        ],
        (MessageDomains.clipboard, ClipboardActions.setLocal) => [
          await _setLocalClipboard(message),
        ],
        (MessageDomains.clipboard, ClipboardActions.queryHistory) => [
          await _historyMessage(),
        ],
        (MessageDomains.clipboard, ClipboardActions.fetchHistoryImage) => [
          await _historyImageMessage(message),
        ],
        (MessageDomains.settings, SettingsActions.setServer) => [
          _settingsUpdated(message),
          _authStatusMessage(),
        ],
        (MessageDomains.social, SocialActions.refresh) => [
          await _socialStateMessage(),
        ],
        (MessageDomains.social, SocialActions.searchUsers) => [
          await _searchUsersMessage(message),
        ],
        (MessageDomains.social, SocialActions.addFriend) => [
          await _addFriendMessage(message),
        ],
        (MessageDomains.social, SocialActions.acceptFriend) => [
          await _acceptFriendMessage(message),
        ],
        (MessageDomains.social, SocialActions.rejectFriend) => [
          await _rejectFriendMessage(message),
        ],
        (MessageDomains.social, SocialActions.shareClipboard) => [
          await _shareClipboardMessage(message),
        ],
        (MessageDomains.social, SocialActions.acceptShare) => [
          ...await _acceptShareMessages(message),
        ],
        (MessageDomains.social, SocialActions.rejectShare) => [
          await _rejectShareMessage(message),
        ],
        _ => [
          _BackendMessages.error(
            'unsupported Android message: ${message.domain}/${message.action}',
          ),
        ],
      };
    } catch (error, stackTrace) {
      AppLogger.error(
        'Android backend request failed',
        name: 'android_http_backend',
        error: error,
        stackTrace: stackTrace,
      );
      return [_failureMessage(message, error)];
    }
  }

  Message _failureMessage(Message request, Object error) {
    final message = _cleanError(error);
    if (request.domain == MessageDomains.auth) {
      final prefix = switch (request.action) {
        AuthActions.login => '登录失败',
        AuthActions.register => '注册失败',
        AuthActions.logout => '退出失败',
        _ => '认证失败',
      };
      return _authStatusMessage(message: '$prefix: $message');
    }

    if (request.domain == MessageDomains.clipboard) {
      switch (request.action) {
        case ClipboardActions.syncCloud:
          return _BackendMessages.cloudUpdatedText('云端同步失败: $message');
        case ClipboardActions.uploadLocalToCloud:
          return _BackendMessages.cloudUpdatedText('上传失败: $message');
        case ClipboardActions.applyCloudToLocal:
          return _BackendMessages.error('云端写入本地失败: $message');
        case ClipboardActions.fetchHistoryImage:
          final id = (request.payload['id'] as num?)?.toInt() ?? 0;
          return _BackendMessages.historyImageUnavailable(
            id,
            '图片加载失败: $message',
          );
        case ClipboardActions.queryHistory:
          return _BackendMessages.historyUnavailable('历史记录加载失败: $message');
        default:
          return _BackendMessages.error(message);
      }
    }

    if (request.domain == MessageDomains.social) {
      return _BackendMessages.socialUpdated({'message': '好友/分享操作失败: $message'});
    }

    return _BackendMessages.error(message);
  }

  String _cleanError(Object error) {
    final raw = error.toString();
    return raw.startsWith('Bad state: ')
        ? raw.substring('Bad state: '.length)
        : raw;
  }

  @override
  Future<void> stop() async {
    _stopRealtime();
  }

  @override
  Future<void> dispose() async {
    _stopRealtime();
    _client.close(force: true);
    await _messageController.close();
  }

  void _restartRealtime() {
    _stopRealtime();
    if (_session == null) {
      return;
    }

    final generation = ++_eventGeneration;
    _eventClient = HttpClient();
    unawaited(_realtimeLoop(generation));
  }

  void _stopRealtime() {
    _eventGeneration++;
    _eventClient.close(force: true);
  }

  Future<void> _realtimeLoop(int generation) async {
    while (generation == _eventGeneration && _session != null) {
      try {
        await _readRealtimeEvents(generation);
      } catch (error, stackTrace) {
        if (generation != _eventGeneration || _session == null) {
          return;
        }
        AppLogger.error(
          'Android realtime stream failed',
          name: 'android_http_backend',
          error: error,
          stackTrace: stackTrace,
        );
        await Future<void>.delayed(const Duration(seconds: 2));
      }
    }
  }

  Future<void> _readRealtimeEvents(int generation) async {
    final session = await _requireFreshSession();
    final request = await _eventClient.getUrl(_endpoint('/events'));
    request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
    request.headers.set(
      HttpHeaders.authorizationHeader,
      'Bearer ${session.accessToken}',
    );

    final response = await request.close();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final bytes = await _readBytes(response);
      final body = utf8.decode(bytes, allowMalformed: true);
      throw StateError(
        'events stream failed: HTTP ${response.statusCode} $body',
      );
    }

    var dataLines = <String>[];
    await for (final line
        in response.transform(utf8.decoder).transform(const LineSplitter())) {
      if (generation != _eventGeneration || _session == null) {
        return;
      }

      if (line.isEmpty) {
        if (dataLines.isNotEmpty) {
          await _handleRealtimeData(dataLines.join('\n'));
          dataLines = <String>[];
        }
        continue;
      }

      if (line.startsWith(':')) {
        continue;
      }

      if (line.startsWith('data:')) {
        dataLines.add(line.substring(5).trimLeft());
      }
    }
  }

  Future<void> _handleRealtimeData(String rawData) async {
    final decoded = jsonDecode(rawData);
    if (decoded is! Map) {
      return;
    }

    final event = decoded.cast<String, dynamic>();
    switch (event['type'] as String?) {
      case 'clipboard_updated':
      case 'clipboard_deleted':
        await _emitCloudRefresh();
        break;
      case 'share_received':
      case 'share_responded':
      case 'friend_request_received':
      case 'friendship_responded':
        await _emitSocialRefresh();
        break;
      default:
        break;
    }
  }

  Future<void> _emitCloudRefresh() async {
    try {
      for (final message in await _syncCloud()) {
        _emit(message);
      }
    } catch (error, stackTrace) {
      AppLogger.error(
        'Android realtime cloud sync failed',
        name: 'android_http_backend',
        error: error,
        stackTrace: stackTrace,
      );
      _emit(_BackendMessages.cloudUpdatedText('云端同步失败: ${_cleanError(error)}'));
    }

    try {
      _emit(await _historyMessage());
    } catch (error, stackTrace) {
      AppLogger.error(
        'Android realtime history refresh failed',
        name: 'android_http_backend',
        error: error,
        stackTrace: stackTrace,
      );
      _emit(
        _BackendMessages.historyUnavailable('历史记录加载失败: ${_cleanError(error)}'),
      );
    }
  }

  Future<void> _emitSocialRefresh() async {
    try {
      _emit(await _socialStateMessage());
    } catch (error, stackTrace) {
      AppLogger.error(
        'Android realtime social refresh failed',
        name: 'android_http_backend',
        error: error,
        stackTrace: stackTrace,
      );
      _emit(
        _BackendMessages.socialUpdated({
          'message': '好友/分享同步失败: ${_cleanError(error)}',
        }),
      );
    }
  }

  void _emit(Message message) {
    if (!_messageController.isClosed) {
      _messageController.add(message);
    }
  }

  Future<bool> _restoreSavedSession() async {
    try {
      final raw = await _sessionStore.invokeMethod<String>('readSession');
      if (raw == null || raw.isEmpty) {
        return false;
      }

      final json = jsonDecode(raw);
      if (json is! Map) {
        return false;
      }

      final payload = json.cast<String, dynamic>();
      final baseUrl = payload['base_url'] as String?;
      final deviceId = payload['device_id'] as String?;
      final rawSession = payload['session'];
      if (baseUrl != null && baseUrl.trim().isNotEmpty) {
        _baseUrl = baseUrl.trim();
      }
      if (deviceId != null && deviceId.trim().isNotEmpty) {
        _deviceId = deviceId.trim();
      }
      if (rawSession is! Map) {
        return false;
      }

      _session = _CloudSession.fromStorageJson(
        rawSession.cast<String, dynamic>(),
      );
      return _session != null;
    } catch (error, stackTrace) {
      AppLogger.error(
        'Android session restore failed',
        name: 'android_http_backend',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
  }

  Future<void> _saveSession() async {
    final session = _session;
    if (session == null) {
      await _clearSavedSession();
      return;
    }

    try {
      await _sessionStore.invokeMethod<void>(
        'writeSession',
        jsonEncode({
          'base_url': _baseUrl,
          'device_id': _deviceIdValue(),
          'session': session.toStorageJson(),
        }),
      );
    } catch (error, stackTrace) {
      AppLogger.error(
        'Android session save failed',
        name: 'android_http_backend',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<void> _clearSavedSession() async {
    try {
      await _sessionStore.invokeMethod<void>('clearSession');
    } catch (error, stackTrace) {
      AppLogger.error(
        'Android session clear failed',
        name: 'android_http_backend',
        error: error,
        stackTrace: stackTrace,
      );
    }
  }

  Future<Message> _login(Message message) async {
    final username = _requiredString(message.payload, 'username');
    final password = _requiredString(message.payload, 'password');
    _updateBaseUrl(message.payload['base_url'] as String?);

    final json = await _jsonRequest(
      'POST',
      '/auth/login',
      body: {
        'username': username,
        'password': password,
        'device_id': _deviceIdValue(),
      },
    );
    _session = _CloudSession.fromJson(json);
    _lastCloudItemHash = null;
    await _saveSession();
    _restartRealtime();
    return _authStatusMessage(message: '已登录: ${_session!.user.username}');
  }

  Future<Message> _register(Message message) async {
    final username = _requiredString(message.payload, 'username');
    final password = _requiredString(message.payload, 'password');
    _updateBaseUrl(message.payload['base_url'] as String?);

    await _jsonRequest(
      'POST',
      '/auth/register',
      body: {'username': username, 'password': password},
    );
    final login = await _jsonRequest(
      'POST',
      '/auth/login',
      body: {
        'username': username,
        'password': password,
        'device_id': _deviceIdValue(),
      },
    );
    _session = _CloudSession.fromJson(login);
    _lastCloudItemHash = null;
    await _saveSession();
    _restartRealtime();
    return _authStatusMessage(message: '已注册并登录: ${_session!.user.username}');
  }

  Future<Message> _logout() async {
    final session = _session;
    if (session != null) {
      try {
        await _jsonRequest(
          'POST',
          '/auth/logout',
          accessToken: session.accessToken,
          body: {'refresh_token': session.refreshToken},
        );
      } catch (error) {
        AppLogger.debug(
          'Android logout request ignored: $error',
          name: 'android_http_backend',
        );
      }
    }
    _session = null;
    _lastCloudItemHash = null;
    await _clearSavedSession();
    _stopRealtime();
    return _authStatusMessage(message: '已退出');
  }

  Message _authStatusMessage({String? message}) {
    final session = _session;
    final payload = <String, dynamic>{
      'authenticated': session != null,
      'base_url': _baseUrl,
    };
    if (session != null) {
      payload['user'] = session.user.toJson();
    }
    if (message != null) {
      payload['message'] = message;
    }
    return _BackendMessages.authUpdated(payload);
  }

  Future<Message> _localClipboardMessage() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trimRight() ?? '';
    if (text.isEmpty) {
      return _BackendMessages.localUpdatedPayload({
        'content_type': 'empty',
        'value': '',
      });
    }
    return _BackendMessages.localUpdatedPayload({
      'content_type': 'text',
      'value': text,
    });
  }

  Future<List<Message>> _syncCloud() async {
    final session = await _requireFreshSession();
    final json = await _jsonRequest(
      'GET',
      '/clipboard/current',
      accessToken: session.accessToken,
    );
    final rawItem = json['item'];
    if (rawItem == null) {
      _lastCloudItemHash = null;
      return [
        _BackendMessages.cloudUpdatedPayload({
          'content_type': 'empty',
          'value': '',
        }),
      ];
    }

    final item = _CloudItem.fromJson((rawItem as Map).cast<String, dynamic>());
    final hash = item.stableHash;
    if (hash.isNotEmpty && hash == _lastCloudItemHash) {
      return const [];
    }
    final message = await _cloudItemMessage(item, session.accessToken);
    _lastCloudItemHash = hash.isEmpty ? null : hash;
    return [message];
  }

  Future<Message> _uploadLocalToCloud() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.isEmpty) {
      throw StateError('本地剪切板为空，Android 端当前只支持文本剪切板上传');
    }

    final session = await _requireFreshSession();
    final json = await _jsonRequest(
      'POST',
      '/clipboard/current',
      accessToken: session.accessToken,
      body: {'content_type': 'text', 'text_content': text},
    );
    final item = _CloudItem.fromJson(
      (json['item'] as Map).cast<String, dynamic>(),
    );
    _lastCloudItemHash = item.stableHash;
    return _BackendMessages.cloudUpdatedPayload(
      _textPayload(item, fallbackText: text),
    );
  }

  Future<Message> _setLocalClipboard(Message message) async {
    final value = message.payload['value'] as String? ?? '';
    await Clipboard.setData(ClipboardData(text: value));
    return _BackendMessages.localUpdated(value);
  }

  Future<Message> _applyCloudToLocal(Message message) async {
    final contentHash = _requiredString(message.payload, 'content_hash');
    final session = await _requireFreshSession();
    final currentJson = await _jsonRequest(
      'GET',
      '/clipboard/current',
      accessToken: session.accessToken,
    );
    final rawCurrentItem = currentJson['item'];
    _CloudItem? item;
    if (rawCurrentItem != null) {
      final currentItem = _CloudItem.fromJson(
        (rawCurrentItem as Map).cast<String, dynamic>(),
      );
      if (currentItem.stableHash == contentHash) {
        item = currentItem;
      }
    }
    item ??= await _findHistoryItemByHash(session.accessToken, contentHash);

    if (item.contentType != 'text') {
      throw StateError('Android 端当前只支持将云端文本写入本地剪切板');
    }
    final downloaded = await _download(
      '/clipboard/items/${item.id}/content',
      accessToken: session.accessToken,
    );
    final value = utf8.decode(downloaded.bytes);
    if (value.isEmpty) {
      throw StateError('云端文本为空，拒绝覆盖本地剪切板');
    }
    await Clipboard.setData(ClipboardData(text: value));
    return _BackendMessages.localUpdatedPayload(
      _textPayload(item, fallbackText: value),
    );
  }

  Future<_CloudItem> _findHistoryItemByHash(
    String accessToken,
    String contentHash,
  ) async {
    final json = await _jsonRequest(
      'GET',
      '/clipboard/history',
      accessToken: accessToken,
      query: {'all': 'true'},
    );
    for (final raw in json['items'] as List? ?? const []) {
      if (raw is! Map) {
        continue;
      }
      final item = _CloudItem.fromJson(raw.cast<String, dynamic>());
      if (item.stableHash == contentHash) {
        return item;
      }
    }
    throw StateError('云端未找到 hash=$contentHash 的剪切板对象');
  }

  Future<Message> _historyMessage() async {
    final session = await _requireFreshSession();
    final json = await _jsonRequest(
      'GET',
      '/clipboard/history',
      accessToken: session.accessToken,
      query: {'all': 'true'},
    );
    final items = (json['items'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (item) => _CloudItem.fromJson(
            item.cast<String, dynamic>(),
          ).toHistoryRecord(),
        )
        .toList(growable: false);
    return _BackendMessages.historyUpdated({'records': items});
  }

  Future<Message> _historyImageMessage(Message message) async {
    final id = (message.payload['id'] as num?)?.toInt();
    if (id == null) {
      throw StateError('missing history id');
    }
    final session = await _requireFreshSession();
    final downloaded = await _download(
      '/clipboard/items/$id/thumbnail',
      accessToken: session.accessToken,
    );
    return _BackendMessages.historyImageLoaded({
      'id': id,
      'content_type': 'image',
      'value': '[image thumbnail id=$id bytes=${downloaded.bytes.length}]',
      'size': downloaded.bytes.length,
    }, downloaded.bytes);
  }

  Future<Message> _socialStateMessage({
    List<dynamic>? searchResults,
    String? message,
  }) async {
    final session = await _requireFreshSession();
    final friends = await _jsonRequest(
      'GET',
      '/friends',
      accessToken: session.accessToken,
    );
    final incomingFriends = await _jsonRequest(
      'GET',
      '/friends/incoming',
      accessToken: session.accessToken,
    );
    final outgoingFriends = await _jsonRequest(
      'GET',
      '/friends/outgoing',
      accessToken: session.accessToken,
    );
    final incomingShares = await _jsonRequest(
      'GET',
      '/shares/incoming',
      accessToken: session.accessToken,
    );
    final outgoingShares = await _jsonRequest(
      'GET',
      '/shares/outgoing',
      accessToken: session.accessToken,
    );

    return _BackendMessages.socialUpdated({
      'friends': friends['friends'] ?? const [],
      'incoming_friend_requests': incomingFriends['friendships'] ?? const [],
      'outgoing_friend_requests': outgoingFriends['friendships'] ?? const [],
      'incoming_shares': incomingShares['shares'] ?? const [],
      'outgoing_shares': outgoingShares['shares'] ?? const [],
      'search_results': ?searchResults,
      'message': ?message,
    });
  }

  Future<Message> _searchUsersMessage(Message message) async {
    final query = (message.payload['query'] as String?)?.trim() ?? '';
    if (query.isEmpty) {
      return _socialStateMessage(searchResults: const [], message: '请输入用户名后搜索');
    }

    final session = await _requireFreshSession();
    final json = await _jsonRequest(
      'GET',
      '/users/search',
      accessToken: session.accessToken,
      query: {'q': query},
    );
    return _socialStateMessage(
      searchResults: json['users'] as List? ?? const [],
    );
  }

  Future<Message> _addFriendMessage(Message message) async {
    final targetUserId = _requiredInt(message.payload, 'target_user_id');
    final session = await _requireFreshSession();
    await _jsonRequest(
      'POST',
      '/friends',
      accessToken: session.accessToken,
      body: {
        'target_user_id': targetUserId,
        'message': message.payload['message'] as String?,
      },
    );
    return _socialStateMessage(message: '好友请求已发送');
  }

  Future<Message> _acceptFriendMessage(Message message) async {
    final friendshipId = _requiredInt(message.payload, 'friendship_id');
    final session = await _requireFreshSession();
    await _jsonRequest(
      'POST',
      '/friends/$friendshipId/accept',
      accessToken: session.accessToken,
    );
    return _socialStateMessage(message: '已接受好友请求');
  }

  Future<Message> _rejectFriendMessage(Message message) async {
    final friendshipId = _requiredInt(message.payload, 'friendship_id');
    final session = await _requireFreshSession();
    await _jsonRequest(
      'POST',
      '/friends/$friendshipId/reject',
      accessToken: session.accessToken,
    );
    return _socialStateMessage(message: '已拒绝好友请求');
  }

  Future<Message> _shareClipboardMessage(Message message) async {
    final itemId = _requiredInt(message.payload, 'item_id');
    final targetUserId = _requiredInt(message.payload, 'target_user_id');
    final session = await _requireFreshSession();
    await _jsonRequest(
      'POST',
      '/shares',
      accessToken: session.accessToken,
      body: {
        'item_id': itemId,
        'target_user_id': targetUserId,
        'message': message.payload['message'] as String?,
      },
    );
    return _socialStateMessage(message: '剪切板记录已分享');
  }

  Future<List<Message>> _acceptShareMessages(Message message) async {
    final shareId = _requiredInt(message.payload, 'share_id');
    final session = await _requireFreshSession();
    await _jsonRequest(
      'POST',
      '/shares/$shareId/accept',
      accessToken: session.accessToken,
    );
    final messages = <Message>[
      await _socialStateMessage(message: '已接收分享，记录已复制到你的云端剪切板'),
    ];
    messages.addAll(await _syncCloud());
    messages.add(await _historyMessage());
    return messages;
  }

  Future<Message> _rejectShareMessage(Message message) async {
    final shareId = _requiredInt(message.payload, 'share_id');
    final session = await _requireFreshSession();
    await _jsonRequest(
      'POST',
      '/shares/$shareId/reject',
      accessToken: session.accessToken,
    );
    return _socialStateMessage(message: '已拒绝分享');
  }

  Message _settingsUpdated(Message message) {
    _updateBaseUrl(message.payload['base_url'] as String?);
    if (_session != null) {
      unawaited(_saveSession());
      _restartRealtime();
    }
    return Message(
      domain: MessageDomains.settings,
      action: SettingsActions.settingsUpdated,
      payload: {'base_url': _baseUrl},
    );
  }

  Future<Message> _cloudItemMessage(_CloudItem item, String accessToken) async {
    switch (item.contentType) {
      case 'text':
        return _BackendMessages.cloudUpdatedPayload(_textPayload(item));
      case 'image':
        final downloaded = await _download(
          '/clipboard/items/${item.id}/thumbnail',
          accessToken: accessToken,
        );
        return _BackendMessages.cloudUpdatedPayloadWithBinary({
          'id': item.id,
          'content_hash': item.stableHash,
          'content_type': 'image',
          'filename': item.filename,
          'value':
              item.summary ??
              '[image thumbnail bytes=${downloaded.bytes.length}]',
          'size': item.byteSize,
          'thumbnail_size': downloaded.bytes.length,
          'created_at': item.createdAt,
        }, downloaded.bytes);
      case 'file':
      case 'binary':
        return _BackendMessages.cloudUpdatedPayload({
          'id': item.id,
          'content_hash': item.stableHash,
          'content_type': item.contentType,
          'filename': item.filename,
          'value': item.summary ?? item.filename ?? '[${item.byteSize} bytes]',
          'size': item.byteSize,
          'created_at': item.createdAt,
        });
      default:
        throw StateError('未知云端剪切板类型: ${item.contentType}');
    }
  }

  Map<String, dynamic> _textPayload(_CloudItem item, {String? fallbackText}) {
    return {
      'id': item.id,
      'content_hash': item.stableHash,
      'content_type': 'text',
      'value': fallbackText ?? item.previewText ?? item.summary ?? '',
      'size': item.byteSize,
      'created_at': item.createdAt,
    };
  }

  Future<_CloudSession> _requireFreshSession() async {
    final session = _session;
    if (session == null) {
      throw StateError('请先在用户页登录云端账号');
    }
    if (!session.needsRefresh) {
      return session;
    }
    final json = await _jsonRequest(
      'POST',
      '/auth/refresh',
      body: {'refresh_token': session.refreshToken},
    );
    _session = _CloudSession.fromJson(json);
    await _saveSession();
    return _session!;
  }

  Future<Map<String, dynamic>> _jsonRequest(
    String method,
    String path, {
    String? accessToken,
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    final request = await _client.openUrl(method, _endpoint(path, query));
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (accessToken != null) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $accessToken',
      );
    }
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(body));
    }

    final response = await request.close();
    final bytes = await _readBytes(response);
    final text = utf8.decode(bytes);
    final decoded = text.isEmpty ? <String, dynamic>{} : jsonDecode(text);
    final json = decoded is Map
        ? decoded.cast<String, dynamic>()
        : <String, dynamic>{};
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final message =
          json['message'] as String? ?? 'HTTP ${response.statusCode}';
      throw StateError(message);
    }
    return json;
  }

  Future<_DownloadedContent> _download(
    String path, {
    required String accessToken,
  }) async {
    final request = await _client.getUrl(_endpoint(path));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
    final response = await request.close();
    final bytes = await _readBytes(response);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('download failed: HTTP ${response.statusCode}');
    }
    return _DownloadedContent(bytes: bytes);
  }

  Future<Uint8List> _readBytes(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Uri _endpoint(String path, [Map<String, String>? query]) {
    final base = _baseUrl.endsWith('/')
        ? _baseUrl.substring(0, _baseUrl.length - 1)
        : _baseUrl;
    return Uri.parse('$base$path').replace(queryParameters: query);
  }

  void _updateBaseUrl(String? value) {
    final trimmed = value?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      _baseUrl = trimmed;
    }
  }

  String _deviceIdValue() {
    return _deviceId ??=
        'flutter-android-${DateTime.now().millisecondsSinceEpoch}';
  }

  String _requiredString(Map<String, dynamic> payload, String key) {
    final value = (payload[key] as String?)?.trim();
    if (value == null || value.isEmpty) {
      throw StateError('missing field: $key');
    }
    return value;
  }

  int _requiredInt(Map<String, dynamic> payload, String key) {
    final value = (payload[key] as num?)?.toInt();
    if (value == null || value <= 0) {
      throw StateError('missing field: $key');
    }
    return value;
  }
}
