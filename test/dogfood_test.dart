// Dogfood run before a release: a phone user (Android, 360x700, Persian UI)
// installs the real 3x-ui panel through MTerm's real session + TerminalView
// on a local sandbox OpenSSH server as root, then copies the wrapped Access
// URL / username / password with long-press, pastes them back, uses Ctrl+C,
// Tab, the joystick, snippets, history, SFTP edit of a file the installer
// wrote, port forwarding to the panel (page fetched through the tunnel), a
// dropped connection + auto-reconnect and the background notification
// logic. Then the key flows again in Windows mode (keyboard + mouse).
//
// Needs internet and a root login on 127.0.0.1:2222, so it only runs with
// MTERM_DOGFOOD=1 and MTERM_ROOT_PASS set (never in CI). Run the tests one by
// one in order (the later ones use the panel the first one installed).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/background.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/library_sync.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/key_panel.dart' show KeyBar;
import 'package:mterm/selection.dart';
import 'package:mterm/session.dart';
import 'package:mterm/store.dart';
import 'package:xterm/xterm.dart';

import 'support.dart';

/// A plain HTTP/1.0 GET over a raw socket (flutter_test replaces HttpClient
/// with a fake that answers 400 to everything). Returns (status, body).
Future<(int, String)> rawGet(int port, String path) async {
  final sock = await Socket.connect(InternetAddress.loopbackIPv4, port);
  sock.write('GET $path HTTP/1.0\r\nHost: 127.0.0.1:$port\r\nUser-Agent: mterm-test\r\nAccept: */*\r\n\r\n');
  await sock.flush();
  final bytes = <int>[];
  await sock.timeout(const Duration(seconds: 20)).forEach(bytes.addAll);
  sock.destroy();
  final text = utf8.decode(bytes, allowMalformed: true);
  final status = int.tryParse(RegExp(r'^HTTP/1\.[01] (\d{3})').firstMatch(text)?.group(1) ?? '') ?? 0;
  final at = text.indexOf('\r\n\r\n');
  return (status, at < 0 ? '' : text.substring(at + 4));
}

final rootPass = Platform.environment['MTERM_ROOT_PASS'] ?? '';
final bool dogfood = Platform.environment['MTERM_DOGFOOD'] == '1' && rootPass.isNotEmpty && sshUp;

const installCmd = 'bash <(curl -Ls https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh)';
const panelPort = 54321;

Future<Host> rootHost() async {
  final h = Host(id: 'r', label: 'dogfood', host: sshHost, port: sshPort, user: 'root');
  await Store.i.upsertHost(h, HostSecret(password: rootPass));
  return h;
}

Future<void> platform(WidgetTester t, TargetPlatform p) async {
  debugDefaultTargetPlatformOverride = p;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  await setSize(t, p == TargetPlatform.windows ? const Size(1280, 800) : const Size(360, 700),
      dpr: p == TargetPlatform.windows ? 1 : 3);
}

/// Taps the server in the list like a user, trusts the host key the first time.
Future<TermSession> openRoot(WidgetTester t, S l) async {
  await t.tap(find.text('dogfood').last);
  await t.pump();
  final s = Sessions.i.list.last;
  await waitFor(t, () {
    final trust = find.text(l['trustConnect']);
    if (trust.evaluate().isNotEmpty) {
      t.tap(trust.last);
    }
    return s.status == SessStatus.connected;
  }, seconds: 20, reason: 'connect ${s.error}');
  await t.pump(const Duration(milliseconds: 400));
  return s;
}

/// The soft keyboard: xterm's input connection keeps two placeholder spaces.
Future<void> type(WidgetTester t, String text) async {
  t.testTextInput.updateEditingValue(
      TextEditingValue(text: '  $text', selection: TextSelection.collapsed(offset: text.length + 2)));
  await t.pump();
}

Future<void> enter(WidgetTester t) async {
  await t.testTextInput.receiveAction(TextInputAction.done);
  await t.pump();
}

Future<void> typeLine(WidgetTester t, String s) async {
  await type(t, s);
  await enter(t);
}

/// Windows: one hardware key event per character.
Future<void> keys(WidgetTester t, String text) async {
  for (final ch in text.split('')) {
    const special = {
      ' ': LogicalKeyboardKey.space,
      '_': LogicalKeyboardKey.minus,
      '-': LogicalKeyboardKey.minus,
      ':': LogicalKeyboardKey.semicolon,
      ';': LogicalKeyboardKey.semicolon,
      '=': LogicalKeyboardKey.equal,
      '/': LogicalKeyboardKey.slash,
      '.': LogicalKeyboardKey.period,
    };
    final k = special[ch] ?? LogicalKeyboardKey(ch.toLowerCase().codeUnitAt(0));
    await t.sendKeyDownEvent(k, character: ch);
    await t.sendKeyUpEvent(k);
  }
  await t.pump();
}

Future<void> waitText(WidgetTester t, TermSession s, Pattern p, {int seconds = 20, int times = 1}) async {
  final before = s.debugCharsIn;
  try {
    await waitFor(t, () => p.allMatches(bufferOf(s)).length >= times, seconds: seconds);
  } catch (_) {
    fail('"$p" x$times; status ${s.status}, chars in $before -> ${s.debugCharsIn}\n${tailOf(s)}');
  }
}

final sentLog = <String>[];

String tailOf(TermSession s) {
  final b = bufferOf(s);
  final sent = sentLog.length > 30 ? sentLog.sublist(sentLog.length - 30) : sentLog;
  return '${b.length > 2500 ? b.substring(b.length - 2500) : b}\n--- sent: ${sent.map((e) => e.codeUnits).toList()}';
}

Finder get termView => find.byType(TerminalView).first;
TerminalController ctl(WidgetTester t) => t.widget<TerminalView>(termView).controller!;
ScrollController scrollOf(WidgetTester t) => t.widget<TerminalView>(termView).scrollController!;
dynamic rt(WidgetTester t) => t.state<TerminalViewState>(termView).renderTerminal;

Offset cellAt(WidgetTester t, int x, int y) {
  final r = rt(t);
  final cs = r.cellSize;
  return r.localToGlobal(r.getOffset(CellOffset(x, y)) + Offset(cs.width / 2, cs.height / 2));
}

/// Row and column where [text] starts, searching from the bottom (newest).
CellOffset? findCell(TermSession s, String text) {
  final b = s.terminal.buffer;
  for (var y = b.lines.length - 1; y >= 0; y--) {
    final x = _rowText(b, y).indexOf(text);
    if (x >= 0) return CellOffset(x, y);
  }
  return null;
}

String _rowText(Buffer b, int y) {
  final sb = StringBuffer();
  for (var i = 0; i < b.viewWidth; i++) {
    final cp = i < b.lines[y].length ? b.lines[y].getCodePoint(i) : 0;
    sb.write(cp == 0 || cp > 0xFFFF ? ' ' : String.fromCharCode(cp));
  }
  return sb.toString();
}

/// Scrolls with finger drags (like a user) until row [y] is on screen.
Future<void> reveal(WidgetTester t, int y) async {
  for (var i = 0; i < 80; i++) {
    final r = rt(t);
    final top = r.getCellOffset(Offset.zero).y;
    final bottom = r.getCellOffset(Offset(0, r.size.height - 1)).y;
    if (y > top + 1 && y < bottom - 1) {
      // let a fling come to rest: a touch on a moving list only stops it
      await t.pumpAndSettle();
      return;
    }
    final c = t.getCenter(termView);
    final rows = (y - (y <= top + 1 ? top + 3 : bottom - 3)).abs();
    final dy = (rows * r.lineHeight as double).clamp(60.0, 300.0);
    await t.dragFrom(c, Offset(0, y <= top + 1 ? dy : -dy));
    await t.pumpAndSettle();
  }
  fail('row $y never came on screen');
}

/// Long-press at cell [c] (+[dx] columns), let go, tap a menu item.
Future<void> longPressMenu(WidgetTester t, CellOffset c, String item, {int dx = 1}) async {
  final at = cellAt(t, c.x + dx, c.y);
  final g = await t.startGesture(at);
  await t.pump(const Duration(milliseconds: 600));
  await g.up();
  await t.pumpAndSettle();
  if (find.byKey(ValueKey('menu-$item')).evaluate().isEmpty) {
    final hits = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hits, at, WidgetsBinding.instance.platformDispatcher.implicitView!.viewId);
    final top = hits.path.take(6).map((e) => e.target.runtimeType).toList();
    fail('no menu-$item after a long press at cell $c ($at); view ${t.getRect(termView)}; '
        'selection "${ctl(t).selection}"; hit $top; lines ${_bufOf(t).lines.length}; '
        'row ${c.y}: |${_rowText(_bufOf(t), c.y)}|');
  }
  await t.tap(find.byKey(ValueKey('menu-$item')));
  await t.pumpAndSettle();
}

Buffer _bufOf(WidgetTester t) => t.widget<TerminalView>(termView).terminal.buffer;

/// Frames for ~1.2 s (pumpAndSettle never ends while a live view animates).
Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
}

String selected(WidgetTester t, TermSession s) {
  final r = ctl(t).selection;
  return r == null ? '' : selectionText(s.terminal.buffer, r);
}

Future<void> tapKey(WidgetTester t, String key) async {
  final f = find.byKey(ValueKey(key));
  if (f.evaluate().isEmpty && key.startsWith('key-')) {
    // swipe the key bar along until the key is built
    final bar = find.descendant(of: find.byType(KeyBar), matching: find.byType(Scrollable)).first;
    final pos = t.state<ScrollableState>(bar).position;
    pos.jumpTo(0);
    await t.pump();
    // bounded: a drag that does not move the bar (or a key that is never
    // built) must not hang the run
    for (var i = 0; i < 25 && f.evaluate().isEmpty && pos.pixels < pos.maxScrollExtent; i++) {
      // swipe from the bar's right end (a swipe that starts on the joystick
      // sends arrow keys, by design)
      final at = pos.pixels;
      final r = t.getRect(bar);
      await t.dragFrom(Offset(r.right - 30, r.center.dy), const Offset(-120, 0));
      await t.pump(const Duration(milliseconds: 300));
      if (pos.pixels == at) pos.jumpTo((at + 120).clamp(0.0, pos.maxScrollExtent));
      await t.pump();
    }
    if (f.evaluate().isEmpty) fail('key $key not found on the key bar');
  }
  await t.ensureVisible(f.first);
  await t.pump(const Duration(milliseconds: 300));
  await t.tap(f.first);
  await t.pump(const Duration(milliseconds: 100));
}

/// Runs [cmd] on the session's connection while pumping (its socket lives in the test zone).
Future<String> execUi(WidgetTester t, TermSession s, String cmd) async {
  String? out;
  Object? err;
  s.exec(cmd).then((v) => out = v, onError: (Object e) {
    err = e;
    return null;
  });
  await waitFor(t, () => out != null || err != null, seconds: 30, reason: 'exec $cmd');
  if (err != null) throw err!;
  return out!;
}

/// Values the installer printed (soft-wrapped rows are joined by getText).
Map<String, String> installValues(TermSession s) {
  final b = bufferOf(s);
  String v(String k) => RegExp('$k:\\s+(\\S+)').allMatches(b).last.group(1)!;
  return {'user': v('Username'), 'pass': v('Password'), 'url': v('Access URL'), 'path': v('WebBasePath')};
}

void main() {
  setUpAll(installMocks);
  setUp(() async {
    await freshStore();
    LibrarySync.i.autoCheck = false;
    Store.i.settings.autoReconnect = true;
  });
  tearDown(() {
    for (final s in List.of(Sessions.i.list)) {
      Sessions.i.close(s);
    }
  });

  testWidgets('1 Android: real 3x-ui install, copy wrapped URL / user / password, paste back, Ctrl+C, Tab, joystick, '
      'snippets, history', (t) async {
    await platform(t, TargetPlatform.android);
    final l = S.forCode('fa');
    await rootHost();
    await Store.i.importSnippets([
      Snippet(id: 'st', name: 'x-ui files', cmd: 'ls /etc/x-ui'),
      Snippet(id: 'sl', name: 'sleep', cmd: 'sleep {{sec}}; echo SLEPT'),
    ], replace: true);
    await launch(t);
    final s = await openRoot(t, l);
    sentLog.clear();
    s.debugOnSend = sentLog.add;
    // a clean slate on the sandbox server
    await execUi(t, s, 'pkill -x x-ui; rm -rf /usr/local/x-ui /etc/x-ui /usr/bin/x-ui; true');
    await t.tap(termView);
    await t.pump(const Duration(milliseconds: 400));
    expect(t.testTextInput.hasAnyClients, isTrue);

    await typeLine(t, installCmd);
    await waitText(t, s, 'beginning the installation', seconds: 90);

    // scrolling back while output streams: the view stays where the user put it
    await t.dragFrom(t.getCenter(termView), const Offset(0, 250));
    await t.pump(const Duration(milliseconds: 300));
    final held = scrollOf(t).position.pixels;
    final maxAtDrag = scrollOf(t).position.maxScrollExtent;
    expect(held, lessThan(maxAtDrag), reason: 'scrolled back');
    await waitText(t, s, 'Choose [1]:', seconds: 90);
    await t.pump();
    expect(scrollOf(t).position.pixels, closeTo(held, rt(t).lineHeight * 2),
        reason: 'new output must not yank the view back to the bottom');

    // answers through the system keyboard (typing scrolls back to the prompt)
    await typeLine(t, '1');
    await waitText(t, s, 'customize the Panel Port settings');
    await t.pump();
    expect(scrollOf(t).position.pixels, scrollOf(t).position.maxScrollExtent, reason: 'typing returns to the bottom');
    await typeLine(t, 'y');
    await waitText(t, s, 'Please set up the panel port:');
    await typeLine(t, '$panelPort');
    await waitText(t, s, 'Choose an option (default 2 for IP):', seconds: 30);
    await typeLine(t, '4');
    await waitText(t, s, 'Bind the panel to 127.0.0.1 only?');
    await typeLine(t, 'y');
    // the installer asks about Fail2ban only on some systems: Enter = default n
    final done = RegExp(r'installation finished[\s\S]*root@[^\n]*# *$');
    await waitFor(t, () {
      final b = bufferOf(s).trimRight();
      return b.endsWith('IP Limit? [Default n]:') || done.hasMatch(b);
    }, seconds: 90, reason: 'installer end; chars ${s.debugCharsIn}\n${tailOf(s)}');
    if (bufferOf(s).trimRight().endsWith('IP Limit? [Default n]:')) {
      await enter(t);
      await waitFor(t, () => RegExp(r'root@[^\n]*# *$').hasMatch(bufferOf(s).trimRight()),
          seconds: 60, reason: 'back at the shell\n${tailOf(s)}');
    }
    final v = installValues(s);
    expect(v['url'], 'http://127.0.0.1:$panelPort/${v['path']}');

    // long-press on "http" of the Access URL (wraps at 360 px) -> Copy
    final u = findCell(s, 'Access URL:')!;
    await reveal(t, u.y);
    final at = findCell(s, 'Access URL:  http') == null ? null : CellOffset(13, findCell(s, 'Access URL:  http')!.y);
    if (at == null) {
      final b = s.terminal.buffer;
      fail('URL row not found; width ${b.viewWidth}\n${[for (var y = u.y - 2; y < u.y + 4 && y < b.lines.length; y++) '|${_rowText(b, y)}| wrapped=${b.lines[y].isWrapped}'].join('\n')}');
    }
    expect(s.terminal.buffer.lines[at.y + 1].isWrapped, isTrue, reason: 'the URL wraps on a phone');
    await longPressMenu(t, at, 'copy');
    expect(clipboard, v['url']);
    // and from its wrapped second half: Copy link
    await longPressMenu(t, CellOffset(1, at.y + 1), 'copyLink', dx: 0);
    expect(clipboard, v['url']);
    // username and password
    final un = findCell(s, 'Username:')!;
    await reveal(t, un.y);
    await longPressMenu(t, CellOffset(13, un.y), 'copy');
    expect(clipboard, v['user']);
    final pw = findCell(s, 'Password:')!;
    await reveal(t, pw.y);
    await longPressMenu(t, CellOffset(13, pw.y), 'copy');
    expect(clipboard, v['pass']);

    // paste the password back into the shell from the long-press menu
    await typeLine(t, 'clear');
    await settleIo(t, 300);
    await type(t, 'echo PW=');
    await longPressMenu(t, const CellOffset(2, 3), 'paste', dx: 0);
    await enter(t);
    await waitText(t, s, RegExp('^PW=${RegExp.escape(v['pass']!)}\\s*\$', multiLine: true));

    // Ctrl+C from the key bar stops a running command
    await typeLine(t, 'sleep 40; echo NOT_INTERRUPTED');
    await settleIo(t, 400);
    await tapKey(t, 'key-^C');
    await typeLine(t, 'echo after_ctrl_c');
    await waitText(t, s, RegExp(r'^after_ctrl_c', multiLine: true), seconds: 8);
    expect(bufferOf(s), isNot(contains('\nNOT_INTERRUPTED')));

    // Tab completion of a file the installer wrote
    await type(t, 'cat /etc/x-ui/install-res');
    await tapKey(t, 'key-tab');
    await settleIo(t, 300);
    await enter(t);
    await waitText(t, s, 'install-result.env');
    await waitText(t, s, 'XUI_USERNAME=${v['user']}');
    // v1.0.21: a long press on the value of KEY=VALUE copies only the value
    final ku = findCell(s, 'XUI_USERNAME=')!;
    await reveal(t, ku.y);
    await longPressMenu(t, CellOffset(ku.x + 'XUI_USERNAME='.length, ku.y), 'copy');
    expect(clipboard, v['user'], reason: 'only the value of XUI_USERNAME=');

    // the joystick: up recalls the last command
    await typeLine(t, 'echo joy_marker');
    await waitText(t, s, RegExp(r'^joy_marker', multiLine: true));
    final barPos = t.state<ScrollableState>(
            find.descendant(of: find.byType(KeyBar), matching: find.byType(Scrollable)).first)
        .position;
    barPos.jumpTo(0); // the user swipes the bar back to its start
    await t.pump();
    // sideways on the joystick: arrow keys, the bar must not scroll instead
    sentLog.clear();
    await t.drag(find.byKey(const ValueKey('bar-joy')), const Offset(60, 0));
    await t.pump(const Duration(milliseconds: 200));
    expect(sentLog.where((e) => e == '\x1b[C' || e == '\x1bOC'), isNotEmpty,
        reason: 'joystick right sends → (sent ${sentLog.map((e) => e.codeUnits).toList()}, bar at ${barPos.pixels})');
    await t.drag(find.byKey(const ValueKey('bar-joy')), const Offset(-60, 0));
    await t.pump(const Duration(milliseconds: 200));
    await t.drag(find.byKey(const ValueKey('bar-joy')), const Offset(0, -24));
    await t.pump(const Duration(milliseconds: 200));
    await enter(t);
    await waitText(t, s, RegExp(r'^joy_marker', multiLine: true), times: 2);

    // snippets from the key panel: Run, and Paste with a variable then Ctrl+C
    await tapKey(t, 'bar-snip');
    await tapKey(t, 'panel-snip-st');
    await tapKey(t, 'snip-sheet-run');
    await waitText(t, s, 'x-ui.db');
    await tapKey(t, 'panel-snip-sl');
    await tapKey(t, 'snip-sheet-paste');
    await t.enterText(find.byKey(const ValueKey('var-sec')), '1');
    await tapKey(t, 'var-ok');
    expect(s.line, 'sleep 1; echo SLEPT');
    await tapKey(t, 'panel-history');
    expect(find.byKey(const ValueKey('panel-hist-0')), findsOneWidget);
    await tapKey(t, 'bar-panel'); // close the panel
    await t.tap(termView);
    await t.pump(const Duration(milliseconds: 400));
    await enter(t);
    await waitText(t, s, RegExp(r'^SLEPT', multiLine: true), seconds: 8);

    // start the panel by hand (no systemd in the sandbox)
    await typeLine(t, '(setsid /usr/local/x-ui/x-ui run > /tmp/xui.log 2>&1 &)');
    await settleIo(t, 2500);
    final up = await execUi(t, s, 'ss -ltn | grep -c :$panelPort || true');
    expect(up.trim(), isNot('0'), reason: 'panel listening');
    expect(t.takeException(), isNull);
  }, skip: !dogfood, timeout: const Timeout(Duration(minutes: 6)));

  testWidgets('2 Android: SFTP edit of the installer file, port forward to the panel, drop + auto-reconnect, '
      'background notification', (t) async {
    await platform(t, TargetPlatform.android);
    final l = S.forCode('fa');
    final calls = <MethodCall>[];
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(Background.channel, (c) async {
      calls.add(c);
      return null;
    });
    addTearDown(() => m.setMockMethodCallHandler(Background.channel, null));
    Background.i.start();
    await Background.i.sync(); // nothing live yet
    calls.clear();
    await rootHost();
    await launch(t);
    final s = await openRoot(t, l);
    await settleIo(t, 300);
    expect(calls.where((c) => c.method == 'start').last.arguments['count'], 1);

    // SFTP: Files from the terminal menu, go to /etc/x-ui, edit install-result.env
    await t.tap(find.byType(PopupMenuButton<String>).hitTestable().last);
    await settle(t);
    await t.tap(find.text(l['navFiles']).last);
    await t.pump();
    await waitFor(t, () => find.byKey(const ValueKey('sftp-more')).evaluate().isNotEmpty, reason: 'files');
    await waitFor(t, () => find.byType(LinearProgressIndicator).evaluate().isEmpty, reason: 'listed');
    await t.tap(find.byKey(const ValueKey('sftp-more')));
    await settle(t);
    await t.tap(find.byKey(const ValueKey('sftp-goto')));
    await settle(t);
    await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '/etc/x-ui');
    await t.tap(find.text(l['ok']).last);
    await t.pump();
    await waitFor(t, () => find.byKey(const ValueKey('sftp-install-result.env')).evaluate().isNotEmpty,
        reason: 'installer file listed');
    await t.tap(find.byKey(const ValueKey('sftp-install-result.env')));
    await settle(t);
    await t.tap(find.text(l['openEditor']).last); // the file's action sheet
    await t.pump();
    await waitFor(t, () => find.byKey(const ValueKey('editor-field')).evaluate().isNotEmpty, reason: 'editor');
    final field = find.byKey(const ValueKey('editor-field'));
    final before = t.widget<TextField>(field).controller!.text;
    expect(before, contains('54321'));
    await t.enterText(field, '$before# edited on the phone\n');
    await settle(t);
    final sv = find.byKey(const ValueKey('editor-save'));
    t.widget<IconButton>(sv).onPressed!(); // the save button (a tap can land on the closing sheet)
    await t.pump();
    // save keeps a local snapshot first (real file I/O), then writes over SFTP
    var saved = '';
    for (var i = 0; i < 20 && !saved.contains('# edited on the phone'); i++) {
      await settleIo(t, 500);
      saved = await execUi(t, s, 'tail -n1 /etc/x-ui/install-result.env; stat -c %a /etc/x-ui/install-result.env');
    }
    if (!saved.contains('# edited on the phone')) {
      final texts = find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().toList();
      final btn = t.widget<IconButton>(find.byKey(const ValueKey('editor-save')));
      fail('not saved: $saved; save enabled ${btn.onPressed != null}; '
          'field "${t.widget<TextField>(field).controller!.text.split('\n').last}"; texts $texts');
    }
    expect(saved, contains('# edited on the phone'));
    expect(saved, contains('600'), reason: 'mode kept');
    // back to the terminal
    for (var i = 0; i < 8 && (find.byType(TerminalView).hitTestable().evaluate().isEmpty ||
        find.byKey(const ValueKey('sftp-more')).hitTestable().evaluate().isNotEmpty); i++) {
      await t.binding.handlePopRoute(); // the system back button (goes up a folder first)
      await settleIo(t, 800); // cd() lists the parent folder over the real socket
      final discard = find.text(l['discard']);
      if (discard.evaluate().isNotEmpty) {
        await t.tap(discard.last);
        await t.pump(const Duration(milliseconds: 500));
        await t.pump(const Duration(milliseconds: 500));
      }
    }

    // port forwarding to the panel from the terminal menu, page fetched through it
    final lp = await t.runAsync(() async {
      final ss = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final p = ss.port;
      await ss.close();
      return p;
    });
    await settle(t);
    final menus = find.byType(PopupMenuButton<String>);
    await t.tap(menus.last);
    await settle(t);
    if (find.text(l['portForwarding']).evaluate().isEmpty) {
      final texts = find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().toList();
      fail('no port forwarding item; terminal ${find.byType(TerminalView).evaluate().length}; texts $texts');
    }
    await t.tap(find.text(l['portForwarding']).last);
    await settle(t);
    await t.tap(find.byKey(const ValueKey('sheet-add-forward')));
    await settle(t);
    await t.enterText(find.byKey(const ValueKey('fwd-local')), '$lp');
    await t.enterText(find.byKey(const ValueKey('fwd-rhost')), '127.0.0.1');
    await t.enterText(find.byKey(const ValueKey('fwd-rport')), '$panelPort');
    await t.tap(find.byKey(const ValueKey('fwd-save')));
    await t.pump();
    final rule = s.host.forwards.last;
    await waitFor(t, () {
      if (!s.forwards.isRunning(rule)) {
        final sw = find.byKey(ValueKey('fwd-${rule.id}'));
        if (sw.evaluate().isNotEmpty && s.forwards.errors[rule.id] == null) t.tap(sw);
      }
      return s.forwards.isRunning(rule);
    }, reason: 'forward running ${s.forwards.errors}');
    final path = (await execUi(t, s, 'grep -ho "WebBasePath[^ ]*\\|webBasePath=[^ ]*" /etc/x-ui/install-result.env; '
        "/usr/local/x-ui/x-ui setting -show true 2>/dev/null | grep -i webBasePath"));
    final base = RegExp(r'[Ww]eb[Bb]ase[Pp]ath[:=]\s*/?([A-Za-z0-9]+)').firstMatch(path)?.group(1);
    expect(base, isNotNull, reason: path);
    // the socket runs in the real zone, the SSH channel in the test zone:
    // pump both until the page is in
    (int, String)? page;
    Object? pageErr;
    await t.runAsync(() async {
      rawGet(s.forwards.boundPort(rule)!, '/$base/').then((v) => page = v, onError: (Object e) {
        pageErr = e;
        return (0, '');
      });
    });
    for (var i = 0; i < 100 && page == null && pageErr == null; i++) {
      await settleIo(t, 200);
    }
    expect(pageErr, isNull);
    expect(page!.$1, 200);
    expect(page!.$2.toLowerCase(), contains('<html'));
    await t.tapAt(const Offset(180, 40)); // close the sheet
    await settle(t);

    // a dropped connection: comes back by itself; the notification stays up meanwhile
    calls.clear();
    s.client!.close();
    await waitFor(t, () => s.status == SessStatus.closed, reason: 'drop noticed');
    expect(s.autoReconnectIn, isNotNull, reason: 'a reconnect is planned');
    // the reconnect timer runs on the test clock: let its seconds pass
    await t.pump(Duration(seconds: s.autoReconnectIn! + 1));
    await waitFor(t, () => s.status == SessStatus.connected, seconds: 20, reason: 'auto-reconnect ${s.error}');
    expect(calls.where((c) => c.method == 'stop'), isEmpty,
        reason: 'the keep-alive service must not stop while a reconnect is pending: $calls');
    await settleIo(t, 300);
    await t.tap(termView);
    await t.pump(const Duration(milliseconds: 400));
    await typeLine(t, 'echo back_after_drop');
    await waitText(t, s, RegExp(r'^back_after_drop', multiLine: true));
    expect(s.forwards.isRunning(rule), isTrue, reason: 'forward restarted with the session');

    // typed exit: closes for good, the service stops
    await typeLine(t, 'exit');
    await waitFor(t, () => s.status == SessStatus.closed && s.autoReconnectIn == null, reason: 'exit');
    await settleIo(t, 300);
    expect(calls.last.method, 'stop');
    // let short timers (toasts, a forward's half-close grace) run out
    await t.pump(const Duration(seconds: 6));
  }, skip: !dogfood, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('3 Windows: keyboard typing, Ctrl+C, Tab, mouse copy of the URL, right-click paste, menu', (t) async {
    await platform(t, TargetPlatform.windows);
    Store.i.settings.language = 'en';
    await Store.i.saveSettings();
    final l = S.forCode('en');
    await rootHost();
    await launch(t);
    final s = await openRoot(t, l);
    await t.tap(termView);
    await t.pump(const Duration(milliseconds: 300));
    await keys(t, 'cat /etc/x-ui/install-result.env');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await waitText(t, s, '54321');
    // v1.0.21: double-click on the value of KEY=VALUE selects + copies only it
    final ku = findCell(s, 'XUI_USERNAME=')!;
    final user = RegExp(r'XUI_USERNAME=(\S+)').firstMatch(bufferOf(s))!.group(1)!;
    final vp = cellAt(t, ku.x + 'XUI_USERNAME='.length + 1, ku.y);
    await t.tapAt(vp, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(vp, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(clipboard, user);
    await t.pump(const Duration(milliseconds: 500));
    await keys(t, 'sleep 40');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleIo(t, 300);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await keys(t, 'echo win_ok');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await waitText(t, s, RegExp(r'^win_ok', multiLine: true), seconds: 8);
    await keys(t, 'ls /usr/local/x-ui/x-u');
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await settleIo(t, 300);
    // the shell completed the name on the screen (the session's typed-line
    // tracker follows the soft keyboard only)
    await waitText(t, s, RegExp(r'ls /usr/local/x-ui/x-ui(?!\S*x-u\s*$)'), seconds: 8);
    expect(bufferOf(s), contains('ls /usr/local/x-ui/x-ui'));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await keys(t, 'echo http://127.0.0.1:54321/abcDEF123');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await waitText(t, s, RegExp(r'^http://127\.0\.0\.1:54321/abcDEF123', multiLine: true));
    // double-click on the URL: whole URL selected and copied (copy-on-select)
    final c = findCell(s, 'http://127.0.0.1:54321/abcDEF123')!;
    final p = cellAt(t, c.x + 12, c.y);
    await t.tapAt(p, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(p, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(clipboard, 'http://127.0.0.1:54321/abcDEF123');
    // right-click pastes
    await keys(t, 'echo X=');
    await t.tapAt(cellAt(t, 3, c.y), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await waitText(t, s, RegExp(r'^X=http://127\.0\.0\.1:54321/abcDEF123', multiLine: true));
    // Shift+right-click: menu with Select all / Copy link
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.tapAt(p, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(find.byKey(const ValueKey('menu-copyLink')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('menu-all')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-copy')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('menu-copy')));
    await t.pumpAndSettle();
    expect(clipboard, contains('X=http://127.0.0.1:54321/abcDEF123'));
    expect(find.byKey(const ValueKey('sel-handle-end')), findsNothing, reason: 'no touch handles on desktop');
    expect(t.takeException(), isNull);
  }, skip: !dogfood, timeout: const Timeout(Duration(minutes: 3)));
}
