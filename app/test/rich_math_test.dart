/// 公式渲染（0.90 新增）的测试。
///
/// ## 为什么值得测
///
/// 对照社区（OpenCode Mobile 0.4.35 专门修了 "operator formulas typeset
/// instead of falling back to source"），本 App 之前把 `$...$` / `$$...$$`
/// 当纯文本显示 —— 用户看到的是一串 `\frac{a}{b}` 源码。
///
/// 这一层是**纯函数**（解析 + 转换），恰好能在没有真机的情况下验死：
///   ① 解析：块级/行内识别、未闭合不吞内容、三道保险别把价格当公式；
///   ② 转换：认得出的换、认不出的**原样保留**（宁可显示源码也不吞）；
///   ③ 渲染：可读文本画出来、原文留在下面。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';
import 'package:dsh_mobile/ui/widgets/rich_assistant_body.dart';
import 'package:dsh_mobile/ui/widgets/rich_segments.dart';

void main() {
  group('解析：公式块 \$\$ ... \$\$', () {
    test('单行块 → RichMathSegment，前后文本各成一段', () {
      final segs = parseRichSegments('质能方程：\n\$\$ E = mc^2 \$\$\n完了');
      final math = segs.whereType<RichMathSegment>().toList();
      expect(math, hasLength(1));
      expect(math.single.latex, 'E = mc^2');
      // 前后文本没被吞
      expect(segs.whereType<RichTextSegment>().map((s) => s.raw).join('|'),
          contains('质能方程'));
      expect(segs.whereType<RichTextSegment>().map((s) => s.raw).join('|'),
          contains('完了'));
    });

    test('多行块：中间的换行保留', () {
      final segs = parseRichSegments('\$\$\n\\sum_{i=1}^{n} i\n= \\frac{n(n+1)}{2}\n\$\$');
      final math = segs.whereType<RichMathSegment>().toList();
      expect(math, hasLength(1));
      expect(math.single.latex, contains('\\sum_{i=1}^{n} i'));
      expect(math.single.latex, contains('\\frac{n(n+1)}{2}'));
    });

    test('⚠️ 没闭合的 \$\$ 整块按文本显示（不吞内容）', () {
      const raw = '\$\$\n\\alpha + \\beta\n后面还有话';
      final segs = parseRichSegments(raw);
      expect(segs.whereType<RichMathSegment>(), isEmpty);
      expect(segs.whereType<RichTextSegment>().map((s) => s.raw).join('\n'),
          contains('\\alpha + \\beta'));
      expect(segs.whereType<RichTextSegment>().map((s) => s.raw).join('\n'),
          contains('后面还有话'));
    });

    test('空公式 \$\$\$\$ 不算公式', () {
      final segs = parseRichSegments('\$\$\$\$');
      expect(segs.whereType<RichMathSegment>(), isEmpty);
    });

    test('含公式的正文 hasRichContent = true（关掉行数折叠）', () {
      expect(hasRichContent(parseRichSegments('\$\$ a \$\$')), isTrue);
      expect(hasRichContent(parseRichSegments('普通一句话')), isFalse);
    });
  });

  group('解析：行内公式 \$...\$ 的三道保险', () {
    test('有 LaTeX 特征的行内公式被就地转换', () {
      final segs = parseRichSegments(r'勾股定理 $a^2 + b^2 = c^2$ 成立');
      expect(segs, hasLength(1));
      final raw = (segs.single as RichTextSegment).raw;
      expect(raw, contains('²'), reason: 'a^2 要变成上标 ²');
      expect(raw, isNot(contains(r'$')), reason: r'转换后不该再有 $ 包着');
      expect(raw, contains('成立'));
    });

    test('⚠️ 没有 LaTeX 特征的 \$...\$ 不碰（价格标签 \$100\$ 原样留着）', () {
      final segs = parseRichSegments('这个 \$100\$ 那个 \$200\$');
      final raw = (segs.single as RichTextSegment).raw;
      expect(raw, contains(r'$100$'));
      expect(raw, contains(r'$200$'));
    });

    test(r'⚠️ 含中文的不碰（"$x 中文 $" 不是公式）', () {
      const line = r'单价 $x 元$ 一个';
      expect(replaceInlineMath(line), line);
    });

    test('不成对的 \$ 不碰', () {
      const line = '价格 \$5 起';
      expect(replaceInlineMath(line), line);
    });
  });

  group('转换：认得出的换，认不出的原样留', () {
    test('分数 \\frac{a}{b} → a/b（含嵌套）', () {
      expect(latexToText(r'\frac{a}{b}'), 'a/b');
      expect(latexToText(r'\frac{1}{2} x'), '1/2 x');
      expect(latexToText(r'\frac{\frac{a}{b}}{c}'), 'a/b/c');
    });

    test('根号与平方', () {
      expect(latexToText(r'\sqrt{x}'), '√(x)');
      expect(latexToText('x^{2}'), 'x²');
      expect(latexToText('x^2'), 'x²');
      expect(latexToText('n_{i}'), 'nᵢ');
    });

    test('希腊字母与运算符', () {
      expect(latexToText(r'\alpha + \beta'), 'α + β');
      expect(latexToText(r'\Sigma x_i'), 'Σ xᵢ');
      expect(latexToText(r'a \times b \div c'), 'a × b ÷ c');
      expect(latexToText(r'x \leq y \neq z'), 'x ≤ y ≠ z');
      expect(latexToText(r'\sum_{i=1}^{n} i'), '∑ᵢ₌₁ⁿ i');
    });

    test('求和/积分/集合/箭头', () {
      expect(latexToText(r'\int_0^1 f(x) dx'), '∫₀¹ f(x) dx');
      expect(latexToText(r'A \cup B \cap C'), 'A ∪ B ∩ C');
      expect(latexToText(r'x \rightarrow y'), 'x → y');
      expect(latexToText(r'\infty'), '∞');
    });

    test('常用函数名去掉命令斜杠', () {
      expect(latexToText(r'\log x + \ln y'), 'log x + ln y');
    });

    test('⚠️ 认不出的命令**原样保留**（不吞内容）', () {
      expect(latexToText(r'\mathbb{R}'), contains(r'\mathbb'));
      expect(latexToText(r'\unknowncmd'), r'\unknowncmd');
    });

    test('上下标映射不全时退回 ^(…) 形式，不硬凑', () {
      // 'q' 没有下标字符 → 退回 _(...) 而不是丢掉
      expect(latexToText('x_{q}'), 'x_(q)');
      expect(latexToText('x^{Q}'), 'x^(Q)');
    });

    test('\\left \\right 与环境标记被去掉', () {
      expect(latexToText(r'\left( x + 1 \right)'), '( x + 1 )');
      expect(latexToText(r'\begin{aligned} a \\ b \end{aligned}'),
          isNot(contains('begin')));
    });

    test('空输入返回空，不抛', () {
      expect(latexToText(''), '');
      expect(latexToText('   '), '');
    });
  });

  group('渲染', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    testWidgets('块级公式画出可读文本，原文留在下面', (tester) async {
      DshColors.applySkin(DshPalettes.dark);
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RichAssistantBody(
            text: r'$$ \frac{a}{b} $$',
            style: const TextStyle(fontSize: 14),
          ),
        ),
      ));

      expect(find.text('a/b'), findsOneWidget, reason: '可读文本要画出来');
      expect(find.text(r'\frac{a}{b}'), findsOneWidget, reason: '原文要留一行');
      expect(tester.takeException(), isNull);
    });

    testWidgets('行内公式走快路径也要转换（不能退回原始源码）',
        (tester) async {
      DshColors.applySkin(DshPalettes.dark);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RichAssistantBody(
            text: r'结果是 $x^{2}$ 对吧',
            style: const TextStyle(fontSize: 14),
          ),
        ),
      ));

      final text = tester.widget<Text>(find.byType(Text));
      expect(text.data, contains('x²'));
      expect(text.data, isNot(contains(r'$x^{2}$')));
      expect(tester.takeException(), isNull);
    });

    testWidgets('没有公式时渲染结果与原来完全一致（不加任何容器）',
        (tester) async {
      DshColors.applySkin(DshPalettes.dark);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: RichAssistantBody(
            text: '一句普通的话',
            style: const TextStyle(fontSize: 14),
          ),
        ),
      ));
      // 快路径：直接就是那个 Text，没有 Container/Column 包装
      expect(find.byType(Text), findsOneWidget);
      expect(find.byType(Container), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
