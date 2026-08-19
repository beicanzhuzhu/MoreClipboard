part of 'android_http_backend.dart';

class _CloudSession {
  _CloudSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.user,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final _CloudUser user;

  bool get needsRefresh {
    return expiresAt.isBefore(
      DateTime.now().add(const Duration(seconds: _tokenRefreshSkewSeconds)),
    );
  }

  factory _CloudSession.fromJson(Map<String, dynamic> json) {
    final expiresIn = (json['expires_in'] as num?)?.toInt() ?? 0;
    return _CloudSession(
      accessToken: json['access_token'] as String? ?? '',
      refreshToken: json['refresh_token'] as String? ?? '',
      expiresAt: DateTime.now().add(Duration(seconds: expiresIn)),
      user: _CloudUser.fromJson((json['user'] as Map).cast<String, dynamic>()),
    );
  }

  factory _CloudSession.fromStorageJson(Map<String, dynamic> json) {
    final rawExpiresAt = json['expires_at'] as String?;
    final expiresAt = rawExpiresAt == null
        ? DateTime.now()
        : DateTime.tryParse(rawExpiresAt) ?? DateTime.now();
    return _CloudSession(
      accessToken: json['access_token'] as String? ?? '',
      refreshToken: json['refresh_token'] as String? ?? '',
      expiresAt: expiresAt,
      user: _CloudUser.fromJson((json['user'] as Map).cast<String, dynamic>()),
    );
  }

  Map<String, dynamic> toStorageJson() {
    return {
      'access_token': accessToken,
      'refresh_token': refreshToken,
      'expires_at': expiresAt.toIso8601String(),
      'user': user.toJson(),
    };
  }
}

class _CloudUser {
  _CloudUser({required this.id, required this.username});

  final int id;
  final String username;

  factory _CloudUser.fromJson(Map<String, dynamic> json) {
    return _CloudUser(
      id: (json['id'] as num?)?.toInt() ?? 0,
      username: json['username'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() {
    return {'id': id, 'username': username};
  }
}

class _CloudItem {
  _CloudItem({
    required this.id,
    required this.ownerId,
    required this.contentType,
    required this.createdAt,
    required this.byteSize,
    this.filename,
    this.previewText,
    this.summary,
    this.objectHash,
    this.contentHash,
  });

  final int id;
  final int ownerId;
  final String contentType;
  final String createdAt;
  final int byteSize;
  final String? filename;
  final String? previewText;
  final String? summary;
  final String? objectHash;
  final String? contentHash;

  String get stableHash {
    final value = contentHash?.trim().isNotEmpty == true
        ? contentHash!.trim()
        : objectHash?.trim().isNotEmpty == true
        ? objectHash!.trim()
        : 'item:$id';
    return value;
  }

  factory _CloudItem.fromJson(Map<String, dynamic> json) {
    return _CloudItem(
      id: (json['id'] as num?)?.toInt() ?? 0,
      ownerId: (json['owner_id'] as num?)?.toInt() ?? 0,
      contentType: json['content_type'] as String? ?? 'empty',
      createdAt: json['created_at'] as String? ?? '',
      byteSize: (json['byte_size'] as num?)?.toInt() ?? 0,
      filename: json['filename'] as String?,
      previewText: json['preview_text'] as String?,
      summary: json['summary'] as String?,
      objectHash: json['object_hash'] as String?,
      contentHash: json['content_hash'] as String?,
    );
  }

  Map<String, dynamic> toHistoryRecord() {
    final isInline = contentType == 'text';
    return {
      'id': id,
      'content_hash': stableHash,
      'content_type': contentType,
      'storage_kind': isInline ? 'inline' : 'object',
      'created_at': _parseCreatedAt(createdAt),
      'content': previewText ?? summary ?? filename ?? objectHash,
      'object_path': null,
      'thumbnail_path': null,
    };
  }

  int _parseCreatedAt(String value) {
    final parsed = DateTime.tryParse(value);
    return (parsed ?? DateTime.now()).millisecondsSinceEpoch;
  }
}

class _DownloadedContent {
  const _DownloadedContent({required this.bytes});

  final Uint8List bytes;
}
