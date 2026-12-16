// v1.0.20 against the local OpenSSH test server (127.0.0.1:2222, mtest /
// Pass1234; skipped when it is not running, e.g. in CI): environment
// variables, OS detection, insert password, auto-reconnect after a dropped
// connection (and not after exit), remote forwarding (-R), SFTP chmod,
// folder upload and folder download (.tar.gz), and a Keychain key.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mterm/keys.dart';
import 'package:mterm/models.dart';
import 'package:mterm/session.dart';
import 'package:mterm/sftp_ops.dart';
import 'package:mterm/store.dart';

import 'support.dart';

Future<bool> trustAll(String type, String fp, String? old) async => true;

Future<Host> saved(
    {String id = 'h', Map<String, String>? env, List<ForwardRule>? fwd, String auth = 'password'}) async {
  final h = Host(
      id: id, label: 'local-$id', host: sshHost, port: sshPort, user: sshUser, env: env, forwards: fwd, auth: auth);
  await Store.i.upsertHost(h, HostSecret(password: sshPass));
  return h;
}

Future<TermSession> connected(Host h) async {
  final s = Sessions.i.open(h);
  await s.connect(trustAll);
  expect(s.status, SessStatus.connected, reason: s.error);
  return s;
}

Future<void> until(bool Function() cond, {int seconds = 10, String? reason}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!cond()) {
    if (DateTime.now().isAfter(end)) fail('timed out: ${reason ?? ''}');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<int> freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(installMocks);
  setUp(freshStore);
  tearDown(() {
    for (final s in List.of(Sessions.i.list)) {
      Sessions.i.close(s);
    }
  });
  final skip = !sshUp;

  test('environment variables reach the shell; the distribution is detected', () async {
    final s = await connected(await saved(env: {'MTERM_V120': 'hello-env'}));
    s.run(r'echo "E=$MTERM_V120"');
    await until(() => bufferOf(s).contains('E=hello-env'), reason: bufferOf(s));
    await until(() => s.osId != null, reason: 'os-release read');
    expect(s.osId, matches(RegExp(r'^[a-z0-9._-]+$')));
  }, skip: skip);

  test('a variable the server refuses (no AcceptEnv) does not stop the session (v1.0.21)', () async {
    final s = await connected(await saved(env: {'NOPE_V121': 'x'}));
    expect(bufferOf(s), contains('did not accept the environment variables (NOPE_V121)'));
    s.run(r'echo "N=[$NOPE_V121]"');
    await until(() => bufferOf(s).contains('N=[]'), reason: bufferOf(s));
  }, skip: skip);

  test('insert password types the saved one without Enter', () async {
    final s = await connected(await saved());
    final sent = <String>[];
    s.debugOnSend = sent.add;
    final pw = await s.savedPassword();
    expect(pw, sshPass);
    s.sendRaw(pw);
    expect(sent, [sshPass]);
  }, skip: skip);

  test('a dropped connection reconnects by itself; exit does not', () async {
    final s = await connected(await saved());
    s.client!.close(); // like a network drop: no exit status
    await until(() => s.status == SessStatus.closed, reason: 'drop noticed');
    expect(s.autoReconnectIn, 2);
    await until(() => s.status == SessStatus.connected, seconds: 15, reason: 'reconnected ${s.error}');
    expect(s.autoTries, 0, reason: 'a good connection resets the count');

    s.run('exit');
    await until(() => s.status == SessStatus.closed, reason: 'exit');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(s.autoReconnectIn, isNull, reason: 'typed exit: stay closed');
  }, skip: skip);

  test('remote forwarding (-R): a port on the server reaches a service on this device', () async {
    final local = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    local.listen((c) {
      c.write('pong-from-device\n');
      c.close();
    });
    final rp = 20000 + DateTime.now().millisecond * 10 + 7;
    final h = await saved(
        fwd: [ForwardRule(id: 'R', type: 'remote', localPort: local.port, remoteHost: '127.0.0.1', remotePort: rp)]);
    final s = await connected(h);
    await until(() => s.forwards.activeCount == 1, reason: 'rule starts ${s.forwards.errors}');
    final out = await s.exec("bash -c 'exec 3<>/dev/tcp/127.0.0.1/$rp; head -n1 <&3'");
    expect(out, contains('pong-from-device'));
    await local.close();
  }, skip: skip);

  test('SFTP: chmod, folder upload, folder download as .tar.gz', () async {
    final s = await connected(await saved());
    final fs = await RemoteFs.open(s.client!);
    final home = await fs.home();
    final base = joinRemote(home, 'mterm_v120_${DateTime.now().millisecondsSinceEpoch}');
    await fs.mkdir(base);
    try {
      // chmod
      final f = joinRemote(base, 'run.sh');
      await fs.writeText(f, 'echo hi\n');
      await fs.chmod(f, parseMode('750')!);
      final listed = (await fs.list(base)).firstWhere((e) => e.name == 'run.sh');
      expect(modeOctal(listed.mode!), '750');
      expect(modeString(listed.mode!), 'rwxr-x---');

      // folder upload (nested)
      final tmp = await Directory.systemTemp.createTemp('mterm_up');
      await File('${tmp.path}/a.txt').writeAsString('A');
      await Directory('${tmp.path}/sub/deeper').create(recursive: true);
      await File('${tmp.path}/sub/deeper/b.txt').writeAsString('B');
      final seen = <String>[];
      final n = await fs.uploadDir(tmp, joinRemote(base, 'up'), onFile: seen.add);
      expect(n, 2);
      expect(seen, containsAll(['a.txt', 'sub/deeper/b.txt']));
      expect(await fs.readText(joinRemote(base, 'up/sub/deeper/b.txt')), 'B');
      await tmp.delete(recursive: true);

      // folder download: tar on the server
      final bytes = await s.client!.run(tarFolderCommand(base, 'up'));
      expect(bytes.length, greaterThan(20));
      expect(bytes.sublist(0, 2), [0x1f, 0x8b], reason: 'gzip data');
      final out = await Directory.systemTemp.createTemp('mterm_dl');
      final tgz = File('${out.path}/up.tar.gz')..writeAsBytesSync(bytes);
      final r = await Process.run('tar', ['-xzf', tgz.path, '-C', out.path]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      expect(File('${out.path}/up/sub/deeper/b.txt').readAsStringSync(), 'B');
      await out.delete(recursive: true);
    } finally {
      await fs.delete(base, isDir: true);
      fs.close();
    }
  }, skip: skip);

  test('Keychain: one key logs in to two servers', () async {
    final g = generateEd25519(comment: 'mterm-kc-test');
    // install it with a password session first
    final s0 = await connected(await saved(id: 'boot'));
    await s0.installPublicKey(g.publicLine);
    Sessions.i.close(s0);
    await Store.i
        .upsertKeychain(SshKeyEntry(id: 'kc', name: 'shared', publicLine: g.publicLine), privateKey: g.privatePem);
    for (final id in ['k1', 'k2']) {
      final h = Host(id: id, label: id, host: sshHost, port: sshPort, user: sshUser, auth: 'key')..keyId = 'kc';
      await Store.i.upsertHost(h, HostSecret());
      final s = Sessions.i.open(h);
      await s.connect(trustAll);
      expect(s.status, SessStatus.connected, reason: '$id: ${s.error}');
      Sessions.i.close(s);
    }
    // clean up authorized_keys
    final s1 = await connected(await saved(id: 'clean'));
    await s1.exec("sed -i '/mterm-kc-test/d' ~/.ssh/authorized_keys");
  }, skip: skip);
}
