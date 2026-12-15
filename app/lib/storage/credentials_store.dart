import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一次连接的持久化设置。
class ConnectionSettings {
  const ConnectionSettings({
    required this.host,
    required this.port,
    this.useTls = false,
    this.fingerprint,
    this.relayUrl,
    this.deviceId,
    this.deviceToken,
  });

  final String host;
  final int port;

  /// wss 模式：桥存在 `tls/bridge.pfx` 时为 true。
  final bool useTls;

  /// 公网/中继地址（0.88，C1），如 `wss://xxx.trycloudflare.com`。
  ///
  /// 非空时连接直接用它、**不 pin 指纹**（入口是合法 CA 证书，见 BridgeClient.relayUrl）。
  /// 空 = 局域网直连模式，行为与以前完全一致。
  final String? relayUrl;

  /// 证书 SHA-256 指纹（wss 下必填，用于 pin）。
  final String? fingerprint;

  final String? deviceId;
  final String? deviceToken;

  bool get isPaired => deviceToken != null && deviceToken!.isNotEmpty;

  ConnectionSettings copyWith({
    String? deviceId,
    String? deviceToken,
  }) =>
      ConnectionSettings(
        host: host,
        port: port,
        useTls: useTls,
        fingerprint: fingerprint,
        deviceId: deviceId ?? this.deviceId,
        deviceToken: deviceToken ?? this.deviceToken,
      );
}

/// 一条**已保存的连接**（0.89，C2）—— 多台电脑/多个入口各存一条。
///
/// 为什么和 ConnectionSettings 分开：后者是「当前正在用的那一条」，
/// 含设备凭据；这里只是地址与证书指纹（换一台电脑不需要再回忆地址）。
class SavedEndpoint {
  const SavedEndpoint({
    required this.host,
    required this.port,
    this.useTls = false,
    this.fingerprint,
    this.relayUrl,
  });

  final String host;
  final int port;
  final bool useTls;
  final String? fingerprint;
  final String? relayUrl;

  /// 列表里显示的短标签：优先公网地址，否则 host:port。
  String get label {
    final r = relayUrl?.trim() ?? '';
    if (r.isNotEmpty) return r;
    return '$host:$port';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'host': host,
        'port': port,
        'useTls': useTls,
        'fingerprint': fingerprint,
        'relayUrl': relayUrl,
      };

  factory SavedEndpoint.fromJson(Map<String, dynamic> j) => SavedEndpoint(
        host: (j['host'] ?? '').toString(),
        port: (j['port'] as num?)?.toInt() ?? 0,
        useTls: j['useTls'] == true,
        fingerprint: j['fingerprint']?.toString(),
        relayUrl: j['relayUrl']?.toString(),
      );

  ConnectionSettings toSettings() => ConnectionSettings(
        host: host,
        port: port,
        useTls: useTls,
        fingerprint: fingerprint,
        relayUrl: relayUrl,
      );
}

/// 地址类信息放 SharedPreferences；设备凭据放系统安全存储
/// （Android Keystore / iOS Keychain）。
///
/// 安全约定：token 不进备份（Android 侧在 Manifest 关掉 allowBackup）、
/// 不进日志；只存在本机安全区。
class CredentialsStore {
  static const _kHost = 'bridge_host';
  static const _kPort = 'bridge_port';
  static const _kUseTls = 'bridge_use_tls';
  static const _kFingerprint = 'bridge_cert_fingerprint';
  static const _kRelayUrl = 'bridge_relay_url';
  static const _kDeviceId = 'bridge_device_id';
  static const _kTokenKey = 'bridge_device_token';

  /// 0.89（C2）：保存过的连接（JSON 数组，最多 10 条）。
  static const _kEndpoints = 'bridge_saved_endpoints';

  static const _secure = FlutterSecureStorage();

  Future<ConnectionSettings?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final host = prefs.getString(_kHost);
    final port = prefs.getInt(_kPort);
    if (host == null || port == null) return null;
    final token = await _secure.read(key: _kTokenKey);
    final deviceId = prefs.getString(_kDeviceId);
    return ConnectionSettings(
      host: host,
      port: port,
      useTls: prefs.getBool(_kUseTls) ?? false,
      fingerprint: prefs.getString(_kFingerprint),
      relayUrl: prefs.getString(_kRelayUrl),
      deviceId: deviceId,
      deviceToken: token,
    );
  }

  Future<void> saveEndpoint({
    required String host,
    required int port,
    bool useTls = false,
    String? fingerprint,
    String? relayUrl,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHost, host);
    await prefs.setInt(_kPort, port);
    await prefs.setBool(_kUseTls, useTls);
    if (fingerprint == null || fingerprint.trim().isEmpty) {
      await prefs.remove(_kFingerprint);
    } else {
      await prefs.setString(_kFingerprint, fingerprint.trim());
    }
    // 公网地址：空就清掉（回到局域网直连模式）。
    if (relayUrl == null || relayUrl.trim().isEmpty) {
      await prefs.remove(_kRelayUrl);
    } else {
      await prefs.setString(_kRelayUrl, relayUrl.trim());
    }
  }

  Future<void> saveDevice(
      {required String deviceId, required String deviceToken}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kDeviceId, deviceId);
    await _secure.write(key: _kTokenKey, value: deviceToken);
  }

  /// 读已保存的连接列表。
  Future<List<SavedEndpoint>> endpoints() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kEndpoints);
    if (raw == null || raw.isEmpty) return const <SavedEndpoint>[];
    try {
      final list = (jsonDecode(raw) as List).cast<dynamic>();
      return <SavedEndpoint>[
        for (final e in list)
          if (e is Map) SavedEndpoint.fromJson(Map<String, dynamic>.from(e)),
      ];
    } catch (_) {
      return const <SavedEndpoint>[];
    }
  }

  /// 记住一条连接（按 host/port/relayUrl 去重；最多 10 条，新的在前）。
  Future<void> rememberEndpoint(SavedEndpoint ep) async {
    final prefs = await SharedPreferences.getInstance();
    final all = List<SavedEndpoint>.of(await endpoints());
    all.removeWhere((e) =>
        e.host == ep.host && e.port == ep.port && (e.relayUrl ?? '') == (ep.relayUrl ?? ''));
    all.insert(0, ep);
    while (all.length > 10) {
      all.removeLast();
    }
    await prefs.setString(_kEndpoints,
        jsonEncode(all.map((e) => e.toJson()).toList()));
  }

  /// 删掉一条连接。
  Future<void> forgetEndpoint(SavedEndpoint ep) async {
    final prefs = await SharedPreferences.getInstance();
    final all = List<SavedEndpoint>.of(await endpoints())
      ..removeWhere((e) =>
          e.host == ep.host && e.port == ep.port && (e.relayUrl ?? '') == (ep.relayUrl ?? ''));
    await prefs.setString(_kEndpoints,
        jsonEncode(all.map((e) => e.toJson()).toList()));
  }

  /// 只在桥明确返回 auth_failed 时调用（token 被吊销/失效）。
  Future<void> clearDevice() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kDeviceId);
    await _secure.delete(key: _kTokenKey);
  }
}
