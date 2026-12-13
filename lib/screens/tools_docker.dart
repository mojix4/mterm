part of 'tools_screen.dart';

// ---------------------------------------------------------------------------
// Docker (only shown when the server has docker)

class DockerTab extends StatefulWidget {
  const DockerTab({super.key, required this.conn, this.session});
  final ToolConn conn;
  final TermSession? session;
  @override
  State<DockerTab> createState() => _DockerTabState();
}

enum _ImgFilter { all, inUse, unused, dangling }

class _DockerTabState extends State<DockerTab> with _Loader<DockerTab, DockerOverview> {
  bool images = false;
  _ImgFilter filter = _ImgFilter.all;

  @override
  Future<DockerOverview> load() async =>
      parseDockerOverview((await widget.conn.run(dockerOverviewCommand, timeout: const Duration(seconds: 40))).output);

  Future<void> _act(String cmd, {Duration timeout = const Duration(seconds: 60)}) async {
    final s = S.of(context);
    try {
      final r = await widget.conn.run(cmd, timeout: timeout);
      if (!mounted) return;
      final out = r.output.trim();
      if (r.ok) {
        toast(context, s['actionDone']);
      } else {
        await showOutput(context, s['opFailedTitle'], out.isEmpty ? 'exit ${r.exitCode}' : out);
      }
    } catch (e) {
      if (mounted) toast(context, s.f('opFailed', {'msg': describeError(e, s)}));
    }
    if (mounted) reload();
  }

  void _shell(DContainer c) {
    openHost(context, widget.conn.host, command: dockerShellCommand(c.id));
  }

  Future<void> _container(DContainer c) async {
    final s = S.of(context);
    final p = context.pal;
    final v = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Ltr('${c.name} · ${c.shortId}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
            ),
            if (c.running)
              ListTile(
                  key: const ValueKey('dk-shell'),
                  leading: Icon(Icons.terminal, color: p.accent),
                  title: Text(s['dockerShell']),
                  subtitle: Text(s['dockerShellHint'], style: TextStyle(color: p.muted, fontSize: 12)),
                  onTap: () => Navigator.pop(ctx, 'shell')),
            ListTile(
                key: const ValueKey('dk-logs'),
                leading: const Icon(Icons.article_outlined),
                title: Text(s['svcLogs']),
                onTap: () => Navigator.pop(ctx, 'logs')),
            if (!c.running)
              ListTile(
                  key: const ValueKey('dk-start'),
                  leading: Icon(Icons.play_arrow_rounded, color: p.green),
                  title: Text(s['svcStart']),
                  onTap: () => Navigator.pop(ctx, 'start')),
            ListTile(
                key: const ValueKey('dk-restart'),
                leading: Icon(Icons.restart_alt, color: p.amber),
                title: Text(s['svcRestart']),
                onTap: () => Navigator.pop(ctx, 'restart')),
            if (c.running)
              ListTile(
                  key: const ValueKey('dk-stop'),
                  leading: Icon(Icons.stop_rounded, color: p.red),
                  title: Text(s['svcStop'], style: TextStyle(color: p.red)),
                  onTap: () => Navigator.pop(ctx, 'stop')),
            if (!c.running)
              ListTile(
                  key: const ValueKey('dk-rm'),
                  leading: Icon(Icons.delete_outline, color: p.red),
                  title: Text(s['dockerRemoveContainer'], style: TextStyle(color: p.red)),
                  onTap: () => Navigator.pop(ctx, 'rm')),
          ]),
        ),
      ),
    );
    if (v == null || !mounted) return;
    switch (v) {
      case 'shell':
        _shell(c);
      case 'logs':
        await Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => LogViewerScreen(title: c.name, conn: widget.conn, command: dockerLogsCommand(c.id))));
      case 'start':
        await _act(dockerActionCommand(c.id, 'start'));
      case 'rm':
        if (await confirm(context, s['dockerRemoveContainer'], s.f('dockerRemoveContainerBody', {'name': c.name}),
                ok: s['delete'], danger: true) &&
            mounted) {
          await _act(dockerRemoveContainerCommand(c.id));
        }
      default:
        final label = v == 'stop' ? s['svcStop'] : s['svcRestart'];
        final body = s.f(v == 'stop' ? 'svcConfirmStop' : 'svcConfirmRestart', {'name': c.name});
        if (await confirm(context, label, body, ok: label, danger: true) && mounted) {
          await _act(dockerActionCommand(c.id, v));
        }
    }
  }

  Future<void> _stack(ComposeStack st) async {
    final s = S.of(context);
    final p = context.pal;
    final ok = isValidComposePath(st.configFile);
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 2),
            child: Ltr(st.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Ltr(st.configFile.isEmpty ? '–' : st.configFile, style: TextStyle(color: p.muted, fontSize: 12)),
          ),
          if (!ok)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(s['dockerNoComposeFile'], style: TextStyle(color: p.muted)),
            )
          else ...[
            ListTile(
                key: const ValueKey('dk-edit-compose'),
                leading: Icon(Icons.edit_note, color: p.accent),
                title: Text(s['dockerEditCompose']),
                onTap: () => Navigator.pop(ctx, 'edit')),
            ListTile(
                key: const ValueKey('dk-recreate'),
                leading: Icon(Icons.cloud_download_outlined, color: p.amber),
                title: Text(s['dockerPullRecreate']),
                subtitle: Text(s['dockerPullRecreateHint'], style: TextStyle(color: p.muted, fontSize: 12)),
                onTap: () => Navigator.pop(ctx, 'recreate')),
          ],
        ]),
      ),
    );
    if (v == null || !mounted) return;
    if (v == 'edit') {
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => ComposeEditorScreen(conn: widget.conn, path: st.configFile, stack: st.name)));
      if (mounted) reload();
    } else if (await confirm(context, s['dockerPullRecreate'], s.f('dockerPullRecreateBody', {'name': st.name}),
            ok: s['dockerPullRecreate'], danger: true) &&
        mounted) {
      await _act(composePullRecreateCommand(st.configFile), timeout: const Duration(minutes: 10));
    }
  }

  Future<void> _pull() async {
    final s = S.of(context);
    final v = await askFields(context,
        title: s['dockerPull'],
        ok: s['dockerPull'],
        okKey: 'dk-pull-go',
        fields: const [(key: 'dk-pull-ref', label: '', hint: 'nginx:alpine', keyboard: TextInputType.text)]);
    final ref = v?.first.trim();
    if (ref == null || ref.isEmpty || !mounted) return;
    if (!isValidImageRef(ref)) {
      toast(context, s['dockerBadRef']);
      return;
    }
    toast(context, s.f('dockerPulling', {'ref': ref}));
    await _act(dockerPullCommand(ref), timeout: const Duration(minutes: 10));
  }

  Future<void> _prune() async {
    final s = S.of(context);
    final p = context.pal;
    final v = await showModalBottomSheet<bool>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              key: const ValueKey('dk-prune-dangling'),
              leading: Icon(Icons.cleaning_services_outlined, color: p.amber),
              title: Text(s['dockerPruneDangling']),
              onTap: () => Navigator.pop(ctx, false)),
          ListTile(
              key: const ValueKey('dk-prune-all'),
              leading: Icon(Icons.delete_sweep_outlined, color: p.red),
              title: Text(s['dockerPruneUnused'], style: TextStyle(color: p.red)),
              subtitle: Text(s['dockerPruneUnusedHint'], style: TextStyle(color: p.muted, fontSize: 12)),
              onTap: () => Navigator.pop(ctx, true)),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    if (await confirm(context, s['dockerPrune'], v ? s['dockerPruneUnusedBody'] : s['dockerPruneDanglingBody'],
            ok: s['dockerPrune'], danger: true) &&
        mounted) {
      await _act(dockerPruneImagesCommand(all: v), timeout: const Duration(minutes: 5));
    }
  }

  Future<void> _image(DImage img) async {
    final s = S.of(context);
    final body = img.inUse
        ? s.f('dockerImageInUseBody', {'ref': img.ref, 'names': img.containers.join(', ')})
        : s.f('dockerRemoveImageBody', {'ref': img.ref});
    if (await confirm(context, s['dockerRemoveImage'], body, ok: s['delete'], danger: true) && mounted) {
      await _act(dockerRemoveImageCommand(img.dangling ? shortDockerId(img.id) : img.ref));
    }
  }

  Widget _dot(Palette p, bool running) => Container(
      width: 10, height: 10, decoration: BoxDecoration(shape: BoxShape.circle, color: running ? p.green : p.muted));

  Widget _ctrTile(DContainer c, Palette p) => ListTile(
        key: ValueKey('dk-ctr-${c.name}'),
        dense: true,
        leading: _dot(p, c.running),
        title: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Ltr(c.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14))),
        subtitle: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Ltr('${c.image} · ${c.status}', style: TextStyle(color: p.muted, fontSize: 12))),
        onTap: () => _container(c),
      );

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 0),
        child: Row(children: [
          Expanded(
            child: SegmentedButton<bool>(
              key: const ValueKey('dk-kind'),
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: false, label: Text(s['dockerContainers'])),
                ButtonSegment(value: true, label: Text(s['dockerImages'])),
              ],
              selected: {images},
              onSelectionChanged: (v) => setState(() => images = v.first),
            ),
          ),
          IconButton(tooltip: s['refresh'], icon: const Icon(Icons.refresh), onPressed: reload),
        ]),
      ),
      if (loading && data != null)
        Padding(padding: const EdgeInsets.only(top: 6), child: LinearProgressIndicator(minHeight: 2, color: p.accent)),
      Expanded(
        child: body((d) {
          final items = <Widget>[];
          if (!d.hasDocker) {
            items.add(Padding(
                padding: const EdgeInsets.all(28),
                child: Text(s['dockerNone'], textAlign: TextAlign.center, style: TextStyle(color: p.muted))));
          } else if (d.error.isNotEmpty && d.containers.isEmpty && d.images.isEmpty) {
            items.add(Padding(
                padding: const EdgeInsets.all(16),
                child: Text(s.f('svcDockerError', {'msg': d.error}), style: TextStyle(color: p.red))));
          } else if (!images) {
            final (stacks, loose) = d.grouped();
            for (final st in stacks) {
              items.add(Section(title: null, children: [
                ListTile(
                  key: ValueKey('dk-stack-${st.name}'),
                  leading: Icon(Icons.layers_outlined, color: p.accent),
                  title: Ltr(st.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                  subtitle: Text(
                      s.f('dockerStackRunning', {'n': s.num(st.running), 'total': s.num(st.containers.length)}),
                      style: TextStyle(color: st.running == st.containers.length ? p.green : p.amber, fontSize: 12)),
                  trailing: Icon(Icons.more_horiz, color: p.muted),
                  onTap: () => _stack(st),
                ),
                for (final c in st.containers) _ctrTile(c, p),
              ]));
            }
            if (loose.isNotEmpty) {
              items.add(Section(title: s['dockerStandalone'], children: [for (final c in loose) _ctrTile(c, p)]));
            }
            if (stacks.isEmpty && loose.isEmpty) {
              items.add(Padding(
                  padding: const EdgeInsets.all(28),
                  child: Text(s['nothingToShow'], textAlign: TextAlign.center, style: TextStyle(color: p.muted))));
            }
          } else {
            items.add(Wrap(spacing: 6, runSpacing: 6, children: [
              for (final (f, label, n) in [
                (_ImgFilter.all, s['dockerAll'], d.images.length),
                (_ImgFilter.inUse, s['dockerInUse'], d.inUseCount),
                (_ImgFilter.unused, s['dockerUnused'], d.unusedCount),
                (_ImgFilter.dangling, s['dockerDangling'], d.danglingCount),
              ])
                ChoiceChip(
                  key: ValueKey('dk-filter-${f.name}'),
                  label: Text('$label · ${s.num(n)}'),
                  selected: filter == f,
                  onSelected: (_) => setState(() => filter = f),
                ),
            ]));
            items.add(Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                      key: const ValueKey('dk-pull'),
                      onPressed: _pull,
                      icon: const Icon(Icons.download, size: 18),
                      label: Text(s['dockerPull'], maxLines: 1, overflow: TextOverflow.ellipsis)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                      key: const ValueKey('dk-prune'),
                      style: OutlinedButton.styleFrom(foregroundColor: p.red),
                      onPressed: _prune,
                      icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                      label: Text(s['dockerPrune'], maxLines: 1, overflow: TextOverflow.ellipsis)),
                ),
              ]),
            ));
            final list = d.images.where((i) => switch (filter) {
                  _ImgFilter.all => true,
                  _ImgFilter.inUse => i.inUse,
                  _ImgFilter.unused => !i.inUse,
                  _ImgFilter.dangling => i.dangling,
                });
            items.add(Section(children: [
              for (final i in list)
                ListTile(
                  key: ValueKey('dk-img-${shortDockerId(i.id)}'),
                  dense: true,
                  title: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Ltr(i.ref, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14))),
                  subtitle: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Ltr(
                        '${i.size} · ${i.created}${i.inUse ? ' · ${i.containers.join(', ')}' : ''}',
                        style: TextStyle(color: p.muted, fontSize: 12)),
                  ),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                        color: (i.inUse ? p.green : (i.dangling ? p.red : p.amber)).withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(8)),
                    child: Text(i.inUse ? s['dockerInUse'] : (i.dangling ? s['dockerDangling'] : s['dockerUnused']),
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: i.inUse ? p.green : (i.dangling ? p.red : p.amber))),
                  ),
                  onTap: () => _image(i),
                ),
            ]));
          }
          return ListView(
              key: const ValueKey('dk-list'), padding: const EdgeInsets.fromLTRB(14, 8, 14, 40), children: items);
        }),
      ),
    ]);
  }
}

typedef FieldSpec = ({String key, String label, String hint, TextInputType keyboard});

/// A small dialog with LTR text fields; returns their values, or null.
Future<List<String>?> askFields(BuildContext context,
        {required String title,
        String intro = '',
        required String ok,
        required String okKey,
        required List<FieldSpec> fields}) =>
    showDialog<List<String>>(
        context: context,
        builder: (_) => _FieldsDialog(title: title, intro: intro, ok: ok, okKey: okKey, fields: fields));

class _FieldsDialog extends StatefulWidget {
  const _FieldsDialog(
      {required this.title, required this.intro, required this.ok, required this.okKey, required this.fields});
  final String title, intro, ok, okKey;
  final List<FieldSpec> fields;
  @override
  State<_FieldsDialog> createState() => _FieldsDialogState();
}

class _FieldsDialogState extends State<_FieldsDialog> {
  late final ctl = [for (final _ in widget.fields) TextEditingController()];

  @override
  void dispose() {
    for (final c in ctl) {
      c.dispose();
    }
    super.dispose();
  }

  void _done() => Navigator.pop(context, [for (final c in ctl) c.text.trim()]);

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (widget.intro.isNotEmpty) ...[
            Text(widget.intro, style: const TextStyle(fontSize: 13, height: 1.5)),
            const SizedBox(height: 10),
          ],
          for (var i = 0; i < widget.fields.length; i++) ...[
            if (i > 0) const SizedBox(height: 10),
            TextField(
              key: ValueKey(widget.fields[i].key),
              controller: ctl[i],
              autofocus: i == 0,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: widget.fields[i].keyboard,
              decoration: InputDecoration(
                  labelText: widget.fields[i].label.isEmpty ? null : widget.fields[i].label,
                  hintText: widget.fields[i].hint.isEmpty ? null : widget.fields[i].hint),
              onSubmitted: i == widget.fields.length - 1 ? (_) => _done() : null,
            ),
          ],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(s['cancel'])),
        TextButton(key: ValueKey(widget.okKey), onPressed: _done, child: Text(widget.ok)),
      ],
    );
  }
}

/// Shows command output (errors) in a scrollable LTR dialog.
Future<void> showOutput(BuildContext context, String title, String text) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: SelectableText(text,
              key: const ValueKey('output-text'),
              textDirection: TextDirection.ltr,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5)),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: Text(S.of(ctx)['ok']))],
      ),
    );

/// Compose file editor: save = backup + validate + revert on error.
class ComposeEditorScreen extends StatefulWidget {
  const ComposeEditorScreen({super.key, required this.conn, required this.path, required this.stack});
  final ToolConn conn;
  final String path, stack;
  @override
  State<ComposeEditorScreen> createState() => _ComposeEditorScreenState();
}

class _ComposeEditorScreenState extends State<ComposeEditorScreen> {
  final text = TextEditingController();
  String? original;
  String? error;
  bool busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await widget.conn.run(composeReadCommand(widget.path));
      if (!mounted) return;
      if (!r.ok) {
        setState(() {
          busy = false;
          error = r.output.trim().isEmpty ? 'exit ${r.exitCode}' : r.output.trim();
        });
        return;
      }
      setState(() {
        original = r.output;
        text.text = r.output;
        busy = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = describeError(e, S.of(context));
        });
      }
    }
  }

  Future<void> _save({bool thenRecreate = false}) async {
    final s = S.of(context);
    if (utf8.encode(text.text).length > maxComposeBytes) {
      toast(context, s['dockerComposeTooBig']);
      return;
    }
    setState(() => busy = true);
    try {
      final r = await widget.conn.run(composeSaveCommand(widget.path, text.text), timeout: const Duration(seconds: 60));
      if (!mounted) return;
      final (res, msg) = parseComposeSave(r.output, r.exitCode);
      setState(() => busy = false);
      switch (res) {
        case ComposeSave.saved:
          original = text.text;
          toast(context, s['dockerComposeSaved']);
          if (thenRecreate &&
              await confirm(context, s['dockerPullRecreate'], s.f('dockerPullRecreateBody', {'name': widget.stack}),
                  ok: s['dockerPullRecreate'], danger: true) &&
              mounted) {
            setState(() => busy = true);
            final rr = await widget.conn
                .run(composePullRecreateCommand(widget.path), timeout: const Duration(minutes: 10));
            if (!mounted) return;
            setState(() => busy = false);
            rr.ok ? toast(context, s['actionDone']) : await showOutput(context, s['opFailedTitle'], rr.output.trim());
          }
        case ComposeSave.invalid:
          await showOutput(context, s['dockerComposeInvalid'], msg);
        case ComposeSave.noCompose:
          await showOutput(context, s['opFailedTitle'], s['dockerNoCompose']);
        case ComposeSave.noWrite:
          await showOutput(context, s['opFailedTitle'], '${s['dockerComposeNoWrite']}\n$msg'.trim());
        case ComposeSave.failed:
          await showOutput(context, s['opFailedTitle'], msg);
      }
    } catch (e) {
      if (mounted) {
        setState(() => busy = false);
        toast(context, s.f('opFailed', {'msg': describeError(e, s)}));
      }
    }
  }

  Future<bool> _leave() async {
    if (original == null || text.text == original) return true;
    final s = S.of(context);
    return confirm(context, s['unsavedTitle'], s['unsavedBody'], ok: s['discard'], danger: true);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) async {
        if (did) return;
        if (await _leave() && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s['dockerEditCompose'], style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            Ltr(widget.path, style: TextStyle(fontSize: 12, color: p.muted)),
          ]),
          actions: [
            IconButton(
                key: const ValueKey('compose-save'),
                tooltip: s['save'],
                icon: const Icon(Icons.save_outlined),
                onPressed: busy || original == null ? null : () => _save()),
            IconButton(
                key: const ValueKey('compose-save-recreate'),
                tooltip: s['dockerSaveRecreate'],
                icon: const Icon(Icons.rocket_launch_outlined),
                onPressed: busy || original == null ? null : () => _save(thenRecreate: true)),
          ],
          bottom: busy
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3), child: LinearProgressIndicator(minHeight: 3, color: p.accent))
              : null,
        ),
        body: error != null && original == null
            ? ErrorRetry(message: error!, onRetry: () {
                setState(() {
                  error = null;
                  busy = true;
                });
                _load();
              })
            : Column(children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                  child: Text(s['dockerComposeHint'], style: TextStyle(color: p.muted, fontSize: 12)),
                ),
                Expanded(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: TextField(
                      key: const ValueKey('compose-text'),
                      controller: text,
                      expands: true,
                      maxLines: null,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: TextInputType.multiline,
                      style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12.5, color: p.text, height: 1.35),
                      decoration: const InputDecoration(
                          border: InputBorder.none, filled: false, contentPadding: EdgeInsets.all(12)),
                    ),
                  ),
                ),
              ]),
      ),
    );
  }
}
