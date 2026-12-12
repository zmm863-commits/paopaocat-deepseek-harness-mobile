// 内置演示会话页（0.88，2026-12-12）
//
// ## 这是什么
//
// 新用户不用配任何东西，点首页「看一遍它怎么干活」就能看完一轮真实会话：
// 提问 → 工具卡（含一条失败 + 退出码）→ 产物 → 收尾。
//
// ## 纪律（见 data/demo_session.dart 的说明）
//
// 本页**只读**：不建 ACP 会话、不发请求、不写盘、不花 token。
// 唯一的出口是「用这个开新会话」—— 点了才真的开会话，并把同一段需求预填进去。
//
// 为什么不做成"自动播放动画"：打字机效果看着热闹，但用户在真机上
// 想停下来细看某一屏时会被强制推进；静态回放 + 可滚动，节奏由用户控。

import 'package:flutter/material.dart';

import '../../data/demo_session.dart';
import '../../i18n/dsh_i18n.dart';
import '../theme/dsh_tokens.dart';
import '../widgets/message_stream.dart';

class DemoSessionPage extends StatelessWidget {
  const DemoSessionPage({
    super.key,
    required this.demo,
    required this.onUsePrompt,
  });

  final DemoSession demo;

  /// 用这段需求开一个真实会话（把 demo.prompt 预填进输入框）。
  final void Function(String prompt) onUsePrompt;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: DshColors.bg,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(context.tr('演示会话'),
            style: TextStyle(
                color: DshColors.text, fontSize: 16, fontWeight: FontWeight.w600)),
        iconTheme: IconThemeData(color: DshColors.text),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
            DshMetrics.pagePad, 8, DshMetrics.pagePad, 24),
        children: <Widget>[
          _Banner(demo: demo),
          const SizedBox(height: 14),
          // 复用真实会话流：同一套气泡/工具卡/产物卡，用户看到的就是真界面。
          MessageStream(
            messages: demo.messages,
            artifacts: demo.artifacts,
            running: false,
            controller: ScrollController(),
            onOpenArtifacts: () {},
            thinkingMode: 'collapsed',
          ),
          const SizedBox(height: 18),
          _Footer(
            onUse: () => onUsePrompt(demo.prompt),
            prompt: demo.prompt,
          ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.demo});

  final DemoSession demo;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.radius(12)),
        border: Border.all(color: DshColors.line, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(children: <Widget>[
            Icon(Icons.play_circle_outline,
                size: 15, color: DshColors.accent),
            const SizedBox(width: 6),
            Text(context.tr('内置演示 · 不消耗额度'),
                style: TextStyle(
                    color: DshColors.accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600)),
            const Spacer(),
            Text(demo.tookLabel,
                style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
          ]),
          const SizedBox(height: 8),
          Text(demo.headline,
              style: TextStyle(
                  color: DshColors.text,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  height: 1.4)),
          const SizedBox(height: 6),
          Text(
            context.tr('下面是真机实测同一轮会话的回放：不联网、不调模型、不花额度。'),
            style: TextStyle(
                color: DshColors.textDim, fontSize: 11.5, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({required this.onUse, required this.prompt});

  final VoidCallback onUse;
  final String prompt;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: DshColors.surface,
            borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
            border: Border.all(color: DshColors.line, width: 0.8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(context.tr('这一轮用的需求'),
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
              const SizedBox(height: 6),
              SelectableText(prompt,
                  style: TextStyle(
                      color: DshColors.textDim, fontSize: 12, height: 1.5)),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: onUse,
            icon: const Icon(Icons.add_comment_outlined, size: 16),
            label: Text(context.tr('用这个开新会话')),
          ),
        ),
      ],
    );
  }
}
