// 「图形 / 视频模型」板块 —— settings_tab.dart 的 part 文件（0.87 拆分）。
//
// 原来它和设置页挤在同一个 4459 行的文件里。拆成 part 而不是独立 library，
// 是为了让私有辅助照旧可用、引用零改动（详见 update_section.dart 顶部说明）。
part of '../settings_tab.dart';


/// 「图像 / 视频模型」设置块 —— **影视页用的模型**（与会话模型无关）。
///
/// ## 用户 2026-10-11 提的设计问题
///
/// 原文：「模型页是否增加一个图形和视频的设置页，用户设置好后可以在影视工具里
/// 选择图形和视频大模型」。答案是**加**，理由不是"功能好看"，而是：
///   * 现在影视页把模型名写死在脚本默认值里（Agnes 那条），用户**换不了** ——
///     一旦官方换档/收费/下架，App 里没有任何办法应对；
///   * 而"哪家的图像模型"这件事，本来就该是用户能决定的事。
///
/// ## 两套模型故意不混
///
/// 这里存的是 `media-models.json`（`data/media_models.dart`），**不是** `models.json`。
/// 会话模型必须走 `/chat/completions`，而图像/视频模型走 `/images/generations` 与
/// `/videos` —— 混在一起就会重现"图像模型出现在会话模型面板里、选中必然聊不了天"。
///
/// ## 能力边界（界面里也这么写，别让人以为换厂商很容易）
///
/// 2026-10-11 用户纠正过：「影视这个工具实际是可以使用多个厂家」—— 所以形状
/// **按各家文档写**（`assets/toolbox/media-vendors.mjs` 是唯一来源）：
///   * **图像**：Agnes 一套（`size` 是 1K/2K 档位 + 参考图放 `extra_body`）、
///     OpenAI 兼容一套（像素 `size`，OpenAI 官方带参考图走 `/images/edits`）、
///     MiniMax 自有（吃 `aspect_ratio`）、万相异步（星号尺寸 + 轮询任务）。
///   * **视频**：Agnes / 豆包 Seedance（方舟异步任务）/ MiniMax /
///     通义万相（百炼异步）/ 硅基流动（`/video/submit` + `/video/status`）。
///   * ⚠️ 本机**没有这些厂家的 Key、也没有安卓真机** —— 形状按文档写对了，
///     "能不能通"只能试；失败会把上游原话带出来，不假装成功。
///   * Key 是从「云端大模型」里那家厂家读的（同一套系统安全区）：想用别家的模型，
///     就要先在那边把别家配好。
class _MediaModelsSection extends StatefulWidget {
  const _MediaModelsSection({required this.runtime});

  final DshRuntime runtime;

  @override
  State<_MediaModelsSection> createState() => _MediaModelsSectionState();
}

class _MediaModelsSectionState extends State<_MediaModelsSection> {
  MediaModelConfig _cfg = const MediaModelConfig();
  String? _notice;

  /// 「这家厂家有没有配 Key」—— 用户 2026-10-12：「图像/视频模型貌似没有写 key 的位置」。
  ///
  /// 这里只记**有没有**（布尔），**绝不把 Key 本身读进内存再显示**。
  Map<String, bool> _keyState = <String, bool>{};

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    final cfg = MediaModels.read(widget.runtime.filesDir);
    if (!mounted) return;
    setState(() {
      _cfg = cfg;
      final err = MediaModels.lastReadError;
      if (err != null) _notice = err;
    });
    unawaited(_refreshKeyState());
  }

  /// 查一遍"这些厂家有没有 Key"（只取有无，不取内容）。
  Future<void> _refreshKeyState() async {
    final ids = <String>{
      for (final m in _cfg.custom) m.provider.trim(),
      MediaModels.builtinProvider,
    }..removeWhere((e) => e.isEmpty);
    final out = <String, bool>{};
    for (final id in ids) {
      try {
        final k = await ProviderKeys.read(id);
        out[id] = k != null && k.trim().isNotEmpty;
      } catch (_) {
        out[id] = false;
      }
    }
    if (!mounted) return;
    setState(() => _keyState = out);
  }

  /// 「去哪拿 Key」：把这个厂家的注册 / 控制台地址**显示出来**并允许复制。
  ///
  /// 为什么不是直接 `launchUrl` 打开浏览器：本 App 是"不联网也能用"的本地工具，
  /// 而这条路会在用户没预期的时候跳出去。而且用户要的多半是"复制到电脑上注册"，
  /// 所以给可复制的文本更实用（长按即复制）。
  Future<void> _openRegister(String providerId) async {
    final url = MediaVendors.registerUrl(providerId);
    if (url.isEmpty) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: DshColors.surfaceStrong,
        title: Text(context.tr('「{0}」的 Key 去哪拿', <Object?>[providerId])),
        content: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          SelectableText(url,
              style: TextStyle(color: DshColors.text, fontSize: 12.5)),
          const SizedBox(height: 10),
          Text(
            context.tr('在浏览器里打开它注册 / 登录，把 Key 复制回来，'
                '再点这一行的「填 Key」贴进来。'),
            style: TextStyle(
                color: DshColors.textFaint, fontSize: 11, height: 1.45),
          ),
        ]),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(context.tr('知道了'))),
        ],
      ),
    );
  }

  /// 就地为某个厂家填 Key（写进「云端大模型」那同一个凭据库）。
  Future<void> _editKey(String providerId) async {
    final ctl = TextEditingController();
    final tSaved = context.tr('Key 已保存到「{0}」这家。', <Object?>[providerId]);
    final tEmpty = context.tr('没填内容，Key 未改动。');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('给「{0}」填 Key', <Object?>[providerId])),
        content: TextField(
          controller: ctl,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(
              labelText: context.tr('API Key'),
              hintText: context.tr('留空 = 不改动已存的 Key'),
              border: const OutlineInputBorder(),
              isDense: true),
        ),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(context.tr('取消'))),
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(context.tr('保存'))),
        ],
      ),
    );
    if (ok != true) return;
    final k = ctl.text.trim();
    if (k.isEmpty) {
      await _toast(tEmpty);
      return;
    }
    await ProviderKeys.write(providerId, k);
    await _refreshKeyState();
    await _toast(tSaved);
  }

  Future<void> _toast(String msg) async {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), duration: const Duration(seconds: 6)));
  }

  Future<void> _pick(String kind) async {
    // ⚠️ 文案要在**第一个 await 之前**取好（跨 async gap 用 context 会被 lint 拦下）。
    final tDone = context.tr('换好了 —— 影视页里生图/生视频就会用这个模型。');
    final isImage = kind == 'image';
    final list = MediaModels.choices(_cfg, kind);
    final cur = MediaModels.selected(_cfg, kind).route;
    final picked = await _choiceSheet(
      title: isImage ? context.tr('生图用哪个模型？') : context.tr('生视频用哪个模型？'),
      options: <({String value, String label, String sub})>[
        for (final m in list)
          (
            value: m.route,
            label: m.displayName,
            sub: m.route + (m.builtin ? context.tr(' · 内置') : ''),
          ),
      ],
      current: cur,
    );
    if (picked == null) return;
    await MediaModels.select(
        filesDir: widget.runtime.filesDir, kind: kind, route: picked);
    _reload();
    await _toast(tDone);
  }

  Future<String?> _choiceSheet({
    required String title,
    required List<({String value, String label, String sub})> options,
    required String current,
  }) {
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(title,
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
            ),
            for (final o in options)
              ListTile(
                leading: Icon(
                  o.value == current
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 18,
                  color: o.value == current ? DshColors.accent : DshColors.textDim,
                ),
                title: Text(o.label,
                    style: TextStyle(color: DshColors.text, fontSize: 12.5)),
                subtitle: Text(o.sub,
                    style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
                onTap: () => Navigator.of(ctx).pop(o.value),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _add() async {
    // ⚠️ 下面要连续 await（弹层/落盘），文案先取出来 —— 避开"await 之后用 context"。
    final tEmpty = context.tr('模型名不能为空。');
    final tAdded = context.tr('加好了。');
    final nameCtl = TextEditingController();
    final labelCtl = TextEditingController();
    final providerCtl = TextEditingController(text: MediaModels.builtinProvider);
    final baseCtl = TextEditingController(
        text: MediaModels.builtins().first.baseUrl);
    // ⚠️ 用户 2026-10-12：「图像/视频模型貌似没有写 key 的位置」—— 确实没有：
    //    这里以前只有一句"Key 是从「云端大模型」里那家读的"，让用户自己去别处找。
    //    现在**就地**给一个 Key 输入框，填了就写进同一个凭据库（ProviderKeys），
    //    与「云端大模型」那份是同一处 —— 不新增第二份 Key 存储。
    final keyCtl = TextEditingController();
    String kind = 'image';
    // 点了「内置外部厂商」预设之后：记住它叫什么 + 那条**注意事项**（如实显示给用户）。
    String presetVendor = '';
    String presetNote = '';
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Padding(
          padding: EdgeInsets.only(
              left: 16, right: 16, bottom: MediaQuery.of(ctx).viewInsets.bottom + 16),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(context.tr('添加一个模型'),
                    style: TextStyle(
                        color: DshColors.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 10),
                Wrap(spacing: 8, children: <Widget>[
                  ChoiceChip(
                    label: Text(context.tr('图像模型')),
                    selected: kind == 'image',
                    onSelected: (_) => setLocal(() => kind = 'image'),
                  ),
                  ChoiceChip(
                    label: Text(context.tr('视频模型')),
                    selected: kind == 'video',
                    onSelected: (_) => setLocal(() => kind = 'video'),
                  ),
                ]),
                const SizedBox(height: 10),
                // 内置厂商那一排：**图像 6 家 / 视频 4 家**（2026-10-11 补上视频）。
                // 点一下把「端点 + 建议模型名 + 厂家 id」都填好（模型名可改）。
                Text(context.tr('内置外部厂商（点一下自动填好端点与模型名）'),
                    style: TextStyle(
                        color: DshColors.textDim,
                        fontSize: 12,
                        fontWeight: FontWeight.w600)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final p in (kind == 'image'
                        ? MediaModels.externalPresets
                        : MediaModels.externalVideoPresets))
                      ActionChip(
                        label: Text(p.vendor,
                            style: const TextStyle(fontSize: 11.5)),
                        onPressed: () => setLocal(() {
                          nameCtl.text = p.model;
                          baseCtl.text = p.baseUrl;
                          providerCtl.text = p.provider;
                          presetVendor = p.vendor;
                          presetNote = p.note;
                        }),
                      ),
                  ],
                ),
                if (presetNote.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  // ⚠️ 必须走 `context.tr()`：这些 note 是数据表里的中文，
                  //    直接 `Text(presetNote)` 在英/日/韩下**会露中文**
                  //   （0.61 起就是这样，2026-10-11 补锚点时一并修掉）。
                  Text(context.tr(presetNote),
                      style: TextStyle(
                          color: DshColors.accent,
                          fontSize: 11,
                          height: 1.4)),
                ],
                const SizedBox(height: 6),
                if (kind == 'image')
                  Text(
                    context.tr('图像请求的形状**按各家的文档写**（size 是像素值还是 1K/2K '
                        '档位、参考图放哪、要不要 response_format 都不同）—— 本机没有'
                        '这些厂家的 Key，**能不能通要试**；失败会把上游原话显示出来。'),
                    style: TextStyle(
                        color: DshColors.textFaint, fontSize: 11, height: 1.5),
                  )
                else
                  Text(
                    context.tr('视频请求的形状同样按各家文档写：豆包 Seedance（方舟异步任务）/ '
                        'MiniMax / 通义万相（百炼异步）/ 硅基流动 各一套 —— '
                        '**能不能通要试**；失败会把上游原话显示出来。'),
                    style: TextStyle(
                        color: DshColors.textFaint, fontSize: 11, height: 1.5),
                  ),
                if (presetVendor.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    context.tr('记得先在「云端大模型」里把「{0}」这家配好'
                        '（厂家 id 用 {1}）—— Key 是从那边读的。',
                        <Object?>[presetVendor, providerCtl.text]),
                    style: TextStyle(
                        color: DshColors.textFaint, fontSize: 11, height: 1.5),
                  ),
                ],
                const SizedBox(height: 8),
                TextField(
                  controller: nameCtl,
                  decoration: InputDecoration(
                      labelText: context.tr('模型名（发给上游的 id）'),
                      hintText: 'agnes-image-2.5-flash',
                      border: const OutlineInputBorder(),
                      isDense: true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: labelCtl,
                  decoration: InputDecoration(
                      labelText: context.tr('显示名（可留空）'),
                      border: const OutlineInputBorder(),
                      isDense: true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: baseCtl,
                  decoration: InputDecoration(
                      labelText: context.tr('端点'),
                      border: const OutlineInputBorder(),
                      isDense: true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: providerCtl,
                  decoration: InputDecoration(
                      labelText: context.tr('厂家 id（用它读 Key）'),
                      hintText: 'agnes',
                      border: const OutlineInputBorder(),
                      isDense: true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: keyCtl,
                  obscureText: true,
                  decoration: InputDecoration(
                      labelText: context.tr('API Key（可以直接在这里填）'),
                      hintText: context.tr('留空 = 不改动已存的 Key'),
                      border: const OutlineInputBorder(),
                      isDense: true),
                ),
                const SizedBox(height: 6),
                Text(
                  context.tr('Key 存在「{0}」这家厂家名下（与「云端大模型」里那份是**同一个地方**，'
                      '填一次两边都认）。留空就不动它 —— 所以这里**从不回显已存的 Key**。',
                      <Object?>[providerCtl.text.trim().isEmpty
                          ? MediaModels.builtinProvider
                          : providerCtl.text.trim()]),
                  style: TextStyle(
                      color: DshColors.textFaint, fontSize: 11, height: 1.5),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(true),
                    child: Text(context.tr('保存')),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok != true) return;
    final id = nameCtl.text.trim();
    if (id.isEmpty) {
      await _toast(tEmpty);
      return;
    }
    final typedKey = keyCtl.text.trim();
    if (typedKey.isNotEmpty) {
      // 写进同一个凭据库 —— 与「云端大模型」共用，不新增第二份存储。
      await ProviderKeys.write(providerCtl.text.trim().isEmpty
          ? MediaModels.builtinProvider
          : providerCtl.text.trim(), typedKey);
    }
    final provider = providerCtl.text.trim().isEmpty
        ? MediaModels.builtinProvider
        : providerCtl.text.trim();
    final base = baseCtl.text.trim().isEmpty
        ? MediaModels.builtins().first.baseUrl
        : baseCtl.text.trim();
    await MediaModels.add(
      filesDir: widget.runtime.filesDir,
      model: MediaModelSpec(
        provider: provider,
        id: id,
        baseUrl: base,
        label: labelCtl.text.trim(),
        apiKeyEnv: 'AGNES_API_KEY',
        kind: kind,
      ),
    );
    _reload();
    await _toast(tAdded);
  }

  Future<void> _remove(MediaModelSpec m) async {
    final tRemoved = context.tr('已删除。');
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('删掉「{0}」？', <Object?>[m.displayName])),
        content: Text(context.tr('只是从影视页的候选里去掉，不影响你的 Key。')),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(context.tr('取消'))),
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(context.tr('删除'))),
        ],
      ),
    );
    if (yes != true) return;
    await MediaModels.remove(filesDir: widget.runtime.filesDir, route: m.route);
    _reload();
    await _toast(tRemoved);
  }

  @override
  Widget build(BuildContext context) {
    final img = MediaModels.selected(_cfg, 'image');
    final vid = MediaModels.selected(_cfg, 'video');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      DshRichText(
        context.tr('影视页（生图 / 生视频 / 短剧每镜）**用哪个模型**在这里定：'
            '与会话模型**分开**，改动不会影响你在会话里选的模型。'),
        style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
      ),
      const SizedBox(height: 8),
      _row(context.tr('生图用'), img.displayName, () => _pick('image')),
      _row(context.tr('生视频用'), vid.displayName, () => _pick('video')),
      const Divider(height: 18),
      // ── 厂家的 Key（用户 2026-10-12：「图像/视频模型貌似没有写 key 的位置」）──
      //
      // 以前只在「添加模型」的说明里写了一句"Key 是从「云端大模型」里那家读的"，
      // 用户找不到地方填。现在**这一页就有**：每个用到的厂家一行，显示配没配，
      // 点一下就填。写的是**同一个凭据库**（ProviderKeys），不是第二份。
      Text(context.tr('各厂家的 Key（点一下就能填）'),
          style: TextStyle(
              color: DshColors.textDim,
              fontSize: 11.5,
              fontWeight: FontWeight.w600)),
      const SizedBox(height: 2),
      Text(
        context.tr('图像 / 视频走哪家，就用哪家的 Key；存的位置和「云端大模型」**同一个**，'
            '在哪边填都认。'),
        style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.4),
      ),
      const SizedBox(height: 4),
      for (final pid in _providersInUse())
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(
            _keyState[pid] == true ? Icons.key : Icons.key_off_outlined,
            size: 18,
            color: _keyState[pid] == true ? DshColors.ok : DshColors.err,
          ),
          title: Text(pid,
              style: TextStyle(color: DshColors.text, fontSize: 12.5)),
          subtitle: Text(
              _keyState[pid] == true
                  ? context.tr('已配 Key')
                  : context.tr('还没配 Key —— 没凭据这条模型必然失败'),
              style: TextStyle(
                  color: _keyState[pid] == true
                      ? DshColors.textFaint
                      : DshColors.err,
                  fontSize: 11)),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
            // 「去注册 / 拿 Key」—— 用户 2026-10-12：「也可以给注册地址」。
            // 地址来自 media_models.dart 的 registerUrls（唯一来源是脚本里的表）；
            // 自定义厂家没有地址 → 不显示链接（**不猜**）。
            if (MediaVendors.registerUrl(pid).isNotEmpty)
              TextButton(
                onPressed: () => _openRegister(pid),
                child: Text(context.tr('去哪拿 Key')),
              ),
            TextButton(
              onPressed: () => _editKey(pid),
              child: Text(_keyState[pid] == true
                  ? context.tr('换一把')
                  : context.tr('填 Key')),
            ),
          ]),
        ),
      const Divider(height: 18),
      for (final kind in <String>['image', 'video']) ...<Widget>[
        Text(kind == 'image' ? context.tr('可选的图像模型') : context.tr('可选的视频模型'),
            style: TextStyle(
                color: DshColors.textDim,
                fontSize: 11.5,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        for (final m in MediaModels.choices(_cfg, kind))
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(
              MediaModels.selected(_cfg, kind).route == m.route
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 18,
              color: MediaModels.selected(_cfg, kind).route == m.route
                  ? DshColors.accent
                  : DshColors.textDim,
            ),
            title: Text(m.displayName,
                style: TextStyle(color: DshColors.text, fontSize: 12.5)),
            subtitle: Text(
                m.route + (m.builtin ? context.tr(' · 内置（免费档）') : ''),
                style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
            onTap: () async {
              await MediaModels.select(
                  filesDir: widget.runtime.filesDir, kind: m.kind, route: m.route);
              _reload();
            },
            trailing: m.builtin
                ? null
                : IconButton(
                    icon: const Icon(Icons.delete_outline, size: 18),
                    onPressed: () => _remove(m),
                  ),
          ),
      ],
      const SizedBox(height: 6),
      OutlinedButton.icon(
        onPressed: _add,
        icon: const Icon(Icons.add, size: 18),
        label: Text(context.tr('添加一个模型')),
      ),
      const SizedBox(height: 8),
      Text(
        context.tr('⚠️ 边界（别踩）：图像与视频都**按厂家的形状**发 —— 端点、参数名、'
            '轮询各不相同（唯一来源是 assets/toolbox/media-vendors.mjs）。'
            '本机没有这些厂家的 Key、也没法真机验证，所以**能不能通要试**；'
            '失败了会把上游原话显示出来，不假装成功。'),
        style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
      ),
      if (_notice != null) ...<Widget>[
        const SizedBox(height: 6),
        Text(_notice!,
            style: TextStyle(color: DshColors.err, fontSize: 11, height: 1.5)),
      ],
    ]);
  }

  /// 这一页里**实际用到的**厂家 id（配置过的模型 + 内置那家），去重且稳定排序。
  List<String> _providersInUse() {
    final ids = <String>{
      MediaModels.builtinProvider,
      for (final m in _cfg.custom) m.provider.trim(),
    }..removeWhere((e) => e.isEmpty);
    final list = ids.toList()..sort();
    // 内置那家（agnes）排最前 —— 它是默认路径。
    if (list.remove(MediaModels.builtinProvider)) {
      list.insert(0, MediaModels.builtinProvider);
    }
    return list;
  }

  Widget _row(String label, String value, VoidCallback onTap) {
    return Row(children: <Widget>[
      SizedBox(
        width: 68,
        child: Text(label,
            style: TextStyle(
                color: DshColors.textDim,
                fontSize: 11.5,
                fontWeight: FontWeight.w600)),
      ),
      Expanded(
        child: Text(value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: DshColors.text, fontSize: 12.5)),
      ),
      TextButton(onPressed: onTap, child: Text(context.tr('换一个'))),
    ]);
  }
}
