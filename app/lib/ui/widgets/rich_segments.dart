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

/// 公式段（0.90）：`latex` 是原文（可复制），[latexToText] 负责转成能读的文本。
///
/// 为什么做：模型写数学内容时 `$...$` / `$$...$$` 是常态，而渲染层只会表格、
/// 图片和 mermaid —— 用户看到的是一串 `\frac{a}{b}` 源码
/// （对照：OpenCode Mobile 0.4.35 修了 "operator formulas typeset instead of
/// falling back to source"）。
///
/// 仍然**零新依赖**（不引 KaTeX/数学渲染包）：只做保守的命令 → Unicode 映射，
/// 认不出的命令**原样保留**（宁可显示源码，也不吞内容）。
class RichMathSegment extends RichSegment {
  const RichMathSegment(this.latex);
  final String latex;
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

    // ── 0.90：公式块（$$ ... $$，单行或多行）──
    final mathBlock = _matchMathBlock(lines, i);
    if (mathBlock != null) {
      flushText();
      out.add(RichMathSegment(mathBlock.body));
      i = mathBlock.nextIndex;
      continue;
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

    // ── 普通文本行（行内公式 $...$ 就地转成可读文本）──
    buffer.add(replaceInlineMath(lines[i]));
    i++;
  }
  flushText();
  return out;
}

/// 匹配从 [start] 开始的 `$$ ... $$` 公式块；不是公式块返回 null。
///
/// 保守边界：块内容必须非空；没找到闭合的 `$$` **整块按文本显示**（不吞）。
({String body, int nextIndex})? _matchMathBlock(List<String> lines, int start) {
  final t = lines[start].trim();
  if (!t.startsWith(r'$$')) return null;

  // 单行：$$ E = mc^2 $$
  if (t.length > 4 && t.endsWith(r'$$')) {
    final body = t.substring(2, t.length - 2).trim();
    if (body.isEmpty) return null;
    return (body: body, nextIndex: start + 1);
  }
  if (t.length == 2 || t.substring(2).trim().isEmpty) {
    // 多行起始：本行只有 $$
    var j = start + 1;
    while (j < lines.length && !lines[j].trim().endsWith(r'$$')) {
      j++;
    }
    if (j >= lines.length) return null; // 没闭合 → 按文本
    final last = lines[j].trim();
    final tail = last.substring(0, last.length - 2);
    final body = <String>[...lines.sublist(start + 1, j), tail].join('\n').trim();
    if (body.isEmpty) return null;
    return (body: body, nextIndex: j + 1);
  }
  // 行首是 $$ 但同行后面还有内容又没闭合 → 不认（避免吃掉半行）
  return null;
}

/// 行内公式替换：`$...$` → 可读文本。
///
/// 三道保险（少一道就会把价格标签当公式）：
///   ① 内部必须有 LaTeX 特征字符（`\` `^` `_` `{`）—— `$100$` 因此不会被碰；
///   ② 内部不许出现中日韩字符；
///   ③ 长度 2~160，且成对。
/// 任何一条不满足就**原样保留**（含那两个 `$`）。
String replaceInlineMath(String line) {
  if (!line.contains(r'$')) return line;
  return line.replaceAllMapped(
    RegExp(r'\$([^$\n]+)\$'),
    (m) {
      final inner = m[1]!.trim();
      if (inner.length < 2 || inner.length > 160) return m[0]!;
      if (!RegExp(r'[\\^_{]').hasMatch(inner)) return m[0]!;
      if (RegExp(r'[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]').hasMatch(inner)) return m[0]!;
      return latexToText(inner);
    },
  );
}

/// LaTeX → 可读文本（**保守映射**：认得出的换，认不出的原样留着）。
///
/// 覆盖模型写公式时最常见的那批：分数、根号、上下标、希腊字母、运算符、
/// 关系符、集合/逻辑、求和积分、箭头、常用函数名。未知命令
/// （如 `\mathbb`）保持原样 —— 显示一串源码总好过把内容吞掉。
String latexToText(String src) {
  var s = src.trim();
  if (s.isEmpty) return s;

  // 环境标记与 \left \right（\left( → ( ）
  s = s.replaceAll(RegExp(r'\\(?:begin|end)\{[^}]*\}'), '');
  s = s.replaceAll(RegExp(r'\\(?:left|right)(?=[\(\)\[\]\|\.\,])'), '');

  // 空白与样式命令
  s = s.replaceAll(RegExp(r'\\[,;:!]\s*'), ' ');
  s = s.replaceAll(RegExp(r'\\(?:quad|qquad)\s*'), '  ');
  s = s.replaceAll(RegExp(r'\\(?:displaystyle|textstyle|limits|nolimits)\s*'), '');

  // \frac{a}{b} → a/b（多轮：先消内层再消外层）
  for (var k = 0; k < 8; k++) {
    final before = s;
    s = s.replaceAllMapped(
      RegExp(r'\\frac\{([^{}]*)\}\{([^{}]*)\}'),
      (m) => '${m[1]}/${m[2]}',
    );
    if (s == before) break;
  }

  // \sqrt{x} → √(x)
  s = s.replaceAllMapped(
      RegExp(r'\\sqrt\{([^{}]*)\}'), (m) => '√(${m[1]})');
  s = s.replaceAll(r'\sqrt', '√');

  // 命令 → Unicode（查不到的原样保留）
  s = s.replaceAllMapped(
      RegExp(r'\\([a-zA-Z]+)'),
      (m) => kLatexCommands[m[1] ?? ''] ?? (m[0] ?? ''));

  // 上下标：每个字符都映射得到才换成真正的上下标字符，否则退回 ^(…) 形式
  s = s.replaceAllMapped(
      RegExp(r'\^\{([^{}]*)\}'), (m) => _script(m[1]!, true));
  s = s.replaceAllMapped(
      RegExp(r'_\{([^{}]*)\}'), (m) => _script(m[1]!, false));
  // ⚠️ 单字符规则**不含括号**：_script 退回的 `_(i=1)` 形式里 `_(` 要留着，
  //    混进括号会被这里二次匹配成 `₍i=1)`（0.90 实测踩过）。
  s = s.replaceAllMapped(
      RegExp(r'\^([0-9a-zA-Z+\-])'), (m) => _script(m[1]!, true));
  s = s.replaceAllMapped(
      RegExp(r'_([0-9a-zA-Z+\-])'), (m) => _script(m[1]!, false));

  // 收尾：去掉分组花括号（内容已展开）
  s = s.replaceAll('{', '').replaceAll('}', '');
  return s.trim();
}

const String _kSuperDigits = '\u2070\u00b9\u00b2\u00b3\u2074\u2075\u2076\u2077\u2078\u2079';
const String _kSuperSigns = '\u207a\u207b\u207d\u207e';
const String _kSubDigits = '\u2080\u2081\u2082\u2083\u2084\u2085\u2086\u2087\u2088\u2089';
const String _kSubSigns = '\u208a\u208b\u208c\u208d\u208e';
const String _kSubLetters = '\u2090\u2091\u2095\u1d62\u2c7c\u2096\u2097\u2098\u2099\u209a\u1d63\u209b\u209c\u1d64\u1d65\u2093';

/// 把 [v] 转成上标/下标字符串；有一个字符映射不到就整体退回 `^(v)` 形式。
String _script(String v, bool superScript) {
  if (v.isEmpty) return '';
  final out = StringBuffer();
  for (final ch in v.split('')) {
    final mapped = superScript ? _superOf(ch) : _subOf(ch);
    if (mapped == null) return superScript ? '^($v)' : '_($v)';
    out.write(mapped);
  }
  return out.toString();
}

String? _superOf(String ch) {
  if (ch.compareTo('0') >= 0 && ch.compareTo('9') <= 0) {
    return _kSuperDigits[ch.codeUnitAt(0) - 48];
  }
  const signs = '+-()';
  final si = signs.indexOf(ch);
  if (si >= 0) return _kSuperSigns[si];
  const letters = <String, String>{
    'n': '\u207f', 'i': '\u2071', 'x': '\u02e3', 'm': '\u1d50', 'l': '\u02e1',
  };
  return letters[ch];
}

String? _subOf(String ch) {
  if (ch.compareTo('0') >= 0 && ch.compareTo('9') <= 0) {
    return _kSubDigits[ch.codeUnitAt(0) - 48];
  }
  const signs = '+-=()';
  final si = signs.indexOf(ch);
  if (si >= 0) return _kSubSigns[si];
  const order = 'aehijklmnoprstuvx';
  final idx = order.indexOf(ch);
  if (idx >= 0) return _kSubLetters[idx];
  return null;
}

/// 命令 → Unicode 映射表（模型公式里最常见的一批）。
const Map<String, String> kLatexCommands = <String, String>{
  // 希腊小写
  'alpha': '\u03b1', 'beta': '\u03b2', 'gamma': '\u03b3', 'delta': '\u03b4',
  'epsilon': '\u03b5', 'varepsilon': '\u03b5', 'zeta': '\u03b6', 'eta': '\u03b7',
  'theta': '\u03b8', 'vartheta': '\u03b8', 'iota': '\u03b9', 'kappa': '\u03ba',
  'lambda': '\u03bb', 'mu': '\u03bc', 'nu': '\u03bd', 'xi': '\u03be',
  'pi': '\u03c0', 'varpi': '\u03c0', 'rho': '\u03c1', 'sigma': '\u03c3',
  'tau': '\u03c4', 'upsilon': '\u03c5', 'phi': '\u03c6', 'varphi': '\u03c6',
  'chi': '\u03c7', 'psi': '\u03c8', 'omega': '\u03c9',
  // 希腊大写
  'Gamma': '\u0393', 'Delta': '\u0394', 'Theta': '\u0398', 'Lambda': '\u039b',
  'Xi': '\u039e', 'Pi': '\u03a0', 'Sigma': '\u03a3', 'Upsilon': '\u03a5',
  'Phi': '\u03a6', 'Psi': '\u03a8', 'Omega': '\u03a9',
  // 运算符
  'times': '\u00d7', 'div': '\u00f7', 'pm': '\u00b1', 'mp': '\u2213',
  'cdot': '\u00b7', 'ast': '\u2217', 'circ': '\u2218', 'bullet': '\u2022',
  'oplus': '\u2295', 'otimes': '\u2297', 'odot': '\u2299', 'star': '\u22c6',
  // 关系符
  'leq': '\u2264', 'le': '\u2264', 'geq': '\u2265', 'ge': '\u2265',
  'neq': '\u2260', 'ne': '\u2260', 'approx': '\u2248', 'equiv': '\u2261',
  'sim': '\u223c', 'simeq': '\u2243', 'cong': '\u2245', 'propto': '\u221d',
  'll': '\u226a', 'gg': '\u226b', 'doteq': '\u2250',
  // 集合 / 逻辑
  'in': '\u2208', 'notin': '\u2209', 'ni': '\u220b', 'subset': '\u2282',
  'supset': '\u2283', 'subseteq': '\u2286', 'supseteq': '\u2287',
  'cup': '\u222a', 'cap': '\u2229', 'forall': '\u2200', 'exists': '\u2203',
  'nexists': '\u2204', 'emptyset': '\u2205', 'varnothing': '\u2205',
  'neg': '\u00ac', 'land': '\u2227', 'lor': '\u2228',
  'rightarrow': '\u2192', 'to': '\u2192', 'leftarrow': '\u2190',
  'mapsto': '\u21a6', 'Rightarrow': '\u21d2', 'Leftarrow': '\u21d0',
  'Leftrightarrow': '\u21d4', 'uparrow': '\u2191', 'downarrow': '\u2193',
  'leftrightarrow': '\u2194',
  // 求和 / 积分 / 微分
  'sum': '\u2211', 'prod': '\u220f', 'int': '\u222b', 'iint': '\u222c',
  'iiint': '\u222d', 'oint': '\u222e', 'bigcup': '\u22c3', 'bigcap': '\u22c2',
  'partial': '\u2202', 'nabla': '\u2207', 'infty': '\u221e', 'lim': 'lim',
  // 杂项
  'ldots': '\u2026', 'cdots': '\u22ef', 'vdots': '\u22ee', 'prime': '\u2032',
  'degree': '\u00b0', 'angle': '\u2220', 'perp': '\u22a5', 'parallel': '\u2225',
  'triangle': '\u25b3', 'square': '\u25a1', 'blacksquare': '\u25a0',
  'checkmark': '\u2713', 'because': '\u2235', 'therefore': '\u2234',
  'diamond': '\u25c7',
  // 常用函数名（去掉命令斜杠，显示成普通词）
  'log': 'log', 'ln': 'ln', 'exp': 'exp', 'max': 'max', 'min': 'min',
  'sup': 'sup', 'inf': 'inf', 'sin': 'sin', 'cos': 'cos', 'tan': 'tan',
  'cot': 'cot', 'sec': 'sec', 'csc': 'csc', 'arg': 'arg', 'det': 'det',
  'gcd': 'gcd', 'mod': 'mod',
};

/// 正文里是否含**可渲染**的富元素（表格 / 图片）。
/// 调用方据此决定要不要关掉 maxLines 折叠（表格被 8 行限制压扁必坏）。
bool hasRichContent(List<RichSegment> segments) =>
    segments.any((s) => s is! RichTextSegment);
