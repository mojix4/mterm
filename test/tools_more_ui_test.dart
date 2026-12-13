// UI of the Docker, Cron, Domains & SSL and History tabs, driven by a fake
// SSH exec (no server needed, runs in CI).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/cron_tools.dart';
import 'package:mterm/device_files.dart' as files;
import 'package:mterm/docker_tools.dart';
import 'package:mterm/domain_tools.dart';
import 'package:mterm/history_tools.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/main.dart';
import 'package:mterm/models.dart';
import 'package:mterm/screens/tools_screen.dart';
import 'package:mterm/session.dart';
import 'package:mterm/store.dart';
import 'package:mterm/tool_conn.dart';

import 'support.dart';
import 'tools_more_test.dart' show crontabSample, dockerSample, domainsSample, historySample, timersSample;

Future<bool> _trust(String t, String f, String? o) async => true;

class Fake extends ToolConn {
  Fake(Host h, {this.docker = true}) : super(h, hostKeyPrompt: _trust);
  final bool docker;
  final ran = <String>[];
  String crontab = crontabSample;
  String composeSaveReply = 'MTERM_SAVED\n';
  String nginxReply = 'MTERM_NGINX_OK\n';

  @override
  Future<ExecResult> run(String cmd, {Duration timeout = const Duration(seconds: 30)}) async {
    ran.add(cmd);
    if (cmd == toolsCapsCommand) return ExecResult(docker ? 'HAS_DOCKER=1\n' : 'HAS_DOCKER=0\n', 0);
    if (cmd == dockerOverviewCommand) return const ExecResult(dockerSample, 0);
    if (cmd == cronReadCommand) {
      return ExecResult('@@me\ndeploy\n@@user\n$crontab@@userhash\nabc\n@@root\nMTERM_NOSUDO\n@@timers\n$timersSample@@end\n', 0);
    }
    if (cmd.contains('MTERM_CRON_CHANGED')) return const ExecResult('MTERM_CRON_OK\n', 0);
    if (cmd == domainsCommand) return const ExecResult(domainsSample, 0);
    if (cmd == historyCommand) return const ExecResult(historySample, 0);
    if (cmd.startsWith('export LC_ALL=C\nF=')) return ExecResult(composeSaveReply, 0);
    if (cmd.contains('cat ') && cmd.contains('docker-compose.yml')) {
      return const ExecResult('services:\n  marzban:\n    image: gozargah/marzban:latest\n', 0);
    }
    if (cmd.contains('MTERM_NGINX_OK')) return ExecResult(nginxReply, nginxReply.contains('FAIL') ? 3 : 0);
    return const ExecResult('', 0);
  }

  @override
  void close() {}
}

final host = Host(id: 'a', label: 'Germany', host: '203.0.113.7', user: 'root');
final _vScroll = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);

Future<Fake> openTools(WidgetTester t, {bool docker = true, String tab = 'status'}) async {
  final c = Fake(host, docker: docker);
  navKey.currentState!.push(MaterialPageRoute(builder: (_) => ServerToolsScreen(host: host, conn: c)));
  await t.pumpAndSettle();
  if (tab != 'status') await goTab(t, tab);
  return c;
}

Future<void> goTab(WidgetTester t, String id) async {
  final f = find.byKey(ValueKey('tab-$id'));
  await t.ensureVisible(f);
  await t.pumpAndSettle();
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> reveal(WidgetTester t, Finder f) async {
  if (f.evaluate().isEmpty) await t.scrollUntilVisible(f, 200, scrollable: _vScroll.last);
  await t.ensureVisible(f.first);
  await t.pumpAndSettle();
}

Future<void> goBack(WidgetTester t) async {
  await navKey.currentState!.maybePop();
  await t.pumpAndSettle();
}

Future<void> english() async {
  Store.i.settings.language = 'en';
  await Store.i.saveSettings();
}

void main() {
  setUpAll(installMocks);
  setUp(freshStore);

  testWidgets('Docker tab only when docker exists', (t) async {
    await setSize(t, const Size(390, 844));
    await launch(t);
    await openTools(t, docker: false);
    expect(find.byKey(const ValueKey('tab-docker')), findsNothing);
    expect(find.byKey(const ValueKey('tab-cron')), findsOneWidget);
    await goBack(t);
    await t.pumpAndSettle();
    await openTools(t);
    expect(find.byKey(const ValueKey('tab-docker')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Docker: stacks, images, prune behind confirm, shell into container, compose editor', (t) async {
    await setSize(t, const Size(390, 844));
    await english();
    final l = S.forCode('en');
    await Store.i.upsertHost(host, HostSecret());
    await launch(t);
    final c = await openTools(t, tab: 'docker');
    expect(find.byKey(const ValueKey('dk-stack-marzban')), findsOneWidget);
    expect(find.text('1 of 2 running'), findsOneWidget);
    expect(find.text(l['dockerStandalone']), findsOneWidget);
    // images with filters
    await t.tap(find.text(l['dockerImages']));
    await t.pumpAndSettle();
    expect(find.text('${l['dockerDangling']} · 1'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('dk-filter-unused')));
    await t.pumpAndSettle();
    expect(find.text('redis:7'), findsOneWidget);
    expect(find.text('mysql:8'), findsNothing);
    // prune asks first; cancel runs nothing
    await t.tap(find.byKey(const ValueKey('dk-prune')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('dk-prune-all')));
    await t.pumpAndSettle();
    expect(find.text(l['dockerPruneUnusedBody']), findsOneWidget);
    await t.tap(find.text(l['cancel']).last);
    await t.pumpAndSettle();
    expect(c.ran.any((x) => x.contains('image prune')), isFalse);
    await t.tap(find.byKey(const ValueKey('dk-prune')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('dk-prune-dangling')));
    await t.pumpAndSettle();
    await t.tap(find.text(l['dockerPrune']).last);
    await t.pumpAndSettle();
    expect(c.ran.where((x) => x.contains('docker image prune -f') && !x.contains(' -a')), isNotEmpty);
    // remove an image asks first
    await t.tap(find.text('redis:7'));
    await t.pumpAndSettle();
    await t.tap(find.text(l['delete']).last);
    await t.pumpAndSettle();
    expect(c.ran.any((x) => x.contains('docker rmi redis:7')), isTrue);
    await t.pump(const Duration(seconds: 3));
    // pull
    await t.tap(find.byKey(const ValueKey('dk-pull')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('dk-pull-ref')), 'nginx:alpine');
    await t.tap(find.byKey(const ValueKey('dk-pull-go')));
    await t.pumpAndSettle();
    expect(c.ran.any((x) => x.contains('docker pull nginx:alpine')), isTrue);
    await t.pump(const Duration(seconds: 3));

    // compose editor: invalid file is reported (server reverted it)
    await t.tap(find.text(l['dockerContainers']));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('dk-stack-marzban')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('dk-edit-compose')));
    await t.pumpAndSettle();
    expect(find.textContaining('gozargah/marzban:latest'), findsOneWidget);
    c.composeSaveReply = 'MTERM_INVALID\nservices.marzban additional property foo not allowed\n';
    await t.enterText(find.byKey(const ValueKey('compose-text')), 'services:\n  marzban:\n    foo: 1\n');
    await t.tap(find.byKey(const ValueKey('compose-save')));
    await t.pumpAndSettle();
    expect(find.text(l['dockerComposeInvalid']), findsOneWidget);
    expect(find.textContaining('foo not allowed'), findsOneWidget);
    await t.tap(find.text(l['ok']));
    await t.pumpAndSettle();
    // valid save, then Pull & Recreate (asks first)
    c.composeSaveReply = 'MTERM_SAVED\n';
    await t.tap(find.byKey(const ValueKey('compose-save-recreate')));
    await t.pumpAndSettle();
    expect(find.text(l['dockerPullRecreate']), findsWidgets);
    await t.tap(find.text(l['dockerPullRecreate']).last);
    await t.pumpAndSettle();
    expect(c.ran.any((x) => x.contains('up -d --remove-orphans')), isTrue);
    await t.pump(const Duration(seconds: 3));
    await goBack(t);
    await t.pumpAndSettle();

    // shell into a running container opens a terminal that types docker exec
    await t.tap(find.byKey(const ValueKey('dk-ctr-portainer')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('dk-shell')));
    await t.pump();
    final s = Sessions.i.list.last;
    expect(s.extraCommand, dockerShellCommand('cccccccccccc3333'));
    expect(s.host.id, host.id);
    for (final x in List.of(Sessions.i.list)) {
      Sessions.i.close(x);
    }
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 70)); // let the black-holed connect attempt time out
  });

  testWidgets('Cron: add with the picker, turn off, delete; timers listed', (t) async {
    await setSize(t, const Size(390, 844));
    await english();
    final l = S.forCode('en');
    await launch(t);
    final c = await openTools(t, docker: false, tab: 'cron');
    expect(find.text('Every 5 min'), findsOneWidget);
    expect(find.text('Daily at 03:30'), findsOneWidget);
    expect(find.text(l['cronOff']), findsOneWidget);
    expect(find.text(l['cronRootNeedsSudo']), findsOneWidget);
    await reveal(t, find.byKey(const ValueKey('timer-apt-daily.timer')));
    // add: weekly Monday 02:15
    await t.drag(_vScroll.last, const Offset(0, 3000));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('cron-add')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('cron-p-weekly')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('cron-hour')));
    await t.pumpAndSettle();
    await t.tap(find.text('2').last);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('cron-minute')));
    await t.pumpAndSettle();
    await t.tap(find.text('5').last);
    await t.pumpAndSettle();
    final exprField = t.widget<TextField>(find.byKey(const ValueKey('cron-expr')));
    expect(exprField.controller!.text, '5 2 * * 1');
    expect(find.text('Every Monday at 02:05'), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('cron-cmd')), 'tar czf /b/\$(date +%F).tgz /etc');
    await t.tap(find.byKey(const ValueKey('cron-save')));
    await t.pumpAndSettle();
    final w = c.ran.lastWhere((x) => x.contains('MTERM_CRON_CHANGED'));
    expect(w, contains('abc'), reason: 'carries the hash it read');
    // the new table (base64) has the entry with % escaped
    final b64 = RegExp(r"printf '%s' '([A-Za-z0-9+/=]+)'").firstMatch(w)!.group(1)!;
    final table = String.fromCharCodes(Uri.parse('data:;base64,$b64').data!.contentAsBytes());
    expect(table, contains(r'5 2 * * 1 tar czf /b/$(date +\%F).tgz /etc'));
    expect(table, contains('MAILTO=""'), reason: 'other lines kept');
    expect(find.text(l['cronSaved']), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    // bad expression is refused
    await t.tap(find.byKey(const ValueKey('cron-add')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('cron-expr')), '99 * * * *');
    await t.enterText(find.byKey(const ValueKey('cron-cmd')), 'true');
    await t.tap(find.byKey(const ValueKey('cron-save')));
    await t.pumpAndSettle();
    expect(find.text(l['cronBadExpr']), findsWidgets);
    await goBack(t);
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 3));
    // turn off an entry
    final n = c.ran.length;
    await t.tap(find.byKey(const ValueKey('cron-0')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('cron-toggle')));
    await t.pumpAndSettle();
    expect(c.ran.length, greaterThan(n));
    final w2 = c.ran.lastWhere((x) => x.contains('MTERM_CRON_CHANGED'));
    final b2 = RegExp(r"printf '%s' '([A-Za-z0-9+/=]+)'").firstMatch(w2)!.group(1)!;
    expect(String.fromCharCodes(Uri.parse('data:;base64,$b2').data!.contentAsBytes()),
        contains('#MTERM-OFF# */5 * * * *'));
    await t.pump(const Duration(seconds: 3));
    // delete asks first
    await t.tap(find.byKey(const ValueKey('cron-1')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('cron-delete')));
    await t.pumpAndSettle();
    expect(find.text(l['cronDeleteBody']), findsOneWidget);
    await t.tap(find.text(l['cancel']).last);
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Domains: cert countdown, enable/disable with nginx -t, renew behind confirm', (t) async {
    await setSize(t, const Size(390, 844));
    await english();
    final l = S.forCode('en');
    await launch(t);
    final c = await openTools(t, docker: false, tab: 'domains');
    expect(find.byKey(const ValueKey('cert-panel.example.com')), findsOneWidget);
    expect(find.text(l['domExpired']), findsOneWidget);
    expect(find.text(l['domAutoRenewOff']), findsOneWidget);
    await reveal(t, find.byKey(const ValueKey('site-old')));
    await t.tap(find.byKey(const ValueKey('site-old')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('dom-toggle')));
    await t.pumpAndSettle();
    c.nginxReply = 'MTERM_NGINX_FAIL\nnginx: [emerg] unknown directive "foo"\n';
    await t.tap(find.text(l['domEnable']).last);
    await t.pumpAndSettle();
    expect(c.ran.any((x) => x.contains("ln -s '/etc/nginx/sites-available/old'")), isTrue);
    expect(find.text(l['domNginxTestFailed']), findsOneWidget);
    expect(find.textContaining('unknown directive'), findsOneWidget);
    await t.tap(find.text(l['ok']));
    await t.pumpAndSettle();
    // renew asks first
    await reveal(t, find.byKey(const ValueKey('dom-renew')));
    await t.tap(find.byKey(const ValueKey('dom-renew')));
    await t.pumpAndSettle();
    expect(find.text(l['domRenewBody']), findsOneWidget);
    await t.tap(find.text(l['cancel']).last);
    await t.pumpAndSettle();
    expect(c.ran.any((x) => x.contains('certbot renew')), isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('History: reboots, OOM, errors, sar; report exported as .md', (t) async {
    await setSize(t, const Size(390, 844));
    await english();
    final l = S.forCode('en');
    String? savedName, savedText;
    final orig = files.saveToDevice;
    files.saveToDevice = (name, bytes) async {
      savedName = name;
      savedText = String.fromCharCodes(bytes);
      return '/tmp/$name';
    };
    addTearDown(() => files.saveToDevice = orig);
    await launch(t);
    await openTools(t, docker: false, tab: 'history');
    expect(find.text(l.f('histCrashes', {'n': '1'})), findsOneWidget);
    expect(find.textContaining('mysqld'), findsOneWidget);
    await reveal(t, find.text(l['histSar']));
    expect(find.text('11% · iowait 1.3%'), findsOneWidget);
    await t.drag(_vScroll.last, const Offset(0, 3000));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('hist-export')));
    await t.pumpAndSettle();
    expect(savedName, startsWith('mterm-report-Germany-'));
    expect(savedName, endsWith('.md'));
    expect(savedText, contains('# Server report: Germany'));
    await t.pump(const Duration(seconds: 3));
    await t.pumpWidget(const SizedBox());
  });

  group('new tools tabs fit a 360x700 phone in every language', () {
    for (final lang in languageCodes) {
      testWidgets(lang, (t) async {
        await setSize(t, const Size(360, 700));
        Store.i.settings.language = lang;
        await Store.i.saveSettings();
        final l = S.forCode(lang);
        await launch(t);
        final c = await openTools(t);
        for (final id in ['docker', 'cron', 'domains', 'history']) {
          await goTab(t, id);
          await t.drag(_vScroll.last, const Offset(0, -4000));
          await t.pumpAndSettle();
        }
        await goTab(t, 'docker');
        await t.tap(find.text(l['dockerImages']));
        await t.pumpAndSettle();
        await t.drag(_vScroll.last, const Offset(0, -4000));
        await t.pumpAndSettle();
        await t.tap(find.text(l['dockerContainers']));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('dk-stack-marzban')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('dk-edit-compose')));
        await t.pumpAndSettle();
        await goBack(t);
        await t.pumpAndSettle();
        await goTab(t, 'cron');
        await t.drag(_vScroll.last, const Offset(0, 3000));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('cron-add')));
        await t.pumpAndSettle();
        for (final p in ['weekly', 'monthly', 'everyMinutes']) {
          await t.tap(find.byKey(ValueKey('cron-p-$p')));
          await t.pumpAndSettle();
        }
        await t.drag(_vScroll.last, const Offset(0, -3000));
        await t.pumpAndSettle();
        await goBack(t);
        await t.pumpAndSettle();
        expect(c.ran, contains(cronReadCommand));
        await t.pumpWidget(const SizedBox());
      });
    }
  });
}
