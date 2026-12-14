// v1.0.20 logic: key bar ids and escape sequences, custom keys, key groups
// (and migration from the old flat key bar), arrows from drags, snippet
// variables, environment variables, remote forwarding rules, OSC 52, links,
// SFTP helpers, the Keychain, sticky ctrl, broadcast typing and the
// auto-reconnect rules.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/backup.dart';
import 'package:mterm/keybar.dart';
import 'package:mterm/keys.dart';
import 'package:mterm/links.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/host_edit_screen.dart' show parseEnv, formatEnv;
import 'package:mterm/screens/key_panel.dart' show sendKey;
import 'package:mterm/session.dart';
import 'package:mterm/sftp_ops.dart';
import 'package:mterm/store.dart';
import 'package:xterm/xterm.dart';

import 'support.dart';

/// A session that is "connected" (no socket) and records what it sends.
TermSession liveSession(List<String> sent, {String id = 'h'}) {
  final s = Sessions.i.open(Host(id: id, label: id, host: '127.0.0.1', port: 1, user: 'u'))
    ..debugSetStatus(SessStatus.connected);
  s.debugOnSend = sent.add;
  return s;
}

void main() {
  setUpAll(installMocks);

  group('keys', () {
    test('every default group key is known, groups have at most 4 keys', () {
      for (final g in defaultKeyGroups) {
        expect(g.length, lessThanOrEqualTo(groupMax));
        for (final k in g) {
          expect(isKnownKey(k), isTrue, reason: k);
        }
      }
      expect(defaultKeyGroups.first, ['S-tab', 'ctrl', 'esc', 'tab']);
      for (var i = 1; i <= 12; i++) {
        expect(allKeyIds, contains('F$i'));
        expect(specialKeys['F$i'], isNotNull);
      }
      expect(specialKeys['ins'], TerminalKey.insert);
    });

    test('labels', () {
      expect(keyLabel('S-tab'), 'shift+tab');
      expect(keyLabel('tmux%'), '^B %');
      expect(keyLabel('c:x', [CustomKey(id: 'x', label: 'sudo', send: 'sudo -i\\n')]), 'sudo');
      expect(keyLabel('c:gone'), '?');
      expect(keyLabel('F5'), 'F5');
    });

    test('fixed sequences: Shift+Tab is ESC [ Z, tmux keys use Ctrl+B', () {
      expect(sequenceKeys['S-tab'], '\x1b[Z');
      expect(sequenceKeys['tmux%'], '\x02%');
      expect(sequenceKeys['tmux"'], '\x02"');
      expect(sequenceKeys['tmuxO'], '\x02o');
      expect(sequenceKeys['tmuxX'], '\x02x');
      expect(sequenceKeys['^C'], '\x03');
    });

    test('custom key text: ^X, \\e, \\n, \\t, \\\\', () {
      expect(decodeSend('^B%'), '\x02%');
      expect(decodeSend('^c'), '\x03');
      expect(decodeSend('^?'), '\x7f');
      expect(decodeSend(r'sudo -i\n'), 'sudo -i\r');
      expect(decodeSend(r'\e:wq\n'), '\x1b:wq\r');
      expect(decodeSend(r'a\tb'), 'a\tb');
      expect(decodeSend(r'a\\n'), 'a\\n');
      expect(decodeSend('x^'), 'x^');
      expect(decodeSend('2^3'), '2^3', reason: 'digits are not control keys');
    });

    test('old flat key bar becomes groups of 4', () {
      expect(groupsFromFlat(['esc', 'tab', 'ctrl', 'alt', '←', 'bogus', '↑']), [
        ['esc', 'tab', 'ctrl', 'alt'],
        ['←', '↑'],
      ]);
    });

    test('arrows from a drag', () {
      var r = arrowsFor(const Offset(40, 3), 16);
      expect(r.keys, ['→', '→']);
      expect(r.rest.dx, closeTo(8, 0.001));
      r = arrowsFor(const Offset(-5, -33), 16);
      expect(r.keys, ['↑', '↑']);
      r = arrowsFor(const Offset(10, 10), 16);
      expect(r.keys, isEmpty);
      expect(r.rest, const Offset(10, 10));
      r = arrowsFor(const Offset(0, 16), 16);
      expect(r.keys, ['↓']);
      r = arrowsFor(const Offset(-16, 0), 16);
      expect(r.keys, ['←']);
    });
  });

  group('settings', () {
    test('groups, custom keys and switches survive toJson / load', () {
      final a = AppSettings()
        ..keyGroups = [
          ['F1', 'c:m'],
          ['esc']
        ]
        ..customKeys = [CustomKey(id: 'm', label: 'macro', send: r'ls\n')]
        ..showKeyboardButton = false
        ..doubleTapTab = false
        ..volumeUp = '↑'
        ..volumeDown = 'S-tab'
        ..autoReconnect = false
        ..font = 'FiraCode';
      final b = AppSettings()..load(jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>);
      expect(b.keyGroups, a.keyGroups);
      expect(b.customKeys.single.send, r'ls\n');
      expect(b.showKeyboardButton, isFalse);
      expect(b.doubleTapTab, isFalse);
      expect(b.volumeUp, '↑');
      expect(b.volumeDown, 'S-tab');
      expect(b.autoReconnect, isFalse);
      expect(b.font, 'FiraCode');
    });

    test('a key bar customised in v1.0.19 becomes the first groups', () {
      final b = AppSettings()
        ..load({
          'keys': ['tab', 'ctrl', '|', '~', 'home']
        });
      expect(b.keyGroups.take(2).toList(), [
        ['tab', 'ctrl', '|', '~'],
        ['home'],
      ]);
      // untouched default bar: default groups
      final c = AppSettings()..load({'keys': AppSettings.defaultKeys});
      expect(c.keyGroups, defaultKeyGroups);
    });

    test('unknown keys and groups over 4 keys are cleaned on load', () {
      final b = AppSettings()
        ..load({
          'keyGroups': [
            ['esc', 'nope', 'tab', 'F1', 'F2', 'F3'],
            ['nope'],
          ]
        });
      expect(b.keyGroups, [
        ['esc', 'tab', 'F1', 'F2']
      ]);
    });
  });

  group('snippets and env', () {
    test('{{variables}}', () {
      expect(snippetVars('docker logs {{ name }} --tail {{lines}} && echo {{name}}'), ['name', 'lines']);
      expect(snippetVars('ls -la'), isEmpty);
      expect(fillSnippet('systemctl restart {{service}}', {'service': 'nginx'}), 'systemctl restart nginx');
      expect(fillSnippet('a {{x}} {{y}}', {'x': '1'}), 'a 1 {{y}}');
      expect(Snippet.fromJson(Snippet(id: '1', name: 'n', cmd: 'c', folder: 'Docker').toJson()).folder, 'Docker');
      expect(Snippet.fromJson({'id': '1', 'name': 'n', 'cmd': 'c'}).folder, '');
    });

    test('environment variables', () {
      final env = parseEnv('LANG=en_US.UTF-8\n bad line\n1X=no\nMTERM_A = a b = c \n=x\n');
      expect(env, {'LANG': 'en_US.UTF-8', 'MTERM_A': 'a b = c'});
      expect(parseEnv(formatEnv(env)), env);
      final h = Host(id: 'e', label: 'e', host: 'x', user: 'u', env: env);
      expect(Host.fromJson(h.toJson()).env, env);
      expect(Host.fromJson(Host(id: 'e', label: 'e', host: 'x', user: 'u').toJson()).env, isEmpty);
    });

    test('per-host look and keychain id round-trip', () {
      final h = Host(
          id: 'e', label: 'e', host: 'x', user: 'u', termTheme: 'Dracula', termFont: 'UbuntuMono', termFontSize: 15)
        ..keyId = 'k1';
      final b = Host.fromJson(h.toJson());
      expect(b.termTheme, 'Dracula');
      expect(b.termFont, 'UbuntuMono');
      expect(b.termFontSize, 15);
      expect(b.keyId, 'k1');
    });
  });

  test('remote forwarding rule (-R)', () {
    final r = ForwardRule(type: 'remote', localPort: 3000, remoteHost: '127.0.0.1', remotePort: 9000);
    expect(r.isRemote, isTrue);
    expect(r.isDynamic, isFalse);
    expect(r.summary, 'R 9000 → 127.0.0.1:3000');
    final b = ForwardRule.fromJson(r.toJson());
    expect(b.isRemote, isTrue);
    expect(b.remotePort, 9000);
    expect(b.localPort, 3000);
  });

  group('links', () {
    test('find and trim', () {
      expect(findLinks('see https://example.com/a.b?x=1. ok').single.$2, 'https://example.com/a.b?x=1');
      expect(findLinks('(http://a.io/x)').single.$2, 'http://a.io/x');
      expect(findLinks('http://en.wikipedia.org/wiki/Foo_(bar)').single.$2, 'http://en.wikipedia.org/wiki/Foo_(bar)');
      expect(findLinks('no links, http:// alone'), isEmpty);
      expect(linkAt('go to https://x.io now', 8), 'https://x.io');
      expect(linkAt('go to https://x.io now', 3), isNull);
      expect(linkAt('go to https://x.io now', 18), isNull);
    });

    test('a URL wrapped over two terminal rows is found from either row', () {
      final t = Terminal();
      t.resize(20, 5);
      t.write('ab https://example.com/some/long/path xy');
      expect(linkAtCell(t.buffer, 5, 0), 'https://example.com/some/long/path');
      expect(linkAtCell(t.buffer, 3, 1), 'https://example.com/some/long/path');
      expect(linkAtCell(t.buffer, 0, 0), isNull);
      expect(linkAtCell(t.buffer, 0, 9), isNull);
    });
  });

  group('sftp helpers', () {
    test('modes', () {
      expect(modeString(0x1ed), 'rwxr-xr-x'); // 0755
      expect(modeString(0x1a4), 'rw-r--r--'); // 0644
      expect(modeOctal(0x1ed), '755');
      expect(modeOctal(0x41ed), '755', reason: 'type bits are ignored');
      expect(parseMode('644'), 0x1a4);
      expect(parseMode('0755'), 0x1ed);
      expect(parseMode('7777'), isNull);
      expect(parseMode('89'), isNull);
      expect(parseMode('rwx'), isNull);
    });

    test('go to path', () {
      expect(resolveRemotePath('/etc/nginx/', '/root', '/root'), '/etc/nginx');
      expect(resolveRemotePath('~', '/etc', '/home/u'), '/home/u');
      expect(resolveRemotePath('~/logs', '/etc', '/home/u'), '/home/u/logs');
      expect(resolveRemotePath('../var', '/srv/app', '/'), '/srv/var');
      expect(resolveRemotePath('x', '/srv', '/'), '/srv/x');
      expect(resolveRemotePath('  ', '/srv', '/'), '/srv');
    });

    test('folder download command quotes names', () {
      expect(tarFolderCommand('/srv', "my 'site'"), "tar -czf - -C '/srv' -- 'my '\\''site'\\'''");
    });
  });

  group('session', () {
    setUp(() async {
      await freshStore();
    });
    tearDown(() {
      Sessions.i.setBroadcast(false);
      for (final s in List.of(Sessions.i.list)) {
        Sessions.i.close(s);
      }
    });

    testWidgets('bar keys send the right bytes; sticky ctrl applies to the next typed letter', (t) async {
      final sent = <String>[];
      final s = liveSession(sent);
      sendKey(s, 'S-tab');
      sendKey(s, 'F1');
      sendKey(s, 'tmux%');
      sendKey(s, 'ins');
      expect(sent, ['\x1b[Z', '\x1bOP', '\x02%', '\x1b[2~']);
      sent.clear();
      // ctrl on the bar, then "c" from the system keyboard -> Ctrl+C
      sendKey(s, 'ctrl');
      expect(s.ctrl, isTrue);
      s.terminal.textInput('c');
      expect(sent, ['\x03']);
      expect(s.ctrl, isFalse, reason: 'one-shot');
      sent.clear();
      sendKey(s, 'alt');
      s.terminal.textInput('b');
      expect(sent, ['\x1bb']);
      sent.clear();
      Store.i.settings.customKeys = [CustomKey(id: 'q', label: 'q', send: r'\e:q\n')];
      sendKey(s, 'c:q');
      expect(sent, ['\x1b:q\r']);
    });

    testWidgets('OSC 52 puts server text on the clipboard; reading it back is refused', (t) async {
      final s = liveSession([]);
      String? seen;
      s.onClipboard = (x) => seen = x;
      s.terminal.write('\x1b]52;c;${base64.encode(utf8.encode('hello از tmux'))}\x07');
      await t.pump();
      expect(clipboard, 'hello از tmux');
      expect(seen, 'hello از tmux');
      clipboard = 'mine';
      seen = null;
      s.terminal.write('\x1b]52;c;?\x07');
      await t.pump();
      expect(clipboard, 'mine');
      expect(seen, isNull);
    });

    testWidgets('broadcast typing reaches every connected session', (t) async {
      final a = <String>[], b = <String>[], c = <String>[];
      final s1 = liveSession(a, id: '1');
      liveSession(b, id: '2');
      liveSession(c, id: '3').debugSetStatus(SessStatus.closed);
      s1.terminal.textInput('x');
      expect(a, ['x']);
      expect(b, isEmpty);
      Sessions.i.setBroadcast(true);
      s1.terminal.textInput('ls');
      expect(a.last, 'ls');
      expect(b, ['ls']);
      expect(c, isEmpty, reason: 'not connected');
      // closing down to one session turns broadcast off
      Sessions.i.close(Sessions.i.list[2]);
      Sessions.i.close(Sessions.i.list[1]);
      expect(Sessions.i.broadcast, isFalse);
    });

    testWidgets('auto-reconnect: backoff, not after exit, not when off, stops on close', (t) async {
      expect([for (var i = 0; i < 8; i++) TermSession.autoReconnectDelay(i)], [2, 3, 5, 10, 15, 30, 30, 30]);
      Future<bool> prompt(String type, String fp, String? old) async => true;
      final s = liveSession([]);
      s.debugConnected(prompt);
      s.debugDropped();
      expect(s.status, SessStatus.closed);
      expect(s.autoReconnectIn, 2);
      expect(s.autoTries, 1);
      // a failed attempt with a network error plans the next one
      s.debugAutoFail(TimeoutException('tcp'));
      expect(s.autoReconnectIn, 3);
      expect(s.autoTries, 2);
      // a closed session never comes back by itself
      s.close();
      expect(s.autoReconnectIn, isNull);

      final e = liveSession([], id: 'exit');
      e.debugConnected(prompt);
      e.debugDropped(clean: true);
      expect(e.status, SessStatus.closed);
      expect(e.autoReconnectIn, isNull, reason: 'the user typed exit');

      Store.i.settings.autoReconnect = false;
      final o = liveSession([], id: 'off');
      o.debugConnected(prompt);
      o.debugDropped();
      expect(o.autoReconnectIn, isNull);
      Store.i.settings.autoReconnect = true;

      final w = liveSession([], id: 'auth');
      w.debugConnected(prompt);
      w.debugDropped();
      expect(w.autoReconnectIn, 2);
      w.debugAutoFail(SSHAuthFailLike());
      expect(w.autoReconnectIn, 2, reason: 'a non-network failure plans nothing new');
      w.close();
      await t.pump(const Duration(seconds: 1));
    });

    testWidgets('Keychain key is used by every server that picks it, and is in the backup', (t) async {
      final g = generateEd25519(comment: 'shared');
      final k = SshKeyEntry(id: 'k1', name: 'shared', publicLine: g.publicLine);
      await Store.i.upsertKeychain(k, privateKey: g.privatePem);
      await Store.i
          .upsertHost(Host(id: 'a', label: 'a', host: 'a', user: 'u', auth: 'key')..keyId = 'k1', HostSecret());
      await Store.i
          .upsertHost(Host(id: 'b', label: 'b', host: 'b', user: 'u', auth: 'key')..keyId = 'k1', HostSecret());
      await Store.i
          .upsertHost(Host(id: 'c', label: 'c', host: 'c', user: 'u', auth: 'key'), HostSecret(privateKey: 'OWN'));
      expect((await Store.i.secret('a')).privateKey, g.privatePem);
      expect((await Store.i.secret('b')).privateKey, g.privatePem);
      expect((await Store.i.secret('c')).privateKey, 'OWN');
      expect((await Store.i.secret('a', own: true)).privateKey, '');
      expect(Store.i.keyUsers('k1'), 2);
      expect(k.short, startsWith('ssh-ed25519 …'));

      final data = await collectBackup();
      expect((data['keychain'] as List).single['key'], g.privatePem);
      expect((data['secrets'] as Map)['a']['key'], '', reason: 'the shared key is stored once');

      await Store.i.deleteKeychain(k);
      expect(Store.i.hosts.where((h) => h.keyId != null), isEmpty);
      expect((await Store.i.secret('a')).privateKey, '');

      await applyBackup(jsonDecode(jsonEncode(data)) as Map<String, dynamic>, replace: true);
      expect(Store.i.keychain.single.name, 'shared');
      expect((await Store.i.secret('a')).privateKey, g.privatePem);
      await reloadStore();
      expect(Store.i.keychain.single.publicLine, g.publicLine);
      expect(Store.i.hosts.firstWhere((h) => h.id == 'b').keyId, 'k1');
    });
  });
}

/// Not a network error.
class SSHAuthFailLike implements Exception {
  @override
  String toString() => 'SSHAuthFailError: All authentication methods failed';
}
