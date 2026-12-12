// 麦克风按钮的点击语义（2026-12-12）
//
// 用户实测原话：「右边有个麦克风的按钮，点击没有反应」。
// 根因：这个圆钮当时**只挂了 onLongPressStart/End**，没有任何 onTap ——
// 圆钮的视觉暗示是"点一下"，点它却什么都不发生。
// 这张网钉三件事：
//   1. 输入为空时出现麦克风（不是发送键）；
//   2. **点一下会回调**（开始识别）；
//   3. 识别中再点一下也会回调（停止），且语义标签跟着变。

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/ui/widgets/input_bar.dart';

Widget _host({
  required TextEditingController c,
  bool speechRunning = false,
  VoidCallback? onMicTap,
}) {
  return MaterialApp(
    home: Scaffold(
      body: InputBar(
        controller: c,
        hintText: '说点什么',
        modelName: '测试模型',
        enabled: true,
        canSend: false,
        voiceMode: true,
        speechRunning: speechRunning,
        onMicTap: onMicTap,
        onSend: () {},
      ),
    ),
  );
}

void main() {
  testWidgets('输入为空 → 出现麦克风；点一下真的回调（这是用户报的 bug）',
      (tester) async {
    final c = TextEditingController();
    var taps = 0;
    await tester.pumpWidget(_host(c: c, onMicTap: () => taps++));
    await tester.pump();

    expect(find.byIcon(Icons.mic_none), findsOneWidget);
    await tester.tap(find.byIcon(Icons.mic_none));
    await tester.pump();
    expect(taps, 1, reason: '点麦克风必须有反应 —— 用户报的就是这里点不动');
  });

  testWidgets('识别中：图标变实心、语义是「停止语音输入」、再点也回调', (tester) async {
    final c = TextEditingController();
    var taps = 0;
    await tester.pumpWidget(
        _host(c: c, speechRunning: true, onMicTap: () => taps++));
    await tester.pump();

    expect(find.byIcon(Icons.mic), findsOneWidget, reason: '录音中要能看出来');
    expect(find.bySemanticsLabel('停止语音输入'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.mic));
    await tester.pump();
    expect(taps, 1, reason: '录音中再点要能停止');
  });

  testWidgets('有文字时麦克风让位给发送键（发送入口不能丢）', (tester) async {
    final c = TextEditingController(text: '你好');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: InputBar(
          controller: c,
          hintText: '说点什么',
          modelName: '测试模型',
          enabled: true,
          canSend: true,
          voiceMode: true,
          onSend: () {},
        ),
      ),
    ));
    await tester.pump();
    expect(find.byIcon(Icons.mic_none), findsNothing);
    expect(find.byIcon(Icons.arrow_upward), findsOneWidget);
  });
}
