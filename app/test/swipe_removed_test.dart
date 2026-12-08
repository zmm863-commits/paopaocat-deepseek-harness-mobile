/// 「左右滑动切换页面」下架的静态锁（0.86 用户要求：「普遍反映左右滑动不好用，
/// 关闭这个功能」）。
///
/// ## 为什么用"读源码"而不是点界面
///
/// 这个功能的问题不在某个页面上，而在**壳层盖了一层横滑手势**：它会和页面内容
/// 自己的横滑（Bot 页的网页、横向滚动的卡片/表格）抢手势。要钉住"它不会再回来"，
/// 最直接的判据就是源码里不再有横向拖动回调；真去 pump 整个 `AppShell` 反而
/// 要拉起运行时、插件和一堆平台通道，测起来更像在测环境。
///
/// 项目里已有同类做法（见 `ai_role_test.dart` 里读源码断言的那两条）。
///
/// 钉三件事：
///   ① 壳层不再接 `onHorizontalDrag*`（手势层删干净了，不是留个空壳）；
///   ② 设置里不再有 `swipeSwitch`（没有功能就不该留一个点了没用的开关）；
///   ③ `PageView` 的 physics 仍是 `NeverScrollableScrollPhysics`
///      —— 否则手势会从 PageView 自己那条路回来。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String path) => File(path).readAsStringSync();

void main() {
  group('左右滑动切页：整功能下架（0.86）', () {
    test('壳层不再接横向拖动', () {
      final src = _read('lib/ui/app_shell.dart');
      expect(src.contains('onHorizontalDragStart'), isFalse,
          reason: '0.86 起切页只靠底部标签；留着拖动回调就会重新和内容抢手势');
      expect(src.contains('onHorizontalDragUpdate'), isFalse);
      expect(src.contains('onHorizontalDragEnd'), isFalse);
      expect(src.contains('_edgeGutter'), isFalse,
          reason: '边缘让位常量只为拖动层存在，拖动层删了它就该一起消失');
    });

    test('PageView 自己不吃滑动（否则手势从这条路回来）', () {
      final src = _read('lib/ui/app_shell.dart');
      expect(src.contains('NeverScrollableScrollPhysics'), isTrue,
          reason: 'PageView 若可滑动，壳层仍是"能横滑切页"，只是换了个实现');
    });

    test('设置里不再有滑动开关（状态 / UI 都不留）', () {
      final settings = _read('lib/state/app_settings.dart');
      final ui = _read('lib/ui/pages/settings_tab.dart');
      for (final src in <String>[settings, ui]) {
        expect(src.contains('swipeSwitch'), isFalse,
            reason: '功能没了，开关也不能留 —— 点它不会改变任何事，比没有更糟');
      }
      expect(ui.contains("tr('左右滑动切换页面')"), isFalse,
          reason: '外观页不该再出现这个选项的名称（注释里提历史可以，界面上不行）');
    });
  });
}
