/// 设置页「手机权限」板块的两组行为（0.90 补测）：
///   ① 申请权限后的**缺项统计** + 特殊权限打不开时的**手动路径**（`settings_tab.dart` L1637-1722）；
///   ② 「后台运行」开关：存设置 + 与「电脑访问」端口转发的**互斥判定**（L1671-1692）。
///
/// ## 为什么值得测
///
/// 这两块都是**给国产 ROM 兜底**的：
///
/// * `openSpecialSettings` 会返回 `unsupported`（那台手机压根没有这个设置页）
///   或 `failed`（被改名/藏起来打不开）。2026-10-11 用户第 7 条的原话是
///   「打开以后是无法点选的，这些权限到底是干嘛的」—— 当时的修法就是
///   **失败时必须给手动路径**。只弹一句"打不开"的话，用户拿着这句话在手机里
///   无处可去，所以这条文案是功能而不是措辞。
/// * 「后台运行」是**默认开**的开关，用户点了期望**马上生效**（通知栏立刻出现/消失）；
///   而它和「电脑访问」共用同一条前台服务 —— 电脑访问开着时保活归它管
///   （通知显示「电脑正在访问」），这里去抢就会把通知文案改错。
///   这个互斥判定没有任何 UI 提示，只能靠测试钉住。
///
/// ## 环境照抄
///
/// * 视口给到 10000 逻辑像素高：这一块在「应用」组里，展开后很深，
///   不给足高度 ListView 根本不把它建出来（`tap()` 会点到空气）；
/// * 端口转发是**真 socket**，`testWidgets` 的 fake-async 里起不来，
///   要包在 `tester.runAsync` 里。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/i18n/app_language.dart';
import 'package:dsh_mobile/i18n/dsh_i18n.dart';
import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/local/port_forwarder.dart';
import 'package:dsh_mobile/state/app_settings.dart';
import 'package:dsh_mobile/ui/pages/settings_tab.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

const String kKeepAliveKey = 'dsh_background_keepalive';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late DshRuntime runtime;
  late AppSettings settings;

  /// 原生侧收到的前台服务调用（`webBridgeStart` / `webBridgeStop`）。
  final List<MethodCall> bridgeCalls = <MethodCall>[];

  /// 权限申请之后原生回的状态（每条测试自己改）。
  Map<String, String> afterRequest = <String, String>{};
  bool requestThrows = false;

  /// 打开特殊设置页的结果：`opened` / `unsupported` / `failed`。
  String specialResult = 'opened';
  bool openAppSettingsOk = true;

  /// 关掉可能残留的端口转发（起过转发的那条测试自己也会关，这里只是保险）。
  Future<void> stopForwarder() async {
    if (PortForwarder.instance.running) {
      await PortForwarder.instance.stop();
    }
  }

  setUp(() async {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    settings = AppSettings();
    await settings.load();
    bridgeCalls.clear();
    afterRequest = <String, String>{
      'microphone': 'granted',
      'location': 'granted',
      'photos': 'granted',
      'notifications': 'granted',
      'calendar': 'granted',
    };
    requestThrows = false;
    specialResult = 'opened';
    openAppSettingsOk = true;

    tmp = Directory.systemTemp.createTempSync('dsh-perm-bg-');
    runtime = DshRuntime(<String, dynamic>{
      'nodeBinary': '${tmp.path}/libnode.so',
      'nativeLibDir': tmp.path,
      'filesDir': tmp.path,
      'dshBin': '${tmp.path}/dsh/lib/bin.js',
      'nodeHome': '${tmp.path}/dshhome',
      'fsShim': '${tmp.path}/shims/android-fs-shim.cjs',
    });
    Directory('${tmp.path}/dshhome').createSync(recursive: true);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DshHost.channel, (call) async {
      switch (call.method) {
        case 'permissionStatus':
          return <String, String>{
            'microphone': 'granted',
            'location': 'denied',
            'photos': 'granted',
            'notifications': 'permanently-denied',
            'calendar': 'not-declared',
          };
        case 'requestPermissions':
          if (requestThrows) {
            throw PlatformException(code: 'boom', message: '权限服务挂了');
          }
          return afterRequest;
        case 'openSpecialSettings':
          return specialResult;
        case 'openAppSettings':
          return openAppSettingsOk;
        case 'webBridgeStart':
        case 'webBridgeStop':
          bridgeCalls.add(call);
          return true;
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    await stopForwarder();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DshHost.channel, null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 展开「应用」组 → 「手机权限」板块。
  Future<void> openPermissions(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 30000); // 360 × 10000 逻辑像素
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

    expect(find.text('应用'), findsOneWidget, reason: '「应用」组不见了');
    await tester.tap(find.text('应用'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('手机权限'), findsOneWidget, reason: '「手机权限」板块不见了');
    await tester.tap(find.text('手机权限'));
    // 两帧：一帧展开、一帧让 permissionStatus 回来并渲染出状态行
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('申请常用权限'), findsOneWidget,
        reason: '展开后没渲染出申请按钮');
    expect(find.text('正在读取系统权限…'), findsNothing,
        reason: '权限状态还卡在"读取中"');
  }

  /// 「去设置」按钮（特殊权限每行一个，按行里的名字定位）。
  Finder specialPermButton(String name) {
    final rows =
        find.ancestor(of: find.text(name), matching: find.byType(Row));
    for (final e in rows.evaluate()) {
      final btn = find.descendant(
          of: find.byWidget(e.widget), matching: find.text('去设置'));
      if (btn.evaluate().isNotEmpty) return btn.first;
    }
    fail('找不到「$name」那一行的「去设置」按钮');
  }

  /// 屏幕上唯一那条 SnackBar 的文字。
  String? snackBarText(WidgetTester tester) {
    final f = find.byType(SnackBar);
    if (f.evaluate().isEmpty) return null;
    final content = tester.widget<SnackBar>(f.first).content;
    return content is Text ? content.data : content.toString();
  }

  /// 页面里**离「后台运行」标题最近**的那个开关（设置页里不止一个 Switch）。
  Finder backgroundSwitch(WidgetTester tester) {
    final labelY = tester.getTopLeft(find.text('后台运行')).dy;
    final all = find.byType(Switch);
    expect(all.evaluate().isNotEmpty, isTrue, reason: '开关没了');
    var best = 0;
    var bestD = double.infinity;
    for (var i = 0; i < all.evaluate().length; i++) {
      final d = (tester.getTopLeft(all.at(i)).dy - labelY).abs();
      if (d < bestD) {
        bestD = d;
        best = i;
      }
    }
    return all.at(best);
  }

  // ── ① 权限申请的缺项统计 ──────────────────────────────────────────

  group('申请常用权限：缺项统计（SnackBar）', () {
    testWidgets('有缺项 → 逐个点名，`not-declared` 不算缺', (tester) async {
      // 申请之后：定位/通知没给，日历是"这个版本不需要"（不该算缺）。
      afterRequest = <String, String>{
        'microphone': 'granted',
        'location': 'denied',
        'photos': 'granted',
        'notifications': 'permanently-denied',
        'calendar': 'not-declared',
      };
      await openPermissions(tester);
      await tester.tap(find.text('申请常用权限'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(snackBarText(tester), '还没允许：定位、通知',
          reason: '顺序按界面上的排列（麦克风/定位/相册/通知/日历），'
              '漏一个用户就不知道还差哪项');
      // 状态行也跟着刷新（申请后的真状态，不是申请前那份）
      expect(find.text('未允许（还能再申请）'), findsOneWidget);
      expect(find.text('已拒绝 · 只能去系统设置里开'), findsOneWidget);
    });

    testWidgets('该给的都给了 → 明确说"都给了"，别让用户猜', (tester) async {
      afterRequest = <String, String>{
        'microphone': 'granted',
        'location': 'granted',
        'photos': 'granted',
        'notifications': 'granted',
        'calendar': 'not-declared',
      };
      await openPermissions(tester);
      await tester.tap(find.text('申请常用权限'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(snackBarText(tester), '该给的都给了');
    });

    testWidgets('通道抛异常 → 说"申请失败"并带上原因，不静默', (tester) async {
      requestThrows = true;
      await openPermissions(tester);
      await tester.tap(find.text('申请常用权限'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final text = snackBarText(tester);
      expect(text, isNotNull);
      expect(text!, startsWith('申请失败：'),
          reason: '申请失败却什么都不说 = 用户以为自己拒绝了，其实是通道坏了');
      expect(text, contains('权限服务挂了'));
      // 按钮要恢复可点（busy 复位）
      expect(
          tester
              .widget<OutlinedButton>(find.widgetWithText(
                  OutlinedButton, '申请常用权限'))
              .onPressed,
          isNotNull);
    });
  });

  // ── ① 特殊权限打不开时的手动路径 ──────────────────────────────────

  group('特殊权限：打不开时必须给手动路径（国产 ROM 兜底）', () {
    testWidgets('unsupported（这台手机没有这个设置页）→ 报"没有"+完整手动路径，给 10 秒',
        (tester) async {
      specialResult = 'unsupported';
      await openPermissions(tester);

      await tester.tap(specialPermButton('悬浮窗'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final text = snackBarText(tester);
      expect(text, isNotNull, reason: '打不开却什么都不弹 = 用户无处可去');
      expect(text!, contains('这台手机（或这个 Android 版本）里没有「悬浮窗」的设置页'),
          reason: '要先说清"不是你点错了，是这台手机没有"');
      expect(text, contains('国产 ROM 常把入口改名、藏起来或整个删掉'),
          reason: '不解释原因，用户会以为是 App 坏了');
      expect(text, contains('手动找：设置 → 应用 → 特殊应用权限 → 显示在其他应用上层'),
          reason: '路径必须完整可照做 —— 这条文案就是这条测试存在的理由');
      expect(tester.widget<SnackBar>(find.byType(SnackBar)).duration,
          const Duration(seconds: 10),
          reason: '10 秒才够用户边看边在系统里找');
    });

    testWidgets('failed（打开了但失败）→ 也给手动路径，措辞不同', (tester) async {
      specialResult = 'failed';
      await openPermissions(tester);

      await tester.tap(specialPermButton('悬浮窗'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final text = snackBarText(tester);
      expect(text, isNotNull);
      expect(text!, contains('没能打开「悬浮窗」的设置页。'),
          reason: 'failed 与 unsupported 要说得不一样，否则排查时分不清是哪种');
      expect(text, contains('手动找：设置 → 应用 → 特殊应用权限 → 显示在其他应用上层'));
      expect(text, isNot(contains('国产 ROM')), reason: 'failed 是打开失败，不是没有这个页');
    });

    testWidgets('opened → 什么都不弹（成功时不该有噪音）', (tester) async {
      specialResult = 'opened';
      await openPermissions(tester);

      await tester.tap(specialPermButton('悬浮窗'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('「去系统设置」打不开 → 如实说没能打开', (tester) async {
      openAppSettingsOk = false;
      await openPermissions(tester);

      await tester.tap(find.text('去系统设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(snackBarText(tester), '没能打开系统设置页');
    });
  });

  // ── ② 「后台运行」开关 ────────────────────────────────────────────

  group('「后台运行」开关（存设置 + 与端口转发互斥）', () {
    testWidgets('默认开；关掉 → 设置落盘 + 撤前台服务 + 如实的提示', (tester) async {
      await openPermissions(tester);
      final prefs = await SharedPreferences.getInstance();

      expect(settings.backgroundKeepAlive, isTrue, reason: '默认开（2026-11-02 定）');
      expect(prefs.getBool(kKeepAliveKey), isNull);
      expect(tester.widget<Switch>(backgroundSwitch(tester)).value, isTrue);

      await tester.tap(backgroundSwitch(tester));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(settings.backgroundKeepAlive, isFalse, reason: '点了没生效');
      expect(prefs.getBool(kKeepAliveKey), isFalse,
          reason: '只改内存不落盘 = 重启后又自己开着');
      expect(bridgeCalls.map((c) => c.method).toList(), <String>['webBridgeStop'],
          reason: '用户点了关，通知栏那条就该撤 —— 没发出去等于没关');
      expect(snackBarText(tester), '后台运行已关闭，通知栏那条也撤掉了');
      expect(tester.widget<Switch>(backgroundSwitch(tester)).value, isFalse);
    });

    testWidgets('再打开 → 起前台服务，且通知文案是「后台运行中」那套（mode=keepalive）',
        (tester) async {
      await openPermissions(tester);

      await tester.tap(backgroundSwitch(tester)); // 开 → 关
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(backgroundSwitch(tester)); // 关 → 开
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(settings.backgroundKeepAlive, isTrue);
      final start = bridgeCalls.where((c) => c.method == 'webBridgeStart').toList();
      expect(start, hasLength(1), reason: '开关打开时没起前台服务');
      final args = (start.single.arguments as Map).cast<String, dynamic>();
      expect(args['mode'], 'keepalive',
          reason: 'mode 决定通知标题：keepalive=「后台运行中」，'
              '写成 webaccess 会在没开电脑访问时显示「电脑正在访问」——那就是撒谎');
      expect(args['detail'], 'DSH 在后台保持运行');
      expect(snackBarText(tester), startsWith('后台运行已开启'));
    });

    testWidgets('「电脑访问」开着时（端口转发在跑）→ 开关只存设置，不碰前台服务',
        (tester) async {
      await openPermissions(tester);

      // 真 socket，fake-async 里起不来 → 放进 runAsync。
      await tester.runAsync(() async {
        await PortForwarder.instance.start(targetPort: 1);
      });
      expect(PortForwarder.instance.running, isTrue, reason: '前置条件没成立');
      bridgeCalls.clear();

      try {
        await tester.tap(backgroundSwitch(tester)); // 默认开 → 关
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(settings.backgroundKeepAlive, isFalse,
            reason: '互斥只是不碰前台服务，设置本身要照存');
        expect(bridgeCalls, isEmpty,
            reason: '电脑访问开着时保活归它管（通知显示「电脑正在访问」），'
                '这里再 stop/start 会把通知文案改错 —— 这就是那条互斥判定');
        expect(snackBarText(tester), isNotNull, reason: '还是要给用户一个反馈');
      } finally {
        await tester.runAsync(() => PortForwarder.instance.stop());
      }
      expect(PortForwarder.instance.running, isFalse);
    });
  });
}
