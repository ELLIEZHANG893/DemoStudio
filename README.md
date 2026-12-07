# Demo Studio

面向内容创作者的 macOS 原生录屏与演示剪辑工具。支持自动点击缩放、录制时成片预览、窗口/区域采集、背景画布、录后画中画讲解、字幕编辑和 MP4 导出。

全屏、应用窗口或自定义区域录制，可叠加摄像头画中画、跟随鼠标点击推近镜头，混入麦克风与系统音频。录制结束后可裁剪片段、补录摄像头讲解、修改自动生成的时间轴字幕，再导出 H.264 + AAC MP4。录屏保存到 `~/Movies/DemoStudio/`。

## 下载客户端

首次正式发布并完成 Apple Developer ID 签名与公证后，可从 [GitHub Releases](https://github.com/ELLIEZHANG893/DemoStudio/releases/latest) 下载通用架构 DMG 或 ZIP。安装包适用于 Apple silicon 和 Intel Mac，要求 macOS 14 或更高。发布配置见 [macOS Releases](docs/RELEASING.md)。

## 环境要求

- macOS 14 或更高（`SCContentFilter.pointPixelScale` 需要 macOS 14）
- Xcode 或 Command Line Tools

## 构建与安装

> **要上架 Mac App Store？** 见 [docs/APP_STORE.md](docs/APP_STORE.md)。用 Xcode Archive，不要只用下面的本地自签安装脚本。

首次准备本地签名身份（只需一次，见下文「为什么需要签名身份」）：

```bash
./Scripts/create-signing-identity.sh
```

然后构建：

```bash
./Scripts/build-app.sh
```

编译 release 版本，组装 `DemoStudio.app`，带 App Sandbox entitlements 签名，然后安装到 `/Applications`（不可写时退回 `~/Applications`）。此脚本用于本机开发；公开分发请通过 GitHub Release 工作流使用 Developer ID 签名与 Apple 公证。

常用选项：

```bash
./Scripts/build-app.sh --debug        # 调试版本
./Scripts/build-app.sh --no-install   # 只生成 build/DemoStudio.app
./Scripts/build-app.sh --universal    # arm64 + x86_64 通用二进制
```

### 用 Xcode 打开（App Store / 正式签名）

```bash
./Scripts/generate-xcodeproj.sh
open DemoStudio.xcodeproj
```

在 `Packaging/Config.xcconfig` 填入 `DEVELOPMENT_TEAM` 后即可 Archive 上传。

## 首次运行需要授权

屏幕录制属于 macOS 的 TCC 权限，必须手动授权：

1. 打开 Demo Studio，点击「请求授权」
2. 在系统弹窗或「系统设置 → 隐私与安全性 → 屏幕录制」中勾选 Demo Studio
3. **重新启动 Demo Studio**，权限才会生效（这是 macOS 的机制，不是应用的问题）

摄像头是另一项独立权限，但行为比屏幕录制友好：打开「摄像头画中画」开关时会弹窗询问，授权后立即生效，不需要重启。

麦克风同理：打开「麦克风」开关或开始录制时会询问，授权后立即生效。系统音频不走单独的麦克风权限，它依赖屏幕录制权限（系统设置里对应「录屏与系统录音」）。

生成字幕还需要「语音识别」权限；第一次点「生成字幕」时会弹窗，也可在系统设置里勾选。

### 为什么需要签名身份

macOS 记录 TCC 授权时，绑定的不是应用名或 Bundle ID，而是代码签名的「指定要求」（designated requirement）。临时签名（ad-hoc）的指定要求长这样：

```
designated => cdhash H"dbb2b2291ae086a136329003d29c534bc0c182ec"
```

`cdhash` 是可执行文件内容的哈希，只要改一行代码重新编译就会变，于是系统认为这是另一个程序，授权随之失效。此时「系统设置」里的开关看起来仍然是开着的，实际却不生效——这个界面表现极具误导性，很容易误判成应用的 bug。

用证书签名后，指定要求改为绑定证书：

```
designated => identifier "com.demostudio.recorder" and certificate root = H"51f8a308..."
```

证书不随编译变化，因此**授权一次即可，之后任意次重新编译都不用重新授权**。

`Scripts/create-signing-identity.sh` 会签发一张仅用于本地开发的自签名证书，放在独立的 `demostudio-signing` 钥匙串里（不碰登录钥匙串），钥匙串密码随机生成并存于 `~/.config/demostudio/signing-keychain-password`。这张证书不被 Gatekeeper 信任，不能用于分发；对外分发需要 Apple Developer ID 证书并公证。

重复运行这个脚本是安全的：它会先试着用现有身份签名来判断身份是否已存在，绝不会签发第二张证书——那会改掉指定要求，把已有授权作废。注意 `security find-identity -v` **不会**列出这张证书，因为那里的「有效」指能链接到受信任的根证书，自签名证书永远不满足；`codesign` 照常接受它。

从 ad-hoc 切换到证书签名时，指定要求变了一次，所以需要清掉旧记录以拿到干净的授权提示：

```bash
tccutil reset ScreenCapture com.demostudio.recorder
tccutil reset Camera com.demostudio.recorder
tccutil reset Microphone com.demostudio.recorder
```

## 界面流程

设置分 5 步走，一屏一件事：录制范围 → 摄像头画中画 → 点击放大跟随 → 音频 → AI 字幕，最后进入录制页。顶部的圆点既是进度也是导航，点已完成的步骤可以直接跳回去；只有第 1 步是必答的（画中画要以录制范围为参照），所以从第 2 步起随时可以「跳过剩下的，直接去录制」。

录制页只放三样东西：当前设置摘要（带「调整」入口）、计时器和录制按钮，录完后再多一块字幕结果。录制期间设置入口禁用——参数在写帧时就烧进画面了，中途改会让预览和成片不一致。

之所以不是一个长表单：窗口用的是 `.windowResizability(.contentSize)`，高度跟着内容走，既不能缩放也不能滚动。所有设置堆在一页时，窗口会长到 1000 pt 以上，在 900 pt 高的屏幕上录制按钮直接掉到屏幕外，点不到。现在最高的一步（画中画全展开）约 620 pt，留了足够余量。

## 音频

麦克风与系统音频默认都开。两者会混进同一条 AAC 音轨，麦克风增益略高（约 1.25×），系统音略低（约 0.85×），方便解说盖过背景声。

- **系统音频**：由 ScreenCaptureKit 的 `capturesAudio` 采集，与画面共用屏幕录制权限
- **麦克风**：由 `AVCaptureSession` 采集；仅开麦克风时按采样时钟写轨，与系统音同时开时则以系统音频块为时钟，从麦克风环形缓冲里取对齐帧再混合

## AI 字幕

设置的第 5 步是「AI 字幕」。默认开启「录完后自动生成」：只要录制时打开了麦克风，停止录制后会自动识别。

流程：

1. 从 MP4 抽出音轨
2. 用系统语音识别（优先中文，设备端失败则回退网络）分段转写
3. 写成同名 `.srt`
4. 再烧录成 `原文件名-字幕.mp4`

也可手动点「重新生成字幕」。识别依赖人声，录像请尽量超过 2 秒。

## 录制范围

「范围」切到「自定义区域」会弹出全屏遮罩：拖动框选，松手确认，Esc 或原地单击取消。取消不会清掉已有的选区。选好后界面显示区域尺寸，可以「重新选择」。

区域录制走 `SCStreamConfiguration.sourceRect`，由 ScreenCaptureKit 在采集侧裁剪，而不是录整屏再后期裁掉，所以不会浪费编码带宽。

坐标系是这里唯一的坑：`sourceRect` 用**左上**原点、y 向下，而 AppKit 屏幕坐标用左下原点、y 向上。`CaptureRegion` 负责这层转换，方向是实测确认的——把 `sourceRect` 的 y 设为 0 截图，拿到的是菜单栏而不是 Dock。

## 摄像头画中画

打开开关后，屏幕上会出现一个置顶的悬浮预览窗口，同时录制时把同一画面合成进视频。可调项：

| 设置 | 取值 |
| --- | --- |
| 大小 | 50 - 300 pt |
| 位置 | 四角预设，或直接拖动 |
| 形状 | 圆形 / 圆角矩形 |
| 装饰 | 白边、阴影，各自可关 |
| 镜像 | 默认开启，符合自拍视角习惯 |

位置以**录制区域**为参照存成归一化坐标（0-1，原点左下），不是四角枚举也不是像素偏移。这样换分辨率、改气泡大小、切换录制区域，位置都保持原来的相对关系；选了区域之后画中画会落在区域内，而不是跑到屏幕角上。

直接拖动屏幕上的气泡即可摆到任意位置，靠近标准边距时会吸附，越界会被限制在录制区域内。四角按钮是快捷预设；拖离预设后位置选择器显示「自定义」，它是状态指示而非可选项。

样式和位置只在空闲时可改。录制一旦开始，这些参数已经烧进画面，中途修改会让预览和录制结果不一致，所以界面会禁用它们，同时气泡恢复点击穿透，避免挡住演示中的操作。

画中画支持美颜与打光（默认约 45% / 40%），预览与成片走同一套 Core Image 滤镜：美颜是轻度磨皮混合，打光是提亮阴影 + 暖色补光。

### 悬浮预览为什么不会被录进去两次

预览窗口本身在屏幕上，如果被 ScreenCaptureKit 当作屏幕内容捕获，加上合成的那一份，画面里就会出现两个头像。代码里用了两道互相独立的防线：

- `NSWindow.sharingType = .none`，让窗口对所有截屏与录屏 API 隐身
- `SCContentFilter(display:excludingWindows:)` 按 `CGWindowID` 显式排除该窗口

### 为什么是录制时实时合成

摄像头画面在录制过程中就被合成进每一帧，而不是分轨录制、导出时再合成。代价是画中画的位置和尺寸固定在成品里，事后改不了。

这样取舍是因为合成逻辑本身与合成时机是解耦的：`FrameCompositor` 只负责「把一帧画成最终样子」，`ScreenRecorder` 通过一个取帧闭包拿摄像头数据，并不知道数据从哪来。等编辑器阶段需要「录完再调整画中画」时，改动是给 `CameraCapture` 加一个独立的 `AVAssetWriter`、把 `FrameCompositor` 挪到导出流程里复用，属于增量扩展而非重写。

## 点击放大跟随

在设置的第 3 步打开「跟随鼠标点击推近镜头」后，录制时**点一下推近到那里，再点一下回到全屏**——镜头进出由点击控制，不靠计时器。可调项：

| 设置 | 取值 | 含义 |
| --- | --- | --- |
| 倍数 | 1.2 - 4× | 2× 表示只取画面正中一半宽高的区域 |
| 速度 | 0.15 - 1.5 s | 一次推近或平移大致走多久 |
| 超时也自动回到全屏 | 默认关 | 兜底用，开启后可设 1 - 15 s |

放大期间按住拖动，镜头会跟着走，所以拖窗口、划选文字都能被跟上。点在录制范围之外的位置会被忽略——那块内容本来就不在成片里，追过去只会把镜头顶到边上。

双击算一次操作。双击的第二下按「拖动」上报而不是「点击」，否则打开文件夹、双击选词这种动作会让镜头一推一退地抽一下。判定阈值直接取系统的 `NSEvent.doubleClickInterval`。

默认不自动拉回，是因为计时器在讲解中途突然拉远比多点一下更糟；需要兜底的话再打开那个勾选框。

实现上每帧只是换了个取景框：`ZoomFollower` 根据点击算出一个裁切矩形，`FrameCompositor` 把它放大填满整帧。缩放只作用于屏幕画面，画中画是叠加层，尺寸和位置不受影响。镜头运动用指数趋近（`1 - exp(-Δt/τ)`）而不是固定时长的关键帧动画：它天然帧率无关，而且中途改目标不需要额外记账，这正是「还没推到位就去改目标」不会出问题的原因。时间基准取每帧自己的 PTS 而不是墙上时钟，掉帧也不会让运动变形。

「该不该推近」和「推到哪了」是分开的两个量：点击只翻转前者（`isPushedIn`），后者去追它。这样点击处理里不需要知道当前动画进行到哪一步。

### 为什么不用全局事件监听

识别点击靠的是轮询鼠标按键状态（`NSEvent.pressedMouseButtons`，120 Hz），不是 `NSEvent.addGlobalMonitorForEvents`。全局事件监听需要「辅助功能」权限，而 App Sandbox 明确禁止；按键状态和光标位置属于设备状态，无需任何 TCC 授权。代价是理论上可能漏掉极短的点击，但 8 ms 的轮询间隔比任何真实点击都短。

轮询拿到的是「按键此刻是否按下」，所以 `ClickMonitor` 自己做边沿检测：只有从松开变成按下才算一次点击，之后每次轮询都算拖动。少了这一步，一次点击会被当成十几次，镜头会疯狂开关。

跟画中画一样，放大是录制时就烧进文件的，事后关不掉。

## 为什么不用 SwiftPM 构建

`Scripts/build-app.sh` 直接调用 `swiftc`，没有走 `swift build`。因为本机 Command Line Tools 自带的 SwiftPM 是坏的：`ManifestAPI/libPackageDescription.dylib` 里缺少 `Package` 类的符号，任何清单都会链接失败。

仓库里保留了 `Package.swift`，装了完整 Xcode 之后可以 `open Package.swift` 直接在 Xcode 里开发，届时 SwiftUI Preview 和 Instruments 都可用。

同一套 Command Line Tools 还有另一个已知问题：`/Library/Developer/CommandLineTools/usr/include/swift/` 下曾同时存在 `module.modulemap`（旧版残留）和 `bridging.modulemap`，两者重复定义 `SwiftBridging` 模块，导致任何 Swift 代码都编译不过。已通过把旧文件改名为 `module.modulemap.bak` 解决。

## 项目结构

```
Sources/DemoStudio/
├── App/DemoStudioApp.swift            # @main，窗口场景与激活策略
├── Composition/
│   ├── FrameCompositor.swift          # Core Image 逐帧合成：裁切放大 + 画中画
│   └── ZoomFollower.swift             # 点击 → 裁切矩形的镜头运动
├── Recording/
│   ├── ScreenRecorder.swift           # SCStream + AVAssetWriter 录制核心
│   ├── RecordingSettings.swift        # 分辨率、帧率、录制区域
│   ├── CaptureRegion.swift            # 区域坐标系换算
│   ├── AudioCaptureSettings.swift     # 麦克风 / 系统音频开关与增益
│   ├── AudioMixer.swift               # 双源混音写入 AAC
│   ├── MicrophoneCapture.swift        # AVAudioEngine 麦克风环形缓冲
│   ├── CameraCapture.swift            # AVCaptureSession 取帧
│   ├── CameraOverlaySettings.swift    # 画中画几何与样式
│   ├── ZoomFollowSettings.swift       # 点击放大的倍数、保持与速度
│   ├── ClickMonitor.swift             # 无需授权的鼠标按键轮询
│   ├── ScreenPermission.swift         # 屏幕录制 TCC 权限
│   ├── CameraPermission.swift         # 摄像头 TCC 权限
│   └── MicrophonePermission.swift     # 麦克风 TCC 权限
├── Support/
│   ├── OutputLocation.swift           # 输出路径与文件命名
│   └── RecordingError.swift
└── UI/
    ├── RecorderView.swift              # 分步向导 + 录制页
    ├── RecorderViewModel.swift
    ├── SetupStep.swift                 # 设置步骤的顺序与标题
    ├── CameraBubbleWindow.swift       # 置顶悬浮预览，支持拖动
    └── RegionSelectionController.swift # 区域框选遮罩
```

录制走 `SCStream` + `AVAssetWriter` 而不是 macOS 15 的 `SCRecordingOutput`，因为每帧需要合成缩放、画中画、背景画布并同步输出实时预览。

录制帧会先放入固定 16:9 画布，再由 `FrameCompositor` 合成背景、点击缩放与同步摄像头画面。相同的合成帧会送到浮动预览窗口和 MP4 writer。录后编辑使用 AVFoundation 混合屏幕视频、补录画中画/麦克风音轨、时间范围和字幕。

## 开发路线

| 阶段 | 内容 | 状态 |
| --- | --- | --- |
| Phase 1 | 基础录屏器 | 完成 |
| Phase 2 | 摄像头画中画 | 完成 |
| — | 区域录制、画中画自由拖动 | 完成（提前实现） |
| Phase 3 | 麦克风与系统音频 | 完成 |
| Phase 4 | AI 字幕 | 完成 |
| — | 点击放大跟随 | 完成（提前实现） |
| Phase 5 | 录后剪辑、画中画补录、字幕时间线与 MP4 导出 | 开发中 |
| Phase 6 | GitHub Releases 客户端分发与 Apple 公证 | 凭据配置后可发布 |
