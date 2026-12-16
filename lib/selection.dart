// Touch-friendly text selection in terminal output (v1.0.21):
// - smart selection: a long press on a URL, IP:port/path, e-mail address or
//   file path selects the whole token, also when it continues on the next
//   row (soft-wrapped);
// - KEY=VALUE: a long press on the value of `PASS=secret` selects just
//   `secret`, on the key just `PASS` (URLs and query strings stay whole);
// - word selection that keeps : / . - _ ~ ? = & % # @ + inside the word;
// - "Select line" / "Select screen" / "Select all" ranges;
// - copied text joins soft-wrapped rows without inserting newlines.
//
// Everything here works on xterm's Buffer and plain strings, so it is unit
// tested without widgets. Ranges are BufferRangeLine with an exclusive end
// (the same convention as xterm's own word selection).
import 'dart:math' as math;

import 'package:xterm/xterm.dart';

import 'links.dart';

/// Characters that end a word. Unlike xterm's default, URL characters
/// (: / . - _ ~ ? = & % # @ +) are part of a word.
final Set<int> terminalWordSeparators = {
  0,
  for (final c in ' \t\'"`()[]{}<>,;|!*^\\\$'.codeUnits) c,
};

bool _isSep(String ch) => ch.isEmpty || terminalWordSeparators.contains(ch.codeUnitAt(0));

const _trailingPunct = '.,;:!?';

final _email = RegExp(r'[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+');
// 1.2.3.4, 1.2.3.4:8080, 1.2.3.4:8080/path?x=y, [::1]:22
final _ipPort = RegExp(r'(?:\b(?:\d{1,3}\.){3}\d{1,3}|\[[0-9A-Fa-f:]+\])(?::\d{1,5})?(?:/[^\s<>"' "'" r'`]*)?');
// /etc/x-ui/x-ui.db, ~/.ssh/config, ./run.sh, ../a/b
final _path = RegExp(r'(?:~|\.{1,2})?/[^\s<>"' "'" r'`|;()\[\]{}]+');

/// The first and last row of the logical line that row [y] belongs to
/// (rows that continue the previous one are soft-wrapped).
(int, int) logicalRows(Buffer b, int y) {
  final lines = b.lines;
  y = y.clamp(0, lines.length - 1);
  var first = y;
  while (first > 0 && lines[first].isWrapped) {
    first--;
  }
  var last = y;
  while (last + 1 < lines.length && lines[last + 1].isWrapped) {
    last++;
  }
  return (first, last);
}

/// Rows [first]..[last] as one string, one character per cell (so the string
/// index is (row - first) * width + column).
String logicalText(Buffer b, int first, int last) {
  final sb = StringBuffer();
  for (var i = first; i <= last; i++) {
    sb.write(cellText(b.lines[i], b.viewWidth));
  }
  return sb.toString();
}

/// Cell of string index [i] in a logical line that starts at row [first].
/// An exclusive end on a row boundary stays at the end of the previous row.
CellOffset cellOfIndex(int first, int width, int i, {bool end = false}) {
  if (end && i > 0 && i % width == 0) return CellOffset(width, first + i ~/ width - 1);
  return CellOffset(i % width, first + i ~/ width);
}

String _trimTrailing(String s) {
  var t = s;
  while (t.isNotEmpty && _trailingPunct.contains(t[t.length - 1])) {
    t = t.substring(0, t.length - 1);
  }
  return t;
}

// KEY=VALUE / --opt=value: the key of an assignment
final _assignKey = RegExp(r'^-{0,2}[A-Za-z_][A-Za-z0-9_.\-]*$');
const _valueEnd = ' \t\'"`)]}>,;';
final _queryPair = RegExp(r'&[A-Za-z_][A-Za-z0-9_.\-]*=');

/// [start, end) of the plain word around [i] (URL characters included), or
/// null when [i] is on a separator or a blank.
(int, int)? _wordAt(String text, int i) {
  if (_isSep(text[i]) || text[i] == ' ') return null;
  var s = i, e = i + 1;
  while (s > 0 && !_isSep(text[s - 1])) {
    s--;
  }
  while (e < text.length && !_isSep(text[e])) {
    e++;
  }
  return (s, e);
}

/// Splits an assignment word `KEY=VALUE` (also `--port=22`) at its first
/// `=`: a press on the key gives the key, a press on the value gives the
/// value, a press on the `=` gives the whole word. Null when the word is not
/// an assignment (no `=`, a query string like a=1&b=2, base64 padding).
(int, int)? _assignmentPart(String text, int s, int e, int i) {
  final w = text.substring(s, e);
  final eq = w.indexOf('=');
  if (eq <= 0) return null;
  if (!_assignKey.hasMatch(w.substring(0, eq))) return null; // "path?x=1": no
  // PASS="..." : the word is "PASS=", a press on the key gives the key
  if (eq == w.length - 1) return i - s < eq ? (s, s + eq) : null;
  final value = w.substring(eq + 1);
  // "a=1&b=2" is a query string, kept whole (a URL value is split off)
  if (!value.contains('://') && _queryPair.hasMatch(value)) return null;
  if (value.replaceAll('=', '').isEmpty) return null; // "abc==" (base64)
  final at = i - s;
  if (at < eq) return (s, s + eq);
  if (at == eq) return (s, e);
  // a value (often a password) also keeps ! \$ * ^ | \\ ( [ { < : it ends
  // only at a blank, a quote, a closing bracket, a comma or a semicolon
  var ve = e;
  while (ve < text.length && !_valueEnd.contains(text[ve])) {
    ve++;
  }
  return (s + eq + 1, ve);
}

final _keyBeforeQuote = RegExp(r'(?:^|[\s;])-{0,2}[A-Za-z_][A-Za-z0-9_.\-]*=$');

/// `KEY="a value"` / `KEY='a value'`: a press inside the quotes gives
/// everything between them (blanks and ! \$ included), without the quotes.
(int, int)? _quotedValueAt(String text, int i) {
  for (final q in const ['"', "'"]) {
    final open = text.lastIndexOf(q, i - 1 < 0 ? 0 : i - 1);
    if (open < 1 || open >= i) continue;
    final close = text.indexOf(q, i);
    if (close < 0 || close == i && text[i] == q) continue;
    if (text.substring(open + 1, i).contains(q)) continue;
    if (!_keyBeforeQuote.hasMatch(text.substring(0, open))) continue;
    if (close == open + 1) continue;
    return (open + 1, close);
  }
  return null;
}

/// The [start, end) of the token at index [i] of [text], or null when [i] is
/// on a blank or separator. A URL wins; then the key or the value of a
/// `KEY=VALUE` assignment (so `PASS=secret` gives just `secret`), an e-mail
/// address, an IP[:port][/path], a file path, then a word (URL characters
/// included).
(int, int)? tokenAt(String text, int i) {
  if (i < 0 || i >= text.length) return null;
  for (final (start, u) in findLinks(text)) {
    if (i >= start && i < start + u.length) return (start, start + u.length);
  }
  final quoted = _quotedValueAt(text, i);
  if (quoted != null) return quoted;
  final word = _wordAt(text, i);
  if (word != null) {
    final part = _assignmentPart(text, word.$1, word.$2, i);
    if (part != null) return part;
  }
  for (final re in [_email, _ipPort, _path]) {
    for (final m in re.allMatches(text)) {
      final t = _trimTrailing(m[0]!);
      if (t.isEmpty) continue;
      if (i >= m.start && i < m.start + t.length) return (m.start, m.start + t.length);
    }
  }
  if (word == null) return null;
  final s = word.$1;
  var e = word.$2;
  // "successfully." -> "successfully", "Port:" -> "Port" (unless the press is on it)
  while (e - 1 > i && _trailingPunct.contains(text[e - 1])) {
    e--;
  }
  return (s, e);
}

/// The token under cell [c], joining soft-wrapped rows; null on a blank.
BufferRangeLine? smartRangeAt(Buffer b, CellOffset c) {
  if (b.lines.length == 0) return null;
  final (first, last) = logicalRows(b, c.y);
  final text = logicalText(b, first, last);
  final w = b.viewWidth;
  final idx = (c.y.clamp(first, last) - first) * w + c.x.clamp(0, w - 1);
  final t = tokenAt(text, idx);
  if (t == null) return null;
  return BufferRangeLine(cellOfIndex(first, w, t.$1), cellOfIndex(first, w, t.$2, end: true));
}

/// One cell (for extending a selection over blanks).
BufferRangeLine cellRange(CellOffset c) => BufferRangeLine(c, CellOffset(c.x + 1, c.y));

/// The smallest range covering both [a] and [b].
BufferRangeLine mergeRanges(BufferRange a, BufferRange b) {
  final an = a.normalized, bn = b.normalized;
  final begin = an.begin.isBefore(bn.begin) ? an.begin : bn.begin;
  final end = an.end.isAfter(bn.end) ? an.end : bn.end;
  return BufferRangeLine(begin, end);
}

/// Index just after the last non-blank character of [s], or 0.
int _textEnd(String s) {
  var e = s.length;
  while (e > 0 && s[e - 1] == ' ') {
    e--;
  }
  return e;
}

/// The whole logical line (soft-wrapped rows joined) at row [y], without the
/// trailing blanks; null when the line is empty.
BufferRangeLine? lineRangeAt(Buffer b, int y) {
  if (b.lines.length == 0) return null;
  final (first, last) = logicalRows(b, y);
  final text = logicalText(b, first, last);
  final e = _textEnd(text);
  if (e == 0) return null;
  return BufferRangeLine(CellOffset(0, first), cellOfIndex(first, b.viewWidth, e, end: true));
}

/// Rows [top]..[bottom] (inclusive), trimmed to the last row with text.
BufferRangeLine? rowsRange(Buffer b, int top, int bottom) {
  if (b.lines.length == 0) return null;
  top = top.clamp(0, b.lines.length - 1);
  bottom = bottom.clamp(top, b.lines.length - 1);
  for (var y = bottom; y >= top; y--) {
    final e = _textEnd(cellText(b.lines[y], b.viewWidth));
    if (e > 0) return BufferRangeLine(CellOffset(0, top), CellOffset(e, y));
  }
  return null;
}

/// Everything in the scrollback and on the screen.
BufferRangeLine? allRange(Buffer b) => rowsRange(b, 0, b.lines.length - 1);

/// The text of [range] for the clipboard: soft-wrapped rows are joined
/// without a newline, hard line ends become \n, trailing blanks are dropped.
String selectionText(Buffer b, BufferRange range) {
  final r = range.normalized;
  final out = <String>[];
  var cur = StringBuffer();
  for (var y = math.max(0, r.begin.y); y <= r.end.y && y < b.lines.length; y++) {
    final line = b.lines[y];
    if (y != r.begin.y && !line.isWrapped) {
      out.add(cur.toString());
      cur = StringBuffer();
    }
    final from = y == r.begin.y ? r.begin.x : 0;
    final to = y == r.end.y ? r.end.x : b.viewWidth;
    cur.write(line.getText(from, to));
  }
  out.add(cur.toString());
  final lines = out.map((s) => s.trimRight()).toList();
  // a range that ends at the start of a row (or on blank rows) adds no
  // trailing newline: Copy gives exactly the selected characters
  while (lines.length > 1 && lines.last.isEmpty) {
    lines.removeLast();
  }
  return lines.join('\n');
}

/// The link the selected text is (a selection that is exactly one URL).
String? linkOfText(String text) {
  final t = text.trim();
  final l = findLinks(t);
  if (l.length == 1 && l.first.$1 == 0 && l.first.$2.length >= t.length - 1) return l.first.$2;
  return null;
}

/// Works around an xterm 4.0.0 bug: clearing the scrollback (`clear` sends
/// ESC[3J) drops the top rows without renumbering the rest, so every row
/// still reports its old index. A selection (its anchors) then points at rows
/// that do not exist: nothing is highlighted and Copy copies nothing. Puts
/// the rows back in place with correct indexes; cheap when nothing is wrong.
void fixLineIndexes(Buffer b) {
  final lines = b.lines;
  final n = lines.length;
  if (n == 0) return;
  if (lines[0].index == 0 && lines[n - 1].index == n - 1) return;
  final rows = lines.toList();
  lines.clear();
  lines.pushAll(rows);
}
