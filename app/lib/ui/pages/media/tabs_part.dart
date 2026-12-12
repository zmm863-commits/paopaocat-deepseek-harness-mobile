part of '../media_page.dart';

// tabs：media_page 的一段连续功能（0.88，E2 第二批）。
// 按**连续区间**整段搬：区间两端都是方法起点，不会切到半个方法。
// extension 与 _MediaPageState 同库，私有成员照旧可见，行为逐字不变。
extension _MediaTabs on _MediaPageState {

  Widget _imageTab() {
    final provider = _imageProvider;
    final opts = MediaVendors.imageOptions(provider);
    // 尺寸标签跟着档位性质走：Agnes 是"清晰度档位"，别家是像素尺寸。
    final sizeLabel = opts.sizes.any((s) => s.contains('x'))
        ? context.tr('尺寸')
        : context.tr('清晰度');
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 90),
      children: <Widget>[
        _modelRow('image'),
        const SizedBox(height: 10),
        if (!MediaVendors.supportsImage(provider)) ...<Widget>[
          Text(
            context.tr('这家在本 App 里没接图像：点上面的「换一个」选一家支持图像的厂家。'),
            style: _optHint,
          ),
        ] else ...<Widget>[
          _promptField(
            controller: _imgCtl,
            hint: context.tr('想画什么？例如：一只橘猫坐在窗台上看雨'),
            onExpand: () => _expand(isImage: true),
          ),
          const SizedBox(height: 10),
          // ⚠️ 档位**从厂家矩阵取**，不再写死 —— 这家没有的那一项直接不显示
          //    （比如万相没有比例参数、MiniMax 没有 size）。
          if (opts.sizes.isNotEmpty)
            _chips(
              label: sizeLabel,
              choices: opts.sizes,
              selected: _size,
              onSelect: (v) => setState(() => _size = v),
            ),
          if (opts.sizes.isNotEmpty && opts.ratios.isNotEmpty)
            const SizedBox(height: 8),
          if (opts.ratios.isNotEmpty)
            _chips(
              label: context.tr('画面比例'),
              choices: opts.ratios,
              selected: _imgRatio,
              onSelect: (v) => setState(() => _imgRatio = v),
            ),
          const SizedBox(height: 8),
          Text(context.tr(opts.note), style: _optHint),
          if (_imgFallback.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              context.tr('已按这家支持的档位改成 {0}',
                  <Object?>[_imgFallback.join(' / ')]),
              style: _optHint.copyWith(color: DshColors.accent),
            ),
          ],
          if (opts.refs) ...<Widget>[
            const SizedBox(height: 10),
            _refRow(),
          ],
          const SizedBox(height: 14),
          _bigButton(
            busy: _imgBusy,
            label: context.tr('生成图片'),
            onTap: _runImage,
            onCancel: () => _cancel(true),
          ),
          if (_imgBusy || _imgResult != null) ...<Widget>[
            const SizedBox(height: 12),
            _progressOrResult(
              busy: _imgBusy,
              elapsed: _imgElapsed,
              log: _imgLog,
              result: _imgResult,
              patientNote: null,
              onCancel: () => _cancel(true),
              onRetry: _runImage,
            ),
          ],
        ],
      ],
    );
  }

  Widget _videoTab() {
    final provider = _videoProvider;
    final opts = MediaVendors.videoOptions(provider);
    // 这家在本 App 里没接视频（OpenAI / 用户自己填的厂家）：
    // **不给一个必然失败的按钮**，直接说清楚，并指回"换一个"。
    if (opts == null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 90),
        children: <Widget>[
          _modelRow('video'),
          const SizedBox(height: 10),
          Text(
            context.tr('这家在本 App 里没接视频：点上面的「换一个」选一家支持视频的厂家'
                '（Agnes / 豆包 Seedance / MiniMax / 通义万相 / 硅基流动）。'),
            style: _optHint,
          ),
        ],
      );
    }
    final secs = MediaVendors.secondsChoices(provider);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 90),
      children: <Widget>[
        _modelRow('video'),
        const SizedBox(height: 10),
        _promptField(
          controller: _vidCtl,
          hint: context.tr('想拍什么？例如：一只橘猫在木桌上伸懒腰然后跳下桌面，镜头缓慢右移'),
          onExpand: () => _expand(isImage: false),
        ),
        const SizedBox(height: 10),
        // ⚠️ 分辨率 / 时长 / 画幅都**从厂家矩阵取**：这家没有的那一项直接不显示
        //    （豆包 Seedance 不发分辨率、硅基流动没有时长参数），并在下面的小字里
        //    如实写一句为什么 —— 而不是给一个必然被忽略的选项。
        if (opts.resolutions.isNotEmpty)
          _chips(
            label: context.tr('分辨率'),
            choices: opts.resolutions,
            selected: _vidResolution,
            onSelect: (v) => setState(() => _vidResolution = v),
          ),
        if (opts.resolutions.isNotEmpty && secs.isNotEmpty)
          const SizedBox(height: 8),
        if (secs.isNotEmpty)
          _chips(
            label: context.tr('时长（秒）'),
            choices: secs,
            selected: _seconds,
            onSelect: (v) => setState(() => _seconds = v),
          ),
        if ((opts.resolutions.isNotEmpty || secs.isNotEmpty) &&
            opts.ratios.isNotEmpty)
          const SizedBox(height: 8),
        if (opts.ratios.isNotEmpty)
          _chips(
            label: context.tr('画幅'),
            choices: opts.ratios,
            selected: _vidRatio,
            onSelect: (v) => setState(() => _vidRatio = v),
          ),
        const SizedBox(height: 8),
        Text(context.tr(opts.note), style: _optHint),
        if (_vidFallback.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            context.tr('已按这家支持的档位改成 {0}',
                <Object?>[_vidFallback.join(' / ')]),
            style: _optHint.copyWith(color: DshColors.accent),
          ),
        ],
        if (opts.firstFrame) ...<Widget>[
          const SizedBox(height: 10),
          _firstFrameRow(),
        ],
        const SizedBox(height: 6),
        Text(
          context.tr('⚠️ 请求形状按各家的文档写（端点、参数名、轮询都不一样）—— '
              '**能不能通要试**；失败会把上游原话显示出来。'),
          style: _optHint,
        ),
        const SizedBox(height: 14),
        _bigButton(
          busy: _vidBusy,
          label: context.tr('生成视频'),
          onTap: _runVideo,
          onCancel: () => _cancel(false),
        ),
        if (_vidBusy || _vidResult != null) ...<Widget>[
          const SizedBox(height: 12),
          _progressOrResult(
            busy: _vidBusy,
            elapsed: _vidElapsed,
            log: _vidLog,
            result: _vidResult,
            // 视频要等几分钟是**正常**的，必须提前说，否则用户会以为卡死。
            patientNote: context.tr('视频是异步任务：几十秒到几分钟都正常，期间不会重复提交。'),
            onCancel: () => _cancel(false),
            onRetry: _runVideo,
          ),
        ],
      ],
    );
  }



  /// ⚠️ **i18n 扫描器的锚点**（不要删）。
  ///
  /// 上面两张表的**键就是界面文案**，而扫描器只收集源码里字面量形式的 `tr('…')`
  /// —— 写在数据表里的字符串它看不见，于是切到英/日/韩时这些 chip 还是中文。
  /// 界面上真正取用的是 `context.tr(label)`，这一段只负责"让扫描器看得到"。
  /// （同一个坑 `prompt_expert.dart` 踩过，那边也有同样的锚点。）
  // ignore: unused_element
  static void _i18nAnchors() {
    tr('通透');
    tr('电影感');
    tr('人像');
    tr('暖调');
    tr('冷调');
    tr('不美化');
    tr('右下');
    tr('左下');
    tr('右上');
    tr('左上');
    tr('底条');
  }

  TextStyle get _editHint =>
      TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.5);

  /// 生图 / 生视频里"这一家的档位说明"用的小字（比 [_editHint] 名字更通用）。
  TextStyle get _optHint => _editHint;

  /// 界面标签（**已经被 tr 翻译过**）→ 档位码。找不到给 null，调用方回退默认。
  ///
  /// 为什么不能用 `_editPresets[label]` 直接查：chip 传回来的是**译文**
  /// （切到日语就是日文），拿它查中文键必然查不到，于是"点一下档位就跳回通透"。
  String? _labelToPreset(String label) {
    for (final e in _editPresets.entries) {
      if (context.tr(e.key) == label) return e.value;
    }
    return null;
  }

  /// 界面标签（译文）→ 位置码。
  String? _labelToPos(String label) {
    for (final e in _editPositions.entries) {
      if (context.tr(e.key) == label) return e.value;
    }
    return null;
  }
}

// 这两个是**顶层**常量（0.88，E2）：原本是 _MediaPageState 的 static const，
// 随功能段搬进 part 后留在 extension 里，外部就访问不到了（extension 的静态成员
// 不能当作类的静态成员用）。改成顶层声明，同库处处可见，值一字未改。
  // ─────────────────────────────────────────── 修图

  /// 美化档位：**界面上的字 → 脚本认的 preset**（见 `assets/toolbox/edit-image.mjs`）。
  /// ⚠️ 键是界面字面量，i18n 扫描器靠 `tr('通透')` 之类的写法把译文表填上。
  const Map<String, String> _editPresets = <String, String>{
    '通透': 'fresh',
    '电影感': 'cinema',
    '人像': 'skin',
    '暖调': 'warm',
    '冷调': 'cool',
    '不美化': 'none',
  };

  /// 水印框位置：**界面上的字 → 脚本认的位置码**。
  const Map<String, String> _editPositions = <String, String>{
    '右下': 'br',
    '左下': 'bl',
    '右上': 'tr',
    '左上': 'tl',
    '底条': 'bottom',
  };
