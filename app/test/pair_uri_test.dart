// 扫码配对 URI 的解析性质（0.88，C2）
//
// 背景：电脑上 `pair-phone.cmd` 打印二维码，手机系统相机扫到
// `dsh-mobile://pair?...` 后直接唤起 App，参数自动填好 ——
// 不用再手抄一长串地址/配对码。这张网钉住"填进去的值必须对"：
// 协议、端口、指纹、配对码，错一个就连不上或该拒绝连。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:dsh_mobile/state/bridge_state.dart';
import 'package:dsh_mobile/storage/credentials_store.dart';
import 'package:dsh_mobile/ui/pair_page.dart';

Widget _host(String uri) => ChangeNotifierProvider<BridgeState>(
      create: (_) => BridgeState(CredentialsStore()),
      child: MaterialApp(home: PairPage(initialUri: uri)),
    );

String _textOf(WidgetTester t, String label) {
  final field = find.ancestor(
    of: find.text(label),
    matching: find.byType(TextField),
  );
  return t.widget<TextField>(field.first).controller!.text;
}

void main() {
  testWidgets('扫到的 URI 自动填好地址/端口/配对码', (tester) async {
    // 页面是 ListView（懒构建）：默认 800x600 视口装不下「指纹」那一栏。
    // 0.89 起顶部多了「下载电脑端程序」按钮，把指纹栏挤出了视口 → 调大视口。
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    const uri =
        'dsh-mobile://pair?host=192.168.50.7&port=8788&code=246810&protocol=wss&fp=AB:CD:EF&v=1';
    await tester.pumpWidget(_host(uri));
    await tester.pump(); // 触发 postFrameCallback
    await tester.pump();

    final texts = tester
        .widgetList<TextField>(find.byType(TextField))
        .map((f) => f.controller?.text ?? '')
        .toList();
    expect(texts, contains('192.168.50.7'));
    expect(texts, contains('8788'));
    expect(texts, contains('246810'));
    // wss 时指纹必须一起填 —— 缺指纹的话连接层会直接抛错（不信任自签证书）。
    expect(texts, contains('AB:CD:EF'));
  });

  testWidgets('明文 ws 的 URI 也能填（指纹为空也合法）', (tester) async {
    const uri =
        'dsh-mobile://pair?host=10.0.0.9&port=8788&code=111222&protocol=ws&v=1';
    await tester.pumpWidget(_host(uri));
    await tester.pump();
    await tester.pump();
    final texts = tester
        .widgetList<TextField>(find.byType(TextField))
        .map((f) => f.controller?.text ?? '')
        .toList();
    expect(texts, contains('10.0.0.9'));
    expect(texts, contains('111222'));
  });

  testWidgets('没有初始 URI 时保持空白（普通进入配对页路径不受影响）',
      (tester) async {
    await tester.pumpWidget(_host(''));
    await tester.pump();
    final texts = tester
        .widgetList<TextField>(find.byType(TextField))
        .map((f) => f.controller?.text ?? '')
        .toList();
    expect(texts.any((t) => t == '246810'), isFalse);
  });
}
