part of '../media_page.dart';

// detail_sheets：media_page 的一段连续功能（0.88，E2 第二批）。
// 按**连续区间**整段搬：区间两端都是方法起点，不会切到半个方法。
// extension 与 _MediaPageState 同库，私有成员照旧可见，行为逐字不变。
extension _MediaDetailSheets on _MediaPageState {

  /// 「画图表」入口：给几个**可以直接点的例子**，点了就用那句开一个会话。
  ///
  /// 为什么用弹层而不是整页：这个技能不需要"填参数"，它要的是一句**你想画什么**。
  /// 所以给例子 + 一句话说明边界就够了（而边界里最重要的一条是"自检脚本要 python、
  /// 本机用不了"，不说清模型会去试 `python3 scripts/verify-geometry.py` 然后卡住）。
  Future<void> _showDiagramSheet() async {
    final prefix = context.tr('用 diagram-design 技能，');
    final examples = <String>[
      context.tr('画一张系统架构图：调用方 → 网关 → 三个后端服务 → 数据库'),
      context.tr('把这个登录流程画成时序图：用户、App、认证服务、数据库'),
      context.tr('画一张 ER 图：用户、订单、商品三张表以及它们的关系'),
      context.tr('画一张项目时间线（甘特）：需求、开发、测试、上线四段'),
    ];
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      // ⚠️ 2026-11-26 真机：内容比默认半屏高 → RenderFlex overflow 23/24px，
      //    底部「开始」类按钮被裁到屏幕外（表现成"点了没反应"）。让它可滚动。
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(context.tr('画图表'),
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text(
                context.tr('44 种图型（架构 / 流程 / 时序 / ER / 时间线 / 桑基 / 甘特…）。'
                    '产物是**自包含的网页**（HTML + 内联 SVG），画完能在「资料库」里直接打开看。'
                    '下面点一个例子就开始（会话里再改成你要的）。'),
                style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 10),
              for (final e in examples)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.chevron_right, size: 18, color: DshColors.accent),
                  title: Text(e,
                      style: TextStyle(color: DshColors.text, fontSize: 12.5, height: 1.4)),
                  onTap: widget.onStartPrompt == null
                      ? null
                      : () {
                          // ⚠️ 前缀先取出来：写成 `'${context.tr('…')}$e'` 的话，
                          //    i18n 扫描器**看不见**那个字面量（切外语会静默露中文）。
                          // ⚠️ 顺序交给 `closeThenStart`（先关自己、再开会话）——
                          //    写反了会把刚推上去的会话页弹掉（2026-10-12 真机反馈第 6 条）。
                          closeThenStart(ctx, widget.onStartPrompt!, '$prefix$e');
                        },
                ),
              const SizedBox(height: 6),
              Text(
                context.tr('如实说明：上游那几个 python 自检脚本（几何校验、drawio/mermaid '
                    '导入）**没有随包**（手机上没 python），所以那几步用不了；'
                    '上游的 211 个示例图也没随包（省 4.4 MB）。画法规范在技能里是完整的。'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  /// 「做 PPT / 幻灯片」的说明弹层：几个可点的例子 → 开新会话（点名 make-slides）。
  ///
  /// 为什么不做成"填个框就生成"：幻灯片要先由模型把材料**写成大纲**（选版式、拆页、
  /// 写要点），再交给 `make-pptx.mjs` 排版 —— 它是**会话里的技能**，不是一键工具。
  /// 所以这里给的是"从哪个例子开始"，点下去就是一条指名技能的开场白。
  Future<void> _showSlidesSheet() async {
    final prefix = context.tr('用 make-slides 技能帮我做一份幻灯片。');
    final examples = <String>[
      context.tr('把下面这些材料做成 8 页左右的工作汇报（材料我贴在后面）'),
      context.tr('做一份教学幻灯片：讲清「什么是向量数据库」，10 页以内'),
      context.tr('做一份路演稿：产品是什么 / 给谁用 / 怎么赚钱 / 要多少钱，6 页'),
      context.tr('把这两个方案做成一页对比：左边 A 方案、右边 B 方案'),
    ];
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      // ⚠️ 2026-11-26 真机：内容比默认半屏高 → RenderFlex overflow 23/24px，
      //    底部「开始」类按钮被裁到屏幕外（表现成"点了没反应"）。让它可滚动。
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(context.tr('做 PPT / 幻灯片'),
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
              Text(
                context.tr('**排版不用你操心**：你只说讲什么、想做成哪种样子，脚本自己算字号、'
                    '分栏与分页（放不下会缩字号、再放不下会拆成「（续）」页）。'
                    '产物是真正的 .pptx —— 原生形状，在 WPS / Office 里能改颜色、改字。'
                    '下面是几个起点，点一个就开始（会话里再改成你要的）。'),
                style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 10),
              for (final e in examples)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.chevron_right, size: 18, color: DshColors.accent),
                  title: Text(e,
                      style: TextStyle(color: DshColors.text, fontSize: 12.5, height: 1.4)),
                  onTap: widget.onStartPrompt == null
                      ? null
                      : () {
                          // ⚠️ 与画图表那处同样的两个坑：前缀必须先取出来（否则 i18n
                          //    扫描器看不见那个字面量）；顺序交给 closeThenStart。
                          closeThenStart(ctx, widget.onStartPrompt!, '$prefix$e');
                        },
                ),
              const SizedBox(height: 6),
              Text(
                context.tr('如实说明：App 里**看不了** .pptx 的样子（没有 Office 组件）。'
                    '生成后在「资料库」里能找到它，用「用其它应用打开」交给手机上的 WPS / Office，'
                    '或者直接分享出去。'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }

  /// 打开某个功能（入口 → 详情）。
  void _openFunction(int value) {
    setState(() {
      _seg = value;
      _launcher = false;
    });
    // 作品页要重新读目录（用户可能在别处刚生成了东西）。
    if (value == 5) _reloadItems();
  }

  Widget _workbenchEntry({
    required IconData icon,
    required String title,
    required String hint,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        label: '$title：$hint',
        child: Material(
          color: DshColors.surfaceStrong,
          borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
          child: InkWell(
            borderRadius: BorderRadius.circular(DshMetrics.radius(DshMetrics.controlRadius)),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(children: <Widget>[
                Icon(icon, size: 20, color: DshColors.accent),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(title,
                          style: TextStyle(
                              color: DshColors.text,
                              fontSize: 14,
                              fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(hint,
                          style: TextStyle(
                              color: DshColors.textFaint,
                              fontSize: 11,
                              height: 1.35)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right,
                    size: 18, color: DshColors.textFaint),
              ]),
            ),
          ),
        ),
      ),
    );
  }


  /// 「用的模型」一行：显示当前模型 + 点一下换掉。
  ///
  /// ⚠️ 候选来自「设置 → 图像 / 视频模型」（`data/media_models.dart`），
  /// 与会话模型**完全是两套** —— 见那个文件的类注释。
  Widget _modelRow(String kind) {
    final isImage = kind == 'image';
    final cur = isImage ? _imageModel : _videoModel;
    return Row(children: <Widget>[
      Text(isImage ? context.tr('生图模型') : context.tr('生视频模型'),
          style: TextStyle(
              color: DshColors.textDim,
              fontSize: 11.5,
              fontWeight: FontWeight.w600)),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          cur?.displayName ?? context.tr('（没读到模型）'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: DshColors.text, fontSize: 12),
        ),
      ),
      TextButton(
        onPressed: (_imgBusy || _vidBusy || _narBusy)
            ? null
            : () => _pickMediaModel(kind),
        child: Text(context.tr('换一个')),
      ),
    ]);
  }

  /// 右上角「模型」：**文本 / 图形 / 视频**三个槽位。
  ///
  /// ## 为什么不另存一份配置（用户 2026-10-12 真机反馈第 9 条）
  ///
  /// 他那句话是「都是读取设置里边的模型，但是创作台会应用这些模型」—— 关键在
  /// **"读取设置里边的"**：所以三个槽位直接读写设置里那两份数据
  /// （文本 = 会话模型 `ModelStore`；图形/视频 = `media-models.json`），
  /// 在这里改等于在设置里改。否则会出现"设置页显示 A、创作台生成用 B"这种
  /// 用户永远查不出来的错位。
  Future<void> _showModelSheet() async {
    final text = widget.models?.selected;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(context.tr('这次创作台用哪三个模型'),
                    style: TextStyle(
                        color: DshColors.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
              ),
            ),
            if (widget.models != null)
              ListTile(
                leading: const Icon(Icons.chat_bubble_outline, size: 18),
                title: Text(context.tr('文本模型'),
                    style: TextStyle(color: DshColors.text, fontSize: 12.5)),
                subtitle: Text(
                    text?.name ?? context.tr('（还没选 —— 去设置里选一个）'),
                    style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
                trailing: const Icon(Icons.chevron_right, size: 18),
                // ⚠️ 先关掉这一层再去开下一个选择层（同 `closeThenStart` 的教训：
                //    先 push 再 pop 会把新开的那一层弹掉）。
                onTap: () {
                  Navigator.of(ctx).pop();
                  _pickTextModel();
                },
              ),
            ListTile(
              leading: const Icon(Icons.image_outlined, size: 18),
              title: Text(context.tr('图形模型'),
                  style: TextStyle(color: DshColors.text, fontSize: 12.5)),
              subtitle: Text(
                  _imageModel?.displayName ?? context.tr('（还没选）'),
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
              trailing: const Icon(Icons.chevron_right, size: 18),
              onTap: () {
                Navigator.of(ctx).pop();
                _pickMediaModel('image');
              },
            ),
            ListTile(
              leading: const Icon(Icons.movie_outlined, size: 18),
              title: Text(context.tr('视频模型'),
                  style: TextStyle(color: DshColors.text, fontSize: 12.5)),
              subtitle: Text(
                  _videoModel?.displayName ?? context.tr('（还没选）'),
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
              trailing: const Icon(Icons.chevron_right, size: 18),
              onTap: () {
                Navigator.of(ctx).pop();
                _pickMediaModel('video');
              },
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(Icons.key_outlined, size: 18),
              title: Text(context.tr('去设置里配 Key'),
                  style: TextStyle(color: DshColors.text, fontSize: 12.5)),
              subtitle: Text(context.tr('模型选好了但还没填 Key 的话，从这里过去'),
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
              onTap: () {
                Navigator.of(ctx).pop();
                widget.onOpenSettings();
              },
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
              child: Text(
                context.tr('这三个就是设置里那几个模型（文本模型 = 首页新会话用的那个；'
                    '图形/视频 = 「设置 → 图像 / 视频模型」），在这儿改等于在设置里改 —— '
                    '创作台生成时会**直接用**这里选的。'),
                style: TextStyle(
                    color: DshColors.textFaint, fontSize: 11, height: 1.5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 换**文本模型**（会写进 `models.json` 的 selected，与首页/设置是同一个选中）。
  Future<void> _pickTextModel() async {
    final store = widget.models;
    if (store == null) return;
    final cur = store.selected?.routeId;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(context.tr('用哪个文本模型？'),
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
            ),
            for (final m in store.catalog)
              ListTile(
                leading: Icon(
                  m.routeId == cur
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 18,
                  color: m.routeId == cur ? DshColors.accent : DshColors.textDim,
                ),
                title: Text(m.name,
                    style: TextStyle(color: DshColors.text, fontSize: 12.5)),
                subtitle: Text(m.routeId,
                    style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
                onTap: () => Navigator.of(ctx).pop(m.routeId),
              ),
            if (store.catalog.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Text(context.tr('还没有任何模型 —— 先去「设置 → 模型」加一个。'),
                    style: TextStyle(color: DshColors.textDim, fontSize: 12)),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    final hit = store.catalog.where((m) => m.routeId == picked).toList();
    if (hit.isEmpty) return;
    await store.selectModel(hit.first);
    if (!mounted) return;
    _toast(context.tr('换好了：{0}', <Object?>[hit.first.name]));
  }

  /// 换图像/视频模型（写进 `media-models.json`，下次进来还是它）。
  Future<void> _pickMediaModel(String kind) async {
    final isImage = kind == 'image';
    final list = MediaModels.choices(_mediaCfg, kind);
    final curRoute = (isImage ? _imageModel : _videoModel)?.route;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                  isImage ? context.tr('用哪个图像模型？') : context.tr('用哪个视频模型？'),
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
            ),
            for (final m in list)
              ListTile(
                leading: Icon(
                  m.route == curRoute
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 18,
                  color: m.route == curRoute
                      ? DshColors.accent
                      : DshColors.textDim,
                ),
                title: Text(m.displayName,
                    style: TextStyle(color: DshColors.text, fontSize: 12.5)),
                subtitle: Text(
                  '${m.route}${m.builtin ? context.tr(' · 内置') : ''}',
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11),
                ),
                onTap: () => Navigator.of(ctx).pop(m.route),
              ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Text(
                context.tr('在「设置 → 图像 / 视频模型」里可以添加别的模型。'
                    '⚠️ 请求形状按各家的文档写（生图 / 生视频各一套：端点、参数名、'
                    '轮询都不一样），**能不能通要试** —— 失败会把上游原话显示出来。'),
                style: TextStyle(
                    color: DshColors.textFaint, fontSize: 11, height: 1.5),
              ),
            ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    await MediaModels.select(
        filesDir: widget.runtime.filesDir, kind: kind, route: picked);
    if (!mounted) return;
    _loadMediaModels();
    _toast(context.tr('换好了。'));
  }
}

// 顶层函数（0.88，E2）：原本是 _MediaPageState 的 static 方法，被搬进 part 的
// static 位置后外部访问不到（extension 的静态成员不属于类）。改成顶层函数，
// 调用点 `_modeHint(...)` 写法不变。
  /// 每个功能一句话说明（入口上就写清"点进去能干什么"，别让人猜）。
  String _modeHint(BuildContext context, int value) => switch (value) {
        0 => context.tr('一句话或一张参考图，生成图片'),
        1 => context.tr('把一段动作描述生成短视频'),
        2 => context.tr('调色、锐化、擦除水印（本机处理，不联网）'),
        3 => context.tr('文稿 → 配音 + 字幕 → 成片'),
        4 => context.tr('分镜 → 每镜画面 → 合成一条短剧'),
        _ => context.tr('这里汇集了所有生成过的图片和视频'),
      };
