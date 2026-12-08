/// 模型配置的「上一次可用」快照与回滚（0.86）。
///
/// ## 为什么要有这一层
///
/// 0.85 在**写之前**加了一道校验（重复模型 id、非法上下文长度、非 http 的 Base
/// URL、未知协议、非法凭据引用），能挡掉"一眼就不对"的配置。但它挡不住另一类：
/// **写得进去、引擎却加载失败**。真机事故的原文是：
///
/// ```
/// dsh: warning: 1 entry did not activate
/// session/new 失败：{"code":-32603,"message":"Internal error",
///                    "data":{"details":"no adapter registered for provider \"custom\""}}
/// ```
///
/// 这时用户的状态是：**所有模型一起不可用**，报错还指向别的厂家名，界面上没有任何
/// 出口。写前校验做多少都无法保证"引擎一定吃得下"，所以必须有一条**写后**的退路：
/// 记住上次真的开出过会话的那份配置，坏了就退回去。
///
/// ## 为什么快照的是**一对**文件
///
/// App 侧真实的来源是 `models.json`，引擎读的是由它生成的 `model.overlay.yml`。
/// 只回滚 overlay 没有意义 —— 下一次任何动作（选模型、改设置）都会按坏的
/// `models.json` 重新生成同一份坏 overlay。所以两个一起快照、一起还原。
///
/// ## 什么时候算"可用"
///
/// 唯一可信的判据是**真的开出了会话**（`session/new` / `session/resume` 成功）。
/// 所以 [snapshotGood] 只在会话建起来之后调用 —— 写成功不算，测试通过也不算。
library;

import 'dart:io';

/// 配置文件的落盘位置（一次调用要同时知道这两样，缺一个就会回滚出"半新半旧"）。
class OverlayPair {
  const OverlayPair({required this.filesDir, required this.overlayPath});

  /// App 私有目录（`models.json` 在它下面）。
  final String filesDir;

  /// 引擎读的 patch 文件绝对路径。
  final String overlayPath;

  File get modelsFile => File('$filesDir/models.json');
  File get overlayFile => File(overlayPath);
  File get modelsLastGood => File('$filesDir/models.json.last-good');
  File get overlayLastGood => File('$overlayPath.last-good');
  File get modelsPrevious => File('$filesDir/models.json.prev');
  File get overlayPrevious => File('$overlayPath.prev');
}

/// 配置文件的快照 / 回滚 / 错误分类。
///
/// 全是**文件操作 + 纯判断**，不碰引擎、不碰 UI —— 这样它能被单测直接钉住，
/// 而不是只能等真机出事。
class ModelOverlayGuard {
  const ModelOverlayGuard._();

  /// 把当前这对文件记成「上一次可用」。
  ///
  /// 只在**会话真的建起来之后**调用（见类注释的"什么时候算可用"）。
  /// 任一文件不存在就跳过（例如用户还没配模型）—— 这不算失败。
  ///
  /// 返回是否至少写成功了一份。
  static bool snapshotGood(OverlayPair pair) {
    var wrote = false;
    wrote |= _copyInto(pair.modelsFile, pair.modelsLastGood);
    wrote |= _copyInto(pair.overlayFile, pair.overlayLastGood);
    return wrote;
  }

  /// 写新配置**之前**留一份现场（`.prev`）。
  ///
  /// 它**不用于回滚**（回滚只认 `.last-good` = 真开出过会话的那份），只用于事后
  /// 排查："用户那台机器上，坏掉的那份到底长什么样"。真机事故里最缺的往往就是
  /// 这个现场 —— 用户只发来一句"用不了"，配置早被下一次改动覆盖了。
  static bool snapshotPrevious(OverlayPair pair) {
    var wrote = false;
    wrote |= _copyInto(pair.modelsFile, pair.modelsPrevious);
    wrote |= _copyInto(pair.overlayFile, pair.overlayPrevious);
    return wrote;
  }

  /// 有没有可回滚的快照。
  ///
  /// 只要求 **overlay** 那份在：models.json 是 App 自己的清单，在某些路径上
  /// （例如全新安装、还没写过配置）可能不存在，而 overlay 才是引擎真正吃的。
  static bool hasGood(OverlayPair pair) => pair.overlayLastGood.existsSync();

  /// 回滚到「上一次可用」。
  ///
  /// 返回是否真的回了滚（至少还原了一份）。**不抛异常** —— 这条路本身是
  /// "救火"用的，救火过程中再炸一次只会让用户更懵。
  static bool rollback(OverlayPair pair) {
    var restored = false;
    restored |= _copyInto(pair.overlayLastGood, pair.overlayFile);
    // models.json 只有在有快照时才还原：没有就当它本来就是当前这份。
    if (pair.modelsLastGood.existsSync()) {
      restored |= _copyInto(pair.modelsLastGood, pair.modelsFile);
    }
    return restored;
  }

  /// 回滚之后，要不要顺手把"已经回滚过"这个事实写进日志用的摘要。
  static String describe(OverlayPair pair) {
    String size(File f) =>
        f.existsSync() ? '${f.lengthSync()}B' : '（无）';
    return 'overlay=${size(pair.overlayFile)} last-good=${size(pair.overlayLastGood)} '
        'models=${size(pair.modelsFile)} models.last-good=${size(pair.modelsLastGood)}';
  }

  /// 这个异常是不是「配置把引擎搞死了」。
  ///
  /// ## 判据为什么只有这三条
  ///
  /// 回滚是有代价的：用户刚做的改动会被退回。所以只在**明确指向引擎加载失败**时
  /// 才动手，宁可少救、不要错救 —— 错救的表现是"我明明改好了，它自己又变回去了"，
  /// 比不救更难解释。
  ///
  ///   * `no adapter registered for provider`：厂家没被注册上（0.85 的真机原文）；
  ///   * `did not activate`：插件条目没激活（DSH 启动时的那句 warning）；
  ///   * `failed to import`：插件 import 阶段就炸了（配置把它带崩的另一种形状）。
  ///
  /// **刻意不含** `Internal error`：MCP 起不来、上游 5xx、超时都会长成这句话，
  /// 那些跟配置文件无关，回滚只会白丢用户的改动。
  static bool isConfigFatal(Object error) {
    final s = error.toString().toLowerCase();
    return s.contains('no adapter registered') ||
        s.contains('did not activate') ||
        s.contains('failed to import');
  }

  static bool _copyInto(File from, File to) {
    try {
      if (!from.existsSync()) return false;
      final parent = to.parent;
      if (!parent.existsSync()) parent.createSync(recursive: true);
      // 先写临时文件再 rename：快照/回滚都不该在"写一半被杀"时留下半份文件
      // （半份 overlay 比没有更糟 —— 引擎读到一半会说语法错）。
      final tmp = File('${to.path}.part');
      tmp.writeAsBytesSync(from.readAsBytesSync(), flush: true);
      tmp.renameSync(to.path);
      return true;
    } catch (_) {
      return false;
    }
  }
}
