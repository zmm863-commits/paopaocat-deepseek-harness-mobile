part of '../media_page.dart';

// media_page 的构建辅助块（0.88，E2 拆分）。
//
// 为什么用 extension 而不是独立 widget：这些方法要读 State 里的十几个字段
// （当前 Tab、进度、参考图、日志…）。抽成独立 widget 就得把十几个参数一路
// 传下去 —— 那只是把耦合从"一个文件里"搬到"函数签名里"。extension 与类同库，
// 私有成员照旧可见，行为逐字不变；主文件因此回到"状态机 + 业务"。
extension _MediaBuilders on _MediaPageState {

  void _itemSheet(MediaItem item) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          ListTile(
            leading: Icon(item.kind == MediaKind.image
                ? Icons.image_outlined
                : Icons.movie_outlined),
            title: Text(item.fileName),
            subtitle: Text(
                '${item.sizeLabel} · ${item.timeLabel} · '
                '${item.source == MediaSource.studio ? context.tr('来自影视') : context.tr('来自会话')}'),
          ),
          ListTile(
            leading: const Icon(Icons.ios_share),
            title: Text(context.tr('分享 / 保存到相册')),
            subtitle: Text(context.tr('选「保存图片/视频」即可存进相册'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 11)),
            onTap: () {
              Navigator.of(ctx).pop();
              unawaited(_shareItem(item));
            },
          ),
          if (item.kind == MediaKind.video)
            ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: Text(context.tr('用手机上的播放器打开')),
              onTap: () {
                Navigator.of(ctx).pop();
                unawaited(_openItem(item));
              },
            ),
          ListTile(
            leading: Icon(Icons.delete_outline, color: DshColors.err),
            title: Text(context.tr('删除'),
                style: TextStyle(color: DshColors.err)),
            onTap: () {
              Navigator.of(ctx).pop();
              unawaited(_deleteItem(item));
            },
          ),
        ]),
      ),
    );
  }

  // ─────────────────────────────────────────── 小组件

  Widget _promptField({
    required TextEditingController controller,
    required String hint,
    required VoidCallback onExpand,
  }) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      TextField(
        controller: controller,
        minLines: 3,
        maxLines: 6,
        textInputAction: TextInputAction.newline,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(color: DshColors.textFaint, fontSize: 13),
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
      const SizedBox(height: 6),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: onExpand,
          icon: const Icon(Icons.auto_awesome, size: 16),
          label: Text(context.tr('写专业点（一句话也行）')),
        ),
      ),
    ]);
  }

  Widget _chips({
    required String label,
    required List<String> choices,
    required String selected,
    required void Function(String) onSelect,
  }) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Text(label,
          style: TextStyle(
              color: DshColors.textDim,
              fontSize: 11.5,
              fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: <Widget>[
          for (final c in choices)
            ChoiceChip(
              label: Text(c, style: const TextStyle(fontSize: 12.5)),
              selected: c == selected,
              // 手机上的 chip 要够大才好点（默认最小 32 高，这里给 40）。
              materialTapTargetSize: MaterialTapTargetSize.padded,
              visualDensity: VisualDensity.comfortable,
              onSelected: (_) => onSelect(c),
            ),
        ],
      ),
    ]);
  }

  Widget _refRow() {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Text(context.tr('参考图（可选，最多 4 张）'),
          style: TextStyle(
              color: DshColors.textDim,
              fontSize: 11.5,
              fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      SizedBox(
        height: 62,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: <Widget>[
            for (var i = 0; i < _refs.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Stack(children: <Widget>[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(DshMetrics.radius(8)),
                    child: Image.file(File(_refs[i]),
                        width: 56, height: 56, fit: BoxFit.cover),
                  ),
                  Positioned(
                    right: -6,
                    top: -6,
                    child: IconButton(
                      iconSize: 16,
                      icon: const Icon(Icons.cancel, color: Colors.white70),
                      onPressed: () => setState(() => _refs.removeAt(i)),
                    ),
                  ),
                ]),
              ),
            if (_refs.length < 4)
              OutlinedButton(
                onPressed: () => _pick(forRef: true),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(56, 56),
                    padding: EdgeInsets.zero),
                child: const Icon(Icons.add_photo_alternate_outlined),
              ),
          ],
        ),
      ),
    ]);
  }

  Widget _firstFrameRow() {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
      Text(context.tr('首帧图（可选：给了就是图生视频）'),
          style: TextStyle(
              color: DshColors.textDim,
              fontSize: 11.5,
              fontWeight: FontWeight.w600)),
      const SizedBox(height: 6),
      Row(children: <Widget>[
        if (_firstFrame != null)
          Stack(children: <Widget>[
            ClipRRect(
              borderRadius: BorderRadius.circular(DshMetrics.radius(8)),
              child: Image.file(File(_firstFrame!),
                  width: 56, height: 56, fit: BoxFit.cover),
            ),
            Positioned(
              right: -6,
              top: -6,
              child: IconButton(
                iconSize: 16,
                icon: const Icon(Icons.cancel, color: Colors.white70),
                onPressed: () => setState(() => _firstFrame = null),
              ),
            ),
          ])
        else
          OutlinedButton.icon(
            onPressed: () => _pick(forRef: false),
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: Text(context.tr('选首帧图')),
          ),
      ]),
    ]);
  }

  Widget _bigButton({
    required bool busy,
    required String label,
    required VoidCallback onTap,
    required VoidCallback onCancel,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 48,
      child: busy
          ? OutlinedButton.icon(
              onPressed: onCancel,
              icon: const Icon(Icons.stop_circle_outlined, size: 18),
              label: Text(context.tr('取消生成')),
            )
          : FilledButton.icon(
              onPressed: onTap,
              icon: const Icon(Icons.auto_awesome, size: 18),
              label: Text(label),
            ),
    );
  }

  Widget _progressOrResult({
    required bool busy,
    required int elapsed,
    required List<String> log,
    required MediaResult? result,
    required String? patientNote,
    required VoidCallback onCancel,
    required VoidCallback onRetry,
  }) {
    if (busy) {
      // 生成中：已等多久 + 最近一行（脚本原话，比"处理中"有用）。
      final last = log.isEmpty ? '' : log.last;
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
            Text(context.tr('已等 {0}', <Object?>[_hms(elapsed)]),
                style: TextStyle(color: DshColors.text, fontSize: 12.5)),
            const Spacer(),
            TextButton(
                onPressed: onCancel, child: Text(context.tr('取消'))),
          ]),
          if (patientNote != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(patientNote,
                style: TextStyle(
                    color: DshColors.textFaint, fontSize: 11, height: 1.4)),
          ],
          if (last.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(last,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: DshColors.textDim, fontSize: 11)),
          ],
        ]),
      );
    }
    final r = result;
    if (r == null) return const SizedBox.shrink();
    if (r.ok) {
      final f = File(r.file!);
      final isImage = r.file!.toLowerCase().endsWith('.png') ||
          r.file!.toLowerCase().endsWith('.jpg') ||
          r.file!.toLowerCase().endsWith('.webp');
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: DshColors.surface,
          borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
          border: Border.all(color: DshColors.line, width: 0.8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
          Text(context.tr('生成好了'),
              style: TextStyle(
                  color: DshColors.accent,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          if (isImage)
            ClipRRect(
              borderRadius: BorderRadius.circular(DshMetrics.radius(8)),
              child: Image.file(f, fit: BoxFit.contain),
            )
          else
            Row(children: <Widget>[
              const Icon(Icons.movie, size: 20, color: Colors.white70),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                    context.tr('视频已生成：{0}', <Object?>[
                      '${((r.bytes ?? f.lengthSync()) / 1024 / 1024).toStringAsFixed(1)} MB'
                    ]),
                    style: TextStyle(color: DshColors.text, fontSize: 12.5)),
              ),
            ]),
          const SizedBox(height: 10),
          Row(children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => DshHost.shareFile(r.file!),
                icon: const Icon(Icons.ios_share, size: 17),
                label: Text(context.tr('分享 / 保存')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 17),
                label: Text(context.tr('再来一次')),
              ),
            ),
          ]),
        ]),
      );
    }
    // 失败：显示脚本的**原话**（它通常已经说清了怎么办），并给一个重试。
    //
    // **用户主动取消不算失败**（0.90）：原来 `cancelled` 是个死字段
    // （没人传 true），于是点「取消生成」先看到「已取消。」，几秒后又弹
    // 一张「没成功 + 脚本原话」，像"取消也算失败"。现在页面会把标记补上，
    // 这里按标记走中性样式：不写「没成功」、不描红边。
    final cancelled = r.cancelled;
    final err = cancelled
        ? context.tr('已取消。')
        : (r.error ?? context.tr('生成失败（没有更多信息）。'));
    final needKey = !cancelled && (err.contains('Key') || err.contains('密钥'));
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: DshColors.surface,
        borderRadius: BorderRadius.circular(DshMetrics.radius(10)),
        border: Border.all(
            color: cancelled
                ? DshColors.line
                : DshColors.err.withValues(alpha: 0.5),
            width: 0.8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
        Text(cancelled ? err : context.tr('没成功'),
            style: TextStyle(
                color: cancelled ? DshColors.textDim : DshColors.err,
                fontSize: 12.5,
                fontWeight: FontWeight.w600)),
        if (!cancelled) ...<Widget>[
          const SizedBox(height: 6),
          Text(err,
              style:
                  TextStyle(color: DshColors.textDim, fontSize: 11.5, height: 1.45)),
        ],
        if (needKey) ...<Widget>[
          const SizedBox(height: 6),
          TextButton.icon(
            onPressed: widget.onOpenSettings,
            icon: const Icon(Icons.key_outlined, size: 16),
            label: Text(context.tr('去「设置 → 模型」填 Key')),
          ),
        ],
        const SizedBox(height: 8),
        Row(children: <Widget>[
          Expanded(
            child: OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 17),
              label: Text(context.tr('再试一次')),
            ),
          ),
        ]),
      ]),
    );
  }

  Widget _empty({
    required IconData icon,
    required String title,
    required String desc,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 36),
        child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          Icon(icon, size: 42, color: DshColors.textFaint),
          const SizedBox(height: 12),
          Text(title,
              style: TextStyle(
                  color: DshColors.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(desc,
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 12, height: 1.5)),
        ]),
      ),
    );
  }
}
