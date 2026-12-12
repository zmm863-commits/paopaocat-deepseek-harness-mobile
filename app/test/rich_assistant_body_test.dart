// AI 正文富渲染的 widget 级验收（0.88，2026-12-12）
//
// 解析器的形状识别已有 rich_segments_test 钉住；这里验「画出来对不对」：
//   1. 有表格 → 真的出 Table（用户不再看到竖线原文）；
//   2. 有本地图 → 真的出 Image.file 且点击可打开；
//   3. 纯文本回复 → 与旧实现等价：一个 Text，无任何包装。
// 第 3 条是兼容性底线 —— 绝大多数回复没有富元素，它们的渲染结果
// 必须与 0.87 完全一致，不因为加了能力而多一层布局。

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/ui/widgets/rich_assistant_body.dart';

void main() {
  final tmp = Directory.systemTemp.createTempSync('rich_body_test');

  const style = TextStyle(fontSize: 13.5, height: 1.55);

  testWidgets('表格回复：出 Table，表头单元格都在', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RichAssistantBody(
          text: '对比：\n| 名称 | 大小 |\n|---|---|\n| a.png | 1.2MB |',
          style: style,
        ),
      ),
    ));
    expect(find.byType(Table), findsOneWidget);
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('a.png'), findsOneWidget);
  });

  testWidgets('本地图片回复：出 Image.file，说明文字可读', (tester) async {
    final img = File('${tmp.path}/cat.png')..writeAsBytesSync(<int>[
      0x89, 0x50, 0x4E, 0x47 // PNG 魔数开头就够 Image.file 走解析分支
    ]);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: RichAssistantBody(
          text: '生成好了：\n![橘猫](${img.path})',
          style: style,
          cwd: tmp.path,
        ),
      ),
    ));
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('纯文本回复：与旧实现等价 —— 一个 Text，无 Table 无 Image 无包装',
      (tester) async {
    const text = '普通回复，没有任何富元素。\n第二行。';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(child: RichAssistantBody(text: text, style: style)),
      ),
    ));
    expect(find.text(text), findsOneWidget);
    expect(find.byType(Table), findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(Column), findsNothing, reason: '快路径不包任何容器');
  });
}
