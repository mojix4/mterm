// v1.0.21 smart selection: tokens (URL, IP:port/path, e-mail, file path,
// words with URL characters), soft-wrapped rows joined, line / screen / all
// ranges, copied text without inserted newlines.
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/links.dart' show cellText;
import 'package:mterm/selection.dart';
import 'package:mterm/store.dart';
import 'package:xterm/xterm.dart';

Terminal term(int w, String out, {int h = 8}) {
  final t = Terminal(maxLines: 1000, wordSeparators: terminalWordSeparators);
  t.resize(w, h);
  t.write(out);
  return t;
}

String sel(Terminal t, int x, int y) {
  final r = smartRangeAt(t.buffer, CellOffset(x, y));
  return r == null ? '<none>' : selectionText(t.buffer, r);
}

void main() {
  const url = 'https://203.0.113.9:2053/AbCdEfGhIjKlMnOp';

  group('tokenAt on plain text', () {
    String tok(String s, int i) {
      final r = tokenAt(s, i);
      return r == null ? '<none>' : s.substring(r.$1, r.$2);
    }

    test('URL wins over the word around the press, trailing dot dropped', () {
      const s = 'see https://a.example.com/x?y=1&z=%20#top. ok';
      expect(tok(s, 5), 'https://a.example.com/x?y=1&z=%20#top');
      expect(tok(s, s.indexOf('y=1')), 'https://a.example.com/x?y=1&z=%20#top');
      expect(tok(s, 0), 'see');
      expect(tok(s, 3), '<none>', reason: 'a blank selects nothing');
    });
    test('IP:port/path, e-mail, file paths', () {
      expect(tok('panel 203.0.113.9:2053/abc-def_ghi now', 8), '203.0.113.9:2053/abc-def_ghi');
      expect(tok('ip 10.0.0.1 up', 5), '10.0.0.1');
      expect(tok('mail me: a.b+c@mail.example.org.', 12), 'a.b+c@mail.example.org');
      expect(tok('SQLite (/etc/x-ui/x-ui.db)', 12), '/etc/x-ui/x-ui.db');
      expect(tok('cat ~/.ssh/config;', 6), '~/.ssh/config');
      expect(tok('run ./install.sh', 6), './install.sh');
    });
    test('words keep : / . - _ ~ ? = & % # @ inside, drop trailing punctuation', () {
      expect(tok('key=a-b_c~d?e=f&g%h#i@j end', 3), 'key=a-b_c~d?e=f&g%h#i@j');
      expect(tok('Port:     2700', 1), 'Port');
      expect(tok('done successfully.', 8), 'successfully');
      expect(tok('"quoted" (paren)', 2), 'quoted');
      expect(tok('a,b', 0), 'a');
    });
  });

  group('KEY=VALUE: only the part under the finger (v1.0.21, user report)', () {
    String tok(String s, int i) {
      final r = tokenAt(s, i);
      return r == null ? '<none>' : s.substring(r.$1, r.$2);
    }

    test('value side gives the value, key side the key, "=" the whole', () {
      const l = 'PASS=GpMWbjZrY65m';
      expect(tok(l, 7), 'GpMWbjZrY65m');
      expect(tok(l, l.length - 1), 'GpMWbjZrY65m');
      expect(tok(l, 1), 'PASS');
      expect(tok(l, 4), l);
      expect(tok('USER=admin', 6), 'admin');
      expect(tok('PORT=2702', 0), 'PORT');
      expect(tok('PORT=2702', 8), '2702');
      expect(tok('ssh --port=2222 -v', 12), '2222');
      expect(tok('ssh --port=2222 -v', 6), '--port');
      expect(tok('export TOKEN=a.b-c_d~e', 15), 'a.b-c_d~e');
      expect(tok('SECRET=ab=cd', 9), 'ab=cd', reason: 'split at the first "=" only');
    });
    test('key: value with a blank selects either side', () {
      expect(tok('password: s3cr3t', 3), 'password');
      expect(tok('password: s3cr3t', 12), 's3cr3t');
      expect(tok('Username:    demoUser01', 15), 'demoUser01');
    });
    test('values that are URLs, paths, IPs or e-mails', () {
      const u = 'URL=https://203.0.113.9:2053/panel/?a=1&b=2';
      expect(tok(u, 10), 'https://203.0.113.9:2053/panel/?a=1&b=2', reason: 'URL smart selection intact');
      expect(tok(u, 1), 'URL');
      expect(tok('DIR=/etc/x-ui', 7), '/etc/x-ui');
      expect(tok('DIR=/etc/x-ui', 1), 'DIR');
      expect(tok('HOST=10.0.0.1:22', 8), '10.0.0.1:22');
      expect(tok('MAIL=a@b.example.org', 9), 'a@b.example.org');
      expect(tok('PASS=ab/cd', 6), 'ab/cd');
      expect(tok('PASS=a&b?c#d', 7), 'a&b?c#d', reason: 'password characters stay in the value');
      expect(tok('PASS=Ab!c\$d*e^f|g, next', 6), 'Ab!c\$d*e^f|g', reason: 'up to the comma');
      expect(tok('PASS="Ab!c d"', 7), 'Ab!c d', reason: 'a quoted value: between the quotes');
      expect(tok("export PASS='x\$y' # c", 14), 'x\$y');
      expect(tok('PASS="Ab!c d"', 1), 'PASS');
      expect(tok('say "hello world"', 6), 'hello', reason: 'quotes without KEY= are not special');
      expect(tok('A=1;B=2', 2), '1');
    });
    test('not split: query strings, base64 padding, a bare "="', () {
      expect(tok('a=1&b=2', 4), 'a=1&b=2');
      expect(tok('x?y=1', 4), 'x?y=1');
      expect(tok('dGVzdA== ok', 2), 'dGVzdA==');
      expect(tok('a = b', 2), '=');
      expect(tok('1x=2', 3), '1x=2', reason: 'a key starts with a letter, _ or -');
    });
    test('on the buffer: only the password value is copied, no newline', () {
      final t = term(40, 'USER=admin\r\nPASS=GpMWbjZrY65m\r\nPORT=2702\r\n');
      expect(sel(t, 9, 1), 'GpMWbjZrY65m');
      expect(sel(t, 2, 1), 'PASS');
      expect(sel(t, 6, 2), '2702');
    });
  });

  group('copy is exactly the selected characters', () {
    test('a middle substring of a line; a range ending at the next row start adds no newline', () {
      final t = term(40, 'Password:    demoPass02 end\r\nnext\r\n');
      String text(int x0, int y0, int x1, int y1) =>
          selectionText(t.buffer, BufferRangeLine(CellOffset(x0, y0), CellOffset(x1, y1)));
      expect(text(13, 0, 21, 0), 'demoPass');
      expect(text(13, 0, 23, 0), 'demoPass02');
      expect(text(0, 0, 0, 1), 'Password:    demoPass02 end', reason: 'no trailing newline');
      expect(text(13, 0, 40, 0), 'demoPass02 end', reason: 'no trailing blanks');
      expect(text(0, 0, 4, 1), 'Password:    demoPass02 end\nnext');
      expect(text(24, 0, 2, 3), 'end\nnext', reason: 'blank rows at the end are dropped');
    });
  });

  group('after `clear` (ESC[3J) — found while dogfooding v1.0.21', () {
    test('xterm misnumbers the rows; fixLineIndexes renumbers them and a selection copies again', () {
      final t = term(40, '', h: 10);
      for (var i = 0; i < 60; i++) {
        t.write('line $i\r\n');
      }
      t.write('\x1b[H\x1b[2J\x1b[3J');
      t.write('USER=admin\r\nPASS=Xy7pQwErTy9z\r\n');
      final b = t.buffer;
      expect(b.lines.length, 10);
      expect(b.lines[1].index, isNot(1), reason: 'the xterm 4.0.0 bug this works around (if it fails, xterm fixed it)');
      fixLineIndexes(b);
      for (var y = 0; y < b.lines.length; y++) {
        expect(b.lines[y].index, y);
      }
      expect(cellText(b.lines[1], b.viewWidth).trimRight(), 'PASS=Xy7pQwErTy9z');
      final r = smartRangeAt(b, const CellOffset(8, 1))!;
      final c = TerminalController()
        ..setSelection(b.createAnchorFromOffset(r.begin), b.createAnchorFromOffset(r.end));
      expect(selectionText(b, c.selection!), 'Xy7pQwErTy9z');
      // new output after the fix keeps the numbering
      t.write('more\r\n' * 20);
      fixLineIndexes(b);
      expect(b.lines[b.lines.length - 1].index, b.lines.length - 1);
    });
    test('nothing to do on a healthy buffer (rows stay the same objects)', () {
      final t = term(40, 'a\r\nb\r\n');
      final first = t.buffer.lines[0];
      fixLineIndexes(t.buffer);
      expect(identical(t.buffer.lines[0], first), isTrue);
    });
  });

  group('buffer selection', () {
    test('a URL soft-wrapped onto the next row is selected and copied whole, no newline', () {
      // 30 columns: "Access URL:  " (13) + 40-char URL wraps onto row 1
      final t = term(30, 'Access URL:  $url\r\nAPI Token: zzz\r\n');
      expect(t.buffer.lines[1].isWrapped, isTrue);
      expect(sel(t, 13, 0), url, reason: 'press on "https"');
      expect(sel(t, 2, 1), url, reason: 'press on the wrapped part');
      expect(sel(t, 1, 0), 'Access');
      expect(sel(t, 9, 0), 'URL');
      final r = smartRangeAt(t.buffer, const CellOffset(13, 0))!;
      expect(r.begin.y, 0);
      expect(r.end.y, 1);
      expect(sel(t, 12, 0), '<none>');
    });

    test('a URL that ends exactly at the row end keeps its end on that row', () {
      final t = term(20, 'x https://ab.cd/efgh\r\n');
      final r = smartRangeAt(t.buffer, const CellOffset(4, 0))!;
      expect(r.end.x, 20);
      expect(r.end.y, 0);
      expect(selectionText(t.buffer, r), 'https://ab.cd/efgh');
    });

    test('line, screen and all ranges join wrapped rows and drop trailing blanks', () {
      final t = term(30, 'first line\r\nAccess URL:  $url\r\nlast\r\n');
      expect(selectionText(t.buffer, lineRangeAt(t.buffer, 2)!), 'Access URL:  $url',
          reason: 'row 2 is the wrapped continuation');
      expect(lineRangeAt(t.buffer, 5), isNull, reason: 'empty line');
      expect(selectionText(t.buffer, allRange(t.buffer)!), 'first line\nAccess URL:  $url\nlast');
      expect(selectionText(t.buffer, rowsRange(t.buffer, 0, 0)!), 'first line');
    });

    test('merged ranges cover both ends in either order', () {
      final t = term(30, 'alpha beta gamma\r\ndelta\r\n');
      final a = smartRangeAt(t.buffer, const CellOffset(12, 0))!; // gamma
      final b = smartRangeAt(t.buffer, const CellOffset(1, 1))!; // delta
      expect(selectionText(t.buffer, mergeRanges(a, b)), 'gamma\ndelta');
      expect(selectionText(t.buffer, mergeRanges(b, a)), 'gamma\ndelta');
      final c = smartRangeAt(t.buffer, const CellOffset(0, 0))!;
      expect(selectionText(t.buffer, mergeRanges(c, cellRange(const CellOffset(7, 0)))), 'alpha be');
    });

    test('a selection that is exactly one link is offered as a link', () {
      expect(linkOfText(url), url);
      expect(linkOfText(' $url '), url);
      expect(linkOfText('see $url'), isNull);
      expect(linkOfText('plain'), isNull);
    });

    test('word separators keep URLs together for double-click too', () {
      final t = term(60, 'go to $url now\r\n');
      final b = t.buffer.getWordBoundary(const CellOffset(8, 0))!;
      expect(t.buffer.getText(b), url);
    });
  });

  group('setting', () {
    test('long-press + drag arrows is off by default and for settings saved before it existed', () {
      expect(AppSettings().longPressArrows, isFalse);
      final old = AppSettings()..load({'doubleTapTab': true, 'copyOnSelect': true});
      expect(old.longPressArrows, isFalse);
      final on = AppSettings()..load({'longPressArrows': true});
      expect(on.longPressArrows, isTrue);
      expect(on.toJson()['longPressArrows'], isTrue);
    });
  });
}
