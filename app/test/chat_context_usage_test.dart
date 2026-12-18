/// 上下文占用显示（`chat_page.dart` L3832「上下文占用 x / y token」）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 这一行来自 ACP 的 `usage_update`（`used` = 上下文里已有多少 token，
/// `size` = contextWindow）。它刻意只说「**占用**」而不说「用量/账单」——
/// 这是占用不是计费，措辞一改就成了误导。要钉住的有四条：
///
///   1. 收到 `usage_update` 才显示，**没收到就是不显示**（不编一个 0）；
///   2. 只认 `used` 与 `size` **都有效**的事件（`size <= 0` 直接丢弃，
///      否则会画出「x / 0 token」这种除零式展示）；
///   3. 格式是 `上下文占用 x / y token`（原样输出数字，不加千分位 ——
///      加了就和协议里的值对不上）；
///   4. 后到的事件覆盖先到的（占用是一路涨的，显示必须跟着走）。
///
/// 事件从假 ACP 客户端的 `notifications` 流进来，走的是**真进程同一条路**：
/// `LiveSession` 转发 → `ChatPage._onNotification`。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/state/session_registry.dart';

import '_chat_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ws = '/tmp/ws-ctx';

  late FakeAcp acp;

  Future<void> boot(WidgetTester tester) async {
    final h = await ChatHarness.create(tester);
    acp = FakeAcp();
    final reg = SessionRegistry();
    addLiveSession(reg, acp: acp, workspace: ws);
    await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 推一条 `usage_update`。
  Future<void> usage(WidgetTester tester, {int? used, int? size}) async {
    acp.pushUpdate(<String, dynamic>{
      'sessionUpdate': 'usage_update',
      if (used != null) 'used': used,
      if (size != null) 'size': size,
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('没收到 usage_update → 一行都不显示（不编一个 0 / 0）',
      (tester) async {
    await boot(tester);
    expect(find.textContaining('上下文占用'), findsNothing);
    expect(find.byIcon(Icons.memory), findsNothing);
  });

  testWidgets('收到 usage_update → 显示「上下文占用 x / y token」', (tester) async {
    await boot(tester);
    await usage(tester, used: 1234, size: 8192);

    expect(find.text('上下文占用 1234 / 8192 token'), findsOneWidget);
    expect(find.byIcon(Icons.memory), findsOneWidget,
          reason: '那一行带一个小图标，说明它是"内存/上下文"不是计费');
  });

  testWidgets('大数字原样显示，不加千分位（否则和协议里的值对不上）',
      (tester) async {
    await boot(tester);
    await usage(tester, used: 123456, size: 200000);
    expect(find.text('上下文占用 123456 / 200000 token'), findsOneWidget);
  });

  testWidgets('size <= 0 → 丢弃这条事件（不画出「x / 0 token」）',
      (tester) async {
    await boot(tester);
    await usage(tester, used: 500, size: 0);
    expect(find.textContaining('上下文占用'), findsNothing,
        reason: '分母为 0 的展示是错的，宁可不显示');

    await usage(tester, used: 500, size: -1);
    expect(find.textContaining('上下文占用'), findsNothing);
  });

  testWidgets('缺 used / 缺 size → 都不显示（只有一半事实就别画）',
      (tester) async {
    await boot(tester);
    await usage(tester, used: 100, size: null);
    expect(find.textContaining('上下文占用'), findsNothing);

    await usage(tester, used: null, size: 1000);
    expect(find.textContaining('上下文占用'), findsNothing);
  });

  testWidgets('后到的事件覆盖先到的（占用一路涨，显示跟着走）', (tester) async {
    await boot(tester);
    await usage(tester, used: 100, size: 1000);
    expect(find.text('上下文占用 100 / 1000 token'), findsOneWidget);

    await usage(tester, used: 700, size: 1000);
    expect(find.text('上下文占用 700 / 1000 token'), findsOneWidget);
    expect(find.text('上下文占用 100 / 1000 token'), findsNothing,
        reason: '旧值必须被换掉，不能两行并存');
  });

  testWidgets('一条 usage_update 都不是（别的 session/update）不影响这一行',
      (tester) async {
    await boot(tester);
    acp.pushUpdate(<String, dynamic>{
      'sessionUpdate': 'agent_message_chunk',
      // ACP 的 `content` 是一个 TextContent 对象，不是裸字符串
      'content': <String, dynamic>{'type': 'text', 'text': '你好'},
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('上下文占用'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
