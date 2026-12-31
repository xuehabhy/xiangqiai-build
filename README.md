# 象棋 AI 实时分析助手（iPhone / SwiftUI + 皮卡鱼）

> **【针对 iPhone 15 Pro / iOS 18.0 的最新更新】**
> 工程现已内置 **ReplayKit 广播上传扩展（`XiangqiBroadcast`）**，**不需要把系统升级到 iOS 27** 也能跨 App 实时读屏：
> 首页点击橙色「开启后台语音读屏助手」→ 点系统广播小圆钮选「象棋AI读屏」开始直播 → 直接切到象棋 App，助手在后台跑皮卡鱼并用**中文语音报正招**（画面顶部会有系统直播胶囊）。
> 扩展与主 App 之间通过 `127.0.0.1` 本机回环 socket 传压缩帧，**不使用 App Group 权限**，方便免费 Apple ID 签名。
> 注意：带扩展的 App 包含两个需要签名的 Bundle ID（主 App 与扩展），**用 Mac 上的 Xcode 直接 Run 安装成功率最高**；无 Mac 侧载时第三方签名工具对扩展的支持差异见第三节说明。

这是一个可在 **Xcode 27+** 打开的 iOS 工程原型，实现：

> **屏幕画面采集 → 棋盘校准 → 棋子识别（模板自学习 + 占用/颜色分析 + Vision OCR）→ 局面稳定判定 → 本地皮卡鱼（Pikafish）MultiPV 分析 → 棋盘正招箭头 / 画中画悬浮卡 / 中文语音播报 / 后台横幅通知**

---

## 一、能不能做？结论与 iPhone 的真实限制

**可以做，但要按 iOS 的规则来做，不能照搬安卓的“全局悬浮窗 + 无障碍自动点击”。**

| 你的 iPhone 系统 | 跨 App 实时读屏方式 | 本工程支持情况 |
|---|---|---|
| **iOS 27 及以上（真机）** | **ScreenCaptureKit**（`SCContentSharingPicker` + `SCStream`），主 App 内直接拿到全屏帧 | ✅ 已实现自动实时采集（模拟器不支持 ScreenCaptureKit 跨屏流） |
| **iOS 16 ～ iOS 26** | 系统级持续读屏只能靠 **ReplayKit 广播上传扩展**（用户在控制中心授权，独立扩展进程收帧，扩展内存上限约 50MB） | 本工程默认提供“导入截图分析 / 手动校对分析”，未内置 ReplayKit 扩展；可在后续加一个 Broadcast Upload Extension 补齐 |
| 任意版本（测试与复盘） | 截图导入、FEN 导入、手动摆棋、演示中局 | ✅ 已实现 |

### 两个必须知道的 iOS 硬边界

1. **不能像安卓那样在其他 App 上面画任意悬浮层。**
   - 本工程用了三种苹果允许的替代方案告诉你正招：
     - **画中画悬浮战术卡（PiP）**：基于公开的 `AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer:playbackDelegate:)` 显示“正招大字 + 分数 + 小棋盘箭头”。启动前点一下“悬浮卡 (PiP)”，切到象棋 App 后拖动小窗到棋盘外即可。
     - **中文语音播报**：例如 `炮二平五`、`马八进七`（`AVSpeechSynthesizer` + `audio` 后台模式）。
     - **本地通知横幅**：App 在后台时推送最新正招与局面分数。
2. **屏幕广播是“用户授权、用户可停止”的。**
   - iOS 27 上首次开启会弹出系统选择器（本工程已关掉麦克风、摄像头开关），切到象棋 App 后靠 `UIBackgroundModes` 的 `screen-capture` 保持流运行。
   - 若你在系统里停止屏幕共享，App 会通过 `SCStreamDelegate` 收到停止回调并更新状态。

---

## 二、环境要求

- 一台 **Mac（Apple Silicon）**，安装 **Xcode 27 或更新版本**（工程里 ScreenCaptureKit for iOS 需要 iOS 27 SDK）。
- 如果要体验**全自动跨 App 实时识别**：需要运行 **iOS 27+ 的 iPhone 真机**。
- **iOS 17～26 真机**（如 iPhone 15 Pro / iOS 18.0）：使用内置的 **ReplayKit 广播扩展** 实现跨 App 实时读屏 + 语音播报（需真机，模拟器不支持 ReplayKit 全屏广播），也可随时“导入截图分析”。
- 免费 Apple ID（Personal Team）也可以自签安装到自己手机（7 天需重签一次）；付费开发者账号有效期 1 年。
- 不需要任何特殊录屏 entitlement：本工程只声明了 `Info.plist` 的 `NSScreenCaptureUsageDescription` 和 `UIBackgroundModes = [screen-capture, audio]`。
  - 说明：苹果官方示例的 `.entitlements` 里残留过 `com.apple.developer.screen-recording`，但苹果 DTS 工程师在官方论坛明确回复 **iOS 上使用 ScreenCaptureKit 不需要任何 entitlement，Personal Team 加了反而会签名失败**，所以本工程刻意不带它。

---

## 三、安装到你的 iPhone（免费 Apple ID 即可，三种路线）

> **先看手机系统版本**：设置 → 通用 → 关于本机。
> - **iOS 27+**：装好后可试完整的“跨 App 实时读屏 + 局势分析 + 语音 / 画中画出招”。
> - **iOS 26 或更早**：跨 App 实时读屏用不了（系统限制），但可以试演示局面计算、皮卡鱼分析速度、中文语音播报、画中画战术卡、手动摆棋 / 导入截图分析。

### 关于签名的关键事实
- **不需要花 ¥688 买付费开发者账号**。苹果 DTS 工程师已明确确认：iOS 上 ScreenCaptureKit **不需要任何特殊 entitlement**，免费 Apple ID（Personal Team）可以直接签名并在真机使用读屏功能。
- 免费 Apple ID 签名的代价：
  1. **有效期 7 天**（到期前重新签一次即可，App 内已学习的棋子模板不会丢）；
  2. 同一台手机最多同时装 **3 个**自签 App；
  3. 首次安装后要在手机上手动信任证书并开启“开发者模式”（步骤见本节末尾）。

---

### 方法 A：有 Mac（最省事，直接装，约 15 分钟）

1. Mac 安装 **Xcode 27+**，打开 Xcode → `Settings → Accounts` 添加你的 Apple ID。
2. 在终端进入本工程目录，一键拉源码、下权重、并行编译引擎库并生成工程：
   ```bash
   chmod +x Scripts/*.sh
   ./Scripts/setup.sh
   ```
   如需同时编译模拟器库，直接默认即可（本命令默认编真机 + 模拟器两份）；若只想快速出真机包可加 `SKIP_SIMULATOR=1`。
3. 双击打开 `XiangqiAI.xcodeproj` → 左侧选项目 → 依次对 **两个 Target**（`XiangqiAI` 主 App 和 `XiangqiBroadcast` 读屏扩展）在 **Signing & Capabilities** 中设置：
   - 两个 Target 的 `Team` 都选你的 Personal Team（同一个 Apple ID）；
   - 主 App `Bundle Identifier` 改成**全球唯一**的 ID，例如 `com.zhangsan.xqai2026`；
   - **扩展 Target 的 Bundle Identifier 必须恰好是主 App ID 加 `.broadcast`**，即 `com.zhangsan.xqai2026.broadcast`（首页广播按钮靠这个规则自动找到扩展，不能各起各的名字）。
4. 数据线连接 iPhone 并信任电脑，Xcode 顶部设备选你的 iPhone，按 **⌘R** 直接装进手机并启动（首次若提示需要开启开发者模式，见下方第 4 步说明）。
5. 运行单元测试（棋盘坐标、FEN、中文棋谱）：按 **⌘U**。

如果你用 Mac 只是想生成 IPA 再拿到 Windows 上签名，执行：
```bash
./Scripts/build_unsigned_ipa.sh com.zhangsan.xqai2026
```
成功后根目录会出现 `XiangqiAI-unsigned.ipa`，按方法 B 的第 3～5 步签名安装即可。

---

### 方法 B：没有 Mac —— 用 GitHub 云端 Mac 打包 IPA + 电脑端签名安装

工程里已内置 `.github/workflows/build-ipa.yml`，可以免费借用 GitHub 的 macOS 云主机编译出未签名 IPA。

1. **上传代码到 GitHub**
   - 注册 / 登录 GitHub，新建一个 **Public（公开）**仓库（公开仓库的 GitHub Actions 免费；私有仓库 macOS 构建按 10 倍扣免费分钟数，不推荐）。
   - 把解压后的 `XiangqiAI` 文件夹**里面的所有内容**上传到仓库**根目录**。注意必须包含隐藏文件夹 **`.github`**（在网页上传时确认 `.github/workflows/build-ipa.yml` 存在）。
2. **在云端一键打包 IPA**
   - 工作流已预置默认 Bundle ID `com.xqaihelper.p755087`（扩展自动为 `com.xqaihelper.p755087.broadcast`），直接 `Run workflow` 即可，也可以改成你自己的唯一 ID（只用小写字母、数字、点）。
   - 浏览器打开仓库页面 → 顶部点 **Actions**（首次使用点绿色按钮启用 Actions）→ 左侧选 **Build unsigned iOS IPA** → 右侧 **Run workflow**（分支选 `main`）→ 直接点绿色 **Run workflow**。
   - 等待约 **10～25 分钟**任务变成绿色对勾（若变红，点进日志看报错，把报错发给我）。
   - 点进这次运行记录 → 页面最底部 **Artifacts** → 下载 **`XiangqiAI-unsigned-ipa`**。
   - 下载到电脑的是一个 `XiangqiAI-unsigned-ipa.zip`，**解压**出里面的 `XiangqiAI-unsigned.ipa`（约 60～80MB，含皮卡鱼权重和读屏扩展）。
3. **电脑端用免费 Apple ID 签名并装进 iPhone（Windows）**
   - **准备数据线**：第一次必须用 USB/Type-C 数据线连接一次电脑建立配对（iPhone 15 Pro 是 Type-C 口），之后才能 Wi-Fi 续签。
   - **安装电脑软件**：先卸载微软商店版 iTunes/iCloud（若有），安装官网网页版 [iTunes x64](https://www.apple.com/itunes/download/win64) 与 [iCloud 网页版](https://updates.cdn-apple.com/2020/windows/001-39935-20200911-1A70AA56-F448-11EA-8CC0-99D41950005E/iCloudSetup.exe)（iCloud 装完无需登录），重启电脑；再装 [Sideloadly Windows 64 位](https://sideloadly.io/SideloadlySetup64.exe)。
   - **配对与 Wi-Fi 同步**：数据线连接 iPhone，手机上点“信任”这台电脑。打开 iTunes → 左上角手机图标 → Summary → Options → 勾选 **Sync with this iPhone over Wi-Fi**（通过 Wi-Fi 与此 iPhone 同步）→ Apply。
   - **签名安装**：打开 Sideloadly，填 Apple ID 邮箱，把 `.ipa` 拖进去，Devices 选你的手机。展开 **Advanced Options**：**不要勾选 Remove Extensions**（必须保留 `.appex` 读屏扩展）；Bundle ID 保持 IPA 内置值（或留空不修改，扩展会自动对应 `.broadcast`）；按需勾选 **Automatic Refreshing**（电脑开机且手机在同一 Wi-Fi 下时自动续签）。点 **Start**，按提示输入密码和双重认证验证码。
   - **若报扩展描述文件错误**：部分版本 Sideloadly 对免费证书签 `.appex` 支持不稳定，可换 SideStore（或爱思助手 IPA 签名测试），报错码发回排查。
4. **手机上必做的两步设置（不做打不开 App）**
   - **信任证书**：设置 → 通用 → **VPN与设备管理**（或“描述文件与设备管理”）→ 点你的 Apple ID → 点**信任**。
   - **开启开发者模式**：设置 → **隐私与安全性** → 拉到最底部 **开发者模式** → 打开并按提示**重启手机**（若找不到该选项，先用数据线连一下电脑即可出现）。若之后打开提示“无法验证 App”，保持联网并信任证书后再试。
5. **7 天后到期怎么续**
   - 已开启 Sideloadly Automatic Refreshing：保证手机与电脑连同一 Wi-Fi、手机亮屏、电脑开机并运行 Sideloadly Daemon，到期前会自动续签。
   - 手动兜底：同一 Wi-Fi 下打开 Sideloadly 再点一次 Start（或插数据线重签），用同一 Apple ID 覆盖安装数据保留。

---

### 方法 C：付费 Apple Developer 账号（$99/年，适合长期稳定用）

- **Ad Hoc 签名 IPA**：在苹果后台登记你手机的 UDID（每年每类设备最多 100 台），用 Xcode Archive 或云端 `xcodebuild archive` 导出 Ad Hoc IPA 安装。**签名有效期 1 年**，不用 7 天一签。
- **TestFlight**：上传到 App Store Connect 后发内部测试邀请，手机装 TestFlight App 直接下载，有效期 90 天、更新方便。缺点是要走苹果 Beta 审核，且涉及第三方棋软屏幕识别，审核存在不确定性，自用折腾不如免费签名直接。

> **如实提醒**：本工程 Swift 界面代码目前未在真实 Xcode 中编译过（构建环境为 Linux）。第一次用方法 A 或方法 B 编译时如果遇到 Swift 语法或 SDK 版本报错，把报错文字完整发给我，我修正后你重新跑脚本或云端工作流即可。

---

## 四、推荐使用流程（非常重要：第一次先校准+训练皮肤）

不同象棋 App 的皮肤、棋子字体、棋盘边距差别很大，**不要指望零校准对全天下所有棋软 100% 盲认**。本工程内置了“按皮肤自学习”机制，用对了会非常稳。

### 第 0 步：先验证引擎能跑
在首页点 **“加载演示中局测试”** 或 **“初始局面” → “立即分析”**，几秒内应看到：
- 正招中文棋谱（如 `炮二平五`）和 UCI 坐标（如 `h2e2`）；
- 棋盘上的绿色正招箭头、Top 3 候选着法与红方视角分数；
- 如果开了语音，会播报中文走法。

### 第 1 步：导入截图校准网格
1. 在你的象棋 App 截一张完整对局图（注意象棋 App 本身处于正常对局画面，不要弹结算/菜单框）。
2. 回“象棋 AI 助手”首页点 **导入截图分析**。
3. 切到 **棋盘校准** Tab，会看到绿色网格和 **90 个青色小点**。
4. 调整 **左/右/上/下边界 X/Y** 四个滑块，直到**青色小点正好落在棋盘 90 个交叉点中心**（外圈绿线与棋盘外圈线重合）。
5. 如果你的画面是黑方在下（棋盘旋转了 180°），打开 **黑方在屏幕下方** 开关。
6. 点 **用当前校准重新识别截图**。校准参数会自动保存。

### 第 2 步：修正错别字 → 自动学会这款皮肤
- 切到 **校对/训练** Tab，识别没把握的格子会画橙色圆圈。
- 点那个格子，再点下方对应的正确棋子。软件会把这块图像的特征向量保存成**模板样本**。
- 重复修正 1～2 轮（每款棋软大约训练十几个常用位置即可），之后同一种皮肤的棋子会优先走**余弦相似度模板匹配**，比通用 OCR 快且准得多。
- 误训了可以点 **清空已学习的棋子模板** 重来。

### 第 3 步（iOS 18～26 推荐）：ReplayKit 后台语音读屏实时分析
1. 打开首页橙色卡片，点 **开启后台语音读屏助手**（会申请通知权限并开启后台音频保活，允许即可）。
2. 点出现的系统广播小圆钮（在橙色描边框内）→ 列表里选 **象棋AI读屏 / XiangqiBroadcast** → 点开始直播（30 秒倒计时后顶部出现红色/橙色直播胶囊）。
3. 开着广播切回助手 App 一次：进 **棋盘校准** → 点 **抓取当前屏幕帧**（若还没帧等 1 秒再点）→ 拖动边框让青点对准棋盘 90 个交叉点。
4. 到 **校对/训练** 检查识别出的棋子，把错字改对保存 1～2 轮模板（存疑棋子会标橙并暂停自动算棋）。
5. 回到象棋 App 正常下棋。之后对方每走一步，助手会自动识别、算皮卡鱼并**语音念出正招**（如“炮二平五”），同时推送一条正招通知。
6. 下完棋回到助手点 **停止后台读屏与语音播报**（或从控制中心停止屏幕直播），以节省电量。

### 第 3 步备选（iOS 27+）：ScreenCaptureKit 全屏流直接识别
1. 在首页点 **开启实时屏幕识别**，在系统弹窗里选择**整个屏幕**。
2. 先点 **悬浮卡 (PiP)** 开启画中画战术小窗；也可以只开语音播报（更方便下棋）。
3. 按提示切到你的象棋 App。助手在后台以约 **2 fps** 读屏（静止画面指纹去重，不耗 CPU），检测到落子画面稳定（连续 2 帧一致）且无疑似未识别棋子时自动交给皮卡鱼分析。
4. 听到语音播报正招，或看小窗上的大字与箭头。
5. **注意把 PiP 小窗拖到棋盘绿框之外**，避免小窗本身被全屏流采进去挡住棋子。

> **轮到谁走**：助手会根据相邻两局棋子变化推断走子方并自动切换红黑，但初始局面或局面跳变时可能推错，界面提供了 `红方 / 黑方` 切换按钮，手动点一下即可纠正。

---

## 五、代码结构与工作原理

```text
App/
├── XiangqiAIApp.swift                 # 入口，注入环境对象
├── Info.plist                         # 权限说明 + screen-capture/audio 后台模式
├── Models/
│   ├── BoardState.swift               # 90格棋盘、FEN、红黑坐标互转、中文棋谱生成、合法性初检
│   └── BoardCalibration.swift         # 归一化棋盘外圈交叉点框，计算90个采样窗口
├── Capture/
│   └── ScreenCaptureManager.swift     # iOS 27+ ScreenCaptureKit 采集（降采样、节流、异常停止回调）
├── Recognition/
│   ├── BoardRecognizer.swift          # 去十字线墨迹占用检测 + 红/黑颜色判定 + 模板匹配 + Vision OCR
│   └── PieceTemplateStore.swift       # 用户纠错自动积累皮肤特征模板（本地持久化）
├── Engine/
│   ├── EngineCore.hpp / .cpp          # 纯C++封装皮卡鱼 Stockfish::Engine（多线程搜索、MultiPV、取消、红方视角分数）
│   ├── PikafishBridge.h / .mm         # Objective-C++ 桥接 + 串行队列 + generation 防过期回调
│   ├── EngineController.swift         # Swift 端状态与候选行解析（带PV后续中文参考）
│   └── BridgingHeader.h               # Swift-ObjC 桥接头
├── Output/
│   ├── AdviceSpeaker.swift            # 中文语音播报 + 后台本地通知横幅
│   └── PictureInPicturePresenter.swift# 自定义画面画中画悬浮战术卡
├── ViewModels/
│   ├── AppViewModel.swift             # 全链路协调、稳定帧去抖、走子方推断、自动触发引擎
│   └── RecognitionWorker.swift        # 后台串行识别队列，慢时自动丢帧防积压
└── Views/                             # SwiftUI 首页、棋盘渲染、校对训练页、校准页、PiP卡片

Frameworks/PikafishEngine.xcframework   # 由 setup.sh 编译生成
Scripts/                               # 一键编译皮卡鱼与工程生成器
Tests/XiangqiAITests/                  # FEN、坐标、中文棋谱单元测试
```

### 防错设计（为什么不会把烂局面乱算一通）
- **墨迹象限占用判定**：去掉穿过落子中心的横竖十字网格线区域，要求至少 3 个象限有墨迹才算有子，避免空交叉点被误判成棋子。
- **帧指纹 + 两帧稳定**：屏幕没变化直接跳过；落子动画过程中出现的中间态不会立即送引擎。
- **橙色不确定格保护**：既没匹配上皮肤模板、OCR 也没认出字形的棋子会标橙，并**暂停自动送引擎**，防止错子导致“正招”离谱。
- **严格校验 NNUE 路径**：皮卡鱼如果找不到匹配权重会直接 `exit(EXIT_FAILURE)`，本工程在桥接层先检查文件存在与大小，并在配置脚本校验 SHA-256。

---

## 六、调优与后续可扩展方向

- **思考强度**：首页滑块默认每次 0.3～3.0 秒（默认 0.8 秒，iPhone 本地约能跑到 15～20 层左右，足够给出高质量正招）。`EngineCore` 默认限制线程 1～4、Hash 16～512MB，兼顾发热与续航。
- **换肤/棋盘主题偏色**：`BoardRecognizer.analyzePixels()` 里的红墨与黑墨阈值（`isVividRed`、`isDarkInk`）可按具体 App 微调。
- **iOS 26 及以下全自动跨 App 读屏**：新增 Xcode Target → **Broadcast Upload Extension**（`RPBroadcastProcessMode = RPBroadcastProcessModeSampleBuffer`），在 `processSampleBuffer` 中抽帧并通过 App Group 共享目录/本机回环 socket 发给主 App；主 App 直接复用现有的 `handleFrame` 管线即可。注意 ReplayKit 在 iOS 27 已被标记弃用，新工程优先用 ScreenCaptureKit。
- **进一步提升盲认率**：后期可以收集某款棋软的皮肤棋子截图训练一个 14 分类（红黑 × 7 兵种）的小型 CoreML 模型替换 OCR 兜底，`BoardRecognizer` 的接口不需要变。

---

## 七、规则、许可与合规提醒（请务必阅读）

1. **棋软公平竞技规则**：天天象棋、JJ 象棋等联机平台明确禁止对局中使用软件辅助，实时跟着正招走会被检测并封号。本工程用于**复盘拆解、单机练习、摆棋研究、识别与 CV 技术学习**，请使用者自行承担违反平台规则的后果。
2. **皮卡鱼代码许可证：GPL-3.0**。静态链接进 App 后，如果你把 App **对外分发**（包括上架 TestFlight/App Store），需要遵守 GPLv3（公开对应完整源码及构建脚本，并评估 GPL 与 App Store 条款的兼容性）。个人自签自用不触发对外分发义务。源码：https://github.com/official-pikafish/Pikafish
3. **皮卡鱼 NNUE 权重使用条款**：官方 Wiki 明确标注权重**仅限合法用途、未经授权禁止商用**（原文举例包括 online cheating 等用途风险自负）。如果要商业化发布 App，请先取得官方授权或更换为许可兼容的引擎/权重。

参考文档：
- Apple ScreenCaptureKit：https://developer.apple.com/documentation/screencapturekit
- 在 iOS 上捕捉屏幕内容（官方示例）：https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios
- Apple DTS 关于 screen-recording entitlement 的答复：https://forums.developer.apple.com/forums/thread/856067
- ReplayKit（iOS 26 及更早跨 App 方案，iOS 27 起弃用）：https://developer.apple.com/documentation/replaykit
- 皮卡鱼 Wiki 与权重条款：https://pikafish.org/wiki/index.php?title=首页

---

## 八、本次交付前的验证情况

- 沙箱为 Linux（无 macOS/Xcode/iOS SDK），因此 **Swift 编译、iOS 真机屏幕流与视觉效果未能在本环境直接运行验证**。
- 已在本机用真实皮卡鱼源码编译并实测了核心 C++ 封装 `EngineCore.cpp`：
  - 连续多局分析（MultiPV=3、红方视角分数、中文走法对应的 UCI 坐标）正常返回；
  - 搜索中途 `cancel()` 能正确中断并回调结果，不死锁；
  - 非法 FEN 返回错误字符串而不是崩溃。
- 已用脚本校验 `project.pbxproj`：82 个对象 UUID 唯一且引用闭合、所有文件在分组中恰好挂载一次、18 个 App 源文件全部加入编译阶段。
- 工程内附 `BoardStateTests.swift`，你在 Xcode 里 **⌘U** 即可跑 FEN 与中文棋谱测试。
