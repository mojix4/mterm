class Host {
  String id;
  String label;
  String host;
  int port;
  String user;

  /// 'password' or 'key'
  String auth;
  int color;
  String? lastUsed;

  /// Optional folder in the hosts list ('' = none).
  String group;
  List<String> tags;

  /// Command typed once right after the shell starts ('' = none).
  String startupCmd;

  /// Id of another saved host to connect through (SSH jump / ProxyJump).
  String? jumpHostId;

  /// Port forwarding rules started with each session.
  List<ForwardRule> forwards;

  /// SOCKS5 proxy the connection goes through ('' = none). Its password is
  /// stored with the other secrets (pxp_<id>).
  String proxyHost;
  int proxyPort;
  String proxyUser;

  bool get hasProxy => proxyHost.trim().isNotEmpty;

  /// This server's own terminal look (null = the global setting), set from
  /// the Themes tab of the key panel.
  String? termTheme;
  double? termFontSize;
  String? termFont;

  /// Environment variables sent when the shell starts (the server's sshd must
  /// allow them with AcceptEnv; LANG and LC_* usually are).
  Map<String, String> env;

  /// Key from the Keychain (Settings > Keychain) used instead of this
  /// server's own key when [auth] is 'key' (null = its own key).
  String? keyId;

  Host({
    required this.id,
    required this.label,
    required this.host,
    this.port = 22,
    required this.user,
    this.auth = 'password',
    this.color = 0,
    this.lastUsed,
    this.group = '',
    List<String>? tags,
    this.startupCmd = '',
    this.jumpHostId,
    List<ForwardRule>? forwards,
    this.proxyHost = '',
    this.proxyPort = 1080,
    this.proxyUser = '',
    this.termTheme,
    this.termFontSize,
    this.termFont,
    Map<String, String>? env,
    this.keyId,
  })  : tags = tags ?? [],
        forwards = forwards ?? [],
        env = env ?? {};

  String get name => label.isEmpty ? host : label;

  String get address => port == 22 ? '$user@$host' : '$user@$host:$port';

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'host': host,
        'port': port,
        'user': user,
        'auth': auth,
        'color': color,
        'lastUsed': lastUsed,
        // Newer optional fields: older app versions simply ignore them, and
        // hosts saved by older versions load with the defaults.
        if (group.isNotEmpty) 'group': group,
        if (tags.isNotEmpty) 'tags': tags,
        if (startupCmd.isNotEmpty) 'startupCmd': startupCmd,
        if (jumpHostId != null) 'jumpHostId': jumpHostId,
        if (forwards.isNotEmpty) 'forwards': forwards.map((f) => f.toJson()).toList(),
        if (proxyHost.isNotEmpty) ...{'proxyHost': proxyHost, 'proxyPort': proxyPort, 'proxyUser': proxyUser},
        if (termTheme != null) 'termTheme': termTheme,
        if (termFontSize != null) 'termFontSize': termFontSize,
        if (termFont != null) 'termFont': termFont,
        if (env.isNotEmpty) 'env': env,
        if (keyId != null) 'keyId': keyId,
      };

  factory Host.fromJson(Map<String, dynamic> j) => Host(
        id: j['id'] as String,
        label: (j['label'] ?? '') as String,
        host: (j['host'] ?? '') as String,
        port: (j['port'] ?? 22) as int,
        user: (j['user'] ?? 'root') as String,
        auth: (j['auth'] ?? 'password') as String,
        color: (j['color'] ?? 0) as int,
        lastUsed: j['lastUsed'] as String?,
        group: (j['group'] ?? '') as String,
        tags: (j['tags'] as List?)?.map((e) => '$e').toList(),
        startupCmd: (j['startupCmd'] ?? '') as String,
        jumpHostId: j['jumpHostId'] as String?,
        forwards: (j['forwards'] as List?)
            ?.whereType<Map>()
            .map((e) => ForwardRule.fromJson(e.cast<String, dynamic>()))
            .toList(),
        proxyHost: (j['proxyHost'] ?? '') as String,
        proxyPort: (j['proxyPort'] ?? 1080) as int,
        proxyUser: (j['proxyUser'] ?? '') as String,
        termTheme: j['termTheme'] as String?,
        termFontSize: (j['termFontSize'] as num?)?.toDouble(),
        termFont: j['termFont'] as String?,
        env: (j['env'] as Map?)?.map((k, v) => MapEntry('$k', '$v')),
        keyId: j['keyId'] as String?,
      );

  Host copy() => Host.fromJson(toJson());
}

/// One port forwarding rule. 'local': 127.0.0.1:[localPort] on this device ->
/// [remoteHost]:[remotePort] as seen from the server. 'dynamic': a SOCKS5
/// proxy on 127.0.0.1:[localPort] whose connections leave from the server.
/// 'remote' (ssh -R): the server listens on its 127.0.0.1:[remotePort] and each
/// connection is carried back to [remoteHost]:[localPort] as seen from this
/// device (usually 127.0.0.1, i.e. a service on the phone / PC).
class ForwardRule {
  ForwardRule({
    String? id,
    this.type = 'local',
    required this.localPort,
    this.remoteHost = '127.0.0.1',
    this.remotePort = 0,
    this.autoStart = true,
  }) : id = id ?? newId();

  String id;
  String type; // local | dynamic | remote
  int localPort;
  String remoteHost;
  int remotePort;
  bool autoStart;

  bool get isDynamic => type == 'dynamic';
  bool get isRemote => type == 'remote';

  /// Short ASCII description, e.g. "L 8080 → 127.0.0.1:80", "D 1080 (SOCKS5)",
  /// "R 9000 → 127.0.0.1:3000" (server port 9000 to this device's 3000).
  String get summary => isDynamic
      ? 'D $localPort (SOCKS5)'
      : isRemote
          ? 'R $remotePort → $remoteHost:$localPort'
          : 'L $localPort → $remoteHost:$remotePort';

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'localPort': localPort,
        'remoteHost': remoteHost,
        'remotePort': remotePort,
        'autoStart': autoStart,
      };

  factory ForwardRule.fromJson(Map<String, dynamic> j) => ForwardRule(
        id: j['id'] as String?,
        type: (j['type'] ?? 'local') as String,
        localPort: (j['localPort'] ?? 0) as int,
        remoteHost: (j['remoteHost'] ?? '127.0.0.1') as String,
        remotePort: (j['remotePort'] ?? 0) as int,
        autoStart: (j['autoStart'] ?? true) as bool,
      );
}

class HostSecret {
  String password;
  String privateKey;
  String passphrase;
  String proxyPassword;
  HostSecret({this.password = '', this.privateKey = '', this.passphrase = '', this.proxyPassword = ''});
}

/// A private key kept once in the Keychain and shared by any number of
/// servers (Host.keyId). The key itself lives in secure storage
/// (kc_<id> / kcp_<id>); this holds only what can be shown.
class SshKeyEntry {
  SshKeyEntry({required this.id, required this.name, required this.publicLine});
  final String id;
  String name;

  /// "ssh-ed25519 AAAA… comment" (empty when it could not be derived).
  String publicLine;

  /// Key type and the end of the key, e.g. "ssh-ed25519 …3kQx9".
  String get short {
    final parts = publicLine.split(' ');
    if (parts.length < 2) return publicLine;
    final b = parts[1];
    return '${parts[0]} …${b.length > 10 ? b.substring(b.length - 10) : b}';
  }

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'pub': publicLine};
  factory SshKeyEntry.fromJson(Map<String, dynamic> j) =>
      SshKeyEntry(id: '${j['id']}', name: '${j['name'] ?? ''}', publicLine: '${j['pub'] ?? ''}');
}

class Snippet {
  String id;
  String name;
  String cmd;

  /// Folder (package) in the Commands tab ('' = none).
  String folder;
  Snippet({required this.id, required this.name, required this.cmd, this.folder = ''});

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'cmd': cmd, if (folder.isNotEmpty) 'folder': folder};
  factory Snippet.fromJson(Map<String, dynamic> j) => Snippet(
      id: j['id'] as String, name: j['name'] as String, cmd: j['cmd'] as String, folder: (j['folder'] ?? '') as String);
}

/// `{{name}}` placeholders in a snippet, in order, without repeats.
List<String> snippetVars(String cmd) {
  final out = <String>[];
  for (final m in RegExp(r'\{\{\s*([A-Za-z0-9_\- ]+?)\s*\}\}').allMatches(cmd)) {
    final n = m[1]!;
    if (!out.contains(n)) out.add(n);
  }
  return out;
}

/// [cmd] with each `{{name}}` replaced by [values][name].
String fillSnippet(String cmd, Map<String, String> values) =>
    cmd.replaceAllMapped(RegExp(r'\{\{\s*([A-Za-z0-9_\- ]+?)\s*\}\}'), (m) => values[m[1]!] ?? m[0]!);

String newId() => DateTime.now().microsecondsSinceEpoch.toRadixString(36);
