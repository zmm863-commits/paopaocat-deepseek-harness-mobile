// 「检查更新」板块 —— settings_tab.dart 的 part 文件（0.87 拆分）。
//
// 为什么用 part 而不是普通文件：这个板块要用设置页里的私有辅助，
// 自己也带着一堆以下划线开头的私有类。独立成 library 就得把它们全部公开化、
// 再逐个改引用 —— 那是为了拆文件而改行为，风险远大于收益。
// part 只做物理搬家：同一 library、私有照用、引用零改动。
part of '../settings_tab.dart';

// ═══════════════════════════════════════════════════════════ 检查更新（L1）

/// 「检查更新」板块（设置页里，排在「关于」之前）。
///
/// ## 这一版做到哪、没做到哪（**界面上的话必须跟这里一致**）
///
/// 做到：① 去更新源读一份**版本清单**、比版本，有新版本就在这里提示；
///      ② 记住"上次什么时候查过"；③ 可以自填镜像源；④ 可以关掉自动检查。
/// 没做到：**应用内下载与安装**（下一阶段）。所以"下载"这一步现在交给
///      系统浏览器，按钮就写「去浏览器下载」—— 不装作 App 自己能装。
///
/// ## 为什么不弹窗、不亮红点
///
/// 见 `local/update_checker.dart` 文件头的静默约定：国内访问 GitHub 时好时坏，
/// 检查失败是常态，不该打扰用户；查到新版也只在这里露出一张卡，不弹窗催。
/// [State] 里那几行状态（`_checking` / `_result` / `_showTried`）就是全部界面状态 ——
/// **不把"检查过没有"写进磁盘**，每次进设置页都是从 `AppSettings` 读上次时间戳。
class _UpdateSection extends StatefulWidget {
  const _UpdateSection({required this.settings, required this.runtime});

  final AppSettings settings;

  /// 要它的 `filesDir` —— 安装包落在 `<filesDir>/updates/`，
  /// 那个目录已加进 FileProvider 白名单（否则拉起安装器会抛异常，见 `res/xml/file_paths.xml`）。
  final DshRuntime runtime;

  @override
  State<_UpdateSection> createState() => _UpdateSectionState();
}

/// 「应用内下载 / 安装」走到哪一步了。
///
/// ⚠️ 只有四步，**没有"已安装"这一步** —— Android 不允许普通应用静默安装，
/// 我们拉起系统安装界面之后就再也拿不到结果了（见 `local/apk_installer.dart`）。
/// 界面不能自己编一个"安装成功"出来。
enum _UpdPhase { idle, downloading, downloaded, installing }

class _UpdateSectionState extends State<_UpdateSection> {
  bool _checking = false;
  UpdateCheckResult? _result;
  bool _showTried = false;

  // ── 应用内下载 / 安装的状态。**只活在本次进程内，不落盘。**
  //
  //    为什么不落盘：下载器是**幂等**的（目标文件在、哈希对得上就直接返回），
  //    所以用户切走再回来点一次「下载」是瞬间完成 —— 没必要为此再加一套持久化，
  //    少一份状态就少一类"磁盘上写着下好了、其实文件被清了"的错。
  _UpdPhase _phase = _UpdPhase.idle;
  ApkDownloadProgress? _progress;
  ApkDownloadCancelToken? _cancel;
  String? _apkPath;
  SignatureCheck? _sig;
  InstallEnv? _env;
  String? _ioNotice;

  /// 这次能用的**差分补丁**（null = 只能用整包）。界面据此显示"增量 5.2 MB"。
  ///
  /// 为什么在 `_check()` 之后异步探一次、而不是渲染时算：算它要先哈希已装的 APK
  /// （~99 MB，1~2 秒），不能放在 build 里。
  DeltaPatchRef? _deltaRef;

  /// 这一次下的是哪个包（精简 / 完整）—— 界面拿它显示大小与"含不含运行环境"。
  /// 下载结束后仍留着，好让"已下载"那一段也能说清下的是哪一个。
  UpdateVariant? _variant;

  /// 正在编辑的源地址。**只有点「保存」才落盘** —— 边打字边存的话，
  /// 用户打到一半（地址还不完整）就会把设置里的值覆盖成半截。
  late final TextEditingController _sourceCtrl =
      TextEditingController(text: widget.settings.updateSource);

  @override
  void initState() {
    super.initState();
    // 启动时那次自动检查的结果已经在这儿了（见 `main.dart` 的 `_autoCheckUpdate`），
    // 所以用户一进设置页就看到"有没有新版"，不必自己再点一次。
    _result = widget.settings.lastUpdateResult;
  }

  @override
  void dispose() {
    _sourceCtrl.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _showTried = false;
    });
    // 手动检查**绕缓存**（`?t=` 时间戳）：用户刚在电脑上传了新清单，
    // 不该让他拿到 CDN 里那份旧的。
    final r = await checkForUpdate(
      customSource: widget.settings.updateSource,
      bypassCache: true,
    );
    // 顺带探一次「这次能不能走增量」（失败静默：没有补丁就整包，不影响主流程）。
    if (mounted && r.info != null) unawaited(_probeDelta(r.info!));
    // 成败都记时间戳：那行字说的是"什么时候**试过**"，不是"什么时候成功过"。
    await widget.settings.noteUpdateChecked();
    // 存进内存槽：这样切走再回设置页，"有没有新版"还在（不必重查）。
    widget.settings.setLastUpdateResult(r);
    if (!mounted) return;
    setState(() {
      _checking = false;
      _result = r;
    });
  }

  Future<void> _openUrl(String url) async {
    final messenger = ScaffoldMessenger.of(context);
    debugPrint('[dsh-update] 打开 → $url');
    try {
      final r = await DshHost.openUrl(url);
      if (!mounted || r != 'no_app') return;
      messenger.showSnackBar(SnackBar(
          content:
              Text(context.tr('这台设备没有能打开网页的应用，请手动访问：{0}', [url]))));
    } catch (e) {
      final t = translateException(e);
      debugPrint('[dsh-update] 打开失败：${t.zh}');
      if (!mounted) return;
      messenger.showSnackBar(
          SnackBar(content: Text(context.tr('打不开网页：{0}', [t.zh]))));
    }
  }

  Future<void> _saveSource() async {
    final v = _sourceCtrl.text.trim();
    if (v.isNotEmpty && !looksLikeUpdateSource(v)) {
      // 与 `AppSettings.setUpdateSource` 的二次校验同一个口径（那里是兜底，
      // 这里是给用户看得见的提示）。
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(context
              .tr('这不像一个完整网址：要以 http:// 或 https:// 开头。'))));
      return;
    }
    await widget.settings.setUpdateSource(v);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(v.isEmpty
            ? context.tr('已恢复内置更新源。')
            : context.tr('已保存更新源。'))));
  }

  // ───────────────────────────────── 应用内下载 → 校验 → 交给系统安装（L2）

  /// 从清单给的地址推出保存用的文件名。
  ///
  /// 用 URL 的最后一段（Release 附件本来就叫 `paopaocat-preview-0.75-arm64-v8a.apk`）；
  /// 拿不到就按版本号造一个 —— 文件名只影响"用户自己去看文件时认不认得出来"，
  /// 安全性靠 sha256 与签名，不靠名字。
  String _fileNameFor(String url) {
    final seg = Uri.tryParse(url)?.pathSegments;
    final last = (seg == null || seg.isEmpty) ? '' : seg.last;
    if (last.toLowerCase().endsWith('.apk') && last.length > 4) return last;
    return 'paopaocat-update-arm64-v8a.apk';
  }

  /// 探一次：清单里有匹配"当前已装包"的补丁吗？（只用于界面提示，不改变主流程）
  Future<void> _probeDelta(UpdateInfo info) async {
    if (info.patches.isEmpty) {
      if (mounted && _deltaRef != null) setState(() => _deltaRef = null);
      return;
    }
    try {
      final path = await DshHost.apkPath();
      if (path.isEmpty) return;
      final sha = _installedApkSha ?? await DeltaPatch.sha256OfFile(File(path));
      _installedApkSha = sha;
      final ref = info.patchFor(sha);
      if (mounted && ref?.sha256 != _deltaRef?.sha256) {
        setState(() => _deltaRef = ref);
      }
    } catch (e) {
      DiagnosticsLog.add('dsh-update', '探增量失败（不影响更新）：$e');
    }
  }

  Future<void> _download(UpdateInfo info) async {
    if (_phase == _UpdPhase.downloading) return;
    // 挑包：0.78 起**只发完整包**（用户 2026-10-19 决定），所以这里恒定拿到完整包；
    // 保留 pickVariant 这层是因为旧清单可能只有 url（那时会回退到它）。
    final variant = info.pickVariant(runtimeReady: widget.runtime.isUnpacked);
    final dir = '${widget.runtime.filesDir}/updates';
    final token = ApkDownloadCancelToken();
    setState(() {
      _phase = _UpdPhase.downloading;
      _cancel = token;
      _progress = null;
      _ioNotice = null;
      _sig = null;
      _apkPath = null;
      _variant = variant;
    });
    final downloader = ApkDownloader(dir: dir);
    try {
      // ── ① 先试**增量更新**（2026-10-21 新增）────────────────────────────
      // 规则：清单给了补丁 + 已装包哈希能对上 → 下几 MB 补丁本地拼出新包；
      // 任何一步不成立都**静默回退整包**（绝不能让"增量失败"变成"更新失败"）。
      final delta = await _tryDeltaUpdate(
        info: info,
        downloader: downloader,
        dir: dir,
        token: token,
      );
      if (delta != null) {
        if (!mounted) return;
        setState(() {
          _phase = _UpdPhase.downloaded;
          _apkPath = delta.path;
          _progress = null;
          _cancel = null;
        });
        await _checkSignature(delta.path);
        return;
      }

      // ── ② 整包 ────────────────────────────────────────────────────────
      final res = await downloader.download(
        url: variant.url,
        fileName: _fileNameFor(variant.url),
        expectSha256: variant.sha256,
        expectBytes: variant.size,
        cancel: token,
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _progress = p);
        },
      );
      if (!mounted) return;
      setState(() {
        _phase = _UpdPhase.downloaded;
        _apkPath = res.path;
        _progress = null;
        _cancel = null;
      });
      // 下完**立刻**验签名：把"这个包是不是同一家签的"摆在安装按钮**之前**，
      // 而不是等用户点了安装才告诉他不行。
      await _checkSignature(res.path);
    } on ApkDownloadCancelled {
      if (!mounted) return;
      setState(() {
        _phase = _UpdPhase.idle;
        _progress = null;
        _cancel = null;
        _ioNotice = context.tr('已取消下载。已经下好的那一部分留着，下次点「下载」会接着下。');
      });
    } on ApkDownloadException catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdPhase.idle;
        _progress = null;
        _cancel = null;
        _ioNotice = e.zh;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdPhase.idle;
        _progress = null;
        _cancel = null;
        _ioNotice = context.tr('下载出错了：{0}', ['$e']);
      });
    } finally {
      downloader.close();
    }
  }

  /// 已装 APK 的 sha256（算一次就够：同一次运行里它不会变）。
  static String? _installedApkSha;

  /// 试一次差分更新。成功返回拼好的新包；**任何一步不成立都返回 null**（调用方走整包）。
  ///
  /// 为什么把"失败"设计成返回值而不是异常：增量只是**省流量**，它的失败不该影响
  /// "能不能更新"。所以这里把异常都吞掉、写进诊断日志，让调用方无脑回退。
  Future<File?> _tryDeltaUpdate({
    required UpdateInfo info,
    required ApkDownloader downloader,
    required String dir,
    required ApkDownloadCancelToken token,
  }) async {
    if (info.patches.isEmpty) return null;
    final sw = Stopwatch()..start();
    File? patchFile;
    try {
      final apkPath = await DshHost.apkPath();
      if (apkPath.isEmpty) {
        DiagnosticsLog.add('dsh-update', '增量：拿不到已装包路径 → 走整包');
        return null;
      }
      var sha = _installedApkSha;
      if (sha == null) {
        // 只算一次（~99 MB，约 1~2 秒），之后同一次运行里直接用。
        sha = await DeltaPatch.sha256OfFile(File(apkPath));
        _installedApkSha = sha;
      }
      final ref = info.patchFor(sha);
      if (ref == null) {
        DiagnosticsLog.add('dsh-update',
            '增量：清单里没有匹配当前包（${sha.substring(0, 12)}…）的补丁 → 走整包');
        return null;
      }

      // 下补丁（复用整包那套下载器：进度、断点、sha 校验都一样）
      final res = await downloader.download(
        url: ref.url,
        fileName: 'delta-${ref.fromSha256.substring(0, 8)}.patch',
        expectSha256: ref.sha256,
        expectBytes: ref.size,
        cancel: token,
        onProgress: (p) {
          if (!mounted) return;
          setState(() => _progress = p);
        },
      );
      patchFile = File(res.path);

      // 拼装（进度另算：阶段从"下载"切到"拼装"）
      final out = File('$dir/${_fileNameFor(info.url)}');
      if (!mounted) return null;
      setState(() {
        _progress = null;
        _ioNotice = context.tr('正在把补丁拼成新安装包（约几秒）…');
      });
      final head = await DeltaPatch.apply(
        oldApk: File(apkPath),
        patchFile: patchFile,
        outApk: out,
      );
      DiagnosticsLog.add('dsh-update',
          '增量更新成功：补丁 ${(await patchFile.length()) ~/ 1024} KB → 新包 ${head.newSize ~/ 1024} KB'
          '（${sw.elapsedMilliseconds}ms，省下 ${(head.newSize - (await patchFile.length())) ~/ 1048576} MB）');
      if (mounted) setState(() => _ioNotice = null);
      return out;
    } on ApkDownloadCancelled {
      rethrow; // 用户取消 ≠ 回退，如实告诉界面
    } catch (e) {
      // 增量失败 → 记一笔、清理，然后**静默回退整包**。
      DiagnosticsLog.add('dsh-update', '增量更新失败（回退整包）：$e');
      try {
        if (patchFile != null && await patchFile.exists()) await patchFile.delete();
      } catch (_) {}
      if (mounted) setState(() => _ioNotice = null);
      return null;
    }
  }

  /// 校验签名 + 读一次安装环境（一起做，界面一次刷到位）。
  Future<void> _checkSignature(String path) async {
    final sig = await verifyDownloadedApk(path);
    final env = await readInstallEnv();
    if (!mounted) return;
    setState(() {
      _sig = sig;
      _env = env;
    });
    debugPrint('[dsh-update] 签名校验 matched=${sig.matched} '
        'reason=${sig.reason} canInstall=${env.canInstall}');
  }

  Future<void> _install() async {
    final path = _apkPath;
    if (path == null) return;
    if (_sig != null && !_sig!.matched) {
      // 双保险：签名不通过时安装按钮本来就不该出现，这里再挡一次。
      setState(() => _ioNotice = _sig!.message);
      return;
    }
    setState(() {
      _phase = _UpdPhase.installing;
      _ioNotice = null;
    });
    final r = await installDownloadedApk(path);
    if (!mounted) return;
    setState(() {
      // 回到 downloaded：安装按钮留着（用户可能装完又回来，或第一次没在系统界面点确认）。
      _phase = _UpdPhase.downloaded;
      _ioNotice = r.message;
    });
    // 差权限时顺手把"允许安装未知应用"那一页打开（省掉用户自己找路）。
    if (r.outcome == InstallOutcome.needPermission) {
      await _openInstallPermission();
    }
  }

  /// 跳到系统的「安装未知应用」授权页。
  Future<void> _openInstallPermission() async {
    try {
      final r = await DshHost.openSpecialSettings('install-packages');
      // 原生约定：打开成功回 `'opened'`（与 Dart 侧那句判断**逐字对齐**）。
      debugPrint('[dsh-update] 打开"安装未知应用"设置页 → $r');
    } catch (e) {
      debugPrint('[dsh-update] 打不开设置页：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    final r = _result;
    final last = s.updateLastCheckAt;
    // 用户跳过的那一版**正在生效**吗（只有远端版本正好是他跳过的那一版才算）。
    final skipActive = r != null &&
        r.ok &&
        r.hasUpdate &&
        r.info!.version == s.updateSkippedVersion;
    // 要不要弹那张"有新版本"的卡：有新版、且不是他跳过的那一版。
    final showUpdate = r != null && r.ok && r.hasUpdate && !skipActive;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DshRichText(
          context.tr('App 会去更新源读一份**版本清单**，有新版本就在这里提示你。'
              '它只读清单、**不会自己装东西** —— 装包那一步必须你亲手点'
              '（Android 规定普通应用不能静默安装，任何正规 App 都一样）。'),
          style: TextStyle(color: DshColors.textFaint, fontSize: 11, height: 1.55),
        ),
        const SizedBox(height: 12),
        _kvRow(context.tr('当前版本'), 'v$kAppVersion'),
        if (last != null)
          _kvRow(context.tr('上次检查'), relativeTimeLabel(last)),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            onPressed: _checking ? null : _check,
            icon: _checking
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh, size: 18),
            label: Text(_checking ? context.tr('正在检查…') : context.tr('检查更新')),
          ),
        ),
        if (r != null) ...<Widget>[
          const SizedBox(height: 12),
          if (showUpdate)
            _updateCard(r.info!)
          else if (r.ok && skipActive)
            _note(context.tr('v{0} 你选了跳过。出下一版时会再提示你。',
                [r.info!.version]))
          else if (r.ok)
            _note(context.tr('已是最新版本（v{0}）。', [kAppVersion]))
          else
            _failureBlock(r),
        ],
        const SizedBox(height: 14),
        // ⚠️ 这里**刻意不用 `SwitchListTile`**：它把自己的底色与水波纹画在**最近的
        //    Material 祖先**上，而这一块外面是玻璃卡（`DshGlassCard` 的 DecoratedBox
        //    带底色）—— Flutter 会当场报「ListTile background color or ink splashes
        //    may be invisible」，点击遍历测试（`clickthrough_test`）会把它当成
        //    "点完留下了异常"直接判失败。自定义一行 Row + Switch 没有这个约束。
        Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(context.tr('启动后自动检查'),
                      style: TextStyle(
                          color: DshColors.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(
                    s.updateAutoCheck
                        ? context.tr('开。启动时在后台查一次；连不上就静默跳过，不打扰你。')
                        : context.tr('关。只有你点「检查更新」时才会联网查这一次。'),
                    style: TextStyle(
                        color: DshColors.textFaint, fontSize: 11, height: 1.4),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Switch(value: s.updateAutoCheck, onChanged: (v) => s.setUpdateAutoCheck(v)),
          ],
        ),
        Divider(height: 20, color: DshColors.line),
        _sourceEditor(s),
      ],
    );
  }

  /// 左标签右值的一行。
  Widget _kvRow(String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Row(
          children: <Widget>[
            SizedBox(
              width: 72,
              child: Text(label,
                  style: TextStyle(
                      color: DshColors.textDim,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600)),
            ),
            Expanded(
              child: Text(value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: DshColors.text, fontSize: 12.5)),
            ),
          ],
        ),
      );

  Widget _note(String text) => Text(
        text,
        style: TextStyle(color: DshColors.textDim, fontSize: 11.5, height: 1.5),
      );

  /// 「有新版本」那张卡 —— 这一块是整页的重点，所以给足信息：
  /// 版本号、日期、包大小、说明条数、改动列表（最多 6 条）、下载按钮、跳过。
  Widget _updateCard(UpdateInfo info) {
    final s = widget.settings;
    final bits = <String>[
      if ((info.publishedAt ?? '').isNotEmpty) info.publishedAt!,
      if (info.size != null && info.size! > 0) formatBytes(info.size),
      if (info.notes.isNotEmpty) context.tr('{0} 条说明', ['${info.notes.length}']),
      // 2026-10-20（0.78）：完整包约 100 MB —— 直接把"建议连 Wi-Fi"写在卡上，
      // 用户不用自己换算流量（这也是"差分更新先不做"的低配替代）。
      // 有匹配的补丁就告诉用户「这次只要几 MB」——这正是差分更新的用户价值。
      if (_deltaRef?.size != null) context.tr('增量 {0}', [formatBytes(_deltaRef!.size!)]),
      if ((info.size ?? 0) > 50 * 1024 * 1024) context.tr('建议连 Wi-Fi'),
    ];
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      decoration: BoxDecoration(
        color: DshColors.accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(DshMetrics.radius(12)),
        border: Border.all(color: DshColors.accent.withValues(alpha: 0.38)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.system_update_alt, size: 16, color: DshColors.accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(context.tr('发现新版本 v{0}', [info.version]),
                    style: TextStyle(
                        color: DshColors.accent,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          if (bits.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(bits.join(' · '),
                style: TextStyle(color: DshColors.textDim, fontSize: 11.5)),
          ],
          if (info.notes.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            for (final n in info.notes.take(6))
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Text('· $n',
                    style: TextStyle(
                        color: DshColors.text, fontSize: 11.5, height: 1.45)),
              ),
            if (info.notes.length > 6)
              Text(
                  context.tr('…还有 {0} 条，去发布页能看到全部。',
                      ['${info.notes.length - 6}']),
                  style:
                      TextStyle(color: DshColors.textFaint, fontSize: 11)),
          ],
          const SizedBox(height: 10),
          _downloadArea(info),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => s.setUpdateSkippedVersion(info.version),
              style: TextButton.styleFrom(
                  padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
              child: Text(context.tr('跳过这个版本'),
                  style: const TextStyle(fontSize: 11.5)),
            ),
          ),
        ],
      ),
    );
  }

  /// 「下载 → 校验 → 安装」这一块的界面，按当前走到哪一步画。
  ///
  /// 三段话必须说清（用户最容易误解的三处）：
  ///   * 下载是**应用内**做的，可以取消、**断了能接着下**；
  ///   * 装之前**两样都验**了 —— 哈希（文件没坏）+ 签名（是同一家签的）；
  ///   * 最后**一定要点系统那个「安装」** —— 我们只能把安装界面交到你手上。
  Widget _downloadArea(UpdateInfo info) {
    switch (_phase) {
      // ── 正在下载
      case _UpdPhase.downloading:
        final p = _progress;
        final frac = p?.fraction;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // ⚠️ 刻意**总是给 value**（拿不到进度就给 0），不用"不确定进度条"：
            //    那种是**无限动画**，而点击遍历测试（clickthrough）会一直等不到静止。
            LinearProgressIndicator(value: frac ?? 0, minHeight: 6),
            const SizedBox(height: 6),
            Text(
              p == null
                  ? context.tr('正在连接…')
                  : (frac == null
                      ? context.tr('已下载 {0}', [formatBytes(p.received)])
                      : context.tr('{0} / {1} · {2}/秒', [
                          formatBytes(p.received),
                          formatBytes(p.total),
                          formatBytes(p.bytesPerSecond.round()),
                        ])),
              style: TextStyle(color: DshColors.textDim, fontSize: 11.5),
            ),
            const SizedBox(height: 6),
            OutlinedButton(
              onPressed: () => _cancel?.cancel(),
              child: Text(context.tr('取消下载')),
            ),
          ],
        );

      // ── 下载好了（安装按钮就在这儿）
      case _UpdPhase.downloaded:
      case _UpdPhase.installing:
        final sig = _sig;
        final matched = sig?.matched ?? false;
        final canInstall = _env?.canInstall ?? false;
        final busy = _phase == _UpdPhase.installing;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(matched ? Icons.verified : Icons.gpp_bad,
                    size: 15,
                    color: matched ? DshColors.accent : DshColors.err),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                      matched
                          ? context.tr('已下载，校验通过')
                          : context.tr('已下载，但签名对不上'),
                      style: TextStyle(
                          color: matched ? DshColors.accent : DshColors.err,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: 4),
            DshRichText(
              matched
                  ? context.tr('文件哈希对得上、签名与当前应用**同一把**，可以装。')
                  : sig?.message ?? context.tr('校验没通过。'),
              style: TextStyle(
                  color: DshColors.textDim, fontSize: 11, height: 1.45),
            ),
            const SizedBox(height: 8),
            if (matched) ...<Widget>[
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: busy ? null : _install,
                  icon: const Icon(Icons.system_update_alt, size: 18),
                  label: Text(busy
                      ? context.tr('正在交给系统…')
                      : (canInstall
                          ? context.tr('安装（会弹出系统安装界面）')
                          : context.tr('先允许「安装未知应用」'))),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                context.tr('最后那一下**一定要你亲手点** —— Android 不允许普通应用自己装东西。'
                    '装完回到这里就是新版，数据不会丢。'),
                style: TextStyle(
                    color: DshColors.textFaint, fontSize: 11, height: 1.45),
              ),
            ] else ...<Widget>[
              Text(
                context.tr('出于安全，这个包不会给你装。'),
                style: TextStyle(
                    color: DshColors.err, fontSize: 11.5, height: 1.45),
              ),
            ],
            if (_ioNotice != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(_ioNotice!,
                  style: TextStyle(
                      color: DshColors.textDim, fontSize: 11.5, height: 1.45)),
            ],
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (busy)
                  const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                else
                  TextButton(
                    onPressed: () => _download(info),
                    style: TextButton.styleFrom(
                        padding: EdgeInsets.zero,
                        minimumSize: const Size(0, 30)),
                    child: Text(context.tr('重新下载'),
                        style: const TextStyle(fontSize: 11.5)),
                  ),
                TextButton(
                  onPressed: () => _openUrl(_variant?.url ?? info.url),
                  style: TextButton.styleFrom(
                      padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
                  child: Text(context.tr('改用浏览器下载'),
                      style: const TextStyle(fontSize: 11.5)),
                ),
                TextButton(
                  onPressed: _openInstallPermission,
                  style: TextButton.styleFrom(
                      padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
                  child: Text(context.tr('打开「安装未知应用」设置'),
                      style: const TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
          ],
        );

      // ── 还没下（默认）
      case _UpdPhase.idle:
        // 这一次会下哪个包，界面要**提前**说清（大小、含不含运行环境）——
        // 别让用户点了下载才发现"怎么有 97 MB"。
        final v = _variant ??
            info.pickVariant(runtimeReady: widget.runtime.isUnpacked);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _download(info),
                icon: const Icon(Icons.download, size: 18),
                label: Text(v.size != null && v.size! > 0
                    ? context.tr('下载到本机（{0}）', [formatBytes(v.size!)])
                    : context.tr('下载到本机')),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.runtime.isUnpacked
                  ? context.tr('这次下的是**精简包**（不含运行环境）—— 这台手机上已经有了，'
                      '所以能省下那份流量。')
                  : context.tr('这次下的是**完整包**（含运行环境）—— 因为这台手机上还没有，'
                      '这样装完就能直接打开、不需要联网再补。'),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.45),
            ),
            const SizedBox(height: 6),
            TextButton(
              onPressed: () => _openUrl(v.url),
              style: TextButton.styleFrom(
                  padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
              child: Text(context.tr('或者用浏览器下载'),
                  style: const TextStyle(fontSize: 11.5)),
            ),
            const SizedBox(height: 2),
            DshRichText(
              context.tr('下载在**本机**做，断了能接着下；装之前会**验两样** —— '
                  '文件哈希（没下坏）+ 签名（跟现在这个 App 是同一把钥匙签的）。'
                  '签名对不上就不给你装，这是防止包被替换的那道闸。'),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.45),
            ),
            if (_ioNotice != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(_ioNotice!,
                  style: TextStyle(
                      color: DshColors.textDim,
                      fontSize: 11.5,
                      height: 1.45)),
            ],
          ],
        );
    }
  }

  /// 检查失败：如实说原因，并给一个"看看卡在哪一步"的展开区。
  ///
  /// 为什么要把每个源的失败原因都留着：三条源全不通时，用户最需要知道的是
  /// **是不是被网络挡了**、以及**该不该换个镜像** —— 只说"检查失败"等于没说。
  Widget _failureBlock(UpdateCheckResult r) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(r.errorZh ?? context.tr('检查失败，原因不明。'),
            style: TextStyle(
                color: DshColors.err, fontSize: 11.5, height: 1.5)),
        if (r.tried.isNotEmpty) ...<Widget>[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() => _showTried = !_showTried),
              style: TextButton.styleFrom(
                  padding: EdgeInsets.zero, minimumSize: const Size(0, 30)),
              child: Text(
                  _showTried
                      ? context.tr('收起细节')
                      : context.tr('看看卡在哪一步'),
                  style: const TextStyle(fontSize: 11.5)),
            ),
          ),
          if (_showTried)
            for (final t in r.tried)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: SelectableText('· $t',
                    style: TextStyle(
                        color: DshColors.textFaint,
                        fontSize: 10.5,
                        height: 1.4)),
              ),
        ],
      ],
    );
  }

  /// 更新源：显示现在用的是内置源还是自填的，并允许改。
  ///
  /// 为什么把这条通道**摆在界面上**而不是藏起来：国内访问 GitHub 时好时坏，
  /// 用户在别处有能通的镜像时，自己填一条比我们猜哪个站可用靠谱得多。
  Widget _sourceEditor(AppSettings s) {
    final custom = s.updateSource;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(context.tr('更新源'),
            style: TextStyle(
                color: DshColors.text,
                fontSize: 13,
                fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        DshRichText(
          custom.isEmpty
              ? context.tr('现在用内置的两条源（GitHub 原站为主、jsDelivr 兜底），'
                  '**一般不用动**。如果这两条在你那边连不上，把你自己的镜像地址填进来。')
              : context.tr('现在用你填的这一条。清空后保存就回到内置的两条源。'),
          style: TextStyle(
              color: DshColors.textFaint, fontSize: 11, height: 1.5),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _sourceCtrl,
          maxLines: 1,
          style: const TextStyle(fontSize: 12),
          decoration: InputDecoration(
            isDense: true,
            hintText: defaultUpdateSources().first,
            hintStyle: TextStyle(color: DshColors.textFaint, fontSize: 11),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            OutlinedButton(
                onPressed: _saveSource, child: Text(context.tr('保存'))),
            if (custom.isNotEmpty)
              TextButton(
                onPressed: () {
                  _sourceCtrl.clear();
                  _saveSource();
                },
                child: Text(context.tr('恢复内置源')),
              ),
            TextButton(
              onPressed: () => _openUrl(kReleasesPage),
              child: Text(context.tr('打开发布页')),
            ),
          ],
        ),
      ],
    );
  }
}


/// 「通道自检」的结果弹层：先跑（几秒），再逐条列出来。
///
/// 点了「一键发给开发者」→ 返回 `List<ChannelCheck>`；只是关闭 → 返回 null。
class _SelfCheckSheet extends StatefulWidget {
  const _SelfCheckSheet({required this.settings});

  final AppSettings settings;

  @override
  State<_SelfCheckSheet> createState() => _SelfCheckSheetState();
}

class _SelfCheckSheetState extends State<_SelfCheckSheet> {
  List<ChannelCheck>? _checks;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      final r = await ChannelSelfCheck.run(settings: widget.settings);
      if (mounted) setState(() => _checks = r);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final checks = _checks;
    final bad = checks?.where((c) => !c.ok).length ?? 0;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
            DshMetrics.pagePad, 14, DshMetrics.pagePad, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(context.tr('通道自检'),
                style: TextStyle(color: DshColors.text, fontSize: 15)),
            const SizedBox(height: 4),
            Text(
              context.tr('只发最小的探测请求（免 Key 那条会真发一句话，1 个字）：不写任何文件、不读你的资料、不把结果上传给任何人。'),
              style: TextStyle(
                  color: DshColors.textFaint, fontSize: 11, height: 1.4),
            ),
            const SizedBox(height: 10),
            if (_error != null)
              Text(context.tr('自检本身出错了：{0}', [_error!]),
                  style: TextStyle(color: DshColors.err, fontSize: 12))
            else if (checks == null)
              Row(children: <Widget>[
                const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2)),
                const SizedBox(width: 8),
                Text(context.tr('正在逐个通道试一遍…'),
                    style: TextStyle(color: DshColors.textDim, fontSize: 12)),
              ])
            else if (checks.isEmpty)
              Text(context.tr('没有可自检的通道（先去「模型」里打开一个）。'),
                  style: TextStyle(color: DshColors.textDim, fontSize: 12))
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: checks.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final c = checks[i];
                    final tone = c.ok ? DshColors.accent : DshColors.err;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(children: <Widget>[
                          Icon(
                              c.ok
                                  ? Icons.check_circle_outline
                                  : Icons.error_outline,
                              size: 14,
                              color: tone),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text('${c.title} · ${c.label}',
                                style: TextStyle(
                                    color: tone,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600)),
                          ),
                        ]),
                        Padding(
                          padding: const EdgeInsets.only(left: 20, top: 2),
                          child: Text('${c.detail}\n${c.next}',
                              style: TextStyle(
                                  color: DshColors.textDim,
                                  fontSize: 11,
                                  height: 1.45)),
                        ),
                      ],
                    );
                  },
                ),
              ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: FilledButton.icon(
                    onPressed: checks == null
                        ? null
                        : () => Navigator.of(context).pop(checks),
                    icon: const Icon(Icons.ios_share, size: 16),
                    label: Text(context.tr('一键发给开发者')),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(context.tr('关闭')),
                ),
              ],
            ),
            if (checks != null && checks.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  bad == 0
                      ? context.tr('各通道都是正常的。')
                      : context.tr('有 {0} 条不正常 —— 报告里会带上它们的分类结论。', [bad]),
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 「通道自检」的完整流程（**文件级函数**：`SettingsTab` 与 Zen 通道块都要能调它）。
///
/// ⚠️ 它必须放在类外 —— 放在 `_SettingsTabState` 里的话，Zen 块（另一个 State）
/// 根本看不到它（2026-10-16 实际踩到：`undefined_method` + `unused_element`）。
/// 也因此这里用 `context.mounted` 而不是 `mounted`。
Future<void> _runSelfCheckFlow(BuildContext context, AppSettings settings) async {
    final checks = await showModalBottomSheet<List<ChannelCheck>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: DshColors.surfaceStrong,
      shape: RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(DshMetrics.radius(18))),
      ),
      builder: (ctx) => _SelfCheckSheet(settings: settings),
    );
    if (checks == null || !context.mounted) return;
    for (final c in checks) {
      DiagnosticsLog.add('selfcheck', c.toLogLine());
    }
    final path = await DiagnosticsLog.writeToFile(
      headerLines: <String>[
        '# 本文件由 App 内「通道自检」一键生成（分类结论见 selfcheck 行）',
      ],
      prefix: 'dsh-selfcheck',
    );
    if (!context.mounted) return;
    if (path == null) {
      _snack(context, context.tr('生成报告失败（运行日志还没初始化）。'));
      return;
    }
    await DshHost.shareFile(path,
        subject: context.tr('泡泡猫 DSH 通道自检报告'));
    if (!context.mounted) return;
    _snack(
        context,
        context.tr(
            '自检结果已写进运行日志并生成报告 —— 在分享面板里选一个应用发给开发者即可（报告里没有 Key）。'));
  }
