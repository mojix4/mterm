import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import 'connect_errors.dart';
import 'forwarding.dart';
import 'keys.dart';
import 'l10n.dart';
import 'models.dart';
import 'session_log.dart';
import 'selection.dart';
import 'socks5.dart';
import 'ssh_connect.dart';
import 'store.dart';

export 'ssh_connect.dart' show HostKeyPrompt, PasswordAnswer, PasswordPrompt;

enum SessStatus { connecting, connected, closed, failed }

class TermSession extends ChangeNotifier {
  /// [transient] sessions come from Quick connect: their host is not in the
  /// store, nothing is read from or written to secure storage for it until the
  /// user saves the server ([saveHost]). [password] is the one typed in the
  /// quick connect form.
  TermSession(this.host, {bool transient = false, String? password}) : _transient = transient {
    if (password != null && password.isNotEmpty) _typedPw = password;
    terminal = Terminal(maxLines: Store.i.settings.scrollback, wordSeparators: terminalWordSeparators);
    terminal.onOutput = _onOutput;
    terminal.onResize = (w, h, pw, ph) => _shell?.resizeTerminal(w, h, pw, ph);
    terminal.onBell = () {
      if (Store.i.settings.vibrate) HapticFeedback.mediumImpact();
    };
    terminal.onTitleChange = (t) {
      title = t;
      notifyListeners();
    };
    terminal.onPrivateOSC = _osc;
  }

  /// OSC 52 (tmux / vim "copy to system clipboard"): the server sends
  /// base64 text and it lands on this device's clipboard. Reading the
  /// clipboard back ('?') is refused on purpose.
  void _osc(String code, List<String> args) {
    if (code != '52' || args.length < 2) return;
    final data = args.last;
    if (data == '?' || data.isEmpty) return;
    try {
      final text = utf8.decode(base64.decode(data), allowMalformed: true);
      Clipboard.setData(ClipboardData(text: text));
      onClipboard?.call(text);
    } catch (_) {}
  }

  /// Called after the server put text on the clipboard (OSC 52).
  void Function(String text)? onClipboard;

  /// Linux distribution id from /etc/os-release (ubuntu, debian, …), read once
  /// after login for the session chip's icon. Null until known.
  String? osId;

  /// The server; replaced when the user fixes it with "Edit server" after a
  /// failed connect ([useEditedHost]).
  Host host;
  late final Terminal terminal;
  bool _transient;

  /// True while this is an unsaved Quick connect session.
  bool get transient => _transient;

  /// Set once the "Save this server?" prompt was shown for this session.
  bool saveOffered = false;

  /// Typed after login (after the host's startup command), e.g. the
  /// `docker exec -it …` of "Shell into container" in Tools > Docker.
  String extraCommand = '';
  SshLink? _link;
  SSHClient? get _client => _link?.client;
  SSHSession? _shell;

  /// Port forwarding rules running on this connection.
  final forwards = ForwardManager();
  SessionLog? _log;

  /// Log file of the current connection (null when logging is off).
  SessionLog? get log => _log;
  SessStatus status = SessStatus.connecting;
  /// Readable reason for the last failure, in the language that was active then.
  String? error;

  /// Localization key (and argument) of [error], so the UI can show it in the
  /// current language after a language switch. Null when [error] is free text.
  String? errorKey;
  String? errorArg;

  /// The raw error of the last failure (shown under "Details").
  String? errorDetails;

  /// Network failure class of the last error (null: not a network problem).
  NetFailure? failure;

  /// Stage the current (or last) connect attempt is at: storage, tcp, proxy,
  /// jump, handshake, auth, shell. Shown while connecting and, after a
  /// failure, as "Stopped at: …".
  String? connectStage;

  /// Cancels the connect in progress (close / reconnect).
  ConnectCancel? _cancel;
  String? title;

  /// Asks for a password when none is saved or the saved one is rejected.
  /// Null (engine tests) means: just fail like before.
  PasswordPrompt? passwordPrompt;

  /// Password typed by the user in this session (overrides the saved one).
  String? _typedPw;
  bool _rememberPw = true;

  /// Rejected passwords in a row for this session (reset after a login).
  int _authFails = 0;
  bool ctrl = false;
  bool alt = false;

  /// Text typed on the current line, used for suggestions. null = unknown.
  String? line = '';
  final List<String> typed = [];

  bool get isLive => status == SessStatus.connected || status == SessStatus.connecting;

  /// Live, or dropped with an automatic reconnect planned: the Android
  /// keep-alive service and its notification count this session.
  bool get keepsAlive => isLive || autoReconnectIn != null;

  /// Bumped on every connect/close so callbacks of an older connection
  /// (late close events, output) cannot touch the current one.
  int _gen = 0;

  /// Status lines written into the terminal itself. The terminal grid has no
  /// RTL shaping, so Persian here shows up reversed and broken: keep these ASCII
  /// (the Persian explanation is shown in the app's own banner).
  void _info(String s) => terminal.write('\x1b[90m$s\x1b[0m\r\n');

  Future<void> connect(HostKeyPrompt prompt) async {
    final gen = ++_gen;
    bool stale() => gen != _gen;
    status = SessStatus.connecting;
    error = null;
    errorKey = null;
    errorArg = null;
    errorDetails = null;
    failure = null;
    _cancel?.cancel();
    final cancel = _cancel = ConnectCancel();
    connectStage = 'storage';
    notifyListeners();
    _info('Connecting to ${host.host}:${host.port} …');
    final usesPassword = host.auth == 'password';
    var pw = '';
    var cancelled = false;
    // Gives the password to dartssh2; asks the user when nothing is saved.
    Future<String?> password() async {
      if (pw.isEmpty && usesPassword && !cancelled && passwordPrompt != null && !stale()) {
        final a = await passwordPrompt!(host, wrong: false);
        if (a == null || a.password.isEmpty) {
          cancelled = true;
        } else {
          pw = _typedPw = a.password;
          _rememberPw = a.remember;
        }
      }
      return pw.isEmpty ? null : pw;
    }

    try {
      // Each stage is written to the terminal (ASCII, see _info) so a stall
      // shows where it happened.
      void onStage(String st) {
        if (stale()) return;
        connectStage = st;
        final msg = switch (st) {
          'tcp' => 'Opening TCP connection to ${host.host}:${host.port} ...',
          'proxy' => 'Connecting through SOCKS5 proxy ${host.proxyHost}:${host.proxyPort} ...',
          'jump' => 'Connecting through the jump host ...',
          'handshake' => 'TCP connected. SSH handshake ...',
          'auth' => 'Server key OK. Logging in as ${host.user} ...',
          _ => null,
        };
        if (msg != null) _info(msg);
        notifyListeners();
      }

      var sec = HostSecret();
      if (!_transient) {
        sec = await Store.i.secretOrEmpty(host.id, timeout: storageTimeout);
        if (stale()) return;
      }
      pw = _typedPw ?? sec.password;
      final link = await openSsh(
        host,
        secret: sec,
        hostKeyPrompt: prompt,
        password: password,
        jumpPasswordPrompt: passwordPrompt,
        keepAlive: Store.i.settings.keepAlive,
        cancel: cancel,
        onStage: onStage,
        onLink: (l) {
          if (stale()) {
            l.close();
          } else {
            _link = l;
          }
        },
      );
      if (stale()) return link.close();
      _link = link;
      _authFails = 0;
      final client = link.client;
      // Logged in: keep a password the user typed if they asked us to, replacing
      // a wrong or missing saved one so the next connect is automatic.
      if (!_transient && _typedPw != null && _rememberPw && _typedPw != sec.password) {
        if (!await Store.i.savePassword(host.id, _typedPw!)) {
          _info('Could not save the password on this device; it will be asked again next time');
        }
      }
      onStage('shell');
      Future<SSHSession> openShell(Map<String, String>? env) => client
          .shell(
              pty: SSHPtyConfig(type: 'xterm-256color', width: terminal.viewWidth, height: terminal.viewHeight),
              environment: env)
          .timeout(shellTimeout, onTimeout: () => throw ConnectTimeout('shell', shellTimeout));
      SSHSession shell;
      try {
        shell = await openShell(host.env.isEmpty ? null : Map.of(host.env));
      } on SSHChannelRequestError catch (e) {
        // most servers only accept LANG/LC_* (sshd AcceptEnv): the session
        // still opens, just without the variables the server refused
        if (host.env.isEmpty || !e.toString().contains('environment')) rethrow;
        if (stale()) {
          link.close();
          return;
        }
        _info('The server did not accept the environment variables (${host.env.keys.join(', ')}); '
            'allow them with AcceptEnv in its sshd_config');
        shell = await openShell(null);
      }
      if (stale()) {
        // closed or reconnected while we were logging in
        shell.close();
        link.close();
        return;
      }
      _shell = shell;
      status = SessStatus.connected;
      _autoTries = 0;
      _prompt = prompt;
      notifyListeners();
      _detectOs(client, gen);
      if (!_transient) Store.i.touchHost(host);
      if (Store.i.settings.logSessions) {
        final lg = await SessionLog.open(host.host);
        if (stale()) {
          lg?.close();
        } else {
          _log = lg;
        }
      }
      const dec = Utf8Decoder(allowMalformed: true);
      final firstOutput = Completer<void>();
      void out(String d) {
        if (stale()) return;
        debugCharsIn += d.length;
        _show(d);
        _log?.write(d);
        if (!firstOutput.isCompleted) firstOutput.complete();
      }

      shell.stdout.cast<List<int>>().transform(dec).listen(out, onError: (_) {});
      shell.stderr.cast<List<int>>().transform(dec).listen(out, onError: (_) {});
      // the shell ended with an exit status (the user typed exit): no
      // automatic reconnect; a dropped connection has none
      shell.done.whenComplete(() => _closed(gen, clean: shell.exitCode != null || shell.exitSignal != null)).ignore();
      link.done.whenComplete(() => _closed(gen, clean: shell.exitCode != null || shell.exitSignal != null)).ignore();
      if (host.forwards.isNotEmpty) forwards.startAuto(client, host.forwards);
      final startup = host.startupCmd.trim();
      if (startup.isNotEmpty) {
        // Wait for the shell's first output (its prompt), so the command shows
        // up after the login banner like a typed one.
        await firstOutput.future.timeout(const Duration(seconds: 3), onTimeout: () {});
        await Future<void>.delayed(const Duration(milliseconds: 150));
        if (!stale() && status == SessStatus.connected) _send('$startup\r');
      }
      final extra = extraCommand.trim();
      if (extra.isNotEmpty) {
        if (startup.isEmpty) {
          await firstOutput.future.timeout(const Duration(seconds: 3), onTimeout: () {});
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
        if (!stale() && status == SessStatus.connected) _send('$extra\r');
      }
    } catch (e) {
      if (stale() || e is ConnectCancelled) return;
      _link?.close();
      _link = null;
      final (key, arg) = _explain(e);
      // Wrong (or missing) password: ask again and retry with what the user
      // types. Each retry needs a new answer, so there is no silent loop, and
      // Cancel ends it with the normal error.
      if (key == 'errAuth' && usesPassword && !cancelled && passwordPrompt != null) {
        _authFails++;
        _info('\x1b[31mWrong password: the server rejected it (attempt $_authFails)\x1b[0m');
        final a = await passwordPrompt!(host, wrong: true);
        if (stale()) return;
        if (a != null && a.password.isNotEmpty) {
          _typedPw = a.password;
          _rememberPw = a.remember;
          return connect(prompt);
        }
      }
      _fail(e);
    }
  }

  /// Ends a connect attempt with [e]: failed state, readable reason, hint and
  /// raw details for the error card.
  void _fail(Object e) {
    final (key, arg) = _explain(e);
    if (e is ConnectTimeout) connectStage = e.stage;
    status = SessStatus.failed;
    errorKey = key;
    errorArg = arg;
    errorDetails = '$e';
    failure = classifyNetError(e is JumpHostError ? e.cause : e);
    error = key == null ? arg : S.current.f(key, {'msg': arg ?? ''});
    // an automatic reconnect that hit a network problem keeps trying
    if (_autoTries > 0 && failure != null) _scheduleAuto();
    _info('');
    terminal.write('\x1b[31m✕ Connection failed\x1b[0m \x1b[90m(at ${connectStage ?? '?'}: $e)\x1b[0m\r\n');
    notifyListeners();
  }

  /// Test hook: fails the session with [e] as if connecting had thrown it.
  @visibleForTesting
  void debugFail(Object e) => _fail(e);

  Future<void> _detectOs(SSHClient client, int gen) async {
    if (osId != null) return;
    try {
      // no timeout timer: the exec ends with the connection at the latest
      final r = await client.run('. /etc/os-release 2>/dev/null; echo "\${ID:-unknown}"');
      if (gen != _gen) return;
      final id = utf8.decode(r, allowMalformed: true).trim().split('\n').last.trim().toLowerCase();
      if (id.isNotEmpty && RegExp(r'^[a-z0-9._-]+$').hasMatch(id)) {
        osId = id;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// The password to type for the "insert password" key: the one typed in this
  /// session, else the saved one ('' when none).
  Future<String> savedPassword() async {
    if (_typedPw != null && _typedPw!.isNotEmpty) return _typedPw!;
    if (_transient) return '';
    return (await Store.i.secretOrEmpty(host.id, timeout: storageTimeout)).password;
  }

  /// Redraws everything that shows this session (e.g. after its server's
  /// own theme / font changed).
  void refreshView() => notifyListeners();

  /// Types [text] into the shell as if the user typed it (not tracked for
  /// suggestions or history: used for passwords).
  void sendRaw(String text) => _send(text);

  // ---- auto-reconnect: a dropped session (network change, server restart)
  // tries again by itself with growing pauses, until it works or the user
  // closes it. Wrong password / host key problems are never retried.
  HostKeyPrompt? _prompt;
  int _autoTries = 0;
  Timer? _autoTimer;

  /// Seconds until the next automatic reconnect (null when none is planned).
  int? autoReconnectIn;

  void _scheduleAuto() {
    final p = _prompt;
    if (p == null || !Store.i.settings.autoReconnect || _autoTries >= 12) return;
    final wait = autoReconnectDelay(_autoTries);
    _autoTries++;
    autoReconnectIn = wait;
    _info('Reconnecting in $wait s (attempt $_autoTries) ...');
    _autoTimer?.cancel();
    _autoTimer = Timer(Duration(seconds: wait), () {
      autoReconnectIn = null;
      if (status == SessStatus.closed || status == SessStatus.failed) reconnect(p);
    });
    notifyListeners();
  }

  /// Seconds to wait before automatic reconnect number [tries] + 1.
  static int autoReconnectDelay(int tries) => const [2, 3, 5, 10, 15, 30][tries.clamp(0, 5)];

  /// Automatic reconnects tried since the last good connection.
  int get autoTries => _autoTries;

  /// Tests: pretend a connection was made with [prompt] (arms auto-reconnect).
  @visibleForTesting
  void debugConnected(HostKeyPrompt prompt) {
    _prompt = prompt;
    _autoTries = 0;
    status = SessStatus.connected;
    notifyListeners();
  }

  /// Tests: the connection ended; [clean] = the shell exited (typed exit).
  @visibleForTesting
  void debugDropped({bool clean = false}) => _closed(_gen, clean: clean);

  /// Tests: a reconnect attempt failed with [e].
  @visibleForTesting
  void debugAutoFail(Object e) => _fail(e);

  void _cancelAuto() {
    _autoTimer?.cancel();
    _autoTimer = null;
    autoReconnectIn = null;
  }

  /// Stores a Quick connect host like one added by hand (label = its address)
  /// and, when the user typed it in the form or ticked "Remember password",
  /// its password under the usual pw_<id> key. Afterwards this is a normal
  /// session of a saved host.
  Future<void> saveHost() async {
    if (!_transient) return;
    if (host.label.trim().isEmpty) host.label = host.host;
    host.lastUsed = DateTime.now().toIso8601String();
    final pw = _rememberPw ? (_typedPw ?? '') : '';
    _transient = false;
    await Store.i.upsertHost(host, HostSecret(password: pw));
    notifyListeners();
  }

  /// Test hook: puts the session in [st] as if the connection got there.
  @visibleForTesting
  void debugSetStatus(SessStatus st) {
    status = st;
    notifyListeners();
  }

  /// After the user edited this server (from the failed-connect card), takes
  /// the saved version so Retry uses the new address / port / login.
  void useEditedHost() {
    for (final h in Store.i.hosts) {
      if (h.id == host.id) host = h;
    }
    notifyListeners();
  }

  /// Hint key for the last error (what to check), or null.
  String? get errorHint => status == SessStatus.failed ? errorHintKey(errorKey) : null;

  /// [error] in the language of [s] (falls back to the stored text).
  String? errorIn(S s) => errorKey == null ? error : s.f(errorKey!, {'msg': errorArg ?? ''});

  void _endConnection() {
    forwards.stopAll();
    _log?.close();
    _log = null;
  }

  void _closed(int gen, {bool clean = false}) {
    if (gen != _gen) return;
    if (status == SessStatus.closed || status == SessStatus.failed) return;
    _endConnection();
    status = SessStatus.closed;
    _info('\r\n[connection closed]');
    // plan the automatic reconnect before telling listeners, so nobody sees
    // a closed session without it (the Android keep-alive service would stop
    // and could not start again from the background)
    if (!clean) _scheduleAuto();
    notifyListeners();
  }

  static (String?, String?) explainError(Object e) => _explain(e);

  /// Localization key (null for free text) and argument for a connect error.
  static (String?, String?) _explain(Object e) {
    if (e is JumpHostError) {
      final j = e.jump;
      if (j == null) return ('errJumpMissing', null);
      final (k, a) = _explain(e.cause);
      final why = k == null ? (a ?? '') : S.current.f(k, {'msg': a ?? ''});
      return ('errJump', '${j.name}: $why');
    }
    // The transport closing early (host key rejected, network drop) surfaces as an
    // auth abort; explain the real cause instead of blaming the password.
    if (e is ConnectTimeout) {
      return (
        switch (e.stage) {
          'handshake' => 'errHandshakeTimeout',
          'auth' => 'errAuthTimeout',
          'shell' => 'errShellTimeout',
          _ => 'errTimeout',
        },
        null
      );
    }
    if (e is SSHAuthAbortError) {
      final r = e.reason;
      if (r is SSHHostkeyError || r is SSHHandshakeError) return _explain(r!);
      if (r is SSHSocketError) return ('errAuthDropped', null);
      if (e.message.contains('timed out')) return ('errTimeout', null);
    }
    if (e is Socks5Error) {
      final f = classifyNetError(e);
      if (f == null) return ('errProxy', e.message);
      // the proxy reached out to the server for us and reported why it failed
      final (k, _) = _netKey(f);
      return ('errProxy', S.current[k]);
    }
    if (e is SSHAuthFailError || e is SSHAuthAbortError) return ('errAuth', null);
    if (e is SSHHostkeyError) return ('errHostKey', null);
    if (e is SSHHandshakeError) return ('errHandshake', null);
    if (e is SSHKeyDecryptError) return ('errKeyPass', null);
    if (e is SSHKeyDecodeError) return ('invalidKey', null);
    final f = classifyNetError(e);
    if (f != null) return _netKey(f);
    return (null, e.toString());
  }

  static (String, String?) _netKey(NetFailure f) => switch (f) {
        NetFailure.dns => ('errNotFound', null),
        NetFailure.refused => ('errRefused', null),
        NetFailure.timeout => ('errTimeout', null),
        NetFailure.unreachable => ('errUnreachable', null),
      };

  // ---- input
  void _onOutput(String data) {
    if (ctrl && data.length == 1) {
      final c = data.toUpperCase().codeUnitAt(0);
      if (c >= 64 && c <= 95) {
        data = String.fromCharCode(c - 64);
      } else if (data == ' ') {
        data = '\x00';
      }
      ctrl = false;
      notifyListeners();
    }
    if (alt) {
      data = '\x1b$data';
      alt = false;
      notifyListeners();
    }
    _track(data);
    _send(data);
    // broadcast typing: the same keys go to every other open session
    final all = Sessions.i;
    if (all.broadcast && all.list.contains(this)) {
      for (final o in all.list) {
        if (!identical(o, this) && o.status == SessStatus.connected) o._send(data);
      }
    }
  }

  /// Shell output onto the terminal.
  void _show(String d) {
    terminal.write(d);
    // xterm 4.0.0 leaves rows misnumbered after ESC[3J (`clear`), which
    // breaks selection; the sequence may arrive split over chunks, so check
    // every time (O(1) when nothing is wrong)
    fixLineIndexes(terminal.buffer);
  }

  /// Tests: shell output as if it came from the server.
  @visibleForTesting
  void debugOutput(String d) => _show(d);

  /// Tests: characters received from the shell so far.
  @visibleForTesting
  int debugCharsIn = 0;

  /// Tests: sees every write to the shell (also when there is none).
  @visibleForTesting
  void Function(String data)? debugOnSend;

  void _send(String data) {
    debugOnSend?.call(data);
    final s = _shell;
    if (s == null || status != SessStatus.connected) return;
    s.write(Uint8List.fromList(utf8.encode(data)));
  }

  /// Special key from the key bar.
  void key(TerminalKey k) {
    final c = ctrl, a = alt;
    ctrl = false;
    alt = false;
    line = null;
    terminal.keyInput(k, ctrl: c, alt: a);
    notifyListeners();
  }

  /// Plain text from the key bar or paste.
  void text(String t) => terminal.textInput(t);

  /// Runs a full command line (snippets, history, suggestions).
  void run(String cmd, {bool enter = true}) {
    _send('\x15$cmd${enter ? '\r' : ''}');
    if (enter) {
      _remember(cmd, keep: true);
      line = '';
    } else {
      line = cmd;
    }
    notifyListeners();
  }

  void _remember(String cmd, {bool keep = false}) {
    final c = cmd.trim();
    if (c.isEmpty) return;
    if (keep) Store.i.addHistory(c);
    typed.remove(c);
    typed.insert(0, c);
    if (typed.length > 300) typed.removeLast();
  }

  bool _echoed(String l) {
    final t = l.trim();
    if (t.isEmpty) return false;
    final b = terminal.buffer;
    final y = b.absoluteCursorY;
    final sb = StringBuffer();
    for (var i = math.max(0, y - 4); i <= y && i < b.lines.length; i++) {
      sb.write(b.lines[i].getText());
    }
    String bare(String x) => x.replaceAll(RegExp(r'\s'), '');
    return bare(sb.toString()).contains(bare(t));
  }

  void _track(String d) {
    final before = line;
    if (d == '\r') {
      // Only keep lines the server echoed back, so passwords typed at a
      // prompt (no echo) never land in the saved history.
      if (line != null) _remember(line!, keep: _echoed(line!));
      line = '';
    } else if (d == '\x7f' || d == '\b') {
      if (line != null && line!.isNotEmpty) line = line!.substring(0, line!.length - 1);
    } else if (d == '\x03' || d == '\x15' || d == '\x04') {
      line = '';
    } else if (d.contains('\r')) {
      line = '';
    } else if (d.codeUnits.any((c) => c < 32)) {
      line = null;
    } else if (line != null) {
      line = line! + d;
    }
    if (before != line) notifyListeners();
  }

  void toggleCtrl() {
    ctrl = !ctrl;
    notifyListeners();
  }

  void toggleAlt() {
    alt = !alt;
    notifyListeners();
  }

  /// Runs [cmd] on the server in a separate channel (not in the terminal) and
  /// returns its output. Null when not connected.
  Future<String?> exec(String cmd) async {
    final c = _client;
    if (c == null || status != SessStatus.connected) return null;
    final r = await c.run(cmd, stderr: true).timeout(const Duration(seconds: 20));
    return utf8.decode(r, allowMalformed: true);
  }

  /// Adds [publicLine] to the server's ~/.ssh/authorized_keys (once).
  /// Returns true when it was added, false when it was already there.
  /// Throws when the command failed.
  Future<bool> installPublicKey(String publicLine) async {
    final out = await exec(installKeyCommand(publicLine));
    if (out == null) throw StateError('not connected');
    if (out.contains('MTERM_KEY_ADDED')) return true;
    if (out.contains('MTERM_KEY_EXISTS')) return false;
    throw StateError(out.trim());
  }

  /// Starts / stops one forwarding rule of this host on the live connection.
  Future<bool> startForward(ForwardRule r) async {
    final c = _client;
    if (c == null || status != SessStatus.connected) return false;
    return forwards.start(c, r);
  }

  /// The connection, for SFTP on the same login (null when not connected).
  SSHClient? get client => status == SessStatus.connected ? _client : null;

  Future<void> reconnect(HostKeyPrompt prompt) async {
    _autoTimer?.cancel();
    _autoTimer = null;
    autoReconnectIn = null;
    _cancel?.cancel();
    _gen++; // the old connection's close events must not mark the new one closed
    _endConnection();
    _shell?.close();
    _link?.close();
    _shell = null;
    _link = null;
    terminal.write('\r\n');
    await connect(prompt);
  }

  void close() {
    _cancelAuto();
    _autoTries = 99; // a closed session never reconnects by itself
    _cancel?.cancel();
    _gen++;
    _endConnection();
    _shell?.close();
    _link?.close();
    _shell = null;
    _link = null;
    if (status == SessStatus.closed) return;
    status = SessStatus.closed;
    notifyListeners();
  }
}

/// All open sessions, so the user can jump between servers like in Termius.
class Sessions extends ChangeNotifier {
  Sessions._();
  static final Sessions i = Sessions._();
  final List<TermSession> list = [];

  /// Broadcast typing: keys typed in one terminal go to all open sessions.
  bool broadcast = false;

  void setBroadcast(bool on) {
    broadcast = on;
    notifyListeners();
  }

  TermSession open(Host h, {bool transient = false, String? password}) {
    final s = TermSession(h, transient: transient, password: password);
    s.addListener(notifyListeners);
    list.add(s);
    notifyListeners();
    return s;
  }

  void close(TermSession s) {
    s.close();
    s.removeListener(notifyListeners);
    list.remove(s);
    if (list.length < 2) broadcast = false;
    notifyListeners();
  }
}

/// Readable text for a connection error, in [s]'s language.
String describeError(Object e, S s) {
  final (k, a) = TermSession.explainError(e);
  return k == null ? (a ?? '$e') : s.f(k, {'msg': a ?? ''});
}
