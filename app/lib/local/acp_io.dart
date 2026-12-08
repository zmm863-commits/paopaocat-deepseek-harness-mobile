/// ACP 的**传输层**抽象（0.86，为鸿蒙的"进程内 node"而拆）。
///
/// ## 为什么要把传输抽出来
///
/// Android 上 ACP 是一个**独立进程**：`Process.start(nodeBinary, dsh, --profile acp)`
/// 然后读写它的 stdin/stdout。鸿蒙上根本没有 `execve`（seccomp 不允许），
/// node 只能 **dlopen libnode.so + node::Start** 跑在 App 自己的进程里 ——
/// 那种情况下 `Process` 不存在，但协议还是那套 JSON-RPC。
///
/// 所以 `AcpClient` 只认这四件事：一行行读、一行行写、报错、关掉；
/// 具体走"子进程管道"还是"进程内 socketpair"，由实现决定。
///
/// ## 契约
///
/// * [stdoutLines] / [stderrLines] 已经**按行切好**（ACP 的分帧就是按 `\n`）；
/// * [writeLine] 传进来的行**不带**换行符，实现负责补；
/// * [close] 之后不许再写；读流可能还会吐最后几行（不强制清空）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

import 'dsh_runtime.dart';

abstract class AcpIo {
  Stream<String> get stdoutLines;
  Stream<String> get stderrLines;
  void writeLine(String line);
  Future<void> close();

  /// 这个传输是不是"进程内 node"（鸿蒙）。界面/日志据此给出不同解释。
  bool get inProcess => false;
}

/// 子进程管道（Android / 桌面：就是原来那套 `Process`）。
class ProcessAcpIo implements AcpIo {
  ProcessAcpIo(this.process);

  final Process process;

  @override
  bool get inProcess => false;

  @override
  Stream<String> get stdoutLines =>
      process.stdout.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());

  @override
  Stream<String> get stderrLines =>
      process.stderr.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter());

  @override
  void writeLine(String line) {
    try {
      process.stdin.write('$line\n');
    } catch (e) {
      debugPrint('[acp-io] 写 stdin 失败：$e');
    }
  }

  @override
  Future<void> close() async {
    try {
      await process.stdin.close();
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 300));
    process.kill();
  }
}

/// 进程内 node（鸿蒙）：node 跑在 App 进程里，stdio 是一对 socketpair。
///
/// 读靠**轮询**：原生侧把宿主端设成非阻塞，`nodeReadPipe()` 返回"此刻有多少拿多少"；
/// 这里按 20ms 轮一次并自己拼行。为什么不用事件回调：鸿蒙的 NAPI 往 ArkTS 回推
/// 需要 threadsafe function + 通道回调，链路更长也更容易漏；20ms 轮询对聊天的
/// 体感没有差别（人眼分辨不出 20ms 的流式延迟），而实现小得多、更好排查。
class InprocAcpIo implements AcpIo {
  InprocAcpIo._(this._pollInterval);

  final Duration _pollInterval;

  final StreamController<String> _out =
      StreamController<String>.broadcast(sync: false);
  final StreamController<String> _err =
      StreamController<String>.broadcast(sync: false);

  Timer? _poller;
  String _pending = '';
  bool _closed = false;

  @override
  Stream<String> get stdoutLines => _out.stream;

  @override
  Stream<String> get stderrLines => _err.stream;

  @override
  bool get inProcess => true;

  /// 启动进程内 node 并用它的 socketpair 作为 ACP 的 stdio。
  ///
  /// [args] 是 node 的 argv（**不含** node 自身那一项，原生侧会补 `node`）；
  /// [env] 是**追加**的环境变量（原生侧会先铺和 App 私有目录相关的那一套）。
  static Future<InprocAcpIo> start({
    required List<String> args,
    required Map<String, String> env,
    String? tracePath,
    String? stderrPath,
    Duration pollInterval = const Duration(milliseconds: 20),
  }) async {
    final io = InprocAcpIo._(pollInterval);
    await DshHost.startInprocNode(
      args: args,
      env: env,
      tracePath: tracePath ?? '',
      stderrPath: stderrPath ?? '',
    );
    // 立刻开始轮询：ACP 的 initialize 会马上有输出，晚一点也能追到（缓冲在原生侧）。
    io._startPolling();
    return io;
  }

  void _startPolling() {
    _poller?.cancel();
    _poller = Timer.periodic(_pollInterval, (_) async {
      if (_closed) return;
      final chunk = await DshHost.nodeReadPipe();
      if (chunk.isEmpty) return;
      _pending += chunk;
      var idx = _pending.indexOf('\n');
      while (idx >= 0) {
        final line = _pending.substring(0, idx).trimRight();
        _pending = _pending.substring(idx + 1);
        if (line.isNotEmpty) _out.add(line);
        idx = _pending.indexOf('\n');
      }
      // 防御：万一对面只吐了半行还一直不结束，别把内存撑爆。
      if (_pending.length > 4 * 1024 * 1024) {
        debugPrint('[acp-io] 单行超过 4MB，丢弃半截：${_pending.length}');
        _pending = '';
      }
    });
  }

  @override
  void writeLine(String line) {
    if (_closed) return;
    // 不 await：写是 fire-and-forget，ACP 自己有心跳与超时；
    // 这里 await 反而会在 ArkTS 主线程上排队。
    unawaited(DshHost.nodeWritePipe('$line\n').then((n) {
      if (n == 0) debugPrint('[acp-io] 写进程内 node 返回 0 字节（对端还没起来？）');
    }));
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _poller?.cancel();
    _poller = null;
    // ⚠️ **不**关掉管道的宿主端：node 是"每进程一个"（node::Start 只能调一次），
    // 关掉这一端的 socket 会让整个进程内的 ACP 再也读不到东西。
    // 真正要收摊的是 App 退出，那时进程都没了，内核会回收 fd。
    if (!_out.isClosed) await _out.close();
    if (!_err.isClosed) await _err.close();
  }
}
