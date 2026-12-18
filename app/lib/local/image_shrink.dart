// 图片发送前的体积保护（0.90）。
//
// ## 为什么做（0.89 A1 的遗留风险）
//
// 0.89 把「会话发图片」升级成了 ACP image block（base64 编码整条发出去），
// 周期文档里如实记了一条：**大图未压缩 —— 服务端有 20MB 上限，超限会整条拒**。
// 手机随手拍的照片 5~10MB 起步，base64 还要再涨 1/3，真机上非常容易撞线，
// 而撞线的表现是**整条消息被拒**（连文字一起发不出去），用户完全不知道为什么。
//
// 这里做两件事：
//   ① 图太大就先**降采样**（最长边压到 2048），只在"压完确实更小"时才换；
//   ② 压完还是超限 → 如实告诉调用方，由界面提示用户（不静默吞掉）。
//
// 纪律：**零新依赖**（不引 image 编辑包），用 `dart:ui` 自带的解码与画布；
// 任何一步失败都**原样返回**，绝不因为"想压缩"就把图弄丢。

import 'dart:typed_data';
import 'dart:ui' as ui;

/// 单张图片的原始字节上限（服务端 20MB 是 base64 后的口径，原始约 15MB）。
const int kMaxImageSendBytes = 15 * 1024 * 1024;

/// 降采样后的目标最长边。2048 足够模型看清内容，体积能降一个量级。
const int kImageMaxSide = 2048;

/// 一次体积保护的结果。
class ImageShrinkResult {
  const ImageShrinkResult({
    required this.bytes,
    required this.shrunk,
    required this.tooBig,
  });

  /// 最终要发出去的字节（压缩过就是压缩版，否则是原图）。
  final Uint8List bytes;

  /// 是否做了降采样。
  final bool shrunk;

  /// 压完仍然超过 [kMaxImageSendBytes] —— 调用方应当提示用户。
  final bool tooBig;
}

/// 把图片压到能发的大小。
///
/// 行为（保守，绝不吞内容）：
///   - 本来就小（≤ 上限且最长边 ≤ 2048）→ 原样返回，连解码都不做；
///   - 解码失败 / 画不出来 → **原样返回**（发原图好过发不出去）；
///   - 压完比原图还大（JPEG 原图压成 PNG 可能更大）→ 用原图；
///   - 超限判断永远基于**最终要发的那份**字节。
Future<ImageShrinkResult> shrinkImageForSend(
  Uint8List raw, {
  int maxSide = kImageMaxSide,
  int maxBytes = kMaxImageSendBytes,
}) async {
  if (raw.isEmpty) {
    return ImageShrinkResult(bytes: raw, shrunk: false, tooBig: false);
  }

  // 还没超、尺寸也不大 → 直接走，别浪费一次解码
  if (raw.length <= maxBytes) {
    final dim = await _decodeSize(raw);
    if (dim != null && dim.$1 <= maxSide && dim.$2 <= maxSide) {
      return ImageShrinkResult(bytes: raw, shrunk: false, tooBig: false);
    }
  }

  final shrunk = await _downscale(raw, maxSide);
  // 压不动（失败或反而更大）就用原图
  final out = (shrunk != null && shrunk.length < raw.length) ? shrunk : raw;
  return ImageShrinkResult(
    bytes: out,
    shrunk: out.length < raw.length,
    tooBig: out.length > maxBytes,
  );
}

/// 只读尺寸（不解全图）：返回 (宽, 高)，读不出来返回 null。
Future<(int, int)?> _decodeSize(Uint8List raw) async {
  try {
    final codec = await ui.instantiateImageCodec(raw);
    final frame = await codec.getNextFrame();
    final size = (frame.image.width, frame.image.height);
    frame.image.dispose();
    codec.dispose();
    return size;
  } catch (_) {
    return null;
  }
}

/// 真正的降采样：解码 → 按最长边等比缩放 → 画进画布 → 导出 PNG。
/// 任何一步失败返回 null（调用方回退原图）。
Future<Uint8List?> _downscale(Uint8List raw, int maxSide) async {
  ui.Image? decoded;
  ui.Codec? codec;
  try {
    codec = await ui.instantiateImageCodec(raw);
    final frame = await codec.getNextFrame();
    decoded = frame.image;

    final w = decoded.width;
    final h = decoded.height;
    if (w <= 0 || h <= 0) return null;
    if (w <= maxSide && h <= maxSide) return null; // 不需要缩

    final scale = maxSide / (w > h ? w : h);
    final nw = (w * scale).round().clamp(1, maxSide);
    final nh = (h * scale).round().clamp(1, maxSide);

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawImageRect(
      decoded,
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Rect.fromLTWH(0, 0, nw.toDouble(), nh.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final out = await recorder
        .endRecording()
        .toImage(nw, nh)
        .then((img) async {
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return data?.buffer.asUint8List();
    });
    return out;
  } catch (_) {
    return null;
  } finally {
    decoded?.dispose();
    codec?.dispose();
  }
}
