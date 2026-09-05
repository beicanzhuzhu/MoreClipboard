import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/backend/android_settings_bridge.dart';
import '../providers/settings_provider.dart';

class SettingPage extends StatefulWidget {
  const SettingPage({super.key});

  @override
  State<StatefulWidget> createState() => _SettingPageState();
}

class _SettingPageState extends State<SettingPage> {
  final _apiController = TextEditingController(
    text: 'http://127.0.0.1:3100/api/v1',
  );
  final _apiFocus = FocusNode();
  AndroidSettingsSnapshot? _settings;
  bool _loading = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<SettingsProvider>().requestStatus();
    });
    if (Platform.isAndroid) _load();
  }

  @override
  void dispose() {
    _apiController.dispose();
    _apiFocus.dispose();
    super.dispose();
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

  Future<void> _setUseIslandNotificationEnabled(bool enabled) async {
    setState(() => _saving = true);
    try {
      await AndroidSettingsBridge.setUseIslandNotificationEnabled(enabled);
      await _load();
    } on PlatformException catch (error) {
      if (mounted) _showError(error.message ?? error.code);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveBaseUrl(SettingsProvider sync) async {
    final baseUrl = _apiController.text.trim();
    if (baseUrl.isEmpty) {
      _showError('后端 API 地址不能为空');
      return;
    }
    await sync.setBaseUrl(baseUrl);
    if (mounted) _apiFocus.unfocus();
  }

  void _showError(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SettingsProvider>();
    if (!_apiFocus.hasFocus && _apiController.text != sync.baseUrl) {
      _apiController.text = sync.baseUrl;
    }
    final children = <Widget>[
      _SectionLabel(label: '通用设置'),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                controller: _apiController,
                focusNode: _apiFocus,
                keyboardType: TextInputType.url,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _saveBaseUrl(sync),
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: '后端 API 地址',
                ),
              ),
            ),
            const SizedBox(width: 12),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: FilledButton.icon(
                onPressed: sync.saving ? null : () => _saveBaseUrl(sync),
                icon: const Icon(Icons.save),
                label: Text(sync.saving ? '保存中' : '保存'),
              ),
            ),
          ],
        ),
      ),
      SwitchListTile(
        secondary: const Icon(Icons.download),
        title: const Text('云端更新直接同步到本地'),
        subtitle: const Text('收到云端剪切板更新后自动写入本机剪切板'),
        value: sync.syncCloudToLocalEnabled,
        onChanged: sync.saving ? null : sync.setSyncCloudToLocalEnabled,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.upload),
        title: const Text('本地剪切板立刻同步到云端'),
        subtitle: const Text('本机剪切板变化后自动上传到当前账号'),
        value: sync.syncLocalToCloudEnabled,
        onChanged: sync.saving ? null : sync.setSyncLocalToCloudEnabled,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.notifications_active),
        title: const Text('云端更新时通知'),
        subtitle: const Text('收到云端剪切板更新后显示系统通知'),
        value: sync.notifyCloudUpdatesEnabled,
        onChanged: sync.saving ? null : sync.setNotifyCloudUpdatesEnabled,
      ),
    ];

    if (!Platform.isAndroid) {
      return RefreshIndicator(
        onRefresh: sync.requestStatus,
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: children,
        ),
      );
    }

    final android = _settings;
    if (android == null) {
      return const Center(child: CircularProgressIndicator());
    }

    final ready = android.moduleActive && android.sharedPreferencesReady;
    final framework = [
      android.frameworkName,
      android.frameworkVersion,
    ].whereType<String>().where((value) => value.isNotEmpty).join(' ');
    children.addAll([
      const Divider(height: 32),
      _SectionLabel(label: 'Android 专有'),
      ListTile(
        leading: Icon(
          android.moduleActive ? Icons.check_circle : Icons.error_outline,
          color: android.moduleActive
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context).colorScheme.error,
        ),
        title: Text(android.moduleActive ? 'LSPosed 模块已激活' : 'LSPosed 模块未激活'),
        subtitle: Text(
          android.moduleActive
              ? '${framework.isEmpty ? 'API 102' : framework} · '
                    '系统作用域${android.systemScopeEnabled ? '已启用' : '未启用'}'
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
        value: android.hookEnabled,
        onChanged: ready && !_saving ? _setHookEnabled : null,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.sync),
        title: const Text('后台服务'),
        subtitle: Text(_backgroundServiceStatus(android)),
        value: android.backgroundEnabled,
        onChanged: _saving ? null : _setBackgroundEnabled,
      ),
      SwitchListTile(
        secondary: const Icon(Icons.new_releases),
        title: const Text('使用超级岛通知'),
        subtitle: const Text('云端更新通知使用 HyperOS Island 展示'),
        value: android.useIslandNotificationEnabled,
        onChanged: _saving ? null : _setUseIslandNotificationEnabled,
      ),
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 20, 16, 8),
        child: Text('启用顺序：在 LSPosed 启用模块与 Android 系统作用域，重启手机，再开启后台剪切板访问。'),
      ),
    ]);

    return RefreshIndicator(
      onRefresh: () async {
        await sync.requestStatus();
        await _load();
      },
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: children,
      ),
    );
  }

  String _backgroundServiceStatus(AndroidSettingsSnapshot android) {
    if (!android.backgroundEnabled) return '已关闭，不监听剪切板和云端事件';
    if (android.backgroundListening) return '正在监听本机剪切板和云端事件';
    return '已启用，当前未运行；打开应用后会重新开始监听';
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
