// Connect timeouts, cancellation and readable network error classes.
//
// A wrong IP or port must never leave the app on "connecting…": every step of
// opening a connection (DNS + TCP connect, SOCKS5 proxy, jump host tunnel, SSH
// version exchange + key exchange) shares one deadline, and the caller can
// cancel at any time (the user closed the session).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'socks5.dart';

/// Budget for reaching a server: TCP connect plus the SSH handshake. Time the
/// user spends answering a prompt (new host key, password) is not counted.
const connectTimeout = Duration(seconds: 12);

/// Budget for logging in after the server key was accepted (the server checks
/// the password / key; slow PAM or an overloaded server can stall here).
/// Time in the password dialog is not counted.
const loginTimeout = Duration(seconds: 20);

/// Budget for reading the saved login from the device keystore. Android's
/// keystore can stall; then the password is asked instead of hanging.
const storageTimeout = Duration(seconds: 6);

/// Budget for opening the terminal (shell channel) after login.
const shellTimeout = Duration(seconds: 15);

/// Opening the connection took longer than [connectTimeout].
/// [stage]: 'tcp' (no answer at all), 'proxy', 'jump' (the jump host could not
/// open the tunnel in time), 'handshake' (the port answered but no SSH server
/// spoke), 'auth' (the server key was fine but login never finished) or
/// 'shell' (logged in, but the terminal channel did not open).
class ConnectTimeout implements Exception {
  ConnectTimeout(this.stage, [this.after = connectTimeout]);
  final String stage;
  final Duration after;
  @override
  String toString() => 'Connection timed out after ${after.inSeconds} s ($stage)';
}

/// The user gave up (closed the session) while connecting.
class ConnectCancelled implements Exception {
  @override
  String toString() => 'Connection cancelled';
}

/// Lets a caller abort a connect in progress: pending sockets are dropped and
/// the connect future fails with [ConnectCancelled].
class ConnectCancel {
  bool _cancelled = false;
  final List<void Function()> _hooks = [];
  bool get cancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final h in List.of(_hooks)) {
      try {
        h();
      } catch (_) {}
    }
    _hooks.clear();
  }

  /// Runs [fn] on cancel (at once when already cancelled). Returns a remover.
  void Function() onCancel(void Function() fn) {
    if (_cancelled) {
      fn();
      return () {};
    }
    _hooks.add(fn);
    return () => _hooks.remove(fn);
  }

  void check() {
    if (_cancelled) throw ConnectCancelled();
  }
}

/// What kind of network failure an error is (null: not a network failure, e.g.
/// a wrong password, or not recognised).
enum NetFailure {
  /// Name lookup failed or the address is invalid.
  dns,

  /// The host answered but nothing listens on the port (wrong port, sshd off).
  refused,

  /// No answer in time (wrong IP, server off, firewall drops the port).
  timeout,

  /// No route to the host or its network.
  unreachable,
}

// errno values per OS family. They overlap between OSes (61 is ECONNREFUSED on
// macOS but ENODATA on Linux), so each OS has its own table.
const _codes = <String, Map<NetFailure, Set<int>>>{
  'linux': {
    NetFailure.refused: {111},
    NetFailure.timeout: {110},
    NetFailure.unreachable: {113, 101, 100, 112},
    NetFailure.dns: {99}, // EADDRNOTAVAIL (e.g. connecting to 0.0.0.0)
  },
  'windows': {
    NetFailure.refused: {10061},
    NetFailure.timeout: {10060},
    NetFailure.unreachable: {10065, 10051, 10050},
    NetFailure.dns: {11001, 11002, 11003, 11004, 10049},
  },
  'macos': {
    NetFailure.refused: {61},
    NetFailure.timeout: {60},
    NetFailure.unreachable: {65, 51, 50, 64},
    NetFailure.dns: {49},
  },
};

String _family(String os) => switch (os) {
      'android' || 'linux' || 'fuchsia' => 'linux',
      'ios' || 'macos' => 'macos',
      'windows' => 'windows',
      _ => 'linux',
    };

/// Sorts a connect error into a [NetFailure]. [os] is Platform.operatingSystem
/// (tests pass another one to check each platform's codes).
NetFailure? classifyNetError(Object e, {String? os}) {
  if (e is ConnectTimeout) return NetFailure.timeout;
  if (e is TimeoutException) return NetFailure.timeout;
  if (e is ArgumentError || e is FormatException) return NetFailure.dns; // bad address text
  if (e is Socks5Error) {
    return switch (e.code) {
      5 => NetFailure.refused,
      3 || 4 => NetFailure.unreachable,
      6 => NetFailure.timeout,
      _ => null,
    };
  }
  if (e is SSHChannelOpenError) return _byText(e.description);
  if (e is SocketException) {
    final msg = e.message;
    // Lookup failures look the same on every OS ("Failed host lookup: 'x'"),
    // whatever errno the resolver used.
    if (msg.contains('host lookup') || msg.contains('Failed host')) return NetFailure.dns;
    final code = e.osError?.errorCode;
    if (code != null) {
      final table = _codes[_family(os ?? Platform.operatingSystem)]!;
      for (final kv in table.entries) {
        if (kv.value.contains(code)) return kv.key;
      }
    }
    return _byText('$msg ${e.osError?.message ?? ''}');
  }
  return null;
}

NetFailure? _byText(String t) {
  final m = t.toLowerCase();
  if (m.contains('refused')) return NetFailure.refused;
  if (m.contains('timed out') || m.contains('timeout')) return NetFailure.timeout;
  if (m.contains('unreachable') || m.contains('no route')) return NetFailure.unreachable;
  if (m.contains('lookup') || m.contains('not known') || m.contains('nodename') || m.contains('no such host') ||
      m.contains('name or service') || m.contains('no address associated')) {
    return NetFailure.dns;
  }
  return null;
}

/// Opens a TCP connection to [host]:[port] before [deadline]; [cancel] aborts
/// it. Times out with [ConnectTimeout] ('tcp').
Future<SSHSocket> tcpConnect(String host, int port, {required DateTime deadline, ConnectCancel? cancel}) async {
  cancel?.check();
  final left = deadline.difference(DateTime.now());
  if (left <= Duration.zero) throw ConnectTimeout('tcp');
  ConnectionTask<Socket>? task;
  var done = false;
  final remove = cancel?.onCancel(() => task?.cancel());
  try {
    // startConnect resolves the name first; a late task (after a timeout or
    // cancel) is dropped as soon as it shows up.
    final start = Socket.startConnect(host, port);
    start.then((t) {
      task = t;
      if (done || (cancel?.cancelled ?? false)) t.cancel();
    }, onError: (_) {});
    final s = await start
        .then((t) => t.socket)
        .timeout(left, onTimeout: () => throw ConnectTimeout('tcp'));
    if (cancel?.cancelled ?? false) {
      s.destroy();
      throw ConnectCancelled();
    }
    return _TcpSocket(s);
  } on SocketException {
    if (cancel?.cancelled ?? false) throw ConnectCancelled();
    rethrow;
  } finally {
    done = true;
    remove?.call();
  }
}

class _TcpSocket implements SSHSocket {
  _TcpSocket(this._s);
  final Socket _s;
  @override
  Stream<Uint8List> get stream => _s;
  @override
  StreamSink<List<int>> get sink => _s;
  @override
  Future<void> get done => _s.done;
  @override
  Future<void> close() => _s.close();
  @override
  void destroy() => _s.destroy();
  @override
  Future<void> flush() => _s.flush();
  @override
  String toString() => 'TcpSocket(${_s.remoteAddress.host}:${_s.remotePort})';
}

/// Hint key (what to check) for a connect error key, null when none applies.
String? errorHintKey(String? key) => switch (key) {
      'errNotFound' => 'errNotFoundHint',
      'errRefused' => 'errRefusedHint',
      'errTimeout' => 'errTimeoutHint',
      'errHandshakeTimeout' => 'errHandshakeTimeoutHint',
      'errAuthTimeout' => 'errAuthTimeoutHint',
      'errShellTimeout' => 'errAuthTimeoutHint',
      'errUnreachable' => 'errUnreachableHint',
      null => 'errOtherHint',
      _ => null,
    };

/// Localization key naming a connect stage, for "Stopped at: …".
String stageKey(String stage) => switch (stage) {
      'storage' => 'stageStorage',
      'tcp' => 'stageTcp',
      'proxy' => 'stageProxy',
      'jump' => 'stageJump',
      'handshake' => 'stageHandshake',
      'auth' => 'stageAuth',
      'shell' => 'stageShell',
      _ => 'stageTcp',
    };
