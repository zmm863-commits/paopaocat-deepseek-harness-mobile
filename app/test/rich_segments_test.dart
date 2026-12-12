// 「AI 回正富元素」解析器的性质网（0.88，2026-12-12）
//
// 为什么必须有这张网：解析器从**自由文本**里认形状，是最容易
// "看起来对、实际吞内容"的代码。所以这里既有"该认出来的"，
// 也有一堆**必须认不出**的反面例子 —— 吞一个字比不渲染更糟。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/ui/widgets/rich_segments.dart';

void main() {
  final tmp = Directory.systemTemp.createTempSync('rich_test');

  test('标准表格：表头 + 分隔行 + 数据行 → RichTableSegment', () {
    const text = '对比：\n'
        '| 名称 | 大小 | 状态 |\n'
        '|---|---|---|\n'
        '| a.png | 1.2MB | 好 |\n'
        '| b.png | 0.4MB | 一般 |\n';
    final segs = parseRichSegments(text);
    expect(segs, hasLength(2));
    expect(segs.first, isA<RichTextSegment>());
    final t = segs.last as RichTableSegment;
    expect(t.header, ['名称', '大小', '状态']);
    expect(t.rows, hasLength(2));
    expect(t.rows[0], ['a.png', '1.2MB', '好']);
  });

  test('表头有文字才认表格；纯分隔行开头不当表格', () {
    const text = '| --- | --- |\n| a | b |\n';
    final segs = parseRichSegments(text);
    // 第一行是分隔行、没有表头 —— 整块按原文处理，不吞。
    expect(segs.whereType<RichTableSegment>(), isEmpty);
    expect((segs.first as RichTextSegment).raw, contains('| --- |'));
  });

  test('数据行列数不齐：多截少补，不丢行', () {
    const text = '| A | B | C |\n|---|---|---|\n| 只有一格 |\n| 1 | 2 | 3 | 4 |\n';
    final t = parseRichSegments(text).whereType<RichTableSegment>().first;
    expect(t.rows[0], ['只有一格', '', ''], reason: '缺的补空');
    expect(t.rows[1], ['1', '2', '3'], reason: '多的截断到表头列数');
  });

  test('本地存在且是图片 → RichImageSegment（路径解析成绝对）', () {
    final img = File('${tmp.path}/cat.png')..writeAsStringSync('x');
    final text = '结果图：\n![橘猫](${img.path})\n后面还有字。';
    final segs = parseRichSegments(text, cwd: tmp.path);
    final imgs = segs.whereType<RichImageSegment>().toList();
    expect(imgs, hasLength(1));
    expect(imgs.first.alt, '橘猫');
    expect(imgs.first.path, img.absolute.path);
  });

  test('相对路径按 cwd 解析；文件不存在 → 保持原文', () {
    final img = File('${tmp.path}/ok.jpg')..writeAsStringSync('x');
    final text = '![好](${img.path})\n![不存在](media/image/nope.png)';
    final segs = parseRichSegments(text, cwd: tmp.path);
    expect(segs.whereType<RichImageSegment>(), hasLength(1));
    // 不存在的那条保持原文 —— 内容不被吞
    final raw = (segs.last as RichTextSegment).raw;
    expect(raw, contains('![不存在](media/image/nope.png)'));
  });

  test('http(s) 图片不渲染（流量/隐私），保持原文', () {
    const text = '![远程](https://example.com/a.png)';
    expect(parseRichSegments(text).whereType<RichImageSegment>(), isEmpty);
  });

  test('混在长句里的图片语法不认（只有整行是引用才认）', () async {
    // 文件确实存在 —— 证明"不认"的原因是行的形状，不是文件不在。
    final img = File('${tmp.path}/in.png')..writeAsStringSync('x');
    final text = '我刚才存了一张 ![猫](${img.path}) 你看看。';
    expect(parseRichSegments(text, cwd: tmp.path).whereType<RichImageSegment>(),
        isEmpty);
  });

  test('file:// 前缀与尖括号包裹都能剥掉；非图片扩展名不认', () {
    final img = File('${tmp.path}/dot.webp')..writeAsStringSync('x');
    final text = '![x](<file://${img.path}>)';
    expect(
        parseRichSegments(text).whereType<RichImageSegment>(), hasLength(1));
    final txt = File('${tmp.path}/note.txt')..writeAsStringSync('x');
    expect(parseRichSegments('![n](${txt.path})').whereType<RichImageSegment>(),
        isEmpty);
  });

  test('纯文本（无竖线无图）→ 单段原文，原样保留', () {
    const text = '第一行\n\n第三行，没有任何富元素。';
    final segs = parseRichSegments(text);
    expect(segs, hasLength(1));
    expect((segs.first as RichTextSegment).raw, text);
  });

  test('hasRichContent：有表格/图为真，纯文本为假', () {
    expect(
        hasRichContent(parseRichSegments('| a | b |\n|---|---|\n| 1 | 2 |')),
        isTrue);
    expect(hasRichContent(parseRichSegments('普通回复')), isFalse);
  });
}
