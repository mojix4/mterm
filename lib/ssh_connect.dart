// One place that opens authenticated SSH connections, shared by the terminal
// (TermSession), the file manager (SFTP) and jump hosts.
import 'dart:async';

import 'package:dartssh2/dartssh2.dart';

import 'connect_errors.dart';
import 'models.dart';
import 'socks5.dart';
import 'store.dart';

/// Asks the user whether to trust a server key. [old] is set when the key changed.
typedef HostKeyPrompt = Future<bool> Function(String type, String fingerprint, String? old);

/// What the user typed in the password dialog.
class PasswordAnswer {
  const PasswordAnswer(this.password, {this.remember = true});
  final String password;
  final bool remember;
}

/// Asks the user for [host]'s password. [wrong] is true after a failed login.
/// Returns null when the user cancels.
typedef PasswordPrompt = Future<PasswordAnswer?> Function(Host host, {bool wrong});

/// An authenticated connection, plus the jump host connection it runs through.
class SshLink {
  SshLink(this.client, [this.via]);
  final SSHClient client;
  final SshLink? via;

  void close() {
    client.close();
    via?.close();
  }

  /// Completes when this connection (or the jump host under it) ends.
  Future<void> get done => Future.any([client.done, if (via != null) via!.done]);
}

/// The jump host could not be reached or logged in to; [cause] says why.
class JumpHostError implements Exception {
  JumpHostError(this.jump, this.cause);
  final Host? jump; // null: the saved jump host no longer exists
  final Object cause;
  @override
  String toString() => 'jump host ${jump?.name ?? '?'}: $cause';
}

/// Checks a server key against the saved known hosts (trust on first use).
Future<bool> Function(String, List<int>) hostKeyVerifier(Host host, HostKeyPrompt prompt) => (type, fp) async {
      final hex = fp.map((b) => b.toRadixString(16).padLeft(2, '0')).join(':');
      final known = Store.i.knownFingerprint(host.host, host.port);
      if (known == hex) return true;
      final ok = await prompt(type, hex, known);
      if (ok) await Store.i.trust(host.host, host.port, hex);
      return ok;
    };

/// Opens an authenticated connection to [host]: directly, or through its jump
/// host when [Host.jumpHostId] is set (the jump host uses its own saved login,
/// and asks with [jumpPasswordPrompt] when it has no saved password).
///
/// [onLink] gets the connection before authentication finishes, so the caller
/// can close it if the user gives up meanwhile. [cancel] aborts a connect in
/// progress. Reaching the server (TCP, proxy, jump tunnel, SSH handshake) must
/// finish within [timeout], else it fails with [ConnectTimeout]; time spent in
/// the host key / password prompts does not count.
Future<SshLink> openSsh(
  Host host, {
  required HostSecret secret,
  required HostKeyPrompt hostKeyPrompt,
  Future<String?> Function()? password,
  PasswordPrompt? jumpPasswordPrompt,
  int keepAlive = 0,
  void Function(SshLink link)? onLink,
  int depth = 0,
  ConnectCancel? cancel,
  Duration timeout = connectTimeout,
  Duration authTimeout = loginTimeout,
  void Function(String stage)? onStage,
}) async {
  cancel?.check();
  final deadline = DateTime.now().add(timeout);
  Duration left() {
    final d = deadline.difference(DateTime.now());
    return d < const Duration(seconds: 1) ? const Duration(seconds: 1) : d;
  }

  List<SSHKeyPair>? ids;
  if (host.auth == 'key' && secret.privateKey.trim().isNotEmpty) {
    ids = SSHKeyPair.fromPem(secret.privateKey.trim(), secret.passphrase.isEmpty ? null : secret.passphrase);
  }
  SshLink? via;
  SSHSocket socket;
  final jumpId = host.jumpHostId;
  if (jumpId != null && jumpId.isNotEmpty && jumpId != host.id) {
    Host? jump;
    for (final h in Store.i.hosts) {
      if (h.id == jumpId) jump = h;
    }
    if (jump == null) throw JumpHostError(null, 'not found');
    if (depth >= 3) throw JumpHostError(jump, 'too many jump hosts');
    stage(onStage, 'jump');
    try {
      via = await openSavedHost(jump,
          hostKeyPrompt: hostKeyPrompt,
          passwordPrompt: jumpPasswordPrompt,
          keepAlive: keepAlive,
          depth: depth + 1,
          cancel: cancel,
          timeout: timeout);
      cancel?.check();
      final v = via;
      final remove = cancel?.onCancel(v.close);
      try {
        // the jump host opens the TCP connection to the target: same budget
        socket = await v.client
            .forwardLocal(host.host, host.port)
            .timeout(timeout, onTimeout: () => throw ConnectTimeout('jump'));
      } finally {
        remove?.call();
      }
      cancel?.check();
    } catch (e) {
      via?.close();
      if (e is JumpHostError || e is ConnectCancelled) rethrow;
      if (cancel?.cancelled ?? false) throw ConnectCancelled();
      throw JumpHostError(jump, e);
    }
  } else if (host.hasProxy) {
    // the jump host (above) uses its own proxy setting; a direct connection
    // goes through this host's SOCKS5 proxy
    stage(onStage, 'proxy');
    try {
      socket = await connectSocks5(host.proxyHost.trim(), host.proxyPort, host.host, host.port,
          user: host.proxyUser, password: secret.proxyPassword, timeout: left());
    } on TimeoutException {
      throw ConnectTimeout('proxy', timeout);
    }
    if (cancel?.cancelled ?? false) {
      socket.destroy();
      throw ConnectCancelled();
    }
  } else {
    stage(onStage, 'tcp');
    socket = await tcpConnect(host.host, host.port, deadline: deadline, cancel: cancel);
  }
  // Stage watchdog. handshake: the server must start the key exchange (we get
  // its host key) before the deadline; a port that accepts TCP but is not an
  // SSH server (wrong port, HTTP, a tarpit) would otherwise hang. auth: once
  // the server key is accepted, logging in must finish within [authTimeout] of
  // our own waiting; time spent in the host key / password dialogs is paused.
  stage(onStage, 'handshake');
  var current = 'handshake';
  final watchdog = Completer<void>();
  final active = Stopwatch()..start();
  var budget = left();
  var paused = 0;
  void enter(String st, Duration b) {
    if (current == st) return;
    current = st;
    budget = b;
    active
      ..reset()
      ..start();
    stage(onStage, st);
  }

  Future<T> userWait<T>(Future<T> Function() f) async {
    paused++;
    active.stop();
    try {
      return await f();
    } finally {
      if (--paused == 0) active.start();
    }
  }

  final verify = hostKeyVerifier(host, hostKeyPrompt);
  final client = SSHClient(
    socket,
    username: host.user,
    identities: ids,
    keepAliveInterval: keepAlive > 0 ? Duration(seconds: keepAlive) : null,
    onPasswordRequest: password == null
        ? null
        : () {
            enter('auth', authTimeout);
            return userWait(password);
          },
    onUserInfoRequest: (req) async {
      enter('auth', authTimeout);
      final p = await userWait(() async => password?.call());
      return p == null ? null : req.prompts.map((_) => p).toList();
    },
    onVerifyHostKey: (type, fp) async {
      final ok = await userWait(() => verify(type, fp));
      enter('auth', authTimeout);
      return ok;
    },
  );
  final link = SshLink(client, via);
  onLink?.call(link);
  final timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
    if (paused > 0 || watchdog.isCompleted) return;
    if (active.elapsed > budget) watchdog.completeError(ConnectTimeout(current, current == 'auth' ? authTimeout : timeout));
  });
  final remove = cancel?.onCancel(() {
    if (!watchdog.isCompleted) watchdog.completeError(ConnectCancelled());
  });
  try {
    await Future.any([client.authenticated, watchdog.future]);
  } catch (_) {
    link.close();
    if (cancel?.cancelled ?? false) throw ConnectCancelled();
    rethrow;
  } finally {
    timer.cancel();
    remove?.call();
  }
  return link;
}

/// Reports a connect stage (tcp, proxy, jump, handshake, auth) to [cb].
void stage(void Function(String)? cb, String st) {
  try {
    cb?.call(st);
  } catch (_) {}
}

/// Connects to a saved host with its stored login. Asks for the password with
/// [passwordPrompt] when none is saved or the saved one is rejected (up to 3
/// tries) and remembers it like the terminal does.
Future<SshLink> openSavedHost(
  Host host, {
  required HostKeyPrompt hostKeyPrompt,
  PasswordPrompt? passwordPrompt,
  int keepAlive = 0,
  int depth = 0,
  ConnectCancel? cancel,
  Duration timeout = connectTimeout,
  void Function(String stage)? onStage,
}) async {
  stage(onStage, 'storage');
  final sec = await Store.i.secretOrEmpty(host.id);
  var pw = sec.password;
  var remember = false;
  var typed = false;
  var cancelled = false;
  var wrong = false;
  for (var attempt = 0;; attempt++) {
    Future<String?> password() async {
      if ((pw.isEmpty || wrong) && host.auth == 'password' && passwordPrompt != null && !cancelled) {
        final a = await passwordPrompt(host, wrong: wrong);
        wrong = false;
        if (a == null || a.password.isEmpty) {
          cancelled = true;
          return null;
        }
        pw = a.password;
        remember = a.remember;
        typed = true;
      }
      return pw.isEmpty ? null : pw;
    }

    try {
      final link = await openSsh(host,
          secret: sec,
          hostKeyPrompt: hostKeyPrompt,
          password: password,
          jumpPasswordPrompt: passwordPrompt,
          keepAlive: keepAlive,
          depth: depth,
          cancel: cancel,
          timeout: timeout,
          onStage: onStage);
      if (typed && remember && pw != sec.password) await Store.i.savePassword(host.id, pw);
      return link;
    } on SSHAuthFailError {
      if (host.auth != 'password' || passwordPrompt == null || cancelled || attempt >= 2) rethrow;
      wrong = true;
    }
  }
}
