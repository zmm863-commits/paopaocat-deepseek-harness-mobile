/// `testWidgets` 的 fake-async 与**真实文件 I/O** 之间的桥（测试辅助，不是用例）。
///
/// ## 为什么需要它
///
/// `testWidgets` 跑在 FakeAsync 里：FakeAsync 只会刷**它自己的**微任务与定时器，
/// 而真实 I/O（`File.exists()` / `Directory.list()` / `File.stat()` /
/// `File.writeAsString()` …）的完成回调由**真实事件循环**投递 ——
/// 于是那些 future 在 `testWidgets` 里**永远不会完成**，
/// `pumpAndSettle` 会一路等到 10 分钟超时。
/// 这个坑本项目踩过两次，都记在文件头：
///   * `test/kb_page_notice_test.dart`（`KbStore.list()` 里的 `readAsString`）；
///   * `test/mcp_page_test.dart` 的 `_flushSave`（`CustomMcpStore.save()`）。
///
/// ## 怎么用
///
/// `tester.runAsync(...)` 在**真实事件循环**里跑一小段，把排队中的 I/O 放过去；
/// 回到外面再 `tester.pump(...)` —— 刷掉 FakeAsync 的微任务并渲染一帧。
/// **一轮只推进一次真实 I/O**（完成回调排进 fake 微任务队列，必须靠下一次
/// `pump` 才会被刷掉），所以扫描器那种 `exists → list → stat → list → …`
/// 的链子要走很多轮 —— 默认给足 [rounds]，或传 [until] 在目标出现时提前收工。
///
/// 用固定轮数而不是 `pumpAndSettle`：本 App 的页面里有 1Hz 计时器
/// （生成耗时指示）与常驻动画，`pumpAndSettle` 会等满 10 分钟超时。
library;

import 'package:flutter_test/flutter_test.dart';

/// 交替 [rounds] 轮「真实时间 + 假时间渲染」，让页面里的真实 I/O 走完。
///
/// * [gap]：每轮给真实事件循环的时间（同时也是假时钟前进的步长）；
/// * [until]：返回 true 时提前收工（省掉没必要的时间，也避免假时钟走太远）。
Future<void> pumpWithRealIo(
  WidgetTester tester, {
  int rounds = 80,
  Duration gap = const Duration(milliseconds: 8),
  bool Function()? until,
}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(() => Future<void>.delayed(gap));
    await tester.pump(gap);
    if (until != null && until()) return;
  }
}
