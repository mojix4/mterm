// Settings > Keychain: SSH keys stored once and shared by any number of
// servers (in the server form: SSH key > "Key from Keychain").
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../device_files.dart';
import '../keys.dart';
import '../l10n.dart';
import '../models.dart';
import '../store.dart';
import '../themes.dart';
import 'common.dart';
import 'host_edit_screen.dart' show showPublicKey;

class KeychainScreen extends StatelessWidget {
  const KeychainScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Store.i,
      builder: (context, _) {
        final s = S.of(context);
        final p = context.pal;
        final keys = Store.i.keychain;
        return Scaffold(
          appBar: AppBar(title: Text(s['keychain'])),
          floatingActionButton: FloatingActionButton.extended(
            key: const ValueKey('kc-add'),
            onPressed: () => editKeychainKey(context, null),
            icon: const Icon(Icons.add),
            label: Text(s['addKey']),
          ),
          body: ListView(padding: const EdgeInsets.fromLTRB(14, 8, 14, 96), children: [
            Text(s['keychainHint'], style: TextStyle(color: p.muted, fontSize: 13)),
            const SizedBox(height: 8),
            if (keys.isEmpty)
              Padding(
                padding: const EdgeInsets.all(28),
                child: Text(s['keychainEmpty'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
              ),
            for (final k in keys)
              ListTile(
                key: ValueKey('kc-${k.id}'),
                leading: Icon(Icons.vpn_key, color: p.accent),
                title: Text(k.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Ltr(k.short, style: TextStyle(color: p.muted, fontSize: 12, fontFamily: 'JetBrainsMono')),
                  ),
                  Text(s.f('usedByN', {'n': s.num(Store.i.keyUsers(k.id))}),
                      style: TextStyle(color: p.muted, fontSize: 12)),
                ]),
                onTap: () => editKeychainKey(context, k),
                trailing: PopupMenuButton<String>(
                  key: ValueKey('kc-menu-${k.id}'),
                  onSelected: (v) async {
                    switch (v) {
                      case 'pub':
                        if (k.publicLine.isEmpty) return;
                        await showPublicKey(context, k.publicLine);
                      case 'delete':
                        final n = Store.i.keyUsers(k.id);
                        final ok = await confirm(
                            context, s['delete'], s.f('deleteKeyBody', {'name': k.name, 'n': s.num(n)}),
                            ok: s['delete'], danger: true);
                        if (ok) await Store.i.deleteKeychain(k);
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'pub', child: Text(s['publicKey'])),
                    PopupMenuItem(value: 'delete', child: Text(s['delete'], style: TextStyle(color: p.red))),
                  ],
                ),
              ),
          ]),
        );
      },
    );
  }
}

/// Add ([k] null) or edit a Keychain key: name, private key (paste, import a
/// file or generate an Ed25519 key) and passphrase. When editing, an empty
/// key field keeps the stored key.
Future<SshKeyEntry?> editKeychainKey(BuildContext context, SshKeyEntry? k) async {
  final name = TextEditingController(text: k?.name ?? '');
  final key = TextEditingController();
  final pass = TextEditingController();
  String? error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(builder: (c, set) {
      final s = S.of(c);
      return AlertDialog(
        title: Text(k == null ? s['addKey'] : s['edit']),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              key: const ValueKey('kc-name'), controller: name, decoration: InputDecoration(labelText: s['name'])),
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('kc-key'),
            controller: key,
            textDirection: TextDirection.ltr,
            minLines: 3,
            maxLines: 6,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5),
            decoration: InputDecoration(
              labelText: s['privateKey'],
              hintText: k == null ? '-----BEGIN OPENSSH PRIVATE KEY-----' : s['keepStoredKey'],
              errorText: error,
              errorMaxLines: 3,
            ),
          ),
          TextField(
            key: const ValueKey('kc-pass'),
            controller: pass,
            obscureText: true,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(labelText: s['keyPassphrase']),
          ),
          const SizedBox(height: 6),
          Wrap(spacing: 4, children: [
            TextButton.icon(
              key: const ValueKey('kc-generate'),
              onPressed: () {
                final g = generateEd25519(comment: 'mterm-${name.text.trim().isEmpty ? 'key' : name.text.trim()}');
                set(() {
                  key.text = g.privatePem.trim();
                  pass.clear();
                  error = null;
                });
              },
              icon: const Icon(Icons.auto_fix_high),
              label: Text(s['generateKey']),
            ),
            TextButton.icon(
              onPressed: () async {
                final d = await Clipboard.getData(Clipboard.kTextPlain);
                final t = d?.text?.trim() ?? '';
                if (t.contains('PRIVATE KEY')) set(() => key.text = t);
              },
              icon: const Icon(Icons.content_paste),
              label: Text(s['pasteKey']),
            ),
            TextButton.icon(
              key: const ValueKey('kc-import'),
              onPressed: () async {
                final f = await pickFromDevice();
                if (f == null) return;
                try {
                  final bytes = f.bytes ?? await readLocalFile(f.path!);
                  if (bytes.length > 64 * 1024) throw const FormatException('too large');
                  set(() => key.text = String.fromCharCodes(bytes).trim());
                } catch (_) {
                  set(() => error = s['keyFileInvalid']);
                }
              },
              icon: const Icon(Icons.file_open_outlined),
              label: Text(s['importKeyFile']),
            ),
          ]),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(s['cancel'])),
          FilledButton(
            key: const ValueKey('kc-save'),
            onPressed: () {
              if (k != null && key.text.trim().isEmpty) {
                Navigator.pop(c, true);
                return;
              }
              if (publicKeyFromPrivate(key.text, passphrase: pass.text) == null) {
                set(() => error = s['keyUnreadable']);
                return;
              }
              Navigator.pop(c, true);
            },
            child: Text(s['save']),
          ),
        ],
      );
    }),
  );
  if (ok != true) return null;
  final pem = key.text.trim();
  final nm = name.text.trim().isEmpty ? S.current['sshKey'] : name.text.trim();
  final e = SshKeyEntry(
    id: k?.id ?? newId(),
    name: nm,
    publicLine:
        pem.isEmpty ? (k?.publicLine ?? '') : (publicKeyFromPrivate(pem, passphrase: pass.text, comment: nm) ?? ''),
  );
  await Store.i.upsertKeychain(e, privateKey: pem.isEmpty ? null : pem, passphrase: pass.text);
  return e;
}
