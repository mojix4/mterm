// v1.0.20 screens on a 360x700 Android phone in all 9 languages: terminal
// with the key bar, the full key panel (Keys / Snippets / History / Themes),
// the session chip bar, the snippet sheet and its variables dialog,
// Customize keyboard (+ group and custom key dialogs), Keychain (+ add
// dialog), the host form with Keychain / env / remote forwarding, the SFTP
// permissions dialog and Settings. Any overflow fails the test.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/library_sync.dart';
import 'package:mterm/main.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/files_screen.dart' show PermissionsDialog;
import 'package:mterm/screens/host_edit_screen.dart';
import 'package:mterm/screens/key_panel.dart';
import 'package:mterm/screens/keyboard_screen.dart';
import 'package:mterm/screens/keychain_screen.dart';
import 'package:mterm/screens/settings_screen.dart';
import 'package:mterm/screens/terminal_screen.dart';
import 'package:mterm/session.dart';
import 'package:mterm/store.dart';

import 'support.dart';

final _vScroll = find.byWidgetPredicate(
    (w) => w is Scrollable && w.axisDirection == AxisDirection.down && w.physics is! NeverScrollableScrollPhysics);

Future<void> scrollAll(WidgetTester t) async {
  if (_vScroll.evaluate().isEmpty) return;
  await t.drag(_vScroll.last, const Offset(0, -6000));
  await t.pumpAndSettle();
  await t.drag(_vScroll.last, const Offset(0, 6000));
  await t.pumpAndSettle();
}

Future<void> push(WidgetTester t, Widget w) async {
  navKey.currentState!.push(MaterialPageRoute(builder: (_) => w));
  await t.pumpAndSettle();
}

Future<void> pop(WidgetTester t) async {
  navKey.currentState!.pop();
  await t.pumpAndSettle();
}

Future<void> tapKey(WidgetTester t, String key) async {
  if (find.byKey(ValueKey(key)).evaluate().isEmpty) {
    await t.scrollUntilVisible(find.byKey(ValueKey(key)), 200, scrollable: _vScroll.last);
  }
  await t.ensureVisible(find.byKey(ValueKey(key)).first);
  await t.pumpAndSettle();
  await t.tap(find.byKey(ValueKey(key)).first);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(installMocks);
  setUp(() async {
    await freshStore();
    LibrarySync.i.autoCheck = false;
  });

  for (final code in languageCodes) {
    testWidgets('v1.0.20 screens fit 360x700 ($code)', (t) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await setSize(t, const Size(360, 700));
      Store.i.settings.language = code;
      await Store.i.saveSettings();
      final l = S.forCode(code);
      await Store.i.upsertHost(
          Host(id: 'a', label: 'Germany server', host: '203.0.113.7', user: 'root'), HostSecret(password: 'pw'));
      await Store.i.upsertHost(Host(id: 'b', label: 'Iran-backup', host: '198.51.100.4', user: 'admin'), HostSecret());
      await Store.i.importSnippets([Snippet(id: 'v', name: 'Restart', cmd: 'systemctl restart {{service}}', folder: 'Ops')],
          replace: true);
      Store.i.addHistory('docker ps -a');
      await launch(t);

      // terminal + key bar + chip bar
      final s = Sessions.i.open(Store.i.hosts[0])..debugSetStatus(SessStatus.connected);
      final s2 = Sessions.i.open(Store.i.hosts[1])..debugSetStatus(SessStatus.closed);
      s.osId = 'ubuntu';
      await push(t, TerminalScreen(session: s));
      expect(find.byType(KeyBar), findsOneWidget);
      expect(find.byType(SessionBar), findsOneWidget);
      expect(find.byKey(const ValueKey('os-ubuntu')), findsOneWidget);
      for (final k in ['bar-snip', 'bar-pw', 'bar-joy', 'bar-clip', 'bar-panel', 'key-S-tab']) {
        expect(find.byKey(ValueKey(k)), findsOneWidget, reason: k);
      }

      // full panel, every tab
      await tapKey(t, 'bar-panel');
      expect(find.byType(KeyPanel), findsOneWidget);
      expect(find.byKey(const ValueKey('panel-key-F12')), findsOneWidget);
      await tapKey(t, 'panel-snippets');
      expect(find.byKey(const ValueKey('panel-snip-v')), findsOneWidget);
      await tapKey(t, 'panel-history');
      expect(find.byKey(const ValueKey('panel-hist-0')), findsOneWidget);
      await tapKey(t, 'panel-themes');
      expect(find.byKey(const ValueKey('host-theme-default')), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('host-font-size')), 120,
          scrollable: find.descendant(of: find.byType(KeyPanel), matching: find.byType(Scrollable)).first);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('host-font-size')), findsOneWidget);

      // snippet sheet and its variables dialog
      await tapKey(t, 'panel-snippets');
      await tapKey(t, 'panel-snip-v');
      expect(find.byKey(const ValueKey('snip-sheet-run')), findsOneWidget);
      await tapKey(t, 'snip-sheet-run');
      expect(find.byKey(const ValueKey('var-service')), findsOneWidget);
      expect(find.text(l['snippetVars']), findsOneWidget);
      await t.tap(find.text(l['cancel']).last);
      await t.pumpAndSettle();
      await tapKey(t, 'bar-panel'); // close the panel
      expect(find.byType(KeyPanel), findsNothing);

      // new session dialog
      await tapKey(t, 'session-add');
      expect(find.byKey(const ValueKey('new-session-b')), findsOneWidget);
      await t.tapAt(const Offset(5, 5));
      await t.pumpAndSettle();
      Sessions.i.close(s2);
      await t.pumpAndSettle();
      await pop(t);

      // Customize keyboard + its dialogs
      await push(t, const KeyboardScreen());
      expect(find.text(l['customizeKeyboard']), findsWidgets);
      await scrollAll(t);
      await tapKey(t, 'group-0');
      expect(find.byKey(const ValueKey('group-save')), findsOneWidget);
      await t.tap(find.text(l['cancel']).last);
      await t.pumpAndSettle();
      await tapKey(t, 'ckey-add');
      expect(find.byKey(const ValueKey('ckey-send')), findsOneWidget);
      await t.tap(find.text(l['cancel']).last);
      await t.pumpAndSettle();
      await pop(t);

      // Keychain + add dialog
      await push(t, const KeychainScreen());
      expect(find.text(l['keychainEmpty']), findsOneWidget);
      await tapKey(t, 'kc-add');
      expect(find.byKey(const ValueKey('kc-generate')), findsOneWidget);
      await tapKey(t, 'kc-generate');
      await tapKey(t, 'kc-save');
      expect(Store.i.keychain, hasLength(1));
      expect(find.byKey(ValueKey('kc-${Store.i.keychain.first.id}')), findsOneWidget);
      await pop(t);

      // host form: key auth with the Keychain, env vars, remote forwarding
      await push(t, HostEditScreen(host: Store.i.hosts[0]));
      await t.tap(find.text(l['sshKey']).first);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('keychain-field')), findsOneWidget);
      await tapKey(t, 'env-field');
      await t.enterText(find.byKey(const ValueKey('env-field')), 'LANG=en_US.UTF-8');
      await t.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await t.pumpAndSettle();
      await scrollAll(t);
      await pop(t);
      await push(t, const Scaffold(body: Center(child: ForwardRuleDialog())));
      await t.tap(find.text(l['fwdRemote']));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('fwd-sport')), findsOneWidget);
      expect(find.text(l['fwdRemoteHint']), findsOneWidget);

      // SFTP permissions dialog
      await pop(t);
      await push(t, const Scaffold(body: Center(child: PermissionsDialog(name: 'deploy.sh', mode: 0x1ed))));
      expect(find.text(l['perm_others']), findsOneWidget);

      await pop(t);

      // Settings (Android: volume keys shown)
      await push(t, const SettingsScreen());
      await scrollAll(t);
      await t.scrollUntilVisible(find.byKey(const ValueKey('double-tap-tab')), 200, scrollable: _vScroll.last);
      expect(find.text(l['volumeUp']), findsOneWidget);
      expect(find.text(l['terminalFont']), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('open-keychain')), 200, scrollable: _vScroll.last);
      expect(find.byKey(const ValueKey('auto-reconnect')), findsOneWidget);
      for (final x in List.of(Sessions.i.list)) {
        Sessions.i.close(x);
      }
    });
  }
}
