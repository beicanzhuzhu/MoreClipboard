import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'core/backend/android_native_backend.dart';
import 'core/backend/message_backend.dart';
import 'core/backend/socket_message_backend.dart';
import 'core/coordinator/coordinator.dart';
import 'pages/main_page.dart';
import 'providers/auth_provider.dart';
import 'providers/clipboart_data.dart';
import 'providers/connection_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/social_provider.dart';

void main() {
  final isAndroid = Platform.isAndroid;
  final MessageBackend backend = isAndroid
      ? AndroidNativeBackend()
      : SocketMessageBackend(host: '127.0.0.1', port: 9001);
  final coordinator = AppCoordinator(backend: backend);
  final connectionProvider = ConnectionProvider(coordinator: coordinator);

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ConnectionProvider>.value(
          value: connectionProvider,
        ),
        Provider<AppCoordinator>.value(value: coordinator),
        ChangeNotifierProvider<ClipboardTextProvider>(
          create: (context) => ClipboardTextProvider(coordinator: coordinator),
        ),
        ChangeNotifierProvider<AuthProvider>(
          create: (context) => AuthProvider(coordinator: coordinator),
        ),
        ChangeNotifierProvider<SocialProvider>(
          create: (context) => SocialProvider(coordinator: coordinator),
        ),
        ChangeNotifierProvider<SettingsProvider>(
          lazy: false,
          create: (context) => SettingsProvider(coordinator: coordinator),
        ),
      ],
      child: const MyApp(),
    ),
  );
}

class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  bool _hasStartedCoordinator = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_hasStartedCoordinator) {
      return;
    }

    _hasStartedCoordinator = true;
    context.read<AppCoordinator>().start();
  }

  @override
  void dispose() {
    context.read<AppCoordinator>().stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(home: MainPage());
  }
}
