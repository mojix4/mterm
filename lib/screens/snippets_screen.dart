import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../command_library.dart';
import '../l10n.dart';
import '../library_sync.dart';
import '../models.dart';
import '../privacy.dart';
import '../session.dart';
import '../store.dart';
import '../themes.dart';
import 'broadcast_screen.dart';
import 'common.dart';
import 'gh_command_screen.dart';
import 'key_panel.dart' show fillSnippetVars;

class SnippetsScreen extends StatefulWidget {
  const SnippetsScreen({super.key});
  @override
  State<SnippetsScreen> createState() => _SnippetsScreenState();
}

class _SnippetsScreenState extends State<SnippetsScreen> {
  String q = '';

  /// false = the user's own commands, true = the built-in ready commands.
  bool ready = false;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([Store.i, LibrarySync.i]),
      builder: (context, _) {
        final s = S.of(context);
        final p = context.pal;
        return Scaffold(
          appBar: AppBar(title: Text(s['navSnippets']), actions: [
            IconButton(
              key: const ValueKey('snippets-broadcast'),
              tooltip: s['broadcast'],
              icon: const Icon(Icons.podcasts),
              onPressed: () => openBroadcast(context),
            ),
            const SizedBox(width: 4),
          ]),
          floatingActionButton: ready
              ? null
              : FloatingActionButton(
                  heroTag: 'fab_snips',
                  onPressed: () => edit(context, null),
                  backgroundColor: p.accent,
                  foregroundColor: Colors.white,
                  child: const Icon(Icons.add),
                ),
          body: ListView(
              key: const ValueKey('snippets-list'),
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 100),
              children: [
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(value: false, label: Text(s['myCommands']), icon: const Icon(Icons.bolt)),
                    ButtonSegment(value: true, label: Text(s['readyCommands']), icon: const Icon(Icons.auto_awesome)),
                  ],
                  selected: {ready},
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => setState(() => ready = v.first),
                ),
                const SizedBox(height: 12),
                TextField(
                  onChanged: (v) => setState(() => q = v.trim().toLowerCase()),
                  decoration: InputDecoration(hintText: s['search'], prefixIcon: Icon(Icons.search, color: p.muted)),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 14, 8, 0),
                  child: Text(ready ? s['readyHint'] : s['snippetsHint'],
                      style: TextStyle(color: p.muted, fontSize: 12.5)),
                ),
                if (ready) ..._readyList(s, p) else ..._myList(s, p),
              ]),
        );
      },
    );
  }

  List<Widget> _myList(S s, Palette p) {
    final items = Store.i.snippets
        .where((x) => q.isEmpty || x.name.toLowerCase().contains(q) || x.cmd.toLowerCase().contains(q))
        .toList();
    // folders (packages) in name order, commands without a folder first
    final folders = <String>{for (final x in items) x.folder}.toList()
      ..sort((a, b) => a.isEmpty ? -1 : (b.isEmpty ? 1 : a.toLowerCase().compareTo(b.toLowerCase())));
    return [
      if (items.isEmpty)
        _nothing(s, p)
      else
        for (final f in folders)
          Section(key: ValueKey('folder-$f'), title: f.isEmpty ? null : f, children: [
            for (final sn in items.where((x) => x.folder == f))
              ListTile(
                leading: _bolt(p),
                title: Text(sn.name, style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Ltr(sn.cmd, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: p.muted)),
                ),
                trailing: Icon(Icons.play_arrow_rounded, color: p.green),
                onTap: () => _run(sn.cmd),
                onLongPress: () => edit(context, sn),
              ),
          ]),
      Padding(
        padding: const EdgeInsets.all(12),
        child: Text(s['holdToEdit'], textAlign: TextAlign.center, style: TextStyle(color: p.muted, fontSize: 12)),
      ),
    ];
  }

  List<Widget> _readyList(S s, Palette p) {
    final lib = LibrarySync.i.library;
    bool match(LibCommand c) =>
        q.isEmpty ||
        c.title(s.code).toLowerCase().contains(q) ||
        c.description(s.code).toLowerCase().contains(q) ||
        c.cmd.toLowerCase().contains(q);
    final out = <Widget>[_libraryStatus(s, p)];
    var any = false;
    for (final cat in lib.categories) {
      final items = lib.commands.where((c) => c.category == cat.id && match(c)).toList();
      if (items.isEmpty) continue;
      any = true;
      out.add(Section(title: cat.name(s.code), children: [
        if (q.isEmpty && cat.description(s.code).isNotEmpty)
          Padding(
            key: ValueKey('cat-desc-${cat.id}'),
            padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 16, 2),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(cat.description(s.code), style: TextStyle(color: p.muted, fontSize: 12)),
            ),
          ),
        for (final c in items)
          ListTile(
            key: ValueKey('builtin-${c.id}'),
            leading: _bolt(p, ready: true),
            title: Text(c.title(s.code), style: const TextStyle(fontWeight: FontWeight.w700)),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(c.description(s.code),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.muted, fontSize: 12.5)),
              const SizedBox(height: 2),
              // Commands are always left-to-right, even in fa/ar.
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Ltr(c.cmd, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: p.muted)),
              ),
            ]),
            trailing: Icon(Icons.more_horiz, color: p.muted),
            onTap: () => _builtinActions(c),
          ),
      ]));
    }
    final gh = _ghList(s, p);
    if (!any && gh.isEmpty) out.add(_nothing(s, p));
    out.addAll(_ghSection(s, p, gh));
    return out;
  }

  /// "Updated …" line with the manual Update now button.
  Widget _libraryStatus(S s, Palette p) {
    final sync = LibrarySync.i;
    final at = sync.lastUpdated;
    final text = at == null ? s['libBuiltin'] : s.f('libUpdatedAt', {'date': s.date(at.toLocal())});
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(8, 8, 0, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.cloud_sync_outlined, size: 18, color: p.muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                key: const ValueKey('lib-updated'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12.5, color: p.text)),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 170),
            child: TextButton.icon(
              key: const ValueKey('lib-update-now'),
              onPressed: sync.busy ? null : _updateNow,
              icon: sync.busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh, size: 18),
              label: Text(s['libUpdateNow'], maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
        ]),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 26, end: 8),
          child: Text(s['libAutoHint'], style: TextStyle(fontSize: 11.5, color: p.muted)),
        ),
      ]),
    );
  }

  Future<void> _updateNow() async {
    final s = S.of(context);
    final r = await LibrarySync.i.check();
    if (!mounted) return;
    toast(
        context,
        switch (r) {
          LibraryCheck.updated => s['libUpdated'],
          LibraryCheck.upToDate => s['libUpToDate'],
          _ => s['libUpdateFailed'],
        });
  }

  List<GhCommand> _ghList(S s, Palette p) => Store.i.ghCommands
      .where((c) =>
          q.isEmpty ||
          c.name.toLowerCase().contains(q) ||
          c.description.toLowerCase().contains(q) ||
          c.repo.toLowerCase().contains(q) ||
          c.cmd.toLowerCase().contains(q))
      .toList();

  List<Widget> _ghSection(S s, Palette p, List<GhCommand> items) => [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(8, 18, 0, 0),
          child: Row(children: [
            Expanded(
              child: Text(s['ghTitle'], style: TextStyle(color: p.muted, fontSize: 13, fontWeight: FontWeight.w700)),
            ),
            TextButton.icon(
              key: const ValueKey('gh-add'),
              onPressed: () => openGhEditor(context, null),
              icon: const Icon(Icons.add, size: 18),
              label: Text(s['ghAdd']),
            ),
          ]),
        ),
        Section(children: [
          if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(s['ghHint'], style: TextStyle(color: p.muted, fontSize: 12.5)),
            ),
          for (final c in items)
            ListTile(
              key: ValueKey('gh-${c.id}'),
              leading: Container(
                width: 40,
                height: 40,
                decoration:
                    BoxDecoration(color: p.green.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(12)),
                child: Icon(c.fromRepo ? Icons.code : Icons.terminal, color: p.green),
              ),
              title: Row(children: [
                Flexible(
                  child: Text(c.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
                if (c.changed) ...[
                  const SizedBox(width: 6),
                  Container(
                    key: ValueKey('gh-changed-${c.id}'),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration:
                        BoxDecoration(color: p.amber.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(6)),
                    child: Text(s['ghChanged'],
                        style: TextStyle(color: p.amber, fontSize: 11, fontWeight: FontWeight.w700)),
                  ),
                ],
              ]),
              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (c.description.isNotEmpty || c.fromRepo)
                  Text(c.description.isNotEmpty ? c.description : s.f('ghFromRepo', {'repo': c.repo}),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: p.muted, fontSize: 12.5)),
                if (c.missing) Text(s['ghMissing'], style: TextStyle(color: p.red, fontSize: 12)),
                const SizedBox(height: 2),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Ltr(c.cmd, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: p.muted)),
                ),
              ]),
              trailing: Icon(Icons.play_arrow_rounded, color: p.green),
              onTap: () => _runGh(c),
              onLongPress: () => openGhEditor(context, c),
            ),
        ]),
        if (items.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(s['holdToEdit'], textAlign: TextAlign.center, style: TextStyle(color: p.muted, fontSize: 12)),
          ),
      ];

  /// Runs a GitHub command; a changed README text must be approved first.
  Future<void> _runGh(GhCommand c) async {
    var cur = c;
    if (cur.changed) {
      final r = await reviewGhChange(context, cur);
      if (r == null || !mounted) return;
      cur = r;
    }
    await _run(cur.cmd, confirmFirst: true);
  }

  Widget _nothing(S s, Palette p) => Padding(
        padding: const EdgeInsets.all(40),
        child: Text(s['nothingFound'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
      );

  Widget _bolt(Palette p, {bool ready = false}) {
    final c = ready ? p.accent : p.amber;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: c.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(12)),
      child: Icon(ready ? Icons.auto_awesome : Icons.bolt, color: c),
    );
  }

  /// Run / copy / save-to-mine sheet for a built-in command.
  Future<void> _builtinActions(LibCommand c) async {
    final s = S.of(context);
    final p = context.pal;
    final title = c.title(s.code);
    final v = await showModalBottomSheet<String>(
      context: context,
      // grow to fit long commands so the actions never end up below the fold
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(c.description(s.code), style: TextStyle(color: p.muted, fontSize: 13)),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: p.surface2, borderRadius: BorderRadius.circular(12)),
              child: SelectableText(c.cmd,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, color: p.text)),
            ),
            const SizedBox(height: 8),
            ListTile(
              leading: Icon(Icons.play_arrow_rounded, color: p.green),
              title: Text(s['run']),
              onTap: () => Navigator.pop(ctx, 'run'),
            ),
            ListTile(
              leading: Icon(Icons.copy, color: p.muted),
              title: Text(s['copy']),
              onTap: () => Navigator.pop(ctx, 'copy'),
            ),
            ListTile(
              leading: Icon(Icons.bookmark_add_outlined, color: p.accent),
              title: Text(s['saveToMine']),
              onTap: () => Navigator.pop(ctx, 'save'),
            ),
          ]),
        ),
      ),
    );
    if (!mounted || v == null) return;
    switch (v) {
      case 'run':
        await _run(c.cmd, confirmFirst: c.mustConfirm);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: c.cmd));
        if (mounted) toast(context, s['copied']);
      case 'save':
        await Store.i.upsertSnippet(Snippet(id: newId(), name: title, cmd: c.cmd));
        if (mounted) toast(context, s['savedToMine']);
    }
  }

  Future<void> _run(String cmd, {bool confirmFirst = false}) async {
    final s = S.of(context);
    final live = Sessions.i.list.where((x) => x.status == SessStatus.connected).toList();
    if (live.isEmpty) {
      toast(context, s['connectFirst']);
      return;
    }
    TermSession? target = live.length == 1 ? live.first : null;
    target ??= await showModalBottomSheet<TermSession>(
      context: context,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(s['runOnWhich'], style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          for (final x in live)
            ListTile(
              leading: HostAvatar(color: x.host.color, live: true, size: 38),
              title: Text(hostTitle(x.host)),
              onTap: () => Navigator.pop(c, x),
            ),
          const SizedBox(height: 12),
        ])),
      ),
    );
    if (target == null || !mounted) return;
    if (confirmFirst) {
      final name = hostTitle(target.host);
      final ok = await confirm(context, s['confirmRunTitle'], s.f('confirmRunBody', {'server': name}), ok: s['run']);
      if (!ok || !mounted) return;
    }
    final filled = await fillSnippetVars(context, cmd);
    if (filled == null || !mounted) return;
    openSession(context, target);
    target.run(filled);
  }

  static Future<void> edit(BuildContext context, Snippet? sn) async {
    final s = S.of(context);
    final p = context.pal;
    final name = TextEditingController(text: sn?.name ?? '');
    final cmd = TextEditingController(text: sn?.cmd ?? '');
    final folder = TextEditingController(text: sn?.folder ?? '');
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (c) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(18, 0, 18, MediaQuery.of(c).viewInsets.bottom + 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(sn == null ? s['newSnippet'] : s['editSnippet'],
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 14),
          TextField(controller: name, decoration: InputDecoration(labelText: s['name'], hintText: s['nameHint'])),
          const SizedBox(height: 12),
          TextField(
              key: const ValueKey('snip-folder-field'),
              controller: folder,
              decoration: InputDecoration(labelText: s['snippetFolder'])),
          const SizedBox(height: 12),
          TextField(
            controller: cmd,
            textDirection: TextDirection.ltr,
            minLines: 2,
            maxLines: 5,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13.5),
            decoration: InputDecoration(
                labelText: s['command'],
                hintText: 'systemctl restart xray',
                helperText: s['snippetVarsHint'],
                helperMaxLines: 3),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () async {
              if (name.text.trim().isEmpty || cmd.text.trim().isEmpty) return;
              await Store.i.upsertSnippet(Snippet(
                  id: sn?.id ?? newId(), name: name.text.trim(), cmd: cmd.text.trim(), folder: folder.text.trim()));
              if (c.mounted) Navigator.pop(c);
            },
            child: Text(s['save']),
          ),
          if (sn != null) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: () async {
                await Store.i.deleteSnippet(sn);
                if (c.mounted) Navigator.pop(c);
              },
              child: Text(s['delete'], style: TextStyle(color: p.red)),
            ),
          ],
        ]),
      ),
    );
  }
}
