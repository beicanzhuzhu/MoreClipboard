class ClipboardHistoryRecord {
  ClipboardHistoryRecord({
    required this.id,
    required this.contentHash,
    required this.contentType,
    required this.storageKind,
    required this.createdAt,
    this.content,
    this.objectPath,
    this.thumbnailPath,
  });

  final int id;
  final String contentHash;
  final String contentType;
  final String storageKind;
  final int createdAt;
  final String? content;
  final String? objectPath;
  final String? thumbnailPath;

  bool get isInline => storageKind == 'inline';

  factory ClipboardHistoryRecord.fromJson(Map<String, dynamic> json) {
    return ClipboardHistoryRecord(
      id: (json['id'] as num?)?.toInt() ?? 0,
      contentHash: json['content_hash'] as String? ?? '',
      contentType: json['content_type'] as String? ?? 'empty',
      storageKind: json['storage_kind'] as String? ?? 'inline',
      createdAt: (json['created_at'] as num?)?.toInt() ?? 0,
      content: json['content'] as String?,
      objectPath: json['object_path'] as String?,
      thumbnailPath: json['thumbnail_path'] as String?,
    );
  }
}
