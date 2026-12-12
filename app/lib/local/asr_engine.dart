// 本地离线语音识别（0.88，2026-12-12）
//
// ## 为什么走离线
//
// 设备实测（XT2551-3 / Moto-联想中国版）系统那条识别路是**死路**：
// 系统里唯一实现了 `android.speech.RecognitionService` 的是厂商自家的
// `com.lenovo.menu_assistant/.msgreport.LeRecognitionService`，能被绑定、
// 也能进 `onStartListening`，但对第三方 App 不真正转发请求 —— 系统代理层
// 记录的是 `no #startListening has been invoked yet`，说了一句话拿不到任何结果。
//
// ## 为什么不用新依赖
//
// 项目里本来就有 `sherpa_onnx`（用来做配音 TTS）。它的 `OfflineRecognizer`
// 额支持 Paraformer / SenseVoice / Whisper 这些离线识别模型 —— 同一套原生库，
// 只是换个模型文件。所以这一层**零新依赖**，只是把模型按需下载下来。
//
// ## 模型与体积（用户 2026-12-12 选的是「按需下载」，不涨包体）
//
// `sherpa-onnx-paraformer-zh-small-2024-03-09`：model.int8.onnx 78MB + tokens.txt 74KB。
// 中文短句够用，本机实测 8 秒音频识别耗时 55-66ms（不含录音）。
// 装到 `<filesDir>/asr/paraformer-zh-small/`，下过就有，永久离线。
//
// ## 纪律
//
// 下载失败、校验不对、模型缺失，全都要**如实报错**，不许假装识别成功或
// 悄悄退回一个不可用的路径。识别结果为空就是空（界面说"没听清"）。

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// 一个可下载的离线识别模型。
class AsrModelSpec {
  const AsrModelSpec({
    required this.id,
    required this.label,
    required this.bytes,
    required this.files,
  });

  final String id;
  final String label;

  /// 下载后占用的大致字节数（界面如实显示「约 78 MB」）。
  final int bytes;

  /// 文件名 → (下载地址列表, 期望 sha256)。
  ///
  /// **地址列表**而不是单地址：GitHub 在国内经常慢到不可用，Gitee 是国内直连。
  /// 下载时按顺序试，第一个能给出正确 sha256 的就用 —— 用户不需要自己选源。
  final Map<String, ({List<String> urls, String sha256})> files;

  String get sizeLabel => '${(bytes / 1024 / 1024).round()} MB';
}

/// 当前使用的模型：paraformer 中文小模型（2024-03-09 发布，int8 量化）。
const AsrModelSpec kParaformerZhSmall = AsrModelSpec(
  id: 'paraformer-zh-small',
  label: '中文离线识别（Paraformer 小模型）',
  bytes: 81828675 + 75352,
  files: <String, ({List<String> urls, String sha256})>{
    'model.int8.onnx': (
      urls: <String>[
        // 国内直连优先：Gitee 附件走国内 CDN。
        'https://gitee.com/paopaocat/paopaocat-deepseek-harness-mobile/releases/download/v0.88-assets/model.int8.onnx',
        // 兜底：GitHub 原始地址（海外/有代理的环境更快）。
        'https://github.com/zmm863-commits/paopaocat-deepseek-harness-mobile/releases/download/v0.88-assets/model.int8.onnx',
      ],
      sha256: '3ef6c19369b912f7caf3cef8e545c5ccd1a33d9d7ec792a46668dc41c4b229ec',
    ),
    'tokens.txt': (
      urls: <String>[
        'https://gitee.com/paopaocat/paopaocat-deepseek-harness-mobile/releases/download/v0.88-assets/tokens.txt',
        'https://github.com/zmm863-commits/paopaocat-deepseek-harness-mobile/releases/download/v0.88-assets/tokens.txt',
      ],
      sha256: '4b2d964e18b9cf139b473003b6698fb2ed9a2a5ec55b93daa677b28f578897aa',
    ),
  },
);

/// 模型下载/装载的状态（界面据此显示"没装 / 下载中 42% / 可用"）。
enum AsrModelState { absent, downloading, ready, failed }

/// 本地离线识别引擎（单例）。
///
/// 只做三件事：管理模型文件、录音（走原生的 AudioRecord）、把 WAV 交给 sherpa 识别。
class AsrEngine {
  AsrEngine._();

  static final AsrEngine instance = AsrEngine._();

  sherpa.OfflineRecognizer? _recognizer;
  AsrModelState _state = AsrModelState.absent;
  double _progress = 0;
  String? _lastError;
  Directory? _root;

  AsrModelState get state => _state;
  double get progress => _progress;
  String? get lastError => _lastError;
  bool get ready => _recognizer != null && _state == AsrModelState.ready;

  /// 模型目录：`<filesDir>/asr/<modelId>/`。
  Directory dirFor(AsrModelSpec spec, String filesDir) =>
      Directory('$filesDir/asr/${spec.id}');

  /// 两个必需文件都在，才算"装好了"（不只看 onnx，tokens 缺了识别必崩）。
  bool isInstalled(AsrModelSpec spec, String filesDir) {
    final d = dirFor(spec, filesDir);
    for (final name in spec.files.keys) {
      final f = File('${d.path}/$name');
      if (!f.existsSync() || f.lengthSync() == 0) return false;
    }
    return true;
  }

  /// 装载已下载好的模型。成功返回 true。
  ///
  /// 为什么要 `initBindings()`：sherpa 的动态库是按包懒加载的，没初始化过
  /// 直接 new 会抛 `Invalid argument(s)` 之类看不出原因的错。
  Future<bool> load(AsrModelSpec spec, String filesDir) async {
    if (!isInstalled(spec, filesDir)) {
      _state = AsrModelState.absent;
      return false;
    }
    _root = dirFor(spec, filesDir);
    try {
      sherpa.initBindings();
      final config = sherpa.OfflineRecognizerConfig(
        model: sherpa.OfflineModelConfig(
          paraformer: sherpa.OfflineParaformerModelConfig(
            model: '${_root!.path}/model.int8.onnx',
          ),
          tokens: '${_root!.path}/tokens.txt',
          numThreads: 2,
          debug: false,
        ),
      );
      _recognizer = sherpa.OfflineRecognizer(config);
      _state = AsrModelState.ready;
      _lastError = null;
      debugPrint('[dsh-asr] 模型已装载：${spec.id}');
      return true;
    } catch (e) {
      _recognizer = null;
      _state = AsrModelState.failed;
      _lastError = '$e';
      debugPrint('[dsh-asr] 模型装载失败：$e');
      return false;
    }
  }

  /// 下载模型（两个文件），边下边报进度。
  ///
  /// 已存在且长度对得上的文件**跳过**（断点续传的粗粒度版：文件级，不做字节级）；
  /// 下完再逐个核 sha256，任何一个不对就整个判失败并删掉那个文件 ——
  /// 半截模型比没有模型更糟（装载会崩，用户却以为装好了）。
  Future<bool> download(
    AsrModelSpec spec,
    String filesDir, {
    void Function(double progress)? onProgress,
  }) async {
    final dir = dirFor(spec, filesDir);
    try {
      dir.createSync(recursive: true);
    } catch (e) {
      _state = AsrModelState.failed;
      _lastError = '建目录失败：$e';
      return false;
    }
    _state = AsrModelState.downloading;
    _progress = 0;
    _lastError = null;

    var doneBytes = 0;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      for (final entry in spec.files.entries) {
        final name = entry.key;
        final dest = File('${dir.path}/$name');
        final tmp = File('${dir.path}/$name.part');

        // 已下好且校验通过的跳过（重试时不用重下 78MB）。
        if (dest.existsSync() && dest.lengthSync() > 0) {
          if (await _sha256Of(dest) == entry.value.sha256) {
            doneBytes += dest.lengthSync();
            _progress = doneBytes / spec.bytes;
            onProgress?.call(_progress);
            continue;
          }
          try {
            dest.deleteSync();
          } catch (_) {}
        }

        // 多源：一个地址失败（连不上 / HTTP 错 / 校验不符）就换下一个。
        // 只把**最后一条**错误留给界面 —— 用户要的是"为什么没下成"，不是中间过程的战报。
        var got = 0;
        var ok = false;
        String? lastErr;
        for (final url in entry.value.urls) {
          try {
            if (tmp.existsSync()) {
              try {
                tmp.deleteSync();
              } catch (_) {}
            }
            final req = await client.getUrl(Uri.parse(url));
            final resp = await req.close();
            if (resp.statusCode < 200 || resp.statusCode >= 300) {
              lastErr = 'HTTP ${resp.statusCode}（${_hostOf(url)}）';
              continue;
            }
            final sink = tmp.openWrite();
            var thisGot = 0;
            await for (final chunk in resp) {
              sink.add(chunk);
              thisGot += chunk.length;
              final p = (doneBytes + thisGot) / spec.bytes;
              _progress = p.clamp(0.0, 1.0);
              onProgress?.call(_progress);
            }
            await sink.flush();
            await sink.close();

            final actual = await _sha256Of(tmp);
            if (actual != entry.value.sha256) {
              lastErr = '校验不通过（${_hostOf(url)}）：期望 '
                  '${entry.value.sha256.substring(0, 12)}… 实际 ${actual.substring(0, 12)}…';
              try {
                tmp.deleteSync();
              } catch (_) {}
              continue;
            }
            got = thisGot;
            ok = true;
            debugPrint('[dsh-asr] 下载成功：$name 来自 ${_hostOf(url)}');
            break;
          } catch (e) {
            lastErr = '${_hostOf(url)}：$e';
            debugPrint('[dsh-asr] 该源失败（$url）：$e');
          }
        }
        if (!ok) {
          _state = AsrModelState.failed;
          _lastError = '下载失败（$name）：${lastErr ?? '所有下载源都不可用'}';
          return false;
        }
        await tmp.rename(dest.path);
        doneBytes += got;
      }
      _progress = 1;
      final ok = await load(spec, filesDir);
      if (!ok) _state = AsrModelState.failed;
      return ok;
    } catch (e) {
      _state = AsrModelState.failed;
      _lastError = '$e';
      debugPrint('[dsh-asr] 下载模型失败：$e');
      return false;
    } finally {
      client.close(force: true);
    }
  }

  /// 删除已下载的模型（设置里提供「删掉省空间」）。
  void removeModel(AsrModelSpec spec, String filesDir) {
    try {
      final d = dirFor(spec, filesDir);
      if (d.existsSync()) d.deleteSync(recursive: true);
    } catch (e) {
      debugPrint('[dsh-asr] 删模型失败：$e');
    }
    _recognizer = null;
    _state = AsrModelState.absent;
    _progress = 0;
  }

  /// 识别一段 16kHz 单声道 16-bit WAV。返回识别出的文字（可能为空串）。
  ///
  /// 空串是一个**合法结果**：录到了声音但模型没听出字（环境吵、说得太短），
  /// 调用方据此提示"没听清"，而不是当成错误。
  Future<String> transcribeWav(String wavPath) async {
    final rec = _recognizer;
    if (rec == null) {
      throw StateError('识别模型还没装载');
    }
    final samples = _readWavMono16k(File(wavPath));
    if (samples.isEmpty) return '';
    final stream = rec.createStream();
    stream.acceptWaveform(samples: samples, sampleRate: 16000);
    rec.decode(stream);
    final text = rec.getResult(stream).text.trim();
    debugPrint('[dsh-asr] 识别完成：${text.length} 字');
    return text;
  }

  /// 读 16-bit PCM 单/多声道 WAV → 归一化 float32 单声道。
  ///
  /// 只处理我们自己的录音器产出的形状（16 kHz / 16-bit），不做重采样 ——
  /// 采样率不对时直接按 16 kHz 喂会得到垃圾结果，这里宁可抛出来。
  Float32List _readWavMono16k(File f) {
    final bytes = f.readAsBytesSync();
    if (bytes.length < 44) return Float32List(0);
    final bd = ByteData.sublistView(bytes);
    var p = 12;
    var channels = 1;
    var sampleRate = 0;
    var dataOffset = 0;
    var dataLen = 0;
    while (p + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes.sublist(p, p + 4));
      final size = bd.getUint32(p + 4, Endian.little);
      if (id == 'fmt ') {
        channels = bd.getUint16(p + 10, Endian.little);
        sampleRate = bd.getUint32(p + 12, Endian.little);
      } else if (id == 'data') {
        dataOffset = p + 8;
        dataLen = size.clamp(0, bytes.length - dataOffset);
        break;
      }
      p += 8 + size + (size.isOdd ? 1 : 0);
    }
    if (sampleRate != 16000) {
      throw StateError('录音采样率是 $sampleRate，模型要求 16000');
    }
    if (channels < 1) channels = 1;
    final n = dataLen ~/ 2 ~/ channels;
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = bd.getInt16(dataOffset + i * channels * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  /// 只取主机名用于报错 —— 完整 URL 太长，界面放不下也没必要。
  static String _hostOf(String url) {
    final h = Uri.tryParse(url)?.host ?? url;
    return h.isEmpty ? url : h;
  }

  /// 文件 sha256（小写十六进制）。用项目已有的 `crypto`，不新增依赖。
  ///
  /// 78MB 一次读入内存做摘要：峰值约 +78MB，一次性操作，可接受；
  /// 换成流式反而要多写一层 buffer 管理。
  Future<String> _sha256Of(File f) async {
    final bytes = await f.readAsBytes();
    return sha256.convert(bytes).toString();
  }
}
