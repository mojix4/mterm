import 'dart:convert';
import 'dart:io';

/// Version baked in by CI (--dart-define=APP_VERSION from pubspec.yaml version).
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '1.0.20');

const releasesRepo = 'mojix4/mterm-releases';
const releasesPage = 'https://github.com/$releasesRepo/releases/latest';

class UpdateInfo {
  UpdateInfo(this.version, this.downloadUrl, this.pageUrl, {this.notes = ''});
  final String version;
  final String downloadUrl;
  final String pageUrl;

  /// Release body (markdown) from GitHub, '' when there is none.
  final String notes;
}

/// One language's part of the release notes, ready to show as plain text.
class ReleaseNotes {
  const ReleaseNotes(this.text, {this.rtl = false});
  final String text;
  final bool rtl;
}

const _maxNotes = 2000;

/// Picks the section of [body] for the app language [lang] and turns the
/// markdown into plain text. release/RELEASE_NOTES.md has a "## فارسی" section
/// followed by "## English": Persian is shown in fa, English everywhere else.
/// Without such headings the whole body is used.
ReleaseNotes releaseNotesFor(String body, String lang) {
  final sections = <String, List<String>>{};
  String? cur;
  final loose = <String>[];
  for (final raw in body.replaceAll('\r\n', '\n').split('\n')) {
    final h = RegExp(r'^\s*#{1,6}\s*(.*)$').firstMatch(raw);
    if (h != null) {
      final t = h.group(1)!.trim().toLowerCase();
      cur = t.contains('فارسی') || t == 'fa' || t.contains('persian')
          ? 'fa'
          : t.contains('english') || t == 'en'
              ? 'en'
              : cur;
      continue;
    }
    (cur == null ? loose : sections.putIfAbsent(cur, () => [])).add(raw);
  }
  final pick = lang == 'fa' && sections.containsKey('fa')
      ? 'fa'
      : sections.containsKey('en')
          ? 'en'
          : sections.containsKey('fa')
              ? 'fa'
              : null;
  final lines = pick == null ? [...loose, ...sections.values.expand((e) => e)] : sections[pick]!;
  final out = <String>[];
  for (var l in lines) {
    l = l.trimRight();
    final b = RegExp(r'^\s*[-*+]\s+(.*)$').firstMatch(l);
    if (b != null) l = '• ${b.group(1)}';
    l = l.replaceAll('**', '').replaceAll('__', '').replaceAll('`', '');
    l = l.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^)]+\)'), (m) => m.group(1)!);
    if (l.trim().isEmpty && (out.isEmpty || out.last.isEmpty)) continue;
    out.add(l.trim().isEmpty ? '' : l);
  }
  while (out.isNotEmpty && out.last.isEmpty) {
    out.removeLast();
  }
  var text = out.join('\n');
  if (text.length > _maxNotes) text = '${text.substring(0, _maxNotes).trimRight()}…';
  return ReleaseNotes(text, rtl: pick == 'fa');
}

/// Compares dotted versions ("1.0.10" > "1.0.9").
int compareVersions(String a, String b) {
  List<int> p(String v) =>
      v.replaceFirst(RegExp(r'^v'), '').split(RegExp(r'[.+-]')).map((e) => int.tryParse(e) ?? 0).toList();
  final x = p(a), y = p(b);
  for (var i = 0; i < 3; i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}

/// Picks the installer for this platform from a GitHub release JSON.
UpdateInfo parseRelease(Map<String, dynamic> j, {required bool windows, bool ios = false}) {
  final tag = (j['tag_name'] as String? ?? '').replaceFirst(RegExp(r'^v'), '');
  final page = j['html_url'] as String? ?? releasesPage;
  String? url;
  for (final a in (j['assets'] as List? ?? const [])) {
    final name = (a['name'] as String? ?? '').toLowerCase();
    final ok = ios
        ? name.endsWith('.ipa')
        : windows ? name.endsWith('.zip') && name.contains('windows') : name.endsWith('.apk');
    if (ok) url = a['browser_download_url'] as String?;
  }
  final body = j['body'];
  return UpdateInfo(tag, url ?? page, page, notes: body is String ? body : '');
}

/// Latest published release, or throws on network / API errors.
Future<UpdateInfo> fetchLatest() async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  try {
    final req = await c.getUrl(Uri.parse('https://api.github.com/repos/$releasesRepo/releases/latest'));
    req.headers.set('Accept', 'application/vnd.github+json');
    req.headers.set('User-Agent', 'MTerm/$appVersion');
    final res = await req.close().timeout(const Duration(seconds: 15));
    final body = await res.transform(utf8.decoder).join();
    if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
    return parseRelease(jsonDecode(body) as Map<String, dynamic>, windows: Platform.isWindows, ios: Platform.isIOS);
  } finally {
    c.close(force: true);
  }
}
