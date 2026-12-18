import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../local/dsh_runtime.dart';
import '../state/bridge_state.dart';

import '../i18n/dsh_i18n.dart';

/// 配对页：输入桥地址与一次性配对码，或粘贴 `dsh-mobile://pair?...` URI。
///
/// 同时负责 wss 设置：桥启用 TLS 时，App 必须拿到**证书指纹**才能连接
/// —— 我们不盲目信任自签证书。
class PairPage extends StatefulWidget {
  const PairPage({super.key, this.initialUri});

  /// 扫码/深链带进来的配对 URI（0.88，C2）。非空时进页面就自动填好。
  final String? initialUri;

  @override
  State<PairPage> createState() => _PairPageState();
}

class _PairPageState extends State<PairPage> {
  final _hostController = TextEditingController(text: '192.168.1.100');
  final _portController = TextEditingController(text: '8788');
  final _codeController = TextEditingController();
  late final _nameController = TextEditingController(text: context.tr('我的手机'));
  final _fingerprintController = TextEditingController();

  /// 公网/中继地址（0.88，C1）：填了就走公网模式，不再 pin 指纹。
  final _relayController = TextEditingController();

  bool _useTls = false;

  @override
  void initState() {
    super.initState();
    final uri = widget.initialUri;
    if (uri != null && uri.isNotEmpty) {
      // 首帧之后再填：_applyUri 会 showSnackBar，需要 Scaffold 已在树上。
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        final applied = await _applyUri(uri);
        if (!mounted || applied == null) return; // 失败时 _applyUri 自己弹过错误
        // 只有真填上了才说「填好了」—— 0.89 会无论成败都弹这句假话
        // （解析失败时用户先看到「已填好」再看到「无法识别」，两句自相矛盾）。
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(applied
                ? context.tr('已从扫码结果填好，确认无误后点连接')
                : context.tr('地址已填好，配对码请手填'))));
      });
    }
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _codeController.dispose();
    _nameController.dispose();
    _fingerprintController.dispose();
    _relayController.dispose();
    super.dispose();
  }

  /// 解析 `dsh-mobile://pair?host=…&port=…&code=…&protocol=wss&fp=…&v=1`
  ///
  /// 返回值（0.90 改）：
  ///   - `null`  = 没填成（已在里面弹了「无法识别」）；
  ///   - `true`  = 地址与配对码都填了；
  ///   - `false` = **地址填了、配对码没有**（「用这个」走的就是这条路 ——
  ///     保存的连接本来就不带配对码，配对码是一次性的，只能手填）。
  ///
  /// ⚠️ 原来是 `void`，且守卫写成 `hostMatch == null || codeMatch == null`
  ///    就整体 return —— 于是缺 code 时**连 host/port/指纹都不填**，
  ///    0.89 C2 的「点一下就用它重连」整条失效（0.90 测试批次抓到）。
  Future<bool?> _applyUri(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) return null;

    final hostMatch = RegExp(r'host=([^&\s]+)').firstMatch(text);
    final portMatch = RegExp(r'port=(\d+)').firstMatch(text);
    final codeMatch = RegExp(r'code=(\d+)').firstMatch(text);
    final protoMatch =
        RegExp(r'protocol=(wss|ws)', caseSensitive: false).firstMatch(text);
    final fpMatch = RegExp(r'fp=([^&\s]+)').firstMatch(text);

    if (hostMatch == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context
              .tr('无法识别该内容，应形如 dsh-mobile://pair?host=...&port=...&code=...')),
        ),
      );
      return null;
    }

    setState(() {
      _hostController.text = hostMatch.group(1)!;
      if (portMatch != null) _portController.text = portMatch.group(1)!;
      if (codeMatch != null) _codeController.text = codeMatch.group(1)!;
      _useTls = (protoMatch?.group(1)?.toLowerCase() ?? 'ws') == 'wss';
      final relayMatch = RegExp(r'relay=([^&\s]+)').firstMatch(text);
      if (relayMatch != null) {
        try {
          _relayController.text = Uri.decodeComponent(relayMatch.group(1)!);
        } catch (_) {
          _relayController.text = relayMatch.group(1)!;
        }
      }
      if (fpMatch != null) {
        try {
          _fingerprintController.text = Uri.decodeComponent(fpMatch.group(1)!);
        } catch (_) {
          _fingerprintController.text = fpMatch.group(1)!;
        }
      }
    });
    return codeMatch != null;
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final port = int.tryParse(_portController.text.trim());
    if (port == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.tr('端口必须是数字'))));
      return;
    }
    final relay = _relayController.text.trim();
    final isRelay = relay.isNotEmpty;
    // 公网模式下不要求指纹：入口是合法 CA 证书（会轮换），pin 它反而连不上；
    // 设备身份由配对码 + device token 保证（见 BridgeClient.relayUrl 的说明）。
    if (!isRelay && _useTls && _fingerprintController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.tr('启用 TLS 时必须填证书指纹（电脑端启动桥时会打印）'))),
      );
      return;
    }

    await context.read<BridgeState>().pair(
          host: _hostController.text.trim(),
          port: port,
          code: _codeController.text.trim(),
          deviceName: _nameController.text.trim(),
          useTls: _useTls,
          fingerprint:
              (!isRelay && _useTls) ? _fingerprintController.text.trim() : null,
          relayUrl: isRelay ? relay : null,
        );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<BridgeState>();
    final busy = state.conn == ConnState.connecting;

    return Scaffold(
      appBar: AppBar(title: Text(context.tr('连接 DSH'))),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            context.tr(
                '电脑上先解开「dsh-mobile-bridge」包（发布页里单独下载），双击里面的：\n\n  start-bridge.cmd      （启用 TLS，推荐）\n  start-bridge-ws.cmd   （明文，仅私有网络）\n  pair-phone.cmd        （生成配对码）\n'),
            style: const TextStyle(
                fontFamily: 'monospace', fontSize: 12, height: 1.5),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => DshHost.openUrl(
                  'https://github.com/zmm863-commits/paopaocat-deepseek-harness-mobile/releases/latest'),
              icon: const Icon(Icons.download_outlined, size: 16),
              label: Text(context.tr('下载电脑端程序（dsh-mobile-bridge.zip）')),
            ),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _codeController,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: context.tr('配对码'),
              hintText: context.tr('6 位数字，120 秒内有效'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                flex: 3,
                child: TextField(
                  controller: _hostController,
                  decoration: InputDecoration(
                    labelText: context.tr('电脑地址'),
                    hintText: context.tr('Tailscale IP 或局域网 IP'),
                    border: const OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: TextField(
                  controller: _portController,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                      labelText: context.tr('端口'),
                      border: const OutlineInputBorder()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _nameController,
            decoration: InputDecoration(
                labelText: context.tr('这台设备的名字'),
                border: const OutlineInputBorder()),
          ),
          const SizedBox(height: 16),
          // 公网/中继（0.88，C1）：手机不在同一个 Wi-Fi 也能连回家里的电脑。
          // 需要电脑那边先把桥暴露到公网（Cloudflare Tunnel / frp + 自己的域名）。
          TextField(
            controller: _relayController,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            decoration: InputDecoration(
              labelText: context.tr('公网 / 中继地址（可选）'),
              hintText: 'wss://你的域名',
              helperText: context.tr(
                  '填了就忽略上面的地址与端口，直接连这个公网入口；此时不需要证书指纹'),
              helperMaxLines: 2,
              border: const OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _useTls,
            onChanged: (busy || _relayController.text.trim().isNotEmpty)
                ? null
                : (v) => setState(() => _useTls = v),
            title: Text(context.tr('使用 TLS（wss）')),
            subtitle: Text(context.tr('桥启用证书时必须打开；需要填证书指纹'),
                style: const TextStyle(fontSize: 12)),
          ),
          if (_useTls && _relayController.text.trim().isEmpty) ...[
            const SizedBox(height: 8),
            TextField(
              controller: _fingerprintController,
              maxLines: 2,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              decoration: InputDecoration(
                labelText: context.tr('证书 SHA-256 指纹'),
                hintText: context.tr('AA:BB:CC:…（电脑端启动桥时打印）'),
                helperText: context.tr('只信任这个指纹的证书，其它一律拒绝'),
                border: const OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: busy ? null : _submit,
            icon: busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.link),
            label: Text(busy ? context.tr('正在配对…') : context.tr('配对并连接')),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: busy
                ? null
                : () async {
                    final data = await Clipboard.getData('text/plain');
                    await _applyUri(data?.text ?? '');
                  },
            icon: const Icon(Icons.content_paste),
            label: Text(context.tr('从剪贴板粘贴配对信息（含指纹）')),
          ),
          if (state.errorMessage != null) ...[
            const SizedBox(height: 20),
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    const Icon(Icons.error_outline),
                    const SizedBox(width: 10),
                    Expanded(child: Text(state.errorMessage!)),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 8),
          Text(
            context.tr(
                '安全提醒：桥拥有你电脑的命令执行权。优先使用 Tailscale 私有网络，不要在公网上做端口转发，也不要把配对码或证书指纹发给别人。'),
            style: TextStyle(
                fontSize: 12, color: Theme.of(context).colorScheme.outline),
          ),
        ],
      ),
    );
  }
}
