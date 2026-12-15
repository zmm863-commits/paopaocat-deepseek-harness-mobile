import 'package:provider/provider.dart';
import '../../local/asr_engine.dart';
import '../../state/bridge_state.dart';
import '../../storage/credentials_store.dart';
import '../../local/diagnostics_log.dart';
import '../../local/channel_selfcheck.dart';
import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../widgets/dsh_panel.dart';
import '../widgets/computer_access_panel.dart';
import 'backup_page.dart';
import '../pair_page.dart';
import 'usage_page.dart';
import 'mcp_page.dart';
import '../widgets/wechat_qr_block.dart';


import '../../app_version.dart';
import '../../i18n/app_language.dart';
import '../../data/easter_egg.dart';
import '../../data/media_models.dart';
import '../../state/provider_keys.dart';
import '../../data/configured_models.dart';
import '../../data/anysearch.dart';
import '../../data/polli_channel.dart';
import '../../data/zen_channel.dart';
import '../../local/dsh_runtime.dart';
import '../../local/port_forwarder.dart';
import '../../local/web_bridge.dart';
import '../../state/app_settings.dart';
import '../theme/dsh_tokens.dart';
import '../widgets/common.dart';
// 「运行日志」入口（导出到文件 / 系统分享）。日志里 API Key 会自动脱敏。
import '../widgets/send_log_button.dart';
// 「设置 → 模型」区的全部内容（我的模型 / 添加模型 / 轮换池）都在这个文件里。
// 本轮按用户 2026-10-05 的新方案**整段重写**，旧结构（当前模型卡 + 分组卡片 +
// 轮换组 + 长表单 + Agnes 单独一块）已经取消 —— 这里只负责把它挂到「模型」区。
import 'model_settings_panel.dart';
// 「屏幕助手」：让 Agent 操作手机（无障碍 + 本机 HTTP 桥）。
import 'phone_agent_settings.dart';
// 「关于」里的「更新说明」：整页展示各版本改了什么（数据在 data/changelog.dart）。
import 'release_notes_page.dart';
// 「检查更新」：拉远端版本清单、比版本、提示新版（L1）+ 应用内下载/校验/安装（L2）。
import '../../local/update_checker.dart';
// 更新包下载（断点续传 + sha256 校验 + 原子落盘）与「交给系统安装」那一步。
import '../../local/apk_downloader.dart';
import '../../local/delta_patch.dart';
import '../../local/apk_installer.dart';
// 更新源地址常量（默认那两条 + Release 页）。地址口径写在那个文件头部。
import '../../local/update_source.dart';
// 「上次检查：刚刚 / 12 分钟前」—— 与历史会话、会话列表共用同一个实现。
import '../../data/relative_time.dart';
// 打开下载页失败时，把异常翻成中文人话（与模型面板同一份实现）。
import '../../data/api_error_text.dart';

import '../../i18n/dsh_i18n.dart';

// 「检查更新」板块单独一个 part 文件。
// 它和主文件共享同一 library，私有成员照用 —— 拆分没有改动任何引用。
part 'settings/update_section.dart';
part 'settings/media_models_section.dart';

/// 「设置」Tab（底部导航第 5 项，原「项目空间」位置）。
///
/// 分区：外观 / 模型 / 插件 / 文件地址 / 关于。
///
/// ## 「模型」区（本轮重写，用户 2026-10-05 的原话是"取消现有的"）
///
/// 现在只有三块，顺序就是用户给的顺序：
///   1. **我的模型** —— 内置厂家的下拉卡片，顺序固定
///      `Agnes（免费）→ DeepSeek → Command（聚合）→ MiMo → LongCat`
///      （LongCat 是真实内置厂家，没被点名但保留在最后一张卡）。每张卡展开后是
///      「介绍 → 去注册 → 获取模型 → 只需要填 API Key → 填 Key → 测试并保存」；
///      内置厂家的地址不让用户填。
///   2. **添加模型** —— 用户自己加别的大模型（允许手填 Base URL），默认收起。
///   3. **轮换池**（旧「轮换组」改名）—— 说清它是干什么的，也是下拉菜单；
///      展开后能看到所有已注册的模型，点一下就把它放进池子。
///
/// 实现全在 [ModelSettingsPanel]（`ui/pages/model_settings_panel.dart`）里，
/// 本文件只负责其余四块 + 把面板挂上去。这样做的原因很实在：这四块与模型无关，
/// 每次改模型都要在同一个 3800 行的文件里外科手术，很容易碰坏它们。
///
/// 说实话的地方（**没验证过的部分**）：轮换池那一块只在界面上验证了
/// "展开、点模型进池、落盘、overlay 里出现 `rotate` 这个厂家"，
/// **没有**在真机上制造一次 429 去验证"真的会切换下一个成员"
/// （那需要能稳定返回 429 的上游，模拟器上做不到）。

/// 给**文件级**函数用的一句话提示（`SettingsTab._toast` 是实例方法，顶层调不到）。
void _snack(BuildContext context, String msg) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(msg)));
}

class SettingsTab extends StatefulWidget {
  const SettingsTab({
    super.key,
    required this.runtime,
    required this.appSettings,
    required this.onModelChanged,
    this.onOpenExperts,
    this.onOpenMemory,
    this.refreshTick = 0,
  });

  final DshRuntime runtime;
  final AppSettings appSettings;

  /// 模型变更后：重写 overlay + 重建 runtime（由 AppShell 提供）
  final Future<void> Function() onModelChanged;

  /// 打开「专家」整页（用户 2026-10-09 要求：专家从底部 Tab 挪进设置）。
  final Future<void> Function()? onOpenExperts;

  /// 打开「记忆」整页（用户自己写、每个新会话自动注入）。
  final Future<void> Function()? onOpenMemory;

  /// 底部 Tab 切到本页时的刷新计数（见 app_shell 的 `_pageTicks`）。
  final int refreshTick;

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  /// 模型配置被改动后自增，用来让**两个**模型面板都重读磁盘。
  ///
  /// 为什么需要：轮换池被单独做成了一个板块（`ModelSettingsPanel` 被实例化了两次，
  /// 一个只画模型、一个只画池）。在「模型」板块里加的模型，如果不通知另一边，
  /// 「模型轮换池」板块会一直显示旧清单 —— 那就成了"两个真相"。
  final ValueNotifier<int> _modelTick = ValueNotifier<int>(0);

  /// 正在选/复制壁纸（选图是系统页面，回来还要复制文件，期间按钮要禁用）。
  bool _pickingWallpaper = false;

  @override
  void dispose() {
    _modelTick.dispose();
    super.dispose();
  }

  Future<void> _onModelChanged() async {
    await widget.onModelChanged();
    if (!mounted) return;
    // ⚠️ 必须 setState：`_modelTick` 只是个普通计数，**没人监听它** ——
    //    不主动重建本页的话，两个面板拿到的 `syncTick` 不会变，另一个面板就看不到
    //    刚改的模型（"两个真相"）。重建**不影响**展开态：面板收到的只是 `syncTick`
    //    （只重读数据），见 ModelSettingsPanel.didUpdateWidget 的两条分支。
    setState(() => _modelTick.value++);
  }

  /// 给两个面板的两个计数 —— **必须分开传**（见 ModelSettingsPanel 里的说明）：
  ///   * [Widget.refreshTick] 是**切页**（`app_shell._pageTicks`）→ 重读 + 收起展开态；
  ///   * `_modelTick` 是**本页改了模型** → 只重读，**不动展开态**。
  ///
  /// 以前这里把它们加成一个 `_tick` 一起传，于是"在面板里点了个会落盘的东西"
  /// 被当成切页，展开的厂家卡被收起来、勾选被清空 —— 真机反馈就是
  /// 「设置模型的时候，怎么一点就退出，我还要再进去保存」（2026-10-15）。

  @override
  Widget build(BuildContext context) {
    final runtime = widget.runtime;
    final settings = widget.appSettings;
    final onModelChanged = _onModelChanged;
    final refreshTick = widget.refreshTick; // 只表示「切页」
    final syncTick = _modelTick.value; // 只表示「本页改过模型」
    return Column(
      children: [
        // 皮肤是运行时变量：这里不能 const（const 实例换肤时会被原样复用、颜色不刷新）
        // ignore: prefer_const_constructors
        DshPageHeader(title: context.tr('设置')),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(
              DshMetrics.pagePad,
              6,
              DshMetrics.pagePad,
              28,
            ),
            children: [
              // ── 设置页**归纳成四组**（用户 2026-10-15 第 3 条原话：
              //    「设置页面项目比较多，太长了，是不是归纳一下」）。
              //
              //    原来这里是 **15 个平铺的可折叠板块**（检查更新 / 外观 / 云端大模型 /
              //    图像·视频模型 / 免费模型 / 会话联网搜索 / 子智能体 / Zen / 模型轮换池 /
              //    专家 / 记忆 / 插件 / 手机权限 / 文件地址 / 关于）—— 全部收起也要滑两屏。
              //    现在换成「组 → 板块」两级：4 组 + 常驻的「关于」，默认全收起时
              //    **一屏能把 5 行看全**。
              //
              //    ⚠️ 以后别在这一层再平铺板块：加东西请进对应的组。
              DshGroupSection(
                persistOpen: true,
                title: context.tr('模型'),
                children: <Widget>[
                  DshCollapsibleSection(
                    persistOpen: true,
                    // 用户要求：原来的「模型」改名为「云端大模型」——
                    // 因为现在还有"本机跑的模型"，两者是并列的两类，名字必须能区分。
                    title: context.tr('云端大模型'),
                    child: _card(
                      child: ModelSettingsPanel(
                        filesDir: runtime.filesDir,
                        onModelChanged: onModelChanged,
                        refreshTick: refreshTick,
                        syncTick: syncTick,
                        // 轮换池单独成了一个板块（见下方「模型轮换池」），这里不画它。
                        showPool: false,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  // ── 「本机模型」入口**暂时撤下**（2026-11-03 用户决定）──────────
                  //
                  // 用户原话：「0.82 版暂时不出本地大模型，留到 0.83 版单独攻坚」。
                  //
                  // ## 为什么撤
                  //
                  // 不是不做了 —— 是**还没做到能用**。0.82 内部验证到的状态：
                  //   ✅ MNN 引擎能起来、能推理（MiniMind2 实测 451 tok/s）
                  //   ✅ 会话里能选中、能建会话、能拿 reply
                  //   ⚠️ 流式首字延迟还没调好（真流式实现有内存问题，未收敛）
                  //   ⚠️ 小模型吃不下 DSH 的 Agent 协议（回复可能为空）
                  //
                  // 半成品放出去 = 用户点进去发现不能用，比没有更糟。
                  //
                  // ## 怎么恢复（0.83）
                  //
                  // 所有代码**都还在原位**，恢复只需把下面这段加回来：
                  //   • 页面：`local_models_manager_page.dart`（模型管理，只管下载/运行）
                  //   • 引擎：`libmnn_mini_server.so`（4.9MB，仍在 jniLibs 里）
                  //   • 会话：`model_sheet.dart` 里的「本地大模型」分组（同样已撤）
                  //   • 清单：`model_manifest.json` 里 12 个 MNN 条目（保留未删）
                  //
                  // 也就是：**加回两个 UI 入口 + 修好流式**，功能就回来了。
                  // 「图像 / 视频模型」—— 用户 2026-10-11 的设计问题：
                  // 「模型页是否增加一个图形和视频的设置页，用户设置好后可以在影视工具里选择
                  // 图形和视频大模型」→ 加，且与会话模型**分开存**（见 data/media_models.dart）。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('图像 / 视频模型'),
                    child: _card(child: _MediaModelsSection(runtime: runtime)),
                  ),
                  const SizedBox(height: 10),
                  // 用户要求：轮换池改名为「模型轮换池」，并**单独一个板块**。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('模型轮换池'),
                    child: _card(
                      child: ModelSettingsPanel(
                        filesDir: runtime.filesDir,
                        onModelChanged: onModelChanged,
                        refreshTick: refreshTick,
                        syncTick: syncTick,
                        // 只画轮换池：标题与折叠交给外层 _CollapsibleSection。
                        showModels: false,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  // 「免费模型（无需 Key）」= **Pollinations**（2026-10-15 新增，**默认开**）。
                  //
                  // 为什么它排在最显眼的位置、而且是默认开：用户对外的承诺是
                  // 「不需要填写 Key」（原话：「主要就是以前承诺过不需要填写 key」）。
                  // Zen 那条从 2026-09-16 起被上游改过 6 次门禁（社区里测得最扎实的
                  // 插件也一度放弃它），时好时坏 —— 2026-10-16 本机实测又能用了，
                  // 但它**不能当承诺**；所以现在**这条（Pollinations）才是那句承诺的实现**。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('免费模型（无需 Key）'),
                    child: _card(
                      child: _PolliChannelBlock(
                        runtime: runtime,
                        settings: widget.appSettings,
                        onModelChanged: onModelChanged,
                      ),
                    ),
                  ),
                  // ⚠️ **彩蛋**：OpenCode Zen 那条通道从列表里撤掉，改成
                  //    **连点首页那只猫 7 下**才解锁（用户 2026-10-15 指定：
                  //    「zen 这个设置还是你说的，作为一个彩蛋吧」+「菜单是连点 6 下
                  //    猫咪就会出现」，当晚又定细节：「**点击第 7 下**，会有一个长震动，
                  //    猫咪的左上右都会弹出泡泡，泡泡显示「有彩蛋，在设置里」」）。
                  //
                  //    为什么收起来：这条通道 4 天内被上游改了 4 次、现在基本不可用
                  //    （社区里最扎实的那个插件都放弃它了）。它留在明面上只会让人
                  //    "配了却用不了"。留成彩蛋 = 成本一个开关，万一哪天上游又开了还能用。
                  ListenableBuilder(
                    listenable: EasterEggStore.instance,
                    builder: (context, _) {
                      if (!EasterEggStore.instance.zenUnlocked) {
                        return const SizedBox.shrink();
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          const SizedBox(height: 10),
                          DshCollapsibleSection(
                            persistOpen: true,
                            title: context.tr('免Key通道'),
                            child: _card(
                              child: _ZenChannelBlock(
                                runtime: runtime,
                                settings: widget.appSettings,
                                onModelChanged: onModelChanged,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 10),
                            // 0.89（C1）：MCP 服务器管理。
              DshGroupSection(
                persistOpen: false,
                title: context.tr('MCP 服务器'),
                children: <Widget>[
                  _card(
                    child: _aboutTile(
                      icon: Icons.extension_outlined,
                      title: context.tr('管理 MCP 服务器'),
                      note: context.tr('自定义 Streamable HTTP MCP（改完开新会话生效）'),
                      onTap: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => McpPage(
                              path: '${widget.runtime.nodeHome}/mcp_servers.json',
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
DshGroupSection(
                persistOpen: true,
                title: context.tr('AI 能力'),
                children: <Widget>[
                  // 「会话联网搜索」= AnySearch（2026-10-15 用户选定 B 方案）。
                  //
                  // 为什么和「免费模型」分开成两组：它们同属"**不用填 Key 也能用**"
                  // 那条口径 —— 免费模型解决"能聊"，这一个解决"能查资料"。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('会话联网搜索'),
                    child: _card(child: _AnysearchBlock(settings: widget.appSettings)),
                  ),
                  const SizedBox(height: 10),
                  // 「子智能体」= 会话内部分工（2026-10-15 用户要的第 2 项）。
                  //
                  // 运行时里本来就带着它（`dsh-tool-subagent` 那几行挂在这个 profile 的
                  // 基础组合里），App 这边做的是"**按用户选择改钉**"：关掉、或指定子会话的模型。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('子智能体'),
                    child: _card(
                      child: _SubagentBlock(
                        runtime: widget.runtime,
                        settings: widget.appSettings,
                        onModelChanged: widget.onModelChanged,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  // 「专家」从底部 Tab 挪进来了（用户 2026-10-09）。
                  // 这里只放入口：真正的整页由 AppShell 推入（它才有工作区与回调）。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('专家'),
                    child: _card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          DshRichText(
                            context.tr('321 名专家 / 22 个分区（来自专家库）。'
                                '开启某位专家后，他的摘要会写进 AGENTS.md，'
                                'DSH 会在每个新会话的第一个请求前注入模型上下文 ——'
                                '**会占上下文**，所以别一次开太多。'),
                            style: TextStyle(
                                color: DshColors.textFaint,
                                fontSize: 11,
                                height: 1.45),
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: widget.onOpenExperts == null
                                  ? null
                                  : () => widget.onOpenExperts!(),
                              icon: const Icon(Icons.auto_awesome, size: 16),
                              label: Text(context.tr('打开专家中心')),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  // 「记忆」：用户自己写的话 + **从会话里自动提炼的候选**，与专家开关
                  // 共用 AGENTS.md 这条注入通道。单独一个板块（不塞进「专家」里）——
                  // 两者是不同来源的内容：专家是"选一个现成角色"，记忆是"我自己的事"。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('记忆'),
                    child: _card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          DshRichText(
                            context.tr('让模型**长期记住**你的事（身份、偏好、项目事实、禁忌）：'
                                '可以自己写，也可以从最近的会话里**自动提炼**候选、由你确认。'
                                '它写进 AGENTS.md，DSH 在**每个新会话的第一个请求前**注入模型上下文；'
                                '**对已经打开的会话不生效**，要新建会话。'),
                            style: TextStyle(
                                color: DshColors.textFaint, fontSize: 11, height: 1.45),
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              onPressed: widget.onOpenMemory == null
                                  ? null
                                  : () => widget.onOpenMemory!(),
                              icon: const Icon(Icons.psychology_outlined, size: 16),
                              label: Text(context.tr('打开记忆')),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // 0.86：这一组**只压一层**（用户 2026-11-28：「外观点一下，还要再点一下
              // 才能进入设置页面。多套了一层」）。原来组头 + 组内 `DshCollapsibleSection`
              // 是两级折叠：点「外观与语言」只展开了组，还得再点一次「外观」。
              // 这里组内只有这一块内容，直接摊进组里 —— 点一次就是设置页。
              DshGroupSection(
                persistOpen: true,
                title: context.tr('外观与语言'),
                children: <Widget>[
                  _card(child: _appearanceSection(context, settings)),
                ],
              ),
              const SizedBox(height: 10),
              DshGroupSection(
                persistOpen: true,
                title: context.tr('应用'),
                children: <Widget>[
                  // 0.89（B1）：启动时用系统锁屏验证。
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(context.tr('启动时验证身份'),
                                  style: const TextStyle(fontSize: 13)),
                              const SizedBox(height: 2),
                              Text(
                                  context.tr('用系统锁屏（PIN / 图案 / 指纹 / 人脸）盖住 App，打开和切回来都要验证'),
                                  style: TextStyle(
                                      color: DshColors.textDim, fontSize: 11)),
                            ],
                          ),
                        ),
                        Switch(
                          value: widget.appSettings.biometricLock,
                          onChanged: (v) =>
                              widget.appSettings.setBiometricLock(v),
                        ),
                      ],
                    ),
                  ),

                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('插件'),
                    child: _card(child: _pluginsSection()),
                  ),
                  const SizedBox(height: 10),
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('手机权限'),
                    child: _card(
                        child: _PermissionsSection(
                            settings: widget.appSettings,
                            filesDir: widget.runtime.filesDir)),
                  ),
                  const SizedBox(height: 10),
                  // 「屏幕助手」：让 DSH 的 Agent 能看屏幕、点屏幕（2026-10-22）。
                  // 主交互在会话里（用户直接说话），这里只承担**授权+状态**：
                  // 无障碍开关 / 桥状态 / 「去开启」跳系统设置。见 phone_agent_settings.dart。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('泡泡猫助手'),
                    child: _card(
                        child: PhoneAgentSettingsSection(settings: widget.appSettings)),
                  ),

                  // 用户要求：原来的「关于」改名「文件地址」（它本来列的就是各种路径），
                  // 「关于」另起一块，放求关注文案 + 公众号二维码 + 公众号 ID。
                  // 「备份与恢复」（2026-10-31 定名，原「备份与换手机」）：换机与还原都靠它。
                  // 不做网盘直连 —— 只产出/消费一个文件，传那一步交给用户
                  // 已经在用的工具（微信、网盘 App、数据线）。
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('备份与恢复'),
                    child: _card(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.tr('打包会话、记忆、模型配置与工作区文件，'
                                '换新手机时还原。'),
                            style: TextStyle(
                                color: DshColors.textDim,
                                fontSize: 11.5,
                                height: 1.55),
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: FilledButton.tonalIcon(
                              onPressed: () => Navigator.of(context)
                                  .push(MaterialPageRoute<void>(
                                builder: (_) =>
                                    BackupPage(runtime: widget.runtime),
                              )),
                              icon: const Icon(Icons.inventory_2_outlined,
                                  size: 16),
                              label: Text(context.tr('打开备份与恢复'),
                                  style: const TextStyle(fontSize: 12)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  DshCollapsibleSection(
                    persistOpen: true,
                    title: context.tr('文件地址'),
                    child: _card(child: _locationsSection()),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // 「移动桌面平台」：把手机上的 DSH 网页服务绑到某张网卡，电脑用浏览器
              // 直接打开（2026-10-26 用户提出「手机当移动电脑」）。
              //
              // 用户 2026-10-29：原来它叫「电脑访问」、塞在「应用」折叠组里面，
              // 要求**改名「移动桌面平台」并移出来**，成为「应用」下面独立的一项
              // —— 这样它跟「插件 / 手机权限 / 泡泡猫助手」不再混在一起，
              // 位置也跟它的地位对得上（这是"手机当电脑用"的总入口）。
              DshGroupSection(
                persistOpen: true,
                title: context.tr('移动桌面平台'),
                children: <Widget>[
                  _card(child: ComputerAccessPanel(runtime: widget.runtime, settings: widget.appSettings)),
                ],
              ),
              const SizedBox(height: 10),
              // 「远程连接（扫码配对）」（0.88 新增功能 · C1/C2）。
              //
              // 为什么需要这个入口：配对能力本来**只有扫二维码这一条路**
              // —— 扫 `dsh-mobile://pair` 深链会唤起配对页，但用户在手机上
              // 根本找不到"从哪儿进配对"。功能在、入口不在，等于没有。
              // 这里补一个常驻入口：进来就是配对页，手填也能用。
              DshGroupSection(
                persistOpen: true,
                title: context.tr('远程连接'),
                children: <Widget>[
                  _card(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          context.tr(
                              '让这台手机连上电脑上的桥：电脑运行 pair-phone.cmd 出二维码，手机相机扫一下就能填好；也可以点下面手动填。'),
                          style: TextStyle(
                              color: DshColors.textDim,
                              fontSize: 12,
                              height: 1.5),
                        ),
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            onPressed: () {
                              Navigator.of(context).push(
                                MaterialPageRoute<void>(
                                  builder: (_) =>
                                      ChangeNotifierProvider<BridgeState>(
                                    create: (_) =>
                                        BridgeState(CredentialsStore()),
                                    child: const PairPage(),
                                  ),
                                ),
                              );
                            },
                            icon: const Icon(Icons.qr_code_scanner, size: 16),
                            label: Text(context.tr('打开配对页')),
                          ),
                        ),
                        // 0.89（C2）：已保存的连接（多台电脑/多个入口）。
                        const SizedBox(height: 10),
                        SavedEndpointsList(
                          onPick: (ep) {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) =>
                                    ChangeNotifierProvider<BridgeState>(
                                  create: (_) => BridgeState(CredentialsStore()),
                                  child: PairPage(initialUri: _uriOf(ep).toString()),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              // 「关于」**常驻展开、不做下拉**（用户要求：关于不能收缩）。
              // 它放的是公众号二维码、联系方式这类"想让人一眼看到"的东西，
              // 收进下拉反而要多点一次。标题样式与可折叠的那些保持一致
              // （同样加粗加大），所以视觉上仍是一组。
              //
              // ⚠️ 0.75：「检查更新」**并入这里**（用户 2026-10-15：
              //    「把检查更新并到关于里，放到更新说明的上边」）——
              //    它本来就是"这台手机上的 App 自己"的事，和「更新说明」是同一件事的
              //    两半（一个查新、一个看历史），放一起才合逻辑。
              DshStaticSection(
                title: context.tr('关于'),
                child: DshGlassCard(
                  child: _aboutSection(context, settings, runtime),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 一张「玻璃卡」：半透明面板 + 1px 细边 + 圆角 16 + 柔和光晕。
  ///
  /// 装饰统一走 [DshColors.panel]，这样浅色（半透明白玻璃）与深色
  /// （更亮的半透明层）是同一套写法，只有令牌不同。
  /// 玻璃卡：统一走共享组件 `DshGlassCard`（与「本地大模型」页同一份实现）。
  Widget _card({required Widget child}) => DshGlassCard(child: child);

  /// 选一张壁纸：系统相册 → **复制进 App 私有目录** → 落盘路径。
  ///
  /// ⚠️ 为什么必须复制一份（不是直接存相册那个 URI）：
  ///   * 相册里的图用户随时会删/移动，那时背景会毫无征兆地变空；
  ///   * `Image.file` 要的是**真实文件路径**，而系统选择器给回来的 URI
  ///     在 App 重启后可能就无效了（没有持久化 URI 授权）。
  /// 复制进 `<filesDir>/wallpaper/` 之后，这张图就归 App 管了。
  Future<void> _pickWallpaper(AppSettings settings) async {
    if (_pickingWallpaper) return;
    setState(() => _pickingWallpaper = true);
    try {
      final picked = await DshHost.pickAttachment('media');
      // 用户取消：什么都不做（不弹"失败"，取消不是失败）。
      if (picked == null || picked.trim().isEmpty) return;
      final src = File(picked);
      if (!src.existsSync()) {
        if (mounted) {
          _toast(context.tr('这张图读不到了（可能刚被删除或移动），换一张试试。'));
        }
        return;
      }
      final ext = _imageExt(picked);
      final dir = Directory('${widget.runtime.filesDir}/wallpaper');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final dest =
          '${dir.path}/wallpaper-${DateTime.now().millisecondsSinceEpoch}$ext';
      await src.copy(dest);
      final old = settings.wallpaperPath;
      await settings.setWallpaper(dest);
      // 换成功后把上一张删掉 —— 不然每换一次就多占几 MB 私有空间。
      if (old.trim().isNotEmpty && old != dest) {
        try {
          final f = File(old);
          if (f.existsSync()) f.deleteSync();
        } catch (e) {
          debugPrint('[dsh-settings] 删旧壁纸失败（不影响使用）：$e');
        }
      }
      if (mounted) _toast(context.tr('壁纸已换上。'));
    } catch (e) {
      if (mounted) _toast(context.tr('换壁纸失败：{0}', ['$e']));
    } finally {
      if (mounted) setState(() => _pickingWallpaper = false);
    }
  }

  /// 不用壁纸：清掉设置，并把这几个文件删掉（不占空间）。
  Future<void> _clearWallpaper(AppSettings settings) async {
    final old = settings.wallpaperPath;
    await settings.setWallpaper('');
    if (old.trim().isNotEmpty) {
      try {
        final f = File(old);
        if (f.existsSync()) f.deleteSync();
      } catch (e) {
        debugPrint('[dsh-settings] 删壁纸文件失败：$e');
      }
    }
    if (mounted) _toast(context.tr('已不用壁纸。'));
  }

  /// 从文件名取扩展名（只认几个图片后缀；认不出来按 .jpg）。
  static String _imageExt(String path) {
    final dot = path.lastIndexOf('.');
    if (dot <= 0 || dot == path.length - 1) return '.jpg';
    final ext = path.substring(dot).toLowerCase();
    const ok = <String>['.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp'];
    return ok.contains(ext) ? ext : '.jpg';
  }

  /// 壁纸在界面上的短名字（只显示文件名 —— 完整绝对路径又长又没意义）。
  static String _wallpaperShortName(String path) {
    final i = path.lastIndexOf('/');
    return i < 0 ? path : path.substring(i + 1);
  }

  /// 一个「标签 + 滑块 + 当前值」的行（壁纸的变暗 / 模糊用）。
  Widget _sliderRow({
    required String label,
    required String note,
    required double value,
    required double max,
    required ValueChanged<double> onChanged,
  }) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 34,
          child: Text(label,
              style: TextStyle(color: DshColors.textDim, fontSize: 12)),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(0.0, max),
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 46,
          child: Text(
            note,
            textAlign: TextAlign.right,
            style: TextStyle(color: DshColors.textFaint, fontSize: 11),
          ),
        ),
      ],
    );
  }

  /// 一句提示（SnackBar）。
  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  // ------------------------------------------------------------------ 外观

  /// 「外观」：主题三按钮（浅色 / 深色 / 自定义占位）+ 字号。
  ///
  /// 主题按钮的选中态用网站的 `--grad`（青 #0891b2 → 紫 #7c3aed）+ 光晕；
  /// 未选中态是半透明面板 + 1px 细边。**「自定义」不是一个状态**：它不参与
  /// 选中判断、不写盘，点了只如实说明"还没做"。
  Widget _appearanceSection(BuildContext context, AppSettings settings) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _rowLabel(context.tr('主题'), context.tr('点一下立即生效，重启后保持')),
        const SizedBox(height: 10),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final p in DshPalettes.all)
              _themeButton(
                label: p.label,
                selected: settings.skinId == p.id,
                onTap: () => settings.setSkin(p.id),
              ),
            _themeButton(
              label: AppSettings.customLabel,
              selected: false,
              placeholder: true,
              onTap: () => _showCustomPending(context),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          // 用户要求：这里的表述只说**本 App 自己**的两套皮肤长什么样，
          // 不出现"对齐某网站/参考某处"这种字眼（那是代码注释里的事，
          // 不该出现在用户读的文案里）。
          context.tr(
              '浅色：白底玻璃面板 + 青紫点缀，白天和强光下看得清。深色：同一套强调色的深色面，'
              '面板换成更亮的半透明层，夜里不刺眼。像素：近黑底 + 高饱和的薄荷/洋红/琥珀，'
              '并且**圆角全部变成直角**（不只是换色）。泡泡白：暖白纸底 + 紫罗兰强调，'
              '柔光收得住。泡泡夜：近黑底 + 淡紫霓虹，玻璃面板更透。'),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.6),
        ),
        const SizedBox(height: 4),
        // 把"到底落到哪个键上"如实写出来，等宽字体方便核对
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: context.tr('已落盘：'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 10.5),
              ),
              TextSpan(
                text: 'dsh_theme_skin=${settings.skinId}',
                style: DshFonts.code(color: DshColors.textDim, fontSize: 10.5),
              ),
              TextSpan(
                text: context.tr('　「自定义」是占位：还没做，点了会如实说明，不会把主题切到一个不存在的状态。'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 10.5),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        // 「左右滑动切换页面」开关已在 0.86 整行删除：功能下架了（见 app_shell
        // 里 body 的说明），留一个点了不改变任何事的开关比没有更糟。
        Divider(height: 1, thickness: 1, color: DshColors.line),
        const SizedBox(height: 16),
        // ── 壁纸（用户 2026-10-15 第 5 条：「外观那里建议加上一个壁纸，
        //    用户可以上传壁纸。」）
        //
        //    ⚠️ 为什么必须带「变暗 / 模糊」两个滑块（不是可选装饰）：
        //    卡片是**半透明**的，而正文颜色是跟皮肤定的 —— 用户上传什么图都可能
        //    （白底截图、花底、夜景照片）。不压一层的话"字看不清"是必然结果，
        //    而且会变成"用户自己的错"。这两个滑块就是把对比度交还给用户的出口，
        //    默认值已经压到位（变暗 55% / 模糊 6dp）。
        _rowLabel(context.tr('壁纸'),
            context.tr('从相册选一张铺满整屏；下面两个滑块决定正文还清不清楚')),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            FilledButton.icon(
              onPressed: _pickingWallpaper ? null : () => _pickWallpaper(settings),
              icon: Icon(settings.hasWallpaper
                  ? Icons.image_outlined
                  : Icons.add_photo_alternate_outlined,
                  size: 16),
              label: Text(settings.hasWallpaper
                  ? context.tr('更换壁纸')
                  : context.tr('选择壁纸')),
            ),
            const SizedBox(width: 10),
            if (settings.hasWallpaper)
              TextButton(
                onPressed: () => _clearWallpaper(settings),
                style: TextButton.styleFrom(foregroundColor: DshColors.textDim),
                child: Text(context.tr('不用壁纸')),
              ),
            if (_pickingWallpaper) ...[
              const SizedBox(width: 10),
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 1.6),
              ),
            ],
          ],
        ),
        if (settings.hasWallpaper) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            // 如实说清"存在哪"：图被复制进 App 私有目录，用户删相册里那张不影响。
            context.tr('已使用：{0}', [_wallpaperShortName(settings.wallpaperPath)]),
            style: TextStyle(color: DshColors.textFaint, fontSize: 10.5),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          _sliderRow(
            label: context.tr('变暗'),
            note: context.tr('{0}%', ['${(settings.wallpaperDim * 100).round()}']),
            value: settings.wallpaperDim,
            max: 0.9,
            onChanged: (v) => settings.setWallpaperDim(v),
          ),
          const SizedBox(height: 6),
          _sliderRow(
            label: context.tr('模糊'),
            note: context.tr('{0} dp', ['${settings.wallpaperBlur.round()}']),
            value: settings.wallpaperBlur,
            max: 20,
            onChanged: (v) => settings.setWallpaperBlur(v),
          ),
        ],
        const SizedBox(height: 18),
        Divider(height: 1, thickness: 1, color: DshColors.line),
        const SizedBox(height: 16),
        _rowLabel(context.tr('字号'), context.tr('全局生效，改完立即应用')),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final o in AppSettings.kTextScales)
              _chip(
                label: o.label,
                selected: (settings.textScale - o.scale).abs() < 0.001,
                onTap: () => settings.setTextScale(o.scale),
              ),
          ],
        ),
        const SizedBox(height: 18),
        Divider(height: 1, thickness: 1, color: DshColors.line),
        const SizedBox(height: 16),
        _rowLabel(context.tr('思考过程'),
            context.tr('模型"想"的那一段怎么显示（它的语言由模型决定）')),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in AppSettings.kThinkingModes)
              _chip(
                label: m.label,
                selected: settings.thinkingModeId == m.id,
                onTap: () => settings.setThinkingMode(m.id),
              ),
          ],
        ),
        const SizedBox(height: 8),
        for (final m in AppSettings.kThinkingModes)
          if (settings.thinkingModeId == m.id)
            Text(
              context.tr(m.note),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.5),
            ),
        const SizedBox(height: 6),
        Text(
          // 如实说明：思考的语言**我们管不了**，只有"不显示"能保证看不到英文。
          context.tr('思考用哪种语言是模型自己决定的（国内模型多数用英文思考），'
              '我们只能"请求它用中文"，不能保证 —— 所以想彻底不看到英文思考，'
              '选「不显示」是唯一的硬办法。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.6),
        ),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: context.tr('已落盘：'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 10.5),
              ),
              TextSpan(
                text: 'dsh_thinking_mode=${settings.thinkingModeId}',
                style: DshFonts.code(color: DshColors.textDim, fontSize: 10.5),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Divider(height: 1, thickness: 1, color: DshColors.line),
        const SizedBox(height: 16),
        _rowLabel(context.tr('语言'), context.tr('切界面文案，点一下立即生效、重启后保持')),
        const SizedBox(height: 10),
        // 按钮上写的是**各自的母语名**（中文 / English / 日本語 / 한국어）：
        // 界面已经切成日文时，韩国用户仍能一眼找到「한국어」——
        // 理由写在 i18n/app_language.dart 的文档里。
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final l in AppLanguage.values)
              _chip(
                label: l.nativeName,
                selected: settings.language == l,
                onTap: () => settings.setLanguage(l),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          // 这条边界必须写在用户看得见的地方：切了语言之后电脑端回传的内容
          // 仍是中文，不解释清楚会被当成"没做完"。
          context.tr(
              '切的是 App 自己画的界面：导航、设置、按钮、内置提示。电脑上那台 DSH 回传的内容 —— 会话消息、技能名、专家库、后端报错 —— 是它给的，保持原文，App 不替它决定用什么语言。'),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.6),
        ),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: context.tr('已落盘：'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 10.5),
              ),
              TextSpan(
                text: 'dsh_ui_language=${settings.language.id}',
                style: DshFonts.code(color: DshColors.textDim, fontSize: 10.5),
              ),
              TextSpan(
                text: context.tr('　当前语言：{0}（{1}）',
                    [settings.language.nativeName, settings.language.zhName]),
                style: TextStyle(color: DshColors.textFaint, fontSize: 10.5),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 主题按钮。选中 = 青紫渐变填充 + 光晕；未选中 = 半透明面板 + 细边。
  Widget _themeButton({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool placeholder = false,
  }) {
    final fg = selected
        ? DshColors.onAccent
        : (placeholder ? DshColors.textFaint : DshColors.text);
    return Semantics(
      button: true,
      selected: selected,
      label: placeholder ? context.tr('{0}（占位，还没做）', [label]) : label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
          decoration: BoxDecoration(
            color: selected ? null : DshColors.surfaceHigh,
            gradient: selected ? DshColors.grad : null,
            borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
            border: Border.all(
              color: selected ? Colors.transparent : DshColors.line,
              width: 1,
            ),
            boxShadow: selected ? DshColors.accentShadow : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              color: fg,
              fontSize: 13,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }

  /// 「自定义」是占位：**不做假开关**。点了只如实说明，不改皮肤、不落盘。
  void _showCustomPending(BuildContext context) {
    debugPrint('[dsh-settings-tab] 主题「自定义」是占位、未实现 —— 不切换皮肤');
    // 这条 SnackBar 是**每次点击现造**的（不是常驻组件），所以 const 不会导致
    // 换肤不刷新；文案本身也是常量。
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(AppSettings.customPendingNote)),
      );
  }

  // ------------------------------------------------------------------ 插件

  Widget _pluginsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.extension_outlined,
                size: 16, color: DshColors.textFaint),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                context.tr('安装插件'),
                style: TextStyle(color: DshColors.textDim, fontSize: 13.5),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: DshColors.surfaceHigh,
                borderRadius: BorderRadius.circular(DshMetrics.radius(6)),
                border: Border.all(color: DshColors.divider, width: 0.8),
              ),
              child: Text(
                context.tr('暂未开放'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 11),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          context.tr('插件安装暂未开放：插件可以执行任意代码，要先做完安全校验与回滚机制，做完再放出可点入口。'),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
      ],
    );
  }

  // ------------------------------------------------------------- 文件地址

  /// 「文件地址」：把运行时各处**落盘位置**列全，方便用户自己去文件管理器里找。
  ///
  /// 用户要求把原来的「关于」改名成这个 —— 它原本列的就是路径，改名后语义准确了。
  Widget _locationsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 这些全是**真实路径**，一律走等宽字体族（网站对路径/命令都是等宽排版）
        _kv(context.tr('运行时目录'), widget.runtime.nodeHome, mono: true),
        _kv(context.tr('工作目录'), widget.runtime.filesDir, mono: true),
        _kv(context.tr('会话记录'), '${widget.runtime.nodeHome}/sessions',
            mono: true),
        _kv(context.tr('技能目录'), '${widget.runtime.nodeHome}/skills',
            mono: true),
        _kv(context.tr('附件目录'), '${widget.runtime.filesDir}/attachments',
            mono: true),
        _kv(context.tr('工具脚本'), '${widget.runtime.filesDir}/tools', mono: true),
        _kv(context.tr('模型配置'), widget.runtime.overlayPath, mono: true),
        _kv(context.tr('模型清单'), '${widget.runtime.filesDir}/models.json',
            mono: true),
        const SizedBox(height: 8),
        DshRichText(
          context.tr(
              '以上都在 App 私有目录里，其它应用读不到；长按可以复制。「模型清单」里存的是厂家/模型/轮换池的结构，**不含任何 API Key**（Key 只在系统安全区）。'),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ 关于

  /// 「关于」：求关注文案 + 公众号二维码 + 公众号 ID。
  ///
  /// ⚠️ 下面那段话是用户**原话**，逐字照抄（含 `：）`）—— 不要改写、不要"优化"语气、
  /// 不要补标点。用户改过一次文案，以这里最新的为准。
  /// 跑「通道自检」，把结果给用户看，并支持**一键发给开发者**。
  ///
  /// 「发给开发者」= 先把每一条结论写进**诊断日志**（报告里就有了），
  /// 再生成报告文件并拉起系统分享面板 —— 复用「分享运行日志」同一条链路
  /// （`DiagnosticsLog.writeToFile` + `DshHost.shareFile`），不新造轮子。


  Widget _aboutSection(BuildContext context, AppSettings settings, DshRuntime runtime) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr('做这个主要是下班晚上才有时间做，而且本人公众号一直没有人关注，要求不多：），麻烦大家点个关注就行'),
          style: TextStyle(color: DshColors.text, fontSize: 13.5, height: 1.9),
        ),
        const SizedBox(height: 16),
        // 皮肤是运行时变量：这一处不能 const（const 实例换肤时会被原样复用、颜色不刷新）
        // ignore: prefer_const_constructors
        // ⚠️ 0.75：长按**不再只做"唤起微信扫一扫"**（用户 2026-10-15 第 6 条：
        //    长按后弹出来的是微信自己的「对不起，当前页面无法访问」）。
        //    新的 `WechatQrBlock` 长按出三条动作：复制公众号 ID / 存到相册 /
        //    仍然试一次唤起 —— 并**如实**说每条的结果。它自带下面那行提示。
        Center(child: WechatQrBlock(filesDir: runtime.filesDir)),
        const SizedBox(height: 8),
        Center(
          child: SelectableText(
            context.tr('公众号 ID：paopaocat888'),
            style: TextStyle(
              color: DshColors.accent,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: 18),
        _kv(context.tr('应用名'), context.tr('泡泡猫的Deepseek harness')),
        _kv(context.tr('版本'), kAppVersion),
        const SizedBox(height: 2),
        // ⚠️ **CC BY-SA 4.0 的署名**（用户 2026-10-12 定：「加：在「关于」里写一行
        //    「内容来自第三方社区语料，许可 CC BY-SA 4.0」」）。
        //
        //    为什么必须有：知识库那份语料是 CC BY-SA 4.0，这个许可**要求署名**。
        //    以前界面上只写「许可：CC BY-SA 4.0」—— 那是"声明了许可"但**没署名**，
        //    合规上差一步。
        //
        //    为什么这么写（不点数据源名字）：同一天你的要求是
        //    「把知识库的中文维基百科字样消除，就写知识库三个字就行」——
        //    所以署名只说"第三方社区语料"，**不写具体是哪一份**。这两条不冲突：
        //    该保留的是"署名 + 许可"，该去掉的是"点名数据源"。
        Padding(
          padding: const EdgeInsets.only(bottom: 7),
          child: Text(
            context.tr('知识库内容来自第三方社区语料，依 CC BY-SA 4.0 许可使用。'),
            style: TextStyle(
                color: DshColors.textFaint, fontSize: 11, height: 1.5),
          ),
        ),
        const SizedBox(height: 4),
        Divider(height: 1, thickness: 0.5, color: DshColors.line),
        const SizedBox(height: 12),
        // ── 「检查更新」就在这里（用户 2026-10-15：
        //    「把检查更新并到关于里，放到更新说明的上边」）。
        //
        //    为什么它和「更新说明」应该挨着：一件是**查有没有新版**（并能直接下载安装），
        //    另一件是**看每个版本改了什么** —— 同一件事的两半。以前它是设置页第一块、
        //    离「关于」隔着十几个板块，用户要在两处之间来回滑。
        //
        //    ⚠️ 它原来是 `DshCollapsibleSection`（默认展开）里的一张卡；并进「关于」后
        //    不再单独套卡（「关于」本身就是一张卡），所以这里直接放组件。
        //    链接 `KeepAlive` 的坑与它无关：它自己的 State 只活在本次进程内。
        _UpdateSection(settings: settings, runtime: runtime),
        const SizedBox(height: 14),
        Divider(height: 1, thickness: 0.5, color: DshColors.line),
        const SizedBox(height: 10),
        // 「更新说明」入口（用户原话：关于那一块加个更新说明的按钮，点开能看到各个版本，
        // 点版本号就看到那版改了什么）。点开是**整页**而不是弹层：版本多了弹层会被憋住。
        // 记录本身是写死的文字（`data/changelog.dart`），不联网、不暗示"检查更新"。
        _aboutTile(
          icon: Icons.history,
          title: context.tr('更新说明'),
          note: context.tr('每个版本改了什么（当前 v{0}）', [kAppVersion]),
          onTap: () => _openReleaseNotes(context),
        ),
        const SizedBox(height: 10),
        // 0.89（C3）：用量统计（按模型 / 按天）。
        _aboutTile(
          icon: Icons.show_chart,
          title: context.tr('用量统计'),
          note: context.tr('请求次数与字符数（按模型 / 按天）'),
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => UsagePage(
                  path: '${runtime.nodeHome}/usage.json',
                ),
              ),
            );
          },
        ),
        const SizedBox(height: 10),
        // 「运行日志」入口（用户原话：设置页加个按钮生成日志，方便看运行中哪里出错）。
        // 自包含组件：内含「导出到文件」+「系统分享」两个出口、脱敏说明、以及没有
        // 文件选择器/分享界面时的退路（显示绝对路径 + 一键复制）。日志里 **API Key
        // 一律脱敏**（唯一入口式，见 lib/local/diagnostics_log.dart）。
        //
        // ⚠️ 这里**故意不用 `const`**：const 出来的组件实例在换肤（浅色/深色）时会被
        // Flutter 原样复用、跳过重建，颜色就不会刷新 —— 本项目多处踩过这个坑。
        const SizedBox(height: 12),
        // ignore: prefer_const_constructors
        SendLogButton(),
        const SizedBox(height: 12),
        Text(
          context.tr('基于 DeepSeek Harness 的本地运行时，除模型接口外不依赖任何服务器。'),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
        const SizedBox(height: 12),
        // 第三方组件与许可：**必须放在用户能读到的地方**。
        //
        // 为什么非写不可：App 里随包了一个 ffmpeg（口播/短剧要用），它是
        // **GPLv2+** 的（`--enable-gpl --enable-libx264`，libx264 本身是 GPL）。
        // GPL 要求随二进制给出许可与相应源码的获取方式 —— 藏在仓库的文档里不算，
        // 装机的人要能在 App 里看到。这一段就是那个"能看到的地方"。
        _aboutTile(
          icon: Icons.gavel_outlined,
          title: context.tr('第三方组件与许可'),
          note: context.tr('随包的 ffmpeg 是 GPLv2+（含 libx264）'),
          onTap: () => _showLicenses(context),
        ),
      ],
    );
  }

  /// 「第三方组件与许可」—— 内容与 `docs/第三方许可.md` 一致。
  ///
  /// ⚠️ 加组件就要同步加这里：GPL 类组件不写等于不合规（详情见那个文档）。
  void _showLicenses(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('第三方组件与许可')),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SelectableText(
                context.tr('本 App 随包包含以下第三方组件：\n'
                    '\n'
                    '· ffmpeg 7.1（含 libx264）—— 用于口播/短剧的拼接、转码、混音、加字幕。'
                    '以 GPLv2 或更高版本（GPLv2+）授权，因为启用了 libx264（GPL）。\n'
                    '  许可全文：https://www.gnu.org/licenses/old-licenses/gpl-2.0.html\n'
                    '  相应源码：https://ffmpeg.org/download.html 与 '
                    'https://code.videolan.org/videolan/x264\n'
                    '  本 App 未修改其源码，只做了针对 Android arm64 的编译'
                    '（构建参数随仓库的 install/build-ffmpeg-android.sh 一并提供）。\n'
                    '\n'
                    '· frontend-design 与 discernment-nudge —— 两个随包「技能」'
                    '（写给模型看的流程说明），搬自 Anthropic 官方开源技能库'
                    '（github.com/anthropics/skills），以 Apache-2.0 授权。\n'
                    '  本 App 已修改其文字：翻译成中文，并针对手机端的执行环境改写'
                    '（本机没有 python；原版里"截图回看"这类做不到的步骤已删掉）。\n'
                    '  许可全文随包提供：assets/skills/frontend-design/LICENSE.txt 与 '
                    'assets/skills/discernment-nudge/LICENSE.txt\n'
                    '  许可全文链接：https://www.apache.org/licenses/LICENSE-2.0\n'                    '\n'
                    '· novel-to-game / novel-game-analyze / game-concept / game-world-design / '
                    'game-art-direction / game-build / game-qa（七个随包技能）—— 来自 NovelToGame v0.4.0'
                    '（zenstory.ai 的「有原著依据的小说改编游戏工作流」），以 MIT 授权。\n'
                    '  本 App 只改写了两处：技能简介改写成一行中文、正文开头加署名区块；'
                    '正文与参考文件一字未改。\n'
                    '  许可全文随包提供：assets/skills/novel-to-game/LICENSE.txt\n'                    '\n'
                    '· diagram-design —— 画图表技能（44 种图型，出自包含的 HTML + 内联 SVG），'
                    '来自 diagram-design v2.6（github.com/cathrynlavery/diagram-design），以 MIT 授权。\n'
                    '  本 App 只随包了必需部分（技能正文 + 方法文档 + 五套模板 + 图标）；'
                    '上游的 211 个示例图与 5 个 python 脚本没有随包（原因写在技能正文的署名区块里）。\n'
                    '  许可全文随包提供：assets/skills/diagram-design/LICENSE.txt\n'
                    '\n'
                    '· Android 运行时自带的系统组件（按 Android 系统许可）。\n'
                    '· DeepSeek Harness 及各 dsh-* 子包（按各自许可）。'),
                style: const TextStyle(fontSize: 12, height: 1.6),
              ),
              // ⚠️ 2026-10-13 起，新组件**单独成块**，不再往上面那一大段里追加：
              //    那一整段是**一个 i18n key**（已经翻成三语），往里加一句就得
              //    整段重译；拆开之后每个组件一个 key，改动小、也好核对。
              const SizedBox(height: 12),
              SelectableText(
                context.tr('本机离线配音（2026-10-13 新增，随包）\n'
                    '\n'
                    '· sherpa-onnx 1.13.8 —— 本机离线配音的推理引擎（语音合成）。'
                    '以 Apache-2.0 授权，https://www.apache.org/licenses/LICENSE-2.0\n'
                    '  源码与文档：https://github.com/k2-fsa/sherpa-onnx\n'
                    '  本 App 未修改其源码，直接用官方发布的 arm64 预编译库。\n'
                    '\n'
                    '· onnxruntime —— sherpa-onnx 的推理后端（随包的 libonnxruntime.so）。'
                    '以 MIT 授权，源码：https://github.com/microsoft/onnxruntime\n'
                    '\n'
                    '· seek-bzip 2.0.0 —— 纯 JS 的 bzip2 解压（用来在手机上解模型压缩包，'
                    '因为 Android 既没有 tar 也没有 bzip2）。以 MIT 授权，'
                    '源码**原样**随包提供：assets/toolbox/vendor/seek-bzip/（含 LICENSE）\n'
                    '\n'
                    '· 语音模型 vits-icefall-zh-aishell3 —— **不随包**，由你在 App 里'
                    '按需下载（约 32 MB）。它来自 icefall（Apache-2.0）'
                    '（https://github.com/k2-fsa/icefall），基于 aishell3 数据集训练。'
                    '下载前界面上会写明体积与来源。'),
                style: const TextStyle(fontSize: 12, height: 1.6),
              ),
              const SizedBox(height: 12),
              SelectableText(
                context.tr('免装 Shizuku 的 adb 通道（2026-10-24 新增，随包）\n'
                    '\n'
                    '· libadb-android 3.1.1 —— adb 协议与「无线调试配对」的实现。'
                    '双许可（GPL-3.0 或 Apache-2.0），本 App 按 Apache-2.0 使用。'
                    'https://github.com/MuntashirAkon/libadb-android\n'
                    '\n'
                    '· Conscrypt 2.5.3 —— TLS 实现（无线调试配对用）。Apache-2.0。'
                    'https://github.com/google/conscrypt\n'
                    '\n'
                    '· Bouncy Castle 1.78.1（bcprov / bcpkix）—— adb 认证证书的生成。'
                    'MIT 许可。https://www.bouncycastle.org\n'
                    '\n'
                    '以上组件只用于本 App 自带的「无线调试配对」功能（让用户不装 Shizuku '
                    '也能启动后台引擎），源码均未修改。'),
                style: const TextStyle(fontSize: 12, height: 1.6),
              ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(context.tr('知道了')),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- 小部件工厂

  /// 「关于」里的一个可点条目（图标 + 标题 + 说明 + 右箭头）。
  ///
  /// 玻璃面板 + 1px 细边，和别的控件同一套观感；整行可点，读屏也是一句完整的话。
  Widget _aboutTile({
    required IconData icon,
    required String title,
    required String note,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: '$title：$note',
      // ⚠️ 这里用 container（**不是 excludeSemantics**）：实测在「关于」这张卡里，
      // 加了 excludeSemantics 反而会让这个节点被并进父节点，uiautomator 里
      // 就找不到「更新说明」这一项了（点都点不到）。container 让它稳稳落成独立节点。
      container: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            color: DshColors.surfaceHigh,
            borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
            border: Border.all(color: DshColors.line, width: 1),
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: DshColors.accent),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: DshColors.text,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      note,
                      style: TextStyle(
                        color: DshColors.textFaint,
                        fontSize: 11,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, size: 18, color: DshColors.textDim),
            ],
          ),
        ),
      ),
    );
  }

  /// 打开「更新说明」整页。
  ///
  /// ⚠️ [ReleaseNotesPage] 的 build 里读 `DshColors`，所以这里**不能**写成
  /// `const ReleaseNotesPage()`：const 实例在换肤重建时会被原样复用，皮肤色不刷新
  /// （项目里已有先例，见 `_QrBlock` 调用点）。
  // 打开「本地大模型」整页的方法**已移除**（用户 2026-10-09）：
  // 它现在是底部导航第 2 项那一页的「设置」按钮（见 local_model_home_page.dart）。

  void _openReleaseNotes(BuildContext context) {
    debugPrint('[dsh-settings-tab] 打开「更新说明」（当前版本 $kAppVersion）');
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        // ignore: prefer_const_constructors
        builder: (_) => ReleaseNotesPage(),
      ),
    );
  }

  Widget _rowLabel(String title, String note) => Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            title,
            style: TextStyle(
              color: DshColors.text,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              note,
              style: TextStyle(color: DshColors.textFaint, fontSize: 11),
            ),
          ),
        ],
      );

  /// 小胶囊（字号档位、服务商）。**选中态用网站的 `--grad` 青→紫渐变** ——
  /// 这是"当前项"的统一表达（与主题按钮、底部导航选中项同一套）。
  Widget _chip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? null : DshColors.surfaceHigh,
            gradient: selected ? DshColors.grad : null,
            borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
            border: Border.all(
              color: selected ? Colors.transparent : DshColors.line,
              width: 1,
            ),
            boxShadow: selected ? DshColors.accentShadow : null,
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? DshColors.onAccent : DshColors.textDim,
              fontSize: 12.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  /// 一行「键 : 值」。**路径 / route / model id / 命令类文本传 [mono] = true**，
  /// 走等宽字体族 [DshFonts.code]（网站对代码、路径、命令都是等宽排版）。
  Widget _kv(String key, String value, {bool mono = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 78,
              child: Text(
                key,
                style: TextStyle(color: DshColors.textFaint, fontSize: 12),
              ),
            ),
            Expanded(
              child: SelectableText(
                value,
                style: mono
                    ? DshFonts.code(
                        color: DshColors.textDim,
                        fontSize: 11.5,
                        height: 1.45,
                      )
                    : TextStyle(
                        color: DshColors.textDim, fontSize: 12, height: 1.4),
              ),
            ),
          ],
        ),
      );
}

/// 公众号二维码。
///
/// ⚠️ **必须衬在白底上**：App 是深色的，而二维码在深底上对比度不够，
/// 很多扫码器读不出来（尤其中间还带公众号头像的那种）。
///
/// 图片放在 `assets/images/wechat_qr.png`（`pubspec.yaml` 已登记整个
/// `assets/images/` 目录，所以放进去重新构建即可，不用改配置）。
/// 没放图时**如实显示占位文字**，不画一个假二维码骗人。
/// 「手机权限」分区（用户意见⑦）。
///
/// 做成独立的 StatefulWidget：设置页本身是 StatelessWidget，而权限状态要异步读、
/// 申请完还要刷新 —— 把状态关在这一个小部件里，不用把整页改成有状态。
///
/// 三档如实表达，**不承诺做不到的事**：
///   ① 当前状态（逐项显示系统给了没有）；
///   ② 「申请常用权限」—— 麦克风 / 定位 / 相册 / 通知，弹真正的系统授权框；
///   ③ 特殊权限 —— 必须去系统页面**手动**打开，应用无法自行授予，
///      Android 也没有「一键全开」的 API。
///
/// ⚠️ 这一段只讲 **Android 系统权限**，与最下面那行「DSH 沙箱模式」是两件事：
/// 后者决定 Agent 能用哪些工具，跟手机给不给权限无关。
class _PermissionsSection extends StatefulWidget {
  const _PermissionsSection({required this.settings, required this.filesDir});

  /// 用来读写「允许打开的应用」白名单（只有用户能放行，模型无权）。
  final AppSettings settings;

  /// 本地语音识别模型的判定与存放目录（0.88）。
  final String filesDir;

  @override
  State<_PermissionsSection> createState() => _PermissionsSectionState();
}

class _PermissionsSectionState extends State<_PermissionsSection> {
  /// 权限键 → 中文名。**必须与 MainActivity.permissionGroups() 的键保持一致**。
  static Map<String, String> get _names => {
        'microphone': tr('麦克风'),
        'location': tr('定位'),
        'photos': tr('相册'),
        'notifications': tr('通知'),
        'calendar': tr('日历'),
      };

  static Map<String, String> get _stateText => {
        'granted': tr('已允许'),
        'denied': tr('未允许（还能再申请）'),
        'permanently-denied': tr('已拒绝 · 只能去系统设置里开'),
        'not-declared': tr('这个 Android 版本不需要'),
      };

  Map<String, String>? _status;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    try {
      final r = await DshHost.permissionStatus();
      if (!mounted) return;
      setState(() {
        _status = r;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '$e');
    }
  }

  Future<void> _request() async {
    if (_busy) return;
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final after = await DshHost.requestPermissions(_names.keys.toList());
      if (!mounted) return;
      setState(() => _status = after);
      final missing = <String>[];
      for (final k in _names.keys) {
        if ((after[k] ?? '') != 'granted' &&
            (after[k] ?? '') != 'not-declared') {
          missing.add(_names[k] ?? k);
        }
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(missing.isEmpty
              ? context.tr('该给的都给了')
              : context.tr('还没允许：{0}', [missing.join('、')])),
        ),
      );
    } catch (e) {
      messenger
          .showSnackBar(SnackBar(content: Text(context.tr('申请失败：{0}', [e]))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 开关「后台运行」：先存设置，再立刻启停前台服务。
  ///
  /// 为什么不只存设置：用户点这个开关**期望马上生效**（通知栏立刻出现/消失）。
  /// 等到下次启动才生效会让人以为没成功。
  Future<void> _toggleBackground(bool v) async {
    await widget.settings.setBackgroundKeepAlive(v);
    // 电脑访问开着时，保活归它管（通知显示「电脑正在访问」），这里不去抢。
    if (!PortForwarder.instance.running) {
      if (v) {
        await WebBridge.start('DSH 在后台保持运行',
            mode: WebBridge.modeKeepAlive);
      } else {
        await WebBridge.stop();
      }
    }
    if (!mounted) return;
    setState(() {});
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(v
            ? context.tr('后台运行已开启（通知栏那条「后台运行中」是 Android 的要求，撤不掉）')
            : context.tr('后台运行已关闭，通知栏那条也撤掉了')),
      ));
  }

  Future<void> _openAppSettings() async {
    final messenger = ScaffoldMessenger.of(context);
    final ok = await DshHost.openAppSettings();
    if (!ok) {
      messenger.showSnackBar(SnackBar(content: Text(tr('没能打开系统设置页'))));
    }
  }

  /// 跳系统的「特殊权限」页。
  ///
  /// ⚠️ 失败时**必须给手动路径**（2026-10-11 用户第 7 条）：原来只弹一句
  /// "没这个页面 / 打开失败"，用户拿着这句话在手机里**无处可去** —— 而国产 ROM
  /// 恰恰最爱改名、藏入口、甚至整页删掉（`unsupported` 就是这么来的）。
  Future<void> _openSpecial(String which, String label, String path) async {
    final messenger = ScaffoldMessenger.of(context);
    final r = await DshHost.openSpecialSettings(which);
    if (r == 'opened') return;
    messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 10),
        content: Text(
          r == 'unsupported'
              ? tr('这台手机（或这个 Android 版本）里没有「{0}」的设置页 —— 国产 ROM 常把入口改名、藏起来或整个删掉。'
                  '手动找：{1}', <Object?>[label, path])
              : tr('没能打开「{0}」的设置页。手动找：{1}', <Object?>[label, path]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final st = _status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr(
              '只列本 App 真正会用到的那几项。点「申请」才会弹系统授权框 —— Android 不允许应用给自己开权限，也没有「一键全开」这种接口。'),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.45),
        ),
        const SizedBox(height: 10),
        if (_error != null)
          Text(
            context.tr('读取权限失败：{0}', [_error]),
            style: TextStyle(color: DshColors.err, fontSize: 11.5),
          )
        else if (st == null)
          Text(
            context.tr('正在读取系统权限…'),
            style: TextStyle(color: DshColors.textFaint, fontSize: 11.5),
          )
        else
          for (final k in _names.keys)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _names[k]!,
                      style: TextStyle(color: DshColors.text, fontSize: 12.5),
                    ),
                  ),
                  Text(
                    _stateText[st[k]] ?? (st[k] ?? context.tr('未知')),
                    style: TextStyle(
                      color: st[k] == 'granted'
                          ? DshColors.accent
                          : DshColors.textFaint,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _btn(context.tr('申请常用权限'), _request),
            _btn(context.tr('去系统设置'), _openAppSettings),
          ],
        ),
        const SizedBox(height: 14),
        // ── 「后台运行」（2026-11-02 用户要求，默认开）──────────────────────
        //
        // 为什么放在「手机权限」而原来在「移动桌面平台」里：后台运行本质是
        // **一组系统设置**（电池优化 + 厂商省电开关 + 常驻前台服务），和权限是
        // 同一类东西；而"电脑访问"只是其中一个**使用者**，不是它的归属。
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.tr('后台运行'),
                      style:
                          TextStyle(color: DshColors.text, fontSize: 12.5)),
                  const SizedBox(height: 2),
                  Text(
                    context.tr('让 App 切后台/熄屏后不被系统回收 —— 会话能继续跑、'
                        '定时任务能按时触发。默认开。'),
                    style: TextStyle(
                        color: DshColors.textFaint,
                        fontSize: 10.5,
                        height: 1.45),
                  ),
                ],
              ),
            ),
            Switch(
              value: widget.settings.backgroundKeepAlive,
              onChanged: _toggleBackground,
            ),
          ],
        ),
        const SizedBox(height: 6),
        // Android 的硬约束必须说破，否则"为什么通知栏一直有条通知"会变成投诉。
        Text(
          context.tr('⚠️ Android 规定：前台服务必须挂一条通知。所以这项开着时，'
              '通知栏会有一条常驻的「后台运行中」——它不响不振动（低优先级），'
              '但撤不掉。关掉这个开关，那条通知才会消失。'),
          style: TextStyle(
              color: DshColors.textFaint, fontSize: 10.5, height: 1.45),
        ),
        const SizedBox(height: 12),
        Text(
          context.tr('特殊权限（必须去系统页面手动打开，应用无法自行授予）'),
          style: TextStyle(color: DshColors.text, fontSize: 12),
        ),
        const SizedBox(height: 6),
        // 2026-10-11 用户第 7 条：「特殊权限这里有几个选项打开以后是无法点选的，
        // 这些权限到底是干嘛的」——所以这里从"一排只有名字的按钮"改成
        // **每项都写清用途 + 手动路径**的列表（原来连"这是干什么的"都没有）。
        Text(
          context.tr('这 5 项不是普通权限：Android 不允许应用自己开，也没有「应用内开关」—— '
              '只能在系统的「特殊应用权限」页里拨。下面写清每一项是干嘛的。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.45),
        ),
        const SizedBox(height: 8),
        for (final p in _specialPerms) _specialPermRow(p),
        Text(
          context.tr('⚠️ 本页不显示这 5 项的实时状态：Android 只在系统页面里读 / 改它们'
              '（要在这里显示，得再加一个原生查询接口，这一版没做）。是否已开启，'
              '以系统页面里的开关为准。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 10.5, height: 1.45),
        ),
        const SizedBox(height: 14),
        // ⚠️ 这里原来有「允许打开的应用」白名单 + 「选择允许的应用」按钮。
        // 2026-10-10 用户要求**取消「打开应用」功能**，整条链路已删除
        // （设备通道 device_bridge、工具箱脚本 open-app.mjs、随包技能
        //   open-phone-app、原生 listLaunchableApps/openApp、以及这里的白名单）。
        // 要恢复：从 git 历史里找 `feat: 打开本机应用` 那一批。
        _SpeechCheck(filesDir: widget.filesDir),
        const SizedBox(height: 12),
        Text(
          context.tr(
              'DSH 沙箱模式：danger-full-access —— 这是「Agent 能用哪些工具」的开关，与上面这些手机权限是两码事（Android 内核没有 landlock，这一项在手机上下调不了）。'),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.45),
        ),
      ],
    );
  }

  /// 5 项特殊权限：**中文原文就是 i18n 的 key**（要让扫描器看见，见 [_i18nAnchors]）。
  ///
  /// 字段：
  ///   * `which` —— 与 `MainActivity.openSpecialSettingsPage` 的键**逐字一致**；
  ///   * `name`  —— 界面上的名字（也是失败提示里的称呼）；
  ///   * `use`   —— **一句人话用途**（用户第 7 条问的正是"这些权限到底是干嘛的"）；
  ///   * `path`  —— 系统里的**手动路径**：系统页打不开时唯一的出路，国产 ROM 尤其需要。
  ///
  /// ⚠️ 这里的字符串渲染用的是普通 `Text`（不是 DshRichText），所以**不要**写
  /// `**加粗**` 或反引号 —— 那会原样显示出来。
  static const List<({String which, String name, String use, String path})>
      _specialPerms = <({String which, String name, String use, String path})>[
    (
      which: 'all-files',
      name: '全部文件访问',
      use: '让 App 能读写手机里任意目录的文件（不只是自己那一份）。'
          '不开也能用：会话与工具会在自己的私有目录、以及你手动选给它的范围内活动。',
      path: '设置 → 应用 → 特殊应用权限 → 所有文件访问权限'
          '（Android 11 及以上；部分手机在「应用管理 → 本应用 → 权限 → 文件和媒体」里）',
    ),
    (
      which: 'overlay',
      name: '悬浮窗',
      use: '允许 App 在别的应用上面显示小窗 —— 语音输入与「取图后回到本页」的提示会用到。'
          '不给也能用，只是这类提示可能被系统挡住。',
      path: '设置 → 应用 → 特殊应用权限 → 显示在其他应用上层',
    ),
    (
      which: 'write-settings',
      name: '修改系统设置',
      use: '改系统级设置（例如屏幕亮度、自动锁屏时间）时需要。'
          '日常聊天、生图、生视频、短剧都不用它。',
      path: '设置 → 应用 → 特殊应用权限 → 修改系统设置',
    ),
    (
      which: 'usage-access',
      name: '使用情况访问',
      use: '查看「哪个应用在用、用了多久」的能力。'
          '⚠️ 这一项没有「只看本应用」的页面：打开后是一份应用列表，'
          '要自己在里面找到本应用再允许。',
      path: '设置 → 应用 → 特殊应用权限 → 使用情况访问权限'
          '（部分手机叫「有权查看使用情况的应用」）',
    ),
    (
      which: 'install-packages',
      name: '安装未知应用',
      use: '让 App 能安装 APK（例如以后把新版本安装包交给它来升级）。'
          '每次安装系统还会再问你一次。',
      path: '设置 → 应用 → 特殊应用权限 → 安装未知应用 → 本应用 → 允许',
    ),
  ];

  /// ⚠️ **i18n 扫描器的锚点**（不要删）。
  ///
  /// [_specialPerms] 里的名字/用途/路径是以**数据**形式写在上面的，而扫描器只收集
  /// 源码里字面量形式的 `tr('…')` —— 数据里的字符串它看不见，于是切到英/日/韩时
  /// 这一段还是中文。界面上真正取用的是 `context.tr(p.name / p.use / p.path)`，
  /// 这个函数只负责"让扫描器看得到"。**新增一项时这里也要加三行。**
  // ignore: unused_element
  void _i18nAnchors() {
    tr('全部文件访问');
    tr('悬浮窗');
    tr('修改系统设置');
    tr('使用情况访问');
    tr('安装未知应用');
    tr('让 App 能读写手机里任意目录的文件（不只是自己那一份）。'
        '不开也能用：会话与工具会在自己的私有目录、以及你手动选给它的范围内活动。');
    tr('允许 App 在别的应用上面显示小窗 —— 语音输入与「取图后回到本页」的提示会用到。'
        '不给也能用，只是这类提示可能被系统挡住。');
    tr('改系统级设置（例如屏幕亮度、自动锁屏时间）时需要。'
        '日常聊天、生图、生视频、短剧都不用它。');
    tr('查看「哪个应用在用、用了多久」的能力。'
        '⚠️ 这一项没有「只看本应用」的页面：打开后是一份应用列表，'
        '要自己在里面找到本应用再允许。');
    tr('让 App 能安装 APK（例如以后把新版本安装包交给它来升级）。'
        '每次安装系统还会再问你一次。');
    tr('设置 → 应用 → 特殊应用权限 → 所有文件访问权限'
        '（Android 11 及以上；部分手机在「应用管理 → 本应用 → 权限 → 文件和媒体」里）');
    tr('设置 → 应用 → 特殊应用权限 → 显示在其他应用上层');
    tr('设置 → 应用 → 特殊应用权限 → 修改系统设置');
    tr('设置 → 应用 → 特殊应用权限 → 使用情况访问权限'
        '（部分手机叫「有权查看使用情况的应用」）');
    tr('设置 → 应用 → 特殊应用权限 → 安装未知应用 → 本应用 → 允许');
  }

  /// 一项特殊权限：名称 + 「去设置」 + 一句用途 + 手动路径。
  Widget _specialPermRow(
      ({String which, String name, String use, String path}) p) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(context.tr(p.name),
                    style: TextStyle(
                        color: DshColors.text,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600)),
              ),
              OutlinedButton(
                onPressed: _busy
                    ? null
                    : () => _openSpecial(
                        p.which, context.tr(p.name), context.tr(p.path)),
                child: Text(context.tr('去设置'),
                    style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
          Text(context.tr(p.use),
              style: TextStyle(
                  color: DshColors.textDim, fontSize: 11.5, height: 1.45)),
          const SizedBox(height: 3),
          Text(
            context.tr('找不到入口时手动找：{0}',
                <Object?>[context.tr(p.path)]),
            style: TextStyle(
                color: DshColors.textFaint, fontSize: 10.5, height: 1.4),
          ),
        ],
      ),
    );
  }

  Widget _btn(String label, VoidCallback onTap) => Semantics(
        button: true,
        label: label,
        child: OutlinedButton(
          onPressed: _busy ? null : onTap,
          child: Text(label, style: const TextStyle(fontSize: 12)),
        ),
      );
}

// 可折叠板块与板块标题已提到共享组件 `widgets/dsh_panel.dart`：
// 「本地大模型」页要用同一套观感，复制一份会慢慢跑偏。

class _SpeechCheck extends StatefulWidget {
  const _SpeechCheck({required this.filesDir});

  /// 用来判断本地 ASR 模型装没装、以及下载目录（0.88）。
  final String filesDir;

  @override
  State<_SpeechCheck> createState() => _SpeechCheckState();
}

class _SpeechCheckState extends State<_SpeechCheck> {
  Map<String, Object?>? _info;

  @override
  void initState() {
    super.initState();
    _run();
  }

  /// 语音模型管理（0.88）：下载 / 删除本地识别模型。
  ///
  /// 为什么放在设置里也有一份：点麦克风时的弹层是"用的时候才问"，
  /// 用户想在装之前先下好、或者想删掉省空间，都得有个地方。
  Future<void> _manageModel() async {
    final spec = kParaformerZhSmall;
    final installed = AsrEngine.instance.isInstalled(spec, widget.filesDir);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('语音识别模型')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(spec.label,
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            _kv(ctx, ctx.tr('体积'), spec.sizeLabel),
            _kv(ctx, ctx.tr('状态'),
                installed ? ctx.tr('已下载（离线可用）') : ctx.tr('未下载')),
            const SizedBox(height: 8),
            Text(
              ctx.tr('模型只在本地跑，录音不会上传到任何服务器。'),
              style: const TextStyle(fontSize: 11.5),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(ctx.tr('关闭'))),
          if (installed)
            TextButton(
              onPressed: () {
                AsrEngine.instance.removeModel(spec, widget.filesDir);
                Navigator.of(ctx).pop();
                setState(() {});
              },
              child: Text(ctx.tr('删除模型'), style: TextStyle(color: DshColors.err)),
            )
          else
            FilledButton(
              onPressed: () async {
                Navigator.of(ctx).pop();
                await _downloadModel(spec);
              },
              child: Text(ctx.tr('下载 {0}', [spec.sizeLabel])),
            ),
        ],
      ),
    );
  }

  Widget _kv(BuildContext ctx, String k, String v) => Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Row(children: [
          SizedBox(
              width: 56,
              child: Text(k,
                  style: TextStyle(fontSize: 12, color: DshColors.textDim))),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 12))),
        ]),
      );

  /// 带进度的下载（与对话页那套同一份引擎实现，只是入口不同）。
  Future<void> _downloadModel(AsrModelSpec spec) async {
    final progress = ValueNotifier<double>(0);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('正在下载语音模型')),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (_, v, __) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LinearProgressIndicator(value: v),
              const SizedBox(height: 8),
              Text('${(v * 100).toStringAsFixed(0)}% · ${spec.sizeLabel}',
                  style: const TextStyle(fontSize: 12)),
            ],
          ),
        ),
      ),
    );
    final ok = await AsrEngine.instance
        .download(spec, widget.filesDir, onProgress: (p) => progress.value = p);
    if (mounted && Navigator.of(context).canPop()) Navigator.of(context).pop();
    progress.dispose();
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? context.tr('语音模型已就绪（离线可用）')
            : context.tr('模型下载失败：{0}',
                [AsrEngine.instance.lastError ?? ''])),
        duration: const Duration(seconds: 6)));
  }

  Future<void> _run() async {
    try {
      final r = await DshHost.speechSupport();
      if (mounted) setState(() => _info = r);
    } catch (e) {
      if (mounted) setState(() => _info = <String, Object?>{'error': '$e'});
    }
  }

  @override
  Widget build(BuildContext context) {
    final i = _info;
    final onDevice = i?['onDeviceAvailable'] == true;
    final available = i?['recognitionAvailable'] == true;
    final handlers = i?['intentHandlers'];
    final handlerCount = handlers is int ? handlers : -1;

    // 0.88：语音输入改走**本地离线模型**（系统识别服务对第三方 App 不可用，
    // 见 local/asr_engine.dart 头注释）。所以这里先报本地模型的真实状态，
    // 系统能力只作为补充说明。
    final installed = AsrEngine.instance.isInstalled(kParaformerZhSmall, widget.filesDir);
    final (verdict, color) = installed
        ? (context.tr('可用 · 本地离线模型（已下载）'), DshColors.ok)
        : (
            onDevice || available || handlerCount > 0
                ? context.tr('需下载本地模型（系统服务对本应用不可用）')
                : context.tr('需下载本地模型'),
            DshColors.textDim
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              context.tr('语音输入'),
              style: TextStyle(color: DshColors.text, fontSize: 12.5),
            ),
            const Spacer(),
            Text(verdict, style: TextStyle(color: color, fontSize: 11)),
            const SizedBox(width: 6),
            // ⚠️ 原来是一个裸 InkWell + 15px 图标：**没有 tooltip、没有语义标签**，
            // 读屏用户听到的是"按钮"而不知道它是干什么的，触控目标也只有 15dp
            // （远低于 48dp 的建议值）—— 审计 P1-4。现在补 tooltip（自带语义）+
            // 撑到 44dp 的触控区（图标本身仍 15dp，视觉不变）。
            Tooltip(
              message: context.tr('语音模型管理'),
              child: InkWell(
                onTap: _manageModel,
                borderRadius: BorderRadius.circular(DshMetrics.radius(8)),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Icon(Icons.settings_voice_outlined,
                      size: 18,
                      color: installed ? DshColors.accent : DshColors.textDim),
                ),
              ),
            ),
          ],
        ),
        if (i != null && i['error'] == null) ...[
          const SizedBox(height: 4),
          Text(
            context.tr('系统识别={0} · 设备端离线={1} · 可处理识别的应用数={2} · 语言={3}{4}', [
              available ? context.tr('有') : context.tr('无'),
              onDevice ? context.tr('有') : context.tr('无'),
              handlerCount,
              i['language'] ?? '-',
              i['sdkInt'] != null ? ' · Android ${i['sdkInt']}' : ''
            ]),
            style: TextStyle(
                color: DshColors.textFaint, fontSize: 10.5, height: 1.4),
          ),
          if (!onDevice && !available && handlerCount <= 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                context.tr(
                    '系统里没有任何语音识别服务，App 无论怎么写都用不了语音 —— 需要去应用商店装一个（例如各家的语音助手），或改用文字输入。'),
                style: TextStyle(
                    color: DshColors.err, fontSize: 10.5, height: 1.4),
              ),
            ),
        ],
      ],
    );
  }
}

/// 把译文模板里的 `{0}` 换成实际值（与其它页面同一套规则）。
/// 两个占位符的填充（`{0}` = 测了几个，`{1}` = 几个可用）。
String _fill2(String template, String a, String b) =>
    template.replaceAll('{0}', a).replaceAll('{1}', b);

/// 「免费模型（无需 Key）」的设置块。
///
/// ## 这个界面的首要任务是**别让人误会**
///
/// 它提供的是一条**把请求伪装成官方 CLI** 去用 OpenCode 匿名免费额度的通道。
/// 所以界面上必须做到三件事（缺一件就是误导）：
///   1. **默认关闭**，且说清"打开后会发生什么"；
///   2. **如实标注风险**：随时可能失效、不承诺稳定性；同时**必须写明它不用写 Key**
///      —— 这条通道本来就是匿名的，催用户"去配一个自己的 Key"与它的事实不符
///      （2026-10-11 用户纠正："这个项目的特点就是不用写key"）；
///   3. **显示真实状态**（代理在不在跑、拿到几个模型、上次什么错），
///      而不是一个"已开启"的空壳。
/// 「子智能体」= 会话内部的委派（用户 2026-10-15 要的第 2 项）。
///
/// ## 它是什么（界面上的第一段话就要说清）
///
/// 主 agent 可以把一块子任务**交给另一个 agent 实例**去做：那个实例有**自己的上下文
/// 窗口**，干完只把结论回传 —— 于是主会话不被中间过程撑爆（省 token）、可以并行、
/// 也更容易"换个角色重做一遍"。
///
/// ## App 这边做了什么
///
/// 运行时里**本来就带着它**（`dsh-tool-subagent` / `-fork` / `-control` 挂在
/// 这个 profile 的基础组合里），所以这里的开关不是"装一个功能"，而是
/// **在 overlay 里按 id 改钉**（见 `data/session_capabilities.dart`）：
///   * 关掉 → 那几行 `disabled: true`；
///   * 指定模型 → 覆盖 `tool-subagent` 的 `config.agentOptions`。
///
/// ⚠️ 两点必须如实说：① 它**只在下一个会话进程**生效（overlay 在进程启动时读一次）；
/// ② 多一层子 agent = **多一份 token 与时间**，用免费那条 20B 通道时尤其明显。
class _SubagentBlock extends StatefulWidget {
  const _SubagentBlock({
    required this.runtime,
    required this.settings,
    required this.onModelChanged,
  });

  final DshRuntime runtime;
  final AppSettings settings;
  final Future<void> Function() onModelChanged;

  @override
  State<_SubagentBlock> createState() => _SubagentBlockState();
}

class _SubagentBlockState extends State<_SubagentBlock> {
  bool _busy = false;
  List<String> _routes = const <String>[];

  @override
  void initState() {
    super.initState();
    _loadRoutes();
  }

  /// 可选的"子会话用哪个模型"：就是用户已经配好的那些 route。
  void _loadRoutes() {
    try {
      final cfg = ConfiguredModels.readConfig(widget.runtime.filesDir);
      final out = <String>[
        for (final p in cfg.providers)
          for (final m in cfg.models)
            if (m.provider == p.id) '${p.id}/${m.id}',
      ];
      if (mounted) setState(() => _routes = out);
    } catch (e) {
      debugPrint('[dsh-subagent] 读模型清单失败：$e');
    }
  }

  Future<void> _toast(String msg) async {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _apply({bool? enabled, String? route}) async {
    setState(() => _busy = true);
    final msg = context.tr('已保存 —— **开一个新会话**才会带上这个设置。');
    if (enabled != null) await widget.settings.setSubagentEnabled(enabled);
    if (route != null) await widget.settings.setSubagentRoute(route);
    // 重写 overlay（壳层提供），否则下一次会话还是旧组合。
    try {
      await widget.onModelChanged();
    } catch (e) {
      debugPrint('[dsh-subagent] 重写 overlay 失败：$e');
    }
    if (!mounted) return;
    setState(() => _busy = false);
    await _toast(msg);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.settings.subagentEnabled;
    final current = widget.settings.subagentRoute ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DshRichText(
          context.tr('打开后，**会话里的 AI 可以"分人做事"**：把一块子任务交给另一个 '
              'agent 实例（**它有自己的上下文窗口**），干完只把结论拿回来 —— '
              '主会话因此不会被中间过程撑爆，也能并行推进几件事。'),
          style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 8),
        Text(
          context.tr('⚠️ 两点如实说明：\n'
              '· 多一层子 agent = **多一份 token 与时间**（子会话也要跑模型），'
              '用免费那条小模型通道时尤其明显。\n'
              '· 改完**只在下一个会话生效**（会话进程启动时才读这份配置）。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(context.tr('让会话能用子智能体'),
                  style: const TextStyle(fontSize: 13)),
            ),
            Switch(
              value: enabled,
              onChanged: _busy
                  ? null
                  : (v) => _apply(enabled: v),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(context.tr('子会话用哪个模型'),
            style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 2),
        DropdownButtonFormField<String>(
          initialValue: current.isEmpty ? '' : current,
          isDense: true,
          decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
          style: const TextStyle(fontSize: 12),
          items: <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(
              value: '',
              child: Text(context.tr('跟随当前会话（推荐）'),
                  style: const TextStyle(fontSize: 12)),
            ),
            for (final r in _routes)
              DropdownMenuItem<String>(
                value: r,
                child: Text(r, style: const TextStyle(fontSize: 12)),
              ),
          ],
          onChanged: _busy ? null : (v) => _apply(route: v ?? ''),
        ),
        Text(
          context.tr('只有需要一个"更便宜/更小的模型去干粗活"时才需要改它；'
              '默认跟随当前会话。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 10.5, height: 1.4),
        ),
      ],
    );
  }
}

/// 「会话联网搜索」= **AnySearch**（2026-10-15，用户选定 B 方案）。
///
/// 它给会话里的 agent 挂一个 **Streamable HTTP 的 MCP 服务器**
/// （`https://api.anysearch.com/mcp`），模型于是有了联网搜索工具。为什么这么接
/// 见 `data/anysearch.dart` 的类注释（一句话：ACP 本来就有 `mcpServers` 字段，
/// 不用起子进程，也就没有 Android 那套"不能执行文件"的麻烦）。
///
/// 界面上必须如实讲清三件事：
///   ① **不填 Key 也能搜**（匿名层，限流低）；填了邮箱注册来的 Key 配额更高；
///   ② 搜索是发到 **api.anysearch.com** 的（不是在本机算出来的）；
///   ③ 它**在建会话那一刻**才挂上去 —— 改了要**开新会话**才生效。
class _AnysearchBlock extends StatefulWidget {
  const _AnysearchBlock({required this.settings});

  final AppSettings settings;

  @override
  State<_AnysearchBlock> createState() => _AnysearchBlockState();
}

class _AnysearchBlockState extends State<_AnysearchBlock> {
  final TextEditingController _key = TextEditingController();
  bool _hasKey = false;
  bool _busy = false;
  bool _obscure = true;
  String? _notice;

  @override
  void initState() {
    super.initState();
    unawaited(_loadKey());
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _loadKey() async {
    String? k;
    try {
      k = await ProviderKeys.read(AnySearch.keyStorageId);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _hasKey = (k ?? '').trim().isNotEmpty;
      // 不把已存的 Key 回填到输入框（安全区里的值没必要再显示一次）——
      // 留空 = "不改动它"，这是模型页那边一直用的口径。
      _key.clear();
    });
  }

  Future<void> _saveKey() async {
    final v = _key.text.trim();
    if (v.isEmpty) {
      setState(() => _notice = context.tr('先粘贴 Key 再保存（留空不会改动已存的 Key）。'));
      return;
    }
    setState(() => _busy = true);
    try {
      await ProviderKeys.write(AnySearch.keyStorageId, v);
      if (!mounted) return;
      setState(() {
        _hasKey = true;
        _key.clear();
        _notice = context.tr('已保存。**开一个新会话**它就会带上（老的会话不变）。');
      });
    } catch (e) {
      if (mounted) setState(() => _notice = context.tr('保存失败：{0}', <Object?>['$e']));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted && _notice != null) await _toast(_notice!);
  }

  Future<void> _clearKey() async {
    setState(() => _busy = true);
    try {
      await ProviderKeys.delete(AnySearch.keyStorageId);
      if (!mounted) return;
      setState(() {
        _hasKey = false;
        _key.clear();
        _notice = context.tr('已清除 Key —— 之后按**匿名**用（还能搜，只是限流低）。');
      });
    } catch (e) {
      if (mounted) setState(() => _notice = context.tr('清除失败：{0}', <Object?>['$e']));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted && _notice != null) await _toast(_notice!);
  }

  Future<void> _test() async {
    setState(() => _busy = true);
    String? k;
    try {
      k = await ProviderKeys.read(AnySearch.keyStorageId);
    } catch (_) {}
    final r = await AnySearch.testConnection(apiKey: k);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _notice = r.ok
          ? context.tr('通了：搜到 {0} 条结果（{1}）。', <Object?>[
              r.results,
              (k ?? '').trim().isEmpty ? context.tr('匿名') : context.tr('带 Key'),
            ])
          : context.tr('没通：{0}', <Object?>[r.error ?? '']);
    });
    if (_notice != null) await _toast(_notice!);
  }

  Future<void> _toast(String msg) async {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.settings.anysearchEnabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DshRichText(
          context.tr('打开后，**会话里的 AI 会自己去查资料**（用户 2026-10-15 选定的方案 B）：'
              'App 在建会话时给运行时挂一个 `AnySearch` 的 MCP 服务器，'
              '模型于是能搜网页、并把来源链接写进回答。\n\n'
              '**不用填 Key 也能搜** —— 匿名层就能用（只是限流低）；'
              '想要更稳的额度，可以用邮箱在 [anysearch.com](https://anysearch.com) '
              '换一把免费 Key（可选，填在下面）。'),
          style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 8),
        Text(
          context.tr('⚠️ 三点如实说明：\n'
              '· 搜索请求会发到 **api.anysearch.com**（这是联网功能，不是本机算的）。\n'
              '· 它**在建会话那一刻**挂上去 —— 改完之后要**开一个新会话**才生效，老会话不变。\n'
              '· 匿名层限流较低：搜得太频繁会被限，等一会儿或填一把 Key。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(context.tr('让会话能联网搜索'),
                  style: const TextStyle(fontSize: 13)),
            ),
            Switch(
              value: enabled,
              onChanged: _busy
                  ? null
                  : (v) async {
                      // ⚠️ 先把文案算出来再 await：跨 await 用 context 会被 lint 挡
                      //    （项目里一直按这个口径写）。
                      final msg = v
                          ? context.tr('已开启 —— 开一个新会话就会带上搜索工具。')
                          : context.tr('已关闭 —— 新会话不再带搜索工具（老会话不变）。');
                      await widget.settings.setAnysearchEnabled(v);
                      if (!mounted) return;
                      await _toast(msg);
                    },
            ),
          ],
        ),
        Text(
          enabled
              ? context.tr('已开启（新会话里会出现联网搜索工具）')
              : context.tr('已关闭'),
          style: TextStyle(
              color: enabled ? DshColors.textFaint : DshColors.textFaint,
              fontSize: 11),
        ),
        const SizedBox(height: 8),
        Text(context.tr('AnySearch Key（可选）'),
            style: const TextStyle(fontSize: 12)),
        Text(
          context.tr(_hasKey ? '已存了一把（留空不改动它）' : '还没填 —— 现在按**匿名**用，也能搜。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.4),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: _key,
          obscureText: _obscure,
          enabled: !_busy,
          style: const TextStyle(fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
            hintText: context.tr('as_sk_…（留空 = 按匿名用）'),
            hintStyle: TextStyle(color: DshColors.textFaint, fontSize: 11),
            suffixIcon: IconButton(
              icon: Icon(_obscure ? Icons.visibility_off : Icons.visibility,
                  size: 16, color: DshColors.textFaint),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: <Widget>[
            TextButton(
              onPressed: _busy ? null : _saveKey,
              child: Text(context.tr('保存 Key')),
            ),
            if (_hasKey)
              TextButton(
                onPressed: _busy ? null : _clearKey,
                child: Text(context.tr('清除')),
              ),
            const Spacer(),
            TextButton.icon(
              onPressed: _busy ? null : _test,
              icon: const Icon(Icons.wifi_tethering, size: 15),
              label: Text(context.tr('测一下')),
            ),
          ],
        ),
        Text(
          context.tr('Key 从哪来：用邮箱在 anysearch.com 注册就能拿一把（免费）。'
              'Key 只存在系统安全区，不进配置文件、不进日志。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 10.5, height: 1.4),
        ),
      ],
    );
  }
}

/// 「免费模型（无需 Key）」= **Pollinations** 那条（2026-10-15 新增）。
///
/// 用户原话：「主要就是以前承诺过不需要填写 key」—— 所以这一块的每一个字都围着
/// **"不用填任何 Key"** 写：默认开着、装完模型列表里就有、失败如实说。
///
/// 与「OpenCode Zen」那块的**根本区别**（界面上也要让人看明白）：
///   * Zen 是把请求**伪装成官方 CLI**去通过上游的限制（灰色用法、被反复收紧）；
///   * Pollinations 是**它自己就开放匿名层**（它 README 原话就是 No signup, no key），
///     属于正常用法，不需要我们去绕什么。
///
/// 实现上它也不起本地进程：上游本身就是 OpenAI 兼容的（见 `data/polli_channel.dart`），
/// 所以"刷新"只是拉一次模型清单。
class _PolliChannelBlock extends StatefulWidget {
  const _PolliChannelBlock({
    required this.runtime,
    required this.settings,
    required this.onModelChanged,
  });

  final DshRuntime runtime;
  final AppSettings settings;

  /// 写完 models.json 要让外面重读并把 overlay 重写一遍（与 zen 那块同一个回调）。
  final Future<void> Function() onModelChanged;

  @override
  State<_PolliChannelBlock> createState() => _PolliChannelBlockState();
}

class _PolliChannelBlockState extends State<_PolliChannelBlock> {
  bool _busy = false;
  String? _notice;

  /// 配置里现在写着几个这条通道的模型（`null` = 还没读过）。
  int? _configured;

  @override
  void initState() {
    super.initState();
    _readConfigured();
  }

  void _readConfigured() {
    try {
      final cfg = ConfiguredModels.readConfig(widget.runtime.filesDir);
      final n = cfg.models.where((m) => m.provider == PolliChannel.providerId).length;
      if (mounted) setState(() => _configured = n);
    } catch (_) {
      if (mounted) setState(() => _configured = null);
    }
  }

  Future<void> _toast(String msg) async {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _toggle(bool v) async {
    setState(() => _busy = true);
    await widget.settings.setPolliEnabled(v);
    if (v) {
      final r = await PolliChannel.enable(runtime: widget.runtime);
      if (!mounted) return;
      if (r.ok) {
        PolliChannel.clearRefreshError();
        await widget.onModelChanged();
        if (!mounted) return;
        _notice = context.tr(
            '已打开：模型列表里现在有 {0} 个「免费模型（无需 Key）」，直接就能用。',
            <Object?>[r.models]);
      } else {
        _notice = r.error;
      }
    } else {
      await PolliChannel.disable(runtime: widget.runtime);
      await widget.onModelChanged();
      if (!mounted) return;
      _notice = context.tr('已关闭：那批免费模型已从列表里移除（你自己的模型一点没动）。');
    }
    _readConfigured();
    setState(() => _busy = false);
    if (_notice != null) await _toast(_notice!);
  }

  Future<void> _retry() async {
    setState(() => _busy = true);
    final r = await PolliChannel.enable(runtime: widget.runtime);
    if (!mounted) return;
    if (r.ok) {
      PolliChannel.clearRefreshError();
      await widget.onModelChanged();
      if (!mounted) return;
      _notice = context.tr('取到了 {0} 个免费模型，已写进列表。', <Object?>[r.models]);
    } else {
      _notice = r.error;
    }
    _readConfigured();
    setState(() => _busy = false);
    if (_notice != null) await _toast(_notice!);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.settings.polliEnabled;
    final err = PolliChannel.lastRefreshError;
    final String status;
    if (!enabled) {
      status = context.tr('已关闭');
    } else if ((_configured ?? 0) > 0) {
      status = context.tr('已开启 · 模型列表里已有 {0} 个免 Key 模型', <Object?>[_configured]);
    } else {
      status = err == null
          ? context.tr('已开启 · 但这次没取到模型（点下面「重新获取」再试）')
          : context.tr('已开启 · 上次没取到：{0}', <Object?>[err]);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DshRichText(
          context.tr('**这条通道不需要你填任何 Key** —— 它就是给"不想配 Key"准备的：'
              '打开后模型列表里会出现「免费模型（无需 Key）」这一组，直接用就行。\n\n'
              '内容由 [pollinations.ai](https://pollinations.ai) 的**匿名层**提供'
              '（它自己就是这么开放的：不用注册、不用 Key），不是我们绕出来的。'),
          style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 8),
        Text(
          context.tr('⚠️ 先说清它能做什么、不能做什么：\n'
              '· 匿名层**只有一个 20B 级的模型**（`openai-fast`）：聊天、用工具都行，'
              '但**不是聪明模型** —— 写小说、长文、画布这类重活它接不住，那些请用自己的模型。\n'
              '· 有速率限制（人多了会慢或被限），失败了再试一次即可。\n'
              '· 上游是社区项目，**随时可能变**；真变了他会如实报错，不会假装成功。\n'
              '· 用不到时把开关关掉即可，你自己的模型配置一点都不会动。'),
          style: TextStyle(
              color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
        const SizedBox(height: 6),
        // ⚠️ 不用 SwitchListTile：它放进玻璃卡会触发 Flutter 的
        //    「background color or ink splashes may be invisible」告警，
        //    `clickthrough_test` 会判失败（这个坑 0.71 那轮踩过）。
        Row(
          children: <Widget>[
            Expanded(
              child: Text(context.tr('启用免 Key 免费模型'),
                  style: const TextStyle(fontSize: 13)),
            ),
            Switch(value: enabled, onChanged: _busy ? null : _toggle),
          ],
        ),
        const SizedBox(height: 2),
        Text(status,
            style: TextStyle(
                color: enabled && (_configured ?? 0) == 0
                    ? DshColors.err
                    : DshColors.textFaint,
                fontSize: 11,
                height: 1.4)),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : _retry,
            icon: const Icon(Icons.refresh, size: 15),
            label: Text(context.tr('重新获取模型')),
          ),
        ),
      ],
    );
  }
}

class _ZenChannelBlock extends StatefulWidget {
  const _ZenChannelBlock({
    required this.runtime,
    required this.settings,
    required this.onModelChanged,
  });

  final DshRuntime runtime;
  final AppSettings settings;
  final Future<void> Function() onModelChanged;

  @override
  State<_ZenChannelBlock> createState() => _ZenChannelBlockState();
}

class _ZenChannelBlockState extends State<_ZenChannelBlock> {
  bool _busy = false;
  ({bool running, int? port, int models, String? lastError})? _status;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    final st = await ZenChannel.status();
    if (!mounted) return;
    setState(() => _status = st);
  }

  Future<void> _toast(String msg) async {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _toggle(bool on) async {
    // ⚠️ 下面要连续 await（起代理/取模型/逐个测/写配置），所以文案先取出来 ——
    //    既避开"await 之后用 context"，也避免页面已经回收还去读 context。
    final tAdded = context.tr('测了 {0} 个模型，{1} 个此刻能用，已加进列表。');
    final tClosed = context.tr('已关闭，并把这批免费模型从模型列表里移除。');
    setState(() {
      _busy = true;
      _notice = null;
    });
    if (on) {
      final r = await ZenChannel.enable(runtime: widget.runtime);
      if (!mounted) return;
      if (r.ok) {
        ZenChannel.clearRefreshError();
        await widget.settings.setZenEnabled(true);
        // ⚠️ 必须走这个回调：它负责把新的模型配置写进 overlay 并重建 runtime。
        await widget.onModelChanged();
        _notice = _fill2(tAdded, '${r.tested}', '${r.alive}');
      } else {
        // 没成 → 不要把开关留在"开"的状态（否则用户以为开了、其实没有）。
        await widget.settings.setZenEnabled(false);
        _notice = r.error;
      }
    } else {
      await ZenChannel.disable(runtime: widget.runtime);
      await widget.settings.setZenEnabled(false);
      await widget.onModelChanged();
      if (mounted) _notice = tClosed;
    }
    await _refreshStatus();
    if (!mounted) return;
    setState(() => _busy = false);
    if (_notice != null) await _toast(_notice!);
  }

  Future<void> _refreshModels() async {
    final tRefreshed = context.tr('测了 {0} 个模型，{1} 个此刻能用。');
    setState(() => _busy = true);
    final r = await ZenChannel.enable(runtime: widget.runtime);
    if (!mounted) return;
    if (r.ok) {
      await widget.onModelChanged();
      _notice = _fill2(tRefreshed, '${r.tested}', '${r.alive}');
    } else {
      _notice = r.error;
    }
    await _refreshStatus();
    if (!mounted) return;
    setState(() => _busy = false);
    if (_notice != null) await _toast(_notice!);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.settings.zenEnabled;
    final st = _status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DshRichText(
          // 2026-11-03 用户：「文本表述太乱了，简明扼要」。
          // 原文案 5 行、讲了实现原理（转发代理/官方 CLI 样子）+ 历史沿革（改过 6 次门禁），
          // 对用户来说都是噪音。现在只留三句：做什么、怎么来、什么时候点自检。
          context.tr('打开后，App 在本机起一个转发代理，把三条免 Key 上游'
              '（OpenCode / Kilo / OVHcloud）的免费模型加进你的模型列表 —— '
              '**不用配任何 Key**。\n'
              '加进来之前会**逐个试一下**，连不上的不列出来。'),
          style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
        ),
        const SizedBox(height: 10),
        // ── 「通道自检」放在**这条通道自己的设置里**（用户 2026-10-16 指出的位置问题）──
        // 原来我把它放在「关于」里，那是错的：Zen 是个**彩蛋通道**（默认关、解锁才看得到），
        // 没解锁的用户在「关于」里看到"通道自检"根本不知所云。放在这里，上下文自洽：
        // 它就在讲这条通道，而这条通道正是最可能失效的那条。
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            Expanded(
              child: Text(
                context.tr('通道出问题时再点：它会指出是哪种原因'
                    '（网络不通 / 被上游拒绝 / 模型名退役 / 限流），'
                    '并可以把结论一键发给开发者。'),
                style: TextStyle(
                    color: DshColors.textFaint, fontSize: 11, height: 1.5),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: () => unawaited(
                  _runSelfCheckFlow(context, widget.settings)),
              child: Text(context.tr('通道自检')),
            ),
          ],
        ),
        const SizedBox(height: 8),
        // 2026-11-13（用户要求「把社区免费通道上边的红字去掉」）：
        // 这一段原来是 5 条红字风险说明（灰色用法 / 随时失效 / 上游收紧过 6 次 /
        // 不做 IP 轮换 / 用不到时关掉）。用户判定它把界面压得太重，要求去掉。
        //
        // 处理：红字段落整体删除，只留**一句中性说明**，颜色从 `DshColors.err`
        // 降为 `textFaint`。保留这一句的唯一理由是**功能解释**，不是风险告知 ——
        // 这一栏没有 Key 输入框，不说明白用户会以为「是不是坏了/漏了」。
        // 「失效时如实报错、不假装成功」的行为没有变，只是不再写在界面上（代码里照旧）。
        Text(
          context.tr('这条通道不需要填 Key，打开后模型列表里会多出一组免费模型。'),
          style: TextStyle(
              color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
        const SizedBox(height: 6),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: enabled,
          onChanged: _busy ? null : (v) => _toggle(v),
          title: Text(context.tr('启用社区免费通道'),
              style: const TextStyle(fontSize: 13)),
          subtitle: Text(
            enabled
                ? context.tr('已开启（模型列表里会出现「免费模型（无需 Key）」这一组）')
                : context.tr('默认关闭。开启后不用 Key 就能用一批免费模型。'),
            style: TextStyle(color: DshColors.textFaint, fontSize: 11),
          ),
        ),
        const SizedBox(height: 2),
        // 真实状态：不给"已开启"的空壳
        Text(
          st == null
              ? context.tr('状态：读取中…')
              : (st.running
                  ? context.tr('状态：代理在跑（127.0.0.1:{0}）· 免费模型 {1} 个{2}',
                      <Object?>[
                        '${st.port}',
                        '${st.models}',
                        st.lastError == null ? '' : '· 上次错误：${st.lastError}',
                      ])
                  : context.tr('状态：代理没在跑')),
          style: TextStyle(color: DshColors.textFaint, fontSize: 11),
        ),
        if (enabled) ...<Widget>[
          const SizedBox(height: 6),
          Row(children: <Widget>[
            TextButton.icon(
              onPressed: _busy ? null : _refreshModels,
              icon: const Icon(Icons.refresh, size: 16),
              label: Text(context.tr('重新获取模型列表')),
            ),
            TextButton.icon(
              onPressed: _busy ? null : _refreshStatus,
              icon: const Icon(Icons.monitor_heart_outlined, size: 16),
              label: Text(context.tr('刷新状态')),
            ),
          ]),
        ],
      ],
    );
  }
}


/// 把一条保存的连接拼回 `dsh-mobile://pair?...`（复用配对页的解析）。
Uri _uriOf(SavedEndpoint ep) {
  return Uri(
    scheme: 'dsh-mobile',
    host: 'pair',
    queryParameters: <String, String>{
      'host': ep.host,
      'port': '${ep.port}',
      'code': '',
      'protocol': ep.useTls ? 'wss' : 'ws',
      if ((ep.fingerprint ?? '').isNotEmpty) 'fp': ep.fingerprint!,
      if ((ep.relayUrl ?? '').isNotEmpty) 'relay': ep.relayUrl!,
      'v': '1',
    },
  );
}

/// 已保存的连接列表（0.89，C2）。
///
/// 为什么是"点一下就用它重连"而不是直接切：每条连接的设备凭据存在
/// 系统安全区里只有一份（一个 App 实例一个设备身份），换一台桥就是重新配对。
/// 所以这个列表的作用是**把地址和指纹记住，省得再抄一遍** —— 点一下
/// 打开配对页并自动填好，配对码还是要填。
class SavedEndpointsList extends StatefulWidget {
  const SavedEndpointsList({super.key, required this.onPick});

  final void Function(SavedEndpoint ep) onPick;

  @override
  State<SavedEndpointsList> createState() => _SavedEndpointsListState();
}

class _SavedEndpointsListState extends State<SavedEndpointsList> {
  List<SavedEndpoint>? _items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await CredentialsStore().endpoints();
    if (!mounted) return;
    setState(() => _items = list);
  }

  @override
  Widget build(BuildContext context) {
    final items = _items ?? const <SavedEndpoint>[];
    if (items.isEmpty) {
      return Text(
        context.tr('还没有保存过连接。配对成功一次，这里会记住地址。'),
        style: TextStyle(color: DshColors.textDim, fontSize: 11.5),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(context.tr('已保存的连接'),
            style: TextStyle(color: DshColors.textDim, fontSize: 11.5)),
        const SizedBox(height: 6),
        for (final ep in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    ep.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: DshColors.text,
                        fontSize: 12,
                        fontFamily: 'monospace'),
                  ),
                ),
                TextButton(
                  onPressed: () => widget.onPick(ep),
                  child: Text(context.tr('用这个'),
                      style: TextStyle(color: DshColors.accent, fontSize: 11.5)),
                ),
                TextButton(
                  onPressed: () async {
                    await CredentialsStore().forgetEndpoint(ep);
                    await _load();
                  },
                  child: Text(context.tr('删掉'),
                      style:
                          TextStyle(color: DshColors.textDim, fontSize: 11.5)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
