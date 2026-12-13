// Keeps the Ready-commands library and the repo-based "My GitHub commands"
// fresh: at most once every 7 days (on app start / return to foreground) or
// when the user taps "Update now". Any failure keeps what we had: the cached
// commands.json, else the list built into the app.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'builtin_commands.dart' show builtinLibraryVersion;
import 'command_library.dart';
import 'store.dart';
import 'updater.dart' show appVersion;

/// Downloads [url] as text, refusing bodies over [maxBytes].
typedef TextFetch = Future<String> Function(Uri url, {int maxBytes});

Future<String> httpFetch(Uri url, {int maxBytes = maxLibraryBytes}) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  try {
    final req = await c.getUrl(url);
    req.headers.set('User-Agent', 'MTerm/$appVersion');
    final res = await req.close().timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      await res.drain<void>();
      throw HttpException('HTTP ${res.statusCode}', uri: url);
    }
    if (res.contentLength > maxBytes) throw const FormatException('too large');
    final bytes = <int>[];
    await for (final chunk in res.timeout(const Duration(seconds: 20))) {
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) throw const FormatException('too large');
    }
    return utf8.decode(bytes, allowMalformed: true);
  } finally {
    c.close(force: true);
  }
}

enum LibraryCheck { updated, upToDate, failed, skipped }

class LibrarySync extends ChangeNotifier {
  LibrarySync._();
  static final LibrarySync i = LibrarySync._();

  static const cacheKey = 'cmdlib_cache';
  static const checkedKey = 'cmdlib_checked';
  static const okKey = 'cmdlib_ok';

  /// Test hooks.
  TextFetch fetch = httpFetch;
  DateTime Function() now = DateTime.now;

  /// Off under `flutter test` unless a test turns it on, so widget tests never
  /// touch the network.
  bool autoCheck = !Platform.environment.containsKey('FLUTTER_TEST');

  CommandLibrary? _remote;
  bool busy = false;

  /// The library the Commands tab shows.
  CommandLibrary get library => effectiveLibrary(_remote);

  /// Last time commands.json was downloaded and accepted, or null (never).
  DateTime? get lastUpdated => DateTime.tryParse(Store.i.pref(okKey) ?? '');

  /// Last attempt (successful or not); drives the 7-day throttle.
  DateTime? get lastChecked => DateTime.tryParse(Store.i.pref(checkedKey) ?? '');

  /// Reads the cached library; a damaged cache is dropped (built-in list then).
  void load() {
    final t = Store.i.pref(cacheKey);
    _remote = null;
    if (t == null) return;
    try {
      _remote = CommandLibrary.parse(t);
    } catch (_) {
      Store.i.setPref(cacheKey, null);
    }
  }

  /// True when a week has passed since the last check (or there was none).
  bool get due {
    final c = lastChecked;
    if (c == null) return true;
    final age = now().difference(c);
    return age >= libraryCheckEvery || age.isNegative;
  }

  /// Called on app start and when it returns to the foreground.
  Future<LibraryCheck> maybeCheck() async {
    if (!autoCheck || !due || busy) return LibraryCheck.skipped;
    return check();
  }

  /// Downloads commands.json and re-reads the README of every repo-based
  /// command. Never runs anything.
  Future<LibraryCheck> check() async {
    if (busy) return LibraryCheck.skipped;
    busy = true;
    notifyListeners();
    var result = LibraryCheck.failed;
    try {
      await Store.i.setPref(checkedKey, now().toIso8601String());
      try {
        final text = await fetch(Uri.parse(commandsUrl), maxBytes: maxLibraryBytes);
        final lib = CommandLibrary.parse(text);
        final before = _remote?.version ?? 0;
        if (lib.version >= builtinLibraryVersion && lib.version >= before) {
          await Store.i.setPref(cacheKey, text);
          _remote = lib;
        }
        await Store.i.setPref(okKey, now().toIso8601String());
        result = lib.version > before && lib.version >= builtinLibraryVersion ? LibraryCheck.updated : LibraryCheck.upToDate;
      } catch (e) {
        debugPrint('command library update failed: $e');
        result = LibraryCheck.failed;
      }
      await refreshRepos();
    } finally {
      busy = false;
      notifyListeners();
    }
    return result;
  }

  /// One-liners in [repo]'s README (main, then master). Throws when neither
  /// README can be read.
  Future<List<String>> readmeCommands(String repo) async {
    Object? last;
    for (final u in readmeUrls(repo)) {
      try {
        return extractInstallCommands(await fetch(u, maxBytes: 512 * 1024));
      } catch (e) {
        last = e;
      }
    }
    throw last ?? StateError('no README');
  }

  /// Re-reads each repo-based command's README; changed text only becomes
  /// pending (approval needed). Unreachable READMEs leave the entry as it was.
  Future<void> refreshRepos() async {
    for (final c in List.of(Store.i.ghCommands)) {
      if (!c.fromRepo) continue;
      try {
        final found = await readmeCommands(c.repo);
        await Store.i.upsertGh(applyReadmeCheck(c, found, now: now()));
      } catch (e) {
        debugPrint('README check ${c.repo} failed: $e');
      }
    }
  }
}
