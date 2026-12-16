// v1.0.20 terminal behaviour on Android (touch) and Windows (keyboard and
// mouse) via debugDefaultTargetPlatformOverride: gestures (double-tap Tab,
// long-press + drag arrows, long-press menu), key bar actions (insert
// password, panel tabs, history, snippet sheet Paste / Run with variables,
// per-host theme), volume keys, session chips, desktop tab shortcuts, links,
// Customize keyboard, snippet folders and the SFTP permissions dialog.
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/background.dart';
import 'package:mterm/keybar.dart';
import 'package:mterm/library_sync.dart';
import 'package:mterm/main.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/files_screen.dart' show PermissionsDialog;
import 'package:mterm/screens/host_edit_screen.dart';
import 'package:mterm/screens/key_panel.dart';
import 'package:mterm/screens/keyboard_screen.dart';
import 'package:mterm/screens/terminal_screen.dart';
import 'package:mterm/session.dart';
import 'package:mterm/store.dart';
import 'package:xterm/xterm.dart';

import 'support.dart';

Future<void> english() async {
  Store.i.settings.language = 'en';
  await Store.i.saveSettings();
}

Future<void> platform(WidgetTester t, TargetPlatform p) async {
  debugDefaultTargetPlatformOverride = p;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  if (p == TargetPlatform.windows) {
    await setSize(t, const Size(1280, 800), dpr: 1);
  } else {
    await setSize(t, const Size(360, 700));
  }
}

/// Opens [s] (connected, records what it sends into [sent]) in a terminal.
Future<TermSession> openLive(WidgetTester t, List<String> sent, {int host = 0}) async {
  final s = Sessions.i.open(Store.i.hosts[host])..debugSetStatus(SessStatus.connected);
  s.debugOnSend = sent.add;
  navKey.currentState!.push(MaterialPageRoute(builder: (_) => TerminalScreen(session: s)));
  await t.pumpAndSettle();
  return s;
}

Offset termCenter(WidgetTester t) => t.getCenter(find.byType(TerminalView).first);

Future<void> tapKey(WidgetTester t, String key) async {
  if (find.byKey(ValueKey(key)).evaluate().isEmpty) {
    final v = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down && w.physics is! NeverScrollableScrollPhysics);
    await t.scrollUntilVisible(find.byKey(ValueKey(key)), 200, scrollable: v.last);
  }
  await t.ensureVisible(find.byKey(ValueKey(key)).first);
  await t.pumpAndSettle();
  await t.tap(find.byKey(ValueKey(key)).first);
  await t.pumpAndSettle();
}

/// Global position of terminal cell ([x], [y]).
Offset cellAt(WidgetTester t, int x, int y) {
  final st = t.state<TerminalViewState>(find.byType(TerminalView).first);
  final r = st.renderTerminal;
  final cs = r.cellSize;
  return r.localToGlobal(r.getOffset(CellOffset(x, y)) + Offset(cs.width / 2, cs.height / 2));
}

void main() {
  setUpAll(installMocks);
  setUp(() async {
    await freshStore();
    LibrarySync.i.autoCheck = false;
    await english();
    await Store.i
        .upsertHost(Host(id: 'a', label: 'alpha', host: '203.0.113.7', user: 'root'), HostSecret(password: 's3cret'));
    await Store.i.upsertHost(Host(id: 'b', label: 'beta', host: '198.51.100.4', user: 'root'), HostSecret());
  });
  tearDown(() {
    Sessions.i.setBroadcast(false);
    for (final s in List.of(Sessions.i.list)) {
      Sessions.i.close(s);
    }
  });

  testWidgets('Android: double-tap sends Tab (switchable), long-press + drag sends arrows when switched on, long-press menu stays',
      (t) async {
    await platform(t, TargetPlatform.android);
    await launch(t);
    final sent = <String>[];
    await openLive(t, sent);
    final c = termCenter(t);

    await t.tapAt(c);
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(c);
    await t.pumpAndSettle();
    expect(sent, ['\t']);

    Store.i.settings.doubleTapTab = false;
    sent.clear();
    await t.tapAt(c);
    await t.pump(const Duration(milliseconds: 80));
    await t.tapAt(c);
    await t.pumpAndSettle();
    expect(sent, isEmpty);
    Store.i.settings.doubleTapTab = true;

    // with the opt-in switch on (off by default since v1.0.21):
    // long press + drag right 40 px and up 34 px: two → then two ↑
    Store.i.settings.longPressArrows = true;
    var g = await t.startGesture(c);
    await t.pump(const Duration(milliseconds: 600));
    await g.moveBy(const Offset(40, 0));
    await t.pump();
    await g.moveBy(const Offset(0, -34));
    await t.pump();
    await g.up();
    await t.pumpAndSettle();
    expect(sent, ['\x1b[C', '\x1b[C', '\x1b[A', '\x1b[A']);
    expect(find.text('Paste'), findsNothing, reason: 'dragging never opens the menu');
    Store.i.settings.longPressArrows = false;

    // long press + release: Copy / Paste menu as before
    sent.clear();
    g = await t.startGesture(c);
    await t.pump(const Duration(milliseconds: 600));
    await g.up();
    await t.pumpAndSettle();
    expect(find.text('Paste'), findsOneWidget);
    expect(sent, isEmpty);
    await t.tapAt(const Offset(5, 5));
    await t.pumpAndSettle();
  });

  testWidgets('Android: key bar insert password, panel tabs, history, snippet sheet, per-host theme', (t) async {
    await platform(t, TargetPlatform.android);
    await Store.i
        .importSnippets([Snippet(id: 'v', name: 'Restart', cmd: 'systemctl restart {{service}}')], replace: true);
    Store.i.addHistory('uptime');
    await launch(t);
    final sent = <String>[];
    final s = await openLive(t, sent);

    await tapKey(t, 'bar-pw');
    expect(sent, ['s3cret'], reason: 'saved password, no Enter');
    sent.clear();

    await tapKey(t, 'key-S-tab');
    expect(sent, ['\x1b[Z']);
    sent.clear();
    // the bar scrolled to show that key: back to its start
    await t.drag(
        find.descendant(of: find.byType(KeyBar), matching: find.byType(Scrollable)).first, const Offset(600, 0));
    await t.pumpAndSettle();

    // the snippets icon opens the panel on its Snippets tab
    await tapKey(t, 'bar-snip');
    expect(find.byKey(const ValueKey('panel-snip-v')), findsOneWidget);
    await tapKey(t, 'panel-snip-v');
    await tapKey(t, 'snip-sheet-paste');
    await t.enterText(find.byKey(const ValueKey('var-service')), 'nginx');
    await tapKey(t, 'var-ok');
    expect(sent.last, '\x15systemctl restart nginx', reason: 'Paste: typed without Enter');
    await tapKey(t, 'panel-snip-v');
    await tapKey(t, 'snip-sheet-run');
    await t.enterText(find.byKey(const ValueKey('var-service')), 'xray');
    await tapKey(t, 'var-ok');
    expect(sent.last, '\x15systemctl restart xray\r');

    // history: tap runs, save as command
    await tapKey(t, 'panel-history');
    expect(find.text('uptime'), findsWidgets);
    await tapKey(t, 'panel-hist-0');
    expect(sent.last, '\x15systemctl restart xray\r', reason: 'this session first');
    await tapKey(t, 'panel-hist-save-1');
    await tapKey(t, 'snip-save');
    expect(Store.i.snippets.any((x) => x.cmd == 'uptime'), isTrue);

    // keys tab: F-keys
    sent.clear();
    await tapKey(t, 'panel-keys');
    await t.scrollUntilVisible(find.byKey(const ValueKey('panel-key-F2')), 120,
        scrollable: find.descendant(of: find.byType(KeyPanel), matching: find.byType(Scrollable)).first);
    await tapKey(t, 'panel-key-F2');
    expect(sent, ['\x1bOQ']);

    // themes: this server only, saved
    await tapKey(t, 'panel-themes');
    await tapKey(t, 'host-theme-Dracula');
    await tapKey(t, 'host-font-FiraCode');
    expect(s.host.termTheme, 'Dracula');
    expect(Store.i.hosts.firstWhere((h) => h.id == 'a').termFont, 'FiraCode');
    expect(t.widget<TerminalView>(find.byType(TerminalView)).textStyle.fontFamily, 'FiraCode');
    expect(Store.i.settings.font, 'JetBrainsMono', reason: 'the global setting is untouched');
    await tapKey(t, 'host-font-default');
    expect(s.host.termFont, isNull);
  });

  testWidgets('Android: volume keys send the mapped key while a terminal is open', (t) async {
    await platform(t, TargetPlatform.android);
    final calls = <MethodCall>[];
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(Background.channel, (c) async {
      calls.add(c);
      return null;
    });
    addTearDown(() => m.setMockMethodCallHandler(Background.channel, null));
    Background.i.start();
    Store.i.settings.volumeUp = '↑';
    Store.i.settings.volumeDown = 'tab';
    await launch(t);
    final sent = <String>[];
    await openLive(t, sent);
    expect(calls.where((c) => c.method == 'volumeKeys').last.arguments, true);
    Background.i.onVolume!('up');
    Background.i.onVolume!('down');
    expect(sent, ['\x1b[A', '\t']);
    // the service follows the live sessions
    expect(calls.any((c) => c.method == 'start' && (c.arguments as Map)['count'] == 1), isTrue);
    navKey.currentState!.pop();
    await t.pumpAndSettle();
    expect(calls.where((c) => c.method == 'volumeKeys').last.arguments, false);
    expect(Background.i.onVolume, isNull);
  });

  testWidgets('Android: session chips switch and close; a tapped link offers Open / Copy', (t) async {
    await platform(t, TargetPlatform.android);
    final opened = <String>[];
    final orig = openLink;
    openLink = (u) async => opened.add(u);
    addTearDown(() => openLink = orig);
    await launch(t);
    final a = <String>[];
    final s1 = await openLive(t, a);
    final s2 = Sessions.i.open(Store.i.hosts[1])..debugSetStatus(SessStatus.connected);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('chip-1')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('chip-1')));
    await t.pumpAndSettle();
    expect(t.widget<TerminalScreen>(find.byType(TerminalScreen)).session, same(s2));
    await t.tap(find.byKey(const ValueKey('chip-close-1')));
    await t.pumpAndSettle();
    expect(Sessions.i.list, [s1]);
    expect(t.widget<TerminalScreen>(find.byType(TerminalScreen)).session, same(s1), reason: 'back to the other one');

    s1.terminal.write('docs: https://example.com/guide ok\r\n');
    await t.pumpAndSettle();
    await t.tapAt(cellAt(t, 10, 0));
    await t.pump(const Duration(milliseconds: 500));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('link-open')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('link-copy')));
    await t.pumpAndSettle();
    expect(clipboard, 'https://example.com/guide');
    expect(opened, isEmpty);
  });

  testWidgets('Windows: Ctrl+Tab / Ctrl+Shift+T / Ctrl+Shift+W, Ctrl+click opens links, tabs bar', (t) async {
    await platform(t, TargetPlatform.windows);
    final opened = <String>[];
    final orig = openLink;
    openLink = (u) async => opened.add(u);
    addTearDown(() => openLink = orig);
    await launch(t);
    final sent = <String>[];
    final s1 = await openLive(t, sent);
    final s2 = Sessions.i.open(Store.i.hosts[1])..debugSetStatus(SessStatus.connected);
    await t.pumpAndSettle();
    expect(find.byType(SessionBar), findsOneWidget);
    expect(find.byType(KeyBar), findsOneWidget);
    expect(t.widget<TerminalView>(find.byType(TerminalView)).hardwareKeyboardOnly, isTrue);

    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(t.widget<TerminalScreen>(find.byType(TerminalScreen)).session, same(s2));
    expect(sent, isEmpty, reason: 'Ctrl+Tab is not sent to the shell');

    // Ctrl+Shift+T: new session picker
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyT);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('new-session-a')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('new-session-a')));
    await t.pumpAndSettle();
    expect(Sessions.i.list, hasLength(3));
    final s3 = Sessions.i.list.last;
    expect(t.widget<TerminalScreen>(find.byType(TerminalScreen)).session, same(s3));
    s3.close(); // stop its connect attempt
    s3.debugSetStatus(SessStatus.connected);

    // Ctrl+Shift+W closes the current one and shows a neighbour
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyW);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(Sessions.i.list, [s1, s2]);
    expect(t.widget<TerminalScreen>(find.byType(TerminalScreen)).session, same(s2));

    // plain Ctrl+W still reaches the shell (delete word)
    final sent2 = <String>[];
    s2.debugOnSend = sent2.add;
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyW);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(sent2, ['\x17']);

    // links: plain click does nothing, Ctrl+click opens
    s2.terminal.write('see http://203.0.113.7:8080/panel\r\n');
    await t.pumpAndSettle();
    final at = cellAt(t, 8, 0);
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(opened, isEmpty);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.tapAt(at, kind: PointerDeviceKind.mouse);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(opened, ['http://203.0.113.7:8080/panel']);
  });

  testWidgets('broadcast typing button needs two sessions and toggles', (t) async {
    await platform(t, TargetPlatform.android);
    await launch(t);
    await openLive(t, []);
    IconButton btn() => t.widget<IconButton>(find.byKey(const ValueKey('broadcast-toggle')));
    expect(btn().onPressed, isNull);
    Sessions.i.open(Store.i.hosts[1]).debugSetStatus(SessStatus.connected);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('broadcast-toggle')));
    await t.pumpAndSettle();
    expect(Sessions.i.broadcast, isTrue);
  });

  testWidgets('Customize keyboard: delete, add group (max 4), custom key, reset; bar follows', (t) async {
    await platform(t, TargetPlatform.android);
    await launch(t);
    navKey.currentState!.push(MaterialPageRoute(builder: (_) => const KeyboardScreen()));
    await t.pumpAndSettle();
    final st = Store.i.settings;

    // custom key first, then a group that uses it
    await tapKey(t, 'ckey-add');
    await t.enterText(find.byKey(const ValueKey('ckey-label')), 'root');
    await t.enterText(find.byKey(const ValueKey('ckey-send')), r'sudo -i\n');
    await tapKey(t, 'ckey-save');
    expect(st.customKeys.single.label, 'root');
    final cid = 'c:${st.customKeys.single.id}';

    await tapKey(t, 'group-del-0');
    expect(st.keyGroups.first, defaultKeyGroups[1]);

    await tapKey(t, 'kbd-add-group');
    for (final k in [cid, 'F10', 'tab', '|', 'esc']) {
      await t.ensureVisible(find.byKey(ValueKey('pick-$k')));
      await t.tap(find.byKey(ValueKey('pick-$k')));
      await t.pumpAndSettle();
    }
    await tapKey(t, 'group-save');
    expect(st.keyGroups.last, [cid, 'F10', 'tab', '|'], reason: 'a fifth key is not taken');

    // move the new group to the top (on the bar)
    st.keyGroups.insert(0, st.keyGroups.removeLast());
    await Store.i.saveSettings();
    await t.pumpAndSettle();
    navKey.currentState!.pop();
    await t.pumpAndSettle();
    final sent = <String>[];
    await openLive(t, sent);
    await tapKey(t, 'key-$cid');
    expect(sent, ['sudo -i\r']);
    navKey.currentState!.pop();
    await t.pumpAndSettle();

    // deleting the custom key removes it from groups too; reset restores
    navKey.currentState!.push(MaterialPageRoute(builder: (_) => const KeyboardScreen()));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.byKey(ValueKey('ckey-del-${st.customKeys.single.id}')), 200,
        scrollable: find.byType(Scrollable).first);
    await t.tap(find.byKey(ValueKey('ckey-del-${st.customKeys.single.id}')));
    await t.pumpAndSettle();
    expect(st.keyGroups.any((g) => g.contains(cid)), isFalse);
    await tapKey(t, 'kbd-reset');
    await t.tap(find.text('Reset').last);
    await t.pumpAndSettle();
    expect(st.keyGroups, defaultKeyGroups);
    await reloadStore();
    expect(Store.i.settings.keyGroups, defaultKeyGroups);
  });

  testWidgets('Commands tab groups snippets by folder', (t) async {
    await platform(t, TargetPlatform.android);
    await Store.i.importSnippets([
      Snippet(id: '1', name: 'Plain', cmd: 'ls'),
      Snippet(id: '2', name: 'PS', cmd: 'docker ps', folder: 'Docker'),
      Snippet(id: '3', name: 'Logs', cmd: 'docker logs x', folder: 'Docker'),
    ], replace: true);
    await launch(t);
    await t.tap(find.text('Commands').last);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('folder-Docker')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('folder-Docker')), matching: find.text('PS')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('folder-')), matching: find.text('Plain')), findsOneWidget);
  });

  testWidgets('SFTP permissions dialog: boxes and the number stay in step', (t) async {
    await platform(t, TargetPlatform.android);
    await launch(t);
    int? result;
    navKey.currentState!.push(MaterialPageRoute(
        builder: (c) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () async => result = await showDialog<int>(
                      context: c, builder: (_) => const PermissionsDialog(name: 'x', mode: 0x1a4)),
                  child: const Text('open'),
                ),
              ),
            )));
    await t.pumpAndSettle();
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('644'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('perm-owner-execute')));
    await t.pumpAndSettle();
    expect(find.text('744'), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('perm-octal')), '750');
    await t.pumpAndSettle();
    expect(t.widget<Checkbox>(find.byKey(const ValueKey('perm-group-execute'))).value, isTrue);
    expect(t.widget<Checkbox>(find.byKey(const ValueKey('perm-others-read'))).value, isFalse);
    await t.tap(find.byKey(const ValueKey('perm-save')));
    await t.pumpAndSettle();
    expect(result, 0x1e8);
  });

  testWidgets('host form: pick a Keychain key instead of pasting one; env vars saved', (t) async {
    await platform(t, TargetPlatform.android);
    await Store.i.upsertKeychain(SshKeyEntry(id: 'kc', name: 'work key', publicLine: 'ssh-ed25519 AAAA x'),
        privateKey: '-----BEGIN OPENSSH PRIVATE KEY-----\nX\n-----END OPENSSH PRIVATE KEY-----');
    await launch(t);
    navKey.currentState!.push(MaterialPageRoute(builder: (_) => HostEditScreen(host: Store.i.hosts.first)));
    await t.pumpAndSettle();
    await t.tap(find.text('SSH key').first);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('generate-key')), findsOneWidget, reason: 'own key fields first');
    await tapKey(t, 'keychain-field');
    await t.tap(find.text('work key').last);
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('generate-key')), findsNothing, reason: 'no key to paste');
    await t.enterText(find.byKey(const ValueKey('env-field')), 'LANG=C.UTF-8\nTZ=Asia/Tehran');
    await t.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'Save');
    if (save.evaluate().isEmpty) {
      final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
      await t.scrollUntilVisible(save, 300, scrollable: list.last);
    }
    await t.ensureVisible(save);
    await t.pumpAndSettle();
    await t.tap(save);
    await t.pumpAndSettle();
    final h = Store.i.hosts.firstWhere((h) => h.id == 'a');
    expect(h.auth, 'key');
    expect(h.keyId, 'kc');
    expect(h.env, {'LANG': 'C.UTF-8', 'TZ': 'Asia/Tehran'});
    expect((await Store.i.secret('a')).privateKey, contains('OPENSSH PRIVATE KEY'));
  });
}
