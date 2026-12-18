/// 回滚工作区（`chat_page.dart` L2505-2553）与导出会话 Markdown
/// （L2554-2622）的回归测试。
///
/// ## 为什么值得补（0.90 测试周期）
///
/// 这两条都是**抽屉底部那四个动作**里"点了要真做事"的两个，
/// 在补测之前一条断言都没有：
///
///   * **回滚**：没快照时要如实说「还没有快照：发一条消息之后就会有」
///     （不能弹一个空确认框，更不能假装回滚成功）；有快照时要**先确认再动手**，
///     完了报「已恢复 N 个文件」——N 是真的从磁盘恢复出来的个数。
///   * **导出**：把界面上看得到的这些拼成 Markdown 落到 `filesDir/share/`，
///     **思考块不导出**（那是内部过程）、工具卡要带命令与状态、
///     结论行用 `> ` 引用；分享面板拉不起来时要给出「导出失败」回执，
///     不能静默失败（文件已经写出去了也要如实说分享失败）。
///
/// 两条都走真实文件 I/O：快照是真拷贝、导出是真写文件，测完直接读回来断言。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:dsh_mobile/local/workspace_checkpoint.dart';
import 'package:dsh_mobile/state/session_registry.dart';
import 'package:dsh_mobile/ui/widgets/message_stream.dart'
    show ChatMsg, ChatRole;

import '_chat_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ws = '/tmp/ws-rollback-export';

  late ChatHarness h;
  late FakeAcp acp;

  /// 起一个已接上会话的页面（可带消息）。
  Future<void> boot(WidgetTester tester,
      {List<ChatMsg> messages = const <ChatMsg>[]}) async {
    h = await ChatHarness.create(tester);
    acp = FakeAcp();
    final reg = SessionRegistry();
    addLiveSession(reg, acp: acp, workspace: ws, messages: messages);
    await pumpChatPage(tester, harness: h, reg: reg, workspacePath: ws);
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// 等**真实文件写入**跑完。
  ///
  /// `testWidgets` 跑在 fake-async 里：`File.writeAsString` 这种真 I/O 的
  /// future 不会在 `pump()` 里完成（这正是 `kb_page_notice_test.dart` 文件头
  /// 记过的坑）。`runAsync` 才把真实事件循环让出来；写完的回调回到 fake 区，
  /// 再 `pump()` 一次把它续上。
  Future<void> flushRealIo(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester
          .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// 拉开会话抽屉。
  Future<void> openDrawer(WidgetTester tester) async {
    await tester.tap(find.byTooltip('会话列表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(Drawer), findsOneWidget, reason: '抽屉没打开，后面的断言没意义');
  }

  group('回滚工作区', () {
    testWidgets('还没有快照 → 一句如实的提示，不弹确认框', (tester) async {
      await boot(tester);
      await openDrawer(tester);

      await tester.tap(find.text('回滚工作区到上一轮'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('还没有快照：发一条消息之后就会有'), findsOneWidget,
          reason: '没快照时必须说清楚"什么时候才会有"');
      expect(find.text('回滚工作区？'), findsNothing,
          reason: '没快照就不该弹确认框（确认了也没东西可回）');
      expect(find.text('已恢复 0 个文件'), findsNothing);
    });

    testWidgets('有快照 → 先弹确认框；取消就什么都不动', (tester) async {
      await boot(tester);
      // 真拍一张快照（同步 I/O，fake-async 下也跑得完）
      final wsDir = Directory(ws)..createSync(recursive: true);
      File('${wsDir.path}/a.txt').writeAsStringSync('旧内容');
      final cp = WorkspaceCheckpoint(
        workspaceDir: ws,
        rootDir: '${h.dir.path}/checkpoints/draft',
      );
      final shot = await cp.snapshot();
      expect(shot, isNotNull, reason: '前提：快照真的拍下来了');

      // 快照之后工作区被改了（回滚要把它变回去）
      File('${wsDir.path}/a.txt').writeAsStringSync('新内容');

      await openDrawer(tester);
      await tester.tap(find.text('回滚工作区到上一轮'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('回滚工作区？'), findsOneWidget, reason: '破坏性动作要先确认');
      expect(find.textContaining('不会删掉'), findsOneWidget,
          reason: '要说明"快照之后新出现的文件不会被删"');

      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('回滚工作区？'), findsNothing);
      expect(File('${wsDir.path}/a.txt').readAsStringSync(), '新内容',
          reason: '点了取消就一个字节都不许动');
      expect(find.textContaining('已恢复'), findsNothing);
    });

    testWidgets('确认回滚 → 文件真的被恢复，并报「已恢复 N 个文件」',
        (tester) async {
      await boot(tester);
      final wsDir = Directory(ws)..createSync(recursive: true);
      File('${wsDir.path}/a.txt').writeAsStringSync('旧内容');
      File('${wsDir.path}/b.txt').writeAsStringSync('另一个文件');
      final cp = WorkspaceCheckpoint(
        workspaceDir: ws,
        rootDir: '${h.dir.path}/checkpoints/draft',
      );
      final shot = await cp.snapshot();
      expect(shot, isNotNull);

      File('${wsDir.path}/a.txt').writeAsStringSync('新内容');
      File('${wsDir.path}/b.txt').deleteSync();

      await openDrawer(tester);
      await tester.tap(find.text('回滚工作区到上一轮'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('回滚'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('已恢复 2 个文件'), findsOneWidget,
          reason: 'N 必须是真恢复出来的文件数');
      expect(File('${wsDir.path}/a.txt').readAsStringSync(), '旧内容',
          reason: '文件内容真的回滚了，不是只弹了一句话');
      expect(File('${wsDir.path}/b.txt').existsSync(), isTrue,
          reason: '快照里有的文件要被放回来');
    });
  });

  group('导出会话 Markdown', () {
    List<ChatMsg> conversation() => <ChatMsg>[
          ChatMsg(text: '帮我看看这个仓库', role: ChatRole.user),
          ChatMsg(text: '这是一段思考过程', role: ChatRole.thought),
          ChatMsg(
            text: '好的，我先读一下文件',
            role: ChatRole.assistant,
          ),
          ChatMsg(
            text: '',
            role: ChatRole.tool,
            toolTitle: 'Read file',
            toolCommand: 'cat README.md',
            toolStatus: 'completed',
          ),
          ChatMsg(text: '已确认口径', role: ChatRole.note),
        ];

    /// 找到这次导出写出来的那个文件。
    File exportedFile() {
      final dir = Directory('${h.dir.path}/share');
      expect(dir.existsSync(), isTrue, reason: '导出目录应当被建出来');
      final files = dir.listSync().whereType<File>().toList();
      expect(files, hasLength(1), reason: '一次导出只写一个文件');
      return files.single;
    }

    testWidgets('导出：拼好的 Markdown 落盘，思考块不导出（工具状态用中文，与界面同一口径）', (tester) async {
      await boot(tester, messages: conversation());
      await openDrawer(tester);

      await tester.tap(find.text('导出本会话（Markdown）'));
      await tester.pump();
      await flushRealIo(tester);

      final md = exportedFile().readAsStringSync();

      // 标题 = 第一句用户消息（<=16 字，不截断）
      expect(md, startsWith('# 帮我看看这个仓库\n'));
      expect(md, contains('- 导出时间：'), reason: '要能看出是什么时候导的');
      expect(md, contains('- 会话：（未建立）'), reason: '没建会话就如实写"未建立"');

      expect(md, contains('**用户**：\n\n帮我看看这个仓库'));
      expect(md, contains('**助手**：\n\n好的，我先读一下文件'));
      // ⚠️ 导出写的是**协议里的原状态**（`completed`），不是界面上那句中文
      //    「已完成」（中文是 `toolCardSpec` 渲染时才翻的）。
      expect(md, contains('**工具 `Read file`**（已完成）'),
          reason: '工具卡要带名字与状态');
      expect(md, contains('```\ncat README.md\n```'), reason: '命令要用代码块');
      expect(md, contains('> 已确认口径'), reason: '结论行走引用');

      expect(md, isNot(contains('这是一段思考过程')),
          reason: '思考块是内部过程，不导出');
    });

    testWidgets('导出失败（分享面板拉不起来）→ 一条「导出失败」回执',
        (tester) async {
      await boot(tester, messages: conversation());

      // 把设备通道改成：shareFile 直接抛（真机上没有能接收分享的应用时的形态）
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('dsh/native'),
        (call) async {
          if (call.method == 'shareFile') {
            throw PlatformException(code: 'no_app', message: '没有能接收分享的应用');
          }
          if (call.method == 'getPaths') return h.paths;
          return null;
        },
      );

      await openDrawer(tester);
      await tester.tap(find.text('导出本会话（Markdown）'));
      await tester.pump();
      await flushRealIo(tester);

      expect(find.textContaining('导出失败'), findsOneWidget,
          reason: '静默失败是最糟的：用户以为导出去了');
      // 文件**已经写出去了**（写在分享之前）—— 失败的是分享这一步
      expect(exportedFile().readAsStringSync(), contains('**用户**：'));
    });
  });
}
