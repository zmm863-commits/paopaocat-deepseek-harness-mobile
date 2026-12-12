part of '../model_settings_panel.dart';

// custom_provider：模型设置面板的一段连续功能（0.88，E2 第二批）。
// 按连续区间整段搬（两端都是方法起点，避开 build 与类结尾）。
extension _MspCustomProvider on _ModelSettingsPanelState {

  /// `models.json` 里**不属于内置清单**的厂家 = 用户自己添加的。
  ///
  /// 排除两类，它们不是"用户添加的"：
  ///   * 内置预设（[myModelProviders]）—— 由上面那圈渲染；
  ///   * App 自己提供凭据的虚拟厂家（`zen` / `local` / `polli`）—— 它们各自
  ///     有开关（免费通道 / 本机模型），列在这里会让用户误以为要填 Key。
  List<ProviderSpec> _customProviders() {
    final builtin = myModelProviders().map((p) => p.id).toSet();
    return <ProviderSpec>[
      for (final p in _cfg.providers)
        if (!builtin.contains(p.id) &&
            !ConfiguredModels.appProvidedCredentialIds.contains(p.id))
          p,
    ];
  }

  /// 把自定义厂家包成 [ModelProvider] —— **只为复用那条模型行**
  /// （[_registeredModelRow] 只读 id/name，落盘时 `_specFor` 会按 id 回配置里
  /// 取**原始记录**，所以 `api` 等字段不会被这个包装丢掉）。
  ModelProvider _asModelProvider(ProviderSpec p) => ModelProvider(
        id: p.id,
        name: p.label,
        baseUrl: p.baseUrl,
        keyHint: '',
        modelsPath: '/models',
      );

  /// 自定义厂家卡：**只做三件事** —— 看它在、改它的 Key、删它或它下面的模型。
  ///
  /// 为什么不直接复用内置卡 [_providerCard]：那张卡的展开态是"介绍 → 去注册 →
  /// 获取模型 → 填 Key → 测试并保存"，其中保存那一步会按**内置预设**重写
  /// provider 记录。而自定义厂家的 `api`（`openai-completions` / `anthropic`）
  /// 是用户当初选的 —— 走那条路会把协议改回默认值，静默弄坏别人正在用的配置。
  /// 这里宁可能力少一点，也不碰那份记录。
  Widget _customProviderCard(ProviderSpec p) {
    final cardKey = 'custom:${p.id}';
    final open = _openProvider == cardKey;
    final mine = _modelsOf(p.id);
    final ready = _keyReady[p.id] ?? false;
    // 「不可用」= 地址为空，或一个模型都没有。这种厂家留着会让整个模型服务
    // 都用不了（2026-11-05 真机事故），所以边框、徽标、地址行三处一起标红。
    final broken = p.baseUrl.trim().isEmpty || mine.isEmpty;
    final badge = broken
        ? context.tr('不可用')
        : (ready ? context.tr('已配 Key') : context.tr('未配 Key'));
    final badgeColor = broken ? DshColors.err
        : (ready ? DshColors.ok : DshColors.err);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: DshColors.panel(
        radius: 11,
        color: DshColors.surfaceHigh,
        borderColor: broken
            ? DshColors.err
            : (open ? DshColors.accent : DshColors.line),
        glow: false,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() => _openProvider = open ? null : cardKey),
            borderRadius: BorderRadius.circular(DshMetrics.radius(11)),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(11, 10, 6, 10),
              child: Row(
                children: [
                  Icon(
                    open ? Icons.expand_more : Icons.chevron_right,
                    size: 16,
                    color: open ? DshColors.accent : DshColors.textDim,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: open ? DshColors.accent : DshColors.text,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          p.baseUrl.trim().isEmpty
                              ? context.tr('（地址为空 —— 必须删掉或补上地址）')
                              : p.baseUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DshFonts.code(
                              color: p.baseUrl.trim().isEmpty
                                  ? DshColors.err
                                  : DshColors.textFaint,
                              fontSize: 9.5),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Text(
                      context.tr('{0} 个模型', [mine.length]),
                      style:
                          TextStyle(color: DshColors.textFaint, fontSize: 10.5),
                    ),
                  ),
                  _pill(context.tr('自定义'), color: DshColors.textDim),
                  const SizedBox(width: 6),
                  _pill(badge, color: badgeColor),
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(11, 0, 11, 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (mine.isEmpty)
                    Text(
                      context.tr('这家下面还没有模型。到「添加模型」里重新填一次就能补上。'),
                      style: TextStyle(color: DshColors.textDim, fontSize: 11),
                    )
                  else
                    for (final m in mine) _registeredModelRow(_asModelProvider(p), m),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      TextButton.icon(
                        onPressed: _anyBusy ? null : () => _editCustomKey(p),
                        icon: const Icon(Icons.key_outlined, size: 16),
                        label: Text(context.tr('改 Key'),
                            style: const TextStyle(fontSize: 11.5)),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _anyBusy ? null : () => _deleteCustomProvider(p),
                        icon: Icon(Icons.delete_outline,
                            size: 16, color: DshColors.err),
                        label: Text(
                          context.tr('删除这个厂家'),
                          style: TextStyle(fontSize: 11.5, color: DshColors.err),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 改自定义厂家的 Key。
  ///
  /// 只写安全区（[ProviderKeys]），**不碰** `models.json` 里那条 provider 记录 ——
  /// 地址、协议、标签都保持原样。
  Future<void> _editCustomKey(ProviderSpec p) async {
    if (_anyBusy) return;
    final current = await ProviderKeys.read(p.id) ?? '';
    if (!mounted) return;
    final ctl = TextEditingController(text: current);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('改「{0}」的 Key', [p.label])),
        content: TextField(
          controller: ctl,
          autofocus: true,
          obscureText: true,
          decoration: InputDecoration(
            hintText: context.tr('粘贴这个厂家的 API Key'),
            helperText: p.baseUrl,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(context.tr('取消')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('保存')),
          ),
        ],
      ),
    );
    if (saved != true) return;
    final v = ctl.text.trim();
    try {
      if (v.isEmpty) {
        await ProviderKeys.delete(p.id);
      } else {
        await ProviderKeys.write(p.id, v);
      }
      if (!mounted) return;
      setState(() => _keyReady[p.id] = v.isNotEmpty);
      _toast(v.isEmpty
          ? context.tr('已清空 {0} 的 Key', [p.label])
          : context.tr('已保存 {0} 的 Key', [p.label]));
      debugPrint('[dsh-model-panel] 自定义厂家 Key 已${v.isEmpty ? '清空' : '更新'}：provider=${p.id}');
    } catch (e) {
      if (!mounted) return;
      _toast(context.tr('保存失败：{0}', ['$e']));
    }
  }

  /// 删掉一个自定义厂家：它的模型、它的 Key、以及**池子里引用它们的成员**。
  Future<void> _deleteCustomProvider(ProviderSpec p) async {
    if (_anyBusy) return;
    final mine = _modelsOf(p.id);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('删除「{0}」？', [p.label])),
        content: Text(context.tr(
            '它下面的 {0} 个模型会一起删掉；用到它们的轮换池会把这几条剔除。'
            '这一步不能撤销。', [mine.length])),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(context.tr('取消')),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('删除'),
                style: TextStyle(color: DshColors.err)),
          ),
        ],
      ),
    );
    if (ok != true) return;

    await _deleteProviderSilently(p, confirm: true);
  }

  /// 真正的落盘删除：**不弹确认框、不碰 busy 守卫**，由调用方负责这两件事。
  ///
  /// 为什么拆出来（2026-11-05）：「一键清理」要在一次确认后连删多个厂家。
  /// 如果复用 [_deleteCustomProvider]，会连弹 N 个确认框；而且它开头的
  /// `if (_anyBusy) return;` 配合内部 `_deleting=true`，会让循环里第二次
  /// 调用被守卫直接吃掉 —— 删了第一个，后面的全静默跳过。
  ///
  /// [confirm] = true 时成功后弹「已删除」提示（单个删除走这条）；
  /// 一键清理在外层统一弹一条汇总，所以传 false。
  Future<void> _deleteProviderSilently(ProviderSpec p,
      {required bool confirm}) async {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final mine = _modelsOf(p.id);
    setState(() => _deleting = true);
    try {
      final old = ConfiguredModels.readConfig(widget.filesDir);
      final routes = mine.map((m) => m.route).toSet();
      final models = <ModelSpec>[
        for (final x in old.models)
          if (!routes.contains(x.route)) x,
      ];
      final providers = <ProviderSpec>[
        for (final x in old.providers)
          if (x.id != p.id) x,
      ];
      final pruned = _pruneGroups(old.groups, (r) => routes.contains(r));
      final next = _withSelection(
        providers: providers,
        models: models,
        groups: pruned.groups,
        keep: old.selected,
      );
      await ProviderKeys.delete(p.id);
      await ConfiguredModels.saveConfig(filesDir: widget.filesDir, config: next);
      debugPrint('[dsh-model-panel] 已删除自定义厂家 ${p.id}'
          '（${mine.length} 个模型；'
          '${pruned.touched.isEmpty ? '池子未受影响' : '受影响的池子：${pruned.touched.join('、')}'}）');
      if (mounted) setState(() => _openProvider = null);
      await widget.onModelChanged();
      if (confirm) {
        messenger.showSnackBar(SnackBar(
          content: Text(tr('已删除「{0}」和它下面的 {1} 个模型',
              [p.label, '${mine.length}'])),
        ));
      }
    } catch (e) {
      debugPrint('[dsh-model-panel] 删除自定义厂家失败：$e');
      messenger.showSnackBar(
          SnackBar(content: Text(tr('删除失败：{0}',['$e']))));
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  /// 一张内置厂家卡：收起态一行，展开态是整段配置流程。
  Widget _providerCard(ModelProvider p) {
    final rt = _rtOf(p);
    final open = _openProvider == p.id;
    final ready = _keyReady[p.id] ?? false;
    final mine = _modelsOf(p.id);
    // 内置厂家也可能被一条坏记录拖垮（地址被清空 / 0 模型）—— 2026-11-05
    // 用户那个撞 id 的 `com` 就是这种：卡片上看着是内置预设，配置里却是空的。
    final saved = _cfg.providerOf(p.id);
    final broken = saved != null &&
        (saved.baseUrl.trim().isEmpty || mine.isEmpty);
    final (String badge, Color badgeColor) = broken
        ? (context.tr('不可用'), DshColors.err)
        : rt.testedOk
            ? (context.tr('已测试通过'), DshColors.ok)
            : ready
                ? (context.tr('已配 Key'), DshColors.ok)
                : (context.tr('未配 Key'), DshColors.err);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: DshColors.panel(
        radius: 11,
        color: DshColors.surfaceHigh,
        borderColor: broken
            ? DshColors.err
            : (open ? DshColors.accent : DshColors.line),
        glow: false,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 收起态：就一行 —— 厂家名 + 状态徽标 + 展开箭头 ──────────────
          Semantics(
            button: true,
            label: context.tr('{0}，{1}，{2} 个模型，{3}',
                [p.name, badge, mine.length, open ? '收起' : '展开']),
            container: true,
            child: InkWell(
              onTap: () => setState(() {
                _openProvider = open ? null : p.id;
                // 换一张卡就把上一张的拉取结果丢掉，免得张冠李戴
                _fetchedFor = null;
                _fetched = const <FetchedModel>[];
                _picked.clear();
                _fetchError = null;
                _fetchNotice = null;
                rt.error = null;
                rt.notice = null;
              }),
              borderRadius: BorderRadius.circular(DshMetrics.radius(11)),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(11, 10, 6, 10),
                child: Row(
                  children: [
                    Icon(
                      open ? Icons.expand_more : Icons.chevron_right,
                      size: 16,
                      color: open ? DshColors.accent : DshColors.textDim,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        p.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: open ? DshColors.accent : DshColors.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (mine.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Text(
                          context.tr('{0} 个模型', [mine.length]),
                          style: TextStyle(
                              color: DshColors.textFaint, fontSize: 10.5),
                        ),
                      ),
                    _pill(badge, color: badgeColor),
                    const SizedBox(width: 8),
                  ],
                ),
              ),
            ),
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(11, 0, 11, 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Divider(height: 14, thickness: 0.6, color: DshColors.divider),
                  // ① 一句话介绍：这家是什么、适合谁
                  DshRichText(
                    p.intro ??
                        p.note ??
                        context.tr('内置厂家：端点已预填，你只需要填 API Key。'),
                    style: TextStyle(
                      color: DshColors.textDim,
                      fontSize: 11.5,
                      height: 1.6,
                    ),
                  ),
                  // Agnes 的免费口径必须照抄官方的限定（"当前/限时免费"，
                  // 不是"永久免费"）—— 这是诚实性要求。
                  if (p.id == AgnesBuiltin.providerId) ...[
                    const SizedBox(height: 8),
                    _infoBox(AgnesBuiltin.freeNote),
                  ],
                  // ② MiMo 才有的两档端点切换（内置地址不给用户手填，只给一键切换）
                  if (p.hasEndpointVariants) ...[
                    const SizedBox(height: 12),
                    _endpointChooser(p, rt),
                  ],
                  const SizedBox(height: 12),
                  // ③ 去注册 / 充值
                  _providerLinkRow(p),
                  // ④ 获取模型（Agnes 不要这一行 —— 用户的原话是"Agnes 只要…"）
                  if (p.id != AgnesBuiltin.providerId) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: rt.busy ? null : () => _fetchModels(p),
                          icon: rt.busy
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.cloud_download_outlined,
                                  size: 16),
                          label: Text(rt.busy
                              ? context.tr('获取中…')
                              : context.tr('获取模型')),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            context.tr('列表里没有你想要的，就点它拉一次再勾选。'),
                            style: TextStyle(
                              color: DshColors.textFaint,
                              fontSize: 10.5,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_fetchedFor == p.id && _fetchNotice != null) ...[
                      const SizedBox(height: 8),
                      _noticeBox(_fetchNotice!, true),
                    ],
                    if (_fetchedFor == p.id && _fetchError != null) ...[
                      const SizedBox(height: 8),
                      _errorBox(_fetchError!),
                    ],
                    if (_fetchedFor == p.id && _fetched.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _fetchedList(
                        models: _fetched,
                        onTap: (id) => setState(() {
                          if (!_picked.add(id)) _picked.remove(id);
                        }),
                        picked: _picked,
                        already: <String>{
                          for (final m in mine) m.id,
                        },
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: (rt.busy || _picked.isEmpty)
                            ? null
                            : () => _addPicked(p),
                        icon: const Icon(Icons.playlist_add, size: 16),
                        label: Text(
                          _picked.isEmpty
                              ? context.tr('勾选上面的模型（可多选）')
                              : context
                                  .tr('把勾选的 {0} 个加入我的模型', [_picked.length]),
                        ),
                      ),
                    ],
                  ],
                  const SizedBox(height: 12),
                  // ⑤ 一行提示：只需要填 API Key
                  _rowHint(context.tr('只需要填 API Key'),
                      context.tr('地址已经内置好了 —— 不用你填端点。')),
                  const SizedBox(height: 8),
                  // ⑥ Key 输入框
                  _keyField(p),
                  // ⑥b 备用 Key（多账号）：只有 Agnes 的生图/生视频会用到多把 Key，
                  //     所以只在这一张卡里显示。限流按**账号**算 —— 同一账号多建几把
                  //     共享同一份配额，界面上必须把这句话说清楚，否则用户白忙。
                  if (p.id == AgnesBuiltin.providerId) ...<Widget>[
                    const SizedBox(height: 10),
                    _BackupKeysBlock(providerId: p.id),
                  ],
                  const SizedBox(height: 10),
                  // ⑦ 测试并保存
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: rt.busy ? null : () => _testAndSave(p),
                      icon: rt.busy
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.verified_outlined, size: 17),
                      label: Text(rt.busy
                          ? context.tr('正在测试并保存…')
                          : context.tr('测试并保存')),
                    ),
                  ),
                  if (rt.error != null) ...[
                    const SizedBox(height: 10),
                    _errorBox(rt.error!),
                  ],
                  if (rt.notice != null) ...[
                    const SizedBox(height: 10),
                    _noticeBox(rt.notice!, rt.noticeOk),
                  ],
                  if (mine.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      context.tr(
                          '这家已经登记的模型（{0} 个）—— 会话的模型面板里能选的就是它们：', [mine.length]),
                      style:
                          TextStyle(color: DshColors.textDim, fontSize: 11.5),
                    ),
                    const SizedBox(height: 6),
                    for (final m in mine) _registeredModelRow(p, m),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 一行「只需要填 API Key」的提示（用户原话就是这句）。
  Widget _rowHint(String title, String note) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.key_outlined, size: 14, color: DshColors.accent),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$title　',
                    style: TextStyle(
                      color: DshColors.text,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  TextSpan(
                    text: note,
                    style: TextStyle(color: DshColors.textFaint, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ],
      );

  Widget _keyField(ModelProvider p) => TextField(
        controller: _keyCtrl(p.id),
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          labelText: 'API Key',
          hintText: p.keyHint,
          helperText: context.tr(
              '只存本机安全区（Android Keystore）：不写进 models.json、不进日志、界面上也读不出来；填完点「测试并保存」。'),
          helperMaxLines: 3,
          helperStyle: TextStyle(
              color: DshColors.textFaint, fontSize: 10.5, height: 1.4),
          labelStyle: TextStyle(color: DshColors.textDim, fontSize: 12.5),
          floatingLabelStyle:
              TextStyle(color: DshColors.accent, fontSize: 12.5),
          isDense: true,
        ),
      );

  Widget _providerLinkRow(ModelProvider p) {
    final hasKeyUrl = (p.keyUrl ?? '').trim().isNotEmpty;
    final hasTopUp = (p.topUpUrl ?? '').trim().isNotEmpty;
    if (!hasKeyUrl && !hasTopUp) {
      return Text(
        context.tr('这家没有内置的注册地址 —— 去它的官网申请 Key 就行。'),
        style: TextStyle(color: DshColors.textFaint, fontSize: 11),
      );
    }
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        if (hasKeyUrl)
          _linkButton(
            icon: Icons.open_in_new,
            label: context.tr('去注册 / 申请 Key'),
            onTap: () =>
                _openUrl(p.keyUrl, context.tr('{0} 注册 / 申请 Key', [p.name])),
          ),
        if (hasTopUp)
          _linkButton(
            icon: Icons.account_balance_wallet_outlined,
            label: context.tr('充值'),
            onTap: () => _openUrl(p.topUpUrl, context.tr('{0} 充值', [p.name])),
          ),
      ],
    );
  }

  Widget _linkButton({
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    return OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 11.5)),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        minimumSize: const Size(0, 30),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }

  /// 多套端点的两档切换（只有 MiMo 有）。
  ///
  /// 用户方案：「内置厂家的地址一律不要让用户填」—— 所以这里**不给输入框**，
  /// 只给两档按钮，点一下把端点换掉（地址仍然全是我们内置的实测值）。
  Widget _endpointChooser(ModelProvider p, _Runtime rt) {
    final current = _normalizeUrl(rt.baseUrl);
    ProviderEndpoint? picked;
    for (final e in p.endpoints) {
      if (_normalizeUrl(e.baseUrl) == current) picked = e;
    }
    final shown = picked ?? p.endpoints.first;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr('端点（这家有两套，点一下切换；选错会 401/404）'),
          style: TextStyle(color: DshColors.textDim, fontSize: 11.5),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final e in p.endpoints)
              _chip(
                label: e.label,
                selected: picked != null && e.label == picked.label,
                onTap: () => setState(() {
                  rt.baseUrl = e.baseUrl;
                  rt.notice =
                      context.tr('端点已切到「{0}」：{1}', [e.label, e.baseUrl]);
                  rt.noticeOk = true;
                  rt.error = null;
                  rt.testedOk = false;
                  _fetchedFor = null;
                  _fetched = const <FetchedModel>[];
                  _fetchNotice = null;
                  _fetchError = null;
                }),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          shown.note ?? context.tr('已选：{0}', [shown.label]),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
        const SizedBox(height: 2),
        Text(
          shown.baseUrl,
          style: DshFonts.code(color: DshColors.textFaint, fontSize: 10.5),
        ),
      ],
    );
  }

  /// 一条"已登记"的模型：显示名 + route + 上下文长度 + 设为默认 / 删除。
  ///
  /// [p] 传的是这张卡对应的**内置预设**（[ModelProvider]）；删除时要落盘的是
  /// 配置里那个 [ProviderSpec]（拿不到就按预设现造一个，语义一样）。
  Widget _registeredModelRow(ModelProvider p, ModelSpec m) {
    final isDefault = (_cfg.selected ?? '').trim() == m.route;
    final ctx = formatContextLength(m.context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        children: [
          Icon(
            isDefault
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked,
            size: 14,
            color: isDefault ? DshColors.accent : DshColors.textFaint,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  m.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDefault ? DshColors.accent : DshColors.text,
                    fontSize: 12,
                    fontWeight: isDefault ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
                Text(
                  <String>[
                    m.route,
                    if (ctx.isNotEmpty) ctx,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      DshFonts.code(color: DshColors.textFaint, fontSize: 10),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: (isDefault || _anyBusy)
                ? null
                : () => _setDefaultRoute(m.route),
            child: Text(
              isDefault ? context.tr('默认') : context.tr('设为默认'),
              style: const TextStyle(fontSize: 11.5),
            ),
          ),
          IconButton(
            tooltip: context.tr('删除这条模型'),
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.delete_outline, size: 16, color: DshColors.err),
            onPressed: _anyBusy ? null : () => _deleteModel(_specFor(p), m),
          ),
        ],
      ),
    );
  }

  /// 一个内置厂家在 `models.json` 里的那条记录（没写过就按预设现造）。
  ProviderSpec _specFor(ModelProvider p) =>
      _cfg.providerOf(p.id) ??
      ConfiguredModels.provider(
        id: p.id,
        label: p.name,
        baseUrl: _rtOf(p).baseUrl,
      );

  bool get _anyBusy =>
      _poolBusy || _cBusy || _deleting || _rt.values.any((r) => r.busy);

  // ------------------------------------------------- 获取模型 / 加入我的模型

  Future<void> _fetchModels(ModelProvider p) async {
    final rt = _rtOf(p);
    if (rt.busy) return;
    final key = await _effectiveKey(p.id, _keyCtrl(p.id));
    if (!mounted) return;
    if (key.isEmpty) {
      setState(() {
        _fetchedFor = p.id;
        _fetched = const <FetchedModel>[];
        _fetchNotice = null;
        _fetchError = ApiErrorText(
          zh: context.tr(
              '获取模型列表需要 API Key：先在上面填好 Key 再点「获取模型」。（实测这四家的 /models 都要鉴权，不带 Key 一律 401。）'),
        );
      });
      return;
    }
    setState(() {
      rt.busy = true;
      _fetchedFor = p.id;
      _fetched = const <FetchedModel>[];
      _fetchError = null;
      _fetchNotice = null;
      _picked.clear();
    });
    final result = await fetchModelList(
      provider: _draft(p, rt.baseUrl),
      apiKey: key,
    );
    if (!mounted) return;
    setState(() {
      rt.busy = false;
      if (result.ok) {
        _fetched = result.models;
        _fetchNotice = context.tr(
            '拉到 {0} 个模型 —— 勾好再一次性加入，不会有上限、也不会顶掉别家。', [result.models.length]);
      } else {
        _fetchError = result.error;
      }
    });
    debugPrint(
      '[dsh-model-panel] 获取模型：厂家=${p.id} 结果=${result.ok ? '成功 ${result.models.length} 个' : '失败 ${result.error?.zh ?? ''}'}',
    );
  }

  /// 把勾选的模型**一次性** upsert 进 models.json，并立刻通知会话侧。
  Future<void> _addPicked(ModelProvider p) async {
    final rt = _rtOf(p);
    if (rt.busy || _picked.isEmpty) return;
    setState(() => rt.busy = true);
    final old = ConfiguredModels.readConfig(widget.filesDir);
    final before = old.models.where((m) => m.provider == p.id).length;
    // 保存顺序也按「free 优先」——`models.json` 里的顺序就是界面上看到的顺序。
    final add = sortModelsFreeFirst(
      <ModelSpec>[
        for (final f in _fetched)
          if (_picked.contains(f.id) &&
              !old.models.any((m) => m.provider == p.id && m.id == f.id))
            ModelSpec(
                provider: p.id,
                id: f.id,
                name: f.label,
                context: f.contextLength),
      ],
      idOf: (m) => m.id,
      nameOf: (m) => m.name,
    );
    final next = _upsertProvider(
      old: old,
      spec: ConfiguredModels.provider(
        id: p.id,
        label: p.name,
        baseUrl: rt.baseUrl,
      ),
      models: <ModelSpec>[
        for (final m in old.models)
          if (m.provider == p.id) m,
        ...add,
      ],
      preferSelected: old.selected,
    );
    await ConfiguredModels.saveConfig(filesDir: widget.filesDir, config: next);
    final after = next.models.where((m) => m.provider == p.id).length;
    debugPrint(
      '[dsh-model-panel] 「加入我的模型」已写盘：厂家=${p.id} $before→$after 个模型；'
      '全文 ${next.providers.length} 个厂家 / ${next.models.length} 个模型 / '
      '${next.groups.length} 个轮换池',
    );
    // 让会话侧立刻看见（重读 models.json + 重写 overlay + 重建 runtime）
    await widget.onModelChanged();
    await _syncLegacyKeys(next);
    debugPrint('[dsh-model-panel] onModelChanged 已返回（overlay 已重写、会话已重读清单）');
    if (!mounted) return;
    setState(() {
      rt.busy = false;
      rt.noticeOk = true;
      rt.error = null;
      rt.notice = add.isEmpty
          ? context.tr('勾选的这些已经在「我的模型」里了，没有重复写。')
          : context.tr(
              '已加入 {0} 个模型（这家现在共 {1} 个）—— 会话的模型面板里立刻能选。', [add.length, after]);
      _picked.clear();
      _fetchNotice = null;
    });
    await _reload();
  }

  // -------------------------------------------------「测试并保存」（核心链路）

  /// 内置厂家：填 Key → 测试并保存。数据流见类注释（Key → 模型 → 落盘 → 通知 → 测试）。
  Future<void> _testAndSave(ModelProvider p) async {
    final rt = _rtOf(p);
    if (rt.busy) return;
    final pid = p.id;
    final base = rt.baseUrl;
    // Key 输入框**刻意不回显**安全区里的值（只装用户这次敲的）。所以这里留空时
    // 回落到安全区里已经存好的那把 —— 与「获取模型」的 [_effectiveKey] 同一口径。
    //
    // 为什么必须回落：用户重开这张卡再点「测试并保存」是很自然的动作（比如想在
    // 会话里看到这家），此时输入框必然是空的。把空串直接当"没填 Key"就会把一个
    // 已经配好的用户挡在一个他没法照做的提示上 —— 那正是"我明明填了却用不了"的
    // 那一类死路。
    final typed = _keyCtrl(pid).text.trim();
    final key =
        typed.isNotEmpty ? typed : (await ProviderKeys.read(pid))?.trim() ?? '';
    // ⚠️ 上面那行是 await（读安全区）—— 审计列的 4 处缺失 mounted 守卫之一。
    // 不补的话：用户点了按钮就切走 → dispose 之后下面两个 setState 都会抛。
    if (!mounted) return;
    final usingStored = typed.isEmpty && key.isNotEmpty;
    if (key.isEmpty) {
      setState(() {
        rt.notice = null;
        rt.error = ApiErrorText(
          zh: context.tr(
              '请先填 API Key 再点「测试并保存」—— 安全区里也还没有这一家的 Key。这一家的模型列表与对话都要求鉴权，不带 Key 一律 401。'),
        );
      });
      return;
    }

    setState(() {
      rt.busy = true;
      rt.error = null;
      rt.notice = null;
    });
    debugPrint('[dsh-model-panel] 测试并保存开始：厂家=$pid 端点=$base');

    // ① Key 只进系统安全区。
    await ProviderKeys.write(pid, key);
    debugPrint('[dsh-model-panel] Key 已写入安全区：厂家=$pid'
        '（不进 models.json、不进日志）');

    final old = ConfiguredModels.readConfig(widget.filesDir);
    final before = old.models.where((m) => m.provider == pid).length;

    // ② 决定这家要有哪些模型。
    //
    // 先剔掉"不该进会话"的条目（目前只有 Agnes 的图像 / 视频模型，见 [_isChatModel]）。
    // 老版本可能已经把它们的 id 写进 `models.json` 了，这一步顺手把那种残留清掉。
    var mine = <ModelSpec>[
      for (final m in old.models)
        if (m.provider == pid && _isChatModel(pid, m.id)) m,
    ];
    var source = mine.isNotEmpty ? 'keep' : '';
    var listed = 0;
    var hidden = 0;
    ApiErrorText? listErr;
    // ⚠️⚠️ 这里**不能**靠"内容猜来源"。
    //
    // 2026-10-17 的教训：我曾加过一条 `looksLikePreset` —— 当登记的几个模型 id 都出现在
    // `p.exampleModels`（预置建议）里，就以为"这还是预置、不是用户选的"，于是拉全量覆盖。
    // 结果用户**真的只勾了 2 个**（恰好都在预置名单里）→ 被误判 → 他的选择被冲成全部。
    // 用户原话：「我只选了 2 个模型，但是点击测试保存，却显示全部模型」。
    //
    // 结论：**"预置"与"用户选择"无法从内容上区分**，只能看来源。而这条路径根本没有
    // 来源标记，所以正确的做法是——**只在完全空的时候才拉**（回退到最初的行为），
    // 绝不去覆盖用户已经登记的选择。
    // 「想拿到全部模型」由**用户主动点「获取模型」**来完成（那条路径本来就会拉全量、
    // 并把清单摊在选择器里让用户自己勾），不由"保存"按钮代劳。
    if (mine.isEmpty) {
      final r = await fetchModelList(provider: _draft(p, base), apiKey: key);
      final usable = r.ok
          ? <FetchedModel>[
              for (final m in r.models)
                if (_isChatModel(pid, m.id)) m,
            ]
          : const <FetchedModel>[];
      hidden = r.ok ? r.models.length - usable.length : 0;
      if (usable.isNotEmpty) {
        listed = r.models.length;
        // **全部登记，不截断**（用户 2026-10-16：「所有模型全部可以获取」）。
        //
        // 这里以前有个上限（最早 12、后来 40），理由是"聚合端点几百个会把选择器撑爆"。
        // 用户明确要全部之后把上限去掉了 —— 模型多时的可读性交给**排序**
        // （带 free 的排前面，见 data/model_order.dart）与选择器自身的滚动，
        // 而不是把模型藏起来、让人以为自己账号里没有。
        mine = sortModelsFreeFirst(
          <ModelSpec>[
            for (final m in usable)
              ModelSpec(
                  provider: pid,
                  id: m.id,
                  name: m.label,
                  context: m.contextLength),
          ],
          idOf: (m) => m.id,
          nameOf: (m) => m.name,
        );
        source = 'fetched';
      } else {
        // 拉取失败，或者拉回来的**全是**"不该进会话"的模型 → 回退到内置建议模型。
        // 这两种情况在界面上的说法必须分开（一个是接口没通，一个是接口通了但只有
        // 图像/视频模型），不能都写成"拉取失败"。
        listErr = r.error;
        listed = r.models.length;
        mine = sortModelsFreeFirst(
          <ModelSpec>[
            for (final id in p.exampleModels)
              if (id.trim().isNotEmpty) ModelSpec(provider: pid, id: id.trim()),
          ],
          idOf: (m) => m.id,
        );
        source = mine.isEmpty ? 'none' : (r.ok ? 'preset-filtered' : 'preset');
      }
    }

    // 一条模型都凑不出来 → **不算保存成功**（否则又会出现"填了 Key 但会话里一条都看不到"）。
    if (mine.isEmpty) {
      if (!mounted) return;
      setState(() {
        rt.busy = false;
        rt.notice = null;
        rt.error = ApiErrorText(
          zh: context.tr(
              '没法给「{0}」登记任何模型，所以没有保存成功：自动拉取失败，这家也没有内置建议模型。请点「获取模型」自己勾选，或到「添加模型」里手填 model id。',
              [p.name]),
          detail: listErr?.detail,
        );
      });
      debugPrint('[dsh-model-panel] 厂家=$pid 一个模型都没有 → 未登记、不算保存成功');
      return;
    }

    // ③ upsert（其它厂家 / 它们的模型 / 轮换池一个都不动）。
    //
    // ⚠️ `models:` 只传 `mine`：[_upsertProvider] 会**整段替换**属于这个厂家的
    // 那一段，其它厂家的模型由它自己原样夹带过去。这里要是把别家的也带上，
    // 就等于把它们又追加了一遍（重复条目）。
    final next = _upsertProvider(
      old: old,
      spec: ConfiguredModels.provider(id: pid, label: p.name, baseUrl: base),
      models: mine,
      preferSelected: old.selected,
    );
    await ConfiguredModels.saveConfig(filesDir: widget.filesDir, config: next);
    final after = next.models.where((m) => m.provider == pid).length;
    debugPrint(
      '[dsh-model-panel] models.json 已写入：厂家=$pid $before→$after 个模型'
      '（来源=${_sourceName(source)}）；全文 ${next.providers.length} 个厂家 / '
      '${next.models.length} 个模型 / ${next.groups.length} 个轮换池'
      '（其它厂家与池子一条没动），selected=${next.selected ?? '-'}',
    );

    // ④ 立刻让会话侧看到。
    await widget.onModelChanged();
    await _syncLegacyKeys(next);
    debugPrint('[dsh-model-panel] onModelChanged 已返回：'
        'overlay 已重写、ModelStore 已重读 models.json（会话侧现在就能选）');

    // ⑤ 真打一次最小对话请求（与对话同一条 OpenAI 兼容通道）。
    final test = await testModelConnection(
      baseUrl: base,
      apiKey: key,
      modelId: mine.first.id,
    );
    debugPrint('[dsh-model-panel] 测试结果：厂家=$pid 模型=${mine.first.id} '
        '→ ${test.ok ? '通过 ${test.latencyMs ?? 0}ms' : '失败：${test.error?.zh ?? ''}'}');

    final sourceNote = _sourceNote(source, listed, p, listErr, hidden: hidden);
    // 用了安全区里那把 Key 就如实说一句：用户没在这张卡里重新输入，得让他知道
    // 测试用的是哪把 Key，不然"我没填它怎么测的"会成为新的疑问。
    final keyNote = usingStored ? tr('（这次用的是安全区里已经存好的那把 Key，没有改动它。）') : '';
    if (hidden > 0) {
      debugPrint('[dsh-model-panel] 厂家=$pid 有 $hidden 个模型按内置端口处理、'
          '不登记进会话列表（Agnes 的图像/视频）');
    }
    if (!mounted) return;
    setState(() {
      rt.busy = false;
      rt.testedOk = test.ok;
      rt.latencyMs = test.latencyMs;
      rt.error = test.ok ? null : test.error;
      rt.noticeOk = test.ok;
      rt.notice = (test.ok
              ? context.tr('连通性测试通过（{0}ms）。已把「{1}」的 {2} 个模型登记进来，会话的模型面板里现在就能选。',
                  [test.latencyMs ?? 0, p.name, after])
              : context.tr(
                  '模型已经登记好（{0} 个，会话里能选），但连通性测试没通过 —— 先按下面的原因排查，别急着在新会话里用它。',
                  [after])) +
          sourceNote +
          keyNote;
    });
    await _reload();
  }

  String _sourceName(String source) {
    switch (source) {
      case 'keep':
        return context.tr('沿用这家已登记的模型');
      case 'fetched':
        return context.tr('接口真实返回');
      case 'preset-filtered':
        return context.tr('内置建议模型（接口只返回了图像/视频模型）');
      case 'preset':
        return context.tr('内置建议模型（没拉到真实列表）');
      default:
        return source;
    }
  }

  /// 这条模型该不该作为**会话里可选的一项**登记进 `models.json`。
  ///
  /// 现在只有一条规则，但它是用户点名的要求：Agnes 的**图像 / 视频**模型是
  /// **内置端口**（`AgnesBuiltin.imageModel` / `videoModel`，生成图片/视频时由
  /// 工具箱自动调用）——「图形和视频已经内置端口，不需要显示出来」。
  ///
  /// 为什么必须在这里挡：Agnes 的 `/models` 一旦真返回了这两个 id，
  /// 「测试并保存」会把它们原样写进 `models.json`，于是它们就出现在**会话的模型
  /// 面板**里 —— 用户要求隐藏的东西被塞了回去，选中还必然聊不了天
  /// （它们不走 `/chat/completions`，而连通性测试用的正是这个模型名）。
  ///
  /// 判定故意写得宽一点（含 `image` / `video` 都挡），这样官方以后换成
  /// `agnes-image-3` 这种新名字也照样挡住，不会悄悄漏回来。
  ///
  /// ⚠️ 规则本体**不在这里** —— 已上提到 `data/chat_model_rule.dart` 的
  /// [isChatModelFor]，因为「提示词专家」那边也必须用**同一份**规则
  /// （它挑的是**已经在** `models.json` 里的模型，本页这条只管"写进去"）。
  /// 两边各写一套的话，一边改了另一边忘，就会重新出现
  /// "清单里有媒体模型 → 挑中 → 上游 400"（用户 2026-10-12 报的那条）。
  bool _isChatModel(String providerId, String modelId) =>
      isChatModelFor(providerId, modelId);

  /// 「这些模型是哪儿来的」必须如实写在界面上 —— 别让用户以为预置建议也是真拉到的。
  String _sourceNote(
    String source,
    int listed,
    ModelProvider p,
    ApiErrorText? listErr, {
    int hidden = 0,
  }) {
    if (source == 'keep') return '';
    // 被过滤掉的那些必须交代清楚，否则用户会以为"接口一共就返回了这么几个模型"。
    final hiddenNote = hidden <= 0
        ? ''
        : context.tr(
            '另外接口返回的 {0} 个是图像/视频模型 —— 那些端口是内置的（生成图片/视频时自动调用），不列进会话的模型列表。',
            [hidden]);
    if (source == 'fetched') {
      // 全部登记之后就没有"只登记前 N 个"那种说法了；文案沿用原来那句
      // （"共 {0} 个"在不再截断之后本身就意味着"全部"），免得为一个分支新加四语翻译。
      final head = context.tr('（模型清单来自接口真实返回，共 {0} 个。）', [listed]);
      return '$head$hiddenNote';
    }
    if (source == 'preset-filtered') {
      return context.tr(
          '（注意：接口确实打通了，但它返回的 {0} 个模型全是图像/视频模型 —— 那些端口是内置的、不列进会话；这里登记的是预置文本模型 {1}。）',
          [listed, p.exampleModels.join('、')]);
    }
    if (source == 'preset') {
      return context.tr(
          '（注意：自动拉取模型列表失败了{0}，这里登记的是这家的预置建议模型 {1} —— 不一定等于你账号下真实可用的清单。填好 Key 后点「获取模型」可以拉真实的。）',
          [
            listErr == null ? '' : '（${listErr.headline}）',
            p.exampleModels.join('、')
          ]);
    }
    return '';
  }

  // ------------------------------------------------------------------ 添加模型

  Widget _addModelSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHead(
          context.tr('添加模型'),
          context.tr('其它大模型：自己填 Base URL 与 model id'),
          trailing: TextButton.icon(
            onPressed: _cBusy
                ? null
                : () => setState(() {
                      _addOpen = !_addOpen;
                      if (!_addOpen) {
                        _cFetched = const <FetchedModel>[];
                        _cPicked.clear();
                        _cError = null;
                        _cNotice = null;
                      }
                    }),
            icon: Icon(_addOpen ? Icons.expand_less : Icons.expand_more,
                size: 18),
            label: Text(_addOpen ? context.tr('收起') : context.tr('展开')),
          ),
        ),
        if (!_addOpen)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              context.tr(
                  '默认收起 —— 上面这几家内置厂家之外的服务商（自建端点、其它云厂商）点右上「展开」再填。这里可以手填 Base URL，因为它不是内置厂家。'),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.6),
            ),
          )
        else ...[
          const SizedBox(height: 12),
          _customForm(),
        ],
      ],
    );
  }

  /// 当前表单"最终会用哪个 provider id" —— **推导与保存走同一个函数**
  /// （[ConfiguredModels.uniqueProviderId]），不许两套规则。
  String _previewProviderId() {
    final label = _cLabel.text.trim();
    final raw = _cId.text.trim();
    return ConfiguredModels.uniqueProviderId(
      raw.isEmpty ? (label.isEmpty ? 'custom' : label) : raw,
      taken: _takenProviderIds(),
    );
  }

  /// 已经被占用的 provider id（现有厂家 + 保留名）。
  Set<String> _takenProviderIds() => <String>{
        for (final p in _cfg.providers) p.id,
        // 这两个是保留名：`rotate` 被轮换组占用，`local` 是本机模型的虚拟厂家。
        ConfiguredModels.rotateProviderId,
        LocalModelSpec.providerId,
      };

  /// **实时显示**"现在这样填，最终会用哪个 id"。
  ///
  /// 为什么必须有（2026-10-12 别人那份 v0.57 日志的教训）：这个框的说明写着
  /// 「留空就按厂家名生成，例如 qwen」—— 而**纯中文名字推不出字母**，
  /// 老逻辑会兜成固定的 `provider`，再加一家纯中文的厂家 **id 就撞了**
  /// （models.json 里互相覆盖，真丢数据）。光改推导不够：
  /// 用户在下到那一步之前根本看不见 id 到底是什么。
  Widget _cIdPreview(BuildContext context) {
    final raw = _cId.text.trim();
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 2),
      child: Text(
        raw.isEmpty
            ? context.tr('留空 → 会生成 provider id「{0}」（中文名推不出字母，所以自动编号）',
                [_previewProviderId()])
            : context.tr('会用 provider id「{0}」', [_previewProviderId()]),
        style: TextStyle(
            color: DshColors.textFaint, fontSize: 10.5, height: 1.45),
      ),
    );
  }

  Widget _customForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _cField(
          controller: _cLabel,
          label: context.tr('厂家名'),
          hint: context.tr('例如 通义千问 / 我的自建端点'),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 10),
        _cField(
          controller: _cId,
          label: context.tr('provider id（写进 overlay 的 providers.<id>）'),
          hint: context.tr('留空就按厂家名生成，例如 qwen'),
          onChanged: (_) => setState(() {}),
        ),
        _cIdPreview(context),
        const SizedBox(height: 10),
        _cField(
          controller: _cBase,
          label: 'Base URL',
          hint: 'https://api.example.com/v1',
          helper: context.tr('自定义厂家才需要你填地址；内置厂家的地址一律自动用内置值。'),
        ),
        const SizedBox(height: 10),
        _cField(
          controller: _cKey,
          label: 'API Key',
          hint: 'sk-...',
          obscure: true,
          helper: context.tr('只存本机安全区：不写进 models.json、不进日志。'),
        ),
        const SizedBox(height: 10),
        _cField(
          controller: _cModel,
          label: 'model id',
          hint: context.tr('例如 qwen-max（多个用换行分隔）'),
          helper: context.tr('点下面的「获取模型」可以直接勾选。'),
        ),
        const SizedBox(height: 10),
        _cField(
          controller: _cContext,
          label: context.tr('上下文长度（可选）'),
          hint: context.tr('例如 65536'),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: _cBusy ? null : _fetchCustomModels,
              icon: _cBusy
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_download_outlined, size: 16),
              label: Text(_cBusy ? context.tr('获取中…') : context.tr('获取模型')),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton.icon(
                onPressed: _cBusy ? null : _saveCustom,
                icon: const Icon(Icons.verified_outlined, size: 17),
                label:
                    Text(_cBusy ? context.tr('正在测试并保存…') : context.tr('测试并保存')),
              ),
            ),
          ],
        ),
        if (_cFetched.isNotEmpty) ...[
          const SizedBox(height: 10),
          _fetchedList(
            models: _cFetched,
            onTap: (id) => setState(() {
              if (!_cPicked.add(id)) _cPicked.remove(id);
            }),
            picked: _cPicked,
            already: const <String>{},
          ),
          const SizedBox(height: 6),
          Text(
            context
                .tr('勾选 {0} 个 —— 保存时会和上面手填的 model id 一起登记。', [_cPicked.length]),
            style: TextStyle(color: DshColors.textFaint, fontSize: 11),
          ),
        ],
        if (_cError != null) ...[
          const SizedBox(height: 10),
          _errorBox(_cError!),
        ],
        if (_cNotice != null) ...[
          const SizedBox(height: 10),
          _noticeBox(_cNotice!, _cNoticeOk),
        ],
      ],
    );
  }

  Future<void> _fetchCustomModels() async {
    if (_cBusy) return;
    final base = _cBase.text.trim();
    if (base.isEmpty) {
      setState(() {
        _cError = ApiErrorText(zh: context.tr('先填 Base URL 再拉模型列表。'));
      });
      return;
    }
    final key = _cKey.text.trim();
    if (key.isEmpty) {
      setState(() {
        _cError = ApiErrorText(
          zh: context.tr('获取模型列表需要 API Key：自定义端点绝大多数也要鉴权。'),
        );
      });
      return;
    }
    setState(() {
      _cBusy = true;
      _cError = null;
      _cNotice = null;
      _cPicked.clear();
    });
    final result = await fetchModelList(
      provider: ModelProvider(
        id: ConfiguredModels.sanitizeProviderId(
          _cId.text.trim().isEmpty ? _cLabel.text.trim() : _cId.text.trim(),
        ),
        name: _cLabel.text.trim().isEmpty
            ? context.tr('自定义端点')
            : _cLabel.text.trim(),
        baseUrl: base,
        keyHint: 'API Key',
      ),
      apiKey: key,
    );
    if (!mounted) return;
    setState(() {
      _cBusy = false;
      if (result.ok) {
        _cFetched = result.models;
        _cNotice = context.tr('拉到 {0} 个模型，勾选后保存。', [result.models.length]);
        _cNoticeOk = true;
      } else {
        _cError = result.error;
      }
    });
  }

  Future<void> _saveCustom() async {
    if (_cBusy) return;
    final label = _cLabel.text.trim();
    final base = _cBase.text.trim();
    final key = _cKey.text.trim();
    final typedIds = _cModel.text
        .split(RegExp(r'[\n,，;；\s]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    // ⚠️ id 必须**唯一且可用**（见 `ConfiguredModels.uniqueProviderId` 的注释：
    //    老逻辑对纯中文名字会兜成固定的 `provider`，两家就会互相覆盖、真丢数据）。
    //    要先读配置才知道哪些名字被占了。
    final rawId = _cId.text.trim().isEmpty
        ? (label.isEmpty ? 'custom' : label)
        : _cId.text.trim();
    final old = ConfiguredModels.readConfig(widget.filesDir);
    final pid =
        ConfiguredModels.uniqueProviderId(rawId, taken: _takenProviderIds());
    if (pid != ConfiguredModels.sanitizeProviderId(rawId)) {
      // 如实记一笔：否则用户在 overlay 里找 `provider` 会找不到。
      debugPrint('[dsh-model-panel] provider id 「${ConfiguredModels.sanitizeProviderId(rawId)}」'
          '不可用或已占用 → 自动改用「$pid」');
    }
    final ctx = int.tryParse(_cContext.text.trim());

    final problem = base.isEmpty
        ? context.tr('Base URL 不能为空（自定义厂家必须自己填地址）。')
        : key.isEmpty
            ? context.tr('API Key 不能为空 —— 「测试并保存」要真打一次请求。')
            : (typedIds.isEmpty && _cPicked.isEmpty)
                ? context.tr('至少要有一个 model id：手填一个，或用「获取模型」勾一个。')
                : null;
    if (problem != null) {
      setState(() {
        _cNotice = null;
        _cError = ApiErrorText(zh: problem);
      });
      return;
    }

    setState(() {
      _cBusy = true;
      _cError = null;
      _cNotice = null;
    });
    await ProviderKeys.write(pid, key);
    debugPrint('[dsh-model-panel] 自定义厂家 Key 已写入安全区：provider=$pid');

    final before = old.models.where((m) => m.provider == pid).length;
    final mine = <ModelSpec>[
      for (final m in old.models)
        if (m.provider == pid) m,
      for (final id in typedIds)
        if (!old.models.any((m) => m.provider == pid && m.id == id))
          ModelSpec(provider: pid, id: id, name: id, context: ctx),
      for (final f in _cFetched)
        if (_cPicked.contains(f.id) &&
            !old.models.any((m) => m.provider == pid && m.id == f.id))
          ModelSpec(
              provider: pid, id: f.id, name: f.label, context: f.contextLength),
    ];
    final next = _upsertProvider(
      old: old,
      spec: ConfiguredModels.provider(
        id: pid,
        label: label.isEmpty ? pid : label,
        baseUrl: base,
      ),
      models: mine,
      preferSelected: old.selected,
    );
    await ConfiguredModels.saveConfig(filesDir: widget.filesDir, config: next);
    final after = next.models.where((m) => m.provider == pid).length;
    debugPrint(
      '[dsh-model-panel] 自定义厂家已写盘：provider=$pid $before→$after 个模型；'
      '全文 ${next.providers.length} 个厂家 / ${next.models.length} 个模型 / '
      '${next.groups.length} 个轮换池（其它一条没动）',
    );
    await widget.onModelChanged();
    await _syncLegacyKeys(next);
    debugPrint('[dsh-model-panel] onModelChanged 已返回（overlay 已重写、会话已重读清单）');

    final test = await testModelConnection(
      baseUrl: base,
      apiKey: key,
      modelId: mine.first.id,
    );
    if (!mounted) return;
    setState(() {
      _cBusy = false;
      _cNoticeOk = test.ok;
      _cError = test.ok ? null : test.error;
      _cNotice = test.ok
          ? context.tr('连通性测试通过（{0}ms）。已登记 {1} 个模型，会话里现在能选。',
              [test.latencyMs ?? 0, after])
          : context.tr('模型已经登记好（{0} 个，会话里能选），但连通性测试没通过 —— 见下面的原因。', [after]);
    });
    await _reload();
  }

  // ------------------------------------------------------------------ 轮换池

  Widget _poolSection() {
    // 轮换池被单独做成设置页的一个板块时（`showModels == false`），外层
    // `_CollapsibleSection` 已经给了「模型轮换池」标题与折叠箭头 ——
    // 这里就**只出内容**，不再重复一个标题行和一套展开/收起。
    if (!widget.showModels) return _poolBody();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHead(
          context.tr('模型轮换池'),
          context.tr('几个模型排成一队：前一个不可用就自动换下一个'),
          trailing: TextButton.icon(
            onPressed: () => setState(() => _poolOpen = !_poolOpen),
            icon: Icon(_poolOpen ? Icons.expand_less : Icons.expand_more,
                size: 18),
            label: Text(_poolOpen ? context.tr('收起') : context.tr('展开')),
          ),
        ),
        if (!_poolOpen)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              _cfg.groups.isEmpty
                  ? context.tr('默认收起 —— 点右上「展开」看它是什么、怎么把模型放进去。')
                  : context.tr('共 {0} 个：{1} —— 点右上「展开」看内容。', [
                      _cfg.groups.length,
                      _cfg.groups.map((g) => g.name).join('、')
                    ]),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.6),
            ),
          )
        else ...[
          const SizedBox(height: 10),
          _poolBody(),
        ],
      ],
    );
  }

  /// 轮换池的正文 —— 标题与折叠之外的部分都在这里（独立板块模式下只渲染它）。
  Widget _poolBody() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_poolLocalMigrated != null) ...[
            Container(
              padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: DshColors.surfaceHigh,
                borderRadius: BorderRadius.circular(DshMetrics.radius(9)),
                border: Border.all(color: DshColors.line, width: 0.8),
              ),
              child: Text(
                context.tr(
                    '已把本机模型移出轮换池：{0}。本机模型只在手机上跑，不进池子（你的要求）。',
                    [_poolLocalMigrated!]),
                style: TextStyle(
                    color: DshColors.textDim, fontSize: 11, height: 1.5),
              ),
            ),
          ],
          _poolExplain(),
          const SizedBox(height: 14),
          if (_cfg.groups.isEmpty)
            Text(
              context.tr('还没有轮换池。'),
              style: TextStyle(color: DshColors.textDim, fontSize: 12),
            )
          else
            for (final g in _cfg.groups) _poolCard(g),
          if (_poolFormOpen) ...[
            const SizedBox(height: 2),
            _poolForm(),
          ],
          const SizedBox(height: 4),
          OutlinedButton.icon(
            onPressed: _poolBusy ? null : _beginAddPool,
            icon: const Icon(Icons.add, size: 17),
            label: Text(context.tr('+ 新建轮换池')),
          ),
          const SizedBox(height: 18),
          _poolModelPicker(),
        ],
      );

  /// 「轮换池是干什么的」——用户点名要求把这件事说清楚。
  ///
  /// 下面这段是照着 `assets/toolbox/rotate-proxy.mjs` 的真实实现写的：
  /// 按顺序尝试成员，只有上游失败（429 / 5xx / 连不上 / 等响应头超时）才换下一个；
  /// **一旦开始把流式响应下发就不再切换**（响应头已经发出去了，协议上做不到），
  /// 全部成员都失败才把错误抛回会话。不许写成"永久容错""失败必切换"。
  Widget _poolExplain() => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: DshColors.accentDim,
          borderRadius: BorderRadius.circular(DshMetrics.radius(9)),
          border: Border.all(
              color: DshColors.accent.withValues(alpha: 0.5), width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.tr(
                  '轮换池 = 把几个模型排成一队：前一个被限流（429）或不可用时，自动换下一个，直到有一个能答。池子本身不存 Key，用的是各厂家各自的 Key。'),
              style:
                  TextStyle(color: DshColors.text, fontSize: 12, height: 1.65),
            ),
            const SizedBox(height: 8),
            Text(
              context.tr(
                  '真实行为（本地轮换代理）：按池子里的顺序依次尝试，只有上游失败（429 限流 / 5xx / 连不上 / 等响应头等到超时）才换下一个 —— 流式响应一旦开始下发就不再切换（HTTP 响应头已经发出去，这是协议本身的约束，不是偷懒）；全部成员都失败，才会把错误抛回会话。它还会记住每个池子"上次成功"的那个成员，下次先从它开始试。'),
              style: TextStyle(
                  color: DshColors.textDim, fontSize: 11, height: 1.6),
            ),
            const SizedBox(height: 6),
            DshRichText(
              context.tr('池子在会话的模型面板里就是一项，名字就是池名（数据上是 `rotate/<池名>`）。'),
              style: DshFonts.code(color: DshColors.textFaint, fontSize: 10),
            ),
          ],
        ),
      );

  Widget _poolCard(RotationGroupSpec g) {
    final isDefault = (_cfg.selected ?? '').trim() == g.route;
    final editing = _poolFormOpen && _poolEditing == g.name;
    final open = _openPoolCard == g.name;
    // 正在编辑这个池子时，展示的是**表单里那份暂存的有序成员**。
    final members = editing ? _poolMembers : g.members;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(11, 9, 8, 6),
      decoration: BoxDecoration(
        color: DshColors.surfaceHigh,
        borderRadius: BorderRadius.circular(DshMetrics.radius(11)),
        border: Border.all(
          color: editing ? DshColors.accent : DshColors.line,
          width: editing ? 1 : 0.8,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            button: true,
            label: context.tr('轮换池 {0}，{1} 个模型，{2}',
                [g.name, g.members.length, open ? '收起' : '展开']),
            container: true,
            child: InkWell(
              onTap: () => setState(() => _openPoolCard = open ? null : g.name),
              child: Row(
                children: [
                  Icon(
                    open ? Icons.expand_more : Icons.chevron_right,
                    size: 16,
                    color: open ? DshColors.accent : DshColors.textDim,
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.autorenew,
                    size: 14,
                    color: isDefault ? DshColors.accent : DshColors.textDim,
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      g.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isDefault ? DshColors.accent : DshColors.text,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  _pill(context.tr('{0} 个模型', [g.members.length])),
                  if (isDefault)
                    _pill(context.tr('默认'), color: DshColors.accent),
                  const SizedBox(width: 6),
                ],
              ),
            ),
          ),
          if (open && editing) ...[
            const SizedBox(height: 6),
            Text(
              context.tr('正在下面的「编辑轮换池」表单里改成员 —— 改完点「保存轮换池」。'),
              style:
                  TextStyle(color: DshColors.accent, fontSize: 11, height: 1.5),
            ),
          ] else if (open) ...[
            const SizedBox(height: 6),
            if (members.isEmpty)
              Text(
                context.tr('这个池子一个成员都没有 —— 在模型面板里选中它会直接失败，建议放进一两个模型或删掉它。'),
                style:
                    TextStyle(color: DshColors.err, fontSize: 11, height: 1.5),
              )
            else
              for (var i = 0; i < members.length; i++)
                _poolMemberRow(i, members[i], editable: editing),
            const SizedBox(height: 4),
            Row(
              children: [
                TextButton(
                  onPressed: (isDefault || _anyBusy)
                      ? null
                      : () => _setDefaultRoute(g.route),
                  child: Text(
                    isDefault ? context.tr('默认') : context.tr('设为默认'),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
                const Spacer(),
                if (!editing)
                  TextButton.icon(
                    onPressed: _anyBusy ? null : () => _editPool(g),
                    icon: Icon(Icons.edit_outlined,
                        size: 15, color: DshColors.textDim),
                    label: Text(context.tr('编辑成员'),
                        style: const TextStyle(fontSize: 11.5)),
                  ),
                TextButton.icon(
                  onPressed: _anyBusy ? null : () => _confirmDeletePool(g),
                  icon: Icon(Icons.delete_outline,
                      size: 15, color: DshColors.err),
                  label: Text(context.tr('删除'),
                      style: const TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _poolMemberRow(int index, String route, {required bool editable}) {
    final m = _cfg.modelOfRoute(route);
    final label = m == null
        ? context.tr('{0}（已失效）', [route])
        : '${m.displayName}（${m.provider}）';
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.radius(9)),
        border: Border.all(color: DshColors.divider, width: 0.8),
      ),
      child: Row(
        children: [
          Text(
            '${index + 1}',
            style: TextStyle(
              color: index == 0 ? DshColors.accent : DshColors.textDim,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: DshColors.text, fontSize: 12),
            ),
          ),
          if (editable) ...[
            _miniIcon(
              icon: Icons.arrow_upward,
              tooltip: context.tr('上移（会更早被尝试）'),
              onTap: index == 0 ? null : () => _movePoolMember(index, -1),
            ),
            _miniIcon(
              icon: Icons.arrow_downward,
              tooltip: context.tr('下移（会更晚被尝试）'),
              onTap: index == _poolMembers.length - 1
                  ? null
                  : () => _movePoolMember(index, 1),
            ),
            _miniIcon(
              icon: Icons.close,
              tooltip: context.tr('移出这个池子'),
              color: DshColors.err,
              onTap: () => setState(() {
                _poolMembers.remove(route);
                _poolMessage = null;
              }),
            ),
          ],
        ],
      ),
    );
  }

  /// 展开后底部的「所有已注册的模型」—— **点一下就把它加入池子**（用户原话）。
  ///
  /// 点的落点分四种情况（都在 [_poolTapModel] 里）：
  ///   * 正在编辑/新建池子 → 直接改暂存的有序成员（可上移下移、可移出）；
  ///   * 只有一个池子 → 立刻加进去并落盘（"点一下就能进池子"）；
  ///   * 一个池子都没有 → 开一个新建表单，这个模型当第 1 个成员；
  ///   * 有多个池子 → 弹一个选择框问加进哪个。
  Widget _poolModelPicker() {
    final models = _cfg.models;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ⚠️ 本机模型**不再**出现在候选里（用户 2026-10-12：「轮换池不要进本地大模型」）。
        //    这条**推翻了更早的一个要求** —— 原来这里给本机模型留了一行，
        //    注释写着"用户明确要求能把它加进池子"。
        //    只删候选行不够：老用户的池子里可能**已经**躺着本机成员，
        //    那些由 [_stripLocalFromPools] 在打开本页时真的移出去。
        Text(
          context.tr('所有已注册的模型（点一下就进池子{0}）', [_poolTargetLabel()]),
          style: TextStyle(
            color: DshColors.text,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        if (models.isEmpty)
          Text(
            context.tr('你还没登记任何模型 —— 先在上面「我的模型」里填 Key 并「测试并保存」，再回来把它们放进池子。'),
            style: TextStyle(color: DshColors.err, fontSize: 11.5, height: 1.5),
          )
        else
          Container(
            constraints: const BoxConstraints(maxHeight: 260),
            decoration: BoxDecoration(
              color: DshColors.surfaceHigh,
              borderRadius: BorderRadius.circular(DshMetrics.radius(9)),
              border: Border.all(color: DshColors.line, width: 0.8),
            ),
            // ⚠️ 这层透明 [Material] **不能删**：ListTile 的背景与点击水波画在
            // "最近的 Material 祖先"上，而上面这个 Container 有底色 —— Flutter 会
            // 在 debug 模式下为此 reportError（"ListTile background color or ink
            // splashes may be invisible"）。实测这条报错会让 widget 测试直接失败，
            // 真机 debug 日志里也会刷红字。把 Material 放在容器**里面**就消掉了：
            // 水波画在这层透明 Material 上，正好压在容器底色之上。
            child: Material(
              type: MaterialType.transparency,
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: models.length,
                padding: EdgeInsets.zero,
                itemBuilder: (_, i) {
                  final m = models[i];
                  final inEditing =
                      _poolFormOpen && _poolMembers.contains(m.route);
                  final poolsWithIt = <String>[
                    for (final g in _cfg.groups)
                      if (g.members.contains(m.route)) g.name,
                  ];
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                    leading: Icon(
                      inEditing ? Icons.check_circle : Icons.add_circle_outline,
                      size: 17,
                      color: inEditing ? DshColors.accent : DshColors.textDim,
                    ),
                    title: Text(
                      m.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: DshColors.text, fontSize: 12.5),
                    ),
                    subtitle: Text(
                      <String>[
                        m.route,
                        if (!(_keyReady[m.provider] ?? false))
                          context.tr('这家还没配 Key'),
                        if (poolsWithIt.isEmpty)
                          context.tr('还不在任何池子里')
                        else
                          context.tr('已在池子：{0}', [poolsWithIt.join('、')]),
                      ].join(' · '),
                      maxLines: 2,
                      style: TextStyle(
                        color: DshColors.textFaint,
                        fontSize: 10.5,
                        height: 1.4,
                      ),
                    ),
                    onTap: _poolBusy ? null : () => _poolTapModel(m.route),
                  );
                },
              ),
            ),
          ),
        const SizedBox(height: 6),
        Text(
          context.tr('池子里的顺序 = 尝试顺序：1 先试，失败了再试 2 …… 编辑成员时可以上移下移。'),
          style: TextStyle(
              color: DshColors.textFaint, fontSize: 10.5, height: 1.5),
        ),
      ],
    );
  }

  String _poolTargetLabel() {
    if (_poolFormOpen) {
      final name = _poolName.text.trim();
      return name.isEmpty ? context.tr('（新建的这个）') : '「$name」';
    }
    if (_cfg.groups.length == 1) return '「${_cfg.groups.first.name}」';
    if (_cfg.groups.isEmpty) return context.tr('（会自动开一个新建表单）');
    return context.tr('（会先问加进哪一个）');
  }

  Widget _poolForm() {
    final available = _cfg.models;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(11, 10, 11, 10),
      decoration: BoxDecoration(
        color: DshColors.accentDim,
        borderRadius: BorderRadius.circular(DshMetrics.radius(11)),
        border: Border.all(color: DshColors.accent, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _poolEditing == null
                ? context.tr('新建轮换池')
                : context.tr('编辑轮换池「{0}」', [_poolEditing]),
            style: TextStyle(
              color: DshColors.accent,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _poolName,
            onChanged: (_) => setState(() {}),
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              labelText: context.tr('池名'),
              hintText: context.tr('例如 cat'),
              helperText: context.tr('只能用字母、数字和横线；它会作为模型名出现在会话的模型面板里。'),
              helperMaxLines: 2,
              helperStyle: TextStyle(
                  color: DshColors.textFaint, fontSize: 10.5, height: 1.4),
              labelStyle: TextStyle(color: DshColors.textDim, fontSize: 12.5),
              floatingLabelStyle:
                  TextStyle(color: DshColors.accent, fontSize: 12.5),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            context.tr('成员（顺序 = 尝试顺序：1 先试，失败再试 2 ……）'),
            style: TextStyle(
              color: DshColors.text,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          if (_poolMembers.isEmpty)
            Text(
              context.tr('还没放成员 —— 从下面「所有已注册的模型」里点几个。'),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11.5, height: 1.5),
            )
          else
            for (var i = 0; i < _poolMembers.length; i++)
              _poolMemberRow(i, _poolMembers[i], editable: true),
          if (_poolMessage != null) ...[
            const SizedBox(height: 8),
            _noticeBox(_poolMessage!, _poolOk),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              OutlinedButton(
                onPressed: _poolBusy ? null : _closePoolForm,
                child: Text(context.tr('取消')),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: _poolBusy ? null : _savePool,
                  icon: const Icon(Icons.save_outlined, size: 17),
                  label: Text(
                      _poolBusy ? context.tr('保存中…') : context.tr('保存轮换池')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            context.tr('可选模型共 {0} 个 —— 在下面的列表里点一下就会加进这里。', [available.length]),
            style: TextStyle(color: DshColors.textFaint, fontSize: 10.5),
          ),
        ],
      ),
    );
  }

  void _beginAddPool() {
    setState(() {
      _poolOpen = true;
      _poolFormOpen = true;
      _poolEditing = null;
      _poolName.clear();
      _poolMembers = <String>[];
      _poolMessage = null;
      _poolOk = false;
    });
  }

  void _editPool(RotationGroupSpec g) {
    setState(() {
      _poolOpen = true;
      _poolFormOpen = true;
      _poolEditing = g.name;
      _poolName.text = g.name;
      _poolMembers = <String>[...g.members];
      _poolMessage = null;
      _poolOk = false;
      _openPoolCard = g.name;
    });
  }

  void _closePoolForm() {
    setState(() {
      _poolFormOpen = false;
      _poolEditing = null;
      _poolName.clear();
      _poolMembers = <String>[];
      _poolMessage = null;
      _poolOk = false;
    });
  }

  void _movePoolMember(int index, int delta) {
    final to = index + delta;
    if (to < 0 || to >= _poolMembers.length) return;
    setState(() {
      final v = _poolMembers.removeAt(index);
      _poolMembers.insert(to, v);
      _poolMessage = null;
    });
  }

  /// 「所有已注册的模型」里点了一条 route。
  Future<void> _poolTapModel(String route) async {
    if (_poolBusy) return;
    // ⚠️ 本机模型不许进池子（用户 2026-10-12）。候选里已经不列它了，
    //    这里再挡一道：成员行的上移/下移/移出也走同一个函数，
    //    不能出现"候选里没有、但别处还能加进来"。
    if (!_poolAcceptsRoute(route)) {
      _toast(context.tr(
          '本机模型不能进轮换池 —— 它只在你手机上跑，轮换池是给云端模型排队用的。'));
      return;
    }
    // ① 正在编辑/新建 → 直接改暂存成员（可上移下移、可移出）
    if (_poolFormOpen) {
      setState(() {
        if (!_poolMembers.remove(route)) _poolMembers.add(route);
        _poolMessage = null;
      });
      return;
    }
    // ② 只有一个池子 → 点一下就进去并落盘
    if (_cfg.groups.length == 1) {
      final g = _cfg.groups.first;
      if (g.members.contains(route)) {
        _toast(context.tr('「{0}」已经在池子「{1}」里了。', [route, g.name]));
        return;
      }
      await _persistPool(
        name: g.name,
        originalName: g.name,
        members: <String>[...g.members, route],
        why: context.tr('把 {0} 加进池子「{1}」', [route, g.name]),
      );
      return;
    }
    // ③ 一个池子都没有 → 开新建表单，这个模型当第 1 个成员
    if (_cfg.groups.isEmpty) {
      setState(() {
        _poolFormOpen = true;
        _poolEditing = null;
        _poolName.clear();
        _poolMembers = <String>[route];
        _poolOk = true;
        _poolMessage =
            context.tr('已经把「{0}」放进新池子的第 1 位 —— 给池子起个名字（例：cat）再保存。', [route]);
      });
      return;
    }
    // ④ 多个池子 → 问一句加进哪个
    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(context.tr('把这个模型放进哪个池子？')),
        children: [
          for (final g in _cfg.groups)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(g.name),
              child:
                  Text(context.tr('{0}（{1} 个成员）', [g.name, g.members.length])),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.of(ctx).pop('__new__'),
            child: Text(context.tr('新建一个池子…')),
          ),
        ],
      ),
    );
    if (!mounted || picked == null) return;
    if (picked == '__new__') {
      setState(() {
        _poolFormOpen = true;
        _poolEditing = null;
        _poolName.clear();
        _poolMembers = <String>[route];
        _poolOk = true;
        _poolMessage = context.tr('已经把「{0}」放进新池子的第 1 位 —— 起个名字再保存。', [route]);
      });
      return;
    }
    final g = _cfg.groups.firstWhere((x) => x.name == picked);
    if (g.members.contains(route)) {
      _toast(context.tr('「{0}」已经在池子「{1}」里了。', [route, g.name]));
      return;
    }
    await _persistPool(
      name: g.name,
      originalName: g.name,
      members: <String>[...g.members, route],
      why: context.tr('把 {0} 加进池子「{1}」', [route, g.name]),
    );
  }

  Future<void> _savePool() async {
    if (_poolBusy) return;
    final name = _poolName.text.trim().toLowerCase();
    final cfg = _cfg;
    if (name.isEmpty) {
      setState(() {
        _poolOk = false;
        _poolMessage = context.tr('池名不能为空 —— 这个名字会当成模型名显示在会话的模型面板里。');
      });
      return;
    }
    if (!RegExp(r'^[a-z0-9-]+$').hasMatch(name)) {
      setState(() {
        _poolOk = false;
        _poolMessage = context.tr('池名只能用字母、数字和横线（例：cat、fast-1）。');
      });
      return;
    }
    if (name == ConfiguredModels.rotateProviderId) {
      setState(() {
        _poolOk = false;
        _poolMessage = context.tr('池名不能叫 rotate —— 这个名字被轮换代理自己占用了。');
      });
      return;
    }
    if (cfg.groups.any((g) => g.name == name && g.name != _poolEditing)) {
      setState(() {
        _poolOk = false;
        _poolMessage = context.tr('已经有一个叫「{0}」的池子了，换个名字。', [name]);
      });
      return;
    }
    // 成员只保留"现在真实存在"的模型（表单开着的期间模型可能被删掉）
    final members = <String>[
      for (final r in _poolMembers)
        if (cfg.models.any((m) => m.route == r)) r,
    ];
    if (members.isEmpty) {
      setState(() {
        _poolOk = false;
        _poolMessage = context.tr('至少要放 1 个成员 —— 池子里一个模型都没有的话，选中它必然失败。');
      });
      return;
    }
    await _persistPool(
      name: name,
      originalName: _poolEditing,
      members: members,
      why: context.tr('轮换池已保存'),
    );
  }

  /// 池子的落盘：`readConfig` → 只改 `groups`（+ 必要时修 selected）→ `saveConfig`
  /// → `onModelChanged` → 重读。**providers / models 一律不碰。**
  Future<void> _persistPool({
    required String name,
    required String? originalName,
    required List<String> members,
    required String why,
  }) async {
    if (_poolBusy) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _poolBusy = true);
    try {
      final cfg = ConfiguredModels.readConfig(widget.filesDir);
      final at = originalName == null
          ? -1
          : cfg.groups.indexWhere((g) => g.name == originalName);
      // 落盘前**再滤一次**：任何路径都不许把本机模型写进池子（用户 2026-10-12）。
      final safe = _stripLocalFromPool(members);
      if (safe.length != members.length) {
        debugPrint('[dsh-model-panel] 落盘前剔掉本机成员：'
            '${members.where((m) => !_poolAcceptsRoute(m)).join('、')}');
      }
      final spec = RotationGroupSpec(name: name, members: safe);
      final groups = <RotationGroupSpec>[
        for (var i = 0; i < cfg.groups.length; i++)
          if (i == at) spec else cfg.groups[i],
        if (at < 0) spec,
      ];
      var sel = cfg.selected;
      if (originalName != null &&
          originalName != name &&
          sel == '${ConfiguredModels.rotateProviderId}/$originalName') {
        sel = spec.route;
      }
      final next = _withSelection(
        providers: cfg.providers,
        models: cfg.models,
        groups: groups,
        keep: sel,
      );
      await ConfiguredModels.saveConfig(
          filesDir: widget.filesDir, config: next);
      debugPrint(
        '[dsh-model-panel] $why：池=$name 成员=${members.join(' → ')}；'
        '全文 ${next.providers.length} 个厂家 / ${next.models.length} 个模型 / '
        '${next.groups.length} 个轮换池，selected=${next.selected ?? '-'}',
      );
      await widget.onModelChanged();
      await _syncLegacyKeys(next);
      debugPrint('[dsh-model-panel] onModelChanged 已返回（overlay 已重写、会话已重读清单）');
      if (!mounted) return;
      setState(() {
        _poolBusy = false;
        _poolFormOpen = false;
        _poolEditing = null;
        _poolName.clear();
        _poolMembers = <String>[];
      });
      messenger.showSnackBar(
        SnackBar(
            content: Text(context
                .tr('轮换池「{0}」已保存：{1} 个成员按顺序依次尝试', [name, members.length]))),
      );
      await _reload();
    } catch (e) {
      final t = translateException(e);
      debugPrint('[dsh-model-panel] 保存轮换池失败：${t.zh}');
      if (mounted) {
        setState(() {
          _poolBusy = false;
          _poolOk = false;
          _poolMessage = context.tr('保存失败：{0}', [t.zh]);
        });
      }
    }
  }

  Future<void> _confirmDeletePool(RotationGroupSpec g) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('删除轮换池「{0}」？', [g.name])),
        content: Text(
          context.tr('只会删掉这个池子（{0} 个成员）和它在模型面板里的那一项；成员模型本身与各厂家的 Key 都不动。',
              [g.members.length]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(context.tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('删除')),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    if (_poolBusy) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _poolBusy = true);
    try {
      final cfg = ConfiguredModels.readConfig(widget.filesDir);
      final next = _withSelection(
        providers: cfg.providers,
        models: cfg.models,
        groups: <RotationGroupSpec>[
          for (final x in cfg.groups)
            if (x.name != g.name) x,
        ],
        keep: cfg.selected,
      );
      await ConfiguredModels.saveConfig(
          filesDir: widget.filesDir, config: next);
      debugPrint('[dsh-model-panel] 已删除轮换池「${g.name}」');
      await widget.onModelChanged();
      await _syncLegacyKeys(next);
      if (mounted && _poolEditing == g.name) {
        setState(() {
          _poolFormOpen = false;
          _poolEditing = null;
          _poolName.clear();
          _poolMembers = <String>[];
        });
      }
      messenger
          .showSnackBar(SnackBar(content: Text(tr('已删除轮换池「{0}」', [g.name]))));
      await _reload();
    } catch (e) {
      debugPrint('[dsh-model-panel] 删除轮换池失败：$e');
      messenger.showSnackBar(SnackBar(content: Text(tr('删除失败：{0}', [e]))));
    } finally {
      if (mounted) setState(() => _poolBusy = false);
    }
  }

  // ------------------------------------------------------- 模型/默认项的维护

  Future<void> _setDefaultRoute(String route) async {
    if (route.trim().isEmpty || _anyBusy) return;
    final messenger = ScaffoldMessenger.of(context);
    final old = ConfiguredModels.readConfig(widget.filesDir);
    final known = old.models.any((m) => m.route == route) ||
        old.groups.any((g) => g.route == route);
    if (!known) {
      messenger.showSnackBar(
        SnackBar(content: Text(context.tr('这一项已经不在配置里了，请重新选择。'))),
      );
      await _reload();
      return;
    }
    await ConfiguredModels.saveConfig(
      filesDir: widget.filesDir,
      config: _withSelection(
        providers: old.providers,
        models: old.models,
        groups: old.groups,
        keep: route,
      ),
    );
    debugPrint('[dsh-model-panel] 已切换默认：$route');
    await widget.onModelChanged();
    await _syncLegacyKeys(ConfiguredModels.readConfig(widget.filesDir));
    if (!mounted) return;
    messenger.showSnackBar(
        SnackBar(content: Text(context.tr('已切换默认模型：{0}', [route]))));
    await _reload();
  }

  /// 删掉一条模型（这个厂家因此一条不剩时，连它的 provider 一起删）。
  Future<void> _deleteModel(ProviderSpec p, ModelSpec m) async {
    if (_anyBusy) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _deleting = true);
    try {
      final old = ConfiguredModels.readConfig(widget.filesDir);
      final models = <ModelSpec>[
        for (final x in old.models)
          if (x.route != m.route) x,
      ];
      final leftForProvider = models.any((x) => x.provider == p.id);
      final providers = <ProviderSpec>[
        for (final x in old.providers)
          if (leftForProvider || x.id != p.id) x,
      ];
      final pruned = _pruneGroups(old.groups, (r) => r == m.route);
      final next = _withSelection(
        providers: providers,
        models: models,
        groups: pruned.groups,
        keep: old.selected,
      );
      if (!leftForProvider) await ProviderKeys.delete(p.id);
      await ConfiguredModels.saveConfig(
          filesDir: widget.filesDir, config: next);
      debugPrint(
        '[dsh-model-panel] 已删除模型 ${m.route}'
        '（厂家${leftForProvider ? '保留' : '一并删除'}；'
        '${pruned.touched.isEmpty ? '池子未受影响' : '受影响的池子：${pruned.touched.join('、')}'}）',
      );
      await widget.onModelChanged();
      await _syncLegacyKeys(next);
      final note = StringBuffer(tr('已删除模型 {0}', [m.route]));
      if (!leftForProvider) {
        note.write(tr('；「{0}」已没有模型，厂家与它的 Key 一起删掉了', [p.label]));
      }
      if (pruned.removed.isNotEmpty) {
        note.write(
            tr('；轮换池 {0} 因此一个成员都不剩，整池一起删掉了', [pruned.removed.join('、')]));
      }
      messenger.showSnackBar(SnackBar(content: Text(note.toString())));
      await _reload();
    } catch (e) {
      debugPrint('[dsh-model-panel] 删除模型失败：$e');
      messenger.showSnackBar(SnackBar(content: Text(tr('删除失败：{0}', [e]))));
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }


}
