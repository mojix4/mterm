// Files section: pick a saved server, then browse, download, upload, rename,
// delete and edit its files over SFTP (same login as the terminal).
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';

import '../device_files.dart';
import '../editor_tools.dart';
import '../l10n.dart';
import '../models.dart';
import '../privacy.dart';
import '../session.dart';
import '../sftp_ops.dart';
import '../ssh_connect.dart';
import '../store.dart';
import '../themes.dart';
import 'common.dart';

/// The bottom-nav tab: list of saved servers to open in the file manager.
class FilesScreen extends StatelessWidget {
  const FilesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Store.i,
      builder: (context, _) {
        final s = S.of(context);
        final p = context.pal;
        final hosts = List.of(Store.i.hosts)..sort((a, b) => (b.lastUsed ?? '').compareTo(a.lastUsed ?? ''));
        return Scaffold(
          appBar: AppBar(title: Text(s['navFiles'])),
          body: hosts.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.folder_open_rounded, size: 56, color: p.muted),
                      const SizedBox(height: 14),
                      Text(s['filesNoHosts'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
                    ]),
                  ),
                )
              : ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 40), children: [
                  Section(title: s['filesPickHost'], children: [
                    for (final h in hosts)
                      ListTile(
                        key: ValueKey('files-host-${h.id}'),
                        leading: HostAvatar(color: h.color),
                        title: Text(hostTitle(h), style: const TextStyle(fontWeight: FontWeight.w700)),
                        subtitle: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Ltr('sftp ${hostAddress(h)}', style: TextStyle(color: p.muted, fontSize: 12.5)),
                        ),
                        trailing: Icon(Icons.chevron_right, color: p.muted),
                        onTap: () => openFiles(context, h),
                      ),
                  ]),
                ]),
        );
      },
    );
  }
}

/// Opens the file manager for [h]. With a live [session] its connection is
/// reused, so there is no second login.
Future<void> openFiles(BuildContext context, Host h, {TermSession? session}) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => SftpBrowser(host: h, client: session?.client)));

class SftpBrowser extends StatefulWidget {
  const SftpBrowser({super.key, required this.host, this.client, this.keyPrompt, this.pwPrompt});
  final Host host;

  /// An already logged-in connection (from the terminal); null = log in here.
  final SSHClient? client;
  final HostKeyPrompt? keyPrompt;
  final PasswordPrompt? pwPrompt;

  @override
  State<SftpBrowser> createState() => SftpBrowserState();
}

class SftpBrowserState extends State<SftpBrowser> {
  SshLink? _link;
  SSHClient? _client;
  RemoteFs? fs;
  String path = '';
  String _home = '/';
  List<RemoteEntry> entries = [];
  bool loading = true;
  String? error;

  /// Progress text of a running upload/download (null = none).
  String? busy;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    fs?.close();
    _link?.close();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      var client = widget.client;
      if (client == null) {
        final link = await openSavedHost(widget.host,
            hostKeyPrompt: widget.keyPrompt ?? hostKeyPrompt,
            passwordPrompt: widget.pwPrompt ?? passwordPrompt,
            keepAlive: Store.i.settings.keepAlive);
        if (!mounted) return link.close();
        _link = link;
        client = link.client;
      }
      _client = client;
      final f = await RemoteFs.open(client);
      if (!mounted) return f.close();
      fs = f;
      _home = await f.home();
      await cd(_home);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        loading = false;
        error = describeError(e, S.of(context));
      });
    }
  }

  Future<void> cd(String dir) async {
    final f = fs;
    if (f == null) return;
    setState(() => loading = true);
    try {
      final list = await f.list(dir);
      if (!mounted) return;
      setState(() {
        path = dir;
        entries = list;
        loading = false;
        error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => loading = false);
      _fail(e);
    }
  }

  Future<void> refresh() => cd(path);

  void _fail(Object e) {
    if (!mounted) return;
    final s = S.of(context);
    if (e is CriticalPathError) {
      toast(context, s.f('criticalPathBlocked', {'path': normalizeRemote(e.path)}));
      return;
    }
    toast(context, s.f('opFailed', {'msg': e is SftpStatusError ? e.message : describeError(e, s)}));
  }

  Future<T?> _run<T>(String label, Future<T> Function() op) async {
    setState(() => busy = label);
    try {
      return await op();
    } catch (e) {
      _fail(e);
      return null;
    } finally {
      if (mounted) setState(() => busy = null);
    }
  }

  Future<String?> _ask(String title, String label, {String initial = ''}) {
    final c = TextEditingController(text: initial);
    final s = S.of(context);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          key: const ValueKey('name-field'),
          controller: c,
          autofocus: true,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(s['cancel'])),
          TextButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: Text(s['ok'])),
        ],
      ),
    );
  }

  bool _validName(String? n) => n != null && n.isNotEmpty && !n.contains('/') && n != '.' && n != '..';

  Future<void> newFolder() async {
    final s = S.of(context);
    final n = await _ask(s['newFolder'], s['folderName']);
    if (!_validName(n)) return;
    await _run(s['newFolder'], () => fs!.mkdir(joinRemote(path, n!)));
    await refresh();
  }

  Future<void> upload() async {
    final s = S.of(context);
    final picked = await pickFromDevice();
    if (picked == null || !mounted) return;
    final dest = joinRemote(path, picked.name);
    if (entries.any((e) => e.name == picked.name) &&
        !await confirm(context, s['replaceTitle'], s.f('replaceBody', {'name': picked.name}), ok: s['replace'])) {
      return;
    }
    final ok = await _run(s.f('uploading', {'name': picked.name}), () async {
      if (picked.path != null) {
        await fs!.uploadFile(File(picked.path!), dest);
      } else {
        await fs!.writeBytes(dest, picked.bytes ?? Uint8List(0));
      }
      return true;
    });
    if (ok == true && mounted) toast(context, s.f('uploaded', {'name': picked.name}));
    await refresh();
  }

  Future<void> download(RemoteEntry e) async {
    final s = S.of(context);
    final bytes = await _run(s.f('downloading', {'name': e.name}), () => fs!.readBytes(joinRemote(path, e.name)));
    if (bytes == null || !mounted) return;
    try {
      final where = await saveToDevice(e.name, bytes);
      if (where != null && mounted) toast(context, s.f('savedTo', {'path': where}));
    } catch (err) {
      _fail(err);
    }
  }

  /// "Go to path": absolute, ~/…, or relative to the current folder.
  Future<void> goTo() async {
    final s = S.of(context);
    final t = await _ask(s['goToPath'], s['path'], initial: path);
    if (t == null || t.isEmpty) return;
    await cd(resolveRemotePath(t, path, _home));
  }

  /// Uploads a whole folder from this device into the current folder.
  Future<void> uploadFolder() async {
    final s = S.of(context);
    String? local;
    try {
      local = await pickFolderFromDevice();
    } catch (e) {
      _fail(e);
      return;
    }
    if (local == null || !mounted) return;
    final dir = Directory(local);
    final name = dir.uri.pathSegments.where((x) => x.isNotEmpty).lastOrNull ?? 'folder';
    if (entries.any((e) => e.name == name) &&
        !await confirm(context, s['replaceTitle'], s.f('replaceBody', {'name': name}), ok: s['replace'])) {
      return;
    }
    final n = await _run(s.f('uploading', {'name': name}), () async {
      try {
        await dir.list().first.timeout(const Duration(seconds: 5), onTimeout: () => dir);
      } on FileSystemException {
        throw StateError(s['folderNotReadable']);
      } on StateError {
        // empty folder
      }
      return fs!.uploadDir(dir, joinRemote(path, name), onFile: (rel) {
        if (mounted) setState(() => busy = s.f('uploading', {'name': rel}));
      });
    });
    if (n != null && mounted) toast(context, s.f('uploadedFiles', {'n': s.num(n), 'name': name}));
    await refresh();
  }

  /// Downloads a folder as one .tar.gz made on the server (tar).
  Future<void> downloadFolder(RemoteEntry e) async {
    final s = S.of(context);
    final c = _client;
    if (c == null) return;
    final bytes = await _run(s.f('downloading', {'name': e.name}), () async {
      final sess = await c.execute(tarFolderCommand(path, e.name));
      final out = BytesBuilder(copy: false);
      final err = BytesBuilder(copy: false);
      final done = Completer<void>();
      var open = 2;
      void end() {
        if (--open == 0 && !done.isCompleted) done.complete();
      }

      sess.stdout.listen(out.add, onDone: end, onError: (_) => end());
      sess.stderr.listen(err.add, onDone: end, onError: (_) => end());
      await done.future;
      await sess.done;
      if ((sess.exitCode ?? 0) != 0 || out.isEmpty) {
        final msg = String.fromCharCodes(err.takeBytes()).trim();
        throw StateError(msg.isEmpty ? 'tar failed' : msg);
      }
      return out.takeBytes();
    });
    if (bytes == null || !mounted) return;
    try {
      final where = await saveToDevice('${e.name}.tar.gz', bytes);
      if (where != null && mounted) toast(context, s.f('savedTo', {'path': where}));
    } catch (err) {
      _fail(err);
    }
  }

  /// Permissions dialog (owner / group / others x read / write / run, or the
  /// number like 755).
  Future<void> permissions(RemoteEntry e) async {
    final s = S.of(context);
    final p = joinRemote(path, e.name);
    var mode = e.mode;
    if (mode == null) {
      try {
        mode = ((await fs!.sftp.stat(p)).mode?.value ?? 0) & 0x1ff;
      } catch (err) {
        _fail(err);
        return;
      }
    }
    if (!mounted) return;
    final r = await showDialog<int>(context: context, builder: (_) => PermissionsDialog(name: e.name, mode: mode!));
    if (r == null || r == mode) return;
    if (_blocked(p)) return;
    final ok = await _run(s['permissions'], () async {
      await fs!.chmod(p, r);
      return true;
    });
    if (ok == true && mounted) toast(context, s.f('permissionsSet', {'mode': modeOctal(r)}));
    await refresh();
  }

  /// Refuses system paths with a message (true = blocked).
  bool _blocked(String p) {
    if (!isCriticalPath(p)) return false;
    toast(context, S.of(context).f('criticalPathBlocked', {'path': normalizeRemote(p)}));
    return true;
  }

  Future<void> rename(RemoteEntry e) async {
    final s = S.of(context);
    if (_blocked(joinRemote(path, e.name))) return;
    final n = await _ask(s['rename'], s['newName'], initial: e.name);
    if (!_validName(n) || n == e.name) return;
    await _run(s['rename'], () => fs!.rename(joinRemote(path, e.name), joinRemote(path, n!)));
    await refresh();
  }

  Future<void> delete(RemoteEntry e) async {
    final s = S.of(context);
    final dir = e.isDir && !e.isLink;
    if (_blocked(joinRemote(path, e.name))) return;
    final ok = await confirm(
        context, s['delete'], s.f(dir ? 'deleteFolderBody' : 'deleteFileBody', {'name': e.name}),
        ok: s['delete'], danger: true);
    if (!ok) return;
    await _run(s['delete'], () => fs!.delete(joinRemote(path, e.name), isDir: dir));
    await refresh();
  }

  Future<void> edit(RemoteEntry e) async {
    final s = S.of(context);
    final p = joinRemote(path, e.name);
    String? text;
    try {
      text = await fs!.readText(p);
    } on NotTextError catch (x) {
      if (mounted) toast(context, s[x.tooBig ? 'fileTooBig' : 'notTextFile']);
      return;
    } catch (x) {
      _fail(x);
      return;
    }
    if (!mounted) return;
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => TextEditorScreen(fs: fs!, path: p, initial: text!, hostId: widget.host.id)));
    await refresh();
  }

  Future<void> _actions(RemoteEntry e) async {
    final s = S.of(context);
    final p = context.pal;
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Ltr(e.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
          ),
          if (e.isDir) ...[
            ListTile(leading: const Icon(Icons.folder_open), title: Text(s['open']), onTap: () => Navigator.pop(c, 'open')),
            if (_client != null)
              ListTile(
                  key: const ValueKey('sftp-dl-folder'),
                  leading: const Icon(Icons.download),
                  title: Text(s['downloadFolder']),
                  onTap: () => Navigator.pop(c, 'dlfolder')),
          ],
          if (!e.isDir) ...[
            ListTile(
                leading: const Icon(Icons.edit_note),
                title: Text(s['openEditor']),
                enabled: e.size <= maxEditBytes,
                onTap: () => Navigator.pop(c, 'edit')),
            ListTile(
                leading: const Icon(Icons.download), title: Text(s['download']), onTap: () => Navigator.pop(c, 'download')),
          ],
          ListTile(
              leading: const Icon(Icons.drive_file_rename_outline),
              title: Text(s['rename']),
              onTap: () => Navigator.pop(c, 'rename')),
          ListTile(
              key: const ValueKey('sftp-perms'),
              leading: const Icon(Icons.lock_outline),
              title: Text(s['permissions']),
              trailing: e.mode == null ? null : Ltr(modeOctal(e.mode!), style: TextStyle(color: p.muted)),
              onTap: () => Navigator.pop(c, 'perms')),
          ListTile(
              leading: Icon(Icons.delete_outline, color: p.red),
              title: Text(s['delete'], style: TextStyle(color: p.red)),
              onTap: () => Navigator.pop(c, 'delete')),
        ]),
      ),
    );
    switch (v) {
      case 'open':
        await cd(joinRemote(path, e.name));
      case 'edit':
        await edit(e);
      case 'download':
        await download(e);
      case 'dlfolder':
        await downloadFolder(e);
      case 'perms':
        await permissions(e);
      case 'rename':
        await rename(e);
      case 'delete':
        await delete(e);
    }
  }

  Future<void> _tap(RemoteEntry e) async {
    if (e.isDir) return cd(joinRemote(path, e.name));
    return _actions(e);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    final ready = fs != null && error == null;
    return PopScope(
      // The system back button goes up one folder before leaving.
      canPop: !ready || path == '/' || path.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) cd(parentRemote(path));
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(hostTitle(widget.host), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            if (path.isNotEmpty)
              InkWell(
                key: const ValueKey('sftp-path'),
                onTap: ready ? goTo : null,
                child: Ltr(path, style: TextStyle(fontSize: 12, color: p.muted)),
              ),
          ]),
          actions: [
            if (ready) ...[
              IconButton(
                  key: const ValueKey('sftp-upload'),
                  tooltip: s['upload'],
                  icon: const Icon(Icons.upload_file),
                  onPressed: busy == null ? upload : null),
              IconButton(
                  key: const ValueKey('sftp-mkdir'),
                  tooltip: s['newFolder'],
                  icon: const Icon(Icons.create_new_folder_outlined),
                  onPressed: busy == null ? newFolder : null),
              IconButton(tooltip: s['refresh'], icon: const Icon(Icons.refresh), onPressed: refresh),
              PopupMenuButton<String>(
                key: const ValueKey('sftp-more'),
                enabled: busy == null,
                onSelected: (v) {
                  if (v == 'goto') goTo();
                  if (v == 'upfolder') uploadFolder();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(key: const ValueKey('sftp-goto'), value: 'goto', child: Text(s['goToPath'])),
                  PopupMenuItem(key: const ValueKey('sftp-upfolder'), value: 'upfolder', child: Text(s['uploadFolder'])),
                ],
              ),
            ],
          ],
          bottom: busy != null || loading
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3), child: LinearProgressIndicator(minHeight: 3, color: p.accent))
              : null,
        ),
        body: Column(children: [
          if (busy != null)
            Container(
              width: double.infinity,
              color: p.surface,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(busy!, style: TextStyle(color: p.muted, fontSize: 13)),
            ),
          Expanded(child: _body(s, p)),
        ]),
      ),
    );
  }

  Widget _body(S s, Palette p) {
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.error_outline, color: p.red, size: 40),
            const SizedBox(height: 12),
            Text(s.f('sftpFailed', {'msg': error!}), textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.tonal(onPressed: _connect, child: Text(s['reconnect'])),
          ]),
        ),
      );
    }
    if (fs == null) return const Center(child: CircularProgressIndicator());
    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView(key: const ValueKey('sftp-list'), padding: const EdgeInsets.only(bottom: 40), children: [
        if (path != '/')
          ListTile(
            key: const ValueKey('sftp-up'),
            leading: Icon(Icons.drive_folder_upload, color: p.muted),
            title: Text(s['goUp']),
            subtitle: Ltr(parentRemote(path), style: TextStyle(color: p.muted, fontSize: 12)),
            onTap: () => cd(parentRemote(path)),
          ),
        if (entries.isEmpty && !loading)
          Padding(
            padding: const EdgeInsets.all(32),
            child: Text(s['emptyFolder'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
          ),
        for (final e in entries)
          ListTile(
            key: ValueKey('sftp-${e.name}'),
            leading: Icon(e.isDir ? Icons.folder_rounded : Icons.insert_drive_file_outlined,
                color: e.isDir ? p.amber : p.muted),
            title: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Ltr(e.name, style: const TextStyle(fontSize: 14.5)),
            ),
            subtitle: e.isDir && e.mode == null
                ? null
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Ltr(
                        [if (!e.isDir) formatSize(e.size), if (e.mode != null) modeString(e.mode!)].join('  '),
                        style: TextStyle(color: p.muted, fontSize: 12)),
                  ),
            trailing: IconButton(
              icon: Icon(Icons.more_vert, color: p.muted),
              onPressed: () => _actions(e),
            ),
            onTap: () => _tap(e),
            onLongPress: () => _actions(e),
          ),
      ]),
    );
  }
}

/// Owner / group / others x read / write / run checkboxes plus the octal
/// number; returns the new permission bits.
class PermissionsDialog extends StatefulWidget {
  const PermissionsDialog({super.key, required this.name, required this.mode});
  final String name;
  final int mode;
  @override
  State<PermissionsDialog> createState() => _PermissionsDialogState();
}

class _PermissionsDialogState extends State<PermissionsDialog> {
  late int mode = widget.mode & 0x1ff;
  late final octal = TextEditingController(text: modeOctal(mode));

  void _set(int bit, bool on) => setState(() {
        mode = on ? mode | bit : mode & ~bit;
        octal.text = modeOctal(mode);
      });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final rows = [('owner', 6), ('group', 3), ('others', 0)];
    final cols = [('read', 2), ('write', 1), ('execute', 0)];
    return AlertDialog(
      title: Text(s['permissions']),
      scrollable: true,
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Ltr(widget.name, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Table(
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          children: [
            TableRow(children: [
              const SizedBox(),
              for (final (k, _) in cols) Center(child: Text(s['perm_$k'], style: const TextStyle(fontSize: 12))),
            ]),
            for (final (rk, shift) in rows)
              TableRow(children: [
                Text(s['perm_$rk'], style: const TextStyle(fontSize: 13)),
                for (final (ck, b) in cols)
                  Checkbox(
                    key: ValueKey('perm-$rk-$ck'),
                    value: mode & (1 << (shift + b)) != 0,
                    onChanged: (v) => _set(1 << (shift + b), v ?? false),
                  ),
              ]),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const ValueKey('perm-octal'),
          controller: octal,
          textDirection: TextDirection.ltr,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: s['permNumber'], helperText: modeString(mode)),
          onChanged: (v) {
            final m = parseMode(v);
            if (m != null) setState(() => mode = m);
          },
        ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s['cancel'])),
        FilledButton(key: const ValueKey('perm-save'), onPressed: () => Navigator.pop(context, mode), child: Text(s['save'])),
      ],
    );
  }
}

/// Editor for small remote text files: find / replace, undo / redo, and a
/// local snapshot of the server's version before every save.
class TextEditorScreen extends StatefulWidget {
  const TextEditorScreen(
      {super.key, this.fs, required this.path, required this.initial, this.hostId = '', this.writer});
  final RemoteFs? fs;
  final String path;
  final String initial;

  /// Snapshots are kept per server.
  final String hostId;

  /// Test hook: writes the file instead of [fs].
  final Future<void> Function(String path, String text)? writer;
  @override
  State<TextEditorScreen> createState() => _TextEditorScreenState();
}

class _TextEditorScreenState extends State<TextEditorScreen> {
  late final c = TextEditingController(text: widget.initial);
  final undo = UndoHistoryController();
  final focus = FocusNode();
  final findCtl = TextEditingController(), replCtl = TextEditingController();
  late String saved = widget.initial;
  bool saving = false;
  bool finding = false;
  bool caseSensitive = false;
  List<int> matches = const [];
  int current = -1;

  bool get dirty => c.text != saved;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    findCtl.addListener(_search);
  }

  void _changed() {
    if (finding) {
      _search(keepCurrent: true);
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    c.dispose();
    undo.dispose();
    focus.dispose();
    findCtl.dispose();
    replCtl.dispose();
    super.dispose();
  }

  void _search({bool keepCurrent = false}) {
    final m = findMatches(c.text, findCtl.text, caseSensitive: caseSensitive);
    setState(() {
      matches = m;
      if (m.isEmpty) {
        current = -1;
      } else if (!keepCurrent || current < 0 || current >= m.length) {
        current = nextMatch(m, c.selection.isValid ? c.selection.start : 0);
      }
    });
  }

  void _select(int i) {
    if (matches.isEmpty) return;
    final n = (i + matches.length) % matches.length;
    setState(() => current = n);
    c.selection = TextSelection(baseOffset: matches[n], extentOffset: matches[n] + findCtl.text.length);
  }

  void _replaceOne() {
    if (current < 0 || matches.isEmpty) return;
    final at = matches[current], q = findCtl.text;
    final t = c.text;
    c.value = TextEditingValue(
        text: t.replaceRange(at, at + q.length, replCtl.text),
        selection: TextSelection.collapsed(offset: at + replCtl.text.length));
    _search();
    if (matches.isNotEmpty) _select(nextMatch(matches, at + replCtl.text.length));
  }

  void _replaceAll() {
    final (t, n) = replaceAllMatches(c.text, findCtl.text, replCtl.text, caseSensitive: caseSensitive);
    if (n == 0) return;
    c.value = TextEditingValue(text: t, selection: const TextSelection.collapsed(offset: 0));
    _search();
    toast(context, S.of(context).f('replacedN', {'n': S.of(context).num(n)}));
  }

  Future<bool> save() async {
    final s = S.of(context);
    setState(() => saving = true);
    try {
      final t = c.text;
      // keep the version that is about to be overwritten on this device
      try {
        await takeSnapshot(widget.hostId, widget.path, saved);
      } catch (e) {
        debugPrint('snapshot failed: $e');
      }
      await (widget.writer ?? widget.fs!.writeTextAtomic)(widget.path, t);
      saved = t;
      if (mounted) toast(context, s['fileSaved']);
      return true;
    } catch (e) {
      if (mounted) toast(context, s.f('opFailed', {'msg': e is SftpStatusError ? e.message : '$e'}));
      return false;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _snapshots() async {
    final s = S.of(context);
    final p = context.pal;
    final list = await listSnapshots(widget.hostId, widget.path);
    if (!mounted) return;
    final pick = await showModalBottomSheet<Snapshot>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
              child: Text(s['snapshots'], style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
              child: Text(s['snapshotsHint'], style: TextStyle(color: p.muted, fontSize: 12.5)),
            ),
            if (list.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(s['snapshotsNone'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
              ),
            for (final (i, sn) in list.indexed)
              ListTile(
                key: ValueKey('snap-$i'),
                leading: const Icon(Icons.history),
                title: Ltr(sn.time.toLocal().toString().substring(0, 19), style: const TextStyle(fontSize: 14)),
                subtitle: Ltr(formatSize(sn.size), style: TextStyle(color: p.muted, fontSize: 12)),
                trailing: Text(s['restore'], style: TextStyle(color: p.accent, fontWeight: FontWeight.w700)),
                onTap: () => Navigator.pop(ctx, sn),
              ),
          ]),
        ),
      ),
    );
    if (pick == null || !mounted) return;
    final text = await pick.file.readAsString();
    c.value = TextEditingValue(text: text, selection: const TextSelection.collapsed(offset: 0));
    if (mounted) toast(context, s['snapshotLoaded']);
  }

  Widget _findBar(S s, Palette p) {
    final has = findCtl.text.isNotEmpty;
    final count = !has ? '' : (matches.isEmpty ? s['findNone'] : '${s.num(current + 1)}/${s.num(matches.length)}');
    return Material(
      color: p.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(
              child: TextField(
                key: const ValueKey('find-field'),
                controller: findCtl,
                autofocus: true,
                textDirection: TextDirection.ltr,
                autocorrect: false,
                enableSuggestions: false,
                style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
                decoration: InputDecoration(isDense: true, hintText: s['findHint'], suffixText: count),
                onSubmitted: (_) => _select(current + 1),
              ),
            ),
            IconButton(
                key: const ValueKey('find-case'),
                tooltip: s['matchCase'],
                isSelected: caseSensitive,
                icon: Icon(Icons.text_fields, color: caseSensitive ? p.accent : p.muted),
                onPressed: () {
                  caseSensitive = !caseSensitive;
                  _search();
                }),
            IconButton(
                key: const ValueKey('find-prev'),
                tooltip: s['findPrev'],
                icon: const Icon(Icons.keyboard_arrow_up),
                onPressed: matches.isEmpty ? null : () => _select(current - 1)),
            IconButton(
                key: const ValueKey('find-next'),
                tooltip: s['findNext'],
                icon: const Icon(Icons.keyboard_arrow_down),
                onPressed: matches.isEmpty ? null : () => _select(current + 1)),
          ]),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: TextField(
                key: const ValueKey('replace-field'),
                controller: replCtl,
                textDirection: TextDirection.ltr,
                autocorrect: false,
                enableSuggestions: false,
                style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
                decoration: InputDecoration(isDense: true, hintText: s['replaceWith']),
              ),
            ),
            IconButton(
                key: const ValueKey('replace-one'),
                tooltip: s['replace'],
                icon: const Icon(Icons.find_replace),
                onPressed: matches.isEmpty ? null : _replaceOne),
            IconButton(
                key: const ValueKey('replace-all'),
                tooltip: s['replaceAll'],
                icon: const Icon(Icons.done_all),
                onPressed: matches.isEmpty ? null : _replaceAll),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final nav = Navigator.of(context);
        if (await confirm(context, s['unsavedTitle'], s['unsavedBody'], ok: s['discard'], danger: true)) {
          saved = c.text;
          nav.pop();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Ltr(widget.path.split('/').last, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          actions: [
            ValueListenableBuilder<UndoHistoryValue>(
              valueListenable: undo,
              builder: (_, v, __) => Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                    key: const ValueKey('editor-undo'),
                    tooltip: s['undo'],
                    icon: const Icon(Icons.undo),
                    onPressed: v.canUndo ? undo.undo : null),
                IconButton(
                    key: const ValueKey('editor-redo'),
                    tooltip: s['redo'],
                    icon: const Icon(Icons.redo),
                    onPressed: v.canRedo ? undo.redo : null),
              ]),
            ),
            IconButton(
              key: const ValueKey('editor-find'),
              tooltip: s['findReplace'],
              isSelected: finding,
              icon: Icon(Icons.find_replace, color: finding ? p.accent : null),
              onPressed: () => setState(() {
                finding = !finding;
                if (finding) _search();
              }),
            ),
            PopupMenuButton<String>(
              key: const ValueKey('editor-menu'),
              onSelected: (v) => _snapshots(),
              itemBuilder: (_) => [
                PopupMenuItem(key: const ValueKey('editor-snapshots'), value: 'snap', child: Text(s['snapshots'])),
              ],
            ),
            IconButton(
              key: const ValueKey('editor-save'),
              tooltip: s['save'],
              icon: Icon(Icons.save_outlined, color: saving || !dirty ? null : p.accent),
              onPressed: saving || !dirty ? null : save,
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: Column(children: [
          if (finding) _findBar(s, p),
          Expanded(
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: TextField(
                key: const ValueKey('editor-field'),
                controller: c,
                focusNode: focus,
                undoController: undo,
                expands: true,
                maxLines: null,
                minLines: null,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.multiline,
                textAlignVertical: TextAlignVertical.top,
                style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13, color: p.text),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: EdgeInsets.all(12),
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
