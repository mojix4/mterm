// Docker tab of the Tools screen: containers grouped by compose project,
// images (in use / unused / dangling), pull, prune and remove, shell into a
// container, and a safe compose-file editor (backup, `docker compose config
// -q` validation, automatic revert, Pull & Recreate).
//
// Agentless like lib/server_tools.dart: plain shell over SSH exec; docker
// runs as root, through `sudo -n`, or as the plain user (in the docker group).
// Command flow and checks adapted from ZentraDeck (MIT, (c) 2026 Amir Hamrang,
// https://github.com/CyberRhythm/ZentraDeck): docker_manager.go,
// docker_compose.go.
import 'dart:convert';

import 'server_tools.dart';

/// `docker <args>` as root / sudo -n / plain user.
String dockerAs(String args) => asRoot('docker $args');

/// One read-only block: containers with compose labels, which image each one
/// really uses, and all images.
final dockerOverviewCommand = 'export LC_ALL=C; '
    'if ! command -v docker >/dev/null 2>&1; then echo NO_DOCKER; exit 0; fi; '
    'echo @@ps; '
    '${dockerAs("ps -a --no-trunc --format '{{.ID}}\\t{{.Names}}\\t{{.Image}}\\t{{.State}}\\t{{.Status}}\\t{{.Label \"com.docker.compose.project\"}}\\t{{.Label \"com.docker.compose.project.config_files\"}}\\t{{.Label \"com.docker.compose.project.working_dir\"}}'")} 2>&1; '
    'echo @@inspect; IDS=\$(${dockerAs('ps -aq --no-trunc')} 2>/dev/null); '
    'if [ -n "\$IDS" ]; then ${dockerAs("inspect --format '{{.Id}}\\t{{.Image}}' \$IDS")} 2>/dev/null; fi; '
    'echo @@images; '
    '${dockerAs("images --no-trunc --format '{{.ID}}\\t{{.Repository}}\\t{{.Tag}}\\t{{.Size}}\\t{{.CreatedSince}}'")} 2>/dev/null; '
    'echo @@end';

class DContainer {
  const DContainer({
    required this.id,
    required this.name,
    required this.image,
    required this.state,
    required this.status,
    this.project = '',
    this.configFile = '',
    this.workingDir = '',
  });
  final String id, name, image, state, status;

  /// Compose project ('' = standalone container).
  final String project;

  /// First compose file of the project ('' when unknown).
  final String configFile;
  final String workingDir;
  bool get running => state == 'running';
  String get shortId => shortDockerId(id);
}

class DImage {
  DImage({required this.id, required this.repo, required this.tag, required this.size, required this.created});
  final String id, repo, tag, size, created;
  final List<String> containers = [];
  bool get dangling => repo == '<none>' || repo.isEmpty;
  bool get inUse => containers.isNotEmpty;
  String get ref => dangling ? shortDockerId(id) : (tag.isEmpty || tag == '<none>' ? repo : '$repo:$tag');
}

class ComposeStack {
  ComposeStack(this.name, this.configFile, this.workingDir);
  final String name, configFile, workingDir;
  final List<DContainer> containers = [];
  int get running => containers.where((c) => c.running).length;
}

class DockerOverview {
  const DockerOverview({required this.hasDocker, this.containers = const [], this.images = const [], this.error = ''});
  final bool hasDocker;
  final List<DContainer> containers;
  final List<DImage> images;

  /// What docker printed instead of a list (e.g. permission denied), or ''.
  final String error;

  /// Compose projects (sorted by name) and standalone containers.
  (List<ComposeStack>, List<DContainer>) grouped() {
    final stacks = <String, ComposeStack>{};
    final loose = <DContainer>[];
    for (final c in containers) {
      if (c.project.isEmpty) {
        loose.add(c);
        continue;
      }
      stacks.putIfAbsent(c.project, () => ComposeStack(c.project, c.configFile, c.workingDir)).containers.add(c);
    }
    final list = stacks.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    for (final s in list) {
      s.containers.sort((a, b) => a.name.compareTo(b.name));
    }
    loose.sort((a, b) => a.name.compareTo(b.name));
    return (list, loose);
  }

  int get inUseCount => images.where((i) => i.inUse).length;
  int get unusedCount => images.where((i) => !i.inUse).length;
  int get danglingCount => images.where((i) => i.dangling).length;
}

String shortDockerId(String id) {
  final s = id.startsWith('sha256:') ? id.substring(7) : id;
  return s.length > 12 ? s.substring(0, 12) : s;
}

String _norm(String ref) {
  var r = ref.trim();
  for (final p in const ['docker.io/library/', 'docker.io/', 'library/']) {
    if (r.startsWith(p)) r = r.substring(p.length);
  }
  return r;
}

DockerOverview parseDockerOverview(String out) {
  if (out.contains('NO_DOCKER')) return const DockerOverview(hasDocker: false);
  final sec = splitSections(out);
  final containers = <DContainer>[];
  final psText = sec['ps'] ?? '';
  for (final line in psText.split('\n')) {
    final f = line.split('\t');
    if (f.length < 5 || !RegExp(r'^[0-9a-f]{12,64}$').hasMatch(f[0].trim())) continue;
    final cfg = f.length > 6 ? f[6].split(',').first.trim() : '';
    final wd = f.length > 7 ? f[7].trim() : '';
    containers.add(DContainer(
      id: f[0].trim(),
      name: f[1].trim(),
      image: f[2].trim(),
      state: f[3].trim().toLowerCase(),
      status: f[4].trim(),
      project: f.length > 5 ? f[5].trim() : '',
      configFile: cfg.isEmpty && wd.isNotEmpty ? '$wd/docker-compose.yml' : cfg,
      workingDir: wd,
    ));
  }
  final usedBy = <String, List<String>>{};
  for (final line in (sec['inspect'] ?? '').split('\n')) {
    final f = line.trim().split('\t');
    if (f.length != 2 || f[1].isEmpty) continue;
    final c = containers.where((x) => x.id == f[0]).firstOrNull;
    usedBy.putIfAbsent(f[1], () => []).add(c?.name ?? shortDockerId(f[0]));
  }
  final images = <DImage>[];
  final seen = <String>{};
  for (final line in (sec['images'] ?? '').split('\n')) {
    final f = line.trim().split('\t');
    if (f.length < 5 || !f[0].contains(RegExp(r'[0-9a-f]{12}'))) continue;
    if (!seen.add('${f[0]}|${f[1]}|${f[2]}')) continue;
    final img = DImage(id: f[0], repo: f[1], tag: f[2], size: f[3], created: f[4]);
    final names = {...?usedBy[img.id]};
    if (names.isEmpty) {
      // fallback: match by repo:tag (or repo for :latest) or by short id
      for (final c in containers) {
        final ref = _norm(c.image);
        final repo = _norm(img.repo);
        if (!img.dangling &&
            (ref == '$repo:${img.tag}' || (img.tag == 'latest' && ref == repo))) {
          names.add(c.name);
        } else if (ref == shortDockerId(img.id) || c.image == img.id) {
          names.add(c.name);
        }
      }
    }
    img.containers.addAll(names.toList()..sort());
    images.add(img);
  }
  images.sort((a, b) {
    if (a.inUse != b.inUse) return a.inUse ? -1 : 1;
    return a.ref.compareTo(b.ref);
  });
  var err = '';
  if (containers.isEmpty) {
    err = psText.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).join('\n');
  }
  return DockerOverview(hasDocker: true, containers: containers, images: images, error: err);
}

// ---- actions (all behind a confirm in the UI, except pull and shell)

final _imageRef = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._/:@-]{0,254}$');
bool isValidImageRef(String r) => _imageRef.hasMatch(r) && !r.contains('..') && !r.endsWith(':') && !r.endsWith('/');

String dockerPullCommand(String ref) {
  if (!isValidImageRef(ref)) throw ArgumentError(ref);
  return '${dockerAs('pull $ref')} 2>&1';
}

String dockerRemoveImageCommand(String id) {
  if (!isValidImageRef(id)) throw ArgumentError(id);
  return '${dockerAs('rmi $id')} 2>&1';
}

/// [all]: every unused image (`-a`); otherwise only dangling ones.
String dockerPruneImagesCommand({required bool all}) => '${dockerAs('image prune -f${all ? ' -a' : ''}')} 2>&1';

String dockerRemoveContainerCommand(String id) {
  if (!isSafeName(id)) throw ArgumentError(id);
  return '${dockerAs('rm $id')} 2>&1';
}

/// Typed into a new terminal: an interactive shell inside the container
/// (bash when it has one, else sh). Uses sudo when the user can't reach docker.
String dockerShellCommand(String id) {
  if (!isSafeName(id)) throw ArgumentError(id);
  const inner = "sh -c 'bash || sh'";
  return 'if [ "\$(id -u)" = 0 ] || docker ps >/dev/null 2>&1; then docker exec -it $id $inner; '
      'else sudo docker exec -it $id $inner; fi';
}

// ---- compose files

final _composePath = RegExp(r'^/[A-Za-z0-9._/@+-]+\.ya?ml$');
bool isValidComposePath(String p) => _composePath.hasMatch(p) && !p.split('/').contains('..');

/// Largest compose file the editor saves (it travels base64 in the command).
const maxComposeBytes = 64 * 1024;

/// Picks the compose command (v2 plugin or docker-compose), with sudo -n
/// when the user can't reach the docker socket. Sets DC and W (W prefixes
/// file writes that need root).
const _composeSetup = r'''
if [ "$(id -u)" = 0 ] || docker info >/dev/null 2>&1; then S=""; else S="sudo -n"; fi
if $S docker compose version >/dev/null 2>&1; then DC="$S docker compose"
elif command -v docker-compose >/dev/null 2>&1; then DC="$S docker-compose"
else echo MTERM_NOCOMPOSE; exit 4; fi
''';

String composeReadCommand(String path) {
  if (!isValidComposePath(path)) throw ArgumentError(path);
  return '${asRoot('cat ${shQuote(path)}')} 2>&1';
}

/// Backs the file up to `<file>.mterm.bak`, writes [content], validates it with
/// `docker compose config -q` and puts the backup back when that fails.
/// Prints MTERM_SAVED, or MTERM_INVALID followed by compose's error.
String composeSaveCommand(String path, String content) {
  if (!isValidComposePath(path)) throw ArgumentError(path);
  final bytes = utf8.encode(content);
  if (bytes.length > maxComposeBytes) throw ArgumentError('too large');
  final b64 = base64.encode(bytes);
  final f = shQuote(path);
  return '''export LC_ALL=C
F=$f
${_composeSetup.trim()}
if [ -w "\$F" ] || { [ ! -e "\$F" ] && [ -w "\$(dirname "\$F")" ]; }; then W=""; elif [ "\$(id -u)" = 0 ]; then W=""; else W="sudo -n"; fi
T=\$(mktemp) || exit 5
printf '%s' '$b64' | base64 -d > "\$T" || { rm -f "\$T"; exit 5; }
if [ -f "\$F" ]; then \$W cp -p "\$F" "\$F.mterm.bak" || { rm -f "\$T"; echo MTERM_NOWRITE; exit 6; }; fi
\$W cp "\$T" "\$F" || { rm -f "\$T"; echo MTERM_NOWRITE; exit 6; }
rm -f "\$T"
if ! OUT=\$(\$DC -f "\$F" config -q 2>&1); then
  if [ -f "\$F.mterm.bak" ]; then \$W cp "\$F.mterm.bak" "\$F"; fi
  echo MTERM_INVALID
  printf '%s\\n' "\$OUT"
  exit 3
fi
echo MTERM_SAVED''';
}

enum ComposeSave { saved, invalid, noCompose, noWrite, failed }

/// Result of [composeSaveCommand]'s output, with the error text to show.
(ComposeSave, String) parseComposeSave(String out, int? exitCode) {
  if (out.contains('MTERM_SAVED')) return (ComposeSave.saved, '');
  if (out.contains('MTERM_INVALID')) {
    return (ComposeSave.invalid, out.substring(out.indexOf('MTERM_INVALID') + 13).trim());
  }
  if (out.contains('MTERM_NOCOMPOSE')) return (ComposeSave.noCompose, '');
  if (out.contains('MTERM_NOWRITE')) return (ComposeSave.noWrite, out.replaceAll('MTERM_NOWRITE', '').trim());
  return (ComposeSave.failed, out.trim().isEmpty ? 'exit $exitCode' : out.trim());
}

/// `pull` then `up -d --remove-orphans` for the stack (confirmed in the UI).
String composePullRecreateCommand(String path) {
  if (!isValidComposePath(path)) throw ArgumentError(path);
  final f = shQuote(path);
  return '''export LC_ALL=C
${_composeSetup.trim()}
\$DC -f $f pull 2>&1 && \$DC -f $f up -d --remove-orphans 2>&1''';
}
