/// 作品库「删除这个作品」的界面测试（`media_page.dart` 的 `_deleteItem`）。
///
/// ## 为什么值得测
///
/// 这是创作台里**唯一一个会真的销毁用户产物**的按钮，而它到本测试为止
/// 一条断言都没有。它必须同时满足两件事，缺一件都是事故：
///
///   1. **先问再删**：弹确认框、写清"文件会真的从手机里删掉，不能恢复"，
///      并且「取消」必须**真的取消**（点了文件还在）。
///   2. **删得掉、也删不掉都说得清**：成功 → 文件从磁盘消失 + 列表刷新 +
///      提示「已删除。」；失败（文件已经不在/没权限）→ **不能假装删掉了**，
///      要把错误原文告诉用户，且列表保持原样。
///
/// ⚠️ 分享/外部打开那条路径**不测**：`test/file_provider_paths_test.dart`
/// 已经覆盖，别重复。
///
/// 时序说明：`_deleteItem` 里全是**同步**文件操作（`deleteSync` +
/// `_reloadItems` 内部的 `listItems()`），所以这里不需要
/// `pumpWithRealIo`（那套是给真异步 I/O 用的，见 `test/support/`）。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/state/app_settings.dart';
import 'package:dsh_mobile/ui/pages/media_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late File work;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('dsh-works-del-');
    // 作品库只认 `media/{image,video}` 里的东西（生成物），放一个视频进去。
    work = File('${tmp.path}/media/video/clip.mp4')
      ..createSync(recursive: true)
      ..writeAsBytesSync(<int>[0, 1, 2, 3]);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpWorks(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    final rt = DshRuntime(<String, dynamic>{
      'filesDir': tmp.path,
      'nodeHome': '${tmp.path}/dshhome',
      'toolboxDir': '${tmp.path}/toolbox',
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: MediaPage(
        runtime: rt,
        settings: AppSettings(),
        onOpenSettings: () {},
        initialSeg: 5, // 作品库
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// 长按那张作品卡 → 弹出操作面板（`_itemSheet`）。
  ///
  /// ⚠️ 删除入口在**长按**里，不是点按：点按是全屏预览（`_preview`）。
  ///    拿"来自影视"角标反查卡片，比 `find.byType(GestureDetector).first` 稳
  ///    （后者会把页面上别的可点容器也一起算进来）。
  Future<void> openItemSheet(WidgetTester tester) async {
    final card = find.ancestor(
      of: find.text('来自影视'),
      matching: find.byType(GestureDetector),
    );
    expect(card, findsOneWidget, reason: '作品卡没渲染出来，前提不成立');
    await tester.longPress(card);
    await tester.pumpAndSettle();
    expect(find.text('删除'), findsOneWidget, reason: '长按面板里要有删除入口');
  }

  /// 在面板里点「删除」→ 等确认框弹出来。
  Future<void> openConfirmDialog(WidgetTester tester) async {
    await openItemSheet(tester);
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除这个作品？'), findsOneWidget, reason: '删之前必须先问');
  }

  testWidgets('长按面板里有「删除」，确认框写清"不可恢复"并给取消/删除两个出口',
      (tester) async {
    await pumpWorks(tester);
    await openConfirmDialog(tester);

    expect(find.text('文件会真的从手机里删掉，不能恢复。'), findsOneWidget,
        reason: '不可恢复这件事必须在点之前说清楚');
    expect(find.widgetWithText(TextButton, '取消'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '删除'), findsOneWidget);
    expect(work.existsSync(), isTrue, reason: '只是弹框，绝不能已经删了');
    expect(tester.takeException(), isNull);
  });

  testWidgets('⚠️ 点「取消」→ 文件还在、列表不变（确认框不是走过场）', (tester) async {
    await pumpWorks(tester);
    await openConfirmDialog(tester);

    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pumpAndSettle();

    expect(find.text('删除这个作品？'), findsNothing, reason: '取消后框要关掉');
    expect(work.existsSync(), isTrue, reason: '点了取消文件却没了 —— 这是事故');
    expect(find.text('来自影视'), findsOneWidget, reason: '作品还该在列表里');
    expect(find.text('还没有作品'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点「删除」→ 文件真的从磁盘消失 + 列表刷新 + 提示「已删除。」',
      (tester) async {
    await pumpWorks(tester);
    await openConfirmDialog(tester);

    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(work.existsSync(), isFalse, reason: '文件没真删掉 = 用户以为删了其实还在占空间');
    expect(find.text('删除这个作品？'), findsNothing);
    expect(find.text('已删除。'), findsOneWidget, reason: '删完要有回执');
    expect(find.text('还没有作品'), findsOneWidget, reason: '列表要跟着刷新');
    expect(find.text('来自影视'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('⚠️ 文件其实已经不在了 → 说清"删不掉"并给原因，不许假装删除成功',
      (tester) async {
    await pumpWorks(tester);
    // 模拟"扫描之后文件被别的应用清掉了"：磁盘上没了，但列表里还留着这条
    work.deleteSync();

    await openConfirmDialog(tester);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('已删除。'), findsNothing,
        reason: '文件没删掉却报"已删除" = 用户以为清理干净了');
    expect(find.textContaining('删不掉'), findsOneWidget,
        reason: '失败必须把原因显示出来');
    expect(tester.takeException(), isNull);
  });
}
