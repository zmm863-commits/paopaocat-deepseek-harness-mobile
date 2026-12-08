#!/usr/bin/env bash
# 出包前跑截图（0.86）。
#
# ## 为什么需要这个脚本，而不是一句 flutter test
#
# 截图用例的**测试体**跑完、PNG 也已经写进 `/tmp/dsh-shots`（或 `docs/shots`），
# 但 flutter test 的进程**在收尾时不退出**（0.73 的台账 #106 就记过这条：
# "测试体跑完、PNG 已写盘，但进程不退出（挂满超时）"）。于是：
#   * 退出码是超时的 124，**不代表截图失败**；
#   * 判据只能是"有没有新图"。
#
# 这个脚本把这件事包起来：跑之前记时间戳，跑完直接列出新增/更新的图，
# 并把"退出码是超时"翻译成一句人话。默认单张预算 90 秒、整组 30 分钟。
#
# 用法：
#   install/run-shots.sh                # 跑全部截图用例
#   install/run-shots.sh test/screenshot_test.dart   # 只跑一个文件
#   SHOT_TIMEOUT=600 install/run-shots.sh
set -u

cd "$(dirname "$0")/.." || exit 2
APP_DIR="app"
[[ -d "$APP_DIR" ]] || { echo "找不到 app/ 目录"; exit 2; }

FLUTTER="${FLUTTER:-flutter}"
command -v "$FLUTTER" >/dev/null 2>&1 || { echo "找不到 flutter（设 FLUTTER=/path/to/flutter）"; exit 2; }

# 截图可能落在两处：截图用例自己的 /tmp/dsh-shots，以及随包文档用的 docs/shots。
WATCH_DIRS=("/tmp/dsh-shots" "$APP_DIR/../docs/shots")
MARK="$(mktemp -t shots-mark.XXXXXX)"
start_epoch=$(date +%s)
: > "$MARK"

# ⚠️ 默认**只挑这三个文件**，不写成"整个套件 + --tags shots"。
#
# 原因：`--run-skipped` 会把**所有** skip 一起放开，包括 `overlay_staleness_test`
# 上那条"webview_flutter_ohos 与 Flutter 3.47 编译不兼容"的 @Skip —— 那个文件是
# 编译就失败的环境问题，放进来只会让每次出图都先红一条。挑文件最省事。
SHOT_FILES=(
  test/screenshot_test.dart
  test/screenshot_blocks_test.dart
  test/ondevice_shot_test.dart
)

echo "=== 跑截图用例（慢是正常的：本机单张约 1 分钟）==="
cd "$APP_DIR" || exit 2
# 传了具体 .dart 文件就只跑那些；只传选项（比如 --plain-name）时仍带上默认三件，
# 否则参数会退化成"跑整个套件"，又把 overlay_staleness 那个编译不过的用例带回来。
has_file=0
for a in "$@"; do
  [[ "$a" == *.dart ]] && has_file=1
done
if [[ $has_file -eq 1 ]]; then
  timeout "${SHOT_TIMEOUT:-1800}" "$FLUTTER" test --tags shots --run-skipped --timeout 300s "$@"
else
  timeout "${SHOT_TIMEOUT:-1800}" "$FLUTTER" test --tags shots --run-skipped --timeout 300s "${SHOT_FILES[@]}" "$@"
fi
code=$?
cd - >/dev/null || true

echo
echo "=== 结果 ==="
if [[ $code -eq 124 ]]; then
  echo "退出码 124 = 超时收尾。这是**已知现象**（图已经写盘，进程不退出），不是截图失败。"
elif [[ $code -ne 0 ]]; then
  echo "退出码 $code —— 这次可能是真失败，把上面的输出往上看。"
else
  echo "退出码 0。"
fi

found=0
for d in "${WATCH_DIRS[@]}"; do
  [[ -d "$d" ]] || continue
  while IFS= read -r f; do
    [[ -z "$f" ]] && continue
    found=$((found + 1))
    echo "  + $f  ($(stat -c%s "$f" 2>/dev/null || echo '?') 字节)"
  done < <(find "$d" -type f -newermt "@$start_epoch" 2>/dev/null | sort)
done

echo
if [[ $found -eq 0 ]]; then
  echo "⚠️ 没有新图。要么这些用例本来不需要重出，要么它们根本没跑起来 —— 看上面的输出。"
  rm -f "$MARK"
  exit 1
fi
echo "共 $found 张新图（上面逐条列出）。索引文档在 docs/界面截图-*.md，记得同步。"
rm -f "$MARK"
