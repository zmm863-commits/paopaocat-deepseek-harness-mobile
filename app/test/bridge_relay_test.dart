// 公网中继连接的 URI 与信任模型（0.88, C1）
//
// 手机不在同一个 Wi-Fi 时，桥要先被暴露到公网（Cloudflare Tunnel / frp + 域名）。
// 这时入口证书是**合法 CA 签的、还会轮换**，pin 指纹必然连不上；
// 而局域网直连用的是自签证书，**必须** pin。两种模式不能混：
//   * 有 relayUrl → 直接用它，不 pin；
//   * 没有 relayUrl → 按 host/port 拼，wss 必须 pin。

import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_mobile/protocol/bridge_client.dart';

void main() {
  test('没有中继地址：按 host/port 拼，ws 明文', () {
    final c = BridgeClient(host: '192.168.1.5', port: 8788);
    expect(c.uri.toString(), 'ws://192.168.1.5:8788');
  });

  test('没有中继地址 + TLS：拼 wss', () {
    final c = BridgeClient(
        host: '192.168.1.5', port: 8788, useTls: true, fingerprint: 'AB:CD');
    expect(c.uri.toString(), 'wss://192.168.1.5:8788');
  });

  test('有中继地址：完全用它，忽略 host/port', () {
    final c = BridgeClient(
      host: '192.168.1.5',
      port: 8788,
      relayUrl: 'wss://demo.trycloudflare.com',
    );
    expect(c.uri.toString(), 'wss://demo.trycloudflare.com');
  });

  test('中继地址带路径也能保留（frp 常带 /bridge 前缀）', () {
    final c = BridgeClient(
      host: 'x',
      port: 1,
      relayUrl: 'wss://relay.example.com/bridge',
    );
    expect(c.uri.toString(), 'wss://relay.example.com/bridge');
    expect(c.uri.path, '/bridge');
  });

  test('中继地址首尾空白要容错（用户粘贴常带空格）', () {
    final c = BridgeClient(
      host: 'x',
      port: 1,
      relayUrl: '  wss://relay.example.com  ',
    );
    expect(c.uri.toString(), 'wss://relay.example.com');
  });
}
