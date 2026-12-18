/// 定时任务**运行历史与错过判定**（`data/schedule_store.dart` 的
/// `recordRun` / `markMissedIfStale`）。
///
/// ## 为什么单独一组
///
/// 「下次运行时间怎么算」已经有 `test/schedule_next_run_test.dart` 覆盖，
/// 这里只补**另外半条链**：
///
///   * `recordRun`：跑完之后把历史、状态、下次时间、**落盘**一次做对；
///   * `markMissedIfStale`：App 没运行时错过的计划**如实记成"已错过"**，
///     这是本 App 明写在界面上的承诺（"恢复后会把错过的记录标成「已错过」"），
///     记错的表现是"假装跑过"——用户以为任务执行了，其实一次都没有。
///
/// 用普通 `test()`（非 testWidgets）：没有 UI、没有假时钟，文件 IO 是真的，
/// 「持久化」这件事才验得出来（新建一个 store 从同一个目录读回来）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:dsh_mobile/data/schedule_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  late ScheduleStore store;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dsh-sched-store-');
    store = ScheduleStore(tmp.path);
    await store.load();
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Schedule daily({String id = 'sch-1', String name = '早报'}) => Schedule(
        id: id,
        name: name,
        prompt: '写日报',
        repeat: ScheduleRepeat.daily,
        hour: 8,
        minute: 0,
      );

  /// 从盘上重新读一份 store（验证"真的持久化了"，而不是只在内存里）。
  Future<ScheduleStore> reload() async {
    final s2 = ScheduleStore(tmp.path);
    await s2.load();
    return s2;
  }

  group('recordRun：跑完这一下要记成什么样', () {
    test('更新任务状态 + 把历史插到最前 + 落盘', () async {
      final s = daily();
      await store.add(s);

      await store.recordRun(
        s,
        ScheduleRun(
          at: DateTime(2026, 12, 18, 8, 0),
          ok: true,
          summary: '写好了',
          taskName: '早报',
        ),
      );

      expect(s.lastRunAt, DateTime(2026, 12, 18, 8, 0));
      expect(s.lastOk, isTrue);
      expect(s.lastSummary, '写好了');
      expect(store.runs, hasLength(1));
      expect(store.runs.first.summary, '写好了');
      // 跑完要顺延到下一次，否则下一个 tick 会把它再跑一遍。
      expect(s.nextRunAt, isNotNull);
      expect(s.nextRunAt!.isAfter(DateTime.now()), isTrue);

      final disk = await reload();
      expect(disk.runs, hasLength(1), reason: '历史必须落盘，重启后还得看得见');
      expect(disk.runs.first.at, DateTime(2026, 12, 18, 8, 0));
      expect(disk.runs.first.taskName, '早报');
      expect(disk.schedules.first.lastOk, isTrue);
      expect(disk.schedules.first.lastSummary, '写好了');
    });

    test('失败的历史插在最前（新的在上）', () async {
      final s = daily();
      await store.add(s);
      await store.recordRun(
          s,
          ScheduleRun(
              at: DateTime(2026, 12, 18, 8, 0),
              ok: true,
              summary: '第一次成功',
              taskName: '早报'));
      await store.recordRun(
          s,
          ScheduleRun(
              at: DateTime(2026, 12, 18, 9, 0),
              ok: false,
              summary: '第二次失败',
              taskName: '早报'));

      expect(store.runs.map((r) => r.summary).toList(),
          <String>['第二次失败', '第一次成功'],
          reason: '历史按时间倒序，最新的一条要最先看到');
      expect(s.lastOk, isFalse, reason: '最后一次失败就不能显示成成功');
    });

    test('历史最多留 50 条（不设上限会无限膨胀）', () async {
      final s = daily();
      await store.add(s);
      for (var i = 0; i < ScheduleStore.kMaxRuns + 10; i++) {
        await store.recordRun(
          s,
          ScheduleRun(
            at: DateTime(2026, 1, 1).add(Duration(minutes: i)),
            ok: true,
            summary: 'run-$i',
            taskName: '早报',
          ),
        );
      }
      expect(store.runs, hasLength(ScheduleStore.kMaxRuns));
      expect(store.runs.first.summary, 'run-${ScheduleStore.kMaxRuns + 9}',
          reason: '裁剪要留最新的，不能把新的裁掉');
      final disk = await reload();
      expect(disk.runs, hasLength(ScheduleStore.kMaxRuns));
    });

    test('"仅一次" 跑过就停用：enabled=false、nextRunAt=null（且持久化）', () async {
      final s = Schedule(
        id: 'sch-once',
        name: '一次性',
        prompt: '跑一次',
        repeat: ScheduleRepeat.once,
        hour: 8,
        minute: 0,
      );
      await store.add(s);
      expect(s.nextRunAt, isNotNull, reason: '还没跑之前必须排上时间');

      await store.recordRun(
        s,
        ScheduleRun(
          at: DateTime.now(),
          ok: true,
          summary: '跑完了',
          taskName: '一次性',
        ),
      );

      expect(s.enabled, isFalse, reason: '跑过的一次性任务不能再触发');
      expect(s.nextRunAt, isNull, reason: '同上，否则到点还会再跑一次');

      final disk = await reload();
      expect(disk.schedules.first.enabled, isFalse);
      expect(disk.schedules.first.nextRunAt, isNull);
      expect(disk.enabledCount, 0);
    });

    test('"仅一次" 记成 missed 时不改成失败，也不再排时间', () async {
      // 错过的"仅一次"：已经没有可跑的将来时刻了（过去的时间补不了）。
      final s = Schedule(
        id: 'sch-once-missed',
        name: '错过的一次性',
        prompt: 'x',
        repeat: ScheduleRepeat.once,
        hour: 8,
        minute: 0,
      );
      await store.add(s);

      await store.recordRun(
        s,
        ScheduleRun(
          at: DateTime.now().subtract(const Duration(hours: 2)),
          ok: false,
          missed: true,
          summary: '已错过：计划时间到达时 App 未运行',
          taskName: '错过的一次性',
        ),
      );

      expect(s.lastOk, isNull, reason: 'missed 不是成功也不是失败，是"没跑"');
      expect(s.nextRunAt, isNull, reason: '补不了过去的时间，只能不再排');
      expect(store.runs.first.missed, isTrue);
      expect(s.enabled, isTrue,
          reason: '（现状如此）missed 分支不改 enabled —— 界面上显示"已停用"'
              '靠的是 nextRunAt 为空，这条钉住当前行为');
    });

    test('每天的任务跑完 → 下次时间顺延到下一次 08:00', () async {
      final s = daily();
      await store.add(s);

      await store.recordRun(
        s,
        ScheduleRun(
          at: DateTime.now(),
          ok: true,
          summary: 'ok',
          taskName: '早报',
        ),
      );

      expect(s.nextRunAt, isNotNull);
      expect(s.nextRunAt!.isAfter(DateTime.now()), isTrue);
      // 当前时刻还没过 08:00 时，"下一次 08:00"就是同一个值 —— 这是对的，
      // 所以断言的是"仍是下一个 08:00 且在未来"，而不是"值变了"。
      // ignore: avoid_unused_constructor_parameters
      expect(s.nextRunAt!.hour, 8);
      expect(s.nextRunAt!.minute, 0);
    });
  });

  group('markMissedIfStale：App 没运行时错过的要如实记', () {
    test('超过 3 分钟没触发 → 记一条 missed，lastOk 置空，下次时间顺延', () async {
      final s = daily();
      await store.add(s);
      final planned = DateTime.now().subtract(const Duration(minutes: 10));
      s.nextRunAt = planned;

      await store.markMissedIfStale();

      expect(store.runs, hasLength(1), reason: '错过必须留下记录，不能什么都不写');
      final run = store.runs.first;
      expect(run.missed, isTrue);
      expect(run.ok, isFalse);
      expect(run.at, planned, reason: '记录的时间应是原计划时间，不是"发现错过"的时间');
      expect(run.taskName, '早报');
      expect(run.summary, contains('已错过'));

      expect(s.lastRunAt, planned);
      expect(s.lastOk, isNull, reason: 'missed 绝不能记成成功或失败');
      expect(s.lastSummary, contains('已错过'));
      expect(s.nextRunAt!.isAfter(DateTime.now()), isTrue,
          reason: '记完必须顺延，否则它会一直停在过去、每次启动都重复记');
      expect(s.nextRunAt, isNot(planned));

      final disk = await reload();
      expect(disk.runs, hasLength(1));
      expect(disk.runs.first.missed, isTrue);
      expect(disk.schedules.first.lastOk, isNull);
    });

    test('只差 1 分钟（在容忍窗口内）→ 不算错过', () async {
      final s = daily();
      await store.add(s);
      s.nextRunAt = DateTime.now().subtract(const Duration(minutes: 1));

      await store.markMissedIfStale();

      expect(store.runs, isEmpty, reason: '刚到点的不该被记成错过');
      expect(s.lastRunAt, isNull);
      expect(s.nextRunAt!.isBefore(DateTime.now()), isTrue,
          reason: '没被改动 → 还是那个已过期的时刻，交给 _check 去跑');
    });

    test('自定义容忍窗口：missedAfter 可以收紧', () async {
      final s = daily();
      await store.add(s);
      s.nextRunAt = DateTime.now().subtract(const Duration(minutes: 5));

      await store.markMissedIfStale(missedAfter: const Duration(minutes: 1));

      expect(store.runs, hasLength(1));
      expect(store.runs.first.missed, isTrue);
    });

    test('停用的任务 / 没有下次时间的任务 → 跳过', () async {
      final off = daily(id: 'sch-off', name: '停用的');
      off.enabled = false;
      off.nextRunAt = DateTime.now().subtract(const Duration(minutes: 10));
      await store.add(off);
      off.nextRunAt = DateTime.now().subtract(const Duration(minutes: 10));

      final none = daily(id: 'sch-none', name: '没时间的');
      await store.add(none);
      // ⚠️ 必须在 add 之后清：add() 里的 _recompute 会把它重新算出来。
      none.nextRunAt = null;

      await store.markMissedIfStale();

      expect(store.runs, isEmpty, reason: '停用/无下次时间的任务根本没有"错过"这回事');
      expect(off.lastRunAt, isNull);
      expect(none.lastRunAt, isNull);
    });

    test('一条都没变 → 不写盘、不通知（避免每次启动都白写一次文件）', () async {
      final s = daily();
      await store.add(s);
      s.nextRunAt = DateTime.now().add(const Duration(hours: 1));
      final file = File('${tmp.path}/schedules.json');
      if (file.existsSync()) file.deleteSync();
      var notified = 0;
      store.addListener(() => notified++);

      await store.markMissedIfStale();

      expect(store.runs, isEmpty);
      expect(notified, 0, reason: '没变化就不该 notifyListeners（UI 会白重建一次）');
      expect(file.existsSync(), isFalse, reason: '没变化就不该落盘');
    });

    test('有多条任务时只记真正过期的那几条', () async {
      final stale = daily(id: 'sch-stale', name: '过期的');
      await store.add(stale);
      stale.nextRunAt = DateTime.now().subtract(const Duration(minutes: 9));

      final fresh = daily(id: 'sch-fresh', name: '没过期的');
      await store.add(fresh);
      fresh.nextRunAt = DateTime.now().add(const Duration(minutes: 5));

      await store.markMissedIfStale();

      expect(store.runs, hasLength(1));
      expect(store.runs.first.taskName, '过期的');
      expect(stale.lastOk, isNull);
      expect(fresh.lastRunAt, isNull, reason: '没过期的不能被顺手记一笔');
    });

    test('错过之后文件内容能被旧版本读回（JSON 形状别变）', () async {
      final s = daily();
      await store.add(s);
      s.nextRunAt = DateTime.now().subtract(const Duration(minutes: 10));
      await store.markMissedIfStale();

      final raw = jsonDecode(File('${tmp.path}/schedules.json').readAsStringSync())
          as Map<String, dynamic>;
      expect(raw.keys, containsAll(<String>['schedules', 'runs', 'calendarSync']));
      final run = (raw['runs'] as List).first as Map<String, dynamic>;
      expect(run.keys,
          containsAll(<String>['at', 'ok', 'summary', 'missed', 'taskName']));
      expect(run['missed'], isTrue);
      expect(DateTime.tryParse(run['at'] as String), isNotNull);
    });
  });
}
