part of '../media_page.dart';

// edit_flow：media_page 的一段连续功能（0.88，E2 第二批）。
// 按**连续区间**整段搬：区间两端都是方法起点，不会切到半个方法。
// extension 与 _MediaPageState 同库，私有成员照旧可见，行为逐字不变。
extension _MediaEditFlow on _MediaPageState {

  Widget _editSlider({
    required String label,
    required double value,
    required double min,
    required double max,
    required String display,
    required void Function(double) onChanged,
  }) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Text('$label：$display',
          style: TextStyle(
              color: DshColors.textDim,
              fontSize: 11.5,
              fontWeight: FontWeight.w600)),
      SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 3,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
        ),
        child: Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          onChanged: _editBusy ? null : onChanged,
        ),
      ),
    ]);
  }

  /// 源图预览 + （开了去水印时）**框的示意**。
  ///
  /// 框的位置必须与脚本算的一致 —— 用的是同一个 `_editBox()`（像素）按比例画上来，
  /// 所以"看到框住的那块"就是"真被盖住的那块"。
  Widget _editPreview(String src, ({int x, int y, int w, int h})? box) {
    final w0 = _editW;
    final h0 = _editH;
    final hasDims = w0 != null && h0 != null && w0 > 0 && h0 > 0;
    return SizedBox(
      height: 220,
      width: double.infinity,
      child: Center(
        child: AspectRatio(
          aspectRatio: hasDims ? w0 / h0 : 4 / 3,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
            // 用 LayoutBuilder 拿到**实际显示尺寸**，把像素框按比例画上来 ——
            // 与脚本的像素框是同一个 `_editBox()`，所以"看到框住的那块"就是"真被盖住的那块"。
            child: LayoutBuilder(builder: (ctx, c) {
              final shownW = c.maxWidth;
              final shownH = c.maxHeight;
              // 开着擦除时，图上**直接操作**（用户 2026-10-12 第 3 条：
              //   「只能选择固定位置……用户可以选择照片任意位置进行擦除」）：
              //   · 按在**框外** → 从按下那点拉出一个**新框**（任意位置、任意大小）；
              //   · 按在**框内** → 整块拖动；
              //   · 拖**框的四角** → 改大小。
              //   换算一律按"图像像素 / 显示像素"，拖完立刻按真实像素框回写，
              //   所以拖到边界后反向拖是即时响应的，不会"空拖"。
              return GestureDetector(
                onPanStart: (_editDelogo && hasDims && box != null)
                    ? (d) {
                        final sx = w0 / shownW;
                        final sy = h0 / shownH;
                        final px = d.localPosition.dx * sx;
                        final py = d.localPosition.dy * sy;
                        final inside = px >= box.x &&
                            px <= box.x + box.w &&
                            py >= box.y &&
                            py <= box.y + box.h;
                        setState(() {
                          _editDrag = inside ? 'move' : 'draw';
                          _editDragStart = inside ? null : Offset(px, py);
                        });
                      }
                    : null,
                onPanUpdate: (_editDelogo && hasDims && box != null)
                    ? (d) {
                        // 护栏：抓的是四角把手时，这一层**不许**再动一次
                        //（把手与这一层都是 Pan 手势，万一两个都收到事件，
                        //  会同时"移动 + 缩放"，框会跳）。
                        if (_editDrag == null || _editDrag == 'resize') return;
                        final sx = w0 / shownW;
                        final sy = h0 / shownH;
                        final dxPx = d.delta.dx * sx;
                        final dyPx = d.delta.dy * sy;
                        if (_editDrag == 'draw') {
                          final a = _editDragStart!;
                          final b = Offset(a.dx + dxPx, a.dy + dyPx);
                          // 从起点拉到当前点（两个方向都行）→ 直接定框。
                          final left = math.min(a.dx, b.dx);
                          final top = math.min(a.dy, b.dy);
                          final wpx = (a.dx - b.dx).abs();
                          final hpx = (a.dy - b.dy).abs();
                          _setBoxPx(
                            x: left.round().clamp(1, w0 - 2),
                            y: top.round().clamp(1, h0 - 2),
                            w: wpx.round().clamp(8, w0 - 2),
                            h: hpx.round().clamp(6, h0 - 2),
                          );
                          _editDragStart = b;
                          return;
                        }
                        // 整块移动：直接按像素框走（不再依赖"起点 + 偏移"那套，
                        // 所以从任意位置拖出来的框都能继续拖）。
                        _setBoxPx(
                          x: (box.x + dxPx).round(),
                          y: (box.y + dyPx).round(),
                          w: box.w,
                          h: box.h,
                        );
                      }
                    : null,
                onPanEnd: (_editDelogo && hasDims)
                    ? (_) => setState(() {
                          _editDrag = null;
                          _editDragStart = null;
                        })
                    : null,
                child: Stack(fit: StackFit.expand, children: <Widget>[
                Image.file(File(src), fit: BoxFit.fill),
                if (_editDelogo && box != null && hasDims) ...<Widget>[
                  Positioned(
                    left: box.x / w0 * shownW,
                    top: box.y / h0 * shownH,
                    width: box.w / w0 * shownW,
                    height: box.h / h0 * shownH,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: DshColors.err.withValues(alpha: 0.28),
                        border: Border.all(color: DshColors.err, width: 1.5),
                      ),
                    ),
                  ),
                  // 四角的拖拽把手 —— 让"这个框可以拖、可以缩放"一眼可见。
                  for (final c in const <String>['tl', 'tr', 'bl', 'br'])
                    Positioned(
                      left: (c == 'tl' || c == 'bl'
                              ? box.x / w0 * shownW
                              : (box.x + box.w) / w0 * shownW) -
                          11,
                      top: (c == 'tl' || c == 'tr'
                              ? box.y / h0 * shownH
                              : (box.y + box.h) / h0 * shownH) -
                          11,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        // 标记"这一拖是缩放"，父层看到就放手（见父层 onPanUpdate 的护栏）。
                        onPanStart: (_) => setState(() => _editDrag = 'resize'),
                        onPanUpdate: (d) {
                          final sx = w0 / shownW;
                          final sy = h0 / shownH;
                          final dxPx = d.delta.dx * sx;
                          final dyPx = d.delta.dy * sy;
                          var x = box.x.toDouble();
                          var y = box.y.toDouble();
                          var w = box.w.toDouble();
                          var h = box.h.toDouble();
                          if (c == 'tl' || c == 'bl') {
                            x += dxPx;
                            w -= dxPx;
                          } else {
                            w += dxPx;
                          }
                          if (c == 'tl' || c == 'tr') {
                            y += dyPx;
                            h -= dyPx;
                          } else {
                            h += dyPx;
                          }
                          // 最小尺寸：拉到太小就没意义了（且脚本侧也有下限）。
                          const minW = 12.0;
                          const minH = 12.0;
                          if (w < minW) {
                            if (c == 'tl' || c == 'bl') x -= minW - w;
                            w = minW;
                          }
                          if (h < minH) {
                            if (c == 'tl' || c == 'tr') y -= minH - h;
                            h = minH;
                          }
                          _setBoxPx(
                            x: x.round(),
                            y: y.round(),
                            w: w.round(),
                            h: h.round(),
                          );
                        },
                        child: Container(
                          width: 22,
                          height: 22,
                          alignment: Alignment.center,
                          child: Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: DshColors.err,
                              border: Border.all(color: Colors.white, width: 2),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
                ]),
              );
            }),
          ),
        ),
      ),
    );
  }

  Widget _editTab() {
    final src = _editSrc;
    final box = _editDelogo ? _editBox() : null;
    final hasDims = _editW != null && _editH != null;
    final presetLabel = _editPresets.keys
        .firstWhere((k) => _editPresets[k] == _editPreset, orElse: () => '通透');
    final posLabel = _editPositions.keys
        .firstWhere((k) => _editPositions[k] == _editPos, orElse: () => '右下');
    final r = _editResult;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 90),
      children: <Widget>[
        Text(context.tr('要修的图'),
            style: TextStyle(
                color: DshColors.textDim,
                fontSize: 11.5,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        if (src == null)
          Text(
            context.tr('还没选图。可以从相册选，也可以直接用「作品」里已经生成的那张。'),
            style: TextStyle(color: DshColors.textDim, fontSize: 12, height: 1.5),
          )
        else
          _editPreview(src, box),
        const SizedBox(height: 8),
        Row(children: <Widget>[
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _editBusy ? null : _pickEditSource,
              icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
              label: Text(context.tr('选一张图')),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _editBusy ? null : _pickEditFromGallery,
              icon: const Icon(Icons.grid_view_outlined, size: 18),
              label: Text(context.tr('从「作品」里选')),
            ),
          ),
        ]),
        if (hasDims) ...<Widget>[
          const SizedBox(height: 4),
          Text(context.tr('原图尺寸：{0}×{1} 像素', <Object?>['$_editW', '$_editH']),
              style: _editHint),
        ],
        const SizedBox(height: 12),

        // ① 一键美化
        _chips(
          label: context.tr('一键美化'),
          choices: _editPresets.keys.map((k) => context.tr(k)).toList(),
          selected: context.tr(presetLabel),
          onSelect: (v) =>
              setState(() => _editPreset = _labelToPreset(v) ?? 'fresh'),
        ),
        if (_editPreset != 'none') ...<Widget>[
          const SizedBox(height: 4),
          _editSlider(
            label: context.tr('强度'),
            value: _editStrength,
            min: 10,
            max: 100,
            display: context.tr('{0}', <Object?>['${_editStrength.round()}']),
            onChanged: (v) => setState(() => _editStrength = v),
          ),
        ],
        Text(
          context.tr('美化是**本机 ffmpeg 滤镜**做的（调色 / 锐化 / 磨皮 / 暗角）：不联网、不花额度、秒级完成。'),
          style: _editHint,
        ),
        const SizedBox(height: 12),

        // ② 去水印
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: _editDelogo,
          onChanged: (_editBusy || !hasDims)
              ? null
              : (v) => setState(() => _editDelogo = v),
          title: Text(context.tr('擦除（去水印 / 去杂物）'),
              style: const TextStyle(fontSize: 13)),
          subtitle: Text(
            hasDims
                ? context.tr('用周围像素把它盖住 —— **不是恢复原内容**。纯色、平滑背景效果好；复杂纹理背景会看出痕迹。')
                : context.tr('先选一张图（要按原图尺寸算框的位置，读不出尺寸就不给用）'),
            style: _editHint,
          ),
        ),
        if (_editDelogo && hasDims) ...<Widget>[
          Text(
            context.tr('**在图上直接选**：按在空白处拖动 = 拉出一个新框（放哪、多大都随你）；'
                '按在框里拖动 = 整块移动；拖**四个角**的圆点 = 改大小。'
                '下面这几个只是"一键放好"的快捷起点。'),
            style: _editHint,
          ),
          const SizedBox(height: 6),
          _chips(
            label: context.tr('快捷起点（也可以直接在图上框）'),
            choices: _editPositions.keys.map((k) => context.tr(k)).toList(),
            selected: _boxXp == null ? context.tr(posLabel) : '',
            onSelect: (v) => setState(() {
              _editPos = _labelToPos(v) ?? 'br';
              // 换起点时把拖动偏移清零（否则"点右下"却停在上次拖的位置，会让人困惑），
              // 并**放弃自由框**——否则点了"右下"看起来没反应（自由框优先）。
              _editDx = 0;
              _editDy = 0;
              _boxXp = null;
              _boxYp = null;
            }),
          ),
          const SizedBox(height: 4),
          // 这两根滑杆是"精确微调"用的（拖动只有手指精度）；
          // 自由框选之后它们改的是**当前这块**的宽高，左上角不动。
          _editSlider(
            label: context.tr('框的宽（微调）'),
            value: _editBoxW,
            min: 2,
            max: 100,
            display: context.tr('{0}%', <Object?>['${_editBoxW.round()}']),
            onChanged: (v) => setState(() {
              _editBoxW = v;
              // 没有自由框时也要能生效：给一个左上角起点，否则拖出来的框会被忽略。
              _boxXp ??= 0;
              _boxYp ??= 0;
            }),
          ),
          _editSlider(
            label: context.tr('框的高（微调）'),
            value: _editBoxH,
            min: 2,
            max: 100,
            display: context.tr('{0}%', <Object?>['${_editBoxH.round()}']),
            onChanged: (v) => setState(() {
              _editBoxH = v;
              _boxXp ??= 0;
              _boxYp ??= 0;
            }),
          ),
          if (box != null)
            Text(
              context.tr('框：x={0} y={1} 宽 {2} 高 {3}（像素）—— 上面预览里那块就是真会被盖住的地方。',
                  <Object?>['${box.x}', '${box.y}', '${box.w}', '${box.h}']),
              style: _editHint,
            ),
          Text(
            context.tr('⚠️ 只提示、不替你判断：去掉**别人版权作品**上的水印有侵权风险（尤其发布或商用时）。'),
            style: _editHint.copyWith(color: DshColors.err.withValues(alpha: 0.8)),
          ),
        ],
        const SizedBox(height: 12),

        // ③ 开始
        _bigButton(
          busy: _editBusy,
          label: context.tr('开始修图'),
          onTap: _runEdit,
          onCancel: _cancelEdit,
        ),
        if (_editBusy || r != null) ...<Widget>[
          const SizedBox(height: 12),
          _progressOrResult(
            busy: _editBusy,
            elapsed: _editElapsed,
            log: _editLog,
            result: r,
            patientNote: null,
            onCancel: _cancelEdit,
            onRetry: _runEdit,
          ),
        ],
        // 修图必须能"前后对照"：只看新图，用户分不清"修了什么"。
        if (r != null && r.ok && src != null) ...<Widget>[
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            Expanded(child: _editCompare(context.tr('原图'), src)),
            const SizedBox(width: 8),
            Expanded(child: _editCompare(context.tr('新图'), r.file!)),
          ]),
        ],
      ],
    );
  }

  Widget _editCompare(String label, String path) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Text(label,
          style: TextStyle(color: DshColors.textDim, fontSize: 11.5)),
      const SizedBox(height: 4),
      ClipRRect(
        borderRadius: BorderRadius.circular(DshMetrics.radius(8)),
        child: Image.file(File(path),
            height: 130, width: double.infinity, fit: BoxFit.cover),
      ),
    ]);
  }

  // ─────────────────────────────────────────── 口播 / 短剧

  Widget _talkTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 90),
      children: <Widget>[
        _narIntro(
          context.tr('把一段**文稿**变成一条带配音和字幕的视频：自动分段 → 每段配音 → '
              '字幕画在画面上 → 合成。适合口播、解说、知识分享。'),
        ),
        const SizedBox(height: 10),
        _promptField(
          controller: _talkCtl,
          hint: context.tr('把要念的稿子贴进来。例如：\n大家好，今天讲三个提高效率的小习惯……'),
          onExpand: () => _expandExpert(kPromptExperts.firstWhere((e) => e.key == 'anchor')),
        ),
        const SizedBox(height: 8),
        _narOptions(),
        const SizedBox(height: 10),
        _singleImageRow(
          label: context.tr('形象图（可选：没选就用纯色底）'),
          path: _talkImage,
          onPick: () => _pickInto(forTalk: true),
          onClear: () => setState(() => _talkImage = null),
        ),
        const SizedBox(height: 14),
        _bigButton(
          busy: _narBusy,
          label: context.tr('生成口播视频'),
          onTap: () => _runNarration(drama: false),
          onCancel: _cancelNarration,
        ),
        if (_narBusy || _narResult != null) ...<Widget>[
          const SizedBox(height: 12),
          _narrationProgress(),
        ],
      ],
    );
  }

  Widget _dramaTab() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 90),
      children: <Widget>[
        _narIntro(
          context.tr('把**每行一句话**当成一个镜头，拼成一条短剧：每镜一句配音、一张画面、'
              '一行字幕。想要每镜不同画面就打开下面那个开关（会用生图按该行文本画一张）。'),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _dramaCtl,
          minLines: 4,
          maxLines: 12,
          style: const TextStyle(fontSize: 14),
          decoration: InputDecoration(
            hintText: context.tr('一行一个镜头。例如：\n'
                '深夜的办公室只剩一盏灯\n'
                '他盯着屏幕上的数字，笑了一下\n'
                '门开了，站着他的老板'),
            hintStyle: TextStyle(color: DshColors.textFaint, fontSize: 13),
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _expandExpert(
                kPromptExperts.firstWhere((e) => e.key == 'drama')),
            icon: const Icon(Icons.auto_awesome, size: 16),
            label: Text(context.tr('让「短剧剧本专家」写一版')),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: _dramaPerShot,
          onChanged: _narBusy ? null : (v) => setState(() => _dramaPerShot = v),
          title: Text(context.tr('每镜生成一张新画面（按该行文本用生图）'),
              style: const TextStyle(fontSize: 13)),
          subtitle: Text(
            context.tr('关掉的话，所有镜头共用下面这张形象图（更快、更省）。'),
            style: TextStyle(color: DshColors.textFaint, fontSize: 11),
          ),
        ),
        _narOptions(),
        const SizedBox(height: 10),
        _singleImageRow(
          label: context.tr('统一形象图（可选）'),
          path: _dramaImage,
          onPick: () => _pickInto(forTalk: false),
          onClear: () => setState(() => _dramaImage = null),
        ),
        const SizedBox(height: 14),
        _bigButton(
          busy: _narBusy,
          label: context.tr('生成短剧视频'),
          onTap: () => _runNarration(drama: true),
          onCancel: _cancelNarration,
        ),
        if (_narBusy || _narResult != null) ...<Widget>[
          const SizedBox(height: 12),
          _narrationProgress(),
        ],
      ],
    );
  }
}
