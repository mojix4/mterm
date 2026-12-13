// The main screens in Windows mode (desktop window 1280x800) and Android mode
// (phone 360x700) via debugDefaultTargetPlatformOverride: terminal (live,
// closed, failed), settings, the server tools tabs (Docker, Cron, Domains,
// History and the older ones) and the Commands tab must render without
// overflow and with the right platform behaviour.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/library_sync.dart';
import 'package:mterm/main.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/terminal_screen.dart';
import 'package:mterm/session.dart';
import 'package:mterm/store.dart';
import 'package:xterm/xterm.dart';

import 'support.dart';
import 'tools_more_ui_test.dart' show openTools, goTab;

final _vScroll = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);

final modes = ValueVariant<TargetPlatform>({TargetPlatform.windows, TargetPlatform.android});

Future<void> sizeFor(WidgetTester t, TargetPlatform p) =>
    p == TargetPlatform.windows ? setSize(t, const Size(1280, 800), dpr: 1) : setSize(t, const Size(360, 700));

Future<void> scrollAll(WidgetTester t) async {
  if (_vScroll.evaluate().isEmpty) return;
  await t.drag(_vScroll.last, const Offset(0, -5000));
  await t.pumpAndSettle();
  await t.drag(_vScroll.last, const Offset(0, 5000));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(installMocks);
  setUp(() async {
    await freshStore();
    LibrarySync.i.autoCheck = false;
  });

  for (final code in ['en', 'fa']) {
    testWidgets('terminal, settings, tools and commands ($code)', (t) async {
      final p = modes.currentValue!;
      // TargetPlatformVariant-like: set and reset the override ourselves
      debugDefaultTargetPlatformOverride = p;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await sizeFor(t, p);
      Store.i.settings.language = code;
      await Store.i.saveSettings();
      final l = S.forCode(code);
      final win = p == TargetPlatform.windows;
      expect(isDesktop, win);
      expect(copyOnSelectActive, win);
      await Store.i.upsertHost(Host(id: 'a', label: 'Germany', host: '203.0.113.7', user: 'root'), HostSecret());
      await launch(t);

      // terminal: live, then closed, then failed
      final s = Sessions.i.open(Store.i.hosts.first)..debugSetStatus(SessStatus.connected);
      navKey.currentState!.push(MaterialPageRoute(builder: (_) => TerminalScreen(session: s)));
      await t.pumpAndSettle();
      expect(find.byType(TerminalView), findsOneWidget);
      final tv = t.widget<TerminalView>(find.byType(TerminalView).first);
      expect(tv.hardwareKeyboardOnly, win, reason: 'Windows reads keys straight from the keyboard');
      expect(tv.onSecondaryTapUp, isNotNull);
      s.terminal.write('root@vps:~# ls\r\n');
      await t.pumpAndSettle();
      s.debugSetStatus(SessStatus.closed);
      await t.pumpAndSettle();
      expect(find.text(l['reconnect']), findsOneWidget);
      s.debugFail(const SocketExceptionLike());
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('conn-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('conn-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('conn-edit')), findsOneWidget);
      Sessions.i.close(s);
      await navKey.currentState!.maybePop();
      await t.pumpAndSettle();

      // settings, whole list
      await t.tap(find.text(l['navSettings']).last);
      await t.pumpAndSettle();
      await scrollAll(t);
      if (win) {
        await t.scrollUntilVisible(find.byKey(const ValueKey('copy-on-select')), 200, scrollable: _vScroll.last);
        expect(find.byKey(const ValueKey('copy-on-select')), findsOneWidget);
      } else {
        await t.drag(_vScroll.last, const Offset(0, -6000));
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('copy-on-select')), findsNothing);
      }

      // Commands tab: my commands and ready commands
      await t.tap(find.text(l['navSnippets']).last);
      await t.pumpAndSettle();
      await t.tap(find.text(l['readyCommands']));
      await t.pumpAndSettle();
      await scrollAll(t);

      // server tools, every tab including the v1.0.19 ones
      await openTools(t);
      for (final id in ['procs', 'services', 'ports', 'security', 'docker', 'cron', 'domains', 'history']) {
        await goTab(t, id);
        await scrollAll(t);
      }
      await goTab(t, 'docker');
      await t.tap(find.text(l['dockerImages']));
      await t.pumpAndSettle();
      await scrollAll(t);
      await t.pump(const Duration(seconds: 3));
      await t.pumpWidget(const SizedBox());
    }, variant: modes);
  }
}

/// A connect error without errno (any OS): shown as the generic case.
class SocketExceptionLike implements Exception {
  const SocketExceptionLike();
  @override
  String toString() => 'SocketException: Connection failed (OS Error: unexpected, errno = 9999)';
}
