/// 鸿蒙 Key 持久化的回归测试（2026-11-28 真机实测抓到的 bug）。
///
/// ## 这个 bug 长什么样
///
/// 鸿蒙上 `flutter_secure_storage` 原本整条不可用（`unsupported_platform`），
/// vendor 一份补了 ohos 分支之后**不再抛异常**了 —— 但它也**不真的存住**
/// （静默 no-op）。而当时的实现是"安全区抛异常才回退文件"，于是：
///
///   填 Key → 点「测试并保存」（401 是预期的，Key 已经写了）→ 重启 App
///   → 设置页仍然显示「未配 Key」，会话里照样 `no credential`。
///
/// 真机截图：Agnes（早先存过）已配 Key；DeepSeek 刚填的那把重启后仍是「未配 Key」。
///
/// ## 为什么只能测这两件事
///
/// 单元测试跑在 Linux 上，`Platform.operatingSystem` 改不了 —— 没法在测试里
/// 变成 ohos。所以把判据抽成纯函数 [ProviderKeys.writeThroughFallback] 单独钉住，
/// 再补一条"兜底文件确实能写能读"的落地验证（安全区在本机测试里必然抛
/// MissingPlugin，正好走的是回退那条路）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:dsh_mobile/state/provider_keys.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('写穿判据（纯函数）', () {
    test('鸿蒙：必须写穿（安全区可能静默不存）', () {
      expect(ProviderKeys.writeThroughFallback('ohos'), isTrue);
    });

    test('安卓 / iOS / 桌面：不写穿（Key 不进明文文件，安全优先）', () {
      for (final os in <String>['android', 'ios', 'linux', 'macos', 'windows']) {
        expect(ProviderKeys.writeThroughFallback(os), isFalse, reason: os);
      }
    });
  });

  test('兜底文件：写进去能读回来，删掉真的没了', () async {
    final root = Directory.systemTemp.createTempSync('dsh-keys-');
    // attachFallbackStore 会优先用 `<dir>/dshhome/` 那个子目录（联调时 hdc 能读写真机数据）。
    Directory('${root.path}/dshhome').createSync(recursive: true);
    ProviderKeys.attachFallbackStore(root);

    await ProviderKeys.write('unit-demo', 'sk-unit-test-086');
    final file = File('${root.path}/dshhome/provider_keys_fallback.json');
    expect(file.existsSync(), isTrue, reason: '写完之后兜底文件必须真的存在');
    final saved = jsonDecode(file.readAsStringSync()) as Map;
    // 键名走 secureKeyFor（含 sanitizeProviderId），不要手拼 —— 拼错会"写成功但读不到"。
    final k = ProviderKeys.secureKeyFor('unit-demo');
    expect(saved[k], 'sk-unit-test-086');

    // 读：安全区在本机测试里不可用（MissingPlugin）→ 必须从兜底拿到。
    expect(await ProviderKeys.read('unit-demo'), 'sk-unit-test-086');

    await ProviderKeys.delete('unit-demo');
    expect(await ProviderKeys.read('unit-demo'), isNull);
    final after = jsonDecode(file.readAsStringSync()) as Map;
    expect(after.containsKey(k), isFalse,
        reason: '只删安全区会出现"界面上删了、重启又回来"');

    try {
      root.deleteSync(recursive: true);
    } catch (_) {}
  });
}
