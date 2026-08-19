import 'package:flutter/foundation.dart';
import 'dart:async';

import '../core/coordinator/coordinator.dart';
import '../core/logging/app_logger.dart';
import '../core/message/messgae.dart';
import '../core/message/message_constants.dart';
import '../models/clipboard_content.dart';
import '../models/clipboard_history_record.dart';

class ClipboardTextProvider extends ChangeNotifier implements MessageHandler {
  ClipboardTextProvider({required AppCoordinator coordinator})
    : _coordinator = coordinator {
    _coordinator.registerHandler(this);
  }

  static const Duration _applyCloudToLocalTimeout = Duration(seconds: 10);

  final AppCoordinator _coordinator;
  ClipboardContent _local = ClipboardContent.empty();
  ClipboardContent _cloude = ClipboardContent.empty();
  List<ClipboardHistoryRecord> _history = const [];
  String? _historyError;
  bool _isHistoryLoading = false;
  final Map<int, Completer<ClipboardContent>> _historyImageRequests = {};
  final Map<int, ClipboardContent> _historyImageCache = {};
  final Map<String, Completer<void>> _applyCloudToLocalRequests = {};

  ClipboardContent get local => _local;
  ClipboardContent get cloude => _cloude;
  List<ClipboardHistoryRecord> get history => _history;
  String? get historyError => _historyError;
  bool get isHistoryLoading => _isHistoryLoading;
  bool get canApplyCloudToLocal =>
      _cloude.type != ClipboardContentType.empty &&
      (_cloude.contentHash?.isNotEmpty ?? false);

  @override
  String get domain => MessageDomains.clipboard;

  void updateLocal(ClipboardContent value) {
    _local = value;
    notifyListeners();
  }

  void updateCloude(ClipboardContent value) {
    _cloude = value;
    notifyListeners();
  }

  void updateHistory(List<ClipboardHistoryRecord> value, {String? error}) {
    _history = value;
    _historyError = error;
    _isHistoryLoading = false;
    notifyListeners();
  }

  Future<void> requestSyncLocal() => _send(ClipboardActions.syncLocal);

  Future<void> requestSyncCloud() => _send(ClipboardActions.syncCloud);

  Future<void> requestUploadLocalToCloud() =>
      _send(ClipboardActions.uploadLocalToCloud);

  Future<void> requestApplyCloudToLocal({String? contentHash}) async {
    final hash = (contentHash ?? _cloude.contentHash)?.trim();
    if (hash == null || hash.isEmpty) {
      throw StateError('缺少云端剪切板 hash，无法同步到本地');
    }

    final existing = _applyCloudToLocalRequests[hash];
    if (existing != null) {
      await existing.future.timeout(_applyCloudToLocalTimeout);
      return;
    }

    final completer = Completer<void>();
    _applyCloudToLocalRequests[hash] = completer;

    AppLogger.debug(
      'Requesting clipboard apply_cloud_to_local hash=$hash',
      name: 'clipboard_provider',
    );
    try {
      await _send(ClipboardActions.applyCloudToLocal, {'content_hash': hash});
      await completer.future.timeout(
        _applyCloudToLocalTimeout,
        onTimeout: () {
          throw TimeoutException('同步到本地超时，未收到 daemon 确认');
        },
      );
    } finally {
      final current = _applyCloudToLocalRequests[hash];
      if (identical(current, completer)) {
        _applyCloudToLocalRequests.remove(hash);
      }
    }
  }

  Future<void> _send(String action, [Map<String, dynamic> payload = const {}]) {
    AppLogger.debug('Requesting clipboard $action', name: 'clipboard_provider');
    return _coordinator.send(
      Message(
        domain: MessageDomains.clipboard,
        action: action,
        payload: payload,
      ),
    );
  }

  Future<void> requestHistory({int limit = 20}) async {
    if (!_isHistoryLoading) {
      _isHistoryLoading = true;
      notifyListeners();
    }
    AppLogger.debug(
      'Requesting clipboard history limit=$limit',
      name: 'clipboard_provider',
    );
    try {
      await _send(ClipboardActions.queryHistory, {'limit': limit});
    } finally {
      if (_isHistoryLoading) {
        _isHistoryLoading = false;
        notifyListeners();
      }
    }
  }

  Future<ClipboardContent> requestHistoryImage(int id) {
    final cached = _historyImageCache[id];
    if (cached != null) {
      return SynchronousFuture(cached);
    }

    final existing = _historyImageRequests[id];
    if (existing != null) {
      return existing.future;
    }

    final completer = Completer<ClipboardContent>();
    _historyImageRequests[id] = completer;
    _send(ClipboardActions.fetchHistoryImage, {'id': id}).catchError((
      Object error,
      StackTrace stackTrace,
    ) {
      final pending = _historyImageRequests.remove(id);
      pending?.completeError(error, stackTrace);
    });
    return completer.future;
  }

  @override
  void handleMessage(Message message) {
    AppLogger.debug(
      'Handling message ${message.domain}/${message.action}',
      name: 'clipboard_provider',
    );
    switch (message.action) {
      case ClipboardActions.localUpdated:
        final content = ClipboardContent.fromPayload(
          message.payload,
          binaryData: message.binaryData,
        );
        updateLocal(content);
        _completeApplyCloudToLocal(content.contentHash);
        break;
      case ClipboardActions.cloudUpdated:
        updateCloude(
          ClipboardContent.fromPayload(
            message.payload,
            binaryData: message.binaryData,
          ),
        );
        break;
      case ClipboardActions.historyUpdated:
        final error = message.payload['error'] as String?;
        final rawRecords =
            (message.payload['records'] as List?)
                ?.whereType<Map>()
                .map(
                  (record) => ClipboardHistoryRecord.fromJson(
                    record.cast<String, dynamic>(),
                  ),
                )
                .toList(growable: false) ??
            const <ClipboardHistoryRecord>[];
        updateHistory(rawRecords, error: error);
        break;
      case ClipboardActions.historyImageLoaded:
        final id = (message.payload['id'] as num?)?.toInt();
        if (id == null) {
          break;
        }
        final completer = _historyImageRequests.remove(id);
        final content = ClipboardContent.fromPayload(
          message.payload,
          binaryData: message.binaryData,
        );
        _historyImageCache[id] = content;
        completer?.complete(content);
        break;
    }
  }

  void _completeApplyCloudToLocal(String? contentHash) {
    final hash = contentHash?.trim();
    if (hash == null || hash.isEmpty) {
      return;
    }
    final completer = _applyCloudToLocalRequests.remove(hash);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  @override
  void dispose() {
    for (final completer in _applyCloudToLocalRequests.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('ClipboardTextProvider disposed'));
      }
    }
    _applyCloudToLocalRequests.clear();
    _coordinator.unregisterHandler(domain);
    super.dispose();
  }
}
