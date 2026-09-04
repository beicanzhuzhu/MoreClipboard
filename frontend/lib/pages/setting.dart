import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/backend/android_settings_bridge.dart';

class SettingPage extends StatefulWidget {
  const SettingPage({super.key});

  @override
  State<StatefulWidget> createState() => _SettingPageState();
}

class _SettingPageState extends State<SettingPage> {
  AndroidSettingsSnapshot? _settings;
  bool _loading = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid) _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final settings = await AndroidSettingsBridge.load();
      if (mounted) setState(() => _settings = settings);
    } on PlatformException catch (error) {
      if (mounted) _showError(error.message ?? error.code);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setHookEnabled(bool enabled) async {
    setState(() => _saving = true);
    try {
      await AndroidSettingsBridge.setLsposedClipboardEnabled(enabled);
      await _load();
    } on PlatformException catch (error) {
      if (mounted) _showError(error.message ?? error.code);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _setBackgroundEnabled(bool enabled) async {
    setState(() => _saving = true);
    try {
      await AndroidSettingsBridge.setBackgroundSyncEnabled(enabled);
      await _load();
    } on PlatformException catch (error) {
      if (mounted) _showError(error.message ?? error.code);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isAndroid) {
      return const Center(child: Text('LSPosed 设置仅在 Android 上可用'));
    }

    final settings = _settings;
    if (settings == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final ready = settings.moduleActive && settings.sharedPreferencesReady;
    final framework = [
      settings.frameworkName,
      settings.frameworkVersion,
    ].whereType<String>().where((value) => value.isNotEmpty).join(' ');
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          _SectionLabel(label: 'LSPosed 模块'),
          ListTile(
            leading: Icon(
              settings.moduleActive ? Icons.check_circle : Icons.error_outline,
              color: settings.moduleActive
                  ? Theme.of(context).colorScheme.primary
                  : Theme.of(context).colorScheme.error,
            ),
            title: Text(settings.moduleActive ? '模块已激活' : '模块未激活'),
            subtitle: Text(
              settings.moduleActive
                  ? '${framework.isEmpty ? 'API 102' : framework} · '
                        '系统作用域${settings.systemScopeEnabled ? '已启用' : '未启用'}'
                  : '在 LSPosed 中启用模块，并勾选 Android 系统作用域',
            ),
            trailing: IconButton(
              tooltip: '刷新状态',
              onPressed: _loading ? null : _load,
              icon: _loading
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.content_paste_go),
            title: const Text('后台剪切板访问'),
            subtitle: const Text('API 102 Remote Preferences · 仅放行已校验 UID'),
            value: settings.hookEnabled,
            onChanged: ready && !_saving ? _setHookEnabled : null,
          ),
          const Divider(height: 32),
          _SectionLabel(label: '后台服务'),
          SwitchListTile(
            secondary: const Icon(Icons.sync),
            title: const Text('持续同步'),
            subtitle: const Text('保持通知、剪切板监听和云端连接'),
            value: settings.backgroundEnabled,
            onChanged: _saving ? null : _setBackgroundEnabled,
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 20, 16, 8),
            child: Text('启用顺序：在 LSPosed 启用模块与 Android 系统作用域，重启手机，再开启后台剪切板访问。'),
          ),
        ],
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Text(
        label,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
