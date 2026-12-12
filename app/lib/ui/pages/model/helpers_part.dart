part of '../model_settings_panel.dart';

// helpers：模型设置面板的一段连续功能（0.88，E2 第二批）。
// 按连续区间整段搬（两端都是方法起点，避开 build 与类结尾）。
extension _MspHelpers on _ModelSettingsPanelState {

  /// 区内部的小分节标题：左侧一条青→紫渐变竖条 + 标题 + 说明（+ 可选按钮）。
  ///
  /// ⚠️ 标题外面那层 [Semantics] **不能删**（用户实测反馈："截图上有，但
  /// uiautomator 语义树里读不到「当前模型」「我的模型」"）：这一行是
  /// 「渐变竖条 + 标题 + 一长串说明（+ 可能还有一个按钮）」的复合 Row，
  /// Flutter 不会替这种纯文字行单独产出一个语义节点，于是标题在语义树里
  /// **根本不存在** —— 读屏用户也听不到"这是哪一节"。这里显式补一个
  /// `header: true` 的节点，让无障碍与 uiautomator 都能读到分节标题。
  Widget _sectionHead(String title, String note, {Widget? trailing}) => Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              gradient: DshColors.grad,
              borderRadius: BorderRadius.circular(DshMetrics.radius(2)),
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            header: true,
            container: true,
            label: title,
            excludeSemantics: true,
            child: Text(
              title,
              style: TextStyle(
                color: DshColors.text,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              note,
              style: TextStyle(color: DshColors.textFaint, fontSize: 11),
            ),
          ),
          if (trailing != null) trailing,
        ],
      );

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

  /// 小图标按钮：成员行里要放三个，默认 48px 的 IconButton 会把一行挤爆。
  ///
  /// [color] 默认 null → 用当前皮肤的次要文字色。刻意不写成
  /// `Color color = DshColors.textDim`：皮肤是运行时变量，不能当常量默认值。
  Widget _miniIcon({
    required IconData icon,
    required String tooltip,
    VoidCallback? onTap,
    Color? color,
  }) {
    final tint = color ?? DshColors.textDim;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(DshMetrics.radius(7)),
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(
            icon,
            size: 15,
            color: onTap == null ? DshColors.textFaint : tint,
          ),
        ),
      ),
    );
  }

  /// 小药丸标签（Key 状态、成员数、「默认」）。默认灰，语义色由调用方给。
  Widget _pill(String text, {Color? color}) {
    final tint = color ?? DshColors.textDim;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      margin: const EdgeInsets.only(left: 4),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(DshMetrics.radius(20)),
        border: Border.all(color: tint.withValues(alpha: 0.5), width: 0.7),
      ),
      child: Text(
        text,
        style:
            TextStyle(color: tint, fontSize: 10, fontWeight: FontWeight.w600),
      ),
    );
  }

  Widget _noticeBox(String text, bool ok) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: (ok ? DshColors.ok : DshColors.err).withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(DshMetrics.radius(9)),
          border: Border.all(
            color: (ok ? DshColors.ok : DshColors.err).withValues(alpha: 0.5),
            width: 0.8,
          ),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: ok ? DshColors.ok : DshColors.err,
            fontSize: 11.5,
            height: 1.55,
          ),
        ),
      );

  Widget _infoBox(String text) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: DshColors.surface,
          borderRadius: BorderRadius.circular(DshMetrics.radius(9)),
          border: Border.all(color: DshColors.line, width: 0.8),
        ),
        // 用 DshRichText：这些说明里带 `**…**`（照官方原文抄的），
        // 走普通 Text 会把星号原样显示出来。以前这里靠调用方先过一遍
        // `_plain()` 把标记**删掉**，而别处（更新说明、各页提示）是**渲染**成
        // 粗体 —— 同一类文案两种待遇，就是审计说的"两处口径"。现在统一成渲染。
        child: DshRichText(
          text,
          style: TextStyle(color: DshColors.textDim, fontSize: 11, height: 1.6),
        ),
      );

  Widget _errorBox(ApiErrorText err) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: DshColors.err.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(DshMetrics.radius(9)),
          border: Border.all(
              color: DshColors.err.withValues(alpha: 0.5), width: 0.8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, size: 15, color: DshColors.err),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    err.headline,
                    style: TextStyle(
                      color: DshColors.err,
                      fontSize: 12.5,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
            if (err.retryable) ...[
              const SizedBox(height: 6),
              Text(
                context.tr('这类错误通常过一会儿重试就好。'),
                style: TextStyle(color: DshColors.textFaint, fontSize: 11),
              ),
            ],
            if (err.detail != null && err.detail!.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              // ⚠️ 透明 Material 不能删：ExpansionTile 内部就是一个 ListTile，
              // 而外面这层 Container 有底色 —— 见 `_poolModelPicker` 里那段注释
              // （debug 模式下会报 "ListTile background color or ink splashes
              // may be invisible"，报错会刷日志、也会让 widget 测试失败）。
              Material(
                type: MaterialType.transparency,
                child: Theme(
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    tilePadding: EdgeInsets.zero,
                    childrenPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(
                      context.tr('技术细节'),
                      style:
                          TextStyle(color: DshColors.textFaint, fontSize: 11),
                    ),
                    children: [
                      SelectableText(
                        err.detail!,
                        style: TextStyle(
                          color: DshColors.textFaint,
                          fontSize: 10.5,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      );

  /// 「获取模型」拉回来的多选列表（勾选后一次性加入）。
  ///
  /// [models] 由调用方明确传进来：内置卡与「添加模型」各有各的暂存清单，
  /// 不能靠"当前展开的是谁"去猜 —— 猜错就会张冠李戴。
}
