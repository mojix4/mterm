// "My GitHub commands": add / edit / delete an entry (typed command, or a
// one-liner picked from a GitHub repo's README) and the approval sheet shown
// when a README's install command changed.
import 'package:flutter/material.dart';

import '../command_library.dart';
import '../l10n.dart';
import '../library_sync.dart';
import '../models.dart';
import '../session.dart' show describeError;
import '../store.dart';
import '../themes.dart';
import 'common.dart';

Future<void> openGhEditor(BuildContext context, GhCommand? c) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => GhCommandScreen(entry: c)));

/// Shows old vs new text of a changed repo command. Returns the entry as the
/// user left it (new text approved, or current text kept), or null (cancel).
Future<GhCommand?> reviewGhChange(BuildContext context, GhCommand c) async {
  final s = S.of(context);
  final p = context.pal;
  Widget code(String label, String text, Color color) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: p.surface2, borderRadius: BorderRadius.circular(10)),
          child: SelectableText(text,
              textDirection: TextDirection.ltr,
              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: p.text)),
        ),
      ]);
  final v = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(s['ghChangedTitle']),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(s.f('ghChangedBody', {'repo': c.repo}), style: const TextStyle(fontSize: 13.5, height: 1.5)),
          const SizedBox(height: 12),
          code(s['ghCurrent'], c.cmd, p.muted),
          const SizedBox(height: 10),
          code(s['ghNewText'], c.pending, p.amber),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(s['cancel'])),
        TextButton(
            key: const ValueKey('gh-keep'), onPressed: () => Navigator.pop(ctx, 'keep'), child: Text(s['ghKeepOld'])),
        FilledButton(
          key: const ValueKey('gh-approve'),
          style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
          onPressed: () => Navigator.pop(ctx, 'approve'),
          child: Text(s['ghApprove']),
        ),
      ],
    ),
  );
  if (v == null) return null;
  final r = c.copy();
  v == 'approve' ? r.approve() : r.keepCurrent();
  await Store.i.upsertGh(r);
  return r;
}

class GhCommandScreen extends StatefulWidget {
  const GhCommandScreen({super.key, this.entry});
  final GhCommand? entry;
  @override
  State<GhCommandScreen> createState() => _GhCommandScreenState();
}

class _GhCommandScreenState extends State<GhCommandScreen> {
  late final name = TextEditingController(text: widget.entry?.name ?? '');
  late final desc = TextEditingController(text: widget.entry?.description ?? '');
  late final cmd = TextEditingController(text: widget.entry?.fromRepo == true ? '' : widget.entry?.cmd ?? '');
  late final repo = TextEditingController(text: widget.entry?.fromRepo == true ? widget.entry!.repoUrl : '');
  late bool fromRepo = widget.entry?.fromRepo ?? false;

  /// One-liners read from the README (null = not read yet).
  List<String>? found;
  int picked = -1;
  bool reading = false;
  String? error;

  @override
  void dispose() {
    name.dispose();
    desc.dispose();
    cmd.dispose();
    repo.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final s = S.of(context);
    final r = parseGithubRepo(repo.text);
    if (r == null) {
      setState(() => error = s['ghBadRepo']);
      return;
    }
    setState(() {
      reading = true;
      error = null;
      found = null;
      picked = -1;
    });
    try {
      final list = await LibrarySync.i.readmeCommands(r);
      if (!mounted) return;
      final cur = widget.entry?.cmd;
      setState(() {
        found = list;
        picked = cur != null && list.contains(cur) ? list.indexOf(cur) : (list.length == 1 ? 0 : -1);
        if (list.isEmpty) error = s['ghNoneFound'];
      });
    } catch (e) {
      if (mounted) setState(() => error = s.f('ghReadmeFailed', {'msg': describeError(e, s)}));
    } finally {
      if (mounted) setState(() => reading = false);
    }
  }

  Future<void> _save() async {
    final s = S.of(context);
    if (name.text.trim().isEmpty) {
      toast(context, s['ghNeedName']);
      return;
    }
    final old = widget.entry;
    GhCommand out;
    if (fromRepo) {
      final r = parseGithubRepo(repo.text);
      if (r == null) {
        setState(() => error = s['ghBadRepo']);
        return;
      }
      final list = found;
      String? text;
      if (list != null && picked >= 0 && picked < list.length) {
        text = list[picked];
      } else if (old != null && old.fromRepo && old.repo == r) {
        text = old.cmd; // unchanged repo, nothing re-picked
      }
      if (text == null) {
        toast(context, s['ghPickFirst']);
        return;
      }
      out = (old?.copy() ?? GhCommand(id: newId(), name: '', cmd: ''))
        ..repo = r
        ..cmd = text
        ..pick = picked >= 0 ? picked : (old?.pick ?? 0);
      if (list != null) {
        out
          ..pending = ''
          ..ignored = ''
          ..missing = false
          ..checked = DateTime.now().toIso8601String();
      }
    } else {
      final text = cmd.text.trim();
      if (text.isEmpty) {
        toast(context, s['ghNeedCommand']);
        return;
      }
      if (text.contains('\n')) {
        toast(context, s['ghOneLine']);
        return;
      }
      out = (old?.copy() ?? GhCommand(id: newId(), name: '', cmd: ''))
        ..repo = ''
        ..cmd = text
        ..pending = ''
        ..ignored = ''
        ..missing = false;
    }
    out
      ..name = name.text.trim()
      ..description = desc.text.trim();
    await Store.i.upsertGh(out);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _delete() async {
    final s = S.of(context);
    final e = widget.entry!;
    if (!await confirm(context, s['delete'], s.f('ghDeleteBody', {'name': e.name}), ok: s['delete'], danger: true)) {
      return;
    }
    await Store.i.deleteGh(e);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    final list = found;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.entry == null ? s['ghNew'] : s['ghEdit'], style: const TextStyle(fontSize: 18)),
        actions: [
          if (widget.entry != null)
            IconButton(
                key: const ValueKey('gh-delete'),
                tooltip: s['delete'],
                icon: Icon(Icons.delete_outline, color: p.red),
                onPressed: _delete),
        ],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
        TextField(
            key: const ValueKey('gh-name'),
            controller: name,
            decoration: InputDecoration(labelText: s['name'], hintText: s['nameHint'])),
        const SizedBox(height: 12),
        TextField(
            key: const ValueKey('gh-desc'),
            controller: desc,
            decoration: InputDecoration(labelText: s['ghDescOptional'])),
        const SizedBox(height: 14),
        SegmentedButton<bool>(
          key: const ValueKey('gh-source'),
          showSelectedIcon: false,
          segments: [
            ButtonSegment(value: false, label: Text(s['ghSourceCommand']), icon: const Icon(Icons.terminal)),
            ButtonSegment(value: true, label: Text(s['ghSourceRepo']), icon: const Icon(Icons.code)),
          ],
          selected: {fromRepo},
          onSelectionChanged: (v) => setState(() {
            fromRepo = v.first;
            error = null;
          }),
        ),
        const SizedBox(height: 14),
        if (!fromRepo)
          TextField(
            key: const ValueKey('gh-cmd'),
            controller: cmd,
            textDirection: TextDirection.ltr,
            minLines: 2,
            maxLines: 6,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
            decoration: InputDecoration(labelText: s['command'], hintText: 'bash <(curl -Ls https://…)'),
          )
        else ...[
          TextField(
            key: const ValueKey('gh-repo'),
            controller: repo,
            textDirection: TextDirection.ltr,
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: s['ghRepoUrl'], hintText: 'github.com/owner/repo'),
            onSubmitted: (_) => _read(),
          ),
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            key: const ValueKey('gh-read'),
            onPressed: reading ? null : _read,
            icon: reading
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.download_outlined),
            label: Text(s['ghReadReadme']),
          ),
          if (widget.entry?.fromRepo == true && list == null) ...[
            const SizedBox(height: 12),
            Text(s['ghCurrent'], style: TextStyle(color: p.muted, fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: p.surface2, borderRadius: BorderRadius.circular(10)),
              child: Text(widget.entry!.cmd,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: p.text)),
            ),
          ],
          if (list != null && list.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(s['ghPickOne'], style: TextStyle(color: p.muted, fontSize: 13, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            for (var i = 0; i < list.length; i++)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: picked == i ? p.accent : p.line, width: picked == i ? 2 : 1),
                ),
                child: InkWell(
                  key: ValueKey('gh-pick-$i'),
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => setState(() => picked = i),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(children: [
                      Icon(picked == i ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                          color: picked == i ? p.accent : p.muted, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(list[i],
                            textDirection: TextDirection.ltr,
                            style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: p.text)),
                      ),
                    ]),
                  ),
                ),
              ),
          ],
        ],
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(error!, key: const ValueKey('gh-error'), style: TextStyle(color: p.red, fontSize: 13)),
          ),
        const SizedBox(height: 10),
        Text(s['ghSafetyHint'], style: TextStyle(color: p.muted, fontSize: 12, height: 1.5)),
        const SizedBox(height: 16),
        FilledButton(key: const ValueKey('gh-save'), onPressed: _save, child: Text(s['save'])),
      ]),
    );
  }
}
