// Regressions found while dogfooding v1.0.21 (real 3x-ui install through
// MTerm on a sandbox server). Run without a server.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/background.dart';
import 'package:mterm/models.dart';
import 'package:mterm/session.dart';
import 'package:mterm/store.dart';

import 'support.dart';

Future<bool> trust(String a, String b, String? c) async => true;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(installMocks);
  setUp(freshStore);
  tearDown(() {
    for (final s in List.of(Sessions.i.list)) {
      Sessions.i.close(s);
    }
  });

  test('a dropped session is never seen closed without its planned reconnect (keep-alive service stays up)', () {
    Store.i.settings.autoReconnect = true;
    final s = Sessions.i.open(Host(id: 'a', label: 'a', host: '203.0.113.7', user: 'root'));
    s.debugConnected(trust);
    final seen = <bool>[];
    s.addListener(() => seen.add(s.keepsAlive));
    s.debugDropped();
    expect(s.status, SessStatus.closed);
    expect(s.autoReconnectIn, 2);
    expect(seen, isNotEmpty);
    expect(seen, everyElement(isTrue), reason: 'listeners saw: $seen');
    // a typed exit: not kept alive
    final x = Sessions.i.open(Host(id: 'x', label: 'x', host: '203.0.113.9', user: 'root'));
    x.debugConnected(trust);
    final seenX = <bool>[];
    x.addListener(() => seenX.add(x.keepsAlive));
    x.debugDropped(clean: true);
    expect(x.keepsAlive, isFalse);
    expect(seenX.last, isFalse);
  });

  test('Android background service: no stop/start flap while a dropped session waits to reconnect', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    Store.i.settings.autoReconnect = true;
    final calls = <String>[];
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(Background.channel, (c) async {
      calls.add(c.method);
      return null;
    });
    addTearDown(() => m.setMockMethodCallHandler(Background.channel, null));
    Background.i.start();
    final s = Sessions.i.open(Host(id: 'b', label: 'b', host: '203.0.113.8', user: 'root'));
    s.debugConnected(trust);
    await Background.i.sync();
    await Future<void>.delayed(Duration.zero);
    expect(Background.i.running, isTrue);
    calls.clear();
    s.debugDropped();
    await Future<void>.delayed(Duration.zero);
    expect(calls, isNot(contains('stop')), reason: '$calls');
    expect(Background.i.running, isTrue);
    Sessions.i.close(s);
    await Future<void>.delayed(Duration.zero);
    expect(calls.last, 'stop');
  });
}
