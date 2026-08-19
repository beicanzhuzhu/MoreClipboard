import 'dart:convert';
import 'dart:typed_data';

enum ClipboardContentType { empty, text, image, file, binary }

class ClipboardContent {
  ClipboardContent({
    required this.type,
    this.id,
    this.contentHash,
    this.filename,
    this.createdAt,
    this.size,
    this.value = '',
    this.dataBase64,
    this.dataBytes,
    this.uris = const [],
  });

  final ClipboardContentType type;
  final int? id;
  final String? contentHash;
  final String? filename;
  final String? createdAt;
  final int? size;
  final String value;
  final String? dataBase64;
  final Uint8List? dataBytes;
  final List<String> uris;
  late final Uint8List? _decodedImageBytes = _decodeImageBytes();

  factory ClipboardContent.fromPayload(
    Map<String, dynamic> payload, {
    Uint8List? binaryData,
  }) {
    final rawType = payload['content_type'] as String?;
    final value = payload['value'] as String? ?? '';
    final dataBase64 = payload['data_base64'] as String?;
    final uris =
        (payload['uris'] as List?)?.whereType<String>().toList(
          growable: false,
        ) ??
        const <String>[];

    return ClipboardContent(
      type: _parseType(rawType),
      id: (payload['id'] as num?)?.toInt(),
      contentHash: payload['content_hash'] as String?,
      filename: payload['filename'] as String?,
      createdAt: payload['created_at'] as String?,
      size: (payload['size'] as num?)?.toInt(),
      value: value,
      dataBase64: dataBase64,
      dataBytes: binaryData,
      uris: uris,
    );
  }

  factory ClipboardContent.text(String value) {
    return ClipboardContent(type: ClipboardContentType.text, value: value);
  }

  factory ClipboardContent.empty() {
    return ClipboardContent(type: ClipboardContentType.empty);
  }

  Uint8List? get imageBytes {
    return _decodedImageBytes;
  }

  int? get estimatedBinaryBytes {
    if (size != null && size! > 0) {
      return size;
    }

    final raw = dataBase64;
    if (raw == null || raw.isEmpty) {
      return null;
    }

    final padding = raw.endsWith('==') ? 2 : (raw.endsWith('=') ? 1 : 0);
    return (raw.length * 3) ~/ 4 - padding;
  }

  static ClipboardContentType _parseType(String? rawType) {
    return switch (rawType) {
      'text' => ClipboardContentType.text,
      'image' => ClipboardContentType.image,
      'file' => ClipboardContentType.file,
      'binary' => ClipboardContentType.binary,
      _ => ClipboardContentType.empty,
    };
  }

  Uint8List? _decodeImageBytes() {
    if (dataBytes != null && dataBytes!.isNotEmpty) {
      return dataBytes;
    }

    final raw = dataBase64;
    if (raw == null || raw.isEmpty) {
      return null;
    }

    try {
      return Uint8List.fromList(const Base64Decoder().convert(raw));
    } catch (_) {
      return null;
    }
  }
}
