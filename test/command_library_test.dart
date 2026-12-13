// Ready-commands library from GitHub (commands.json): parsing, validation,
// cache / built-in fallback and the 7-day throttle; "My GitHub commands":
// README extraction and change approval. No network: fetch is faked.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/backup.dart';
import 'package:mterm/builtin_commands.dart';
import 'package:mterm/command_library.dart';
import 'package:mterm/library_sync.dart';
import 'package:mterm/store.dart';

import 'support.dart';

Map<String, dynamic> _lib({int version = builtinLibraryVersion + 1, List<Map<String, dynamic>>? commands}) => {
      'schema': 1,
      'version': version,
      'categories': [
        {
          'id': 'system',
          'name': {'en': 'System', 'fa': 'سیستم'},
          'description': {'en': 'CPU and memory.'},
        },
      ],
      'commands': commands ??
          [
            {
              'id': 'hello',
              'category': 'system',
              'command': 'echo hello',
              'needsConfirm': false,
              'title': {'en': 'Say hello', 'fa': 'سلام'},
              'description': {'en': 'Prints hello.'},
            },
          ],
    };

const readme = '''
# Cool tool

## Install

```bash
bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh)
```

Or with wget:

    \$ wget -qO- https://get.acme.dev/install.sh | sudo bash

- One more: `curl -fsSL https://acme.dev/x.sh | sh -s -- --beta`
root@vps:~# sudo bash -c "\$(curl -sL https://github.com/acme/tool/raw/master/tool.sh)" @ install

Not commands: curl https://example.com, `curl -O file.tgz`, pipe | bash alone, ssh user@host
bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh)
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(installMocks);
  setUp(() async {
    await freshStore();
    LibrarySync.i
      ..autoCheck = true
      ..now = DateTime.now
      ..fetch = (u, {int maxBytes = 0}) async => throw const SocketException('offline');
  });
  tearDown(() => LibrarySync.i.autoCheck = false);

  group('commands.json', () {
    test('the built-in list round-trips and release/commands.json is current', () {
      final text = CommandLibrary.builtin.encode();
      final back = CommandLibrary.parse(text);
      expect(back.version, builtinLibraryVersion);
      expect(back.commands.map((c) => c.id), builtinCommands.map((c) => c.id));
      for (final c in builtinCommands) {
        final b = back.commands.firstWhere((x) => x.id == c.id);
        expect(b.cmd, c.cmd);
        expect(b.category, c.category);
        expect(b.needsConfirm, c.confirm);
        expect(b.title('fa'), builtinTitle('fa', c));
        expect(b.description('zh'), builtinDesc('zh', c));
      }
      expect(back.categories.map((c) => c.id), builtinCategories);
      expect(back.categories.first.description('fa'), isNotEmpty);
      expect(File('release/commands.json').readAsStringSync(), text,
          reason: 'run: dart run tool/export_commands.dart');
      expect(utf8.encode(text).length, lessThan(maxLibraryBytes));
      final j = jsonDecode(text) as Map;
      expect(j['schema'], 1);
      expect((j['commands'] as List).first.keys,
          containsAll(['id', 'category', 'command', 'needsConfirm', 'title', 'description']));
    });

    test('validation refuses anything unexpected', () {
      CommandLibrary.parse(jsonEncode(_lib())); // valid
      void bad(Object j, [String? why]) =>
          expect(() => CommandLibrary.parse(j is String ? j : jsonEncode(j)), throwsFormatException, reason: why);
      bad('not json');
      bad([1, 2]);
      bad(_lib()..['schema'] = 2, 'schema');
      bad(_lib()..remove('version'), 'version');
      bad(_lib()..['version'] = '2026', 'version type');
      bad(_lib()..['commands'] = [], 'no commands');
      Map<String, dynamic> cmd(Map<String, dynamic> over) => {
            'id': 'x',
            'category': 'system',
            'command': 'ls',
            'title': {'en': 'X'},
            ...over,
          };
      bad(_lib(commands: [cmd({'command': 'ls\nrm -rf /'})]), 'newline would auto-run');
      bad(_lib(commands: [cmd({'command': 'ls\r'})]), 'control char');
      bad(_lib(commands: [cmd({'command': ''})]), 'empty');
      bad(_lib(commands: [cmd({'category': 'nope'})]), 'unknown category');
      bad(_lib(commands: [cmd({}), cmd({})]), 'duplicate id');
      bad(_lib(commands: [cmd({'id': 'bad id!'})]), 'id');
      bad(_lib(commands: [cmd({'title': {'fa': 'فقط فارسی'}})]), 'en title required');
      bad(_lib(commands: [cmd({'needsConfirm': 'yes'})]), 'flag type');
      // size limit
      final big = _lib(commands: [
        for (var i = 0; i < 300; i++) cmd({'id': 'c$i', 'command': 'echo ${'x' * 900}'})
      ]);
      expect(utf8.encode(jsonEncode(big)).length, greaterThan(maxLibraryBytes));
      bad(big, 'too large');
    });

    test('installers, reboots and deleting commands always ask, whatever the flag says', () {
      final lib = CommandLibrary.parse(jsonEncode(_lib(commands: [
        for (final (i, c) in [
          'bash <(curl -Ls https://x.y/install.sh)',
          'curl -fsSL https://x.y/i.sh | sudo bash',
          'wget -qO- https://x.y/i.sh | sh',
          'sudo bash -c "\$(curl -sL https://x.y/m.sh)" @ install',
          'sudo reboot',
          'rm -rf /var/www',
          'docker system prune -af',
          'uptime',
        ].indexed)
          {'id': 'c$i', 'category': 'system', 'command': c, 'needsConfirm': false, 'title': {'en': 'c'}},
      ])));
      expect(lib.commands.map((c) => c.mustConfirm), [true, true, true, true, true, true, true, false]);
      expect(lib.remote, isTrue);
      // built-in flags are kept
      expect(CommandLibrary.builtin.commands.firstWhere((c) => c.id == 'xui').mustConfirm, isTrue);
      expect(CommandLibrary.builtin.commands.firstWhere((c) => c.id == 'sysinfo').mustConfirm, isFalse);
    });

    test('an older downloaded library never replaces the built-in one', () {
      final old = CommandLibrary.parse(jsonEncode(_lib(version: builtinLibraryVersion - 1)));
      expect(effectiveLibrary(old), same(CommandLibrary.builtin));
      final newer = CommandLibrary.parse(jsonEncode(_lib()));
      expect(effectiveLibrary(newer), same(newer));
      expect(effectiveLibrary(null), same(CommandLibrary.builtin));
    });
  });

  group('weekly update', () {
    test('checks at most once every 7 days', () async {
      var calls = 0;
      var t = DateTime(2026, 12, 13, 10);
      LibrarySync.i
        ..now = (() => t)
        ..fetch = (u, {int maxBytes = 0}) async {
          if (u.toString() == commandsUrl) calls++;
          return jsonEncode(_lib());
        };
      expect(await LibrarySync.i.maybeCheck(), LibraryCheck.updated);
      expect(calls, 1);
      expect(await LibrarySync.i.maybeCheck(), LibraryCheck.skipped);
      t = t.add(const Duration(days: 6, hours: 23));
      expect(await LibrarySync.i.maybeCheck(), LibraryCheck.skipped);
      expect(calls, 1);
      t = t.add(const Duration(hours: 1));
      expect(await LibrarySync.i.maybeCheck(), LibraryCheck.upToDate);
      expect(calls, 2);
      // the throttle survives an app restart
      await reloadStore();
      expect(await LibrarySync.i.maybeCheck(), LibraryCheck.skipped);
      // a failed attempt also counts (no hammering GitHub)
      t = t.add(const Duration(days: 8));
      LibrarySync.i.fetch = (u, {int maxBytes = 0}) async {
        calls++;
        throw const SocketException('offline');
      };
      expect(await LibrarySync.i.maybeCheck(), LibraryCheck.failed);
      expect(await LibrarySync.i.maybeCheck(), LibraryCheck.skipped);
      // "Update now" ignores the throttle
      expect(await LibrarySync.i.check(), LibraryCheck.failed);
      expect(calls, 4);
    });

    test('falls back to the cache, then to the built-in list', () async {
      expect(LibrarySync.i.library, same(CommandLibrary.builtin));
      expect(LibrarySync.i.lastUpdated, isNull);
      LibrarySync.i.fetch = (u, {int maxBytes = 0}) async => jsonEncode(_lib());
      expect(await LibrarySync.i.check(), LibraryCheck.updated);
      expect(LibrarySync.i.library.commands.single.id, 'hello');
      expect(LibrarySync.i.lastUpdated, isNotNull);
      // network error: cached copy stays
      LibrarySync.i.fetch = (u, {int maxBytes = 0}) async => throw const HttpException('HTTP 500');
      expect(await LibrarySync.i.check(), LibraryCheck.failed);
      expect(LibrarySync.i.library.commands.single.id, 'hello');
      // broken or invalid download: cached copy stays
      LibrarySync.i.fetch = (u, {int maxBytes = 0}) async => '{"schema": 1, "version": 1';
      expect(await LibrarySync.i.check(), LibraryCheck.failed);
      LibrarySync.i.fetch = (u, {int maxBytes = 0}) async => jsonEncode(_lib()..['schema'] = 99);
      expect(await LibrarySync.i.check(), LibraryCheck.failed);
      expect(LibrarySync.i.library.commands.single.id, 'hello');
      // the cache survives a restart
      await reloadStore();
      expect(LibrarySync.i.library.commands.single.id, 'hello');
      // a damaged cache is dropped: built-in list
      await Store.i.setPref(LibrarySync.cacheKey, '{oops');
      LibrarySync.i.load();
      expect(LibrarySync.i.library, same(CommandLibrary.builtin));
      expect(Store.i.pref(LibrarySync.cacheKey), isNull);
      // a downloaded list older than the app's own is not used
      LibrarySync.i.fetch = (u, {int maxBytes = 0}) async => jsonEncode(_lib(version: 20200101));
      expect(await LibrarySync.i.check(), LibraryCheck.upToDate);
      expect(LibrarySync.i.library, same(CommandLibrary.builtin));
    });
  });

  group('My GitHub commands', () {
    test('parseGithubRepo', () {
      expect(parseGithubRepo('github.com/mhsanaei/3x-ui'), 'mhsanaei/3x-ui');
      expect(parseGithubRepo('https://github.com/Gozargah/Marzban-scripts.git'), 'Gozargah/Marzban-scripts');
      expect(parseGithubRepo(' https://www.github.com/a/b/tree/main/docs '), 'a/b');
      expect(parseGithubRepo('http://GitHub.com/Erfan-XRay/Kariz#install'), 'Erfan-XRay/Kariz');
      expect(parseGithubRepo('gitlab.com/a/b'), isNull);
      expect(parseGithubRepo('github.com/onlyowner'), isNull);
      expect(parseGithubRepo('github.com/a/b;rm -rf /'), isNull);
      expect(readmeUrls('a/b').map((u) => '$u'), [
        'https://raw.githubusercontent.com/a/b/main/README.md',
        'https://raw.githubusercontent.com/a/b/master/README.md',
      ]);
    });

    test('extracts install one-liners from a README', () {
      expect(extractInstallCommands(readme), [
        'bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh)',
        'wget -qO- https://get.acme.dev/install.sh | sudo bash',
        'curl -fsSL https://acme.dev/x.sh | sh -s -- --beta',
        'sudo bash -c "\$(curl -sL https://github.com/acme/tool/raw/master/tool.sh)" @ install',
      ]);
      expect(extractInstallCommands('# nothing\ncurl https://x.y\n'), isEmpty);
      expect(extractInstallCommands(List.filled(40, 'curl -s https://x.y/\$RANDOM | bash').indexed.map((e) => '${e.$2}#${e.$1}').join('\n')),
          hasLength(12));
    });

    GhCommand entry() => GhCommand(
        id: 'g1',
        name: 'Tool',
        repo: 'acme/tool',
        cmd: 'bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh)',
        pick: 0);

    test('a changed README command waits for approval; never swapped silently', () {
      final c = entry();
      // same text: nothing to approve
      var r = applyReadmeCheck(c, extractInstallCommands(readme));
      expect(r.changed, isFalse);
      expect(r.missing, isFalse);
      expect(r.checked, isNotEmpty);
      // the README now passes a flag: same script URL, different text
      const v2 = 'bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh) v2.1';
      r = applyReadmeCheck(c, [v2, 'curl -fsSL https://acme.dev/x.sh | sh']);
      expect(r.changed, isTrue);
      expect(r.pending, v2);
      expect(r.cmd, c.cmd, reason: 'approved text unchanged until the user approves');
      expect(c.pending, isEmpty, reason: 'pure: input untouched');
      // keep current: the same new text is not offered again
      final kept = r.copy()..keepCurrent();
      expect(kept.cmd, c.cmd);
      expect(kept.changed, isFalse);
      expect(applyReadmeCheck(kept, [v2]).changed, isFalse);
      // ...but a newer one is
      const v3 = 'bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh) v3';
      expect(applyReadmeCheck(kept, [v3]).pending, v3);
      // approve
      final ok = r.copy()..approve();
      expect(ok.cmd, v2);
      expect(ok.changed, isFalse);
      expect(applyReadmeCheck(ok, [v2]).changed, isFalse);
      // script URL gone: falls back to the picked position
      r = applyReadmeCheck(c, ['curl -fsSL https://other.dev/new.sh | bash']);
      expect(r.pending, 'curl -fsSL https://other.dev/new.sh | bash');
      // nothing left in the README
      r = applyReadmeCheck(c, const []);
      expect(r.missing, isTrue);
      expect(r.changed, isFalse);
      expect(r.cmd, c.cmd);
      // typed commands are never touched
      final typed = GhCommand(id: 't', name: 't', cmd: 'echo hi');
      expect(applyReadmeCheck(typed, [v2]).pending, isEmpty);
    });

    test('weekly check re-reads READMEs (main, then master) and only marks changes', () async {
      await Store.i.upsertGh(entry());
      await Store.i.upsertGh(GhCommand(id: 't', name: 'typed', cmd: 'uptime'));
      final asked = <String>[];
      LibrarySync.i.fetch = (u, {int maxBytes = 0}) async {
        asked.add('$u');
        if (u.toString() == commandsUrl) return jsonEncode(_lib());
        if (u.path.contains('/main/')) throw const HttpException('HTTP 404');
        return readme.replaceAll('install.sh)', 'install.sh) --new');
      };
      await LibrarySync.i.check();
      expect(asked, [
        commandsUrl,
        'https://raw.githubusercontent.com/acme/tool/main/README.md',
        'https://raw.githubusercontent.com/acme/tool/master/README.md',
      ]);
      final g = Store.i.ghCommands.firstWhere((c) => c.id == 'g1');
      expect(g.changed, isTrue);
      expect(g.cmd, entry().cmd);
      expect(g.pending, endsWith('install.sh) --new'));
      expect(Store.i.ghCommands.firstWhere((c) => c.id == 't').cmd, 'uptime');
      // persisted
      await reloadStore();
      expect(Store.i.ghCommands.firstWhere((c) => c.id == 'g1').changed, isTrue);
      // an unreachable README leaves the entry as it was
      LibrarySync.i.fetch = (u, {int maxBytes = 0}) async => throw const SocketException('offline');
      await LibrarySync.i.check();
      expect(Store.i.ghCommands.firstWhere((c) => c.id == 'g1').pending, endsWith('--new'));
    });

    test('included in the encrypted backup', () async {
      await Store.i.upsertGh(entry()..pending = 'curl -s https://x.y | bash');
      final data = await collectBackup();
      await freshStore();
      expect(Store.i.ghCommands, isEmpty);
      await applyBackup(jsonDecode(jsonEncode(data)) as Map<String, dynamic>, replace: false);
      final g = Store.i.ghCommands.single;
      expect(g.name, 'Tool');
      expect(g.repo, 'acme/tool');
      expect(g.pending, 'curl -s https://x.y | bash');
    });
  });
}
