// Writes release/commands.json from lib/builtin_commands.dart: the Ready
// commands library the app downloads weekly from
// https://raw.githubusercontent.com/mojix4/mterm-releases/main/commands.json
// (published by .github/workflows/commands.yml).
//
//   dart run tool/export_commands.dart [output path]
//   dart run tool/export_commands.dart --check   (exit 1 when out of date)
import 'dart:io';

import 'package:mterm/command_library.dart';

void main(List<String> args) {
  final check = args.contains('--check');
  final path = args.firstWhere((a) => !a.startsWith('--'), orElse: () => 'release/commands.json');
  final text = CommandLibrary.builtin.encode();
  // the app must accept what we publish
  final back = CommandLibrary.parse(text);
  if (back.commands.length != CommandLibrary.builtin.commands.length) {
    stderr.writeln('round trip lost commands');
    exit(1);
  }
  final f = File(path);
  if (check) {
    if (!f.existsSync() || f.readAsStringSync() != text) {
      stderr.writeln('$path is out of date: run dart run tool/export_commands.dart');
      exit(1);
    }
    stdout.writeln('$path is up to date (${back.commands.length} commands, version ${back.version})');
    return;
  }
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(text);
  stdout.writeln('wrote $path: ${back.commands.length} commands, version ${back.version}, ${text.length} bytes');
}
