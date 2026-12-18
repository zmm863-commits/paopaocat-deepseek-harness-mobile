/// 口播 / 短剧**合成编排的状态机**测试（`media/narration_flow_part.dart`）。
///
/// ## 为什么值得测
///
/// 这条流水线是：**逐镜 配音 → 画字幕 → 全部镜做完 → 合成**，外加两条
/// 真机反馈修出来的分支：
///
///   * **配音失败不中断**（2026-10-13「A 方案」）：第一镜配音失败后，
///     后面每一镜都**跳过配音**、继续做"画面 + 字幕"的静音片 ——
///     改之前，"手机没有 TTS 引擎"这种环境问题会让口播/短剧**彻底不能用**。
///     要钉死的行为是：`配音 x/n` **只出现一次**（第一镜），之后不再尝试，
///     而 `画字幕 x/n` 一路走到底 —— 少了这条，回归成"一失败就全停"是看不出来的。
///   * **随时可取消**（`_cancelNarration`）：点了要真的停，**不许再进入合成**，
///     也不许留一张结果卡（取消的语义是"我不要了"，不是"失败了"）。
///
/// 已有的 `test/narration_parts_test.dart` 测的是**零件**（分段、字幕帧渲染、
/// 估算时长），`test/media_page_test.dart` 测的是**入口**（空稿不许乱跑）；
/// 中间这层"先做什么后做什么、哪一步断了怎么办"一直零测试。
///
/// ## 怎么测（不打网络、不花几分钟）
///
/// * 配音来源用**默认的系统 TTS**：测试环境里没有原生实现 → 必然失败，
///   正好走"跳过配音继续做"那条分支（这是被测行为本身，不是绕过）。
/// * 合成用的工具箱脚本在测试里**不存在** → `_run` 立刻返回失败，
///   于是"合成"这一步会被走到并留下日志，但不会真的起 node / ffmpeg。
/// * 每一步之间都是**真实 I/O / 引擎异步**（字幕帧要真渲染、spec 要真写盘），
///   用 `test/support/real_io_pump.dart` 交替推进，并在每一轮把**当前可见的日志行**
///   记进 `seen` —— 进度卡只显示最后 3 行，所以只能边跑边采样。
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

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('dsh-nar-flow-');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpTalk(WidgetTester tester, {required int seg}) async {
    // ⚠️ 与 `test/media_page_test.dart` 一致：视口用 1080x2400 @1x（逻辑 1080x2400）。
    //    口播/短剧是**长表单**（文稿 + 画幅 + 配音四选一 + 形象图 + 大按钮 + 进度卡），
    //    360x800 的默认手机视口会把进度卡挤出屏幕 → 断言会莫名其妙找不到。
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final rt = DshRuntime(<String, dynamic>{
      'filesDir': tmp.path,
      'nodeHome': '${tmp.path}/dshhome',
      // 故意指向一个**没有工具箱脚本**的目录：合成那一步会立刻失败并留日志，
      // 但不会真的拉起 node/ffmpeg（真跑要几分钟，而且要打网络）。
      'toolboxDir': '${tmp.path}/no-toolbox',
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: MediaPage(
        runtime: rt,
        settings: AppSettings(),
        onOpenSettings: () {},
        initialSeg: seg,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// 推进流水线，并把每一轮**当前可见**的日志片段记下来。
  ///
  /// 进度卡只渲染 `_narLog` 的最后 3 行，所以"某一步发生过"只能靠采样；
  /// [until] 满足或轮数用尽就收工。
  Future<Set<String>> runAndSample(
    WidgetTester tester, {
    required List<String> patterns,
    required bool Function() until,
    int rounds = 120,
  }) async {
    final seen = <String>{};
    void collect() {
      for (final p in patterns) {
        if (find.textContaining(p).evaluate().isNotEmpty) seen.add(p);
      }
    }

    collect();
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)));
      await tester.pump(const Duration(milliseconds: 8));
      collect();
      if (until()) return seen;
    }
    collect();
    return seen;
  }

  testWidgets(
      '口播状态机：配音 1/2 → 第 1 镜起跳过配音（不再尝试配音）→ 画字幕 1/2、2/2 → 合成（2 镜）',
      (tester) async {
    await pumpTalk(tester, seg: 3);
    await tester.enterText(
      find.byType(TextField),
      '第一句话要写得足够长，这样它才不会被合并进下一段里去。'
      '第二句话同样写得很长，确保它自己就是独立的一段内容。',
    );
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('生成口播视频'));
    await tester.pump(const Duration(milliseconds: 50));

    // 生成中：大按钮必须变成「取消生成」，进度卡开始计时
    expect(find.text('取消生成'), findsOneWidget,
        reason: '生成中必须能中断（大按钮要从"生成"切成"取消生成"）');
    expect(find.textContaining('已等'), findsOneWidget);

    final seen = await runAndSample(
      tester,
      patterns: const <String>[
        '配音 1/',
        '跳过配音',
        '画字幕 1/',
        '画字幕 2/',
        '合成中',
        '配音 2/',
      ],
      until: () => find.text('没成功').evaluate().isNotEmpty,
    );

    // ① 第一镜配过音（而且只配了第一镜）
    expect(seen, contains('配音 1/'), reason: '第一镜的配音步骤没走到：$seen');
    // ② 配音失败 → 记原因 + 跳过，**不中断整条流水线**
    expect(seen, contains('跳过配音'),
        reason: '配音失败后必须记下"跳过配音"并继续（2026-10-13 A 方案）：$seen');
    expect(seen, isNot(contains('配音 2/')),
        reason: '第一镜失败后每一镜都不该再尝试配音 —— 试了就是回归：$seen');
    // ③ 字幕一路画到底（两镜都要画）
    expect(seen, contains('画字幕 1/'), reason: '第一镜的字幕没画：$seen');
    expect(seen, contains('画字幕 2/'), reason: '第二镜的字幕没画：$seen');
    // ④ 两镜都做完才进合成，镜数要对
    expect(seen, contains('合成中'), reason: '没走到合成那一步：$seen');

    // ⑤ 收尾：合成失败要如实报（脚本不在是测试环境的事实，不许假装成功）
    expect(find.text('没成功'), findsOneWidget, reason: '结果卡要出现');
    expect(find.textContaining('工具箱脚本不在'), findsOneWidget,
        reason: '失败原因要显示脚本的原话，而不是"生成失败"四个字');
    expect(find.text('取消生成'), findsNothing, reason: '跑完后按钮要变回"生成"');
    expect(tester.takeException(), isNull);
  });

  testWidgets('短剧状态机：一行一镜 → 三镜的配音/字幕都走完，合成时写明「3 镜」',
      (tester) async {
    await pumpTalk(tester, seg: 4);
    await tester.enterText(
      find.byType(TextField),
      '镜头一：主角推开门走进昏暗的房间里。\n'
      '镜头二：他看见桌上放着一封没有署名的信。\n'
      '镜头三：他伸手拿起信，窗外忽然闪过一道光。',
    );
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('生成短剧视频'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('取消生成'), findsOneWidget);

    final seen = await runAndSample(
      tester,
      patterns: const <String>[
        '配音 1/',
        '配音 2/',
        '画字幕 1/',
        '画字幕 2/',
        '画字幕 3/',
        '合成中…（3 镜）',
      ],
      until: () => find.text('没成功').evaluate().isNotEmpty,
    );

    // 一行一镜 → 三镜都要画字幕，且合成时写明镜数（3 镜）
    expect(seen, contains('画字幕 1/'), reason: '第一镜的字幕没画：$seen');
    expect(seen, contains('画字幕 2/'), reason: '第二镜的字幕没画：$seen');
    expect(seen, contains('画字幕 3/'), reason: '第三镜的字幕没画：$seen');
    expect(seen, contains('合成中…（3 镜）'),
        reason: '没走到合成，或镜数写错了：$seen');
    // 第一镜配音失败后，2、3 镜同样不再尝试配音（与口播同一条规则）
    expect(seen, contains('配音 1/'), reason: '第一镜配音没走到：$seen');
    expect(seen, isNot(contains('配音 2/')),
        reason: '跳过配音的规则在短剧里也要生效：$seen');
    expect(find.textContaining('合成中…（3 镜）'), findsNothing,
        reason: '跑完后进度卡被结果卡替换，不该再留着"合成中"那行');
    expect(find.text('没成功'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('⚠️ 生成中点「取消」→ 真的停下：不进合成、不留结果卡', (tester) async {
    await pumpTalk(tester, seg: 3);
    await tester.enterText(
      find.byType(TextField),
      '这一句只需要证明取消键能用，写长一点免得被合并成一段。',
    );
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('生成口播视频'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('已等'), findsOneWidget, reason: '前提：确实进入生成中');

    // 取消：进度卡右上角那个「取消」（用 TextButton 定位，别和 SnackBar 的"已取消。"混）
    await tester.tap(find.widgetWithText(TextButton, '取消'));
    await tester.pump();
    expect(find.text('已取消。'), findsOneWidget, reason: '取消要有回执');

    final seen = await runAndSample(
      tester,
      patterns: const <String>['合成中', '没成功'],
      until: () => find.textContaining('已等').evaluate().isEmpty,
      rounds: 120,
    );

    expect(find.textContaining('已等'), findsNothing,
        reason: '取消后必须退出"生成中"状态（否则按钮永远是"取消生成"）');
    expect(seen, isNot(contains('合成中')),
        reason: '都取消了还去合成 = 白烧一次 CPU：$seen');
    expect(find.text('没成功'), findsNothing,
        reason: '取消不是失败，不该弹一张失败结果卡');
    expect(find.text('生成口播视频'), findsOneWidget,
        reason: '按钮要变回"生成"，用户才能再来一次');
    expect(tester.takeException(), isNull);
  });
}
