// Import servers from pasted OpenSSH client config (~/.ssh/config) text, and
// recognise the format of a pasted private key. Pure Dart, unit-tested.

class SshConfigHost {
  SshConfigHost(this.alias);
  final String alias;
  String hostName = '';
  String user = '';
  int port = 22;
  String identityFile = '';

  /// First hop of ProxyJump (an alias or user@host:port).
  String proxyJump = '';

  String get address => hostName.isEmpty ? alias : hostName;
}

/// `Host` blocks with concrete names (wildcard patterns like `*` or `*.lan`
/// and negations are skipped; `Match` blocks are ignored). Settings from a
/// trailing `Host *` block fill in what a host didn't set, like ssh does.
List<SshConfigHost> parseSshConfig(String text) {
  final hosts = <SshConfigHost>[];
  final defaults = SshConfigHost('*');
  var current = <SshConfigHost>[];
  var inMatch = false;
  final seen = <String>{};
  for (var raw in text.split(RegExp(r'\r?\n'))) {
    final hash = raw.indexOf('#');
    if (hash >= 0) raw = raw.substring(0, hash);
    final line = raw.trim();
    if (line.isEmpty) continue;
    final m = RegExp(r'^(\S+?)(?:\s*=\s*|\s+)(.*)$').firstMatch(line);
    if (m == null) continue;
    final key = m.group(1)!.toLowerCase();
    var value = m.group(2)!.trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) value = value.substring(1, value.length - 1);
    if (key == 'host') {
      inMatch = false;
      current = [];
      for (final pat in value.split(RegExp(r'\s+'))) {
        if (pat == '*') {
          current.add(defaults);
          continue;
        }
        if (pat.contains('*') || pat.contains('?') || pat.startsWith('!')) continue;
        if (!seen.add(pat)) continue;
        final h = SshConfigHost(pat);
        hosts.add(h);
        current.add(h);
      }
      continue;
    }
    if (key == 'match') {
      inMatch = true;
      current = [];
      continue;
    }
    if (inMatch) continue;
    for (final h in current) {
      // first value wins, as in ssh
      switch (key) {
        case 'hostname':
          if (h.hostName.isEmpty) h.hostName = value;
        case 'user':
          if (h.user.isEmpty) h.user = value;
        case 'port':
          final p = int.tryParse(value);
          if (p != null && p > 0 && p < 65536 && h.port == 22) h.port = p;
        case 'identityfile':
          if (h.identityFile.isEmpty) h.identityFile = value;
        case 'proxyjump':
          if (h.proxyJump.isEmpty && value.toLowerCase() != 'none') h.proxyJump = value.split(',').first.trim();
      }
    }
  }
  for (final h in hosts) {
    if (h.user.isEmpty) h.user = defaults.user;
    if (h.port == 22 && defaults.port != 22) h.port = defaults.port;
    if (h.identityFile.isEmpty) h.identityFile = defaults.identityFile;
  }
  return hosts;
}

enum KeyFormat { none, openssh, pemRsa, pemEc, pemDsa, pkcs8, pkcs8Encrypted, putty, publicKey, unknown }

/// What kind of key [text] is, and whether it is passphrase-protected.
(KeyFormat, bool) detectKeyFormat(String text) {
  final t = text.trim();
  if (t.isEmpty) return (KeyFormat.none, false);
  if (t.startsWith('PuTTY-User-Key-File')) return (KeyFormat.putty, t.contains('Encryption: aes'));
  if (RegExp(r'^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-\S+|sk-\S+)\s+AAAA').hasMatch(t)) return (KeyFormat.publicKey, false);
  if (t.contains('BEGIN OPENSSH PRIVATE KEY')) {
    // unencrypted keys start with "openssh-key-v1\0" + cipher "none" (base64 below)
    final body = t.split(RegExp(r'\r?\n')).where((l) => !l.startsWith('-----')).map((l) => l.trim()).join();
    return (KeyFormat.openssh, !body.startsWith('b3BlbnNzaC1rZXktdjEAAAAABG5vbmU'));
  }
  final enc = t.contains('Proc-Type: 4,ENCRYPTED');
  if (t.contains('BEGIN RSA PRIVATE KEY')) return (KeyFormat.pemRsa, enc);
  if (t.contains('BEGIN EC PRIVATE KEY')) return (KeyFormat.pemEc, enc);
  if (t.contains('BEGIN DSA PRIVATE KEY')) return (KeyFormat.pemDsa, enc);
  if (t.contains('BEGIN ENCRYPTED PRIVATE KEY')) return (KeyFormat.pkcs8Encrypted, true);
  if (t.contains('BEGIN PRIVATE KEY')) return (KeyFormat.pkcs8, false);
  return (KeyFormat.unknown, false);
}
