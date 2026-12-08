import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:flutter/foundation.dart'
    show ValueNotifier, debugPrint, visibleForTesting;

import '../data/atomic_file.dart';
import '../data/configured_models.dart';
import '../state/provider_keys.dart';
import 'diagnostics_log.dart';
import 'dsh_runtime.dart';

/// Bot 团队的**本机 web 服务**：在手机里起一个 `dsh --profile bottest` 进程。
///
/// ## 为什么是「进程 + WebView」而不是原生页面
///
/// Bot 的界面不是我们写的，是第三方插件 `ds-bot` 自带的一套浏览器前端
/// （826 条文案、群聊、@选人、记忆/密钥/用量/审批卡片、实时状态词……）。
/// 用户的要求是「体验和桌面版一样」—— 那就只能用**同一套前端**（`dsh-web-frontend/dist`），
/// 用 Flutter 重写一遍不可能追平。所以这里的做法是：把 web 服务在本机跑起来，
/// 页面用 WebView 打开它。
///
/// ## 这个 profile 是什么
///
/// `bottest` = `@deepseek-ai/dsh-base` + `@deepseek-ai/dsh-web-app` + `ds-bot`
/// —— 这是运行时压缩包里 `app/profiles-seed/bottest/` 那份种子（见
/// `install/build-runtime-with-bottest.sh`）。**比整份 web profile 轻得多**：
/// 本机实测最小组合常驻约 200MB，而全量 web profile（23 个 bundle）是 1.4GB 级。
///
/// ## 两个实测过的硬约束（改这里前先看）
///
/// 1. **`--expose-internals` 必须加**：`node-addon-require-builtin` 的 Android shim
///    要 `require('internal/modules/esm/loader')`，没有这个开关会直接
///    `Cannot find module 'internal/modules/esm/loader'` 起不来。
/// 2. **端口用 `--port 0` 让系统挑**：真实端口从进程 stdout 的
///    `dsh web: http://127.0.0.1:<port>/?token=<token>` 那一行解析出来。
///    那行里的 token 是**身份凭证** —— 不带它访问首页是 401，带上会 303 并下发 cookie。
class BotServer {
  BotServer._({
    required this.process,
    required this.url,
    required this.port,
    this.listenHost,
  });

  /// node 子进程句柄。**鸿蒙上为 null** —— 那边 node 跑在宿主进程内
  /// （dlopen libnode.so + node::Start），没有独立进程可管理。
  final Process? process;

  /// 带 token 的地址：`http://127.0.0.1:<port>/?token=…`。WebView 打开它。
  ///
  /// 开了「电脑访问」之后，这里会是 `http://<网卡地址>:<port>/?token=…` ——
  /// **由 App 自己把 host 换掉**（见 [_withHost]），不是 DSH 打印的：
  /// 随包运行时 0.1.7-rc.2 没有 `--public-url`，它只会打印回环地址。
  /// 手机本机访问自己的对外地址同样可用，所以 WebView 不用为绑定地址单独区分。
  final String url;

  final int port;

  /// 这次服务绑定的对外地址；null = 只绑回环。
  final String? listenHost;

  static BotServer? _current;

  /// 当前期望的对外绑定地址（null = 只绑回环）。
  ///
  /// 存成静态而不是只放在实例上：`ensureStarted` 被多个页面调用，重启判定要看
  /// 「这次请求的 host」和「上次启动用的 host」是否一致，实例可能已经没了。
  static String? _listenHost;

  /// 「调用方没指定绑定地址」的哨兵值（区别于「明确要求退回回环」）。
  static const Object _keepListenHost = Object();

  /// 传给 DSH 的信任围栏白名单（authority 列表，`host:port` 形式）。
  ///
  /// 为什么必须有（2026-10-27 用户报「网页能打开，但会话/模型/插件全空」）：
  /// 浏览器是用 `192.168.1.100:38747` 访问的，而 DSH 认为自己绑在
  /// `127.0.0.1:44033` —— 于是**所有 `/api/*` 请求都被 browser-trust fence
  /// 以 403 拒掉**（真机实测：`/api/directoryPicker/list`、
  /// `/api/llm/listProviders` 全是 `HTTP 403`），表现为工作区选不出来、
  /// 模型列表加载失败、插件读不全。页面本身是静态资源，所以看着能打开。
  static List<String> _trusted = const <String>[];

  /// 列表内容比较（顺序无关；[ensureStarted] 用它决定要不要重启）。
  static bool _sameList(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Bot 服务地址变化通知。
  ///
  /// 为什么需要（2026-10-18 真机 bug，而且是我自己上一版引入的）：
  /// 我给"模型变更"加了自动重启，而重启会**重新分配端口**（`--port 0`）。
  /// 但 Bot 页的 WebView 只在打开时 `loadRequest` 一次，之后永远指着旧端口 →
  /// 服务一重启，页面就打不开了（真机日志：46393 就绪 → 退出 → 34415 就绪，
  /// 而 WebView 仍连 46393）。
  /// 所以这里把「当前服务」本身做成可监听的值，页面订阅它、地址一变就重新加载。
  static final ValueNotifier<BotServer?> live =
      ValueNotifier<BotServer?>(null);

  /// 已经起着的那个（没有就是 null）。页面据此决定要不要等。
  static BotServer? get current => _current;

  /// 本次 App 生命周期内**固定使用**的端口；0 = 还没挑过。
  ///
  /// 为什么不用 `--port 0` 让系统挑：重启会换端口 → WebView 必须整页重载 →
  /// 用户正在操作的那一页（比如 Bot 设置）会被冲掉，看起来像"一直在重新连接"。
  /// 固定端口后，重启对页面来说是"服务抖动一下"，ds-bot 自己重连即可。
  ///
  /// 为什么是"挑一个空闲端口"而不是写死一个数：写死会跟系统/别的应用撞端口。
  /// 挑完就记住，重启复用；万一被占用（极少数），重启时再挑一次。
  static int _pinnedPort = 0;

  /// 是否跑在鸿蒙（flutter_ohos）上。
  ///
  /// 2026-10-28 真机实测：flutter_ohos 的 Platform.operatingSystem 返回 'ohos'。
  /// 用它做**正判**（Android 返回 'android'，恒 false，行为完全不变）。
  static bool _hostedOnOhos() {
    try {
      return Platform.operatingSystem == 'ohos';
    } catch (_) {
      return false;
    }
  }

  /// 挑一个当前空闲的端口（bind 一下再释放）。失败就退回 0（让系统挑）。
  static Future<int> _pickPort() async {
    if (_pinnedPort != 0) return _pinnedPort;
    // ⚠️ 鸿蒙：`ServerSocket.bind` 在 flutter_ohos 上**会永久挂起**（不返回也不抛），
    //    实测卡死在这里 → 整个 Bot 启动流程走不下去。直接退回 0，让 node 自己挑。
    if (_hostedOnOhos()) return 0;
    for (var i = 0; i < 5; i++) {
      try {
        final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final p = s.port;
        await s.close();
        _pinnedPort = p;
        return p;
      } catch (_) {
        // 重试几次；实在不行退回系统挑（0）
      }
    }
    return 0;
  }

  static const String profileName = 'bottest';

  /// 从种子布置 profile 到 `$DSH_HOME/profiles/bottest`。
  ///
  /// 种子随运行时压缩包分发（`<filesDir>/dsh/profiles-seed/bottest`），里面已经带了
  /// `node_modules/ds-bot` —— **必须放在 profile 自己的 node_modules 下**：DSH 的插件名
  /// 解析锚定 profile 目录，放别处解析不到（本机实测踩过）。
  ///
  /// 只在缺失时布置：用户之后在手机上改了 Bot 团队，不该被下次启动覆盖掉。
  /// 保证 `model.overlay.yml` 存在 —— **哪怕用户一个模型都没配**。
  ///
  /// 为什么不能"没配就不写"：这个 overlay 不只描述模型，还带着**权限预设**
  /// （`permission.defaultPreset: danger-full-access`）。缺了它，会话会掉进
  /// 默认的 `workspace-write` + `approval: ask`，而 Android 上没有沙箱后端 →
  /// 每个工具调用都要用户点一次批准（用户原话：「一直出现 agent 请求执行操作」）。
  static Future<void> _ensureOverlay(DshRuntime runtime) async {
    if (runtime.hasModelConfig) return;
    try {
      // ⚠️ 先看 App 的 models.json：**有模型就写完整 overlay，别只写权限段**。
      //
      // 2026-10-18 真机暴露：用户的 `models.json` 里有 3 个模型，但 overlay 不存在
      //（升级/清数据后 overlay 会丢，而 models.json 还在），于是一路走到下面的
      // "最小 overlay" 分支 → Bot 拿到的是**只有权限、没有 providers** 的配置 →
      // 它当然看不到任何模型。这里补上：有配置就照配置生成。
      final cfg = ConfiguredModels.readConfig(runtime.filesDir);
      if (cfg.models.isNotEmpty) {
        await runtime.writeOverlayFromConfig(
          config: cfg,
          activeRoute: cfg.selected ?? '',
        );
        DiagnosticsLog.add('dsh-bot',
            'overlay 原本不存在，但 models.json 有 ${cfg.models.length} 个模型 → 已按配置重建完整 overlay');
        return;
      }
      // 真的一个模型都没配 → 只写权限段（必须用 writeMinimalOverlay：
      // writeOverlayFromConfig 在"没有任何带模型的厂家"时会主动拒绝写）。
      await runtime.writeMinimalOverlay();
      DiagnosticsLog.add('dsh-bot',
          'overlay 原本不存在且没有模型 → 已写最小 overlay（关键作用：权限预设 danger-full-access）');
    } catch (e) {
      DiagnosticsLog.add('dsh-bot', '写 overlay 失败（会影响模型与权限审批）：$e');
    }
  }

  /// 完全权限 patch 的文件名（写在 `nodeHome` 下，和 overlay 并排）。
  static const String fullAccessPatchName = 'bot-full-access.patch.yml';

  /// **Bot 模式 = 完全权限**：单独一份 patch，起服务时**无条件**传给它。
  ///
  /// 用户 2026-10-19 明确要求「bot 模式记得开完全权限」。为什么不让
  /// `model.overlay.yml` 兼任（它里面本来也有这两段）：**那份 overlay 存不存在取决于
  /// 「用户配过模型没有 / 覆盖安装或清数据有没有丢」**，而权限一旦丢，Android 上没有
  /// DSH 需要的沙箱后端 → 每个工具调用都失败并弹「请求执行操作」要用户批准。
  /// 把权限拆成独立一份、无条件挂上去，这条"配置缺失 → 权限回退"的路就断了。
  ///
  /// 内容与 [DshRuntime.writeOverlayFromConfig] 里那两段一致：**两段都要给** ——
  /// 只设 `defaultPreset` 会撞上 DSH 的组合规则
  /// （`composed sandbox and approval defaults match no preset`）。
  static Future<String?> _ensureFullAccessPatch(DshRuntime runtime) async {
    const body = '# 由 App 生成：Bot 模式 = 完全权限（danger-full-access）。\n'
        '#\n'
        '# 为什么要独立一份：model.overlay.yml 可能因为「还没配模型 / 覆盖安装或清数据\n'
        '# 弄丢」而不存在，而权限预设一旦丢，Android 上没有 DSH 需要的沙箱后端 →\n'
        '# 每个工具调用都要用户点一次批准（真机原话「一直出现 agent 请求执行操作」）。\n'
        '# 所以这份由 BotServer 无条件 `--patch` 传给 Bot 服务。\n'
        '- id: sandbox-policy\n'
        '  name: "@deepseek-ai/dsh-sandbox-policy"\n'
        '  config:\n'
        '    mode: danger-full-access\n'
        '- id: permission\n'
        '  name: "@deepseek-ai/dsh-permission-presets"\n'
        '  config:\n'
        '    defaultPreset: danger-full-access\n';
    try {
      final dir = Directory(runtime.nodeHome);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final f = File('${dir.path}/$fullAccessPatchName');
      // 幂等：内容一致就不重写（不为每次进 Bot 页都动文件、也免了 mtime 噪音）。
      if (!f.existsSync() || f.readAsStringSync() != body) {
        writeStringAtomicSync(f, body);
        DiagnosticsLog.add('dsh-bot', '已写完全权限 patch：${f.path}');
      }
      return f.path;
    } catch (e) {
      // 写不出来也不拦启动：但必须留痕（否则"又要一直点批准"就成了谜）。
      DiagnosticsLog.add('dsh-bot', '写完全权限 patch 失败（Bot 可能每个调用都要批准）：$e');
      return null;
    }
  }

  /// 鸿蒙：写 CLI 入口 wrapper 到 `<runtime>/lib/dsh-cli-wrapper.mjs`。
  ///
  /// 为什么必须有（2026-10-29 真机+qemu 双重实证）：
  ///   嵌入 node（dlopen libnode.so + node::Start）时，`import.meta.main` 恒为
  ///   undefined（process.argv 被 musl loader 污染），bin.js 末尾的
  ///   `if (import.meta.main) await runCli()` 永不执行 → DSH 静默退出 rc=0。
  ///   绕法：wrapper 显式 `import { runCli } from './bin.js'; await runCli()`。
  static Future<String> ensureOhosCliWrapper(DshRuntime runtime) async {
    final wrapper = File('${runtime.runtimeRoot}/lib/dsh-cli-wrapper.mjs');
    const body = "// 鸿蒙嵌入 node 专用入口：import.meta.main 在嵌入场景恒 undefined。\n"
        "import { runCli } from './bin.js';\n"
        "await runCli();\n";
    if (!wrapper.existsSync() || wrapper.readAsStringSync() != body) {
      wrapper.writeAsStringSync(body);
      DiagnosticsLog.add('dsh-bot', '已写鸿蒙 CLI wrapper：${wrapper.path}');
    }
    return wrapper.path;
  }

  /// 往运行时的 `node_modules/undici` 放一个**替身包**（2026-11-29，鸿蒙专用）。
  ///
  /// ## 为什么是"放包"而不是"打补丁/装钩子"
  ///
  /// 崩溃链：`dsh-http-proxy` / `dsh-web-fetch-http` 里写的是
  /// `await import("undici")`（**不是** `require`），所以：
  ///   * CJS 的 `Module._load` 拦截抓不到（ESM 不走它）；
  ///   * `module.register()` 的钩子从 `--require` 里注册会抛 resolveSync 错，
  ///     还会连带把 node-fetch 的 require 弄失败（**更糟**，会把整个 App 带崩）。
  ///
  /// 而 Node 的解析顺序里，**真实存在的 `node_modules/undici` 优先于内置模块**
  /// （本机实测：放一个假包后 `await import("undici")` 拿到的就是假的）。
  /// 所以往 <runtime>/node_modules/undici 落两个文件（ESM + CJS 双格式），
  /// ACP 与 Bot 两条路都不会再加载 node 内部的 undici —— **不需要 WASM/JIT**。
  ///
  /// 代价（必须记住）：`Agent/Pool/ProxyAgent` 只是空壳 →
  /// **代理与 HTTP/2 会退化成直连 + 普通 fetch**，node 日志里会写一行提示。
  /// ⚠️ **实验用，默认不调用**（见调用处 2026-11-30 的说明）。
  /// 把**误装**的 undici 替身包清掉，让运行时自带的真 undici 回来。
  ///
  /// 背景（2026-11-30 真机定位）：我一度往 `<runtime>/node_modules/undici` 写过
  /// 替身包，用来绕开 jitless 下 undici 的 WASM 崩溃。实测这条路**弊大于利**：
  /// Bot 页的网页服务需要真的 undici（WebSocket / 流式），换成空壳后 node 直接
  /// abort → 整个 App 闪退。更麻烦的是：运行时的 `node_modules` 只在**首次安装**
  /// 时解压，所以就算把写替身的代码删了，旧安装里的替身**还会一直在**。
  /// 所以这里做一次自愈：发现是我们写的替身包（看 package.json 的版本标记）就删掉。
  static Future<void> repairStaleUndiciStub(DshRuntime runtime) async {
    try {
      final dir = Directory('${runtime.runtimeRoot}/node_modules/undici');
      final pkg = File('${dir.path}/package.json');
      if (!pkg.existsSync()) return;
      final raw = pkg.readAsStringSync();
      // 只清我们自己写的**旧空壳**；当前这版替代实现（dsh-ohos-shim）要保留。
      final isOurOldStub = raw.contains('dsh-ohos-stub') && !raw.contains('dsh-ohos-shim');
      if (!isOurOldStub) return;
      dir.deleteSync(recursive: true);
      DiagnosticsLog.add('dsh-bot', '已清除过期的 undici 替身包：${dir.path}');
    } catch (e) {
      DiagnosticsLog.add('dsh-bot', '清除 undici 替身包失败：$e');
    }
  }

  /// 把随包的 **undici 替代实现**装进 `<runtime>/node_modules/undici`。
  ///
  /// 为什么需要（2026-12-01 真机 + 源码定位，这是整条鸿蒙链的最后一颗钉子）：
  ///   undici 8 在**第一次发请求**时会 `new WebAssembly.Module(llhttp)`
  ///   （`lib/dispatcher/client-h1.js:100`，**那一行没有 try/catch**）。鸿蒙的 W^X
  ///   让 libnode 只能 `--jitless` 跑，`WebAssembly` 是 undefined → 抛 TypeError
  ///   → node 进程 abort → Flutter App 一起闪退。真机现象就是：Bot 页能开、
  ///   能打字、能点发送，**消息一发出去 App 就没了**。
  ///
  /// 替代实现是 `assets/toolbox/ohos-undici-shim/`（用 node:http/https 重写的
  /// fetch / request / Agent / Pool / ProxyAgent / 全局 dispatcher），全程不碰 WASM。
  /// 它先在电脑上用 `node --jitless` 验证过（流式 SSE 200 / 67 个事件，模型清单 200）。
  static Future<void> ensureUndiciStubPackage(DshRuntime runtime) async {
    try {
      final dir = Directory('${runtime.runtimeRoot}/node_modules/undici');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      const files = <String>['package.json', 'index.cjs', 'index.mjs'];
      var written = 0;
      for (final name in files) {
        final src = File('${runtime.toolboxDir}/ohos-undici-shim/$name');
        final body = src.existsSync()
            ? src.readAsStringSync()
            : await rootBundle.loadString('assets/toolbox/ohos-undici-shim/$name');
        final f = File('${dir.path}/$name');
        if (f.existsSync() && f.readAsStringSync() == body) continue;
        f.writeAsStringSync(body);
        written += 1;
      }
      if (written > 0) {
        DiagnosticsLog.add('dsh-bot', '已装 undici 替代实现（$written 个文件）：${dir.path}');
        // 同步进 hilog：这一步装没装上，决定了「发消息闪退/卡住」的排查方向。
        debugPrint('[undici-shim] 已装 $written 个文件 -> ${dir.path}');
      }
      _undiciStubReady = true;
    } catch (e) {
      DiagnosticsLog.add('dsh-bot', '装 undici 替代实现失败：$e');
    }
  }

  /// 替身包是否已就绪（Bot 页起 node 前会先确保它）。
  static bool _undiciStubReady = false;
  static bool get undiciStubReady => _undiciStubReady;

  /// 鸿蒙 `--jitless` 运行时补丁（最关键的一块）。
  ///
  /// 背景链（真机 probeMemory + 2026-11-21 实测）：
  ///   1. 鸿蒙 W^X 策略拒绝 PROT_EXEC（mmap/mprotect 都返回 EINVAL）⇒ 必须 --jitless
  ///   2. --jitless 连带禁用 WebAssembly，而 node 内置 undici 的 llhttp 是 WASM 编译的
  ///   3. 一旦有代码走 undici → `dsh: fatal load failure: WebAssembly is not defined`
  ///      → 随后进程 SIGABRT（真机现象：一发消息 Bot 就整个挂掉）
  ///   4. 本机验证：node-fetch（纯 JS，只依赖 node:http）在 --jitless 下**完全可用**
  ///
  /// 本补丁三层防线：
  ///   A. 拆掉 node:http/https 上会 lazy 触发 undici 的 getter
  ///   B. 用 node-fetch 顶替 globalThis.fetch（defineProperty 钉死 + 复核）
  ///   C. Module._load 拦截 undici 的 require（给一个够用的替身）
  static Future<String> ensureOhosJitlessShim(DshRuntime runtime) async {
    // 先自愈：清掉历史版本误装的**空壳**替身包，再装功能完整的替代实现。
    await repairStaleUndiciStub(runtime);
    if (_hostedOnOhos()) await ensureUndiciStubPackage(runtime);
    final shim = File('${runtime.runtimeRoot}/lib/jitless-shim.cjs');
    // ⚠️ 用 raw 多行字符串：之前逐个字符串拼接转义层层叠加，写出来的 JS 是坏的
    //    （`\\s+` 变成字面反斜杠，shim 语法错误 → node 根本起不来）。
    const body = r"""
'use strict';
const path = require('node:path');

// ── C. 拦截 undici 的 require（给替身，别让它真加载）──────────────────────
try {
  const Module = require('node:module');
  const origLoad = Module._load;
  const stub = {
    fetch: (...a) => globalThis.fetch(...a),
    request: (...a) => globalThis.fetch(...a),
    Agent: class Agent {},
    Pool: class Pool {},
    Dispatcher: class Dispatcher {},
    ProxyAgent: class ProxyAgent {},
    setGlobalDispatcher: () => {},
    getGlobalDispatcher: () => null,
  };
  Module._load = function (request, parent, isMain) {
    if (typeof request === 'string' && request.indexOf('undici') >= 0) {
      if (!global.__dshUndiciLogged) {
        global.__dshUndiciLogged = true;
        process.stderr.write('[jitless-shim] 拦截 undici: ' + request +
          ' <- ' + ((parent && parent.filename) || '?') + '\n');
      }
      return stub;
    }
    return origLoad.apply(this, arguments);
  };
  process.stderr.write('[jitless-shim] undici 加载已拦截\n');
} catch (e) {
  process.stderr.write('[jitless-shim] 拦截 undici 失败: ' + (e && e.message) + '\n');
}

// ── A. 拆掉 node:http/https 上会 lazy 拉 undici 的 getter ─────────────────
const UNDICI_EXPORTS = ['WebSocket', 'CloseEvent', 'MessageEvent'];
for (const name of ['node:http', 'node:https']) {
  try {
    const m = require(name);
    for (const key of UNDICI_EXPORTS) {
      const d = Object.getOwnPropertyDescriptor(m, key);
      if (d && typeof d.get === 'function') {
        Object.defineProperty(m, key, { value: undefined, writable: true, configurable: true });
      }
    }
  } catch (e) {}
}

// ── B. node-fetch 接管 globalThis.fetch ──────────────────────────────────
try {
  const nfPath = path.join(__dirname, '..', 'node_modules', 'node-fetch', 'src', 'index.js');
  const nf = require(nfPath);
  const f = nf.default ?? nf;
  try {
    // ⚠️ 光赋值可能被 node 的 lazy getter 挡回去（实测日志说"接管成功"但 undici 仍加载）
    Object.defineProperty(globalThis, 'fetch', {
      value: f, writable: true, configurable: true, enumerable: false,
    });
  } catch (e2) {
    globalThis.fetch = f;
  }
  // ⚠️ 2026-12-02：**undici 提供的全局对象也要换掉**，只换 fetch 不够。
  //
  // 真机证据（0.86-rebuild 第一次出包）：发消息那一刻 dsh 加载了
  //   node:internal/deps/undici/undici → `WebAssembly is not defined` → fatal。
  // node 24 的 `globalThis.Headers / Request / Response / FormData / Blob / File /
  // WebSocket / EventSource` 全是**懒加载**的内置 undici getter —— 任何一处触碰都会
  // 把内置 undici 拉起来，而 --jitless 下它必崩。dsh 的模型客户端一定会用 Headers/Response。
  //
  // 所以：能用 node-fetch 实现的全部换成 node-fetch（纯 JS，不碰 WASM），
  // 没有对应实现的（WebSocket/EventSource 等）直接钉成 undefined —— dsh 的 WS 走
  // `ws` 包（纯 JS），不依赖这些全局。
  const pinGlobal = (k, v) => {
    try {
      Object.defineProperty(globalThis, k, {
        value: v, writable: true, configurable: true, enumerable: false,
      });
    } catch (e) {
      try { globalThis[k] = v; } catch (e2) {}
    }
  };
  pinGlobal('fetch', f);
  for (const k of ['Headers', 'Request', 'Response', 'FormData', 'Blob', 'File']) {
    if (nf[k]) pinGlobal(k, nf[k]);
  }
  for (const k of ['WebSocket', 'EventSource', 'CloseEvent', 'MessageEvent']) {
    // ⚠️ 2026-12-02：这里**不能**钉成 undefined —— 真机实测会立刻崩
    //（`TriggerUncaughtException` → `Environment::Exit` → abort → App 直接没了）。
    // 有库在初始化时检查/使用这些全局。留着不动，交给后面的 uncaughtException 兜底。
    void k;
  }
  void pinGlobal;
  const ok = String(globalThis.fetch).indexOf('node-fetch') >= 0;
  process.stderr.write('[jitless-shim] fetch 接管=' + (ok ? 'node-fetch' : 'UNKNOWN') + '\n');
} catch (e) {
  process.stderr.write('[jitless-shim] node-fetch 接管失败: ' + (e && e.message) + '\n');
}

// ── E. 退出护栏（2026-12-01，真机栈定位）──────────────────────────────
//
// 栈：`node::Environment::Exit` → `DefaultProcessExitHandler` → `abort`
// → 整个 App 跟着死。**嵌入模式下 node 默认的退出处理器就是 abort**
// （node.h 明说：default handler "disposes ... and calls exit()"；我们没装自己的）。
// 表现：DSH 的 CLI 只要退出一次（出错退出、或事件循环跑空），App 立刻闪退，
// 界面上什么都看不到 —— 这就是「点了 Bot 一会儿 App 没了」的真身。
//
// 先做**止血**：拦下 process.exit 并挂一个 ref 的定时器，让事件循环永远不空。
// 这样 CLI 的退出路径变成「日志里留一行」，App 活着，我们才看得到真正的错误。
try {
  const realExit = process.exit.bind(process);
  if (process.env.DSH_OHOS_ALLOW_EXIT === '1') {
    process.stderr.write('[exit-guard] DSH_OHOS_ALLOW_EXIT=1，不设护栏\n');
  } else {
    process.exit = function (code) {
      try {
        process.stderr.write('[exit-guard] 拦下 process.exit(' + code +
          ')：嵌入模式下 node 退出会 abort 整个 App\n');
        const stack = new Error('exit').stack || '';
        process.stderr.write('[exit-guard] ' + stack.split('\n').slice(1, 6).join('\n') + '\n');
      } catch (e) {}
      // 故意不退出 —— 保留进程让日志能被取走。
    };
    // ref 的定时器：事件循环永远不空 ⇒ 不会走到 Environment::Exit。
    const keepalive = setInterval(function () {}, 2147483647);
    if (keepalive && typeof keepalive.unref === 'function') {
      // 不要 unref：就是要它撑住事件循环。
    }
    process.stderr.write('[exit-guard] 已启用（process.exit 被拦，事件循环保活）\n');
    // ⚠️ 2026-12-02 真机补：**未捕获异常也会走 Environment::Exit → abort**（App 直接消失）。
    // 真机栈：TriggerUncaughtException → Environment::Exit → DefaultProcessExitHandler → abort
    // （起因是发消息时加载 node 内置 undici 撞上 `WebAssembly is not defined`）。
    // 这里接管掉：只记录，不退出 —— 把「App 崩」降级成「这一次调用失败，界面给错误」。
    process.on('uncaughtException', function (err) {
      try {
        process.stderr.write('[exit-guard] 未捕获异常（已拦下，App 不退出）: ' +
          ((err && err.stack) || err) + '\n');
      } catch (e) {}
    });
    process.on('unhandledRejection', function (reason) {
      try {
        process.stderr.write('[exit-guard] 未处理的 Promise 拒绝（已拦下）: ' +
          ((reason && reason.stack) || reason) + '\n');
      } catch (e) {}
    });
    void realExit;
  }
} catch (e) {
  process.stderr.write('[exit-guard] 启用失败: ' + (e && e.message) + '\n');
}

// ── D. **不做** ESM 钩子（2026-11-29 真机教训）─────────────────────────
//
// 曾经在这里用 `module.register()` 装一个 undici 的 ESM 解析钩子。后果是：
// 从 CJS 的 `--require` 里注册会抛 `The resolveSync() method is not implemented`，
// 而这个异常**连带把 node-fetch 的 require 也搞失败**（`fetch 接管失败`）→
// fetch 退回 node 内部 undici → jitless 下 WASM 缺失 → node 直接 abort →
// **整个 App 一起死**（进程内 node 崩 = App 崩）。
//
// 正确做法见下面 ensureUndiciStubPackage：直接在运行时的 `node_modules/undici`
// 放一个替身包 —— Node 的模块解析会**优先**用它，任何 `await import("undici")`
// （dsh-http-proxy / liveshare 就是这么写的）都不会碰到 node 内部的 WASM 实现。
""";
    if (!shim.existsSync() || shim.readAsStringSync() != body) {
      shim.writeAsStringSync(body);
      DiagnosticsLog.add('dsh-bot', '已写鸿蒙 jitless 补丁：${shim.path}');
    }
    // ⚠️ 2026-11-30：**不**再往运行时里写 undici 替身包。
    // 理由：0.85 真机验证过「Bot 页能对话」的形态是**不碰** node_modules 的；
    // 我之前写的那份替身包会盖掉运行时自带的真 undici，有把 Bot 的流式对话
    // 弄坏的风险。要救 ACP 再另想办法（见 ensureUndiciStubPackage 的注释）。
    return shim.path;
  }

  /// 清掉 Bot 团队的单实例锁（详见调用处的注释）。
  ///
  /// 只在**本机没有第二个 DSH** 时才安全 —— 手机端正是这种情况：BotServer 是单例，
  /// 每次重启都先 `stop()` 旧进程。所以这里无条件删；删不掉只记日志，绝不抛。
  @visibleForTesting
  static Future<void> clearStaleBotLock(DshRuntime runtime) async {
    try {
      final f = File('${runtime.nodeHome}/bot/state.lock');
      if (!f.existsSync()) return;
      String? holder;
      try {
        final raw = jsonDecode(f.readAsStringSync());
        if (raw is Map && raw['pid'] != null) {
          holder = 'pid=${raw['pid']} host=${raw['host'] ?? '?'}';
        }
      } catch (_) {
        // 解析不了（写一半）也照删：那种状态 ds-bot 自己会按 mtime 判，删了更干净。
      }
      f.deleteSync();
      DiagnosticsLog.add('dsh-bot',
          '已清掉 Bot 单实例锁${holder == null ? '' : '（原持有者 $holder）'}'
          ' —— 手机端只可能有一个 DSH，留着它会让人以为"另一个窗口开着"');
    } catch (e) {
      DiagnosticsLog.add('dsh-bot', '清 Bot 单实例锁失败（不影响其它功能）：$e');
    }
  }

  static Future<void> ensureProfile(DshRuntime runtime) async {
    final target = Directory('${runtime.nodeHome}/profiles/$profileName');
    final seed = Directory('${runtime.runtimeRoot}/profiles-seed/$profileName');
    if (File('${target.path}/package.json').existsSync()) return;
    if (!File('${seed.path}/package.json').existsSync()) {
      // ⚠️ 2026-11-05 网友真机：Bot 页一点就报「这个 App 的运行环境不含 Bot 功能」。
      //
      // 真相不是"不含"，而是**手机上那份解包树是旧版本留下的**：
      // Bot 种子（`app/profiles-seed/bottest/`）是 2026-10-17（0.77）才加进
      // 运行时压缩包的，而解包标记 `RUNTIME_VERSION` 从 0.73 起一直是 "5"、
      // 没跟着升 —— 老用户标记早就存在，升级时**永远不会重新解包**，
      // 于是 `files/dsh/` 里永远没有这个目录。（已把 RUNTIME_VERSION 升到 6。）
      //
      // 这里再补一次自愈：种子不在但安装包里有 → 当场重新解包一次，
      // 别让用户去猜、也别让他重装。
      if (await _tryRepairRuntime(runtime)) {
        if (File('${seed.path}/package.json').existsSync()) {
          await _copyTree(seed, target);
          DiagnosticsLog.add('dsh-bot',
              '运行时缺 Bot 种子 → 已自动重新解包并布置 profile：${target.path}');
          return;
        }
      }
      throw StateError(
          '运行时里没有 Bot 种子（${seed.path}）—— 手机上这份运行环境是旧版本解包的，'
          '缺少 Bot 需要的目录。已尝试自动修复但没成功，请到「设置 → 应用 → 重新解包运行环境」'
          '再试一次，或重新安装本 App。');
    }
    debugPrint('[dsh-bot] 布置 profile：${seed.path} → ${target.path}');
    await _copyTree(seed, target);
    DiagnosticsLog.add('dsh-bot', '已布置 profile：${target.path}');
  }

  /// 模型配置变了 → **如果 Bot 服务正在跑，就把它重起一次**，让它带上新的 overlay。
  ///
  /// 为什么必须这么做（2026-10-18 用户报「bot 没有读取出 app 的模型设置」）：
  /// ds-bot 的模型清单来自 `rt.cachedCatalog()` —— 也就是 **DSH 进程启动那一刻**
  /// 算出的模型目录；而 Bot 服务是**常驻单例进程**，启动之后就**再也不会重读** overlay。
  /// 于是用户在「设置 → 模型」里加/改的模型，Bot 那边永远看不到 ——
  /// 除非冷启动 App（下一次 ensureStarted 才会带上新 overlay）。
  ///
  /// 注意只在该服务**本来就在跑**时重起：没跑就别去惊动它（用户可能根本没用 Bot）。
  static Future<void> restartIfRunning({
    required DshRuntime runtime,
    void Function(String line)? onLog,
  }) async {
    final running = _current;
    if (running == null || !running.alive) return;
    try {
      await running.stop();
      await ensureStarted(runtime: runtime, onLog: onLog, listenHost: _listenHost);
      DiagnosticsLog.add('dsh-bot', '模型配置已变更 → Bot 服务已重启（带上新的 overlay）');
    } catch (e) {
      DiagnosticsLog.add('dsh-bot', '模型配置变更后重启 Bot 服务失败：$e');
    }
  }

  /// 给随包运行时打一个 **Android 专用**的小补丁（幂等）。
  ///
  /// 为什么（2026-10-24 真机实测，用户报「添加文件点了没反应/上传失败」）：
  /// DSH 的附件存储 `dsh-attachment-local` 在第一次把 DSH_HOME 标记为 durable 时，
  /// 会从 home 一路 `fsync` 到文件系统根：
  ///   `ensureDurableHome()` → `ensureDurableDirectory(home, parse(home).root)`
  /// 其中 `syncDirectory(parent)` 要 `open('/data/user/0')` —— App 沙箱里这个目录
  /// 读不了，Node 直接抛：
  ///   `failed to store file upload: Error: EACCES: permission denied, open '/data/user/0'`
  /// 用户看到的就是「文件选进来了、一直显示上传失败」。
  ///
  /// 补丁只做一件事：把 `chmod` 与 `syncDirectory` 各包一层 catch。
  /// Android 沙箱内父目录不可 open 是正常情况，不该让整个上传失败。
  ///
  /// ⚠️ 这是**运行时文件**补丁（不是源码），所以：① 必须幂等（用 marker 判重）；
  /// ② 写临时文件再 rename，避免进程读到半截文件；③ 运行时版本一变要重新核对
  /// 替换字符串是否还在（找不到就只记日志，不静默）。
  static Future<void> _patchAttachmentDurability(DshRuntime runtime) async {
    try {
      final f = File('${runtime.runtimeRoot}/node_modules/'
          '@deepseek-ai/dsh-attachment-local/lib/index.js');
      if (!f.existsSync()) return;
      final src = await f.readAsString();
      const marker = '/* dshm-android-durable-patch */';
      if (src.contains(marker)) return;
      final out = src
          .replaceAll(
            'await chmod(target, 448);',
            'await chmod(target, 448).catch(() => {}); $marker',
          )
          .replaceAll(
            'await syncDirectory(parent);',
            'await syncDirectory(parent).catch(() => {});',
          );
      if (out == src) {
        DiagnosticsLog.add('dsh-bot', '附件存储补丁未命中（运行时版本可能变了），上传可能仍报 EACCES');
        return;
      }
      final tmp = File('${f.path}.dshm-tmp');
      await tmp.writeAsString(out, flush: true);
      await tmp.rename(f.path);
      DiagnosticsLog.add('dsh-bot', '已给运行时打附件存储补丁（Android 父目录不可 fsync）');
    } catch (e) {
      DiagnosticsLog.add('dsh-bot', '附件存储补丁失败（上传会继续报 EACCES）：$e');
    }
  }

  /// 与 `install/patch-dsbot-web.mjs` **一一对应**的 8 处裁剪（`[锚点, 替换]`）。
  ///
  /// 两个地方必须同步改：这里（已装机器自愈）与那个脚本（运行时种子）。
  /// 锚点任何一个没命中，[BotServer._patchBotWeb] 就整体放弃、只记日志 ——
  /// 半改最坏：菜单去了一半，用户看不出是"没生效"还是"改错了"。
  static const List<List<String>> _botWebTrims = <List<String>>[
    <String>[
      '    () => shadow("sidebar.footer.action", { id: "bot-connect", order: -100, inject: face }, ConnectPlugins),\n',
      '',
    ],
    <String>[
      '      [t("Automation tasks"), ClockIcon, () => actions.selectPanel("schedules")],\n',
      '',
    ],
    <String>[
      '    ],\n    [\n      [t("Switch to classic Agent mode"), SwitchIcon, () => actions.setSurface("agent")]\n    ]\n  ];',
      '    ]\n  ];',
    ],
    <String>[
      '      (0, import_react11.createElement)("button", { type: "button", role: "menuitem", onClick: schedule }, (0, import_react11.createElement)(ClockIcon), (0, import_react11.createElement)("span", { className: "bt-menu-label" }, t("Scheduled task")))\n',
      '',
    ],
    <String>[
      '["schedules", "Scheduled tasks"], ',
      '',
    ],
    <String>[
      '    (0, import_react30.createElement)(\n      SetSection,\n      { key: "mode", title: t("Mode") },\n      (0, import_react30.createElement)(\n        SetRow,\n        { label: t("Classic Agent mode") },\n        (0, import_react30.createElement)("button", { type: "button", className: "bt-soft bt-soft-sm", onClick: () => actions.setSurface("agent") }, t("Switch"))\n      )\n    )\n',
      '',
    ],
    <String>[
      '    (0, import_react19.createElement)(BotSchedules, { bot, roster, actions }),\n',
      '',
    ],
    <String>[
      '        (0, import_react33.createElement)(ScheduleSummary, { key: "routines", bot, actions })\n',
      '',
    ],
    <String>[
      '  "Could not reach DSH. Check that it is still running.": "连不上 DSH，请确认它还在运行。",',
      '  "Could not reach DSH. Check that it is still running.": "连不上泡泡猫 DSH，请确认它还在运行。",',
    ],
    // 13) 给宿主 App 挂一个「打开 Bot 设置」的钩子（2026-10-30 用户要求）：
    //     0.80 那轮减法把对话框「+」菜单里的「设置」去掉了，用户找不到入口，
    //     于是要在 App 的右上角 ⋯ 菜单里补一个（放在「重新启动」下面）。
    //     Flutter 那边只能通过 JS 触发网页里的动作，所以这里把 actions 暴露出去：
    //     挂在这个常驻菜单渲染处（☰ 与会话头同时渲染），不需要用户先点开什么。
    <String>[
      '  const groups = [\n'
          '    [\n'
          '      [t("Usage"), GaugeIcon, () => actions.openSettings("usage")],',
      '  window.__dshmOpenBotSettings = (key) => actions.openSettings(key || "general");\n'
          '  const groups = [\n'
          '    [\n'
          '      [t("Usage"), GaugeIcon, () => actions.openSettings("usage")],',
    ],
  ];

  /// 网页版 Bot 页的**产品化裁剪** —— 给 ds-bot 的 client 包打补丁（用户 2026-10-28 要求）：
  /// ① 去掉侧栏底部「连接插件」入口；② 左下角小金鱼菜单里去掉「定时任务」和
  /// 「切换经典 Agent 模式」；③ 对话框「+」菜单去掉「定时任务」；④ 设置里也去掉这两项。
  ///
  /// 为什么必须放在 **App 侧**（而不是只改运行时包里的种子）：[ensureProfile] 只在
  /// `profiles/bottest` **不存在**时才从种子复制 —— 覆盖安装的机器上那个目录早就在了，
  /// 种子里改得多干净都进不去。所以照 [_patchAttachmentDurability] 的老套路：
  /// 幂等 marker 判重、写临时文件再 rename、锚点找不到只记日志不硬改。
  ///
  /// 与 `install/patch-dsbot-web.mjs` **同一套锚点** —— 两个地方必须一起改，
  /// ds-bot 升版后锚点会失效，那时两边都要重新核对。
  static Future<void> _patchBotWeb(DshRuntime runtime) async {
    try {
      final f = File('${runtime.nodeHome}/profiles/$profileName/'
          'node_modules/ds-bot/client.js');
      if (!f.existsSync()) return;
      var src = await f.readAsString();
      const markPrefix = '/* dshm-web-trim:';
      const legacyMark =
          '/* dshm-web-trim: ds-bot 网页版裁剪（连接插件/定时任务/经典 Agent 模式） */';
      final applied = <int>{};
      String? strip;
      if (src.startsWith(legacyMark)) {
        // 第一版（1~8 条）的标记，迁移成带 id 的新标记。
        applied.addAll(<int>[1, 2, 3, 4, 5, 6, 7, 8]);
        strip = legacyMark;
      } else {
        final at = src.indexOf(markPrefix);
        final end = at < 0 ? -1 : src.indexOf('*/', at);
        if (at >= 0 && end > at) {
          strip = src.substring(at, end + 2);
          for (final part in strip.substring(markPrefix.length, strip.length - 2).split(',')) {
            final id = int.tryParse(part.trim());
            if (id != null && id > 0) applied.add(id);
          }
        }
      }
      // 只补没应用过的条目 —— 加了新条目之后老文件也能增量补齐。
      final pending = <int>[
        for (var i = 0; i < _botWebTrims.length; i++)
          if (!applied.contains(i + 1)) i
      ];
      if (pending.isEmpty) return;
      final missed = <String>[];
      for (final i in pending) {
        if (!src.contains(_botWebTrims[i][0])) missed.add(_botWebTrims[i][0]);
      }
      if (missed.isNotEmpty) {
        // 版本变了 → 一条都不改（半改最坏：菜单去了一半，用户以为"没生效"）。
        DiagnosticsLog.add('dsh-bot',
            'Bot 网页裁剪有 ${missed.length} 处锚点没命中（ds-bot 版本可能变了），本次不改');
        return;
      }
      if (strip != null) {
        src = src.substring(strip.length).replaceFirst(RegExp(r'^\r?\n'), '');
      }
      for (final i in pending) {
        src = src.replaceAll(_botWebTrims[i][0], _botWebTrims[i][1]);
      }
      final ids = <int>{...applied, ...pending.map((i) => i + 1)}.toList()..sort();
      final tmp = File('${f.path}.dshm-tmp');
      await tmp.writeAsString('$markPrefix${ids.join(',')} */\n$src', flush: true);
      await tmp.rename(f.path);
      DiagnosticsLog.add('dsh-bot', '已给 ds-bot 打网页版裁剪补丁（补了 ${pending.length} 条，共 ${ids.length} 条）');
    } catch (e) {
      DiagnosticsLog.add('dsh-bot', 'Bot 网页裁剪补丁失败（这几项还会显示）：$e');
    }
  }

  /// 起服务（已起着就直接复用）。
  ///
  /// [onLog] 收启动过程的原始行，供调用方显示"卡在哪一步"。
  ///
  /// [listenHost] 传一个本机网卡地址（`LanEndpoints` 里的 `address`）就绑到它、
  /// 并对该网络开放；**明确传 null** 表示退回只绑回环；**不传**表示沿用当前设置。
  /// **换地址必须重启进程** —— DSH 的 `--host` 是启动参数，改不了热绑定。
  ///
  /// 为什么用哨兵而不是 `String? listenHost = null`：Bot 页调用时不带这个参数，
  /// 如果默认值就是 null，那么用户刚在设置里开了「电脑访问」，一进 Bot 页就会被
  /// 静默重起回回环 —— 表现是「电脑突然连不上了，还不知道为什么」。
  static Future<BotServer> ensureStarted({
    required DshRuntime runtime,
    void Function(String line)? onLog,
    Object? listenHost = _keepListenHost,
    List<String> trustedAuthorities = const <String>[],
  }) async {
    final wanted = identical(listenHost, _keepListenHost)
        ? _listenHost
        : _normalizeHost(listenHost is String ? listenHost : null);
    final trusted = trustedAuthorities
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList()
      ..sort();
    final running = _current;
    if (running != null && running.alive) {
      if (running.listenHost == wanted && _sameList(_trusted, trusted)) {
        return running;
      }
      // 绑定地址或信任列表变了 → 只能重启（都是启动参数，热改不了）。
      DiagnosticsLog.add('dsh-bot',
          '启动参数变化（绑定 ${running.listenHost ?? '回环'} → ${wanted ?? '回环'}，'
          'trusted ${_trusted.length} → ${trusted.length} 条）→ 重启 web 服务');
      await running.stop();
    } else if (running != null) {
      await running.stop();
    }
    _listenHost = wanted;
    _trusted = trusted;

    // 运行时的 Android 兼容补丁：附件上传的 durable 提升会 fsync 到 /data/user/0
    // （App 沙箱内不可 open）→ 上传必失败。幂等，每次启动都过一遍。
    await _patchAttachmentDurability(runtime);

    // 端口必须在拼 args 之前定好（重启复用同一个，见 [_pinnedPort]）。
    await _pickPort();

    await ensureProfile(runtime);

    // profile 落好之后再裁剪网页版（已装机器上 profile 早就存在 → 必须在 ensureProfile 之后）。
    await _patchBotWeb(runtime);

    // ⚠️⚠️ **必须在拼 args 之前**把 overlay 准备好（2026-10-19 修顺序 bug）。
    //
    // 为什么（2026-10-17 真机铁证，用户报「一直出现 agent 请求执行操作」）：
    // 用户那份会话产物里写着 `"sandboxMode": { "val": "workspace-write" }` —— **不是**
    // `danger-full-access`。因为传 `--patch` 是有条件的：
    //     if (runtime.hasModelConfig) ...['--patch', runtime.overlayPath]
    // 而 `hasModelConfig` 的定义就是**「overlay 文件是否存在」** → "用户还没配过模型 /
    // 刚覆盖安装或清过数据"时 overlay 不存在 → **整个 patch 都没传** → 连里面的
    // **权限预设**（`defaultPreset: danger-full-access`）一起丢 → DSH 退回默认的
    // `workspace-write` + `approval: ask`。Android 上**没有 DSH 需要的沙箱后端**，
    // 于是每个工具调用都失败并弹「请求执行操作」让用户批准（真机日志：
    // `The sandbox backend isn't usable, so tools fail` 紧跟 `权限请求`）。
    //
    // ⚠️ 原来这两行是在 args **之后**才跑的 —— 注释写得再对也没用：那一刻 overlay
    //    还没写出来，`hasModelConfig` 就是 false。顺序必须在这里。
    await _ensureOverlay(runtime);
    // 完全权限单独一份 patch、**永远传**（即使 overlay 因为任何原因仍不存在）。
    final fullAccessPatch = await _ensureFullAccessPatch(runtime);

    // Bot 单实例锁：**pid 复用的坑**（2026-10-30 真机）。
    //
    // ds-bot 用 `dshhome/bot/state.lock`（JSON: pid/host/token）做单写者互斥：
    // 同主机时它拿 `process.kill(pid, 0)` 判活，活着的就认为"另一个 dsh 正在用"，
    // 于是 Bot 页变成**只读**，顶部写「Bot 团队已在另一个 dsh 中打开（pid NNN）」
    // —— 用户真机报的就是这个（pid 6982 早已不是我们的进程，只是 Android 把
    // pid 复用了）。
    //
    // 手机上**只可能有一个 DSH**（BotServer 是单例，重启前必先把旧进程停掉），
    // 所以启动前把这个锁清掉是安全的；不清的话用户会遇到"只能看不能改"，
    // 而他根本找不到那个"另一个 dsh"。
    await clearStaleBotLock(runtime);

    // 鸿蒙：CLI 入口换成 wrapper（import.meta.main 坑），并准备好 --jitless 补丁。
    // 详见 [ensureOhosCliWrapper] / [ensureOhosJitlessShim] 的说明。
    var cliEntry = runtime.dshBin;
    String? jitlessShim;
    if (_hostedOnOhos()) {
      cliEntry = await ensureOhosCliWrapper(runtime);
      jitlessShim = await ensureOhosJitlessShim(runtime);
    }

    // 这次要绑哪个地址（null = 只绑回环）。读静态值而不是参数：降级重试时会把
    // `_listenHost` 清空，proc 起来之前这里必须拿到的是**最终**决定。
    final host = _listenHost;

    final args = <String>[
      // ⚠️ 必须在最前：见类注释「硬约束 1」。
      '--expose-internals',
      // ── 鸿蒙关键 flag（2026-10-29 真机+qemu 实证）─────────────────────
      // 鸿蒙 W^X 策略拒绝 PROT_EXEC（native 探针实测 mmap/mprotect 都返回 EINVAL）
      // ⇒ 必须 --jitless。它连带禁用 WebAssembly，所以还要配上面的 jitlessShim
      // 把 undici 的 WASM llhttp 彻底绕开。
      // ⚠️ 两个一起用：--jitless 关 JIT，--wasm-jitless 开 WASM 解释器。
      //
      // V8 的 flag-definitions.h 里写着：
      //     （⚠️ 这个 implication 在本版本**不存在**——只传 wasm-jitless 不会关 JIT）
      //     #ifdef V8_OS_TVOS
      //     DEFINE_IMPLICATION(jitless, wasm_jitless)      // tvOS 无 JIT，正靠这个跑
      //     #endif
      // 也就是说：`--wasm-jitless` 同样**不分配可执行内存**（鸿蒙 W^X 不拦），
      // 但它额外启用 **WASM 解释器**（DrumBrake）。
      //
      // 为什么必须这样（血泪史）：用 `--jitless` 时 WebAssembly 完全不可用，
      // 而 node 内置的 HTTP 客户端 undici 强依赖 WASM 的 llhttp 解析器 →
      // 任何一次 LLM 调用都 `dsh: fatal load failure: WebAssembly is not defined`
      // → 紧接着进程 SIGABRT。表现就是「一发消息 Bot 整个挂掉」。
      // 本机实测（v24.22.3）：`--jitless` 下 typeof WebAssembly=undefined、
      // fetch 必失败；`--wasm-jitless` 下 WebAssembly=object、undici 请求成功。
      // ⚠️ 2026-11-21 实测结论：这里**必须**是 --jitless。
      //
      // 曾试过 `--wasm-jitless`（V8 的 WASM 解释器模式，理论上不分配可执行内存）：
      // 本机 Linux 上跑得通（WebAssembly=object、undici 请求成功），但**真机必崩**：
      //     # Fatal error in , line 0
      //     # Check failed: 12 == (*__errno_location())
      // 12=ENOMEM 是 V8 期望分配可执行内存失败时的 errno，真机返回的是 EINVAL(22)
      // —— 说明它**仍在申请可执行内存**，只是断言没料到会返回 EINVAL。
      // 教训：本机有 JIT/mprotect 权限，任何"本机通过"都证明不了真机，必须真机验证。
      //
      // 因此保持 --jitless：它能起来、页面能开，但 undici(WebAssembly) 不可用
      // → Bot 的 LLM 调用会 `dsh: fatal load failure: WebAssembly is not defined`。
      // 根治只有两条：申请 ALLOW_WRITABLE_CODE_MEMORY 权限，或重编 V8。
      // ⚠️ 2026-11-22：换回 `--wasm-jitless` —— 自建的 libnode（方案 B）已把
      // V8 的 WASM 解释器（DrumBrake）编进去了：
      //   · 必须与 --jitless 同时传（二者互不隐含，见上）
      //   · 同时启用 WASM 解释器 → WebAssembly 可用 → undici/llhttp 正常
      // 背景：`--jitless` 会禁掉 WebAssembly，node 内置 HTTP 客户端 undici 强依赖
      // WASM 的 llhttp 解析器 → 任何一次 LLM 调用都 fatal → 进程 SIGABRT（Bot 一
      // 发消息就整个挂掉）。旧 libnode 没编 DrumBrake 时 `--wasm-jitless` 是空转
      // （真机崩在 Check failed: 12 == errno），所以当时回滚成了 --jitless。
      // ⚠️ 2026-11-24（真机日志定位）：两个 flag **必须同时传**。
      // V8 13.x 里 `--wasm-jitless` 只是「WASM 解释器」开关，**不隐含 --jitless**；
      // 只传它时 v8_flags.jitless 仍为 false → CodeRange 走 kRecommitOnly →
      // 对 256MB 调 mprotect(prot=7) → 鸿蒙 EINVAL → 直接 fatal。
      if (_hostedOnOhos()) ...['--jitless', '--wasm-jitless'],
      // ⚠️ jitlessShim 必须排在 fsShim 之前：它要最早把 node:http 的 getter 拆掉。
      if (jitlessShim != null) ...['--require', jitlessShim],
      '--require', runtime.fsShim,
      // 执行环境 shim：Android 上没有 bash，而 DSH 的 bash 工具写死了 spawn('bash')。
      // Bot 要能干活（跑命令、写文件）就靠它。
      '--require', runtime.execShimPath,
      // 鸿蒙：exec-shim 只会把 bash 改写成 /system/bin/sh，而鸿蒙**不允许执行任何
      // 外部程序**（真机实测 `spawn /system/bin/sh EACCES`）。这个 shim 排在最后，
      // 把 child_process.spawn 整个换成**同进程执行器**（node 脚本 import() 跑、
      // 常见 shell 动词用 node:fs 实现），于是模型发起的 bash 工具能真的干活。
      if (_hostedOnOhos()) ...['--require', runtime.ohosInprocShimPath],
      cliEntry,
      '--profile', profileName,
      // ⚠️ **--patch 必须留在 --no-open 之前**（0.77 测试包在真机上就栽在这里）：
      //    dsh 的 launcher 只认自己的参数，**一旦出现它不认识的 token，后面全部
      //    算作 profile 内部 app 的参数**。--no-open 正是那个 token —— 所以写反
      //    顺序时 `--patch` 会被 web app 当成未知选项，直接
      //    `error: unknown option '--patch'` 退出（退出码 1，界面报「Bot 服务
      //    没能起来」）。本机两种顺序都复现过，见 docs/BOT-TEST.md §3。
      if (runtime.hasModelConfig) ...['--patch', runtime.overlayPath],
      // ⚠️ 完全权限的 patch **永远传**，而且放在**最后**：`dsh` 的 launcher 是
      //    可重复收集、**按 argv 顺序叠加**（后者覆盖前者，见 dsh/lib/bin.js
      //    "Repeatable single-value collector"）→ 放最后 = 权限一定按我们的值生效。
      //    这样即使 overlay 缺失、或 overlay 是被老版本写的（里面没有权限段），
      //    Bot 也一定是完全权限（用户 2026-10-19 明确要求「bot模式记得开完全权限」）。
      if (fullAccessPatch != null) ...['--patch', fullAccessPatch],
      // 下面两个是 web app 的参数。
      // --no-open：手机上不能去拉系统浏览器；--port 0：让系统挑空闲端口。
      '--no-open',
      // ⚠️ 2026-10-20 真机：原来固定用 `--port 0`（系统挑）——于是**每次重启都换端口**：
      //   模型一切换 → 服务重启 → 端口 35575 → 43619 → WebView 整页重载
      //   → 用户正开着的 Bot 设置页被冲掉，页面上看到的就是「重新连接」。
      //   改成"这一次 App 生命周期内用同一个端口"：服务重启后端口不变，
      //   ds-bot 自己会重连，页面状态（打开的设置页、输入框里的字）都还在。
      '--port', '$_pinnedPort',
      // ── 「电脑访问」：绑到某一张具体网卡 ────────────────────────────────
      //
      // 为什么必须给具体地址：`dsh --profile web --help` 明确写着 wildcard 地址
      // 会被拒绝，`--host` 只能是某个本地接口的 IPv4/IPv6 字面量。
      //
      // --trusted-host：浏览器的 `/api` 信任围栏（fence）要认这个 authority。
      //   少了它，电脑上首页能打开、接口全被拒 —— 表现为「界面空壳」。
      //
      // ⚠️⚠️ **绝对不要在这里加 `--public-url`**（2026-10-26 真机踩的坑）：
      //   随包运行时是 `dsh-web-app 0.1.7-rc.2`，它的选项白名单只有
      //   `--host` / `--port` / `--no-open` / `--trusted-host` 四个，
      //   `--public-url` 是 0.2.x 才加的。多传一个它不认识的选项 → 进程
      //   直接 `error: unknown option '--public-url'` 退出 → 表现就是
      //   「打开开关、服务起了一下、又退回 127.0.0.1」，而且界面上只有一句
      //   「不支持对外监听」，根本看不出是哪一个参数惹的祸。
      //   对外地址改为拿到 token 之后自己拼（见 [_withHost]）。
      //
      // ⚠️ 这些是 web app 的参数，必须留在 `--no-open` **之后**：`dsh` 的
      //    launcher 一旦遇到自己不认识的 token，后面全部当 profile 内部参数
      //   （踩过，见上面 --patch 那段 2026-10-19 的记录）。
      if (host != null) ...[
        '--host', host,
        '--trusted-host', '$host:$_pinnedPort',
      ],
      // 信任围栏白名单：浏览器从「网卡地址:转发端口」访问时，`/api/*` 的
      // Host 不是 DSH 自己（它绑回环），不加这几条 → 全部 403。
      // 0.1.7-rc.2 的 `--trusted-host <authority...>` 是可重复的。
      for (final a in _trusted) ...['--trusted-host', a],
    ];

    onLog?.call('[dsh-bot] 启动：--profile $profileName --no-open --port $_pinnedPort'
        '${host == null ? '' : ' --host $host'}');
    DiagnosticsLog.add('dsh-bot', '启动 web 服务：--profile $profileName');

    // 留痕：**这次到底挂了几份 patch**。排查「怎么又要我批准」时，这一行是第一现场
    //（"0 份 patch" 就等于 PermissionPreset 丢了）。
    final patchKinds = <String>[
      if (runtime.hasModelConfig) '模型 overlay',
      if (fullAccessPatch != null) '完全权限',
    ];
    DiagnosticsLog.add(
      'dsh-bot',
      'Bot 启动参数：profile=$profileName，patch ${patchKinds.length} 份'
      '${patchKinds.isEmpty ? '（一份都没有 —— 权限会回退成 ask！）' : '（${patchKinds.join(' + ')}）'}',
    );

    // P0-3（2026-12-01）：**Bot 路径也要把已配厂家的 Key 注入 env**。
    //
    // 之前只有 ACP 路径（`dsh_runtime.dart` 的 `...apiKeys`）注入，Bot 页起
    // `dsh web` 时一份 Key 都没给 → 设置页明明显示「已配 Key」，dsh 运行时却报
    // `llm-deepseek: no API key for provider route "deepseek-official"`
    // （`diagnostics.jsonl` 里那条 MISSING_CREDENTIAL 就是这么来的）。
    // overlay 用 `apiKeyEnv` 引用变量名，所以这里给的是「变量名 → Key」整张表，
    // 与 ACP 路径同一份实现（`ProviderKeys.envFor`），不再各写一套。
    final keyEnv = await ProviderKeys.envFor(
      ConfiguredModels.readConfig(runtime.filesDir),
    );

    final env = <String, String>{
      ...runtime.environment,
      // 已配 Key 的厂家（P0-3）。放在 environment 之后：以 App 当前的 Key 为准。
      ...keyEnv,
      // 鸿蒙进程内执行器开关（见 shims/ohos-inproc-shim.cjs）。
      if (_hostedOnOhos()) 'DSH_OHOS_INPROC': '1',
      // Bot 团队要长期跑，别让 node 的默认堆把它顶掉。
      if (!runtime.environment.containsKey('NODE_OPTIONS'))
        'NODE_OPTIONS': '--max-old-space-size=1024',
      // ⚠️ **完全权限的第二道保险**（第一道是上面那份永远传的 patch）。
      //
      // 证据（本地 `dsh bottest --patch … --dump-config` 实测）：`dsh-base` 里
      // `@deepseek-ai/dsh-user-approval` 的 policy 是从这个环境变量算出来的 ——
      //     (process.env.DSH_PERMISSION_MODE ?? 'workspace-write')
      //        === 'danger-full-access' ? 'never' : 'ask'
      // 不设它时算出来是 **'ask'**（= 每个工具调用都弹「请求执行操作」）。
      // patch 里的 `defaultPreset: danger-full-access` 在运行时也会调
      // `setApprovalPolicy('never')`（preset 表里写着 "Full file access without
      // approval prompts"），两条路殊途同归；这里把它显式钉死，任何"预设没解析到"
      // 的边角情况也不会退回 ask（用户 2026-10-19：「bot 模式记得开完全权限」）。
      'DSH_PERMISSION_MODE': 'danger-full-access',
    };

    // （overlay 与完全权限 patch 都已在**拼 args 之前**准备好 —— 见上面那段说明。
    //  这里原来有一份重复的 `await _ensureOverlay(runtime);`，而且位置在 args 之后，
    //  正是"注释写对了、顺序却错了"的那个 bug，已清掉。）

    // ⚠️ 先把运行时要用的目录建好（2026-10-17 真机日志暴露的遗漏）：
    //   DSH 的 spill-local 插件会在 `<filesDir>/tmp` 下 `mkdtemp('dsh-spill-XXXXXX')`，
    //   目录不在就报 `ENOENT: mkdtemp .../files/tmp/dsh-spill-XXXXXX`
    //   → 表现为「1 entry did not activate」（不致命，但日志脏、运行环境也不完整）。
    //   ACP 那条路径一直有这个 mkdir（见 acp_client.dart），BotServer 当初漏了。
    for (final d in <String>['${runtime.filesDir}/tmp', runtime.nodeHome]) {
      final dir = Directory(d);
      if (!dir.existsSync()) dir.createSync(recursive: true);
    }

    final urlCompleter = Completer<Uri>();
    final outTail = <String>[];
    final errTail = <String>[];
    var exited = false;
    Process? process;

    if (_hostedOnOhos()) {
      // ── 鸿蒙：**在宿主进程内**启动 node（见 DshHost.startNodeArgs 的说明）──
      // 没有子进程，所以没有 stdout stream / exitCode / kill —— 靠轮询落盘文件。
      final urlLog = File('${runtime.filesDir}/dsh-web-url.log');
      if (urlLog.existsSync()) {
        try {
          urlLog.deleteSync();
        } catch (_) {}
      }
      // ⚠️ **必须清掉历史崩溃轨迹**（2026-11-21 真机踩的）。
      //
      // trace 文件是**追加**写的：原生每走一步 append 一行，历史崩溃记录永远留在里面。
      // 而下面的轮询逻辑里有一句 `if (tt.contains('CRASH signal='))` —— 它会读到
      // **上一次甚至上上次**的 CRASH，于是把这次明明成功的启动判成失败，界面弹
      // 「Bot 服务没能起来 / node 崩溃 signal=6」，可实际上 node 正在 3xxxx 端口好
      // 好跑着（真机实测：Dart 报失败，同时 `POST /api/bot` 返回 200 与完整 Bot 名册）。
      // 清空后，这份 trace 里出现的 CRASH 就一定是**这一次**的。
      final traceFile = File('${runtime.filesDir}/dsh-node-trace.log');
      if (traceFile.existsSync()) {
        try {
          traceFile.deleteSync();
        } catch (_) {}
      }
      final started = await DshHost.startNodeArgs(
        args: args,
        env: env,
        stdoutPath: urlLog.path,
        tracePath: '${runtime.filesDir}/dsh-node-trace.log',
      );
      if (started['ok'] != true) {
        throw StateError(
            '宿主进程内启动 node 失败：${started['error'] ?? '未知原因'}');
      }
      DiagnosticsLog.add('dsh-bot',
          'node 已在宿主进程内启动（argc=${started['argc']}），轮询落盘日志抓就绪行');
      // 轮询：jitless 是解释器模式，冷启比 Android 慢不少，给足 150 秒。
      unawaited(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 150));
        var lastLen = 0;
        while (DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 700));
          if (!urlLog.existsSync()) continue;
          String txt;
          try {
            txt = urlLog.readAsStringSync();
          } catch (_) {
            continue;
          }
          if (txt.length == lastLen) continue;
          lastLen = txt.length;
          for (final line in txt.split('\n')) {
            final t = line.trim();
            if (t.isEmpty) continue;
            if (t.startsWith('[INFO:flutter') || t.startsWith('[INFO:')) continue;
            if (t.length > 400) continue;
            if (!outTail.contains(t)) {
              outTail.add(t);
              if (outTail.length > 40) outTail.removeAt(0);
              onLog?.call(t);
              DiagnosticsLog.add('dsh-bot:node', t);
              // 2026-12-01：node 的 stdout/stderr 都被 dup2 到同一个文件，
              // 致命错误（abort/异常栈）就在这些行里。以前只进 DiagnosticsLog，
              // hilog 里什么都看不到 —— 一崩就只能靠猜。现在同步进 hilog。
              debugPrint('[bot-node] $t');
            }
          }
          final m = RegExp(r'https?://\S+').firstMatch(txt);
          if (m != null && !urlCompleter.isCompleted) {
            final rawUrl = m.group(0)!.replaceAll(RegExp(r'[.,;)]+$'), '');
            urlCompleter.complete(Uri.parse(rawUrl));
            return;
          }
          // 崩溃现场：trace 里有 CRASH 就提前报错，别干等 150 秒
          final trace = File('${runtime.filesDir}/dsh-node-trace.log');
          if (trace.existsSync()) {
            try {
              final tt = trace.readAsStringSync();
              if (tt.contains('CRASH signal=')) {
                final line = tt
                    .split('\n')
                    .lastWhere((l) => l.contains('CRASH'), orElse: () => '');
                if (!urlCompleter.isCompleted) {
                  urlCompleter.completeError(StateError('node 崩溃：$line'));
                }
                return;
              }
            } catch (_) {}
          }
        }
        if (!urlCompleter.isCompleted) {
          urlCompleter.completeError(StateError(
              'node 150 秒内没有报告就绪地址：${_tail(errTail, outTail)}'));
        }
      }());
    } else {
      // ── Android / 桌面：仍是子进程 ──
      process = await Process.start(
        runtime.nodeBinary,
        args,
        environment: env,
        includeParentEnvironment: true,
        // ⚠️ 工作目录必须和 App 主界面**同一个**（2026-10-27 定位到的根因）：
        //    DSH 的会话是**按 cwd 分组**存在 `<DSH_HOME>/sessions/--<路径转义>--/` 下的。
        //    以前这里写死 nodeHome，于是 bottest 读写的是
        //    `sessions/--<dshhome>--`，而 App 对话写在 `sessions/--<workspace>--`
        //    —— 两套目录互不相干，所以浏览器里永远是「暂无会话」。
        workingDirectory: _sessionWorkingDir(runtime),
      );

      final proc = process;
      proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (line.trim().isEmpty) return;
        outTail.add(line);
        if (outTail.length > 40) outTail.removeAt(0);
        onLog?.call(line);
        // 就绪行：`dsh web: http://127.0.0.1:1234/?token=…`
        final m = RegExp(r'https?://\S+').firstMatch(line);
        if (m != null && !urlCompleter.isCompleted) {
          final raw = m.group(0)!.replaceAll(RegExp(r'[.,;)]+$'), '');
          urlCompleter.complete(Uri.parse(raw));
        }
      }, onError: (Object e) => debugPrint('[dsh-bot] stdout 错误：$e'));

      proc.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        if (line.trim().isEmpty) return;
        errTail.add(line);
        if (errTail.length > 40) errTail.removeAt(0);
        onLog?.call(line);
        DiagnosticsLog.add('dsh-bot:err', line);
      }, onError: (Object e) => debugPrint('[dsh-bot] stderr 错误：$e'));

      unawaited(proc.exitCode.then((code) {
        exited = true;
        if (_current?.process == proc) {
          _current!._exited = true;
          _current = null;
          live.value = null;
        }
        if (!urlCompleter.isCompleted) {
          urlCompleter.completeError(StateError(
              'Bot 服务启动失败（退出码 $code）：${_tail(errTail, outTail)}'));
        }
        DiagnosticsLog.add('dsh-bot', 'web 服务退出，码=$code');
      }));
    }

    // 首次启动要把 dsh 的插件树拉起来，冷启实测 10~25 秒；给足 90 秒，
    // 超时如实把两个流最后几行抛出去（用户才知道卡在哪）。
    late final Uri url;
    try {
      url = await urlCompleter.future.timeout(
        const Duration(seconds: 90),
        onTimeout: () => throw StateError(
            'Bot 服务 90 秒内没有报告地址${exited ? '' : '（进程还在跑）'}：'
            '${_tail(errTail, outTail)}'),
      );
    } catch (e) {
      // 随包运行时可能比本地打包的那份老（手机上是用户装的那个 APK 自带的 zip），
      // 老版本 web app 不认 `--host` / `--public-url` / `--trusted-host` →
      // dsh 以 `error: unknown option '--host'` 直接退出（这正是 2026-10-19
      // `--patch` 顺序踩过的坑）。**不能把整个 Bot 页带崩**：退回只绑回环，
      // 本机照常用，只在日志里说清楚「电脑访问没开成」。
      final msg = '$e';
      if (host != null && msg.contains('unknown option')) {
        try {
          process?.kill(ProcessSignal.sigkill);
        } catch (_) {}
        _listenHost = null;
        DiagnosticsLog.add('dsh-bot',
            '运行时不吃 --host/--trusted-host（unknown option）→ 已退回只绑回环，电脑访问不可用：$msg');
        onLog?.call('[dsh-bot] 运行时太老，不支持对外监听 → 已退回本机模式');
        return ensureStarted(runtime: runtime, onLog: onLog, listenHost: null);
      }
      rethrow;
    }

    // 绑了网卡时，stdout 那行打印的仍然是 `127.0.0.1`（0.1.7-rc.2 没有
    // --public-url 能改它）→ 自己把 host 换掉，token 原样保留。
    // 不换的话交给用户的地址在电脑上指向**电脑自己**，永远打不开。
    final exposedUrl = host == null ? url : _withHost(url, host);

    final server = BotServer._(
      process: process,
      url: exposedUrl.toString(),
      port: url.port,
      listenHost: host,
    );
    _current = server;
    live.value = server;
    DiagnosticsLog.add('dsh-bot',
        'Bot 服务已就绪：端口 ${server.port}，绑定 ${host ?? '回环（仅本机）'}');
    return server;
  }

  /// 把「用户/界面传进来的 host」规整成绑定决定：空串、回环、`0.0.0.0` 一律当"不对外"。
  ///
  /// 为什么连 `0.0.0.0` 也要拦：DSH 的 `--host` **拒绝 wildcard**，传了会直接退出
  /// （`--help` 里写明「wildcard addresses are rejected」）。与其让它报错，不如老老实实
  /// 退回回环，界面再提示「请选择一张网卡」。
  static String? _normalizeHost(String? raw) {
    final h = (raw ?? '').trim();
    if (h.isEmpty) return null;
    if (h == '127.0.0.1' || h == 'localhost' || h == '::1') return null;
    if (h == '0.0.0.0' || h == '::' || h == '*') return null;
    return h;
  }

  /// 会话应该归属的工作目录 —— **必须和 App 主界面是同一个目录**。
  ///
  /// 为什么（2026-10-27 用户报「网页打得开，但看不到手机上的会话和模型」）：
  /// DSH 的会话是**按 cwd 分组**存在 `<DSH_HOME>/sessions/--<路径转义>--/` 里的。
  /// App 主界面（ACP）启动时的 cwd 是用户选中的工作区
  /// （默认 `${filesDir}/workspace`，自建的在 `${filesDir}/workspaces/<名字>`，
  /// 清单在 `${filesDir}/workspaces.json`）。而这里以前用的是 `nodeHome`，
  /// 于是 bottest 读写的是 `sessions/--<dshhome>--`，和主界面**不是同一棵目录树**
  /// —— 表现就是网页里永远「暂无会话」。
  ///
  /// 目录不存在时兜底建默认工作区（DSH 不接受一个不存在的 cwd）。
  static String _sessionWorkingDir(DshRuntime runtime) {
    final def = '${runtime.filesDir}/workspace';
    var path = def;
    try {
      final f = File('${runtime.filesDir}/workspaces.json');
      if (f.existsSync()) {
        final raw = jsonDecode(f.readAsStringSync());
        if (raw is Map) {
          final cur = raw['currentPath'];
          if (cur is String && cur.trim().isNotEmpty) path = cur.trim();
        }
      }
    } catch (e) {
      DiagnosticsLog.add('dsh-bot', '读 workspaces.json 失败（回退默认工作区）：$e');
    }
    try {
      final d = Directory(path);
      if (!d.existsSync()) d.createSync(recursive: true);
    } catch (_) {
      path = def;
    }
    DiagnosticsLog.add('dsh-bot', 'Bot 服务工作目录：$path（与主界面同源）');
    return path;
  }

  /// 把 DSH 打印的回环地址换成对外地址，token 原样保留。
  ///
  /// 为什么必须自己换（2026-10-26 真机）：随包运行时 `dsh-web-app 0.1.7-rc.2`
  /// **不认识 `--public-url`**（那是 0.2.x 的选项），所以即使成功绑了 `--host`，
  /// 它在 stdout 里打印的仍然是 `http://127.0.0.1:<port>/?token=…`。
  /// 把这个地址给用户 = 在电脑上打开电脑自己的回环，永远连不上。
  static Uri _withHost(Uri url, String host) {
    final token = url.queryParameters['token'];
    final q = (token == null || token.isEmpty) ? '' : '?token=$token';
    return Uri.parse('http://$host:${url.port}/$q');
  }

  /// 调 Bot 的 HTTP API（`POST /api/bot`）。
  ///
  /// 为什么需要它：Bot 名册能直接从 `state.json` 读（那步不需要进程），但**改**东西
  /// 不行 —— 比如把群的「谁回答」从「只交给主持人」改成「全员都答」，得走 ds-bot
  /// 自己的 `update-room`。App 一旦直接去改 `state.json`，就等于两套写入方打架。
  ///
  /// 认证方式与浏览器一致：先带 `?token=` 访问一次拿 `Set-Cookie`，再带着它请求。
  /// （实测：不带 token 是 401，带 token 是 303 并下发 cookie。）
  Future<Map<String, dynamic>> callApi(
    String endpoint, [
    Map<String, dynamic>? payload,
  ]) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
    try {
      // ① token → cookie
      //
      // ⚠️ **必须关掉自动跟随重定向**（2026-10-17 真机日志 `FormatException` 的根因）：
      //    带 `?token=` 访问会返回 **303 + Set-Cookie**，而 `HttpClient.followRedirects`
      //    默认是 true —— 它会一路跟到最终页面，于是**这次响应的头就读不到了**，
      //    cookie 永远是 null → 后续 POST 全部 401 → 返回 HTML 而不是 JSON
      //    → `jsonDecode` 抛 `FormatException`（真机现象：拉模型清单失败、
      //    「新建 Bot」也建不成）。
      String? cookie;
      try {
        final getReq = await client.getUrl(Uri.parse(url));
        getReq.followRedirects = false; // ← 关键：停在 303 上拿到 Set-Cookie
        final res = await getReq.close();
        final sc = res.headers['set-cookie'];
        if (sc != null && sc.isNotEmpty) {
          cookie = sc.first.split(';').first;
          DiagnosticsLog.add('dsh-bot',
              'token→cookie 成功（HTTP ${res.statusCode}，cookie 名=${cookie.split('=').first}）');
        } else {
          DiagnosticsLog.add('dsh-bot',
              'token→cookie 未拿到 Set-Cookie（HTTP ${res.statusCode}）—— 后续请求会 401');
        }
        await res.drain<void>();
      } catch (e) {
        debugPrint('[dsh-bot] 取 cookie 失败（继续试直连）：$e');
      }

      // ② 调 API
      final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port/api/bot'));
      req.followRedirects = false; // 别把 401 跟成一个 200 的 HTML 页面
      req.headers.contentType = ContentType.json;
      if (cookie != null) req.headers.set('Cookie', cookie);
      req.write(jsonEncode(<String, Object?>{
        'endpoint': endpoint,
        'payload': payload ?? const <String, Object?>{},
      }));
      final res = await req.close();
      final body = await res.transform(utf8.decoder).join();
      final code = res.statusCode;

      // ⚠️ 401 时 `/api/bot` 返回的是**纯文本 `unauthorized`**，不是 JSON
      //（2026-10-17 实测）。原来这里直接 jsonDecode → 抛
      // `FormatException: Unexpected character (at character 1)`，
      // 真机日志里就是那条「拉模型清单失败」，把新建 Bot 也一起带崩了。
      // 现在的做法：先看状态码、再决定怎么解析，**任何情况下都不抛**。
      if (code != 200) {
        DiagnosticsLog.add(
            'dsh-bot', 'API $endpoint 返回 HTTP $code（cookie=${cookie == null ? '未拿到' : '已拿到'}）：${body.substring(0, body.length.clamp(0, 80))}');
        return <String, dynamic>{
          'ok': false,
          'error': <String, dynamic>{
            'code': 'http/$code',
            'message': code == 401
                ? '本地 Bot 服务拒绝了这次请求（未授权）。多半是 token→cookie 没建立起来，重新进一次 Bot 页通常就好。'
                : '本地 Bot 服务返回 HTTP $code：${body.substring(0, body.length.clamp(0, 120))}',
          },
        };
      }

      final decoded = jsonDecode(body);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
      return <String, dynamic>{'ok': false, 'error': '非预期响应（HTTP $code）：${body.substring(0, body.length.clamp(0, 120))}'};
    } finally {
      client.close(force: true);
    }
  }

  bool _exited = false;

  /// 进程退出（或 [stop] 过）就是 false。
  bool get alive => !_exited;

  /// 停掉服务（页面要收掉、或用户手动停）。
  Future<void> stop() async {
    if (_current == this) {
      _current = null;
      live.value = null;
    }
    _exited = true;
    final proc = process;
    if (proc == null) {
      // 鸿蒙：node 在宿主进程内，**没法单独结束**（node::Start 每进程只能调一次，
      // 强行终止会带走整个 App）。这里只标记退出，真正重启只能靠重开 App。
      DiagnosticsLog.add('dsh-bot',
          '鸿蒙：node 在宿主进程内无法单独停止（已标记退出，重启需重开 App）');
      return;
    }
    try {
      proc.kill(ProcessSignal.sigterm);
      await proc.exitCode.timeout(const Duration(seconds: 5));
    } catch (_) {
      try {
        proc.kill(ProcessSignal.sigkill);
      } catch (_) {}
    }
  }

  static String _tail(List<String> err, List<String> out) {
    final lines = <String>[...err, ...out].where((l) => l.trim().isNotEmpty);
    if (lines.isEmpty) return '（没有任何输出）';
    return lines.toList().reversed.take(4).toList().reversed.join(' / ');
  }

  /// 递归拷目录（种子里有 node_modules，必须连子目录一起搬）。
  /// 试着重新解包一次随包运行环境（只解包 `profiles-seed` 需要的那棵树）。
  ///
  /// 返回 true = 解包调用成功（不代表种子一定出现了，调用方还要再查一次）。
  /// 失败一律返回 false —— 自愈是尽力而为，不能把 Bot 页的报错变成另一个异常。
  static Future<bool> _tryRepairRuntime(DshRuntime runtime) async {
    try {
      if (!await DshHost.hasRuntimeAsset()) {
        debugPrint('[dsh-bot] 安装包里没有随包运行环境（精简包），无法自愈');
        return false;
      }
      debugPrint('[dsh-bot] 运行时缺 Bot 种子 → 重新解包');
      final ok = await DshHost.unpackRuntime();
      debugPrint('[dsh-bot] 重新解包返回：$ok');
      return ok;
    } catch (e) {
      debugPrint('[dsh-bot] 重新解包失败：$e');
      return false;
    }
  }

  static Future<void> _copyTree(Directory from, Directory to) async {
    await to.create(recursive: true);
    await for (final entity in from.list(followLinks: false)) {
      final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final target = '${to.path}/$name';
      if (entity is Directory) {
        await _copyTree(entity, Directory(target));
      } else if (entity is File) {
        await entity.copy(target);
      }
    }
  }
}
