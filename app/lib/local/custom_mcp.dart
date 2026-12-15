import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

/// 用户自己加的 MCP 服务器（0.89，C1）。
///
/// 存在 `<nodeHome>/mcp_servers.json`：
/// ```json
/// [{"name": "my-mcp", "url": "https://example.com/mcp", "header": "Bearer xxx"}]
/// ```
/// 只支持 **Streamable HTTP** 这一种（手机上不起子进程 —— ACP 要求 stdio 的
/// `command` 是绝对路径，手机上没意义）。
class CustomMcp {
  const CustomMcp({required this.name, required this.url, this.header});

  final String name;
  final String url;

  /// 可选：整条 `Authorization` 头的值（如 `Bearer xxxx`）。
  /// 存明文是无奈——它和 anysearch 的 Key 同一种性质，只在设备本机。
  final String? header;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'url': url,
        if (header != null && header!.trim().isNotEmpty) 'header': header,
      };

  factory CustomMcp.fromJson(Map<String, dynamic> j) => CustomMcp(
        name: (j['name'] ?? '').toString(),
        url: (j['url'] ?? '').toString(),
        header: j['header']?.toString(),
      );

  /// 转成 ACP `session/new` 里的 `mcpServers` 条目。
  Map<String, dynamic> toAcp() => <String, dynamic>{
        'name': name,
        'type': 'http',
        'url': url,
        'headers': <Map<String, String>>[
          if (header != null && header!.trim().isNotEmpty)
            <String, String>{'name': 'Authorization', 'value': header!.trim()},
        ],
      };
}

/// 读写 `mcp_servers.json`。
class CustomMcpStore {
  CustomMcpStore(this.path);

  final String path;

  Future<List<CustomMcp>> load() async {
    try {
      final f = File(path);
      if (!f.existsSync()) return const <CustomMcp>[];
      final raw = jsonDecode(f.readAsStringSync());
      if (raw is! List) return const <CustomMcp>[];
      return <CustomMcp>[
        for (final e in raw)
          if (e is Map) CustomMcp.fromJson(Map<String, dynamic>.from(e)),
      ];
    } catch (e) {
      debugPrint('[dsh-mcp] 读自定义 MCP 失败（当作空）：$e');
      return const <CustomMcp>[];
    }
  }

  Future<void> save(List<CustomMcp> items) async {
    try {
      final f = File(path);
      if (!f.parent.existsSync()) await f.parent.create(recursive: true);
      await f.writeAsString(
          jsonEncode(items.map((e) => e.toJson()).toList()));
    } catch (e) {
      debugPrint('[dsh-mcp] 写自定义 MCP 失败：$e');
    }
  }
}

/// ACP 对 http MCP 的约束（`dsh-acp` 校验）：name / type / url / headers 形状。
/// 这里只做最基本的合法性判断：http(s) 的绝对 URL + 有名字。
bool isValidCustomMcp(String name, String url) {
  final n = name.trim();
  final u = Uri.tryParse(url.trim());
  return n.isNotEmpty && u != null && (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty;
}
