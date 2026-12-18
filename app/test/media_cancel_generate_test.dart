/// 「**取消生成**」按钮与取消态的测试（`media/media_widgets_part.dart` 的
/// `_bigButton` / `_progressOrResult`，以及 `media_page.dart` 的 `_cancel`）。
///
/// ## 为什么值得测
///
/// `grep "取消生成" test/` 到本文件为止**零命中** —— 而「生成中随时能取消」是
/// 这一页写在文件头的承诺（手机上生图几十秒、生视频几分钟，不能取消等于
/// 只能杀 App）。这条链路上有三个必须钉住的行为：
///
///   1. **生成中大按钮必须切成「取消生成」**（且是个真能点的出口）；
///   2. **点下去要有回执**（`已取消。`），不能点了没反应；
///   3. **跑完之后按钮要变回「生成图片」**，否则用户再也生成不了第二次。
///
/// ## 测试环境怎么让它"真的在生成"
///
/// `toolboxDir` 指向一个**没有工具箱脚本**的目录：`MediaService._run` 会在
/// `Process.start` 之前就返回失败 —— 但那之前有一步 `ensureDirs()`（真实
/// 建目录），正好是"生成中"那个窗口：按钮已经切成「取消生成」、目录还没建完。
/// 不打网络、不起 node，几毫秒就能跑完一整轮。
///
/// ⚠️ 分享/外部打开那条路径**不测**：`test/file_provider_paths_test.dart` 已覆盖。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/state/app_settings.dart';
import 'package:dsh_mobile/ui/pages/media_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

import 'support/real_io_pump.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('dsh-cancel-gen-');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpImage(WidgetTester tester, {int refreshTick = 0}) async {
    // 1080x2400 @1x：生图页是长表单（提示词 + 清晰度 + 比例 + 参考图 + 大按钮 +
    // 进度卡），360x800 的视口会把控件挤出屏幕（理由同 media_page_test）。
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final rt = DshRuntime(<String, dynamic>{
      'filesDir': tmp.path,
      'nodeHome': '${tmp.path}/dshhome',
      // 故意指向一个**没有 make-image.mjs** 的目录：
      // 生成必然失败，但失败之前要先真实建目录 —— 那个窗口就是"生成中"。
      'toolboxDir': '${tmp.path}/no-toolbox',
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: MediaPage(
        runtime: rt,
        settings: AppSettings(),
        onOpenSettings: () {},
        initialSeg: 0,
        refreshTick: refreshTick,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('⚠️ 生成中：大按钮切成「取消生成」，进度卡同时给一个「取消」出口',
      (tester) async {
    await pumpImage(tester);
    await tester.enterText(find.byType(TextField), '一只在雨里奔跑的橘猫');
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('生成图片'));
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('取消生成'), findsOneWidget,
        reason: '生成中必须能中断 —— 这是写在页面文件头的承诺');
    final cancelBtn = find.widgetWithText(OutlinedButton, '取消生成');
    expect(cancelBtn, findsOneWidget);
    expect(tester.widget<OutlinedButton>(cancelBtn).onPressed, isNotNull,
        reason: '「取消生成」必须是真的出口，不能是个摆设');
    // 进度卡里还要有第二个「取消」（进度卡自己那一行）
    expect(find.widgetWithText(TextButton, '取消'), findsOneWidget);
    expect(find.textContaining('已等'), findsOneWidget,
        reason: '生成中要显示"已等多久"（用户反馈：不知道是不是卡住了）');
    expect(find.text('生成图片'), findsNothing, reason: '同一时刻不该同时出现两个主按钮');
    expect(tester.takeException(), isNull);
  });

  testWidgets('⚠️ 点「取消生成」→ 有回执；跑完按钮变回「生成图片」，能再来一次',
      (tester) async {
    await pumpImage(tester);
    await tester.enterText(find.byType(TextField), '一只在雨里奔跑的橘猫');
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('生成图片'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('取消生成'), findsOneWidget, reason: '前提：确实进入生成中');

    await tester.tap(find.text('取消生成'));
    await tester.pump();
    expect(find.text('已取消。'), findsOneWidget,
        reason: '点了取消必须给回执，否则用户不知道点没点上');

    // 让这一轮生成走完（真实建目录 + 脚本缺失的判定）
    await pumpWithRealIo(
      tester,
      until: () => find.text('生成图片').evaluate().isNotEmpty,
    );

    expect(find.text('取消生成'), findsNothing,
        reason: '跑完后必须退出"生成中"，否则按钮永远是"取消生成"');
    expect(find.widgetWithText(FilledButton, '生成图片'), findsOneWidget,
        reason: '要能再来一次');
    expect(find.textContaining('已等'), findsNothing, reason: '进度卡要收起来');
    expect(tester.takeException(), isNull);

    // 0.90 把 `cancelled` 接上了：`_cancel()` 置标记 → 结果回来时
    // `copyWith(cancelled: true)` → 结果卡走中性样式。
    // 于是**取消之后不该再出现「没成功」**（原来会先「已取消。」再
    // 「没成功 + 脚本原话」，像"取消也算失败"）。
    expect(find.text('没成功'), findsNothing,
        reason: '用户主动取消不是失败，不许弹「没成功」');
    // findsWidgets：SnackBar 的回执「已取消。」与结果卡标题会短暂并存
    // （一个 weight 600 的标题 + 一个默认样式的 SnackBar 文案）。
    expect(find.text('已取消。'), findsWidgets,
        reason: '结果卡本身要说「已取消。」');
    expect(find.textContaining('工具箱脚本不在'), findsNothing,
        reason: '取消时不该把脚本原话当失败原因甩给用户');
  });

  testWidgets('不点取消、让它自己跑完 → 也是「生成图片」按钮 + 失败卡（取消不是唯一出口）',
      (tester) async {
    await pumpImage(tester);
    await tester.enterText(find.byType(TextField), '雨里的猫');
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('生成图片'));
    await pumpWithRealIo(
      tester,
      until: () => find.text('生成图片').evaluate().isNotEmpty,
    );

    expect(find.text('取消生成'), findsNothing);
    expect(find.text('没成功'), findsOneWidget,
        reason: '失败要给结果卡（脚本不在是这台设备的事实，如实说）');
    expect(find.textContaining('工具箱脚本不在'), findsOneWidget,
        reason: '失败原因要用脚本的原话，而不是"生成失败"四个字');
    expect(tester.takeException(), isNull);
  });
}
