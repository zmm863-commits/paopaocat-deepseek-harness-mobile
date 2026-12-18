/// 定时任务**新建 / 编辑表单**的校验测试（`scheduled_page.dart` 的 `_ScheduleEditor`）。
///
/// ## 为什么补（0.90 测试周期）
///
/// 这一页的表单是定时任务唯一的入口：任务名/内容非空、时间、重复规则、星期多选、
/// 仅一次 —— 这些判断**只存在于这个私有 widget 里**，此前一条测试都没有。
/// 表单放过去的坏数据（空 prompt、没有下次运行时间的"每周"）要等到**到点那一刻**
/// 才会暴露，而那时用户已经不信这个功能了。
///
/// ## 环境上踩到的两个坑（写在这里，免得下次重踩）
///
/// 1. **`FilePicker.platform` / `Clipboard` 在测试里都会挂**：前者是
///    `late` 未初始化直接抛，后者（`SystemChannels.platform`）**没有 handler 时
///    future 永不完成** —— 实测直接把测试挂到 10 分钟超时。所以本文件给
///    `SystemChannels.platform` 与 `dsh/native` 都装了返回 null 的 mock。
/// 2. **视口必须设大**（1080×2400 @ dpr 3）：弹层里的保存按钮在默认 800×600
///    下落在屏幕外，`tap` 会打空。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/data/schedule_store.dart';
import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/local/schedule_runner.dart';
import 'package:dsh_mobile/ui/pages/scheduled_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late ScheduleStore store;

  setUp(() async {
    // 默认 10 分钟太贵：这个文件里一旦挂住，一轮就是 20 分钟。
    (TestWidgetsFlutterBinding.instance as AutomatedTestWidgetsFlutterBinding)
        .defaultTestTimeout = const Timeout(Duration(seconds: 45));
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('dsh-editor-');
    store = ScheduleStore(tmp.path);
    await store.load();

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // 系统通道：不装 mock 的话 Clipboard 这类调用会永远不返回（实测挂到超时）。
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') return null;
      if (call.method == 'Clipboard.getData') return <String, dynamic>{};
      return null;
    });
    messenger.setMockMethodCallHandler(
        const MethodChannel('dsh/native'), (call) async {
      if (call.method == 'calendarStatus') return <String, dynamic>{};
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockMethodCallHandler(
        const MethodChannel('dsh/native'), null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  // ------------------------------------------------------------------ 工具

  /// 把定时任务页装进真实主题里（带底部 Tab 的宿主给不了，这里用 Scaffold）。
  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    // 测试环境默认 12 小时制 → 时间选择器只收 1..12，输 "21" 会被判非法、
    // 点了 OK 也不关（实测踩到）。统一按 24 小时制验。
    tester.view.platformDispatcher.alwaysUse24HourFormatTestValue = true;
    addTearDown(tester.view.reset);

    final runner = ScheduleRunner(
      store: store,
      runtimeOf: () => DshRuntime(<String, dynamic>{}),
      tick: const Duration(hours: 1),
    );
    addTearDown(runner.dispose);

    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: Scaffold(body: ScheduledPage(store: store, runner: runner)),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.byType(ScheduledPage), findsOneWidget);
  }

  /// 推几帧（弹层的进出场动画 + ListenableBuilder 重建）。
  Future<void> frames(WidgetTester tester, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
  }

  /// 打开新建弹层。
  Future<void> openEditor(WidgetTester tester) async {
    await tester.tap(find.byTooltip('新建定时任务'));
    await frames(tester);
    expect(find.text('新建定时任务'), findsOneWidget, reason: '新建弹层没开出来');
  }

  /// 名称 / 内容两个输入框（页面本身没有 TextField，弹层里就这两个）。
  Finder nameField(WidgetTester tester) => find.byType(TextField).at(0);
  Finder promptField(WidgetTester tester) => find.byType(TextField).at(1);

  Future<void> fill(WidgetTester tester,
      {required String name, required String prompt}) async {
    await tester.enterText(nameField(tester), name);
    await tester.pump();
    await tester.enterText(promptField(tester), prompt);
    await tester.pump();
  }

  Future<void> tapSave(WidgetTester tester) async {
    final btn = find.widgetWithText(FilledButton, '保存');
    await tester.ensureVisible(btn);
    await tester.pump();
    await tester.tap(btn, warnIfMissed: false);
    await frames(tester);
    // 弹层关掉之后 `_openEditor` 里的 `_store.add/update` 才开始落盘 ——
    // 给真实事件循环一点时间（假时钟下真实 IO 不推进，见文件头注释）。
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await tester.pump();
  }

  /// 弹层是否还开着。
  bool editorOpen(WidgetTester tester) =>
      find.text('新建定时任务').evaluate().isNotEmpty ||
      find.text('编辑定时任务').evaluate().isNotEmpty;

  // ------------------------------------------------------------------ 校验

  group('非空校验（放过去的空任务到点只会失败）', () {
    testWidgets('任务名为空 → 拦下并给出中文原因，弹层不关、不入库',
        (tester) async {
      await pumpPage(tester);
      await openEditor(tester);

      await tester.enterText(promptField(tester), '内容写了但没写名字');
      await tester.pump();
      await tapSave(tester);

      expect(find.text('任务名不能为空。'), findsOneWidget,
          reason: '必须告诉用户是哪一项没填，而不是默默不保存');
      expect(editorOpen(tester), isTrue, reason: '校验没过就不该关弹层');
      expect(store.schedules, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('内容为空 → 拦下并说明"它会作为一条消息发给模型"',
        (tester) async {
      await pumpPage(tester);
      await openEditor(tester);

      await tester.enterText(nameField(tester), '任务A');
      await tester.pump();
      await tester.enterText(promptField(tester), '   ');
      await tester.pump();
      await tapSave(tester);

      expect(
          find.text('要执行什么不能为空 —— 到点它会作为一条消息发给模型。'),
          findsOneWidget,
          reason: '纯空白也要拦（trim 之后为空）');
      expect(editorOpen(tester), isTrue);
      expect(store.schedules, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('正常保存', () {
    testWidgets('都填了 → 关弹层、进 store、字段一条不落', (tester) async {
      await pumpPage(tester);
      await openEditor(tester);
      await fill(tester, name: '每天早报', prompt: '写一份日报');
      await tapSave(tester);

      expect(editorOpen(tester), isFalse, reason: '保存成功必须关掉弹层');
      expect(store.schedules, hasLength(1));
      final s = store.schedules.first;
      expect(s.name, '每天早报');
      expect(s.prompt, '写一份日报');
      expect(s.repeat, ScheduleRepeat.daily, reason: '默认重复规则是"每天"');
      expect(s.hour, 8);
      expect(s.minute, 0);
      expect(s.enabled, isTrue);
      expect(s.nextRunAt, isNotNull, reason: '新任务必须算出一个下次运行时间');
      expect(s.nextRunAt!.isAfter(DateTime.now()), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('时间选择：拨到 21:45 → 落库的就是 21:45', (tester) async {
      await pumpPage(tester);
      await openEditor(tester);

      // 时间按钮上挂着 `Icons.access_time`，用它定位（文案随系统语言变，别用文案找）。
      final timeBtn = find.ancestor(
          of: find.byIcon(Icons.access_time), matching: find.byType(OutlinedButton));
      await tester.ensureVisible(timeBtn);
      await tester.pump();
      await tester.tap(timeBtn, warnIfMissed: false);
      await frames(tester);
      expect(find.byType(TimePickerDialog), findsOneWidget, reason: '时间选择器没弹出来');

      // ⚠️ 表盘（dial）模式下这一版 Flutter **没有**时/分输入框
      //    （实测：整棵树里只有弹层外那两个 TextField）。
      //    所以先点弹层里唯一的 IconButton 切到"输入"模式 —— 那里才有两个输入框。
      final modeBtn = find.descendant(
          of: find.byType(TimePickerDialog), matching: find.byType(IconButton));
      expect(modeBtn, findsOneWidget, reason: '切换输入模式的按钮不见了');
      await tester.tap(modeBtn, warnIfMissed: false);
      await frames(tester);

      final fields = find.descendant(
          of: find.byType(TimePickerDialog), matching: find.byType(TextFormField));
      expect(fields, findsNWidgets(2), reason: '输入模式下应当有时/分两个输入框');
      await tester.enterText(fields.at(0), '21');
      await tester.pump();
      await tester.enterText(fields.at(1), '45');
      await tester.pump();

      // 确认键是弹层里最后一个 TextButton（文案随语言变：OK / 确定）。
      final dialogButtons = find.descendant(
          of: find.byType(TimePickerDialog), matching: find.byType(TextButton));
      await tester.tap(dialogButtons.last, warnIfMissed: false);
      await frames(tester);
      expect(find.byType(TimePickerDialog), findsNothing, reason: '选完没关掉选择器');

      await fill(tester, name: '夜里跑一次', prompt: '夜间任务');
      await tapSave(tester);

      expect(store.schedules, hasLength(1));
      final s = store.schedules.first;
      expect(s.hour, 21, reason: '选的时间没落进去（表单回读是错的）');
      expect(s.minute, 45);
      expect(tester.takeException(), isNull);
    });

    testWidgets('取消 → 不关数据、不入库', (tester) async {
      await pumpPage(tester);
      await openEditor(tester);
      await fill(tester, name: '别存我', prompt: '取消掉');

      final cancel = find.widgetWithText(OutlinedButton, '取消');
      await tester.ensureVisible(cancel);
      await tester.pump();
      await tester.tap(cancel, warnIfMissed: false);
      await frames(tester);

      expect(editorOpen(tester), isFalse);
      expect(store.schedules, isEmpty, reason: '取消绝不能顺手存一条');
      expect(tester.takeException(), isNull);
    });
  });

  group('重复规则与星期多选', () {
    testWidgets('切到"每周"才出现星期几；默认周一，加一天 → [1,2]',
        (tester) async {
      await pumpPage(tester);
      await openEditor(tester);

      expect(find.text('日'), findsNothing, reason: '非每周时不该显示星期多选');

      await tester.tap(find.text('每周'));
      await frames(tester);
      for (final d in <String>['一', '二', '三', '四', '五', '六', '日']) {
        expect(find.text(d), findsOneWidget, reason: '星期 chip「$d」没渲染出来');
      }

      await tester.tap(find.text('二'));
      await tester.pump();
      await fill(tester, name: '每周两次', prompt: '每周任务');
      await tapSave(tester);

      expect(store.schedules, hasLength(1));
      final s = store.schedules.first;
      expect(s.repeat, ScheduleRepeat.weekly);
      expect(s.weekdays, <int>[1, 2], reason: '多选的星期要原样落库');
      expect(tester.takeException(), isNull);
    });

    testWidgets('只剩一天时点不掉（多选的下界回退，不能选成空）',
        (tester) async {
      await pumpPage(tester);
      await openEditor(tester);

      await tester.tap(find.text('每周'));
      await frames(tester);
      // 默认只有「一」：再点它一次，不该被取消掉。
      await tester.tap(find.text('一'));
      await tester.pump();
      await fill(tester, name: '单天任务', prompt: '只在周一');
      await tapSave(tester);

      expect(store.schedules, hasLength(1));
      expect(store.schedules.first.weekdays, <int>[1],
          reason: '一个都没选的"每周"没有意义，必须留在下界');
      expect(tester.takeException(), isNull);
    });

    testWidgets('编辑一条 weekdays 越界（0/99）的任务 → 不炸、仍算得出下次运行',
        (tester) async {
      // 这种脏数据只可能来自旧版本落盘（新版表单选不出 0/99），
      // 但一旦有，页面必须还能打开还能存。
      final bad = Schedule(
        id: 'sch-bad',
        name: '脏数据任务',
        prompt: 'weekdays 越界',
        repeat: ScheduleRepeat.weekly,
        hour: 9,
        minute: 30,
        weekdays: <int>[0, 99],
      );
      // ⚠️ 不能直接 `await store.add()`：widget 测试跑在 FakeAsync 里，
      //    `writeStringAtomic` 这种真实文件 IO 永远不会推进 → 测试挂到超时
      //    （第一版就是这么挂了两轮 10 分钟）。包进 runAsync 才是真的事件循环。
      await tester.runAsync(() => store.add(bad));

      await pumpPage(tester);
      expect(find.text('脏数据任务'), findsOneWidget);

      // 点卡片标题打开编辑弹层。
      await tester.tap(find.text('脏数据任务'));
      await frames(tester);
      expect(find.text('编辑定时任务'), findsOneWidget);

      // 0/99 都不是 1..7 → 七个 chip 全是未选中（不能假装选中了某一天）。
      for (final d in <String>['一', '二', '三', '四', '五', '六', '日']) {
        expect(find.text(d), findsOneWidget);
      }

      await tester.tap(find.text('六'));
      await tester.pump();
      await tapSave(tester);

      expect(store.schedules, hasLength(1));
      final s = store.schedules.first;
      expect(s.id, 'sch-bad', reason: '编辑必须改原任务，不能新建一条');
      expect(s.weekdays, contains(6));
      expect(s.nextRunAt, isNotNull,
          reason: '越界的星期必须能回退成一个具体的下次运行时间（不能是 null）');
      expect(tester.takeException(), isNull);
    });

    testWidgets('"仅一次" 能选中并落库', (tester) async {
      await pumpPage(tester);
      await openEditor(tester);

      await tester.tap(find.text('仅一次'));
      await tester.pump();
      await fill(tester, name: '跑一次就行', prompt: '一次性任务');
      await tapSave(tester);

      expect(store.schedules, hasLength(1));
      expect(store.schedules.first.repeat, ScheduleRepeat.once);
      expect(store.schedules.first.nextRunAt, isNotNull,
          reason: '还没跑过的一次性任务应当排上时间');
      expect(tester.takeException(), isNull);
    });

    testWidgets('编辑"已跑过的仅一次" → 保存后依然不再触发（nextRunAt 仍为 null）',
        (tester) async {
      final once = Schedule(
        id: 'sch-once',
        name: '跑过了',
        prompt: '一次性',
        repeat: ScheduleRepeat.once,
        hour: 7,
        minute: 0,
        lastRunAt: DateTime.now().subtract(const Duration(hours: 1)),
        nextRunAt: null,
      );
      await tester.runAsync(() => store.add(once));

      await pumpPage(tester);
      await tester.tap(find.text('跑过了'));
      await frames(tester);
      expect(find.text('编辑定时任务'), findsOneWidget);

      // 编辑器回填了原值，直接保存（不改内容）。
      final nameCtrl = tester.widget<TextField>(nameField(tester)).controller;
      expect(nameCtrl!.text, '跑过了', reason: '编辑时必须回填原任务名');
      final promptCtrl = tester.widget<TextField>(promptField(tester)).controller;
      expect(promptCtrl!.text, '一次性');

      await tapSave(tester);

      expect(store.schedules, hasLength(1), reason: '编辑不能变成新建');
      final s = store.schedules.first;
      expect(s.id, 'sch-once');
      expect(s.lastRunAt, isNotNull, reason: '编辑不能把"跑过了"的历史抹掉');
      expect(s.nextRunAt, isNull, reason: '跑过的一次性任务绝不能被重新排上时间');
      expect(tester.takeException(), isNull);
    });
  });
}
