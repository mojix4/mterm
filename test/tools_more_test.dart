// Parsers and command builders of the Docker, Cron, Domains & SSL and
// History tabs and the new security checks (fixed sample text, no server).
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/cron_tools.dart';
import 'package:mterm/docker_tools.dart';
import 'package:mterm/domain_tools.dart';
import 'package:mterm/history_tools.dart';
import 'package:mterm/server_tools.dart';

const dockerSample = '@@ps\n'
    'aaaaaaaaaaaa1111\tmarzban-marzban-1\tgozargah/marzban:latest\trunning\tUp 3 days\tmarzban\t/opt/marzban/docker-compose.yml\t/opt/marzban\n'
    'bbbbbbbbbbbb2222\tmarzban-mysql-1\tmysql:8\texited\tExited (0) 2 hours ago\tmarzban\t/opt/marzban/docker-compose.yml,/opt/marzban/override.yml\t/opt/marzban\n'
    'cccccccccccc3333\tportainer\tportainer/portainer-ce\trunning\tUp 5 days\t\t\t\n'
    'dddddddddddd4444\tweb-app-1\tnginx:alpine\trunning\tUp 1 hour\tweb\t\t/srv/web\n'
    '@@inspect\n'
    'aaaaaaaaaaaa1111\tsha256:1111111111111111111111111111111111111111111111111111111111111111\n'
    'bbbbbbbbbbbb2222\tsha256:2222222222222222222222222222222222222222222222222222222222222222\n'
    '@@images\n'
    'sha256:1111111111111111111111111111111111111111111111111111111111111111\tgozargah/marzban\tlatest\t512MB\t3 weeks ago\n'
    'sha256:2222222222222222222222222222222222222222222222222222222222222222\tmysql\t8\t600MB\t2 months ago\n'
    'sha256:3333333333333333333333333333333333333333333333333333333333333333\tportainer/portainer-ce\tlatest\t300MB\t1 month ago\n'
    'sha256:4444444444444444444444444444444444444444444444444444444444444444\tredis\t7\t40MB\t1 year ago\n'
    'sha256:5555555555555555555555555555555555555555555555555555555555555555\t<none>\t<none>\t120MB\t5 months ago\n'
    '@@end\n';

const crontabSample = '''# m h dom mon dow command
MAILTO=""
*/5 * * * * /usr/local/bin/check.sh >/dev/null 2>&1
30 3 * * * /root/backup.sh
#MTERM-OFF# 0 4 * * 1 apt-get update
@reboot /opt/start.sh

''';

const timersSample = '''
Sun 2026-12-13 12:00:00 UTC 19min left Sun 2026-12-13 11:00:00 UTC 40min ago apt-daily.timer             apt-daily.service
Mon 2026-12-14 00:00:00 UTC 12h left   Sun 2026-12-13 00:00:01 UTC 11h ago   logrotate.timer             logrotate.service
n/a                         n/a        Sat 2026-12-12 08:00:00 UTC 1 day ago snapd.snap-repair.timer     snapd.snap-repair.service
''';

const domainsSample = '@@meta\nROOT=1\nNGINX=1\nNGINX_RUNNING=1\nCERTBOT=1\nAUTORENEW=0\n'
    '@@sites\n'
    'panel\t/etc/nginx/sites-available/panel\t1\tpanel.example.com www.panel.example.com \thttp://127.0.0.1:8000\t1\n'
    'old\t/etc/nginx/sites-available/old\t0\told.example.com \t\t0\n'
    'default\t/etc/nginx/sites-available/default\t1\t_ \t\t0\n'
    'api.conf\t/etc/nginx/conf.d/api.conf\tC\tapi.example.com \thttp://127.0.0.1:9000\t1\n'
    '@@certs\n'
    'panel.example.com\tMar  3 12:00:00 2027 GMT\tLet\'s Encrypt\tpanel.example.com www.panel.example.com \n'
    'api.example.com\tDec 20 10:00:00 2026 GMT\tLet\'s Encrypt\tapi.example.com \n'
    'gone.example.com\tNov  1 00:00:00 2026 GMT\tLet\'s Encrypt\tgone.example.com \n'
    '@@end\n';

const historySample = '''@@boot
2026-12-10 08:12:33
@@reboots
reboot   system boot  6.8.0-49-generic Wed Dec 10 08:12:33 2026   still running
shutdown system down  6.8.0-45-generic Wed Dec 10 08:10:01 2026 - Wed Dec 10 08:12:33 2026  (00:02)
reboot   system boot  6.8.0-45-generic Sun Nov  2 10:00:00 2026 - crash                     (37+22:10)
@@oom
2026-12-11T03:10:11+0000 vps kernel: Out of memory: Killed process 4321 (mysqld) total-vm:2000000kB
2026-12-12T04:00:00+0000 vps kernel: oom-kill:constraint=CONSTRAINT_NONE,task=java,pid=99
2026-12-12T04:00:00+0000 vps kernel: Out of memory: Killed process 99 (java) total-vm:1kB
@@errors
2026-12-13T01:00:00+0000 vps systemd[1]: nginx.service: Failed with result 'exit-code'.
2026-12-13T02:00:00+0000 vps sshd[22]: error: kex_exchange_identification: Connection closed
@@sar
SAR=1
@@sarcpu
00:00:01        CPU     %user     %nice   %system   %iowait    %steal     %idle
Average:        all      7.50      0.00      2.50      1.25      0.00     88.75
@@sarmem
00:00:01    kbmemfree   kbavail kbmemused  %memused kbbuffers  kbcached  kbcommit   %commit  kbactive   kbinact   kbdirty
Average:       200000    900000   1000000     55.20     10000    500000   2000000     80.00    600000    300000       100
@@sarload
00:00:01      runq-sz  plist-sz   ldavg-1   ldavg-5  ldavg-15   blocked
Average:            1       300      0.42      0.38      0.35         0
@@end
''';

void main() {
  group('docker', () {
    test('containers grouped by compose project, images in use / unused / dangling', () {
      final d = parseDockerOverview(dockerSample);
      expect(d.hasDocker, isTrue);
      expect(d.containers, hasLength(4));
      final (stacks, loose) = d.grouped();
      expect(stacks.map((s) => s.name), ['marzban', 'web']);
      expect(stacks.first.containers.map((c) => c.name), ['marzban-marzban-1', 'marzban-mysql-1']);
      expect(stacks.first.running, 1);
      expect(stacks.first.configFile, '/opt/marzban/docker-compose.yml', reason: 'first of several files');
      expect(stacks[1].configFile, '/srv/web/docker-compose.yml', reason: 'from the working dir');
      expect(loose.single.name, 'portainer');
      final img = {for (final i in d.images) i.ref: i};
      expect(img['gozargah/marzban:latest']!.containers, ['marzban-marzban-1']);
      expect(img['mysql:8']!.inUse, isTrue, reason: 'stopped containers still use their image');
      expect(img['portainer/portainer-ce:latest']!.containers, ['portainer'], reason: 'matched by repo for :latest');
      expect(img['redis:7']!.inUse, isFalse);
      final dangling = d.images.firstWhere((i) => i.dangling);
      expect(dangling.ref, '555555555555');
      expect((d.inUseCount, d.unusedCount, d.danglingCount), (3, 2, 1));
      expect(d.images.first.inUse, isTrue, reason: 'in-use images first');
      expect(parseDockerOverview('NO_DOCKER\n').hasDocker, isFalse);
      final denied = parseDockerOverview('@@ps\npermission denied while trying to connect to the Docker daemon socket\n'
          '@@inspect\n@@images\n@@end\n');
      expect(denied.error, contains('permission denied'));
    });

    test('commands validate their input; shell opens bash or sh', () {
      expect(dockerPullCommand('nginx:alpine'), contains('docker pull nginx:alpine'));
      expect(dockerPullCommand('ghcr.io/owner/app@sha256:abc'), contains('ghcr.io/owner/app@sha256:abc'));
      for (final bad in ['nginx; rm -rf /', r'$(reboot)', 'a b', '', '../x', 'nginx:']) {
        expect(() => dockerPullCommand(bad), throwsArgumentError, reason: bad);
      }
      expect(dockerPruneImagesCommand(all: false), contains('docker image prune -f'));
      expect(dockerPruneImagesCommand(all: false), isNot(contains(' -a')));
      expect(dockerPruneImagesCommand(all: true), contains('image prune -f -a'));
      expect(dockerRemoveContainerCommand('abc123'), contains('docker rm abc123'));
      expect(() => dockerRemoveContainerCommand('x;y'), throwsArgumentError);
      final sh = dockerShellCommand('aaaaaaaaaaaa');
      expect(sh, contains("docker exec -it aaaaaaaaaaaa sh -c 'bash || sh'"));
      expect(sh, contains('sudo docker exec'));
      expect(sh.contains('\n'), isFalse, reason: 'typed as one line');
      expect(dockerOverviewCommand, contains('com.docker.compose.project.config_files'));
      for (final bad in ['rm ', 'prune', 'docker stop', 'docker rm']) {
        expect(dockerOverviewCommand.contains(bad), isFalse, reason: 'overview only reads: $bad');
      }
    });

    test('compose save: backup, validate, revert on error', () {
      expect(isValidComposePath('/opt/marzban/docker-compose.yml'), isTrue);
      expect(isValidComposePath('/srv/app/compose.yaml'), isTrue);
      for (final bad in ['docker-compose.yml', '/etc/passwd', "/opt/a'b.yml", '/opt/../etc/x.yml', '/opt/x.yml; reboot']) {
        expect(isValidComposePath(bad), isFalse, reason: bad);
      }
      final cmd = composeSaveCommand('/opt/marzban/docker-compose.yml', "services:\n  a:\n    image: 'x'\n");
      expect(cmd, contains('.mterm.bak'));
      expect(cmd, contains('config -q'));
      final bak = cmd.indexOf('.mterm.bak"'), write = cmd.indexOf(r'cp "$T" "$F"'), check = cmd.indexOf('config -q');
      expect(bak, lessThan(write), reason: 'backup before write');
      expect(write, lessThan(check));
      expect(cmd.indexOf(r'cp "$F.mterm.bak" "$F"'), greaterThan(check), reason: 'revert after a failed check');
      expect(cmd.contains("image: 'x'"), isFalse, reason: 'content travels base64-encoded');
      expect(() => composeSaveCommand('/opt/x.yml', 'a' * (maxComposeBytes + 1)), throwsArgumentError);
      expect(parseComposeSave('MTERM_SAVED\n', 0).$1, ComposeSave.saved);
      final inv = parseComposeSave('MTERM_INVALID\nservices.a Additional property foo is not allowed\n', 3);
      expect(inv.$1, ComposeSave.invalid);
      expect(inv.$2, contains('foo is not allowed'));
      expect(parseComposeSave('MTERM_NOCOMPOSE\n', 4).$1, ComposeSave.noCompose);
      expect(parseComposeSave('MTERM_NOWRITE\n', 6).$1, ComposeSave.noWrite);
      expect(parseComposeSave('', 255), (ComposeSave.failed, 'exit 255'));
      final up = composePullRecreateCommand('/opt/marzban/docker-compose.yml');
      expect(up.indexOf(' pull'), lessThan(up.indexOf('up -d --remove-orphans')));
    });
  });

  group('cron', () {
    test('parses a crontab and keeps everything else as-is', () {
      final t = parseCrontab(crontabSample, hash: 'h');
      expect(t.entries.map((e) => e.schedule), ['*/5 * * * *', '30 3 * * *', '0 4 * * 1', '@reboot']);
      expect(t.entries[2].enabled, isFalse);
      expect(t.entries[2].command, 'apt-get update');
      expect(t.entries[1].command, '/root/backup.sh');
      expect(t.render(), crontabSample.trimRight() + '\n', reason: 'unchanged round trip');
      t.entries[0].enabled = false;
      t.entries[2].enabled = true;
      t.lines.removeWhere((l) => l.entry?.schedule == '@reboot');
      final r = t.render();
      expect(r, contains('#MTERM-OFF# */5 * * * * /usr/local/bin/check.sh'));
      expect(r, contains('\n0 4 * * 1 apt-get update'));
      expect(r, contains('MAILTO=""'));
      expect(r, contains('# m h dom mon dow command'));
      expect(r.contains('@reboot'), isFalse);
      expect(parseCrontab('').render(), '');
    });

    test('schedule validation, presets and the picker', () {
      for (final ok in ['* * * * *', '*/15 * * * *', '0 3 * * 1-5', '30 2 1 */2 *', '0 0 * * sun', '@daily', '@reboot']) {
        expect(isValidCronSchedule(ok), isTrue, reason: ok);
      }
      for (final bad in ['', '* * * *', '61 * * * *', '0 25 * * *', '@sometimes', '* * * * * *', r'0 3 * * $(id)']) {
        expect(isValidCronSchedule(bad), isFalse, reason: bad);
      }
      expect(cronPresetOf('*/10 * * * *').preset, CronPreset.everyMinutes);
      expect(cronPresetOf('*/10 * * * *').n, 10);
      expect(cronPresetOf('15 * * * *').preset, CronPreset.hourly);
      expect(cronPresetOf('30 3 * * *'), (preset: CronPreset.daily, n: 15, minute: 30, hour: 3, dow: 1, dom: 1));
      expect(cronPresetOf('0 4 * * 7').dow, 0, reason: '7 is Sunday too');
      expect(cronPresetOf('0 4 1 * *').preset, CronPreset.monthly);
      expect(cronPresetOf('@reboot').preset, CronPreset.reboot);
      expect(cronPresetOf('0 3 * * 1-5').preset, CronPreset.custom);
      for (final p in CronPreset.values) {
        final e = cronExpression(p, n: 5, minute: 7, hour: 8, dow: 2, dom: 9);
        if (p == CronPreset.custom) {
          expect(e, isNull);
          continue;
        }
        expect(isValidCronSchedule(e!), isTrue, reason: e);
        expect(cronPresetOf(e).preset, p, reason: e);
      }
      expect(escapeCronPercent(r'tar czf /b/$(date +%F).tgz /etc && echo 50\%'),
          r'tar czf /b/$(date +\%F).tgz /etc && echo 50\%');
    });

    test('snapshot: user, root and systemd timers', () {
      final s = parseCronSnapshot('@@me\ndeploy\n@@user\n$crontabSample@@userhash\nabc\n@@root\n0 1 * * * /root/x.sh\n'
          '@@roothash\ndef\n@@timers\n$timersSample@@end\n');
      expect(s.me, 'deploy');
      expect(s.user.entries, hasLength(4));
      expect(s.user.hash, 'abc');
      expect(s.root!.entries.single.command, '/root/x.sh');
      expect(s.root!.hash, 'def');
      expect(s.timers.map((t) => t.unit), ['apt-daily.timer', 'logrotate.timer', 'snapd.snap-repair.timer']);
      expect(s.timers.first.next, 'Sun 2026-12-13 12:00:00 UTC');
      expect(s.timers.first.last, 'Sun 2026-12-13 11:00:00 UTC');
      expect(s.timers.first.activates, 'apt-daily.service');
      expect(s.timers.last.next, '');
      expect(s.timers.last.last, 'Sat 2026-12-12 08:00:00 UTC');
      final asRoot = parseCronSnapshot('@@me\nroot\n@@user\n@@userhash\n$emptySha256\n@@root\nMTERM_SAME\n@@timers\n@@end\n');
      expect(asRoot.root, isNull);
      expect(asRoot.rootNoSudo, isFalse);
      expect(parseCronSnapshot('@@me\nu\n@@user\n@@root\nMTERM_NOSUDO\n@@end\n').rootNoSudo, isTrue);
    });

    test('write: refuses a crontab changed meanwhile, backs up, then installs', () {
      final t = parseCrontab('0 1 * * * /x.sh\n', hash: 'a' * 64);
      final w = cronWriteCommand(t, root: false);
      expect(w, contains('a' * 64));
      expect(w.indexOf('MTERM_CRON_CHANGED'), lessThan(w.indexOf('.bak')));
      expect(w.indexOf('.bak'), lessThan(w.indexOf(r'crontab "$T"')));
      expect(w.contains('-u root'), isFalse);
      final r = cronWriteCommand(parseCrontab(''), root: true);
      expect(r, contains(emptySha256), reason: 'no crontab yet');
      expect(r, contains('R crontab -u root "\$T"'));
      expect(cronReadCommand.contains('crontab -r'), isFalse);
    });
  });

  group('domains & ssl', () {
    test('sites, certificates and expiry countdown', () {
      final d = parseDomains(domainsSample);
      expect((d.root, d.nginx, d.nginxRunning, d.certbot, d.autoRenew), (true, true, true, true, false));
      expect(d.sites.map((s) => s.name), ['api.conf', 'default', 'panel', 'old'], reason: 'enabled first');
      final panel = d.sites.firstWhere((s) => s.name == 'panel');
      expect(panel.serverNames, ['panel.example.com', 'www.panel.example.com']);
      expect(panel.proxyPass, 'http://127.0.0.1:8000');
      expect(panel.ssl, isTrue);
      expect(d.sites.firstWhere((s) => s.name == 'default').serverNames, isEmpty, reason: '_ is not a name');
      expect(d.sites.firstWhere((s) => s.name == 'old').enabled, isFalse);
      expect(d.sites.firstWhere((s) => s.name == 'api.conf').toggleable, isFalse);
      final now = DateTime.utc(2026, 12, 13, 12);
      final c = {for (final x in d.certs) x.name: x};
      expect(c['panel.example.com']!.daysLeft(now), 80);
      expect(c['panel.example.com']!.status(now), CertStatus.valid);
      expect(c['api.example.com']!.daysLeft(now), 6);
      expect(c['api.example.com']!.status(now), CertStatus.critical);
      expect(c['gone.example.com']!.status(now), CertStatus.expired);
      expect(d.certFor('www.panel.example.com')?.name, 'panel.example.com');
      expect(parseOpensslDate('Mar  3 12:00:00 2027 GMT'), DateTime.utc(2027, 3, 3, 12));
      expect(parseOpensslDate('garbage'), isNull);
    });

    test('changes test nginx first and roll back', () {
      final on = nginxToggleCommand('panel', enable: true);
      expect(on.indexOf('ln -s'), lessThan(on.indexOf('nginx -t')));
      expect(on, contains("rm -f '/etc/nginx/sites-enabled/panel'"), reason: 'undo on failure');
      final off = nginxToggleCommand('panel', enable: false);
      expect(off.indexOf('mv '), lessThan(off.indexOf('nginx -t')));
      expect(() => nginxToggleCommand('../passwd', enable: true), throwsArgumentError);
      expect(() => nginxToggleCommand('a b', enable: true), throwsArgumentError);
      expect(nginxTestReloadCommand.indexOf('nginx -t'), lessThan(nginxTestReloadCommand.indexOf('reload')));
      expect(certbotIssueCommand('example.com'), contains('--register-unsafely-without-email'));
      expect(certbotIssueCommand('example.com', email: 'a@b.co'), contains("-m 'a@b.co'"));
      expect(() => certbotIssueCommand('exa mple.com'), throwsArgumentError);
      expect(() => certbotIssueCommand('example.com', email: "x';reboot"), throwsArgumentError);
      expect(nginxShowCommand('/etc/nginx/sites-available/panel'), contains('cat'));
      expect(() => nginxShowCommand('/etc/shadow'), throwsArgumentError);
      expect(parseNginxResult('MTERM_NGINX_OK\n', 0), (true, ''));
      expect(parseNginxResult('MTERM_NGINX_FAIL\nnginx: [emerg] unknown directive\n', 3).$2, contains('emerg'));
      expect(parseNginxResult('MTERM_NEED_ROOT\n', 7).$2, 'MTERM_NEED_ROOT');
      for (final bad in ['rm ', 'ln -s', 'certbot renew', 'reload']) {
        expect(domainsCommand.contains(bad), isFalse, reason: 'overview only reads: $bad');
      }
    });
  });

  group('history', () {
    test('reboots, OOM kills, errors and sar averages', () {
      final h = parseHistory(historySample);
      expect(h.bootedAt, '2026-12-10 08:12:33');
      expect(h.events, hasLength(3));
      expect(h.reboots, 2);
      expect(h.crashes, 1);
      expect(h.events.first.running, isTrue);
      expect(h.events.first.kernel, '6.8.0-49-generic');
      expect(h.events.first.start, 'Wed Dec 10 08:12:33 2026');
      expect(h.events[1].end, 'Wed Dec 10 08:12:33 2026');
      expect(h.oom.map((o) => o.process), ['mysqld', 'java']);
      expect(h.oom.first.pid, 4321);
      expect(h.errors, hasLength(2));
      expect(h.hasSar, isTrue);
      expect(h.sar.cpuBusy, closeTo(11.25, 0.001));
      expect(h.sar.iowait, 1.25);
      expect(h.sar.memUsed, 55.2);
      expect(h.sar.load1, 0.42);
      expect(h.sar.load15, 0.35);
      final none = parseHistory('@@boot\n@@reboots\n@@oom\n@@errors\n@@sar\nSAR=0\n@@end\n');
      expect(none.hasSar, isFalse);
      expect(none.sar.isEmpty, isTrue);
      expect(historyCommand.contains('rm '), isFalse);
    });

    test('markdown report', () {
      final md = historyMarkdown(parseHistory(historySample),
          server: 'Germany', at: DateTime(2026, 12, 13, 12, 30), labels: const {'title': 'Server report'});
      expect(md, startsWith('# Server report: Germany'));
      expect(md, contains('2026-12-13 12:30'));
      expect(md, contains('| reboot (crash) | Sun Nov 2 10:00:00 2026'));
      expect(md, contains('`mysqld` (PID 4321)'));
      expect(md, contains("nginx.service: Failed with result 'exit-code'."));
      expect(md, contains('- CPU: 11.3% (iowait 1.3%)'));
      expect('```'.allMatches(md).length.isEven, isTrue);
    });
  });

  group('security audit additions', () {
    const base = 'ROOTLOGIN=no\nPASSAUTH=no\nUFW=active\nFIREWALLD=none\nINPUTRULES=1\nINPUTDROP=1\n'
        'F2B=installed\nF2BACTIVE=active\nPKG=apt\nSECUPD=0\n';
    final now = DateTime.utc(2026, 12, 13);

    test('certificates expiring within 30 days', () {
      var a = parseAudit('${base}SSHVER=9.9\nKEXMLKEM=1\nCERT=a.example.com|Mar  3 12:00:00 2027 GMT\n', now: now);
      var c = a.firstWhere((e) => e.id == 'sslExpiry');
      expect(c.level, AuditLevel.ok);
      expect(c.value, 'a.example.com: 80 d');
      a = parseAudit(
          '${base}CERT=a.example.com|Mar  3 12:00:00 2027 GMT\nCERT=b.example.com|Dec 20 00:00:00 2026 GMT\n'
          'CERT=c.example.com|Dec  1 00:00:00 2026 GMT\n',
          now: now);
      c = a.firstWhere((e) => e.id == 'sslExpiry');
      expect(c.level, AuditLevel.warn);
      expect(c.value, 'c.example.com: expired, b.example.com: 7 d');
      expect(c.fix, contains('certbot renew'));
      c = parseAudit(base, now: now).firstWhere((e) => e.id == 'sslExpiry');
      expect(c.level, AuditLevel.ok);
      expect(c.value, contains('none'));
    });

    test('OpenSSH post-quantum key exchange', () {
      AuditItem pq(String s) => parseAudit('$base$s', now: now).firstWhere((e) => e.id == 'pqKex');
      expect(pq('SSHVER=9.9\nKEXMLKEM=1\nKEXSNTRUP=1\nKEXCFG=\n').level, AuditLevel.ok);
      expect(pq('SSHVER=10.0\nKEXMLKEM=1\n').value, 'OpenSSH 10.0 · mlkem768x25519');
      final old = pq('SSHVER=9.6\nKEXMLKEM=0\nKEXSNTRUP=1\n');
      expect(old.level, AuditLevel.warn);
      expect(old.value, 'OpenSSH 9.6 · sntrup761 only');
      expect(old.fix, contains('--only-upgrade -y openssh-server'));
      final ancient = pq('SSHVER=8.2\nKEXMLKEM=0\nKEXSNTRUP=0\n');
      expect(ancient.value, contains('no PQ kex'));
      final blocked = pq('SSHVER=9.9\nKEXMLKEM=1\nKEXCFG=curve25519-sha256,diffie-hellman-group16-sha512\n');
      expect(blocked.level, AuditLevel.warn);
      expect(blocked.fix, contains('KexAlgorithms mlkem768x25519-sha256'));
      expect(blocked.fix, contains('sshd -t'));
      expect(pq('').level, AuditLevel.unknown);
      expect(auditCommand, contains('ssh -Q kex'));
      expect(auditCommand, contains('/etc/letsencrypt/live'));
    });
  });
}
