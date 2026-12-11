// Smart router for workspace file & folder links tapped in chat or previews:
// 1. Folders inside the current workspace open directly in WorkspaceFilesPage.
// 2. Paths inside *another* existing workspace/session borrow that session's
//    scope and open directly without hitting `outside-root`.
// 3. Paths outside every registered workspace present a clean sheet offering
//    one-tap "Add as workspace & open", "Browse host directories", or "Copy".

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/artifacts.dart';
import '../../state/connection_state.dart';
import '../../state/sessions_state.dart';
import '../../state/workspace_state.dart';
import '../../state/workspaces_state.dart';
import '../chat/artifact_preview.dart';
import '../chat/widgets/change_card.dart' show copyPath;
import '../common/app_sheet.dart';
import '../common/brief_notice.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';
import '../workspace/directory_picker.dart';
import 'files_page.dart';

/// Matched workspace/session scope for a tapped path.
class WorkspacePathMatch {
  const WorkspacePathMatch({
    required this.sessionId,
    required this.root,
    required this.relativePath,
    required this.isCurrentSession,
  });

  final String sessionId;
  final String? root;
  final String relativePath;
  final bool isCurrentSession;
}

/// Expands leading `~` using [home] and trims trailing slashes (keeping `/`).
String normalizeWorkspacePath(String raw, {String? home}) {
  var p = raw.trim();
  if (p.isEmpty) return p;
  if (home != null && home.isNotEmpty) {
    final cleanHome = _trimTrailingSlash(home);
    if (p == '~') {
      p = cleanHome;
    } else if (p.startsWith('~/')) {
      p = '$cleanHome${p.substring(1)}';
    }
  }
  return _trimTrailingSlash(p);
}

String _trimTrailingSlash(String path) {
  var out = path;
  while (out.length > 1 && out.endsWith('/')) {
    out = out.substring(0, out.length - 1);
  }
  return out;
}

/// Returns the relative path of [absolutePath] inside [root], `''` when equal,
/// or `null` when [absolutePath] is outside [root].
String? relativePathWithin(String root, String absolutePath) {
  final cleanRoot = _trimTrailingSlash(root);
  final cleanPath = _trimTrailingSlash(absolutePath);
  if (cleanRoot.isEmpty || cleanPath.isEmpty) return null;
  if (cleanPath == cleanRoot) return '';
  if (cleanRoot == '/') {
    return cleanPath.startsWith('/') ? cleanPath.substring(1) : null;
  }
  final prefix = '$cleanRoot/';
  if (cleanPath.startsWith(prefix)) {
    return cleanPath.substring(prefix.length);
  }
  return null;
}

/// Finds the best matching session/workspace scope for [path].
/// Relative paths always belong to [currentSessionId].
/// Absolute paths first check [currentRoot], then fall back to the deepest
/// matching existing workspace/session root on the active host.
WorkspacePathMatch? matchSessionForPath({
  required String path,
  required String currentSessionId,
  String? currentRoot,
  required List<SessionSummary> sessions,
  required List<Workspace> workspaces,
}) {
  final clean = _trimTrailingSlash(path.trim());
  if (clean.isEmpty) {
    return WorkspacePathMatch(
      sessionId: currentSessionId,
      root: currentRoot,
      relativePath: '',
      isCurrentSession: true,
    );
  }
  if (!clean.startsWith('/')) {
    return WorkspacePathMatch(
      sessionId: currentSessionId,
      root: currentRoot,
      relativePath: clean == '.' ? '' : clean,
      isCurrentSession: true,
    );
  }
  if (currentRoot != null && currentRoot.isNotEmpty) {
    final rel = relativePathWithin(currentRoot, clean);
    if (rel != null) {
      return WorkspacePathMatch(
        sessionId: currentSessionId,
        root: _trimTrailingSlash(currentRoot),
        relativePath: rel,
        isCurrentSession: true,
      );
    }
  }

  WorkspacePathMatch? best;
  var bestLen = -1;

  void consider(String root, String sessionId) {
    if (root.isEmpty || sessionId.isEmpty) return;
    final rel = relativePathWithin(root, clean);
    if (rel == null) return;
    final normRoot = _trimTrailingSlash(root);
    if (normRoot.length > bestLen) {
      bestLen = normRoot.length;
      best = WorkspacePathMatch(
        sessionId: sessionId,
        root: normRoot,
        relativePath: rel,
        isCurrentSession: sessionId == currentSessionId,
      );
    }
  }

  // Prefer sessions sorted by most recently updated.
  final sortedSessions = [...sessions]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
  for (final s in sortedSessions) {
    final cwd = s.cwd;
    if (cwd != null && cwd.isNotEmpty) {
      consider(cwd, s.sessionId);
    }
  }

  // Also check registered workspaces that have attached sessions.
  for (final w in workspaces) {
    if (w.path.isNotEmpty && w.sessionIds.isNotEmpty) {
      consider(w.path, w.sessionIds.first);
    }
  }

  return best;
}

bool _looksLikeKnownFileExtension(String path) {
  final name = baseName(path).toLowerCase();
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return false;
  final ext = name.substring(dot + 1);
  if (ext.length > 8 || ext.contains(' ')) return false;
  // Common file extensions that are almost certainly files, not folders.
  const known = {
    'md', 'txt', 'json', 'yaml', 'yml', 'toml', 'xml', 'csv', 'tsv', 'log',
    'dart', 'js', 'ts', 'tsx', 'jsx', 'py', 'java', 'kt', 'kts', 'gradle',
    'rs', 'go', 'c', 'cc', 'cpp', 'h', 'hpp', 'swift', 'sh', 'zsh', 'bash',
    'html', 'htm', 'css', 'scss', 'svg', 'png', 'jpg', 'jpeg', 'webp', 'gif',
    'mp4', 'mov', 'mkv', 'webm', 'mp3', 'wav', 'm4a', 'aac', 'ogg', 'flac',
    'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'zip', 'jar', 'apk',
    'tar', 'gz', '7z', 'rar', 'patch', 'diff', 'sql', 'env', 'ini', 'cfg',
  };
  return known.contains(ext);
}

/// Opens a file or folder link from chat or preview.
/// - Folders inside the current or another existing workspace open directly in
///   [WorkspaceFilesPage].
/// - Files inside another existing workspace open in [ArtifactPreviewPage]
///   using that workspace's session scope.
/// - Paths outside every workspace open [_ExternalPathSheet].
Future<void> openWorkspaceLinkPath(
  BuildContext context, {
  required String sessionId,
  required String path,
  int turn = 0,
  bool allowSnapshotImage = false,
  bool forceFolderCheck = false,
}) async {
  ProviderContainer? container;
  try {
    container = ProviderScope.containerOf(context, listen: false);
  } catch (_) {
    container = null;
  }

  final trailingSlash = path.trim().endsWith('/');
  final client = container?.read(activeConnectionProvider).value?.client;
  final home = client?.mux.generation?.home;
  final normalized = normalizeWorkspacePath(path, home: home);

  if (container == null || client == null) {
    if (!context.mounted) return;
    _openArtifact(context, sessionId, normalized, turn: turn, allowSnapshotImage: allowSnapshotImage);
    return;
  }

  final currentRoot = container.read(workspaceRootProvider(sessionId));
  final sessions = container.exists(sessionsProvider)
      ? (container.read(sessionsProvider).value ?? const <SessionSummary>[])
      : const <SessionSummary>[];
  final workspaces = container.exists(workspacesProvider)
      ? container.read(workspacesProvider).workspaces
      : const <Workspace>[];

  final match = matchSessionForPath(
    path: normalized,
    currentSessionId: sessionId,
    currentRoot: currentRoot,
    sessions: sessions,
    workspaces: workspaces,
  );

  // Case 1: Outside every known workspace ->
  // Known file extensions (especially .apk, docs, media) are allowed directly by
  // the Host's absolute-path file API; open preview directly instead of blocking
  // behind the external folder sheet. Only folders / unknown paths show the sheet.
  if (match == null && normalized.startsWith('/')) {
    if (!trailingSlash && !forceFolderCheck && _looksLikeKnownFileExtension(normalized)) {
      if (!context.mounted) return;
      _openArtifact(
        context,
        sessionId,
        normalized,
        turn: turn,
        allowSnapshotImage: false,
      );
      return;
    }
    if (!context.mounted) return;
    await showExternalPathSheet(context, path: normalized);
    return;
  }

  final targetSessionId = match?.sessionId ?? sessionId;
  final relPath = match?.relativePath ?? normalized;

  // Case 2: Explicit folder (trailing slash or root).
  if (trailingSlash || relPath.isEmpty) {
    if (!context.mounted) return;
    await Navigator.of(context).push(WorkspaceFilesPage.route(targetSessionId, initialPath: relPath));
    return;
  }

  // Case 3: Ambiguous or forced folder check (no known file extension or retry from error).
  if (forceFolderCheck || !_looksLikeKnownFileExtension(normalized)) {
    try {
      await client.listWorkspace(targetSessionId, relPath);
      if (!context.mounted) return;
      await Navigator.of(context).push(WorkspaceFilesPage.route(targetSessionId, initialPath: relPath));
      return;
    } on DshRemoteException catch (e) {
      if (e.code == 'WORKSPACE_PATH_DENIED' || e.code == 'workspace-file/outside-workspace') {
        if (!context.mounted) return;
        await showExternalPathSheet(context, path: normalized);
        return;
      }
      // `workspace-file/not-directory` or other -> fall through to file preview.
    } catch (_) {
      // Fall through to file preview.
    }
  }

  if (!context.mounted) return;
  _openArtifact(
    context,
    targetSessionId,
    normalized,
    turn: turn,
    allowSnapshotImage: allowSnapshotImage && targetSessionId == sessionId,
  );
}

void _openArtifact(
  BuildContext context,
  String sessionId,
  String path, {
  required int turn,
  required bool allowSnapshotImage,
}) {
  unawaited(
    openPreview(
      context,
      ArtifactPreviewPage(
        sessionId: sessionId,
        artifact: Artifact(
          path: path,
          origin: ArtifactOrigin.linked,
          turn: turn,
          snapshotImage: allowSnapshotImage && artifactKindOf(path) == ArtifactKind.image,
        ),
      ),
    ),
  );
}

class _ExternalReadScopeCache {
  final Map<String, String> sessionByDir = <String, String>{};
  final Map<String, Future<String?>> inflightByDir = <String, Future<String?>>{};
}

// Per-connection cache of ephemeral standalone sessions created solely to read
// files outside registered workspaces without mutating the sidebar workspace list.
final Expando<_ExternalReadScopeCache> _externalScopeCaches = Expando<_ExternalReadScopeCache>(
  'dshExternalReadScopeCache',
);

/// Resolves a session scope capable of reading [filePath] when the active
/// session hits `outside-root`, without registering new sidebar workspaces.
///
/// Order:
/// 1. Borrow an existing registered workspace/session covering [filePath].
/// 2. Reuse a cached standalone read session for the same/ancestor directory on
///    the same connection ([cacheKey]), coalescing concurrent requests.
/// 3. Create one standalone session scoped directly to [filePath]'s parent
///    directory via [createStandaloneSession].
@visibleForTesting
Future<String?> resolveExternalReadSession({
  required Object cacheKey,
  required String filePath,
  required String currentSessionId,
  String? currentRoot,
  String? home,
  required List<SessionSummary> sessions,
  required List<Workspace> workspaces,
  required Future<String?> Function(String parentDir) createStandaloneSession,
}) async {
  final normalized = normalizeWorkspacePath(filePath, home: home);
  if (!normalized.startsWith('/')) return null;

  final match = matchSessionForPath(
    path: normalized,
    currentSessionId: currentSessionId,
    currentRoot: currentRoot,
    sessions: sessions,
    workspaces: workspaces,
  );
  if (match != null && match.sessionId.isNotEmpty && match.sessionId != currentSessionId) {
    return match.sessionId;
  }

  final cache = _externalScopeCaches[cacheKey] ??= _ExternalReadScopeCache();
  String? cachedSid;
  var bestLen = -1;
  for (final entry in cache.sessionByDir.entries) {
    if (entry.value.isEmpty || entry.value == currentSessionId) continue;
    if (relativePathWithin(entry.key, normalized) != null && entry.key.length > bestLen) {
      bestLen = entry.key.length;
      cachedSid = entry.value;
    }
  }
  if (cachedSid != null) return cachedSid;

  final cut = normalized.lastIndexOf('/');
  if (cut <= 0) return null;
  final parentDir = normalized.substring(0, cut);

  final existingInflight = cache.inflightByDir[parentDir];
  if (existingInflight != null) return existingInflight;

  final pending = () async {
    try {
      final sid = await createStandaloneSession(parentDir);
      if (sid != null && sid.isNotEmpty) {
        cache.sessionByDir[parentDir] = sid;
        return sid;
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      cache.inflightByDir.remove(parentDir);
    }
  }();
  cache.inflightByDir[parentDir] = pending;
  return pending;
}

/// Resolves (or lazily creates) an invisible standalone session scope capable
/// of reading [filePath] when the active session hits
/// `workspace-file/outside-workspace` / `WORKSPACE_PATH_DENIED`.
/// Never registers [filePath]'s parent directory into the sidebar workspaces.
Future<String?> ensureSessionForExternalPath(WidgetRef ref, String filePath, {required String currentSessionId}) async {
  final conn = ref.read(activeConnectionProvider).value;
  if (conn == null || conn.isLocal) return null;
  final client = conn.client;
  final home = client.mux.generation?.home;
  final currentRoot = ref.read(workspaceRootProvider(currentSessionId));
  final sessions = ref.read(sessionsProvider).value ?? const <SessionSummary>[];
  final workspaces = ref.read(workspacesProvider).workspaces;

  return resolveExternalReadSession(
    cacheKey: client,
    filePath: filePath,
    currentSessionId: currentSessionId,
    currentRoot: currentRoot,
    home: home,
    sessions: sessions,
    workspaces: workspaces,
    createStandaloneSession: (parentDir) async {
      final created = await client.createSession(cwd: parentDir);
      return created.sessionId.isNotEmpty ? created.sessionId : null;
    },
  );
}

/// Presents actions for a path outside every registered workspace.
Future<void> showExternalPathSheet(BuildContext context, {required String path}) async {
  await showAppSheet<void>(
    context,
    builder: (_) => _ExternalPathSheet(path: path),
  );
}

class _ExternalPathSheet extends ConsumerStatefulWidget {
  const _ExternalPathSheet({required this.path});

  final String path;

  @override
  ConsumerState<_ExternalPathSheet> createState() => _ExternalPathSheetState();
}

class _ExternalPathSheetState extends ConsumerState<_ExternalPathSheet> {
  bool _busy = false;
  String? _error;

  String get _folderCandidate {
    final p = _trimTrailingSlash(widget.path);
    if (_looksLikeKnownFileExtension(p)) {
      final cut = p.lastIndexOf('/');
      if (cut > 0) return p.substring(0, cut);
    }
    return p;
  }

  Future<void> _addWorkspaceAndOpen(String dirPath) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final client = ref.read(activeConnectionProvider).value?.client;
      if (client == null) {
        setState(() {
          _busy = false;
          _error = '当前未连接到电脑，请稍候重连后再试。';
        });
        return;
      }

      // Verify whether dirPath is actually a directory; if not, fall back to parent.
      var targetDir = dirPath;
      if (client.canBrowseDirectories) {
        try {
          await client.listDirectory(targetDir);
        } on DshRemoteException {
          final cut = targetDir.lastIndexOf('/');
          if (cut > 0) targetDir = targetDir.substring(0, cut);
        } catch (_) {}
      }

      final workspace = await ref.read(workspacesProvider.notifier).add(targetDir);
      String? sessionId = workspace.sessionIds.isNotEmpty ? workspace.sessionIds.first : null;
      if (sessionId == null) {
        final created = await createSessionInWorkspace(client, workspace.workspaceId, cwd: workspace.path);
        sessionId = created.sessionId;
      }
      if (!mounted) return;
      nav.pop();
      if (sessionId.isNotEmpty) {
        final rel = relativePathWithin(workspace.path, widget.path);
        final isFileTarget = rel != null && rel.isNotEmpty && _looksLikeKnownFileExtension(widget.path);
        if (isFileTarget) {
          await nav.push(
            ArtifactPreviewPage.route(
              sessionId: sessionId,
              artifact: Artifact(path: widget.path, origin: ArtifactOrigin.linked, turn: 0),
            ),
          );
        } else {
          await nav.push(WorkspaceFilesPage.route(sessionId, initialPath: rel ?? ''));
        }
      } else {
        messenger?.showBriefNotice('已添加到工作区列表');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = '添加工作区失败：$e';
      });
    }
  }

  Future<void> _browseHostDirectory() async {
    final nav = Navigator.of(context);
    final start = _folderCandidate;
    final picked = await nav.push<String>(
      MaterialPageRoute<String>(
        builder: (_) => DirectoryBrowserPage(
          start: start,
          confirmLabel: '加为工作区并打开',
          allowCreateOnConfirm: true,
        ),
      ),
    );
    if (picked != null && picked.isNotEmpty && mounted) {
      await _addWorkspaceAndOpen(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
    final canBrowse = client?.canBrowseDirectories ?? false;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetTitleBar('打开外部文件夹'),
            const SizedBox(height: 8),
            Text(
              '该路径不在当前会话的工作区范围内。你可以直接将它加为工作区并浏览里面的全部文件，或先查看电脑目录层级。',
              style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurfaceVariant, height: 1.45),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(AppShape.sm),
              ),
              child: SelectableText(
                widget.path,
                style: AppType.mono(size: 12.5, height: 1.4, color: colors.onSurface),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : () => _addWorkspaceAndOpen(_folderCandidate),
              icon: _busy
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(AppIcons.folder, size: 18),
              label: Text(_busy ? '正在添加并打开…' : '加为工作区并打开文件'),
            ),
            if (canBrowse) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _browseHostDirectory,
                icon: const Icon(Icons.account_tree_outlined, size: 18),
                label: const Text('先浏览电脑目录层级'),
              ),
            ],
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      await copyPath(context, widget.path);
                      if (context.mounted) Navigator.of(context).pop();
                    },
              icon: Icon(AppIcons.copy, size: 18),
              label: const Text('复制完整路径'),
            ),
          ],
        ),
      ),
    );
  }
}
