part of 'tools_screen.dart';

// ---------------------------------------------------------------------------
// Cron

class CronTab extends StatefulWidget {
  const CronTab({super.key, required this.conn});
  final ToolConn conn;
  @override
  State<CronTab> createState() => _CronTabState();
}

class _CronTabState extends State<CronTab> with _Loader<CronTab, CronSnapshot> {
  /// false = the SSH user's crontab, true = root's.
  bool root = false;

  @override
  Future<CronSnapshot> load() async => parseCronSnapshot((await widget.conn.run(cronReadCommand)).output);

  CronTable? get _table => root ? data?.root : data?.user;

  /// Writes the changed table; on a concurrent change on the server reloads.
  Future<void> _write(CronTable t) async {
    final s = S.of(context);
    try {
      final r = await widget.conn.run(cronWriteCommand(t, root: root));
      if (!mounted) return;
      if (r.output.contains('MTERM_CRON_OK')) {
        toast(context, s['cronSaved']);
      } else if (r.output.contains('MTERM_CRON_CHANGED')) {
        await showOutput(context, s['opFailedTitle'], s['cronChangedOnServer']);
      } else {
        await showOutput(context, s['opFailedTitle'], r.output.trim().isEmpty ? 'exit ${r.exitCode}' : r.output.trim());
      }
    } catch (e) {
      if (mounted) toast(context, s.f('opFailed', {'msg': describeError(e, s)}));
    }
    if (mounted) await reload();
  }

  Future<void> _edit(CronEntry? e) async {
    final t = _table;
    if (t == null) return;
    final r = await Navigator.of(context).push<CronEntry?>(MaterialPageRoute(builder: (_) => CronEditorScreen(entry: e)));
    if (r == null || !mounted) return;
    if (e == null) {
      t.lines.add(CronLine.entry(r));
    } else {
      final i = t.lines.indexWhere((l) => identical(l.entry, e));
      if (i >= 0) t.lines[i] = CronLine.entry(r);
    }
    await _write(t);
  }

  Future<void> _entryActions(CronEntry e) async {
    final s = S.of(context);
    final p = context.pal;
    final t = _table;
    if (t == null) return;
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Ltr('${e.schedule}  ${e.command}', style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12)),
          ),
          ListTile(
              key: const ValueKey('cron-edit'),
              leading: const Icon(Icons.edit_outlined),
              title: Text(s['edit']),
              onTap: () => Navigator.pop(ctx, 'edit')),
          ListTile(
              key: const ValueKey('cron-toggle'),
              leading: Icon(e.enabled ? Icons.pause_circle_outline : Icons.play_circle_outline, color: p.amber),
              title: Text(e.enabled ? s['cronDisable'] : s['cronEnable']),
              onTap: () => Navigator.pop(ctx, 'toggle')),
          ListTile(
              key: const ValueKey('cron-delete'),
              leading: Icon(Icons.delete_outline, color: p.red),
              title: Text(s['delete'], style: TextStyle(color: p.red)),
              onTap: () => Navigator.pop(ctx, 'delete')),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    switch (v) {
      case 'edit':
        await _edit(e);
      case 'toggle':
        e.enabled = !e.enabled;
        await _write(t);
      case 'delete':
        if (await confirm(context, s['delete'], s['cronDeleteBody'], ok: s['delete'], danger: true) && mounted) {
          t.lines.removeWhere((l) => identical(l.entry, e));
          await _write(t);
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    final snap = data;
    final hasRoot = snap?.root != null;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 0),
        child: Row(children: [
          if (hasRoot)
            Expanded(
              child: SegmentedButton<bool>(
                key: const ValueKey('cron-who'),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: false, label: Ltr(privacyOn ? '•••' : (snap!.me.isEmpty ? 'user' : snap.me))),
                  const ButtonSegment(value: true, label: Text('root', textDirection: TextDirection.ltr)),
                ],
                selected: {root},
                onSelectionChanged: (v) => setState(() => root = v.first),
              ),
            )
          else
            Expanded(child: Text(s['cronTitle'], style: const TextStyle(fontWeight: FontWeight.w700))),
          IconButton(tooltip: s['refresh'], icon: const Icon(Icons.refresh), onPressed: reload),
        ]),
      ),
      if (loading && data != null)
        Padding(padding: const EdgeInsets.only(top: 6), child: LinearProgressIndicator(minHeight: 2, color: p.accent)),
      Expanded(
        child: body((d) {
          final t = root ? d.root : d.user;
          final entries = t?.entries ?? const <CronEntry>[];
          return ListView(key: const ValueKey('cron-list'), padding: const EdgeInsets.fromLTRB(14, 8, 14, 40), children: [
            FilledButton.tonalIcon(
              key: const ValueKey('cron-add'),
              onPressed: () => _edit(null),
              icon: const Icon(Icons.add),
              label: Text(s['cronAdd']),
            ),
            if (d.rootNoSudo)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
                child: Text(s['cronRootNeedsSudo'], style: TextStyle(color: p.muted, fontSize: 12)),
              ),
            if (entries.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text(s['cronEmpty'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
              )
            else
              Section(children: [
                for (final (i, e) in entries.indexed)
                  ListTile(
                    key: ValueKey('cron-$i'),
                    dense: true,
                    leading: Icon(e.enabled ? Icons.schedule : Icons.pause_circle_outline,
                        color: e.enabled ? p.accent : p.muted),
                    title: Text(describeCron(s, e.schedule),
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 14,
                            color: e.enabled ? p.text : p.muted,
                            decoration: e.enabled ? null : TextDecoration.lineThrough)),
                    subtitle: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Ltr('${e.schedule}  ${e.command}',
                          style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: p.muted)),
                    ),
                    trailing: e.enabled
                        ? null
                        : Text(s['cronOff'], style: TextStyle(color: p.amber, fontSize: 12, fontWeight: FontWeight.w700)),
                    onTap: () => _entryActions(e),
                  ),
              ]),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 10, 4, 0),
              child: Text(s['cronSafeHint'], style: TextStyle(color: p.muted, fontSize: 12)),
            ),
            Section(title: s['cronTimers'], children: [
              if (d.timers.isEmpty)
                Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(s['nothingToShow'], style: TextStyle(color: p.muted))),
              for (final tm in d.timers)
                ListTile(
                  key: ValueKey('timer-${tm.unit}'),
                  dense: true,
                  leading: Icon(Icons.timer_outlined, color: p.muted),
                  title: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Ltr(tm.unit.replaceAll(RegExp(r'\.timer$'), ''),
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5))),
                  subtitle: Text(
                      '${s['cronNext']}: ${tm.next.isEmpty ? '–' : s.digits(tm.next)}'
                      '\n${s['cronLast']}: ${tm.last.isEmpty ? '–' : s.digits(tm.last)}',
                      style: TextStyle(color: p.muted, fontSize: 11.5)),
                ),
            ]),
          ]);
        }),
      ),
    ]);
  }
}

/// Human description of a schedule in the UI language.
String describeCron(S s, String expr) {
  final c = cronPresetOf(expr);
  String hm(int h, int m) => s.digits('${'$h'.padLeft(2, '0')}:${'$m'.padLeft(2, '0')}');
  final days = s['cronDays'].split(',');
  return switch (c.preset) {
    CronPreset.everyMinutes => s.f('cronEveryN', {'n': s.num(c.n)}),
    CronPreset.hourly => s.f('cronHourlyAt', {'m': s.num(c.minute)}),
    CronPreset.daily => s.f('cronDailyAt', {'time': hm(c.hour, c.minute)}),
    CronPreset.weekly => s.f('cronWeeklyAt', {'day': days[c.dow % 7].trim(), 'time': hm(c.hour, c.minute)}),
    CronPreset.monthly => s.f('cronMonthlyAt', {'d': s.num(c.dom), 'time': hm(c.hour, c.minute)}),
    CronPreset.reboot => s['cronAtReboot'],
    CronPreset.custom => expr.startsWith('@') ? expr : s['cronCustom'],
  };
}

/// Add / edit one cron entry: visual schedule picker + raw expression.
class CronEditorScreen extends StatefulWidget {
  const CronEditorScreen({super.key, this.entry});
  final CronEntry? entry;
  @override
  State<CronEditorScreen> createState() => _CronEditorScreenState();
}

class _CronEditorScreenState extends State<CronEditorScreen> {
  late final expr = TextEditingController(text: widget.entry?.schedule ?? '0 3 * * *');
  late final cmd = TextEditingController(text: widget.entry?.command ?? '');
  late var st = cronPresetOf(expr.text);

  @override
  void dispose() {
    expr.dispose();
    cmd.dispose();
    super.dispose();
  }

  void _set({CronPreset? preset, int? n, int? minute, int? hour, int? dow, int? dom}) {
    setState(() {
      st = (
        preset: preset ?? st.preset,
        n: n ?? st.n,
        minute: minute ?? st.minute,
        hour: hour ?? st.hour,
        dow: dow ?? st.dow,
        dom: dom ?? st.dom,
      );
      final e = cronExpression(st.preset, n: st.n, minute: st.minute, hour: st.hour, dow: st.dow, dom: st.dom);
      if (e != null) expr.text = e;
    });
  }

  Widget _num(String key, String label, int value, int min, int max, void Function(int) set) {
    return Row(children: [
      Expanded(child: Text(label)),
      DropdownButton<int>(
        key: ValueKey(key),
        value: value.clamp(min, max).toInt(),
        items: [for (var i = min; i <= max; i++) DropdownMenuItem(value: i, child: Text(S.of(context).num(i)))],
        onChanged: (v) => v == null ? null : set(v),
      ),
    ]);
  }

  void _save() {
    final s = S.of(context);
    final e = expr.text.trim().replaceAll(RegExp(r'\s+'), ' ');
    final c = cmd.text.trim();
    if (!isValidCronSchedule(e)) {
      toast(context, s['cronBadExpr']);
      return;
    }
    if (c.isEmpty || c.contains('\n')) {
      toast(context, s['cronBadCommand']);
      return;
    }
    Navigator.pop(context, CronEntry(e, escapeCronPercent(c), enabled: widget.entry?.enabled ?? true));
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    final days = s['cronDays'].split(',');
    final presets = {
      CronPreset.everyMinutes: s['cronPEveryMinutes'],
      CronPreset.hourly: s['cronPHourly'],
      CronPreset.daily: s['cronPDaily'],
      CronPreset.weekly: s['cronPWeekly'],
      CronPreset.monthly: s['cronPMonthly'],
      CronPreset.reboot: s['cronPReboot'],
      CronPreset.custom: s['cronPCustom'],
    };
    final valid = isValidCronSchedule(expr.text);
    return Scaffold(
      appBar: AppBar(title: Text(widget.entry == null ? s['cronAdd'] : s['cronEditTitle'], style: const TextStyle(fontSize: 18))),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: [
        Text(s['cronWhen'], style: TextStyle(color: p.muted, fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(height: 8),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in presets.entries)
            ChoiceChip(
              key: ValueKey('cron-p-${e.key.name}'),
              label: Text(e.value),
              selected: st.preset == e.key,
              onSelected: (_) => _set(preset: e.key),
            ),
        ]),
        const SizedBox(height: 8),
        if (st.preset == CronPreset.everyMinutes)
          _num('cron-n', s['cronMinutesN'], st.n, 1, 59, (v) => _set(n: v)),
        if (const {CronPreset.hourly, CronPreset.daily, CronPreset.weekly, CronPreset.monthly}.contains(st.preset))
          _num('cron-minute', s['cronMinute'], st.minute, 0, 59, (v) => _set(minute: v)),
        if (const {CronPreset.daily, CronPreset.weekly, CronPreset.monthly}.contains(st.preset))
          _num('cron-hour', s['cronHour'], st.hour, 0, 23, (v) => _set(hour: v)),
        if (st.preset == CronPreset.weekly)
          Row(children: [
            Expanded(child: Text(s['cronWeekday'])),
            DropdownButton<int>(
              key: const ValueKey('cron-dow'),
              value: st.dow % 7,
              items: [for (var i = 0; i < 7; i++) DropdownMenuItem(value: i, child: Text(days[i].trim()))],
              onChanged: (v) => v == null ? null : _set(dow: v),
            ),
          ]),
        if (st.preset == CronPreset.monthly) _num('cron-dom', s['cronDayOfMonth'], st.dom, 1, 28, (v) => _set(dom: v)),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('cron-expr'),
          controller: expr,
          textDirection: TextDirection.ltr,
          autocorrect: false,
          enableSuggestions: false,
          style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14),
          onChanged: (_) => setState(() => st = cronPresetOf(expr.text)),
          decoration: InputDecoration(
            labelText: s['cronExpression'],
            helperText: valid ? describeCron(s, expr.text.trim()) : s['cronBadExpr'],
            helperStyle: TextStyle(color: valid ? p.muted : p.red),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          key: const ValueKey('cron-cmd'),
          controller: cmd,
          textDirection: TextDirection.ltr,
          minLines: 2,
          maxLines: 4,
          autocorrect: false,
          enableSuggestions: false,
          style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
          decoration: InputDecoration(labelText: s['command'], hintText: '/usr/local/bin/backup.sh >/dev/null 2>&1'),
        ),
        const SizedBox(height: 8),
        Text(s['cronPercentHint'], style: TextStyle(color: p.muted, fontSize: 12)),
        const SizedBox(height: 16),
        FilledButton(key: const ValueKey('cron-save'), onPressed: _save, child: Text(s['save'])),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Domains & SSL

class DomainsTab extends StatefulWidget {
  const DomainsTab({super.key, required this.conn});
  final ToolConn conn;
  @override
  State<DomainsTab> createState() => _DomainsTabState();
}

class _DomainsTabState extends State<DomainsTab> with _Loader<DomainsTab, DomainsSnapshot> {
  @override
  Future<DomainsSnapshot> load() async =>
      parseDomains((await widget.conn.run(domainsCommand, timeout: const Duration(seconds: 40))).output);

  Future<void> _run(String cmd, {Duration timeout = const Duration(seconds: 60)}) async {
    final s = S.of(context);
    try {
      final r = await widget.conn.run(cmd, timeout: timeout);
      if (!mounted) return;
      final (ok, msg) = parseNginxResult(r.output, r.exitCode);
      if (ok) {
        toast(context, s['actionDone']);
      } else if (msg == 'MTERM_NEED_ROOT') {
        await showOutput(context, s['opFailedTitle'], s['domNeedRoot']);
      } else if (r.output.contains('MTERM_NGINX_FAIL')) {
        await showOutput(context, s['domNginxTestFailed'], msg);
      } else {
        await showOutput(context, s['opFailedTitle'], msg.isEmpty ? 'exit ${r.exitCode}' : msg);
      }
    } catch (e) {
      if (mounted) toast(context, s.f('opFailed', {'msg': describeError(e, s)}));
    }
    if (mounted) reload();
  }

  Future<void> _site(NginxSite site) async {
    final s = S.of(context);
    final p = context.pal;
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Ltr(site.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          ),
          ListTile(
              key: const ValueKey('dom-view'),
              leading: const Icon(Icons.description_outlined),
              title: Text(s['domViewConfig']),
              onTap: () => Navigator.pop(ctx, 'view')),
          if (site.toggleable)
            ListTile(
                key: const ValueKey('dom-toggle'),
                leading: Icon(site.enabled ? Icons.toggle_off_outlined : Icons.toggle_on_outlined,
                    color: site.enabled ? p.red : p.green),
                title: Text(site.enabled ? s['domDisable'] : s['domEnable']),
                onTap: () => Navigator.pop(ctx, 'toggle')),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    if (v == 'view') {
      await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => LogViewerScreen(title: site.path, conn: widget.conn, command: nginxShowCommand(site.path))));
      return;
    }
    final body = s.f(site.enabled ? 'domDisableBody' : 'domEnableBody', {'name': site.name});
    final label = site.enabled ? s['domDisable'] : s['domEnable'];
    if (await confirm(context, label, body, ok: label, danger: site.enabled) && mounted) {
      await _run(nginxToggleCommand(site.name, enable: !site.enabled));
    }
  }

  Future<void> _issue() async {
    final s = S.of(context);
    final v = await askFields(context,
        title: s['domIssue'],
        intro: s['domIssueHint'],
        ok: s['domIssue'],
        okKey: 'dom-issue-go',
        fields: [
          (key: 'dom-issue-domain', label: s['domDomain'], hint: 'example.com', keyboard: TextInputType.url),
          (key: 'dom-issue-email', label: s['domEmailOptional'], hint: '', keyboard: TextInputType.emailAddress),
        ]);
    if (v == null || !mounted) return;
    final d = v[0].toLowerCase(), m = v[1];
    if (!isValidDomain(d) || (m.isNotEmpty && !isValidEmail(m))) {
      toast(context, s['domBadInput']);
      return;
    }
    if (await confirm(context, s['domIssue'], s.f('domIssueBody', {'domain': d}), ok: s['domIssue'], danger: true) &&
        mounted) {
      await _run(certbotIssueCommand(d, email: m), timeout: const Duration(minutes: 5));
    }
  }

  Widget _certTile(S s, Palette p, CertInfo c, DateTime now) {
    final d = c.daysLeft(now);
    final st = c.status(now);
    final color = switch (st) {
      CertStatus.valid => p.green,
      CertStatus.expiring => p.amber,
      _ => p.red,
    };
    final label = switch (st) {
      CertStatus.expired => s['domExpired'],
      _ => s.f('domDaysLeft', {'n': s.num(d ?? 0)}),
    };
    return ListTile(
      key: ValueKey('cert-${c.name}'),
      dense: true,
      leading: Icon(st == CertStatus.valid ? Icons.verified_outlined : Icons.warning_amber_rounded, color: color),
      title: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Ltr(c.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14))),
      subtitle: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Ltr(
            [if (c.notAfter != null) c.notAfter!.toIso8601String().substring(0, 10), if (c.issuer.isNotEmpty) c.issuer]
                .join(' · '),
            style: TextStyle(color: p.muted, fontSize: 12)),
      ),
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8)),
        child: Text(label, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    return body((d) {
      final now = DateTime.now();
      Widget chip(String text, bool on) => Chip(
            visualDensity: VisualDensity.compact,
            avatar: Icon(on ? Icons.check_circle : Icons.cancel_outlined, size: 16, color: on ? p.green : p.muted),
            label: Text(text, style: const TextStyle(fontSize: 12)),
          );
      return ListView(key: const ValueKey('dom-list'), padding: const EdgeInsets.fromLTRB(14, 8, 14, 40), children: [
        Row(children: [
          Expanded(
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              chip(d.nginx ? (d.nginxRunning ? s['domNginxRunning'] : s['domNginxStopped']) : s['domNoNginx'],
                  d.nginx && d.nginxRunning),
              chip(d.certbot ? s['domCertbot'] : s['domNoCertbot'], d.certbot),
              if (d.certbot) chip(d.autoRenew ? s['domAutoRenewOn'] : s['domAutoRenewOff'], d.autoRenew),
            ]),
          ),
          IconButton(tooltip: s['refresh'], icon: const Icon(Icons.refresh), onPressed: reload),
        ]),
        if (!d.root)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: Text(s['domNotRoot'], style: TextStyle(color: p.amber, fontSize: 12)),
          ),
        Section(title: s['domCerts'], children: [
          if (d.certs.isEmpty)
            Padding(
                padding: const EdgeInsets.all(16),
                child: Text(d.certsUnreadable ? s['domNotRoot'] : s['domNoCerts'], style: TextStyle(color: p.muted))),
          for (final c in d.certs) _certTile(s, p, c, now),
        ]),
        if (d.certbot)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('dom-renew'),
                  onPressed: () async {
                    if (await confirm(context, s['domRenew'], s['domRenewBody'], ok: s['domRenew']) && context.mounted) {
                      await _run(certbotRenewCommand, timeout: const Duration(minutes: 5));
                    }
                  },
                  icon: const Icon(Icons.autorenew, size: 18),
                  label: Text(s['domRenew'], maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  key: const ValueKey('dom-issue'),
                  onPressed: d.nginx ? _issue : null,
                  icon: const Icon(Icons.add_moderator_outlined, size: 18),
                  label: Text(s['domIssue'], maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ]),
          ),
        if (d.nginx) ...[
          Section(title: s['domSites'], children: [
            if (d.sites.isEmpty)
              Padding(padding: const EdgeInsets.all(16), child: Text(s['nothingToShow'], style: TextStyle(color: p.muted))),
            for (final site in d.sites)
              ListTile(
                key: ValueKey('site-${site.name}'),
                dense: true,
                leading: Icon(site.ssl ? Icons.lock_outline : Icons.public,
                    color: site.enabled ? (site.ssl ? p.green : p.amber) : p.muted),
                title: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Ltr(site.serverNames.isEmpty ? site.name : site.serverNames.join(' '),
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14, color: site.enabled ? p.text : p.muted)),
                ),
                subtitle: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Ltr(
                      [site.name, if (site.proxyPass.isNotEmpty) '→ ${site.proxyPass}'].join(' '),
                      style: TextStyle(color: p.muted, fontSize: 12)),
                ),
                trailing: Text(site.enabled ? s['domEnabled'] : s['domAvailable'],
                    style: TextStyle(color: site.enabled ? p.green : p.muted, fontSize: 12, fontWeight: FontWeight.w700)),
                onTap: () => _site(site),
              ),
          ]),
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: OutlinedButton.icon(
              key: const ValueKey('dom-reload'),
              onPressed: () async {
                if (await confirm(context, s['domReload'], s['domReloadBody'], ok: s['domReload']) && context.mounted) {
                  await _run(nginxTestReloadCommand);
                }
              },
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(s['domReload']),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(s['domSafeHint'], style: TextStyle(color: p.muted, fontSize: 12)),
          ),
        ],
      ]);
    });
  }
}

// ---------------------------------------------------------------------------
// History & report

class HistoryTab extends StatefulWidget {
  const HistoryTab({super.key, required this.conn});
  final ToolConn conn;
  @override
  State<HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<HistoryTab> with _Loader<HistoryTab, HistorySnapshot> {
  bool allErrors = false;

  @override
  Future<HistorySnapshot> load() async =>
      parseHistory((await widget.conn.run(historyCommand, timeout: const Duration(seconds: 40))).output);

  String report(S s, HistorySnapshot h) => historyMarkdown(h,
      server: privacyOn ? maskHost(widget.conn.host.host) : hostTitle(widget.conn.host),
      at: DateTime.now(),
      labels: {
        'title': s['histReport'],
        'generated': s['histGenerated'],
        'bootedAt': s['histBootedAt'],
        'reboots': s['histReboots'],
        'event': s['histEvent'],
        'start': s['histStart'],
        'end': s['histEnd'],
        'oom': s['histOom'],
        'errors': s['histErrors'],
        'sar': s['histSar'],
      });

  Future<void> _export(HistorySnapshot h) async {
    final s = S.of(context);
    final md = report(s, h);
    final name = 'mterm-report-${widget.conn.host.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}-'
        '${DateTime.now().toIso8601String().substring(0, 10)}.md';
    try {
      if (canShareFiles) {
        await shareText(name, md);
      } else {
        final where = await saveToDevice(name, Uint8List.fromList(utf8.encode(md)));
        if (where != null && mounted) toast(context, s.f('savedTo', {'path': where}));
      }
    } catch (e) {
      if (mounted) toast(context, s.f('opFailed', {'msg': '$e'}));
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    return body((h) {
      final errs = allErrors || h.errors.length <= 8 ? h.errors : h.errors.sublist(h.errors.length - 8);
      return ListView(key: const ValueKey('hist-list'), padding: const EdgeInsets.fromLTRB(14, 8, 14, 40), children: [
        Row(children: [
          Expanded(
            child: FilledButton.tonalIcon(
              key: const ValueKey('hist-export'),
              onPressed: () => _export(h),
              icon: const Icon(Icons.ios_share, size: 18),
              label: Text(s['histExport'], maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          IconButton(
              key: const ValueKey('hist-copy'),
              tooltip: s['copy'],
              icon: const Icon(Icons.copy_all),
              onPressed: () => _copy(context, report(s, h))),
          IconButton(tooltip: s['refresh'], icon: const Icon(Icons.refresh), onPressed: reload),
        ]),
        _Card(title: s['histReboots'], trailing: Text(s.num(h.reboots), style: const TextStyle(fontWeight: FontWeight.w800)), children: [
          if (h.bootedAt.isNotEmpty) _KV(s['histBootedAt'], h.bootedAt, valueKey: const ValueKey('hist-boot')),
          if (h.crashes > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(s.f('histCrashes', {'n': s.num(h.crashes)}), style: TextStyle(color: p.red, fontSize: 12.5)),
            ),
          if (h.events.isEmpty) Text(s['histNoReboots'], style: TextStyle(color: p.muted, fontSize: 13)),
          for (final e in h.events.take(12))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(children: [
                Icon(e.kind == 'reboot' ? (e.crash ? Icons.error_outline : Icons.restart_alt) : Icons.power_settings_new,
                    size: 16, color: e.crash ? p.red : p.muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Ltr('${e.start}${e.kernel.isEmpty ? '' : ' · ${e.kernel}'}',
                      style: TextStyle(fontSize: 12, color: e.crash ? p.red : p.text)),
                ),
              ]),
            ),
        ]),
        _Card(
            title: s['histOom'],
            trailing: Text(s.num(h.oom.length),
                style: TextStyle(fontWeight: FontWeight.w800, color: h.oom.isEmpty ? p.green : p.red)),
            children: [
              if (h.oom.isEmpty) Text(s['histNoOom'], style: TextStyle(color: p.muted, fontSize: 13)),
              for (final o in h.oom.reversed.take(10))
                Ltr('${o.time}  ${o.process}${o.pid == null ? '' : ' (${o.pid})'}',
                    style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: p.red)),
            ]),
        _Card(
            title: s['histErrors'],
            trailing: Text(s.num(h.errors.length),
                style: TextStyle(fontWeight: FontWeight.w800, color: h.errors.isEmpty ? p.green : p.amber)),
            children: [
              if (h.errors.isEmpty) Text(s['histNoErrors'], style: TextStyle(color: p.muted, fontSize: 13)),
              if (errs.isNotEmpty)
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Text(errs.join('\n'),
                        key: const ValueKey('hist-errors'),
                        style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: p.text, height: 1.35)),
                  ),
                ),
              if (h.errors.length > 8)
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    key: const ValueKey('hist-more'),
                    onPressed: () => setState(() => allErrors = !allErrors),
                    child: Text(allErrors ? s['histShowLess'] : s.f('histShowAll', {'n': s.num(h.errors.length)})),
                  ),
                ),
            ]),
        _Card(title: s['histSar'], children: [
          if (!h.hasSar)
            Text(s['histNoSar'], style: TextStyle(color: p.muted, fontSize: 13))
          else if (h.sar.isEmpty)
            Text(s['nothingToShow'], style: TextStyle(color: p.muted, fontSize: 13))
          else ...[
            if (h.sar.cpuBusy != null)
              _KV(s['dashCpu'],
                  '${_pct(h.sar.cpuBusy!)}${h.sar.iowait == null ? '' : ' · iowait ${_pct(h.sar.iowait!)}'}'),
            if (h.sar.memUsed != null) _KV(s['dashRam'], _pct(h.sar.memUsed!)),
            if (h.sar.load1 != null)
              _KV(s['dashLoad'], '${h.sar.load1!.toStringAsFixed(2)} / ${(h.sar.load15 ?? 0).toStringAsFixed(2)}'),
          ],
        ]),
        if (!h.hasSar)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _FixBox(cmd: 'sudo apt-get install -y sysstat && sudo systemctl enable --now sysstat'),
          ),
      ]);
    });
  }
}

/// A copyable command in a monospace box.
class _FixBox extends StatelessWidget {
  const _FixBox({required this.cmd});
  final String cmd;
  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final p = context.pal;
    return Container(
      padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 2, 6),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Expanded(
          child: Text(cmd,
              textDirection: TextDirection.ltr,
              style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5, color: p.text)),
        ),
        IconButton(tooltip: s['copy'], icon: const Icon(Icons.copy, size: 18), onPressed: () => _copy(context, cmd)),
      ]),
    );
  }
}
