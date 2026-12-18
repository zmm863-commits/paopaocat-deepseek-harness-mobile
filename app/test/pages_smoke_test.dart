/// 零覆盖页面冒烟（第一批）：用量统计 / Mermaid 图表 / 最近的改动 / 读 PDF。
///
/// ## 为什么是这四个
///
/// 这四页在 `test/` 里**一条引用都没有**（一改就坏、且坏得没人知道）：
/// 它们要么走 WebView，要么走真实文件 IO / 子进程 —— 恰恰是 headless 环境下
/// 最容易"整页炸掉"的地方。每条测试的底线是：
///
///   **pump 得起来 + 点得动 + `tester.takeException() == null`**；
///   能顺带验到真实行为的（用量数字、时间窗切换、PDF 解析出的页数/字符数）
///   就多断言一层，不满足于"没炸"。
///
/// ## 环境事实（都是实测出来的，写下来省得下次重踩）
///
/// 1. **真实异步在 `pump()` 下不推进**（假时钟只走定时器与微任务）：
///    `Directory.list` / `Process.run` 这类必须包 `tester.runAsync(...)`。
/// 2. **`Clipboard` 没有 `SystemChannels.platform` mock 会永久挂起**
///    （实测挂满 10 分钟超时）—— 所以本文件给它装了返回 null 的 handler。
/// 3. **`FilePicker.platform` 是 `late` 字段**，测试里没人注册过 →
///    取值直接抛 `LateInitializationError`，必须自己塞一个假的。
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/ui/pages/mermaid_page.dart';
import 'package:dsh_mobile/ui/pages/read_pdf_page.dart';
import 'package:dsh_mobile/ui/pages/recent_changes_page.dart';
import 'package:dsh_mobile/ui/pages/usage_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

/// 假的文件选择器：返回一个写死的路径（不弹系统对话框 —— 测试里也没有）。
class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this.path);

  String path;
  int pickCount = 0;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    pickCount++;
    return FilePickerResult(<PlatformFile>[
      PlatformFile(
        name: path.split('/').last,
        path: path,
        size: File(path).existsSync() ? File(path).lengthSync() : 1,
      ),
    ]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    tmp = Directory.systemTemp.createTempSync('dsh-smoke-');

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    // Clipboard：不装就永久挂起（见文件头）。
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') return null;
      if (call.method == 'Clipboard.getData') return <String, dynamic>{};
      return null;
    });
    FilePicker.platform = _FakeFilePicker('${tmp.path}/picked.pdf');
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 视口设大（默认 800×600 会把按钮挤出屏幕外 → tap 打空）。
  void bigView(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpApp(WidgetTester tester, Widget home) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: home,
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
  }

  /// 驱动"真实异步"（目录扫描 / 子进程 / 落盘）。
  ///
  /// ⚠️ 一轮不够：页面里的续体是在**假时钟的 zone** 里排微任务的，
  /// `runAsync` 只给真实事件循环、不刷假微任务；`pump()` 只刷假微任务、
  /// 不给真实事件循环。所以必须**交替**好几轮，`await for` 目录流
  /// 才会一格一格走完（第一版只跑一轮，页面一直停在"正在扫描…"）。
  Future<void> realTime(WidgetTester tester,
      {int rounds = 8, int ms = 60}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 40));
  }

  // ══════════════════════════════════════════════════ 用量统计

  group('用量统计页', () {
    testWidgets('空数据 → 两个空态都在，页面不炸', (tester) async {
      bigView(tester);
      await pumpApp(tester, UsagePage(path: '${tmp.path}/usage.json'));
      await tester.pump();

      expect(find.text('用量统计'), findsOneWidget, reason: '标题没了 = 页面没起来');
      expect(find.text('还没有用量记录。'), findsOneWidget, reason: '按模型的空态');
      expect(find.text('还没有按天的记录。'), findsOneWidget, reason: '按天的空态');
      // 口径说明必须在（这一页明确承诺不写 token/费用）。
      expect(find.textContaining('token 与费用不在这一页'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('有数据 → 按模型与按天两栏都渲染出真实数字', (tester) async {
      bigView(tester);
      File('${tmp.path}/usage.json').writeAsStringSync(jsonEncode(<String, dynamic>{
        'version': 1,
        'routes': <String, dynamic>{
          'deepseek/deepseek-chat': <String, dynamic>{
            'requests': 3,
            'charsIn': 100,
            'charsOut': 200,
            'lastAt': '2026-12-18T08:00:00.000',
          },
        },
        'byDay': <String, dynamic>{
          '2026-12-18': <int>[3, 100, 200],
        },
      }));

      await pumpApp(tester, UsagePage(path: '${tmp.path}/usage.json'));
      await tester.pump();

      expect(find.text('deepseek/deepseek-chat'), findsOneWidget,
          reason: '按模型那栏要列出 route');
      expect(find.text('3 次请求 · 输入 100 字 · 输出 200 字'), findsOneWidget);
      expect(find.text('2026-12-18'), findsOneWidget, reason: '按天那栏要列出日期');
      expect(find.text('3 次 · 入 100 字 · 出 200 字'), findsOneWidget);
      expect(find.text('按模型'), findsOneWidget);
      expect(find.text('按天'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('文件是坏 JSON → 当空表处理，不炸', (tester) async {
      bigView(tester);
      File('${tmp.path}/usage.json').writeAsStringSync('这不是 json');
      await pumpApp(tester, UsagePage(path: '${tmp.path}/usage.json'));
      await tester.pump();

      expect(find.text('还没有用量记录。'), findsOneWidget,
          reason: '坏文件必须降级成空态，而不是整页白掉');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  // ══════════════════════════════════════════════════ Mermaid 图表

  group('Mermaid 图表页', () {
    testWidgets('WebView 起不来 → 如实显示"渲染没起来"，不抛异常', (tester) async {
      bigView(tester);
      await pumpApp(
          tester,
          const MermaidPage(code: 'graph TD;\n  A[开始] --> B[结束];'));

      // 测试环境里 `WebViewPlatform.instance` 没有注册 → 初始化必然失败，
      // 页面必须**如实**给出这句话（而不是白屏、也不是把异常抛给框架）。
      expect(find.text('图表'), findsOneWidget, reason: '标题没了 = 页面没起来');
      expect(find.textContaining('图表渲染没起来'), findsOneWidget,
          reason: '起不来时必须有可读的失败提示');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('空图源也不炸', (tester) async {
      bigView(tester);
      await pumpApp(tester, const MermaidPage(code: ''));
      expect(find.text('图表'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  // ══════════════════════════════════════════════════ 最近的改动

  group('最近的改动页', () {
    File put(String rel, {required Duration ago}) {
      final f = File('${tmp.path}/$rel');
      f.parent.createSync(recursive: true);
      f.writeAsStringSync('内容');
      f.setLastModifiedSync(DateTime.now().subtract(ago));
      return f;
    }

    testWidgets('三个时间窗切换 → 计数跟着变；重新扫描、点行复制路径都不炸',
        (tester) async {
      bigView(tester);
      put('fresh.txt', ago: const Duration(minutes: 5));
      put('mid.txt', ago: const Duration(minutes: 40));
      put('old.txt', ago: const Duration(hours: 3));

      await pumpApp(tester, RecentChangesPage(root: tmp.path));
      // 扫描是真实目录 IO（假时钟下不会推进）→ 给真实时间。
      await realTime(tester, rounds: 14, ms: 70);

      expect(find.text('最近的改动'), findsOneWidget, reason: '标题没了 = 页面没起来');
      // 默认时间窗是「1 小时」：5 分钟 + 40 分钟两条，3 小时那条不该进来。
      expect(find.text('共 2 个文件（按修改时间倒序）'), findsOneWidget,
          reason: '1 小时窗的计数不对');

      // 切到「15 分钟」→ 只剩 5 分钟那条。
      await tester.tap(find.text('15 分钟'));
      await realTime(tester, rounds: 14, ms: 70);
      expect(find.text('共 1 个文件（按修改时间倒序）'), findsOneWidget,
          reason: '时间窗没生效（15 分钟窗里不该有 40 分钟前的文件）');

      // 切到「今天」→ 三条都在。
      await tester.tap(find.text('今天'));
      await realTime(tester, rounds: 14, ms: 70);
      expect(find.text('共 3 个文件（按修改时间倒序）'), findsOneWidget);

      // 重新扫描（顶部刷新图标）。
      final refresh = find.byTooltip('重新扫描');
      expect(refresh, findsOneWidget);
      await tester.tap(refresh, warnIfMissed: false);
      await realTime(tester, rounds: 14, ms: 70);
      expect(find.text('共 3 个文件（按修改时间倒序）'), findsOneWidget,
          reason: '重新扫描之后结果不该变没');

      // 点一行 → 复制路径的 SnackBar。
      await tester.tap(find.text('fresh.txt'), warnIfMissed: false);
      await realTime(tester, rounds: 14, ms: 70);
      expect(find.text('已复制路径'), findsOneWidget,
          reason: '点行要给用户一个"复制成功"的反馈');

      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('时间窗里没有文件 → 如实提示"这段时间没有文件被改动"',
        (tester) async {
      bigView(tester);
      // 只有一个 3 小时前的文件：默认「1 小时」窗里应当是空的。
      put('old-only.txt', ago: const Duration(hours: 3));

      await pumpApp(tester, RecentChangesPage(root: tmp.path));
      await realTime(tester, rounds: 14, ms: 70);

      expect(find.text('这段时间没有文件被改动'), findsOneWidget,
          reason: '空窗必须如实说，不能显示成 0 个文件了事');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  // ══════════════════════════════════════════════════ 读 PDF

  group('读 PDF 页', () {
    /// 从 PATH 里找一个真的 node（子进程要用）。
    String? findNode() {
      for (final dir in (Platform.environment['PATH'] ?? '').split(':')) {
        if (dir.isEmpty) continue;
        final c = File('$dir/node');
        if (c.existsSync()) return c.path;
      }
      return null;
    }

    testWidgets('选完文件但安装包里没有 node → 如实报错，不抛异常', (tester) async {
      bigView(tester);
      final runtime = _Runtime(<String, dynamic>{
        'filesDir': tmp.path,
        'nativeLibDir': tmp.path,
        'nodeBinary': '', // ← 故意没有 node
      });

      await pumpApp(tester, ReadPdfPage(runtime: runtime));
      expect(find.text('选择 PDF'), findsOneWidget, reason: '入口按钮没了');

      await tester.tap(find.widgetWithText(OutlinedButton, '选择 PDF'));
      await realTime(tester, rounds: 14, ms: 70);

      expect(find.textContaining('没有 node'), findsOneWidget,
          reason: '起不来必须把原因说出来（用户要知道是安装包的问题）');
      // 选过之后按钮上的文案会变成文件名，所以断言"入口还在"而不是文案。
      expect(find.byType(OutlinedButton), findsOneWidget,
          reason: '报错之后入口必须还在（否则用户只能重启 App）');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('选文件 → 解析出页数/字符数 → 复制全文', (tester) async {
      final node = findNode();
      if (node == null) {
        // 环境里没有 node：这条没法跑，明确标成跳过而不是假绿。
        markTestSkipped('PATH 里没有 node，PDF 解析链路无法在本机验证');
        return;
      }
      bigView(tester);

      // 假的解析脚本：吐出与 `parse-pdf.mjs` 相同格式的头两行。
      final script = File('${tmp.path}/toolbox/parse-pdf.mjs')
        ..parent.createSync(recursive: true);
      script.writeAsStringSync(
          "console.log('共 3 页');\nconsole.log('这是解析出来的正文');\n");

      // 被"选中"的 PDF（内容不重要 —— 解析的是我们的桩脚本）。
      final pdf = File('${tmp.path}/demo.pdf')..writeAsStringSync('%PDF-1.4');

      final runtime = _Runtime(<String, dynamic>{
        'filesDir': tmp.path,
        'nativeLibDir': tmp.path,
        'nodeBinary': node,
      });

      (FilePicker.platform as _FakeFilePicker).path = pdf.path;

      await pumpApp(tester, ReadPdfPage(runtime: runtime));

      // ⚠️ 点击必须发生在 `runAsync` **里面**：
      //    实测 `_parse` 里那个 `Process.run` 只要是在假 zone（普通 pump）
      //    里起的，就**永远不会完成**（子进程退出事件进不了假 zone 的微任务队列，
      //    10 分钟超时都等不到）；放进 runAsync 起，整条链跑在真实事件循环里，
      //    3 秒内必回。见 test/_probe4_test.dart 的对照实验。
      await tester.runAsync(() async {
        await tester.tap(find.widgetWithText(OutlinedButton, '选择 PDF'));
        await Future<void>.delayed(const Duration(seconds: 3));
      });
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }

      expect(find.text('demo.pdf'), findsOneWidget, reason: '选中的文件名要显示出来');
      expect(find.textContaining('共 3 页 · 读出来'), findsOneWidget,
          reason: '页数与字符数是这一页的核心产出');
      expect(find.textContaining('这是解析出来的正文'), findsOneWidget,
          reason: '解析结果要能直接看到');

      // 复制全文 → SnackBar 报字符数。
      final copy = find.byTooltip('复制全文');
      expect(copy, findsOneWidget, reason: '读出来之后必须能一键复制');
      await tester.tap(copy, warnIfMissed: false);
      await realTime(tester, rounds: 14, ms: 70);
      expect(find.textContaining('已复制'), findsOneWidget,
          reason: '复制要给反馈，否则用户不知道成没成');

      expect(tester.takeException(), isNull);
      expect(pdf.existsSync(), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

/// 极简 `DshRuntime` 替身：只给页面用得到的那几个路径字段。
///
/// 页面要的是 `nodeBinary` / `nativeLibDir` / `filesDir` / `parsePdfScriptPath`
/// 这些**读字段**的方法，不需要真的起进程，所以直接继承真类、只喂 paths。
class _Runtime extends DshRuntime {
  _Runtime(super.paths);
}
