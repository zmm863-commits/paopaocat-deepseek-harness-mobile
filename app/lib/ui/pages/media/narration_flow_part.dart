part of '../media_page.dart';

// narration_flow：media_page 的一段连续功能（0.88，E2 第二批）。
// 按**连续区间**整段搬：区间两端都是方法起点，不会切到半个方法。
// extension 与 _MediaPageState 同库，私有成员照旧可见，行为逐字不变。
extension _MediaNarrationFlow on _MediaPageState {

  Widget _narIntro(String text) => Text(text,
      style: TextStyle(color: DshColors.textFaint, fontSize: 11.5, height: 1.5));

  // ───────────────────────────────── 本机离线配音（B 方案）

  /// 「配音 → 本机离线」那一块：模型状态 + 下载 + 说话人 + 试听。
  ///
  /// 为什么把"装模型"做进这一块、而不是新开一个设置页：
  /// 用户是在**要配音的时候**才发现"这台手机没引擎"，那就该在这条路径上
  /// 一步解决掉，而不是让他再去别处找一个入口（本地大模型那次撤入口的教训）。
  Widget _localTtsBlock() {
    final tts = LocalTts(widget.runtime.filesDir);
    final installed = tts.installed;
    final have = _ttsInstaller.downloadedBytes();
    final err = _ttsInstallError;
    final speakers = tts.speakers();
    final sid = int.tryParse(_ttsVoiceId.trim()) ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: installed
                ? DshColors.accent.withValues(alpha: 0.08)
                : DshColors.text.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
            border: Border.all(
                color: installed
                    ? DshColors.accent.withValues(alpha: 0.35)
                    : DshColors.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(installed ? Icons.check_circle_outline : Icons.download_outlined,
                      size: 16,
                      color: installed ? DshColors.accent : DshColors.textDim),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                        installed
                            ? context.tr('本机离线配音的模型**已经装好**了（占约 32 MB，离线可用）。')
                            : context.tr('还没装模型：要下 **31.5 MB**（装好后占约 32 MB），下完自动解包。'),
                        style: TextStyle(
                            color: installed ? DshColors.accent : DshColors.text,
                            fontSize: 12,
                            height: 1.4)),
                  ),
                ],
              ),
              if (!installed) ...<Widget>[
                const SizedBox(height: 8),
                if (_ttsInstalling) ...<Widget>[
                  LinearProgressIndicator(
                    value: _ttsInstallFrac <= 0 ? null : _ttsInstallFrac,
                    minHeight: 3,
                    backgroundColor: DshColors.line,
                    color: DshColors.accent,
                  ),
                  const SizedBox(height: 4),
                  Text(_ttsInstallLabel,
                      style: TextStyle(color: DshColors.textDim, fontSize: 11)),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => _ttsInstallCancel?.cancel(),
                      child: Text(context.tr('取消'), style: const TextStyle(fontSize: 12)),
                    ),
                  ),
                ] else
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: _installLocalTts,
                      icon: const Icon(Icons.download_outlined, size: 16),
                      label: Text(
                          have > 0
                              ? context.tr('继续下载（已下 {0} MB）',
                                  <Object?>[(have / 1048576).toStringAsFixed(1)])
                              : context.tr('下载模型（31.5 MB）'),
                          style: const TextStyle(fontSize: 12.5)),
                    ),
                  ),
                if (err != null) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(err,
                      style: TextStyle(color: DshColors.err, fontSize: 11.5, height: 1.4)),
                ],
                const SizedBox(height: 6),
                Text(
                  context.tr('装不动也不要紧：这个模型包里 172 MB 的规则文件**不会解出来**'
                      '（实测对我们没用），所以只占约 32 MB。也可以手动装 —— 把这几个文件'
                      '放进下面这个目录：\n{0}',
                      <Object?>[tts.modelDir]),
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5),
                ),
              ],
              if (installed) ...<Widget>[
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                          context.tr('说话人：{0}（共 {1} 个，试听一下挑一个）', <Object?>[
                            sid < speakers.length ? speakers[sid] : '#$sid',
                            '${speakers.length}',
                          ]),
                          style: TextStyle(color: DshColors.textDim, fontSize: 11.5)),
                    ),
                    TextButton(
                      onPressed: () => _pickLocalSpeaker(tts, speakers),
                      child: Text(context.tr('换一个'), style: const TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _localSampleBusy ? null : () => _previewLocalTts(tts, sid),
                    icon: const Icon(Icons.hearing_outlined, size: 16),
                    label: Text(
                        _localSampleBusy
                            ? context.tr('正在合成…')
                            : context.tr('试听这一句'),
                        style: const TextStyle(fontSize: 12.5)),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// 下载 + 校验 + 解包（可取消；已下载的部分会留着续传）。
  Future<void> _installLocalTts() async {
    final cancel = TtsInstallCancel();
    setState(() {
      _ttsInstalling = true;
      _ttsInstallError = null;
      _ttsInstallCancel = cancel;
      _ttsInstallFrac = 0;
      _ttsInstallLabel = context.tr('准备中…');
    });
    final r = await _ttsInstaller.install(
      cancel: cancel,
      onProgress: (frac, label) {
        if (!mounted) return;
        setState(() {
          _ttsInstallFrac = frac;
          _ttsInstallLabel = label;
        });
      },
    );
    if (!mounted) return;
    setState(() {
      _ttsInstalling = false;
      _ttsInstallCancel = null;
      _ttsInstallError = r.ok ? null : (r.error ?? context.tr('安装失败（没有更多信息）'));
    });
    _toast(r.ok
        ? context.tr('装好了：本机离线配音现在可以用了（离线、零 Key）。')
        : context.tr('没装上：{0}', <Object?>[r.error ?? '']));
  }

  /// 选说话人：这个模型有 174 个（aishell3 数据集编号）。
  ///
  /// ⚠️ **不许编"男声/女声"** —— 编号里没有这个信息，编了就是骗人。
  /// 所以只给编号 + 一个「试听这一句」，让他自己挑。
  Future<void> _pickLocalSpeaker(LocalTts tts, List<String> speakers) async {
    final cur = int.tryParse(_ttsVoiceId.trim()) ?? 0;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: speakers.length,
          itemBuilder: (c, i) => ListTile(
            dense: true,
            leading: Icon(
              i == cur ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              size: 18,
              color: i == cur ? DshColors.accent : DshColors.textDim,
            ),
            title: Text(speakers[i],
                style: TextStyle(color: DshColors.text, fontSize: 12.5)),
            subtitle: Text(context.tr('第 {0} 号', <Object?>['$i']),
                style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
            onTap: () => Navigator.of(ctx).pop(i),
          ),
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _ttsVoiceId = '$picked');
    await widget.settings.setTtsVoice(TtsSource.local.name, '$picked');
  }

  /// 试听：合成一句话到**当前工作区**，这样「资料库」里点一下就能听
  /// （不自己造播放器；App 内播放那条路已经在资料库里了）。
  Future<void> _previewLocalTts(LocalTts tts, int sid) async {
    setState(() => _localSampleBusy = true);
    try {
      final paths = await DshHost.getPaths();
      final filesDir = (paths['filesDir'] as String?) ?? '';
      final ws = resolveWorkspaceFromFilesDir(filesDir).path;
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final out = '$ws/本机离线配音-试听-$stamp.wav';
      await Future<void>.delayed(const Duration(milliseconds: 30));
      final file = tts.synthesizeToWav(
        text: '这是本机离线配音的试听，声音完全在这台手机上算出来。',
        outPath: out,
        sid: sid,
        speed: _ttsSpeed,
      );
      if (!mounted) return;
      _toast(context.tr('样音已生成：{0}（去「资料库」里点一下就能听）',
          <Object?>[file.split('/').last]));
    } on LocalTtsException catch (e) {
      if (mounted) _toast(context.tr('试听失败：{0}', <Object?>[e.message]));
    } catch (e) {
      if (mounted) _toast(context.tr('试听失败：{0}', <Object?>['$e']));
    } finally {
      if (mounted) setState(() => _localSampleBusy = false);
    }
  }

  /// 口播/短剧共用的选项：画幅 + **配音**（来源 / 音色 / 语速）。
  ///
  /// ⚠️ 配音来源**默认是系统 TTS** —— 这个 App 是给网友用的，不能假设他们注册过
  /// 某家云 TTS。系统配音零配置、免费、可离线；MiMo / MiniMax 只是"想要更自然
  /// 音色"时的可选升级，而且界面上必须**写清它需要 Key**，
  /// 不能让用户选了才发现用不了。
  ///
  /// 三家的差异如实写在界面上（不是营销话术）：
  ///   * 系统 —— 输出 wav，语速走原生参数；
  ///   * MiMo —— 输出 **wav**（官方文档的非流式格式；没看到 mp3 的写法，不编），
  ///     语速**没有数值参数**、只能拼成自然语言指令，所以只给三档；
  ///   * MiniMax —— 输出 **mp3**，语速是真正的倍率（滑杆），音色可现拉。
  Widget _narOptions() => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _chips(
            label: context.tr('画幅'),
            choices: const <String>['9:16', '16:9', '1:1'],
            selected: _narSize,
            onSelect: _narBusy ? (_) {} : (v) => setState(() => _narSize = v),
          ),
          const SizedBox(height: 8),
          Text(context.tr('配音'),
              style: TextStyle(
                  color: DshColors.textDim,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 6, children: <Widget>[
            // 「本机离线」放最前：它**零 Key、离线**，是这台手机唯一"一定能出声"的路
            // （用户 2026-10-13 要求；他那台手机没有系统 TTS 引擎）。
            ChoiceChip(
              label: Text(context.tr('本机离线（零 Key）'),
                  style: const TextStyle(fontSize: 12.5)),
              selected: _ttsSource == TtsSource.local,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              onSelected: _narBusy ? null : (_) => _pickTtsSource(TtsSource.local),
            ),
            ChoiceChip(
              label: Text(context.tr('系统配音（零配置）'),
                  style: const TextStyle(fontSize: 12.5)),
              selected: _ttsSource == TtsSource.system,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              onSelected: _narBusy ? null : (_) => _pickTtsSource(TtsSource.system),
            ),
            ChoiceChip(
              label: Text(context.tr('MiMo（更自然·需 Key）'),
                  style: const TextStyle(fontSize: 12.5)),
              selected: _ttsSource == TtsSource.mimo,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              onSelected: _narBusy ? null : (_) => _pickTtsSource(TtsSource.mimo),
            ),
            ChoiceChip(
              label: Text(context.tr('MiniMax（多音色·需 Key）'),
                  style: const TextStyle(fontSize: 12.5)),
              selected: _ttsSource == TtsSource.minimax,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              onSelected: _narBusy ? null : (_) => _pickTtsSource(TtsSource.minimax),
            ),
          ]),
          const SizedBox(height: 6),
          Text(
            switch (_ttsSource) {
              // 如实说明：这是唯一"零 Key"的云端替代，但要下一次模型，而且音色偏机械。
              TtsSource.local => context.tr('完全在本机算出来的配音：**不用联网、不用任何 Key、免费**。'
                  '代价要说清：① 第一次要**下一次模型**（31.5 MB，装好后占约 32 MB 磁盘）；'
                  '② 音色**比云端机械**（多说话人离线模型就是这样）；'
                  '③ 手机上的实际速度**还没在真机上量过**。'),
              // ⚠️ 这里**不能**写"任何设备都能用"：2026-10-12 真机反馈第 2/3 条 ——
              //    用户的手机（nubia NX809J / Android 16）**一个 TTS 引擎都没有**，
              //    于是口播和短剧的配音"完全无法使用"。系统配音确实是零配置，但
              //    "零配置"≠"一定有"。如实说清 + 给两条能走通的路。
              TtsSource.system => context.tr('用手机自带的语音朗读：零配置、免费、可离线。'
                  '⚠️ **但不是每台手机都装了语音引擎或中文语音包** —— 遇到"没有可用的文字转语音引擎"时，'
                  '下面两条路任选：① 去系统设置里装一个引擎并下载中文语音包；'
                  '② 改用 MiMo 或 MiniMax（都要一个 API Key，见下）。'),
              TtsSource.mimo => context.tr('MiMo 的音色更自然，但**需要**你在「设置 → 云端大模型 → MiMo」里'
                  '先填一个 API Key（`tp-` 开头的套餐 Key 会自动走套餐端点）。'
                  '它出的是 wav（官方文档的格式），语速只能靠指令描述、所以只给三档。'),
              TtsSource.minimax => context.tr('MiniMax 出 mp3、语速是真正的倍率，音色可以**从你的账号里拉取**'
                  '（官方接口现拉，不是我们编的清单）。**需要**你在「设置 → 云端大模型 → MiniMax」里先填 API Key。'),
            },
            style: TextStyle(
                color: DshColors.textFaint, fontSize: 11, height: 1.45),
          ),
          if (_ttsSource == TtsSource.system)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _narBusy
                    ? null
                    : () => setState(() => _ttsSource = TtsSource.mimo),
                child: Text(context.tr('这台手机没有语音引擎？改用 MiMo（需 Key）'),
                    style: const TextStyle(fontSize: 12)),
              ),
            ),
          if (_ttsSource == TtsSource.local) ...<Widget>[
            const SizedBox(height: 10),
            _localTtsBlock(),
          ],
          if (_ttsSource != TtsSource.system && _ttsSource != TtsSource.local) ...<Widget>[
            const SizedBox(height: 10),
            _voicePicker(),
            const SizedBox(height: 6),
            _speedPicker(),
            const SizedBox(height: 4),
            Text(
              _ttsSource == TtsSource.mimo
                  ? context.tr('MiMo 的官方接口没有数值语速参数，所以这三档是拼进风格指令里的'
                      '（「语速放慢一些」这类），效果由模型理解。')
                  : context.tr('语速是发给 MiniMax 的倍率（1.00× 为原速）。'
                      '音色列表拉不到也不影响用：默认音色照样能配。'),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 10.5, height: 1.45),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _narBusy ? null : widget.onOpenSettings,
                child: Text(context.tr('去设置里填 Key'),
                    style: const TextStyle(fontSize: 12)),
              ),
            ),
          ],
        ],
      );

  /// 单张图的行（形象图）。
  Widget _singleImageRow({
    required String label,
    required String? path,
    required VoidCallback onPick,
    required VoidCallback onClear,
  }) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Text(label,
          style: TextStyle(
              color: DshColors.textDim,
              fontSize: 11.5,
              fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Row(children: <Widget>[
        if (path != null)
          Stack(children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(DshMetrics.radius(8)),
              child: Image.file(File(path),
                  width: 56, height: 56, fit: BoxFit.cover),
            ),
            Positioned(
              right: -6,
              top: -6,
              child: IconButton(
                iconSize: 16,
                icon: const Icon(Icons.cancel, color: Colors.white70),
                onPressed: _narBusy ? null : onClear,
              ),
            ),
          ])
        else
          OutlinedButton.icon(
            onPressed: _narBusy ? null : onPick,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: Text(context.tr('选一张图')),
          ),
      ]),
    ]);
  }

  /// 把一句话交给某个「专家」扩写，然后**填进当前正在编辑的那个框**。
  Future<void> _expandExpert(PromptExpert expert) async {
    final ctl = _seg == 4 ? _dramaCtl : (_seg == 3 ? _talkCtl : _imgCtl);
    final input = ctl.text.trim();
    if (input.isEmpty) {
      _toast(context.tr('先写一句大概的想法，我再帮你写专业。'));
      return;
    }
    _toast(context.tr('正在让「{0}」写…', <Object?>[expert.name]));
    final cfg = ConfiguredModels.readConfig(widget.runtime.filesDir);
    final r = await expandPrompt(expert: expert, input: input, cfg: cfg);
    if (!mounted) return;
    if (!r.ok) {
      _toast(r.error ?? context.tr('扩写失败。'), long: true);
      return;
    }
    ctl.text = r.text!;
    _toast(context.tr('写好了，可以直接改或直接生成。'));
  }

  void _cancelNarration() {
    _narCancel = true;
    _narProc?.kill();
    _toast(context.tr('已取消。'));
  }

  /// 口播 / 短剧的**同一条流水线**（只差"镜从哪来"）。
  ///
  /// 逐镜：配音（MiMo TTS）→ 画面（形象图 / 或按该行用生图）→ 字幕画在画面上 →
  /// 最后交给 `make-narration.mjs` 合成。字幕**必须**在 App 侧画（见
  /// `data/subtitle_frame.dart` 的说明：随包 ffmpeg 没有 subtitles/drawtext 滤镜）。
  Future<void> _runNarration({required bool drama}) async {
    final ctl = drama ? _dramaCtl : _talkCtl;
    final raw = ctl.text.trim();
    if (raw.isEmpty) {
      _toast(context.tr(drama ? '先写几个镜头（一行一个）。' : '先把要念的稿子写进来。'));
      return;
    }
    // 口播：自动分段；短剧：一行一镜（空行跳过）
    final segments = drama
        ? raw
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty)
            .toList()
        : NarrationSegmenter.split(raw);
    if (segments.isEmpty) {
      _toast(context.tr('没有可用的内容。'));
      return;
    }
    final (w, h) = _narPixels;
    final baseImage = drama ? _dramaImage : _talkImage;
    // ⚠️ 下面要连续 await（配音/生图/渲染/合成），而每一镜都要报进度文案。
    //    这里**先把文案取出来**：既避开"await 之后用 context"的问题，
    //    也避免"页面已经被回收还去读 context"。
    final tDubbing = context.tr('配音 {0}/{1}：{2}');
    final tPicture = context.tr('画第 {0}/{1} 镜的画面…');
    final tSubtitle = context.tr('画字幕 {0}/{1}');
    final tCompose = context.tr('合成中…（{0} 镜）');
    final tPicFail = context.tr('第 {0} 镜的画面没生成出来。');
    final tFrameFail = context.tr('第 {0} 镜的字幕帧没渲染出来。');
    final tGeneric = context.tr('生成失败（没有更多信息）。');
    final tNoVoice = context.tr('第 {0} 镜起**跳过配音**（{1}）—— 改成"画面 + 字幕"的静音片继续做完，'
        '后面每一镜都不再尝试配音。');

    setState(() {
      _narBusy = true;
      _narCancel = false;
      _narResult = null;
      _narNoVoiceReason = null;
      _narLog = <String>[];
      _narStarted = DateTime.now();
      _narElapsed = 0;
    });
    _startNarTick();

    final work = Directory('${_media.rootDir.path}/narration/'
        'run-${DateTime.now().millisecondsSinceEpoch}')
      ..createSync(recursive: true);
    final shots = <Map<String, Object>>[];

    String? failReason;
    // 「这一次没有配音」的原因（一旦置上，后面每一镜都不再尝试配音）。
    String? noVoiceReason;
    for (var i = 0; i < segments.length; i += 1) {
      if (_narCancel) {
        failReason = null;
        break;
      }
      final text = segments[i];
      final n = segments.length;
      // ① 配音
      //
      // ⚠️ 2026-10-13（用户要求「A 方案」）：**配音失败不再中断整条流程** ——
      //    以前这里是 `failReason = tts.error; break;`，于是"手机没有 TTS 引擎"
      //    这种环境问题会让口播/短剧**彻底不能用**（画面和字幕其实都已经能做了）。
      //    现在第一次失败就记原因，之后每一镜都跳过配音，照样出"画面 + 字幕"的静音片，
      //    并在结果卡上明确写出原因（`_narNoVoiceReason`）。
      //    合成器本来就支持静音镜：`make-narration.mjs` 里 `audio` 可省，
      //    缺的时候就按 `shot.seconds` 走（见那个脚本的注释）。
      String? audio;
      if (noVoiceReason == null) {
        _narLogAdd(_fill(tDubbing, <Object?>['${i + 1}', '$n', _short(text)]));
        // 后缀按**这一家真实输出的格式**走：MiniMax 出 mp3，系统/MiMo 出 wav。
        // 写死 `.wav` 会让 mp3 顶着 wav 后缀进合成（ffprobe 一般认内容，但不干净，
        // 而且真出问题时排查会先怀疑编码而不是文件名）。
        final audioPath = '${work.path}/seg$i${ttsExtensionFor(_ttsSource)}';
        final tts = await synthesizeSpeech(
          text: text,
          outPath: audioPath,
          source: _ttsSource,
          voice: _ttsVoiceId.isEmpty ? null : _ttsVoiceId,
          speed: _ttsSpeed,
        );
        if (tts.ok) {
          audio = audioPath;
        } else {
          noVoiceReason = tts.error;
          _narLogAdd(_fill(tNoVoice, <Object?>['${i + 1}', tts.error ?? tGeneric]));
        }
      }
      // 这一镜的时长：有配音时合成器会用音频的真实长度（忽略这个值），
      // 没配音时就靠它 —— 所以**总是**带上，别再让静音镜一律 3 秒。
      final seconds = estimateSpeechSeconds(text);
      // ② 画面（短剧 + 开了"每镜生成" → 用生图按该行文本画一张）
      String? picture = baseImage;
      if (drama && _dramaPerShot) {
        _narLogAdd(_fill(tPicture, <Object?>['${i + 1}', '$n']));
        final gen = await _media.generateImage(
          prompt: text,
          size: '1K',
          ratio: _narSize,
          outPath: '${work.path}/pic$i.png',
          model: _imageModel,
        );
        if (!gen.ok) {
          failReason = gen.error ?? _fill(tPicFail, <Object?>['${i + 1}']);
          break;
        }
        picture = gen.file;
      }
      if (_narCancel) {
        failReason = null;
        break;
      }
      // ③ 字幕画在画面上（App 侧，用手机自带中文字体）
      _narLogAdd(_fill(tSubtitle, <Object?>['${i + 1}', '$n']));
      final frame = await SubtitleFrameRenderer.render(
        imagePath: picture,
        text: text,
        width: w,
        height: h,
        outPath: '${work.path}/frame$i.png',
      );
      if (frame == null) {
        failReason = _fill(tFrameFail, <Object?>['${i + 1}']);
        break;
      }
      shots.add(<String, Object>{
        'image': frame,
        if (audio != null) 'audio': audio,
        'seconds': seconds,
      });
    }

    if (failReason == null && !_narCancel && shots.isNotEmpty) {
      // ④ 合成
      _narLogAdd(_fill(tCompose, <Object?>['${shots.length}']));
      final spec = jsonEncode(<String, Object>{
        'size': '${w}x$h',
        'fps': 25,
        'shots': shots,
      });
      final r = await _media.composeNarration(
        specJson: spec,
        onLog: (line) => _narLogAdd(line),
        onProcess: (p) => _narProc = p,
      );
      _narProc = null;
      if (!mounted) return;
      setState(() {
        _narBusy = false;
        _narResult = r;
        _narNoVoiceReason = noVoiceReason;
      });
      if (r.ok) {
        _reloadItems();
        _toast(context.tr('生成好了，已放进「作品」。'));
      }
      return;
    }

    if (!mounted) return;
    setState(() {
      _narBusy = false;
      _narResult = _narCancel
          ? null
          : MediaResult(
              ok: false,
              exitCode: 1,
              log: '错误：${failReason ?? tGeneric}',
            );
    });
  }

  void _startNarTick() {
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _narElapsed = DateTime.now().difference(_narStarted!).inSeconds;
      });
    });
  }

  void _narLogAdd(String line) {
    if (!mounted) return;
    setState(() {
      final next = <String>[..._narLog, line];
      _narLog = next.length > 40 ? next.sublist(next.length - 40) : next;
    });
  }

  static String _short(String s) => s.length <= 18 ? s : '${s.substring(0, 18)}…';

  /// 把已经取好的译文模板里的 `{0}`/`{1}`… 填上（与 i18n 的占位符规则一致）。
  static String _fill(String template, List<Object?> args) {
    var out = template;
    for (var i = 0; i < args.length; i++) {
      out = out.replaceAll('{$i}', '${args[i]}');
    }
    return out;
  }

  Widget _narrationProgress() {
    if (_narBusy) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: DshColors.surface,
          borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
          border: Border.all(color: DshColors.line, width: 0.8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
          Row(children: <Widget>[
            const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Text(context.tr('已等 {0}', <Object?>[_hms(_narElapsed)]),
                style: TextStyle(color: DshColors.text, fontSize: 12.5)),
            const Spacer(),
            TextButton(onPressed: _cancelNarration, child: Text(context.tr('取消'))),
          ]),
          const SizedBox(height: 4),
          Text(
            context.tr('配音 + 画字幕 + 合成都在手机上做，镜数多会比较慢，别急。'),
            style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.4),
          ),
          if (_narLog.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            // 让人看见"卡在哪一步"：最近三行
            for (final line in _narLog.length <= 3
                ? _narLog
                : _narLog.sublist(_narLog.length - 3))
              Text(line,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: DshColors.textDim, fontSize: 11)),
          ],
        ]),
      );
    }
    final r = _narResult;
    if (r == null) return const SizedBox.shrink();
    // ⚠️ 没有配音时，**结果卡上方必须有一条明确的横幅**（2026-10-13 A 方案）：
    //    我们选择"没有配音也把片子做出来"，那就有义务让用户一眼看出"这条是静音片"，
    //    而不是拿到一个不出声的视频还以为配音坏了。横幅里同时给出**下一步怎么办**。
    final noVoice = _narNoVoiceReason;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (r.ok && noVoice != null)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: DshColors.err.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
              border: Border.all(color: DshColors.err.withValues(alpha: 0.45)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(Icons.volume_off_outlined, size: 16, color: DshColors.err),
                    const SizedBox(width: 6),
                    Text(context.tr('这一条**没有配音**'),
                        style: TextStyle(
                            color: DshColors.err,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600)),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  context.tr('原因：{0}\n画面和字幕都在；每一镜的时长是按文字长度**估**的。'
                      '想要声音就改用 MiMo 或 MiniMax（各填一个 Key）再生成一次。',
                      <Object?>[noVoice]),
                  style: TextStyle(
                      color: DshColors.textDim, fontSize: 11.5, height: 1.5),
                ),
              ],
            ),
          ),
        // 复用生图/生视频那个结果卡片（它按后缀判断是图还是视频）
        _progressOrResult(
          busy: false,
          elapsed: _narElapsed,
          log: _narLog,
          result: r,
          patientNote: null,
          onCancel: _cancelNarration,
          onRetry: () => _runNarration(drama: _seg == 4),
        ),
      ],
    );
  }

  /// 选图 → 填到"形象图"（口播/短剧各一个）。
}
