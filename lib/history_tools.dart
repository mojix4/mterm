// History tab: reboots and shutdowns (last -x -F), OOM kills and errors from
// the journal, a sysstat (sar) summary when installed, and a Markdown report
// to share. Read-only. Sources follow ZentraDeck's history.go (MIT, (c) 2026
// Amir Hamrang, https://github.com/CyberRhythm/ZentraDeck).
import 'server_tools.dart';

final historyCommand = 'export LC_ALL=C; '
    'R() { if [ "\$(id -u)" = 0 ]; then "\$@"; else sudo -n "\$@" 2>/dev/null || "\$@"; fi; }; '
    'echo @@boot; uptime -s 2>/dev/null; '
    'echo @@reboots; last -x -F -n 30 reboot shutdown 2>/dev/null | grep -E "^(reboot|shutdown)"; '
    'echo @@oom; R journalctl -k --since "7 days ago" --no-pager -o short-iso 2>/dev/null '
    '| grep -iE "out of memory|oom-kill|killed process" | tail -n 30; '
    'echo @@errors; R journalctl -p err..emerg --since "24 hours ago" --no-pager -o short-iso -q 2>/dev/null | tail -n 80; '
    'echo @@sar; if command -v sar >/dev/null 2>&1; then echo SAR=1; '
    'echo @@sarcpu; sar -u 2>/dev/null | grep -E "%idle|^Average"; '
    'echo @@sarmem; sar -r 2>/dev/null | grep -E "%memused|^Average"; '
    'echo @@sarload; sar -q 2>/dev/null | grep -E "ldavg|^Average"; '
    'else echo SAR=0; fi; echo @@end';

class BootEvent {
  const BootEvent(this.kind, this.kernel, this.start, this.end, {this.crash = false, this.running = false});

  /// reboot | shutdown
  final String kind;
  final String kernel, start, end;

  /// The system went down without a clean shutdown ("crash" in last's output).
  final bool crash;
  final bool running;
}

final _lastDate = RegExp(r'\w{3} \w{3} +\d{1,2} \d{2}:\d{2}:\d{2} \d{4}');

/// `last -x -F` reboot / shutdown lines.
List<BootEvent> parseLast(String text) {
  final out = <BootEvent>[];
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (!t.startsWith('reboot') && !t.startsWith('shutdown')) continue;
    final f = t.split(RegExp(r'\s+'));
    if (f.length < 5) continue;
    final dates = _lastDate.allMatches(t).map((m) => m.group(0)!.replaceAll(RegExp(r' +'), ' ')).toList();
    if (dates.isEmpty) continue;
    out.add(BootEvent(f[0], f.length > 3 ? f[3] : '', dates.first, dates.length > 1 ? dates[1] : '',
        crash: t.contains('crash'), running: t.contains('still running')));
  }
  return out;
}

class OomKill {
  const OomKill(this.time, this.process, this.pid, this.line);
  final String time, process, line;
  final int? pid;
}

/// Kernel journal lines about the OOM killer. One per killed process.
List<OomKill> parseOom(String text) {
  final out = <OomKill>[];
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (t.isEmpty) continue;
    final m = RegExp(r'[Kk]illed process (\d+) \(([^)]+)\)').firstMatch(t);
    if (m == null) continue;
    final time = t.split(' ').first;
    out.add(OomKill(time, m.group(2)!, int.tryParse(m.group(1)!), t));
  }
  return out;
}

class SarSummary {
  const SarSummary({this.cpuBusy, this.iowait, this.memUsed, this.load1, this.load15});

  /// Day averages (100 - %idle, %iowait, %memused, ldavg-1, ldavg-15).
  final double? cpuBusy, iowait, memUsed, load1, load15;
  bool get isEmpty => cpuBusy == null && memUsed == null && load1 == null;
}

/// header names → Average values of one sar table.
Map<String, double> _sarAverages(String text) {
  List<String>? head;
  List<String>? avg;
  for (final line in text.split('\n')) {
    final f = line.trim().split(RegExp(r'\s+'));
    if (f.length < 2) continue;
    if (f.first == 'Average:') {
      avg = f;
    } else if (f.any((x) => x.startsWith('%') || x.startsWith('ldavg') || x.startsWith('kb'))) {
      head = f;
    }
  }
  final out = <String, double>{};
  if (head == null || avg == null) return out;
  // both rows start with one time/label column; align from the end
  final n = (head.length < avg.length ? head.length : avg.length) - 1;
  for (var i = 1; i <= n; i++) {
    final v = double.tryParse(avg[avg.length - i].replaceAll(',', '.'));
    if (v != null) out[head[head.length - i]] = v;
  }
  return out;
}

SarSummary parseSar(Map<String, String> sec) {
  final cpu = _sarAverages(sec['sarcpu'] ?? ''), mem = _sarAverages(sec['sarmem'] ?? ''),
      load = _sarAverages(sec['sarload'] ?? '');
  final idle = cpu['%idle'];
  return SarSummary(
    cpuBusy: idle == null ? null : (100 - idle).clamp(0, 100).toDouble(),
    iowait: cpu['%iowait'],
    memUsed: mem['%memused'],
    load1: load['ldavg-1'],
    load15: load['ldavg-15'],
  );
}

class HistorySnapshot {
  const HistorySnapshot({
    this.bootedAt = '',
    this.events = const [],
    this.oom = const [],
    this.errors = const [],
    this.hasSar = false,
    this.sar = const SarSummary(),
  });
  final String bootedAt;
  final List<BootEvent> events;
  final List<OomKill> oom;

  /// Error-level journal lines of the last 24 h (newest last).
  final List<String> errors;
  final bool hasSar;
  final SarSummary sar;

  int get reboots => events.where((e) => e.kind == 'reboot').length;
  int get crashes => events.where((e) => e.crash).length;
}

HistorySnapshot parseHistory(String out) {
  final sec = splitSections(out);
  return HistorySnapshot(
    bootedAt: (sec['boot'] ?? '').trim(),
    events: parseLast(sec['reboots'] ?? ''),
    oom: parseOom(sec['oom'] ?? ''),
    errors: (sec['errors'] ?? '')
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty && !e.startsWith('-- '))
        .toList(),
    hasSar: (sec['sar'] ?? '').contains('SAR=1'),
    sar: parseSar(sec),
  );
}

String _f(double? v, [int d = 1]) => v == null ? '–' : v.toStringAsFixed(d);

/// The report shared as `.md`. [labels] are the localized headings.
String historyMarkdown(HistorySnapshot h,
    {required String server, required DateTime at, required Map<String, String> labels}) {
  String l(String k) => labels[k] ?? k;
  final b = StringBuffer()
    ..writeln('# ${l('title')}: $server')
    ..writeln()
    ..writeln('${l('generated')}: ${at.toIso8601String().substring(0, 16).replaceFirst('T', ' ')}')
    ..writeln();
  if (h.bootedAt.isNotEmpty) b.writeln('${l('bootedAt')}: ${h.bootedAt}\n');
  b
    ..writeln('## ${l('reboots')} (${h.reboots})')
    ..writeln();
  if (h.events.isEmpty) {
    b.writeln('-');
  } else {
    b
      ..writeln('| ${l('event')} | ${l('start')} | ${l('end')} | Kernel |')
      ..writeln('|---|---|---|---|');
    for (final e in h.events) {
      b.writeln('| ${e.kind}${e.crash ? ' (crash)' : ''} | ${e.start} | ${e.running ? 'still running' : e.end} | ${e.kernel} |');
    }
  }
  b
    ..writeln()
    ..writeln('## ${l('oom')} (${h.oom.length})')
    ..writeln();
  if (h.oom.isEmpty) b.writeln('-');
  for (final o in h.oom) {
    b.writeln('- ${o.time} `${o.process}`${o.pid == null ? '' : ' (PID ${o.pid})'}');
  }
  b
    ..writeln()
    ..writeln('## ${l('errors')} (${h.errors.length})')
    ..writeln();
  if (h.errors.isEmpty) {
    b.writeln('-');
  } else {
    b.writeln('```');
    for (final e in h.errors.length > 50 ? h.errors.sublist(h.errors.length - 50) : h.errors) {
      b.writeln(e.replaceAll('```', "'''"));
    }
    b.writeln('```');
  }
  if (h.hasSar && !h.sar.isEmpty) {
    b
      ..writeln()
      ..writeln('## ${l('sar')}')
      ..writeln()
      ..writeln('- CPU: ${_f(h.sar.cpuBusy)}% (iowait ${_f(h.sar.iowait)}%)')
      ..writeln('- RAM: ${_f(h.sar.memUsed)}%')
      ..writeln('- Load: ${_f(h.sar.load1, 2)} / ${_f(h.sar.load15, 2)}');
  }
  return b.toString();
}
