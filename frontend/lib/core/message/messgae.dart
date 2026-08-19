import 'dart:typed_data';

class Message {
  Message({
    required this.domain,
    required this.action,
    this.payload = const {},
    this.binaryData,
  });

  final String domain;
  final String action;
  final Map<String, dynamic> payload;
  final Uint8List? binaryData;

  factory Message.fromJson(Map<String, dynamic> json, {Uint8List? binaryData}) {
    return Message(
      domain: json['domain'] as String? ?? '',
      action: json['action'] as String? ?? '',
      payload: (json['payload'] as Map?)?.cast<String, dynamic>() ?? const {},
      binaryData: binaryData,
    );
  }

  Map<String, dynamic> toJson() {
    return {'domain': domain, 'action': action, 'payload': payload};
  }
}
