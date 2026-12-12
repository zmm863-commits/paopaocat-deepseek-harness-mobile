// 「从通知打开会话」的路由查询（0.88，2026-12-12）
//
// 点「会话完成」通知要跳到对应会话，路由需要两样东西：会话 id（通知的
// tag 本来就是它）和该会话的工作目录（ChatPage 的 resume 路径要用）。
// 这里钉的是 WorkspaceStore.cwdOfSession 的三条性质：
//   1. live 登记过的会话（本次运行里发过消息的）能查到 cwd；
//   2. 只在磁盘索引里的历史会话也能查到（进程被杀后点通知的场景）；
//   3. 查不到返回 null —— 调用方退化为不带工作区恢复，而不是卡死或猜一个。

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/data/workspace_store.dart';

void main() {
  test('live 登记的会话能按 id 查到 cwd', () {
    final ws = WorkspaceStore('/tmp/dsh-test-home');
    ws.noteSession(id: 'sess-a-1234567890', cwd: '/tmp/ws/alpha', title: 'A 会话');
    expect(ws.cwdOfSession('sess-a-1234567890'), '/tmp/ws/alpha');
  });

  test('只在磁盘索引里的历史会话也能查到（进程被杀后点通知）', () async {
    final ws = WorkspaceStore('/tmp/dsh-test-home2');
    // refreshIndex 的 loader 模拟磁盘索引：返回一条历史会话。
    await ws.refreshIndex(() async => <DshSession>[
          DshSession(
            id: 'sess-old',
            cwd: '/tmp/ws/beta',
            title: 'B 历史会话',
          ),
        ]);
    expect(ws.cwdOfSession('sess-old'), '/tmp/ws/beta');
  });

  test('查不到返回 null（调用方退化为不带工作区恢复，不猜路径）', () {
    final ws = WorkspaceStore('/tmp/dsh-test-home3');
    expect(ws.cwdOfSession('no-such-session'), isNull);
  });

  test('live 与磁盘同 id 时以 live 为准（live 那份有真实 cwd）', () async {
    final ws = WorkspaceStore('/tmp/dsh-test-home4');
    await ws.refreshIndex(() async => <DshSession>[
          DshSession(id: 'sess-x-1234567890', cwd: '/tmp/ws/stale', title: '旧记录'),
        ]);
    ws.noteSession(id: 'sess-x-1234567890', cwd: '/tmp/ws/fresh', title: 'X 会话');
    expect(ws.cwdOfSession('sess-x-1234567890'), '/tmp/ws/fresh');
  });

  test('live 会话标题为空时回落到磁盘标题（真机「未命名会话」那条）', () async {
    final ws = WorkspaceStore('/tmp/dsh-test-home5');
    await ws.refreshIndex(() async => <DshSession>[
          DshSession(
              id: 'sess-live-1234567890',
              cwd: '/tmp/ws/gamma',
              title: '做一个手机端飞机游戏'),
        ]);
    // 本次运行的会话：有 id 没有标题（标题要等 DSH 自己生成）
    ws.noteSession(
        id: 'sess-live-1234567890', cwd: '/tmp/ws/gamma', title: '');
    final list = ws.sessionsOf('/tmp/ws/gamma');
    expect(list, hasLength(1));
    expect(list.single.title, '做一个手机端飞机游戏',
        reason: '正在进行的会话不该显示「未命名」—— 磁盘那边有标题就用它');
  });
}
