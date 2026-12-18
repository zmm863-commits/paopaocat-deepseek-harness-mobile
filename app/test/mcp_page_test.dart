/// MCP 服务器管理页（0.89 C1）的测试 —— 这一页在 0.89 上线时**一条测试都没有**。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 0.89 的周期文档把 C1 记成「真机待验」，风险点写得很清楚：
/// **挂不上 / 形状不对的 MCP 可能让整个会话开不起来**。而页面本身是纯 Dart
/// 读写一个 JSON 文件 + 一个增删 UI，恰好是"没有真机也能验死"的部分 ——
/// 把它钉住，真机上就只剩「真连一个远程 MCP」这一件事要人肉验。
///
/// 覆盖三类：
///   ① 纯逻辑（[isValidCustomMcp] 的边界 / [CustomMcp.toAcp] 的 ACP 形状）；
///   ② 页面交互（空态 → 添加 → 校验拦截 → 删除）；
///   ③ 持久化（存进 `mcp_servers.json` 的内容真的能被下一次读回来）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/local/custom_mcp.dart';
import 'package:dsh_mobile/ui/pages/mcp_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late String storePath;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    tmp = Directory.systemTemp.createTempSync('dsh-mcp-test-');
    storePath = '${tmp.path}/mcp_servers.json';
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 把页面装进真实主题里（视口设大，ListView 才不会把按钮挤出屏幕）。
  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: McpPage(path: storePath),
    ));
    // 页面 initState 里会读一次文件（微任务），多 pump 一帧让它渲染出内容
    await tester.pump();
    await tester.pump();
  }

  /// flush 一次「点按钮 → 弹窗 resolve → 落盘 → 回读刷新」的链路。
  /// 多 pump 一次是必要的：pumpAndSettle 看到"没有待调度帧"会立刻返回。
  Future<void> _flushSave(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
  }

  group('纯逻辑：合法性判断（决定"能不能存进列表"）', () {
    test('空名字 / 非 http(s) / 无 host 一律不合法', () {
      expect(isValidCustomMcp('', 'https://a.com/mcp'), isFalse);
      expect(isValidCustomMcp('  ', 'https://a.com/mcp'), isFalse);
      expect(isValidCustomMcp('x', 'ftp://a.com/mcp'), isFalse);
      expect(isValidCustomMcp('x', 'not a url'), isFalse);
      expect(isValidCustomMcp('x', 'https://'), isFalse);
    });

    test('正常形状合法（http 与 https 都算）', () {
      expect(isValidCustomMcp('my-mcp', 'https://example.com/mcp'), isTrue);
      expect(isValidCustomMcp('本地', 'http://127.0.0.1:8931/mcp'), isTrue);
    });

    test('前后空白要 trim 掉再判断（用户复制粘贴常带空格）', () {
      expect(isValidCustomMcp(' my-mcp ', ' https://example.com/mcp '), isTrue);
    });
  });

  group('纯逻辑：转 ACP session/new 的形状（挂不上就让会话开不起来）', () {
    test('必须是 type=http + 绝对 url + name，headers 只在有值时出现', () {
      const m = CustomMcp(name: 'my-mcp', url: 'https://a.com/mcp');
      final acp = m.toAcp();
      expect(acp['name'], 'my-mcp');
      expect(acp['type'], 'http');
      expect(acp['url'], 'https://a.com/mcp');
      // 没给 Authorization 时**不能**出现空 headers 条目（空值会让 dsh-acp 校验失败）
      expect((acp['headers'] as List).isEmpty, isTrue);
    });

    test('给了 header 就是 {name: Authorization, value: 整条值}', () {
      const m = CustomMcp(
          name: 'x', url: 'https://a.com/mcp', header: 'Bearer abc123');
      final headers = m.toAcp()['headers'] as List;
      expect(headers, hasLength(1));
      expect((headers.first as Map)['name'], 'Authorization');
      expect((headers.first as Map)['value'], 'Bearer abc123');
    });

    test('空白 header 视同没给（不许发出只有空格的 Authorization）', () {
      const m = CustomMcp(name: 'x', url: 'https://a.com/mcp', header: '   ');
      expect((m.toAcp()['headers'] as List).isEmpty, isTrue);
    });
  });

  group('纯逻辑：坏文件不能炸（读失败当空列表）', () {
    test('文件不存在 → 空', () async {
      final store = CustomMcpStore('${tmp.path}/nope.json');
      expect(await store.load(), isEmpty);
    });

    test('文件内容不是数组 / 不是对象 → 空，不抛', () async {
      final f = File('${tmp.path}/bad.json')
        ..writeAsStringSync('{"name":"x"}');
      final store = CustomMcpStore(f.path);
      expect(await store.load(), isEmpty);
      f.writeAsStringSync('这不是 json');
      expect(await store.load(), isEmpty);
    });

    test('数组里的垃圾条目被跳过，好的条目留着', () async {
      final f = File('${tmp.path}/mix.json')
        ..writeAsStringSync(jsonEncode(<dynamic>[
          <String, dynamic>{'name': 'ok', 'url': 'https://a.com/mcp'},
          'garbage',
          42,
        ]));
      final store = CustomMcpStore(f.path);
      final list = await store.load();
      expect(list, hasLength(1));
      expect(list.first.name, 'ok');
    });
  });

  group('页面交互', () {
    testWidgets('空态：显示"还没有自定义 MCP 服务器"，不抛异常',
        (tester) async {
      await pumpPage(tester);
      expect(find.text('还没有自定义 MCP 服务器。'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点「添加」填合法内容 → 列表里出现，且落盘',
        (tester) async {
      await pumpPage(tester);
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();

      await tester.enterText(
          find.widgetWithText(TextField, 'my-mcp'), 'my-mcp');
      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(3), reason: '名字 / 地址 / Authorization 三栏');
      await tester.enterText(fields.at(1), 'https://example.com/mcp');
      // ⚠️ `_store.save()` 走真实 `File.writeAsString`（真异步），而 testWidgets
      //    跑在 fake-async 区里 —— 在外面点完再等，那个 future 永远不会完成
      //    （test/kb_page_notice_test.dart 文件头记过同一个坑）。
      //    所以**连点按钮一起**放进 runAsync：真实时间里点、真实时间里落盘。
      await tester.tap(find.text('保存'));
      // pump 让 Navigator.pop 的 future resolve → 校验 + 同步落盘 + 回读刷新
      await _flushSave(tester);

      // 诊断点
      expect(find.byType(AlertDialog), findsNothing, reason: '对话框没关 → 保存没点中');
      expect(find.text('名字不能空，地址要是 http/https 开头'), findsNothing,
          reason: '被校验拦下了 → enterText 没写进输入框');
      expect(File(storePath).existsSync(), isTrue, reason: '文件没写出来 → save 没跑');
      final raw0 = jsonDecode(File(storePath).readAsStringSync()) as List;
      expect(raw0, hasLength(1), reason: '文件内容不对 → save 没写完');
      // 再多给两帧：_load 的 setState 可能落在 pumpAndSettle 之后
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('my-mcp'), findsOneWidget);
      expect(find.text('https://example.com/mcp'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 落盘内容要能被下一次读回（这是"改完开新会话才生效"的前提）
      final raw = jsonDecode(File(storePath).readAsStringSync()) as List;
      expect(raw, hasLength(1));
      expect((raw.first as Map)['name'], 'my-mcp');
    });

    testWidgets('地址不合法 → SnackBar 提示，列表不变', (tester) async {
      await pumpPage(tester);
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'bad');
      await tester.enterText(fields.at(1), 'ftp://not-http');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(find.text('名字不能空，地址要是 http/https 开头'), findsOneWidget);
      expect(find.text('bad'), findsNothing);
      expect(File(storePath).existsSync(), isFalse,
          reason: '校验不过时不该写出文件');
      expect(tester.takeException(), isNull);
    });

    testWidgets('点「删除」→ 条目消失且文件同步清掉', (tester) async {
      File(storePath).writeAsStringSync(jsonEncode(<Map<String, dynamic>>[
        {'name': 'keep-me', 'url': 'https://a.com/mcp'},
      ]));
      await pumpPage(tester);
      expect(find.text('keep-me'), findsOneWidget);

      // 同上：删除也要真实落盘
      await tester.tap(find.byTooltip('删除'));
      await _flushSave(tester);

      expect(find.text('keep-me'), findsNothing);
      expect(find.text('还没有自定义 MCP 服务器。'), findsOneWidget);
      expect(jsonDecode(File(storePath).readAsStringSync()), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('已存的条目重开页面后还在（持久化读回）', (tester) async {
      File(storePath).writeAsStringSync(jsonEncode(<Map<String, dynamic>>[
        {'name': 'saved', 'url': 'https://saved.example.com/mcp'},
      ]));
      await pumpPage(tester);
      expect(find.text('saved'), findsOneWidget);
      expect(find.text('https://saved.example.com/mcp'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('取消添加：什么都不写', (tester) async {
      await pumpPage(tester);
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('还没有自定义 MCP 服务器。'), findsOneWidget);
      expect(File(storePath).existsSync(), isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}
