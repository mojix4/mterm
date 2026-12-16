// Termius-style keyboard add-on for the terminal:
//  - KeyBar: action icons (snippets, insert password, arrow joystick, upload a
//    file to /tmp) + the first 3 key groups + hide/show keyboard + panel toggle.
//  - KeyPanel: the full panel with bottom tabs Keys / Snippets / History /
//    Themes (this server's own theme, font and size).
//  - SessionBar: open sessions as chips (OS badge, close ×) and + for a new one.
//  - showSnippetRunSheet: name, editable command, Cancel / Paste / Run, with
//    {{variable}} prompts.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart';

import '../device_files.dart';
import '../keybar.dart';
import '../l10n.dart';
import '../models.dart';
import '../privacy.dart';
import '../session.dart';
import '../sftp_ops.dart';
import '../store.dart';
import '../themes.dart';
import 'common.dart';

/// Sends one key id to [s] (modifiers on the session apply).
void sendKey(TermSession s, String id) {
  final st = Store.i.settings;
  if (id == 'ctrl') return s.toggleCtrl();
  if (id == 'alt') return s.toggleAlt();
  final sp = specialKeys[id];
  if (sp != null) return s.key(sp);
  final seq = sequenceKeys[id];
  if (seq != null) {
    s.ctrl = false;
    s.alt = false;
    s.text(seq);
    return;
  }
  if (id.startsWith('c:')) {
    for (final k in st.customKeys) {
      if ('c:${k.id}' == id) s.text(decodeSend(k.send));
    }
    return;
  }
  s.text(id);
}

/// The bar above the system keyboard.
class KeyBar extends StatelessWidget {
  const KeyBar({
    super.key,
    required this.session,
    required this.bg,
    required this.keyBg,
    required this.fg,
    required this.onKey,
    required this.onAction,
    required this.panelOpen,
  });
  final TermSession session;
  final Color bg, keyBg, fg;
  final void Function(String id) onKey;

  /// snip, pw, clip, kbd, panel; joystick arrows come as onKey('←') etc.
  final void Function(String id) onAction;
  final bool panelOpen;

  @override
  Widget build(BuildContext context) {
    final st = Store.i.settings;
    final l = S.of(context);
    final keys = [for (final g in st.keyGroups.take(barGroups)) ...g];
    Widget icon(String id, IconData i, String tip) => _Cap(
          key: ValueKey('bar-$id'),
          icon: i,
          tooltip: tip,
          bg: keyBg,
          fg: fg,
          onTap: () => onAction(id),
        );
    return Container(
      color: bg,
      height: 50,
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Row(children: [
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
              children: [
                icon('snip', Icons.bolt, l['navSnippets']),
                icon('pw', Icons.key, l['insertPassword']),
                Joystick(key: const ValueKey('bar-joy'), bg: keyBg, fg: fg, onArrow: onKey, tooltip: l['joystick']),
                icon('clip', Icons.attach_file, l['uploadToTmp']),
                for (final k in keys)
                  _Cap(
                    key: ValueKey('key-$k'),
                    label: k == 'paste' || k == 'kbd' ? null : keyLabel(k, st.customKeys),
                    icon: k == 'paste' ? Icons.content_paste : (k == 'kbd' ? Icons.keyboard_hide : null),
                    active: (k == 'ctrl' && session.ctrl) || (k == 'alt' && session.alt),
                    bg: keyBg,
                    fg: fg,
                    onTap: () => k == 'kbd' ? onAction('kbd') : onKey(k),
                  ),
              ],
            ),
          ),
          if (st.showKeyboardButton) icon('kbd', Icons.keyboard_hide, l['toggleKeyboard']),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: _Cap(
              key: const ValueKey('bar-panel'),
              icon: panelOpen ? Icons.keyboard_arrow_down : Icons.apps,
              tooltip: l['keyPanel'],
              active: panelOpen,
              bg: keyBg,
              fg: fg,
              onTap: () => onAction('panel'),
            ),
          ),
        ]),
      ),
    );
  }
}

class _Cap extends StatelessWidget {
  const _Cap(
      {super.key,
      this.label,
      this.icon,
      this.active = false,
      required this.bg,
      required this.fg,
      required this.onTap,
      this.tooltip,
      this.compact = false});
  final String? label;
  final IconData? icon;
  final bool active;
  final Color bg, fg;
  final VoidCallback onTap;
  final String? tooltip;

  /// Fills the width it is given (key panel) instead of sizing to its label.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final w = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Material(
        color: active ? context.pal.accent : bg,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          canRequestFocus: false, // keep the soft keyboard open
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: Container(
            constraints:
                BoxConstraints(minWidth: compact ? 0 : math.max(42, (label?.length ?? 1) * 9.0 + 20), minHeight: 36),
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(horizontal: compact ? 2 : 8),
            child: icon != null
                ? Icon(icon, size: 18, color: active ? Colors.white : fg)
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(label!,
                        maxLines: 1,
                        style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 14, color: active ? Colors.white : fg)),
                  ),
          ),
        ),
      ),
    );
    return tooltip == null ? w : Tooltip(message: tooltip!, child: w);
  }
}

/// Drag on it for arrow keys: one arrow per [step] pixels in the drag's main
/// direction (like Termius' joystick).
class Joystick extends StatefulWidget {
  const Joystick({super.key, required this.bg, required this.fg, required this.onArrow, this.tooltip, this.step = 18});
  final Color bg, fg;
  final void Function(String arrow) onArrow;
  final String? tooltip;
  final double step;
  @override
  State<Joystick> createState() => _JoystickState();
}

class _JoystickState extends State<Joystick> {
  Offset _acc = Offset.zero;
  bool _active = false;

  void _update(DragUpdateDetails d) {
    final r = arrowsFor(_acc + d.delta, widget.step);
    _acc = r.rest;
    for (final k in r.keys) {
      widget.onArrow(k);
      HapticFeedback.selectionClick();
    }
  }

  @override
  Widget build(BuildContext context) {
    final w = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      // claims the finger at once: inside the scrolling key bar a sideways
      // drag would otherwise scroll the bar instead of sending ← / →
      child: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          _EagerPan: GestureRecognizerFactoryWithHandlers<_EagerPan>(
            () => _EagerPan(),
            (r) {
              r.onStart = (_) => setState(() {
                    _active = true;
                    _acc = Offset.zero;
                  });
              r.onUpdate = _update;
              r.onEnd = (_) => setState(() => _active = false);
              r.onCancel = () => setState(() => _active = false);
            },
          ),
        },
        child: Container(
          constraints: const BoxConstraints(minWidth: 42, minHeight: 36),
          decoration:
              BoxDecoration(color: _active ? context.pal.accent : widget.bg, borderRadius: BorderRadius.circular(9)),
          alignment: Alignment.center,
          child: Icon(Icons.open_with, size: 18, color: _active ? Colors.white : widget.fg),
        ),
      ),
    );
    return widget.tooltip == null ? w : Tooltip(message: widget.tooltip!, child: w);
  }
}

/// A pan that wins the gesture arena as soon as the finger lands.
class _EagerPan extends PanGestureRecognizer {
  _EagerPan();

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

/// The full key panel (shown instead of the system keyboard).
class KeyPanel extends StatefulWidget {
  const KeyPanel(
      {super.key,
      required this.session,
      required this.onKey,
      required this.bg,
      required this.keyBg,
      required this.fg,
      this.initialTab = 0});
  final TermSession session;

  /// 0 keys, 1 snippets, 2 history, 3 themes.
  final int initialTab;
  final void Function(String id) onKey;
  final Color bg, keyBg, fg;
  @override
  State<KeyPanel> createState() => _KeyPanelState();
}

class _KeyPanelState extends State<KeyPanel> {
  late int tab = widget.initialTab;

  @override
  Widget build(BuildContext context) {
    final l = S.of(context);
    return Material(
      key: const ValueKey('key-panel'),
      color: widget.bg,
      child: SizedBox(
        // phones in landscape: leave room for the terminal
        height: math.min(290.0, MediaQuery.sizeOf(context).height * 0.42),
        child: Column(children: [
          Expanded(
            child: switch (tab) {
              0 => _keys(context),
              1 => _snippets(context),
              2 => _history(context),
              _ => _themes(context),
            },
          ),
          NavigationBar(
            height: 56,
            selectedIndex: tab,
            backgroundColor: widget.bg,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: [
              NavigationDestination(
                  key: const ValueKey('panel-keys'), icon: const Icon(Icons.keyboard), label: l['panelKeys']),
              NavigationDestination(
                  key: const ValueKey('panel-snippets'), icon: const Icon(Icons.data_object), label: l['navSnippets']),
              NavigationDestination(
                  key: const ValueKey('panel-history'), icon: const Icon(Icons.history), label: l['panelHistory']),
              NavigationDestination(
                  key: const ValueKey('panel-themes'),
                  icon: const Icon(Icons.palette_outlined),
                  label: l['panelThemes']),
            ],
          ),
        ]),
      ),
    );
  }

  Widget _keys(BuildContext context) {
    final st = Store.i.settings;
    return Directionality(
      textDirection: TextDirection.ltr,
      child: LayoutBuilder(builder: (context, box) {
        // one group per line on phones, more on wide screens; keys share it
        final perLine = math.max(1, (box.maxWidth - 16) ~/ 300);
        final w = (box.maxWidth - 16 - (perLine - 1) * 6) / perLine;
        return ListView(padding: const EdgeInsets.all(8), children: [
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final g in st.keyGroups)
              Container(
                width: w,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                    border: Border.all(color: widget.fg.withValues(alpha: 0.12)),
                    borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  for (final k in g)
                    Expanded(
                      child: _Cap(
                        key: ValueKey('panel-key-$k'),
                        label: k == 'paste' || k == 'kbd' ? null : keyLabel(k, st.customKeys),
                        icon: k == 'paste' ? Icons.content_paste : (k == 'kbd' ? Icons.keyboard_hide : null),
                        active: (k == 'ctrl' && widget.session.ctrl) || (k == 'alt' && widget.session.alt),
                        bg: widget.keyBg,
                        fg: widget.fg,
                        compact: true,
                        onTap: () => widget.onKey(k),
                      ),
                    ),
                  for (var i = g.length; i < groupMax; i++) const Expanded(child: SizedBox()),
                ]),
              ),
          ]),
        ]);
      }),
    );
  }

  Widget _snippets(BuildContext context) {
    final l = S.of(context);
    final p = context.pal;
    final items = Store.i.snippets;
    return ListView(padding: const EdgeInsets.fromLTRB(8, 4, 8, 8), children: [
      if (items.isEmpty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: Text(l['noSnippetsSaved'], textAlign: TextAlign.center, style: TextStyle(color: p.muted)),
        ),
      for (final sn in items)
        ListTile(
          key: ValueKey('panel-snip-${sn.id}'),
          dense: true,
          leading: Icon(Icons.bolt, color: p.amber),
          title: Text(sn.folder.isEmpty ? sn.name : '${sn.folder} / ${sn.name}',
              maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Ltr(sn.cmd, style: TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12, color: p.muted)),
          onTap: () => showSnippetRunSheet(context, widget.session, sn),
          onLongPress: () => editSnippetDialog(context, sn),
        ),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const ValueKey('panel-add-snippet'),
          onPressed: () => editSnippetDialog(context, null),
          icon: const Icon(Icons.add),
          label: Text(l['addSnippet']),
        ),
      ),
    ]);
  }

  Widget _history(BuildContext context) {
    final l = S.of(context);
    final p = context.pal;
    final s = widget.session;
    // this session first, then the saved global history (500 max)
    final items = <String>[];
    for (final h in [...s.typed, ...Store.i.history]) {
      if (!items.contains(h)) items.add(h);
    }
    if (items.isEmpty) {
      return Center(child: Text(l['noHistory'], style: TextStyle(color: p.muted)));
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      itemCount: items.length,
      itemBuilder: (c, i) {
        final h = items[i];
        return ListTile(
          key: ValueKey('panel-hist-$i'),
          dense: true,
          leading: Icon(Icons.history, color: p.muted, size: 20),
          title: Ltr(h, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13)),
          trailing: IconButton(
            key: ValueKey('panel-hist-save-$i'),
            tooltip: l['saveAsSnippet'],
            icon: Icon(Icons.bookmark_add_outlined, color: p.muted),
            onPressed: () => editSnippetDialog(context, Snippet(id: '', name: h.split(' ').first, cmd: h)),
          ),
          onTap: () => s.run(h),
          onLongPress: () => s.run(h, enter: false),
        );
      },
    );
  }

  Widget _themes(BuildContext context) {
    final l = S.of(context);
    final p = context.pal;
    final h = widget.session.host;
    final saved = Store.i.hosts.any((x) => x.id == h.id);
    Future<void> save() async {
      setState(() {});
      if (saved) await Store.i.updateHost(h);
      widget.session.refreshView();
    }

    final st = Store.i.settings;
    return ListView(padding: const EdgeInsets.fromLTRB(12, 6, 12, 8), children: [
      Text(l.f('themeForHost', {'host': hostTitle(h)}), style: TextStyle(color: p.muted, fontSize: 12.5)),
      const SizedBox(height: 6),
      Wrap(spacing: 6, runSpacing: 6, children: [
        ChoiceChip(
          key: const ValueKey('host-theme-default'),
          label: Text(l['useDefault']),
          selected: h.termTheme == null,
          onSelected: (_) {
            h.termTheme = null;
            save();
          },
        ),
        for (final name in terminalThemes.keys)
          ChoiceChip(
            key: ValueKey('host-theme-$name'),
            label: Text(name),
            selected: h.termTheme == name,
            onSelected: (_) {
              h.termTheme = name;
              save();
            },
          ),
      ]),
      const SizedBox(height: 10),
      Wrap(spacing: 6, runSpacing: 6, children: [
        ChoiceChip(
          key: const ValueKey('host-font-default'),
          label: Text(l['useDefault']),
          selected: h.termFont == null,
          onSelected: (_) {
            h.termFont = null;
            save();
          },
        ),
        for (final f in terminalFonts.entries)
          ChoiceChip(
            key: ValueKey('host-font-${f.key}'),
            label: Text(f.value, style: TextStyle(fontFamily: f.key)),
            selected: h.termFont == f.key,
            onSelected: (_) {
              h.termFont = f.key;
              save();
            },
          ),
      ]),
      Row(children: [
        Text(l['fontSize']),
        Expanded(
          child: Slider(
            key: const ValueKey('host-font-size'),
            value: (h.termFontSize ?? st.fontSize).clamp(8, 30),
            min: 8,
            max: 30,
            divisions: 22,
            label: '${(h.termFontSize ?? st.fontSize).round()}',
            onChanged: (v) {
              h.termFontSize = v.roundToDouble();
              save();
            },
          ),
        ),
        Text('${(h.termFontSize ?? st.fontSize).round()}'),
      ]),
    ]);
  }
}

/// Open sessions as chips: tap switches, × closes, + opens another.
class SessionBar extends StatelessWidget {
  const SessionBar(
      {super.key,
      required this.current,
      required this.onSwitch,
      required this.onClose,
      required this.onAdd,
      required this.bg,
      required this.fg});
  final TermSession current;
  final void Function(TermSession) onSwitch;
  final void Function(TermSession) onClose;
  final VoidCallback onAdd;
  final Color bg, fg;

  @override
  Widget build(BuildContext context) {
    final l = S.of(context);
    final p = context.pal;
    return ListenableBuilder(
      listenable: Sessions.i,
      builder: (context, _) => Container(
        key: const ValueKey('session-bar'),
        color: bg,
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        child: Row(children: [
          Expanded(
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final s in Sessions.i.list)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: Material(
                    color: identical(s, current) ? p.accent.withValues(alpha: 0.22) : fg.withValues(alpha: 0.06),
                    borderRadius: BorderRadius.circular(10),
                    child: InkWell(
                      key: ValueKey('chip-${Sessions.i.list.indexOf(s)}'),
                      borderRadius: BorderRadius.circular(10),
                      canRequestFocus: false,
                      onTap: identical(s, current) ? null : () => onSwitch(s),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(8, 0, 2, 0),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          OsBadge(osId: s.osId, status: s.status),
                          const SizedBox(width: 6),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 150),
                            child: Text(hostTitle(s.host),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: fg, fontSize: 13)),
                          ),
                          IconButton(
                            key: ValueKey('chip-close-${Sessions.i.list.indexOf(s)}'),
                            tooltip: l['closeSession'],
                            visualDensity: VisualDensity.compact,
                            iconSize: 16,
                            color: fg,
                            icon: const Icon(Icons.close),
                            onPressed: () => onClose(s),
                          ),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          IconButton(
            key: const ValueKey('session-add'),
            tooltip: l['newSession'],
            visualDensity: VisualDensity.compact,
            color: fg,
            icon: const Icon(Icons.add),
            onPressed: onAdd,
          ),
        ]),
      ),
    );
  }
}

/// Small round badge with the Linux distribution's initial and colour.
class OsBadge extends StatelessWidget {
  const OsBadge({super.key, required this.osId, required this.status});
  final String? osId;
  final SessStatus status;

  static const _colors = {
    'ubuntu': Color(0xFFE95420),
    'debian': Color(0xFFA80030),
    'centos': Color(0xFF932279),
    'rocky': Color(0xFF10B981),
    'almalinux': Color(0xFF0F4266),
    'fedora': Color(0xFF51A2DA),
    'alpine': Color(0xFF0D597F),
    'arch': Color(0xFF1793D1),
    'amzn': Color(0xFFFF9900),
    'rhel': Color(0xFFEE0000),
    'opensuse-leap': Color(0xFF73BA25),
    'kali': Color(0xFF367BF0),
  };

  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    final id = osId;
    final ring = switch (status) { SessStatus.connected => p.green, SessStatus.connecting => p.amber, _ => p.red };
    return Container(
      key: ValueKey('os-${id ?? 'unknown'}'),
      width: 20,
      height: 20,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: id == null ? Colors.transparent : (_colors[id] ?? p.muted),
        shape: BoxShape.circle,
        border: Border.all(color: ring, width: 2),
      ),
      child: id == null
          ? null
          : Text(id[0].toUpperCase(),
              style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700)),
    );
  }
}

/// Snippet sheet: name (pencil edits the snippet), editable command,
/// Cancel / Paste / Run. {{name}} placeholders are asked first.
Future<void> showSnippetRunSheet(BuildContext context, TermSession s, Snippet sn) async {
  final cmd = TextEditingController(text: sn.cmd);
  final r = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (c) {
      final l = S.of(c);
      final p = c.pal;
      return Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 16 + MediaQuery.viewInsetsOf(c).bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(Icons.bolt, color: p.amber),
            const SizedBox(width: 8),
            Expanded(child: Text(sn.name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            if (sn.id.isNotEmpty)
              IconButton(
                key: const ValueKey('snip-sheet-edit'),
                tooltip: l['edit'],
                icon: const Icon(Icons.edit_outlined),
                onPressed: () async {
                  Navigator.pop(c);
                  await editSnippetDialog(context, sn);
                },
              ),
          ]),
          const SizedBox(height: 8),
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              key: const ValueKey('snip-sheet-cmd'),
              controller: cmd,
              minLines: 2,
              maxLines: 8,
              autocorrect: false,
              enableSuggestions: false,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: [
            TextButton(
                key: const ValueKey('snip-sheet-cancel'), onPressed: () => Navigator.pop(c), child: Text(l['cancel'])),
            OutlinedButton(
                key: const ValueKey('snip-sheet-paste'),
                onPressed: () => Navigator.pop(c, 'paste'),
                child: Text(l['paste'])),
            FilledButton(
                key: const ValueKey('snip-sheet-run'), onPressed: () => Navigator.pop(c, 'run'), child: Text(l['run'])),
          ]),
        ]),
      );
    },
  );
  if (r == null || !context.mounted) return;
  final filled = await fillSnippetVars(context, cmd.text);
  if (filled == null) return;
  s.run(filled, enter: r == 'run');
}

/// Asks for each {{name}} in [cmd]; returns the filled command, or null when
/// cancelled. Commands without variables come back unchanged.
Future<String?> fillSnippetVars(BuildContext context, String cmd) async {
  final vars = snippetVars(cmd);
  if (vars.isEmpty) return cmd;
  final ctl = {for (final v in vars) v: TextEditingController()};
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) {
      final l = S.of(c);
      return AlertDialog(
        title: Text(l['snippetVars']),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final v in vars)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: TextField(
                key: ValueKey('var-$v'),
                controller: ctl[v],
                autocorrect: false,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: v),
              ),
            ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l['cancel'])),
          FilledButton(key: const ValueKey('var-ok'), onPressed: () => Navigator.pop(c, true), child: Text(l['ok'])),
        ],
      );
    },
  );
  if (ok != true) return null;
  return fillSnippet(cmd, {for (final e in ctl.entries) e.key: e.value.text});
}

/// Add (sn null or id empty) or edit a snippet: name, folder, command.
Future<void> editSnippetDialog(BuildContext context, Snippet? sn) async {
  final name = TextEditingController(text: sn?.name ?? '');
  final folder = TextEditingController(text: sn?.folder ?? '');
  final cmd = TextEditingController(text: sn?.cmd ?? '');
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) {
      final l = S.of(c);
      return AlertDialog(
        title: Text(sn == null || sn.id.isEmpty ? l['addSnippet'] : l['edit']),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              key: const ValueKey('snip-name'), controller: name, decoration: InputDecoration(labelText: l['name'])),
          TextField(
              key: const ValueKey('snip-folder'),
              controller: folder,
              decoration: InputDecoration(labelText: l['snippetFolder'])),
          Directionality(
            textDirection: TextDirection.ltr,
            child: TextField(
              key: const ValueKey('snip-cmd'),
              controller: cmd,
              minLines: 2,
              maxLines: 6,
              autocorrect: false,
              style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
              decoration: InputDecoration(labelText: l['command'], helperText: l['snippetVarsHint'], helperMaxLines: 3),
            ),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l['cancel'])),
          FilledButton(
              key: const ValueKey('snip-save'), onPressed: () => Navigator.pop(c, true), child: Text(l['save'])),
        ],
      );
    },
  );
  if (ok != true || cmd.text.trim().isEmpty) return;
  await Store.i.upsertSnippet(Snippet(
    id: sn == null || sn.id.isEmpty ? newId() : sn.id,
    name: name.text.trim().isEmpty ? cmd.text.trim().split(' ').first : name.text.trim(),
    cmd: cmd.text.trim(),
    folder: folder.text.trim(),
  ));
}

/// Paperclip: picks a file, uploads it to /tmp on the server over SFTP and
/// types its (quoted) path. Returns the remote path, or null.
Future<String?> uploadToTmp(BuildContext context, TermSession s) async {
  final l = S.of(context);
  final client = s.client;
  if (client == null) {
    toast(context, l['notConnected']);
    return null;
  }
  final f = await pickFromDevice();
  if (f == null || !context.mounted) return null;
  final safe = f.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final remote = '/tmp/$safe';
  toast(context, l.f('uploadingTo', {'path': remote}));
  try {
    final fs = await RemoteFs.open(client);
    if (f.path != null) {
      await fs.uploadFile(File(f.path!), remote);
    } else {
      await fs.writeBytes(remote, f.bytes!);
    }
  } catch (e) {
    if (context.mounted) toast(context, l.f('opFailed', {'msg': '$e'}));
    return null;
  }
  s.sendRaw("'$remote' ");
  return remote;
}

/// Key ids a volume key can be set to, with readable names.
String volumeLabel(String id, S l) => id == 'off' ? l['off'] : keyLabel(id);

/// Keeps the keyboard state for [TerminalKey] users (used by tests).
TerminalKey? keyFor(String id) => specialKeys[id];
