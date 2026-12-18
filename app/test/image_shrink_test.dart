// 图片体积保护（0.90，A1 遗留）的测试。
//
// ## 为什么值得测
//
// 0.89 把发图片升级成 ACP image block 后，周期文档如实记了「大图未压缩 ——
// 服务端 20MB 上限，超限会**整条消息被拒**」。真机上随手拍的照片很容易撞线，
// 而撞线的表现是连文字一起发不出去、还不知道为什么。
//
// 这里的分支恰好能在没有真机的情况下验死：小图不折腾、大图真缩、
// 压完更大就回退、坏字节原样返回（**绝不因为想压缩就把图弄丢**）。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/local/image_shrink.dart';

/// 画一张 [w]×[h] 的纯色 PNG（真实渲染，不是伪造字节）。
Future<Uint8List> makePng(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF3366FF),
  );
  // 画点花纹，免得编码器把纯色压得极小（那样测不到体积变化）
  final paint = ui.Paint()..color = const ui.Color(0xFFCC3366);
  for (var i = 0; i < 40; i++) {
    canvas.drawCircle(ui.Offset(((i * 37) % w).toDouble(), ((i * 53) % h).toDouble()), 30, paint);
  }
  final img = await recorder.endRecording().toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('空字节：原样返回，不抛', () async {
    final r = await shrinkImageForSend(Uint8List(0));
    expect(r.bytes, isEmpty);
    expect(r.shrunk, isFalse);
    expect(r.tooBig, isFalse);
  });

  test('坏字节（不是图片）：原样返回，不吞不抛', () async {
    final junk = Uint8List.fromList('这不是图片'.codeUnits);
    final r = await shrinkImageForSend(junk);
    expect(r.bytes, junk, reason: '解码失败必须原样返回，绝不能把图弄丢');
    expect(r.shrunk, isFalse);
    expect(r.tooBig, isFalse);
  });

  test('小图：原样返回（连解码后的尺寸都不该动它）', () async {
    final png = await makePng(64, 64);
    final r = await shrinkImageForSend(png);
    expect(r.bytes, png);
    expect(r.shrunk, isFalse);
    expect(r.tooBig, isFalse);
  });

  test('大图（2500×2500 > 2048）：真的降采样，且压完更小', () async {
    final png = await makePng(2500, 2500);
    final r = await shrinkImageForSend(png);
    expect(r.shrunk, isTrue, reason: '超过 2048 的图应当被缩');
    expect(r.bytes.length, lessThan(png.length),
        reason: '压完必须比原图小，否则不如不压');

    // 缩完的尺寸要真的 ≤ 2048（重新解码量一遍）
    final codec = await ui.instantiateImageCodec(r.bytes);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, lessThanOrEqualTo(2048));
    expect(frame.image.height, lessThanOrEqualTo(2048));
    frame.image.dispose();
    codec.dispose();
  });

  test('超限：压完仍超过上限 → tooBig 如实置位（界面据此提示）', () async {
    final png = await makePng(2500, 2500);
    // 上限设成 1KB：这张图无论怎么压都超
    final r = await shrinkImageForSend(png, maxBytes: 1024);
    expect(r.tooBig, isTrue);
    expect(r.shrunk, isTrue, reason: '仍然做了降采样（尽力了）');
  });

  test('字节超限但尺寸不大：不硬压，只报 tooBig（压了也不会更小）',
      () async {
    final png = await makePng(100, 100);
    final r = await shrinkImageForSend(png, maxBytes: 10);
    expect(r.tooBig, isTrue);
    expect(r.shrunk, isFalse, reason: '尺寸没超就不该动它');
    expect(r.bytes, png, reason: '压不动就发原图');
  });

  test('自定义 maxSide 生效', () async {
    final png = await makePng(1200, 900);
    final r = await shrinkImageForSend(png, maxSide: 600);
    expect(r.shrunk, isTrue);
    final codec = await ui.instantiateImageCodec(r.bytes);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, lessThanOrEqualTo(600));
    expect(frame.image.height, lessThanOrEqualTo(600));
    frame.image.dispose();
    codec.dispose();
  });

  test('缩放保持宽高比（不许把图压变形）', () async {
    final png = await makePng(3000, 1500); // 2:1
    final r = await shrinkImageForSend(png);
    final codec = await ui.instantiateImageCodec(r.bytes);
    final frame = await codec.getNextFrame();
    final ratio = frame.image.width / frame.image.height;
    expect(ratio, closeTo(2.0, 0.05),
        reason: '宽高比 2:1 必须保住（实际 $ratio）');
    expect(frame.image.width, 2048, reason: '长边应当正好压到 2048');
    frame.image.dispose();
    codec.dispose();
  });
}
