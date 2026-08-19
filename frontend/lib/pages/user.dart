import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/auth_provider.dart';

class UserPage extends StatefulWidget {
  const UserPage({super.key});

  @override
  State<StatefulWidget> createState() => _UserPageState();
}

class _UserPageState extends State<UserPage> {
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _baseUrlController = TextEditingController(
    text: 'http://127.0.0.1:3100/api/v1',
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final baseUrl = context.read<AuthProvider>().baseUrl;
    if (_baseUrlController.text != baseUrl) {
      _baseUrlController.text = baseUrl;
    }
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _baseUrlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthProvider>();
    final currentName = auth.username;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _StatusCard(
            authenticated: auth.authenticated,
            username: currentName,
            baseUrl: auth.baseUrl,
            message: auth.message,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _baseUrlController,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              labelText: '后端 API 地址',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _usernameController,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              labelText: '用户名',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _passwordController,
            obscureText: true,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              labelText: '密码',
            ),
          ),
          const SizedBox(height: 12),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: auth.busy ? null : () => _login(context),
                  child: Text(auth.busy ? '处理中' : '登录'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton(
                  onPressed: auth.busy ? null : () => _register(context),
                  child: const Text('注册'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: auth.busy || !auth.authenticated
                ? null
                : () => context.read<AuthProvider>().logout(),
            child: const Text('退出登录'),
          ),
        ],
      ),
    );
  }

  void _login(BuildContext context) {
    context.read<AuthProvider>().login(
      username: _usernameController.text.trim(),
      password: _passwordController.text,
      baseUrl: _baseUrlController.text.trim(),
    );
  }

  void _register(BuildContext context) {
    context.read<AuthProvider>().register(
      username: _usernameController.text.trim(),
      password: _passwordController.text,
      baseUrl: _baseUrlController.text.trim(),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.authenticated,
    required this.username,
    required this.baseUrl,
    required this.message,
  });

  final bool authenticated;
  final String? username;
  final String baseUrl;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final color = authenticated ? Colors.green : Colors.grey;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            authenticated ? '已登录 ${username ?? ''}' : '未登录',
            style: TextStyle(color: color, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 6),
          Text(baseUrl, maxLines: 1, overflow: TextOverflow.ellipsis),
          if (message != null && message!.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(message!),
          ],
        ],
      ),
    );
  }
}
