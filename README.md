# 🌲树应用 | TreeNewBee Ⅱ
  为完美侧载而生。

**侧载、树应用容器、小组件，收进同一个 App。v1.4.8 / 2115 公开测试版已发行。**

免费 Apple ID 在手机上签名与续签；多个账号各自保存团队、证书和 anisette 状态。TreeWidget 已并入主包，桌面也能直达容器应用。

[⬇️ 下载 IPA](https://github.com/SheldonJoO/TreeNB/releases/latest) · [📦 免电脑安装](https://TreeNB.idoer.help/) · [📖 帮助中心](https://TreeNB.idoer.help/help/) · [🔎 错误对照](https://TreeNB.idoer.help/help/errors/) · [💬 反馈 Issue](https://github.com/SheldonJoO/TreeNB/issues)

> TreeNB 不是从零开始的。它把 openSSS 的手机端签名内核、LiveContainer 的多 App 容器、TreeWidget 小组件，整合进同一个中文主壳。首次安装可选择免电脑路径，也可使用已有配对文件或电脑配对，不把某一种工具当成唯一入口。

---

## 🙏🏻 首先，严重感谢各家开源大佬

TreeNB 不是从零开始的。下面这些项目与开发者，奠定了侧载、容器、签名、配对和安卓翻译层的基础（排名不分先后）：

| 项目 | 开发者 / 团队 | TreeNB 中的使用 |
|---|---|---|
| [openSSS](https://github.com/SheldonJoO/openSSS) | **SheldonJoO** | 主壳、签名 / 续签、Anisette 与中文界面基底 |
| [TreeNewBee](https://github.com/SheldonJoO/TreeNewBee) | **SheldonJoO** | LiveContainer 衍生容器实现 |
| [LiveContainer](https://github.com/LiveContainer/LiveContainer) | **LiveContainer project and contributors**，包括 hugeBlack、khanhduytran0 | 多 App 容器、SwiftUI 与多任务实现 |
| [SideStore](https://github.com/SideStore/SideStore) | **SideStore team and contributors** | 手机端签名、续签与 Anisette 生态地基 |
| [AltStore](https://github.com/altstoreio/AltStore) | **Riley Testut** | 上游应用模型、应用源与 AltSign 思路 |
| [Husk](https://github.com/Leviidev/Husk) | **Leviidev** | Husk 安卓翻译层 |
| [SideSign](https://github.com/SideStore/SideSign)、[CodeSignKit](https://github.com/mahee96/CodeSignKit)、[AnisetteKit](https://github.com/mahee96/AnisetteKit)、[RemotePairingKit](https://github.com/mahee96/RemotePairingKit)、[GSACryptoKit](https://github.com/mahee96/GSACryptoKit) | **mahee96** | 签名、证书、Anisette 与远程配对 |
| [minimuxer](https://github.com/jkcoxson/minimuxer)、[em_proxy](https://github.com/jkcoxson/em_proxy)、[idevice](https://github.com/jkcoxson/idevice) | **jkcoxson**；minimuxer Swift 实现亦感谢 mahee96、nythepegasus | 设备通信、隧道、配对与安装 |
| [isideload](https://github.com/nab138/isideload)、[iloader](https://github.com/nab138/iloader) | **nab138** | 免电脑安装引擎与 Apple ID 认证 |
| [ZSign](https://github.com/zhlynn/zsign)、[Feather](https://github.com/claration/feather) | **zhlynn**、**khcrysalis** 及 LiveContainer 修改者 | guest 重签与签名工具链 |
| [ElleKit](https://github.com/tealbathingsuit/ellekit) | **Évelyne Bélanger** | 注入与 hook 基础设施 |
| [ANGLE](https://github.com/google/angle) | **Chromium / WebKit contributors** | Husk 的 OpenGL ES 转换层 |
| [OpenSSL](https://www.openssl.org) | **OpenSSL team**；iOS packaging 感谢 **krzyzanowskim** | 远程配对与加密 |
| [swift-crypto](https://github.com/apple/swift-crypto)、[swift-asn1](https://github.com/apple/swift-asn1) | **Apple** | 密码学与证书解析 |
| [ZIPFoundation](https://github.com/weichsel/ZIPFoundation) | **weichsel** | ZIP 解包 |
| [litehook](https://github.com/opa334/litehook) | **opa334**；TreeNB 使用 LiveContainer fork | hook 基础设施 |
| [libdeflate](https://github.com/ebiggers/libdeflate) | **Eric Biggers**；TreeNB 使用 SideStore fork | 压缩与解压 |
| [apple-codesign-quick](https://docs.rs/apple-codesign-quick/0.1.0/) | **Dadoum** | 安装引擎的 Apple 代码签名 |
| [stb_vorbis](http://nothings.org/stb_vorbis/) | **Sean Barrett** | Husk 音频解码 |

也感谢这些让免电脑与 JIT 路径真正可用的外部项目：

- [Open Minis](https://github.com/OpenMinis/OpenMinis) —— **OpenMinis team**
- [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) —— **jkcoxson**
- [StikDebug](https://github.com/StikDebug/StikDebug) —— **StikDebug project / StephenDev0**
- [SideInstaller](https://github.com/FrizzleM/SideInstaller) —— **FrizzleM**（设计思路启发，未引入其代码）

SideInstaller 的免电脑产品设计、TreeNB 自有 VPN 描述文件对 LocalDevVPN 的引用方式，以及 Open Minis 用户已有的安装路径，也为本项目提供了重要参考。参考不等于复用其品牌或源码；TreeNB 保持自己的界面、文档、安装入口与品牌。

没有这些工作，就没有 TreeNB。若以上名单有遗漏或署名需要更正，欢迎提交 Issue 或 Pull Request，我们会及时补全。

---

## ✨ TreeNB 解决什么问题

市面上的侧载方案，往往把签名、容器、小组件和配对工具拆成好几段。TreeNB 的选择是：让日常高频操作回到一个中文主壳，同时保留不同安装路径，不把 Apple 的平台限制藏起来。

- **侧载与容器合并**：Apps / 定位 / 树应用 / 我的四个 Tab；LiveContainer 作为内嵌 framework。guest 冷启动仍可能经过进程切换。
- **免电脑作为可选路径**：iOS 27+ 且已有 Open Minis 的用户，可在设备本地网页完成登录、配对、签名和安装。
- **旧系统与已有用户不被排除**：没有 Open Minis、旧系统或配对文件失效时，可走电脑配对或直接导入已有文件。
- **多账号不是“重新登录”**：每个 Apple ID 的凭据、团队、证书和 anisette 状态独立保存；切换即激活。
- **电脑与手机签名并存**：导入的电脑 p12 原样复用；手机账号也可以独立签名，不自动吊销已有证书。
- **问题可以自查**：侧载与 guest 分别记录日志，App 内提供错误对照与邮件反馈入口。

---

## 🚀 先选你的安装路径

| 你的情况 | 推荐做法 | 是否需要电脑 |
|---|---|---|
| iOS 27+，已经安装 Open Minis | 打开[安装工作台](https://TreeNB.idoer.help/#install)，使用 Open Minis + LocalDevVPN 完成免电脑安装 | 不需要 |
| 已安装 LocalDevVPN | 可安装 [TreeNB VPN 描述文件](https://TreeNB.idoer.help/TreeNB-LocalDevVPN.mobileconfig)，再用 `localdevvpn://enable` 连接；实验入口，待真机验证 | 不需要 |
| 已有有效配对文件 | 在 TreeNB 中直接导入 `.mobiledevicepairing` | 不需要重新配对 |
| iOS 26 及以下，或还没有有效配对文件 | 按[电脑安装说明](https://TreeNB.idoer.help/#computer-install)用 iloader `Import IPA` 安装 TreeNB，再生成 / 放置配对文件并导入 | 首次需要 |
| 已有电脑侧载使用的证书 | 导入对应 p12，原样复用；不需要重新签发 | 导入本身不需要 |

> Open Minis 已从 App Store 下架。已经安装的用户仍可使用免电脑流程；尚未安装的用户请使用已有配对文件或电脑配对路径。
>
> TreeNB 的 VPN 描述文件只是引用已安装并获系统授权的 LocalDevVPN Provider，不会内置隧道代码，也不会安装或修改 LocalDevVPN。
>
> 免费 Apple ID 同样受 Apple 的平台规则约束，例如每 7 天最多创建 10 个 App ID、证书有效期等。TreeNB 不会承诺取消这些限制。

---

## 🧰 功能一览

| 功能 | 说明 |
|---|---|
| 📲 手机端签名 | 免费 Apple ID 直接在手机上签名安装 IPA，不用电脑常驻 |
| 🔄 后台自动续签 | 证书到期前自动刷新，减少掉签 |
| 👥 多 Apple ID | 账号、凭据、团队、证书 / 私钥和 anisette 独立持久化；切换即激活 |
| 🔐 两条签名路径 | 电脑证书原样复用，手机账号独立签名；吊销必须由用户确认 |
| 🌲 多 App 容器 | LiveContainer 内嵌为 Tab，导入 / 安装 / 启动 / 返回闭环；支持 Husk 翻译层运行部分安卓 APK / 游戏 |
| 📍 虚拟定位 | 设备本地直连（Apple DVT 开发者服务）或 Mac 定位助手，系统级生效 |
| 🧩 小组件 | TreeWidget 并入主包，桌面一键直达容器 App |
| 🌐 Anisette 管理 | 服务器可排序、隐藏、自定义；多服务器轮换，优先使用实测可用节点 |
| 🎨 外观主题 | 跟随系统 / 浅色 / 深色 + 强调色 |
| ⏰ 到期提醒 | 证书到期前 24 小时提醒 |
| 🩺 错误排查 | 内置错误对照、独立侧载 / guest 日志和脱敏邮件反馈 |
| 🔎 容器管理 | 搜索、收藏、排序、应用详情；卸载默认保留数据，彻底删除需二次确认 |
| 🧪 安装预检 | 连接设备前拦截损坏包、危险路径、非设备 arm64 和系统版本过高 |
| 🩹 兼容隔离 | 单 App 无插件模式，用于启动崩溃二分定位；不代表微信已修复 |

---

## 📦 免电脑安装

1. 用 iPhone 的 Safari 打开 **[安装工作台](https://TreeNB.idoer.help/)**
2. 按页面提示复制安装命令
3. 在 **Open Minis** 的 Shell Terminal 粘贴执行，并连接 **LocalDevVPN**
4. 本地网页会启动 → 在里面登录 Apple ID、按需完成 2FA
5. 按指引打开系统「开发者模式」，用 **TreeNB 生成的配对码**完成自配对
6. 保持 Open Minis 在前台，不要关闭静音播放器；完成后自动继续安装

配对方向是：**TreeNB 生成码 → 你输入系统设置**，不是短信验证码。

详细步骤、电脑安装与配对、JIT 和账号说明见 **[配对文件与使用帮助](https://TreeNB.idoer.help/help/pairing-file/)**；首次用电脑安装可直接查看 **[安装页电脑流程](https://TreeNB.idoer.help/#computer-install)**。

---

## 🔎 遇到错误先查这里

| 入口 | 用途 |
|---|---|
| [App 内「错误对照与日志」](https://github.com/SheldonJoO/TreeNB) | 搜索错误、导出侧载 / guest 日志、发起邮件反馈 |
| [站内错误指南](https://TreeNB.idoer.help/help/errors/) | 按错误码或英文原文搜索，不用先登录 |
| [帮助中心](https://TreeNB.idoer.help/help/) | 配对、账号、签名、JIT 和更新说明 |
| [隐私与安全反馈](https://TreeNB.idoer.help/help/privacy/) | 检查日志附件，避免发送账号秘密 |
| [GitHub Issues](https://github.com/SheldonJoO/TreeNB/issues) | 适合公开、不敏感的问题讨论 |

常见错误码：

- `TreeNB.OperationError 8`：当前 Apple ID / 团队缺少可用激活证书或私钥。
- `9120`：Apple 免费账号 App ID 限额，与证书缺失不是同一个问题。
- `LCEngineErrorDomain 8`：树应用 guest 重签失败，不要和侧载的 OperationError 8 混淆。
- `LCEngineErrorDomain 14`：无法重启进入 guest，检查 JIT 或 JIT-less 配置。
- `code signature invalid` / `TweakLoader missing`：优先检查 guest 签名与主包完整性。

**反馈时不要发送** Apple ID 密码、2FA、p12、私钥、Token、完整配对文件、UDID 或 anisette 密钥。建议提供版本、机型、系统版本、复现步骤、错误域和脱敏日志。

---

## 🧭 当前版本边界

### v1.4.8 / 2115 公开测试版

- 修复「重置为当前账号证书」、手动导入 p12 与「一键自举中心」的证书导入失败。
- 使用 CodeSignKit 兼容真实无 MAC p12，并校验证书与 RSA 私钥匹配；原始字节和密码原样保存。
- TreeNB 更新入口移到「我的 → 关于 TreeNB → 更新树 App」。
- 自更新锁定当前 bundle ID 与开发团队，重签后覆盖安装，不新增第二个树 App。
- 多证书、多 Apple ID、独立 anisette 状态、RemoteRP 配对与 TreeNB 自有帮助继续保留。
- 安装页、免电脑命令和 `updates/latest.json` 已统一到 1.4.8 / 202611292115。
- Xcode 26 CI 构建成功；SHA256：`244ff8c4713a9696824e1c68df56d507a4bdfe2dba976ad455ac39b41b73c3bf`。
- 本版进入公开测试：p12 重置/导入、2115 后续版本 App 内覆盖更新和旧机兼容仍需真机回归；1747 旧客户端存在官方包身份误判，需从安装页覆盖安装 2115 一次。
- 树应用冷启动闪屏优化仍在设计阶段；微信 guest 崩溃仍需隔离证据后决定修法。

历史 1747、1158、1023、1307 构建仍保留在发行与安装页，便于对照和回退；它们不再是最新更新目标。

### 下一版候选（Xcode 26 CI 已通过，待真机验收）

- CI 构建号：`1.0.261130 / 202611302216`，主 App 与小组件一致；[Xcode 26 构建](https://github.com/SheldonJoO/TreeNB/actions/runs/46436122178) 的 unsigned Archive 与打包检查全部通过。
- CI unsigned IPA：`TreeNB-202611302216-unsigned.ipa`，21,119,368 字节，SHA256 `86a6d8939bf31d2bda0b225a68cbe2503b806002ce41d3e1523a910dbb9fe292`。
- CI 符号 UUID：主 App `99F46FED-BFB3-3C90-8A5F-24553C15E304`，小组件 `AE966549-C301-3C56-869D-3D510BE2DF1A`；由 Archive 二进制与 dSYM 一致性检查绑定。
- Guest 元数据快照、搜索、收藏、排序与详情页。
- 卸载默认保留数据；彻底删除二次确认，覆盖全部已知数据容器，并同步清理小组件选择。
- 修正新 guest 数据骨架路径，与 LiveContainer 的 `Documents/Data/Application` 读取位置一致；统计和彻底删除同时识别旧路径。
- IPA 安装前结构 / 架构 / 系统版本预检，9 个离线样本符合预期。
- 微信等 guest 的无插件隔离实验入口与独立诊断记录。
- 以上不改变当前正式更新清单；签名安装、微信正常/隔离模式 A/B、多证书切换、配对设备名与在线更新仍待真机验收。

---

## 🔨 从源码构建

要求：macOS 26 / Xcode 26（1307 使用 iOS 26 SDK；本机达不到请用 CI）。

```bash
./scripts/prepare_dependencies.sh   # 拉上游 → 打补丁 → xcodegen generate
xcodebuild archive -project TreeNB.xcodeproj -scheme TreeNB-App \
  -archivePath build/TreeNB.xcarchive -sdk iphoneos -arch arm64 \
  -configuration Release OTHER_LDFLAGS='$(inherited) -ld_classic' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
./scripts/assemble_ipa.sh
```

> Scheme 名是 `TreeNB-App`（不是 `TreeNB`）——避免与同名 target 冲突导致空 archive。
>
> 1307 固定使用 Xcode 26 + `-ld_classic`，不切换到 Xcode 27；构建踩坑见 `docs/CI构建踩坑记录.md`。

### 引擎（bootstrap）自检

免电脑安装使用的静态引擎在 `bootstrap-engine/`。CI 构建前会跑 lock、版本与编译可行性检查：

```bash
cd bootstrap-engine
./check-build.sh              # lock 一致性 + 精确版本 + 编译可行性
./check-build.sh --lock-only  # CI 用，跳过编译
```

### 项目入口

| 路径 | 内容 |
|---|---|
| `Sources/` | 主壳、容器、账号保险库、安装引擎与桥接 |
| `Sources/Widget/` | TreeWidget 与树应用启动桥接 |
| `scripts/` | 依赖准备、上游补丁、IPA 组装与签名 |
| `bootstrap-engine/` | Rust 免电脑安装引擎与本地网页 |
| `bootstrap/` | 安装脚本入口 |
| `config/` | Info.plist、entitlements、依赖锁与构建配置 |
| `index.html`、`help/`、`assets/` | 安装工作台、帮助中心与共享静态资源 |
| `updates/` | 正式更新清单 |
| `docs/` | 构建、协作、验收与已知问题记录 |

---

## 🌐 在线更新服务

- 正式清单：<https://TreeNB.idoer.help/updates/latest.json>
- 2115 安装包：<https://TreeNB.idoer.help/downloads/TreeNB-202611292115-unsigned.ipa>
- 1.4.8 的更新入口位于「我的 → 关于 TreeNB」，按 `docs/在线更新服务协议.md` 校验版本、字节数和 SHA256，锁定原 App 身份与开发团队后在本机重签并覆盖安装。
- 服务器只提供 unsigned IPA 与版本清单，不接收 Apple ID、密码、证书或私钥。

---

## 🤝 参与项目

### 公开测试与志愿者征集

v1.4.8 / 2115 正在征集**开发、测试与内测志愿者**。欢迎参与 Swift / Rust 开发、Xcode CI、网站与文档、错误指南、真机兼容性测试和翻译校对；不要求具备全部技能，能稳定复现并清楚记录问题同样重要。

优先测试：

1. 多 Apple ID 切换后无需重新登录，团队、证书与 anisette 状态保持独立。
2. 多张证书可见切换，原始 p12 与密码不变，不吊销其他证书。
3. 「重置为当前账号证书」与从文件导入 p12 成功，证书/私钥不匹配时保留原证书。
4. RemoteRP 配对后系统「开发者模式 → 配对设备」持续显示 TreeNB，并可从系统取消。
5. 2115 安装后检查后续版本 App 内更新，bundle ID 与 Team 不变，覆盖后不新增第二个树 App。
6. Lockdown 可选文件缺失不阻断当前配对协议。
7. iOS 15–18 旧机安装、签名、续签与 TreeWidget 直达。

请通过 [GitHub Issues](https://github.com/SheldonJoO/TreeNB/issues) 提交机型、系统版本、TreeNB 构建号、复现步骤和脱敏日志；涉及账号材料时使用邮件反馈，不要公开发布。欢迎在 Issue 中说明你愿意承担的测试或开发方向。

### 协作方式

- 先用帮助页和错误指南定位问题，避免重复 Issue。
- 提交崩溃时附上版本、复现步骤和脱敏证据，不要提交账号秘密。
- 涉及主壳、容器、桥接和签名链的改动，先阅读仓库中的协作契约与验收边界文档。
- 第三方代码继续保留版权头和各自许可证；不要在补丁里抹掉署名。

项目地址：<https://github.com/SheldonJoO/TreeNB>

GitHub：[@SheldonJoO](https://github.com/SheldonJoO) · X：[@SheldonJo_O](https://x.com/SheldonJo_O)

---

## 📄 许可证

TreeNB 主项目沿用 openSSS 的 **AGPL-3.0**。Husk 为 **GPL-2.0-or-later**，ElleKit 为 **BSD-3-Clause**，其余第三方组件保留各自许可证、版权头与署名；具体以对应上游 LICENSE 和随包声明为准。
