// v1.0.21 touch selection on the real TerminalView (Android at 360x700 and
// Windows via debugDefaultTargetPlatformOverride): long press selects the
// whole URL that wraps onto the next row, long press + drag extends the
// selection (no arrow keys unless switched on), selection handles, the edit
// menu (Copy / Paste / Select line / screen / all / Copy link / Open link),
// the Settings switch, desktop mouse selection + copy-on-select unchanged,
// and the menu at 360x700 in all 9 languages.
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/screens/key_panel.dart' show KeyBar;
import 'package:mterm/l10n.dart';
import 'package:mterm/library_sync.dart';
import 'package:mterm/main.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/terminal_screen.dart';
import 'package:mterm/selection.dart';
import 'package:mterm/links.dart' show cellText;
import 'package:mterm/session.dart';
import 'package:mterm/store.dart';
import 'package:xterm/xterm.dart';

import 'support.dart';

const url = 'https://203.0.113.9:2053/AbCdEfGhIjKlMnOpQrSt';
const installOut = 'Panel Installation Complete!\r\n'
    'Username:    demoUser01\r\n'
    'Password:    demoPass02\r\n'
    'Access URL:  $url\r\n'
    'API Token:   tok_ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghij0123\r\n'
    'Install result written to /etc/x-ui/install-result.env (mode 600).\r\n';

Future<void> lang(String code) async {
  Store.i.settings.language = code;
  await Store.i.saveSettings();
}

Future<void> platform(WidgetTester t, TargetPlatform p) async {
  debugDefaultTargetPlatformOverride = p;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  await setSize(t, p == TargetPlatform.windows ? const Size(1280, 800) : const Size(360, 700),
      dpr: p == TargetPlatform.windows ? 1 : 3);
}

Future<TermSession> openLive(WidgetTester t, List<String> sent, {String out = installOut}) async {
  await launch(t);
  final s = Sessions.i.open(Store.i.hosts.first)..debugSetStatus(SessStatus.connected);
  s.debugOnSend = sent.add;
  navKey.currentState!.push(MaterialPageRoute(builder: (_) => TerminalScreen(session: s)));
  await t.pumpAndSettle();
  s.terminal.write(out);
  await t.pumpAndSettle();
  return s;
}

TerminalController ctl(WidgetTester t) => t.widget<TerminalView>(find.byType(TerminalView).first).controller!;

String selected(WidgetTester t, TermSession s) {
  final r = ctl(t).selection;
  return r == null ? '' : selectionText(s.terminal.buffer, r);
}

/// Global centre of cell ([x], [y]).
Offset cellAt(WidgetTester t, int x, int y) {
  final r = t.state<TerminalViewState>(find.byType(TerminalView).first).renderTerminal;
  final cs = r.cellSize;
  return r.localToGlobal(r.getOffset(CellOffset(x, y)) + Offset(cs.width / 2, cs.height / 2));
}

/// Cell where [text] starts in the buffer (first match).
CellOffset find1(TermSession s, String text) {
  final b = s.terminal.buffer;
  for (var y = 0; y < b.lines.length; y++) {
    final x = cellText(b.lines[y], b.viewWidth).indexOf(text);
    if (x >= 0) return CellOffset(x, y);
  }
  throw StateError('$text not on screen');
}

/// Finger position (the drag starts at the handle's centre) that makes the
/// start / end handle point at cell ([x], [y]): the handle aims at the middle
/// of the character next to it, half a row above its anchor.
Offset handleFinger(WidgetTester t, bool start, int x, int y) {
  final r = t.state<TerminalViewState>(find.byType(TerminalView).first).renderTerminal;
  final sx = start ? 1 : -1;
  // centre of a 48 px handle placed 4 px above its anchor = anchor + 20
  return cellAt(t, x, y) + Offset(-sx * (r.cellSize.width / 2 - 1), 20 + r.lineHeight / 2);
}

/// Drags a selection handle to point at cell ([x], [y]).
Future<TestGesture> dragHandle(WidgetTester t, bool start, int x, int y, {bool up = true}) async {
  final from = t.getCenter(find.byKey(ValueKey(start ? 'sel-handle-start' : 'sel-handle-end')));
  final to = handleFinger(t, start, x, y);
  final g = await t.startGesture(from);
  await t.pump();
  for (var i = 1; i <= 4; i++) {
    await g.moveTo(Offset.lerp(from, to, i / 4)!);
    await t.pump();
  }
  if (up) {
    await g.up();
    await t.pumpAndSettle();
  }
  return g;
}

Future<TestGesture> longPress(WidgetTester t, Offset at) async {
  final g = await t.startGesture(at);
  await t.pump(const Duration(milliseconds: 600));
  return g;
}

Future<void> tapKeyBar(WidgetTester t, String key) async {
  final f = find.byKey(ValueKey(key));
  await t.tap(f.first);
  await t.pump(const Duration(milliseconds: 100));
}

Future<void> closeMenu(WidgetTester t) async {
  await t.tapAt(const Offset(5, 5));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(installMocks);
  setUp(() async {
    await freshStore();
    LibrarySync.i.autoCheck = false;
    await lang('en');
    await Store.i
        .upsertHost(Host(id: 'a', label: 'alpha', host: '203.0.113.7', user: 'root'), HostSecret(password: 'x'));
  });
  tearDown(() {
    for (final s in List.of(Sessions.i.list)) {
      Sessions.i.close(s);
    }
  });

  testWidgets('Android: long press on "https" selects the whole wrapped URL; Copy puts it on the clipboard in one line',
      (t) async {
    await platform(t, TargetPlatform.android);
    final sent = <String>[];
    final s = await openLive(t, sent);
    final c = find1(s, 'https');
    expect(s.terminal.buffer.lines[c.y + 1].isWrapped, isTrue, reason: 'the URL wraps at 360 px');
    final g = await longPress(t, cellAt(t, c.x + 1, c.y));
    expect(selected(t, s), url);
    await g.up();
    await t.pumpAndSettle();
    for (final k in ['copy', 'paste', 'line', 'screen', 'all', 'copyLink', 'openLink']) {
      expect(find.byKey(ValueKey('menu-$k')), findsOneWidget, reason: k);
    }
    await t.tap(find.byKey(const ValueKey('menu-copy')));
    await t.pumpAndSettle();
    expect(clipboard, url);
    expect(clipboard, isNot(contains('\n')));
    expect(ctl(t).selection, isNull);
    expect(sent, isEmpty);
    // the "Copied" message floats above the key bar instead of covering it
    final toastRect = t.getRect(find.text('Copied'));
    final barTop = t.getRect(find.byType(KeyBar)).top;
    expect(toastRect.bottom, lessThanOrEqualTo(barTop), reason: 'toast $toastRect, key bar top $barTop');
    await tapKeyBar(t, 'bar-pw');
    await t.pump(const Duration(milliseconds: 300));
    expect(sent, ['x'], reason: 'the key bar still takes taps right after copying');
    sent.clear();

    // long press on the wrapped second half: same URL; Open link
    final opened = <String>[];
    final old = openLink;
    openLink = (u) async => opened.add(u);
    addTearDown(() => openLink = old);
    final g2 = await longPress(t, cellAt(t, 2, c.y + 1));
    await g2.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-openLink')));
    await t.pumpAndSettle();
    expect(opened, [url]);

    // username / password values: plain tokens
    final u = find1(s, 'demoUser01');
    final g3 = await longPress(t, cellAt(t, u.x + 3, u.y));
    expect(selected(t, s), 'demoUser01');
    await g3.up();
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('menu-copyLink')), findsNothing, reason: 'not a link');
    await closeMenu(t);
    // file path
    final p = find1(s, '/etc/x-ui');
    final g4 = await longPress(t, cellAt(t, p.x + 2, p.y));
    expect(selected(t, s), '/etc/x-ui/install-result.env');
    await g4.up();
    await t.pumpAndSettle();
    await closeMenu(t);
  });

  testWidgets('Android: long press + drag extends the selection (no arrow keys by default)', (t) async {
    await platform(t, TargetPlatform.android);
    expect(Store.i.settings.longPressArrows, isFalse);
    final sent = <String>[];
    final s = await openLive(t, sent);
    final a = find1(s, 'Username');
    final g = await longPress(t, cellAt(t, a.x + 1, a.y));
    expect(selected(t, s), 'Username');
    final p = find1(s, 'demoPass02');
    await g.moveTo(cellAt(t, p.x + 1, p.y));
    await t.pump();
    expect(selected(t, s), 'Username:    demoUser01\nPassword:    demoPass02');
    // further down into the wrapped URL: the whole URL joins the selection
    final h = find1(s, 'https');
    await g.moveTo(cellAt(t, 3, h.y + 1));
    await t.pump();
    expect(selected(t, s), endsWith('Access URL:  $url'));
    await g.up();
    await t.pumpAndSettle();
    expect(sent, isEmpty, reason: 'no arrow keys');
    expect(find.byKey(const ValueKey('menu-copy')), findsOneWidget, reason: 'menu after letting go');
    await t.tap(find.byKey(const ValueKey('menu-copy')));
    await t.pumpAndSettle();
    expect(clipboard, startsWith('Username:'));
    expect(clipboard, endsWith(url));
  });

  testWidgets('Android: selection handles move the start and end across rows', (t) async {
    await platform(t, TargetPlatform.android);
    final sent = <String>[];
    final s = await openLive(t, sent);
    final a = find1(s, 'Access');
    final g = await longPress(t, cellAt(t, a.x + 1, a.y));
    await g.up();
    await t.pumpAndSettle();
    await closeMenu(t); // a tap at the top-left only dismisses the menu
    expect(selected(t, s), 'Access');
    expect(find.byKey(const ValueKey('sel-handle-start')), findsOneWidget);
    expect(find.byKey(const ValueKey('sel-handle-end')), findsOneWidget);

    // drag the end handle down to the wrapped URL (row below "https")
    final h = find1(s, 'https');
    await dragHandle(t, false, 8, h.y + 1);
    final sel1 = selected(t, s);
    expect(url.startsWith(sel1.replaceFirst('Access URL:  ', '')), isTrue, reason: sel1);
    expect(sel1.length, greaterThan('Access URL:  https://203'.length));
    expect(selected(t, s), startsWith('Access URL:  https://'));
    expect(selected(t, s), isNot(contains('\n')), reason: 'still one logical line');
    expect(find.byKey(const ValueKey('menu-copy')), findsOneWidget, reason: 'menu after a handle drag');
    await closeMenu(t);

    // the start handle up to "Password"
    final pw = find1(s, 'Password');
    await dragHandle(t, true, pw.x, pw.y);
    expect(selected(t, s), startsWith('Password:    demoPass02\nAccess URL:  https://'));
    await closeMenu(t);
    expect(sent, isEmpty);

    // a plain tap on the terminal clears the selection and the handles
    await t.tapAt(cellAt(t, 5, find1(s, 'Install').y));
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    expect(ctl(t).selection, isNull);
    expect(find.byKey(const ValueKey('sel-handle-end')), findsNothing);
  });

  testWidgets('Android: Select line / Select all from the menu, Paste sends the clipboard', (t) async {
    await platform(t, TargetPlatform.android);
    final sent = <String>[];
    final s = await openLive(t, sent);
    final h = find1(s, 'https');
    var g = await longPress(t, cellAt(t, 2, h.y + 1));
    await g.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-line')));
    await t.pumpAndSettle();
    expect(selected(t, s), 'Access URL:  $url');
    expect(find.byKey(const ValueKey('menu-copy')), findsOneWidget, reason: 'menu opens again with Copy');
    await t.tap(find.byKey(const ValueKey('menu-copy')));
    await t.pumpAndSettle();
    expect(clipboard, 'Access URL:  $url');

    g = await longPress(t, cellAt(t, 2, 0));
    await g.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-all')));
    await t.pumpAndSettle();
    expect(selected(t, s), installOut.replaceAll('\r\n', '\n').trimRight());
    await t.tap(find.byKey(const ValueKey('menu-screen')));
    await t.pumpAndSettle();
    expect(selected(t, s), startsWith('Panel Installation Complete!'));
    await closeMenu(t);

    clipboard = url;
    g = await longPress(t, cellAt(t, 2, 0));
    await g.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-paste')));
    await t.pumpAndSettle();
    expect(sent.join(), contains(url));
  });

  testWidgets('Android: dragging a selection to the top edge scrolls back through the scrollback', (t) async {
    await platform(t, TargetPlatform.android);
    final sent = <String>[];
    final s = await openLive(t, sent, out: [for (var i = 0; i < 120; i++) 'line$i'].join('\r\n'));
    final view = find.byType(TerminalView).first;
    final scroll = t.widget<TerminalView>(view).scrollController!;
    final before = scroll.position.pixels;
    expect(before, greaterThan(0));
    final top = t.getTopLeft(view);
    final r = t.state<TerminalViewState>(view).renderTerminal;
    final mid = r.globalToLocal(t.getCenter(view));
    final c = r.getCellOffset(mid);
    final g = await longPress(t, r.localToGlobal(r.getOffset(CellOffset(1, c.y)) + const Offset(4, 8)));
    final first = selected(t, s);
    expect(first, startsWith('line'));
    await g.moveTo(top + const Offset(20, 3));
    for (var i = 0; i < 10; i++) {
      await t.pump(const Duration(milliseconds: 60));
    }
    expect(scroll.position.pixels, lessThan(before), reason: 'scrolled up');
    final sel = ctl(t).selection!.normalized;
    expect(sel.begin.y, lessThan(c.y - 5));
    await g.up();
    await t.pumpAndSettle();
    await closeMenu(t);
    expect(sent, isEmpty);
  });

  testWidgets('Android: sideways on the joystick in the scrolling key bar sends ← / → (bar does not scroll)', (t) async {
    await platform(t, TargetPlatform.android);
    final sent = <String>[];
    await openLive(t, sent);
    final bar = t.state<ScrollableState>(
        find.descendant(of: find.byType(KeyBar), matching: find.byType(Scrollable)).first);
    await t.drag(find.byKey(const ValueKey('bar-joy')), const Offset(-60, 0));
    await t.pump();
    expect(sent, isNotEmpty);
    expect(sent.toSet(), {'\x1b[D'});
    expect(bar.position.pixels, 0);
    sent.clear();
    await t.drag(find.byKey(const ValueKey('bar-joy')), const Offset(60, 0));
    await t.pump();
    expect(sent.toSet(), {'\x1b[C'});
    expect(bar.position.pixels, 0, reason: 'the bar stayed put');
  });

  testWidgets('Android: Settings > Terminal has the long-press arrows switch (off), it is saved', (t) async {
    await platform(t, TargetPlatform.android);
    await launch(t);
    final l = S.forCode('en');
    await t.tap(find.text(l['navSettings']).last);
    await t.pumpAndSettle();
    final sw = find.byKey(const ValueKey('long-press-arrows'));
    final v = find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down && w.physics is! NeverScrollableScrollPhysics);
    await t.scrollUntilVisible(sw, 200, scrollable: v.last);
    await t.pumpAndSettle();
    expect(find.text(l['longPressArrows']), findsOneWidget);
    expect(t.widget<SwitchListTile>(sw).value, isFalse);
    await t.tap(sw);
    await t.pumpAndSettle();
    expect(Store.i.settings.longPressArrows, isTrue);
    await reloadStore();
    expect(Store.i.settings.longPressArrows, isTrue, reason: 'persisted');
  });

  testWidgets('Windows: mouse drag still selects + copies on select, no handles; Shift+right-click menu has Select all',
      (t) async {
    await platform(t, TargetPlatform.windows);
    final sent = <String>[];
    final s = await openLive(t, sent);
    final u = find1(s, 'Username');
    final a = cellAt(t, u.x, u.y), b = cellAt(t, u.x + 7, u.y);
    final g = await t.startGesture(a, kind: PointerDeviceKind.mouse);
    await t.pump();
    await g.moveTo(Offset.lerp(a, b, 0.4)!);
    await t.pump();
    await g.moveTo(b);
    await t.pump();
    await g.up();
    await t.pumpAndSettle();
    expect(clipboard, 'Username');
    expect(find.byKey(const ValueKey('sel-handle-end')), findsNothing);
    // double-click on the URL selects all of it (URL characters are part of the word)
    final h = find1(s, 'https');
    await t.tapAt(cellAt(t, h.x + 10, h.y), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 50));
    await t.tapAt(cellAt(t, h.x + 10, h.y), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(clipboard, url);
    await simulateKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.tapAt(cellAt(t, 3, h.y), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    await simulateKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(find.byKey(const ValueKey('menu-all')), findsOneWidget);
    expect(find.byKey(const ValueKey('menu-copyLink')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('menu-copyLink')));
    await t.pumpAndSettle();
    expect(clipboard, url);
    expect(sent, isEmpty);
  });

  // ---- v1.0.21 user report: select only PART of a line (the value of PASS=)
  const envOut = 'root@vm:~# cat /opt/app/monitor.env\r\n'
      'USER=admin\r\n'
      'PASS=Xy7pQwErTy9z\r\n'
      'PORT=2702\r\n'
      'root@vm:~# ';

  testWidgets('Android 360x700: long press on the value of PASS= selects only the value; on the key only the key',
      (t) async {
    await platform(t, TargetPlatform.android);
    final sent = <String>[];
    final s = await openLive(t, sent, out: envOut);
    final p = find1(s, 'PASS=');
    var g = await longPress(t, cellAt(t, p.x + 8, p.y));
    expect(selected(t, s), 'Xy7pQwErTy9z');
    await g.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-copy')));
    await t.pumpAndSettle();
    expect(clipboard, 'Xy7pQwErTy9z', reason: 'exactly the value: no key, no "=", no newline');

    g = await longPress(t, cellAt(t, p.x + 1, p.y));
    expect(selected(t, s), 'PASS');
    await g.up();
    await t.pumpAndSettle();
    await closeMenu(t);

    final u = find1(s, 'USER=');
    g = await longPress(t, cellAt(t, u.x + 6, u.y));
    expect(selected(t, s), 'admin');
    await g.up();
    await t.pumpAndSettle();
    await closeMenu(t);
    final o = find1(s, 'PORT=');
    g = await longPress(t, cellAt(t, o.x + 7, o.y));
    expect(selected(t, s), '2702');
    await g.up();
    await t.pumpAndSettle();
    await closeMenu(t);
    expect(sent, isEmpty);
  });

  testWidgets('Android 360x700: handles shrink a whole-line selection to a middle substring, one character at a time',
      (t) async {
    await platform(t, TargetPlatform.android);
    final sent = <String>[];
    final s = await openLive(t, sent);
    final pw = find1(s, 'Password:');
    final g = await longPress(t, cellAt(t, pw.x + 2, pw.y));
    await g.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-line')));
    await t.pumpAndSettle();
    expect(selected(t, s), 'Password:    demoPass02');
    await closeMenu(t);
    final v = find1(s, 'demoPass02');

    // the handles are finger-sized (>= 48 px) at 360x700
    final hr = t.getRect(find.byKey(const ValueKey('sel-handle-start')));
    expect(hr.width, greaterThanOrEqualTo(48));
    expect(hr.height, greaterThanOrEqualTo(48));

    // start handle -> "d" of demoPass02 (same row); a magnifier shows while dragging
    final g2 = await dragHandle(t, true, v.x, v.y, up: false);
    expect(find.byKey(const ValueKey('sel-magnifier')), findsOneWidget);
    expect(selected(t, s), 'demoPass02');
    await g2.up();
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('sel-magnifier')), findsNothing);
    await closeMenu(t);

    // end handle -> the "s" before "02": one character at a time
    await dragHandle(t, false, v.x + 7, v.y);
    expect(selected(t, s), 'demoPass');
    await closeMenu(t);
    await dragHandle(t, false, v.x + 6, v.y);
    expect(selected(t, s), 'demoPas');
    await closeMenu(t);
    await dragHandle(t, true, v.x + 1, v.y);
    expect(selected(t, s), 'emoPas');
    await closeMenu(t);

    // a touch on a handle without moving changes nothing
    final eh = t.getCenter(find.byKey(const ValueKey('sel-handle-end')));
    final g3 = await t.startGesture(eh);
    await t.pump();
    await g3.up();
    await t.pumpAndSettle();
    expect(selected(t, s), 'emoPas');
    await closeMenu(t);

    // dragging the start handle past the end handle swaps the ends
    await dragHandle(t, true, v.x + 9, v.y);
    expect(selected(t, s), 's02', reason: 'from the old end to the character under the finger');
    await closeMenu(t);
    await dragHandle(t, false, v.x + 4, v.y);
    expect(selected(t, s), 'Pas', reason: 'the end handle dragged before the start swaps too');

    // Copy gives exactly these characters
    await t.tap(find.byKey(const ValueKey('menu-copy')));
    await t.pumpAndSettle();
    expect(clipboard, 'Pas');
    expect(sent, isEmpty);
  });

  testWidgets('Windows: mouse drag over the value of PASS= copies exactly it; double-click selects only the value; '
      'Ctrl+Shift+C copies without trailing blanks or newline', (t) async {
    await platform(t, TargetPlatform.windows);
    final sent = <String>[];
    final s = await openLive(t, sent, out: envOut);
    final p = find1(s, 'PASS=');
    final a = cellAt(t, p.x + 5, p.y), b = cellAt(t, p.x + 16, p.y);
    final g = await t.startGesture(a, kind: PointerDeviceKind.mouse);
    await t.pump();
    await g.moveTo(Offset.lerp(a, b, 0.5)!);
    await t.pump();
    await g.moveTo(b);
    await t.pump();
    await g.up();
    await t.pumpAndSettle();
    expect(clipboard, 'Xy7pQwErTy9z', reason: 'copy on select, character precise');
    // a middle part only
    final c0 = cellAt(t, p.x + 7, p.y), c1 = cellAt(t, p.x + 10, p.y);
    final g1 = await t.startGesture(c0, kind: PointerDeviceKind.mouse);
    await t.pump();
    await g1.moveTo(Offset.lerp(c0, c1, 0.5)!);
    await t.pump();
    await g1.moveTo(c1);
    await t.pump();
    await g1.up();
    await t.pumpAndSettle();
    expect(clipboard, '7pQw');

    // double-click on the value: only the value (xterm alone would take PASS=...)
    clipboard = null;
    await t.pump(const Duration(milliseconds: 500));
    await t.tapAt(cellAt(t, p.x + 9, p.y), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(cellAt(t, p.x + 9, p.y), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(selected(t, s), 'Xy7pQwErTy9z');
    expect(clipboard, 'Xy7pQwErTy9z');
    // double-click on the key: the key
    await t.pump(const Duration(milliseconds: 500));
    await t.tapAt(cellAt(t, p.x + 1, p.y), kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 60));
    await t.tapAt(cellAt(t, p.x + 1, p.y), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(selected(t, s), 'PASS');

    // a selection running past the line end: Ctrl+Shift+C copies no trailing blanks / newline
    Store.i.settings.copyOnSelect = false;
    final ctrl = ctl(t);
    final buf = s.terminal.buffer;
    ctrl.setSelection(buf.createAnchor(p.x, p.y), buf.createAnchor(0, p.y + 1));
    await t.pump();
    clipboard = null;
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyC);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(clipboard, 'PASS=Xy7pQwErTy9z');
    expect(sent, isEmpty);
  });

  testWidgets('Android: after `clear` (ESC[3J) long press + Copy still copies the value (xterm row numbering fixed)',
      (t) async {
    await platform(t, TargetPlatform.android);
    final sent = <String>[];
    final s = await openLive(t, sent, out: installOut * 12);
    s.debugOutput('root@vm:~# clear\r\n\x1b[H\x1b[2J');
    s.debugOutput('\x1b[3J'); // split from the rest, as it can arrive
    s.debugOutput(envOut);
    await t.pumpAndSettle();
    final p = find1(s, 'PASS=');
    final g = await longPress(t, cellAt(t, p.x + 8, p.y));
    expect(selected(t, s), 'Xy7pQwErTy9z');
    await g.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-copy')));
    await t.pumpAndSettle();
    expect(clipboard, 'Xy7pQwErTy9z');
    expect(sent, isEmpty);
  });

  group('edit menu fits 360x700 in every language', () {
    for (final code in languageCodes) {
      testWidgets(code, (t) async {
        await platform(t, TargetPlatform.android);
        await lang(code);
        final sent = <String>[];
        final s = await openLive(t, sent);
        final h = find1(s, 'https');
        final g = await longPress(t, cellAt(t, h.x + 1, h.y));
        await g.up();
        await t.pumpAndSettle();
        final l = S.forCode(code);
        for (final k in ['copy', 'paste', 'selectLine', 'selectScreen', 'selectAll', 'copyLink', 'openLink']) {
          final f = find.text(l[k]);
          expect(f, findsOneWidget, reason: '$code $k');
          final r = t.getRect(f);
          expect(r.left >= 0 && r.right <= 360 && r.top >= 0 && r.bottom <= 700, isTrue, reason: '$code $k $r');
        }
        expect(t.takeException(), isNull);
        await closeMenu(t);
      });
    }
  });

  test('platform override is reset between tests', () {
    expect(debugDefaultTargetPlatformOverride, isNull);
  });
}
