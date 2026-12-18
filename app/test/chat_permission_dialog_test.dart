/// 审批弹窗（`chat_page.dart` L1682-1953「需要你确认一步」）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 这是 HANDOFF §11.6 点过名的老问题：原来弹窗只有一句
/// 「这是一次需要你确认的操作：」—— **没有工具名、没有参数，用户没法判断
/// 该不该允许**。现在的口径是"把知道的全摊出来，取不到就如实说取不到"，
/// 外加两条：
///   * 允许 / 拒绝都要**发回协议**（`allow-once` / `reject-once`）；
///   * 结论要在会话流里**留一行**（`_notePermission`）——
///     否则"这一步为什么没执行"事后完全没有线索。
///
/// 这三条全钉在这里。走的链路是真实的：权限请求从 ACP 客户端的
/// `permissionRequests` 流进来 → `LiveSession` 转发 → 页面弹窗 →
/// 点按钮 → `AcpClient.respondPermission` 往传输层写一行 JSON-RPC。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/local/acp_client.dart';
import 'package:dsh_mobile/state/session_registry.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart' show ChatMsg;

import '_chat_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ws = '/tmp/ws-perm';

  late ChatHarness h;
  late FakeAcp acp;
  late SessionRegistry reg;

  /// 起一个已接上会话的页面。
  Future<void> boot(WidgetTester tester) async {
    h = await ChatHarness.create(tester);
    acp = FakeAcp();
    reg = SessionRegistry();
    addLiveSession(reg, acp: acp, workspace: ws, messages: <ChatMsg>[]);
    await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 造一条权限请求并推进到弹窗出现。
  Future<void> ask(
    WidgetTester tester, {
    Map<String, dynamic> params = const <String, dynamic>{},
    int id = 1,
  }) async {
    acp.askPermission(AcpPermissionRequest(
      client: acp,
      id: id,
      params: params,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// 关掉弹窗的收尾（每条用例之间不留路由）。
  Future<void> closeDialog(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 300));
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    if (nav.canPop()) {
      nav.pop();
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  group('摊开「这一步要执行什么」', () {
    testWidgets('类别 / 工具名 / 要执行的内容 / 原始参数 全都在弹窗里',
        (tester) async {
      await boot(tester);
      await ask(tester, params: <String, dynamic>{
        'toolCall': <String, dynamic>{
          'toolCallId': 'tc-1',
          'kind': 'edit',
          'title': 'Edit file',
          'content': <dynamic>[
            <String, dynamic>{
              'type': 'text',
              'text': '把 README 的第二段改掉',
            },
          ],
          'rawInput': <String, dynamic>{
            'path': 'README.md',
            'patch': '@@ -1,2 +1,2 @@',
          },
        },
      });

      expect(find.text('Agent 请求执行操作'), findsOneWidget);
      expect(find.text('修改文件'), findsOneWidget, reason: 'kind=edit → 中文类别');
      // ⚠️ 「Edit file」会出现在**两处**：工具名那一行，以及「要执行的内容」——
      //    因为 `AcpPermissionRequest.actionSummary` 的优先级是
      //    标题 → 正文首段 → rawInput。有标题时正文首段**根本不会显示**，
      //    这是本文件头记录的发现之一（不改源码，只如实钉住现状）。
      expect(find.text('Edit file'), findsWidgets, reason: '工具名（与摘要各一处）');
      expect(find.text('要执行的内容：'), findsOneWidget);
      expect(find.text('工具调用 tc-1'), findsOneWidget, reason: '调用 id 如实显示');
      // 折叠着的「技术细节（原始参数）」
      expect(find.text('技术细节（原始参数）'), findsOneWidget);

      await closeDialog(tester);
    });

    testWidgets('展开「技术细节」能看到原始参数（紧凑 JSON）', (tester) async {
      await boot(tester);
      await ask(tester, params: <String, dynamic>{
        'toolCall': <String, dynamic>{
          'toolCallId': 'tc-2',
          'kind': 'execute',
          'title': 'Run command',
          'rawInput': <String, dynamic>{'cmd': 'rm -rf build'},
        },
      });

      expect(find.textContaining('"cmd":"rm -rf build"'), findsNothing,
          reason: '默认折叠');
      await tester.tap(find.text('技术细节（原始参数）'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.textContaining('"cmd":"rm -rf build"'), findsOneWidget,
          reason: '展开后要能看到原始参数');
      expect(find.text('执行命令'), findsOneWidget, reason: 'kind=execute → 执行命令');
      await closeDialog(tester);
    });

    testWidgets('没有 title 只有正文 → 用正文当「要执行的内容」，不编标题',
        (tester) async {
      await boot(tester);
      await ask(tester, params: <String, dynamic>{
        'toolCall': <String, dynamic>{
          'toolCallId': 'tc-3',
          'kind': 'delete',
          'content': <dynamic>[
            <String, dynamic>{'type': 'text', 'text': '删除临时目录 /tmp/x'},
          ],
        },
      });

      expect(find.text('删除文件'), findsOneWidget);
      expect(find.text('删除临时目录 /tmp/x'), findsOneWidget,
          reason: '取不到 title 时用正文，不给一个空白框');
      expect(find.byIcon(Icons.build_outlined), findsNothing,
          reason: '没有工具名就不画那一行标题');
      await closeDialog(tester);
    });

    testWidgets('什么详情都取不到 → 如实说没取到，并建议先拒绝', (tester) async {
      await boot(tester);
      await ask(tester, params: const <String, dynamic>{});

      expect(find.textContaining('没能取到这一步的详情'), findsOneWidget);
      expect(find.textContaining('建议先点「拒绝」'), findsOneWidget);
      expect(find.text('要执行的内容：'), findsOneWidget,
          reason: '标题与内容两段的排版骨架还在');
      await closeDialog(tester);
    });
  });

  group('结论：发回协议 + 会话流里留一行', () {
    testWidgets('「允许一次」→ 发 allow-once，并记一行「已允许一次」',
        (tester) async {
      await boot(tester);
      await ask(tester, params: <String, dynamic>{
        'toolCall': <String, dynamic>{
          'toolCallId': 'tc-4',
          'kind': 'edit',
          'title': 'Edit file',
        },
      });

      expect(acp.fakeIo.wroteContaining('allow-once'), isFalse,
          reason: '还没点就不许先发出去');

      await tester.tap(find.text('允许一次'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(acp.fakeIo.wroteContaining('allow-once'), isTrue,
          reason: '点了必须真的回协议，否则 DSH 那边会一直挂着');
      expect(find.text('Agent 请求执行操作'), findsNothing, reason: '弹窗要关掉');
      expect(find.text('已允许一次：Edit file'), findsOneWidget,
          reason: '结论要在会话流里留一行（事后回看得出这一步为什么执行了）');
    });

    testWidgets('「拒绝」→ 发 reject-once，并记一行「已拒绝」', (tester) async {
      await boot(tester);
      await ask(tester, params: <String, dynamic>{
        'toolCall': <String, dynamic>{
          'toolCallId': 'tc-5',
          'kind': 'execute',
          'title': 'Run command',
        },
      });

      await tester.tap(find.text('拒绝'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(acp.fakeIo.wroteContaining('reject-once'), isTrue);
      expect(acp.fakeIo.wroteContaining('allow-once'), isFalse,
          reason: '拒绝了就不许同时发允许');
      expect(find.text('Agent 请求执行操作'), findsNothing);
      expect(find.text('已拒绝：Run command'), findsOneWidget);
    });

    testWidgets('拿不到工具名时结论只说结论，不编一个名字', (tester) async {
      await boot(tester);
      await ask(tester, params: const <String, dynamic>{});

      await tester.tap(find.text('允许一次'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(acp.fakeIo.wroteContaining('allow-once'), isTrue);
      expect(find.text('已允许一次这一步操作'), findsOneWidget,
          reason: '没有名字就只说「已允许一次这一步操作」，不硬凑一个');
      expect(find.textContaining('已允许一次：'), findsNothing);
    });

    testWidgets('连类别也取不到时，结论里连括号都不加', (tester) async {
      await boot(tester);
      // toolKind = null → _permissionKindLabel 返回 null，弹窗里没有类别胶囊，
      // detail 也取不到 → 结论退回「{0}这一步操作」。
      await ask(tester, params: <String, dynamic>{
        'toolCall': <String, dynamic>{'toolCallId': 'tc-6'},
      });

      expect(find.text('修改文件'), findsNothing);

      // ⚠️ 这条走的是**「工具卡常常后到」那条支路**：toolCallId 有、详情没有
      //    → 页面先不弹，压后 700ms 再查一次工具卡，还查不到才弹。
      //    所以刚推完请求时弹窗**不该**出现（否则用户看到的是空框）。
      expect(find.text('没能取到这一步的详情'), findsNothing,
          reason: '详情没到之前先不弹（压后 700ms 重试）');
      expect(find.text('Agent 请求执行操作'), findsNothing);

      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.textContaining('没能取到这一步的详情'), findsOneWidget,
          reason: '重试之后还是没取到 → 如实说没取到');
      expect(find.textContaining('建议先点「拒绝」'), findsOneWidget);
      await closeDialog(tester);
    });
  });

  group('类别 → 中文', () {
    for (final entry in <String, String>{
      'read': '读取文件',
      'search': '搜索',
      'think': '思考',
      'fetch': '联网请求',
      'other': '其它操作',
    }.entries) {
      testWidgets('kind=${entry.key} → ${entry.value}', (tester) async {
        await boot(tester);
        await ask(tester, params: <String, dynamic>{
          'toolCall': <String, dynamic>{
            'toolCallId': 'tc-${entry.key}',
            'kind': entry.key,
            'title': 'T',
          },
        });
        expect(find.text(entry.value), findsOneWidget);
        await closeDialog(tester);
      });
    }

    testWidgets('不认识的 kind → 原样显示（不猜一个中文名）', (tester) async {
      await boot(tester);
      await ask(tester, params: <String, dynamic>{
        'toolCall': <String, dynamic>{
          'toolCallId': 'tc-x',
          'kind': 'teleport',
          'title': 'T',
        },
      });
      expect(find.text('teleport'), findsOneWidget);
      await closeDialog(tester);
    });
  });
}
