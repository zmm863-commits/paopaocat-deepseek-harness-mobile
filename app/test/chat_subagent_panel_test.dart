/// 子智能体面板（`chat_page.dart` L2623-2738 + 顶栏计数入口）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 0.89 加的这条能力在补测之前**没有断言级测试**，而它有三条容易改坏的规矩：
///   1. **只有认得出的子智能体工具卡才计数**（工具名/标题里带 `subagent`），
///      普通工具卡不许混进来 —— 顶栏那颗按钮出现与否全靠这个判断；
///   2. 面板里三种状态各有各的文案与颜色：**运行中 / 失败 / 已完成**
///      （`in_progress` 与"状态还没来"都算运行中）；
///   3. 面板**不做一个点不动的按钮**：单独打断某一个子智能体做不到
///      （要 `interrupt_agent`，工具只能模型自己调），所以只写一句说明。
///
/// 页面本身4000 行，这里走的是它**真实存在**的那条路：
/// `SessionRegistry` 里已经有一条活着的会话 → 页面 `_adoptLive()` 接上它
/// （真机上"切页再回来"走的就是同一条），不新起进程、不起 node。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/state/session_registry.dart';
import 'package:dsh_mobile/ui/pages/chat_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart' show ChatMsg;

import '_chat_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 顶栏：子智能体入口的**独立**渲染测试（不牵扯整页）。
  group('顶栏计数入口（ChatTopBar）', () {
    Future<void> pumpTopBar(
      WidgetTester tester, {
      int subagentCount = 0,
      VoidCallback? onOpenSubagents,
    }) async {
      await tester.pumpWidget(MaterialApp(
        theme: buildDshTheme(),
        home: Scaffold(
          body: ChatTopBar(
            title: '会话标题',
            running: false,
            onCancel: () {},
            onOpenWorkspaces: null,
            artifactCount: 0,
            onOpenArtifacts: () {},
            subagentCount: subagentCount,
            onOpenSubagents: onOpenSubagents,
          ),
        ),
      ));
      await tester.pump();
    }

    testWidgets('0 个子智能体 → 不显示入口（不摆一个点开是空壳的按钮）',
        (tester) async {
      await pumpTopBar(tester, subagentCount: 0, onOpenSubagents: () {});
      expect(find.textContaining('子智能体'), findsNothing);
    });

    testWidgets('有子智能体 → 显示「子智能体 N」，点了真的回调', (tester) async {
      var opened = 0;
      await pumpTopBar(
        tester,
        subagentCount: 3,
        onOpenSubagents: () => opened++,
      );
      expect(find.text('子智能体 3'), findsOneWidget);
      await tester.tap(find.text('子智能体 3'));
      await tester.pump();
      expect(opened, 1);
    });

    testWidgets('计数为 0 但有回调 → 仍然不显示（数量是唯一判据）',
        (tester) async {
      var opened = 0;
      await pumpTopBar(tester, subagentCount: 0, onOpenSubagents: () => opened++);
      expect(find.textContaining('子智能体'), findsNothing);
      expect(opened, 0);
    });
  });

  /// 整页：顶栏计数从真实消息里来 + 面板三态渲染。
  group('会话页 → 子智能体面板', () {
    const ws = '/tmp/ws-subagent';

    testWidgets('顶栏只数子智能体工具卡：普通工具卡不算', (tester) async {
      final h = await ChatHarness.create(tester);
      final reg = SessionRegistry();
      addLiveSession(
        reg,
        acp: FakeAcp(),
        workspace: ws,
        messages: <ChatMsg>[
          toolCard(), // subagent · in_progress
          toolCard(status: 'failed'),
          toolCard(status: 'completed'),
          toolCard(title: 'Bash', command: 'ls -la', status: 'completed'),
        ],
      );
      await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('子智能体 3'), findsOneWidget,
          reason: '三张子智能体卡计 3，`Bash` 那张不算');
      expect(tester.takeException(), isNull);
    });

    testWidgets('一个子智能体都没有 → 顶栏不出入口', (tester) async {
      final h = await ChatHarness.create(tester);
      final reg = SessionRegistry();
      addLiveSession(
        reg,
        acp: FakeAcp(),
        workspace: ws,
        messages: <ChatMsg>[
          toolCard(title: 'Bash', command: 'ls', status: 'completed'),
        ],
      );
      await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.textContaining('子智能体'), findsNothing);
    });

    testWidgets('点顶栏入口 → 面板列出每张卡：状态三态 + 输入摘要',
        (tester) async {
      final h = await ChatHarness.create(tester);
      final reg = SessionRegistry();
      addLiveSession(
        reg,
        acp: FakeAcp(),
        workspace: ws,
        messages: <ChatMsg>[
          toolCard(
              title: 'subagent 研究员',
              command: '去查一下这三份资料的口径',
              status: 'in_progress'),
          toolCard(title: 'subagent 写手', command: '写一段开场白',
              status: 'failed'),
          toolCard(title: 'subagent 校对', command: '通读并挑错',
              status: 'completed'),
          // 状态还没来（null）→ 也要按"运行中"显示，不能装成已完成
          toolCard(title: 'subagent 新来的', command: '', status: null),
        ],
      );
      await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('子智能体 4'), findsOneWidget);

      // ⚠️ 消息流里的工具卡与面板里的条目**用的是同一批词**
      // （「失败」「已完成」两处都会出现），所以这里一律按"打开前 → 打开后
      //  多了几条"来断言，只对面板新增的部分负责。
      int count(String t) => find.text(t).evaluate().length;
      final beforeRunning = count('运行中');
      final beforeFailed = count('失败');
      final beforeDone = count('已完成');
      final beforeRefresh = find.byIcon(Icons.autorenew).evaluate().length;
      final beforeErrIcon = find.byIcon(Icons.error_outline).evaluate().length;
      final beforeOkIcon =
          find.byIcon(Icons.check_circle_outline).evaluate().length;

      await tester.tap(find.text('子智能体 4'));
      // 弹层是动画出来的：给几帧，别用 pumpAndSettle（会话页有常驻计时器）
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 面板标题：数量如实
      expect(find.text('子智能体（4）'), findsOneWidget);
      // 说明：不做一个点不动的按钮（单独打断某个子智能体做不到，就写清楚）
      expect(find.textContaining('想单独打断某一个'), findsOneWidget);

      // 三种状态：in_progress 与"状态还没来(null)"都算运行中
      expect(count('运行中') - beforeRunning, 2);
      expect(count('失败') - beforeFailed, 1);
      expect(count('已完成') - beforeDone, 1);

      // 输入摘要（工具卡的命令）也要露出来，否则看不出这个子智能体在干嘛
      expect(find.text('去查一下这三份资料的口径'), findsOneWidget);
      expect(find.text('通读并挑错'), findsOneWidget);

      // 状态图标跟着走：运行中 = autorenew，失败 = error_outline，
      // 完成 = check_circle_outline
      expect(find.byIcon(Icons.autorenew).evaluate().length - beforeRefresh, 2);
      expect(find.byIcon(Icons.error_outline).evaluate().length - beforeErrIcon,
          1);
      expect(
          find.byIcon(Icons.check_circle_outline).evaluate().length - beforeOkIcon,
          1);

      expect(tester.takeException(), isNull);
    });

    testWidgets('没有标题的子智能体卡：面板里如实写 subagent，不编名字',
        (tester) async {
      final h = await ChatHarness.create(tester);
      final reg = SessionRegistry();
      addLiveSession(
        reg,
        acp: FakeAcp(),
        workspace: ws,
        messages: <ChatMsg>[
          // 认得出（命令里带 subagent）但没有标题 → 回退成 `subagent`
          toolCard(title: '', command: 'call subagent now', status: 'completed'),
        ],
      );
      await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('子智能体 1'), findsOneWidget);
      final before = find.text('subagent').evaluate().length;
      await tester.tap(find.text('子智能体 1'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('子智能体（1）'), findsOneWidget);
      expect(find.text('subagent').evaluate().length - before, 1,
          reason: '标题取不到就写 subagent（不编一个名字）');
      expect(find.text('call subagent now'), findsOneWidget,
          reason: '输入摘要照常显示');
    });
  });
}
