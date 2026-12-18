/// 消息长按菜单的**四个回调**（`chat_page.dart` L1949-2017 + 气泡里的
/// `_showMenu`）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 菜单弹层本身在 `msg_action_menu_test.dart` 里测过；这里测的是**点了之后真的
/// 发生了什么** —— 四个入口共用同一条发送链路（[_send]），另写一条必漏：
///
///   * **复制**：整条进剪贴板 + 一条「已复制」回执；
///   * **引用**：以 `> ` 前缀填回输入框、光标落末尾、发送键跟着亮起来
///     （纯赋值不触发 listener，`_hasInput` 要自己补 —— 补漏了就是
///     "填进去了却还是麦克风"）；输入框里已经有话时是**追加**不是覆盖；
///   * **编辑后重发**：原话填回输入框，**原消息先留着**（改不改由用户决定）；
///   * **重新回答**：只在**最后一条 AI 回答**上给；清掉本轮半截输出、
///     把最后一条用户消息重发一次（真的走一遍 `_send`）。
///
/// 页面走真实路径：注册表里一条活着的会话 → 页面接上它；`newSession` /
/// `prompt` 由 [FakeAcp] 覆盖（真发消息要起 node 进程，本机做不到）。
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/state/session_registry.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart'
    show ChatMsg, ChatRole;

import '_chat_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ws = '/tmp/ws-msg-menu';

  late FakeAcp acp;

  /// 起一个已接上会话、消息流里有一问一答的页面。
  Future<void> boot(WidgetTester tester, {bool running = false}) async {
    final h = await ChatHarness.create(tester);
    acp = FakeAcp();
    final reg = SessionRegistry();
    addLiveSession(
      reg,
      acp: acp,
      workspace: ws,
      running: running,
      messages: <ChatMsg>[
        ChatMsg(text: '第一句用户话', role: ChatRole.user),
        ChatMsg(text: '旧的助手回答', role: ChatRole.assistant),
      ],
    );
    await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 用户气泡里的正文（普通 Text）。
  ///
  /// ⚠️ 同一句话会出现**两次**：顶栏的会话标题（取第一句用户消息，15sp 单行）
  /// 与气泡正文（13.5sp）。气泡在树里更靠后，取 `.last`。
  Finder userBody() => find.text('第一句用户话').last;

  /// AI 正文走的是富文本（`RichAssistantBody` → RichText），`find.text`
  /// 默认不认，得按内容找。
  Finder aiBody(String text) => find.byWidgetPredicate(
        (w) => w is RichText && w.text.toPlainText().contains(text),
      );

  Future<void> longPress(WidgetTester tester, Finder f) async {
    await tester.longPress(f);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> closeMenu(WidgetTester tester) async {
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    if (nav.canPop()) {
      nav.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  String inputText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  /// 等真实文件 I/O 跑完（`_send` 里要读一次 `mcp_servers.json`，
  /// fake-async 下真 I/O 的 future 不会自己完成 —— 见
  /// `kb_page_notice_test.dart` 文件头记过的那个坑）。
  Future<void> flushRealIo(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 300));
  }

  group('用户气泡的菜单', () {
    testWidgets('长按 → 复制 / 选择文字 / 引用 / 编辑后重发 四项（没有"重新回答"）',
        (tester) async {
      await boot(tester);
      await longPress(tester, userBody());

      expect(find.text('复制'), findsOneWidget);
      expect(find.text('选择文字'), findsOneWidget);
      expect(find.text('引用'), findsOneWidget);
      expect(find.text('编辑后重发'), findsOneWidget);
      expect(find.text('重新回答'), findsNothing,
          reason: '重新回答只给 AI 回答，用户消息没有"重发"这回事');
      await closeMenu(tester);
    });

    testWidgets('复制 → 整条进剪贴板 + 「已复制」回执', (tester) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          calls.add(call);
          return null;
        },
      );
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));

      await boot(tester);
      await longPress(tester, userBody());
      await tester.tap(find.text('复制'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final setData = calls.firstWhere((c) => c.method == 'Clipboard.setData');
      expect((setData.arguments as Map)['text'], '第一句用户话');
      expect(find.text('已复制'), findsOneWidget);
      expect(find.text('复制'), findsNothing, reason: '菜单要先关掉');
    });

    testWidgets('引用 → 填回输入框、光标到末尾、发送键亮起来', (tester) async {
      await boot(tester);
      expect(find.byTooltip('发送'), findsNothing, reason: '空输入框给的是麦克风');

      await longPress(tester, userBody());
      await tester.tap(find.text('引用'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(inputText(tester), '> 第一句用户话\n');
      expect(find.byTooltip('发送'), findsOneWidget,
          reason: '填了字就必须把发送键亮起来（`_hasInput` 要自己补）');
      final tf = tester.widget<TextField>(find.byType(TextField));
      expect(tf.controller!.selection.baseOffset, tf.controller!.text.length,
          reason: '光标要落到末尾，接着就能打字');
    });

    testWidgets('引用：输入框里已经有话 → 追加在后面，不覆盖', (tester) async {
      await boot(tester);
      // 先引用一次
      await longPress(tester, userBody());
      await tester.tap(find.text('引用'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(inputText(tester), '> 第一句用户话\n');

      // 再引用一次：必须是追加
      await longPress(tester, userBody());
      await tester.tap(find.text('引用'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        inputText(tester),
        '> 第一句用户话\n\n> 第一句用户话\n',
        reason: '引用是"往里加一句"，不是"替换掉刚才那句"',
      );
    });

    testWidgets('编辑后重发 → 原话填回输入框，原消息**先留着**', (tester) async {
      await boot(tester);
      await longPress(tester, userBody());
      await tester.tap(find.text('编辑后重发'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(inputText(tester), '第一句用户话');
      // 顶栏标题 + 气泡各一份（`find.text` 还认 EditableText，所以输入框里
      // 那份也算）—— 只要 ≥2 就说明**气泡还在**。
      expect(find.text('第一句用户话').evaluate().length,
          greaterThanOrEqualTo(2),
          reason: '一填回来就删 = 手滑一下原话就没了，不许删');
      await closeMenu(tester);
    });

    testWidgets('选择文字 → 进入选区模式，长按不再弹我们的菜单', (tester) async {
      await boot(tester);
      await longPress(tester, userBody());
      await tester.tap(find.text('选择文字'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(SelectionArea), findsOneWidget,
          reason: '选区模式下正文换成 SelectionArea（才能拖选）');

      await longPress(tester, userBody());
      expect(find.text('复制'), findsNothing,
          reason: '选区模式里长按归系统选择，不再弹我们的菜单');
      await closeMenu(tester);
    });
  });

  group('AI 回答的菜单与「重新回答」', () {
    testWidgets('只有**最后一条** AI 回答有「重新回答」', (tester) async {
      final h = await ChatHarness.create(tester);
      acp = FakeAcp();
      final reg = SessionRegistry();
      addLiveSession(
        reg,
        acp: acp,
        workspace: ws,
        messages: <ChatMsg>[
          ChatMsg(text: '早的一条回答', role: ChatRole.assistant),
          ChatMsg(text: '后来的一句', role: ChatRole.user),
          ChatMsg(text: '最新的回答', role: ChatRole.assistant),
        ],
      );
      await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
      await tester.pump(const Duration(milliseconds: 100));

      // 最后一条 → 有
      await longPress(tester, aiBody('最新的回答'));
      expect(find.text('重新回答'), findsOneWidget);
      await closeMenu(tester);

      // 不是最后一条 → 没有
      await longPress(tester, aiBody('早的一条回答'));
      expect(find.text('重新回答'), findsNothing,
          reason: '只有最后一条能重发（历史消息删不掉，重发会叠出双胞胎）');
      await closeMenu(tester);
    });

    testWidgets('正在跑的时候点「重新回答」→ 直接不动作（不许并发第二轮）',
        (tester) async {
      await boot(tester, running: true);
      await longPress(tester, aiBody('旧的助手回答'));
      expect(find.text('重新回答'), findsOneWidget);
      await tester.tap(find.text('重新回答'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await flushRealIo(tester);
      expect(acp.prompted, isEmpty, reason: '运行中必须先拒绝，不能并发第二个 prompt');
      expect(find.text('旧的助手回答'), findsWidgets, reason: '原消息一个都不许动');
      expect(tester.takeException(), isNull);
    });

    testWidgets('空闲时点「重新回答」→ 清掉半截输出，把最后一条用户消息重发一次',
        (tester) async {
      await boot(tester);
      await longPress(tester, aiBody('旧的助手回答'));
      await tester.tap(find.text('重新回答'));
      await tester.pump();
      await flushRealIo(tester);

      expect(acp.prompted, <String>['第一句用户话'],
          reason: '重发的就是最后一条用户消息，一个字不差');
      expect(acp.newSessionCalls, 1, reason: '会话还没建过 → 这时才建');
      expect(find.text('旧的助手回答'), findsNothing,
          reason: '本轮半截输出要先清掉，否则会叠在旧轮次上');
      // 用户消息重新上屏：顶栏标题 + 气泡各一份 = 恰好 2
      // （输入框已被 `_send` 清空，不会再多一份）
      expect(find.text('第一句用户话').evaluate().length, 2,
          reason: '重发后气泡要回来，且只出现一条（去重是 live 优先）');
      // 回合收尾：`_running` 被放回 false（顶栏不再显示"停止"）
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byTooltip('停止'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
