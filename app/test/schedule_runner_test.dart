/// 定时任务**执行链**（`local/schedule_runner.dart` 的 start / _check / _execute）。
///
/// ## 为什么补这一组（0.90 测试周期）
///
/// 这条链是「到点真的会跑一次」的唯一保证：进程内调度器 → `DshRuntime.headless()`
/// → 落一条运行历史 → 给用户一句结论。此前 `test/schedule_next_run_test.dart`
/// 只覆盖了**下次运行时间的纯计算**，`start / _check / runNow / recordRun`
/// 这条执行链**一条测试都没有** —— 而它恰恰是「任务没跑」时最该先怀疑的地方。
///
/// ## 方法
///
/// * 用一个 **子类化 `DshRuntime` 的假运行时**（`headless` 是普通虚方法），
///   记录被调用的 prompt，可配置退出码 / 抛异常 / 挂起 —— 不起真进程、不调模型；
/// * 用**普通 `test()`** 而不是 `testWidgets`：本文件一行 UI 都没有，
///   普通测试没有 FakeAsync，`Timer.periodic` 与文件 IO 都是**真的**，
///   「到点会跑」这种时间相关行为不必和假时钟搏斗；
/// * `tick` 拉到毫秒级，让「每个 tick 检查一次」在几百毫秒内可观测。
library;

import 'dart:async';
import 'dart:io';

import 'package:dsh_mobile/data/schedule_store.dart';
import 'package:dsh_mobile/local/dsh_runtime.dart';
import 'package:dsh_mobile/local/schedule_runner.dart';
import 'package:flutter_test/flutter_test.dart';

/// 假运行时：不碰进程，只记账。
class _FakeRuntime extends DshRuntime {
  _FakeRuntime({
    this.exitCode = 0,
    this.stdoutText = '输出内容',
    this.stderrText = '',
    this.throwing,
  }) : super(<String, dynamic>{});

  /// headless 收到的 prompt（按调用顺序）。
  final List<String> prompts = <String>[];

  int exitCode;
  String stdoutText;
  String stderrText;

  /// 非 null 时 headless 直接抛它（模拟"运行时起不来"）。
  Object? throwing;

  /// 非 null 时 headless 卡在这里直到它完成（用来制造"正在执行"窗口）。
  Completer<void>? gate;

  /// 真实调用次数（与 prompts.length 同步，但 gate 期间也能看出来）。
  int get calls => prompts.length;

  @override
  Future<DshRunResult> headless(
    String task, {
    Map<String, String>? extraEnv,
    Duration timeout = const Duration(minutes: 10),
    Future<void>? cancel,
  }) async {
    prompts.add(task);
    final g = gate;
    if (g != null) await g.future;
    final e = throwing;
    if (e != null) throw e;
    return DshRunResult(
      exitCode: exitCode,
      stdout: stdoutText,
      stderr: stderrText,
    );
  }
}

void main() {
  late Directory tmp;
  late ScheduleStore store;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dsh-sched-runner-');
    store = ScheduleStore(tmp.path);
    await store.load();
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 建一条任务并直接把 `nextRunAt` 拨到 [dueIn] 之后。
  ///
  /// ⚠️ 不能靠 `hour/minute` 让它"自然到点"：`add()` 里的 `_recompute`
  /// 会把今天的时刻已过的情况顺延到明天。这里绕过重算、直接改字段，
  /// 正是 `_check()` 在真机上看到的形态（时间到了）。
  Schedule dueSchedule(ScheduleStore s, {required Duration dueIn}) {
    final sch = Schedule(
      id: 'sch-due',
      name: '早报任务',
      prompt: '写一份日报',
      repeat: ScheduleRepeat.daily,
      hour: 8,
      minute: 0,
    );
    s.add(sch);
    sch.nextRunAt = DateTime.now().add(dueIn);
    return sch;
  }

  /// 等条件成立（普通 test 里是真时钟，轮询即可）。
  Future<bool> waitUntil(bool Function() cond,
      {Duration timeout = const Duration(seconds: 5)}) async {
    final end = DateTime.now().add(timeout);
    while (!cond()) {
      if (DateTime.now().isAfter(end)) return false;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return true;
  }

  /// 安全收尾：等它空闲了再 dispose。
  ///
  /// ⚠️ 直接 dispose 会撞上还在飞的 `_execute`：`finally` 里那句
  /// `runningTask.value = null` 会落在已 dispose 的 ValueNotifier 上
  /// （第一版就是这么炸的 —— 失败之后 async尾巴又报了一次）。
  Future<void> stopRunner(ScheduleRunner r) async {
    await waitUntil(() => !r.busy);
    r.dispose();
  }


  group('到点就真的跑一次（start → _check → _execute）', () {
    test('到点的任务起一次 headless，并落一条成功历史', () async {
      final fake = _FakeRuntime();
      final sch = dueSchedule(store, dueIn: const Duration(seconds: -1));
      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(hours: 1),
      );
      addTearDown(() => stopRunner(runner));

      await runner.start();

      expect(await waitUntil(() => fake.calls == 1), isTrue,
          reason: '到点了却没起会话 —— 这正是"定时任务不跑"的形态');
      expect(fake.prompts, <String>['写一份日报'],
          reason: '发给模型的必须是任务的 prompt（和手打消息同一条通道）');

      // ⚠️ 等的是"整条执行链走完"：`recordRun` 先插历史、再落盘，
      //    `lastOutcome` 是最后一步 —— 只等 runs 非空会抢在它前面。
      expect(
          await waitUntil(
              () => store.runs.isNotEmpty && runner.lastOutcome.value != null),
          isTrue);
      final run = store.runs.first;
      expect(run.ok, isTrue);
      expect(run.missed, isFalse);
      expect(run.taskName, '早报任务');
      expect(run.summary, contains('输出内容'));
      expect(sch.lastOk, isTrue);
      expect(sch.lastRunAt, isNotNull);
      expect(runner.lastOutcome.value, contains('执行成功'));
      expect(runner.busy, isFalse, reason: '跑完必须把 busy 复位，否则后面的任务全被挡住');
      expect(runner.runningTask.value, isNull);
    });

    test('没到点的任务不跑', () async {
      final fake = _FakeRuntime();
      final sch = dueSchedule(store, dueIn: const Duration(hours: 2));
      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(milliseconds: 30),
      );
      addTearDown(() => stopRunner(runner));

      await runner.start();
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(fake.calls, 0, reason: '没到点就起会话 = 白烧一次额度');
      expect(store.runs, isEmpty);
      expect(sch.nextRunAt, isNotNull);
    });

    test('停用的任务与没有下次时间的任务不会被 _check 选中', () async {
      final fake = _FakeRuntime();

      final off = Schedule(
        id: 'sch-off',
        name: '已停用',
        prompt: '不该跑',
        enabled: false,
      );
      await store.add(off);
      off.nextRunAt = DateTime.now().subtract(const Duration(seconds: 5));

      final noNext = Schedule(
        id: 'sch-null',
        name: '没有下次时间',
        prompt: '也不该跑',
      );
      await store.add(noNext);
      noNext.nextRunAt = null;

      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(milliseconds: 30),
      );
      addTearDown(() => stopRunner(runner));

      await runner.start();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(fake.calls, 0, reason: '停用/无下次时间的任务到点了也不能跑');
      expect(store.runs, isEmpty);
    });

    test('start 先把"错过很久"的记成已错过，而不是假装跑过', () async {
      final fake = _FakeRuntime();
      final sch = dueSchedule(store, dueIn: const Duration(minutes: -10));
      final planned = sch.nextRunAt!;
      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(hours: 1),
      );
      addTearDown(() => stopRunner(runner));

      await runner.start();
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(fake.calls, 0, reason: 'App 没运行时错过的计划不该被补跑成一次真实调用');
      expect(store.runs, hasLength(1));
      final run = store.runs.first;
      expect(run.missed, isTrue, reason: '错过必须如实记成"已错过"');
      expect(run.ok, isFalse);
      expect(run.at, planned, reason: '错过的记录时间应当是原计划时间，不是发现它的时间');
      expect(run.summary, contains('已错过'));
      expect(sch.lastOk, isNull, reason: 'missed 不能记成成功或失败，只能是"没跑"');
      expect(sch.nextRunAt!.isAfter(DateTime.now()), isTrue,
          reason: '记完错过必须顺延到下一次，否则它会一直停在过去');
    });

    test('tick 会周期性检查，但同一时刻只跑一个（busy 挡住重复执行）', () async {
      final fake = _FakeRuntime()
        ..gate = Completer<void>();
      final sch = dueSchedule(store, dueIn: const Duration(milliseconds: -1));
      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(milliseconds: 30),
      );
      addTearDown(() async {
        if (!(fake.gate?.isCompleted ?? true)) fake.gate!.complete();
        await stopRunner(runner);
      });

      await runner.start();
      expect(await waitUntil(() => runner.busy), isTrue);
      expect(runner.runningTask.value, '早报任务');

      // 让好几个 tick 走过去：任务还挂着，不能被再拉起来一次。
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(fake.calls, 1, reason: 'busy 期间 _check 必须直接返回');
      expect(store.runs, isEmpty, reason: '没跑完就不该先落历史');

      fake.gate!.complete();
      expect(await waitUntil(() => !runner.busy), isTrue);

      // 跑完之后 _recompute 把下次时间推到明天 → 后续 tick 不该再跑。
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(fake.calls, 1, reason: '同一条任务不能在一个时间点上跑第二次');
      expect(store.runs, hasLength(1));
      expect(sch.nextRunAt!.isAfter(DateTime.now()), isTrue);
    });

    test('stop() 之后不再检查，dispose() 不留挂起的定时器', () async {
      final fake = _FakeRuntime();
      final sch = dueSchedule(store, dueIn: const Duration(milliseconds: 80));

      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(milliseconds: 30),
      );
      await runner.start();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(fake.calls, 1, reason: '正常情况下 tick 应当把它查出来并跑掉');

      // 第二个调度器：起来就停，之后时间到了也不该跑。
      final fake2 = _FakeRuntime();
      final sch2 = Schedule(
        id: 'sch-2',
        name: '停掉的任务',
        prompt: '停掉之后不该跑',
      );
      await store.add(sch2);
      sch2.nextRunAt = DateTime.now().add(const Duration(milliseconds: 60));
      final runner2 = ScheduleRunner(
        store: store,
        runtimeOf: () => fake2,
        tick: const Duration(milliseconds: 30),
      );
      await runner2.start();
      runner2.stop();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(fake2.calls, 0, reason: 'stop() 必须真的取消定时器');
      expect(sch.nextRunAt, isNotNull);

      runner2.dispose();
      expect(runner2.busy, isFalse);
    });
  });

  group('runNow：手动「立即运行一次」', () {
    test('不看计划时间，直接执行并把结论返回给用户', () async {
      final fake = _FakeRuntime();
      final sch = Schedule(
        id: 'sch-manual',
        name: '手动任务',
        prompt: '现在就跑',
        repeat: ScheduleRepeat.daily,
        hour: 8,
        minute: 0,
      );
      await store.add(sch);
      sch.nextRunAt = DateTime.now().add(const Duration(days: 1)); // 明天才到点

      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(hours: 1),
      );
      addTearDown(() => stopRunner(runner));

      final outcome = await runner.runNow(sch);

      expect(fake.calls, 1, reason: 'runNow 不该等计划时间');
      expect(fake.prompts, <String>['现在就跑']);
      expect(outcome, contains('执行成功'),
          reason: 'runNow 的返回值是给用户看的结论，不能是空串或 null');
      expect(store.runs, hasLength(1));
      expect(store.runs.first.ok, isTrue);
    });

    test('正在跑时再点一次 → 给出中文提示且不起第二次', () async {
      final fake = _FakeRuntime()..gate = Completer<void>();
      final sch = Schedule(
        id: 'sch-busy',
        name: '慢任务',
        prompt: '慢的',
      );
      await store.add(sch);

      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(hours: 1),
      );
      addTearDown(() async {
        if (!fake.gate!.isCompleted) fake.gate!.complete();
        await stopRunner(runner);
      });

      final first = runner.runNow(sch);
      expect(await waitUntil(() => runner.busy), isTrue);

      final second = await runner.runNow(sch);
      expect(second, '已有任务在执行中，请等它跑完。',
          reason: '必须是一句能直接给用户看的中文，而不是静默什么都不做');
      expect(fake.calls, 1);

      fake.gate!.complete();
      await first;
      expect(runner.busy, isFalse);
    });
  });

  group('执行失败也要如实记录（_execute 的 catch 分支）', () {
    test('退出码非 0 → 记失败，结论写"执行失败"并带上 stderr', () async {
      final fake = _FakeRuntime(
        exitCode: 1,
        stdoutText: '',
        stderrText: '模型没配好',
      );
      final sch = dueSchedule(store, dueIn: const Duration(seconds: -1));
      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(hours: 1),
      );
      addTearDown(() => stopRunner(runner));

      await runner.start();
      expect(await waitUntil(() => store.runs.isNotEmpty), isTrue);

      expect(store.runs.first.ok, isFalse);
      expect(store.runs.first.summary, contains('模型没配好'),
          reason: 'stdout 空时要用 stderr，否则用户只看到"失败"两个字');
      expect(sch.lastOk, isFalse);
      expect(runner.lastOutcome.value, contains('执行失败'));
      expect(runner.busy, isFalse, reason: '失败之后也必须复位 busy');
      expect(runner.runningTask.value, isNull);
    });

    test('headless 直接抛异常 → 记一条失败历史，页面不炸', () async {
      final fake = _FakeRuntime(throwing: StateError('node 起不来'));
      final sch = dueSchedule(store, dueIn: const Duration(seconds: -1));
      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(hours: 1),
      );
      addTearDown(() => stopRunner(runner));

      await runner.start();
      expect(await waitUntil(() => store.runs.isNotEmpty), isTrue);

      final run = store.runs.first;
      expect(run.ok, isFalse);
      expect(run.missed, isFalse, reason: '跑挂了是"失败"，不是"错过"');
      expect(run.summary, contains('执行异常'));
      expect(runner.lastOutcome.value, contains('执行异常'));
      expect(runner.busy, isFalse);
      expect(sch.lastOk, isFalse);
    });

    test('输出很长时摘要截断成一行（历史不该被整段日志塞满）', () async {
      final fake = _FakeRuntime(stdoutText: 'x' * 5000);
      final sch = dueSchedule(store, dueIn: const Duration(seconds: -1));
      final runner = ScheduleRunner(
        store: store,
        runtimeOf: () => fake,
        tick: const Duration(hours: 1),
      );
      addTearDown(() => stopRunner(runner));

      await runner.start();
      expect(await waitUntil(() => store.runs.isNotEmpty), isTrue);

      final summary = store.runs.first.summary;
      expect(summary.length, lessThanOrEqualTo(301),
          reason: '300 字上限 + 一个省略号');
      expect(summary, endsWith('…'));
      expect(summary.contains('\n'), isFalse, reason: '必须压成一行');
    });
  });
}
