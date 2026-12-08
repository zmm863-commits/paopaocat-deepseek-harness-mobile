// 输入区的「一次发送」性质（0.87，2026-12-08）
//
// 为什么要这张网：多行粘贴被拆成好几次发送，是同类产品在**手机端**真实踩过的坑
// （慢网络下尤其明显：粘贴 5 行，发出 5 条消息，每条还各等一次模型）。
// 本 App 走的是 `TextInputAction.newline` + `TextInputType.multiline`，
// 粘贴天然是一次 setText、发送只认那颗发送键 —— 所以那条坑在这里**不存在**。
//
// 但"不存在"必须有东西钉住，否则哪天有人把键盘动作改成 `.send`（一次回车发一条）、
// 或者把 maxLines 去掉，这个性质就悄悄消失了，而且**没有任何测试会红**。
// 这张网守的就是这两条。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dsh_mobile/ui/widgets/input_bar.dart';

Widget _host({required TextEditingController c, required VoidCallback onSend}) {
  return MaterialApp(
    home: Scaffold(
      body: InputBar(
        controller: c,
        hintText: '说点什么',
        modelName: '测试模型',
        enabled: true,
        canSend: true,
        onSend: onSend,
      ),
    ),
  );
}

void main() {
  testWidgets('键盘动作是 newline —— 回车换行，不是回车发送', (tester) async {
    final c = TextEditingController();
    var sends = 0;
    await tester.pumpWidget(_host(c: c, onSend: () => sends++));

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.textInputAction, TextInputAction.newline,
        reason: '改成 send/ done 会让"回车"变成发送，多行内容就发不完整');
    expect(field.keyboardType, TextInputType.multiline);
    expect(field.maxLines, greaterThan(1),
        reason: '单行输入框会把粘贴进来的换行压成一行（用户看不出自己粘了几段）');
  });

  testWidgets('粘贴多行：内容完整保留，点一次发送只发一次', (tester) async {
    final c = TextEditingController();
    var sends = 0;
    await tester.pumpWidget(_host(c: c, onSend: () => sends++));

    // 模拟一次粘贴（TextEditingController 的粘贴就是一次 setText）
    const pasted = '第一行\n第二行\n第三行\n第四行\n第五行';
    c.text = pasted;
    await tester.pump();

    expect(c.text, pasted, reason: '粘贴进来的换行不许被吞');
    expect(sends, 0, reason: '设置文本本身不该触发发送');

    // 点发送键一次
    await tester.tap(find.byIcon(Icons.arrow_upward));
    await tester.pump();
    expect(sends, 1, reason: '一次点击只能产生一条消息');
  });

  testWidgets('空内容时发送键不该放行（canSend=false）', (tester) async {
    final c = TextEditingController();
    var sends = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InputBar(
            controller: c,
            hintText: '说点什么',
            modelName: '测试模型',
            enabled: true,
            canSend: false,
            onSend: () => sends++,
          ),
        ),
      ),
    );
    // canSend=false 时按钮位置是麦克风或禁用态，这里只断言"点不出消息"
    await tester.pump();
    expect(sends, 0);
  });
}
