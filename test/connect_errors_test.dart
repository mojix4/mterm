// Connect timeouts and readable network errors: classification of
// SocketException codes on Linux/Android, Windows and macOS/iOS, timeouts and
// lookup failures; real connects to a closed local port (refused), an
// unroutable address (timeout), a port that accepts TCP but never speaks SSH
// (handshake timeout) and cancelling a connect in progress.
import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/connect_errors.dart';
import 'package:mterm/l10n.dart';
import 'package:mterm/models.dart';
import 'package:mterm/session.dart';
import 'package:mterm/socks5.dart';
import 'package:mterm/ssh_connect.dart';
import 'package:mterm/store.dart';

import 'support.dart';

SocketException sock(String msg, int code, [String os = '']) =>
    SocketException(msg, osError: OSError(os.isEmpty ? msg : os, code), address: InternetAddress('10.0.0.1'), port: 22);

Future<bool> _trust(String t, String f, String? o) async => true;

/// A local port nothing listens on.
Future<int> closedPort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(installMocks);
  setUp(freshStore);

  group('classifyNetError', () {
    test('Linux / Android errno', () {
      expect(classifyNetError(sock('Connection refused', 111), os: 'linux'), NetFailure.refused);
      expect(classifyNetError(sock('Connection refused', 111), os: 'android'), NetFailure.refused);
      expect(classifyNetError(sock('Connection timed out', 110), os: 'linux'), NetFailure.timeout);
      expect(classifyNetError(sock('No route to host', 113), os: 'android'), NetFailure.unreachable);
      expect(classifyNetError(sock('Network is unreachable', 101), os: 'linux'), NetFailure.unreachable);
      expect(classifyNetError(sock('Cannot assign requested address', 99), os: 'linux'), NetFailure.dns);
    });

    test('Windows WSA codes', () {
      expect(
          classifyNetError(
              sock('', 10061, 'No connection could be made because the target machine actively refused it.'),
              os: 'windows'),
          NetFailure.refused);
      expect(
          classifyNetError(
              sock('', 10060,
                  'A connection attempt failed because the connected party did not properly respond after a period of time'),
              os: 'windows'),
          NetFailure.timeout);
      expect(classifyNetError(sock('', 10065, 'A socket operation was attempted to an unreachable host.'), os: 'windows'),
          NetFailure.unreachable);
      expect(classifyNetError(sock('', 10051, 'A socket operation was attempted to an unreachable network.'), os: 'windows'),
          NetFailure.unreachable);
      expect(classifyNetError(sock('', 11001, 'No such host is known.'), os: 'windows'), NetFailure.dns);
      expect(classifyNetError(sock('', 10049, 'The requested address is not valid in its context.'), os: 'windows'),
          NetFailure.dns);
    });

    test('macOS / iOS errno (same numbers mean other things on Linux)', () {
      expect(classifyNetError(sock('Connection refused', 61), os: 'macos'), NetFailure.refused);
      expect(classifyNetError(sock('Connection refused', 61), os: 'ios'), NetFailure.refused);
      expect(classifyNetError(sock('Operation timed out', 60), os: 'macos'), NetFailure.timeout);
      expect(classifyNetError(sock('No route to host', 65), os: 'ios'), NetFailure.unreachable);
      expect(classifyNetError(sock('Network is unreachable', 51), os: 'macos'), NetFailure.unreachable);
      // errno 61 on Linux is ENODATA, not "refused": the text decides there
      expect(classifyNetError(sock('No data available', 61), os: 'linux'), isNull);
    });

    test('lookup failures on every OS', () {
      final linux = SocketException("Failed host lookup: 'nope.invalid'",
          osError: const OSError('No address associated with hostname', 7));
      final mac = SocketException("Failed host lookup: 'nope.invalid'",
          osError: const OSError('nodename nor servname provided, or not known', 8));
      final win = SocketException("Failed host lookup: 'nope.invalid'", osError: const OSError('No such host is known.', 11001));
      for (final os in ['linux', 'android', 'macos', 'ios', 'windows']) {
        expect(classifyNetError(linux, os: os), NetFailure.dns, reason: os);
        expect(classifyNetError(mac, os: os), NetFailure.dns, reason: os);
        expect(classifyNetError(win, os: os), NetFailure.dns, reason: os);
      }
    });

    test('timeouts, Dart connect timeout without errno, SOCKS5 replies, jump tunnel', () {
      expect(classifyNetError(ConnectTimeout('tcp')), NetFailure.timeout);
      expect(classifyNetError(TimeoutException('x')), NetFailure.timeout);
      expect(classifyNetError(const SocketException('Connection timed out, host: 10.255.255.1, port: 22')),
          NetFailure.timeout);
      expect(classifyNetError(Socks5Error('connection refused by destination host', code: 5)), NetFailure.refused);
      expect(classifyNetError(Socks5Error('host unreachable', code: 4)), NetFailure.unreachable);
      expect(classifyNetError(Socks5Error('TTL expired', code: 6)), NetFailure.timeout);
      expect(classifyNetError(Socks5Error('username or password rejected', auth: true)), isNull);
      expect(classifyNetError(SSHChannelOpenError(2, 'Connection refused')), NetFailure.refused);
      expect(classifyNetError(ArgumentError('bad address')), NetFailure.dns);
      expect(classifyNetError(SSHAuthFailError('x')), isNull);
      expect(classifyNetError(StateError('weird')), isNull);
    });

    test('readable keys and hints', () {
      String? key(Object e) => TermSession.explainError(e).$1;
      expect(key(sock('Connection refused', 111, 'Connection refused')), 'errRefused');
      expect(key(ConnectTimeout('tcp')), 'errTimeout');
      expect(key(ConnectTimeout('handshake')), 'errHandshakeTimeout');
      expect(key(const SocketException("Failed host lookup: 'x'")), 'errNotFound');
      // "No route to host" used to be shown as "address not found" (it contains "host")
      expect(key(SocketException('No route to host', osError: const OSError('No route to host', 113))), 'errUnreachable');
      expect(key(StateError('weird')), isNull);
      expect(errorHintKey('errRefused'), 'errRefusedHint');
      expect(errorHintKey('errTimeout'), 'errTimeoutHint');
      expect(errorHintKey('errNotFound'), 'errNotFoundHint');
      expect(errorHintKey('errUnreachable'), 'errUnreachableHint');
      expect(errorHintKey('errHandshakeTimeout'), 'errHandshakeTimeoutHint');
      expect(errorHintKey(null), 'errOtherHint');
      expect(errorHintKey('errAuth'), isNull);
      for (final c in languageCodes) {
        for (final k in ['errRefusedHint', 'errTimeoutHint', 'errNotFoundHint', 'errUnreachableHint', 'errOtherHint']) {
          expect(S.forCode(c)[k], isNot(k), reason: '$c $k');
        }
      }
    });
  });

  group('real connects', () {
    test('closed local port: refused fast', () async {
      final port = await closedPort();
      final sw = Stopwatch()..start();
      Object? err;
      try {
        await openSsh(Host(id: 'x', label: 'x', host: '127.0.0.1', port: port, user: 'u'),
            secret: HostSecret(), hostKeyPrompt: _trust);
      } catch (e) {
        err = e;
      }
      expect(classifyNetError(err!), NetFailure.refused, reason: '$err');
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('unroutable IP 10.255.255.1: times out at the deadline, not forever', () async {
      final sw = Stopwatch()..start();
      Object? err;
      try {
        await openSsh(Host(id: 'x', label: 'x', host: '10.255.255.1', port: 22, user: 'u'),
            secret: HostSecret(), hostKeyPrompt: _trust, timeout: const Duration(seconds: 2));
      } catch (e) {
        err = e;
      }
      // some networks answer "unreachable" at once instead of dropping packets
      expect(classifyNetError(err!), anyOf(NetFailure.timeout, NetFailure.unreachable), reason: '$err');
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('port that accepts TCP but never speaks SSH: handshake timeout', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final held = <Socket>[];
      server.listen(held.add); // accept and stay silent
      addTearDown(() async {
        for (final s in held) {
          s.destroy();
        }
        await server.close();
      });
      final sw = Stopwatch()..start();
      Object? err;
      try {
        await openSsh(Host(id: 'x', label: 'x', host: '127.0.0.1', port: server.port, user: 'u'),
            secret: HostSecret(), hostKeyPrompt: _trust, timeout: const Duration(seconds: 2));
      } catch (e) {
        err = e;
      }
      expect(err, isA<ConnectTimeout>());
      expect((err as ConnectTimeout).stage, 'handshake');
      expect(TermSession.explainError(err).$1, 'errHandshakeTimeout');
      expect(sw.elapsed, lessThan(const Duration(seconds: 4)));
    });

    test('cancel while connecting ends at once', () async {
      final cancel = ConnectCancel();
      final sw = Stopwatch()..start();
      final f = openSsh(Host(id: 'x', label: 'x', host: '10.255.255.1', port: 22, user: 'u'),
          secret: HostSecret(), hostKeyPrompt: _trust, cancel: cancel);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      cancel.cancel();
      Object? err;
      try {
        await f;
      } catch (e) {
        err = e;
      }
      // either cancelled, or the network answered "unreachable" even sooner
      expect(err is ConnectCancelled || classifyNetError(err!) == NetFailure.unreachable, isTrue, reason: '$err');
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('jump host that is down: the target fails with a clear reason within the deadline', () async {
      final port = await closedPort();
      await Store.i.upsertHost(Host(id: 'j', label: 'jump', host: '127.0.0.1', port: port, user: 'u'), HostSecret());
      Object? err;
      try {
        await openSsh(Host(id: 't', label: 't', host: '10.0.0.5', user: 'u', jumpHostId: 'j'),
            secret: HostSecret(), hostKeyPrompt: _trust, timeout: const Duration(seconds: 2));
      } catch (e) {
        err = e;
      }
      expect(err, isA<JumpHostError>());
      expect(classifyNetError((err as JumpHostError).cause), NetFailure.refused);
    });

    test('SOCKS5 proxy that never answers: proxy timeout', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final held = <Socket>[];
      server.listen(held.add);
      addTearDown(() async {
        for (final s in held) {
          s.destroy();
        }
        await server.close();
      });
      Object? err;
      try {
        await openSsh(
            Host(id: 'p', label: 'p', host: '10.0.0.5', user: 'u', proxyHost: '127.0.0.1', proxyPort: server.port),
            secret: HostSecret(),
            hostKeyPrompt: _trust,
            timeout: const Duration(seconds: 2));
      } catch (e) {
        err = e;
      }
      expect(err, isA<ConnectTimeout>());
      expect((err as ConnectTimeout).stage, 'proxy');
    });

    test('stages are reported in order; time in the password dialog does not count toward the login budget',
        () async {
      final stages = <String>[];
      final link = await openSsh(Host(id: 'x', label: 'x', host: sshHost, port: sshPort, user: sshUser),
          secret: HostSecret(),
          hostKeyPrompt: _trust,
          authTimeout: const Duration(seconds: 1),
          onStage: stages.add, password: () async {
        await Future<void>.delayed(const Duration(milliseconds: 2500)); // user typing slowly
        return sshPass;
      });
      link.close();
      expect(stages, ['tcp', 'handshake', 'auth']);
    }, skip: sshUp ? false : 'needs the local sshd on 127.0.0.1:2222');

    test('saved login read from a stalled keystore gives up instead of hanging', () async {
      final sw = Stopwatch()..start();
      // the mock secure storage answers at once; a stalled one is simulated by a
      // zero budget, which must still return (empty) without throwing
      final sec = await Store.i.secretOrEmpty('nope', timeout: Duration.zero);
      expect(sec.password, '');
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
    });

    test('terminal session on a closed port: failed state with key, hint and details', () async {
      final port = await closedPort();
      final s = TermSession(Host(id: 'x', label: 'x', host: '127.0.0.1', port: port, user: 'u'), transient: true);
      await s.connect(_trust);
      expect(s.status, SessStatus.failed);
      expect(s.errorKey, 'errRefused');
      expect(s.failure, NetFailure.refused);
      expect(s.errorHint, 'errRefusedHint');
      expect(s.errorDetails, contains('refused'));
      expect(s.connectStage, 'tcp');
      s.close();
    });

    test('closing a session while it connects leaves it closed, not failed', () async {
      final s = TermSession(Host(id: 'x', label: 'x', host: '10.255.255.1', port: 22, user: 'u'), transient: true);
      final f = s.connect(_trust);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      s.close();
      await f.timeout(const Duration(seconds: 3));
      expect(s.status, SessStatus.closed);
      expect(s.errorKey, isNull);
    });
  });
}
