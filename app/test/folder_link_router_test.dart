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
}
