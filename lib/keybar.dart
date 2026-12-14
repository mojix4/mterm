// Termius-style extra keys: key ids, what each sends, key groups (max 4 keys,
// the first 3 groups form the bar above the keyboard), custom keys (combos and
// text macros) and the volume-key mapping.
import 'dart:ui' show Offset;

import 'package:xterm/xterm.dart';

/// Icon keys at the start of the bar. They are actions, not characters.
/// snip: snippets sheet · pw: insert the saved password · joy: drag for arrows
/// · clip: upload a file to /tmp and type its path · panel: full key panel
/// · kbd: show / hide the system keyboard.
const actionKeys = ['snip', 'pw', 'joy', 'clip'];

/// Special keys sent through xterm (so ctrl/alt modifiers apply).
const Map<String, TerminalKey> specialKeys = {
  'esc': TerminalKey.escape,
  'tab': TerminalKey.tab,
  '←': TerminalKey.arrowLeft,
  '↑': TerminalKey.arrowUp,
  '↓': TerminalKey.arrowDown,
  '→': TerminalKey.arrowRight,
  'home': TerminalKey.home,
  'end': TerminalKey.end,
  'pgup': TerminalKey.pageUp,
  'pgdn': TerminalKey.pageDown,
  'del': TerminalKey.delete,
  'ins': TerminalKey.insert,
  'F1': TerminalKey.f1,
  'F2': TerminalKey.f2,
  'F3': TerminalKey.f3,
  'F4': TerminalKey.f4,
  'F5': TerminalKey.f5,
  'F6': TerminalKey.f6,
  'F7': TerminalKey.f7,
  'F8': TerminalKey.f8,
  'F9': TerminalKey.f9,
  'F10': TerminalKey.f10,
  'F11': TerminalKey.f11,
  'F12': TerminalKey.f12,
};

/// Keys that send a fixed byte sequence.
const Map<String, String> sequenceKeys = {
  'S-tab': '\x1b[Z', // Shift+Tab (back-tab)
  '^C': '\x03',
  '^D': '\x04',
  '^Z': '\x1a',
  '^L': '\x0c',
  '^R': '\x12',
  // tmux (default prefix Ctrl+B)
  'tmux%': '\x02%', // split left/right
  'tmux"': '\x02"', // split top/bottom
  'tmuxO': '\x02o', // next pane
  'tmuxX': '\x02x', // close pane
};

/// Label shown on a key cap.
String keyLabel(String id, [List<CustomKey> custom = const []]) {
  if (id.startsWith('c:')) {
    for (final k in custom) {
      if ('c:${k.id}' == id) return k.label;
    }
    return '?';
  }
  return switch (id) {
    'S-tab' => 'shift+tab',
    'tmux%' => '^B %',
    'tmux"' => '^B "',
    'tmuxO' => '^B O',
    'tmuxX' => '^B X',
    _ => id,
  };
}

const _symbols = ['|', '\\', '?', '-', ':', ';', '!', '~', '@', '\$', '*', '^', '%', '=', '`', '<', '>', '(', ')', '{', '}', '[', ']', '"', "'", '/', '&'];

/// Every built-in key id that can go into a group.
final List<String> allKeyIds = [
  'ctrl', 'alt', 'esc', 'tab', 'S-tab', '←', '↑', '↓', '→', 'home', 'end', 'pgup', 'pgdn', 'ins', 'del',
  for (var i = 1; i <= 12; i++) 'F$i',
  '^C', '^D', '^Z', '^L', '^R', 'tmux%', 'tmux"', 'tmuxO', 'tmuxX', 'paste', 'kbd',
  ..._symbols,
];

bool isKnownKey(String id) => allKeyIds.contains(id) || id.startsWith('c:');

/// Max keys in one group (as in Termius).
const groupMax = 4;

/// Groups shown on the bar above the keyboard.
const barGroups = 3;

/// Default groups. The first [barGroups] form the bar.
const List<List<String>> defaultKeyGroups = [
  ['S-tab', 'ctrl', 'esc', 'tab'],
  ['←', '↑', '↓', '→'],
  ['alt', '^C', '|', '~'],
  ['tmux%', 'tmux"', 'tmuxO', 'tmuxX'],
  ['ins', 'del', 'home', 'end'],
  ['pgup', 'pgdn', '^D', '^Z'],
  ['|', '\\', '?', '-'],
  [':', ';', '!', '~'],
  ['@', '\$', '*', '^'],
  ['%', '=', '`', '"'],
  ['<', '>', '(', ')'],
  ['{', '}', '[', ']'],
  ['F1', 'F2', 'F3', 'F4'],
  ['F5', 'F6', 'F7', 'F8'],
  ['F9', 'F10', 'F11', 'F12'],
];

List<List<String>> copyGroups(List<List<String>> g) => [for (final x in g) List.of(x)];

/// Turns the old flat key list (v1.0.19 and older) into groups of 4.
List<List<String>> groupsFromFlat(List<String> keys) {
  final k = keys.where(isKnownKey).toList();
  return [for (var i = 0; i < k.length; i += groupMax) k.sublist(i, i + groupMax > k.length ? k.length : i + groupMax)];
}

/// A key the user made: [send] may hold ^X (Ctrl+X), \e (Esc), \n or \r
/// (Enter), \t (Tab) and \\ ; anything else is typed as is. Examples:
/// "^B%" (tmux split), "sudo -i\n" (text macro).
class CustomKey {
  CustomKey({required this.id, required this.label, required this.send});
  final String id;
  String label;
  String send;

  Map<String, dynamic> toJson() => {'id': id, 'label': label, 'send': send};
  factory CustomKey.fromJson(Map<String, dynamic> j) =>
      CustomKey(id: '${j['id']}', label: '${j['label'] ?? ''}', send: '${j['send'] ?? ''}');
}

/// Bytes a custom key sends (see [CustomKey]).
String decodeSend(String s) {
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final c = s[i];
    if (c == '^' && i + 1 < s.length) {
      final n = s[i + 1].toUpperCase().codeUnitAt(0);
      if (n >= 64 && n <= 95) {
        b.writeCharCode(n - 64);
        i++;
        continue;
      }
      if (s[i + 1] == '?') {
        b.write('\x7f');
        i++;
        continue;
      }
    }
    if (c == '\\' && i + 1 < s.length) {
      final n = s[i + 1];
      final r = switch (n) { 'e' => '\x1b', 'n' => '\r', 'r' => '\r', 't' => '\t', '\\' => '\\', '^' => '^', _ => null };
      if (r != null) {
        b.write(r);
        i++;
        continue;
      }
    }
    b.write(c);
  }
  return b.toString();
}

/// What a mapped volume key does: 'off' (normal volume) or a key id.
const volumeChoices = ['off', '↑', '↓', '←', '→', 'tab', 'S-tab', 'esc', '^C', 'ctrl'];

/// Arrow keys for a drag of [acc] pixels (long press + drag on the terminal,
/// the joystick): one arrow per [step] px along the drag's main direction;
/// [rest] is what is left over for the next move.
({List<String> keys, Offset rest}) arrowsFor(Offset acc, double step) {
  final keys = <String>[];
  var a = acc;
  while (a.dx.abs() >= step || a.dy.abs() >= step) {
    if (a.dx.abs() >= a.dy.abs()) {
      final right = a.dx > 0;
      keys.add(right ? '→' : '←');
      a = Offset(a.dx - (right ? step : -step), 0);
    } else {
      final down = a.dy > 0;
      keys.add(down ? '↓' : '↑');
      a = Offset(0, a.dy - (down ? step : -step));
    }
  }
  return (keys: keys, rest: a);
}
