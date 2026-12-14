// Settings > Customize keyboard: key groups (up to 4 keys each; the first 3
// form the bar above the keyboard, all of them are in the key panel), drag to
// reorder, add / edit / delete, reset; plus the user's own keys (combos and
// text macros). Everything here is part of Settings, so it is in the backup.
import 'package:flutter/material.dart';

import '../keybar.dart';
import '../l10n.dart';
import '../models.dart';
import '../store.dart';
import '../themes.dart';
import 'common.dart';

class KeyboardScreen extends StatelessWidget {
  const KeyboardScreen({super.key});

  Future<void> _save() => Store.i.saveSettings();

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Store.i,
      builder: (context, _) {
        final st = Store.i.settings;
        final s = S.of(context);
        final p = context.pal;
        final groups = st.keyGroups;
        return Scaffold(
          appBar: AppBar(title: Text(s['customizeKeyboard']), actions: [
            IconButton(
              key: const ValueKey('kbd-reset'),
              tooltip: s['defaults'],
              icon: const Icon(Icons.restart_alt),
              onPressed: () async {
                if (!await confirm(context, s['defaults'], s['resetKeysBody'], ok: s['reset'])) return;
                st.keyGroups = copyGroups(defaultKeyGroups);
                await _save();
              },
            ),
          ]),
          floatingActionButton: FloatingActionButton.extended(
            key: const ValueKey('kbd-add-group'),
            onPressed: () async {
              final g = await editKeyGroup(context, const []);
              if (g == null || g.isEmpty) return;
              st.keyGroups.add(g);
              await _save();
            },
            icon: const Icon(Icons.add),
            label: Text(s['addGroup']),
          ),
          body: ListView(padding: const EdgeInsets.fromLTRB(14, 8, 14, 96), children: [
            Text(s['keyGroupsHint'], style: TextStyle(color: p.muted, fontSize: 13)),
            const SizedBox(height: 10),
            ReorderableListView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              onReorderItem: (a, b) {
                final g = st.keyGroups.removeAt(a);
                st.keyGroups.insert(b, g);
                _save();
              },
              children: [
                for (var i = 0; i < groups.length; i++)
                  Padding(
                    key: ValueKey('group-$i-${groups[i].join(',')}'),
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Material(
                      color: i < barGroups ? p.accent.withValues(alpha: 0.10) : p.surface,
                      borderRadius: BorderRadius.circular(12),
                      child: ListTile(
                        key: ValueKey('group-$i'),
                        contentPadding: const EdgeInsetsDirectional.only(start: 4, end: 4),
                        leading: ReorderableDragStartListener(
                          index: i,
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(Icons.drag_indicator, color: p.muted),
                          ),
                        ),
                        title: Directionality(
                          textDirection: TextDirection.ltr,
                          child: Wrap(spacing: 4, runSpacing: 4, children: [
                            for (final k in groups[i]) KeyChip(label: keyLabel(k, st.customKeys)),
                          ]),
                        ),
                        subtitle: i < barGroups
                            ? Text(s['onTheBar'], style: TextStyle(color: p.accent, fontSize: 11.5))
                            : null,
                        onTap: () async {
                          final g = await editKeyGroup(context, groups[i]);
                          if (g == null) return;
                          if (g.isEmpty) {
                            st.keyGroups.removeAt(i);
                          } else {
                            st.keyGroups[i] = g;
                          }
                          await _save();
                        },
                        trailing: IconButton(
                          key: ValueKey('group-del-$i'),
                          tooltip: s['delete'],
                          icon: Icon(Icons.remove_circle_outline, color: p.red),
                          onPressed: () {
                            st.keyGroups.removeAt(i);
                            _save();
                          },
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            Text(s['customKeys'], style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(s['customKeyHint'], style: TextStyle(color: p.muted, fontSize: 12.5)),
            const SizedBox(height: 6),
            for (final k in st.customKeys)
              ListTile(
                key: ValueKey('ckey-${k.id}'),
                leading: KeyChip(label: k.label),
                title: Ltr(k.send, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13)),
                onTap: () async {
                  final r = await editCustomKey(context, k);
                  if (r == null) return;
                  k.label = r.label;
                  k.send = r.send;
                  await _save();
                },
                trailing: IconButton(
                  key: ValueKey('ckey-del-${k.id}'),
                  tooltip: s['delete'],
                  icon: Icon(Icons.delete_outline, color: p.red),
                  onPressed: () {
                    st.customKeys.removeWhere((x) => x.id == k.id);
                    for (final g in st.keyGroups) {
                      g.remove('c:${k.id}');
                    }
                    st.keyGroups.removeWhere((g) => g.isEmpty);
                    _save();
                  },
                ),
              ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('ckey-add'),
                onPressed: () async {
                  final r = await editCustomKey(context, null);
                  if (r == null) return;
                  st.customKeys.add(r);
                  await _save();
                },
                icon: const Icon(Icons.add),
                label: Text(s['addCustomKey']),
              ),
            ),
          ]),
        );
      },
    );
  }
}

/// A key cap as shown in the editor.
class KeyChip extends StatelessWidget {
  const KeyChip({super.key, required this.label});
  final String label;
  @override
  Widget build(BuildContext context) {
    final p = context.pal;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration:
          BoxDecoration(color: p.surface2, borderRadius: BorderRadius.circular(7), border: Border.all(color: p.line)),
      child: Text(label,
          textDirection: TextDirection.ltr, style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13)),
    );
  }
}

/// Picks up to [groupMax] keys for a group. Returns the keys (empty = delete
/// the group), or null when cancelled.
Future<List<String>?> editKeyGroup(BuildContext context, List<String> current) {
  final sel = List.of(current);
  return showDialog<List<String>>(
    context: context,
    builder: (c) => StatefulBuilder(builder: (c, set) {
      final s = S.of(c);
      final p = c.pal;
      final custom = Store.i.settings.customKeys;
      final all = [...allKeyIds, for (final k in custom) 'c:${k.id}'];
      return AlertDialog(
        title: Text(s['editGroup']),
        scrollable: true,
        content: Directionality(
          textDirection: TextDirection.ltr,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Directionality(
              textDirection: S.of(c).direction,
              child: Text(s.f('groupPick', {'n': '$groupMax'}), style: TextStyle(color: p.muted, fontSize: 12.5)),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final k in sel)
                InputChip(
                  key: ValueKey('sel-$k'),
                  label: Text(keyLabel(k, custom), style: const TextStyle(fontFamily: 'JetBrainsMono')),
                  onDeleted: () => set(() => sel.remove(k)),
                ),
            ]),
            const Divider(height: 20),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final k in all.where((k) => !sel.contains(k)))
                ActionChip(
                  key: ValueKey('pick-$k'),
                  label: Text(keyLabel(k, custom), style: const TextStyle(fontFamily: 'JetBrainsMono')),
                  onPressed: sel.length >= groupMax ? null : () => set(() => sel.add(k)),
                ),
            ]),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(s['cancel'])),
          FilledButton(
              key: const ValueKey('group-save'), onPressed: () => Navigator.pop(c, sel), child: Text(s['save'])),
        ],
      );
    }),
  );
}

/// Add or edit a custom key (label + what it sends).
Future<CustomKey?> editCustomKey(BuildContext context, CustomKey? k) async {
  final label = TextEditingController(text: k?.label ?? '');
  final send = TextEditingController(text: k?.send ?? '');
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) {
      final s = S.of(c);
      return AlertDialog(
        title: Text(k == null ? s['addCustomKey'] : s['edit']),
        scrollable: true,
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            key: const ValueKey('ckey-label'),
            controller: label,
            maxLength: 12,
            decoration: InputDecoration(labelText: s['keyLabel']),
          ),
          TextField(
            key: const ValueKey('ckey-send'),
            controller: send,
            textDirection: TextDirection.ltr,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(fontFamily: 'JetBrainsMono'),
            decoration: InputDecoration(
                labelText: s['keySends'],
                hintText: r'^B%   sudo -i\n',
                helperText: s['keySendsHint'],
                helperMaxLines: 4),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(s['cancel'])),
          FilledButton(
              key: const ValueKey('ckey-save'), onPressed: () => Navigator.pop(c, true), child: Text(s['save'])),
        ],
      );
    },
  );
  if (ok != true || send.text.isEmpty) return null;
  final l = label.text.trim().isEmpty ? send.text.trim() : label.text.trim();
  return CustomKey(id: k?.id ?? newId(), label: l.length > 12 ? l.substring(0, 12) : l, send: send.text);
}
