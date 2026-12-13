// Commands tab: weekly-updated Ready commands (Update now, last updated,
// category explanations) and "My GitHub commands" (add from a repo README,
// change approval, edit/delete), with a fake network.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/builtin_commands.dart';
import 'package:mterm/command_library.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/library_sync.dart';
import 'package:mterm/store.dart';

import 'support.dart';

final _vScroll = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);

Future<void> reveal(WidgetTester t, Finder f) async {
  if (f.evaluate().isEmpty) {
    await t.scrollUntilVisible(f, 200, scrollable: _vScroll.last);
  }
  await t.ensureVisible(f.first);
  await t.pumpAndSettle();
}

const readmeV1 = '''
## Install
```
bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh)
```
or: `curl -fsSL https://acme.dev/alt.sh | sudo bash`
''';

String remoteLib() => jsonEncode({
      'schema': 1,
      'version': builtinLibraryVersion + 1,
      'categories': [
        {
          'id': 'system',
          'name': {'en': 'System', 'fa': 'سیستم'},
          'description': {'en': 'CPU and memory.', 'fa': 'پردازنده و حافظه.'},
        },
      ],
      'commands': [
        {
          'id': 'fromGithub',
          'category': 'system',
          'command': 'echo from-github',
          'title': {'en': 'Downloaded command', 'fa': 'دستور دانلودشده'},
          'description': {'en': 'Came from commands.json.'},
        },
      ],
    });

Future<void> openReady(WidgetTester t, S l) async {
  await t.tap(find.text(l['navSnippets']).last);
  await t.pumpAndSettle();
  await t.tap(find.text(l['readyCommands']));
  await t.pumpAndSettle();
}

void main() {
  setUpAll(installMocks);
  setUp(() async {
    await freshStore();
    var readme = readmeV1;
    LibrarySync.i
      ..autoCheck = false
      ..now = DateTime.now
      ..fetch = (u, {int maxBytes = 0}) async {
        if (u.toString() == commandsUrl) return remoteLib();
        if (u.path.endsWith('/main/README.md')) return readme;
        throw const HttpException('HTTP 404');
      };
    _setReadme = (r) => readme = r;
  });

  testWidgets('Update now downloads the library; categories show their explanation', (t) async {
    await setSize(t, const Size(390, 844));
    Store.i.settings.language = 'en';
    await Store.i.saveSettings();
    final l = S.forCode('en');
    await launch(t);
    await openReady(t, l);
    expect(find.text(l['libBuiltin']), findsOneWidget);
    expect(find.text(builtinCategoryDescription('en', 'system')), findsOneWidget);
    expect(find.byKey(const ValueKey('builtin-sysinfo')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('lib-update-now')));
    await t.pumpAndSettle();
    expect(find.text(l['libUpdated']), findsOneWidget);
    expect(find.text('Downloaded command'), findsOneWidget);
    expect(find.text('CPU and memory.'), findsOneWidget);
    expect(find.byKey(const ValueKey('builtin-sysinfo')), findsNothing);
    final d = DateTime.now();
    expect(find.textContaining('${d.year}-${'${d.month}'.padLeft(2, '0')}'), findsOneWidget);
    // offline: the downloaded list stays
    LibrarySync.i.fetch = (u, {int maxBytes = 0}) async => throw const SocketException('offline');
    await t.tap(find.byKey(const ValueKey('lib-update-now')));
    await t.pumpAndSettle();
    expect(find.text(l['libUpdateFailed']), findsOneWidget);
    expect(find.text('Downloaded command'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
  });

  testWidgets('add from a GitHub README, approve a changed command, edit and delete', (t) async {
    await setSize(t, const Size(390, 844));
    final l = S.forCode('fa');
    await launch(t);
    await openReady(t, l);
    await reveal(t, find.byKey(const ValueKey('gh-add')));
    expect(find.text(l['ghHint']), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('gh-add')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('gh-name')), 'ابزار من');
    await t.tap(find.text(l['ghSourceRepo']));
    await t.pumpAndSettle();
    // bad address
    await t.enterText(find.byKey(const ValueKey('gh-repo')), 'gitlab.com/x/y');
    await t.tap(find.byKey(const ValueKey('gh-read')));
    await t.pumpAndSettle();
    expect(find.text(l['ghBadRepo']), findsOneWidget);
    // save without a pick is refused
    await t.enterText(find.byKey(const ValueKey('gh-repo')), 'https://github.com/acme/tool');
    await t.tap(find.byKey(const ValueKey('gh-save')));
    await t.pumpAndSettle();
    expect(Store.i.ghCommands, isEmpty);
    await t.tap(find.byKey(const ValueKey('gh-read')));
    await t.pumpAndSettle();
    expect(find.text(l['ghPickOne']), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('gh-pick-1')));
    await t.pumpAndSettle();
    await reveal(t, find.byKey(const ValueKey('gh-save')));
    await t.tap(find.byKey(const ValueKey('gh-save')));
    await t.pumpAndSettle();
    final g = Store.i.ghCommands.single;
    expect(g.repo, 'acme/tool');
    expect(g.cmd, 'curl -fsSL https://acme.dev/alt.sh | sudo bash');
    await reveal(t, find.byKey(ValueKey('gh-${g.id}')));
    expect(find.text('ابزار من'), findsOneWidget);

    // the README changes; the weekly check only marks it
    _setReadme(readmeV1.replaceAll('alt.sh | sudo bash', 'alt.sh | sudo bash -s -- --v2'));
    await t.runAsync(() => LibrarySync.i.check());
    await t.pumpAndSettle();
    expect(find.byKey(ValueKey('gh-changed-${g.id}')), findsOneWidget);
    expect(Store.i.ghCommands.single.cmd, 'curl -fsSL https://acme.dev/alt.sh | sudo bash');
    // tapping it asks for approval first (cancel keeps it pending)
    await t.tap(find.byKey(ValueKey('gh-${g.id}')));
    await t.pumpAndSettle();
    expect(find.text(l['ghChangedTitle']), findsOneWidget);
    await t.tap(find.text(l['cancel']).last);
    await t.pumpAndSettle();
    expect(Store.i.ghCommands.single.changed, isTrue);
    await t.tap(find.byKey(ValueKey('gh-${g.id}')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('gh-approve')));
    await t.pumpAndSettle();
    expect(Store.i.ghCommands.single.cmd, 'curl -fsSL https://acme.dev/alt.sh | sudo bash -s -- --v2');
    expect(find.byKey(ValueKey('gh-changed-${g.id}')), findsNothing);
    expect(find.text(l['connectFirst']), findsOneWidget, reason: 'then it runs as usual (no live session here)');
    await t.pump(const Duration(seconds: 3));

    // edit: switch to a typed command
    await t.longPress(find.byKey(ValueKey('gh-${g.id}')));
    await t.pumpAndSettle();
    expect(find.text(l['ghEdit']), findsOneWidget);
    await t.tap(find.text(l['ghSourceCommand']));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('gh-cmd')), 'systemctl restart xray');
    await t.tap(find.byKey(const ValueKey('gh-save')));
    await t.pumpAndSettle();
    expect(Store.i.ghCommands.single.repo, '');
    expect(Store.i.ghCommands.single.cmd, 'systemctl restart xray');
    // delete with confirm
    await t.longPress(find.byKey(ValueKey('gh-${g.id}')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('gh-delete')));
    await t.pumpAndSettle();
    await t.tap(find.text(l['delete']).last);
    await t.pumpAndSettle();
    expect(Store.i.ghCommands, isEmpty);
  });

  group('Commands tab fits a 360x700 phone in every language', () {
    for (final lang in languageCodes) {
      testWidgets(lang, (t) async {
        await setSize(t, const Size(360, 700));
        Store.i.settings.language = lang;
        await Store.i.saveSettings();
        final l = S.forCode(lang);
        await Store.i.upsertGh(GhCommand(
            id: 'g',
            name: l['ghTitle'],
            description: l['ghHint'],
            repo: 'acme/tool',
            cmd: 'bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh)',
            pending: 'bash <(curl -Ls https://raw.githubusercontent.com/acme/tool/master/install.sh) --v2',
            missing: true));
        await launch(t);
        await openReady(t, l);
        await reveal(t, find.byKey(const ValueKey('gh-g')));
        await t.tap(find.byKey(const ValueKey('gh-g')));
        await t.pumpAndSettle();
        expect(find.text(l['ghChangedTitle']), findsOneWidget);
        await t.tap(find.text(l['cancel']).last);
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('gh-add')));
        await t.pumpAndSettle();
        await t.tap(find.text(l['ghSourceRepo']));
        await t.pumpAndSettle();
        await t.enterText(find.byKey(const ValueKey('gh-repo')), 'github.com/acme/tool');
        await t.tap(find.byKey(const ValueKey('gh-read')));
        await t.pumpAndSettle();
        await t.drag(_vScroll.last, const Offset(0, -3000));
        await t.pumpAndSettle();
        await t.pumpWidget(const SizedBox());
      });
    }
  });
}

late void Function(String) _setReadme;
