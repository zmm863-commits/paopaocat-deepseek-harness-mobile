/// 「备份与恢复」**服务层**（`lib/local/backup_service.dart`，328 行）的测试。
///
/// ## 为什么值得测（0.90 测试周期）
///
/// 这一层在 0.90 之前**零测试**，而它干的三件事全都是"出错时必须说人话"的活：
///   ① 决定给哪些文件、拼命令行；
///   ② 把密码**走 stdin** 喂给 node（走 argv 的话 `/proc/<pid>/cmdline`
///      同 uid 可读，手机上任何一个 App 扫一遍进程列表就把备份密码看走了 ——
///      这是文件头写死的安全约定，必须有测试钉住）；
///   ③ 把脚本的中文报错原样带出来、把超时/坏 JSON 翻成用户看得懂的话。
///
/// 页面层（`backup_page.dart`）只是把结果贴出来，真正的分支全在这里：
/// 密码为空、脚本没落盘、起不了进程、退出码非 0、stdout 没有 JSON、
/// JSON 不合法、`{"ok":false}`、超时 —— **每一条都对应界面上的一句话**。
///
/// ## 怎么测：假 node，不是真 node
///
/// 这里不引真 node（本机有、CI/别的机器未必有，而且真 `backup.mjs` 会真打包）。
/// 测试自己写一个**可执行的假 node**（shell 脚本），按 `<tmp>/mode.N` 决定第 N 次
/// 调用的行为：吐什么 JSON、stderr 写什么、要不要挂住。于是：
///   * 「密码走 stdin」→ 假 node 把 stdin 原样存到文件里，断言它在那儿、**不在 argv 里**；
///   * 「超时」→ 假 node sleep 300，等 `inspect` 那条 90 秒的超时（唯一一条慢用例）；
///   * 「坏输出」→ 假 node 吐垃圾 / 只吐一行字 / 退出码非 0。
///
/// ⚠️ 假 node 必须用**绝对路径**调外部命令：`DshRuntime.environment` 把子进程的
/// `PATH` 写死成 `/system/bin:/system/xbin`（Android 的值），`cat`/`sleep`
/// 这种普通命令在测试机上按名字找不到。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/local/backup_service.dart';
import 'package:dsh_mobile/local/dsh_runtime.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late DshRuntime runtime;
  late String nodeBin;

  /// 测试机上某个命令的绝对路径（PATH 被 runtime 写死，见文件头）。
  String absCmd(String name) {
    for (final dir in <String>['/bin', '/usr/bin']) {
      final f = File('$dir/$name');
      if (f.existsSync()) return f.path;
    }
    throw StateError('测试机上找不到 $name');
  }

  /// 第 [n] 次进程调用的行为。
  void mode(int n, String m) =>
      File('${tmp.path}/mode.$n').writeAsStringSync(m);

  /// 实际起了几次进程（假 node 每次自增）。
  int count() {
    final f = File('${tmp.path}/count');
    if (!f.existsSync()) return 0;
    return int.tryParse(f.readAsStringSync().trim()) ?? 0;
  }

  /// 第 [n] 次的 argv（逐行）。
  List<String> argv(int n) {
    final f = File('${tmp.path}/argv.$n');
    if (!f.existsSync()) return const <String>[];
    return f.readAsLinesSync().where((s) => s.isNotEmpty).toList();
  }

  /// 第 [n] 次从 stdin 收到的东西。
  String stdinOf(int n) {
    final f = File('${tmp.path}/stdin.$n');
    if (!f.existsSync()) return '';
    return f.readAsStringSync();
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dsh-backup-svc-');

    // ── 假 node ────────────────────────────────────────────────
    nodeBin = '${tmp.path}/fake-node';
    File(nodeBin).writeAsStringSync('''
#!/bin/sh
# 假 node：第 N 次被调用时读 <tmp>/mode.N 决定行为（见 backup_service_test.dart 文件头）
DIR='${tmp.path}'
n=0
if [ -f "\$DIR/count" ]; then n=\$( ${absCmd('cat')} "\$DIR/count" ); fi
n=\$((n+1))
printf '%s' "\$n" > "\$DIR/count"
printf '%s\\n' "\$@" > "\$DIR/argv.\$n"
mode=\$( ${absCmd('cat')} "\$DIR/mode.\$n" 2>/dev/null )
[ -z "\$mode" ] && mode=ok
# 密码从 stdin 来（安全约定），原样存档供断言
${absCmd('cat')} > "\$DIR/stdin.\$n"
case "\$mode" in
  ok)
    printf '{"ok":true,"files":3,"packedBytes":1234,"totalBytes":4321,"createdAt":"2026-01-02T03:04:05.000Z"}\\n'
    ;;
  nojson)
    ;;
  oknodate)
    printf '{"ok":true,"files":1,"packedBytes":9,"totalBytes":10}\\n'
    ;;
  fail)
    printf '错误：密码不对（脚本原话）\\n' >&2
    exit 1
    ;;
  plainfail)
    printf 'some random stderr line\\n' >&2
    printf 'second line\\n' >&2
    exit 1
    ;;
  okfalse)
    printf '{"ok":false,"error":"包损坏"}\\n'
    ;;
  badjson)
    printf '{"ok":\\n'
    ;;
  noise)
    printf 'Warning: something noisy first\\n'
    printf '{"ok":true,"files":2,"packedBytes":77,"totalBytes":88}\\n'
    ;;
  hang)
    # exec：让"挂住的那个进程"**就是**被启动的直接子进程。
    # 不 exec 的话挂的是孙子进程，超时后 proc.kill 只杀直接子进程，
    # 管道还被孙子攥着 → _run 里 `await outFuture` 会一直等下去（实测踩过）。
    exec ${absCmd('sleep')} 300
    ;;
esac
exit 0
''');
    Process.runSync('chmod', <String>['+x', nodeBin]);

    // isUnpacked：fsShim 与 dshBin 都在才算就绪（否则 spawn 直接抛 StateError）。
    File('${tmp.path}/shims/android-fs-shim.cjs')
      ..createSync(recursive: true)
      ..writeAsStringSync('// fake');
    File('${tmp.path}/dsh/lib/bin.js')
      ..createSync(recursive: true)
      ..writeAsStringSync('// fake');
    Directory('${tmp.path}/dshhome').createSync(recursive: true);
    Directory('${tmp.path}/tmp').createSync(recursive: true);

    // 备份脚本"落盘"（内容无所谓：假 node 根本不执行它）。
    Directory('${tmp.path}/toolbox').createSync(recursive: true);
    File('${tmp.path}/toolbox/backup.mjs').writeAsStringSync('#!/bin/sh\n# fake backup\n');

    runtime = DshRuntime(<String, dynamic>{
      'nodeBinary': nodeBin,
      'nativeLibDir': tmp.path,
      'filesDir': tmp.path,
      'dshBin': '${tmp.path}/dsh/lib/bin.js',
      'nodeHome': '${tmp.path}/dshhome',
      'fsShim': '${tmp.path}/shims/android-fs-shim.cjs',
    });

    mode(1, 'ok');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  // ── 坏输入：一条都不该起进程 ────────────────────────────────────

  group('坏输入（连进程都不该起）', () {
    test('密码为空 → 「密码不能为空」，pack/list/unpack 三条路都是', () async {
      final pack = await BackupService.pack(
          runtime: runtime, password: '', outPath: '${tmp.path}/x.pcbak');
      final inspect = await BackupService.inspect(
          runtime: runtime, inPath: '${tmp.path}/x.pcbak', password: '');
      final unpack = await BackupService.unpack(
          runtime: runtime, inPath: '${tmp.path}/x.pcbak', password: '');

      expect(pack.ok, isFalse);
      expect(pack.error, '密码不能为空');
      expect(inspect.ok, isFalse);
      expect(inspect.error, '密码不能为空');
      expect(unpack.ok, isFalse);
      expect(unpack.error, '密码不能为空');
      // 关键：空密码时**一个进程都不该起**（否则密码空串也会被写进 stdin）。
      expect(count(), 0, reason: '空密码却起了进程');
    });

    test('备份脚本没落盘 → 点名脚本路径，且不起进程', () async {
      File('${tmp.path}/toolbox/backup.mjs').deleteSync();
      final r = await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: '${tmp.path}/x.pcbak');
      expect(r.ok, isFalse);
      expect(r.error, contains('备份脚本没落盘'));
      expect(r.error, contains('${tmp.path}/toolbox/backup.mjs'),
          reason: '用户要照着这句话重启 App，路径必须在里面');
      expect(count(), 0);
    });

    test('node 二进制不存在 → 「起不了 node 进程」（异常被吞成人话）', () async {
      final bad = DshRuntime(<String, dynamic>{
        'nodeBinary': '${tmp.path}/no-such-node',
        'nativeLibDir': tmp.path,
        'filesDir': tmp.path,
        'dshBin': '${tmp.path}/dsh/lib/bin.js',
        'nodeHome': '${tmp.path}/dshhome',
        'fsShim': '${tmp.path}/shims/android-fs-shim.cjs',
      });
      final r = await BackupService.pack(
          runtime: bad, password: 'pw-12345678', outPath: '${tmp.path}/x.pcbak');
      expect(r.ok, isFalse);
      expect(r.error, contains('起不了 node 进程'));
      expect(count(), 0);
    });
  });

  // ── 密码走 stdin（安全约定） ─────────────────────────────────────

  group('密码走 stdin，不进 argv', () {
    test('密码在 stdin 里，且**任何一份 argv 里都找不到它**', () async {
      const pw = 's3cret-backup-pw';
      final r = await BackupService.pack(
          runtime: runtime, password: pw, outPath: '${tmp.path}/out.pcbak');
      expect(r.ok, isTrue, reason: 'r.error=${r.error}');

      expect(stdinOf(1).trim(), pw, reason: '密码必须走 stdin（文件头写死的约定）');
      for (var i = 1; i <= count(); i++) {
        expect(argv(i).contains(pw), isFalse,
            reason: '密码出现在 argv 里 —— /proc/<pid>/cmdline 同 uid 可读，'
                '任何 App 扫一遍进程列表就能把它看走');
        expect(argv(i).join(' '), isNot(contains(pw)));
      }
    });

    test('pack 的 argv 形状：pack --root <filesDir> --out <out> --include <逗号拼接>', () async {
      await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: '${tmp.path}/out.pcbak');
      final a = argv(1);
      expect(a[0], '--expose-internals', reason: 'runtime.spawn 固定加的开关');
      expect(a[1], '${tmp.path}/toolbox/backup.mjs');
      expect(a[2], 'pack');
      expect(a.sublist(3, 5), <String>['--root', tmp.path]);
      expect(a.sublist(5, 7), <String>['--out', '${tmp.path}/out.pcbak']);
      // 默认清单与 backup.mjs 的 DEFAULT_INCLUDES 对齐（少了 sessions 就白备份）。
      final include = a[a.indexOf('--include') + 1];
      expect(include, BackupService.defaultIncludes.join(','));
      expect(include.split(','), containsAll(<String>['sessions', 'workspace', 'models.json']));
      // 顺序也钉一下：历史对话是最值钱的，别被挤到后面去（这里只防"被删"）。
      expect(BackupService.defaultIncludes.first, 'sessions');
    });

    test('自定义 include 原样逗号拼接给脚本', () async {
      await BackupService.pack(
          runtime: runtime,
          password: 'pw-12345678',
          outPath: '${tmp.path}/out.pcbak',
          include: const <String>['sessions', 'models.json']);
      expect(argv(1)[argv(1).indexOf('--include') + 1], 'sessions,models.json');
    });

    test('unpack：dryRun 多一个 --dry-run；bytes 取 totalBytes', () async {
      final r = await BackupService.unpack(
          runtime: runtime,
          inPath: '${tmp.path}/in.pcbak',
          password: 'pw-12345678',
          dryRun: true);
      final a = argv(1);
      expect(a[2], 'unpack');
      expect(a, contains('--dry-run'));
      expect(a.sublist(3, 5), <String>['--in', '${tmp.path}/in.pcbak']);
      expect(r.ok, isTrue);
      expect(r.files, 3);
      expect(r.bytes, 4321, reason: 'unpack 的 bytes 是 totalBytes，不是 packedBytes');
    });

    test('inspect：files/totalBytes/packedBytes/createdAt 都读出来', () async {
      final r = await BackupService.inspect(
          runtime: runtime, inPath: '${tmp.path}/in.pcbak', password: 'pw-12345678');
      expect(argv(1)[2], 'list', reason: '脚本那边子命令叫 list');
      expect(r.ok, isTrue);
      expect(r.files, 3);
      expect(r.totalBytes, 4321);
      expect(r.packedBytes, 1234);
      expect(r.createdAt, DateTime.parse('2026-01-02T03:04:05.000Z'),
          reason: '界面要显示"打包于什么时候"，解析不了会显示 ?');
    });

    test('脚本没给 createdAt → inspect 不炸，createdAt 为 null', () async {
      mode(1, 'oknodate');
      final r = await BackupService.inspect(
          runtime: runtime, inPath: '${tmp.path}/in.pcbak', password: 'pw-12345678');
      expect(r.ok, isTrue, reason: 'r.error=${r.error}');
      expect(r.createdAt, isNull);
      expect(r.files, 1, reason: '缺 createdAt 不该影响别的字段');
      expect(r.packedBytes, 9);
    });
  });

  // ── 脚本怎么坏，界面就怎么说 ─────────────────────────────────────

  group('坏输出 → 人话', () {
    test('退出码非 0 且 stderr 有「错误：」→ 只取那一行、去掉前缀', () async {
      mode(1, 'fail');
      final r = await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: '${tmp.path}/x.pcbak');
      expect(r.ok, isFalse);
      expect(r.error, '密码不对（脚本原话）',
          reason: '脚本已经写得够清楚了，别再包一层废话（_explain 的约定）');
    });

    test('退出码非 0 且没有「错误：」→ 取 stderr 第一行', () async {
      mode(1, 'plainfail');
      final r = await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: '${tmp.path}/x.pcbak');
      expect(r.ok, isFalse);
      expect(r.error, 'some random stderr line');
    });

    test('退出码 0 但没有 JSON 行 → 「脚本没有返回结果（退出码 0）」', () async {
      mode(1, 'nojson');
      final r = await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: '${tmp.path}/x.pcbak');
      expect(r.ok, isFalse);
      expect(r.error, '脚本没有返回结果（退出码 0）');
    });

    test('stdout 不是合法 JSON → 点名"不是合法 JSON"', () async {
      mode(1, 'badjson');
      final r = await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: '${tmp.path}/x.pcbak');
      expect(r.ok, isFalse);
      expect(r.error, contains('脚本返回的不是合法 JSON'));
    });

    test('JSON 顶层不是对象的分支：先吐噪声、再吐 JSON → 认第二行', () async {
      // ⚠️ 记一笔源码事实：`j is! Map`（"结果看不懂"）那条分支**实际到不了** ——
      // 行选择是 `firstWhere((s) => s.startsWith('{'))`，而以 `{` 开头的合法 JSON
      // 必然是对象，`jsonDecode` 不可能返回非 Map。所以这里测的是同一段代码里
      // **真正会发生的那件事**：脚本先打了噪声再打 JSON，界面不能因此报错。
      mode(1, 'noise');
      final r = await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: '${tmp.path}/x.pcbak');
      expect(r.ok, isTrue, reason: 'r.error=${r.error}');
      expect(r.files, 2, reason: '要跳过噪声行、取到那行 JSON');
      expect(r.bytes, 77);
    });

    test('脚本自己说 ok:false → 带出它的原话', () async {
      mode(1, 'okfalse');
      final r = await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: '${tmp.path}/x.pcbak');
      expect(r.ok, isFalse);
      expect(r.error, '操作失败（脚本说：包损坏）');
      expect(r.json, isNotNull, reason: '失败时也要把脚本的 JSON 带回去（页面可能要展示）');
    });

    test('成功时 out 字段带上输出路径（页面的「分享」按钮靠它）', () async {
      final out = '${tmp.path}/backups/泡泡猫备份.pcbak';
      final r = await BackupService.pack(
          runtime: runtime, password: 'pw-12345678', outPath: out);
      expect(r.ok, isTrue);
      expect(r.out, out);
      expect(r.files, 3);
      expect(r.bytes, 1234);
    });
  });

  // ── 还原前必须先留退路 ───────────────────────────────────────────

  group('restoreWithSafety（破坏性操作前的退路）', () {
    test('安全备份失败 → 不还原，报"那一步失败了"，只起了 1 次进程', () async {
      mode(1, 'fail'); // 第一次（安全备份）就失败
      final r = await BackupService.restoreWithSafety(
          runtime: runtime, inPath: '${tmp.path}/in.pcbak', password: 'pw-12345678');
      expect(r.ok, isFalse);
      expect(r.error, contains('为了安全，导入前要先给当前数据做一份备份'));
      expect(r.error, contains('密码不对（脚本原话）'));
      expect(r.safetyPath, isNull);
      expect(count(), 1,
          reason: '安全备份失败还继续还原 = 在没有退路的情况下覆盖用户数据');
    });

    test('安全备份成功、还原失败 → 报"导入失败"并带上退路路径', () async {
      mode(1, 'ok'); // 安全备份
      mode(2, 'fail'); // 还原
      final r = await BackupService.restoreWithSafety(
          runtime: runtime, inPath: '${tmp.path}/in.pcbak', password: 'pw-12345678');
      expect(r.ok, isFalse);
      expect(r.error, contains('导入失败'));
      expect(r.error, contains('当前数据还在'), reason: '要告诉用户数据没丢');
      expect(r.error, contains('导入前-'), reason: '要告诉他退路在哪');
      expect(count(), 2);
    });

    test('两条都成 → ok、退路路径、还原出的文件数', () async {
      mode(1, 'ok');
      mode(2, 'ok');
      final r = await BackupService.restoreWithSafety(
          runtime: runtime, inPath: '${tmp.path}/in.pcbak', password: 'pw-12345678');
      expect(r.ok, isTrue, reason: 'r.error=${r.error}');
      expect(r.safetyPath, isNotNull);
      expect(r.safetyPath, startsWith('${tmp.path}/导入前-'));
      expect(r.safetyPath, endsWith('.pcbak'));
      // 时间戳要能落成文件名：不能有冒号/点（Windows/Android 上都是坑）。
      final name = r.safetyPath!.split('/').last;
      expect(name.contains(':'), isFalse);
      expect(name.contains('.'), isTrue, reason: '扩展名 .pcbak 要留着');
      expect(name.split('.').first.contains('.'), isFalse,
          reason: '时间戳里的点（毫秒）必须去掉，否则文件名带两截扩展名');
      expect(r.files, 3, reason: '还原的文件数来自 unpack，不是安全备份');
      expect(r.bytes, 4321);
      expect(count(), 2);
    });
  });

  // ── 超时 ────────────────────────────────────────────────────────

  test(
    '脚本挂住 → 超时返回人话并杀掉进程（inspect 的 90 秒超时）',
    () async {
      mode(1, 'hang');
      final r = await BackupService.inspect(
          runtime: runtime, inPath: '${tmp.path}/in.pcbak', password: 'pw-12345678');
      expect(r.ok, isFalse);
      expect(r.error, contains('操作超时'));
      expect(r.error, contains('数据量可能太大'),
          reason: '超时的常见原因是包太大，要给用户一个方向');
      // 90 秒 → inMinutes = 1（这条消息里的分钟数就是从超时算出来的）。
      expect(r.error, contains('1 分钟'), reason: 'r.error=${r.error}');
      expect(count(), 1);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
