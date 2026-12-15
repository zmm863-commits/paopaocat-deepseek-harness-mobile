// AI 回答正文的「富元素」解析器（0.88，2026-12-12）
//
// ## 为什么需要它
//
// 0.87 之前 AI 回答整段按纯文本渲染 —— 模型写对比表格时用户看到的是
// 竖线和横线；模型引用自己刚生成的图片（`![说明](media/image/xxx.png)`）
// 时用户看到一行叹号原文。对照社区（cl0udly 已把 charts and pictures
// 渲进回复），这两类是会话流最常见的「可渲染却被当纯文本」的内容。
//
// ## 纪律（与 0.87 通知那条相同）
//
// **零新依赖**：不引 markdown 渲染包。只做两种**保守识别**：
//   1. 标准形状的 Markdown 表格（表头 + 分隔行 + 数据行）；
//   2. 指向**本机已存在文件**的图片引用。
// 认不出的内容一律按原文本原样显示 —— 宁可不渲染，也不吞内容。
//
// ## 为什么不连 http(s) 图片一起渲染
//
// 会话里模型引用的图片几乎都是它自己刚写出来的本地文件；远程图片
// 涉及流量与隐私（发出去的请求会暴露 IP），且真机上弱网时一张挂掉的
// 图比一行原文更糟。所以只渲染本地文件，远程引用保持原文。

import 'dart:io';

/// 一段解析产物。
sealed class RichSegment {
  const RichSegment();
}

/// 纯文本段（保持原文，包括换行）。
class RichTextSegment extends RichSegment {
  const RichTextSegment(this.raw);
  final String raw;
}

/// 表格段：表头 + 数据行（单元格已 strip）。
class RichTableSegment extends RichSegment {
  const RichTableSegment({required this.header, required this.rows});
  final List<String> header;
  final List<List<String>> rows;
}

/// 图片段：[path] 已核实存在的**绝对路径**；[alt] 是模型给的说明文字。
class RichImageSegment extends RichSegment {
  const RichImageSegment({required this.alt, required this.path});
  final String alt;
  final String path;
}

/// 0.89（D1）：mermaid 图表段。`code` 是围栏里的源码（原样，可复制）。
class RichMermaidSegment extends RichSegment {
  const RichMermaidSegment(this.code);
  final String code;
}

final RegExp _imagePattern = RegExp(r'!\[([^\]]*)\]\(([^)]+)\)');

/// 单行是否是表格分隔行：单元格全是 `---` / `:---` / `---:` / `:---:`。
bool _isTableDivider(String line) {
  final cells = _splitCells(line);
  if (cells.isEmpty) return false;
  return cells.every((c) =>
      RegExp(r'^:?-{3,}:?$').hasMatch(c.trim()) && c.trim().isNotEmpty);
}

/// 按竖线切单元格，去掉行首/行尾竖线造成的空段。
List<String> _splitCells(String line) {
  var l = line.trim();
  if (l.startsWith('|')) l = l.substring(1);
  if (l.endsWith('|')) l = l.substring(0, l.length - 1);
  return l.split('|').map((c) => c.trim()).toList();
}

/// 一行是否可能属于表格（含竖线且非空、非图片行）。
bool _looksLikeTableRow(String line) {
  final t = line.trim();
  if (t.isEmpty || t.startsWith('![')) return false;
  return t.contains('|');
}

/// 图片引用行（**单行整行**就是一条图片引用才认；混在长句里不认，
/// 避免把正文里的例子当真图渲染）。
({String alt, String path})? _matchWholeLineImage(String line) {
  final t = line.trim();
  final m = _imagePattern.firstMatch(t);
  if (m == null) return null;
  // 整行必须就是这一条引用（前后无别的字）。
  if (m.end != t.length || m.start != 0) return null;
  return (alt: m.group(1) ?? '', path: (m.group(2) ?? '').trim());
}

bool _isImagePath(String path) {
  final p = path.toLowerCase();
  return p.endsWith('.png') ||
      p.endsWith('.jpg') ||
      p.endsWith('.jpeg') ||
      p.endsWith('.webp') ||
      p.endsWith('.gif');
}

/// 相对路径 → 相对 [cwd] 解析；绝对路径原样。返回「文件存在才有效」的路径。
String? _resolveLocalImage(String rawPath, String? cwd) {
  if (rawPath.isEmpty) return null;
  if (rawPath.startsWith('http://') || rawPath.startsWith('https://')) {
    return null; // 远程图不自动加载（流量/隐私；见文件头说明）
  }
  var path = rawPath;
  // Markdown 引用常带 <> 包裹或 file:// 前缀 —— 都剥掉再认。
  path = path.replaceAll('<', '').replaceAll('>', '');
  const filePrefix = 'file://';
  if (path.startsWith(filePrefix)) path = path.substring(filePrefix.length);
  if (!path.startsWith('/')) {
    if (cwd == null || cwd.isEmpty) return null;
    path = '$cwd/$path';
  }
  if (!_isImagePath(path)) return null;
  final f = File(path);
  if (!f.existsSync()) return null; // 不存在的文件当原文显示，不吞不猜
  return f.absolute.path;
}

/// 把 AI 回答正文切成富元素段。
///
/// 切完按顺序渲染即可；[cwd] 用于解析图片的相对路径（会话的工作目录）。
List<RichSegment> parseRichSegments(String text, {String? cwd}) {
  final lines = text.split('\n');
  final out = <RichSegment>[];
  final buffer = <String>[];

  void flushText() {
    if (buffer.isEmpty) return;
    // 去掉表格/图片块前后留下的空行尾巴（避免渲染出多余空隙），
    // 但段中间的空行原样保留。
    var b = buffer;
    while (b.isNotEmpty && b.first.trim().isEmpty) {
      b = b.sublist(1);
    }
    while (b.isNotEmpty && b.last.trim().isEmpty) {
      b = b.sublist(0, b.length - 1);
    }
    if (b.isNotEmpty) out.add(RichTextSegment(b.join('\n')));
    buffer.clear();
  }

  var i = 0;
  while (i < lines.length) {
    // ── 0.89（D1）：mermaid 图表（```mermaid 围栏）──
    if (lines[i].trim() == '```mermaid') {
      var j = i + 1;
      while (j < lines.length && lines[j].trim() != '```') {
        j++;
      }
      if (j < lines.length) {
        final code = lines.sublist(i + 1, j).join('\n').trim();
        if (code.isNotEmpty) {
          flushText();
          out.add(RichMermaidSegment(code));
          i = j + 1;
          continue;
        }
      }
      // 没找到闭合围栏 → 按文本显示（不吞内容）。
    }

    // ── 图片行 ──
    final img = _matchWholeLineImage(lines[i]);
    if (img != null) {
      final resolved = _resolveLocalImage(img.path, cwd);
      if (resolved != null) {
        flushText();
        out.add(RichImageSegment(alt: img.alt, path: resolved));
        i++;
        continue;
      }
      // 认不出/文件不在 → 原样当文本（落入下面的通用路径）。
    }

    // ── 表格块 ──
    if (_looksLikeTableRow(lines[i]) &&
        i + 1 < lines.length &&
        _isTableDivider(lines[i + 1])) {
      final header = _splitCells(lines[i]);
      if (header.any((c) => c.isNotEmpty)) {
        var j = i + 2;
        final rows = <List<String>>[];
        while (j < lines.length && _looksLikeTableRow(lines[j])) {
          final cells = _splitCells(lines[j]);
          // 列数以表头为准：多截少补（模型偶尔写出不齐的行）。
          if (cells.length > header.length) {
            rows.add(cells.sublist(0, header.length));
          } else {
            rows.add(<String>[
              ...cells,
              ...List<String>.filled(header.length - cells.length, ''),
            ]);
          }
          j++;
        }
        flushText();
        out.add(RichTableSegment(header: header, rows: rows));
        i = j;
        continue;
      }
    }

    // ── 普通文本行 ──
    buffer.add(lines[i]);
    i++;
  }
  flushText();
  return out;
}

/// 正文里是否含**可渲染**的富元素（表格 / 图片）。
/// 调用方据此决定要不要关掉 maxLines 折叠（表格被 8 行限制压扁必坏）。
bool hasRichContent(List<RichSegment> segments) =>
    segments.any((s) => s is! RichTextSegment);
