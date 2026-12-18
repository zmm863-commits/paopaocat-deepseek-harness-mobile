/// 排队 / 中断并发送（`chat_page.dart` L2328-2386）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// ACP 同一会话**只允许一个 prompt 在飞**（运行中再发会直接回
/// `Invalid params: a prompt is already in flight for this session`），
/// 所以会话页刻意**不做「不打断地插话」**，只给两种协议真支持的方式：
///
///   * **排队**：本轮自然结束时由 `_flushPendingSend` 接着发 → 有一条
///     「已排队，本轮结束后自动发送」的回执；
///   * **中断并发送**：先 `session/cancel`，同样等本轮结束再发 →
///     **没有**排队回执（它走的是另一条分支，不能混）。
///
/// 两者的共同前提：输入框必须有内容（空句子不排队，避免"回执说排了其实没排"）；
/// 入口只在**运行中**给（`onSendLongPress: _running ? … : null`）。
///
/// 页面走的是真实路径：注册表里一条 `running=true` 的活会话 → 页面接上它。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/state/session_registry.dart';
import 'package:dsh_mobile/ui/widgets/input_bar.dart';

import '_chat_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ws = '/tmp/ws-queue';

  /// 发送/停止那个圆钮（tooltip = 「停止」；顶栏的「停止」是普通文字按钮，
  /// 不带 Tooltip，所以 `find.byTooltip` 只会命中它）。
  Finder sendButton() => find.byTooltip('停止');

  /// 起一个"正在跑 + 输入框里已经有话"的会话页。
  Future<void> boot(
    WidgetTester tester, {
    bool running = true,
    String? initialText = '排队的这句话',
  }) async {
    final h = await ChatHarness.create(tester);
    final reg = SessionRegistry();
    addLiveSession(reg, acp: FakeAcp(), workspace: ws, running: running);
    await pumpChatPage(
      tester,
      harness: h,
      reg: reg,
      workspacePath: ws,
      initialText: initialText,
    );
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> openSendModeMenu(WidgetTester tester) async {
    await tester.longPress(sendButton());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  String inputText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  group('入口：只在运行中给', () {
    testWidgets('运行中 + 有文字 → 长按发送键弹出两种发送方式', (tester) async {
      await boot(tester);
      expect(sendButton(), findsOneWidget, reason: '有文字时右边是发送/停止圆钮');

      await openSendModeMenu(tester);

      expect(find.text('排队：本轮结束后发送'), findsOneWidget);
      expect(find.text('中断并发送'), findsOneWidget);
      expect(find.text('插话'), findsNothing,
          reason: '协议不允许第二个 prompt 在飞 —— 不给点了必报错的选项');
    });

    testWidgets('空闲时长按不弹菜单（空闲时短按就是发送）', (tester) async {
      await boot(tester, running: false);
      // 空闲时圆钮是「发送」（不是「停止」），长按挂在它身上
      final idleButton = find.byTooltip('发送');
      expect(idleButton, findsOneWidget);
      await tester.longPress(idleButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('排队：本轮结束后发送'), findsNothing);
      expect(find.text('中断并发送'), findsNothing);
    });
  });

  group('排队分支', () {
    testWidgets('点「排队」→ 有回执、输入框清空、菜单收起', (tester) async {
      await boot(tester);
      expect(inputText(tester), '排队的这句话');

      await openSendModeMenu(tester);
      await tester.tap(find.text('排队：本轮结束后发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('已排队，本轮结束后自动发送'), findsOneWidget,
          reason: '用户要看得见"这句话没丢，等这轮跑完会发出去"');
      expect(inputText(tester), isEmpty, reason: '排队后输入框必须清空');
      expect(find.text('排队：本轮结束后发送'), findsNothing, reason: '菜单收起');
      // 输入空了 → 右边圆钮换回麦克风（`canSend` 归零）
      expect(sendButton(), findsNothing);
      expect(find.byType(InputBar), findsOneWidget);
    });

    testWidgets('回执只有 2 秒（不是常驻占位）', (tester) async {
      await boot(tester);
      await openSendModeMenu(tester);
      await tester.tap(find.text('排队：本轮结束后发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('已排队，本轮结束后自动发送'), findsOneWidget);

      // 2s duration + 退场动画
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('已排队，本轮结束后自动发送'), findsNothing);
    });
  });

  group('中断并发送分支', () {
    testWidgets('点「中断并发送」→ 输入清空，但**没有**排队回执（另一条分支）',
        (tester) async {
      await boot(tester);
      expect(inputText(tester), '排队的这句话');

      await openSendModeMenu(tester);
      await tester.tap(find.text('中断并发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(inputText(tester), isEmpty, reason: '同样要清空（这句话已排队待发）');
      expect(find.text('中断并发送'), findsNothing, reason: '菜单收起');
      expect(find.text('已排队，本轮结束后自动发送'), findsNothing,
          reason: '中断分支不弹排队回执 —— 它走的是 session/cancel 那条路');
      expect(tester.takeException(), isNull);
    });

    testWidgets('中断并发送真的发了 session/cancel（会话 id 已知时）',
        (tester) async {
      // 这条要"有会话 id"：`_cancel()` 只有在 sessionId 非空时才发得出去。
      // ⚠️ 带 sessionId 会让 `_adoptLive` 顺手去读一次磁盘转录（读转录要起
      //    node 进程），所以这里只推帧、不用 pumpAndSettle。
      final h = await ChatHarness.create(tester);
      final acp = FakeAcp();
      final reg = SessionRegistry();
      addLiveSession(
        reg,
        acp: acp,
        workspace: ws,
        sessionId: 'sess-cancel-1',
        running: true,
      );
      await pumpChatPage(
        tester,
        harness: h,
        reg: reg,
        workspacePath: ws,
        resumeSessionId: 'sess-cancel-1',
        initialText: '要中断的这句话',
      );
      await tester.pump(const Duration(milliseconds: 200));

      expect(acp.fakeIo.wroteContaining('session/cancel'), isFalse,
          reason: '还没点就不许先取消');

      await openSendModeMenu(tester);
      await tester.tap(find.text('中断并发送'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(acp.fakeIo.wroteContaining('session/cancel'), isTrue,
          reason: '中断并发送必须真的把 session/cancel 发出去');
      expect(acp.fakeIo.wroteContaining('sess-cancel-1'), isTrue,
          reason: '取消的是当前这条会话');
      expect(inputText(tester), isEmpty);
    });
  });
}
