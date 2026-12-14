// Clickable links in terminal output: finds the http(s)/ftp URL under a
// tapped cell. Wrapped lines (a long URL that continues on the next row) are
// joined first, so the whole URL is found.
import 'package:xterm/xterm.dart';

final _url = RegExp(r'''(?:https?|ftp)://[^\s<>"'`\x00-\x1f]+''');

/// URLs in [text] with their start index, trailing punctuation removed
/// ("see https://a.b/c." gives https://a.b/c; a closing bracket is kept only
/// when the URL also opened one).
List<(int, String)> findLinks(String text) {
  final out = <(int, String)>[];
  for (final m in _url.allMatches(text)) {
    var u = m[0]!;
    while (u.isNotEmpty) {
      final last = u[u.length - 1];
      if ('.,;:!?'.contains(last)) {
        u = u.substring(0, u.length - 1);
        continue;
      }
      const pairs = {')': '(', ']': '[', '}': '{'};
      final open = pairs[last];
      if (open != null && open.allMatches(u).length < last.allMatches(u).length) {
        u = u.substring(0, u.length - 1);
        continue;
      }
      break;
    }
    if (u.length > 'https://'.length) out.add((m.start, u));
  }
  return out;
}

/// The URL covering index [x] of [text], or null.
String? linkAt(String text, int x) {
  for (final (start, u) in findLinks(text)) {
    if (x >= start && x < start + u.length) return u;
  }
  return null;
}

/// The URL at cell ([x], [y]) of [buffer], or null. Rows that continue the
/// previous one (soft-wrapped) are read together.
String? linkAtCell(Buffer buffer, int x, int y) {
  final lines = buffer.lines;
  if (y < 0 || y >= lines.length) return null;
  var first = y;
  while (first > 0 && lines[first].isWrapped) {
    first--;
  }
  var last = y;
  while (last + 1 < lines.length && lines[last + 1].isWrapped) {
    last++;
  }
  final sb = StringBuffer();
  for (var i = first; i <= last; i++) {
    sb.write(cellText(lines[i], buffer.viewWidth));
  }
  return linkAt(sb.toString(), (y - first) * buffer.viewWidth + x);
}

/// One row as text with exactly one character per cell (empty cells and the
/// second half of wide characters become spaces), so string index = column.
String cellText(BufferLine line, int width) {
  final b = StringBuffer();
  for (var i = 0; i < width; i++) {
    final cp = i < line.length ? line.getCodePoint(i) : 0;
    b.write(cp == 0 || cp > 0xFFFF ? ' ' : String.fromCharCode(cp));
  }
  return b.toString();
}
