/// 已保存连接：`_uriOf` 拼 URI（0.90 补测）+ 列表 UI（0.89 C2）。
///
/// ## 为什么值得测
///
/// 这一小块是**两段代码拼一条链**：
///   `settings_tab._uriOf(SavedEndpoint)` → `dsh-mobile://pair?…` → `PairPage._applyUri`
/// —— 而它唯一的用途是"点一下『用这个』，地址/指纹/中继自动填好"。
/// **拼错一个参数，配对就失败**（少填一个字段 = 用户得对着电脑再抄一遍地址），
/// 且失败的形态是"填了一半"或"什么都不填还告诉你填好了"，肉眼很难发现。
///
/// 逻辑是私有的（`_uriOf` / `_applyUri` 都在各自 library 里），所以分三层钉：
///   ① **源码对账**：`_uriOf` 的参数一个都不能少（参考 `nav_items_test.dart` 的做法）；
///   ② **解析侧契约**：喂一条**完整**的配对 URI 给 `PairPage`，字段必须全填对
///      （扫码那条路走的就是同一个解析）；
///   ③ **真实链路**：设置页 → `_uriOf` → `PairPage`，端到端走一遍。
///
/// ## 本文件末尾那条：0.89 的「用这个」预填 bug（**0.90 已修**）
///
/// 原来 `_uriOf` 把 `code` 拼成空值（Dart 的 Uri 对空串连 `=` 都不给 →
/// `…&code&protocol=wss…`），而 `PairPage._applyUri` 要求 `code=` 后必须有数字
/// → 整条预填失效，host/port/指纹一个都不填。0.90 修法：
///   ① `_uriOf` 不再输出空的 code 参数；
///   ② `_applyUri` 允许缺 code —— 地址照填，配对码留空手填（配对码本来就是一次性的）；
///   ③ 提示语分两种：全填了说「已从扫码结果填好」，只填了地址说「地址已填好，配对码请手填」
///      （原来无论成败都弹「已填好」，那是一句假话）。
/// 这条测试现在钉的是**修好之后**的行为。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/i18n/app_language.dart';
import 'package:dsh_mobile/i18n/dsh_i18n.dart';
import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/state/app_settings.dart';
import 'package:dsh_mobile/state/bridge_state.dart';
import 'package:dsh_mobile/storage/credentials_store.dart';
import 'package:dsh_mobile/ui/pages/settings_tab.dart';
import 'package:dsh_mobile/ui/pair_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

/// `CredentialsStore` 存已保存连接的键（JSON 数组）。
const String kEndpointsKey = 'bridge_saved_endpoints';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late DshRuntime runtime;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('dsh-ep-');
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
        .setMockMethodCallHandler(DshHost.channel, (call) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DshHost.channel, null);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<void> pumpWidget(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1080, 8000);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DshI18n(
      language: AppLanguage.zh,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildDshTheme(),
        home: Scaffold(backgroundColor: DshColors.bg, body: child),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// 把设置页整棵装起来（要测「用这个」的真实链路就得走它）。
  /// 照抄 main.dart：`ListenableBuilder(listenable: appSettings)`。
  Future<void> pumpSettings(WidgetTester tester) async {
    final appSettings = AppSettings();
    await appSettings.load();
    await pumpWidget(
      tester,
      ListenableBuilder(
        listenable: appSettings,
        builder: (context, _) => SettingsTab(
          runtime: runtime,
          appSettings: appSettings,
          onModelChanged: () async {},
        ),
      ),
    );
  }

  /// 配对页里按 **labelText** 定位输入框（比按文字找稳，字段多）。
  Finder fieldByLabel(String label) => find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == label,
      );

  String? fieldValue(WidgetTester tester, String label) {
    final f = fieldByLabel(label);
    if (f.evaluate().isEmpty) return null;
    return tester.widget<TextField>(f.first).controller!.text;
  }

  /// 造一条已保存连接并落盘。
  void seedEndpoints(List<Map<String, Object?>> list) {
    SharedPreferences.setMockInitialValues(<String, Object>{
      kEndpointsKey: jsonEncode(list),
    });
  }

  // ── 列表本身 ──────────────────────────────────────────────────────

  group('已保存连接列表（SavedEndpointsList）', () {
    testWidgets('一条都没有时说人话，不显示空壳按钮', (tester) async {
      await pumpWidget(tester,
          SavedEndpointsList(onPick: (_) => fail('空列表不该有"用这个"')));
      expect(find.text('还没有保存过连接。配对成功一次，这里会记住地址。'),
          findsOneWidget);
      expect(find.text('用这个'), findsNothing);
      expect(find.text('删掉'), findsNothing);
    });

    testWidgets('渲染每条的短标签，点「用这个」把**正确的那条**交给调用方',
        (tester) async {
      seedEndpoints(<Map<String, Object?>>[
        <String, Object?>{
          'host': '10.1.2.3',
          'port': 9000,
          'useTls': true,
          'fingerprint': 'AA:BB',
          'relayUrl': null,
        },
        <String, Object?>{
          'host': '192.168.9.9',
          'port': 8788,
          'useTls': false,
          'fingerprint': null,
          'relayUrl': null,
        },
      ]);
      final picked = <SavedEndpoint>[];
      await pumpWidget(tester,
          SavedEndpointsList(onPick: picked.add));

      expect(find.text('已保存的连接'), findsOneWidget);
      expect(find.text('10.1.2.3:9000'), findsOneWidget,
          reason: '没地址可看 = 用户不知道自己在点哪台电脑');
      expect(find.text('192.168.9.9:8788'), findsOneWidget);
      expect(find.text('用这个'), findsNWidgets(2));

      // 两条都在，点**第二条**的「用这个」→ 回调拿到的必须是第二条。
      await tester.tap(find.text('用这个').last);
      await tester.pump();
      expect(picked, hasLength(1));
      expect(picked.single.host, '192.168.9.9');
      expect(picked.single.port, 8788);
      expect(picked.single.useTls, isFalse);
    });

    testWidgets('点「删掉」→ 落盘里那条真的没了，列表少一行', (tester) async {
      seedEndpoints(<Map<String, Object?>>[
        <String, Object?>{'host': '10.1.2.3', 'port': 9000},
        <String, Object?>{'host': '192.168.9.9', 'port': 8788},
      ]);
      await pumpWidget(tester, SavedEndpointsList(onPick: (_) {}));

      expect(find.text('10.1.2.3:9000'), findsOneWidget);
      expect(find.text('192.168.9.9:8788'), findsOneWidget);

      // 第一行的「删掉」
      await tester.tap(find.text('删掉').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('10.1.2.3:9000'), findsNothing,
          reason: '界面上删了、盘上还在 = 下次进来又冒出来');
      expect(find.text('192.168.9.9:8788'), findsOneWidget);

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kEndpointsKey);
      expect(raw, isNotNull);
      final kept = (jsonDecode(raw!) as List).cast<dynamic>();
      expect(kept, hasLength(1));
      expect((kept.single as Map)['host'], '192.168.9.9');
    });
  });

  // ── `_uriOf` ↔ 配对页解析 ────────────────────────────────────────

  group('「用这个」拼回 dsh-mobile://pair', () {
    test('⚠️ 源码对账：_uriOf 的参数一个都不能少（少一个 = 配对失败）', () {
      final src = File('lib/ui/pages/settings_tab.dart').readAsStringSync();
      final start = src.indexOf('Uri _uriOf(SavedEndpoint ep) {');
      expect(start, greaterThan(0), reason: '_uriOf 被改名/挪走了？');
      final body = src.substring(start, src.indexOf('\n}', start));

      expect(body, contains(r"scheme: 'dsh-mobile'"), reason: 'scheme 错 = 深链唤不起配对页');
      expect(body, contains(r"host: 'pair'"), reason: 'host 错 = 唤起的是别的页面');
      expect(body, contains(r"'host': ep.host"));
      expect(body, contains(r"'port': '${ep.port}'"), reason: '端口拼错 = 连不上');
      expect(body, contains("'code':"), reason: '配对页的解析**要求**有 code 参数');
      expect(body, contains(r"'protocol': ep.useTls ? 'wss' : 'ws'"),
          reason: 'ws/wss 反了 = TLS 握手直接失败');
      expect(body, contains(r"'v': '1'"), reason: '版本号是以后改格式的退路');
      // 两个条件参数：空指纹/空中继**不许**拼进去（拼了会变成空值参数）
      expect(body,
          contains(r"if ((ep.fingerprint ?? '').isNotEmpty) 'fp': ep.fingerprint!"));
      expect(body,
          contains(r"if ((ep.relayUrl ?? '').isNotEmpty) 'relay': ep.relayUrl!"));
    });

    testWidgets('解析侧契约：完整的配对 URI 要把地址/端口/TLS/指纹/中继全填对',
        (tester) async {
      await pumpWidget(
        tester,
        ChangeNotifierProvider<BridgeState>(
          create: (_) => BridgeState(CredentialsStore()),
          child: const PairPage(
            initialUri:
                'dsh-mobile://pair?host=10.1.2.3&port=9000&code=123456'
                '&protocol=wss&fp=AA%3ABB&v=1',
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(fieldValue(tester, '电脑地址'), '10.1.2.3');
      expect(fieldValue(tester, '端口'), '9000');
      expect(fieldValue(tester, '配对码'), '123456');
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue,
          reason: 'protocol=wss 必须打开 TLS，否则证书指纹那一步根本不生效');
      expect(fieldValue(tester, '证书 SHA-256 指纹'), 'AA:BB',
          reason: 'fp 是 URL 编码过的（%3A），要解回来才能跟证书比');
      expect(find.text('已从扫码结果填好，确认无误后点连接'), findsOneWidget);
    });

    testWidgets('解析侧契约：带中继的 URI 填中继地址（公网模式不 pin 指纹）',
        (tester) async {
      await pumpWidget(
        tester,
        ChangeNotifierProvider<BridgeState>(
          create: (_) => BridgeState(CredentialsStore()),
          child: const PairPage(
            initialUri:
                'dsh-mobile://pair?host=10.1.2.3&port=9000&code=654321'
                '&protocol=ws&relay=https%3A%2F%2Fbridge.example.com&v=1',
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(fieldValue(tester, '公网 / 中继地址（可选）'), 'https://bridge.example.com');
      expect(fieldValue(tester, '配对码'), '654321');
      // 公网入口是合法 CA 签的，不 pin 指纹 → 指纹框此时根本不该出现
      expect(fieldByLabel('证书 SHA-256 指纹'), findsNothing);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });

    testWidgets(
        '设置页「用这个」→ _uriOf → 配对页：地址与指纹预填成功（0.89 的 bug 已修）',
        (tester) async {
      // 原来（0.89）：`_uriOf` 拼出 `…&code&protocol=wss&…`（code 空值不带 `=`），
      // 解析侧 `code=(\d+)` 匹配不到 → 弹「无法识别」并 return，一个字段都不填。
      // 现在（0.90 修好）：地址/端口/指纹/中继都预填，配对码留空给用户手填。
      seedEndpoints(<Map<String, Object?>>[
        <String, Object?>{
          'host': '10.1.2.3',
          'port': 9000,
          'useTls': true,
          'fingerprint': 'AA:BB:CC',
          'relayUrl': null,
        },
      ]);
      await pumpSettings(tester);

      // 展开「远程连接」组（默认收起）
      expect(find.text('远程连接'), findsOneWidget);
      await tester.tap(find.text('远程连接'));
      // 两帧：一帧展开、一帧让 SavedEndpointsList 的异步 _load() 落地
      // （只 pump 一帧时列表还停在"还没读完"的空态上，实测踩到）。
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('10.1.2.3:9000'), findsOneWidget,
          reason: '已保存的连接没渲染出来');
      expect(find.text('用这个'), findsOneWidget);

      await tester.tap(find.text('用这个'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // 配对页确实被推上来了（入口是好的，坏在解析）
      expect(find.byType(PairPage), findsOneWidget);
      expect(find.text('连接 DSH'), findsOneWidget);

      // ── 修好之后的行为 ──
      expect(
          find.text(
              '无法识别该内容，应形如 dsh-mobile://pair?host=...&port=...&code=...'),
          findsNothing,
          reason: '地址是合法的，不该再报「无法识别」');
      expect(fieldValue(tester, '电脑地址'), '10.1.2.3',
          reason: '「用这个」必须把地址预填进来（0.89 这里是空的）');
      expect(fieldValue(tester, '端口'), '9000');
      expect(fieldValue(tester, '证书 SHA-256 指纹'), 'AA:BB:CC');
      expect(fieldValue(tester, '配对码'), '',
          reason: '保存的连接不带配对码（它是一次性的），留空给用户手填');
      // 提示语要说实话：没填配对码就不能说「已从扫码结果填好」
      // findsWidgets 而不是 findsOneWidget：SnackBar 的进出动画期间
      // 同一条文案会同时挂在两帧上（实测 Found 2）。
      expect(find.text('地址已填好，配对码请手填'), findsWidgets);
    });
  });
}
