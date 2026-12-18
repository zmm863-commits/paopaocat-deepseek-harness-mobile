import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../data/configured_models.dart';
import '../../data/edit_box.dart';
import '../../data/media_models.dart';
import '../../data/prompt_expert.dart';
import '../../data/relative_time.dart';
import '../../data/subtitle_frame.dart';
import '../../data/tts.dart';
import '../../i18n/dsh_i18n.dart';
import '../../local/dsh_runtime.dart';
import '../../local/media_service.dart';
import '../../state/app_settings.dart';
import 'ai_role_page.dart';
import 'clip_page.dart';
import 'drawnix_page.dart';
import 'read_pdf_page.dart';
import 'stem_sep_page.dart';
import 'studio_page.dart';
import 'creation_guide_page.dart';
import '../../state/model_store.dart';
import '../../local/local_tts.dart';
import '../../local/model_install.dart';
import '../../data/library_store.dart' show resolveWorkspaceFromFilesDir;
import '../widgets/dsh_panel.dart';
import '../theme/dsh_tokens.dart';
import '../session_start.dart';

part 'media/detail_sheets_part.dart';
part 'media/tabs_part.dart';
part 'media/edit_flow_part.dart';
part 'media/narration_flow_part.dart';


part 'media/media_widgets_part.dart';


/// 「影视」—— 泡泡猫的影视工具在**手机上的形态**。
///
/// ## 和桌面插件的关系（先说清，免得期待错位）
///
/// 桌面那个「泡泡猫的影视工具」是 DSH 的**网页插件**（React，跑在电脑上），手机里
/// 嵌不了；这里是**原生重写**的手机版。生成能力**是同一条管道** ——
/// 仍然是随包的 `make-image.mjs` / `make-video.mjs` + Agnes，
/// 所以手机上生成的图和视频，格式、质量、提示词写法都和电脑上一致，
/// 也自动继承 429 退避重试与多账号 Key 轮换。
///
/// ## 手机习惯（这一版刻意做的取舍）
///
/// * **少打字**：选项用 chips 点选（尺寸/比例/时长），不让你手打参数；
///   再配一个「✨ 写专业点」把一句话扩写成专业提示词 —— 手机上打字才是成本最高的一步。
/// * **别让人猜**：生成中显示**已等多久**，并说清"视频几十秒到几分钟是正常的"；
///   失败显示脚本的**原话**（它写得比"出错了"有用得多）。
/// * **大按钮、可中断**：生成中随时能取消；结果直接就地预览。
/// * **作品不丢**：产物落在 `<filesDir>/media/{image,video}`，"作品"页从新到旧列出来，
///   可预览、分享、用外部应用打开、删除。
/// * **离开 App 不迷路**：选参考图/首帧会跳去相机或相册，走之前打标记，
///   回来仍然停在「影视」这一页（AppShell 的 `pickInFlightWithin` 机制）。
///
/// ## 这一页**有什么、没有什么**（如实说明，别让用户以为是坏了）
///
/// 五个标签：**生图 / 生视频 / 口播 / 短剧**（4 个功能）+ **作品**（库）。
///   * ⚠️ 这 4 个功能与"会话里选了哪个模型"**无关**：生图/生视频走的是
///     「设置 → 图像 / 视频模型」里选中的那条（默认是内置的 Agnes），
///     而**请求形状按厂家换**（用户 2026-10-11 纠正过：「影视这个工具实际是
///     可以使用多个厂家」）—— 界面上的档位也按厂家给（见 [MediaVendors]）。
///     只有「✨ 写专业点」那类**写文本**的动作才会用你选的会话模型
///     （见 `prompt_expert.dart` 的 `_pickModel`）。
///   * **没有单独的「修图」入口**（2026-10-11 用户问起）：Agnes 只有
///     `POST /v1/images/generations` 一个图像接口，"图生图 / 多图合成"就是往
///     `extra_body.image` 塞参考图 —— 也就是**生图页的「参考图」**（最多 4 张）。
///     但它没写"修图"两个字，用户找不到，所以待办里记着加一个明确的「修图（图生图）」入口。
///   * 还没做：桌面的「无限画布（节点编排）」「封面」—— 手机交互要重新设计。
///   * 口播 / 短剧**已可用**（随包 ffmpeg + 手机自带 TTS）。
class MediaPage extends StatefulWidget {
  const MediaPage({
    super.key,
    required this.runtime,
    required this.settings,
    required this.onOpenSettings,
    this.onStartPrompt,
    this.refreshTick = 0,
    this.initialSeg,
    this.models,
  });

  final DshRuntime runtime;
  final AppSettings settings;

  /// 「去设置里配 Key」—— 与首页 `onOpenModelSettings` 同一套做法：
  /// 页面不自己切 Tab，而是把动作交回壳层（壳层才知道最新下标）。
  final VoidCallback onOpenSettings;

  /// **带首句开一个新会话**（交回壳层去做 —— 只有它知道怎么推会话页）。
  ///
  /// 用在哪：「创作台 → 创作 · 小说改游戏」那一页的「开始一个改编会话」按钮。
  /// 创作这条线的执行主体是**会话里的模型**，所以"开始创作"的正确做法就是
  /// 开一个带起始指令的会话，而不是我们自己写一套 UI 去驱动它。
  final void Function(String prompt)? onStartPrompt;

  /// 每次切到本页 +1，用于重扫作品库。
  final int refreshTick;

  /// **会话模型库**（文本模型）。可以为 null（测试里单独 pump 这一页时）——
  /// 那时右上角就不显示「文本模型」那一行，而不是显示一个点了没反应的。
  ///
  /// 用在哪：创作台右上角那个「模型」按钮（用户 2026-10-12 真机反馈第 9 条）。
  final ModelStore? models;

  /// 进来就停在**哪一个模式**（null = 停在"创作台"入口屏）。
  ///
  /// 用在哪：**「作品」入口搬到「资料库」之后**（用户 2026-10-12 真机反馈第 4 条），
  /// 资料库那边点「作品」就是直接推这一页、并让它落在 `5`（作品库）——
  /// 这样作品库这套视图只有一份，不用在两个页面各写一遍。
  final int? initialSeg;

  @override
  State<MediaPage> createState() => _MediaPageState();
}

class _MediaPageState extends State<MediaPage> {
  late final MediaService _media = MediaService(widget.runtime);

  int _seg = 0; // 0 生图 / 1 生视频 / 2 修图 / 3 口播 / 4 短剧 / 5 作品（见 _modes）

  /// 是不是停在「创作台」那一屏（入口屏）。
  ///
  /// 默认 true：**一进来先看到功能入口**，而不是某个功能的长表单
  /// （用户 2026-10-12 提议的「点按钮进详情页」形态）。
  bool _launcher = true;

  // ── 生图 ──────────────────────────────────────────────
  final TextEditingController _imgCtl = TextEditingController();
  String _size = '1K';
  String _imgRatio = '1:1';
  final List<String> _refs = <String>[];
  bool _imgBusy = false;
  Process? _imgProc;
  List<String> _imgLog = <String>[];
  MediaResult? _imgResult;
  DateTime? _imgStarted;
  Timer? _tick;
  int _imgElapsed = 0;

  // ── 生视频 ────────────────────────────────────────────
  final TextEditingController _vidCtl = TextEditingController();
  String _seconds = '5';
  String _vidRatio = '16:9';
  /// 分辨率档位（`720P` / `1080P` / `480P` / `2K`…）。**按厂家换**：
  /// 豆包 Seedance 不发分辨率（界面不显示这一行）、硅基流动按比例换算 image_size。
  String _vidResolution = '720P';
  String? _firstFrame;
  bool _vidBusy = false;
  Process? _vidProc;
  List<String> _vidLog = <String>[];
  MediaResult? _vidResult;
  DateTime? _vidStarted;
  int _vidElapsed = 0;

  // ── 口播 / 短剧（共用一套"合成"状态：同一时刻只会跑一个）──────
  final TextEditingController _talkCtl = TextEditingController();
  String? _talkImage; // 形象图（可选，没选就用纯色底）
  final TextEditingController _dramaCtl = TextEditingController();
  String? _dramaImage; // 统一形象图（每镜都用它，除非开了"每镜生成"）
  bool _dramaPerShot = false; // 每镜用 Agnes 按该行文本生成一张画面
  String _narSize = '9:16'; // 竖屏是短剧/口播的主场景
  /// 配音来源：**默认系统 TTS**（人人可用、免配置）；MiMo / MiniMax 是可选升级。
  ///
  /// 初值从 `widget.settings`（落盘的偏好）取，用户改了立刻落盘 ——
  /// 原来这三项只活在 State 里，离开页面就回默认，用户每次生成都得重挑一遍。
  TtsSource _ttsSource = TtsSource.system;

  /// 当前来源选中的**音色 id**（空串 = 该家默认）。
  ///
  /// ⚠️ 这是个**镜像**：真值在 `widget.settings`（按家分开存，`ttsVoiceFor`）。
  /// 这样切走再切回来，之前挑的音色还在。
  String _ttsVoiceId = '';

  /// 配音语速倍率（1.0 = 原速）。同样镜像 `widget.settings.ttsSpeed`。
  double _ttsSpeed = 1.0;

  /// 从 MiniMax 账号**拉到的**音色表（不落盘：它是供应商侧的、随时会变；
  /// 用户选的音色 id 反而是落盘的，所以重启后下拉里仍能显示"上次那个"）。
  List<TtsVoice> _ttsVoices = const <TtsVoice>[];
  bool _ttsVoiceBusy = false;
  bool _narBusy = false;
  bool _narCancel = false;
  Process? _narProc;
  List<String> _narLog = <String>[];
  MediaResult? _narResult;

  /// 这一次**没有配音**的原因（null = 正常有配音）。
  ///
  /// 2026-10-13（用户要求「A 方案」）：以前配音一失败就**整个中断、什么都拿不到**；
  /// 现在改成"没有配音也把片子做出来"（画面 + 字幕 + 静音），并把原因记在这里，
  /// 结果卡上会**明确写出来**——绝不能让用户拿到一个静音片却以为配音成功了。
  String? _narNoVoiceReason;

  // ── 本机离线配音（B 方案）的界面状态
  //
  // 引擎是常驻的（见 local_tts.dart），但**装模型**这件事要进度、要能取消、
  // 要能失败后重试，所以状态放在页面里。
  late final TtsModelInstaller _ttsInstaller =
      TtsModelInstaller(runtime: widget.runtime);
  bool _ttsInstalling = false;
  double _ttsInstallFrac = 0;
  String _ttsInstallLabel = '';
  String? _ttsInstallError;
  TtsInstallCancel? _ttsInstallCancel;
  bool _localSampleBusy = false;
  DateTime? _narStarted;
  int _narElapsed = 0;

  /// 口播/短剧的画幅（渲染字幕帧与 ffmpeg 合成必须**用同一个尺寸**）。
  (int, int) get _narPixels => switch (_narSize) {
        '16:9' => (1920, 1080),
        '1:1' => (1080, 1080),
        _ => (1080, 1920),
      };

  // ── 修图（本机 ffmpeg 滤镜，不联网、不花额度）────────────
  //
  // 与「生图」的分工必须说清（用户 2026-10-11 两次问到这里）：
  //   * **重画 / 换风格 / 多图合成** → 「生图」+ 参考图（走 Agnes 图生图，要联网）；
  //   * **只动这一小块 / 调色 / 去水印** → 这里（本机 ffmpeg，秒级，不花额度）。
  String? _editSrc;

  /// 源图尺寸（像素）。**读不到就禁用去水印**（框要用像素算，不能瞎猜）。
  int? _editW;
  int? _editH;
  String _editPreset = 'fresh';
  double _editStrength = 60;
  bool _editDelogo = false;

  /// 水印框位置：`br/bl/tr/tl/bottom`（右下/左下/右上/左上/底条）。
  ///
  /// 它给的是"常见位置"的**起点**；用户可以在预览图上**直接拖框**微调（见 [_editDx]）。
  String _editPos = 'br';

  /// 用户拖出来的偏移（像素，正 = 往右下）。点位置 chip 时清零（那是重新选起点）。
  double _editDx = 0;
  double _editDy = 0;
  double _editBoxW = 18; // 占画面宽度 %
  double _editBoxH = 8; // 占画面高度 %

  /// **自由框选**的左上角（占画面 %）。null = 还没自由框过，走 [_editPos] 那套起点。
  ///
  /// 用户 2026-10-12：「去水印功能，只能选择固定位置，我记得以前说过把这个去水印
  /// 改成擦除，用户可以选择照片任意位置进行擦除」—— 之前只有"起点 + 拖动偏移"，
  /// 尺寸还得靠两根滑杆。现在在图上**直接按住拖就能框出一块**（任意位置、任意大小），
  /// 框的四角还能拖着重调。
  double? _boxXp;
  double? _boxYp;

  /// 正在图上拖框（`'move'` = 拖框本身 / `'draw'` = 拉出新框 / null = 没在拖）。
  String? _editDrag;

  /// 拉新框时的起点（图像像素坐标）。
  Offset? _editDragStart;
  bool _editBusy = false;
  Process? _editProc;
  List<String> _editLog = <String>[];
  MediaResult? _editResult;
  DateTime? _editStarted;
  int _editElapsed = 0;
  Timer? _editTick;

  // ── 用的图像 / 视频模型（「设置 → 图像 / 视频模型」里选，见 data/media_models.dart）
  //
  // 为什么要从盘上读、而不是写死 Agnes：用户 2026-10-11 的要求是"设置好之后在
  // 影视工具里能选"。写死的话他就没法换 —— 而这件事对"以后 Agnes 收费/下架"很关键。
  MediaModelConfig _mediaCfg = const MediaModelConfig();
  MediaModelSpec? _imageModel;
  MediaModelSpec? _videoModel;

  /// 当前选中的**厂家 id**（界面按它决定"显示哪些档位"）。
  ///
  /// 用户 2026-10-11 纠正过：「影视这个工具实际是可以使用多个厂家」——
  /// 所以档位不能写死，得跟着厂家走（见 [MediaVendors]）。
  String get _imageProvider =>
      (_imageModel?.provider ?? MediaModels.builtinProvider).trim();
  String get _videoProvider =>
      (_videoModel?.provider ?? MediaModels.builtinProvider).trim();

  /// 换厂家后自动回落时**被改掉的值**（界面在小字里如实说一句，绝不静默）。
  List<String> _imgFallback = const <String>[];
  List<String> _vidFallback = const <String>[];

  void _loadMediaModels() {
    final cfg = MediaModels.read(widget.runtime.filesDir);
    setState(() {
      _mediaCfg = cfg;
      _imageModel = MediaModels.selected(cfg, 'image');
      _videoModel = MediaModels.selected(cfg, 'video');
      _syncVendorOptions();
    });
  }

  /// 把"当前选中的档位"拉回**这家支持的集合**。
  ///
  /// 为什么必须做：用户可能先在 Agnes 下选好 `2K`，然后换成一家只认
  /// `1024x1024` 的厂家 —— 不回落就是把 Agnes 的档位发给别家，**必然失败**。
  /// 回落**不静默**：改了哪些值记进 [_imgFallback] / [_vidFallback]，界面上说一句。
  ///
  /// 这家**没有**某一档（万相没有比例、硅基流动没有时长）时把值清空 ——
  /// service 那边对空值是"不发这个参数"，而不是塞一个空串给上游。
  void _syncVendorOptions() {
    final io = MediaVendors.imageOptions(_imageProvider);
    final vo = MediaVendors.videoOptions(_videoProvider);

    final img = <String>[];
    if (io.sizes.isEmpty) {
      _size = '';
    } else if (!io.sizes.contains(_size)) {
      _size = io.sizes.first;
      img.add(_size);
    }
    if (io.ratios.isEmpty) {
      _imgRatio = '';
    } else if (!io.ratios.contains(_imgRatio)) {
      _imgRatio = io.ratios.first;
      img.add(_imgRatio);
    }
    _imgFallback = img;

    if (vo == null) {
      _vidFallback = const <String>[];
      return;
    }
    final vid = <String>[];
    if (vo.resolutions.isEmpty) {
      _vidResolution = '';
    } else if (!vo.resolutions.contains(_vidResolution)) {
      _vidResolution = vo.resolutions.first;
      vid.add(_vidResolution);
    }
    if (vo.ratios.isEmpty) {
      _vidRatio = '';
    } else if (!vo.ratios.contains(_vidRatio)) {
      _vidRatio = vo.ratios.first;
      vid.add(_vidRatio);
    }
    final secs = MediaVendors.secondsChoices(_videoProvider);
    if (secs.isEmpty) {
      _seconds = '';
    } else if (!secs.contains(_seconds)) {
      _seconds = '${vo.seconds?.def ?? 5}';
      vid.add(_seconds);
    }
    _vidFallback = vid;
  }

  // ── 作品 ──────────────────────────────────────────────
  List<MediaItem> _items = const <MediaItem>[];
  bool _loading = true;
  /// 作品数到上限被截断（界面要如实说，不能假装只有这些）。
  bool _truncated = false;

  @override
  void initState() {
    super.initState();
    // 直接落到指定模式（资料库点「作品」进来）：那时不显示入口屏。
    if (widget.initialSeg != null) {
      _seg = widget.initialSeg!;
      _launcher = false;
    }
    _loadTtsPrefs();
    _reloadItems();
    _loadMediaModels();
  }

  /// 把落盘的配音偏好读进（并建立与 `AppSettings` 的镜像关系）。
  ///
  /// 为什么要镜像而不是每次直读 `widget.settings`：几个 getter 要配合
  /// `_ttsSourceId`（来源）才能确定"这一家选的音色"，而来源本身也在设置里 ——
  /// 镜像一次比每处都写一遍解码逻辑清楚。设置变了只可能由本页发起，
  /// 所以不需要监听。
  void _loadTtsPrefs() {
    final s = widget.settings;
    _ttsSource = TtsSource.values.firstWhere(
      (v) => v.name == s.ttsSourceId,
      orElse: () => TtsSource.system,
    );
    _ttsVoiceId = s.ttsVoiceFor(_ttsSource.name);
    _ttsSpeed = s.ttsSpeed;
  }

  /// 切换配音来源：记忆镜像 + 落盘 + 读回**这一家**上次选的音色。
  Future<void> _pickTtsSource(TtsSource v) async {
    setState(() {
      _ttsSource = v;
      _ttsVoiceId = widget.settings.ttsVoiceFor(v.name);
    });
    await widget.settings.setTtsSource(v.name);
  }

  Future<void> _pickTtsVoice(String id) async {
    setState(() => _ttsVoiceId = id);
    await widget.settings.setTtsVoice(_ttsSource.name, id);
  }

  Future<void> _pickTtsSpeed(double v) async {
    setState(() => _ttsSpeed = v);
    await widget.settings.setTtsSpeed(v);
  }

  /// 拉取 MiniMax 账号里的音色列表（官方 `POST /v1/get_voice`）。
  ///
  /// **不编音色**：MiniMax 的音色随账号变，官方 CLI 也是现拉的，
  /// 所以这里拉不到就如实说，绝不塞一份"猜的清单"进去。
  Future<void> _fetchTtsVoices() async {
    setState(() => _ttsVoiceBusy = true);
    final r = await fetchMinimaxVoices();
    if (!mounted) return;
    setState(() {
      _ttsVoiceBusy = false;
      if (r.voices.isNotEmpty) _ttsVoices = r.voices;
    });
    if (r.error != null) {
      _toast(r.error!, long: true);
    } else {
      _toast(context.tr('拉到 {0} 个音色。', <Object?>['${r.voices.length}']));
    }
  }

  /// 当前来源下**可选**的音色列表。
  ///
  /// 兜底逻辑（重要）：用户上次选的音色 id **不在**当前列表里（比如
  /// MiniMax 刚重启、列表还没拉），也要能显示出来 —— 否则下拉会变成空白，
  /// 用户以为"我选的被吃了"。所以把镜像值补成一个条目。
  List<TtsVoice> get _voiceChoices {
    final base = _ttsSource == TtsSource.mimo
        ? kMimoVoices
        : <TtsVoice>[kMinimaxDefaultVoice, ..._ttsVoices];
    if (_ttsVoiceId.isEmpty || base.any((v) => v.id == _ttsVoiceId)) return base;
    return <TtsVoice>[TtsVoice(_ttsVoiceId, _ttsVoiceId), ...base];
  }

  /// 音色下拉（**受控**：显示的那个值永远来自 `_ttsVoiceId`）。
  ///
  /// ⚠️ 这里刻意**不用 `DropdownButtonFormField`**：它的 `initialValue` 只是初值，
  /// 之后由 **FormField 自己的内部状态**记住选中项 —— 于是"切到另一家"时
  /// （`_ttsVoiceId` 被换成那一家上次选的音色）下拉里**还显示上一家的音色**，
  /// 而用户以为换过来了（界面与真实状态不一致，正是本项目最忌讳的那类坏法）。
  /// `DropdownButton` 的 `value:` 是受控的，不存在这个坑。
  Widget _voicePicker() {
    final choices = _voiceChoices;
    final current = _ttsVoiceId.isEmpty ? choices.first.id : _ttsVoiceId;
    return Row(children: <Widget>[
      Expanded(
        child: InputDecorator(
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            border: const OutlineInputBorder(),
            labelText: context.tr('音色'),
            labelStyle: TextStyle(color: DshColors.textDim, fontSize: 12),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: current,
              isExpanded: true,
              isDense: true,
              style: TextStyle(color: DshColors.text, fontSize: 12.5),
              items: <DropdownMenuItem<String>>[
                for (final v in choices)
                  DropdownMenuItem<String>(
                    value: v.id,
                    child: Text(
                      v.hint.isEmpty
                          ? context.tr(v.label)
                          : '${context.tr(v.label)} · ${context.tr(v.hint)}',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
              ],
              onChanged: _narBusy ? null : (v) => _pickTtsVoice(v ?? ''),
            ),
          ),
        ),
      ),
      if (_ttsSource == TtsSource.minimax) ...<Widget>[
        const SizedBox(width: 8),
        TextButton(
          onPressed: (_narBusy || _ttsVoiceBusy) ? null : _fetchTtsVoices,
          child: Text(
            _ttsVoiceBusy ? context.tr('拉取中…') : context.tr('拉取音色'),
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ],
    ]);
  }

  Widget _speedPicker() {
    // MiMo 没有数值语速参数，只有"用自然语言说"（官方文档），所以这一档
    // 用**三档按钮**而不是滑杆 —— 滑到 1.07 倍对 MiMo 毫无意义，会误导人。
    if (_ttsSource == TtsSource.mimo) {
      return Wrap(spacing: 8, runSpacing: 6, children: <Widget>[
        for (final p in kSpeedPresets)
          ChoiceChip(
            label: Text(context.tr(p.label), style: const TextStyle(fontSize: 12.5)),
            selected: (_ttsSpeed - p.speed).abs() < 0.001,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            onSelected: _narBusy ? null : (_) => _pickTtsSpeed(p.speed),
          ),
      ]);
    }
    // MiniMax / 系统：真有一个倍率参数，给连续滑杆（0.5~2.0）。
    return Row(children: <Widget>[
      Text(context.tr('语速'),
          style: TextStyle(color: DshColors.textDim, fontSize: 11.5)),
      Expanded(
        child: Slider(
          value: _ttsSpeed.clamp(0.5, 2.0),
          min: 0.5,
          max: 2.0,
          divisions: 15,
          label: '${_ttsSpeed.toStringAsFixed(2)}×',
          onChanged: _narBusy ? null : (v) => _pickTtsSpeed(v),
        ),
      ),
      Text('${_ttsSpeed.toStringAsFixed(2)}×',
          style: TextStyle(color: DshColors.textFaint, fontSize: 11.5)),
    ]);
  }

  @override
  void didUpdateWidget(covariant MediaPage old) {
    super.didUpdateWidget(old);
    if (old.refreshTick != widget.refreshTick) {
      // 也从设置页回来时重读「图像 / 视频模型」——用户可能在那边刚换过。
      _reloadItems();
      _loadMediaModels();
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    _editTick?.cancel();
    // 页面没了就别让 node 继续跑着（否则用户看不到任何进度，白占流量和电量）。
    _imgProc?.kill();
    _vidProc?.kill();
    _editProc?.kill();
    _imgCtl.dispose();
    _vidCtl.dispose();
    _talkCtl.dispose();
    _dramaCtl.dispose();
    _narProc?.kill();
    super.dispose();
  }

  void _reloadItems() {
    final list = _media.listItems();
    final cut = _media.listItemsTruncated;
    if (!mounted) return;
    setState(() {
      _items = list;
      _truncated = cut;
      _loading = false;
    });
  }

  void _toast(String msg, {bool long = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        duration: Duration(seconds: long ? 8 : 4),
      ));
  }

  /// 计时器：只让"已等多久"走动（不用 StreamBuilder，省得整页重建）。
  void _startTick(bool isImage) {
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        if (isImage) {
          _imgElapsed = DateTime.now().difference(_imgStarted!).inSeconds;
        } else {
          _vidElapsed = DateTime.now().difference(_vidStarted!).inSeconds;
        }
      });
    });
  }

  String _hms(int sec) {
    if (sec < 60) return '$sec 秒';
    final m = sec ~/ 60;
    final s = sec % 60;
    return s == 0 ? '$m 分' : '$m 分 $s 秒';
  }

  // ─────────────────────────────────────────────────── 修图

  /// 修图的计时器（同一个理由：只让"已等多久"走动）。
  void _startEditTick() {
    _editTick?.cancel();
    _editTick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _editStarted == null) return;
      setState(() =>
          _editElapsed = DateTime.now().difference(_editStarted!).inSeconds);
    });
  }

  /// 读源图尺寸（用 Flutter 自己的解码器，不依赖 ffprobe；读不出就如实留空）。
  ///
  /// 为什么要它：去水印框是**像素**坐标（`delogo` 只认像素）。没有尺寸就只能瞎猜位置，
  /// 那比"这一项先不给用"糟得多 —— 所以读不出时界面上直接禁用去水印并说明原因。
  Future<void> _loadEditDims(String path) async {
    int? w;
    int? h;
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      w = frame.image.width;
      h = frame.image.height;
      frame.image.dispose();
      codec.dispose();
    } catch (e) {
      debugPrint('[dsh-media] 读源图尺寸失败：$e');
    }
    if (!mounted) return;
    setState(() {
      _editW = w;
      _editH = h;
    });
  }

  /// 去水印框（**像素**坐标）。
  ///
  /// ⚠️ 算法只有一份（`data/edit_box.dart` 的 `computeDelogoBox`），这里只做
  /// "读不出尺寸就返回 null"这一层判断 —— 保证**预览里画的框**与
  /// **传给脚本的框**（`edit-image.mjs --delogo`）是同一个数。
  ({int x, int y, int w, int h})? _editBox() {
    final srcW = _editW;
    final srcH = _editH;
    if (srcW == null || srcH == null) return null;
    // 自由框过 → 用那一块（任意位置、任意大小）；否则用"起点 + 偏移"那套。
    if (_boxXp != null && _boxYp != null) {
      return boxFromRect(
        imgW: srcW,
        imgH: srcH,
        xPct: _boxXp!,
        yPct: _boxYp!,
        wPct: _editBoxW,
        hPct: _editBoxH,
      );
    }
    return computeDelogoBox(
      imgW: srcW,
      imgH: srcH,
      pos: _editPos,
      widthPct: _editBoxW,
      heightPct: _editBoxH,
      dx: _editDx,
      dy: _editDy,
    );
  }

  /// 把像素框写回**自由框选**状态（拖动/缩放/拉新框都走这里）。
  ///
  /// 只写百分比、不存像素 —— 因为原图尺寸在极端情况下可能被重新读到（换图），
  /// 存百分比才能跟着新尺寸走。
  void _setBoxPx({required int x, required int y, required int w, required int h}) {
    final w0 = _editW;
    final h0 = _editH;
    if (w0 == null || h0 == null || w0 <= 0 || h0 <= 0) return;
    setState(() {
      _boxXp = x / w0 * 100;
      _boxYp = y / h0 * 100;
      _editBoxW = w / w0 * 100;
      _editBoxH = h / h0 * 100;
    });
  }

  /// 选一张要修的图（相册 / 相机）。
  Future<void> _pickEditSource() async {
    // ⚠️ `from: 'media'` + **finally 里清标记** —— 这两件事缺一不可。
    //    用户 2026-10-12 报「退出去选其他服务有的时候会跳转到本地会话这个页面」：
    //    影视页这三处取图**只置位、从不清除**（本地对话那处有 finally，这三处漏了），
    //    于是标记在盘上留 3 分钟 → 期间任何一次重建/调度变动都会把「本地对话」推上来。
    await widget.settings.setPickInFlight(true, from: 'media');
    try {
      final path = await DshHost.pickAttachment('media');
      if (path == null || !mounted) return;
      const ok = <String>['.jpg', '.jpeg', '.png', '.webp', '.bmp'];
      if (!ok.any(path.toLowerCase().endsWith)) {
        _toast(context.tr('只能选图片（修图要一张图）。'));
        return;
      }
      setState(() => _editSrc = path);
      await _loadEditDims(path);
    } catch (e) {
      if (mounted) _toast(context.tr('选图失败：{0}', <Object?>['$e']));
    } finally {
      // 不管选到、取消还是报错，回来就要清 —— 否则下次启动会平白多推一页。
      await widget.settings.setPickInFlight(false);
    }
  }

  /// 从「作品」里挑一张来修（刚生成的图往往就是接着想处理的那张）。
  Future<void> _pickEditFromGallery() async {
    final images = _items.where((i) => i.kind == MediaKind.image).toList();
    if (images.isEmpty) {
      _toast(context.tr('「作品」里还没有图片 —— 先生成一张，或用上面的按钮选一张。'));
      return;
    }
    final picked = await showModalBottomSheet<MediaItem>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(context.tr('从「作品」里选一张'),
                  style: TextStyle(
                      color: DshColors.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w600)),
            ),
            for (final item in images.take(60))
              ListTile(
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(DshMetrics.radius(6)),
                  child: Image.file(File(item.path),
                      width: 44, height: 44, fit: BoxFit.cover),
                ),
                title: Text(item.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: DshColors.text, fontSize: 12.5)),
                subtitle: Text(
                  '${item.sizeLabel} · ${relativeTimeLabel(item.modified)}',
                  style: TextStyle(color: DshColors.textFaint, fontSize: 11),
                ),
                onTap: () => Navigator.of(ctx).pop(item),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    setState(() => _editSrc = picked.path);
    await _loadEditDims(picked.path);
  }

  Future<void> _runEdit() async {
    final src = _editSrc;
    if (src == null) {
      _toast(context.tr('先选一张要修的图。'));
      return;
    }
    final box = _editDelogo ? _editBox() : null;
    if (_editDelogo && box == null) {
      _toast(
          context.tr('读不出这张图的尺寸，去水印用不了（怕把框盖错地方）—— 可以只做美化。'),
          long: true);
      return;
    }
    setState(() {
      _editBusy = true;
      _editResult = null;
      _editLog = <String>[];
      _editStarted = DateTime.now();
      _editElapsed = 0;
    });
    _startEditTick();
    final r = await _media.editImage(
      source: src,
      preset: _editPreset,
      strength: _editStrength.round(),
      delogo: box == null ? null : '${box.x}:${box.y}:${box.w}:${box.h}',
      onLog: (line) {
        if (!mounted) return;
        setState(() {
          _editLog = <String>[..._editLog, line].length > 40
              ? <String>[..._editLog, line].sublist(_editLog.length + 1 - 40)
              : <String>[..._editLog, line];
        });
      },
      onProcess: (p) => _editProc = p,
    );
    _editTick?.cancel();
    _editProc = null;
    if (!mounted) return;
    setState(() {
      _editBusy = false;
      _editResult = r;
    });
    if (r.ok) {
      _reloadItems();
      _toast(context.tr('修好了，已放进「作品」。'));
    }
  }

  void _cancelEdit() {
    _editProc?.kill();
    _toast(context.tr('已取消。'));
  }

  /// 创作台入口屏列出来的模式。**下标即 [_seg] 的取值**。
  ///
  /// ⚠️ 2026-10-12（真机反馈第 4 条）：**「作品」从这张表里去掉了** ——
  ///    用户的说法是「作品改到资料库就可以了，因为可以看到资料库」。
  ///    所以现在入口屏只列 0–4；`_seg == 5`（作品库）仍然存在，但由
  ///    **资料库**那边点「作品」直接推进来（见 [MediaPage.initialSeg]）。
  ///
  /// ⚠️ 标签**不放在这张表里**，而是由 [_modeLabel] 里的字面量 `tr('…')` 给出 ——
  /// i18n 扫描器只认源码里的字面量，写在数据表里它就看不见（等于永远不翻译）。
  static const List<({int value, IconData icon})> _modes =
      <({int value, IconData icon})>[
    (value: 0, icon: Icons.image_outlined),
    (value: 1, icon: Icons.movie_outlined),
    (value: 2, icon: Icons.auto_fix_high_outlined),
    (value: 3, icon: Icons.record_voice_over_outlined),
    (value: 4, icon: Icons.theaters_outlined),
  ];

  static String _modeLabel(BuildContext context, int value) => switch (value) {
        0 => context.tr('生图'),
        1 => context.tr('生视频'),
        2 => context.tr('修图'),
        3 => context.tr('口播'),
        4 => context.tr('短剧'),
        _ => context.tr('作品'),
      };

  // ─────────────────────────────────────────── 生图 / 生视频

  Future<void> _runImage() async {
    final prompt = _imgCtl.text.trim();
    if (prompt.isEmpty) {
      _toast(context.tr('先写一句你想要的画面。'));
      return;
    }
    setState(() {
      _imgBusy = true;
      _imgCancelled = false;
      _imgResult = null;
      _imgLog = <String>[];
      _imgStarted = DateTime.now();
      _imgElapsed = 0;
    });
    _startTick(true);
    // ⚠️ 只发**这家支持的**东西：MiniMax 不吃参考图，万相没有比例参数
    //    （`_syncVendorOptions` 已经把不支持的值清空了，这里再挡一道）。
    final io = MediaVendors.imageOptions(_imageProvider);
    var r = await _media.generateImage(
      prompt: prompt,
      size: _size,
      ratio: _imgRatio.isEmpty ? null : _imgRatio,
      refs: io.refs ? List<String>.from(_refs) : const <String>[],
      model: _imageModel,
      onLog: (line) {
        if (!mounted) return;
        setState(() {
          // 只留最后 40 行：这是给用户看的进度，不是日志文件。
          _imgLog = <String>[..._imgLog, line].length > 40
              ? <String>[..._imgLog, line].sublist(_imgLog.length + 1 - 40)
              : <String>[..._imgLog, line];
        });
      },
      onProcess: (p) => _imgProc = p,
    );
    _tick?.cancel();
    _imgProc = null;
    if (!mounted) return;
    setState(() {
      _imgBusy = false;
      if (_imgCancelled) {
        _imgCancelled = false;
        r = r.copyWith(cancelled: true);
      }
      _imgResult = r;
    });
    if (r.ok) {
      _reloadItems();
      _toast(context.tr('生成好了，已放进「作品」。'));
    }
  }

  Future<void> _runVideo() async {
    final prompt = _vidCtl.text.trim();
    if (prompt.isEmpty) {
      _toast(context.tr('先写一句你想要的画面。'));
      return;
    }
    setState(() {
      _vidBusy = true;
      _vidCancelled = false;
      _vidResult = null;
      _vidLog = <String>[];
      _vidStarted = DateTime.now();
      _vidElapsed = 0;
    });
    _startTick(false);
    // 这家不吃首帧图（万相只有文生视频）时**不传** —— 传了也只会被上游忽略，
    // 反而让用户以为"我选了首帧却没用上"。值本身留着，换回支持的那家还在。
    final vo = MediaVendors.videoOptions(_videoProvider);
    var r = await _media.generateVideo(
      prompt: prompt,
      seconds: _seconds,
      ratio: _vidRatio,
      resolution: _vidResolution,
      firstFrame: (vo?.firstFrame ?? false) ? _firstFrame : null,
      model: _videoModel,
      onLog: (line) {
        if (!mounted) return;
        setState(() {
          _vidLog = <String>[..._vidLog, line].length > 40
              ? <String>[..._vidLog, line].sublist(_vidLog.length + 1 - 40)
              : <String>[..._vidLog, line];
        });
      },
      onProcess: (p) => _vidProc = p,
    );
    _tick?.cancel();
    _vidProc = null;
    if (!mounted) return;
    setState(() {
      _vidBusy = false;
      if (_vidCancelled) {
        _vidCancelled = false;
        r = r.copyWith(cancelled: true);
      }
      _vidResult = r;
    });
    if (r.ok) {
      _reloadItems();
      _toast(context.tr('生成好了，已放进「作品」。'));
    }
  }

  /// 用户点过「取消」（0.90）：进程被 kill 后服务层照常回一个失败结果，
  /// 但那不是失败 —— 结果回来时据此把 `cancelled` 标上，界面才不会
  /// 在「已取消。」之后又弹一张「没成功」（`MediaResult.cancelled`
  /// 原来是个**死字段**，全仓没人给它传 true，0.90 测试批次抓到）。
  bool _imgCancelled = false;
  bool _vidCancelled = false;

  void _cancel(bool isImage) {
    if (isImage) {
      _imgCancelled = true;
    } else {
      _vidCancelled = true;
    }
    (isImage ? _imgProc : _vidProc)?.kill();
    _toast(context.tr('已取消。'));
  }

  /// 选图（参考图 / 首帧）。走 App 现成的原生通道，拿回真实绝对路径。
  Future<void> _pick({required bool forRef}) async {
    await widget.settings.setPickInFlight(true, from: 'media');
    try {
      final path = await DshHost.pickAttachment('media');
      if (path == null || !mounted) return;
      final lower = path.toLowerCase();
      const ok = <String>['.jpg', '.jpeg', '.png', '.webp', '.bmp'];
      if (!ok.any(lower.endsWith)) {
        _toast(context.tr('只能选图片（参考图/首帧要图片）。'));
        return;
      }
      setState(() {
        if (forRef) {
          if (_refs.length >= 4) {
            _toast(context.tr('参考图最多 4 张。'));
            return;
          }
          _refs.add(path);
        } else {
          _firstFrame = path;
        }
      });
    } catch (e) {
      if (mounted) _toast(context.tr('选图失败：{0}', <Object?>['$e']));
    } finally {
      // ⚠️ 必须清：影视页这几处以前**只置位不清除**，标记会留 3 分钟，
      //    期间 App 一重建就被推去「本地对话」（用户 2026-10-12 报的那条）。
      await widget.settings.setPickInFlight(false);
    }
  }

  /// 「✨ 写专业点」：把一句话扩写成专业提示词，**直接填进输入框**。
  Future<void> _expand({required bool isImage}) async {
    final ctl = isImage ? _imgCtl : _vidCtl;
    final input = ctl.text.trim();
    if (input.isEmpty) {
      _toast(context.tr('先写一句大概的想法，我再帮你写专业。'));
      return;
    }
    // 生图页给出图类专家，生视频页给视频类 —— 别让用户在 6 个里翻。
    final experts = isImage
        ? kPromptExperts
            .where((e) => <String>['t2i', 'i2i', 'sheet'].contains(e.key))
            .toList()
        : kPromptExperts
            .where((e) => <String>['t2v', 'drama', 'anchor'].contains(e.key))
            .toList();
    final picked = await showModalBottomSheet<PromptExpert>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(children: <Widget>[
                Text(context.tr('让谁帮你写？'),
                    style: TextStyle(
                        color: DshColors.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600)),
              ]),
            ),
            for (final e in experts)
              ListTile(
                leading: Text(e.icon, style: const TextStyle(fontSize: 20)),
                // 走 tr()：专家的名字/例子是**数据**（在 prompt_expert.dart 的表里），
                // 而 i18n 扫描器只认源码字面量 —— 所以那边有一小段"锚点"保证这些
                // 字面量能被扫到、被翻译（否则切外语时这里还是中文）。
                title: Text(context.tr(e.name)),
                subtitle: Text(context.tr(e.hint),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: DshColors.textFaint, fontSize: 11)),
                onTap: () => Navigator.of(ctx).pop(e),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    _toast(context.tr('正在让「{0}」写…', <Object?>[picked.name]));
    final cfg = ConfiguredModels.readConfig(widget.runtime.filesDir);
    final r = await expandPrompt(expert: picked, input: input, cfg: cfg);
    if (!mounted) return;
    if (!r.ok) {
      _toast(r.error ?? context.tr('扩写失败。'), long: true);
      return;
    }
    ctl.text = r.text!;
    _toast(context.tr('写好了，可以直接改或直接生成。'));
  }

  // ─────────────────────────────────────────── 作品库

  Future<void> _shareItem(MediaItem item) async {
    try {
      final r = await DshHost.shareFile(item.path);
      // 每一种结局都留一行：SnackBar 一关掉就没证据了，而"分享不出去"这类
      // 问题只能靠报告里的这几行定位（理由同 lib/ui/pages/library_page.dart 的 _share）。
      debugPrint('[dsh-media-ui] 分享 ${item.path} -> $r');
      if (r != 'ok' && mounted) {
        _toast(context.tr('分享没成功：{0}', <Object?>[r]));
      }
    } catch (e) {
      debugPrint('[dsh-media-ui] 分享失败 ${item.path}：$e');
      if (mounted) _toast(context.tr('分享失败：{0}', <Object?>['$e']));
    }
  }

  Future<void> _openItem(MediaItem item) async {
    try {
      final r = await DshHost.openFile(item.path);
      debugPrint('[dsh-media-ui] 外部打开 ${item.path} -> $r');
      if (r != 'ok' && mounted) {
        _toast(context.tr('打开没成功：{0}', <Object?>[r]));
      }
    } catch (e) {
      debugPrint('[dsh-media-ui] 外部打开失败 ${item.path}：$e');
      if (mounted) _toast(context.tr('打开失败：{0}', <Object?>['$e']));
    }
  }

  Future<void> _deleteItem(MediaItem item) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.tr('删除这个作品？')),
        content: Text(context.tr('文件会真的从手机里删掉，不能恢复。')),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(context.tr('取消'))),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(context.tr('删除')),
          ),
        ],
      ),
    );
    if (yes != true) return;
    // 弹窗是 async gap：回来先确认页面还在（`_toast` 内部虽然也守了，
    // 但 lint 看不到那一层，而且这里还要用 context 取文案）。
    if (!mounted) return;
    try {
      File(item.path).deleteSync();
      _reloadItems();
      _toast(context.tr('已删除。'));
    } catch (e) {
      _toast(context.tr('删不掉：{0}', <Object?>['$e']));
    }
  }

  /// 全屏预览：图片可缩放；视频这里只给信息 + 动作（App 里没有内置播放器，
  /// 与其塞一个半成品，不如老实引导到系统播放器）。
  void _preview(MediaItem item) {
    if (item.kind == MediaKind.image) {
      showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          backgroundColor: Colors.black,
          insetPadding: const EdgeInsets.all(8),
          child: Stack(children: <Widget>[
            InteractiveViewer(
              minScale: 0.5,
              maxScale: 5,
              child: Image.file(File(item.path), fit: BoxFit.contain),
            ),
            Positioned(
              right: 4,
              top: 4,
              child: IconButton(
                icon: const Icon(Icons.close, color: Colors.white),
                onPressed: () => Navigator.of(ctx).pop(),
              ),
            ),
          ]),
        ),
      );
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
          ListTile(
            leading: const Icon(Icons.movie_outlined),
            title: Text(item.fileName),
            subtitle: Text('${item.sizeLabel} · ${item.timeLabel}'),
          ),
          ListTile(
            leading: const Icon(Icons.play_circle_outline),
            title: Text(context.tr('用手机上的播放器打开')),
            onTap: () {
              Navigator.of(ctx).pop();
              unawaited(_openItem(item));
            },
          ),
          ListTile(
            leading: const Icon(Icons.ios_share),
            title: Text(context.tr('分享 / 发送给别人')),
            onTap: () {
              Navigator.of(ctx).pop();
              unawaited(_shareItem(item));
            },
          ),
        ]),
      ),
    );
  }

  // ─────────────────────────────────────────── 构建

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: DshColors.bg,
      appBar: AppBar(
        // 2026-10-12（用户提议）：底部那一项从「影视」改名「**创作台**」。
        // 理由：这一页早就不止影视了（生图/修图/口播/短剧/作品都在这儿），
        // 叫「影视」名不副实，而"创作台"既能容纳现有的、也能容纳以后加的功能。
        title: Text(_launcher
            ? context.tr('创作台')
            : context.tr('创作台 · {0}', [_modeLabel(context, _seg)])),
        // 进到某个功能里时，左上角给「回创作台」（这是"入口/详情分离"的关键：
        // 用户永远有一条明确的路退回那一屏按钮）。
        leading: _launcher
            ? null
            : IconButton(
                tooltip: context.tr('回创作台'),
                icon: const Icon(Icons.arrow_back),
                onPressed: () => setState(() => _launcher = true),
              ),
        actions: <Widget>[
          // 原来是"小钥匙"（点了跳去设置配 Key）。用户 2026-10-12 真机反馈第 9 条
          // 要求把它换成**三个模型的选择**：「文本模型 / 图形模型 / 视频模型，
          // 都是读取设置里边的模型，但是创作台会应用这些模型」。
          // 所以这个按钮现在读写的**就是设置里那两份数据**，不另开一份配置。
          IconButton(
            tooltip: context.tr('这次用哪三个模型'),
            icon: const Icon(Icons.tune),
            onPressed: () => _showModelSheet(),
          ),
          // 「去设置配 Key」没丢：并进右侧那张菜单里（见 [_showModelSheet]），
          // 因为"模型选好了但没有 Key"正是最需要一键跳过去的时候。
        ],
      ),
      body: _launcher
          ? _launcherView()
          : Column(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                  child: Row(
                    children: <Widget>[
                      Icon(_modeIcon(_seg), size: 16, color: DshColors.accent),
                      const SizedBox(width: 6),
                      Text(_modeLabel(context, _seg),
                          style: TextStyle(
                              color: DshColors.textDim,
                              fontSize: 12,
                              fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: switch (_seg) {
                    0 => _imageTab(),
                    1 => _videoTab(),
                    2 => _editTab(),
                    3 => _talkTab(),
                    4 => _dramaTab(),
                    _ => _galleryTab(),
                  },
                ),
              ],
            ),
    );
  }

  IconData _modeIcon(int value) => switch (value) {
        0 => Icons.image_outlined,
        1 => Icons.movie_outlined,
        2 => Icons.auto_fix_high_outlined,
        3 => Icons.record_voice_over_outlined,
        4 => Icons.theaters_outlined,
        _ => Icons.grid_view_outlined,
      };

  /// 「创作台」这一屏：**功能入口列表**。
  ///
  /// 为什么要有这一屏（用户 2026-10-12 提议）：原来 6 个模式挤在同一个长表单顶上，
  /// 一进来就是一整页输入框与选项，**用户得先滚一遍才知道这儿有哪几个功能**。
  /// 现在第一眼是一屏按钮（每个都带一句"这功能干什么"），点进去才是那个功能，
  /// 而且**每个功能页只做一件事**（不再顶着 6 个 chip）。
  ///
  /// 用整行卡片而不是网格：窄屏（`narrow_layout_test` 覆盖的那些机型）上
  /// 两列网格会把标题挤成两行、还容易溢出；整行卡片横向永远不溢出。
  Widget _launcherView() {
    // ⚠️ 用户 2026-10-16：「创作台那里项目太多，是不是也分类，用下拉菜单」。
    //    之前这里有 **10 个入口平铺**（5 个生成模式 + 剪辑 / APP界面设计台 / 画图表 /
    //    小说改游戏 / AI 角色），一屏放不下也不好找。现在按**"你要做的事"**分成 4 组，
    //    组用 `DshGroupSection`（就是设置页那套折叠分组：点标题展开/收起），
    //    **默认全部收起** —— 先让用户看见"有哪几类"，要找什么再展开哪一类。
    //
    //    分组口径（按用途，不按实现）：
    //      · 生成图像与视频 = 产出一张图/一段视频（含修图）；
    //      · 口播与短剧     = 带声音/带剧情的整活；
    //      · 工具           = 处理已有素材、或画东西；
    //      · 创作           = 一条完整的创作流程。
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 20),
      children: <Widget>[
        Text(
          context.tr('选一个功能开始。做完点左上角就能回到这里。'),
          style:
              TextStyle(color: DshColors.textFaint, fontSize: 11.5, height: 1.5),
        ),
        const SizedBox(height: 10),
        DshGroupSection(
          title: context.tr('生成图像与视频'),
          children: <Widget>[
            for (final m in _modes.where((m) => m.value <= 2))
              _workbenchEntry(
                icon: m.icon,
                title: _modeLabel(context, m.value),
                hint: _modeHint(context, m.value),
                onTap: () => _openFunction(m.value),
              ),
          ],
        ),
        DshGroupSection(
          title: context.tr('口播与短剧'),
          children: <Widget>[
            for (final m in _modes.where((m) => m.value >= 3))
              _workbenchEntry(
                icon: m.icon,
                title: _modeLabel(context, m.value),
                hint: _modeHint(context, m.value),
                onTap: () => _openFunction(m.value),
              ),
          ],
        ),
        DshGroupSection(
          title: context.tr('工具'),
          children: <Widget>[
            // 2026-10-12（用户问「OpenCut 能不能搬到创作台」）：**剪辑**。
            // 那种多轨时间线剪辑器搬不动，但它的**最小可用子集**能真跑 ——
            // 用随包的 ffmpeg 剪一段/拼接/抽音频/抽一帧/压小（见 ClipPage 的说明）。
            _workbenchEntry(
              icon: Icons.content_cut_outlined,
              title: context.tr('剪辑'),
              hint: context.tr(
                  '手上已有视频：剪一段 / 拼接 / 抽音频 / 抽一帧 / 压小（本机跑，不联网）'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ClipPage(runtime: widget.runtime),
                ),
              ),
            ),
            // 2026-10-16（用户：「做好放到创作台」）：**APP界面设计台**。
            // 基于 m3e-canvas（MIT）的手机适配版；产物与字体都随包，
            // 由 App 进程内的 loopback 静态服务 + WebView 打开（不用容器）。
            _workbenchEntry(
              icon: Icons.design_services_outlined,
              title: context.tr('APP界面设计台'),
              hint: context.tr(
                  '在手机上画界面草图（Material 3），导出成给 AI 的描述（随包自带，打开即用）'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => StudioPage(runtime: widget.runtime),
                ),
              ),
            ),
            // 2026-10-16（用户问「ppt 这个功能放哪了」）：原来只有**首页内置会话**
            // 那条「做一份幻灯片」能进这条路，创作台里找不到 → 在这里补一个明确入口。
            // 与「画图表」同一个形状：先给一张说明 + 几个可点的例子，点了才开会话
            // （PPT 需要模型先写大纲，不是一键直出，所以不做成"填个框就生成"）。
            _workbenchEntry(
              icon: Icons.slideshow_outlined,
              title: context.tr('做 PPT / 幻灯片'),
              hint: context.tr('生成真正的 .pptx：12 种版式 + 自动排版（封面 / 卡片 / 时间线 / 对比 / 数据图…）'),
              onTap: () => _showSlidesSheet(),
            ),
            // 2026-11-14（三梯队之三「读 PDF」）：PDF → 结构化文字。
            //
            // 走 pdf.js（纯 JS）而不是 PDFium：后者的预编译**没有 Android 版本**，
            // 自己编要 depot_tools + 几 GB。pdf.js 跟着包里的 node 直接跑。
            // 会话里的模型也能直接调：node "$DSH_ANDROID_TOOLBOX/parse-pdf.mjs" x.pdf
            _workbenchEntry(
              icon: Icons.picture_as_pdf_outlined,
              title: context.tr('读 PDF'),
              hint: context.tr('把 PDF 读成文字（带版面顺序），可复制给任何模型；扫描件读不出（没有 OCR）'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ReadPdfPage(runtime: widget.runtime),
                ),
              ),
            ),
            // 2026-11-14（三梯队之二「人声分离」）：把一首歌拆成人声 + 伴奏。
            //
            // 用户选的选型标准是「体积可控」：52.8MB 的 MDX-Net，而不是 316MB 的
            // htdemucs。全部本地算（Rust + 手机上已有的 libonnxruntime），不联网。
            // 用途：短剧/口播换配音（保留背景乐）、提取干净人声做二次创作。
            _workbenchEntry(
              icon: Icons.call_split_rounded,
              title: context.tr('人声分离'),
              hint: context.tr('把歌拆成「人声」和「伴奏」两轨，本机算、不联网（一首歌约几分钟）'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => StemSepPage(runtime: widget.runtime),
                ),
              ),
            ),
            // 2026-11-14（三梯队之一「白板」）：思维导图 / 流程图 / 自由画。
            //
            // 与上面「画图表」的分工：画图表是**让模型生成一张静态图**（出 HTML/PNG，
            // 用户改不了）；白板是**用户自己画、可反复编辑**的无限画布，能导出 PNG/JSON。
            // 产物随包（Web 静态站点），走 loopback 静态服务 + WebView，离线可用。
            _workbenchEntry(
              icon: Icons.dashboard_customize_outlined,
              title: context.tr('白板'),
              hint: context.tr('思维导图 / 流程图 / 自由画，一块无限画布；可导出 PNG 与 JSON（随包自带，不联网）'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => DrawnixPage(runtime: widget.runtime),
                ),
              ),
            ),
            _workbenchEntry(
              icon: Icons.schema_outlined,
              title: context.tr('画图表'),
              hint: context.tr('架构图 / 流程图 / 时序图 / ER 图 / 时间线…（44 种，出自包含网页）'),
              onTap: () => _showDiagramSheet(),
            ),
          ],
        ),
        DshGroupSection(
          title: context.tr('创作'),
          children: <Widget>[
            // 2026-10-12（用户「也可以」）：**创作**这条线先接「小说改游戏」——
            // 它不是"生成模式"，而是一整条七阶段改编流程（点进去是说明页 + 起始指令）。
            _workbenchEntry(
              icon: Icons.auto_stories_outlined,
              title: context.tr('创作 · 小说改游戏'),
              hint: context.tr('把一本小说改编成能在浏览器里玩的游戏（七个阶段）'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => CreationGuidePage(onStart: widget.onStartPrompt),
                ),
              ),
            ),
            // 2026-10-12（用户「做成创作台里的一格」）：**AI 角色（实验）**。
            _workbenchEntry(
              icon: Icons.theater_comedy_outlined,
              title: context.tr('AI 角色（实验）'),
              hint: context.tr('让模型演一个角色，你跟他打交道 —— 每局都有目标和结束条件'),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AiRolePage(onStart: widget.onStartPrompt),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _pickInto({required bool forTalk}) async {
    await widget.settings.setPickInFlight(true, from: 'media');
    try {
      final path = await DshHost.pickAttachment('media');
      if (path == null || !mounted) return;
      final lower = path.toLowerCase();
      const ok = <String>['.jpg', '.jpeg', '.png', '.webp', '.bmp'];
      if (!ok.any(lower.endsWith)) {
        _toast(context.tr('只能选图片。'));
        return;
      }
      setState(() {
        if (forTalk) {
          _talkImage = path;
        } else {
          _dramaImage = path;
        }
      });
    } catch (e) {
      if (mounted) _toast(context.tr('选图失败：{0}', <Object?>['$e']));
    } finally {
      // 同上：回来就清，别让它留到下一次重建。
      await widget.settings.setPickInFlight(false);
    }
  }

  Widget _galleryTab() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_items.isEmpty) {
      return _empty(
        icon: Icons.photo_library_outlined,
        title: context.tr('还没有作品'),
        desc: context.tr('在「生图」或「生视频」里生成一个，它会自动出现在这里。'),
      );
    }
    return RefreshIndicator(
      onRefresh: () async => _reloadItems(),
      child: CustomScrollView(
        slivers: <Widget>[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    context.tr('这里汇集了**所有生成过的图片和视频**：「影视」页生成的、'
                        '以及会话里生成的一起收在这里，不用记是谁生成的。'),
                    style: TextStyle(
                        color: DshColors.textFaint, fontSize: 11, height: 1.45),
                  ),
                  if (_truncated) ...<Widget>[
                    const SizedBox(height: 6),
                    Text(
                      context.tr('太多了，只显示最新的 {0} 个；更早的可在「资料库」里按文件看。',
                          <Object?>['${MediaService.maxItems}']),
                      style: TextStyle(
                          color: DshColors.accent, fontSize: 11, height: 1.45),
                    ),
                  ],
                ],
              ),
            ),
          ),
          SliverGrid(
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 0.82,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, i) {
                final item = _items[i];
                return GestureDetector(
                  onTap: () => _preview(item),
                  onLongPress: () => _itemSheet(item),
                  child: Container(
                    decoration: BoxDecoration(
                      color: DshColors.surface,
                      borderRadius: BorderRadius.circular(DshMetrics.radius(12)),
                      border: Border.all(color: DshColors.line, width: 0.8),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(children: <Widget>[
                      Expanded(
                        child: Stack(fit: StackFit.expand, children: <Widget>[
                          item.kind == MediaKind.image
                              ? Image.file(File(item.path),
                                  fit: BoxFit.cover, width: double.infinity)
                              : Container(
                                  width: double.infinity,
                                  color: Colors.black45,
                                  child: Center(
                                    // 2026-12-08 真机反馈：视频卡片原来只在浅灰底上
                                    // 放一个 70% 白的胶片图标，看着像"空占位"，
                                    // 用户以为资料库里没有视频。改成明确的播放键。
                                    child: Container(
                                      width: 46,
                                      height: 46,
                                      decoration: BoxDecoration(
                                        color: Colors.black54,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                            color: Colors.white70, width: 1),
                                      ),
                                      child: const Icon(Icons.play_arrow,
                                          size: 26, color: Colors.white),
                                    ),
                                  ),
                                ),
                          // 来源角标：统一总库之后，"这张是哪来的"是用户第一个疑问。
                          Positioned(
                            left: 6,
                            top: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.circular(DshMetrics.radius(6)),
                              ),
                              child: Text(
                                item.source == MediaSource.studio
                                    ? context.tr('来自影视')
                                    : context.tr('来自会话'),
                                style: const TextStyle(
                                    color: Colors.white, fontSize: 10),
                              ),
                            ),
                          ),
                        ]),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                        child: Row(children: <Widget>[
                          Expanded(
                            child: Text(item.timeLabel,
                                style: TextStyle(
                                    color: DshColors.textDim, fontSize: 11)),
                          ),
                          Text(item.sizeLabel,
                              style: TextStyle(
                                  color: DshColors.textFaint, fontSize: 10)),
                        ]),
                      ),
                    ]),
                  ),
                );
              },
              childCount: _items.length,
            ),
          ),
        ],
      ),
    );
  }

}