import 'dart:async';

import 'package:dsh_app/ui/files/folder_link_router.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

SessionSummary _session(String id, String cwd, {int updatedSec = 100}) => SessionSummary(
  sessionId: id,
  cwd: cwd,
  updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedSec * 1000),
  running: false,
  blank: false,
  agentAvailable: true,
);

Workspace _workspace(String id, String path, List<String> sessionIds) => Workspace(
  workspaceId: id,
  path: path,
  title: id,
  sessionIds: sessionIds,
);

void main() {
  group('normalizeWorkspacePath', () {
    test('expands tilde and trims trailing slashes', () {
      expect(normalizeWorkspacePath('~/Documents/mod/', home: '/Users/leidai'), '/Users/leidai/Documents/mod');
      expect(normalizeWorkspacePath('~', home: '/Users/leidai/'), '/Users/leidai');
      expect(normalizeWorkspacePath('/'), '/');
    });
  });

  group('relativePathWithin', () {
    test('handles exact match, child path, and outside path', () {
      expect(relativePathWithin('/Users/a/proj', '/Users/a/proj'), '');
      expect(relativePathWithin('/Users/a/proj', '/Users/a/proj/build/libs'), 'build/libs');
      expect(relativePathWithin('/Users/a/proj', '/Users/a/proj2/build'), isNull);
    });
  });

  group('matchSessionForPath', () {
    test('matches current workspace for relative and in-root paths', () {
      final rel = matchSessionForPath(
        path: 'build/libs',
        currentSessionId: 's1',
        currentRoot: '/Users/a/dsh调优',
        sessions: const [],
        workspaces: const [],
      );
      expect(rel?.sessionId, 's1');
      expect(rel?.relativePath, 'build/libs');
      expect(rel?.isCurrentSession, isTrue);

      final abs = matchSessionForPath(
        path: '/Users/a/dsh调优/patches/',
        currentSessionId: 's1',
        currentRoot: '/Users/a/dsh调优',
        sessions: const [],
        workspaces: const [],
      );
      expect(abs?.sessionId, 's1');
      expect(abs?.relativePath, 'patches');
    });

    test('matches another existing workspace/session for cross-project folder', () {
      final matched = matchSessionForPath(
        path: '/Users/a/Documents/儿童学习我的世界 mod/build/libs',
        currentSessionId: 's1',
        currentRoot: '/Users/a/Documents/dsh调优',
        sessions: [
          _session('s-root', '/Users/a/Documents', updatedSec: 200),
          _session('s-mod', '/Users/a/Documents/儿童学习我的世界 mod', updatedSec: 150),
        ],
        workspaces: [
          _workspace('w-mod', '/Users/a/Documents/儿童学习我的世界 mod', ['s-mod']),
        ],
      );
      // Picks the deepest matching root, not the shallow parent directory.
      expect(matched?.sessionId, 's-mod');
      expect(matched?.relativePath, 'build/libs');
      expect(matched?.isCurrentSession, isFalse);
    });

    test('returns null when absolute path is outside every known workspace', () {
      final matched = matchSessionForPath(
        path: '/Users/a/Downloads/unknown-mod',
        currentSessionId: 's1',
        currentRoot: '/Users/a/Documents/dsh调优',
        sessions: [_session('s1', '/Users/a/Documents/dsh调优')],
        workspaces: [_workspace('w1', '/Users/a/Documents/dsh调优', ['s1'])],
      );
      expect(matched, isNull);
    });
  });

  group('resolveExternalReadSession', () {
    test('reuses an existing matching workspace session without creating a new one', () async {
      final createdDirs = <String>[];
      final sid = await resolveExternalReadSession(
        cacheKey: Object(),
        filePath: '/Users/a/Documents/projB/dist/book.pdf',
        currentSessionId: 's-cur',
        currentRoot: '/Users/a/Documents/projA',
        sessions: [_session('s-b', '/Users/a/Documents/projB')],
        workspaces: [_workspace('w-b', '/Users/a/Documents/projB', ['s-b'])],
        createStandaloneSession: (dir) async {
          createdDirs.add(dir);
          return 'should-not-be-called';
        },
      );

      expect(sid, 's-b');
      expect(createdDirs, isEmpty);
    });

    test('creates a standalone session on parentDir, caches it, and coalesces concurrent calls', () async {
      final conn = Object();
      final createdDirs = <String>[];
      final completer = Completer<String?>();

      final f1 = resolveExternalReadSession(
        cacheKey: conn,
        filePath: '/Users/a/Documents/画册/previews/v2_samples/p1.jpg',
        currentSessionId: 's-cur',
        currentRoot: '/Users/a/Documents/dsh调优',
        sessions: const [],
        workspaces: const [],
        createStandaloneSession: (dir) {
          createdDirs.add(dir);
          return completer.future;
        },
      );
      final f2 = resolveExternalReadSession(
        cacheKey: conn,
        filePath: '/Users/a/Documents/画册/previews/v2_samples/p2.jpg',
        currentSessionId: 's-cur',
        currentRoot: '/Users/a/Documents/dsh调优',
        sessions: const [],
        workspaces: const [],
        createStandaloneSession: (dir) async {
          createdDirs.add(dir);
          return 'unexpected-duplicate';
        },
      );

      completer.complete('s-ephemeral-1');
      final results = await Future.wait([f1, f2]);
      expect(results, ['s-ephemeral-1', 's-ephemeral-1']);
      expect(createdDirs, ['/Users/a/Documents/画册/previews/v2_samples']);

      // Subsequent file in the same directory or a nested subdirectory reuses cache.
      final f3 = await resolveExternalReadSession(
        cacheKey: conn,
        filePath: '/Users/a/Documents/画册/previews/v2_samples/sub/p3.jpg',
        currentSessionId: 's-cur',
        currentRoot: '/Users/a/Documents/dsh调优',
        sessions: const [],
        workspaces: const [],
        createStandaloneSession: (dir) async {
          createdDirs.add(dir);
          return 'unexpected-third';
        },
      );
      expect(f3, 's-ephemeral-1');
      expect(createdDirs, hasLength(1));

      // A new connection instance gets a fresh cache and never leaks old session IDs.
      final f4 = await resolveExternalReadSession(
        cacheKey: Object(),
        filePath: '/Users/a/Documents/画册/previews/v2_samples/p1.jpg',
        currentSessionId: 's-cur',
        currentRoot: '/Users/a/Documents/dsh调优',
        sessions: const [],
        workspaces: const [],
        createStandaloneSession: (dir) async {
          createdDirs.add(dir);
          return 's-ephemeral-new-conn';
        },
      );
      expect(f4, 's-ephemeral-new-conn');
      expect(createdDirs, hasLength(2));
    });

    test('does not cache failed creations so retries can succeed', () async {
      final conn = Object();
      var attempts = 0;

      final first = await resolveExternalReadSession(
        cacheKey: conn,
        filePath: '/Users/a/scratch/verify_ok/final.png',
        currentSessionId: 's-cur',
        currentRoot: '/Users/a/Documents/dsh调优',
        sessions: const [],
        workspaces: const [],
        createStandaloneSession: (_) async {
          attempts++;
          throw StateError('transient disconnect');
        },
      );
      expect(first, isNull);
      expect(attempts, 1);

      final second = await resolveExternalReadSession(
        cacheKey: conn,
        filePath: '/Users/a/scratch/verify_ok/final.png',
        currentSessionId: 's-cur',
        currentRoot: '/Users/a/Documents/dsh调优',
        sessions: const [],
        workspaces: const [],
        createStandaloneSession: (_) async {
          attempts++;
          return 's-recovered';
        },
      );
      expect(second, 's-recovered');
      expect(attempts, 2);
    });
  });
}
