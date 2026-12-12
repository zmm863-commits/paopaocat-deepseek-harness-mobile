/// 「会话里能节选复制」的回归测试（0.86 用户要求）。
///
/// ## 为什么这件事容易悄悄坏掉
///
/// 会话气泡的正文平时是**普通 `Text`**，长按归我们自己的菜单（复制 / 引用 /
/// 重新回答 / 编辑后重发）。这不是随手写的：2026-11-16 真机实测过，
/// 一旦常开 `SelectionArea`，它会赢下手势竞技场 —— 长按弹的是系统的
/// Cut/Copy/Paste，我们自己的菜单**根本不出现**。
///
/// 0.86 的做法是"按需进入"：菜单里点「选择文字」才把正文换成可选区。
/// 于是三件事都可能被改坏，而且坏了**不会报错**、只会"某个功能没反应"：
///   ① 菜单里那个入口没了 → 用户还是只能整条复制；
///   ② 进了选择模式却没有出口（长按已归系统选区，菜单弹不出来）→ 用户被困住；
///   ③ 平时就开着可选区 → 长按菜单弹不出来（复制/引用/重新回答全废）。
/// 这条测试把三者各钉一条，用户消息与 AI 回答都覆盖。
library;

import 'package:dsh_mobile/data/artifacts.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

/// 超过用户气泡的折叠阈值（90）**和** AI 回答的（220）：这样"进选择模式要不要
/// 先展开"对两种气泡都有意义，也顺便覆盖展开/收起那行字。
const String _longText =
    '把这段里的第二句单独复制出来发给同事，别把前后那些上下文一起带过去，'
    '也不要整条转发 —— 整条转发会夹带一堆他不需要的背景，看起来更像在敷衍。'
    '所以这次要能拖选中间那一段，选完直接点系统的复制。'
    '另外还有一层原因：这段内容是从两次不同的会话里拼起来的，前半段是需求，'
    '后半段是结论，中间夹着我自己的猜测和试探 —— 那些猜测不该跟着发出去，'
    '同事只看结论就够了，多出来的东西反而要花时间解释。'
    '如果只能整条复制，每次都得再手工删一遍，删漏一句就变成另一种意思，'
    '这种"复制完还要返工"的活儿重复几次，人就干脆不复了。';

ChatMsg _msg(ChatRole role) => ChatMsg(text: _longText, role: role);

Future<void> _pump(WidgetTester tester, ChatRole role) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: MessageStream(
        messages: <ChatMsg>[_msg(role)],
        artifacts: const <Artifact>[],
        running: false,
        controller: ScrollController(),
        onOpenArtifacts: () {},
        onCopy: (_) {},
        onQuote: (_) {},
      ),
    ),
  ));
  await tester.pump();
}

/// 长按正文，等菜单弹出来。
Future<void> _openMenu(WidgetTester tester) async {
  await tester.longPress(find.text(_longText));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final role in <ChatRole>[ChatRole.user, ChatRole.assistant]) {
    final who = role == ChatRole.user ? '用户消息' : 'AI 回答';

    group('$who：节选复制', () {
      testWidgets('长按菜单里有「选择文字」入口', (tester) async {
        await _pump(tester, role);
        await _openMenu(tester);
        expect(find.text('选择文字'), findsOneWidget,
            reason: '没有这个入口，用户就只能整条复制（0.86 的原话是'
                '「会话复制不能节选复制」）');
      });

      testWidgets('进选择模式：正文变成可选区、给出「完成」出口、长消息先展开',
          (tester) async {
        await _pump(tester, role);
        await _openMenu(tester);
        await tester.tap(find.text('选择文字'));
        await tester.pumpAndSettle();

        expect(find.byType(SelectionArea), findsOneWidget,
            reason: '进模式后正文必须是可选区，否则拖选不了部分文字');
        expect(find.text('完成'), findsOneWidget,
            reason: '没有出口的话，长按已归系统选区、菜单弹不出来，用户会被困住');
        expect(find.textContaining('按住文字拖动选择'), findsOneWidget);
        expect(find.text('收起'), findsOneWidget,
            reason: '折叠着的消息要先展开，否则只能选到看得见的几行');
      });

      testWidgets('点「完成」退出：可选区消失（长按重新归我们的菜单）', (tester) async {
        await _pump(tester, role);
        await _openMenu(tester);
        await tester.tap(find.text('选择文字'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('完成'));
        await tester.pumpAndSettle();

        expect(find.byType(SelectionArea), findsNothing,
            reason: '退出后必须回到普通 Text —— 常开可选区会把长按菜单抢走');
        expect(find.textContaining('按住文字拖动选择'), findsNothing);

        // 再长按一次：菜单必须还能弹出来（这是"退出成功了"的真正判据）。
        await _openMenu(tester);
        expect(find.text('复制'), findsOneWidget);
      });
    });
  }
}
