import 'dart:async' show Timer, unawaited;
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../data/artifact_opener.dart';
import '../../data/artifacts.dart';
import '../theme/dsh_tokens.dart';
import 'rich_assistant_body.dart';
import 'rich_segments.dart';
import 'common.dart';
import 'msg_action_menu.dart';

import '../../i18n/dsh_i18n.dart';
import '../../local/dsh_runtime.dart';
import '../cards/card_renderer.dart';
import '../cards/card_schema.dart';

enum ChatRole { user, assistant, thought, tool, note }

/// 消息流里的一条。字段沿用改造前的结构（工具调用那几项一个没动），
/// 只是搬到了一个独立文件里，方便新增产物卡片而不把 chat_page 撑爆。
class ChatMsg {
  ChatMsg({
    required this.text,
    required this.role,
    this.failed = false,
    this.interrupted = false,
    this.detail,
    this.toolId,
    this.toolTitle,
    this.toolCommand,
    this.toolStatus,
    this.toolOutput,
    this.startedAt,
    this.endedAt,
    this.images = const <String>[],
  });

  String text;
  final ChatRole role;

  /// 这一轮随消息发出去的图片（本地路径，0.89）。
  /// 只用于在用户气泡里显示缩略图 —— 发送时图像内容已经作为 image block 走了 ACP。
  final List<String> images;
  final bool failed;

  /// 这条回答**没有写完**（断线 / 两次重试都失败时，把中断前已显示的部分放回来）。
  ///
  /// 与 [failed] 的区别：[failed] 是"这轮彻底没成功"的结论气泡；
  /// [interrupted] 是"你刚才看到的这些字是真的，但它没说完"——
  /// 内容是**可信的**，只是不完整，所以要在正文上标注，不能当成错误丢掉。
  final bool interrupted;

  /// 思考块**开始**的时刻（只有 thought 消息有值）。
  ///
  /// 用来在回合结束后给一句「思考了 N 秒」（见 [_ThoughtRow]）。
  /// 拿不到就退回旧行为（留 4 行正文），**不编时间**。
  DateTime? startedAt;

  /// 思考块**结束**的时刻：被下一段思考 / 正式回答 / 工具调用打断，
  /// 或者回合结束时定下来。
  DateTime? endedAt;

  /// **技术细节**（原始报错）。
  ///
  /// 为什么要和 [text] 分开：用户反馈"会话里看到很多失败，会把用户吓跑"。
  /// 所以界面上默认只显示一句**人话**（能看懂、知道下一步），
  /// 原始报错折在"技术细节"里 —— 需要排查时点开就能看到，不丢证据。
  String? detail;

  String? toolId;
  String? toolTitle;
  String? toolCommand;
  String? toolStatus;
  String? toolOutput;
}

/// 消息流（设计稿 `page-11`：顶部 `内容由AI生成`，下面依次是消息/状态/产物）。
class MessageStream extends StatelessWidget {
  const MessageStream({
    super.key,
    required this.messages,
    required this.artifacts,
    required this.running,
    required this.controller,
    required this.onOpenArtifacts,
    this.cwd,
    this.turnStartedAt,
    this.thinkingMode = 'collapsed',
    this.onCopy,
    this.onQuote,
    this.onRegenerate,
    this.onEditResend,
  });

  final List<ChatMsg> messages;
  final List<Artifact> artifacts;
  final bool running;
  final ScrollController controller;
  final VoidCallback onOpenArtifacts;

  /// 思考块怎么显示：`collapsed` / `expanded` / `hidden`
  /// （取值来自 `AppSettings.thinkingModeId`，见那里关于"为什么需要不显示"的说明）。
  final String thinkingMode;

  /// 会话的工作目录（产物预览显示相对路径用）
  final String? cwd;

  /// 这一轮的开始时刻；非空时运行行会多显示「已等待 M:SS」（审计 P1-1）。
  final DateTime? turnStartedAt;

  // ── 消息长按菜单（2026-11-13 换界面周期 P1）────────────────────────
  //
  // 四个回调**全部可选**：不传就不显示对应菜单项。这样"菜单里有个点了
  // 没反应的项"从结构上不可能发生 —— 而不是靠每个调用方记得传齐。
  final void Function(String text)? onCopy;
  final void Function(String text)? onQuote;

  /// 重新回答：只对**最后一条 AI 回答**开放（DSH Go 同语义）。
  final VoidCallback? onRegenerate;

  /// 编辑后重发：把这条用户消息填回输入框改完再发。
  final void Function(String text)? onEditResend;

  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.sizeOf(context).height;
    final itemCount = messages.length + 1; // 第 0 项是「内容由AI生成」提示

    // 最后一条 AI 回答的下标 —— 「重新回答」只对它开放（再往前的重新发送
    // 会把后面所有轮次一起丢掉，那不是用户想要的）。
    var lastAi = -1;
    for (var k = 0; k < messages.length; k++) {
      if (messages[k].role == ChatRole.assistant) lastAi = k;
    }

    return ListView.builder(
      controller: controller,
      // 设计稿（page-11）：`内容由AI生成` 文字带 403~442，也就是正文顶边
      // 在设计稿里是 403/2640 = 15.3%，减去顶栏（11.1%）后的留白 ≈ 4.2% 屏高；
      // 但那段留白里还有顶栏自己的 370~403 空白，所以这里只补一点点。
      padding: EdgeInsets.fromLTRB(
          DshMetrics.pagePad, screenH * 0.006, DshMetrics.pagePad, 14),
      itemCount: itemCount + (running ? 1 : 0),
      itemBuilder: (context, i) {
        // 皮肤是运行时变量：这里不能 const（const 实例换肤时会被原样复用、颜色不刷新）
        // ignore: prefer_const_constructors
        if (i == 0) return _AiNotice();
        if (i == itemCount) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: DshColors.accent,
                  ),
                ),
                const SizedBox(width: 9),
                Text(context.tr('正在处理…'),
                    style: TextStyle(fontSize: 12, color: DshColors.textDim)),
                // 「已等待 M:SS」（审计 P1-1）。
                //
                // 为什么放在**这里**而不是顶栏：顶栏很挤（三个按钮在 320dp 上
                // 已经接近溢出，见 chat_page 里 _actionStyle 的注释），而这一行
                // 在消息流里、全宽，而且正好是用户盯着看的地方。
                //
                // 为什么值得显示：旧行为是"只有一个转圈"，最长能静默 10 分钟，
                // 用户分不清"在算"还是"卡死了"。数字每秒自己走，至少能判断
                // "还在动 / 没动"，旁边就是停止按钮。
                if (turnStartedAt != null) ...[
                  Text(' · ',
                      style: TextStyle(fontSize: 12, color: DshColors.textDim)),
                  _ElapsedText(startedAt: turnStartedAt!),
                ],
              ],
            ),
          );
        }
        final msg = messages[i - 1];
        final block = switch (msg.role) {
          // 这一轮还没结束、并且它是最新一条 → 这段思考**还在长**，先别折叠。
          ChatRole.thought => _ThoughtRow(
              msg: msg,
              mode: thinkingMode,
              streaming: running && i == messages.length,
            ),
          ChatRole.tool => ToolCallCard(msg: msg),
          // 审批痕迹（0.87）：Agent 请求执行的操作，用户拒了还是放行了，
          // 在会话流里留**一行安静的小字** —— 以前这个决定发完就没了，
          // 事后回看会话，完全看不出某一步为什么没执行。
          ChatRole.note => _NoteRow(text: msg.text),
          ChatRole.user => _UserBubble(
              msg: msg,
              onCopy: onCopy,
              onQuote: onQuote,
              onEditResend: onEditResend,
            ),
          ChatRole.assistant => _AssistantBlock(
              msg: msg,
              artifacts: artifacts,
              onOpenArtifacts: onOpenArtifacts,
              cwd: cwd,
              onCopy: onCopy,
              onQuote: onQuote,
              onRegenerate:
                  (i - 1 == lastAi) ? onRegenerate : null,
            ),
        };
        // 「上下文 / 待办」提示条插在第一条消息之前。
        // 设计稿 page-01/11 正文上方那条分隔+提示就是这个位置（y≈403）。
        if (i != 1) return block;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [_ContextBanner(messages: messages), block],
        );
      },
    );
  }
}

/// 「待办 / 上下文」提示条。
///
/// 内容**不编造**：只从真实的 `todo` 工具输出里摘 `- [ ]` 条目；
/// 一条都没有时整条不渲染，不会为了对齐设计稿放假数据。
class _ContextBanner extends StatelessWidget {
  const _ContextBanner({required this.messages});

  final List<ChatMsg> messages;

  /// 从 tool 消息里抽未完成项。
  ///
  /// 认两种写法（DSH 的 todo 工具输出就是 Markdown 复选框）：
  ///   `- [ ] 未完成`
  ///   `- [x] 已完成`
  static List<String> pendingFrom(List<ChatMsg> messages) {
    final pending = <String>[];
    for (final m in messages) {
      if (m.role != ChatRole.tool) continue;
      final out = m.toolOutput;
      if (out == null || out.isEmpty) continue;
      for (final line in out.split('\n')) {
        final t = line.trim();
        final undone = RegExp(r'^[-*]\s*\[\s\]\s*\S').firstMatch(t);
        if (undone != null) {
          final text = t.replaceFirst(RegExp(r'^[-*]\s*\[\s\]\s*'), '').trim();
          if (text.isNotEmpty && !pending.contains(text)) pending.add(text);
          continue;
        }
        // 已完成的行从待办里划掉（同一个 todo 工具会被反复调用）
        final done = RegExp(r'^[-*]\s*\[[xX]\]\s*\S').firstMatch(t);
        if (done != null) {
          final text =
              t.replaceFirst(RegExp(r'^[-*]\s*\[[xX]\]\s*'), '').trim();
          pending.remove(text);
        }
      }
    }
    return pending;
  }

  @override
  Widget build(BuildContext context) {
    final pending = pendingFrom(messages);
    if (pending.isEmpty) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(
          horizontal: DshMetrics.cardPad, vertical: 9),
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
        border: Border.all(color: DshColors.divider, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.checklist, size: 14, color: DshColors.accent),
              const SizedBox(width: 7),
              Text(
                context.tr('待办 {0} 项', [pending.length]),
                style: TextStyle(
                  color: DshColors.textDim,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final t in pending.take(4))
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '· $t',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: DshColors.textFaint, fontSize: 11),
              ),
            ),
        ],
      ),
    );
  }
}

/// 设计稿里正文上方那行 `内容由AI生成`（y≈371~409，居中，弱化色）。
///
/// 与首条消息的间距取设计稿比例：371→547 之间夹着这行字本身，
/// 换算下来"字底到正文顶"约 4.4% 屏高，扣掉行高后取 9dp。
class _AiNotice extends StatelessWidget {
  const _AiNotice();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 9),
      child: Text(
        context.tr('内容由AI生成'),
        textAlign: TextAlign.center,
        style: TextStyle(color: DshColors.textFaint, fontSize: 11.5),
      ),
    );
  }
}

/// 用户消息：设计稿里是一个左对齐的长文本块，超长时给「展开」。
///
/// 注意设计稿的用户消息**不是右侧小气泡**（和常见聊天 App 不同），
/// 而是一段占满宽度的正文 + 左下角 `展开∨`。这里照设计稿来。
class _UserBubble extends StatefulWidget {
  const _UserBubble({
    required this.msg,
    this.onCopy,
    this.onQuote,
    this.onEditResend,
  });

  final ChatMsg msg;

  /// 长按菜单回调（见 [MessageStream] 上的同名字段说明）。
  final void Function(String text)? onCopy;
  final void Function(String text)? onQuote;
  final void Function(String text)? onEditResend;

  @override
  State<_UserBubble> createState() => _UserBubbleState();
}

class _UserBubbleState extends State<_UserBubble> {
  bool _expanded = false;

  /// 是否处于「选择文字」模式（0.86 新增，见 [_SelectHint] 的说明）。
  ///
  /// 置 true 时正文换成 [SelectionArea]，长按可以拖选**部分**文字、再用系统的
  /// 「复制」；点「完成」退回普通 [Text]，长按重新归我们的菜单。
  bool _selecting = false;

  /// 超过这个长度才给「展开」（设计稿里短消息没有展开按钮）
  static const int _collapseThreshold = 90;

  /// 折叠时显示的行数。设计稿 page-02 的样例长消息折叠后正好 5 行正文。
  static const int _collapsedLines = 5;

  /// 长按弹出的菜单：复制 / 选择文字 / 引用 / 编辑后重发（每一项都可选）。
  void _showMenu(BuildContext context, String text) {
    showMsgActionMenu(context, <MsgAction>[
      if (widget.onCopy != null)
        MsgAction(
          icon: Icons.copy,
          label: context.tr('复制'),
          onTap: () => copyWithSnack(context, text),
        ),
      // 0.86 用户要求：「会话复制不能节选复制」。
      //
      // 「复制」永远是**整条**（老行为不能动：引用/编辑后重发都按整条走）；
      // 要节选就进这个模式 —— 折着的消息先展开，不然只能选到看得见的几行。
      MsgAction(
        icon: Icons.text_fields,
        label: context.tr('选择文字'),
        onTap: () => setState(() {
          _selecting = true;
          _expanded = true;
        }),
      ),
      if (widget.onQuote != null)
        MsgAction(
          icon: Icons.format_quote,
          label: context.tr('引用'),
          onTap: () => widget.onQuote!(text),
        ),
      if (widget.onEditResend != null)
        MsgAction(
          icon: Icons.edit,
          label: context.tr('编辑后重发'),
          onTap: () => widget.onEditResend!(text),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.msg.text;
    final needCollapse = text.length > _collapseThreshold;
    final canMenu = widget.onCopy != null ||
        widget.onQuote != null ||
        widget.onEditResend != null;

    // 长按归**这个** GestureDetector —— 平时正文是普通 Text，
    // 只有「选择文字」模式下才换成 SelectionArea（它会赢下手势竞技场，
    // 2026-11-16 真机实测），那时这里必须把长按让出去。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress:
          (canMenu && !_selecting) ? () => _showMenu(context, text) : null,
      child: Container(
        width: double.infinity,
      // 设计稿：用户消息末行 785~842 → 下方 `展开√` 885~938，
      // 再往下 `已完成` 1057~1105。也就是"正文底 → 展开"约 2% 屏高，
      // 换算后块与块之间约 10dp。
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(DshMetrics.cardPad),
      // 网站的卡片观感：半透明底 + 1px 细边 + 大圆角（+ 柔和光晕）
      decoration: DshColors.panel(color: DshColors.userBubble),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 平时是普通 [Text] —— **不要**常开 SelectionArea / SelectableText
          // （2026-11-16 真机实测）：它会赢下手势竞技场，长按弹的是系统
          // Cut/Copy/Paste 菜单，我们自己的菜单根本不出现。
          //
          // 0.86 补上「节选复制」：菜单里点「选择文字」→ [_selecting] 置 true →
          // 这里换成可选区，长按拖选部分文字、再用系统的「复制」；点「完成」退回。
          // 两套能力都在，且同一时刻只有一套参与手势竞争。
          if (widget.msg.images.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 7),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  for (final path in widget.msg.images)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(DshMetrics.radius(8)),
                      child: Image.file(
                        File(path),
                        width: 68,
                        height: 68,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => Container(
                          width: 68,
                          height: 68,
                          color: DshColors.surface,
                          alignment: Alignment.center,
                          child: Icon(Icons.broken_image_outlined,
                              size: 20, color: DshColors.textFaint),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (_selecting)
            _SelectableBody(
              text: text,
              style:
                  TextStyle(color: DshColors.text, fontSize: 13.5, height: 1.5),
            )
          else
            Text(
              text,
              maxLines: (!_expanded && needCollapse) ? _collapsedLines : null,
              overflow:
                  (!_expanded && needCollapse) ? TextOverflow.ellipsis : null,
              style:
                  TextStyle(color: DshColors.text, fontSize: 13.5, height: 1.5),
            ),
          if (_selecting)
            _SelectHint(onDone: () => setState(() => _selecting = false)),
          if (needCollapse)
            Semantics(
              button: true,
              label: _expanded ? context.tr('收起用户消息') : context.tr('展开用户消息'),
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.only(top: 7),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _expanded ? context.tr('收起') : context.tr('展开'),
                        style: TextStyle(color: DshColors.accent, fontSize: 12),
                      ),
                      Icon(
                        _expanded
                            ? Icons.keyboard_arrow_up
                            : Icons.keyboard_arrow_down,
                        size: 15,
                        color: DshColors.accent,
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
      ), // ← GestureDetector（长按菜单）收口
    );
  }
}

/// 「选择文字」模式下的正文：真的可选、可拖选**部分**文字。
///
/// 为什么单独抽出来：用户气泡与 AI 回答两处都要，而"进模式才可选"这条规则
/// 必须两边一致 —— 散在两边迟早改一处漏一处（与 `copyWithSnack` 同一个理由）。
///
/// 选完用**系统**的「复制」（Android 的文本选择工具栏）：复制的是用户真正选中
/// 的那一段，不是我们猜的范围。
class _SelectableBody extends StatelessWidget {
  const _SelectableBody({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => SelectionArea(
        child: Text(text, style: style),
      );
}

/// 「选择文字」模式下的提示条 + 退出按钮。
///
/// 为什么必须有显式的「完成」：进入这个模式后长按归系统选区，我们自己的菜单
/// 弹不出来 —— 没有出口的话，用户就被困在"只能选字"的状态里。
class _SelectHint extends StatelessWidget {
  const _SelectHint({required this.onDone});

  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              context.tr('按住文字拖动选择，再点系统的「复制」'),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.4),
            ),
          ),
          TextButton(
            onPressed: onDone,
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: const Size(0, 26),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(context.tr('完成'),
                style: TextStyle(color: DshColors.accent, fontSize: 12)),
          ),
        ],
      ),
    );
  }
}

/// 思考块：设计稿里没有单独展示（应该是折叠进"已完成"的），
/// 这里保持弱化折行，便于排查模型行为，不抢版面对齐的注意力。
///
/// 2026-10-12（用户：「思考过程都是英文的，这个怎么回避」）—— 这里的显示方式
/// 改成跟设置走，三档：`collapsed`（默认，收起 + 可点开）/ `expanded`（全文）/
/// `hidden`（**完全不渲染**）。
///
/// ⚠️ 为什么"不显示"是必要的：思考用哪种语言**是模型训练出来的倾向**，
/// 我们往 `AGENTS.md` 里写「用中文思考」只能提高概率、不能保证。
/// 想让用户"绝对看不到英文思考"，唯一的硬保证就是**根本不画它**。
class _ThoughtRow extends StatefulWidget {
  const _ThoughtRow({
    required this.msg,
    this.mode = 'collapsed',
    this.streaming = false,
  });

  final ChatMsg msg;

  /// `collapsed` / `expanded` / `hidden`（见 `AppSettings.kThinkingModeIds`）。
  final String mode;

  /// 这一段**还在长**（这一轮没结束，且它是最新一条）。
  ///
  /// 流式期间不折叠：思考每长一点都可能跨过折叠阈值，一折叠就是"字突然消失"
  /// 的跳变，观感上就是"卡一下"。等这一轮结束再收起来。
  final bool streaming;

  @override
  State<_ThoughtRow> createState() => _ThoughtRowState();
}

class _ThoughtRowState extends State<_ThoughtRow> {
  /// 思考默认折到几行：给个"看见有这么一段"的量，又不至于把版面顶开。
  static const int _collapsedLines = 4;

  /// 超过这个长度才值得折叠（短思考直接显示全文，不给一个点了没反应的按钮）。
  static const int _collapseThreshold = 160;

  /// 用户点了「展开」——只对**这一条**生效（不是全局改设置）。
  bool _expandedHere = false;

  /// 这一段思考花了多久。
  ///
  /// 拿不到（回放的老会话没有时间戳 / 页面被销毁时没收尾）就返回 null ——
  /// 那时界面退回旧行为，**不编一个时间出来**。
  Duration? get _duration {
    final s = widget.msg.startedAt;
    final e = widget.msg.endedAt;
    if (s == null || e == null) return null;
    final d = e.difference(s);
    return d.isNegative ? Duration.zero : d;
  }

  /// 结束后要不要给「展开/收起」按钮（流式中不给：那时已经全文铺开了）。
  bool get _showToggle =>
      widget.mode == 'collapsed' &&
      !widget.streaming &&
      widget.msg.text.length > _collapseThreshold;

  @override
  Widget build(BuildContext context) {
    if (widget.mode == 'hidden') return const SizedBox.shrink();

    final text = widget.msg.text;
    // 短思考（没到阈值）没什么可折的，别给一个点了没反应的「展开」。
    final needCollapse = text.length > _collapseThreshold;
    // 回合结束后，长思考收成**一行摘要**（对标同类产品的
    // `tool_call_process_preview`：结束后只留一行，点开才看全文）。
    final canOneLine = needCollapse && !widget.streaming && widget.mode == 'collapsed';
    final oneLine = canOneLine && !_expandedHere;
    final showAll = widget.streaming ||
        widget.mode == 'expanded' ||
        _expandedHere ||
        !needCollapse;

    // AnimatedSize：折叠/展开、以及流式时长高变化都走同一段 160ms 的补间，
    // 不再"瞬移"。这是"看起来顺不顺"最直接的一处。
    return AnimatedSize(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: oneLine
            ? _oneLineRow(context)
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SelectionArea(child: _body(context, text, showAll)),
                  if (_showToggle) _toggle(context, inline: false),
                ],
              ),
      ),
    );
  }

  /// 正文。流式时套一层底部渐隐（见 [_BottomFade]）。
  ///
  /// **尾随空白一律去掉**（2026-12-08，0.87）：模型吐思考内容时常以空行收尾，
  /// 展开后底下会多出一截空白，看起来像"内容没说完"。流式期间也照此处理 ——
  /// 尾随空白在任何时刻都没有信息量，等结算再删只会让中途的观感更差。
  Widget _body(BuildContext context, String text, bool showAll) {
    final t = Text(
      text.trimRight(),
      maxLines: showAll ? null : _collapsedLines,
      overflow: showAll ? null : TextOverflow.ellipsis,
      style: TextStyle(
          color: DshColors.textFaint, fontSize: 11.5, height: 1.45),
    );
    // 只有**正在长**的时候才渐隐：结束后文字是完整的，淡掉反而像缺字。
    if (!widget.streaming) return t;
    return _BottomFade(child: t);
  }

  /// 结束后的单行摘要：「思考了 12 秒 · 展开」。
  ///
  /// 时长不足 1 秒（或者根本没有时间戳）就只写「思考」——
  /// **宁可少说，也不要编一个"思考了 0 秒"**。
  Widget _oneLineRow(BuildContext context) {
    final d = _duration;
    final label = (d == null || d.inSeconds < 1)
        ? context.tr('思考')
        : _durationLabel(context, d);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Text(
          label,
          style: TextStyle(
              color: DshColors.textFaint, fontSize: 11.5, height: 1.2),
        ),
        const SizedBox(width: 8),
        _toggle(context, inline: true),
      ],
    );
  }

  /// 「思考了 12 秒」/「思考了 1 分 05 秒」。
  String _durationLabel(BuildContext context, Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    if (s < 60) return context.tr('思考了 {0} 秒', [s]);
    return context.tr('思考了 {0} 分 {1} 秒', [s ~/ 60, s % 60]);
  }

  /// 「展开 / 收起」按钮。[inline] = 放在摘要那一行里（而不是正文下面）。
  Widget _toggle(BuildContext context, {required bool inline}) {
    return Semantics(
      button: true,
      label: _expandedHere ? context.tr('收起思考') : context.tr('展开思考'),
      child: InkWell(
        onTap: () => setState(() => _expandedHere = !_expandedHere),
        child: Padding(
          padding: inline
              ? const EdgeInsets.symmetric(vertical: 1)
              : const EdgeInsets.only(top: 2, bottom: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                _expandedHere ? context.tr('收起') : context.tr('展开'),
                style: TextStyle(
                    color: DshColors.textFaint,
                    fontSize: 11,
                    height: 1.2),
              ),
              Icon(
                _expandedHere
                    ? Icons.keyboard_arrow_up
                    : Icons.keyboard_arrow_down,
                size: 14,
                color: DshColors.textFaint,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 底部渐隐：流式时"新字从雾里出来"。
///
/// 做法：`ShaderMask` + `BlendMode.dstIn` —— 让最后 [_fade] 像素的 alpha 归零，
/// 底下透出页面背景，看上去就是"字从雾里浮出来"。
///
/// 为什么不用 Lottie：同类产品那边跑的是 `deep_thinking.json`，
/// 但**新增依赖要动 pubspec 的资产清单**（见 MASTER §F.1），观感差别却就在这一层——
/// 渐隐便宜得多，也不占帧。
class _BottomFade extends StatelessWidget {
  const _BottomFade({required this.child});

  final Widget child;

  /// 渐隐的高度（逻辑像素）。
  static const double _fade = 28;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        final h = bounds.height;
        // 文字比渐隐区还短 → 整段都不淡（否则最后一行会淡到看不见）。
        if (h <= _fade) {
          return const LinearGradient(
            colors: <Color>[Colors.white, Colors.white],
          ).createShader(bounds);
        }
        // 前 (h - fade) 像素全不透明，最后 fade 像素线性淡到 0。
        final start = (h - _fade) / h;
        return LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: const <Color>[
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
          stops: <double>[0, start, 1],
        ).createShader(bounds);
      },
      child: child,
    );
  }
}

/// 「已完成」状态行（设计稿 y≈1057，左侧带一个勾）
class _DoneRow extends StatelessWidget {
  const _DoneRow();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(Icons.check_circle, size: 14, color: DshColors.ok),
          const SizedBox(width: 7),
          Text(context.tr('已完成'),
              style: TextStyle(color: DshColors.textDim, fontSize: 12.5)),
        ],
      ),
    );
  }
}

/// 助手回复块：`已完成` + 正文 + 产物卡片摘要。
///
/// 设计稿 page-02 / 11 的层级是：用户长消息（可展开）→ `已完成` → 助手正文。
/// 助手正文本身也可能很长（page-11 里就跨了好几屏），所以同样给「展开/收起」，
/// 默认折叠到 [_collapsedLines] 行 —— 上一轮只给用户消息做了展开，这里补齐。
class _AssistantBlock extends StatefulWidget {
  const _AssistantBlock({
    required this.msg,
    required this.artifacts,
    required this.onOpenArtifacts,
    this.cwd,
    this.onCopy,
    this.onQuote,
    this.onRegenerate,
  });

  final ChatMsg msg;
  final List<Artifact> artifacts;
  final VoidCallback onOpenArtifacts;

  /// 会话的工作目录（产物预览显示相对路径用）
  final String? cwd;

  /// 长按菜单回调（见 [MessageStream] 上的同名字段说明）。
  /// [onRegenerate] 只在"这是最后一条 AI 回答"时由上层传进来。
  final void Function(String text)? onCopy;
  final void Function(String text)? onQuote;
  final VoidCallback? onRegenerate;

  @override
  State<_AssistantBlock> createState() => _AssistantBlockState();
}

class _AssistantBlockState extends State<_AssistantBlock> {
  bool _expanded = false;

  /// 富元素探测缓存（0.88）：流式期间正文每 delta 都会重建本 Widget，
  /// 探测（4KB 形状扫描）如果跟着每帧跑，一次长回复就是几百次重复解析。
  /// 正文不变就不重算 —— assistant 正文只在流式收字时变化，探测本身
  /// 也只在"表格/图片快写完"的那几帧才有意义。
  String? _richProbeFor;
  bool _richProbeResult = false;

  bool _hasRichContent(String text) {
    if (text != _richProbeFor) {
      _richProbeFor = text;
      _richProbeResult = hasRichContent(parseRichSegments(
          text.length > richProbeLength
              ? text.substring(0, richProbeLength)
              : text,
          cwd: widget.cwd));
    }
    return _richProbeResult;
  }

  /// 是否处于「选择文字」模式（0.86 新增，与 [_UserBubbleState] 同一套做法：
  /// 只有进模式才把正文换成 [SelectionArea]，平时长按仍归我们的菜单）。
  bool _selecting = false;

  /// 「技术细节」是否展开（默认收起 —— 用户不想一进来就看见报错原文）。
  bool _detailOpen = false;

  /// 超过这个长度才折叠
  static const int _collapseThreshold = 220;
  static const int _collapsedLines = 8;

  /// 富元素探测窗口（0.88）：长回复只探前 4KB 判断有没有表格/图片。
  /// 表格/图片几乎都落在前几屏；4KB 内没有就按纯文本折叠。
  static const int richProbeLength = 4096;

  /// 长按弹出的菜单：复制 / 选择文字 / 引用 / 重新回答（每一项都可选）。
  void _showMenu(BuildContext context, String text) {
    showMsgActionMenu(context, <MsgAction>[
      if (widget.onCopy != null)
        MsgAction(
          icon: Icons.copy,
          label: context.tr('复制'),
          onTap: () => copyWithSnack(context, text),
        ),
      // 0.86：AI 回答常常很长，用户要节选其中一段（贴给别人看 / 喂给别的模型）。
      MsgAction(
        icon: Icons.text_fields,
        label: context.tr('选择文字'),
        onTap: () => setState(() {
          _selecting = true;
          _expanded = true;
        }),
      ),
      if (widget.onQuote != null)
        MsgAction(
          icon: Icons.format_quote,
          label: context.tr('引用'),
          onTap: () => widget.onQuote!(text),
        ),
      // 0.88（F1）：朗读这条回复。不需要上层回调 —— 直接用系统 TTS，
      // 失败原因如实弹出来（缺中文语音包是最常见的，要告诉用户去哪儿装）。
      MsgAction(
        icon: Icons.volume_up_outlined,
        label: context.tr('朗读'),
        onTap: () => unawaited(_speak(text)),
      ),
      if (widget.onRegenerate != null)
        MsgAction(
          icon: Icons.refresh,
          label: context.tr('重新回答'),
          onTap: () => widget.onRegenerate!(),
        ),
    ]);
  }

  /// 朗读正文（0.88，F1）。再点一次先停旧的（QUEUE_FLUSH + 显式 stop）。
  Future<void> _speak(String text) async {
    final messenger = ScaffoldMessenger.of(context);
    // 去掉 Markdown 装饰再念：表格竖线、图片语法、反引号念出来都是噪音。
    final spoken = _speakableText(text);
    if (spoken.trim().isEmpty) return;
    // 首次点击时引擎还在异步初始化：宿主会挂起这次朗读、就绪后自动念，
    // 这里不提示错误（真机实测：否则用户只会看到"没有引擎"然后放弃）。
    DshHost.bindSpeakFailed((reason) {
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(
        content: Text(_speakError(context, reason)),
      ));
    });
    final r = await DshHost.speak(spoken);
    if (!mounted) return;
    final msg = switch (r) {
      'ok' || 'initializing' => null,
      _ => _speakError(context, r),
    };
    if (msg != null) messenger.showSnackBar(SnackBar(content: Text(msg)));
  }

  /// 朗读失败的**人话**（宿主返回值 → 用户能照做的下一步）。
  static String _speakError(BuildContext context, String reason) => switch (reason) {
        'no_text' => context.tr('这条回复没有可朗读的文字'),
        'no_lang' => context.tr(
            '系统里没有中文语音数据 —— 去「设置 → 系统 → 语言与输入 → 文字转语音」装一个中文语音包'),
        'no_engine' => context.tr('系统里没有可用的语音引擎，装一个文字转语音引擎再试'),
        _ => context.tr('朗读没能开始（{0}）', <Object?>[reason]),
      };

  /// 把正文压成"能听懂的连续文字"：去代码块/表格竖线/图片语法/强调符号。
  static String _speakableText(String raw) {
    var t = raw;
    // 图片引用整行去掉（念路径没有意义）
    t = t.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '');
    // 表格分隔行
    t = t.replaceAll(RegExp(r'^\s*\|?\s*:?-{3,}.*$', multiLine: true), '');
    // 表格竖线 → 空格（保留内容，去掉噪音）
    t = t.replaceAll('|', ' ');
    // 强调与行内代码标记
    t = t.replaceAll(RegExp(r'[*_`#]+'), '');
    // 多空白收敛
    t = t.replaceAll(RegExp(r'[ \t]+'), ' ');
    t = t.replaceAll(RegExp(r'\n{3,}'), '\n\n');
    return t.trim();
  }

  @override
  Widget build(BuildContext context) {
    final msg = widget.msg;
    final text = msg.text;
    // 0.88：含表格/图片的正文不折叠（截断会把表格腰斩）。
    // 只探前 4KB：解析器扫的是形状，长回复的富元素几乎都落在前几屏；
    // 4KB 内没有就当纯文本走折叠 —— 探测成本与正文渲染同数量级。
    final hasRich = !msg.failed && _hasRichContent(text);
    // 失败信息不折叠：报错被截断会让人查不出原因
    final needCollapse = !msg.failed && !hasRich && text.length > _collapseThreshold;
    final canMenu = widget.onCopy != null ||
        widget.onQuote != null ||
        widget.onRegenerate != null;

    // ⚠️ 长按菜单**只包正文卡片**，不包整个 Column。
    //    下面的产物区里有 `_ArtifactRow`（长按整行 = 分享），把 Column 整体
    //    包进菜单会让**父手势先抢走长按**（hit test 自根向叶，父的 recognizer
    //    先入竞技场）—— 那是已有功能的回退，自查时抓到的。
    //    "已完成"行不进菜单范围：它没有可复制的正文。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 皮肤是运行时变量：这里不能 const（const 实例换肤时会被原样复用、颜色不刷新）
        // ignore: prefer_const_constructors
        if (!msg.failed && !msg.interrupted)
          // ignore: prefer_const_constructors
          _DoneRow()
        else
          // 用户反馈：「会话的时候，看到很多失败，会把用户吓跑的」。
          // 所以失败不用红色警示条开场 —— 一个安静的提示图标就够，
          // 具体怎么回事写在下面那句人话里，原始报错折在"技术细节"里。
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: <Widget>[
                // ignore: prefer_const_constructors（DshColors 是运行时变量）
                Icon(Icons.info_outline, size: 14, color: DshColors.textFaint),
                const SizedBox(width: 5),
                Text(context.tr('没能完成'),
                    style: TextStyle(
                        color: DshColors.textFaint, fontSize: 11, height: 1.4)),
              ],
            ),
          ),
        if (text.isNotEmpty)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onLongPress:
                (canMenu && !_selecting) ? () => _showMenu(context, text) : null,
            child: Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 9),
            padding: const EdgeInsets.all(DshMetrics.cardPad),
            decoration: DshColors.panel(color: DshColors.aiBubble),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 同用户气泡：平时**不能**套 SelectionArea —— 它会把长按抢走，
                // 弹系统菜单而不是我们的。只有「选择文字」模式下才换成可选区
                // （见 [_UserBubbleState] 里同一段说明）。
                if (_selecting)
                  _SelectableBody(
                    text: text,
                    style: TextStyle(
                      color: msg.failed ? DshColors.textDim : DshColors.text,
                      fontSize: msg.failed ? 12.5 : 13.5,
                      height: 1.55,
                    ),
                  )
                else
                  // 0.88：正文支持 Markdown 表格与本地图片内联（解析器零依赖、
                  // 认不出的内容一律按原文显示，见 rich_segments.dart）。
                  // 失败文案刻意仍走纯 Text —— 报错原文的形状不可信，也不需要好看。
                  msg.failed
                      ? Text(
                          text,
                          maxLines: (!_expanded && needCollapse)
                              ? _collapsedLines
                              : null,
                          overflow: (!_expanded && needCollapse)
                              ? TextOverflow.ellipsis
                              : null,
                          style: TextStyle(
                            color: DshColors.textDim,
                            fontSize: 12.5,
                            height: 1.55,
                          ),
                        )
                      : RichAssistantBody(
                          // 富内容不折叠：表格被 8 行限制压扁必坏，
                          // 有图/表的回复宁可默认展开。
                          text: text,
                          style: TextStyle(
                            color: DshColors.text,
                            fontSize: 13.5,
                            height: 1.55,
                          ),
                          cwd: widget.cwd,
                        ),
                if (_selecting)
                  _SelectHint(onDone: () => setState(() => _selecting = false)),
                // 中断标注（0.87）：内容是真的，只是没写完 —— 所以标注放在
                // 正文**下方**、用安静的一行，不用错误色（它不是错误，是事实）。
                if (msg.interrupted)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.sync_problem,
                            size: 13, color: DshColors.textFaint),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            context.tr('这条回复中断了，上面是已经收到的部分'),
                            style: TextStyle(
                                color: DshColors.textFaint,
                                fontSize: 11,
                                height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (msg.failed && (msg.detail?.isNotEmpty ?? false))
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Semantics(
                          button: true,
                          label: _detailOpen
                              ? context.tr('收起技术细节')
                              : context.tr('技术细节'),
                          child: InkWell(
                            onTap: () =>
                                setState(() => _detailOpen = !_detailOpen),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(
                                children: <Widget>[
                                  Icon(
                                    _detailOpen
                                        ? Icons.expand_less
                                        : Icons.expand_more,
                                    size: 15,
                                    color: DshColors.textFaint,
                                  ),
                                  const SizedBox(width: 3),
                                  Text(
                                    context.tr('技术细节'),
                                    style: TextStyle(
                                        color: DshColors.textFaint,
                                        fontSize: 11),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (_detailOpen)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: SelectionArea(
                              child: Text(
                                msg.detail!,
                                style: TextStyle(
                                  color: DshColors.textFaint,
                                  fontSize: 11,
                                  height: 1.5,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                if (needCollapse)
                  Semantics(
                    button: true,
                    label: _expanded ? context.tr('收起回复') : context.tr('展开回复'),
                    child: InkWell(
                      onTap: () => setState(() => _expanded = !_expanded),
                      child: Padding(
                        padding: const EdgeInsets.only(top: 7),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _expanded ? context.tr('收起') : context.tr('展开'),
                              style: TextStyle(
                                  color: DshColors.accent, fontSize: 12),
                            ),
                            Icon(
                              _expanded
                                  ? Icons.keyboard_arrow_up
                                  : Icons.keyboard_arrow_down,
                              size: 15,
                              color: DshColors.accent,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            ),
          ),
        if (widget.artifacts.isNotEmpty)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(DshMetrics.cardPad),
            decoration: DshColors.panel(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DshSectionLabel(
                  context.tr('产物'),
                  trailing: Semantics(
                    button: true,
                    child: InkWell(
                      onTap: widget.onOpenArtifacts,
                      child: Text(
                        context.tr('全部'),
                        style: TextStyle(color: DshColors.accent, fontSize: 12),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                for (final a in widget.artifacts.take(3))
                  _ArtifactRow(artifact: a, cwd: widget.cwd),
              ],
            ),
          ),
      ],
    );
  }
}

/// 产物行（设计稿 page-02 里正文中的 `《XX家族_AI漫剧通用剧本模板.md》`）
///
/// **可点击**：点它打开文件 —— 路径在产物进列表前已经核实过，直接用
/// （见 [ArtifactOpener]）。之前这行没有 onTap，用户点了没反应。
///
/// **可分享**：右侧分享按钮 + 长按整行，都是「解析出真实路径、再拉起
/// 系统分享面板」。解析不到就如实说「找不到这个文件」，绝不假装分享成功。
class _ArtifactRow extends StatelessWidget {
  const _ArtifactRow({required this.artifact, this.cwd});

  final Artifact artifact;

  /// 会话的工作目录（预览页显示相对路径用）
  final String? cwd;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => ArtifactOpener.open(context, artifact, cwd: cwd),
      onLongPress: () => ArtifactOpener.share(context, artifact, cwd: cwd),
      borderRadius: BorderRadius.circular(DshMetrics.radius(8)),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            DshFileTypeBadge(extension: artifact.extension),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    artifact.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: DshColors.text, fontSize: 12.5),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    artifact.subtitle,
                    style: TextStyle(color: DshColors.textFaint, fontSize: 11),
                  ),
                ],
              ),
            ),
            // 分享按钮：不触发整行的 onTap（按钮自己处理这次点击）。
            IconButton(
              onPressed: () =>
                  ArtifactOpener.share(context, artifact, cwd: cwd),
              tooltip: context.tr('分享'),
              iconSize: 15,
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              icon: Icon(Icons.ios_share, color: DshColors.textFaint),
            ),
            Icon(Icons.open_in_new, size: 14, color: DshColors.textFaint),
          ],
        ),
      ),
    );
  }
}

/// 工具调用卡片（设计稿里的"工具调用卡片"）。
///
/// 改造前是 Card + 状态文字；这里改成设计稿的形态：
/// 状态图标 + 标题 + 状态文字（`已完成` / `进行中`…），命令与输出默认折叠。
/// 从工具输出里认出「这条命令是以什么退出码结束的」。
///
/// 为什么要它（2026-12-08，0.87）：工具卡以前只把状态写成「失败」——
/// 而「失败」是一种**结论**，不是**证据**。退出码 1（命令自己报错）、
/// 127（命令不存在）、137（被 SIGKILL 杀掉）三者的排查方向完全不同，
/// 用户看到的却都是同一句话。
///
/// 只认**明确的**退出码写法，认不出就返回 null —— 界面那边照旧只显示「失败」。
/// 宁可少说，也不要从一段 stderr 里猜一个数字出来。
int? extractExitCode(String? output) {
  if (output == null || output.isEmpty) return null;
  // 只扫最后 800 个字符：退出码是**收尾**信息，前面的正文里出现的数字
  // （行号、耗时、端口）不是它。扫全文反而会把 "listening on 8080" 认成 8080。
  final tail = output.length > 800 ? output.substring(output.length - 800) : output;
  // 认三种真实写法：`exit code 2` / `exit_code: 2` / `退出码 2`，
  // 数字后面必须是词边界（避免把 `exit code 25ms` 里的 25 认成码）。
  final m = RegExp(
    r'(?:exit\s*code|exit_code|退出码)\s*[:=]?\s*(\d{1,3})(?![\d\w])',
    caseSensitive: false,
  ).allMatches(tail);
  if (m.isEmpty) return null;
  final v = int.tryParse(m.last.group(1)!);
  // 退出码在 POSIX 上只有 0–255；超出这个范围说明认错了（比如把 1024 认成码）。
  if (v == null || v < 0 || v > 255) return null;
  return v;
}

/// 把一条工具调用消息编译成**卡片规格**（`CardSpec`）。
///
/// 为什么需要它（2026-10-20 接收 CHG-04 时补的）：交付包里的 `card_schema_test.dart`
/// 直接调用了 `toolCardSpec(...)`，但**补丁没有带上这个定义** —— 也就是说
/// 「工具卡改走协议」这半句只到了协议层，没到落地层。这里按协议把工具卡的数据补全：
/// 类型 / 标题 / 状态文字 / 状态色 / 头部图标 / 展开区（命令与输出），
/// 与改动前的 `ToolCallCard` 外观**逐项对应**（命令行不加边框、输出超 1500 字截断）。
///
/// 状态色与图标是**这一次的属性**（✓ / ! / ⟳），所以由这里给，而不是由类型档位给。
CardSpec toolCardSpec(ChatMsg msg, BuildContext context) {
  final done = msg.toolStatus == 'completed';
  final failed = msg.toolStatus == 'failed';
  // ⚠️ 真机实测（0.87 出包，2026-12-08）：引擎把「命令非零退出」也报成 completed ——
  // 在手机上跑 `exit 7`，卡片状态是「已完成」，只有输出尾部留着 `[exit code: 7]`。
  // 若只在 failed 时取退出码，这个功能在真机上永远不会出现（桌面上才见得到）。
  // 所以 done + 非 0 退出码同样按失败展示；退出码 0 仍算完成。
  final rawExit = extractExitCode(msg.toolOutput);
  final exitCode =
      (failed || (done && rawExit != null && rawExit != 0)) ? rawExit : null;
  final showFail = failed || exitCode != null;
  final tone = showFail
      ? CardStatusTone.err
      : (done ? CardStatusTone.ok : CardStatusTone.busy);
  final icon = showFail
      ? Icons.error_outline
      : (done ? Icons.check_circle_outline : Icons.autorenew);
  final statusLabel = switch (msg.toolStatus) {
    'completed' => context.tr('已完成'),
    'failed' => context.tr('失败'),
    'in_progress' => context.tr('进行中'),
    _ => msg.toolStatus ?? '',
  };
  final command = msg.toolCommand?.trim();
  final output = msg.toolOutput?.trim();
  // 失败时把退出码并进状态标签（认得出才写）：见 [extractExitCode] 的说明。
  final statusText = (exitCode != null)
      ? context.tr('失败 · 退出码 {0}', <Object?>['$exitCode'])
      : (showFail ? context.tr('失败') : statusLabel);
  // 输出超长时截断 —— 与旧实现同一口径（同一句话，不另写文案）：
  // 长输出塞进卡片会把整条消息撑爆，用户真正要看的那几行反而找不到。
  final outputText = (output != null && output.length > 1500)
      ? context.tr('{0}\n…（已截断）', [output.substring(0, 1500)])
      : output;

  return CardSpec(
    type: 'tool',
    title: msg.toolTitle ?? context.tr('工具'),
    status: statusText.isEmpty ? null : statusText,
    statusTone: tone,
    icon: icon,
    // ⚠️ `expandable` 必须显式置真：协议里「能不能展开」的判据是
    //    `expandable && expandedFields.any((f) => !f.isEmpty)` —— 只填 expandedFields
    //    不置这个标志，卡片就永远展不开（这条被 card_schema_test 抓到过）。
    expandable: true,
    // 命令与输出都是**展开后**才看的东西（默认折叠是旧行为，别改成常驻）。
    expandedFields: <CardField>[
      if (command != null && command.isNotEmpty)
        CardField(value: command, kind: CardFieldKind.mono),
      if (outputText != null && outputText.isNotEmpty)
        CardField(
          value: outputText,
          kind: looksLikeDiff(outputText)
              ? CardFieldKind.diff
              : CardFieldKind.mono,
        ),
      // ── 管道提示（0.88，2026-12-12）────────────────────────────
      // shell 的管道只报**末命令**的退出码：`ls /不存在 | wc -l` 退出码是 0，
      // 上游的报错只躺在 stderr 里 —— 卡片显示「已完成」，和真实情况有偏差。
      // （对照 Claude Code v2.1.346 同类修复：管道下失败没被标记。）
      // 引擎行为改不了（那是打包的 DSH 本体），能做的是**如实标注**：
      // 命令含单个 `|` 且输出里有 stderr 段 → 展开区补一行说明，不猜成败。
      // `||` 是逻辑或不是管道，用"把 || 先剔除再数单竖线"的判据区分。
      if (command != null &&
          command.isNotEmpty &&
          _looksLikePipe(command) &&
          output != null &&
          output.contains('[stderr]'))
        CardField(
          value: context.tr(
              '管道命令：退出码取自末命令，上游报错在 stderr 段里，判断成败前先看它。'),
          kind: CardFieldKind.mono,
        ),
    ],
  );
}

/// 输出看起来是不是 unified diff（0.89）。
///
/// 判据（保守，认不出就退回等宽文本，不误上色）：
///   * 有 `@@` 分节行；或
///   * 同时有 `--- ` 与 `+++ ` 两行（文件头）。
bool looksLikeDiff(String text) {
  var hasHunk = false;
  var hasMinus = false;
  var hasPlus = false;
  for (final l in text.split('\n')) {
    if (l.startsWith('@@')) hasHunk = true;
    if (l.startsWith('--- ')) hasMinus = true;
    if (l.startsWith('+++ ')) hasPlus = true;
  }
  return hasHunk || (hasMinus && hasPlus);
}

/// 命令里是否含**管道**（单个 `|`；`||` 是逻辑或，不算）。
/// 判据：先把 `||` 全部剔除，剩下的行里再出现 `|` 就是管道。
bool _looksLikePipe(String command) {
  final stripped = command.replaceAll('||', '');
  return stripped.contains('|');
}

class ToolCallCard extends StatefulWidget {
  const ToolCallCard({super.key, required this.msg});

  final ChatMsg msg;

  @override
  State<ToolCallCard> createState() => _ToolCallCardState();
}

class _ToolCallCardState extends State<ToolCallCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final msg = widget.msg;
    // 2026-10-20（CHG-04）：工具卡改走**卡片协议** —— 外观全部由 `toolCardSpec()`
    // 产出的数据决定，这里只负责外面的框与折叠状态。渲染器里没有任何
    // `if (type == 'tool')` 分支，所以以后加卡片类型不用改这里。
    final spec = toolCardSpec(msg, context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.cardRadius),
        border: Border.all(color: DshColors.divider, width: 0.8),
      ),
      child: CardRenderer(
        spec: spec,
        expanded: _open,
        onToggle: () => setState(() => _open = !_open),
        headerPadding: const EdgeInsets.all(12),
        bodyPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        titleSize: 12.5,
        titleMaxLines: 1,
      ),
    );
  }
}

/// 附件菜单（设计稿 `page-03`）：`拍照` / `照片／视频` / `添加文件`
/// 下面是 `专家中心` / `使用技能` / `定时任务`。
///
/// **本轮改动（用户要求）**：去掉 `连接器` —— 它是同类产品的云端能力，
/// 本地 DSH 没有对应实现，留着只会点出一个"暂未实现"的提示。
class AttachMenu extends StatelessWidget {
  const AttachMenu({super.key, required this.onPick, required this.onClose});

  final void Function(String label) onPick;
  final VoidCallback onClose;

  static const _row1 = [
    (icon: Icons.camera_alt_outlined, label: '拍照'),
    (icon: Icons.photo_library_outlined, label: '照片／视频'),
    (icon: Icons.insert_drive_file_outlined, label: '添加文件'),
  ];

  static const _row2 = [
    (icon: Icons.auto_awesome_outlined, label: '专家中心'),
    (icon: Icons.extension_outlined, label: '使用技能'),
    (icon: Icons.schedule_outlined, label: '定时任务'),
    // 用户意见④：长会话的「预算可见 + 笔记接力 + 主动换窗」
    // （对齐 dsh-smart-compact 的用户价值，但不动宿主、纯 App 侧实现 —— 那个插件
    //   在手机的 acp profile 下装不上，见 lib/local/context_budget.dart 的说明）。
    (icon: Icons.auto_awesome_motion_outlined, label: '长会话助手'),
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      // 这一条是**盖在消息上的标题带**（不是页面背景）：用半透明的 navBg 时
      // 深色下底下的消息会透上来。弹层/覆盖层一律用不透明的 surfaceStrong。
      color: DshColors.surfaceStrong,
      padding: const EdgeInsets.fromLTRB(
          DshMetrics.pagePad, 14, DshMetrics.pagePad, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              for (final item in _row1)
                Expanded(
                  child: _AttachCell(
                    icon: item.icon,
                    label: context.tr(item.label),
                    onTap: () => onPick(item.label),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          const Divider(height: 18, thickness: 0.5),
          for (final item in _row2)
            InkWell(
              onTap: () => onPick(item.label),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  children: [
                    Icon(item.icon, size: 17, color: DshColors.textDim),
                    const SizedBox(width: 12),
                    Text(
                      context.tr(item.label),
                      style: TextStyle(color: DshColors.text, fontSize: 13.5),
                    ),
                    const Spacer(),
                    Icon(Icons.chevron_right,
                        size: 15, color: DshColors.textFaint),
                  ],
                ),
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child:
                TextButton(onPressed: onClose, child: Text(context.tr('收起'))),
          ),
        ],
      ),
    );
  }
}

class _AttachCell extends StatelessWidget {
  const _AttachCell(
      {required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: DshColors.surface,
                  borderRadius: BorderRadius.circular(DshMetrics.radius(12)),
                ),
                child: Icon(icon, size: 20, color: DshColors.accent),
              ),
              const SizedBox(height: 7),
              Text(
                label,
                style: TextStyle(color: DshColors.textDim, fontSize: 11.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「已等待 M:SS」—— 自己每秒走一格。
///
/// 为什么必须做成**独立的小 StatefulWidget**：如果把计时器放在页面里
/// `setState`，一秒一次会把整个消息列表重建一遍（真机会明显掉帧）。
/// 这里只重建这一个 Text。
///
/// 为什么显示"等了多久"而不是进度条：我们**拿不到**真实进度 ——
/// ACP 只告诉我们"有输出/没输出"，没有"还剩多少"。给一个假的进度条
/// 比不给更糟（它会假装知道）。时间是真的，所以只给时间。
class _ElapsedText extends StatefulWidget {
  const _ElapsedText({required this.startedAt});

  final DateTime startedAt;

  @override
  State<_ElapsedText> createState() => _ElapsedTextState();
}

class _ElapsedTextState extends State<_ElapsedText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = DateTime.now().difference(widget.startedAt);
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    final text = s < 60
        ? '已等待 $s 秒'
        : '已等待 ${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
    return Text(
      context.tr(text),
      style: TextStyle(fontSize: 12, color: DshColors.textDim),
    );
  }
}

/// 会话流里的一行**系统痕迹**（0.87）。
///
/// 目前只有一个来源：权限审批的结论（拒绝 / 允许一次）。
/// 刻意做得很轻 —— 一行 11px 灰字，不带卡片、不带图标块：
/// 它是"记录"，不是"回答"，抢走注意力就是喧宾夺主。
class _NoteRow extends StatelessWidget {
  const _NoteRow({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.horizontal_rule, size: 13, color: DshColors.textFaint),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: DshColors.textFaint,
                fontSize: 11,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
