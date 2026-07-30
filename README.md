# Demo Studio

面向内容创作者的 macOS 原生录屏工具。当前进度：**Phase 4 — AI 字幕**。

全屏或自定义区域录制，可叠加摄像头画中画，混入麦克风与系统音频，录完后可自动生成字幕，导出 H.264 + AAC MP4，保存到 `~/Movies/DemoStudio/`。

## 环境要求

- macOS 14 或更高（`SCContentFilter.pointPixelScale` 需要 macOS 14）
- Xcode 或 Command Line Tools

## 构建与安装

首次准备本地签名身份（只需一次，见下文「为什么需要签名身份」）：

```bash
./Scripts/create-signing-identity.sh
```

然后构建：

```bash
./Scripts/build-app.sh
```

编译 release 版本，组装 `DemoStudio.app`，签名，然后安装到 `/Applications`（不可写时退回 `~/Applications`）。

常用选项：

```bash
./Scripts/build-app.sh --debug        # 调试版本
./Scripts/build-app.sh --no-install   # 只生成 build/DemoStudio.app
./Scripts/build-app.sh --universal    # arm64 + x86_64 通用二进制
```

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

## 音频

麦克风与系统音频默认都开。两者会混进同一条 AAC 音轨，麦克风增益略高（约 1.25×），系统音略低（约 0.85×），方便解说盖过背景声。

- **系统音频**：由 ScreenCaptureKit 的 `capturesAudio` 采集，与画面共用屏幕录制权限
- **麦克风**：由 `AVCaptureSession` 采集；仅开麦克风时按采样时钟写轨，与系统音同时开时则以系统音频块为时钟，从麦克风环形缓冲里取对齐帧再混合

## AI 字幕

录制完成后会出现「生成字幕」按钮。流程是：

1. 从 MP4 抽出音轨
2. 用系统语音识别（优先中文，支持设备端识别）按约 50 秒分段转写
3. 写成同名 `.srt`
4. 再烧录成 `原文件名.字幕.mp4`

识别依赖录像里的人声，录制时请打开麦克风。精度取决于系统语音识别，不是云端大模型。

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

这样取舍是因为合成逻辑本身与合成时机是解耦的：`OverlayRenderer` 只负责「把摄像头帧画到屏幕帧上」，`ScreenRecorder` 通过一个取帧闭包拿摄像头数据，并不知道数据从哪来。等编辑器阶段需要「录完再调整画中画」时，改动是给 `CameraCapture` 加一个独立的 `AVAssetWriter`、把 `OverlayRenderer` 挪到导出流程里复用，属于增量扩展而非重写。

## 为什么不用 SwiftPM 构建

`Scripts/build-app.sh` 直接调用 `swiftc`，没有走 `swift build`。因为本机 Command Line Tools 自带的 SwiftPM 是坏的：`ManifestAPI/libPackageDescription.dylib` 里缺少 `Package` 类的符号，任何清单都会链接失败。

仓库里保留了 `Package.swift`，装了完整 Xcode 之后可以 `open Package.swift` 直接在 Xcode 里开发，届时 SwiftUI Preview 和 Instruments 都可用。

同一套 Command Line Tools 还有另一个已知问题：`/Library/Developer/CommandLineTools/usr/include/swift/` 下曾同时存在 `module.modulemap`（旧版残留）和 `bridging.modulemap`，两者重复定义 `SwiftBridging` 模块，导致任何 Swift 代码都编译不过。已通过把旧文件改名为 `module.modulemap.bak` 解决。

## 项目结构

```
Sources/DemoStudio/
├── App/DemoStudioApp.swift            # @main，窗口场景与激活策略
├── Composition/
│   └── OverlayRenderer.swift          # Core Image 逐帧合成画中画
├── Recording/
│   ├── ScreenRecorder.swift           # SCStream + AVAssetWriter 录制核心
│   ├── RecordingSettings.swift        # 分辨率、帧率、录制区域
│   ├── CaptureRegion.swift            # 区域坐标系换算
│   ├── AudioCaptureSettings.swift     # 麦克风 / 系统音频开关与增益
│   ├── AudioMixer.swift               # 双源混音写入 AAC
│   ├── MicrophoneCapture.swift        # AVAudioEngine 麦克风环形缓冲
│   ├── CameraCapture.swift            # AVCaptureSession 取帧
│   ├── CameraOverlaySettings.swift    # 画中画几何与样式
│   ├── ScreenPermission.swift         # 屏幕录制 TCC 权限
│   ├── CameraPermission.swift         # 摄像头 TCC 权限
│   └── MicrophonePermission.swift     # 麦克风 TCC 权限
├── Support/
│   ├── OutputLocation.swift           # 输出路径与文件命名
│   └── RecordingError.swift
└── UI/
    ├── RecorderView.swift
    ├── RecorderViewModel.swift
    ├── CameraBubbleWindow.swift       # 置顶悬浮预览，支持拖动
    └── RegionSelectionController.swift # 区域框选遮罩
```

录制走 `SCStream` + `AVAssetWriter` 而不是 macOS 15 的 `SCRecordingOutput`，因为需要逐帧介入以叠加摄像头画面、混入音频轨。

没开摄像头时，采集到的样本缓冲直接交给 writer，跳过一次色彩空间转换；开了摄像头才走 `AVAssetWriterInputPixelBufferAdaptor` 的合成路径。遮罩、描边、阴影只依赖设置与画面尺寸，在录制开始时一次性生成，每帧只做裁切、遮罩混合和两次叠加。

## 开发路线

| 阶段 | 内容 | 状态 |
| --- | --- | --- |
| Phase 1 | 基础录屏器 | 完成 |
| Phase 2 | 摄像头画中画 | 完成 |
| — | 区域录制、画中画自由拖动 | 完成（提前实现） |
| Phase 3 | 麦克风与系统音频 | 完成 |
| Phase 4 | AI 字幕 | 完成 |
| Phase 5 | AI 剪辑（静音/口癖/重复句） | 待开始 |
| Phase 6 | 社交平台导出预设 | 待开始 |
