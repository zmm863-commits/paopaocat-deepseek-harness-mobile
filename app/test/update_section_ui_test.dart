/// 「检查更新」**UI 状态与回调**的测试（`lib/ui/pages/settings/update_section.dart`）。
///
/// ## 为什么值得测（0.90 测试周期）
///
/// 逻辑层已经有 21 条测试（`update_checker_test.dart`：版本比较、清单解析、
/// 多源回退、体积上限……），但**界面这一层一条都没有**。而用户真正摸到的
/// 全是这一层：
///
///   * 「启动后自动检查」开关 —— 它背后是 `main.dart` 那三条纪律
///     （不 await / 失败静默 / **尊重开关**），第三条只有"开关真的落盘了"
///     才成立：设置里关掉、重启还开着 = 用户以为关了其实没关；
///   * 「跳过这个版本」—— 点了卡片必须**当场消失**，否则用户会再点一次；
///   * 更新源「保存 / 恢复内置源」—— 填了半个地址不能被存进去
///     （存进去就等于"下次启动还在用它"，必然失败）；
///   * 安装按钮的出现时机 —— **没验签之前不该有"安装"这个动作**。
///
/// ## 两个环境上的照抄（不照抄测试就是假的）
///
/// 1. `main.dart` 用 `ListenableBuilder(listenable: appSettings)` 把设置接进
///    重建链 —— 界面上的开关/副标题就是靠它刷新的，测试也得包一层，
///    否则测的是"没人重建时的死状态"；
/// 2. 视口给到 4000 逻辑像素高：设置页很长，「关于」在最后，
///    不给足高度 `tap()` 会点到屏幕外的坐标（测试框架会直接报错）。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/i18n/app_language.dart';
import 'package:dsh_mobile/i18n/dsh_i18n.dart';
import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/local/update_checker.dart';
import 'package:dsh_mobile/state/app_settings.dart';
import 'package:dsh_mobile/ui/pages/settings_tab.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

const String kAutoCheckKey = 'dsh_update_auto_check';
const String kSourceKey = 'dsh_update_source';
const String kSkippedKey = 'dsh_update_skipped_version';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late DshRuntime runtime;
  late AppSettings settings;

  setUp(() async {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    settings = AppSettings();
    await settings.load();
    tmp = Directory.systemTemp.createTempSync('dsh-upd-ui-');
    runtime = DshRuntime(<String, dynamic>{
      'nodeBinary': '${tmp.path}/libnode.so',
      'nativeLibDir': tmp.path,
      'filesDir': tmp.path,
      'dshBin': '${tmp.path}/dsh/lib/bin.js',
      'nodeHome': '${tmp.path}/dshhome',
      'fsShim': '${tmp.path}/shims/android-fs-shim.cjs',
    });
    Directory('${tmp.path}/dshhome').createSync(recursive: true);

    // 原生通道一律回 null：这一页不该为了"有没有网/有没有装什么"才画得出来。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DshHost.channel, (call) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DshHost.channel, null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 把设置页装起来。**照抄 main.dart 的重建链**（ListenableBuilder 包 appSettings）。
  Future<void> pumpSettings(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 12000); // 360 × 4000 逻辑像素
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DshI18n(
      language: AppLanguage.zh,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildDshTheme(),
        home: Scaffold(
          backgroundColor: DshColors.bg,
          body: ListenableBuilder(
            listenable: settings,
            builder: (context, _) => SettingsTab(
              runtime: runtime,
              appSettings: settings,
              onModelChanged: () async {},
            ),
          ),
        ),
      ),
    ));
    // 刻意不用 pumpAndSettle：这棵树里有循环动画，实测会等到超时。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// 页面上**唯一**的那个开关（「启动后自动检查」）。多于一个就说明树变了。
  Finder autoCheckSwitch(WidgetTester tester) {
    final all = find.byType(Switch);
    expect(all.evaluate().length, 1,
        reason: '设置页里 Switch 不再唯一 —— 这条测试的定位方式要跟着改');
    return all;
  }

  /// 造一个"有新版本"的结果（绕过网络：结果本来就是塞进 AppSettings 的内存槽）。
  void presetUpdate({String version = '9.9.9'}) {
    settings.setLastUpdateResult(UpdateCheckResult(
      ok: true,
      hasUpdate: true,
      info: UpdateInfo(
        version: version,
        url: 'https://example.com/paopaocat-$version.apk',
        size: 100 * 1024 * 1024,
        publishedAt: '2026-12-01',
        notes: const <String>['第一条改动', '第二条改动'],
      ),
    ));
  }

  // ── 「启动后自动检查」开关 ────────────────────────────────────────

  group('「启动后自动检查」开关（三条纪律的第三条：尊重开关）', () {
    testWidgets('关 → AppSettings 与磁盘都变；再开 → 也变回来', (tester) async {
      await pumpSettings(tester);
      final prefs = await SharedPreferences.getInstance();

      expect(settings.updateAutoCheck, isTrue, reason: '默认开');
      expect(prefs.getBool(kAutoCheckKey), isNull, reason: '没改过就不该有落盘项');
      expect(find.text('开。启动时在后台查一次；连不上就静默跳过，不打扰你。'),
          findsOneWidget);

      await tester.tap(autoCheckSwitch(tester));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(settings.updateAutoCheck, isFalse, reason: '点了没生效');
      expect(prefs.getBool(kAutoCheckKey), isFalse,
          reason: '只改内存不落盘 = 重启后又自己开着，用户以为关了其实没关');
      expect(find.text('关。只有你点「检查更新」时才会联网查这一次。'), findsOneWidget,
          reason: '副标题没跟着变，用户看不出自己刚才那一下有没有用');
      expect(tester.widget<Switch>(autoCheckSwitch(tester)).value, isFalse);

      // 换一个 AppSettings 重新 load —— 等于重启后再进设置页。
      final reopened = AppSettings();
      await reopened.load();
      expect(reopened.updateAutoCheck, isFalse, reason: '重启后开关自己弹回去了');

      await tester.tap(autoCheckSwitch(tester));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(settings.updateAutoCheck, isTrue);
      expect(prefs.getBool(kAutoCheckKey), isTrue);
      expect(find.text('开。启动时在后台查一次；连不上就静默跳过，不打扰你。'),
          findsOneWidget);
    });

    test('⚠️ 源码对账：main.dart 的三条纪律（不 await / 失败静默 / 尊重开关）', () {
      final src = File('lib/main.dart').readAsStringSync();
      // ① 调用处不 await（网络不通也不能拖慢"App 能不能打开"）
      expect(RegExp(r'unawaited\(_autoCheckUpdate\(\)\);').hasMatch(src), isTrue,
          reason: '启动流程 await 了自动检查 —— 断网时启动会被拖住');

      final start = src.indexOf('Future<void> _autoCheckUpdate() async {');
      expect(start, greaterThan(0), reason: '_autoCheckUpdate 被改名/删掉了？');
      final body = src.substring(start, src.indexOf('\n  }', start));

      // ③ 尊重开关：关掉时一个包都不发（这条只有开关真的落盘才成立，见上面那条）
      expect(RegExp(r'if \(!s\.updateAutoCheck\) \{[\s\S]*?return;').hasMatch(body),
          isTrue, reason: '自动检查不再看开关 —— 用户关了它还是会联网');
      // ② 失败静默：整段里不许出现任何"打扰用户"的出口
      expect(body.contains('showSnackBar'), isFalse, reason: '自动检查会弹条');
      expect(body.contains('showDialog'), isFalse, reason: '自动检查会弹窗');
      expect(body.contains('showModalBottomSheet'), isFalse);
      // 成败都记时间戳：界面那句"上次检查"说的是"试过"，不是"成功过"
      expect(body.contains('await s.noteUpdateChecked()'), isTrue);
    });
  });

  // ── 「跳过这个版本」 ──────────────────────────────────────────────

  group('「跳过这个版本」', () {
    testWidgets('点了 → 卡片当场消失，换成"你选了跳过"', (tester) async {
      presetUpdate();
      await pumpSettings(tester);

      expect(find.text('发现新版本 v9.9.9'), findsOneWidget);
      expect(find.textContaining('下载到本机'), findsOneWidget);

      await tester.tap(find.text('跳过这个版本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(settings.updateSkippedVersion, '9.9.9');
      expect(find.text('发现新版本 v9.9.9'), findsNothing,
          reason: '卡片还在 = 用户会以为没点上，再点一次也没反应');
      expect(find.text('v9.9.9 你选了跳过。出下一版时会再提示你。'), findsOneWidget,
          reason: '跳过之后必须说清"什么时候还会再提示"，否则像把更新藏了');
      expect(find.textContaining('下载到本机'), findsNothing,
          reason: '跳过了还留着下载按钮 = 又能下');
      expect(find.text('跳过这个版本'), findsNothing);
    });

    testWidgets('跳过的版本落盘：重新进设置页仍然跳过（不重新弹卡）', (tester) async {
      presetUpdate();
      await pumpSettings(tester);
      await tester.tap(find.text('跳过这个版本'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kSkippedKey), '9.9.9',
          reason: '只存在内存里 = 重启后那张卡又弹出来');

      // 整棵树推倒重建（= 用户切走再回设置页）。
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpSettings(tester);

      expect(find.text('发现新版本 v9.9.9'), findsNothing);
      expect(find.text('v9.9.9 你选了跳过。出下一版时会再提示你。'), findsOneWidget);

      // 换一版（远端发了 9.9.10）→ 要重新提示。
      presetUpdate(version: '9.9.10');
      await tester.pumpWidget(const SizedBox.shrink());
      await pumpSettings(tester);
      expect(find.text('发现新版本 v9.9.10'), findsOneWidget,
          reason: '跳过的是 9.9.9，出了 9.9.10 还不提示 = 更新被永久静音');
    });
  });

  // ── 更新源：保存 / 恢复内置源 ─────────────────────────────────────

  group('更新源输入框', () {
    testWidgets('半个地址不落盘，并给出"要以 http:// 或 https:// 开头"', (tester) async {
      await pumpSettings(tester);
      expect(find.text('恢复内置源'), findsNothing, reason: '没有自填源时不该有"恢复"按钮');

      await tester.enterText(find.byType(TextField), 'mirror.example.com');
      await tester.tap(find.text('保存'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('这不像一个完整网址：要以 http:// 或 https:// 开头。'),
          findsOneWidget);
      expect(settings.updateSource, '');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kSourceKey), isNull,
          reason: '存进去一个必然失败的地址，下次启动还在用它（AppSettings 那边也有一道把关）');
    });

    testWidgets('保存成功 → 「恢复内置源」出现；点它清空并回到内置源', (tester) async {
      await pumpSettings(tester);
      const good = 'https://mirror.example.com/update.json';

      await tester.enterText(find.byType(TextField), good);
      await tester.tap(find.text('保存'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(settings.updateSource, good);
      expect(find.text('已保存更新源。'), findsOneWidget);
      expect(find.text('恢复内置源'), findsOneWidget,
          reason: '填了自定义源却没给"怎么回去"的出口');
      expect(find.textContaining('现在用你填的这一条'), findsOneWidget);

      // 先让「已保存更新源。」播完再点恢复（ScaffoldMessenger 会排队，
      // 两条叠在一起时第二条要等第一条播完才出场）。
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text('已保存更新源。'), findsNothing);

      await tester.tap(find.text('恢复内置源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(settings.updateSource, '');
      expect(find.text('恢复内置源'), findsNothing,
          reason: '回到内置源之后按钮还留着 = 点了个空按钮');
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '',
          reason: '输入框还留着旧地址，用户会以为没清掉');
      expect(find.textContaining('现在用内置的两条源'), findsOneWidget);

      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.text('已恢复内置更新源。'), findsOneWidget,
          reason: '没告诉用户"已经回到内置源"，他会以为按钮没点上');
    });
  });

  // ── 安装按钮的出现时机 ────────────────────────────────────────────

  testWidgets('没下载、没验签之前：只有「下载」，没有任何"安装"动作', (tester) async {
    presetUpdate();
    await pumpSettings(tester);

    expect(find.textContaining('下载到本机'), findsOneWidget);
    // 下载阶段才有的按钮
    expect(find.text('重新下载'), findsNothing);
    expect(find.text('已下载，校验通过'), findsNothing);
    expect(find.text('已下载，但签名对不上'), findsNothing);
    // 安装按钮必须等"下完 + 验过签名"才出现 —— 提前出现就等于
    // 给用户一个"没验签也能装"的入口（签名是防包被替换的那道闸）。
    expect(find.text('安装（会弹出系统安装界面）'), findsNothing);
    expect(find.text('先允许「安装未知应用」'), findsNothing);
    expect(find.text('正在交给系统…'), findsNothing);
    // 下载前必须把"这次下的是哪个包、多大"说在前面
    expect(find.textContaining('建议连 Wi-Fi'), findsOneWidget,
        reason: '100 MB 的包不说一句"建议连 Wi-Fi"，用户会用流量下');
    expect(find.text('跳过这个版本'), findsOneWidget);
  });

  // ── 「检查更新」按钮的状态机 ──────────────────────────────────────

  testWidgets('点「检查更新」：结束后按钮恢复、成败都记「上次检查」、不弹窗',
      (tester) async {
    await pumpSettings(tester);
    expect(find.text('上次检查'), findsNothing);

    await tester.tap(find.text('检查更新'));

    // 等它查完（测试环境的 HttpClient 被 flutter_test 挡成 400，必然失败收场）。
    // ⚠️ 这里**不断言"检查中"那个中间态**：测试环境里请求是瞬间返回的，
    // `setState(_checking=true)` 到"请求结束"之间根本不会渲染出一帧 ——
    // 想看见它得自己造一个慢响应（要自己实现整套 HttpClient 接口，不值当）。
    // 「检查中禁用」这条由下面的源码对账钉住。
    var rounds = 0;
    while (find.text('上次检查').evaluate().isEmpty && rounds++ < 60) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('上次检查'), findsOneWidget,
        reason: '成败都该记时间戳 —— 那行字说的是"试过"，不是"成功过"');
    expect(settings.updateLastCheckAt, isNotNull);
    expect(find.text('检查更新'), findsOneWidget, reason: '检查完按钮没恢复');
    expect(find.text('正在检查…'), findsNothing);

    // 静默纪律：失败只在本页显示，不弹窗（这里只断言"没有对话框"）。
    expect(find.byType(AlertDialog), findsNothing);
  });

  test('⚠️ 源码对账：检查中按钮必须禁用（防连点发起多次检查）', () {
    final src = File('lib/ui/pages/settings/update_section.dart').readAsStringSync();
    expect(RegExp(r'onPressed:\s*_checking\s*\?\s*null\s*:\s*_check').hasMatch(src),
        isTrue,
        reason: '「检查更新」在检查中还能点 = 用户连点会并发发起多次请求');
    // 手动检查必须绕缓存（用户刚在电脑上传了新清单，不该拿到 CDN 里那份旧的）
    expect(src.contains('bypassCache: true'), isTrue);
    // 转圈而不是"正在检查…"三个字干等
    expect(src.contains('CircularProgressIndicator'), isTrue);
  });

  testWidgets('检查失败 → 如实显示原因，「看看卡在哪一步」展开逐条', (tester) async {
    settings.setLastUpdateResult(const UpdateCheckResult(
      ok: false,
      errorZh: '三条源都连不上（网络不通或被上游拒绝）',
      tried: <String>['raw → 连接超时', 'jsDelivr → 404'],
    ));
    await pumpSettings(tester);

    expect(find.text('三条源都连不上（网络不通或被上游拒绝）'), findsOneWidget,
        reason: '失败必须把原因原样带出来，只写"检查失败"等于没说');
    expect(find.text('发现新版本 v9.9.9'), findsNothing);
    expect(find.text('看看卡在哪一步'), findsOneWidget);
    expect(find.text('收起细节'), findsNothing);

    await tester.tap(find.text('看看卡在哪一步'));
    await tester.pump();

    expect(find.text('收起细节'), findsOneWidget);
    expect(find.text('看看卡在哪一步'), findsNothing);
    expect(find.textContaining('raw → 连接超时'), findsOneWidget,
        reason: '逐条"试过谁、卡在哪"是换镜像源的依据，展开必须真的出内容');
  });
}
