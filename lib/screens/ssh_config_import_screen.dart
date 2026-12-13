// Import servers from pasted ~/.ssh/config text (Host, HostName, User, Port,
// ProxyJump). Keys can't be read from the phone's view of IdentityFile paths,
// so those servers are saved with password login and a note to add the key.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n.dart';
import '../models.dart';
import '../privacy.dart';
import '../ssh_config.dart';
import '../store.dart';
import '../themes.dart';
import 'common.dart';

/// Hosts to create from [found]: skips ones already saved (same address, port
/// and user), links ProxyJump to an imported or existing server when it can.
List<Host> hostsFromSshConfig(List<SshConfigHost> found, Set<String> pick, List<Host> existing,
    {String Function()? ids}) {
  var n = 0;
  final mk = ids ?? (() => '${newId()}${n++}');
  final out = <Host>[];
  final byAlias = <String, Host>{};
  for (final c in found) {
    if (!pick.contains(c.alias)) continue;
    final h = Host(
      id: mk(),
      label: c.alias,
      host: c.address,
      port: c.port,
      user: c.user.isEmpty ? 'root' : c.user,
      color: (existing.length + out.length) % Palette.hostColors.length,
    );
    out.add(h);
    byAlias[c.alias] = h;
  }
  for (final c in found) {
    final h = byAlias[c.alias];
    if (h == null || c.proxyJump.isEmpty) continue;
    final j = c.proxyJump;
    final viaConfig = found.where((x) => x.alias == j).firstOrNull;
    final target = byAlias[j] ??
        existing.where((e) => e.label == j).firstOrNull ??
        (viaConfig == null
            ? null
            : existing.where((e) => e.host == viaConfig.address && e.port == viaConfig.port).firstOrNull) ??
        existing.where((e) => e.host == j).firstOrNull ??
        (() {
          final m = RegExp(r'^(?:([^@]+)@)?([^:]+)(?::(\d+))?$').firstMatch(j);
          if (m == null) return null;
          return [...existing, ...out]
              .where((e) =>
                  e.host == m.group(2) &&
                  (m.group(3) == null || e.port == int.parse(m.group(3)!)) &&
                  (m.group(1) == null || e.user == m.group(1)))
              .firstOrNull;
        })();
    if (target != null && target.id != h.id) h.jumpHostId = target.id;
  }
  return out;
}

bool isAlreadySaved(SshConfigHost c, List<Host> existing) => existing
    .any((e) => e.host == c.address && e.port == c.port && (c.user.isEmpty || e.user == c.user));

class SshConfigImportScreen extends StatefulWidget {
  const SshConfigImportScreen({super.key});
  @override
  State<SshConfigImportScreen> createState() => _SshConfigImportScreenState();
}

class _SshConfigImportScreenState extends State<SshConfigImportScreen> {
  final text = TextEditingController();
  List<SshConfigHost>? found;
  final pick = <String>{};

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  void _parse() {
    final list = parseSshConfig(text.text);
    setState(() {
      found = list;
      pick
        ..clear()
        ..addAll(list.where((c) => !isAlreadySaved(c, Store.i.hosts)).map((c) => c.alias));
    });
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    if ((d?.text ?? '').trim().isEmpty) return;
    text.text = d!.text!;
    _parse();
  }

  Future<void> _import() async {
    final s = S.of(context);
    final hosts = hostsFromSshConfig(found ?? const [], pick, Store.i.hosts);
    for (final h in hosts) {
      await Store.i.upsertHost(h, HostSecret());
    }
    if (!mounted) return;
    toast(context, s.f('sshcfgImported', {'n': s.num(hosts.length)}));
    Navigator.of(context).pop(hosts.length);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    final list = found;
    return Scaffold(
      appBar: AppBar(title: Text(s['sshcfgTitle'], style: const TextStyle(fontSize: 18))),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
        Text(s['sshcfgHint'], style: TextStyle(color: p.muted, fontSize: 13, height: 1.5)),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('sshcfg-text'),
          controller: text,
          textDirection: TextDirection.ltr,
          minLines: 5,
          maxLines: 10,
          autocorrect: false,
          enableSuggestions: false,
          style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12),
          decoration: const InputDecoration(hintText: 'Host vps\n  HostName 203.0.113.7\n  User root\n  Port 2222'),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(
                key: const ValueKey('sshcfg-paste'),
                onPressed: _paste,
                icon: const Icon(Icons.content_paste, size: 18),
                label: Text(s['paste'], maxLines: 1, overflow: TextOverflow.ellipsis)),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton.tonal(
                key: const ValueKey('sshcfg-parse'),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(44)),
                onPressed: _parse,
                child: Text(s['sshcfgFind'], maxLines: 1, overflow: TextOverflow.ellipsis)),
          ),
        ]),
        if (list != null && list.isEmpty)
          Padding(
            padding: const EdgeInsets.all(20),
            child: Text(s['sshcfgNone'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
          ),
        if (list != null && list.isNotEmpty) ...[
          Section(title: s.f('sshcfgFound', {'n': s.num(list.length)}), children: [
            for (final c in list)
              CheckboxListTile(
                key: ValueKey('sshcfg-${c.alias}'),
                dense: true,
                value: pick.contains(c.alias),
                onChanged: (v) => setState(() => v == true ? pick.add(c.alias) : pick.remove(c.alias)),
                title: Ltr(c.alias, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Ltr(
                      '${c.user.isEmpty ? 'root' : c.user}@${privacyOn ? maskHost(c.address) : c.address}'
                      '${c.port == 22 ? '' : ':${c.port}'}${c.proxyJump.isEmpty ? '' : '  via ${c.proxyJump}'}',
                      style: TextStyle(color: p.muted, fontSize: 12)),
                  if (isAlreadySaved(c, Store.i.hosts))
                    Text(s['sshcfgAlready'], style: TextStyle(color: p.amber, fontSize: 12)),
                  if (c.identityFile.isNotEmpty)
                    Text(s.f('sshcfgKeyNote', {'file': c.identityFile}), style: TextStyle(color: p.muted, fontSize: 12)),
                ]),
              ),
          ]),
          const SizedBox(height: 14),
          FilledButton(
            key: const ValueKey('sshcfg-import'),
            onPressed: pick.isEmpty ? null : _import,
            child: Text(s.f('sshcfgImport', {'n': s.num(pick.length)})),
          ),
        ],
      ]),
    );
  }
}
