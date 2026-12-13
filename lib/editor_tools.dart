// SFTP text editor helpers: find / replace, and local snapshots of a remote
// file taken right before each save (so an overwritten version can be
// brought back even without a server-side backup).
import 'dart:io';

import 'session_log.dart' show appDocsDir;

/// Start offsets of every match of [query] in [text].
List<int> findMatches(String text, String query, {bool caseSensitive = false}) {
  if (query.isEmpty) return const [];
  final h = caseSensitive ? text : text.toLowerCase();
  final q = caseSensitive ? query : query.toLowerCase();
  final out = <int>[];
  var i = h.indexOf(q);
  while (i >= 0) {
    out.add(i);
    i = h.indexOf(q, i + q.length);
  }
  return out;
}

/// [text] with every match of [query] replaced; returns the new text and count.
(String, int) replaceAllMatches(String text, String query, String replacement, {bool caseSensitive = false}) {
  final m = findMatches(text, query, caseSensitive: caseSensitive);
  if (m.isEmpty) return (text, 0);
  final b = StringBuffer();
  var last = 0;
  for (final i in m) {
    b
      ..write(text.substring(last, i))
      ..write(replacement);
    last = i + query.length;
  }
  b.write(text.substring(last));
  return (b.toString(), m.length);
}

/// Index in [matches] of the first match at or after [offset] (wrapping).
int nextMatch(List<int> matches, int offset) {
  if (matches.isEmpty) return -1;
  for (var i = 0; i < matches.length; i++) {
    if (matches[i] >= offset) return i;
  }
  return 0;
}

class Snapshot {
  const Snapshot(this.file, this.time, this.size);
  final File file;
  final DateTime time;
  final int size;
}

/// Keeps at most this many snapshots per remote file.
const maxSnapshotsPerFile = 10;

String _safe(String s) => s.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

/// Folder of snapshots for [path] on host [hostId].
Future<Directory> snapshotDir(String hostId, String path, {Directory? root}) async {
  final base = root ?? Directory('${(await appDocsDir()).path}${Platform.pathSeparator}snapshots');
  final name = _safe(path.replaceAll('/', '__'));
  return Directory('${base.path}${Platform.pathSeparator}${_safe(hostId)}${Platform.pathSeparator}$name');
}

/// Saves [text] (the version about to be overwritten) and prunes old ones.
Future<File> takeSnapshot(String hostId, String path, String text, {Directory? root, DateTime? now}) async {
  final d = await snapshotDir(hostId, path, root: root);
  await d.create(recursive: true);
  final t = now ?? DateTime.now();
  final stamp = t.toUtc().toIso8601String().replaceAll(':', '').replaceAll('.', '-');
  final f = File('${d.path}${Platform.pathSeparator}$stamp.txt');
  await f.writeAsString(text);
  final all = await listSnapshots(hostId, path, root: root);
  for (final old in all.skip(maxSnapshotsPerFile)) {
    try {
      await old.file.delete();
    } catch (_) {}
  }
  return f;
}

/// Snapshots of [path], newest first.
Future<List<Snapshot>> listSnapshots(String hostId, String path, {Directory? root}) async {
  final d = await snapshotDir(hostId, path, root: root);
  if (!await d.exists()) return const [];
  final out = <Snapshot>[];
  await for (final e in d.list()) {
    if (e is! File || !e.path.endsWith('.txt')) continue;
    final st = await e.stat();
    out.add(Snapshot(e, st.modified, st.size));
  }
  out.sort((a, b) => b.file.path.compareTo(a.file.path)); // ISO names sort by time
  return out;
}
