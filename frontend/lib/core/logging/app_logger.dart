import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

class AppLogger {
  static void debug(String message, {String name = 'more_clipboard'}) {
    developer.log(message, name: name);
    if (kDebugMode) {
      debugPrint('[$name] $message');
    }
  }

  static void error(
    String message, {
    String name = 'more_clipboard',
    Object? error,
    StackTrace? stackTrace,
  }) {
    developer.log(
      message,
      name: name,
      error: error,
      stackTrace: stackTrace,
      level: 1000,
    );
    if (kDebugMode) {
      debugPrint('[$name][ERROR] $message');
      if (error != null) {
        debugPrint('[$name][ERROR] $error');
      }
      if (stackTrace != null) {
        debugPrint('$stackTrace');
      }
    }
  }
}
