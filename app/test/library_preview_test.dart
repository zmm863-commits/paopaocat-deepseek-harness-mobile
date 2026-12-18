/// 资料库**文件预览页**（`library_page.dart` 的 `FilePreviewPage`）的界面测试。
///
/// ## 为什么值得测（以及**只测页面层**的边界）
///
/// 后端那半条链路（本机 HTTP 播放服务）已经有 `test/media_preview_server_test.dart`，
/// 这里不重复。**页面层**这半一直零测试，而它恰恰是用户直接看到的那半：
///
///   * **网页（.html）**：默认"渲染页面"、可切"查看源码"，WebView 起不来时
///     **退回源码并如实说明原因** —— 用户反馈「生成的是 HTML，打开看到的却是源码」
///     修的就是这条路，退化路径必须钉住（否则哪天 WebView 静默失败，
///     用户看到的又是"一坨源码"而没有任何解释）。
///   * **文本**：读前 64 KB；**截断**要如实说"仅预览前 64.0 KB（全文 N）"；
///     扩展名像文本、内容却带 NUL 时要**如实说是二进制**，不许硬渲染乱码。
///   * **图片**：解码失败必须给出可读的提示 + 文件路径（而不是一片空白/破图）。
///   * **不认识的格式**：如实说"不能预览"，并保留「用其它应用打开」「分享」两个真实入口。
///   * **文件已不存在**（扫完之后被删了）：如实报"文件已不存在"。
///
/// ⚠️ 两个测试环境的事实（踩过才写下来）：
///   1. **真实文件 I/O**：`_load()` 里全是真实 I/O，用
///      `test/support/real_io_pump.dart` 的 `pumpWithRealIo` 走完。
///   2. **正文是 `SelectableText`**：`find.text` / `find.textContaining`
///      只认 `Text` 与 `EditableText`，对 `SelectableText` 恒不匹配 ——
///      所以正文内容一律通过 `previewBody()` 直接读控件的 `data` 来断言。
///      （顺带：造中文文件必须用 `utf8.encode`；`String.codeUnits` 是 UTF-16，
///       会把「一」(U+4E00) 截成 0x00 → 文件被误判成二进制。）
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/data/library_store.dart';
import 'package:dsh_mobile/ui/pages/library_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

import 'support/real_io_pump.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    tmp = Directory.systemTemp.createTempSync('dsh-lib-preview-');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 造一个真实文件并按它造一条 [LibraryEntry]（预览页只认这五个字段）。
  LibraryEntry writeBytes(String name, List<int> bytes) {
    final f = File('${tmp.path}/$name')
      ..createSync(recursive: true)
      ..writeAsBytesSync(bytes);
    return LibraryEntry(
      name: name,
      relativePath: name,
      absolutePath: f.path,
      size: f.lengthSync(),
      modified: f.lastModifiedSync(),
    );
  }

  /// 造**文本**文件（必须 UTF-8 编码，理由见文件头）。
  LibraryEntry writeText(String name, String text) =>
      writeBytes(name, utf8.encode(text));

  /// 正文（`SelectableText` 的原文）——`find.text*` 认不到它，只能直接读控件。
  String previewBody(WidgetTester tester) {
    final f = find.byType(SelectableText);
    if (f.evaluate().isEmpty) return '';
    return tester.widget<SelectableText>(f).data ?? '';
  }

  Future<void> pumpPreview(WidgetTester tester, LibraryEntry entry) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: FilePreviewPage(entry: entry),
    ));
    // 转圈 = 还在读文件；转圈消失 = `_load()` 走完了（真实 I/O 已完成）。
    await pumpWithRealIo(
      tester,
      until: () => find.byType(CircularProgressIndicator).evaluate().isEmpty,
    );
  }

  group('文本预览（读前 64 KB，截断与全文都要如实交代）', () {
    testWidgets('全文：显示正文 + 「全文 N」', (tester) async {
      const body = '你好，这是资料库里的一段正文。';
      final e = writeText('note.txt', body);
      await pumpPreview(tester, e);

      expect(find.textContaining('全文'), findsOneWidget,
          reason: '没被截断时要说"全文"，让用户知道这就是全部');
      expect(find.textContaining('仅预览前'), findsNothing);
      expect(previewBody(tester), body, reason: '正文必须原样显示出来');
      expect(tester.takeException(), isNull);
    });

    testWidgets('超过 64 KB → 截断提示（仅预览前 64.0 KB + 全文真实大小）',
        (tester) async {
      // 恰好 70 KB 的 ASCII：字节数 = 字符数，断言里的 "70.0 KB" 才是确定的
      const marker = 'HEAD-MARKER';
      final big = marker + 'x' * (70 * 1024 - marker.length);
      final e = writeText('big.txt', big);
      await pumpPreview(tester, e);

      expect(find.textContaining('仅预览前 64.0 KB'), findsOneWidget,
          reason: '被截断了却不告诉用户 = 他会以为文件就这么点内容');
      expect(find.textContaining('全文 70.0 KB'), findsOneWidget,
          reason: '要给出真实总大小，用户才知道自己看到的是前 64 KB');
      expect(previewBody(tester), startsWith(marker),
          reason: '截断时仍要显示开头的内容（预览的意义）');
      expect(previewBody(tester).length, lessThan(big.length),
          reason: '只读前 64 KB，不许把整个文件读进内存');
      expect(tester.takeException(), isNull);
    });

    testWidgets('扩展名是文本、内容带 NUL → 如实说"看起来是二进制"，不硬渲染乱码',
        (tester) async {
      final e = writeBytes(
          'fake.txt', <int>[...utf8.encode('abc'), 0, ...utf8.encode('def')]);
      await pumpPreview(tester, e);

      expect(find.text('这个文件看起来是二进制'), findsOneWidget,
          reason: '把二进制当正文渲染 = 一屏乱码，还查不出为什么');
      expect(find.textContaining('NUL 字节'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('文件在扫描之后被删了 → 说清"文件已不存在"并给出路径', (tester) async {
      final e = writeText('gone.txt', 'will be deleted');
      File(e.absolutePath).deleteSync();
      await pumpPreview(tester, e);

      expect(find.text('文件已不存在'), findsOneWidget);
      expect(find.textContaining('移动或删除'), findsOneWidget);
      expect(find.textContaining(e.absolutePath), findsOneWidget,
          reason: '要把路径显示出来，用户才知道去哪儿找回它');
      expect(tester.takeException(), isNull);
    });
  });

  group('网页预览（.html：渲染为主、源码为辅，WebView 起不来要如实说）', () {
    const html = '<html><body><h1>网页游戏</h1><p>正文</p></body></html>';

    testWidgets('默认标着「网页预览」，WebView 起不来时退回源码并把原因写在页面上',
        (tester) async {
      final e = writeText('game.html', html);
      await pumpPreview(tester, e);

      // WebView 在测试环境里一定起不来（没有平台实现）→ 必须有解释，不许空白
      expect(find.textContaining('App 内没能渲染这个网页'), findsOneWidget,
          reason: 'WebView 静默失败 = 用户对着一坨源码以为 App 坏了');
      expect(find.textContaining('App 内网页预览'), findsOneWidget,
          reason: '工具栏要说明当前是什么模式');
      // 源码必须仍然看得到（这是保底路径）
      expect(previewBody(tester), contains(html), reason: '保底要看得到源码');
      // 保底入口都在
      expect(find.text('浏览器打开'), findsOneWidget, reason: '系统浏览器是保底路径');
      expect(find.text('运行记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('「查看源码」↔「预览页面」来回切：状态文案跟着换', (tester) async {
      final e = writeText('page.html', '<p>hi</p>');
      await pumpPreview(tester, e);

      expect(find.text('查看源码'), findsOneWidget);
      await tester.tap(find.text('查看源码'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('源码模式'), findsOneWidget,
          reason: '切到源码模式后状态文案必须跟着变，否则用户不知道自己在看什么');
      expect(find.text('预览页面'), findsOneWidget);

      await tester.tap(find.text('预览页面'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('App 内网页预览'), findsOneWidget);
      expect(find.text('查看源码'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('其它格式（App 内预览不了时，至少要能交给系统）', () {
    testWidgets('.zip → 明说"不能预览"，并给出「用其它应用打开」与「分享」',
        (tester) async {
      final e = writeBytes('pkg.zip', <int>[0x50, 0x4b, 0x03, 0x04]);
      await pumpPreview(tester, e);

      expect(find.text('这个格式 App 内不能预览'), findsOneWidget);
      expect(find.textContaining('.zip 类型'), findsOneWidget,
          reason: '要说清是哪种格式（整行是「.zip 类型（4 B）」）');
      expect(find.widgetWithText(FilledButton, '用其它应用打开'), findsOneWidget,
          reason: '不给出口 = 用户拿到文件却发不出去');
      expect(find.widgetWithText(OutlinedButton, '分享'), findsOneWidget);
      expect(previewBody(tester), e.absolutePath,
          reason: '路径要露出来，用户可以自己去文件管理器里找');
      expect(tester.takeException(), isNull);
    });

    testWidgets('图片解码失败 → 给出可读提示 + 路径（不是一片空白）', (tester) async {
      // 扩展名是 png，内容是一段根本不是图片的字节
      final e = writeBytes('broken.png', <int>[1, 2, 3, 4, 5, 6, 7, 8]);
      await pumpPreview(tester, e);
      // 图片解码是异步的（真实读盘 + 引擎解码），再给几轮真实时间
      await pumpWithRealIo(tester, rounds: 40);

      expect(find.textContaining('这张图打不开'), findsOneWidget,
          reason: '解码失败必须如实说，而不是留一个破图/空白');
      expect(find.textContaining(e.absolutePath), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
