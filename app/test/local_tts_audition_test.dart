/// 口播配音「**试听这一句**」按钮的测试（`media/narration_flow_part.dart` 的
/// `_localTtsBlock` / `_previewLocalTts`）。
///
/// ## 为什么值得测
///
/// 「试听这一句」是用户**挑音色的唯一手段** —— 本机离线模型有 174 个说话人，
/// 而界面上刻意不编"男声/女声"（编号里没有这个信息），所以"点一下听一句"
/// 就是全部的判断依据。它到本测试为止 **grep「试听」在 test/ 里零命中**。
///
/// 这条链路有三个容易悄悄坏掉的点：
///
///   1. **模型没装时根本不给按钮**（只有「下载模型」）—— 给一个点了必然报错的
///      按钮比不给更糟；
///   2. **合成中按钮要锁住**（变成「正在合成…」并禁用），否则连点几下会排队
///      合成好几句、写一堆试听文件；
///   3. **失败要说人话**：引擎/模型坏了必须给出「试听失败：<原因>」，
///      而不是静默返回（用户会以为按钮是坏的），也**不许抛异常把页面搞崩**。
///
/// ## 怎么造"已安装"又不真跑模型
///
/// 把三个必需文件（`model.onnx` / `lexicon.txt` / `tokens.txt`）**建空文件**放进去
/// —— `LocalTts.installed` 只看文件在不在，于是按钮会出现；而真正加载引擎时
/// 会去 `dlopen('libsherpa-onnx-c-api.so')`，测试机上没有这个库 → 必然抛
/// `LocalTtsException`，正好走"失败提示"那条分支。
/// 这不是绕过被测代码：**"引擎起不来时界面怎么表现"本身就是被测行为**。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/state/app_settings.dart';
import 'package:dsh_mobile/ui/pages/media_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

import 'support/real_io_pump.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const native = MethodChannel('dsh/native');

  late Directory tmp;
  late Map<String, dynamic> paths;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('dsh-tts-audition-');
    paths = <String, dynamic>{
      'filesDir': tmp.path,
      'nodeHome': '${tmp.path}/dshhome',
      'toolboxDir': '${tmp.path}/no-toolbox',
    };
    // ⚠️ `getPaths` 必须给真实答案：`_previewLocalTts` 要靠它算出工作区路径。
    //    不打桩的话 MissingPluginException 会在**读路径那一步**就失败，
    //    测到的就不是"试听"这条链路了。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, (call) async {
      if (call.method == 'getPaths') return paths;
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 口播页（配音来源默认是系统 TTS，这里要切到「本机离线」）。
  ///
  /// [refreshTick] 变化会走 `didUpdateWidget` → 页面重建 ——
  /// 用它来"模型文件就位之后"刷新一次状态（真实场景就是从下载页切回来）。
  Future<void> pumpTalk(WidgetTester tester, {int refreshTick = 0}) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final rt = DshRuntime(paths);
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: MediaPage(
        runtime: rt,
        settings: AppSettings(),
        onOpenSettings: () {},
        initialSeg: 3,
        refreshTick: refreshTick,
      ),
    ));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('本机离线（零 Key）'));
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// 把 `LocalTts` 的三个必需文件建成**空文件**（只为了让 `installed == true`）。
  void installFakeModel() {
    final dir = Directory('${tmp.path}/tts/vits-icefall-zh-aishell3')
      ..createSync(recursive: true);
    for (final f in <String>['model.onnx', 'lexicon.txt', 'tokens.txt']) {
      File('${dir.path}/$f').createSync();
    }
  }

  testWidgets('⚠️ 模型没装时不给「试听这一句」（只给下载入口，不给点了必报错的按钮）',
      (tester) async {
    await pumpTalk(tester);

    expect(find.textContaining('还没装模型'), findsOneWidget);
    expect(find.text('下载模型（31.5 MB）'), findsOneWidget);
    expect(find.text('试听这一句'), findsNothing,
        reason: '模型不在还给试听按钮 = 点了必然报错');
    expect(tester.takeException(), isNull);
  });

  testWidgets('模型就位后出现「试听这一句」，点下去先锁成「正在合成…」', (tester) async {
    await pumpTalk(tester);
    installFakeModel();
    await pumpTalk(tester, refreshTick: 1);

    expect(find.textContaining('说话人：'), findsOneWidget,
        reason: '要显示当前说话人编号（174 个里挑，只能靠试听）');
    final btn = find.widgetWithText(OutlinedButton, '试听这一句');
    expect(btn, findsOneWidget, reason: '装好模型后必须给出试听入口');
    expect(tester.widget<OutlinedButton>(btn).onPressed, isNotNull);

    await tester.tap(btn);
    await tester.pump();

    // 合成中：文案变、按钮禁用（防连点排队合成好几句）
    final busy = find.widgetWithText(OutlinedButton, '正在合成…');
    expect(busy, findsOneWidget, reason: '合成中要说"正在合成…"，不能还显示"试听这一句"');
    expect(tester.widget<OutlinedButton>(busy).onPressed, isNull,
        reason: '合成中必须禁用，否则连点会写出一堆试听文件');
    expect(tester.takeException(), isNull);

    // 收尾：把代码里 getPaths 之后那个 30ms 的**假定时器**走完。
    // 不走它，测试结束时会报 "A Timer is still pending"（不是页面的 bug）。
    await pumpWithRealIo(
      tester,
      rounds: 40,
      until: () => find.textContaining('试听失败').evaluate().isNotEmpty,
    );
  });

  testWidgets('⚠️ 引擎起不来（测试机没有 sherpa 原生库）→ 提示「试听失败：<原因>」且不抛异常',
      (tester) async {
    await pumpTalk(tester);
    installFakeModel();
    await pumpTalk(tester, refreshTick: 1);

    await tester.tap(find.text('试听这一句'));
    await tester.pump();
    // 这条链里既有**真实事件循环**的（平台通道回执），也有**假定时器**的
    // （getPaths 之后代码里还有 30ms 延时）→ 用 pumpWithRealIo 交替推进，
    // 直到失败回执出现（或轮数用尽）。
    await pumpWithRealIo(
      tester,
      rounds: 60,
      until: () => find.textContaining('试听失败').evaluate().isNotEmpty,
    );

    expect(find.textContaining('试听失败'), findsOneWidget,
        reason: '失败必须给回执，否则用户以为按钮是死的');
    expect(find.text('试听这一句'), findsOneWidget,
        reason: '失败后按钮要恢复，不能永远停在"正在合成…"');
    expect(find.text('正在合成…'), findsNothing);
    expect(tester.takeException(), isNull,
        reason: '引擎加载失败不许把整页搞崩（真机上就是"库没编进去/文件损坏"）');
  });
}
