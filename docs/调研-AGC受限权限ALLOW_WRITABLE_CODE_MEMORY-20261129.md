# AGC 受限权限调研：`ALLOW_WRITABLE_CODE_MEMORY`（0.86）

> 调研时间：2026-11-29。结论：**手机上申请不了**，这条路对 ADY-AL00 关闭。

## 0. 一句话结论

官方「受限开放权限列表」里，`ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY` 的
**支持设备 = `PC/2in1 | Tablet`**，没有手机；并且附带一条硬提醒：
**「应用若从未上架，『支持设备』请勿勾选手机」**。
所以"给手机版申请 JIT 权限"这件事在官方口径里不成立 —— 不是审核难，是**没有这个选项**。

## 1. 这条权限到底是什么（原文摘录）

> **ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY**
> 允许应用申请可写可执行匿名内存，该能力主要用于为应用自带引擎
> （如 JS 引擎、游戏脚本引擎等）提供即时编译（JIT）能力，提升代码执行效率。
>
> **可申请此权限的特殊场景与功能**：
> 1. 应用内置编程语言虚拟机。例如，JavaScript 的 v8 引擎或 Lua 的 LuaJIT 等。
> 2. 应用基于跨平台框架开发，跨平台框架中内置了编程语言虚拟机。例如，CEF、Electron 框架等。
>    以上两种场景因性能原因需要启用即时编译（JIT）提升脚本执行效率时，可申请此权限。
>
> **注意**：使用该权限时，如果用户开启了**坚盾守护模式**，系统将禁止应用申请匿名可写可执行内存；
> 应用需考虑该情况的适配，确保应用稳定运行、不会闪退。
>
> **接入要求**：如果应用包内包含的二进制可执行文件（如：HNP 中的 node）需要该权限，
> 针对"kernelpermission（即权限名中含 `.kernel` 的权限）"存在版本变更，需参考
> 「权限策略变更说明」主动完成适配。
>
> **申请主体要求**：完成实名认证的**个人开发者帐号**、企业开发者帐号。
> **审核时长**：预计 **3 个工作日**内反馈审核结果。
> **权限级别**：system_basic　**授权方式**：系统授权（system_grant）
> **支持设备**：**PC/2in1 | Tablet**
> **申请权限注意事项**：
> * 应用若从未上架，"支持设备"请勿勾选**手机**。
> * 应用若已上架且勾选手机设备分发，请**拆分包体**，确保受限开放权限未在手机设备运行的
>   HAP 上使用，并在权限申请时特别备注说明。
> **起始版本**：14

对我们这个 App 的含义：

* 使用场景**完全对得上**（内置 V8/libnode 的跨平台框架、要 JIT 提性能）—— 如果做**平板/2in1** 版，
  这口径是站得住的；
* 但**手机不在支持设备里** → 手机版要么分设备（手机不声明该权限，平板 HAP 单独声明），
  要么手机就保持 `--jitless`；
* 就算拿到权限，用户开**坚盾守护模式**时系统仍然禁止申请可写可执行内存 → 必须做"退化为解释器
  也不闪退"的适配（我们现在的 `--jitless` 路线正好就是这个退化形态）。

## 2. 申请流程（官方「申请受限权限」页，更新 2026-08-29）

1. **先查列表**：在「受限开放权限列表」确认要申请的权限是否属于受限开放、可用场景、
   建议方案与审核时长。官方原话：**必须查**，"如果不符合要求，应用的上架申请将被驳回"。
2. **在 AGC 提交材料**：为**每个**受限权限项填写**权限说明**，并**上传视频说明使用场景**。
   审核结果通过「互动中心消息 + 邮件」通知。
3. **在 AGC 申请发布 Profile**：在「申请发布 Profile → 添加 Profile 页面」时勾选
   **申请使用相应受限权限**；这个 Profile 之后用于应用签名。
   发布阶段**必须**这样手动申请。
4. **在配置文件中声明权限**，再用 `授权方式` 判断是否需要用户弹窗授权（本权限是 system_grant，
   不需要弹窗）。

补充两条容易踩的：

* **调试阶段**可以用 DevEco Studio 的「自动签名」代办向 AGC 申请受限权限，**但不能上架**；
* **没拿到权限证书却在配置里声明 → 应用安装失败**（不是运行时失败，是装不上）。

## 3. 所以我们还剩哪几条路

| 路线 | 手机上可行？ | 代价 | 备注 |
|---|---|---|---|
| AGC 申请 `ALLOW_WRITABLE_CODE_MEMORY` | ❌ 不支持手机 | — | 平板/2in1 版可行（3 个工作日、个人实名可申请、要录屏） |
| 换一份**带 V8 WASM 解释器（DrumBrake）**的 libnode | ✅ 理论上可行 | 要交叉编译 node/V8 for OHOS | 与权限无关，纯编译产物问题；仓库现有两份 libnode 都没有（真机 `typeof WebAssembly === 'undefined'`） |
| 让模型 HTTP 不走 undici | ⚠️ 等于改 DSH 内核 | 大 | ACP 的模型调用在 node 内，fetch 已被 node-fetch 接管，但 undici 仍被 node 内部拉起 |
| 手机只保留"Bot 页/WEB UI"，对话走别的通道 | ✅ 但产品形态变了 | 中 | 现在 Bot 页就是这么活的：页面在 WebView 里，出错也不崩主界面 |

## 4. 建议的下一步（按性价比）

1. **先评估 DrumBrake 版 libnode 能不能编出来**（纯工程问题，不依赖审核）：
   node 24 已合入 OpenHarmony 支持（nodejs/node#58350），难点是 V8 的 WASM 解释器开关
   与 OHOS 交叉编译链。
2. **平板/2in1 版当独立目标**：如果哪天要做，材料我会提前准备（权限说明 + 场景录屏脚本 +
   Profile 勾选清单），走 AGC 3 个工作日那条。
3. 手机版短期维持现状：`AcpClient.kOhosInprocAcpEnabled = false`，发消息给可读错误、不闪退。

## 5. 来源

* 受限开放权限列表（含支持设备/审核时长/注意事项）：
  <https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/restricted-permissions>
* 申请受限权限（AGC 流程、材料、Profile 勾选、调试 vs 发布）：
  <https://developer.huawei.com/consumer/cn/doc/doccenter-capabilities/declare-permissions-in-acl>
* OpenHarmony 文档（权限级别 system_basic / 起始 API 14 / 仅平板与 2in1）：
  <https://github.com/openharmony/docs/blob/master/zh-cn/application-dev/security/AccessToken/restricted-permissions.md>
* 调试期 ACL 的两种做法（改 HarmonyAppProvision 的 `acls.allowed-acls` / `apl=system_basic`，
  仅调试、不可上架）：
  <https://github.com/openharmony/docs/blob/master/zh-cn/application-dev/security/AccessToken/declare-permissions-in-acl.md>
