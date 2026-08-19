part of 'android_http_backend.dart';

class _BackendMessages {
  static Message authUpdated(Map<String, dynamic> payload) {
    return Message(
      domain: MessageDomains.auth,
      action: AuthActions.authUpdated,
      payload: payload,
    );
  }

  static Message localUpdatedPayload(Map<String, dynamic> payload) {
    return Message(
      domain: MessageDomains.clipboard,
      action: ClipboardActions.localUpdated,
      payload: payload,
    );
  }

  static Message localUpdated(String value) {
    return localUpdatedPayload({'content_type': 'text', 'value': value});
  }

  static Message cloudUpdatedPayload(Map<String, dynamic> payload) {
    return Message(
      domain: MessageDomains.clipboard,
      action: ClipboardActions.cloudUpdated,
      payload: payload,
    );
  }

  static Message cloudUpdatedText(String value) {
    return cloudUpdatedPayload({'content_type': 'text', 'value': value});
  }

  static Message cloudUpdatedPayloadWithBinary(
    Map<String, dynamic> payload,
    Uint8List binaryData,
  ) {
    return Message(
      domain: MessageDomains.clipboard,
      action: ClipboardActions.cloudUpdated,
      payload: payload,
      binaryData: binaryData,
    );
  }

  static Message historyUpdated(Map<String, dynamic> payload) {
    return Message(
      domain: MessageDomains.clipboard,
      action: ClipboardActions.historyUpdated,
      payload: payload,
    );
  }

  static Message historyUnavailable(String message) {
    return historyUpdated({'records': const [], 'error': message});
  }

  static Message historyImageLoaded(
    Map<String, dynamic> payload,
    Uint8List binaryData,
  ) {
    return Message(
      domain: MessageDomains.clipboard,
      action: ClipboardActions.historyImageLoaded,
      payload: payload,
      binaryData: binaryData,
    );
  }

  static Message historyImageUnavailable(int id, String message) {
    return Message(
      domain: MessageDomains.clipboard,
      action: ClipboardActions.historyImageLoaded,
      payload: {'id': id, 'content_type': 'image', 'value': message, 'size': 0},
    );
  }

  static Message socialUpdated(Map<String, dynamic> payload) {
    return Message(
      domain: MessageDomains.social,
      action: SocialActions.socialUpdated,
      payload: payload,
    );
  }

  static Message error(String message) {
    return Message(
      domain: MessageDomains.connection,
      action: ConnectionActions.error,
      payload: {'message': message},
    );
  }
}
