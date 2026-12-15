import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../i18n/dsh_i18n.dart';
import '../theme/dsh_tokens.dart';

/// Mermaid 图表全屏查看（0.89，D1）。
///
/// 为什么用 WebView 而不是自绘：mermaid 支持 flowchart / sequence / class /
/// gantt / pie / er / state / journey 等多类图，自己画一个子集既不准也难维护。
/// 资源随包（`assets/web/mermaid.min.js`，约 3.3MB），不联网。
///
/// 只做**查看**：代码本身在会话里仍以文本形式保留（可复制）。
class MermaidPage extends StatefulWidget {
  const MermaidPage({super.key, required this.code});

  final String code;

  @override
  State<MermaidPage> createState() => _MermaidPageState();
}

class _MermaidPageState extends State<MermaidPage> {
  WebViewController? _web;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final c = WebViewController();
      await c.setJavaScriptMode(JavaScriptMode.unrestricted);
      await c.setBackgroundColor(DshColors.bg);
      await c.loadFlutterAsset('assets/web/mermaid.html');
      _web = c;
      // 页面加载完成后再注入代码：晚一点没关系，用户看着加载条。
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (!mounted) return;
      final js = 'window.renderMermaid(${_jsonString(widget.code)})';
      await c.runJavaScript(js);
      setState(() {});
    } catch (e) {
      debugPrint('[mermaid] 初始化失败：$e');
      if (mounted) setState(() => _failed = true);
    }
  }

  /// 把 Dart 字符串转成合法的 JS 字符串字面量。
  static String _jsonString(String s) {
    final esc = s
        .replaceAll(r'\', r'\\')
        .replaceAll('"', r'\"')
        .replaceAll('\n', r'\n')
        .replaceAll('\r', r'\r')
        .replaceAll('\t', r'\t');
    return '"$esc"';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('图表'))),
      body: _failed
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  context.tr('图表渲染没起来（WebView 不可用？）。图表的源码在上一条消息里，可以复制出来自己看。'),
                  style: TextStyle(color: DshColors.textDim, fontSize: 12.5),
                ),
              ),
            )
          : _web == null
              ? const Center(child: CircularProgressIndicator())
              : WebViewWidget(controller: _web!),
    );
  }
}
