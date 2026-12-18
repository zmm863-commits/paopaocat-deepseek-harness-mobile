import 'dart:async';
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
      // 同步写（0.90）：这是一份 <1KB 的配置，同步写在手机上是瞬时的，
      // 而异步 `writeAsString` 会留一个「文件已截断、数据还没落」的窗口 ——
      // 紧接着的回读会拿到半截内容当 JSON 解析失败（测试环境实测复现，
      // 真机上弱电/被杀进程同样是这个窗口）。同步写没有这个窗口。
      if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
      f.writeAsStringSync(jsonEncode(items.map((e) => e.toJson()).toList()));
    } catch (e) {
      debugPrint('[dsh-mcp] 写自定义 MCP 失败：$e');
    }
  }
}

/// 探活结果（0.90）：能不能连上、以及一句话结论。
class McpProbeResult {
  const McpProbeResult({required this.ok, required this.detail});

  final bool ok;

  /// 中文结论，直接显示给用户（成功：服务端版本；失败：原因）。
  final String detail;
}

/// 给一个 MCP 服务器发一次 JSON-RPC `initialize`，看它到底活没活。
///
/// ## 为什么加（0.89 C1 的遗留风险）
///
/// 0.89 上线自定义 MCP 时如实记了一条：**不探活 —— 一个坏 MCP 可能让会话
/// 开不起来**（MCP 是在 `session/new` 时挂的，挂不上整条会话就失败）。
/// 0.90 补的就是这一步：加之前先点「测一下」，坏地址当场现形，
/// 不用等开新会话才发现。
///
/// 判据（保守）：
///   - HTTP 2xx + body 是 JSON-RPC 结果 / SSE 的 data 行 → 活；
///   - 超时（8s）、连不上、非 2xx → 死，原因如实写进 [McpProbeResult.detail]。
/// 只发 `initialize`（只读握手），**不调用任何工具**，不会触发服务端副作用。
Future<McpProbeResult> probeCustomMcp(CustomMcp m,
    {Duration timeout = const Duration(seconds: 8)}) async {
  final uri = Uri.tryParse(m.url.trim());
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https')) {
    return const McpProbeResult(ok: false, detail: '地址不是 http/https');
  }

  final body = jsonEncode(<String, Object?>{
    'jsonrpc': '2.0',
    'id': 1,
    'method': 'initialize',
    'params': <String, Object?>{
      'protocolVersion': '2025-06-18',
      'capabilities': <String, Object?>{},
      'clientInfo': <String, Object?>{
        'name': 'dsh-mobile',
        'version': 'probe',
      },
    },
  });

  try {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.postUrl(uri);
      req.headers.set('Content-Type', 'application/json');
      req.headers.set('Accept', 'application/json, text/event-stream');
      final auth = m.header?.trim();
      if (auth != null && auth.isNotEmpty) {
        req.headers.set('Authorization', auth);
      }
      req.write(body);
      final resp = await req.close().timeout(timeout);
      final text = await utf8.decoder.bind(resp).join().timeout(timeout);

      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        return McpProbeResult(
            ok: false, detail: 'HTTP ${resp.statusCode}（服务端拒绝）');
      }
      // SSE 响应：`data: {...}` 里找 jsonrpc 结果；JSON 响应：直接解。
      final payload = _jsonrpcPayload(text);
      // 解得出 JSON 不等于就是 JSON-RPC：至少要带 result 或 error 之一
      if (payload == null ||
          (!payload.containsKey('result') && !payload.containsKey('error'))) {
        return const McpProbeResult(
            ok: false, detail: '连上了，但回的不是 JSON-RPC（协议不对）');
      }
      if (payload.containsKey('error')) {
        final err = payload['error'];
        final msg = err is Map ? (err['message'] ?? '$err') : '$err';
        return McpProbeResult(ok: false, detail: '服务端报错：$msg');
      }
      final result = payload['result'];
      final version = result is Map ? result['serverInfo'] : null;
      final name = version is Map ? version['name'] : null;
      final ver = version is Map ? version['version'] : null;
      return McpProbeResult(
          ok: true,
          detail: (name == null)
              ? '能连上（协议握手通过）'
              : '能连上：$name ${ver ?? ''}'.trim());
    } finally {
      client.close(force: true);
    }
  } on TimeoutException {
    return const McpProbeResult(ok: false, detail: '超时（8 秒没回应）');
  } on SocketException catch (e) {
    return McpProbeResult(ok: false, detail: '连不上：${e.message}');
  } on HttpException catch (e) {
    return McpProbeResult(ok: false, detail: 'HTTP 出错：${e.message}');
  } catch (e) {
    return McpProbeResult(ok: false, detail: '出错：$e');
  }
}

/// 从响应正文里取出 JSON-RPC 对象：先试整段 JSON，再试 SSE 的 `data:` 行。
Map<String, dynamic>? _jsonrpcPayload(String text) {
  final t = text.trim();
  if (t.isEmpty) return null;
  try {
    final v = jsonDecode(t);
    if (v is Map<String, dynamic>) return v;
    if (v is Map) return Map<String, dynamic>.from(v);
  } catch (_) {
    // 不是整段 JSON → 可能是 SSE
  }
  for (final line in t.split('\n')) {
    final l = line.trim();
    if (!l.startsWith('data:')) continue;
    try {
      final v = jsonDecode(l.substring(5).trim());
      if (v is Map<String, dynamic>) return v;
      if (v is Map) return Map<String, dynamic>.from(v);
    } catch (_) {
      // 忽略坏行，继续找
    }
  }
  return null;
}

/// ACP 对 http MCP 的约束（`dsh-acp` 校验）：name / type / url / headers 形状。
/// 这里只做最基本的合法性判断：http(s) 的绝对 URL + 有名字。
bool isValidCustomMcp(String name, String url) {
  final n = name.trim();
  final u = Uri.tryParse(url.trim());
  return n.isNotEmpty && u != null && (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty;
}
