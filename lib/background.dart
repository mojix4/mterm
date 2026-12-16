// Android: keeps SSH sessions and port forwards alive in the background with a
// foreground service and a persistent notification ("N SSH sessions active",
// Disconnect action). Also delivers mapped volume-key presses to the terminal.
// No-op on other platforms.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'privacy.dart';
import 'session.dart';

class Background {
  Background._();
  static final Background i = Background._();
  static const channel = MethodChannel('mterm/background');

  /// Volume key presses ('up' / 'down') while [setVolumeKeys] is on.
  void Function(String key)? onVolume;

  bool _running = false;
  int _count = 0;
  bool _started = false;

  /// Last state sent, for tests.
  @visibleForTesting
  bool get running => _running;

  bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  void start() {
    if (_started) return;
    _started = true;
    Sessions.i.addListener(sync);
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'disconnectAll':
          for (final s in List.of(Sessions.i.list)) {
            Sessions.i.close(s);
          }
        case 'volume':
          onVolume?.call('${call.arguments}');
      }
      return null;
    });
  }

  /// Starts / updates / stops the service to match the live sessions.
  Future<void> sync() async {
    if (!_android) return;
    final live = Sessions.i.list.where((s) => s.keepsAlive).toList();
    if (live.isEmpty) {
      if (!_running) return;
      _running = false;
      _count = 0;
      await _call('stop');
      return;
    }
    if (_running && _count == live.length) return;
    _running = true;
    _count = live.length;
    final names = live.map((s) => hostTitle(s.host)).join(', ');
    await _call('start', {'count': live.length, 'text': names});
  }

  Future<void> setVolumeKeys(bool on) => _android ? _call('volumeKeys', on) : Future.value();

  Future<void> _call(String m, [Object? args]) async {
    try {
      await channel.invokeMethod(m, args);
    } on MissingPluginException {
      // tests / platforms without the native side
    } on PlatformException catch (e) {
      debugPrint('background $m failed: $e');
    }
  }
}
