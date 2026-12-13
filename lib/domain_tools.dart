// Domains & SSL tab: nginx sites (enabled / available), certificate expiry
// from /etc/letsencrypt/live (openssl), safe enable/disable/reload (nginx -t
// first, roll back when it fails) and certbot renew / issue behind a confirm.
// Read-heavy by design. Script and checks adapted from ZentraDeck's
// domains_ssl.go (MIT, (c) 2026 Amir Hamrang, https://github.com/CyberRhythm/ZentraDeck).
import 'server_tools.dart';

/// Runs a whole script as root when possible (root, else `sudo -n`, else the
/// plain user so it still shows what it can read).
String asRootScript(String script) {
  final q = shQuote(script);
  return 'if [ "\$(id -u)" = 0 ]; then sh -c $q; elif sudo -n true 2>/dev/null; then sudo -n sh -c $q; else sh -c $q; fi';
}

final domainsCommand = asRootScript(r'''
export LC_ALL=C
echo @@meta
[ "$(id -u)" = 0 ] && echo ROOT=1 || echo ROOT=0
command -v nginx >/dev/null 2>&1 && echo NGINX=1 || echo NGINX=0
{ systemctl is-active --quiet nginx 2>/dev/null || pgrep -x nginx >/dev/null 2>&1; } && echo NGINX_RUNNING=1 || echo NGINX_RUNNING=0
command -v certbot >/dev/null 2>&1 && echo CERTBOT=1 || echo CERTBOT=0
{ systemctl is-enabled --quiet certbot.timer 2>/dev/null || systemctl is-enabled --quiet snap.certbot.renew.timer 2>/dev/null || grep -rqs certbot /etc/cron.d /etc/crontab; } && echo AUTORENEW=1 || echo AUTORENEW=0
echo @@sites
scan() {
  f="$1"; en="$2"; bn=$(basename "$f")
  case "$bn" in *.bak|*.mterm.bak|*~|*.dpkg-*) return ;; esac
  names=$(grep -hE '^[[:space:]]*server_name[[:space:]]' "$f" 2>/dev/null | sed -E 's/^[[:space:]]*server_name[[:space:]]+//; s/;.*//' | tr '\n' ' ' | tr -s ' ')
  pp=$(grep -hE '^[[:space:]]*proxy_pass[[:space:]]' "$f" 2>/dev/null | head -n 1 | sed -E 's/^[[:space:]]*proxy_pass[[:space:]]+//; s/;.*//')
  ssl=0; grep -qE 'ssl_certificate|listen[^;]*443' "$f" 2>/dev/null && ssl=1
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$bn" "$f" "$en" "$names" "$pp" "$ssl"
}
if [ -d /etc/nginx/sites-available ]; then
  for f in /etc/nginx/sites-available/*; do
    [ -f "$f" ] || continue
    en=0; [ -e "/etc/nginx/sites-enabled/$(basename "$f")" ] && en=1
    scan "$f" "$en"
  done
fi
if [ -d /etc/nginx/conf.d ]; then
  for f in /etc/nginx/conf.d/*.conf; do [ -f "$f" ] && scan "$f" C; done
fi
echo @@certs
if command -v openssl >/dev/null 2>&1; then
  for c in /etc/letsencrypt/live/*/fullchain.pem; do
    [ -f "$c" ] || continue
    d=$(basename "$(dirname "$c")")
    end=$(openssl x509 -enddate -noout -in "$c" 2>/dev/null | cut -d= -f2)
    iss=$(openssl x509 -issuer -noout -in "$c" 2>/dev/null | sed -n 's/.*O *= *\([^,/]*\).*/\1/p')
    san=$(openssl x509 -noout -ext subjectAltName -in "$c" 2>/dev/null | grep -o 'DNS:[^,]*' | cut -d: -f2 | tr '\n' ' ')
    printf '%s\t%s\t%s\t%s\n' "$d" "$end" "$iss" "$san"
  done
fi
[ -d /etc/letsencrypt/live ] && [ ! -r /etc/letsencrypt/live ] && echo CERTS_UNREADABLE
echo @@end
''');

class NginxSite {
  const NginxSite(this.name, this.path, this.state, this.serverNames, this.proxyPass, this.ssl);
  final String name, path;

  /// 'enabled' | 'available' (sites-available, not linked) | 'conf.d'
  final String state;
  final List<String> serverNames;
  final String proxyPass;
  final bool ssl;
  bool get enabled => state != 'available';
  bool get toggleable => state != 'conf.d';
}

enum CertStatus { valid, expiring, critical, expired }

class CertInfo {
  const CertInfo(this.name, this.notAfter, this.issuer, this.domains);
  final String name, issuer;
  final DateTime? notAfter;
  final List<String> domains;

  int? daysLeft(DateTime now) => notAfter == null ? null : notAfter!.difference(now).inHours ~/ 24;

  CertStatus status(DateTime now) {
    final d = daysLeft(now);
    if (d == null || d < 0) return CertStatus.expired;
    if (d < 7) return CertStatus.critical;
    if (d < 30) return CertStatus.expiring;
    return CertStatus.valid;
  }
}

class DomainsSnapshot {
  const DomainsSnapshot({
    this.root = false,
    this.nginx = false,
    this.nginxRunning = false,
    this.certbot = false,
    this.autoRenew = false,
    this.sites = const [],
    this.certs = const [],
    this.certsUnreadable = false,
  });
  final bool root, nginx, nginxRunning, certbot, autoRenew, certsUnreadable;
  final List<NginxSite> sites;
  final List<CertInfo> certs;

  /// The certificate covering [host] (exact name or wildcard), if any.
  CertInfo? certFor(String host) {
    for (final c in certs) {
      for (final d in [c.name, ...c.domains]) {
        if (d == host || (d.startsWith('*.') && host.endsWith(d.substring(1)))) return c;
      }
    }
    return null;
  }
}

const _months = {
  'Jan': 1, 'Feb': 2, 'Mar': 3, 'Apr': 4, 'May': 5, 'Jun': 6, //
  'Jul': 7, 'Aug': 8, 'Sep': 9, 'Oct': 10, 'Nov': 11, 'Dec': 12,
};

/// openssl's date ("Mar  3 12:00:00 2027 GMT") in UTC.
DateTime? parseOpensslDate(String s) {
  final m = RegExp(r'([A-Z][a-z]{2})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})\s+(\d{4})').firstMatch(s.trim());
  if (m == null) return null;
  final mon = _months[m.group(1)];
  if (mon == null) return null;
  return DateTime.utc(int.parse(m.group(6)!), mon, int.parse(m.group(2)!), int.parse(m.group(3)!),
      int.parse(m.group(4)!), int.parse(m.group(5)!));
}

DomainsSnapshot parseDomains(String out) {
  final sec = splitSections(out);
  final kv = parseKeyValues(sec['meta'] ?? '');
  final sites = <NginxSite>[];
  for (final line in (sec['sites'] ?? '').split('\n')) {
    final f = line.split('\t');
    if (f.length < 6 || f[0].isEmpty) continue;
    final state = f[2] == '1' ? 'enabled' : (f[2] == 'C' ? 'conf.d' : 'available');
    final names = f[3].split(' ').map((e) => e.trim()).where((e) => e.isNotEmpty && e != '_').toSet().toList();
    sites.add(NginxSite(f[0], f[1], state, names, f[4].trim(), f[5].trim() == '1'));
  }
  sites.sort((a, b) => a.enabled != b.enabled ? (a.enabled ? -1 : 1) : a.name.compareTo(b.name));
  final certs = <CertInfo>[];
  for (final line in (sec['certs'] ?? '').split('\n')) {
    final f = line.split('\t');
    if (f.length < 2 || f[0].isEmpty || f[0] == 'CERTS_UNREADABLE') continue;
    certs.add(CertInfo(f[0], parseOpensslDate(f[1]), f.length > 2 ? f[2].trim() : '',
        f.length > 3 ? f[3].split(' ').where((e) => e.isNotEmpty).toList() : const []));
  }
  final now = DateTime.now();
  certs.sort((a, b) => (a.daysLeft(now) ?? -9999).compareTo(b.daysLeft(now) ?? -9999));
  return DomainsSnapshot(
    root: kv['ROOT'] == '1',
    nginx: kv['NGINX'] == '1',
    nginxRunning: kv['NGINX_RUNNING'] == '1',
    certbot: kv['CERTBOT'] == '1',
    autoRenew: kv['AUTORENEW'] == '1',
    sites: sites,
    certs: certs,
    certsUnreadable: out.contains('CERTS_UNREADABLE'),
  );
}

final _siteName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
bool isValidSiteName(String n) => _siteName.hasMatch(n) && !n.contains('..');

final _domain = RegExp(r'^(\*\.)?[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)+$');
bool isValidDomain(String d) => d.length <= 253 && _domain.hasMatch(d) && !d.startsWith('*');
bool isValidEmail(String e) => RegExp(r'^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$').hasMatch(e);

const _sudoPrefix = r'''
S=""; if [ "$(id -u)" != 0 ]; then if sudo -n true 2>/dev/null; then S="sudo -n"; else echo MTERM_NEED_ROOT; exit 7; fi; fi
''';

/// `nginx -t`, then reload; nothing changes when the test fails.
const nginxTestReloadCommand = '${_sudoPrefix}export LC_ALL=C\n'
    r'if OUT=$($S nginx -t 2>&1); then $S systemctl reload nginx 2>/dev/null || $S nginx -s reload 2>&1; echo MTERM_NGINX_OK; '
    r'else echo MTERM_NGINX_FAIL; printf '"'%s\\n'"r' "$OUT"; exit 3; fi';

/// Enables (symlink into sites-enabled) or disables a site, runs `nginx -t`
/// and reloads; when the test fails the change is rolled back.
String nginxToggleCommand(String name, {required bool enable}) {
  if (!isValidSiteName(name)) throw ArgumentError(name);
  final avail = shQuote('/etc/nginx/sites-available/$name');
  final en = shQuote('/etc/nginx/sites-enabled/$name');
  final change = enable ? '\$S ln -s $avail $en' : '\$S mv $en /tmp/.mterm-nginx-$name.\$\$';
  final undo = enable ? '\$S rm -f $en' : '\$S mv /tmp/.mterm-nginx-$name.\$\$ $en';
  final cleanup = enable ? ':' : '\$S rm -f /tmp/.mterm-nginx-$name.\$\$';
  return '''${_sudoPrefix}export LC_ALL=C
$change || exit 4
if OUT=\$(\$S nginx -t 2>&1); then
  \$S systemctl reload nginx 2>/dev/null || \$S nginx -s reload 2>&1
  $cleanup
  echo MTERM_NGINX_OK
else
  $undo
  echo MTERM_NGINX_FAIL
  printf '%s\\n' "\$OUT"
  exit 3
fi''';
}

/// Read-only view of a site's config file.
String nginxShowCommand(String path) {
  if (!RegExp(r'^/etc/nginx/(sites-available|conf\.d)/[A-Za-z0-9][A-Za-z0-9._-]*$').hasMatch(path)) {
    throw ArgumentError(path);
  }
  return '${asRoot('cat ${shQuote(path)}')} 2>&1';
}

/// `certbot renew` for every certificate that is due (confirmed in the UI).
const certbotRenewCommand = '$_sudoPrefix\$S certbot renew --non-interactive 2>&1';

/// New certificate for [domain] through the nginx plugin (confirmed in the UI).
String certbotIssueCommand(String domain, {String email = ''}) {
  if (!isValidDomain(domain)) throw ArgumentError(domain);
  if (email.isNotEmpty && !isValidEmail(email)) throw ArgumentError(email);
  final mail = email.isEmpty ? '--register-unsafely-without-email' : '-m ${shQuote(email)}';
  return '$_sudoPrefix\$S certbot --nginx -d ${shQuote(domain)} --non-interactive --agree-tos $mail --redirect 2>&1';
}

/// Outcome of a nginx change / certbot run: (ok, message to show).
(bool, String) parseNginxResult(String out, int? exitCode) {
  if (out.contains('MTERM_NEED_ROOT')) return (false, 'MTERM_NEED_ROOT');
  if (out.contains('MTERM_NGINX_FAIL')) {
    return (false, out.substring(out.indexOf('MTERM_NGINX_FAIL') + 16).trim());
  }
  if (out.contains('MTERM_NGINX_OK')) return (true, '');
  return (exitCode == 0, out.trim());
}
