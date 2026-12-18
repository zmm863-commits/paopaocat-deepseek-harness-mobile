/// 资料库**数据层**（`lib/data/library_store.dart`）的测试。
///
/// ## 为什么值得测：这是全 App「找文件」的根
///
/// 资料库页（`lib/ui/pages/library_page.dart`）的所有界面行为 —— 列表、
/// 「最近 / 我的资料」两个 Tab、搜索、页脚口径 —— 全部建立在这份数据层的
/// 口径上。口径错了，用户看到的就是"我明明生成过这个文件，资料库里没有"，
/// 而这类问题**在界面上看不出来**（页面只会如实显示一个空列表）。
///
/// 这个文件覆盖三块（页面级的三源合并与搜索框交互在
/// `test/library_page_test.dart`）：
///
///   1. **扫描口径**：噪音目录排除、隐藏文件、条数上限、深度上限、
///      根目录不存在 —— 全部用**真实临时目录**验（不是 mock），
///      因为"真的能列出文件"是这条链路唯一的硬证据。
///   2. **搜索过滤**：资料库搜索框背后的 [filterEntries] 规则
///      （大小写不敏感、路径也算、多词 AND）。
///   3. **工作区解析**：[resolveWorkspaceFromFilesDir] —— 决定"到底扫哪个目录"。
///
/// ⚠️ 这里刻意用**普通 `test()`** 而不是 `testWidgets`：普通测试跑在
/// 真实事件循环里，真实文件 I/O 的 future 正常完成；`testWidgets` 的
/// fake-async 里真实 I/O 永远不会完成（见 `test/support/real_io_pump.dart`）。
library;

import 'dart:io';

import 'package:dsh_mobile/data/library_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dsh-lib-scan-');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// 造一个文件（连同父目录）。
  void file(String rel, [String content = 'x']) {
    File('${tmp.path}/$rel')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  // ─────────────────────────────────────────────── 扫描口径

  group('扫描：噪音目录与隐藏文件（扫错一次，用户就永远找不到那个文件）', () {
    test('node_modules / build / Pods / __pycache__ / 隐藏目录 一律不进列表', () async {
      file('keep.md');
      file('node_modules/pkg/index.js');
      file('build/out.js');
      file('Pods/Podfile.lock');
      file('__pycache__/a.pyc');
      file('.git/config');
      file('.hidden/secret.md');

      final scan = await LibraryScanner.scan(tmp.path);
      final names = scan.entries.map((e) => e.name).toList();
      expect(names, ['keep.md'], reason: '噪音目录里的文件混进来了：$names');
      // 跳过数要**如实统计**（页脚"跳过 N 个噪音目录"就是从这里来的）
      expect(scan.dirsSkipped, greaterThanOrEqualTo(5),
          reason: '跳过的目录数没统计上，页脚就会少报噪音目录');
      expect(scan.errors, isEmpty);
      expect(scan.rootExists, isTrue);
      expect(scan.hasProblems, isFalse);
    });

    test('系统垃圾文件不进列表（.DS_Store / Thumbs.db / desktop.ini）', () async {
      file('real.md');
      file('.DS_Store');
      file('Thumbs.db');
      file('desktop.ini');
      final scan = await LibraryScanner.scan(tmp.path);
      // ⚠️ 后两个**不以点开头** —— 过滤条件曾写成
      //    `startsWith('.') && kLibrarySkipFiles.contains(...)`，
      //    `&&` 左边永远为假，于是它们从来不会被排除（0.90 修）。
      expect(scan.entries.map((e) => e.name), ['real.md'],
          reason: 'Thumbs.db / desktop.ini 混进资料库了');
      expect(scan.errors, isEmpty);
    });

    test('根目录不存在 → rootExists=false + 空列表 + hasProblems（界面据此如实报"目录还不存在"）',
        () async {
      final scan = await LibraryScanner.scan('${tmp.path}/nope');
      expect(scan.rootExists, isFalse);
      expect(scan.entries, isEmpty);
      expect(scan.truncated, isFalse);
      expect(scan.hasProblems, isTrue,
          reason: 'hasProblems 是页面区分"空态"与"失败态"的唯一依据');
    });
  });

  group('扫描：上限（500 个 / 深度 4 层 —— 到顶必须停，还要说清自己停了）', () {
    test('达到条数上限就停并置 truncated=true（而不是悄悄少列几个）', () async {
      for (var i = 0; i < 12; i++) {
        file('f$i.md');
      }
      final scan = await LibraryScanner.scan(tmp.path, maxFiles: 5);
      expect(scan.entries, hasLength(5), reason: '上限没生效');
      expect(scan.truncated, isTrue,
          reason: 'truncated 是页脚「已达扫描上限」那句话的唯一来源');
      expect(scan.total, 5);
    });

    test('没到上限时不许谎报 truncated', () async {
      file('only.md');
      final scan = await LibraryScanner.scan(tmp.path, maxFiles: 500);
      expect(scan.truncated, isFalse);
    });

    test('深度上限：第 5 层（相对根 4 层以下）的文件不再进入', () async {
      file('l1.md');
      file('a/l2.md');
      file('a/b/l3.md');
      file('a/b/c/l4.md');
      file('a/b/c/d/l5.md');

      final scan = await LibraryScanner.scan(tmp.path, maxDepth: 4);
      final rel = scan.entries.map((e) => e.relativePath).toSet();
      expect(rel, containsAll(<String>['l1.md', 'a/l2.md', 'a/b/l3.md', 'a/b/c/l4.md']));
      expect(rel, isNot(contains('a/b/c/d/l5.md')),
          reason: '第 5 层还被扫进来 = 深度上限形同虚设');
    });
  });

  // ─────────────────────────────────────────────── 搜索过滤

  group('搜索：filterEntries（资料库搜索框背后的规则）', () {
    List<LibraryEntry> sample() => [
          LibraryEntry(
            name: '日报.md',
            relativePath: 'docs/日报.md',
            absolutePath: '/x/docs/日报.md',
            size: 10,
            modified: DateTime(2026, 1, 1),
          ),
          LibraryEntry(
            name: 'Report.TXT',
            relativePath: 'notes/Report.TXT',
            absolutePath: '/x/notes/Report.TXT',
            size: 10,
            modified: DateTime(2026, 1, 2),
          ),
          LibraryEntry(
            name: 'a.png',
            relativePath: 'a.png',
            absolutePath: '/x/a.png',
            size: 10,
            modified: DateTime(2026, 1, 3),
          ),
        ];

    test('空查询 / 全空白 → 原样返回（不许把列表清空）', () {
      final list = sample();
      expect(filterEntries(list, ''), same(list));
      expect(filterEntries(list, '   \n  '), same(list));
    });

    test('大小写不敏感；文件名与**相对路径**都参与匹配', () {
      final list = sample();
      expect(filterEntries(list, 'report').map((e) => e.name), ['Report.TXT'],
          reason: '大小写必须不敏感（用户不会记得自己文件名的大小写）');
      expect(filterEntries(list, 'NOTES/').map((e) => e.name), ['Report.TXT'],
          reason: '按目录搜是"找文件"最常用的方式，路径必须算');
      expect(filterEntries(list, '日报').map((e) => e.name), ['日报.md']);
    });

    test('多关键词是 AND：全部命中才留', () {
      final list = sample();
      expect(filterEntries(list, 'notes report'), hasLength(1));
      expect(filterEntries(list, 'notes a.png'), isEmpty,
          reason: '两个词必须同时命中，否则就是"看起来匹配了其实不是你要的"');
    });

    test('没有命中 → 空列表（页面据此显示"没有匹配的文件"）', () {
      expect(filterEntries(sample(), 'zzz-不存在'), isEmpty);
    });
  });

  // ─────────────────────────────────────────────── 排序 / 分组

  group('排序与分组（「最近」与「我的资料」两个 Tab 的口径）', () {
    LibraryEntry e(String rel, DateTime m) => LibraryEntry(
          name: rel.split('/').last,
          relativePath: rel,
          absolutePath: '/x/$rel',
          size: 1,
          modified: m,
        );

    test('「最近」= mtime 倒序；同一时刻按路径升序（稳定，不随扫描顺序抖）', () {
      final input = <LibraryEntry>[
        e('b.md', DateTime(2026, 1, 1)),
        e('a.md', DateTime(2026, 1, 3)),
        e('c.md', DateTime(2026, 1, 1)),
      ];
      final out = sortByModifiedDesc(input);
      expect(out.map((x) => x.relativePath), ['a.md', 'b.md', 'c.md']);
      // 不许就地排序：两个 Tab 共用同一份 scan.entries，改了会互相影响
      expect(input.map((x) => x.relativePath), ['b.md', 'a.md', 'c.md'],
          reason: 'sortByModifiedDesc 必须返回新列表，不能改调用方的');
    });

    test('「我的资料」按目录分组：根目录组最前，其余按路径升序，组内按文件名升序', () {
      final groups = groupByDirectory([
        e('zeta.md', DateTime(2026, 1, 1)),
        e('docs/B.md', DateTime(2026, 1, 1)),
        e('docs/a.md', DateTime(2026, 1, 1)),
        e('alpha.md', DateTime(2026, 1, 1)),
        e('about/c.md', DateTime(2026, 1, 1)),
      ]);
      expect(groups.map((g) => g.dir).toList(), ['', 'about', 'docs'],
          reason: '根目录那组必须排最前（用户最常看的就是工作区根目录）');
      expect(groups.first.items.map((x) => x.name), ['alpha.md', 'zeta.md']);
      expect(groups.last.items.map((x) => x.name), ['a.md', 'B.md'],
          reason: '组内要按文件名（大小写不敏感）升序');
    });

    test('「最近」的二级上限是 100（页脚"只列了最近 100 个"这句话依赖它）', () {
      expect(kLibraryRecentLimit, 100);
      expect(kLibraryMaxFiles, 500);
      expect(kLibraryMaxDepth, 4);
    });
  });

  // ─────────────────────────────────────────────── 工作区解析

  group('工作区解析：resolveWorkspaceFromFilesDir（决定"到底扫哪个目录"）', () {
    test('登记表 current 指向真实存在的目录 → 就用它', () {
      final ws = Directory('${tmp.path}/cur-ws')..createSync();
      File('${tmp.path}/workspaces.json')
          .writeAsStringSync('{"current":"${ws.path}","workspaces":[]}');
      final r = resolveWorkspaceFromFilesDir(tmp.path);
      expect(r.path, ws.path);
      expect(r.source, contains('workspaces.json'));
    });

    test('current 指向的目录已被删掉 → 取登记表里第一条真实存在的（不许报"空"）', () {
      final alive = Directory('${tmp.path}/alive')..createSync();
      File('${tmp.path}/workspaces.json').writeAsStringSync(
          '{"current":"${tmp.path}/gone","workspaces":[{"path":"${tmp.path}/gone"},{"path":"${alive.path}"}]}');
      final r = resolveWorkspaceFromFilesDir(tmp.path);
      expect(r.path, alive.path, reason: '换机恢复后 current 失效，必须还能找到一个真目录');
      expect(r.source, contains('current 已不存在'));
    });

    test('登记表坏了 → 退回默认工作区（坏文件不许把资料库整页弄挂）', () {
      File('${tmp.path}/workspaces.json').writeAsStringSync('这不是 json');
      final r = resolveWorkspaceFromFilesDir(tmp.path);
      expect(r.path, '${tmp.path}/workspace');
      expect(r.source, contains('读取失败'));
    });

    test('没有登记表 → 默认工作区路径', () {
      final r = resolveWorkspaceFromFilesDir(tmp.path);
      expect(r.path, '${tmp.path}/workspace');
    });

    test('filesDir 拿不到（空串）→ 仍然给出一个路径，且说明"拿不到私有目录"', () {
      final r = resolveWorkspaceFromFilesDir('');
      expect(r.path, '/workspace');
      expect(r.source, contains('拿不到'));
    });
  });

  // ─────────────────────────────────────────────── 展示用的小工具

  group('展示口径：体积与文件类型（行尾那行「MD · 4.6 KB · 3 分钟前」）', () {
    test('体积按 1024 进位、一位小数；1 KB 以下给字节数', () {
      expect(humanSize(812), '812 B');
      expect(humanSize(4700), '4.6 KB');
      expect(humanSize(186 * 1024 * 1024), '186.0 MB');
      expect(humanSize(-1), '未知');
    });

    test('类型按扩展名判，且大小写不敏感；未知类型是 other（页面据此说"不支持预览"）', () {
      expect(kindForExtension('MD'), LibraryFileKind.text);
      expect(kindForExtension('PNG'), LibraryFileKind.image);
      expect(kindForExtension('mp4'), LibraryFileKind.video);
      expect(kindForExtension('wav'), LibraryFileKind.audio);
      expect(kindForExtension('zip'), LibraryFileKind.other);
    });
  });
}
