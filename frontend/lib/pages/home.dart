import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../core/coordinator/coordinator.dart';
import '../models/clipboard_content.dart';
import 'history.dart';
import '../providers/clipboart_data.dart';
import '../providers/connection_provider.dart';
import '../widgets/common.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final connectionProvider = context.watch<ConnectionProvider>();
    final cloud = context.select<ClipboardTextProvider, ClipboardContent>(
      (provider) => provider.cloude,
    );
    final local = context.select<ClipboardTextProvider, ClipboardContent>(
      (provider) => provider.local,
    );
    final canApplyCloudToLocal = context.select<ClipboardTextProvider, bool>(
      (provider) => provider.canApplyCloudToLocal,
    );
    final clipboardProvider = context.read<ClipboardTextProvider>();
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ConnectionBanner(provider: connectionProvider),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              onPressed: () {
                Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const HistoryPage()));
              },
              icon: const Icon(Icons.history),
              label: const Text('History'),
            ),
          ),
          const SizedBox(height: 16),
          _ReadonlyBox(title: '云端', content: cloud),
          Row(
            children: [
              _ActionButton(
                label: '同步云端剪切板',
                onPressed: clipboardProvider.requestSyncCloud,
              ),
              const SizedBox(width: 12),
              _ActionButton(
                label: '云端同步到本地',
                onPressed: canApplyCloudToLocal
                    ? () => _applyCloudToLocal(context)
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 12),
          _ReadonlyBox(title: '本地', content: local),
          const SizedBox(height: 12),
          Row(
            children: [
              _ActionButton(
                label: '同步本地剪切板',
                onPressed: clipboardProvider.requestSyncLocal,
              ),
              const SizedBox(width: 12),
              _ActionButton(
                label: '上传本地剪切板到云端',
                onPressed: clipboardProvider.requestUploadLocalToCloud,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _applyCloudToLocal(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await context.read<ClipboardTextProvider>().requestApplyCloudToLocal();
      if (!context.mounted) {
        return;
      }
      messenger.showSnackBar(const SnackBar(content: Text('已写入本地剪切板')));
    } catch (error) {
      if (!context.mounted) {
        return;
      }
      messenger.showSnackBar(SnackBar(content: Text(error.toString())));
    }
  }
}

class _ActionButton extends StatelessWidget {
  const _ActionButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: ElevatedButton(onPressed: onPressed, child: Text(label)),
    );
  }
}

class _ConnectionBanner extends StatelessWidget {
  const _ConnectionBanner({required this.provider});

  final ConnectionProvider provider;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (provider.status) {
      ConnectionStatus.disconnected => ('未连接', Colors.grey),
      ConnectionStatus.connecting => ('连接中', Colors.blue),
      ConnectionStatus.connected => ('已连接', Colors.green),
      ConnectionStatus.reconnecting => ('重连中', Colors.orange),
      ConnectionStatus.error => ('连接错误', Colors.red),
    };

    final detail = provider.errorMessage;
    final canReconnect =
        provider.status == ConnectionStatus.disconnected ||
        provider.status == ConnectionStatus.error;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              detail == null ? label : '$label: $detail',
              style: TextStyle(color: color),
            ),
          ),
          if (canReconnect) ...[
            const SizedBox(width: 12),
            SizedBox(
              height: 32,
              child: ElevatedButton(
                onPressed: () async {
                  try {
                    await context.read<AppCoordinator>().reconnect();
                  } catch (_) {}
                },
                child: const Text('重连'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ReadonlyBox extends StatelessWidget {
  const _ReadonlyBox({required this.title, required this.content});

  static const double _maxContentHeight = 180;

  final String title;
  final ClipboardContent content;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.grey),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxHeight: _ReadonlyBox._maxContentHeight,
            ),
            child: _ClipboardContentView(content: content),
          ),
        ],
      ),
    );
  }
}

class _ClipboardContentView extends StatelessWidget {
  const _ClipboardContentView({required this.content});

  final ClipboardContent content;

  @override
  Widget build(BuildContext context) {
    return switch (content.type) {
      ClipboardContentType.text => ScrollText(content.value),
      ClipboardContentType.image => SingleChildScrollView(
        child: _ImageClipboardView(content: content),
      ),
      ClipboardContentType.file => ListView.separated(
        shrinkWrap: true,
        itemCount: content.uris.length,
        itemBuilder: (context, index) {
          return _FileCard(uriText: content.uris[index]);
        },
        separatorBuilder: (context, index) => const SizedBox(height: 8),
      ),
      ClipboardContentType.binary => ScrollText(content.value),
      ClipboardContentType.empty => const ScrollText('暂无内容'),
    };
  }
}

class _ImageClipboardView extends StatefulWidget {
  const _ImageClipboardView({required this.content});

  final ClipboardContent content;

  @override
  State<_ImageClipboardView> createState() => _ImageClipboardViewState();
}

class _ImageClipboardViewState extends State<_ImageClipboardView> {
  static const int _previewThresholdBytes = 2 * 1024 * 1024;
  bool _showPreview = false;

  @override
  Widget build(BuildContext context) {
    final content = widget.content;
    final estimatedBytes = content.estimatedBinaryBytes;
    final shouldLazyLoad =
        estimatedBytes != null && estimatedBytes > _previewThresholdBytes;
    final canRenderPreview = !shouldLazyLoad || _showPreview;
    final imageBytes = canRenderPreview ? content.imageBytes : null;

    if (imageBytes == null || imageBytes.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ScrollText(content.value),
          if (shouldLazyLoad) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () {
                setState(() {
                  _showPreview = true;
                });
              },
              child: const Text('加载图片预览'),
            ),
          ],
        ],
      );
    }

    final previewWidth =
        (MediaQuery.sizeOf(context).width *
                MediaQuery.devicePixelRatioOf(context) *
                0.8)
            .round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 220),
            child: Image.memory(
              imageBytes,
              fit: BoxFit.contain,
              cacheWidth: previewWidth.clamp(256, 1600),
              filterQuality: FilterQuality.low,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) {
                return ScrollText(content.value);
              },
            ),
          ),
        ),
        const SizedBox(height: 8),
        const Text('image'),
        Text(formatBytes(estimatedBytes ?? imageBytes.length)),
        if (shouldLazyLoad) ...[
          const SizedBox(height: 8),
          TextButton(
            onPressed: () {
              setState(() {
                _showPreview = false;
              });
            },
            child: const Text('收起预览'),
          ),
        ],
      ],
    );
  }
}

class _FileCard extends StatelessWidget {
  const _FileCard({required this.uriText});

  final String uriText;

  @override
  Widget build(BuildContext context) {
    final uri = Uri.tryParse(uriText);
    final path = uri?.scheme == 'file' ? uri!.toFilePath() : uriText;
    final fileName = uri?.pathSegments.isNotEmpty == true
        ? uri!.pathSegments.last
        : path.split(Platform.pathSeparator).last;

    return FutureBuilder<FileStat>(
      future: FileStat.stat(path),
      builder: (context, snapshot) {
        final fileSize = snapshot.hasData
            ? formatBytes(snapshot.data!.size)
            : '读取中';

        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.grey.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: Colors.grey.shade300),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                fileName.isEmpty ? uriText : fileName,
                style: const TextStyle(fontWeight: FontWeight.w600),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
              const SizedBox(height: 4),
              Text(
                path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
              const SizedBox(height: 4),
              Text(
                '大小: $fileSize',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
            ],
          ),
        );
      },
    );
  }
}
