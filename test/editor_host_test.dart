// SFTP editor (find / replace, undo / redo, local snapshots) and host form
// additions (key file / format detection, ~/.ssh/config import).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/device_files.dart' as files;
import 'package:mterm/editor_tools.dart';
import 'package:mterm/keys.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/main.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/files_screen.dart';
import 'package:mterm/screens/host_edit_screen.dart';
import 'package:mterm/screens/ssh_config_import_screen.dart';
import 'package:mterm/session_log.dart' as slog;
import 'package:mterm/ssh_config.dart';
import 'package:mterm/store.dart';

import 'support.dart';

const sshConfig = '''
# work servers
Host *
  User admin
  ServerAliveInterval 30

Host bastion
  HostName 198.51.100.10
  Port 2222

Host app app-alias
  HostName 10.0.0.5
  User deploy
  IdentityFile ~/.ssh/id_app
  ProxyJump bastion

Host *.lan web-?
  User nobody

Match host foo
  User ignored

Host plain
  Port = 2200 # comment
''';

Future<void> goBack(WidgetTester t) async {
  await navKey.currentState!.maybePop();
  await t.pumpAndSettle();
}

void main() {
  setUpAll(installMocks);
  setUp(freshStore);

  group('editor helpers', () {
    test('find and replace', () {
      expect(findMatches('Foo foo FOO', 'foo'), [0, 4, 8]);
      expect(findMatches('Foo foo FOO', 'foo', caseSensitive: true), [4]);
      expect(findMatches('aaaa', 'aa'), [0, 2], reason: 'no overlaps');
      expect(findMatches('abc', ''), isEmpty);
      expect(replaceAllMatches('listen 80;\nlisten 80;', '80', '8080'), ('listen 8080;\nlisten 8080;', 2));
      expect(replaceAllMatches('abc', 'x', 'y'), ('abc', 0));
      expect(nextMatch([3, 10, 20], 11), 2);
      expect(nextMatch([3, 10, 20], 21), 0, reason: 'wraps');
      expect(nextMatch(const [], 0), -1);
    });

    test('snapshots: newest first, at most 10 per file, per server', () async {
      final root = await Directory.systemTemp.createTemp('snap');
      addTearDown(() => root.delete(recursive: true));
      for (var i = 0; i < 12; i++) {
        await takeSnapshot('h1', '/etc/nginx/nginx.conf', 'v$i', root: root, now: DateTime.utc(2026, 1, 1, 0, 0, i));
      }
      await takeSnapshot('h2', '/etc/nginx/nginx.conf', 'other', root: root);
      final l = await listSnapshots('h1', '/etc/nginx/nginx.conf', root: root);
      expect(l, hasLength(maxSnapshotsPerFile));
      expect(await l.first.file.readAsString(), 'v11');
      expect(await l.last.file.readAsString(), 'v2');
      expect(await listSnapshots('h1', '/etc/hosts', root: root), isEmpty);
      expect(await listSnapshots('h2', '/etc/nginx/nginx.conf', root: root), hasLength(1));
      final d = await snapshotDir('h1', '/../../etc/passwd', root: root);
      expect(d.path.startsWith(root.path), isTrue);
      expect(d.path.contains('..${Platform.pathSeparator}'), isFalse);
    });
  });

  group('host form helpers', () {
    test('~/.ssh/config parsing', () {
      final h = parseSshConfig(sshConfig);
      expect(h.map((e) => e.alias), ['bastion', 'app', 'app-alias', 'plain']);
      final b = h.first;
      expect((b.address, b.port, b.user), ('198.51.100.10', 2222, 'admin'), reason: 'User from Host *');
      final app = h[1];
      expect((app.address, app.user, app.identityFile, app.proxyJump), ('10.0.0.5', 'deploy', '~/.ssh/id_app', 'bastion'));
      expect(h[2].address, '10.0.0.5');
      expect(h.last.port, 2200);
      expect(h.last.address, 'plain');
      expect(parseSshConfig('Host *\n User x\n'), isEmpty);
    });

    test('import creates servers, links ProxyJump, skips what is saved', () {
      final found = parseSshConfig(sshConfig);
      final existing = [Host(id: 'old', label: 'Old', host: '198.51.100.10', port: 2222, user: 'admin')];
      expect(isAlreadySaved(found.first, existing), isTrue);
      var i = 0;
      final out = hostsFromSshConfig(found, {'app', 'plain'}, existing, ids: () => 'n${i++}');
      expect(out.map((h) => h.label), ['app', 'plain']);
      expect(out.first.jumpHostId, 'old', reason: 'bastion matched an existing server by address');
      expect(out.first.auth, 'password');
      expect(out.last.user, 'admin');
      i = 0;
      final both = hostsFromSshConfig(found, {'bastion', 'app'}, const [], ids: () => 'n${i++}');
      expect(both[1].jumpHostId, both[0].id);
    });

    test('key format detection', () {
      final k = generateEd25519();
      expect(detectKeyFormat(k.privatePem), (KeyFormat.openssh, false));
      const enc = '-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0\n'
          '-----END OPENSSH PRIVATE KEY-----';
      expect(detectKeyFormat(enc), (KeyFormat.openssh, true));
      expect(detectKeyFormat('-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\nx\n-----END RSA PRIVATE KEY-----'),
          (KeyFormat.pemRsa, true));
      expect(detectKeyFormat('-----BEGIN EC PRIVATE KEY-----\nx\n').$1, KeyFormat.pemEc);
      expect(detectKeyFormat('-----BEGIN PRIVATE KEY-----\nx').$1, KeyFormat.pkcs8);
      expect(detectKeyFormat('PuTTY-User-Key-File-3: ssh-ed25519\nEncryption: none').$1, KeyFormat.putty);
      expect(detectKeyFormat(k.publicLine).$1, KeyFormat.publicKey);
      expect(detectKeyFormat('hello').$1, KeyFormat.unknown);
      expect(detectKeyFormat('  ').$1, KeyFormat.none);
    });
  });

  testWidgets('editor: find, replace, undo/redo; snapshot of the server version before save; restore', (t) async {
    await setSize(t, const Size(390, 844));
    Store.i.settings.language = 'en';
    await Store.i.saveSettings();
    final l = S.forCode('en');
    final docs = Directory.systemTemp.createTempSync('docs');
    final orig = slog.appDocsDir;
    slog.appDocsDir = () async => docs;
    addTearDown(() {
      slog.appDocsDir = orig;
      docs.deleteSync(recursive: true);
    });
    final writes = <String>[];
    await launch(t);
    navKey.currentState!.push(MaterialPageRoute(
        builder: (_) => TextEditorScreen(
            path: '/etc/nginx/sites-available/panel',
            initial: 'listen 80;\nserver_name a;\nlisten 80;\n',
            hostId: 'h1',
            writer: (p, text) async => writes.add(text))));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('editor-find')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('find-field')), '80');
    await t.pumpAndSettle();
    expect(find.text('1/2'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('find-next')));
    await t.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('replace-field')), '8080');
    await t.tap(find.byKey(const ValueKey('replace-one')));
    await t.pumpAndSettle();
    String text() => t.widget<TextField>(find.byKey(const ValueKey('editor-field'))).controller!.text;
    expect(text(), 'listen 80;\nserver_name a;\nlisten 8080;\n');
    await t.enterText(find.byKey(const ValueKey('find-field')), 'server_name a');
    await t.enterText(find.byKey(const ValueKey('replace-field')), 'server_name b');
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('replace-all')));
    await t.pumpAndSettle();
    expect(text(), 'listen 80;\nserver_name b;\nlisten 8080;\n');
    expect(find.text(l.f('replacedN', {'n': '1'})), findsOneWidget);
    // undo / redo (typing into the editor)
    await t.enterText(find.byKey(const ValueKey('editor-field')), 'changed');
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 1)); // undo history groups edits by time
    await t.tap(find.byKey(const ValueKey('editor-undo')));
    await t.pumpAndSettle();
    expect(text(), isNot('changed'));
    await t.tap(find.byKey(const ValueKey('editor-redo')));
    await t.pumpAndSettle();
    expect(text(), 'changed');
    // save: the server's version is kept locally first
    await t.tap(find.byKey(const ValueKey('editor-save')));
    for (var i = 0; i < 60 && writes.isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(writes, ['changed']);
    final snaps = await t.runAsync(() => listSnapshots('h1', '/etc/nginx/sites-available/panel'));
    expect(snaps, hasLength(1));
    expect(await t.runAsync(() => snaps!.first.file.readAsString()), 'listen 80;\nserver_name a;\nlisten 80;\n');
    await t.pump(const Duration(seconds: 3));
    // restore it into the editor
    await t.tap(find.byKey(const ValueKey('editor-menu')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('editor-snapshots')));
    for (var i = 0; i < 60 && find.byKey(const ValueKey('snap-0')).evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('snap-0')));
    for (var i = 0; i < 60 && text() != 'listen 80;\nserver_name a;\nlisten 80;\n'; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
    await t.pumpAndSettle();
    expect(text(), 'listen 80;\nserver_name a;\nlisten 80;\n');
    await t.pump(const Duration(seconds: 3));
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('host form: key file import with format hint; ~/.ssh/config import', (t) async {
    await setSize(t, const Size(390, 844));
    Store.i.settings.language = 'en';
    await Store.i.saveSettings();
    final l = S.forCode('en');
    final k = generateEd25519();
    final pick = files.pickFromDevice;
    var picked = 0;
    files.pickFromDevice = () async => (picked++, files.PickedFile('id_ed25519', bytes: Uint8List.fromList(k.privatePem.codeUnits))).$2;
    addTearDown(() => files.pickFromDevice = pick);
    await launch(t);
    navKey.currentState!.push(MaterialPageRoute(builder: (_) => const HostEditScreen()));
    await t.pumpAndSettle();
    await t.tap(find.text(l['sshKey']));
    await t.pumpAndSettle();
    final btn = find.byKey(const ValueKey('import-key-file'));
    await t.ensureVisible(btn);
    await t.pumpAndSettle();
    await t.tap(btn);
    await t.pumpAndSettle();
    final vs = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
    await t.scrollUntilVisible(find.byKey(const ValueKey('key-info')), -80, scrollable: vs.last);
    expect(find.text(l['keyFmtOpenssh']), findsOneWidget);
    await t.enterText(find.widgetWithText(TextFormField, l['privateKey']), 'PuTTY-User-Key-File-3: ssh-ed25519');
    await t.pumpAndSettle();
    expect(find.text(l['keyFmtPutty']), findsOneWidget);
    await goBack(t);
    if (find.text(l['discard']).evaluate().isNotEmpty) {
      await t.tap(find.text(l['discard']).last);
      await t.pumpAndSettle();
    }

    // import from ~/.ssh/config
    await Store.i.upsertHost(Host(id: 'old', label: 'Old', host: '198.51.100.10', port: 2222, user: 'admin'), HostSecret());
    navKey.currentState!.push(MaterialPageRoute(builder: (_) => const HostEditScreen()));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('import-ssh-config')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('sshcfg-text')), sshConfig);
    await t.tap(find.byKey(const ValueKey('sshcfg-parse')));
    await t.pumpAndSettle();
    expect(find.text(l.f('sshcfgFound', {'n': '4'})), findsOneWidget);
    expect(find.text(l['sshcfgAlready']), findsOneWidget);
    final vs2 = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
    await t.scrollUntilVisible(find.byKey(const ValueKey('sshcfg-app-alias')), 100, scrollable: vs2.last);
    await t.tap(find.byKey(const ValueKey('sshcfg-app-alias')));
    await t.pumpAndSettle();
    final imp = find.byKey(const ValueKey('sshcfg-import'));
    await t.ensureVisible(imp);
    await t.pumpAndSettle();
    expect(find.text(l.f('sshcfgImport', {'n': '2'})), findsOneWidget);
    await t.tap(imp);
    await t.pumpAndSettle();
    final labels = Store.i.hosts.map((h) => h.label).toList();
    expect(labels, ['Old', 'app', 'plain']);
    expect(Store.i.hosts[1].jumpHostId, 'old');
    expect(find.byType(HostEditScreen), findsNothing, reason: 'back on the servers list');
    await t.pump(const Duration(seconds: 3));
    await t.pumpWidget(const SizedBox());
  });

  group('editor, key info and ssh-config import fit 360x700 in every language', () {
    for (final lang in languageCodes) {
      testWidgets(lang, (t) async {
        await setSize(t, const Size(360, 700));
        Store.i.settings.language = lang;
        await Store.i.saveSettings();
        final l = S.forCode(lang);
        await launch(t);
        navKey.currentState!.push(MaterialPageRoute(
            builder: (_) => TextEditorScreen(path: '/etc/a.conf', initial: 'x\n' * 80, writer: (_, __) async {})));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('editor-find')));
        await t.pumpAndSettle();
        await t.enterText(find.byKey(const ValueKey('find-field')), 'x');
        await t.pumpAndSettle();
        await goBack(t);
        navKey.currentState!.push(MaterialPageRoute(builder: (_) => const HostEditScreen()));
        await t.pumpAndSettle();
        await t.tap(find.text(l['sshKey']));
        await t.pumpAndSettle();
        await t.enterText(find.widgetWithText(TextFormField, l['privateKey']), '-----BEGIN PRIVATE KEY-----\nx');
        await t.pumpAndSettle();
        expect(find.byKey(const ValueKey('key-info')), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('import-ssh-config')));
        await t.pumpAndSettle();
        await t.enterText(find.byKey(const ValueKey('sshcfg-text')), sshConfig);
        await t.tap(find.byKey(const ValueKey('sshcfg-parse')));
        await t.pumpAndSettle();
        await t.drag(find.byType(Scrollable).last, const Offset(0, -3000));
        await t.pumpAndSettle();
        await t.pumpWidget(const SizedBox());
      });
    }
  });
}
