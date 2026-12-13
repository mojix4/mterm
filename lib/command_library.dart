// The "Ready commands" library as data, so it can be updated from GitHub
// without a new app release (release/commands.json, published weekly to
// github.com/mojix4/mterm-releases), plus the user's own "My GitHub commands".
//
// Pure Dart (no Flutter imports): tool/export_commands.dart uses it to write
// commands.json, and the parsers are unit-tested in test/command_library_test.dart.
//
// Safety rules (they hold for downloaded data too):
//  * nothing here ever runs a command; the Commands tab runs one only when the
//    user taps Run on a live session;
//  * installers (curl/wget piped to a shell), reboots and deleting commands
//    always ask first, whatever the downloaded needsConfirm flag says;
//  * a command can't contain line breaks or control characters (a newline
//    typed into a terminal would run what follows it);
//  * a repo-based command whose README changed is never swapped silently: the
//    new text waits in [GhCommand.pending] until the user approves it.
import 'dart:convert';

import 'builtin_commands.dart';
import 'l10n/strings.dart' show languageCodes;
import 'server_tools.dart' show isDestructiveCommand;

/// Format of commands.json this app understands.
const int commandsSchema = 1;

/// commands.json larger than this is refused.
const int maxLibraryBytes = 256 * 1024;

/// Where the weekly-updated library is published.
const String commandsUrl = 'https://raw.githubusercontent.com/mojix4/mterm-releases/main/commands.json';

/// How often the library (and repo-based commands) are checked.
const Duration libraryCheckEvery = Duration(days: 7);

final _id = RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,47}$');
final _control = RegExp(r'[\x00-\x08\x0A-\x1F\x7F]');

/// Pipes a downloaded script into a shell: `curl … | bash`, `wget -O- … | sh`,
/// `bash <(curl …)`, `bash -c "$(curl …)"`.
final _installer = RegExp(
    r'''((curl|wget)\b[^|]*\|\s*(sudo\s+(-\S+\s+)*)?(ba|z)?sh\b)|((ba|z)?sh\s+(-\w+\s+)*(<\(|-c\s+["']\$\()\s*(curl|wget)\b)''');

bool isInstallerCommand(String cmd) => _installer.hasMatch(cmd);

/// Must the user confirm before [cmd] runs? True for installers, reboots and
/// anything that deletes, independent of what a downloaded flag says.
bool commandNeedsConfirm(String cmd) =>
    isInstallerCommand(cmd) ||
    isDestructiveCommand(cmd) ||
    RegExp(r'\b(prune|--vacuum-\w+|dpkg-reconfigure)\b').hasMatch(cmd);

class LibCategory {
  const LibCategory(this.id, this.names, this.descriptions);
  final String id;
  final Map<String, String> names, descriptions;
  String name(String lang) => names[lang] ?? names['en'] ?? id;
  String description(String lang) => descriptions[lang] ?? descriptions['en'] ?? '';
}

class LibCommand {
  const LibCommand(this.id, this.category, this.cmd, this.titles, this.descriptions, {this.needsConfirm = false});
  final String id, category, cmd;
  final Map<String, String> titles, descriptions;

  /// The flag as published (installers and reboot).
  final bool needsConfirm;

  /// What the app actually does: the flag, or our own check of the text.
  bool get mustConfirm => needsConfirm || commandNeedsConfirm(cmd);
  String title(String lang) => titles[lang] ?? titles['en'] ?? id;
  String description(String lang) => descriptions[lang] ?? descriptions['en'] ?? '';
}

class CommandLibrary {
  const CommandLibrary({required this.version, required this.categories, required this.commands, this.remote = false});

  /// yyyymmdd; a downloaded library older than [builtinLibraryVersion] is ignored.
  final int version;
  final List<LibCategory> categories;
  final List<LibCommand> commands;

  /// True for a library that came from commands.json.
  final bool remote;

  /// The list compiled into the app (lib/builtin_commands.dart).
  static final CommandLibrary builtin = CommandLibrary(
    version: builtinLibraryVersion,
    categories: [
      for (final c in builtinCategories)
        LibCategory(c, {for (final l in languageCodes) l: builtinCategory(l, c)},
            {for (final l in languageCodes) l: builtinCategoryDescription(l, c)}),
    ],
    commands: [
      for (final c in builtinCommands)
        LibCommand(c.id, c.category, c.cmd, {for (final l in languageCodes) l: builtinTitle(l, c)},
            {for (final l in languageCodes) l: builtinDesc(l, c)},
            needsConfirm: c.confirm),
    ],
  );

  Map<String, dynamic> toJson() => {
        'schema': commandsSchema,
        'version': version,
        'updated': '${version ~/ 10000}-${'${version ~/ 100 % 100}'.padLeft(2, '0')}-${'${version % 100}'.padLeft(2, '0')}',
        'categories': [
          for (final c in categories) {'id': c.id, 'name': c.names, 'description': c.descriptions}
        ],
        'commands': [
          for (final c in commands)
            {
              'id': c.id,
              'category': c.category,
              'command': c.cmd,
              'needsConfirm': c.needsConfirm,
              'title': c.titles,
              'description': c.descriptions,
            }
        ],
      };

  /// Pretty, stable JSON (the weekly workflow commits it only when it changed).
  String encode() => '${const JsonEncoder.withIndent('  ').convert(toJson())}\n';

  /// Parses and validates commands.json. Throws [FormatException] on anything
  /// unexpected; a partly valid file is refused as a whole.
  static CommandLibrary parse(String text) {
    if (utf8.encode(text).length > maxLibraryBytes) throw const FormatException('too large');
    final Object? j;
    try {
      j = jsonDecode(text);
    } catch (_) {
      throw const FormatException('not JSON');
    }
    if (j is! Map) throw const FormatException('not an object');
    if (j['schema'] != commandsSchema) throw FormatException('schema ${j['schema']}');
    final version = j['version'];
    if (version is! int || version <= 0) throw const FormatException('version');
    final cats = j['categories'], cmds = j['commands'];
    if (cats is! List || cats.isEmpty || cats.length > 50) throw const FormatException('categories');
    if (cmds is! List || cmds.isEmpty || cmds.length > 1000) throw const FormatException('commands');

    Map<String, String> texts(Object? m, String what, {bool needEn = true}) {
      if (m == null && !needEn) return const {};
      if (m is! Map) throw FormatException(what);
      final out = <String, String>{};
      m.forEach((k, v) {
        if (k is! String || v is! String || k.length > 8 || v.length > 400 || _control.hasMatch(v)) {
          throw FormatException(what);
        }
        out[k] = v;
      });
      if (needEn && (out['en'] ?? '').trim().isEmpty) throw FormatException('$what: no en');
      return out;
    }

    final categories = <LibCategory>[];
    for (final c in cats) {
      if (c is! Map || c['id'] is! String || !_id.hasMatch(c['id'] as String)) throw const FormatException('category id');
      if (categories.any((x) => x.id == c['id'])) throw const FormatException('duplicate category');
      categories.add(LibCategory(c['id'] as String, texts(c['name'], 'category name'),
          texts(c['description'], 'category description', needEn: false)));
    }
    final commands = <LibCommand>[];
    for (final c in cmds) {
      if (c is! Map || c['id'] is! String || !_id.hasMatch(c['id'] as String)) throw const FormatException('command id');
      final id = c['id'] as String;
      if (commands.any((x) => x.id == id)) throw FormatException('duplicate $id');
      if (!categories.any((x) => x.id == c['category'])) throw FormatException('$id: category');
      final cmd = c['command'];
      if (cmd is! String || cmd.trim().isEmpty || cmd.length > 2000 || _control.hasMatch(cmd)) {
        throw FormatException('$id: command');
      }
      final nc = c['needsConfirm'] ?? false;
      if (nc is! bool) throw FormatException('$id: needsConfirm');
      commands.add(LibCommand(id, c['category'] as String, cmd, texts(c['title'], '$id title'),
          texts(c['description'], '$id description', needEn: false),
          needsConfirm: nc));
    }
    return CommandLibrary(version: version, categories: categories, commands: commands, remote: true);
  }
}

/// The library to show: a valid downloaded one unless the app's own list is newer.
CommandLibrary effectiveLibrary(CommandLibrary? remote) =>
    remote != null && remote.version >= builtinLibraryVersion ? remote : CommandLibrary.builtin;

// ---------------------------------------------------------------------------
// My GitHub commands

class GhCommand {
  GhCommand({
    required this.id,
    required this.name,
    this.description = '',
    this.repo = '',
    required this.cmd,
    this.pending = '',
    this.ignored = '',
    this.pick = 0,
    this.missing = false,
    this.checked = '',
  });

  String id, name, description;

  /// 'owner/repo' for a command read from a README, '' for a typed one.
  String repo;

  /// The approved command text: the only text that is ever run.
  String cmd;

  /// A different one-liner found in the README on a later check, waiting for
  /// the user's approval ('' = none).
  String pending;

  /// A new text the user chose not to take (not offered again).
  String ignored;

  /// Index of the picked one-liner among the README's candidates.
  int pick;

  /// The README no longer has a matching one-liner.
  bool missing;

  /// When the README was last read (ISO 8601).
  String checked;

  bool get fromRepo => repo.isNotEmpty;
  bool get changed => pending.isNotEmpty && pending != cmd;
  String get repoUrl => 'https://github.com/$repo';

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'description': description,
        'repo': repo,
        'cmd': cmd,
        'pending': pending,
        'ignored': ignored,
        'pick': pick,
        'missing': missing,
        'checked': checked,
      };

  factory GhCommand.fromJson(Map<String, dynamic> j) => GhCommand(
        id: '${j['id'] ?? ''}',
        name: '${j['name'] ?? ''}',
        description: '${j['description'] ?? ''}',
        repo: '${j['repo'] ?? ''}',
        cmd: '${j['cmd'] ?? ''}',
        pending: '${j['pending'] ?? ''}',
        ignored: '${j['ignored'] ?? ''}',
        pick: j['pick'] is int ? j['pick'] as int : 0,
        missing: j['missing'] == true,
        checked: '${j['checked'] ?? ''}',
      );

  GhCommand copy() => GhCommand.fromJson(toJson());

  /// Takes the pending text.
  void approve() {
    if (pending.isEmpty) return;
    cmd = pending;
    pending = '';
    ignored = '';
    missing = false;
  }

  /// Keeps the current text; the same new text is not offered again.
  void keepCurrent() {
    if (pending.isEmpty) return;
    ignored = pending;
    pending = '';
  }
}

/// 'owner/repo' from a GitHub address (github.com/owner/repo, with or without
/// https://, www., .git or a deeper path), or null.
String? parseGithubRepo(String input) {
  var s = input.trim();
  s = s.replaceFirst(RegExp(r'^(https?://)?(www\.)?', caseSensitive: false), '');
  final m = RegExp(r'^github\.com/([A-Za-z0-9](?:[A-Za-z0-9-]{0,38}))/([A-Za-z0-9._-]{1,100})(?:[/?#].*)?$',
          caseSensitive: false)
      .firstMatch(s);
  if (m == null) return null;
  var repo = m.group(2)!;
  if (repo.toLowerCase().endsWith('.git')) repo = repo.substring(0, repo.length - 4);
  if (repo.isEmpty || repo == '.' || repo == '..') return null;
  return '${m.group(1)}/$repo';
}

/// README locations to try, in order (main, then master).
List<Uri> readmeUrls(String repo) => [
      for (final b in const ['main', 'master']) Uri.parse('https://raw.githubusercontent.com/$repo/$b/README.md'),
    ];

/// Install-style one-liners in a README: lines that pipe curl/wget into a
/// shell, or run a shell on a downloaded script. Markdown prompts, inline code
/// ticks and list markers are stripped; at most 12, without duplicates.
List<String> extractInstallCommands(String readme) {
  final out = <String>[];
  for (var line in readme.split(RegExp(r'\r?\n'))) {
    line = line.trim();
    if (line.isEmpty || line.length > 1000) continue;
    // inline code: take what's inside the ticks
    final inline = RegExp(r'`([^`]+)`').allMatches(line).map((m) => m.group(1)!).where(isInstallerCommand).toList();
    final candidates = inline.isNotEmpty ? inline : [line];
    for (var c in candidates) {
      c = c.trim();
      c = c.replaceFirst(RegExp(r'^([-*+]\s+|\d+\.\s+|>\s*)'), ''); // list / quote markers
      c = c.replaceFirst(RegExp(r'^(\$|#|%|>)\s+'), ''); // shell prompts
      c = c.replaceFirst(RegExp(r'^\w[\w-]*@[\w.-]+:[^\s]*[#$]\s+'), ''); // user@host:~# prompt
      c = c.trim();
      if (c.startsWith('```')) continue;
      if (!isInstallerCommand(c) || _control.hasMatch(c)) continue;
      if (!RegExp(r'^(sudo\s+|bash\b|sh\b|zsh\b|curl\b|wget\b|\(|env\b|[A-Z_]+=)').hasMatch(c)) continue;
      if (!out.contains(c)) out.add(c);
      if (out.length >= 12) return out;
    }
  }
  return out;
}

String? _firstUrl(String s) => RegExp(r'https?://[^\s"' "'" r')]+').firstMatch(s)?.group(0);

/// Applies a fresh README check to [c] (pure). The approved text is never
/// changed here; a different one-liner becomes [GhCommand.pending].
GhCommand applyReadmeCheck(GhCommand c, List<String> candidates, {DateTime? now}) {
  final r = c.copy()..checked = (now ?? DateTime.now()).toIso8601String();
  if (!r.fromRepo) return r;
  if (candidates.contains(r.cmd)) {
    r
      ..pending = ''
      ..missing = false
      ..pick = candidates.indexOf(r.cmd);
    return r;
  }
  final url = _firstUrl(r.cmd);
  String? match;
  if (url != null) {
    for (final x in candidates) {
      if (_firstUrl(x) == url) {
        match = x;
        break;
      }
    }
  }
  if (match == null && r.pick >= 0 && r.pick < candidates.length) match = candidates[r.pick];
  if (match == null) {
    r
      ..pending = ''
      ..missing = true;
    return r;
  }
  r.missing = false;
  r.pending = match == r.ignored ? '' : match;
  return r;
}
