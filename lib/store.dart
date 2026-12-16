import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'command_library.dart';
import 'keybar.dart';
import 'l10n.dart';
import 'models.dart';

class AppSettings {
  /// Terminal colour scheme; 'Auto' follows the app's light/dark mode.
  String theme = 'Auto';

  /// App theme: system | dark | light.
  String appTheme = 'system';

  /// UI language: 'system' or a code from languageCodes.
  String language = 'system';
  double fontSize = 13;
  String cursor = 'block'; // block | underline | bar

  /// Terminal font family (see terminalFonts).
  String font = 'JetBrainsMono';
  int scrollback = 5000;
  List<String> keys = List.of(defaultKeys);
  bool vibrate = true;
  int keepAlive = 30; // seconds, 0 = off
  bool wakelock = true;
  bool lockEnabled = false;
  bool biometric = false;
  String pinHash = '';
  int lockAfter = 60; // seconds in background before locking again

  /// Save each session's output to a text file (Settings > Session logs).
  bool logSessions = false;

  /// Hide server addresses and user names in the app UI (Settings, or the eye
  /// button on the servers list). Terminal output is not touched.
  bool privacy = false;

  /// Desktop (Windows / macOS / Linux), PuTTY-style: selecting text with the
  /// mouse copies it, right-click pastes (Shift+right-click opens the menu).
  /// Not used on phones.
  bool copyOnSelect = true;

  /// Extra keys in groups of up to 4 (Settings > Customize keyboard); the
  /// first 3 groups are the bar above the keyboard, all of them are in the
  /// full key panel.
  List<List<String>> keyGroups = copyGroups(defaultKeyGroups);

  /// Keys the user made (combos and text macros), used as 'c:<id>' in groups.
  List<CustomKey> customKeys = [];

  /// Show the hide/show system keyboard button on the bar.
  bool showKeyboardButton = true;

  /// Double-tap on the terminal sends Tab (touch screens).
  bool doubleTapTab = true;

  /// Long press + drag on the terminal sends arrow keys (touch screens).
  /// Off by default since v1.0.21: long press + drag extends the text
  /// selection instead (the joystick key sends arrows).
  bool longPressArrows = false;

  /// Android volume keys while a terminal is open: 'off' or a key id.
  String volumeUp = 'off';
  String volumeDown = 'off';

  /// Reconnect by itself when a session drops (network change, server restart).
  bool autoReconnect = true;

  static const defaultKeys = [
    'esc', 'tab', 'ctrl', 'alt', '←', '↑', '↓', '→', '|', '/', '-', '~', 'home', 'end', '^C', 'paste'
  ];

  Map<String, dynamic> toJson() => {
        'theme': theme,
        'appTheme': appTheme,
        'language': language,
        'fontSize': fontSize,
        'cursor': cursor,
        'font': font,
        'scrollback': scrollback,
        'keys': keys,
        'vibrate': vibrate,
        'keepAlive': keepAlive,
        'wakelock': wakelock,
        'lockEnabled': lockEnabled,
        'biometric': biometric,
        'pinHash': pinHash,
        'lockAfter': lockAfter,
        'logSessions': logSessions,
        'privacy': privacy,
        'copyOnSelect': copyOnSelect,
        'keyGroups': keyGroups,
        'customKeys': customKeys.map((k) => k.toJson()).toList(),
        'showKeyboardButton': showKeyboardButton,
        'doubleTapTab': doubleTapTab,
        'longPressArrows': longPressArrows,
        'volumeUp': volumeUp,
        'volumeDown': volumeDown,
        'autoReconnect': autoReconnect,
      };

  void load(Map<String, dynamic> j) {
    theme = j['theme'] ?? theme;
    appTheme = j['appTheme'] ?? appTheme;
    language = j['language'] ?? language;
    fontSize = (j['fontSize'] ?? fontSize).toDouble();
    cursor = j['cursor'] ?? cursor;
    font = j['font'] ?? font;
    scrollback = j['scrollback'] ?? scrollback;
    keys = (j['keys'] as List?)?.cast<String>() ?? keys;
    vibrate = j['vibrate'] ?? vibrate;
    keepAlive = j['keepAlive'] ?? keepAlive;
    wakelock = j['wakelock'] ?? wakelock;
    lockEnabled = j['lockEnabled'] ?? lockEnabled;
    biometric = j['biometric'] ?? biometric;
    pinHash = j['pinHash'] ?? pinHash;
    lockAfter = j['lockAfter'] ?? lockAfter;
    logSessions = j['logSessions'] ?? logSessions;
    privacy = j['privacy'] ?? privacy;
    copyOnSelect = j['copyOnSelect'] ?? copyOnSelect;
    final g = j['keyGroups'];
    if (g is List) {
      keyGroups = [
        for (final x in g)
          if (x is List) x.map((e) => '$e').where(isKnownKey).take(groupMax).toList()
      ].where((x) => x.isNotEmpty).toList();
    } else if (j['keys'] is List && !listEquals(keys, defaultKeys)) {
      // a key bar customised before key groups existed
      keyGroups = [...groupsFromFlat(keys), ...copyGroups(defaultKeyGroups.skip(barGroups).toList())];
    }
    final ck = j['customKeys'];
    if (ck is List) customKeys = [for (final x in ck) if (x is Map) CustomKey.fromJson(x.cast<String, dynamic>())];
    showKeyboardButton = j['showKeyboardButton'] ?? showKeyboardButton;
    doubleTapTab = j['doubleTapTab'] ?? doubleTapTab;
    // v1.0.20 always sent arrows and had no switch; a missing key (every
    // existing install) loads as off.
    longPressArrows = j['longPressArrows'] == true;
    volumeUp = j['volumeUp'] ?? volumeUp;
    volumeDown = j['volumeDown'] ?? volumeDown;
    autoReconnect = j['autoReconnect'] ?? autoReconnect;
  }
}

/// Single place that owns all persisted data.
/// Host details live in SharedPreferences; passwords and keys live in the
/// Android Keystore-backed secure storage.
class Store extends ChangeNotifier {
  Store._();
  static final Store i = Store._();

  late SharedPreferences _p;
  // Android: Keystore-backed EncryptedSharedPreferences. Windows: DPAPI-encrypted
  // file in the app's support folder. Same storage keys on every platform.
  final _sec = const FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true, resetOnError: true));

  List<Host> hosts = [];
  List<Snippet> snippets = [];
  Map<String, String> knownHosts = {};
  final settings = AppSettings();

  /// Commands the user ran (newest first), kept across sessions for suggestions.
  List<String> history = [];

  /// "My GitHub commands" in the Commands tab (in the encrypted backup).
  List<GhCommand> ghCommands = [];

  /// Keys shared by many servers (Settings > Keychain).
  List<SshKeyEntry> keychain = [];

  Future<void> init() async {
    _p = await SharedPreferences.getInstance();
    // Same keys since 1.0 ('settings', 'hosts', 'snippets', 'known_hosts' and
    // pw_/key_/pp_<id> in secure storage): updates never migrate or wipe them.
    settings.load(jsonDecode(_p.getString('settings') ?? '{}'));
    hosts = _list('hosts').map(Host.fromJson).toList();
    final sn = _p.getString('snippets');
    // Untouched defaults are not persisted, so they come up in the current language.
    snippets = sn == null ? _defaultSnippets() : _list('snippets').map(Snippet.fromJson).toList();
    knownHosts = Map<String, String>.from(jsonDecode(_p.getString('known_hosts') ?? '{}'));
    history = _p.getStringList('cmd_history') ?? [];
    try {
      ghCommands = _list('gh_commands').map(GhCommand.fromJson).toList();
    } catch (_) {
      ghCommands = [];
    }
    try {
      keychain = _list('keychain').map(SshKeyEntry.fromJson).toList();
    } catch (_) {
      keychain = [];
    }
  }

  // ---- keychain
  Future<void> _saveKeychain() => _p.setString('keychain', jsonEncode(keychain.map((k) => k.toJson()).toList()));

  SshKeyEntry? keychainEntry(String? id) => id == null ? null : keychain.where((k) => k.id == id).firstOrNull;

  /// Adds or replaces a Keychain key. [privateKey] null = keep the stored one.
  Future<void> upsertKeychain(SshKeyEntry e, {String? privateKey, String passphrase = ''}) async {
    if (privateKey != null) {
      await _sec.write(key: 'kc_${e.id}', value: privateKey);
      await _sec.write(key: 'kcp_${e.id}', value: passphrase);
    }
    final i = keychain.indexWhere((k) => k.id == e.id);
    if (i >= 0) {
      keychain[i] = e;
    } else {
      keychain.add(e);
    }
    await _saveKeychain();
    notifyListeners();
  }

  /// Removes a Keychain key; servers that used it go back to their own key.
  Future<void> deleteKeychain(SshKeyEntry e) async {
    keychain.removeWhere((k) => k.id == e.id);
    await _sec.delete(key: 'kc_${e.id}');
    await _sec.delete(key: 'kcp_${e.id}');
    var changed = false;
    for (final h in hosts) {
      if (h.keyId == e.id) {
        h.keyId = null;
        changed = true;
      }
    }
    if (changed) await _saveHosts();
    await _saveKeychain();
    notifyListeners();
  }

  /// The private key and passphrase of a Keychain key ('' when missing).
  Future<(String, String)> keychainSecret(String id) async => (await _read('kc_$id'), await _read('kcp_$id'));

  /// Servers using Keychain key [id].
  int keyUsers(String id) => hosts.where((h) => h.keyId == id).length;

  /// Plain string preference (used by the command library cache).
  String? pref(String key) => _p.getString(key);
  Future<void> setPref(String key, String? value) => value == null ? _p.remove(key) : _p.setString(key, value);

  // ---- my GitHub commands
  Future<void> _saveGh() => _p.setString('gh_commands', jsonEncode(ghCommands.map((c) => c.toJson()).toList()));

  Future<void> upsertGh(GhCommand c) async {
    final i = ghCommands.indexWhere((x) => x.id == c.id);
    if (i >= 0) {
      ghCommands[i] = c;
    } else {
      ghCommands.add(c);
    }
    await _saveGh();
    notifyListeners();
  }

  Future<void> deleteGh(GhCommand c) async {
    ghCommands.removeWhere((x) => x.id == c.id);
    await _saveGh();
    notifyListeners();
  }

  Future<void> importGh(List<GhCommand> items, {required bool replace}) async {
    if (replace) ghCommands = [];
    for (final c in items) {
      final i = ghCommands.indexWhere((x) => x.id == c.id);
      if (i >= 0) {
        ghCommands[i] = c;
      } else {
        ghCommands.add(c);
      }
    }
    await _saveGh();
    notifyListeners();
  }

  void addHistory(String cmd) {
    final c = cmd.trim();
    if (c.isEmpty || c.length > 500) return;
    history.remove(c);
    history.insert(0, c);
    if (history.length > 500) history.removeRange(500, history.length);
    _p.setStringList('cmd_history', history);
  }

  Future<void> clearHistory() async {
    history = [];
    await _p.remove('cmd_history');
    notifyListeners();
  }

  List<Map<String, dynamic>> _list(String k) =>
      (jsonDecode(_p.getString(k) ?? '[]') as List).cast<Map<String, dynamic>>();

  List<Snippet> _defaultSnippets() {
    final s = S.current;
    return [
      Snippet(id: 's1', name: s['snipRamDisk'], cmd: 'free -h && df -h /'),
      Snippet(id: 's2', name: s['snipTopProcs'], cmd: 'ps aux --sort=-%mem | head -12'),
      Snippet(id: 's3', name: s['snipOpenPorts'], cmd: 'ss -tulpn'),
      Snippet(id: 's4', name: s['snipFailedServices'], cmd: 'systemctl --failed'),
      Snippet(id: 's5', name: s['snipUpdate'], cmd: 'apt update && apt upgrade -y'),
      Snippet(id: 's6', name: s['snipMonitor'], cmd: 'htop'),
    ];
  }

  Future<void> _saveHosts() => _p.setString('hosts', jsonEncode(hosts.map((h) => h.toJson()).toList()));
  Future<void> _saveSnippets() =>
      _p.setString('snippets', jsonEncode(snippets.map((s) => s.toJson()).toList()));
  Future<void> saveSettings() async {
    await _p.setString('settings', jsonEncode(settings.toJson()));
    notifyListeners();
  }

  // ---- hosts
  Future<void> upsertHost(Host h, HostSecret s) async {
    final idx = hosts.indexWhere((x) => x.id == h.id);
    if (idx >= 0) {
      hosts[idx] = h;
    } else {
      hosts.add(h);
    }
    await _sec.write(key: 'pw_${h.id}', value: s.password);
    await _sec.write(key: 'key_${h.id}', value: s.privateKey);
    await _sec.write(key: 'pp_${h.id}', value: s.passphrase);
    if (h.hasProxy && s.proxyPassword.isNotEmpty) {
      await _sec.write(key: 'pxp_${h.id}', value: s.proxyPassword);
    } else {
      await _sec.delete(key: 'pxp_${h.id}');
    }
    await _saveHosts();
    notifyListeners();
  }

  /// Saves changed host details (not its password or key).
  Future<void> updateHost(Host h) async {
    final idx = hosts.indexWhere((x) => x.id == h.id);
    if (idx < 0) return;
    hosts[idx] = h;
    await _saveHosts();
    notifyListeners();
  }

  /// Stores a private key for host [id] (e.g. one generated by the app).
  Future<void> saveKey(String id, String privateKey, {String passphrase = ''}) async {
    await _sec.write(key: 'key_$id', value: privateKey);
    await _sec.write(key: 'pp_$id', value: passphrase);
    notifyListeners();
  }

  Future<void> deleteHost(Host h) async {
    hosts.removeWhere((x) => x.id == h.id);
    for (final k in ['pw_', 'key_', 'pp_', 'pxp_']) {
      await _sec.delete(key: '$k${h.id}');
    }
    await _saveHosts();
    notifyListeners();
  }

  Future<void> touchHost(Host h) async {
    h.lastUsed = DateTime.now().toIso8601String();
    await _saveHosts();
    notifyListeners();
  }

  /// Saved password / key of host [id]. A host that uses a Keychain key gets
  /// that key (unless [own]: the host's own stored key, used by the backup).
  Future<HostSecret> secret(String id, {bool own = false}) async {
    final sec = HostSecret(
      password: await _read('pw_$id'),
      privateKey: await _read('key_$id'),
      passphrase: await _read('pp_$id'),
      proxyPassword: await _read('pxp_$id'),
    );
    if (own) return sec;
    final kid = hosts.where((h) => h.id == id).firstOrNull?.keyId;
    if (kid != null && keychainEntry(kid) != null) {
      final (k, pp) = await keychainSecret(kid);
      if (k.trim().isNotEmpty) {
        sec.privateKey = k;
        sec.passphrase = pp;
      }
    }
    return sec;
  }

  /// [secret], but a keystore that stalls (seen on some Android phones) gives
  /// an empty secret after [storageTimeout] instead of hanging the connect;
  /// the password is then asked for.
  Future<HostSecret> secretOrEmpty(String id, {Duration timeout = const Duration(seconds: 6)}) =>
      secret(id).timeout(timeout, onTimeout: () {
        debugPrint('secure storage read for $id timed out');
        return HostSecret();
      });

  /// A failed read (e.g. keystore hiccup) is treated as "not saved" so the app
  /// asks for the password instead of crashing; nothing is deleted.
  Future<String> _read(String key) async {
    try {
      return await _sec.read(key: key) ?? '';
    } catch (e) {
      debugPrint('secure storage read $key failed: $e');
      return '';
    }
  }

  /// Remembers [password] for host [id] (used after a successful login when
  /// "Remember password" was ticked). Replaces a wrong saved password.
  /// Never throws: a keystore hiccup must not break a login that worked. When
  /// the first write fails, the old entry is removed and the write retried.
  /// Returns false when the password could not be stored.
  Future<bool> savePassword(String id, String password) async {
    var ok = true;
    try {
      await _sec.write(key: 'pw_$id', value: password);
    } catch (e) {
      debugPrint('secure storage write pw_$id failed: $e');
      try {
        await _sec.delete(key: 'pw_$id');
        await _sec.write(key: 'pw_$id', value: password);
      } catch (e2) {
        debugPrint('secure storage retry pw_$id failed: $e2');
        ok = false;
      }
    }
    notifyListeners();
    return ok;
  }

  // ---- snippets
  Future<void> upsertSnippet(Snippet s) async {
    final idx = snippets.indexWhere((x) => x.id == s.id);
    if (idx >= 0) {
      snippets[idx] = s;
    } else {
      snippets.add(s);
    }
    await _saveSnippets();
    notifyListeners();
  }

  Future<void> deleteSnippet(Snippet s) async {
    snippets.removeWhere((x) => x.id == s.id);
    await _saveSnippets();
    notifyListeners();
  }

  // ---- restore from backup
  Future<void> importSnippets(List<Snippet> items, {required bool replace}) async {
    if (replace) snippets = [];
    for (final sn in items) {
      final idx = snippets.indexWhere((x) => x.id == sn.id);
      if (idx >= 0) {
        snippets[idx] = sn;
      } else {
        snippets.add(sn);
      }
    }
    await _saveSnippets();
    notifyListeners();
  }

  Future<void> importKnownHosts(Map<String, String> items, {required bool replace}) async {
    if (replace) {
      knownHosts = Map.of(items);
    } else {
      // keep the key we already trust for a server
      for (final e in items.entries) {
        knownHosts.putIfAbsent(e.key, () => e.value);
      }
    }
    await _p.setString('known_hosts', jsonEncode(knownHosts));
    notifyListeners();
  }

  Future<void> importHistory(List<String> items, {required bool replace}) async {
    final merged = <String>[...(replace ? const <String>[] : history)];
    for (final c in items) {
      if (!merged.contains(c)) merged.add(c);
    }
    history = merged.take(500).toList();
    await _p.setStringList('cmd_history', history);
    notifyListeners();
  }

  // ---- known hosts (trust on first use)
  String? knownFingerprint(String host, int port) => knownHosts['$host:$port'];
  Future<void> trust(String host, int port, String fp) async {
    knownHosts['$host:$port'] = fp;
    await _p.setString('known_hosts', jsonEncode(knownHosts));
    notifyListeners();
  }

  Future<void> clearKnownHosts() async {
    knownHosts.clear();
    await _p.setString('known_hosts', '{}');
    notifyListeners();
  }

  // ---- PIN
  static String hashPin(String pin) => sha256.convert(utf8.encode('mterm:$pin')).toString();
}
