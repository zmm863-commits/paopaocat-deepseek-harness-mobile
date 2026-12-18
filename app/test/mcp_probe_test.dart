/// MCP 探活（0.90 新增）的测试。
///
/// ## 为什么值得测
///
/// 0.89 上线自定义 MCP 时在周期文档里如实记了一条风险：
/// **不探活 —— 一个坏 MCP 可能让会话开不起来**（MCP 是 `session/new` 时挂的，
/// 挂不上整条会话就失败）。0.90 补的「测一下」就是把这条风险前置到添加之前。
///
/// 判据全是分支判断，恰好能在没有真机的情况下验死：真起一个本地 HttpServer
/// 扮演 MCP 服务端，把「活 / 拒绝 / 协议不对 / 服务端报错 / 连不上 / SSE」
/// 六种回答各走一遍。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/local/custom_mcp.dart';
import 'package:dsh_mobile/ui/pages/mcp_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ⚠️ Flutter 的测试绑定会把**所有 HttpClient** 劫持成「一律回 400、
  //    不发真请求」（跑起来会打一行 Warning 说明这件事）。而探活测的
  //    恰恰是真实 HTTP 行为 —— 所以这里把劫持撤掉，恢复真实网络。
  setUpAll(() {
    HttpOverrides.global = null;
  });

  group('probeCustomMcp：六种回答', () {
    late HttpServer server;
    final base = 'http://127.0.0.1';

    tearDown(() async {
      await server.close(force: true);
    });

    test('① 活：JSON-RPC result + serverInfo → 成功，结论带服务名',
        () async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        // 必须先把请求体读完，否则 Dart 的 HttpServer 会直接回 400
        await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'result': <String, Object?>{
            'serverInfo': <String, Object?>{
              'name': 'demo-mcp',
              'version': '1.2.3',
            },
          },
        }));
        await req.response.close();
      });

      final r = await probeCustomMcp(CustomMcp(
          name: 'x', url: '$base:${server.port}/mcp'));
      expect(r.ok, isTrue);
      expect(r.detail, contains('demo-mcp'));
      expect(r.detail, contains('1.2.3'));
    });

    test('② 服务端拒绝：HTTP 500 → 失败并写明状态码', () async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        // 必须先把请求体读完，否则 Dart 的 HttpServer 会直接回 400
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 500;
        req.response.write('boom');
        await req.response.close();
      });

      final r = await probeCustomMcp(
          CustomMcp(name: 'x', url: '$base:${server.port}/mcp'));
      expect(r.ok, isFalse);
      expect(r.detail, contains('500'));
    });

    test('③ 连上了但回的不是 JSON-RPC → 协议不对', () async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        // 必须先把请求体读完，否则 Dart 的 HttpServer 会直接回 400
        await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"hello":"world"}');
        await req.response.close();
      });

      final r = await probeCustomMcp(
          CustomMcp(name: 'x', url: '$base:${server.port}/mcp'));
      expect(r.ok, isFalse);
      expect(r.detail, contains('协议'));
    });

    test('④ JSON-RPC error 对象 → 失败并带服务端理由', () async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        // 必须先把请求体读完，否则 Dart 的 HttpServer 会直接回 400
        await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'error': <String, Object?>{
            'code': -32000,
            'message': 'Method not found',
          },
        }));
        await req.response.close();
      });

      final r = await probeCustomMcp(
          CustomMcp(name: 'x', url: '$base:${server.port}/mcp'));
      expect(r.ok, isFalse);
      expect(r.detail, contains('Method not found'));
    });

    test('⑤ SSE 回答（Streamable HTTP 的另一种响应）也算活', () async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        // 必须先把请求体读完，否则 Dart 的 HttpServer 会直接回 400
        await utf8.decoder.bind(req).join();
        req.response.headers.contentType =
            ContentType('text', 'event-stream');
        req.response.write(
            'event: message\ndata: {"jsonrpc":"2.0","id":1,'
            '"result":{"serverInfo":{"name":"sse-mcp","version":"0.1"}}}\n\n');
        await req.response.close();
      });

      final r = await probeCustomMcp(
          CustomMcp(name: 'x', url: '$base:${server.port}/mcp'));
      expect(r.ok, isTrue);
      expect(r.detail, contains('sse-mcp'));
    });

    test('⑥ 连不上（端口没人听）→ 失败，不抛异常', () async {
      // 先拿一个确定关掉的端口
      final tmp = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = tmp.port;
      await tmp.close(force: true);

      final r = await probeCustomMcp(
          CustomMcp(name: 'x', url: '$base:$deadPort/mcp'),
          timeout: const Duration(seconds: 3));
      expect(r.ok, isFalse);
      expect(r.detail, isNotEmpty);
    });

    test('地址不是 http/https → 直接失败，不发请求', () async {
      final r = await probeCustomMcp(
          CustomMcp(name: 'x', url: 'ftp://example.com/mcp'));
      expect(r.ok, isFalse);
      expect(r.detail, contains('http'));
    });

    test('给了 Authorization 头要原样带过去', () async {
      String? gotAuth;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        // 必须先把请求体读完，否则 Dart 的 HttpServer 会直接回 400
        await utf8.decoder.bind(req).join();
        gotAuth = req.headers.value('authorization');
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"jsonrpc":"2.0","id":1,"result":{}}');
        await req.response.close();
      });

      final r = await probeCustomMcp(CustomMcp(
        name: 'x',
        url: '$base:${server.port}/mcp',
        header: 'Bearer secret-123',
      ));
      expect(r.ok, isTrue, reason: '带 Key 的握手也要能过');
      expect(gotAuth, 'Bearer secret-123');
    });

    test('只发 initialize，不发任何 tools/call（不触发服务端副作用）',
        () async {
      final methods = <String>[];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        // 必须先把请求体读完（读一次即可），否则 Dart 的 HttpServer 会直接回 400
        final body = await utf8.decoder.bind(req).join();
        methods.add('${jsonDecode(body)['method']}');
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"jsonrpc":"2.0","id":1,"result":{}}');
        await req.response.close();
      });

      await probeCustomMcp(
          CustomMcp(name: 'x', url: '$base:${server.port}/mcp'));
      expect(methods, ['initialize']);
    });
  });

  group('页面上的「测一下」', () {
    testWidgets('点按钮 → 结果画在条目下面（成功绿勾 / 失败红字）',
        (tester) async {
      DshColors.applySkin(DshPalettes.dark);
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      // 一个能答上来的本地服务
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        // 必须先把请求体读完，否则 Dart 的 HttpServer 会直接回 400
        await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(<String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'result': {
            'serverInfo': {'name': 'page-probe', 'version': '9'},
          },
        }));
        await req.response.close();
      });

      final dir = Directory.systemTemp.createTempSync('dsh-probe-ui-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final storePath = '${dir.path}/mcp_servers.json';
      File(storePath).writeAsStringSync(jsonEncode(<Map<String, dynamic>>[
        {'name': 'live', 'url': 'http://127.0.0.1:${server.port}/mcp'},
      ]));

      await tester.pumpWidget(MaterialApp(home: McpPage(path: storePath)));
      await tester.pump();
      await tester.pump();
      expect(find.text('live'), findsOneWidget);

      // 点「测一下」（真网络请求 → 必须给真实时间）
      await tester.tap(find.byTooltip('测一下'));
      // 真实网络 + fake zone 混跑：每轮给真实时间再 pump 一帧，直到出结果
      for (var i = 0; i < 20 && find.textContaining('page-probe').evaluate().isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)));
        await tester.pump();
      }

      expect(find.textContaining('page-probe'), findsOneWidget,
          reason: '成功结论要画在条目下面');
      expect(tester.takeException(), isNull);
    }, timeout: const Timeout(Duration(minutes: 2)));

    // ⚠️ 这里**不测「连不上」**：真连一个死端口的时序在全量并发下不稳
    //    （0.90 实测：单跑 1 秒过，全量跑时挂满 10 分钟超时）。
    //    「连不上」的判定在上面的纯逻辑用例 ⑥ 里已经钉住，这里改用
    //    **自己控制的服务端**（立刻回 500）验证失败态的画法。
    testWidgets('服务端拒绝时画失败结论，页面不崩', (tester) async {
      DshColors.applySkin(DshPalettes.dark);
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await utf8.decoder.bind(req).join();
        req.response.statusCode = 500;
        req.response.write('nope');
        await req.response.close();
      });

      final dir = Directory.systemTemp.createTempSync('dsh-probe-ui2-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final storePath = '${dir.path}/mcp_servers.json';
      File(storePath).writeAsStringSync(jsonEncode(<Map<String, dynamic>>[
        {'name': 'bad', 'url': 'http://127.0.0.1:${server.port}/mcp'},
      ]));

      await tester.pumpWidget(MaterialApp(home: McpPage(path: storePath)));
      await tester.pump();
      await tester.pump();

      await tester.tap(find.byTooltip('测一下'));
      for (var i = 0; i < 40 && find.byIcon(Icons.error_outline).evaluate().isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 200)));
        await tester.pump();
      }

      expect(find.byIcon(Icons.error_outline), findsOneWidget,
          reason: '失败要有红色错误图标');
      expect(find.textContaining('500'), findsOneWidget,
          reason: '结论要写明 HTTP 状态码');
      expect(tester.takeException(), isNull);
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
