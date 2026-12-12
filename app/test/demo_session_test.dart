// 内置演示会话的性质网（0.88，2026-12-12）
//
// 演示是**新用户看到的第一个会话**，所以三条性质必须钉死：
//   1. 内容是只读的：产物不指向真实文件（path 为 null，点了不会去打开
//      一个不存在的路径，也就不会弹"找不到这个文件"打脸新用户）；
//   2. 演示里有**失败的工具卡 + 退出码**（这是 0.87 的能力，演示要如实展示，
//      不能只演一路成功 —— 那会让用户以为工具永不失败）；
//   3. 需求文本非空，且与用户消息一致（点「用这个开新会话」要能原样预填）。

import 'package:flutter_test/flutter_test.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart' as ft;

import 'package:dsh_mobile/data/demo_session.dart';
import 'package:dsh_mobile/ui/pages/demo_session_page.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart';

void main() {
  _pageTests();
  test('产物只显示、不指向真实文件（点了不会去打开不存在的路径）', () {
    final demo = airplaneGameDemo();
    expect(demo.artifacts, isNotEmpty);
    for (final a in demo.artifacts) {
      expect(a.path, isNull,
          reason: '演示产物必须没有真实路径 —— 否则点开就是「找不到这个文件」');
      expect(a.name, isNotEmpty);
      expect(a.extension, isNotEmpty);
    }
  });

  test('演示里含失败的工具卡且有可识别的退出码（如实展示失败）', () {
    final demo = airplaneGameDemo();
    final tools = demo.messages
        .where((m) => m.role == ChatRole.tool)
        .toList();
    expect(tools, isNotEmpty);
    final failed = tools.where((m) =>
        (m.toolOutput ?? '').contains('exit code 1'));
    expect(failed, isNotEmpty, reason: '要演一条失败，且退出码可被工具卡识别');
  });

  test('需求文本非空，且首条用户消息就是它（预填一字不差）', () {
    final demo = airplaneGameDemo();
    expect(demo.prompt.trim(), isNotEmpty);
    final firstUser =
        demo.messages.firstWhere((m) => m.role == ChatRole.user);
    expect(firstUser.text, demo.prompt);
  });

  test('消息里有真正的 AI 收尾（不是只有工具卡）', () {
    final demo = airplaneGameDemo();
    final ai = demo.messages
        .where((m) => m.role == ChatRole.assistant && m.text.trim().isNotEmpty)
        .toList();
    expect(ai.length, greaterThanOrEqualTo(3));
    expect(demo.headline.trim(), isNotEmpty);
    expect(demo.tookLabel.trim(), isNotEmpty);
  });
}

// ─────────────────────────────────────────────────────────────
// 页面级（2026-12-12 真机踩坑后补）：MessageStream 是 ListView.builder，
// 演示页曾把它嵌进外层 ListView → 高度塌成 0、消息一条都不显示。
// 这条测试直接 pump 整个页面，钉住"消息真的渲染出来 + 按钮在场"。

void _pageTests() {
  ft.testWidgets('演示页：消息流真的渲染出来（不是只有顶部说明）', (tester) async {
    final demo = airplaneGameDemo();
    await tester.pumpWidget(MaterialApp(
      home: DemoSessionPage(demo: demo, onUsePrompt: (_) {}),
    ));
    await tester.pump();

    // 顶部说明
    expect(find.text('一句话做出一个能玩的手机游戏'), findsOneWidget);
    // 用户那条需求（真机 bug 时这里找不到 —— 消息流高度为 0）
    expect(find.textContaining('飞机射击游戏'), findsWidgets);
    // 底部动作
    expect(find.text('用这个开新会话'), findsOneWidget);
  });
}
