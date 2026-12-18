/// 两条"从外面把用户带进 App"的接线（0.90 补测）：
///   ① 点「会话完成」通知 → 回到那个会话（`app_shell.dart` L298-320）；
///   ② 点桌面快捷方式 → 新会话 / 演示会话（`dsh_runtime.dart` L119-133 +
///      `app_shell.dart` L308-340）。
///
/// ## 为什么值得测
///
/// 这两条路**各有两种到达方式**，而且都**不在任何页面上**——用户点的是通知栏
/// 和桌面图标，界面上一个按钮都没有，坏了只能靠真机点出来：
///   * 冷启动（进程被杀后点）→ Dart 起来后 `takeLaunchSession` / `takeShortcut` **拉一次**；
///   * 热启动（App 活着）→ 原生主动**推** `openSessionFromNotify` / `shortcut`。
/// 两路必须汇到同一个处理器上：只接一路的表现是"进程活着时点通知没反应"
/// （或反过来"杀掉进程再点才没反应"），排查起来非常费劲。
///
/// 所以这里分两层钉：
///   * **通道层**（本文件上半）：拉取/推送真的能到 Dart，回调收到的值对不对，
///     空串不误触发，出错返回 null 而不是抛；
///   * **源码对账**（本文件下半）：`app_shell` 里那两处 `.then(...)` 与
///     `bindXxx` 必须都指向同一个处理函数 —— 这是"两路汇到一处"的字面证据
///     （做法参考 `nav_items_test.dart` 的源码级断言）。
///
/// ⚠️ 为什么不直接 pump `AppShell`：它是整棵壳（定时任务调度器、工作区登记表、
/// 前台服务……），全仓**没有一条测试**这么干过，为接线测试去动它不划算；
/// 数据层那半（`cwdOfSession` 怎么查工作目录）已由 `notify_session_route_test` 覆盖。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/local/dsh_runtime.dart';

const String kChannel = 'dsh/native';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 记下原生侧**收到过**哪些方法调用（出向）。
  final List<MethodCall> sentFromDart = <MethodCall>[];

  /// 原生 → Dart：把一条方法调用**真推**给 DshHost 装的处理器。
  Future<void> pushFromNative(String method, Object? args) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      kChannel,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (ByteData? _) {},
    );
  }

  setUp(() {
    sentFromDart.clear();
    DshHost.onShortcut = null;
    DshHost.onOpenSession = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DshHost.channel, (call) async {
      sentFromDart.add(call);
      return null;
    });
  });

  tearDown(() {
    DshHost.onShortcut = null;
    DshHost.onOpenSession = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DshHost.channel, null);
  });

  /// 让下一次 [DshHost] 的拉取调用返回 [value]（或抛 [error]）。
  void whenPulled(String method, {Object? value, Object? error}) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(DshHost.channel, (call) async {
      sentFromDart.add(call);
      if (call.method != method) return null;
      if (error != null) throw PlatformException(code: 'test', message: '$error');
      return value;
    });
  }

  // ── 拉取（冷启动那一路） ──────────────────────────────────────────

  group('冷启动拉取（take*）', () {
    test('takeShortcut / takeLaunchSession 把原生给的值原样带回来', () async {
      whenPulled('takeShortcut', value: 'demo');
      expect(await DshHost.takeShortcut(), 'demo');

      whenPulled('takeLaunchSession', value: 'sess-abc-12345678');
      expect(await DshHost.takeLaunchSession(), 'sess-abc-12345678');

      // 每次都真的问了原生一次（冷启动只能问一次，问错了就再也拿不到）
      expect(sentFromDart.map((c) => c.method).toList(),
          <String>['takeShortcut', 'takeLaunchSession']);
    });

    test('原生没给值（null）→ 返回 null，不抛', () async {
      whenPulled('takeShortcut', value: null);
      expect(await DshHost.takeShortcut(), isNull);
      whenPulled('takeLaunchSession', value: null);
      expect(await DshHost.takeLaunchSession(), isNull);
    });

    test('通道出错 → 吞成 null（启动流程不能因为这个炸掉）', () async {
      whenPulled('takeShortcut', error: 'channel down');
      expect(await DshHost.takeShortcut(), isNull);

      whenPulled('takeLaunchSession', error: 'channel down');
      expect(await DshHost.takeLaunchSession(), isNull);
    });
  });

  // ── 推送（App 活着那一路） ────────────────────────────────────────

  group('热启动推送（宿主主动推）', () {
    test('bindShortcut 之后推 shortcut → 回调收到动作', () async {
      // ⚠️ 这里照抄 `app_shell.initState` 的**顺序**，因为它是一条真实的依赖：
      // `bindShortcut` 自己**不装**方法通道处理器（`_installHandler()` 只在
      // bindOpenSession / bindPairUri / bindBackHandler 里调），
      // 而壳层是 L302 `bindOpenSession` → L309 `bindShortcut` ——
      // 快捷方式这条推送能收到，靠的是前一行顺手把处理器装上了。
      // 单独调 bindShortcut 是收不到推送的（已记进 0.90 的 bug 清单）。
      DshHost.bindOpenSession((_) {});
      final got = <String>[];
      DshHost.bindShortcut(got.add);

      await pushFromNative('shortcut', 'demo');
      await pushFromNative('shortcut', 'new');

      expect(got, <String>['demo', 'new'],
          reason: '热启动这条路断了 = App 活着时点桌面图标没反应');
    });

    test('空动作不触发回调（原生侧清了缓存时不该弹个空页面）', () async {
      final got = <String>[];
      DshHost.bindShortcut(got.add);
      await pushFromNative('shortcut', '');
      expect(got, isEmpty);
    });

    test('bindOpenSession 之后推 openSessionFromNotify → 回调收到会话 id',
        () async {
      final got = <String>[];
      DshHost.bindOpenSession(got.add);

      await pushFromNative('openSessionFromNotify', 'sess-abc-12345678');
      expect(got, <String>['sess-abc-12345678'],
          reason: '热启动这条路断了 = App 在后台时点通知只落到首页');

      await pushFromNative('openSessionFromNotify', '');
      expect(got, hasLength(1), reason: '空 id 不该再触发一次');
    });

    test('壳层还没绑回调时推过来：不炸、也不触发（回调是可选的）', () async {
      // 模拟 App 刚起来、`bindXxx` 还没执行到的窗口期。
      expect(DshHost.onOpenSession, isNull);
      expect(DshHost.onShortcut, isNull);
      await pushFromNative('openSessionFromNotify', 'sess-x');
      await pushFromNative('shortcut', 'new');
      // 能走到这里没抛异常就是过了；再确认没有任何"野回调"被触发。
      expect(DshHost.onOpenSession, isNull);
      expect(DshHost.onShortcut, isNull);
    });
  });

  // ── 源码对账：两路必须汇到同一个处理函数 ──────────────────────────

  group('⚠️ 源码对账（app_shell 的接线）', () {
    late String shell;

    setUp(() {
      shell = File('lib/ui/app_shell.dart').readAsStringSync();
    });

    test('通知：bindOpenSession 与 takeLaunchSession 都进 _openSessionFromNotify',
        () {
      // 热启动：原生推 → 已注册的回调
      expect(shell, contains('DshHost.bindOpenSession(_openSessionFromNotify);'),
          reason: '热启动那一路没接上（App 活着时点通知会没反应）');
      // 冷启动：Dart 起来后拉一次
      final coldStart = RegExp(
              r'DshHost\.takeLaunchSession\(\)\.then\(\(id\) \{[\s\S]{0,200}?\}\);')
          .firstMatch(shell);
      expect(coldStart, isNotNull, reason: 'takeLaunchSession 的 .then 调用没了');
      expect(coldStart!.group(0), contains('_openSessionFromNotify(id)'),
          reason: '冷启动拉到的 id 没进同一个处理器 —— 两路分叉了');
      expect(RegExp(r'if \(id != null && id\.isNotEmpty\)').hasMatch(coldStart.group(0)!),
          isTrue, reason: '空 id 也去开会话页 = 冷启动被弹到一个空会话');

      // 处理函数本身：查 cwd（数据层），然后开 ChatPage
      final handlerStart = shell.indexOf('void _openSessionFromNotify(');
      expect(handlerStart, greaterThan(0), reason: '_openSessionFromNotify 不见了');
      final handler =
          shell.substring(handlerStart, shell.indexOf('\n  }', handlerStart));
      expect(handler, contains('_ws.cwdOfSession(sessionId)'),
          reason: '不查 cwd 就没法带着工作区恢复会话');
      expect(handler, contains('unawaited(_openChat('),
          reason: '最后没把会话页开出来');
      expect(handler, contains('resumeSessionId: sessionId'),
          reason: '没把会话 id 传进去 = 打开的不是用户点的那个会话');
      expect(handler, contains('workspacePath: cwd'),
          reason: '查了 cwd 却没带上 = 工作区恢复不了（notify_session_route_test 管查，这里管传）');
    });

    test('快捷方式：bindShortcut 与 takeShortcut 都进 _onShortcut，new/demo 都在',
        () {
      expect(shell, contains('DshHost.bindShortcut(_onShortcut);'),
          reason: '热启动那一路没接上（App 活着时点桌面图标没反应）');
      final coldStart = RegExp(
              r'DshHost\.takeShortcut\(\)\.then\(\(act\) \{[\s\S]{0,200}?\}\);')
          .firstMatch(shell);
      expect(coldStart, isNotNull, reason: 'takeShortcut 的 .then 调用没了');
      expect(coldStart!.group(0), contains('_onShortcut(act)'),
          reason: '冷启动拉到的动作没进同一个处理器 —— 两路分叉了');
      expect(
          RegExp(r'if \(act != null && act\.isNotEmpty\)')
              .hasMatch(coldStart.group(0)!),
          isTrue, reason: '空动作也去开会话页');

      final handlerStart = shell.indexOf('void _onShortcut(');
      expect(handlerStart, greaterThan(0));
      final handler =
          shell.substring(handlerStart, shell.indexOf('\n  }', handlerStart));

      // 两个动作：demo → 演示会话；new → 新会话页
      expect(RegExp(r"if \(action == 'demo'\)").hasMatch(handler), isTrue,
          reason: 'demo 分支没了');
      expect(handler, contains('_openDemoSession()'));
      expect(RegExp(r"else if \(action == 'new'\)").hasMatch(handler), isTrue,
          reason: 'new 分支没了');
      expect(handler, contains('ChatPage('),
          reason: 'new 分支没有真的开一个新会话页');
      // 只认这两个动作：多出来的分支意味着"原生多推一个值就会乱跳页"
      expect(RegExp(r"action == '").allMatches(handler).length, 2,
          reason: '_onShortcut 认的动作多于两个（new/demo）—— 多的那条从没被测过');
    });

    test('演示会话入口真的存在（demo 分支调的就是它）', () {
      final start = shell.indexOf('void _openDemoSession(');
      expect(start, greaterThan(0), reason: '_openDemoSession 被删了但 _onShortcut 还在调');
      final body = shell.substring(start, shell.indexOf('\n  }', start));
      expect(body, contains('airplaneGameDemo()'), reason: '没装演示内容');
      expect(body, contains('DemoSessionPage('), reason: '没开演示会话页');
    });
  });
}
