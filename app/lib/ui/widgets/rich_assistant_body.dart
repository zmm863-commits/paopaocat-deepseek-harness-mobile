// AI 回答正文的富元素渲染（0.88，2026-12-12）。
//
// 解析在 [parseRichSegments]（同目录 rich_segments.dart，纯函数、可单测）；
// 这里只负责**怎么画**：
//   - 纯文本段：与 0.87 之前的 Text 完全同款样式；
//   - 表格段：横向可滚的 Table（窄屏列多时必须能滚，压扁比滚动糟）；
//   - 图片段：圆角内联图，点击用 ArtifactOpener 打开（与产物卡同一条路，
//     不另造查看器）。
//
// 没有富元素的正文（绝大多数回复）**渲染结果与旧 Text 逐像素等价**：
// segments 只有一段 RichTextSegment 时直接走旧样式分支，不加任何包装。

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../data/artifact_opener.dart';
import '../../data/artifacts.dart';

import '../theme/dsh_tokens.dart';
import '../../i18n/dsh_i18n.dart';
import 'rich_segments.dart';
import '../pages/mermaid_page.dart';

/// AI 正文（非「选择文字」模式时使用）。
class RichAssistantBody extends StatelessWidget {
  const RichAssistantBody({
    super.key,
    required this.text,
    required this.style,
    this.cwd,
  });

  final String text;

  /// 正文样式（调用方传 0.87 之前那个 Text 的 style，这里逐段沿用）。
  final TextStyle style;

  /// 会话工作目录（解析图片相对路径、打开文件时用）。
  final String? cwd;

  @override
  Widget build(BuildContext context) {
    final segments = parseRichSegments(text, cwd: cwd);
    // 快路径：没有富元素 → 与旧实现完全一致的 Text（不包任何容器）。
    // 唯一的例外是**行内公式**：它在解析时已就地转成可读文本，
    // 这里必须用转换后的字符串，否则整段还是原始 LaTeX 源码。
    if (!hasRichContent(segments)) {
      return Text(replaceInlineMath(text), style: style);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (var i = 0; i < segments.length; i++)
          _segment(context, segments[i], i == 0),
      ],
    );
  }

  Widget _segment(BuildContext context, RichSegment s, bool first) {
    final top = first ? 0.0 : 8.0;
    return switch (s) {
      RichTextSegment(:final raw) => Padding(
          padding: EdgeInsets.only(top: top),
          child: Text(raw, style: style),
        ),
      RichTableSegment(:final header, :final rows) => Padding(
          padding: EdgeInsets.only(top: top),
          child: _TableCard(header: header, rows: rows),
        ),
      RichImageSegment(:final alt, :final path) => Padding(
          padding: EdgeInsets.only(top: top),
          child: _InlineImage(alt: alt, path: path, cwd: cwd),
        ),
      // 0.89（D1）：mermaid 图表 —— 一张可点的卡，点开全屏渲染。
      RichMermaidSegment(:final code) => Padding(
          padding: EdgeInsets.only(top: top),
          child: _MermaidCard(code: code),
        ),
      // 0.90：公式 —— 直接画可读文本，底下留一行原文（可长按复制）。
      RichMathSegment(:final latex) => Padding(
          padding: EdgeInsets.only(top: top),
          child: _MathBox(latex: latex),
        ),
    };
  }
}

/// 公式框（0.90）：上面是转好的可读文本，下面一行原文（长按可复制）。
///
/// 为什么留原文：[latexToText] 是保守映射，认不出的命令会原样留在可读文本里；
/// 看不懂时用户至少能拿到完整 LaTeX 自己去别处渲染。
class _MathBox extends StatelessWidget {
  const _MathBox({required this.latex});

  final String latex;

  @override
  Widget build(BuildContext context) {
    final text = latexToText(latex);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
        border: Border.all(color: DshColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            text,
            style: TextStyle(
                color: DshColors.text,
                fontSize: 15,
                height: 1.6,
                fontFamily: 'monospace'),
          ),
          if (text != latex) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              latex,
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.4),
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
    );
  }
}

/// mermaid 图表卡（0.89，D1）：只放一个入口，真正的渲染在 [MermaidPage]。
///
/// 为什么不内联：一条会话里可能有多张图，每张都起一个 WebView 太重。
class _MermaidCard extends StatelessWidget {
  const _MermaidCard({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final lines = code.split('\n').length;
    return Material(
      color: DshColors.surface,
      borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
      child: InkWell(
        borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute<void>(
                builder: (_) => MermaidPage(code: code)),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: <Widget>[
              Icon(Icons.account_tree_outlined,
                  size: 18, color: DshColors.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(context.tr('Mermaid 图表'),
                        style: TextStyle(
                            color: DshColors.text,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500)),
                    const SizedBox(height: 2),
                    Text('$lines 行 · 点开查看',
                        style: TextStyle(
                            color: DshColors.textDim, fontSize: 11)),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 18, color: DshColors.textFaint),
            ],
          ),
        ),
      ),
    );
  }
}

/// 表格卡片：横向可滚 + 表头加粗 + 细分隔线。
///
/// 不做斑马纹/大圆角 —— 会话流里表格是内容的一部分，视觉重量必须
/// 低于正文卡片本身（0.87 设计稿的纪律）。
class _TableCard extends StatelessWidget {
  const _TableCard({required this.header, required this.rows});

  final List<String> header;
  final List<List<String>> rows;

  @override
  Widget build(BuildContext context) {
    final headStyle = styleOf(context)
        .copyWith(fontWeight: FontWeight.w600, fontSize: 12);
    final cellStyle = styleOf(context).copyWith(fontSize: 12, height: 1.4);

    Widget cell(String v, TextStyle s, {EdgeInsets? pad}) => Padding(
          padding: pad ??
              const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          child: Text(v, style: s),
        );

    return Container(
      // ignore: prefer_const_constructors —— DshColors 是运行时变量（换肤）
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
        border: Border.all(color: DshColors.line, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        // ⚠️ 真机踩坑（2026-12-12，0.88 出包后实测）：这里原本是裸 Table。
        // 横向 SingleChildScrollView 给 Table 的是**无限宽**约束，而 Table 默认
        // 列宽是 FlexColumnWidth(flex:1) —— 无限宽下按 flex 分配得到的就是
        // **每列 0 宽**：文字全部不可见，但行高照撑（真机表现是一张
        // 1823px 高的空白卡片）。修法两条一起：① 每列改 IntrinsicColumnWidth
        // 让内容决定宽度；② 给 Table 一个不小于屏幕可用宽度的下限，
        // 让列少时也能铺满、列多时靠横向滚动。
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: MediaQuery.sizeOf(context).width - 2 * DshMetrics.pagePad,
          ),
          child: Table(
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            columnWidths: <int, TableColumnWidth>{
              for (var i = 0; i < header.length; i++)
                i: const IntrinsicColumnWidth(),
            },
            border: TableBorder(
              horizontalInside: BorderSide(color: DshColors.line, width: 0.6),
              verticalInside: BorderSide(color: DshColors.line, width: 0.6),
            ),
            children: <TableRow>[
              TableRow(
                decoration: BoxDecoration(color: DshColors.surfaceHigh),
                children: <Widget>[
                  for (final h in header) cell(h, headStyle),
                ],
              ),
              for (final r in rows)
                TableRow(
                  children: <Widget>[
                    for (final c in r) cell(c, cellStyle),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  TextStyle styleOf(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
}

/// 内联图片：圆角、限高（别让一张竖图把整屏顶飞），点击打开文件预览。
class _InlineImage extends StatelessWidget {
  const _InlineImage({required this.alt, required this.path, this.cwd});

  final String alt;
  final String path;
  final String? cwd;

  @override
  Widget build(BuildContext context) {
    final f = File(path);
    final ext = path.contains('.')
        ? path.substring(path.lastIndexOf('.') + 1).toLowerCase()
        : 'png';
    final stem = path.contains('/')
        ? path.substring(path.lastIndexOf('/') + 1)
        : path;

    return Semantics(
      button: true,
      label: alt.isEmpty ? context.runtimeType.toString() : alt,
      child: InkWell(
        borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
        onTap: () => ArtifactOpener.open(
          context,
          Artifact(
            // name 不含扩展名、extension 小写不含点 —— 按 Artifact 的约定拆开。
            name: stem.contains('.') ? stem.substring(0, stem.lastIndexOf('.')) : stem,
            extension: ext,
            path: path,
          ),
          cwd: cwd,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
          child: Image.file(
            f,
            fit: BoxFit.contain,
            width: double.infinity,
            // 限高：横图竖图都不许把整条消息撑出屏；宽度占满即可读。
            height: 240,
            errorBuilder: (_, __, ___) => Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              color: DshColors.surface,
              child: Text(
                alt.isEmpty ? path : '$alt（图片加载失败）',
                style: TextStyle(color: DshColors.textFaint, fontSize: 11),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
