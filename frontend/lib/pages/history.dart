import 'dart:typed_data';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/clipboard_history_record.dart';
import '../providers/clipboart_data.dart';
import '../widgets/common.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  static const int _pageSize = 30;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      context.read<ClipboardTextProvider>().requestHistory(limit: _pageSize);
    });
  }

  @override
  Widget build(BuildContext context) {
    final isLoading = context.select<ClipboardTextProvider, bool>(
      (provider) => provider.isHistoryLoading,
    );
    final history = context
        .select<ClipboardTextProvider, List<ClipboardHistoryRecord>>(
          (provider) => provider.history,
        );
    final historyError = context.select<ClipboardTextProvider, String?>(
      (provider) => provider.historyError,
    );
    final provider = context.read<ClipboardTextProvider>();

    return Scaffold(
      appBar: AppBar(title: const Text('History')),
      body: RefreshIndicator(
        onRefresh: () => provider.requestHistory(limit: _pageSize),
        child: isLoading && history.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : historyError != null && history.isEmpty
            ? _HistoryErrorState(
                message: historyError,
                onRetry: () => provider.requestHistory(limit: _pageSize),
              )
            : ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: history.length + (historyError == null ? 0 : 1),
                itemBuilder: (context, index) {
                  if (historyError != null && index == 0) {
                    return _HistoryErrorBanner(message: historyError);
                  }
                  final recordIndex = historyError == null ? index : index - 1;
                  final record = history[recordIndex];
                  return _HistoryCard(key: ValueKey(record.id), record: record);
                },
                separatorBuilder: (context, index) =>
                    const SizedBox(height: 12),
              ),
      ),
    );
  }
}

class _HistoryErrorState extends StatelessWidget {
  const _HistoryErrorState({required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        _HistoryErrorBanner(message: message),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh),
            label: const Text('重试'),
          ),
        ),
      ],
    );
  }
}

class _HistoryErrorBanner extends StatelessWidget {
  const _HistoryErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.error;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: color.withValues(alpha: 0.4)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(message, style: TextStyle(color: color)),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({super.key, required this.record});

  final ClipboardHistoryRecord record;

  @override
  Widget build(BuildContext context) {
    final createdAt = DateTime.fromMillisecondsSinceEpoch(record.createdAt);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey.shade400),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            height: 170,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.grey.shade100,
              border: Border.all(color: Colors.grey.shade300),
              borderRadius: BorderRadius.circular(12),
            ),
            child: _HistoryContent(record: record),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  _formatDate(createdAt),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  softWrap: false,
                ),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: record.contentHash.isEmpty
                    ? null
                    : () => _syncRecordToLocal(context),
                child: const Text('同步到本地'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _formatDate(DateTime value) {
    final local = value.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Future<void> _syncRecordToLocal(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<ClipboardTextProvider>().requestApplyCloudToLocal(
        contentHash: record.contentHash,
      );
      if (!context.mounted) {
        return;
      }
      messenger.showSnackBar(const SnackBar(content: Text('已同步到本地剪切板')));
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      messenger.showSnackBar(
        SnackBar(content: Text('同步到本地失败: ${error.toString()}')),
      );
    }
  }
}

class _HistoryContent extends StatelessWidget {
  const _HistoryContent({required this.record});

  final ClipboardHistoryRecord record;

  @override
  Widget build(BuildContext context) {
    return switch (record.contentType) {
      'text' => _ConstrainedTextBox(record: record),
      'image' => _ImageHistoryBox(record: record),
      'file' => _FileHistoryBox(record: record),
      'binary' => _BinaryHistoryBox(record: record),
      _ => const Text('暂无内容'),
    };
  }
}

class _ConstrainedTextBox extends StatelessWidget {
  const _ConstrainedTextBox({required this.record});

  final ClipboardHistoryRecord record;
  static const int _previewCharLimit = 4000;

  Future<String> _loadText() async {
    final inline = record.content;
    if (inline != null) {
      return _truncateText(inline);
    }
    final path = record.objectPath;
    if (path == null) {
      return '';
    }
    final text = await _HistoryPreviewCache.loadText(path);
    return _truncateText(text);
  }

  String _truncateText(String text) {
    if (text.length <= _previewCharLimit) {
      return text;
    }
    return '${text.substring(0, _previewCharLimit)}\n\n...';
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: _loadText(),
      builder: (context, snapshot) {
        final text = snapshot.data ?? '';
        return ScrollText(text);
      },
    );
  }
}

class _ImageHistoryBox extends StatelessWidget {
  const _ImageHistoryBox({required this.record});

  final ClipboardHistoryRecord record;

  @override
  Widget build(BuildContext context) {
    final path = record.thumbnailPath ?? record.objectPath;
    final future = path == null || path.isEmpty
        ? _loadRemoteThumbnail(context)
        : _HistoryPreviewCache.loadBytes(path);
    return FutureBuilder<Uint8List>(
      future: future,
      builder: (context, snapshot) {
        final imageBytes = snapshot.data;
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (imageBytes == null || imageBytes.isEmpty) {
          return const Center(child: Text('图片缩略图加载失败'));
        }
        return InkWell(
          onTap: () => _showFullImage(context),
          child: Center(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 140),
                child: Image.memory(
                  imageBytes,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.low,
                  errorBuilder: (context, error, stackTrace) =>
                      const Text('图片解码失败'),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<Uint8List> _loadRemoteThumbnail(BuildContext context) async {
    final content = await context
        .read<ClipboardTextProvider>()
        .requestHistoryImage(record.id);
    return content.imageBytes ?? Uint8List(0);
  }

  Future<void> _showFullImage(BuildContext context) async {
    final content = await context
        .read<ClipboardTextProvider>()
        .requestHistoryImage(record.id);
    if (!context.mounted) {
      return;
    }
    final imageBytes = content.imageBytes;
    await showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: imageBytes == null || imageBytes.isEmpty
              ? const Text('原图加载失败')
              : InteractiveViewer(
                  child: Image.memory(imageBytes, fit: BoxFit.contain),
                ),
        ),
      ),
    );
  }
}

class _HistoryPreviewCache {
  static final Map<String, Future<String>> _textFutures = {};
  static final Map<String, Future<Uint8List>> _byteFutures = {};

  static Future<String> loadText(String path) {
    return _textFutures.putIfAbsent(path, () => File(path).readAsString());
  }

  static Future<Uint8List> loadBytes(String path) {
    return _byteFutures.putIfAbsent(path, () => File(path).readAsBytes());
  }
}

class _FileHistoryBox extends StatelessWidget {
  const _FileHistoryBox({required this.record});

  final ClipboardHistoryRecord record;

  @override
  Widget build(BuildContext context) {
    final lines = (record.content ?? '')
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .toList(growable: false);

    return Column(
      children: lines.map((line) => _HistoryFileCard(pathText: line)).toList(),
    );
  }
}

class _HistoryFileCard extends StatelessWidget {
  const _HistoryFileCard({required this.pathText});

  final String pathText;

  @override
  Widget build(BuildContext context) {
    final file = File(pathText);
    final name = pathText.split('/').last;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.grey.shade100,
        borderRadius: BorderRadius.circular(8),
      ),
      child: FutureBuilder<FileStat>(
        future: file.stat(),
        builder: (context, snapshot) {
          final size = snapshot.hasData
              ? formatBytes(snapshot.data!.size)
              : '未知大小';

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: Theme.of(context).textTheme.titleSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
              const SizedBox(height: 4),
              Text(
                pathText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
              const SizedBox(height: 4),
              Text(
                size,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
            ],
          );
        },
      ),
    );
  }
}

class _BinaryHistoryBox extends StatelessWidget {
  const _BinaryHistoryBox({required this.record});

  final ClipboardHistoryRecord record;

  @override
  Widget build(BuildContext context) {
    return Text(
      record.content ?? record.objectPath ?? 'binary data',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      softWrap: false,
    );
  }
}
