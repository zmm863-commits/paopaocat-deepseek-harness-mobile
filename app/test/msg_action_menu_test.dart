/// 消息长按菜单（`lib/ui/widgets/msg_action_menu.dart`）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 这个底部弹层是会话页四个动作（复制 / 引用 / 编辑重发 / 重新生成）的**唯一入口**，
/// 而它有一条写在注释里、但没有任何测试钉住的硬规矩：
///
/// > 点任一项：**先关弹层再执行回调** —— 顺序反了会把回调里的 SnackBar /
/// > 输入框焦点抢在弹层动画后面，看着像"点了没反应"。
///
/// 所以这里用 NavigatorObserver 把「pop」与「回调」的**先后顺序**钉死，
/// 而不是只断言"回调被调了"（那只证明点得动，不证明顺序对）。
///
/// 另外钉两件容易被顺手改坏的事：
///   * 弹层底色**必须不透明**（用户 2026-10-12 反馈：透明度太高能看见背景的字）；
///   * `copyWithSnack` = 写剪贴板 + 一条「已复制」回执（两处调用共用一个实现）。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';
import 'package:dsh_mobile/ui/widgets/msg_action_menu.dart';

/// 记录导航事件的顺序：'push' / 'pop'（弹层是一条新路由，关掉时是 pop）。
class OrderLog extends NavigatorObserver {
  final List<String> events = <String>[];
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previous) {
    events.add('pop');
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previous) {
    events.add('push');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
  });

  late OrderLog log;

  Future<void> pumpHost(WidgetTester tester) async {
    log = OrderLog();
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      navigatorObservers: <NavigatorObserver>[log],
      home: const Scaffold(body: SizedBox.shrink()),
    ));
  }

  group('弹层本身', () {
    testWidgets('一个动作都没有 → 不弹任何东西（不摆一个空壳）', (tester) async {
      await pumpHost(tester);
      await showMsgActionMenu(tester.element(find.byType(Scaffold)),
          const <MsgAction>[]);
      await tester.pumpAndSettle();
      expect(find.byType(ListTile), findsNothing);
      // 弹层没起来时，页面上不该有 surfaceStrong 那块底色
      expect(_sheetSurface(tester), findsNothing);
    });

    testWidgets('动作逐条渲染，破坏性动作用警示色', (tester) async {
      await pumpHost(tester);
      unawaited(showMsgActionMenu(
        tester.element(find.byType(Scaffold)),
        <MsgAction>[
          const MsgAction(
              icon: Icons.copy, label: '复制', onTap: _noop),
          const MsgAction(
              icon: Icons.delete_outline, label: '删除这条', onTap: _noop,
              destructive: true),
        ],
      ));
      await tester.pumpAndSettle();

      expect(find.text('复制'), findsOneWidget);
      expect(find.text('删除这条'), findsOneWidget);
      // 图标颜色：破坏性 = err，普通 = textDim
      final plain = tester.widget<Icon>(
          find.descendant(of: find.byType(ListTile), matching: find.byIcon(Icons.copy)));
      final danger = tester.widget<Icon>(find.descendant(
          of: find.byType(ListTile), matching: find.byIcon(Icons.delete_outline)));
      expect(plain.color, DshColors.textDim);
      expect(danger.color, DshColors.err);
    });

    testWidgets('弹层底色取打开那一刻的皮肤色，且**不透明**（用户实测反馈）',
        (tester) async {
      await pumpHost(tester);
      unawaited(showMsgActionMenu(
        tester.element(find.byType(Scaffold)),
        <MsgAction>[
          const MsgAction(icon: Icons.copy, label: '复制', onTap: _noop),
        ],
      ));
      await tester.pumpAndSettle();

      final surface = _sheetSurface(tester);
      expect(surface, findsOneWidget, reason: '弹层确实起来了');
      final color = tester.widget<Material>(surface).color!;
      expect(color, DshColors.surfaceStrong);
      expect(color.a, 1.0,
          reason: '用户反馈「有些弹出的面板透明度太高，能看见背景的字」——不许半透明');
    });
  });

  group('点一项：先关弹层，再执行回调', () {
    testWidgets('回调执行时弹层已经在关（顺序反了会抢 SnackBar 的时机）',
        (tester) async {
      await pumpHost(tester);
      var tapped = 0;
      unawaited(showMsgActionMenu(
        tester.element(find.byType(Scaffold)),
        <MsgAction>[
          MsgAction(icon: Icons.copy, label: '复制', onTap: () {
            // 回调里第一时间记一笔：此刻弹层的 pop 必须已经发生。
            log.events.add('cb');
            tapped++;
          }),
          const MsgAction(icon: Icons.format_quote, label: '引用', onTap: _noop),
          const MsgAction(icon: Icons.edit, label: '编辑重发', onTap: _noop),
          const MsgAction(icon: Icons.refresh, label: '重新生成', onTap: _noop),
        ],
      ));
      await tester.pumpAndSettle();
      expect(find.text('复制'), findsOneWidget, reason: '四个动作都在');

      await tester.tap(find.text('复制'));
      await tester.pumpAndSettle();

      expect(tapped, 1);
      final popAt = log.events.indexOf('pop');
      final cbAt = log.events.indexOf('cb');
      expect(popAt, greaterThanOrEqualTo(0), reason: '弹层确实被关掉了');
      expect(cbAt, greaterThan(popAt),
          reason: '必须先 pop 弹层再跑回调（注释里钉的那条顺序）');
      expect(find.byType(ListTile), findsNothing, reason: '弹层收干净了');
    });

    testWidgets('四项各点各的，互不串味（引用 / 编辑重发 / 重新生成都真的回调）',
        (tester) async {
      await pumpHost(tester);
      final hits = <String>[];
      Future<void> open() async {
        unawaited(showMsgActionMenu(
          tester.element(find.byType(Scaffold)),
          <MsgAction>[
            MsgAction(icon: Icons.format_quote, label: '引用',
                onTap: () => hits.add('quote')),
            MsgAction(icon: Icons.edit, label: '编辑重发',
                onTap: () => hits.add('edit')),
            MsgAction(icon: Icons.refresh, label: '重新生成',
                onTap: () => hits.add('regen')),
          ],
        ));
        await tester.pumpAndSettle();
      }

      await open();
      await tester.tap(find.text('引用'));
      await tester.pumpAndSettle();
      expect(hits, <String>['quote']);
      expect(find.byType(ListTile), findsNothing, reason: '点完弹层要收');

      await open();
      await tester.tap(find.text('编辑重发'));
      await tester.pumpAndSettle();
      expect(hits, <String>['quote', 'edit']);

      await open();
      await tester.tap(find.text('重新生成'));
      await tester.pumpAndSettle();
      expect(hits, <String>['quote', 'edit', 'regen']);
    });
  });

  group('copyWithSnack：写剪贴板 + 一条回执', () {
    const channel = SystemChannels.platform;

    /// 把系统通道换成测试桩，记下调用。
    Future<List<MethodCall>> mockClipboard(WidgetTester tester) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
          (call) async {
        calls.add(call);
        if (call.method == 'Clipboard.setData') return null;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      return calls;
    }

    testWidgets('复制：内容真的进剪贴板，并弹出「已复制」', (tester) async {
      final calls = await mockClipboard(tester);
      await pumpHost(tester);

      await copyWithSnack(
        tester.element(find.byType(Scaffold)),
        '要复制的那段话\n第二行',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(calls.map((c) => c.method), contains('Clipboard.setData'));
      final data = calls
          .firstWhere((c) => c.method == 'Clipboard.setData')
          .arguments as Map;
      expect(data['text'], '要复制的那段话\n第二行');
      expect(find.text('已复制'), findsOneWidget);
    });
  });
}

void _noop() {}

/// 弹层那块底色（[showModalBottomSheet] 用它铺满整层）。
Finder _sheetSurface(WidgetTester tester) => find.byWidgetPredicate(
      (w) => w is Material && w.color == DshColors.surfaceStrong,
    );
