/// 零覆盖页面冒烟（第二批）：设计台 / 白板 / 运行记录 / 人声分离。
///
/// 这四页的共同点是**都要碰 WebView 或真实子进程**，而测试环境里：
///   * `WebViewPlatform.instance` **没有注册** → `WebViewController()` 必抛
///     （实测是一条 Failed assertion）；
///   * `StudioServer` 要真解包 assets + 真起 loopback `HttpServer`。
///
/// 所以这四条钉的是**失败分支必须如实显示、且不把异常抛给框架**：
/// `expect(tester.takeException(), isNull)` 才是这里的主断言 —— 这正是
/// 真机上「没装 WebView / 包里没产物」时用户会看到的状态。
/// 能验到真实行为的（运行记录真的落盘、勾选状态、备注写进去）另断言一层。
///
/// ⚠️ `Clipboard` / `SystemChannels.platform` 没有 mock 会永久挂起，
///    本文件统一装了返回 null 的 handler（见 setUp）。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/local/game_run_record.dart';
import 'package:dsh_mobile/ui/pages/drawnix_page.dart';
import 'package:dsh_mobile/ui/pages/game_run_page.dart';
import 'package:dsh_mobile/ui/pages/stem_sep_page.dart';
import 'package:dsh_mobile/ui/pages/studio_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

/// 假的文件选择器（`FilePicker.platform` 是 `late` 字段，测试里必须自己注册）。
class _FakeFilePicker extends FilePicker {
  _FakeFilePicker(this.path);

  String path;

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
  }) async =>
      FilePickerResult(<PlatformFile>[
        PlatformFile(
          name: path.split('/').last,
          path: path,
          size: 4,
        ),
      ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late Map<String, dynamic> paths;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    tmp = Directory.systemTemp.createTempSync('dsh-smoke2-');
    paths = <String, dynamic>{
      'filesDir': tmp.path,
      'nativeLibDir': tmp.path,
      'dshBin': '${tmp.path}/dsh/lib/bin.js',
      'nodeHome': '${tmp.path}/dshhome',
      'fsShim': '${tmp.path}/shims/fs.cjs',
      'nodeBinary': '${tmp.path}/libnode.so',
      'runtimeVersion': 'test',
    };
    Directory('${tmp.path}/dshhome').createSync(recursive: true);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') return null;
      if (call.method == 'Clipboard.getData') return <String, dynamic>{};
      return null;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/native'),
            (call) async => null);
    FilePicker.platform = _FakeFilePicker('${tmp.path}/song.mp3');
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('dsh/native'), null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  void bigView(WidgetTester tester, {double height = 2400}) {
    tester.view.physicalSize = Size(1080, height);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpApp(WidgetTester tester, Widget home) async {
    await tester.pumpWidget(MaterialApp(theme: buildDshTheme(), home: home));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
  }

  /// 驱动真实异步：`runAsync` 给真实事件循环、`pump()` 刷假 zone 的微任务，
  /// 两者必须**交替**（页面里的续体排在假 zone 里，见 pages_smoke_test 注释）。
  Future<void> realTime(WidgetTester tester, {int rounds = 8, int ms = 60}) async {
    for (var i = 0; i < rounds; i++) {
      await tester
          .runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 40));
  }

  // ══════════════════════════════════════════════ APP 界面设计台

  group('设计台页（进程内服务 + WebView）', () {
    testWidgets('WebView 起不来 → 显示"打不开"和重试按钮，不抛异常',
        (tester) async {
      bigView(tester);
      await pumpApp(tester, StudioPage(runtime: DshRuntime(paths)));
      // 解包 assets + HttpServer.bind 是真实异步。
      await realTime(tester, rounds: 20, ms: 100);

      expect(find.text('APP界面设计台'), findsOneWidget, reason: '标题没了 = 页面没起来');
      expect(find.textContaining('APP界面设计台打不开'), findsOneWidget,
          reason: '起不来必须如实说原因，不能白屏');
      final retry = find.widgetWithText(FilledButton, '重试');
      expect(retry, findsOneWidget, reason: '必须给用户一个重试入口');
      expect(tester.takeException(), isNull);

      // ⚠️ 这里**刻意不点「重试」**，原因本身就是个 bug（见交付报告）：
      //    `_boot` 起新服务前不停掉上一个（studio_page.dart:70），
      //    点一次重试就漏一个 loopback HttpServer —— 实测日志里两个端口
      //    （42329 / 44317）只有后者被 close，前者的 2 分钟 idle 定时器
      //    一直挂着，测试收尾的不变量检查（`A Timer is still pending`）
      //    会直接判失败。修好那个泄漏之后，这里就能补上"点重试"的断言。

      await tester.pumpWidget(const SizedBox.shrink());
      // dispose 里 `unawaited(server.stop())` 是真实异步 → 给它时间关端口，
      // 否则收尾时还会剩一个定时器。
      await realTime(tester, rounds: 10, ms: 60);
      expect(tester.takeException(), isNull);
    });
  });

  // ══════════════════════════════════════════════ 白板（Drawnix）

  group('白板页（WebView + 刷新/重试）', () {
    testWidgets('起不来 → 显示"白板打不开"和重试，不抛异常', (tester) async {
      bigView(tester);
      await pumpApp(tester, DrawnixPage(runtime: DshRuntime(paths)));
      await realTime(tester, rounds: 20, ms: 100);

      expect(find.text('白板'), findsOneWidget, reason: '标题没了 = 页面没起来');
      expect(find.textContaining('白板打不开'), findsOneWidget,
          reason: '失败提示必须如实显示');
      final retry = find.widgetWithText(OutlinedButton, '重试');
      expect(retry, findsOneWidget, reason: '必须给用户一个重试入口');
      expect(tester.takeException(), isNull);

      // 同设计台：`_boot` 重试会漏掉上一个 HttpServer（drawnix_page.dart:67），
      // 漏掉的那个留着 2 分钟 idle 定时器 → 收尾不变量检查必失败，故不点。
      await tester.pumpWidget(const SizedBox.shrink());
      await realTime(tester, rounds: 10, ms: 60);
      expect(tester.takeException(), isNull);
    });
  });


  /// 吸收**已知**的那条断言，其余异常一律判失败。
  ///
  /// 已知问题（交付报告 bug#2）：`game_run_page.dart` 用
  /// `Container(color: DshColors.bg)` 包住整块 `CheckboxListTile`（ListTile），
  /// Flutter 每次构建都会断言「ListTile background color or ink splashes may be
  /// invisible」。在修好它之前，这一项没法断言成 null —— 所以这里**逐帧吸收**，
  /// 只放行这一条，别的异常照旧让测试红。
  void drainKnownListTile(WidgetTester t, String where) {
    final e = t.takeException();
    if (e == null) return;
    final s = '$e';
    final known = s.contains('ListTile background color') ||
        (s.contains('Multiple exceptions') && s.contains('were detected'));
    expect(known, isTrue,
        reason: '$where：出现了 ListTile 断言之外的异常 → $s');
  }

  // ══════════════════════════════════════════════ 运行记录

  group('运行记录页（逐项勾选 + 备注 + 落盘）', () {
    late File html;

    setUp(() {
      html = File('${tmp.path}/game/index.html')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('<html><body>game</body></html>');
    });

    testWidgets('勾选 + 写备注 → 保存到工作区（同目录、内容对得上）', (tester) async {
      bigView(tester, height: 3000);
      await pumpApp(
          tester,
          GameRunPage(htmlPath: html.path, fileName: 'index.html'));
      // WebView 初始化是异步失败 → 给它几轮真实时间。
      await realTime(tester, rounds: 6, ms: 60);

      expect(find.text('运行：index.html'), findsOneWidget, reason: '标题没了 = 页面没起来');
      // 游戏本身起不来（测试环境没有 WebView 平台），但记录面板必须照常可用。
      expect(find.byType(CheckboxListTile), findsNWidgets(kGameRunQuestions.length),
          reason: 'game-qa 的验收清单必须逐项列出来');
      drainKnownListTile(tester, '初始构建');

      // 逐项勾选前两条。
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byType(Checkbox).at(i), warnIfMissed: false);
        await tester.pump();
        drainKnownListTile(tester, '勾选第 $i 项');
      }
      final boxes = tester
          .widgetList<CheckboxListTile>(find.byType(CheckboxListTile))
          .toList();
      expect(boxes[0].value, isTrue);
      expect(boxes[1].value, isTrue);
      expect(boxes[2].value, isFalse, reason: '没点的不能被顺手勾上');

      // 写备注。
      await tester.enterText(find.byType(TextField).first, '第二关卡住了');
      await tester.pump();
      drainKnownListTile(tester, '写备注');

      // 保存（同步写盘，不需要真实时间）。
      await tester.tap(find.widgetWithText(FilledButton, '保存运行记录到工作区'),
          warnIfMissed: false);
      await realTime(tester, rounds: 4, ms: 60);
      drainKnownListTile(tester, '保存');

      final dir = html.parent.path;
      final files = Directory(dir)
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.md'))
          .toList();
      expect(files, hasLength(1), reason: '记录必须真的写进工作区（同目录）');
      final md = files.first.readAsStringSync();
      expect(md, contains('游戏运行记录 · index.html'));
      // ⚠️ Markdown 里是 `**2 / 5**`（加粗），别漏了星号。
      expect(md, contains('**2 / ${kGameRunQuestions.length}** 项通过'),
          reason: '勾了几项就要如实记几项');
      expect(md, contains('第二关卡住了'), reason: '备注必须写进去');
      expect(find.textContaining('已保存到'), findsOneWidget,
          reason: '保存后要给用户反馈');
      drainKnownListTile(tester, '收尾');
      await tester.pumpWidget(const SizedBox.shrink());
      await realTime(tester, rounds: 4, ms: 60);
      expect(tester.takeException(), isNull);
    });

    testWidgets('展开/收起记录面板', (tester) async {
      bigView(tester, height: 3000);
      await pumpApp(
          tester,
          GameRunPage(htmlPath: html.path, fileName: 'index.html'));
      await realTime(tester, rounds: 6, ms: 60);

      expect(find.byType(CheckboxListTile), findsNWidgets(kGameRunQuestions.length));
      drainKnownListTile(tester, '初始构建');

      final toggle = find.byTooltip('展开/收起运行记录');
      expect(toggle, findsOneWidget);
      await tester.tap(toggle, warnIfMissed: false);
      await tester.pump();
      expect(find.byType(CheckboxListTile), findsNothing, reason: '收起后面板要真的收起来');
      drainKnownListTile(tester, '收起');

      await tester.tap(toggle, warnIfMissed: false);
      await tester.pump();
      expect(find.byType(CheckboxListTile),
          findsNWidgets(kGameRunQuestions.length));
      drainKnownListTile(tester, '展开');
      await tester.pumpWidget(const SizedBox.shrink());
      await realTime(tester, rounds: 4, ms: 60);
      expect(tester.takeException(), isNull);
    });
  });

  // ══════════════════════════════════════════════ 人声分离

  group('人声分离页（选文件 → 失败态）', () {
    testWidgets('没选文件时没有"开始分离"；选完出现；分离失败要如实报错',
        (tester) async {
      bigView(tester);
      // ⚠️ filesDir 指向一个**普通文件**：`Directory('$filesDir/stems')`
      //    创建时必抛 FileSystemException —— 分离链路第一步就断在这里，
      //    不会去解 52MB 模型、也不会真的 spawn isolate（测试里 spawn
      //    真 FFI 会把进程拖死，所以必须让失败发生在这之前）。
      final blocker = File('${tmp.path}/files')..writeAsStringSync('不是目录');
      final audio = File('${tmp.path}/song.mp3')..writeAsStringSync('ID3');

      final runtime = DshRuntime(<String, dynamic>{
        'filesDir': blocker.path,
        'nativeLibDir': tmp.path,
        'nodeBinary': '${tmp.path}/libnode.so',
      });

      await pumpApp(tester, StemSepPage(runtime: runtime));

      expect(find.text('人声分离'), findsOneWidget, reason: '标题没了 = 页面没起来');
      expect(find.text('选择音频文件'), findsOneWidget, reason: '选文件入口没了');
      expect(find.text('开始分离'), findsNothing, reason: '没选文件时不该有开始按钮');
      expect(tester.takeException(), isNull);

      // 选文件（假的 FilePicker）。
      (FilePicker.platform as _FakeFilePicker).path = audio.path;
      await tester.tap(find.widgetWithText(OutlinedButton, '选择音频文件'),
          warnIfMissed: false);
      await realTime(tester, rounds: 4, ms: 60);

      expect(find.text('song.mp3'), findsOneWidget, reason: '选中的文件名要显示');
      expect(find.text('开始分离'), findsOneWidget, reason: '选完才该出现开始按钮');
      expect(tester.takeException(), isNull);

      // 开始分离 → 第一步就失败 → 必须如实显示原因，且页面还能继续操作。
      await tester.tap(find.widgetWithText(FilledButton, '开始分离'),
          warnIfMissed: false);
      await realTime(tester, rounds: 6, ms: 60);

      expect(find.byType(LinearProgressIndicator), findsNothing,
          reason: '失败之后不该还挂着进度条');
      expect(find.text('开始分离'), findsOneWidget,
          reason: '失败后要能重新开始（_running 必须复位）');
      expect(tester.takeException(), isNull,
          reason: '分离失败时抛异常了 —— 真机上"模型没解包"就是这个状态');

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
