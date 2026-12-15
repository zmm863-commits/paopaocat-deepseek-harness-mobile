// 0.89 新功能的纯逻辑测试。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/local/custom_mcp.dart';
import 'package:dsh_mobile/local/workspace_checkpoint.dart';
import 'package:dsh_mobile/state/usage_store.dart';
import 'package:dsh_mobile/storage/credentials_store.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart';
import 'package:dsh_mobile/ui/widgets/rich_segments.dart';

void main() {
  group('A2 搜索相关', () {
    test('RichMermaidSegment 被解析出来（D1）', () {
      final segs = parseRichSegments('看这个图：\n\n```mermaid\ngraph TD\nA-->B\n```\n\n完。');
      expect(segs.whereType<RichMermaidSegment>(), hasLength(1));
      expect(segs.whereType<RichMermaidSegment>().single.code,
          contains('A-->B'));
    });

    test('没有闭合的 mermaid 围栏按文本处理（不吞内容）', () {
      final segs = parseRichSegments('```mermaid\ngraph TD\nA-->B');
      expect(segs.whereType<RichMermaidSegment>(), isEmpty);
      expect(segs.whereType<RichTextSegment>().single.raw, contains('graph TD'));
    });
  });

  group('A4 diff 判据', () {
    test('有 @@ 分节算 diff', () {
      expect(looksLikeDiff('@@ -1,2 +1,2 @@\n-a\n+b'), isTrue);
    });
    test('没有 @@ 但同时有 --- 与 +++ 也算', () {
      expect(looksLikeDiff('--- a/x\n+++ b/x\n-a\n+b'), isTrue);
    });
    test('普通输出不算 diff', () {
      expect(looksLikeDiff('hello\nworld'), isFalse);
    });
  });

  group('A5 工作区快照', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('cp49_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('快照后改文件，恢复能还原', () async {
      final ws = Directory('${tmp.path}/ws')..createSync();
      File('${ws.path}/a.txt').writeAsStringSync('原始内容');
      final cp = WorkspaceCheckpoint(
          workspaceDir: ws.path, rootDir: '${tmp.path}/checkpoints');
      final snap = await cp.snapshot();
      expect(snap, isNotNull);
      File('${ws.path}/a.txt').writeAsStringSync('被改过了');
      final n = await WorkspaceCheckpoint.restore(snap!, ws.path);
      expect(n, greaterThanOrEqualTo(1));
      expect(File('${ws.path}/a.txt').readAsStringSync(), '原始内容');
    });

    test('恢复不会删除快照之后新建的文件', () async {
      final ws = Directory('${tmp.path}/ws')..createSync();
      File('${ws.path}/a.txt').writeAsStringSync('v1');
      final cp = WorkspaceCheckpoint(
          workspaceDir: ws.path, rootDir: '${tmp.path}/checkpoints');
      final snap = await cp.snapshot();
      File('${ws.path}/new.txt').writeAsStringSync('新文件');
      await WorkspaceCheckpoint.restore(snap!, ws.path);
      expect(File('${ws.path}/new.txt').existsSync(), isTrue,
          reason: '不删快照之外的文件（界面也这么写）');
    });
  });

  group('C1 自定义 MCP', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('mcp49_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('保存后读回；空文件返回空表', () async {
      final store = CustomMcpStore('${tmp.path}/mcp_servers.json');
      expect(await store.load(), isEmpty);
      await store.save(const [
        CustomMcp(name: 'm1', url: 'https://example.com/mcp', header: 'Bearer x')
      ]);
      final back = await store.load();
      expect(back, hasLength(1));
      expect(back.single.name, 'm1');
      expect(back.single.toAcp()['type'], 'http');
    });

    test('合法性判断', () {
      expect(isValidCustomMcp('a', 'https://x/mcp'), isTrue);
      expect(isValidCustomMcp('', 'https://x/mcp'), isFalse);
      expect(isValidCustomMcp('a', 'ftp://x'), isFalse);
      expect(isValidCustomMcp('a', 'not a url'), isFalse);
    });
  });

  group('C2 多连接', () {
    test('SavedEndpoint 往返 JSON', () {
      const ep = SavedEndpoint(
          host: '10.0.0.2', port: 8788, useTls: true, fingerprint: 'AA:BB');
      final back = SavedEndpoint.fromJson(ep.toJson());
      expect(back.host, '10.0.0.2');
      expect(back.port, 8788);
      expect(back.useTls, isTrue);
      expect(back.fingerprint, 'AA:BB');
      expect(back.label, '10.0.0.2:8788');
    });

    test('公网地址时 label 用公网地址', () {
      const ep = SavedEndpoint(
          host: 'x', port: 1, relayUrl: 'wss://a.trycloudflare.com');
      expect(ep.label, 'wss://a.trycloudflare.com');
    });
  });

  group('C3 用量按天', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('usage49_'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('add 会记按天，且落盘能读回来', () async {
      final p = '${tmp.path}/usage.json';
      final s = UsageStore(path: p);
      await s.add(route: 'p/m', charsIn: 10, charsOut: 20);
      final today = DateTime.now();
      final key = '${today.year.toString().padLeft(4, '0')}-'
          '${today.month.toString().padLeft(2, '0')}-'
          '${today.day.toString().padLeft(2, '0')}';
      expect(s.byDay[key], isNotNull);
      expect(s.byDay[key]![0], 1);

      final s2 = UsageStore(path: p);
      await s2.load();
      expect(s2.byDay[key]![1], 10);
      expect(s2.byDay[key]![2], 20);
    });
  });
}
