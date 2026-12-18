/// diff 卡片渲染（`card_renderer.dart` 的 `CardFieldKind.diff`）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 0.89 加了「unified diff 直接画在工具卡里」这条能力，但**没有断言级测试**。
/// 它的规矩全写在 `_diffBox` 的注释里：
///   * `+` 行绿、`-` 行红、`@@` 分节用强调色；
///   * **`+++` / `---` 文件头不许被算成增删**（否则统计行永远虚高）；
///   * 认不出的行**原样显示**成上下文行（宁可少上色，不可吞行）；
///   * 空行也要占住一行（渲染成一个空格），否则 diff 的行对不齐。
///
/// 统计行 `+N 行  -M 行` 是用户核对改动量的第一眼，虚高/漏算都算 bug，
/// 所以这里把计数与着色一起钉死。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/ui/cards/card_renderer.dart';
import 'package:dsh_mobile/ui/cards/card_schema.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
  });

  /// 造一张只带 diff 字段的卡片并渲染。
  Future<void> pumpDiff(WidgetTester tester, String diff) async {
    final spec = CardSpec(
      type: 'tool',
      title: '改文件',
      fields: <CardField>[
        CardField(value: diff, kind: CardFieldKind.diff),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: Scaffold(
        body: SingleChildScrollView(child: CardRenderer(spec: spec)),
      ),
    ));
    await tester.pump();
  }

  /// 某一行文字外面那几层 Container 的底色（最里层在前）。
  List<Color?> containerColors(WidgetTester tester, String line) {
    final ancestors = find
        .ancestor(of: find.text(line), matching: find.byType(Container))
        .evaluate()
        .toList();
    return [
      for (final e in ancestors)
        (e.widget as Container).color,
    ];
  }

  group('统计行', () {
    testWidgets('+2 -1：统计行如实报数（含文件头行的排除）', (tester) async {
      await pumpDiff(tester, '''
--- a/x.txt
+++ b/x.txt
@@ -1,3 +1,4 @@
 keep
-old line
+new line 1
+new line 2
''');
      expect(find.text('+2 行  -1 行'), findsOneWidget,
          reason: '文件头 +++ / --- 不算增删，只算正文里的 +2 -1');
    });

    testWidgets('只有上下文行 → +0 行 -0 行（不编数字）', (tester) async {
      await pumpDiff(tester, '@@ -1,2 +1,2 @@\njust context\nmore context');
      expect(find.text('+0 行  -0 行'), findsOneWidget);
    });

    testWidgets('纯文件头（没有正文改动）也不许被算成 +1 -1', (tester) async {
      await pumpDiff(tester, '--- a/x\n+++ b/x');
      expect(find.text('+0 行  -0 行'), findsOneWidget,
          reason: '`+++` / `---` 是文件头，不是改动');
    });
  });

  group('着色', () {
    testWidgets('+ 行绿、- 行红、@@ 用强调色、上下文行不上色', (tester) async {
      const diff = '''
@@ -1,3 +1,3 @@
 keep this
-gone
+added
''';
      await pumpDiff(tester, diff);

      // + 行：绿（ok 色 12% 透明度）
      final plus = containerColors(tester, '+added');
      expect(plus, contains(DshColors.ok.withValues(alpha: 0.12)));

      // - 行：红
      final minus = containerColors(tester, '-gone');
      expect(minus, contains(DshColors.err.withValues(alpha: 0.12)));

      // 上下文行：没有任何底色（不能被误染成增/删）
      final ctx = containerColors(tester, 'keep this');
      expect(ctx, isNot(contains(DshColors.ok.withValues(alpha: 0.12))),
          reason: '上下文行不许被染绿');
      expect(ctx, isNot(contains(DshColors.err.withValues(alpha: 0.12))),
          reason: '认不出/上下文行要原样显示，不许上色');

      // @@ 行：文字用强调色（找它自己的 Text 样式）
      final hunk = tester.widget<Text>(find.text('@@ -1,3 +1,3 @@'));
      expect(hunk.style?.color, DshColors.accent);
    });

    testWidgets('空行也占一行（渲染成一个空格，否则行对不齐）', (tester) async {
      await pumpDiff(tester, '+a\n\n-b');
      // 空行的 Text 内容是 ' '（不是空串 —— 空串的 Text 高度为 0）
      final empties = tester
          .widgetList<Text>(find.byType(Text))
          .where((t) => t.data == ' ')
          .length;
      expect(empties, greaterThanOrEqualTo(1),
          reason: '空行要占住一行，diff 才对得齐');
      expect(tester.takeException(), isNull);
    });

    testWidgets('认不出的行（没有 +/- 前缀）照常显示，一行都不吞', (tester) async {
      const diff = 'some random line\n另一行中文\n@@ hunk';
      await pumpDiff(tester, diff);
      expect(find.text('some random line'), findsOneWidget);
      expect(find.text('另一行中文'), findsOneWidget);
      expect(find.text('@@ hunk'), findsOneWidget);
    });
  });

  group('字段本身', () {
    testWidgets('diff 字段是空的 → 整项不画（不摆一个空框）', (tester) async {
      const spec = CardSpec(
        type: 'tool',
        title: '没改动',
        fields: <CardField>[
          CardField(value: '   ', kind: CardFieldKind.diff),
        ],
      );
      await tester.pumpWidget(MaterialApp(
        theme: buildDshTheme(),
        home: const Scaffold(body: CardRenderer(spec: spec)),
      ));
      await tester.pump();

      expect(find.textContaining('行'), findsNothing);
      expect(find.text('+0 行  -0 行'), findsNothing);
    });

    testWidgets('等宽字体渲染（diff 要按列对齐）', (tester) async {
      await pumpDiff(tester, '+x');
      final t = tester.widget<Text>(find.text('+x'));
      expect(t.style?.fontFamily, 'monospace');
      expect(t.style?.fontSize, 11.5);
    });
  });
}
