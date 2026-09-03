import 'package:flutter_test/flutter_test.dart';
import 'package:more_clipboard/core/backend/message_backend.dart';
import 'package:more_clipboard/core/coordinator/coordinator.dart';
import 'package:more_clipboard/core/message/messgae.dart';
import 'package:more_clipboard/core/message/message_constants.dart';
import 'package:more_clipboard/models/clipboard_content.dart';
import 'package:more_clipboard/providers/clipboart_data.dart';

void main() {
  test('clipboard payload parses text content', () {
    final content = ClipboardContent.fromPayload({
      'content_type': 'text',
      'value': 'hello',
    });

    expect(content.type, ClipboardContentType.text);
    expect(content.value, 'hello');
  });

  test('history query failure clears loading and exposes error', () async {
    final coordinator = AppCoordinator(
      backend: _FakeBackend(
        onHandle: (_) async => [
          Message(
            domain: MessageDomains.clipboard,
            action: ClipboardActions.historyUpdated,
            payload: const {'records': <Object>[], 'error': '历史记录加载失败'},
          ),
        ],
      ),
    );
    final provider = ClipboardTextProvider(coordinator: coordinator);

    await provider.requestHistory();

    expect(provider.isHistoryLoading, isFalse);
    expect(provider.history, isEmpty);
    expect(provider.historyError, '历史记录加载失败');

    provider.dispose();
  });

  test('history image failure completes pending request', () async {
    final coordinator = AppCoordinator(
      backend: _FakeBackend(
        onHandle: (_) async => [
          Message(
            domain: MessageDomains.clipboard,
            action: ClipboardActions.historyImageLoaded,
            payload: const {
              'id': 42,
              'content_type': 'image',
              'value': '图片加载失败',
              'size': 0,
            },
          ),
        ],
      ),
    );
    final provider = ClipboardTextProvider(coordinator: coordinator);

    final content = await provider.requestHistoryImage(42);

    expect(content.type, ClipboardContentType.image);
    expect(content.value, '图片加载失败');
    expect(content.imageBytes, isNull);

    provider.dispose();
  });

  test('cloud text can be applied to local clipboard', () async {
    late Message outbound;
    final coordinator = AppCoordinator(
      backend: _FakeBackend(
        onHandle: (message) async {
          outbound = message;
          return [
            Message(
              domain: MessageDomains.clipboard,
              action: ClipboardActions.localUpdated,
              payload: {'content_type': 'text', 'value': 'from cloud'},
            ),
          ];
        },
      ),
    );
    final provider = ClipboardTextProvider(coordinator: coordinator);
    provider.handleMessage(
      Message(
        domain: MessageDomains.clipboard,
        action: ClipboardActions.cloudUpdated,
        payload: const {
          'content_hash': 'abc123',
          'content_type': 'text',
          'value': 'from cloud',
        },
      ),
    );

    expect(provider.canApplyCloudToLocal, isTrue);
    await provider.requestApplyCloudToLocal();

    expect(outbound.action, ClipboardActions.applyCloudToLocal);
    expect(outbound.payload, {'content_hash': 'abc123'});
    expect(provider.local.value, 'from cloud');

    provider.dispose();
  });
}

class _FakeBackend implements MessageBackend {
  const _FakeBackend({required this.onHandle});

  final Future<List<Message>> Function(Message message) onHandle;

  @override
  Stream<Message> get messageStream => const Stream.empty();

  @override
  Future<List<Message>> handle(Message message) => onHandle(message);

  @override
  Future<List<Message>> start() async => const [];

  @override
  Future<void> stop() async {}

  @override
  Future<void> dispose() async {}
}
