import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/main.dart';
import 'package:mterm/screens/settings_screen.dart';
import 'package:mterm/store.dart';
import 'package:mterm/updater.dart';

import 'support.dart';

final notesFile = File('release/RELEASE_NOTES.md').readAsStringSync();

void main() {
  setUpAll(installMocks);
  setUp(freshStore);

  test('compareVersions', () {
    expect(compareVersions('1.0.10', '1.0.9'), greaterThan(0));
    expect(compareVersions('v1.0.10', '1.0.10'), 0);
    expect(compareVersions('1.0.0', '1.0.11'), lessThan(0));
    expect(compareVersions('1.0.19', '1.0.18'), greaterThan(0));
  });

  test('pubspec version and the fallback app version agree', () {
    final m = RegExp(r'^version:\s*(\d+\.\d+\.\d+)', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync());
    expect(m, isNotNull);
    expect(appVersion, m!.group(1), reason: 'bump the fallback in lib/updater.dart with pubspec.yaml');
  });

  test('parseRelease picks platform asset', () {
    final j = {
      'tag_name': 'v1.0.12',
      'html_url': 'https://x/page',
      'assets': [
        {'name': 'MTerm-v1.0.12.apk', 'browser_download_url': 'https://x/a.apk'},
        {'name': 'MTerm-v1.0.12-windows-x64.zip', 'browser_download_url': 'https://x/w.zip'},
        {'name': 'MTerm-v1.0.12-ios-unsigned.ipa', 'browser_download_url': 'https://x/i.ipa'},
      ],
    };
    expect(parseRelease(j, windows: false).downloadUrl, 'https://x/a.apk');
    expect(parseRelease(j, windows: true).downloadUrl, 'https://x/w.zip');
    expect(parseRelease(j, windows: false, ios: true).downloadUrl, 'https://x/i.ipa');
    expect(parseRelease(j, windows: false).version, '1.0.12');
    expect(parseRelease(j, windows: false).notes, '', reason: 'no body');
    expect(parseRelease({...j, 'body': null}, windows: false).notes, '');
    expect(parseRelease({...j, 'body': '- a'}, windows: false).notes, '- a');
  });

  group('release notes', () {
    test('Persian in fa, English in every other language', () {
      final fa = releaseNotesFor(notesFile, 'fa');
      expect(fa.rtl, isTrue);
      expect(fa.text, contains('انتخاب بخشی از یک خط'));
      expect(fa.text, contains('PASS='));
      expect(fa.text, isNot(contains('Select part')));
      expect(fa.text, isNot(contains('#')));
      for (final lang in languageCodes.where((c) => c != 'fa')) {
        final n = releaseNotesFor(notesFile, lang);
        expect(n.rtl, isFalse, reason: lang);
        expect(n.text, startsWith('• Text selection in the terminal, rebuilt'), reason: lang);
        expect(n.text, isNot(contains('فارسی')), reason: lang);
      }
    });

    test('every bullet of the notes file is shown', () {
      final en = releaseNotesFor(notesFile, 'en').text.split('\n');
      expect(en.length, 8);
      expect(en.any((l) => l.contains('Select part of a line')), isTrue);
      expect(en.every((l) => l.startsWith('• ')), isTrue);
      expect(releaseNotesFor(notesFile, 'fa').text.split('\n').length, 8);
    });

    test('plain bodies, markdown and limits', () {
      expect(releaseNotesFor('', 'en').text, '');
      expect(releaseNotesFor('Fixes.\r\n\r\n\r\n* **Bold** `code` [link](https://x)\n', 'de').text,
          'Fixes.\n\n• Bold code link');
      expect(releaseNotesFor('## فارسی\n- الف\n', 'en').text, '• الف', reason: 'only Persian: show it');
      expect(releaseNotesFor('## فارسی\n- الف\n', 'en').rtl, isTrue);
      expect(releaseNotesFor('## English\n- a\n', 'fa').text, '• a');
      final long = releaseNotesFor('x' * 5000, 'en').text;
      expect(long.length, lessThanOrEqualTo(2001));
      expect(long, endsWith('…'));
    });
  });

  group('update dialog shows the notes and fits 360x700 in every language', () {
    for (final lang in languageCodes) {
      testWidgets(lang, (t) async {
        await setSize(t, const Size(360, 700));
        Store.i.settings.language = lang;
        await Store.i.saveSettings();
        final l = S.forCode(lang);
        await launch(t);
        final info = UpdateInfo('9.9.9', 'https://x/a.apk', 'https://x/page', notes: notesFile);
        bool? result;
        showUpdateDialog(navKey.currentContext!, info).then((v) => result = v);
        await t.pumpAndSettle();
        expect(find.text(l.f('updateAvailable', {'v': '9.9.9'})), findsOneWidget);
        expect(find.text(l['whatsNew']), findsOneWidget);
        final notes = t.widget<Text>(find.byKey(const ValueKey('update-notes')));
        expect(notes.data, releaseNotesFor(notesFile, lang).text);
        expect(notes.textDirection, lang == 'fa' ? TextDirection.rtl : TextDirection.ltr);
        await t.drag(find.byKey(const ValueKey('update-notes')), const Offset(0, -2000));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('update-download')));
        await t.pumpAndSettle();
        expect(result, isTrue);
        await t.pumpWidget(const SizedBox());
      });
    }

    testWidgets('no notes: no "What\'s new" heading; cancel returns false', (t) async {
      await setSize(t, const Size(360, 700));
      Store.i.settings.language = 'en';
      await Store.i.saveSettings();
      await launch(t);
      bool? result;
      showUpdateDialog(navKey.currentContext!, UpdateInfo('9.9.9', 'u', 'p')).then((v) => result = v);
      await t.pumpAndSettle();
      expect(find.text(S.forCode('en')['whatsNew']), findsNothing);
      expect(find.byKey(const ValueKey('update-notes')), findsNothing);
      await t.tap(find.text(S.forCode('en')['cancel']));
      await t.pumpAndSettle();
      expect(result, isFalse);
      await t.pumpWidget(const SizedBox());
    });
  });
}
