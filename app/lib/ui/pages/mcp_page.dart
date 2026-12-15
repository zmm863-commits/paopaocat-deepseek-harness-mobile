import 'package:material_ui/material_ui.dart';

import '../../i18n/dsh_i18n.dart';
import '../../local/custom_mcp.dart';
import '../theme/dsh_tokens.dart';

/// MCP 服务器管理（0.89，C1）。
///
/// 范围：只做「自己加的 Streamable HTTP MCP」的增 / 删。
/// 会话创建时会把这些（连同内置的本地 Office MCP 与 AnySearch）一起挂上。
/// 说明写清楚：改完要**开新会话**才生效（MCP 是在 `session/new` 时传的）。
class McpPage extends StatefulWidget {
  const McpPage({super.key, required this.path});

  final String path;

  @override
  State<McpPage> createState() => _McpPageState();
}

class _McpPageState extends State<McpPage> {
  late CustomMcpStore _store;
  List<CustomMcp> _items = const <CustomMcp>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _store = CustomMcpStore(widget.path);
    _load();
  }

  Future<void> _load() async {
    final list = await _store.load();
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  Future<void> _add() async {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final headerCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('添加 MCP 服务器')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: nameCtrl,
                decoration: InputDecoration(
                  labelText: context.tr('名字'),
                  hintText: 'my-mcp',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: urlCtrl,
                decoration: InputDecoration(
                  labelText: context.tr('地址（http/https）'),
                  hintText: 'https://example.com/mcp',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: headerCtrl,
                decoration: InputDecoration(
                  labelText: context.tr('Authorization 头（可选）'),
                  hintText: 'Bearer xxxx',
                ),
              ),
              const SizedBox(height: 8),
              Text(
                context.tr('只支持 Streamable HTTP 的 MCP。改完要开新会话才生效。'),
                style: TextStyle(
                    color: DshColors.textDim, fontSize: 11, height: 1.4),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(context.tr('取消')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('保存')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (!isValidCustomMcp(nameCtrl.text, urlCtrl.text)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(context.tr('名字不能空，地址要是 http/https 开头'))));
      }
      return;
    }
    final next = List<CustomMcp>.of(_items)
      ..add(CustomMcp(
        name: nameCtrl.text.trim(),
        url: urlCtrl.text.trim(),
        header: headerCtrl.text.trim().isEmpty ? null : headerCtrl.text.trim(),
      ));
    await _store.save(next);
    await _load();
  }

  Future<void> _remove(CustomMcp item) async {
    final next = List<CustomMcp>.of(_items)..remove(item);
    await _store.save(next);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('MCP 服务器')),
        actions: <Widget>[
          IconButton(
            tooltip: context.tr('添加'),
            icon: const Icon(Icons.add),
            onPressed: _add,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(DshMetrics.pagePad),
              children: <Widget>[
                Text(
                  context.tr('会话创建时会把你在这里加的 MCP（连同内置的本地 Office 与联网搜索）一起挂上。'),
                  style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
                ),
                const SizedBox(height: 4),
                Text(
                  context.tr('只支持 Streamable HTTP。改完要开新会话才生效。'),
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11),
                ),
                const SizedBox(height: 14),
                if (_items.isEmpty)
                  Text(context.tr('还没有自定义 MCP 服务器。'),
                      style: TextStyle(color: DshColors.textDim, fontSize: 12.5))
                else
                  for (final m in _items)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: DshColors.surface,
                        borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(m.name,
                                    style: TextStyle(
                                        color: DshColors.text,
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500)),
                                const SizedBox(height: 3),
                                Text(m.url,
                                    style: TextStyle(
                                        color: DshColors.textDim,
                                        fontSize: 11,
                                        fontFamily: 'monospace')),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: context.tr('删除'),
                            icon: Icon(Icons.delete_outline,
                                size: 18, color: DshColors.err),
                            onPressed: () => _remove(m),
                          ),
                        ],
                      ),
                    ),
              ],
            ),
    );
  }
}
