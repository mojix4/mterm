// Failed-connect card (reason, hint, details, Retry, Edit server) and the
// desktop copy-on-select / right-click paste setting. Uses
// TargetPlatformVariant so Windows (desktop) and Android (phone) behaviour are
// both checked in this Linux test run.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/connect_errors.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/library_sync.dart';
import 'package:mterm/main.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/common.dart' show hostKeyPrompt;
import 'package:mterm/screens/host_edit_screen.dart';
import 'package:mterm/screens/terminal_screen.dart';
import 'package:mterm/session.dart';
import 'package:mterm/store.dart';
import 'package:xterm/xterm.dart';

import 'support.dart';

final _vScroll = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
final windows = TargetPlatformVariant.only(TargetPlatform.windows);
final android = TargetPlatformVariant.only(TargetPlatform.android);
const desktop = Size(1280, 800);
const phone = Size(360, 700);

Future<void> lang(String code) async {
  Store.i.settings.language = code;
  await Store.i.saveSettings();
}

Future<void> openTerminal(WidgetTester t, TermSession s) async {
  navKey.currentState!.push(MaterialPageRoute(builder: (_) => TerminalScreen(session: s)));
  await t.pumpAndSettle();
}

Future<int> closedPort(WidgetTester t) async => (await t.runAsync(() async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final p = s.port;
      await s.close();
      return p;
    }))!;

SocketException refused() => const SocketException('Connection refused',
    osError: OSError('Connection refused', 111));

/// The errors the card must explain, with the key it shows.
final cases = <(Object, String?)>[
  (refused(), 'errRefused'),
  (ConnectTimeout('tcp'), 'errTimeout'),
  (ConnectTimeout('handshake'), 'errHandshakeTimeout'),
  (ConnectTimeout('auth'), 'errAuthTimeout'),
  (ConnectTimeout('shell'), 'errShellTimeout'),
  (const SocketException("Failed host lookup: 'srv.example.invalid'"), 'errNotFound'),
  (const SocketException('No route to host', osError: OSError('No route to host', 113)), 'errUnreachable'),
  (StateError('something odd happened'), null),
];

Future<void> checkCard(WidgetTester t, TermSession s, S l) async {
  for (final (err, key) in cases) {
    s.debugFail(err);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('conn-error')), findsOneWidget);
    final reason = t.widget<Text>(find.byKey(const ValueKey('conn-error-reason'))).data!;
    if (key != null) {
      expect(reason, l[key]);
    } else {
      expect(reason, contains('something odd happened'));
    }
    expect(find.text(l[errorHintKey(key)!]), findsOneWidget);
    if (err is ConnectTimeout) {
      expect(find.text(l.f('connStoppedAt', {'stage': l[stageKey(err.stage)]})), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('conn-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('conn-edit')), findsOneWidget);
    // raw error under Details
    await t.tap(find.byKey(const ValueKey('conn-details')));
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('conn-details')));
    await t.pumpAndSettle();
  }
}

Offset cell(WidgetTester t, int col, int row) {
  final tl = t.getTopLeft(find.byType(TerminalView).first);
  // padding 6 px; JetBrains Mono at 13 px is ~7.8 x 16 px per cell
  return tl + Offset(6 + col * 7.8 + 3, 6 + row * 16 + 8);
}

Future<TermSession> liveTerminal(WidgetTester t) async {
  await Store.i.upsertHost(Host(id: 'a', label: 'srv', host: '203.0.113.7', user: 'root'), HostSecret());
  await launch(t);
  final s = Sessions.i.open(Store.i.hosts.first)..debugSetStatus(SessStatus.connected);
  await openTerminal(t, s);
  s.terminal.write('hello world from mterm\r\n');
  await t.pumpAndSettle();
  return s;
}

Future<void> mouseDrag(WidgetTester t, Offset a, Offset b) async {
  final g = await t.startGesture(a, kind: PointerDeviceKind.mouse);
  await t.pump();
  await g.moveTo(Offset.lerp(a, b, 0.3)!);
  await t.pump();
  await g.moveTo(b);
  await t.pump();
  await g.up();
  await t.pumpAndSettle();
}

Future<void> rightClick(WidgetTester t, Offset at) async {
  await t.tapAt(at, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(installMocks);
  setUp(() async {
    await freshStore();
    LibrarySync.i.autoCheck = false;
  });

  group('connect error card fits a 360x700 phone (Android) in every language', () {
    for (final code in languageCodes) {
      testWidgets(code, (t) async {
        await setSize(t, phone);
        await lang(code);
        final l = S.forCode(code);
        await Store.i.upsertHost(
            Host(id: 'a', label: 'srv', host: 'very-long-subdomain.example-hosting-provider.com', port: 65535, user: 'root'),
            HostSecret());
        await launch(t);
        final s = Sessions.i.open(Store.i.hosts.first);
        s.debugFail(refused());
        await openTerminal(t, s);
        await checkCard(t, s, l);
        // Edit opens the server form for this host
        await t.tap(find.byKey(const ValueKey('conn-edit')));
        await t.pumpAndSettle();
        expect(find.byType(HostEditScreen), findsOneWidget);
        expect(find.text(l['editHost']), findsOneWidget);
        await navKey.currentState!.maybePop();
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('conn-error')), findsOneWidget);
        Sessions.i.close(s);
        await t.pumpWidget(const SizedBox());
      }, variant: android);
    }
  });

  testWidgets('connect error card on a Windows desktop window (en + fa)', (t) async {
    await setSize(t, desktop, dpr: 1);
    for (final code in ['en', 'fa']) {
      await lang(code);
      await Store.i.upsertHost(Host(id: 'a', label: 'srv', host: '203.0.113.7', user: 'root'), HostSecret());
      await launch(t);
      final s = Sessions.i.open(Store.i.hosts.first);
      s.debugFail(refused());
      await openTerminal(t, s);
      await checkCard(t, s, S.forCode(code));
      Sessions.i.close(s);
      await t.pumpWidget(const SizedBox());
    }
  }, variant: windows);

  group('while connecting: stage and Cancel', () {
    for (final code in languageCodes) {
      testWidgets(code, (t) async {
        await setSize(t, phone);
        await lang(code);
        final l = S.forCode(code);
        await Store.i.upsertHost(Host(id: 'a', label: 'srv', host: '203.0.113.7', user: 'root'), HostSecret());
        await launch(t);
        final s = Sessions.i.open(Store.i.hosts.first); // stays "connecting": connect() is never called
        await openTerminal(t, s);
        for (final st in ['storage', 'tcp', 'handshake', 'auth', 'shell']) {
          s.connectStage = st;
          s.debugSetStatus(SessStatus.connecting);
          await t.pumpAndSettle();
          expect(find.text('${l[stageKey(st)]}…'), findsOneWidget);
        }
        await t.tap(find.byKey(const ValueKey('conn-cancel')));
        await t.pumpAndSettle();
        expect(s.status, SessStatus.closed);
        expect(find.byKey(const ValueKey('conn-progress')), findsNothing);
        Sessions.i.close(s);
        await t.pumpWidget(const SizedBox());
      }, variant: android);
    }
  });

  testWidgets('Quick connect session: no Edit button', (t) async {
    await setSize(t, phone);
    await launch(t);
    final s = Sessions.i.open(Host(id: 'q', label: '', host: '203.0.113.9', user: 'root'), transient: true);
    s.debugFail(refused());
    await openTerminal(t, s);
    expect(find.byKey(const ValueKey('conn-retry')), findsOneWidget);
    expect(find.byKey(const ValueKey('conn-edit')), findsNothing);
    Sessions.i.close(s);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('real closed port: Retry tries again; Edit server changes the port and reconnects', (t) async {
    await setSize(t, phone);
    await lang('en');
    final p1 = await closedPort(t);
    final p2 = await closedPort(t);
    await Store.i.upsertHost(Host(id: 'a', label: 'srv', host: '127.0.0.1', port: p1, user: 'root'), HostSecret());
    await launch(t);
    final s = Sessions.i.open(Store.i.hosts.first);
    await openTerminal(t, s);
    s.connect(hostKeyPrompt);
    await waitFor(t, () => s.status == SessStatus.failed, reason: 'first attempt');
    expect(s.errorKey, 'errRefused');
    expect(find.text(S.forCode('en')['errRefused']), findsOneWidget);
    // Retry
    await t.tap(find.byKey(const ValueKey('conn-retry')));
    await t.pump();
    await waitFor(t, () => s.status == SessStatus.failed, reason: 'retry');
    expect(count(bufferOf(s), 'Connecting to 127.0.0.1:$p1'), 2);
    // Edit server: new port, save, the session reconnects with it
    await t.tap(find.byKey(const ValueKey('conn-edit')));
    await t.pumpAndSettle();
    await t.enterText(fieldLabeled('Port'), '$p2');
    final save = find.widgetWithText(FilledButton, 'Save');
    if (save.evaluate().isEmpty) await t.scrollUntilVisible(save, 300, scrollable: _vScroll.last);
    await t.ensureVisible(save);
    await t.pumpAndSettle();
    await t.tap(save);
    await t.pump();
    await waitFor(t, () => s.status == SessStatus.failed && bufferOf(s).contains(':$p2'), reason: 'after edit');
    expect(s.host.port, p2);
    expect(Store.i.hosts.single.port, p2);
    expect(find.byKey(const ValueKey('conn-error')), findsOneWidget);
    await closeAll(t);
    await t.pumpWidget(const SizedBox());
  });

  group('copy on select + right-click paste', () {
    testWidgets('Windows: on by default; drag copies, right-click pastes, Shift+right-click opens the menu', (t) async {
      await setSize(t, desktop, dpr: 1);
      await lang('en');
      final l = S.forCode('en');
      final s = await liveTerminal(t);
      expect(copyOnSelectActive, isTrue);
      await mouseDrag(t, cell(t, 0, 0), cell(t, 10, 0));
      expect(clipboard, startsWith('hello w'));
      // right-click pastes into the terminal (what is typed shows in the tracked line)
      clipboard = 'uptime';
      s.line = '';
      await rightClick(t, cell(t, 5, 4));
      expect(s.line, 'uptime');
      expect(find.text(l['paste']), findsNothing, reason: 'no menu');
      // Shift + right-click: the Copy / Paste menu
      await simulateKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await rightClick(t, cell(t, 5, 4));
      await simulateKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(find.text(l['paste']), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      // switched off: no copy on drag, right-click opens the menu
      Store.i.settings.copyOnSelect = false;
      clipboard = null;
      await mouseDrag(t, cell(t, 0, 0), cell(t, 10, 0));
      expect(clipboard, isNull);
      await rightClick(t, cell(t, 5, 4));
      expect(find.text(l['paste']), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      Sessions.i.close(s);
      await t.pumpWidget(const SizedBox());
    }, variant: windows);

    testWidgets('Android: off; mouse drag does not copy, right-click opens the menu', (t) async {
      await setSize(t, phone);
      await lang('en');
      final l = S.forCode('en');
      final s = await liveTerminal(t);
      expect(Store.i.settings.copyOnSelect, isTrue, reason: 'stored default');
      expect(copyOnSelectActive, isFalse, reason: 'never active on a phone');
      await mouseDrag(t, cell(t, 0, 0), cell(t, 10, 0));
      expect(clipboard, isNull);
      clipboard = 'uptime';
      s.line = '';
      await rightClick(t, cell(t, 5, 4));
      expect(s.line, '');
      expect(find.text(l['paste']), findsOneWidget);
      await t.tapAt(const Offset(5, 5));
      await t.pumpAndSettle();
      Sessions.i.close(s);
      await t.pumpWidget(const SizedBox());
    }, variant: android);
  });

  group('settings toggle', () {
    testWidgets('Windows: shown under Terminal, default on, saved', (t) async {
      await setSize(t, desktop, dpr: 1);
      await lang('en');
      final l = S.forCode('en');
      await launch(t);
      await t.tap(find.text(l['navSettings']).last);
      await t.pumpAndSettle();
      final sw = find.byKey(const ValueKey('copy-on-select'));
      await t.scrollUntilVisible(sw, 200, scrollable: _vScroll.last);
      await t.pumpAndSettle();
      expect(find.text(l['copyOnSelect']), findsOneWidget);
      expect(t.widget<SwitchListTile>(sw).value, isTrue);
      await t.tap(sw);
      await t.pumpAndSettle();
      expect(Store.i.settings.copyOnSelect, isFalse);
      await reloadStore();
      expect(Store.i.settings.copyOnSelect, isFalse, reason: 'persisted');
      await t.pumpWidget(const SizedBox());
    }, variant: windows);

    testWidgets('Android: hidden', (t) async {
      await setSize(t, phone);
      await lang('en');
      await launch(t);
      await t.tap(find.text(S.forCode('en')['navSettings']).last);
      await t.pumpAndSettle();
      await t.drag(_vScroll.last, const Offset(0, -6000));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('copy-on-select')), findsNothing);
      expect(find.text(S.forCode('en')['copyOnSelect']), findsNothing);
      await t.pumpWidget(const SizedBox());
    }, variant: android);
  });

  test('platform override is reset between tests', () {
    expect(debugDefaultTargetPlatformOverride, isNull);
  });
}
