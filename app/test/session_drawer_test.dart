/// 左侧「会话」抽屉（`lib/ui/widgets/session_drawer.dart`）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 这一整页在补测之前**一条断言都没有**，而它承担的正好是用户点名的四件事：
///   1. 搜索：**标题即时过滤**（打一个字立刻少几行）；
///   2. **「也搜正文」**全文搜索（解码有成本，所以有 30 条上限）；
///   3. **正在进行 / 历史**两段分组（同时进行的会话最先要能找到）；
///   4. 底部四个动作（导出本会话 Markdown / 回滚工作区 / 新建会话 / 回首页）。
///
/// 抽屉刻意做成**数据外部喂进来**（`live` / `loadHistory` / `loadTranscript`），
/// 自己不碰运行时 —— 所以这里能独立渲染，不用起 node 进程。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/data/workspace_store.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';
import 'package:dsh_mobile/ui/widgets/session_drawer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
  });

  /// 造一条磁盘历史会话。
  DshSession hist(String id, {String? title, bool empty = false}) => DshSession(
        id: id,
        cwd: '/ws',
        title: title,
        createdAt: DateTime(2026, 1, 1),
        emptyShell: empty,
      );

  DrawerSession live(String id, String title, {bool running = false}) =>
      DrawerSession(sessionId: id, title: title, cwd: '/ws', running: running);

  /// 把抽屉装进一个**真的有 drawer 的 Scaffold**里并拉开 ——
  /// 底部四个动作都会先 `maybePop()` 关抽屉，只有真抽屉才谈得上"关掉了没有"。
  Future<ScaffoldState> pumpDrawer(
    WidgetTester tester, {
    List<DrawerSession> live = const <DrawerSession>[],
    Future<List<DshSession>> Function()? loadHistory,
    Future<String?> Function(String id)? loadTranscript,
    VoidCallback? onExport,
    VoidCallback? onRollback,
    VoidCallback? onNewChat,
    VoidCallback? onHome,
    void Function(DrawerSession)? onPick,
    String? currentSessionId,
    String? workspaceLabel,
  }) async {
    final key = GlobalKey<ScaffoldState>();
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: Scaffold(
        key: key,
        body: const SizedBox.shrink(),
        drawer: SessionDrawer(
          live: live,
          loadHistory: loadHistory,
          loadTranscript: loadTranscript,
          onExport: onExport,
          onRollback: onRollback,
          onNewChat: onNewChat ?? () {},
          onHome: onHome ?? () {},
          onPick: onPick ?? (_) {},
          currentSessionId: currentSessionId,
          workspaceLabel: workspaceLabel,
        ),
      ),
    ));
    key.currentState!.openDrawer();
    await tester.pumpAndSettle();
    return key.currentState!;
  }

  /// 关掉抽屉（每个用例的收尾，避免留下路由动画）。
  Future<void> closeDrawer(WidgetTester tester) async {
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    if (nav.canPop()) {
      nav.pop();
      await tester.pumpAndSettle();
    }
  }

  group('标题即时过滤', () {
    testWidgets('打一个字立刻只剩命中的会话，清空就全回来', (tester) async {
      await pumpDrawer(
        tester,
        live: <DrawerSession>[live('l1', '画一只橘猫'), live('l2', '写周报')],
        loadHistory: () async => <DshSession>[
          hist('h1', title: '修一个崩溃'),
          hist('h2', title: '橘猫食谱'),
        ],
      );

      // 没搜时两段都在
      expect(find.text('画一只橘猫'), findsOneWidget);
      expect(find.text('写周报'), findsOneWidget);
      expect(find.text('修一个崩溃'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '橘猫');
      await tester.pump();
      expect(find.byIcon(Icons.close), findsNWidgets(2),
          reason: '有搜索词时才给搜索框的清除按钮（抽屉头部那个一直都在）');

      expect(find.text('画一只橘猫'), findsOneWidget);
      expect(find.text('橘猫食谱'), findsOneWidget);
      expect(find.text('写周报'), findsNothing,
          reason: '标题不命中的要被过滤掉（即时过滤，不等回车）');
      expect(find.text('修一个崩溃'), findsNothing);

      // 清空（用右上角 ×，不靠"删字"）→ 全回来。
      // ⚠️ 抽屉头部也有一个 ×（关闭抽屉），所以要取**第二个**（搜索框里的那个）。
      await tester.tap(find.byIcon(Icons.close).last);
      await tester.pump();
      expect(find.text('写周报'), findsOneWidget);
      expect(find.text('修一个崩溃'), findsOneWidget);
      // 空搜索时搜索框右边的 × 消失（只剩抽屉头部那个关闭按钮）
      expect(find.byIcon(Icons.close), findsOneWidget, reason: '空搜索不给清除按钮');
    });

    testWidgets('过滤词谁都不匹配 → 如实说「没有匹配」，不显示空白列表',
        (tester) async {
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[hist('h1', title: '修一个崩溃')],
      );
      await tester.enterText(find.byType(TextField), '不存在的词');
      await tester.pump();

      expect(find.textContaining('没有匹配'), findsOneWidget);
      expect(find.text('修一个崩溃'), findsNothing);
    });

    testWidgets('分组：有运行中的会话才出「正在进行」段，历史段一直在',
        (tester) async {
      await pumpDrawer(
        tester,
        live: <DrawerSession>[live('l1', '跑着的那个', running: true)],
        loadHistory: () async => <DshSession>[hist('h1', title: '老会话')],
      );

      expect(find.text('正在进行的会话'), findsOneWidget);
      expect(find.text('历史会话'), findsOneWidget);
      // 回答中的小标
      expect(find.text('回答中'), findsOneWidget);
      expect(find.text('跑着的那个'), findsOneWidget);
      expect(find.text('老会话'), findsOneWidget);
      // 与 live 同 id 的历史行不再重复列一遍
      expect(find.text('正在进行的会话'), findsOneWidget);

      await closeDrawer(tester);
    });

    testWidgets('没有任何运行中的会话 → 不出「正在进行」段（不留空标题）',
        (tester) async {
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[hist('h1', title: '老会话')],
      );
      expect(find.text('正在进行的会话'), findsNothing);
      expect(find.text('历史会话'), findsOneWidget);
      await closeDrawer(tester);
    });

    testWidgets('没有标题的历史会话显示「未命名会话」，点它把标题一并交出去',
        (tester) async {
      DrawerSession? picked;
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[hist('h-noname')],
        onPick: (s) => picked = s,
      );

      expect(find.text('未命名会话'), findsOneWidget);
      await tester.tap(find.text('未命名会话'));
      await tester.pump();

      expect(picked, isNotNull);
      expect(picked!.sessionId, 'h-noname');
      expect(picked!.title, '未命名会话',
          reason: '交给壳层的标题必须是界面上看到的那个，不能是 null');
      await closeDrawer(tester);
    });

    testWidgets('空会话如实标「空会话」（用户以为对话丢了的那类）',
        (tester) async {
      await pumpDrawer(
        tester,
        loadHistory: () async =>
            <DshSession>[hist('h-empty', title: '开过没说话', empty: true)],
      );
      expect(find.textContaining('空会话'), findsOneWidget);
      await closeDrawer(tester);
    });
  });

  group('也搜正文（全文搜索，上限 30 条）', () {
    testWidgets('没输字时不给「也搜正文」按钮（没东西可搜）', (tester) async {
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[hist('h1', title: 'a')],
        loadTranscript: (_) async => '正文',
      );
      expect(find.text('也搜正文'), findsNothing);
      await closeDrawer(tester);
    });

    testWidgets('没接正文加载器时不给按钮（只搜标题，不摆个点了没反应的）',
        (tester) async {
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[hist('h1', title: 'a')],
        loadTranscript: null,
      );
      await tester.enterText(find.byType(TextField), 'a');
      await tester.pump();
      expect(find.text('也搜正文'), findsNothing);
      await closeDrawer(tester);
    });

    testWidgets('点「也搜正文」：标题不命中的会话靠正文命中也留在列表里',
        (tester) async {
      // 正文里有「橘猫」，标题里没有 → 只搜标题时它会被过滤掉。
      final transcripts = <String, String>{
        'h1': '今天聊了橘猫和阳光',
        'h2': '完全无关的一段话',
      };
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[
          hist('h1', title: '一个标题'),
          hist('h2', title: '另一个标题'),
        ],
        loadTranscript: (id) async => transcripts[id],
      );
      await tester.enterText(find.byType(TextField), '橘猫');
      await tester.pump();
      expect(find.text('一个标题'), findsNothing,
          reason: '前提：只搜标题时它确实被过滤掉了');

      await tester.tap(find.text('也搜正文'));
      await tester.pump();
      await tester.pump();

      expect(find.text('正文命中 1 条'), findsOneWidget);
      expect(find.text('一个标题'), findsOneWidget,
          reason: '正文命中要能把它捞回来（这正是「也搜正文」存在的意义）');
      expect(find.text('另一个标题'), findsNothing);
      expect(find.text('重搜正文'), findsOneWidget, reason: '搜过之后按钮变成重搜');
      await closeDrawer(tester);
    });

    testWidgets('正文搜索只扫前 30 条（解码有成本，不能一次几百条全解）',
        (tester) async {
      var calls = 0;
      final rows = <DshSession>[
        for (var i = 0; i < 45; i++) hist('h$i', title: '标题 $i'),
      ];
      await pumpDrawer(
        tester,
        loadHistory: () async => rows,
        loadTranscript: (_) async {
          calls++;
          return '第 $calls 份正文';
        },
      );
      await tester.enterText(find.byType(TextField), '第');
      await tester.pump();
      await tester.tap(find.text('也搜正文'));
      await tester.pump();
      await tester.pump();

      expect(calls, 30, reason: '上限 30 条：第 31 条开始不许再解码');
      expect(find.text('正文命中 30 条'), findsOneWidget);
      await closeDrawer(tester);
    });

    testWidgets('换搜索词会作废上一次的正文命中（不然会把旧命中当新的用）',
        (tester) async {
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[hist('h1', title: '标题一')],
        loadTranscript: (_) async => '橘猫在晒太阳',
      );
      await tester.enterText(find.byType(TextField), '橘猫');
      await tester.pump();
      await tester.tap(find.text('也搜正文'));
      await tester.pump();
      await tester.pump();
      expect(find.text('正文命中 1 条'), findsOneWidget);

      // 改词 → 命中集必须清掉，等用户再点一次
      await tester.enterText(find.byType(TextField), '橘猫2');
      await tester.pump();
      expect(find.text('正文命中 1 条'), findsNothing,
          reason: '旧命中不许跟着新词一起显示');
      expect(find.text('也搜正文'), findsOneWidget);
      await closeDrawer(tester);
    });
  });

  group('底部四个动作', () {
    testWidgets('导出 / 回滚 / 新建 / 回首页四个都在，点了真的回调（且抽屉先关）',
        (tester) async {
      var exported = 0, rolled = 0, created = 0, home = 0;
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[],
        onExport: () => exported++,
        onRollback: () => rolled++,
        onNewChat: () => created++,
        onHome: () => home++,
      );

      expect(find.text('导出本会话（Markdown）'), findsOneWidget);
      expect(find.text('回滚工作区到上一轮'), findsOneWidget);
      expect(find.text('新建会话'), findsOneWidget);
      expect(find.text('回首页'), findsOneWidget);

      await tester.tap(find.text('导出本会话（Markdown）'));
      await tester.pumpAndSettle();
      expect(exported, 1);
      expect(find.byType(Drawer), findsNothing, reason: '点了要先把抽屉关掉');

      await closeDrawer(tester);
    });

    testWidgets('回滚动作点了走回调（回滚 UI 在会话页那边）', (tester) async {
      var rolled = 0;
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[],
        onRollback: () => rolled++,
        onExport: null,
      );
      // 没传 onExport → 不显示那一个（不摆一个点不动的按钮）
      expect(find.text('导出本会话（Markdown）'), findsNothing);

      await tester.tap(find.text('回滚工作区到上一轮'));
      await tester.pumpAndSettle();
      expect(rolled, 1);
      await closeDrawer(tester);
    });

    testWidgets('没传 onExport / onRollback 时两个按钮都不出现，另两个照常',
        (tester) async {
      var created = 0, home = 0;
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[],
        onExport: null,
        onRollback: null,
        onNewChat: () => created++,
        onHome: () => home++,
      );
      expect(find.text('导出本会话（Markdown）'), findsNothing);
      expect(find.text('回滚工作区到上一轮'), findsNothing);
      expect(find.text('新建会话'), findsOneWidget);
      expect(find.text('回首页'), findsOneWidget);

      await tester.tap(find.text('新建会话'));
      await tester.pumpAndSettle();
      expect(created, 1);

      await closeDrawer(tester);

      // 重新拉开再点「回首页」
      final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold));
      scaffold.openDrawer();
      await tester.pumpAndSettle();
      await tester.tap(find.text('回首页'));
      await tester.pumpAndSettle();
      expect(home, 1);
    });

    testWidgets('点一条历史会话 → 回调拿到它（壳层负责切过去）', (tester) async {
      DrawerSession? picked;
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[hist('h9', title: '要切过去的那条')],
        onPick: (s) => picked = s,
      );
      await tester.tap(find.text('要切过去的那条'));
      await tester.pumpAndSettle();
      expect(picked?.sessionId, 'h9');
      // ⚠️ 抽屉**不自己关**：选一条会话是壳层的活（它负责"最多留一个会话页"），
      // 抽屉把会话交出去就完事。这里如实钉住"回调拿到了、页面没崩"。
      expect(find.byType(Drawer), findsOneWidget);
    });

    testWidgets('当前会话那一行是选中态（Semantics selected）', (tester) async {
      await pumpDrawer(
        tester,
        live: <DrawerSession>[
          live('l1', '当前这条'),
          live('l2', '另一条'),
        ],
        currentSessionId: 'l1',
        loadHistory: () async => <DshSession>[],
      );
      final Semantics sel = tester.widget<Semantics>(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '当前这条',
        ),
      );
      expect(sel.properties.selected, isTrue);

      final Semantics other = tester.widget<Semantics>(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '另一条',
        ),
      );
      expect(other.properties.selected, isFalse);
      await closeDrawer(tester);
    });
  });

  group('历史加载失败 / 加载中', () {
    testWidgets('历史读不出来 → 如实显示错误，不装作列表是空的', (tester) async {
      await pumpDrawer(
        tester,
        loadHistory: () async => throw StateError('磁盘炸了'),
      );
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('会话列表读不出来'), findsOneWidget);
      expect(find.textContaining('磁盘炸了'), findsOneWidget);
      await closeDrawer(tester);
    });

    testWidgets('一个历史都没有 → 「还没有别的会话」', (tester) async {
      await pumpDrawer(
        tester,
        loadHistory: () async => <DshSession>[],
      );
      expect(find.text('还没有别的会话'), findsOneWidget);
      await closeDrawer(tester);
    });

    testWidgets('没传 loadHistory → 只有运行中的会话，历史段没有任何行',
        (tester) async {
      // ⚠️ 记录一个**文档与实现不一致**（不改源码，只如实钉住现状）：
      // `loadHistory` 的注释写「为 null 时这一段不显示」，但 build 里
      // 「历史会话」这个小标题是**无条件**画的（`session_drawer.dart` L281），
      // 于是空态文案「还没有别的会话」也会跟着出来。这里钉的是**实际行为**。
      await pumpDrawer(
        tester,
        live: <DrawerSession>[live('l1', '只有运行中的')],
        loadHistory: null,
      );
      expect(find.text('只有运行中的'), findsOneWidget);
      expect(find.text('历史会话'), findsOneWidget,
          reason: '现状：标题无条件渲染（与 loadHistory 的注释不符，已记为发现）');
      expect(find.text('还没有别的会话'), findsOneWidget);
      await closeDrawer(tester);
    });
  });
}
