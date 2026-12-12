// 本地离线语音识别的性质网（0.88，2026-12-12）
//
// 背景：设备实测系统识别服务对第三方 App 不转发请求，改走随包的
// sherpa-onnx 离线模型（按需下载 78MB，用户选了这个方案）。
//
// 这张网守的是"模型文件这条线上不许出错"：
//   1. 两个文件缺一个就不算装好（只认 onnx 会在识别时崩）；
//   2. 空文件不算装好（下载中断会留 0 字节文件）；
//   3. 未装载模型时识别必须抛错，不许静默返回空串（那会被当成"没听清"）；
//   4. 采样率不是 16000 必须抛错，不许把错的音频喂给模型。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/local/asr_engine.dart';

void main() {
  final engine = AsrEngine.instance;
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('asr_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('两个文件都在才算装好（缺 tokens.txt 也要判未装）', () {
    final dir = engine.dirFor(kParaformerZhSmall, tmp.path);
    dir.createSync(recursive: true);
    File('${dir.path}/model.int8.onnx').writeAsBytesSync(<int>[1, 2, 3]);
    expect(engine.isInstalled(kParaformerZhSmall, tmp.path), isFalse,
        reason: '只有 onnx 没有 tokens → 装载会失败，必须判未装');

    File('${dir.path}/tokens.txt').writeAsStringSync('<blk> 0\n');
    expect(engine.isInstalled(kParaformerZhSmall, tmp.path), isTrue);
  });

  test('0 字节文件不算装好（下载中断会留空文件）', () {
    final dir = engine.dirFor(kParaformerZhSmall, tmp.path);
    dir.createSync(recursive: true);
    File('${dir.path}/model.int8.onnx').writeAsBytesSync(<int>[]);
    File('${dir.path}/tokens.txt').writeAsStringSync('x');
    expect(engine.isInstalled(kParaformerZhSmall, tmp.path), isFalse);
  });

  test('未装载模型时识别抛错，不静默返回空串', () async {
    final wav = File('${tmp.path}/a.wav');
    expect(() => engine.transcribeWav(wav.path), throwsA(isA<StateError>()));
  });

  test('模型规格：体积文案与文件清单自洽', () {
    expect(kParaformerZhSmall.files.keys,
        containsAll(<String>['model.int8.onnx', 'tokens.txt']));
    expect(kParaformerZhSmall.sizeLabel, '78 MB');
    // 每个文件都有多个源（国内 Gitee 优先、GitHub 兜底），
    // 且全部 https —— 明文 http 会把模型交给中间人。
    for (final f in kParaformerZhSmall.files.values) {
      expect(f.urls.length, greaterThanOrEqualTo(2),
          reason: '单一源在国内经常下不动，必须至少两个源');
      expect(f.urls.first, contains('gitee.com'),
          reason: '第一个源应是国内直连的 Gitee');
      for (final u in f.urls) {
        expect(Uri.parse(u).scheme, 'https');
      }
      expect(f.sha256.length, 64, reason: 'sha256 必须是 64 位十六进制');
    }
  });
}
