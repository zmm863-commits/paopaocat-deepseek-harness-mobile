/// 会话页（`chat_page.dart`）测试共用的**假运行时脚手架**。
///
/// ## 为什么要有这个文件
///
/// 会话页有 4000 行，直接 pump 它要准备一整套运行时：路径、设备通道、
/// 模型仓库、会话注册表、ACP 传输层。每个测试文件各抄一遍必然走样，
/// 所以集中放在这里（`_` 前缀 = 不是测试文件，`flutter test` 不会单独跑它）。
///
/// ## 关键设计：假 ACP 与"接上一个已经在跑的会话"
///
/// 起真 node 进程在本机做不到（也没有模型凭据）。但会话页有一条**真实存在**的
/// 路径专门干这件事：`SessionRegistry.findReusable()` 命中 → `_adoptLive()` ——
/// 页面不新起进程、直接接上注册表里那个句柄。测试就走这条路：
///
///   1. 造一个 [FakeAcp]（覆盖 `notifications` / `permissionRequests` 两条流，
///      于是可以**像真进程那样**往页面里推 `session/update` 与权限请求）；
///   2. 造一个 `LiveSession` 挂进 [SessionRegistry]，`workspace` 与页面一致；
///   3. pump `ChatPage(sessions: …, workspacePath: …)` → 页面自动接上它。
///
/// ⚠️ `LiveSession.sessionId` 留空时 `_adoptLive` 不会去读磁盘转录
/// （读转录要真起 node 进程，fake-async 下会留下挂起的 Timer）。
/// 需要"有会话 id"的用例请看各自文件里的说明。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/data/workspace_store.dart';
import 'package:dsh_mobile/local/acp_client.dart';
import 'package:dsh_mobile/local/acp_io.dart';
import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/state/model_store.dart';
import 'package:dsh_mobile/state/session_registry.dart';
import 'package:dsh_mobile/ui/pages/chat_page.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart' show ChatMsg, ChatRole;
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

/// 假传输层：只负责记下"往进程写了什么"，读侧两条流是空的（要用请用 [FakeAcp]）。
class FakeAcpIo implements AcpIo {
  final List<String> written = <String>[];

  @override
  bool get inProcess => false;

  @override
  Stream<String> get stdoutLines => const Stream<String>.empty();

  @override
  Stream<String> get stderrLines => const Stream<String>.empty();

  @override
  void writeLine(String line) => written.add(line);

  @override
  Future<void> close() async {}

  /// 写出去的行里有没有包含某段文本。
  bool wroteContaining(String needle) => written.any((l) => l.contains(needle));
}

/// 假 ACP 客户端。
///
/// 父类的 `_pump()`（把传输层的行喂进协议解析）是库私有的、构造时也不会跑，
/// 所以这里直接**覆盖两条事件流**：页面与 `LiveSession` 订阅的就是这两个 getter，
/// 覆盖之后就能像真进程一样往页面里推事件。
class FakeAcp extends AcpClient {
  FakeAcp() : super(io: FakeAcpIo());

  final StreamController<Map<String, dynamic>> _notif =
      StreamController<Map<String, dynamic>>.broadcast();
  final StreamController<AcpPermissionRequest> _perm =
      StreamController<AcpPermissionRequest>.broadcast();

  @override
  Stream<Map<String, dynamic>> get notifications => _notif.stream;

  @override
  Stream<AcpPermissionRequest> get permissionRequests => _perm.stream;

  FakeAcpIo get fakeIo => io as FakeAcpIo;

  // ── 发送链路的替身 ────────────────────────────────────────────────
  // 真发消息要起 node 进程 + 等模型回话，测试里做不到。`newSession` / `prompt`
  // 是公开的实例方法，直接覆盖即可：`_send()` 那条链路（建会话 → 追加用户消息
  // → 等回答 → 回合收尾）于是能**真的跑完**，而不用碰真进程。
  final List<String> prompted = <String>[];
  int newSessionCalls = 0;

  @override
  Future<String> newSession(
    String cwd, {
    List<Map<String, dynamic>> mcpServers = const <Map<String, dynamic>>[],
  }) async {
    newSessionCalls++;
    return 'fake-session';
  }

  @override
  Future<String?> prompt(
    String sessionId,
    String text, {
    List<Map<String, String>> images = const <Map<String, String>>[],
  }) async {
    prompted.add(text);
    return 'end_turn';
  }

  /// 推一条 `session/update`（真进程走 stdout → 协议解析 → 这里）。
  void pushUpdate(Map<String, dynamic> update) {
    _notif.add(<String, dynamic>{
      'method': 'session/update',
      'params': <String, dynamic>{'update': update},
    });
  }

  /// 推一条权限请求（等价于真进程的 `session/request_permission`）。
  void askPermission(AcpPermissionRequest req) => _perm.add(req);
}

/// 一套假运行时（每条测试各建一份，互不相干）。
class ChatHarness {
  ChatHarness._(this.dir, this.paths, this.runtime);

  final Directory dir;
  final Map<String, dynamic> paths;
  final DshRuntime runtime;

  static const MethodChannel _native = MethodChannel('dsh/native');

  /// 建一套环境 + 把设备通道桩好。**必须在 pump 之前调**。
  static Future<ChatHarness> create(WidgetTester tester) async {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final dir = Directory.systemTemp.createTempSync('dsh-chat-harness-');
    final paths = <String, dynamic>{
      'nativeLibDir': dir.path,
      'filesDir': dir.path,
      'dshDir': '${dir.path}/dsh',
      'dshBin': '${dir.path}/dsh/lib/bin.js',
      'nodeHome': '${dir.path}/dshhome',
      'fsShim': '${dir.path}/shims/android-fs-shim.cjs',
      'nodeBinary': '${dir.path}/libnode.so',
      'runtimeVersion': 'test',
    };
    Directory(paths['nodeHome'] as String).createSync(recursive: true);

    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _native,
      (call) async {
        switch (call.method) {
          case 'getPaths':
            return paths;
          case 'isRuntimeReady':
            return false;
          case 'notificationStatus':
          case 'getNotificationStatus':
            return true;
          case 'permissionStatus':
            return 'denied';
          case 'canDrawOverlays':
          case 'hasAllFilesAccess':
            return false;
          case 'shareFile':
            // 分享面板在测试环境里"没拉起来也算成功"，好让导出走成功分支。
            return 'ok';
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(_native, null);
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    return ChatHarness._(dir, paths, DshRuntime(paths));
  }
}

/// 一条工具卡消息（子智能体面板认 `toolTitle`/`toolCommand` 里的 `subagent`）。
ChatMsg toolCard({
  String title = 'subagent',
  String? command = '研究一下这个题目',
  String? status = 'in_progress',
}) =>
    ChatMsg(
      text: '',
      role: ChatRole.tool,
      toolTitle: title,
      toolCommand: command,
      toolStatus: status,
    );

/// 造一个"已经在跑"的会话句柄并注册进注册表。
LiveSession addLiveSession(
  SessionRegistry reg, {
  required FakeAcp acp,
  required String workspace,
  String? sessionId,
  bool running = false,
  List<ChatMsg> messages = const <ChatMsg>[],
}) {
  final live = LiveSession(
    key: 'test-${DateTime.now().microsecondsSinceEpoch}',
    acp: acp,
    workspace: workspace,
  );
  live.sessionId = sessionId;
  live.running = running;
  live.messages.addAll(messages);
  reg.register(live);
  return live;
}

/// pump 一个会话页（会自动"接上"注册表里那条会话）。
Future<void> pumpChatPage(
  WidgetTester tester, {
  required ChatHarness harness,
  required SessionRegistry reg,
  String? workspacePath,
  String? resumeSessionId,
  String? initialText,
  Future<List<DshSession>> Function()? sessionListFor,
  void Function(DshSession s)? onOpenSession,
  VoidCallback? onNewChat,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: buildDshTheme(),
    home: ChatPage(
      runtime: harness.runtime,
      models: ModelStore(),
      onOpenSettings: () {},
      sessions: reg,
      workspacePath: workspacePath,
      resumeSessionId: resumeSessionId,
      initialText: initialText,
      sessionListFor: sessionListFor,
      onOpenSession: onOpenSession,
      onNewChat: onNewChat,
    ),
  ));
  // 页面 initState → _start() 是异步的，多给两帧让它接上会话。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}
