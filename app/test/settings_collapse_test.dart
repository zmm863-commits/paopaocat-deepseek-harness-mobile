/// 设置页两个真机反馈的回归测试（2026-11-28）。
///
/// ## 反馈原文
///
///   ①「设置页面，经常性的抖动，快速滑屏，经常性的跳出到设置的最初页面」
///      + 「比如你打开外观，快速滑动，就看见外观设置页面关闭了」
///   ②「外观点一下，还要再点一下才能进入设置页面。多套了一层」
///
/// ## ①的根因（实测确认，不是猜的）
///
/// 设置页是 `ListView(children: [...])` —— 滚出屏幕的子项会被**销毁**，
/// `DshCollapsibleSection` 里那个 `_open` 就丢了；滚回来时它是"初次打开"的样子
/// （收起）。展开/收起还会改变子项高度 → 滚动偏移被夹回 → 看起来像"跳回最初页面"。
///
/// 安卓真机复现：点「外观与语言」→ `已展开`；滚到底再滚回顶部 → `已收起`。
///
/// 修法：设置页的折叠块用 `persistOpen: true`，状态存进路由的 PageStorage 桶
/// （子项被销毁也不丢）。**默认关** —— 别的页面"离开就收起"是有意行为
/// （创作台入口屏的测试就断言了这一点）。
///
/// ## ②的根因
///
/// 「外观与语言」组里只有一块内容（`外观`），却套了组 + 板块两级折叠：
/// 点组头只展开了组，还得再点一次「外观」。现在组内直接摊开内容 —— 点一次就到。
library;

import 'dart:io';

import 'package:dsh_mobile/ui/widgets/dsh_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 一屏放不下的列表：让目标折叠块滚出去（ListView 会销毁它）。
  Future<void> pumpTallList(
    WidgetTester tester, {
    required bool persistOpen,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(
          children: <Widget>[
            DshCollapsibleSection(
              title: '折叠块',
              persistOpen: persistOpen,
              child: const SizedBox(height: 900, child: Text('面板内容')),
            ),
            for (var i = 0; i < 40; i++)
              SizedBox(height: 200, child: Text('填充 $i')),
          ],
        ),
      ),
    ));
  }

  Future<void> tapHeader(WidgetTester tester) async {
    await tester.tap(find.text('折叠块'));
    await tester.pumpAndSettle();
  }

  group('折叠块：滚出屏幕再滚回来', () {
    testWidgets('persistOpen=true → 展开态必须还在（设置页用的就是它）', (tester) async {
      await pumpTallList(tester, persistOpen: true);
      await tapHeader(tester);
      expect(find.text('面板内容'), findsOneWidget, reason: '点一下应该展开');

      // 滚到很远（折叠块被销毁），再滚回顶部。
      await tester.drag(find.byType(ListView), const Offset(0, -4000));
      await tester.pumpAndSettle();
      expect(find.text('面板内容'), findsNothing, reason: '前提：它确实被滚出屏幕了');
      await tester.drag(find.byType(ListView), const Offset(0, 4000));
      await tester.pumpAndSettle();

      expect(find.text('面板内容'), findsOneWidget,
          reason: '这就是用户说的"快速滑动，外观设置页面关闭了" —— 修好后不该再关');
    });

    testWidgets('persistOpen=false → 回来是收起的（其它页面的有意行为，别改坏）',
        (tester) async {
      await pumpTallList(tester, persistOpen: false);
      await tapHeader(tester);
      expect(find.text('面板内容'), findsOneWidget);

      await tester.drag(find.byType(ListView), const Offset(0, -4000));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, 4000));
      await tester.pumpAndSettle();

      expect(find.text('面板内容'), findsNothing,
          reason: '创作台入口屏靠这一条"回来重新收起"，改成持久化会让它的测试红');
    });
  });

  test('「外观与语言」组内不再套二级折叠（点一次就进设置页）', () {
    final src = File('lib/ui/pages/settings_tab.dart').readAsStringSync();
    final start = src.indexOf("title: context.tr('外观与语言')");
    expect(start, greaterThan(0), reason: '这个组的标题不该被改名');
    // 组内到下一个组之前的片段
    final nextGroup = src.indexOf('DshGroupSection(', start);
    final seg = src.substring(start, nextGroup > 0 ? nextGroup : src.length);
    expect(seg.contains('DshCollapsibleSection('), isFalse,
        reason: '组内再套一层折叠 = 要点两次（用户原话「多套了一层」）');
    expect(seg.contains('_appearanceSection('), isTrue,
        reason: '外观设置的内容本身还要在（只是不再套一层折叠）');
  });
}
