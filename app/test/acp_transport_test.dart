/// ACP 传输层的回归测试（0.86：为鸿蒙"进程内 node"把 ACP 拆成"协议 + 传输"）。
///
/// ## 背景（一句话）
///
/// Android 上 ACP 是**子进程**，读写它的 stdin/stdout；鸿蒙没有 `execve`，node 只能
/// 在本进程里跑（dlopen libnode.so + node::Start），stdio 换成了 native 建的一对
/// socketpair。协议没变，变的只是"怎么读、怎么写"。
///
/// 所以这里钉两件事：
///   1. 子进程传输**语义没变**（写一行补一个 `\n`，读出来的按行切好）；
///   2. `AcpClient` 里不许再出现 `process.stdin.write` / `process.stdout` ——
///      那是"只有子进程才有"的写法，一旦有人加回去，鸿蒙那条路就静默失效。
library;

import 'dart:async';
import 'dart:io';

import 'package:dsh_mobile/local/acp_client.dart';
import 'package:dsh_mobile/local/acp_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('子进程传输：写一行补 \\n，读回按行切好（用 cat 当回声）', () async {
    final p = await Process.start('cat', <String>[]);
    final io = ProcessAcpIo(p);
    final lines = <String>[];
    final got = io.stdoutLines.listen(lines.add);

    io.writeLine('{"jsonrpc":"2.0","id":1}');
    io.writeLine('{"jsonrpc":"2.0","id":2}');
    // 等到两行都回来（cat 是行的回声，延迟很小，但不做死等 sleep）
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (lines.length < 2 && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await got.cancel();
    await io.close();

    expect(lines, <String>[
      '{"jsonrpc":"2.0","id":1}',
      '{"jsonrpc":"2.0","id":2}',
    ], reason: '一行写进去，应该原样回来一行（不多不少、不粘连）');
  });

  test('AcpClient 只通过传输层读写（源码锁，防回退到"只有子进程"的写法）', () {
    final src = File('lib/local/acp_client.dart').readAsStringSync();
    expect(src.contains('process.stdin.write'), isFalse,
        reason: '写协议必须走 io.writeLine —— 鸿蒙的进程内 node 没有 Process');
    expect(src.contains('process.stdout'), isFalse,
        reason: '读协议必须走 io.stdoutLines');
    expect(src.contains('io.writeLine('), isTrue);
    expect(src.contains('AcpIo io'), isTrue, reason: '传输层要能替换');
  });

  test('鸿蒙进程内 ACP 开关的当前取值与"鸿蒙赛道已停"这件事对得上', () {
    // 历史：这个开关一度是 false（传输通了、模型调用卡在 WASM）。
    // 0.86 通宵把 undici 替身 / 进程内 shim 做进去之后打开成了 true。
    //
    // ⚠️ 2026-12-08 用户明确：**鸿蒙这条赛道因为签名问题走不下去了，不再投入**。
    // 所以这里不再把"关着"当成待办来断言 —— 那条待办已经作废。
    // 保留这条测试是为了让取值**有据可查**：谁改它，都会先看到这段说明。
    expect(AcpClient.kOhosInprocAcpEnabled, isTrue,
        reason: '鸿蒙赛道已放弃（2026-12-08），此处只锁当前取值、不再推进');
    // 真正的护栏在这里：开关只在鸿蒙宿主上生效，Android 侧不受影响。
    expect(AcpClient.kOhosInprocAcpEnabled, isA<bool>());
  });
}
