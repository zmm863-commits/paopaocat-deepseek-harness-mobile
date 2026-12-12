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

import 'package:material_ui/material_ui.dart';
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

  // ─────────────────────────────────────────────────────────────
  // 0.88（2026-12-12）：快速连续粘贴（对照 Claude Code v2.1.340 同类修复）
  //
  // 那边的坑：两次快速粘贴会丢文本。本 App 的粘贴是一次 setText，
  // 理论上"不存在"，但同 0.87 的纪律：性质必须有网钉住，否则哪天
  // 输入框换成带自定义缓冲/防抖的实现，这个性质就悄悄没了。
  // ─────────────────────────────────────────────────────────────
  group('快速连续粘贴（0.88）', () {
    testWidgets('两次背靠背粘贴：文本精确等于第二次的完整内容，全程零发送', (tester) async {
      final c = TextEditingController();
      var sends = 0;
      await tester.pumpWidget(_host(c: c, onSend: () => sends++));

      const first = '第一次粘贴：要一段比较长的内容\n让覆盖更接近真实场景';
      const second = '第二次粘贴：内容更长一些\n第二行\n第三行也换行\n第四行是结尾';
      c.text = first;
      // 不 pump —— 模拟"背靠背"，两次粘贴之间连一帧都没过
      c.text = second;
      await tester.pump();

      expect(c.text, second,
          reason: '第二次粘贴必须完整生效：不残留第一次、不丢第二次的任何一段');
      expect(sends, 0, reason: '粘贴本身永远不触发发送');
    });

    testWidgets('两次粘贴夹一帧：帧间隙不吞内容', (tester) async {
      final c = TextEditingController();
      var sends = 0;
      await tester.pumpWidget(_host(c: c, onSend: () => sends++));

      c.text = '第一贴';
      await tester.pump(); // 快速操作之间恰好过一帧
      c.text = '第二贴\n带换行';
      await tester.pump();

      expect(c.text, '第二贴\n带换行',
          reason: '中间帧渲染不许把后一次粘贴的内容吞掉');
      expect(sends, 0);
    });

    testWidgets('连粘两次后立刻点发送：发出的是最后粘贴的完整内容', (tester) async {
      final c = TextEditingController();
      String? sent;
      int sends = 0;
      await tester.pumpWidget(_host(
        c: c,
        onSend: () {
          sends++;
          sent = c.text;
        },
      ));

      c.text = '要被覆盖的第一份';
      c.text = '最终内容：一\n二\n三';
      await tester.pump();
      await tester.tap(find.byIcon(Icons.arrow_upward));
      await tester.pump();

      expect(sends, 1);
      expect(sent, '最终内容：一\n二\n三',
          reason: '发出去的必须是最后一次粘贴的全文，不是中间态');
    });
  });
}
