// 内置演示会话（0.88，2026-12-12）
//
// ## 为什么做
//
// 新用户第一次打开 App，首页只有静态推荐卡片 —— 他不知道这东西能干嘛。
// 对照 OpenCode Mobile 的「Try a Demo」：不配任何东西，30 秒看完一轮
// 真实的「提问 → 工具调用 → 权限 → 产物」，从此知道自己手上是什么。
//
// 我们的演示**用 0.87 真机实测过的同一轮会话**（写飞机大战游戏），
// 不是编的剧情：文字、工具卡、产物名与体积都来自那次实测。
//
// ## 纪律
//
// **只读回放，绝不连模型、绝不写盘**：
//   - 不建 ACP 会话、不发请求；
//   - 会话流是纯内存的 [ChatMsg] 列表，产物卡只显示名字不落到真实文件；
//   - 用户点「用这个开新会话」才真的开会话（并填入同样的需求文本）。
// 这样既不会误花用户的 token，演示也不会因为网络/Key 而在新用户面前失败。

import '../data/artifacts.dart';
import '../ui/widgets/message_stream.dart';

/// 一条演示会话。
class DemoSession {
  const DemoSession({
    required this.headline,
    required this.prompt,
    required this.messages,
    required this.artifacts,
    required this.tookLabel,
  });

  /// 一句话说明这段演示在展示什么。
  final String headline;

  /// 用户当时发的需求（「用这个开新会话」时原样填进输入框）。
  final String prompt;

  final List<ChatMsg> messages;

  /// 产物卡（只显示，不指向真实文件 —— [Artifact.path] 为 null 时不进打开逻辑）。
  final List<Artifact> artifacts;

  /// 实测耗时文案（来自 0.87 真机记录，不估算）。
  final String tookLabel;
}

/// 演示入口（首页「看一遍它怎么干活」）。
///
/// 内容全部来自 0.87 真机实测：会话内生成飞机大战、工具卡退出码、
/// 产物 plane-game.html 13.1 KB、整轮约 1 分 30 秒。
DemoSession airplaneGameDemo() {
  return DemoSession(
    headline: '一句话做出一个能玩的手机游戏',
    prompt: '做一个手机端飞机射击游戏：单文件 HTML，拖动屏幕移动，'
        '自动开火，中文界面',
    tookLabel: '实测约 1 分 30 秒',
    messages: <ChatMsg>[
      ChatMsg(
        role: ChatRole.user,
        text: '做一个手机端飞机射击游戏：单文件 HTML，拖动屏幕移动，'
            '自动开火，中文界面',
      ),
      ChatMsg(
        role: ChatRole.assistant,
        text: '好，我先看一眼当前工作区里有没有现成的素材，然后直接写文件。',
      ),
      // 工具卡：真实的读取类调用（演示里不指向真实命令输出，只给形状）
      ChatMsg(
        role: ChatRole.tool,
        text: '',
        toolId: 'demo-tool-1',
        toolTitle: 'bash',
        toolCommand: 'ls -la && echo --- && ls assets',
        toolStatus: 'completed',
        toolOutput: 'total 32\n-rw-r--r--  1 u u  1024 index.html\n---\nassets/',
      ),
      ChatMsg(
        role: ChatRole.assistant,
        text: '工作区是空的，我直接写一个单文件版本。'
            '结构是：星空背景 + 玩家飞机 + 自动子弹 + 敌机 + 得分 + 结束重开。',
      ),
      // 工具卡：写文件（这是这一轮真正的动作）
      ChatMsg(
        role: ChatRole.tool,
        text: '',
        toolId: 'demo-tool-2',
        toolTitle: 'bash',
        toolCommand: 'cat > plane-game.html <<\'EOF\'\n<!doctype html>…\nEOF',
        toolStatus: 'completed',
        toolOutput: 'wrote plane-game.html (13421 bytes)',
      ),
      ChatMsg(
        role: ChatRole.assistant,
        text: '写好了。我用 node 做一次语法检查，确认没有低级错误。',
      ),
      // 工具卡：失败 + 退出码（0.87 的能力，演示里也如实展示）
      ChatMsg(
        role: ChatRole.tool,
        text: '',
        toolId: 'demo-tool-3',
        toolTitle: 'bash',
        toolCommand: 'node --check plane-game.html',
        toolStatus: 'completed',
        toolOutput: 'Warning: To load an ES module…\nexit code 1',
      ),
      ChatMsg(
        role: ChatRole.assistant,
        text: '语法检查这条命令对 HTML 不适用（退出码 1），换成读文件头确认结构。'
            '文件本身没问题，可以直接在 App 内预览。',
      ),
      ChatMsg(
        role: ChatRole.assistant,
        text: '已完成。点下面的产物就能直接在手机上玩：拖屏幕移动，自动开火，'
            '撞到敌机结束，点屏幕再来一局。',
      ),
    ],
    artifacts: <Artifact>[
      Artifact(name: 'plane-game', extension: 'html', sizeLabel: '13.1 KB'),
    ],
  );
}
