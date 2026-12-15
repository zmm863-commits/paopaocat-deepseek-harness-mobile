import 'package:material_ui/material_ui.dart';

import '../../i18n/dsh_i18n.dart';
import '../../state/usage_store.dart';
import '../theme/dsh_tokens.dart';

/// 用量统计（0.89，C3）。
///
/// 口径（不编造）：
///   * 记的是 App 自己数得准的 **请求次数 + 输入/输出字符数**；
///   * ACP 只推**上下文占用**（`usage_update` 的 `used/size`），不推 token 账单；
///     各家价格也不同 → 这一页**不写 token、不写费用**，写明为什么；
///   * 按模型（route）和按天两栏。
class UsagePage extends StatefulWidget {
  const UsagePage({super.key, required this.path});

  /// `usage.json` 的绝对路径（`<nodeHome>/usage.json`）。
  final String path;

  @override
  State<UsagePage> createState() => _UsagePageState();
}

class _UsagePageState extends State<UsagePage> {
  late UsageStore _store;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _store = UsageStore(path: widget.path);
    await _store.load();
    if (!mounted) return;
    setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('用量统计'))),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(DshMetrics.pagePad),
              children: <Widget>[
                Text(
                  context.tr('这里只记 App 自己数得准的：请求次数与输入/输出字符数。'),
                  style: TextStyle(color: DshColors.textDim, fontSize: 12),
                ),
                const SizedBox(height: 4),
                Text(
                  context.tr('token 与费用不在这一页：ACP 只推上下文占用（见会话里那行「上下文占用」），不推 token 账单；各家价格也不同，硬凑一个数就是编的。'),
                  style: TextStyle(
                      color: DshColors.textFaint, fontSize: 11, height: 1.5),
                ),
                const SizedBox(height: 16),
                Text(
                  context.tr('按模型'),
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                if (_store.all.isEmpty)
                  Text(context.tr('还没有用量记录。'),
                      style: TextStyle(color: DshColors.textDim, fontSize: 12.5))
                else
                  for (final e in _store.all.entries)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: DshColors.surface,
                        borderRadius:
                            BorderRadius.circular(DshMetrics.radius(10)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(e.key,
                              style: TextStyle(
                                  color: DshColors.text,
                                  fontSize: 12.5,
                                  fontFamily: 'monospace')),
                          const SizedBox(height: 4),
                          Text(
                            context.tr('{0} 次请求 · 输入 {1} 字 · 输出 {2} 字', [
                              '${e.value.requests}',
                              '${e.value.charsIn}',
                              '${e.value.charsOut}',
                            ]),
                            style: TextStyle(
                                color: DshColors.textDim,
                                fontSize: 11.5,
                                height: 1.5),
                          ),
                        ],
                      ),
                    ),
                const SizedBox(height: 16),
                Text(
                  context.tr('按天'),
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                if (_store.byDay.isEmpty)
                  Text(context.tr('还没有按天的记录。'),
                      style: TextStyle(color: DshColors.textDim, fontSize: 12.5))
                else
                  for (final e in _store.byDay.entries.toList().reversed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        children: <Widget>[
                          SizedBox(
                            width: 96,
                            child: Text(e.key,
                                style: TextStyle(
                                    color: DshColors.text,
                                    fontSize: 12,
                                    fontFamily: 'monospace')),
                          ),
                          Expanded(
                            child: Text(
                              context.tr('{0} 次 · 入 {1} 字 · 出 {2} 字', [
                                '${e.value[0]}',
                                '${e.value[1]}',
                                '${e.value[2]}',
                              ]),
                              style: TextStyle(
                                  color: DshColors.textDim, fontSize: 11.5),
                            ),
                          ),
                        ],
                      ),
                    ),
              ],
            ),
    );
  }
}
