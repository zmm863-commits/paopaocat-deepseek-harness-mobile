/// 模型配置「上一次可用」快照与回滚的测试（0.86）。
///
/// ## 为什么这一层必须有测试
///
/// 它是**出事之后才跑**的代码：用户已经处于"所有模型一起不可用"的状态，界面上
/// 没有任何出口。这种代码平时永远不被执行，一旦写错（回滚了半个文件、把 overlay
/// 写坏、回滚到比当前更坏的状态）就是**把事故从一级变成二级**。
///
/// 所以这里逐个钉住四件事：
///   ① 快照的是**一对**文件（只回滚 overlay 等于没修，见 guard 的类注释）；
///   ② 回滚能真的把两个文件都还原；
///   ③ 没有快照时**什么都不做**（不能拿空内容把用户配置覆盖掉）；
///   ④ 错误分类**只认三条**明确的引擎加载失败 —— 网络、MCP、上游 5xx 都不许回滚。
library;

import 'dart:io';

import 'package:dsh_mobile/local/model_overlay_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late OverlayPair pair;

  setUp(() {
    root = Directory.systemTemp.createTempSync('dsh-guard-');
    pair = OverlayPair(
      filesDir: root.path,
      overlayPath: '${root.path}/model.overlay.yml',
    );
    File(pair.overlayPath).writeAsStringSync('overlay-v1');
    File('${root.path}/models.json').writeAsStringSync('{"v":1}');
  });

  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('记 last-good：一对文件都要留，且 hasGood 只认 overlay 那一份', () {
    expect(ModelOverlayGuard.hasGood(pair), isFalse,
        reason: '还没记过，不该说有快照');
    expect(ModelOverlayGuard.snapshotGood(pair), isTrue);
    expect(ModelOverlayGuard.hasGood(pair), isTrue);
    expect(pair.overlayLastGood.readAsStringSync(), 'overlay-v1');
    expect(pair.modelsLastGood.readAsStringSync(), '{"v":1}');
  });

  test('回滚：两个文件都还原（只还原 overlay 是假修 —— 下一次仍会按坏 models.json 重写）',
      () {
    ModelOverlayGuard.snapshotGood(pair);
    File(pair.overlayPath).writeAsStringSync('overlay-BAD');
    File('${root.path}/models.json').writeAsStringSync('{"v":2-BAD}');

    expect(ModelOverlayGuard.rollback(pair), isTrue);
    expect(File(pair.overlayPath).readAsStringSync(), 'overlay-v1');
    expect(File('${root.path}/models.json').readAsStringSync(), '{"v":1}',
        reason: 'models.json 是真正的来源，不回滚它等于下次又写回坏配置');
  });

  test('没有快照时回滚：什么都不做，返回 false（绝不能拿空内容覆盖用户配置）', () {
    expect(ModelOverlayGuard.rollback(pair), isFalse);
    expect(File(pair.overlayPath).readAsStringSync(), 'overlay-v1',
        reason: '没有 last-good 时必须原样不动');
  });

  test('写前现场（.prev）与 last-good 是两份：.prev 会跟着改动走，last-good 不动', () {
    ModelOverlayGuard.snapshotGood(pair);
    ModelOverlayGuard.snapshotPrevious(pair);
    File(pair.overlayPath).writeAsStringSync('overlay-v2');
    ModelOverlayGuard.snapshotPrevious(pair);

    expect(pair.overlayPrevious.readAsStringSync(), 'overlay-v2',
        reason: '.prev = 最近一次写之前的样子（用于事后看现场）');
    expect(pair.overlayLastGood.readAsStringSync(), 'overlay-v1',
        reason: 'last-good 只能在"真的开出会话"之后更新');
  });

  test('models.json 不存在时也能记快照（全新安装 / 还没配模型）', () {
    File('${root.path}/models.json').deleteSync();
    expect(ModelOverlayGuard.snapshotGood(pair), isTrue,
        reason: '至少 overlay 那份记上了，就不算失败');
    expect(ModelOverlayGuard.hasGood(pair), isTrue);
    // 回滚时没有 models 快照 → 只还原 overlay，不许把 models.json 写空。
    expect(ModelOverlayGuard.rollback(pair), isTrue);
    expect(File('${root.path}/models.json').existsSync(), isFalse);
  });

  group('错误分类：只认"配置把引擎搞死"这三条', () {
    test('厂家没注册上（0.85 真机原文）→ 回滚', () {
      expect(
        ModelOverlayGuard.isConfigFatal(
            'session/new 失败：no adapter registered for provider "custom"'),
        isTrue,
      );
    });

    test('插件条目没激活 → 回滚', () {
      expect(ModelOverlayGuard.isConfigFatal('dsh: warning: 1 entry did not activate'),
          isTrue);
    });

    test('插件 import 阶段炸了 → 回滚', () {
      expect(ModelOverlayGuard.isConfigFatal('llm-pi-ai: failed to import'),
          isTrue);
    });

    test('裸 Internal error 不归它管（MCP / 上游 5xx 也长这样）→ 不回滚', () {
      expect(ModelOverlayGuard.isConfigFatal('session/new 失败：Internal error'),
          isFalse,
          reason: '把它算进来会导致"网络一抖就回滚用户刚改的配置"');
    });

    test('MCP 起不来 / HTTP 401 / 超时 → 不回滚', () {
      for (final e in <String>[
        'mcp-client(dsh-office): initial connection or tool synchronization failed',
        'HTTP 401 unauthorized',
        'TimeoutException after 0:00:30',
      ]) {
        expect(ModelOverlayGuard.isConfigFatal(e), isFalse, reason: e);
      }
    });
  });

  group('接线：这三件事缺一样，回滚就是死代码', () {
    // 为什么读源码：这条链路只有真机出事才会走（起一个坏引擎），widget 测试里
    // 造不出"插件没激活"的进程。但"接线被删掉"是完全静默的 —— 代码还在、
    // 测试还绿、出事时却没救。项目里已有同类做法（ai_role_test 读源码断言）。
    final src = File('lib/ui/pages/chat_page.dart').readAsStringSync();

    test('会话起失败时调用回滚', () {
      expect(src.contains('final healed = await _healConfig(e);'), isTrue,
          reason: 'ACP 起不来（引擎条目没激活）正是要救的那一幕');
    });

    test('第一条消息建会话失败时也调用回滚（两条路都要能救）', () {
      expect(
        RegExp(r'await _healConfig\(e\)').allMatches(src).length,
        greaterThanOrEqualTo(2),
        reason: '只在 _start 里救的话，用户进了会话页点发送触发的那条路仍然是死的',
      );
    });

    test('会话真的起来之后要记 last-good（不记的话永远没有快照可回）', () {
      expect(
        RegExp(r'_markConfigGood\(\);').allMatches(src).length,
        greaterThanOrEqualTo(2),
        reason: '恢复会话与新建会话成功，都算"真的开出来了"',
      );
    });

    test('写 overlay 之前留 .prev 现场（不然坏配置会被下一次改动覆盖，只剩一句报错）', () {
      final rt = File('lib/local/dsh_runtime.dart').readAsStringSync();
      expect(
        RegExp(r'ModelOverlayGuard\.snapshotPrevious').allMatches(rt).length,
        greaterThanOrEqualTo(2),
        reason: 'writeModelConfig 与最小 overlay 那条路都要留现场',
      );
    });
  });
}
