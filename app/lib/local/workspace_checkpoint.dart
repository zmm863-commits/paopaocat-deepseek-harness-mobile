import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

/// 工作区检查点（0.89，A5）：每轮开始前给工作区拍一张快照，可以回滚。
///
/// 边界（如实写清楚）：
///   * 只快照**单个文件**（跳过目录符号链接等），单文件 > 5 MB 跳过（不值当复制）；
///   * 一个会话最多留 5 张快照（自动淘汰最旧的）；
///   * 回滚是**把快照里的文件覆盖回工作区**，**不删除**快照之外的现有文件
///     （删用户新写的文件太危险；多出来的文件留着，界面会说明）。
class WorkspaceCheckpoint {
  WorkspaceCheckpoint({required this.workspaceDir, required this.rootDir});

  final String workspaceDir;

  /// 快照根目录：`<filesDir>/checkpoints/<sessionId>/<ts>/`。
  final String rootDir;

  static const int maxSnapshots = 5;
  static const int maxFileBytes = 5 * 1024 * 1024;

  /// 拍一张快照，返回快照目录路径（失败返回 null，不抛）。
  Future<String?> snapshot() async {
    try {
      final ws = Directory(workspaceDir);
      if (!ws.existsSync()) return null;
      final ts = DateTime.now().millisecondsSinceEpoch;
      final dest = Directory('$rootDir/$ts');
      if (!dest.existsSync()) dest.createSync(recursive: true);

      var count = 0;
      for (final e in ws.listSync(recursive: true, followLinks: false)) {
        if (e is! File) continue;
        final rel = e.path.substring(ws.path.length).replaceFirst(RegExp(r'^/'), '');
        if (rel.isEmpty) continue;
        try {
          if (e.lengthSync() > maxFileBytes) continue;
          final out = File('${dest.path}/$rel');
          if (!out.parent.existsSync()) out.parent.createSync(recursive: true);
          e.copySync(out.path);
          count++;
        } catch (_) {
          continue;
        }
      }
      debugPrint('[checkpoint] 快照 ${dest.path}：$count 个文件');
      await _prune();
      return dest.path;
    } catch (e) {
      debugPrint('[checkpoint] 快照失败：$e');
      return null;
    }
  }

  /// 列出快照（新到旧）。
  List<Directory> list() {
    final root = Directory(rootDir);
    if (!root.existsSync()) return const <Directory>[];
    final dirs = <Directory>[];
    for (final e in root.listSync(followLinks: false)) {
      if (e is! Directory) continue;
      final n = int.tryParse(e.uri.pathSegments.where((p) => p.isNotEmpty).last);
      if (n != null) dirs.add(e);
    }
    dirs.sort((a, b) => b.path.compareTo(a.path));
    return dirs;
  }

  Future<void> _prune() async {
    final dirs = list();
    for (var i = maxSnapshots; i < dirs.length; i++) {
      try {
        dirs[i].deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// 把 [snapshotDir] 的文件覆盖回工作区。返回恢复的文件数。
  static Future<int> restore(String snapshotDir, String workspaceDir) async {
    final src = Directory(snapshotDir);
    if (!src.existsSync()) return 0;
    final ws = Directory(workspaceDir);
    if (!ws.existsSync()) ws.createSync(recursive: true);
    var restored = 0;
    for (final e in src.listSync(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final rel = e.path.substring(src.path.length).replaceFirst(RegExp(r'^/'), '');
      if (rel.isEmpty) continue;
      try {
        final out = File('${ws.path}/$rel');
        if (!out.parent.existsSync()) out.parent.createSync(recursive: true);
        e.copySync(out.path);
        restored++;
      } catch (_) {}
    }
    debugPrint('[checkpoint] 已恢复 $restored 个文件（从 $snapshotDir）');
    return restored;
  }
}
