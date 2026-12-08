/// 拉取某个服务商的模型列表（OpenAI 兼容的 `GET /models`）。
///
/// 实测（2026-10-03）：
///   * `https://api.commandcode.ai/provider/v1/models` → 200，返回
///     `{"object":"list","data":[{"id":...,"name":...,"context_length":...,
///      "supported_endpoints":[...]}]}`
///   * `https://api.longcat.chat/openai/v1/models`   → 401（要 Key）
///   * `https://api.xiaomimimo.com/v1/models`        → 401（要 Key）
/// 所以「获取模型」**必须有 Key**，这一点要在界面上说清楚。
///
/// 用 `dart:io` 的 HttpClient 而不是引第三方包：只为一次 GET 给 APK 加依赖不值。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import 'api_error_text.dart';
import 'model_providers.dart';
import 'model_order.dart';

import '../i18n/dsh_i18n.dart';

/// 从服务商拉回来的一个模型。
class FetchedModel {
  const FetchedModel({
    required this.id,
    this.displayName,
    this.contextLength,
    this.supportedEndpoints = const <String>[],
    this.inputModalities = const <String>[],
  });

  final String id;
  final String? displayName;
  final int? contextLength;
  final List<String> supportedEndpoints;

  /// 这个模型**能接收什么**（官方 `/models` 的 `input_modalities`：`text` / `image`）。
  ///
  /// ⚠️ 这一项以前**没解析**（用户 2026-10-16 问「deepseek 还有个视觉模型，为什么不抓」）——
  /// 后果是：官方明明在 `/models` 里写了 `deepseek-flash` 的输入含 `image`
  /// （它就是 DeepSeek 现在的视觉模型），而我们的界面**一句话都没说**，
  /// 于是"哪个模型能看图"完全不可见，用户只能猜。
  final List<String> inputModalities;

  /// 能不能看图（[inputModalities] 里有 `image`）。
  bool get acceptsImage => inputModalities.contains('image');

  String get label => (displayName != null && displayName!.trim().isNotEmpty)
      ? displayName!.trim()
      : id;

  /// 本 App 的 overlay 用 `api: openai-completions`。像 Claude 那样只声明了
  /// `/messages` 的模型选上去必然调不通，所以要能在界面上标出来。
  /// 服务商没给 `supported_endpoints` 时按"未知"处理（视为可能可用）。
  bool get openAiCompatible {
    if (supportedEndpoints.isEmpty) return true;
    return supportedEndpoints.any((e) => e.contains('chat/completions'));
  }
}

/// 拉取结果：成功给列表，失败给**中文**错误。
class ModelListResult {
  const ModelListResult({
    required this.ok,
    this.models = const <FetchedModel>[],
    this.error,
    this.rawCount = 0,
  });

  final bool ok;
  final List<FetchedModel> models;

  /// 失败原因（已翻译成中文）
  final ApiErrorText? error;

  /// 服务端实际返回的条目数（用于"解析出 0 个"这种异常）
  final int rawCount;
}

/// 拉取模型列表。
///
/// [apiKey] 为空时**不发请求**，直接返回中文提示 —— 免得用户看到一个
/// 莫名其妙的 401 还不知道是因为自己没填 Key。
Future<ModelListResult> fetchModelList({
  required ModelProvider provider,
  required String apiKey,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final key = apiKey.trim();
  if (key.isEmpty) {
    return ModelListResult(
      ok: false,
      error: ApiErrorText(
        zh: tr(
            '获取模型列表需要 API Key：请先填写 {0} 的 Key 再点获取。（实测这四家的 /models 都要求鉴权，不带 Key 一律返回 401。）',
            [provider.name]),
        detail: 'no api key supplied; endpoint=${provider.modelsUri}',
      ),
    );
  }

  final client = HttpClient()..connectionTimeout = timeout;
  try {
    final request = await client.getUrl(provider.modelsUri).timeout(timeout);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(HttpHeaders.userAgentHeader, 'paopaocat-dsh-mobile');

    final response = await request.close().timeout(timeout);
    final bytes = await response.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    final body = utf8.decode(bytes, allowMalformed: true);

    if (response.statusCode != 200) {
      final error =
          translateHttpError(statusCode: response.statusCode, body: body);
      debugPrint(
          '[dsh-models] list failed: ${error.headline} url=${provider.modelsUri}');
      return ModelListResult(ok: false, error: error);
    }

    final rawParsed = parseModelList(body);
    // **先剔除「已知地区不可用」的模型**（用户 2026-10-17 明确要求：
    // "去除他可以使用，必须修改，这会给用户一个 bug 的感觉"）。
    // 放在排序前做，免得被排序结果掩盖到底过滤了几个。
    final parsed = <FetchedModel>[
      for (final m in rawParsed)
        if (!kRegionBlockedModels.contains(m.id)) m,
    ];
    final dropped = rawParsed.length - parsed.length;
    debugPrint(
      '[dsh-models] list ok: ${parsed.length} models from ${provider.modelsUri}'
      '${dropped > 0 ? '（已剔除 $dropped 个地区不可用）' : ''}',
    );
    if (dropped > 0) {
      debugPrint('[dsh-models] 被剔除的都是 kRegionBlockedModels 里的：'
          '${kRegionBlockedModels.join(',')}');
    }
    if (parsed.isEmpty) {
      return ModelListResult(
        ok: false,
        rawCount: 0,
        error: ApiErrorText(
          zh: tr(
              '接口通了但没解析出任何模型：服务商返回的结构不是预期的 OpenAI 格式。可以改用「自定义模型」手填 model id。'),
          detail: body.length > 400 ? '${body.substring(0, 400)}…' : body,
        ),
      );
    }
    // **带 free 的排前面**（用户 2026-10-16），同类里按 id —— 规则与
    // 会话面板、models.json 的保存顺序共用一份，见 data/model_order.dart。
    final sorted = sortModelsFreeFirst(
      parsed,
      idOf: (m) => m.id,
      nameOf: (m) => m.displayName,
    );
    return ModelListResult(ok: true, models: sorted, rawCount: sorted.length);
  } catch (e) {
    final error = translateException(e);
    debugPrint('[dsh-models] list threw: ${error.zh}');
    return ModelListResult(ok: false, error: error);
  } finally {
    client.close(force: true);
  }
}

/// 解析模型列表（**公开**是为了能直接喂各种真实响应形态做单元测试 ——
/// 以前它是私有的，于是这段"坏了也不报错"的逻辑一直没有测试盯着）。
///
/// 容忍几种真实存在的返回形态：
///   * `{"object":"list","data":[{id,name,context_length,...}]}`  （OpenAI / Command）
///   * `{"data":["model-a","model-b"]}`
///   * `[{...}]` / `["model-a"]`
///   * `{"models":[{...}]}`
List<FetchedModel> parseModelList(String body) {
  Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw FormatException(tr('响应不是 JSON'));
  }

  List<Object?> raw;
  if (decoded is List) {
    raw = decoded;
  } else if (decoded is Map) {
    final candidate = decoded['data'] ?? decoded['models'] ?? decoded['result'];
    if (candidate is List) {
      raw = candidate;
    } else {
      raw = const <Object?>[];
    }
  } else {
    raw = const <Object?>[];
  }

  final out = <FetchedModel>[];
  final seen = <String>{};
  for (final item in raw) {
    String? id;
    String? name;
    int? ctx;
    var endpoints = const <String>[];
    var inputs = const <String>[];

    if (item is String) {
      id = item;
    } else if (item is Map) {
      for (final key in <String>['id', 'model', 'name', 'slug']) {
        final v = item[key];
        if (v is String && v.trim().isNotEmpty) {
          id = v.trim();
          break;
        }
      }
      // ⚠️ **`name` 必须在这里**（真机反馈 2026-10-15：「模型名字也不对」）。
      //
      //    很多 OpenAI 兼容端点返回的是 `{"id":"deepseek-chat","name":"DeepSeek 对话"}`
      //    —— `name` 就是**显示名**。以前这里只认 display_name/label/title，于是 name
      //    被白白丢掉、`FetchedModel.label` 回落到 id：界面上看到的"模型名"其实是内部 id，
      //    用户会觉得"名字不对"，而日志里一切正常（这正是它一直没被发现的缘故）。
      //    顺带把 `name` 放在 label/title 前面：多数接口里它比后两个更"正式"。
      for (final key in <String>['display_name', 'name', 'label', 'title']) {
        final v = item[key];
        if (v is String && v.trim().isNotEmpty) {
          name = v.trim();
          break;
        }
      }
      for (final key in <String>[
        'context_length',
        'context_window',
        'max_context_tokens'
      ]) {
        final v = item[key];
        if (v is int) {
          ctx = v;
          break;
        }
        if (v is String) {
          ctx = int.tryParse(v);
          if (ctx != null) break;
        }
      }
      final ep = item['supported_endpoints'];
      if (ep is List) {
        endpoints = ep.whereType<String>().toList();
      }
      // `input_modalities`：有的厂家会给（DeepSeek 官方就给了 `["text","image"]`）。
      // 以前漏了它 → 界面上看不出哪个模型能看图。
      final im = item['input_modalities'];
      if (im is List) {
        inputs = im.whereType<String>().toList();
      }
    }

    if (id == null || id.isEmpty || !seen.add(id)) continue;
    out.add(FetchedModel(
      id: id,
      displayName: name,
      contextLength: ctx,
      supportedEndpoints: endpoints,
      inputModalities: inputs,
    ));
  }
  return out;
}

/// 一次真实连通性测试的结果。
class ModelTestResult {
  const ModelTestResult({
    required this.ok,
    this.error,
    this.replyPreview,
    this.latencyMs,
  });

  final bool ok;

  /// 失败原因（已翻译成中文）
  final ApiErrorText? error;

  /// 成功时模型返回的内容片段（证明它真的回话了）
  final String? replyPreview;

  /// 往返耗时（毫秒）
  final int? latencyMs;
}

/// 探活的**顺序**（0.86 改）：先读模型清单，清单给不出结论才真发一次对话。
///
/// ## 为什么改成"读清单"打头
///
/// 0.85 及以前这里是**直接**发一次 16 token 的 `chat/completions`。它有两个
/// 真实代价，都在 2026-11 的事故里露过：
///   ① **误报**：AMD 那台端点对生成参数挑剔，回 HTTP 400 → 被翻译成"Key 或端点
///      不对"，用户跑去反复重填 Key，越填越乱（0.85 报告的原文就是这个形状）；
///   ② **每测一次都真花额度**，哪怕用户只是想确认 Key 填对了。
///
/// 所以改成像 dsh-go 那样先 `GET /models`：不消耗 token、也不要求端点接受一次
/// 真实生成。
///
/// ## 那"模型名写错"还查得出来吗
///
/// 查得出，靠 [decideAfterListProbe] 两步走：清单里**有**这个 id → 直接通过；
/// 清单里**没有**（或这家不支持 `/models`、清单是空的）→ 落到原来那条 16 token
/// 的最小对话。也就是说只有"必须真生成一次才判得准"的情况才花钱。
///
/// ## 已知取舍（写在这里，免得以后被当成 bug）
///
/// 少数服务商的 `/models` 是**公开**的（不带 Key 也 200）。这种情况下"读清单通过"
/// 只证明端点通，证不了 Key 对 —— 但真实对话迟早会以 401 暴露，而修复路径就是
/// 同一个模型面板，用户不会被锁死。这条取舍换到的是：**消掉 400 误报 + 零消耗**。
///
/// 已知**在当前地区拿不到、选了也用不了**的模型 —— 拉取列表时直接剔除。
///
/// 为什么要有这张表（2026-10-17 用户原话：「依然能看到那个 free 的模型，选取他依然
/// 不能使用，**去除他可以使用**。必须修改，这会给用户一个 bug 的感觉」）：
///   OpenCode 的 `/models` 会把**全量**模型都列出来，但其中一部分按**地区**封锁，
///   请求会回 `403 {"type":"RegionError","message":"This model is not available in
///   your country"}`。留在下拉里只会让人点了就失败、看着像 App 坏了。
///
/// 维护方式：这里只能"已知就加"。更根本的判断要靠实际探活（太慢，不合适放在
/// 拉列表这一步）。**加之前必须实测过一次**这个模型确实地区不可用。
const Set<String> kRegionBlockedModels = <String>{
  // 2026-10-17 实测：POST /zen/go/v1/chat/completions → 403 RegionError。
  // 同一批里的 longcat-2.5-preview-free **没有**这个限制（它回的是 401 缺凭据），
  // 所以不要顺手把 "*-free" 一律当成不可用。
  'beam-free',
};

/// 从拉到的模型清单里剔掉「已知地区不可用」的那些（按模型 id 精确匹配）。
List<String> filterRegionBlocked(Iterable<String> ids) =>
    <String>[for (final id in ids) if (!kRegionBlockedModels.contains(id)) id];

/// 清单探活的结论：要么"够了"，要么"还得真发一次"。
enum ProbeDecision {
  /// 通过：端点通了、鉴权过了，而且模型名就在清单里（或清单为空但端点活着）。
  passByList,

  /// 清单给不出结论（不支持 / 空 / 没有这个模型名）→ 发一次最小对话。
  fallbackToChat,
}

/// 拿到清单探活的结果之后，下一步该干什么。
///
/// 为什么抽成**纯函数**：`testModelConnection` 整体要发网络，单测里只能起服务器；
/// 而"清单里没有这个模型名时到底该不该再花钱发一次对话"是**产品判断**，
/// 它必须能被一行断言钉住（见 `test/model_probe_test.dart`）。
ProbeDecision decideAfterListProbe({
  required bool listOk,
  required List<String> ids,
  required String modelId,
}) {
  if (!listOk) return ProbeDecision.fallbackToChat;
  // 空清单：只能证明"端点通、鉴权过"。这已经足以消掉 400 误报，而且不再花钱。
  if (ids.isEmpty) return ProbeDecision.passByList;
  // 清单非空：模型名在其中才算过 —— 模型名写错是最常见的失败原因，
  // 这条判据比"随便回句话"更准（回话只能证明清单里的**某一个**能跑）。
  return ids.contains(modelId.trim())
      ? ProbeDecision.passByList
      : ProbeDecision.fallbackToChat;
}

/// 探活：先读清单（零消耗），给不出结论才真发一次 16 token 的对话。
Future<ModelTestResult> testModelConnection({
  required String baseUrl,
  required String apiKey,
  required String modelId,
  Duration timeout = const Duration(seconds: 30),
}) async {
  final base = baseUrl.trim();
  final key = apiKey.trim();
  final model = modelId.trim();
  if (base.isEmpty || key.isEmpty || model.isEmpty) {
    return ModelTestResult(
      ok: false,
      error: ApiErrorText(zh: tr('Base URL / API Key / model id 三项都要填才能测试。')),
    );
  }

  // ① 读清单（不花钱）。
  final probe = await _probeModelList(base: base, apiKey: key, timeout: timeout);
  if (probe.authFailed) {
    // 401/402/403/429：Key、额度、限流这类问题，再发对话也是同一个结果 —— 直接报。
    debugPrint('[dsh-models] 清单探活判定鉴权/额度失败（HTTP 由响应给出）');
    return ModelTestResult(
      ok: false,
      latencyMs: probe.latencyMs,
      error: probe.error,
    );
  }
  final decision = decideAfterListProbe(
    listOk: probe.ok,
    ids: probe.ids,
    modelId: model,
  );
  if (decision == ProbeDecision.passByList) {
    debugPrint('[dsh-models] 连通性测试通过（读模型清单，零消耗）'
        ' ${probe.latencyMs}ms model=$model 清单=${probe.ids.length} 条');
    return ModelTestResult(ok: true, latencyMs: probe.latencyMs);
  }
  debugPrint('[dsh-models] 清单没给出结论（ok=${probe.ok} '
      '清单=${probe.ids.length} 条 命中=${probe.ids.contains(model)}）'
      ' → 落到最小对话探活');
  return _chatProbe(base: base, key: key, model: model, timeout: timeout);
}

/// 一次 `GET /models` 的结果。
class _ListProbe {
  const _ListProbe({
    this.ok = false,
    this.authFailed = false,
    this.ids = const <String>[],
    this.error,
    this.latencyMs,
  });

  /// 200 且（尽力）解析过 —— 端点与鉴权都通了。
  final bool ok;

  /// 401/402/403/429：鉴权、额度或限流问题，**不必**再发对话。
  final bool authFailed;

  final List<String> ids;
  final ApiErrorText? error;
  final int? latencyMs;
}

Future<_ListProbe> _probeModelList({
  required String base,
  required String apiKey,
  required Duration timeout,
}) async {
  final uri = Uri.parse('${base.replaceAll(RegExp(r'/+$'), '')}/models');
  final client = HttpClient()..connectionTimeout = timeout;
  final sw = Stopwatch()..start();
  try {
    final request = await client.getUrl(uri).timeout(timeout);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    request.headers.set(HttpHeaders.userAgentHeader, 'paopaocat-dsh-mobile');
    final response = await request.close().timeout(timeout);
    final bytes = await response
        .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk));
    final body = utf8.decode(bytes, allowMalformed: true);
    sw.stop();

    if (response.statusCode == 200) {
      var ids = const <String>[];
      try {
        ids = <String>[for (final m in parseModelList(body)) m.id];
      } catch (_) {
        // 200 但不是 JSON：能 200 就说明端点活、鉴权大概率对。
        // 当成"清单为空"交给 [decideAfterListProbe]（它会直接通过）。
      }
      return _ListProbe(ok: true, ids: ids, latencyMs: sw.elapsedMilliseconds);
    }
    const fatal = <int>{401, 402, 403, 429};
    if (fatal.contains(response.statusCode)) {
      debugPrint('[dsh-models] 清单探活失败 HTTP ${response.statusCode} url=$uri');
      return _ListProbe(
        authFailed: true,
        latencyMs: sw.elapsedMilliseconds,
        error: translateHttpError(statusCode: response.statusCode, body: body),
      );
    }
    debugPrint('[dsh-models] /models 不可用或异常 HTTP ${response.statusCode}'
        ' url=$uri → 落到对话探活');
    return const _ListProbe();
  } catch (e) {
    sw.stop();
    debugPrint('[dsh-models] 清单探活抛异常：$e → 落到对话探活');
    return const _ListProbe();
  } finally {
    client.close(force: true);
  }
}

/// 真打一次最小对话（老路，只在清单给不出结论时才走）。
///
/// 为什么保留：模型名写错、或这家 `/models` 覆盖不全时，只有真发一次才能判定；
/// 而且 App 的 overlay 就是 `api: openai-completions`，这条路与真实对话完全同构。
/// `max_tokens` 压到 16，成本可忽略。
Future<ModelTestResult> _chatProbe({
  required String base,
  required String key,
  required String model,
  required Duration timeout,
}) async {
  final uri = Uri.parse('${base.replaceAll(RegExp(r'/+$'), '')}/chat/completions');
  final client = HttpClient()..connectionTimeout = timeout;
  final sw = Stopwatch()..start();
  try {
    final request = await client.postUrl(uri).timeout(timeout);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $key');
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    // ⚠️ OpenCode（`/zen/v1` 与 `/zen/go/v1`）的对话端点**强制要求**
    // `x-opencode-session` 头，不带直接 400（2026-10-17 实测原文：
    //   {"type":"error","error":{"type":"MissingSessionID",
    //    "message":"Request is missing x-opencode-session and cannot be routed efficiently."}}）
    //
    // 为什么必须补：探活是 **App 自己发的** HTTP，而真正对话是 **DSH** 发的
    // （它内置的 provider 会自动加这个头）。不补的话结果就是
    // **「测试永远不过、但实际能用」** —— 用户被误导去怀疑 Key。
    if (uri.host.contains('opencode')) {
      request.headers.set('x-opencode-session',
          'dsh-probe-${DateTime.now().microsecondsSinceEpoch}');
    }
    request.headers.contentType =
        ContentType('application', 'json', charset: 'utf-8');
    request.add(utf8.encode(jsonEncode(<String, dynamic>{
      'model': model,
      'messages': <Map<String, String>>[
        <String, String>{'role': 'user', 'content': 'ping'},
      ],
      'max_tokens': 16,
      'stream': false,
    })));

    final response = await request.close().timeout(timeout);
    final bytes = await response
        .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk));
    final body = utf8.decode(bytes, allowMalformed: true);
    sw.stop();

    if (response.statusCode != 200) {
      debugPrint('[dsh-models] 对话探活失败 HTTP ${response.statusCode} url=$uri');
      return ModelTestResult(
        ok: false,
        latencyMs: sw.elapsedMilliseconds,
        error: translateHttpError(statusCode: response.statusCode, body: body),
      );
    }
    debugPrint('[dsh-models] 对话探活通过 ${sw.elapsedMilliseconds}ms model=$model');
    return ModelTestResult(
      ok: true,
      latencyMs: sw.elapsedMilliseconds,
      replyPreview: _previewReply(body),
    );
  } catch (e) {
    sw.stop();
    return ModelTestResult(
      ok: false,
      latencyMs: sw.elapsedMilliseconds,
      error: translateException(e),
    );
  } finally {
    client.close(force: true);
  }
}

/// 从 OpenAI 风格的响应里取出模型说的话（取不到就退化成正文片段）。
String? _previewReply(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      final choices = decoded['choices'];
      if (choices is List && choices.isNotEmpty) {
        final first = choices.first;
        if (first is Map) {
          final message = first['message'];
          if (message is Map && message['content'] is String) {
            return (message['content'] as String).trim();
          }
          if (first['text'] is String) return (first['text'] as String).trim();
        }
      }
    }
  } catch (_) {}
  final t = body.trim();
  if (t.isEmpty) return null;
  return t.length > 200 ? '${t.substring(0, 200)}…' : t;
}

/// 把上下文长度写成 `1M` / `128K` 这种好读的形式。
String formatContextLength(int? tokens) {
  if (tokens == null || tokens <= 0) return '';
  if (tokens >= 1000000) {
    final m = tokens / 1000000;
    return tr('{0}M 上下文', [m.toStringAsFixed(m == m.roundToDouble() ? 0 : 1)]);
  }
  if (tokens >= 1000) return tr('{0}K 上下文', [(tokens / 1000).round()]);
  return tr('{0} 上下文', [tokens]);
}
