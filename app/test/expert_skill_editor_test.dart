/// 专家页的**技能编辑器**测试（`expert_page.dart` 的 `_openSkillEditor` /
/// `_SkillEditorDialog` / `_openSkillDetail`）。
///
/// ## 为什么值得测
///
/// 这是 App 里**唯一一个直接往 DSH 真实技能目录写文件**的入口
/// （`$DSH_HOME/skills/<名字>/SKILL.md`），而它到本测试为止没有一条断言。
/// 它坏掉的两种方式都很难在界面上看出来：
///
///   * **名字不合法却写下去了**：DSH 的技能名必须匹配
///     `^[a-z0-9]+(?:-[a-z0-9]+)*$`（`dsh-skill` 的硬约束）。放一个中文名/
///     带空格的名字进去，**列表里看着好好的，DSH 那边根本不认** ——
///     界面上必须先拦下来并把规则写出来。
///   * **简介/正文为空却写下去了**：空 frontmatter 会让 DSH 读不出路由简介，
///     技能等于不存在。
///
/// 另外两条：
///   * **写盘要真的落成文件**（frontmatter 格式必须和 DSH 的解析器对得上）；
///   * **删除要真的把目录删掉**，并把结果告诉用户。
///
/// ⚠️ 刻意**不测** `AGENTS.md` 的共存逻辑 —— `test/memory_store_test.dart`
/// 已经覆盖，别重复。
///
/// ⚠️ 真实 I/O：技能扫描（`SkillStore.list`）与落盘（`File.writeAsString`）
/// 都是真异步，用 `test/support/real_io_pump.dart` 走完；页面启动时还要读一次
/// asset（`ExpertCatalog.load` → rootBundle），同样靠它。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_mobile/ui/pages/expert_page.dart';
import 'package:dsh_mobile/ui/theme/dsh_tokens.dart';

import 'support/real_io_pump.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late String dshHome;
  late String ws;

  setUp(() {
    DshColors.applySkin(DshPalettes.dark);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tmp = Directory.systemTemp.createTempSync('dsh-skill-editor-');
    dshHome = '${tmp.path}/dshhome';
    ws = '${tmp.path}/ws';
    Directory(dshHome).createSync(recursive: true);
    Directory(ws).createSync(recursive: true);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 造一条**已经存在**的技能（用户级或项目级），用来测列表与删除。
  void makeSkill({required String root, required String name, String desc = '一条旧技能'}) {
    final dir = Directory('$root/$name')..createSync(recursive: true);
    File('${dir.path}/SKILL.md').writeAsStringSync(
      '---\nname: $name\ndescription: "$desc"\n---\n\n旧正文\n',
      flush: true,
    );
  }

  Future<void> pumpExpert(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildDshTheme(),
      home: Scaffold(
        body: ExpertPage(
          dshHome: dshHome,
          workspacePath: ws,
          onOpenChatWithPrompt: (_) {},
        ),
      ),
    ));
    // 启动：读开关状态（真实 I/O）+ 读专家库 asset（rootBundle 也要真实时间）
    await pumpWithRealIo(
      tester,
      until: () =>
          find.byType(GridView).evaluate().isNotEmpty ||
          find.text('专家库载入失败').evaluate().isNotEmpty,
    );
    expect(find.text('专家库载入失败'), findsNothing,
        reason: '专家库没载入成功 → 后面的断言都没有意义');
    await tester.tap(find.text('技能'));
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// 等技能列表扫完（`SkillStore.list()` 里每条都要真读一次 `SKILL.md`）。
  Future<void> waitSkills(WidgetTester tester, {required bool Function() until}) =>
      pumpWithRealIo(tester, until: until);

  group('技能名与内容的校验（放进去 DSH 也不认的名字 = 技能白建了）', () {
    testWidgets('不合法的名字 / 空简介 / 空正文 一律拦在弹窗里，一个字节都不许写盘',
        (tester) async {
      await pumpExpert(tester);
      await waitSkills(tester,
          until: () => find.text('暂无技能').evaluate().isNotEmpty);

      // 右上角「新建」（技能页工具条里的那个 _MiniButton）
      await tester.tap(find.text('新建'));
      await tester.pumpAndSettle();

      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(3), reason: '技能名 / 简介 / 正文 三栏');
      final nameField = fields.at(0);
      final descField = fields.at(1);
      final bodyField = fields.at(2);
      final createBtn = find.widgetWithText(FilledButton, '创建');

      // ① 名字不合法（大写 + 空格）
      await tester.enterText(nameField, 'My Skill');
      await tester.enterText(descField, '一句话简介');
      await tester.enterText(bodyField, '正文');
      await tester.tap(createBtn);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('✗ 名字不合法。'), findsOneWidget,
          reason: '必须把规则写在旁边（DSH 只认 kebab-case）');
      expect(find.byType(AlertDialog), findsOneWidget, reason: '弹窗不许自己关掉');
      expect(Directory('$dshHome/skills').existsSync(), isFalse,
          reason: '校验不过时一个字节都不许写');

      // ② 名字合法、简介为空
      await tester.enterText(nameField, 'daily-report');
      await tester.enterText(descField, '');
      await tester.enterText(bodyField, '正文');
      await tester.tap(createBtn);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('简介与正文都不能为空'), findsOneWidget);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(Directory('$dshHome/skills').existsSync(), isFalse);

      // ③ 名字与简介都有、正文为空
      await tester.enterText(bodyField, '');
      await tester.tap(createBtn);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('简介与正文都不能为空'), findsOneWidget);
      expect(Directory('$dshHome/skills').existsSync(), isFalse,
          reason: '空正文写下去 = DSH 里这个技能是空壳');

      // 取消：什么都不写
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(Directory('$dshHome/skills').existsSync(), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('合法内容 → 真的写出 SKILL.md（frontmatter 与 DSH 解析器对得上），并提示落盘路径',
        (tester) async {
      await pumpExpert(tester);
      await waitSkills(tester,
          until: () => find.text('暂无技能').evaluate().isNotEmpty);

      await tester.tap(find.text('新建'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), 'daily-report');
      await tester.enterText(find.byType(TextField).at(1), '每天写一份日报');
      await tester.enterText(find.byType(TextField).at(2), '# 日报\n正文步骤');
      await tester.tap(find.widgetWithText(FilledButton, '创建'));

      // 落盘是真异步（`File.writeAsString`）→ 交替推进，直到
      // 「回执出现 **且** 弹窗关掉」。
      // ⚠️ 两个条件缺一不可：回执只等一次 runAsync 就出来了，而弹窗的
      //    退场动画还要几十毫秒假时间 —— 只等回执的话，断言会在动画走到
      //    一半时抓到一个还挂在树上的 AlertDialog（实测踩过）。
      await pumpWithRealIo(
        tester,
        until: () =>
            find.textContaining('已创建技能').evaluate().isNotEmpty &&
            find.byType(AlertDialog).evaluate().isEmpty,
      );

      expect(find.byType(AlertDialog), findsNothing, reason: '弹窗要关掉');
      expect(find.textContaining('已创建技能 daily-report'), findsOneWidget,
          reason: '写完要把**绝对路径**告诉用户（他要去 DSH 里用它）');

      final f = File('$dshHome/skills/daily-report/SKILL.md');
      expect(f.existsSync(), isTrue, reason: '文件没写出来 = 技能没建成');
      final raw = f.readAsStringSync();
      expect(raw, contains('name: daily-report'));
      expect(raw, contains('description: "每天写一份日报"'),
          reason: 'frontmatter 必须是 DSH 认的 `description: "…"` 形状');
      expect(raw, contains('# 日报\n正文步骤'), reason: '正文要原样落盘');

      // 列表要跟着刷新出来
      await pumpWithRealIo(tester,
          until: () => find.text('daily-report').evaluate().isNotEmpty);
      expect(find.text('daily-report'), findsOneWidget);
      expect(find.textContaining('共 1 个技能'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('技能列表（扫的是 DSH 真实的两个技能根）', () {
    testWidgets('用户级与项目级都列出来，并各自标来源', (tester) async {
      makeSkill(root: '$dshHome/skills', name: 'alpha-user', desc: '用户级的');
      makeSkill(root: '$ws/.dsh/skills', name: 'beta-project', desc: '项目级的');
      await pumpExpert(tester);
      await pumpWithRealIo(tester,
          until: () => find.text('beta-project').evaluate().isNotEmpty);

      expect(find.text('alpha-user'), findsOneWidget);
      expect(find.text('beta-project'), findsOneWidget);
      expect(find.text('用户级'), findsWidgets, reason: '要能一眼看出这条是哪个根的');
      expect(find.text('项目级'), findsWidgets);
      expect(find.textContaining('共 2 个技能'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('删除技能', () {
    testWidgets('点开详情 → 删除 → 目录真的没了 + 回执', (tester) async {
      makeSkill(root: '$dshHome/skills', name: 'old-skill');
      await pumpExpert(tester);
      await pumpWithRealIo(tester,
          until: () => find.text('old-skill').evaluate().isNotEmpty);

      await tester.tap(find.text('old-skill'));
      // ⚠️ `_openSkillDetail` 先 `await readBody()`（真实读盘）**才**弹面板 ——
      //    只 pumpAndSettle 的话，那个 future 在 fake-async 里永远不完成，
      //    面板根本不会出现（与 kb_page_notice_test 记的是同一类坑）。
      await pumpWithRealIo(tester,
          until: () => find.text('编辑').evaluate().isNotEmpty);
      // ⚠️ 上面的 until 在面板**刚开始进场**时就满足了 —— 那时它还没画完、
      //    可能还不可命中，直接 tap 会打空（且只有一条 Warning）。
      //    再给一段假时间让进场动画走完。
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('编辑'), findsOneWidget, reason: '详情面板要能编辑');
      expect(find.text('删除'), findsOneWidget);

      await tester.tap(find.text('删除'));
      await pumpWithRealIo(tester,
          until: () => find.textContaining('已删除技能').evaluate().isNotEmpty);

      expect(find.textContaining('已删除技能 old-skill'), findsOneWidget,
          reason: '删完要给回执（用户要确认不是"看着删了其实还在"）');
      expect(Directory('$dshHome/skills/old-skill').existsSync(), isFalse,
          reason: '目录没删掉 = 技能还在 DSH 里生效');
      // 等「列表刷回空态」**且**「详情面板退场动画走完」——
      // 面板标题也是 old-skill，动画没走完时 `find.text('old-skill')` 还能找到它。
      await pumpWithRealIo(
        tester,
        until: () =>
            find.text('暂无技能').evaluate().isNotEmpty &&
            find.text('编辑').evaluate().isEmpty,
      );
      expect(find.text('old-skill'), findsNothing, reason: '列表要跟着刷新');
      expect(tester.takeException(), isNull);
    });
  });
}
