/// 资料库页（`lib/ui/pages/library_page.dart`）的界面测试。
///
/// ## 为什么值得测
///
/// 这一页是全 App「找文件」的根：用户按"我刚生成的那个文件在哪"的直觉点进来。
/// 它有三条**零测试**的关键链路：
///
///   1. **三源合并扫描**（`_rescan`）：工作区 + **Bot 团队的历史工作区** + **App 自己的
///      媒体目录**（`<filesDir>/media/{image,video}`）。后两个源是真机反馈修出来的
///      ——「Bot 生成的文件资料库看不到」（2026-10-19）、「资料库找不到视频」
///      （2026-12-08）。合并时要加 `Bot/`、`影视/` 前缀区分来源，还要把三份的
///      `truncated / dirsVisited / dirsSkipped / errors / elapsed` 合成一份口径。
///      合并错了的表现是"某个源的文件整个消失"，界面上**看不出来**（页面只显示
///      一个少了几行的列表），所以必须在这里钉死。
///   2. **搜索**：关键词过滤、清空按钮、无结果提示。
///   3. **扫描失败态**：拿不到目录时必须如实报错，不许退回空态或假数据
///      （这一页的文件头明写「不伪造数据」）。
///
/// 扫描器本身的口径（噪音目录 / 上限 / 深度 / 排序分组）在
/// `test/library_scan_test.dart`；这里只管**页面把三源合成了一份什么**。
///
/// ⚠️ 真实文件 I/O 的时序：`_rescan` 里全是真实 I/O，而 `testWidgets` 跑在
/// fake-async 里 —— 用 `test/support/real_io_pump.dart` 的 `pumpWithRealIo`
/// 交替「真实时间 + 假时间渲染」把它走完（坑见那个文件的头注）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/ui/pages/library_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

import 'support/real_io_pump.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const native = MethodChannel('dsh/native');

  late Directory tmp;
  late Map<String, dynamic> paths;

  /// 不为 null 时让 `getPaths` 直接失败（用来验"扫描失败态"）。
  Object? getPathsError;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('dsh-lib-page-');
    getPathsError = null;
    paths = <String, dynamic>{
      'filesDir': tmp.path,
      'nodeHome': '${tmp.path}/dshhome',
      'toolboxDir': '${tmp.path}/toolbox',
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, (call) async {
      if (call.method == 'getPaths') {
        final err = getPathsError;
        if (err != null) {
          throw err;
        }
        return paths;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(native, null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  void write(String abs, [String content = 'x']) {
    File(abs)
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  /// 三源各放真实文件 + 一个噪音目录（噪音目录的排除是这一页"扫得干净"的前提）。
  void buildThreeSources() {
    // 源 1：工作区（`workspaces.json` 的 current）
    write('${tmp.path}/ws/hello.md', '# 你好');
    write('${tmp.path}/ws/sub/note.txt', 'note');
    write('${tmp.path}/ws/node_modules/pkg/index.js', 'noise');
    File('${tmp.path}/workspaces.json')
        .writeAsStringSync(jsonEncode(<String, dynamic>{
      'current': '${tmp.path}/ws',
      'workspaces': <dynamic>[],
    }));
    // 源 2：Bot 团队自己的历史工作区
    write('${tmp.path}/dshhome/bot/workspace/bot-file.md', 'bot');
    // 源 3：App 的媒体目录（生图/生视频的产物）
    write('${tmp.path}/media/image/pic.png', 'png');
    write('${tmp.path}/media/video/clip.mp4', 'mp4');
  }

  Future<void> pumpLibrary(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: const Scaffold(body: LibraryPage()),
    ));
    await pumpWithRealIo(tester);
  }

  group('三源合并扫描（工作区 + Bot 历史区 + 媒体目录）', () {
    testWidgets('三个源的文件都在列表里，且 Bot / 影视 来源带前缀区分', (tester) async {
      buildThreeSources();
      await pumpLibrary(tester);

      // 源 1：工作区（相对路径不带前缀）
      // ⚠️ 根目录下的文件 `name` 与 `relativePath` 是同一个字符串，
      //    一行里会渲染出**两个**相同的 Text → 用 findsWidgets（同一行）。
      expect(find.text('hello.md'), findsWidgets, reason: '工作区文件没扫出来');
      expect(find.text('sub/note.txt'), findsOneWidget);
      // 源 2：Bot 历史区 → 必须带 `Bot/` 前缀（否则和工作区里的同名文件分不清）
      expect(find.text('Bot/bot-file.md'), findsOneWidget,
          reason: 'Bot 工作区的文件没并进来 —— 正是 2026-10-19 用户报的那个 bug');
      // 源 3：媒体目录 → 必须带 `影视/` 前缀
      expect(find.text('影视/image/pic.png'), findsOneWidget,
          reason: '媒体目录的文件没并进来 —— 正是 2026-12-08 用户报的"资料库找不到视频"');
      expect(find.text('影视/video/clip.mp4'), findsOneWidget);

      // 页脚口径：总数是**三源合并后**的数（5 个），不是只算工作区的 2 个。
      // ⚠️ 页脚是把若干条口径用 ` · ` **拼成一句**渲染的（见 `_footNote`），
      //    所以这里用 textContaining 而不是整句相等。
      expect(find.textContaining('工作区 5 个文件'), findsOneWidget,
          reason: '总数没合并 → 页脚会少报，用户以为文件丢了');
      // 噪音目录被排除，且如实报出来
      expect(find.textContaining('跳过 1 个噪音目录'), findsOneWidget,
          reason: 'node_modules 里的文件该被排除，且页脚要如实说跳过了几个');
      expect(find.text('index.js'), findsNothing);
      // 扫的是哪个目录要显示出来（用户核对"你到底扫的哪儿"）
      expect(find.text('${tmp.path}/ws'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('「我的资料」Tab：按目录分组，三个源各自成组', (tester) async {
      buildThreeSources();
      await pumpLibrary(tester);

      await tester.tap(find.text('我的资料'));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('工作区根目录'), findsOneWidget, reason: '根目录组要排最前');
      expect(find.text('sub'), findsOneWidget);
      expect(find.text('Bot'), findsOneWidget, reason: 'Bot 源要自成一组');
      expect(find.text('影视/image'), findsOneWidget);
      expect(find.text('影视/video'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('右上角刷新按钮能重扫一次（切回本页时也是走这条链）', (tester) async {
      buildThreeSources();
      await pumpLibrary(tester);
      expect(find.text('hello.md'), findsWidgets);

      await tester.tap(find.byTooltip('重新扫描工作区'));
      await pumpWithRealIo(tester, until: () =>
          find.textContaining('工作区 5 个文件').evaluate().isNotEmpty);
      expect(find.textContaining('工作区 5 个文件'), findsOneWidget,
          reason: '重扫之后必须还是三源合并的结果');
      expect(tester.takeException(), isNull);
    });
  });

  group('搜索', () {
    testWidgets('关键词过滤：只留命中的，且文件名与路径都算', (tester) async {
      buildThreeSources();
      await pumpLibrary(tester);

      await tester.enterText(find.byType(TextField), 'bot');
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Bot/bot-file.md'), findsOneWidget);
      expect(find.text('hello.md'), findsNothing);
      expect(find.text('影视/video/clip.mp4'), findsNothing);

      // 按目录搜（路径参与匹配）
      await tester.enterText(find.byType(TextField), '影视/video');
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('影视/video/clip.mp4'), findsOneWidget);
      expect(find.text('Bot/bot-file.md'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('无结果时给明确提示，而不是一片空白', (tester) async {
      buildThreeSources();
      await pumpLibrary(tester);

      await tester.enterText(find.byType(TextField), 'zzz-不存在');
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('没有匹配的文件'), findsOneWidget);
      expect(find.textContaining('换个关键词试试'), findsOneWidget,
          reason: '空结果必须告诉用户"换个词"，否则像坏了');
      expect(find.text('hello.md'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('清空按钮：出现 → 点掉 → 恢复全量列表', (tester) async {
      buildThreeSources();
      await pumpLibrary(tester);

      // 没输入时不该有清空按钮（不给一个点了没反应的图标）
      expect(find.byTooltip('清空搜索'), findsNothing);

      await tester.enterText(find.byType(TextField), 'bot');
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byTooltip('清空搜索'), findsOneWidget);
      expect(find.text('hello.md'), findsNothing);

      await tester.tap(find.byTooltip('清空搜索'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('bot-file.md'), findsOneWidget,
          reason: '清空后列表没回来');
      expect(find.text('hello.md'), findsWidgets);
      expect(find.text('sub/note.txt'), findsOneWidget);
      // 输入框本身也要被清掉（只清结果不清框，用户会以为还在过滤）
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, isEmpty);
      expect(find.byTooltip('清空搜索'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('扫描失败态（拿不到目录时必须如实报错，不许装作"暂无文件"）', () {
    testWidgets('getPaths 抛错 → 显示「扫描失败」+ 错误原文', (tester) async {
      buildThreeSources();
      getPathsError = PlatformException(code: 'boom', message: '测试：拿不到私有目录');
      await pumpLibrary(tester);

      expect(find.text('扫描失败'), findsOneWidget,
          reason: '失败必须显式报错，不能落到"暂无文件"那个空态');
      expect(find.textContaining('测试：拿不到私有目录'), findsOneWidget,
          reason: '错误原文要显示出来（这一页的文件头：不伪造数据）');
      expect(find.text('暂无文件'), findsNothing);
      expect(find.text('hello.md'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('工作区目录不存在 → 说清"目录还不存在"，并提示去点刷新', (tester) async {
      // 不建 ws 目录，也不写 workspaces.json → 退回 `$filesDir/workspace`（不存在）
      await pumpLibrary(tester);

      expect(find.textContaining('工作区目录还不存在'), findsOneWidget,
          reason: '目录没建出来时要如实说，不能显示成"暂无文件"的空提示');
      // ⚠️ 标题仍然叫「暂无文件」（空态与"目录不存在"共用一个标题），
      //    两者的区别在下面那句 hint 里 —— 所以断言 hint，而不是标题。
      expect(find.text('暂无文件'), findsOneWidget);

      // ⚠️ 目录不存在时页面会安排**一次** 900ms 的自动补扫（冷启动竞态用）。
      //    必须把这段假时间走完再收工，否则测试结束时会报
      //    "A Timer is still pending"（那不是页面的 bug，是测试没等它）。
      await tester.pump(const Duration(milliseconds: 1000));
      await pumpWithRealIo(tester, rounds: 6);
      expect(find.textContaining('工作区目录还不存在'), findsOneWidget,
          reason: '补扫一次之后仍然是"目录不存在"（不能补扫完就变成空态）');
      expect(tester.takeException(), isNull);
    });
  });
}
