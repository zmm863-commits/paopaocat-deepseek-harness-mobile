import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../data/agnes_builtin.dart';
import '../../data/api_error_text.dart';
import '../../data/chat_model_rule.dart';
import '../../data/configured_models.dart';
import '../../data/model_fetcher.dart';
import '../../data/model_order.dart';
import '../../data/model_providers.dart';
import '../../local/dsh_runtime.dart';
import '../../local/local_model_server.dart';
import '../../state/provider_keys.dart';
import '../theme/dsh_tokens.dart';

import '../../i18n/dsh_i18n.dart';
import '../widgets/common.dart';

part 'model/custom_provider_part.dart';
part 'model/helpers_part.dart';


/// 「设置 → 模型」区的**全部内容**（用户 2026-10-05 的新版方案）。
///
/// 这一块是整段重写的：旧结构是「当前模型卡 → 分组卡片 → 轮换组 → 添加模型长表单 →
/// Agnes 单独一块」，用户的原话是「设置页面模型这一块还是凌乱，取消现有的」。
/// 新结构只有两块 + 一个池子，顺序就是用户给的顺序：
///
///   1. **我的模型** —— 内置厂家的下拉卡片，顺序固定
///      `Agnes（免费）→ DeepSeek → Command（聚合）→ MiMo → LongCat`
///      （LongCat 是**真实内置厂家**，没被点名但放最后一张而不是删掉 ——
///       删掉会让已经配了 LongCat 的用户丢功能）。
///      每张卡收起时只有一行「厂家名 + 状态徽标 + 箭头」，展开后依次是：
///      介绍 → （MiMo 才有的端点切换）→ 去注册/充值 → 获取模型 → 「只需要填 API Key」→
///      Key 输入框 → 「测试并保存」。
///      **内置厂家的地址不允许用户填**（一律用 [ModelProvider.baseUrl]，MiMo 走两档切换）。
///      Agnes 那张卡**不显示图形/视频端点行**（用户明确说"图形和视频已经内置端口，
///      不需要显示出来"），也不给「获取模型」——它只要 介绍 + 去注册 + 免费口径 +
///      Key + 测试并保存。
///   2. **添加模型** —— 用户自己加别的大模型，允许手填 Base URL，**默认收起**。
///   3. **轮换池**（旧的「轮换组」改名）—— 也是下拉菜单，展开才摊内容；展开后既能看到
///      池子里有什么、也能看到**所有已注册的模型**，点一下就把那个模型放进池子。
///
/// ## 「测试并保存」的数据流（这是本轮的硬要求，别改坏）
///
///   ① Key → `ProviderKeys.write`（只进系统安全区，**绝不进 models.json / 不进日志**）。
///      Key 输入框留空时回落到安全区里已经存好的那把（与「获取模型」同一口径）——
///      否则"重开卡片想再测一次"的用户会被挡在"请先填 Key"上，而他明明填过了；
///   ② 决定这家要有哪些模型：**已经登记过的**就用它 → 否则真拉一次 `/models`
///      （**全部登记、不截断** —— 用户 2026-10-16 明确要求）→ 再否则回退到
///      `ModelProvider.exampleModels`（并在界面与日志里**如实说明**用的是预置建议模型）；
///      一条都凑不出来就**不算保存成功**，明确报错；
///      ⚠️ 登记前先过 [_isChatModel]：Agnes 的图像/视频模型是**内置端口**，
///      用户明确要求"不需要显示出来"，绝不能让它们混进会话的模型列表（详见那个方法）；
///   ③ upsert 进 `models.json`：**其它厂家、它们的模型、轮换池一个都不能丢**；
///   ④ `await widget.onModelChanged()` —— 它会重读 `models.json` + 重写 overlay +
///      重建 runtime，于**会话侧立刻能看到这个模型**（用户实测 bug：
///      「填了模型了，会话页面没有读出来」，根因就是"只写了 Key、清单里一条模型都没有"，
///      以及"写盘了但没通知会话侧重读"）；
///   ⑤ 真打一次最小对话请求（`testModelConnection`）—— 通过才把状态改成"已测试通过"
///      并收起卡片；不通过就贴中文原因。**测试失败不阻止登记**：模型已经在 ③ 落盘了，
///      界面会如实写"模型已经登记好、但测试没通过"，免得用户以为白填了。
class ModelSettingsPanel extends StatefulWidget {
  const ModelSettingsPanel({
    super.key,
    required this.filesDir,
    required this.onModelChanged,
    this.refreshTick = 0,
    this.syncTick = 0,
    this.showModels = true,
    this.showPool = true,
  });

  /// 运行时私有目录（`models.json` 就在它下面）。
  final String filesDir;

  /// 落盘之后必须调它：重读 `models.json` + 重写 overlay + 重建 runtime。
  final Future<void> Function() onModelChanged;

  /// **切页**刷新计数（底部 Tab 切到设置页时 +1，见 app_shell 的 `_pageTicks`）。
  ///
  /// 它一变就会**重读磁盘 + 把展开态收回去** —— 这是"切换即刷新"那条要求的完整语义。
  final int refreshTick;

  /// **别处改了模型**时的同步计数（本页自己改完模型 `_modelTick++`）。
  ///
  /// 只让它**重读数据**，**不动展开态、不清勾选** —— 两个方向必须分开：
  ///
  /// ⚠️ 这里原本只有 [refreshTick] 一个数，两个方向混在一起，于是用户在模型面板里
  /// 点任何会落盘的东西（获取模型 / 测试并保存 / 加模型 / 删模型）→ 触发同步 → 被当成
  /// "切页" → `_openProvider` 被清空、`_addOpen` 关掉、`_picked` 清空 → 界面像**自己退出了**，
  /// 用户得重新展开、重新勾、重新填。真机反馈原话（2026-10-15）：
  /// 「设置模型的时候，怎么一点就退出，我还要再进去保存」。
  final int syncTick;

  /// 是否渲染「我的模型 / 添加模型」这两段。
  ///
  /// 用户要求把轮换池**单独做成设置页的一个板块**，于是这个面板会被实例化两次：
  /// 一个只渲染模型（本参数 false 的那个不渲染池），一个只渲染池。
  final bool showModels;

  /// 是否渲染「模型轮换池」这一段。
  final bool showPool;

  @override
  State<ModelSettingsPanel> createState() => _ModelSettingsPanelState();
}

/// 一张内置厂家卡 / 自定义表单的**运行态**：只影响界面，不落盘。
class _Runtime {
  _Runtime({required this.baseUrl});

  bool busy = false;

  /// 本次会话里"测试通过"过（界面徽标用它，不落盘 —— 重启后如实回到"已配 Key"）。
  bool testedOk = false;
  int? latencyMs;

  ApiErrorText? error;
  String? notice;
  bool noticeOk = false;

  /// 实际要用的端点。内置厂家默认就是预设那一档；只有 MiMo 会被切换按钮改掉。
  String baseUrl;
}

class _ModelSettingsPanelState extends State<ModelSettingsPanel> {
  static const _secure = FlutterSecureStorage();

  // 与 settings_page.dart（对话页齿轮）用**同一组键**：那两个页面改的是同一份配置。
  static const _kApiKey = 'dsh_model_api_key';
  static const _kBaseUrl = 'dsh_model_base_url';
  static const _kProvider = 'dsh_model_provider';
  static const _kModel = 'dsh_model_id';

  /// ModelStore 恢复选中项时优先读它（轮换池也走这里，值是完整 route）。
  static const _kSelected = 'dsh_model_selected_id';

  /// 一次「测试并保存」最多自动登记多少个模型。
  ///
  /// 为什么要有个上限：Command 是聚合端点，`/models` 动辄几百个 —— 全写进
  /// `models.json` 会让会话里的模型面板变成一堵墙，而用户并没有选它们。
  /// 想精确挑选就走「获取模型」自己勾（那条路没有上限）。
  ConfiguredConfig _cfg = ConfiguredConfig.empty;
  final Map<String, bool> _keyReady = <String, bool>{};

  /// 上次读配置是不是**读坏了**（文件在、但解析不了）。见 [ConfiguredModels.lastReadError]。
  ///
  /// 为什么要显示：老行为是"读坏 → 当成空 → 界面显示『还没配置』"，
  /// 用户看到的是"我的模型全没了"，而不是"你的配置读不出来、已另存备份"。
  /// 这两种情形对用户的意义完全不同（审计 P0-9）。
  String? _readError;

  /// 手风琴：同一时刻只有一张内置厂家的卡是展开的（用户方案的"点开展开"）。
  String? _openProvider;

  /// 「添加模型」默认收起。
  bool _addOpen = false;

  /// 「轮换池」默认收起（用户要求：也是下拉菜单，展开才有内容）。
  bool _poolOpen = false;

  /// 每个内置厂家的运行态（懒建）。
  final Map<String, _Runtime> _rt = <String, _Runtime>{};

  /// 每个内置厂家自己的 Key 输入框（不回显安全区里的 Key，只装用户这次敲的）。
  final Map<String, TextEditingController> _keyCtrls =
      <String, TextEditingController>{};

  // ── 「获取模型」的暂存（只属于当前展开的那张卡）──────────────────────
  String? _fetchedFor;
  List<FetchedModel> _fetched = const <FetchedModel>[];
  final Set<String> _picked = <String>{};
  ApiErrorText? _fetchError;
  String? _fetchNotice;

  // ── 轮换池（旧的「轮换组」，**只改文案不改数据字段/route**）──────────
  bool _poolBusy = false;
  bool _poolFormOpen = false;
  bool _deleting = false;

  /// 正在编辑的池子的**原名**（null = 新建）。池名允许改，所以得单独记住原名。
  String? _poolEditing;
  final _poolName = TextEditingController();
  List<String> _poolMembers = <String>[];

  /// 「本机模型已从轮换池移出」的一次性提示（用户 2026-10-12 的要求）。
  ///
  /// 为什么要有：这是**改了用户已有的配置**，不能悄悄改。移出哪些池子要写在界面上。
  String? _poolLocalMigrated;
  String? _poolMessage;
  bool _poolOk = false;

  /// 哪张池子卡是展开的（摊出成员与顺序调整）。
  String? _openPoolCard;

  // ── 「添加模型」（自定义厂家）表单 ──────────────────────────────────
  final _cLabel = TextEditingController();
  final _cId = TextEditingController();
  final _cBase = TextEditingController();
  final _cKey = TextEditingController();
  final _cModel = TextEditingController();
  final _cContext = TextEditingController();
  bool _cBusy = false;
  List<FetchedModel> _cFetched = const <FetchedModel>[];
  final Set<String> _cPicked = <String>{};
  ApiErrorText? _cError;
  String? _cNotice;
  bool _cNoticeOk = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(covariant ModelSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 两个计数器**都只重读数据**，界面状态（展开了哪张卡、勾选了哪些模型）一律保留。
    //
    // ⚠️ 这里原本在 refreshTick 变化时把展开态全清掉（`_openProvider = null` 等），
    //    本意是"每次切回这一页都像重进来一次"。真机反馈（2026-10-16）暴露了它的代价：
    //    「选择大模型经常发生跳转，比如我在云端大模型填写，一下子跳到免费大模型，
    //     还得滑屏到云端的填写框」—— 卡片被收起 → 整页高度骤减 → 滚动位置突变，
    //    用户正在填的表单就这么"跳"走了（免费模型那张卡在列表上方，所以看到的永远是它）。
    //
    //    "切换即刷新"要的是**数据新鲜**（重读 `models.json` / 系统安全区里的 Key），
    //    不是把用户正在填的表单收起来。所以现在只 `_reload()`：
    //      · 厂家/模型/轮换池的**数据**照旧重读（切页仍然"刷"）；
    //      · 界面状态不再被打断（这条同时覆盖了 2026-10-15 那次"一点就退出"的修复）。
    if (oldWidget.refreshTick != widget.refreshTick ||
        oldWidget.syncTick != widget.syncTick) {
      _reload();
    }
  }

  @override
  void dispose() {
    for (final c in _keyCtrls.values) {
      c.dispose();
    }
    _poolName.dispose();
    _cLabel.dispose();
    _cId.dispose();
    _cBase.dispose();
    _cKey.dispose();
    _cModel.dispose();
    _cContext.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------------ 基础读写

  _Runtime _rtOf(ModelProvider p) =>
      _rt.putIfAbsent(p.id, () => _Runtime(baseUrl: p.baseUrl));

  /// 用「实际的端点」现造一个 provider 去拉列表 / 打测试请求。
  /// 用户可能切换过端点（MiMo 两档），不能用预设那份。
  ModelProvider _draft(ModelProvider p, String base) => ModelProvider(
        id: p.id,
        name: p.name,
        baseUrl: base,
        keyHint: p.keyHint,
        modelsPath: p.modelsPath,
      );

  TextEditingController _keyCtrl(String pid) =>
      _keyCtrls.putIfAbsent(pid, () => TextEditingController());

  List<ModelSpec> _modelsOf(String provId) => <ModelSpec>[
        for (final m in _cfg.models)
          if (m.provider == provId) m,
      ];

  /// 从磁盘重读配置 + 每个厂家的 Key 状态。
  ///
  /// 每次改动后都**重读**，而不是在内存里拼一个乐观结果：界面上的徽标、模型条数、
  /// 池子成员必须等于磁盘上的真值。
  Future<void> _reload() async {
    var cfg = ConfiguredModels.readConfig(widget.filesDir);
    // ⚠️ 本机模型不许进轮换池（用户 2026-10-12）。老用户的池子里可能**已经**有 ——
    //    这里真的把它移出去并落盘。只把候选行删掉是不够的：
    //    池子照样会去试本机模型，用户看到的还是"改了没用"。
    final swept = _stripLocalFromPools(cfg.groups);
    if (swept.removed > 0) {
      cfg = _withSelection(
        providers: cfg.providers,
        models: cfg.models,
        groups: swept.groups,
        keep: cfg.selected,
      );
      // ⚠️ 这里**必须**用同步写：`initState` 里发起的异步写会绑在 fake-async 区上，
      //    测试里永不返回（迁移静默失效、测试却全绿）。详见 `saveConfigSync` 的注释。
      ConfiguredModels.saveConfigSync(
          filesDir: widget.filesDir, config: cfg);
      debugPrint('[dsh-model-panel] 已把本机模型移出轮换池：'
          '${swept.touched.join('、')}（用户 2026-10-12 要求）');
      _poolLocalMigrated = swept.touched.join('、');
    }
    final ready = <String, bool>{};
    for (final p in cfg.providers) {
      // 「凭据由 App 自己提供」的厂家（免费模型 / 本机模型）**不用写 Key**，
      // 这里必须直接算可用 —— 否则池子成员那一行会给它加一句"这家还没配 Key"，
      // 而它恰恰不用配（与 ModelStore 同一口径，见 appProvidedCredentialIds）。
      if (ConfiguredModels.appProvidedCredentialIds.contains(p.id)) {
        ready[p.id] = true;
        continue;
      }
      final k = await ProviderKeys.read(p.id);
      ready[p.id] = k != null && k.trim().isNotEmpty;
    }
    if (!mounted) return;
    setState(() {
      _cfg = cfg;
      // 读坏了要让界面说出来（P0-9）：否则用户只看到"还没配置"，
      // 会以为是自己没配，而实际是文件坏了、已经另存成 .corrupt 等他处理。
      _readError = ConfiguredModels.lastReadError;
      _keyReady
        ..clear()
        ..addAll(ready);
    });
    debugPrint(
      '[dsh-model-panel] 本页刷新：${cfg.providers.length} 个厂家 / '
      '${cfg.models.length} 个模型 / ${cfg.groups.length} 个轮换池，'
      'selected=${cfg.selected ?? '-'}',
    );
  }

  void _toast(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _openUrl(String? url, String what) async {
    final target = (url ?? '').trim();
    if (target.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    debugPrint('[dsh-model-panel] 打开$what → $target');
    try {
      final result = await DshHost.openUrl(target);
      if (!mounted) return;
      if (result == 'no_app') {
        messenger.showSnackBar(
          SnackBar(
              content: Text(context.tr('这台设备没有能打开网页的应用，请手动访问：{0}', [target]))),
        );
      }
    } catch (e) {
      final t = translateException(e);
      debugPrint('[dsh-model-panel] 打开$what失败：${t.zh}');
      if (!mounted) return;
      messenger.showSnackBar(
          SnackBar(content: Text(context.tr('打不开网页：{0}', [t.zh]))));
    }
  }

  /// 表单里那把 Key：输入框留空时回落到这家厂家安全区里已经存好的那把。
  Future<String> _effectiveKey(
      String provId, TextEditingController ctrl) async {
    final typed = ctrl.text.trim();
    if (typed.isNotEmpty) return typed;
    return (await ProviderKeys.read(provId))?.trim() ?? '';
  }

  /// 把「选中项 / 老的单厂家键」同步一遍。
  ///
  /// 为什么还要写这几处：`ui/settings_page.dart`（对话页齿轮）与 `ModelStore` 的
  /// 回落路径仍在读 `dsh_model_id` / `dsh_model_provider` / `dsh_model_base_url`，
  /// 以及 ModelStore 自己的 `dsh_model_selected_id`。不同步的话，设置页说配好了、
  /// 齿轮页还是空 —— 那等于"没配上"。**Key 依然只进系统安全区。**
  Future<void> _syncLegacyKeys(ConfiguredConfig cfg) async {
    final sel = (cfg.selected ?? '').trim();
    final slash = sel.indexOf('/');
    if (slash <= 0) return;
    final pid = sel.substring(0, slash);
    try {
      await _secure.write(key: _kSelected, value: sel);
      // 轮换池也写：它存的是完整 route（`rotate/<池名>`），ModelStore 优先读它。
      if (pid == ConfiguredModels.rotateProviderId) return;
      final spec = cfg.providerOf(pid);
      if (spec == null) return;
      if (!cfg.models.any((m) => m.route == sel)) return;
      await _secure.write(key: _kModel, value: sel.substring(slash + 1));
      await _secure.write(key: _kProvider, value: pid);
      await _secure.write(key: _kBaseUrl, value: spec.baseUrl);
      final k = await ProviderKeys.read(pid);
      if (k != null && k.trim().isNotEmpty) {
        await _secure.write(key: _kApiKey, value: k);
      }
    } catch (e) {
      debugPrint('[dsh-model-panel] 同步旧键失败：$e');
    }
  }

  // ------------------------------------------------------------------ 我的模型

  Widget _myModelsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHead(
          context.tr('我的模型'),
          context.tr('点厂家名字展开：介绍 → 去注册 → 获取模型 → 填 Key → 测试并保存'),
        ),
        const SizedBox(height: 10),
        for (final p in myModelProviders()) _providerCard(p),
        // ⚠️ 用户自己「添加模型」建的厂家也必须在这里露面。
        //
        // 以前这里**只遍历内置预设**（[myModelProviders]），于是自定义厂家在
        // 设置页彻底不可见：它存在于 models.json，会话的模型选择器和轮换池
        // 都能用，但用户回到设置里既看不到、也删不掉、还改不了 Key
        // （2026-10-31 用户报）。
        for (final p in _customProviders()) _customProviderCard(p),
        if (_brokenProviders().isNotEmpty) ...[
          const SizedBox(height: 4),
          _brokenBanner(),
        ],
      ],
    );
  }

  /// 「不可用」的自定义厂家：地址为空，或一个模型都没有。
  ///
  /// 2026-11-05 真机事故：用户留了一个 0 模型、无 Key、baseURL 为空的厂家，
  /// 它被写进 overlay 后让**整条 llm-pi-ai 插件激活失败**，表现是所有厂家
  /// 都报 `no adapter registered`、发什么消息都建不起会话。写 overlay 那侧
  /// 已经不写它了（`dsh_runtime.dart` 的 emittable 过滤），但用户在设置页
  /// 完全看不出有这么个东西在 —— 所以这里把它揪出来，标红并给一键清理。
  /// ⚠️ 必须扫 **`_cfg.providers` 全量**，不能只看 `_customProviders()`。
  ///
  /// 2026-11-05 真机复现：用户那个坏厂家 id 正好是 `com` —— 和内置的
  /// 「Command（聚合，推荐）」撞了 id。于是它被 `_customProviders()` 当作
  /// 内置条目排除，**卡片不显示、内置卡又没有删除按钮**，用户在界面上
  /// 既看不见也删不掉，只能干看着整个模型服务是坏的。
  /// 所以这里按"配置里真实存在的记录"扫，撞 id 的也照抓。
  List<ProviderSpec> _brokenProviders() => <ProviderSpec>[
        for (final p in _cfg.providers)
          if (p.baseUrl.trim().isEmpty || _modelsOf(p.id).isEmpty) p,
      ];

  /// 顶部横幅：发现不可用厂家时给出「一键清理」。
  Widget _brokenBanner() {
    final broken = _brokenProviders();
    final names = broken.map((p) => p.label).join('、');
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(11, 10, 11, 10),
      decoration: DshColors.panel(
        radius: 11,
        color: DshColors.surfaceHigh,
        borderColor: DshColors.err,
        glow: false,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline, size: 15, color: DshColors.err),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  context.tr('发现 {0} 个不可用厂家：{1}', ['${broken.length}', names]),
                  style: TextStyle(color: DshColors.err, fontSize: 12,
                      fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            context.tr('它们地址为空或没有模型，留着会让整个模型服务都用不了。清理后，内置厂家会回到默认设置。'),
            style: TextStyle(color: DshColors.textDim, fontSize: 11),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              TextButton.icon(
                onPressed: _deleting ? null : () => _cleanupBroken(broken),
                icon: Icon(Icons.auto_fix_high, size: 15, color: DshColors.err),
                label: Text(context.tr('一键清理'),
                    style: TextStyle(fontSize: 12, color: DshColors.err,
                        fontWeight: FontWeight.w600)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 一键清理：把所有不可用厂家删掉（复用单个删除的落盘逻辑）。
  Future<void> _cleanupBroken(List<ProviderSpec> broken) async {
    if (_deleting || broken.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('清理 {0} 个不可用厂家？', ['${broken.length}'])),
        content: Text(context.tr('{0}。它们下面没有可用模型，删掉不影响任何在用的配置。',
            [broken.map((p) => p.label).join('、')])),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.tr('取消')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.tr('清理'),
                style: TextStyle(color: DshColors.err)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _deleting = true);
    try {
      var done = 0;
      for (final p in broken) {
        await _deleteProviderSilently(p, confirm: false);
        done++;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.tr('已清理 {0} 个不可用厂家',
              ['$done']))),
        );
      }
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 配置读坏了：**先说这件事**，再谈"还没配置"（P0-9）。
        // 不然用户看到的是"我的模型没了"，而真相是"文件坏了、已另存备份"。
        if (_readError != null) ...[
          _noticeBox(_readError!, false),
          const SizedBox(height: 16),
        ],
        if (widget.showModels) ...[
          _myModelsSection(),
          const SizedBox(height: 22),
          _addModelSection(),
        ],
        if (widget.showPool) ...[
          if (widget.showModels) const SizedBox(height: 22),
          _poolSection(),
        ],
      ],
    );
  }

  // ------------------------------------------------------------- 小组件工厂

  Widget _fetchedList({
    required List<FetchedModel> models,
    required void Function(String id) onTap,
    required Set<String> picked,
    required Set<String> already,
  }) {
    return Container(
      constraints: const BoxConstraints(maxHeight: 240),
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
        border: Border.all(color: DshColors.line, width: 1),
      ),
      // ⚠️ 透明 Material 不能删（理由同 `_poolModelPicker`：ListTile 在带底色的
      // Container 里会被 debug 模式 reportError）。
      child: Material(
        type: MaterialType.transparency,
        child: ListView.separated(
          shrinkWrap: true,
          itemCount: models.length,
          padding: EdgeInsets.zero,
          separatorBuilder: (_, __) =>
              Divider(height: 1, thickness: 1, color: DshColors.line),
          itemBuilder: (_, i) {
            final m = models[i];
            final isPicked = picked.contains(m.id);
            final isAlready = already.contains(m.id);
            final ctx = formatContextLength(m.contextLength);
            return ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: const EdgeInsets.symmetric(horizontal: 6),
              leading: Checkbox(
                value: isPicked || isAlready,
                onChanged: isAlready ? null : (_) => onTap(m.id),
              ),
              title: Text(
                m.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color:
                      m.openAiCompatible ? DshColors.text : DshColors.textFaint,
                  fontSize: 13,
                ),
              ),
              // 「可看图」要标出来（用户 2026-10-16 问"deepseek 的视觉模型为什么不抓"）——
              // 视觉能力现在是**并进普通模型**里的（DeepSeek 的 `deepseek-flash` 就是），
              // 不标的话用户根本不知道哪条能收图片。
              subtitle: Text(
                <String>[
                  if (m.acceptsImage) context.tr('可看图'),
                  m.id,
                  if (ctx.isNotEmpty) ctx,
                  if (isAlready) context.tr('已在我的模型里'),
                  if (!m.openAiCompatible)
                    context.tr('仅支持 /messages 协议，本 App 用 OpenAI 兼容协议，选它可能调不通'),
                ].join(' · '),
                maxLines: 2,
                style: DshFonts.code(
                  color: DshColors.textFaint,
                  fontSize: 10.5,
                  height: 1.4,
                ),
              ),
              onTap: isAlready ? null : () => onTap(m.id),
            );
          },
        ),
      ),
    );
  }

  Widget _cField({
    required TextEditingController controller,
    required String label,
    String? hint,
    String? helper,
    bool obscure = false,
    /// 用来**实时刷新**联动显示（例如下面那个"最终会用哪个 provider id"）。
    ValueChanged<String>? onChanged,
  }) {
    return TextField(
      controller: controller,
      onChanged: onChanged,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: !obscure,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
        helperMaxLines: 3,
        helperStyle:
            TextStyle(color: DshColors.textFaint, fontSize: 10.5, height: 1.4),
        labelStyle: TextStyle(color: DshColors.textDim, fontSize: 12.5),
        floatingLabelStyle: TextStyle(color: DshColors.accent, fontSize: 12.5),
        isDense: true,
      ),
    );
  }
}

// ══════════════════════════════════════════════════════════════════════
// 下面几个是**纯函数**（不依赖 State）：配置的合并/兜底规则集中在这里，
// 界面代码只负责调用，免得同一个不变量在几处各写一遍。
// ══════════════════════════════════════════════════════════════════════

/// 用新的 providers / models / groups 拼一份配置，并把 `selected` 修到
/// **真实存在**的那一项上。
///
/// 这是"删到空 / 删掉默认项"的安全网：`selected` 指向不存在的 route 时，
/// 对话页会拿一个空路由去跑。失效就顺延到第一个模型，其次第一个轮换池。
ConfiguredConfig _withSelection({
  required List<ProviderSpec> providers,
  required List<ModelSpec> models,
  required List<RotationGroupSpec> groups,
  String? keep,
}) {
  final valid = <String>{
    for (final m in models) m.route,
    for (final g in groups) g.route,
  };
  final cur = (keep ?? '').trim();
  final String? selected = valid.contains(cur)
      ? cur
      : (models.isNotEmpty
          ? models.first.route
          : (groups.isNotEmpty ? groups.first.route : null));
  return ConfiguredConfig(
    version: ConfiguredModels.currentVersion,
    providers: providers,
    models: models,
    groups: groups,
    selected: selected,
  );
}

/// 把「这个厂家 + 它的模型」**upsert** 进整份配置。
///
/// 不变量（这是"配了第二家就把第一家覆盖掉"那个 bug 的正解，别弄丢）：
///   * `providers`：id 相同就**就地替换**（不是追加第二份、也不改名），
///     id 不存在才追加到末尾；
///   * `models`：只替换 `provider == spec.id` 的那一段，
///     **其它厂家的模型原样保留**；
///   * `groups`：**原样透传** —— 轮换池绝不能因为配模型而丢；
///   * `selected`：仍然存在就保留，失效则由 [_withSelection] 顺延。
ConfiguredConfig _upsertProvider({
  required ConfiguredConfig old,
  required ProviderSpec spec,
  required List<ModelSpec> models,
  String? preferSelected,
}) {
  final pid = spec.id;
  final at = old.providers.indexWhere((p) => p.id == pid);
  final providers = <ProviderSpec>[
    for (var i = 0; i < old.providers.length; i++)
      if (i == at) spec else old.providers[i],
    if (at < 0) spec,
  ];
  // 该厂家原有的模型整段换成这次给的；其它厂家的原样夹带过来
  final next = <ModelSpec>[];
  var placed = false;
  for (final m in old.models) {
    if (m.provider == pid) {
      if (!placed) {
        next.addAll(models);
        placed = true;
      }
      continue;
    }
    next.add(m);
  }
  if (!placed) next.addAll(models);
  return _withSelection(
    providers: providers,
    models: next,
    groups: old.groups,
    keep: preferSelected ?? old.selected,
  );
}

/// 本机模型（`local/xxx`）**不许**进轮换池 —— 用户 2026-10-12 的要求。
///
/// 原话：「轮换池不要进本地大模型」。落地口径：轮换池是给**云端**模型排队用的，
/// 本机模型只在手机上跑，把它排进池子既没有意义（它不需要"失败了换一个"），
/// 还会让池子里的云端成员被本机模型拖慢。
///
/// ⚠️ 这条**推翻了更早的一个要求**：旧代码在候选列表里专门给本机模型留了一行，
/// 注释写着「用户明确要求"能把它加进池子"」。所以判断必须**同时**在
/// 候选列表、点击入口、落盘三处生效，并且要把**已经躺在池子里的**真的移出去。
bool _poolAcceptsRoute(String route) =>
    !route.startsWith('${LocalModelSpec.providerId}/');

/// 滤掉一组成员里的本机模型（不改原列表）。
List<String> _stripLocalFromPool(List<String> members) => <String>[
      for (final m in members)
        if (_poolAcceptsRoute(m)) m,
    ];

/// 从**所有**池子里剔掉本机模型 —— 打开本页时做一次，用于收拾老配置。
///
/// 语义与 [_pruneGroups] 一致：剔空的池子**整个删掉**（只留一个成员被剔光的池子
/// 等于"选中就必然失败"），并在提示里如实说清楚动了哪些。
({List<RotationGroupSpec> groups, List<String> touched, int removed})
    _stripLocalFromPools(List<RotationGroupSpec> groups) {
  final touched = <String>[];
  var removed = 0;
  final out = <RotationGroupSpec>[];
  for (final g in groups) {
    final keep = _stripLocalFromPool(g.members);
    if (keep.length == g.members.length) {
      out.add(g);
      continue;
    }
    if (keep.isEmpty) {
      removed++;
      touched.add('${g.name}（整个池子只剩本机模型，已删）');
      continue;
    }
    removed += g.members.length - keep.length;
    touched.add('${g.name}（${g.members.length}→${keep.length}）');
    out.add(g.copyWith(members: keep));
  }
  return (groups: out, touched: touched, removed: removed);
}

/// 从所有池子里剔除**已经失效**的成员（模型被删 / 厂家被删时用）。
///
/// 为什么要剔：代理拿到不存在的成员会直接跳过，但界面上留一条"永远不会被尝试"
/// 的成员是骗人的；成员被剔光的池子也只剩"选中就必然失败"，所以连池子一起删掉，
/// 并在提示里如实说清楚。
({List<RotationGroupSpec> groups, List<String> touched, List<String> removed})
    _pruneGroups(
  List<RotationGroupSpec> groups,
  bool Function(String route) dead,
) {
  final touched = <String>[];
  final removed = <String>[];
  final out = <RotationGroupSpec>[];
  for (final g in groups) {
    final keep = <String>[
      for (final m in g.members)
        if (!dead(m)) m,
    ];
    if (keep.length == g.members.length) {
      out.add(g);
      continue;
    }
    if (keep.isEmpty) {
      removed.add(g.name);
      continue;
    }
    touched.add('${g.name}（${g.members.length}→${keep.length}）');
    out.add(g.copyWith(members: keep));
  }
  return (groups: out, touched: touched, removed: removed);
}

/// 把 URL 归一化后比较（去空白、去尾部斜杠、忽略大小写）——
/// 用户手抄的地址常常多个斜杠，不能因为一个 `/` 就认不出是同一档端点。
String _normalizeUrl(String url) {
  final t = url.trim().toLowerCase();
  return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
}


/// 「备用 Key」（多账号）—— Agnes 的生图/生视频专用。
///
/// ## 为什么要有它（用户 2026-10-11 反馈）
///
/// 「Agnes 生图/生视频经常 429 或者排队」。限流与额度是**按账号**算的：
/// 同一个账号下多建几把 Key **共享同一份配额**，加多少都没用；
/// **只有另一个账号的 Key 才能真的加容量** —— 一把被限流时立刻换另一把继续。
/// 所以这个区块必须把"多账号才有用"这句话写在脸上，否则用户会白折腾。
///
/// 主 Key 仍然在「API Key」那一栏（行为完全不变）；这里存的是**额外的**那些。
/// 两者都会注入 node 环境（`AGNES_API_KEY` + `AGNES_API_KEYS`），
/// 由 `assets/toolbox/agnes-retry.mjs` 在 429 时轮换。
///
/// ⚠️ 界面**永不显示**已保存 Key 的内容（安全区里的东西读出来只用来判断"有几把"），
/// 只显示序号 —— 免得录屏/截图把 Key 带出去。
class _BackupKeysBlock extends StatefulWidget {
  const _BackupKeysBlock({required this.providerId});

  final String providerId;

  @override
  State<_BackupKeysBlock> createState() => _BackupKeysBlockState();
}

class _BackupKeysBlockState extends State<_BackupKeysBlock> {
  List<String> _extras = <String>[];
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final list = await ProviderKeys.readExtras(widget.providerId);
    if (!mounted) return;
    setState(() {
      _extras = list;
      _loading = false;
    });
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _add() async {
    final ctl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('添加另一把 Key（另一个账号）')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              context.tr('请填**另一个账号**的 Key —— 同一账号多建几把共享同一份配额，加了也没用。'),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.45),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: ctl,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'API Key',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(context.tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('保存')),
          ),
        ],
      ),
    );
    final typed = ctl.text;
    ctl.dispose();
    if (ok != true) return;
    setState(() => _busy = true);
    final err = await ProviderKeys.addExtra(widget.providerId, typed);
    await _reload();
    if (!mounted) return;
    setState(() => _busy = false);
    // 存储层返回的是**错误码**（那个文件不被 i18n 门禁扫描），文案在这里出。
    final msg = switch (err) {
      null => context.tr('已添加。生图/生视频被限流时会自动换用这一把。'),
      'empty' => context.tr('Key 不能为空'),
      'is-primary' => context.tr('这就是当前那把主 Key，不用再加一遍'),
      'duplicate' => context.tr('这把 Key 已经在列表里了'),
      _ => err,
    };
    _toast(msg);
  }

  Future<void> _remove(int index) async {
    setState(() => _busy = true);
    await ProviderKeys.removeExtra(widget.providerId, index);
    await _reload();
    if (!mounted) return;
    setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Text(context.tr('正在读取备用 Key…'),
            style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
      );
    }
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.radius(9)),
        border: Border.all(color: DshColors.line, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.vpn_key_outlined, size: 14, color: DshColors.textDim),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  context.tr('备用 Key（多账号）· 已添加 {0} 把', ['${_extras.length}']),
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 12,
                      fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          DshRichText(
            context.tr('生图/生视频经常遇到 429（限流）或排队时，多一把 Key 就能在被限流时'
                '**自动换另一把**继续。注意：限流按**账号**算 —— **同一个账号**多建几把 Key '
                '共享同一份配额，加了也没用，必须是**另一个账号**的 Key。'),
            style:
                TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.45),
          ),
          if (_extras.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            for (var i = 0; i < _extras.length; i++)
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      context.tr('备用 Key {0}（内容不显示）', ['${i + 2}']),
                      style: TextStyle(color: DshColors.textDim, fontSize: 11),
                    ),
                  ),
                  TextButton(
                    onPressed: _busy ? null : () => _remove(i),
                    style: TextButton.styleFrom(foregroundColor: DshColors.err),
                    child: Text(context.tr('删除')),
                  ),
                ],
              ),
          ],
          const SizedBox(height: 4),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _add,
              icon: const Icon(Icons.add, size: 16),
              label: Text(context.tr('添加另一把 Key')),
            ),
          ),
        ],
      ),
    );
  }
}
