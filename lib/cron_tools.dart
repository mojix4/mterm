// Cron tab of the Tools screen: the SSH user's and root's crontab (add, edit,
// turn on/off, delete) and a read-only list of systemd timers.
//
// Writes are safe: the current crontab is backed up to ~/.mterm/ first, the
// write is refused when the crontab changed on the server since it was read
// (hash check), and the new table goes in with `crontab <file>`.
// Idea and command flow adapted from ZentraDeck's security_cron.go (MIT,
// (c) 2026 Amir Hamrang, https://github.com/CyberRhythm/ZentraDeck).
import 'dart:convert';

import 'server_tools.dart';

/// Marker for an entry the user switched off (the line stays in the crontab).
const cronOffMarker = '#MTERM-OFF# ';

const cronReadCommand = r'''
export LC_ALL=C
H() { sha256sum 2>/dev/null | cut -c1-64; }
echo @@me; id -un
echo @@user; crontab -l 2>/dev/null
echo @@userhash; crontab -l 2>/dev/null | H
echo @@root
if [ "$(id -u)" = 0 ]; then echo MTERM_SAME
elif sudo -n true 2>/dev/null; then sudo -n crontab -l -u root 2>/dev/null; echo @@roothash; sudo -n crontab -l -u root 2>/dev/null | H
else echo MTERM_NOSUDO; fi
echo @@timers; systemctl list-timers --all --no-pager --no-legend 2>/dev/null
echo @@end
''';

class CronEntry {
  CronEntry(this.schedule, this.command, {this.enabled = true});
  String schedule, command;
  bool enabled;

  /// The crontab line for this entry.
  String get line => '${enabled ? '' : cronOffMarker}$schedule $command';
}

/// One line of a crontab: an entry, or anything else kept as-is (comments,
/// blank lines, VAR=value).
class CronLine {
  CronLine.raw(this.raw) : entry = null;
  CronLine.entry(CronEntry this.entry) : raw = '';
  final String raw;
  final CronEntry? entry;
  String get text => entry?.line ?? raw;
}

class CronTable {
  CronTable(this.lines, this.hash);
  final List<CronLine> lines;

  /// sha256 of the crontab as read ('' when none); a write is refused when
  /// the server's crontab no longer matches it.
  final String hash;
  List<CronEntry> get entries => [for (final l in lines) if (l.entry != null) l.entry!];

  String render() {
    final t = lines.map((l) => l.text).join('\n').trimRight();
    return t.isEmpty ? '' : '$t\n';
  }
}

final _special = RegExp(r'^@(reboot|yearly|annually|monthly|weekly|daily|midnight|hourly)$');
final _field = RegExp(r'^[0-9A-Za-z*,/\-]+$');

/// True for a valid schedule: 5 fields or one of @reboot, @daily, ...
bool isValidCronSchedule(String s) {
  final t = s.trim();
  if (_special.hasMatch(t)) return true;
  final f = t.split(RegExp(r'\s+'));
  if (f.length != 5 || !f.every(_field.hasMatch)) return false;
  // rough range checks for plain numbers
  const max = [59, 23, 31, 12, 7];
  for (var i = 0; i < 5; i++) {
    for (final n in RegExp(r'\d+').allMatches(f[i])) {
      final v = int.parse(n.group(0)!);
      final isStep = f[i].contains('/${n.group(0)}');
      if (!isStep && v > max[i]) return false;
    }
  }
  return true;
}

CronEntry? parseCronEntry(String line) {
  var l = line.trim();
  var enabled = true;
  if (l.startsWith(cronOffMarker.trim())) {
    enabled = false;
    l = l.substring(cronOffMarker.trim().length).trim();
  }
  if (l.isEmpty || l.startsWith('#')) return null;
  final parts = l.split(RegExp(r'\s+'));
  if (parts.first.startsWith('@')) {
    if (!_special.hasMatch(parts.first) || parts.length < 2) return null;
    return CronEntry(parts.first, l.substring(parts.first.length).trim(), enabled: enabled);
  }
  if (parts.length < 6) return null;
  final sched = parts.take(5).join(' ');
  if (!isValidCronSchedule(sched)) return null; // e.g. VAR=value
  final m = RegExp(r'^(\S+\s+){5}').firstMatch(l)!;
  return CronEntry(sched, l.substring(m.end).trim(), enabled: enabled);
}

CronTable parseCrontab(String text, {String hash = ''}) {
  final lines = <CronLine>[];
  for (final l in text.split('\n')) {
    final e = parseCronEntry(l);
    lines.add(e == null ? CronLine.raw(l.trimRight()) : CronLine.entry(e));
  }
  while (lines.isNotEmpty && lines.last.entry == null && lines.last.raw.trim().isEmpty) {
    lines.removeLast();
  }
  return CronTable(lines, hash);
}

class SystemdTimer {
  const SystemdTimer(this.unit, this.activates, this.next, this.last);
  final String unit, activates;

  /// "Sun 2026-12-13 12:00:00 UTC", or '' (n/a).
  final String next, last;
}

final _stamp = RegExp(r'\w{3} \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}(?: [A-Z][A-Za-z0-9+\-]*)?');

/// `systemctl list-timers --all --no-legend` lines.
List<SystemdTimer> parseTimers(String text) {
  final out = <SystemdTimer>[];
  for (var line in text.split('\n')) {
    line = line.trim();
    final toks = line.split(RegExp(r'\s+'));
    final ui = toks.indexWhere((t) => t.endsWith('.timer'));
    if (ui < 0) continue;
    final head = toks.take(ui).join(' ');
    final stamps = _stamp.allMatches(head).map((m) => m.group(0)!).toList();
    final nextNa = head.startsWith('n/a') || head.startsWith('-');
    final next = nextNa ? '' : (stamps.isNotEmpty ? stamps.first : '');
    final last = nextNa ? (stamps.isNotEmpty ? stamps.first : '') : (stamps.length > 1 ? stamps[1] : '');
    out.add(SystemdTimer(toks[ui], ui + 1 < toks.length ? toks[ui + 1] : '', next, last));
  }
  return out;
}

class CronSnapshot {
  const CronSnapshot({required this.me, required this.user, this.root, this.rootNoSudo = false, this.timers = const []});
  final String me;
  final CronTable user;

  /// root's crontab when readable and not the same as [user].
  final CronTable? root;

  /// Not root and no passwordless sudo: root's crontab can't be read.
  final bool rootNoSudo;
  final List<SystemdTimer> timers;
}

CronSnapshot parseCronSnapshot(String out) {
  final sec = splitSections(out);
  final rootText = sec['root'] ?? '';
  CronTable? root;
  var noSudo = false;
  if (rootText.contains('MTERM_NOSUDO')) {
    noSudo = true;
  } else if (!rootText.contains('MTERM_SAME')) {
    root = parseCrontab(rootText, hash: (sec['roothash'] ?? '').trim());
  }
  return CronSnapshot(
    me: (sec['me'] ?? '').trim(),
    user: parseCrontab(sec['user'] ?? '', hash: (sec['userhash'] ?? '').trim()),
    root: root,
    rootNoSudo: noSudo,
    timers: parseTimers(sec['timers'] ?? ''),
  );
}

/// sha256 of an empty input (what `crontab -l | sha256sum` gives with no crontab).
const emptySha256 = 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';

/// Installs [table] as the user's (or, [root], root's) crontab: backs the
/// current one up to ~/.mterm/, refuses when it changed since it was read,
/// then `crontab <file>`. Prints MTERM_CRON_OK, MTERM_CRON_CHANGED or an error.
String cronWriteCommand(CronTable table, {required bool root}) {
  final text = table.render();
  for (final l in text.split('\n')) {
    if (l.length > 2000) throw ArgumentError('line too long');
  }
  final b64 = base64.encode(utf8.encode(text));
  final expect = table.hash.isEmpty ? emptySha256 : table.hash;
  final r = root ? 'R' : '';
  return '''export LC_ALL=C
R() { if [ "\$(id -u)" = 0 ]; then "\$@"; else sudo -n "\$@"; fi; }
L() { $r crontab -l ${root ? '-u root ' : ''}2>/dev/null; }
CUR=\$(L | sha256sum | cut -c1-64)
if [ "\$CUR" != "$expect" ]; then echo MTERM_CRON_CHANGED; exit 3; fi
mkdir -p "\$HOME/.mterm" && chmod 700 "\$HOME/.mterm"
B="\$HOME/.mterm/crontab-${root ? 'root' : '\$(id -un)'}-\$(date +%Y%m%d-%H%M%S).bak"
L > "\$B"; chmod 600 "\$B"
T=\$(mktemp) || exit 5
printf '%s' '$b64' | base64 -d > "\$T"
chmod 644 "\$T"
if $r crontab ${root ? '-u root ' : ''}"\$T" 2>&1; then rm -f "\$T"; echo MTERM_CRON_OK; else rm -f "\$T"; echo MTERM_CRON_FAILED; exit 4; fi''';
}

// ---- visual schedule picker

enum CronPreset { everyMinutes, hourly, daily, weekly, monthly, reboot, custom }

/// The picker's state for [expr], or custom when it doesn't fit a preset.
({CronPreset preset, int n, int minute, int hour, int dow, int dom}) cronPresetOf(String expr) {
  const d = (preset: CronPreset.custom, n: 15, minute: 0, hour: 3, dow: 1, dom: 1);
  final t = expr.trim();
  if (t == '@reboot') return (preset: CronPreset.reboot, n: 15, minute: 0, hour: 3, dow: 1, dom: 1);
  final f = t.split(RegExp(r'\s+'));
  if (f.length != 5) return d;
  int? n(String s) => int.tryParse(s);
  final m = RegExp(r'^\*/(\d+)$').firstMatch(f[0]);
  if (m != null && f.skip(1).every((x) => x == '*')) {
    return (preset: CronPreset.everyMinutes, n: int.parse(m.group(1)!), minute: 0, hour: 3, dow: 1, dom: 1);
  }
  final mi = n(f[0]), h = n(f[1]);
  if (mi == null) return d;
  if (f[1] == '*' && f[2] == '*' && f[3] == '*' && f[4] == '*') {
    return (preset: CronPreset.hourly, n: 15, minute: mi, hour: 3, dow: 1, dom: 1);
  }
  if (h == null) return d;
  if (f[2] == '*' && f[3] == '*' && f[4] == '*') {
    return (preset: CronPreset.daily, n: 15, minute: mi, hour: h, dow: 1, dom: 1);
  }
  if (f[2] == '*' && f[3] == '*' && n(f[4]) != null) {
    return (preset: CronPreset.weekly, n: 15, minute: mi, hour: h, dow: n(f[4])! % 7, dom: 1);
  }
  if (n(f[2]) != null && f[3] == '*' && f[4] == '*') {
    return (preset: CronPreset.monthly, n: 15, minute: mi, hour: h, dow: 1, dom: n(f[2])!);
  }
  return d;
}

/// The schedule for a picker state ([custom] returns null: keep the raw text).
String? cronExpression(CronPreset p, {int n = 15, int minute = 0, int hour = 3, int dow = 1, int dom = 1}) =>
    switch (p) {
      CronPreset.everyMinutes => '*/$n * * * *',
      CronPreset.hourly => '$minute * * * *',
      CronPreset.daily => '$minute $hour * * *',
      CronPreset.weekly => '$minute $hour * * $dow',
      CronPreset.monthly => '$minute $hour $dom * *',
      CronPreset.reboot => '@reboot',
      CronPreset.custom => null,
    };

/// cron treats an unescaped % in the command as a newline; escape it.
String escapeCronPercent(String cmd) => cmd.replaceAllMapped(RegExp(r'(?<!\\)%'), (_) => r'\%');
