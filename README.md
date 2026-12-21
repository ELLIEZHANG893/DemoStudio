# Demo Studio

面向内容创作者的 macOS 原生录屏工具，交互参照 Screen Studio：**先录原始素材，再在编辑器里随时调整所有效果**。

- 一键录制：⌘⇧2 呼出底部悬浮工具条，选屏幕 / 窗口 / 区域，3 秒倒计时开录，再按 ⌘⇧2 结束
- 自动镜头：根据点击自动生成平滑推近 / 跟随光标的缩放片段，可在时间轴上拖动、调整、删除
- 高清光标：光标单独记录，编辑时可放大、平滑轨迹、加点击波纹、静止自动隐藏
- 精致画布：8 款壁纸 / 纯色 / 自定义图片背景，留白、圆角、阴影可调
- 摄像头：单独录成一轨，事后可改位置、大小、形状、美颜打光，也能录完再补录讲解
- 字幕：语音识别自动生成，逐条编辑文字与时间，导出时烧录并可附带 SRT。可选本机 Whisper 高精度识别（首次使用下载约 575 MB 模型，中英混说的产品名基本不会认错），也可以用系统自带的语音识别
- 导出：720p – 4K、30 / 60 fps 的 H.264 MP4

## 下载安装

从 [GitHub Releases](https://github.com/ELLIEZHANG893/DemoStudio/releases/latest) 下载 `DemoStudio-<版本>-macOS.dmg`，打开后把 **Demo Studio** 拖进「应用程序」。适用于 Apple 芯片和 Intel Mac，需要 macOS 14 或更新版本。

没有 Developer ID 签名的版本第一次打开会提示“无法验证开发者”：到「系统设置 › 隐私与安全性」页面底部点「仍要打开」即可（DMG 里附有《安装说明.txt》）。第一次录制时按提示允许「屏幕录制」，授权后重新打开一次 App。

## 使用流程

1. **新录制**：首页点「新录制」或在任何地方按 ⌘⇧2。屏幕底部出现工具条：
   - 屏幕 / 窗口 / 区域：窗口模式下把鼠标移到目标窗口上点击即可；区域模式拖框选择。Esc 取消
   - 摄像头、麦克风下拉选择设备；「系统声音」开关；⚙ 里设置分辨率、帧率、倒计时、光标模式、自动字幕、自动缩放
2. **录制中**：工具条缩成一个小胶囊，显示计时，可「完成 / 重录 / 丢弃」；菜单栏图标也显示时长，点它即可停止。工具条、倒计时、摄像头预览都不会被录进画面
3. **编辑器**：录完自动打开。左边实时预览，右边是外观 / 光标 / 缩放 / 摄像头 / 字幕五个面板，底部时间轴：
   - 黄色把手裁掉片头片尾
   - 紫色缩放块拖动改位置、拖边改时长、双击空白处新增；选中后在右侧改倍数、焦点（跟随光标或手动指定）
   - 字幕块点击跳转，在右侧逐条修改
   - 所有修改自动保存、可撤销（⌘Z / ⇧⌘Z）
4. **导出**：⌘E 选分辨率与帧率，默认导出到「影片 › DemoStudio › Exports」

### 编辑器快捷键

| 按键 | 作用 |
| --- | --- |
| 空格 | 播放 / 暂停 |
| ← / → | 逐帧，按住 ⇧ 每次 1 秒 |
| Z | 在播放头处添加缩放 |
| C | 在播放头处添加字幕 |
| I / O | 把播放头设为开头 / 结尾 |
| Delete | 删除选中的缩放或字幕 |
| ⌘Z / ⇧⌘Z | 撤销 / 重做 |
| ⌘E | 导出 |
| ⌘S | 立即保存 |

## 工程文件

每次录制生成一个 `.demostudio` 包（在 Finder 里显示为单个文件，双击用 Demo Studio 打开），存放在 `~/Movies/DemoStudio/`：

```
录屏 2026-12-16 10.07.00.demostudio/
├── project.json   # 清单：素材信息 + 全部编辑参数（EditState）
├── screen.mp4     # 原始屏幕画面（不含光标与任何效果）+ 混好的麦克风/系统音
├── camera.mov     # 摄像头（可选）
├── cursor.json    # 120 Hz 光标位置、点击、系统光标形状
├── cursors/       # 光标形状 PNG
├── assets/        # 自定义背景图等
└── thumbnail.jpg
```

编辑不改动素材文件，只改 `project.json`，所以任何效果都能随时回头调整。

## 架构

```
Sources/DemoStudio/
├── App/              # @main、菜单栏图标、全局快捷键 ⌘⇧2（Carbon RegisterEventHotKey）
├── Recording/        # RecorderModel 状态机；ScreenRecorder（SCStream → AVAssetWriter）
│                     # CursorRecorder（光标轮询）、CameraCapture（独立写 camera.mov）、混音
├── UI/
│   ├── HomeWindow    # 首页：新录制 + 工程库
│   └── Recording/    # 悬浮工具条、窗口选择器、倒计时、目标高亮
├── Project/          # 工程数据模型、读写、光标轨迹（平滑 / 跟随路径）、壁纸
├── Rendering/
│   ├── SceneRenderer # 单帧合成：背景 → 阴影 → 缩放后的屏幕 → 光标 → 圆角 → 摄像头 → 字幕
│   ├── ZoomPlanner   # 缩放片段求值（smootherstep 缓动、相邻片段平移衔接）+ 点击自动生成
│   ├── DemoCompositor# AVVideoCompositing：预览与导出共用同一个渲染器
│   └── ProjectExporter
├── Editor/           # 编辑器窗口：预览、时间轴、属性面板、导出面板
└── Subtitles/        # 语音识别（Apple Speech / Whisper）与 SRT

Vendor/
├── whisper.cpp/      # git submodule，编译成静态库（Metal）链接进主程序
└── CWhisper/         # module.modulemap，让 Swift 可以 import CWhisper
```

几个关键设计：

- **预览即成片**：编辑器的 `AVPlayer` 和导出的 `AVAssetExportSession` 都挂同一个自定义 `AVVideoCompositing`，内部调用同一个 `SceneRenderer`（Core Image + Metal），所见即所得。
- **统一时钟**：屏幕帧 PTS、`CACurrentMediaTime()` 采样的光标、摄像头（经 `CMSyncConvertTime` 换算）都落在主机时钟上，录完再统一减去起点。
- **光标不进画面**：录制时 `showsCursor = false`，光标靠 `NSEvent.mouseLocation` / `pressedMouseButtons` 以 120 Hz 轮询记录。这两个 API 读的是设备状态，不需要「辅助功能」权限，App Sandbox 下可用；全局事件监听则不行。编辑时再用临界阻尼弹簧平滑轨迹、按 4× 分辨率绘制光标，所以放大后依然清晰。
- **自己的窗口不进画面**：工具条、倒计时、摄像头预览设置 `sharingType = .none`，同时通过 `SCContentFilter` 按窗口 ID 排除。

## 从源码构建

需要 macOS 14+ 和 Xcode 或 Command Line Tools。

```bash
git submodule update --init --depth 1  # 拉取 whisper.cpp（build-app.sh 发现缺失时也会自动拉）
./Scripts/create-signing-identity.sh   # 只需一次：本地签名身份，避免每次编译都重新授权
./Scripts/build-app.sh                 # 编译并安装到 /Applications
```

第一次编译会先用 cmake 把 whisper.cpp 编成静态库（约半分钟，结果缓存在 `.build/whisper`）。没装 cmake 时，脚本会在 `.build/cmake-venv` 里用 pip 装一份私有副本，不会改动系统。

常用选项：`--no-install`（只生成 `build/DemoStudio.app`）、`--debug`、`--universal`（arm64 + x86_64）、`--adhoc`（临时签名，用于分发）。

### 打包给用户下载的 DMG

```bash
./Scripts/make-dmg.sh
```

生成 `dist/DemoStudio-<版本>-macOS.dmg`（通用二进制、临时签名，附安装说明）和对应的 `.sha256`。版本号用 `DEMO_STUDIO_VERSION=0.4.1 ./Scripts/make-dmg.sh` 指定。上传到 GitHub Release 即可供下载。

有 Apple Developer ID 时，推送 `v*` 标签会触发 `.github/workflows/release-macos.yml`，用 Developer ID 签名并公证，用户打开时不会有任何警告，见 [docs/RELEASING.md](docs/RELEASING.md)。上架 Mac App Store 见 [docs/APP_STORE.md](docs/APP_STORE.md)。

### 用 Xcode 打开

```bash
./Scripts/generate-xcodeproj.sh   # 新增或删除源文件后需要重新生成
open DemoStudio.xcodeproj
```

### 为什么开发时需要签名身份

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

## 为什么不用 SwiftPM 构建

`Scripts/build-app.sh` 直接调用 `swiftc`，没有走 `swift build`。因为本机 Command Line Tools 自带的 SwiftPM 是坏的：`ManifestAPI/libPackageDescription.dylib` 里缺少 `Package` 类的符号，任何清单都会链接失败。

仓库里保留了 `Package.swift`，但它还没有接入 whisper.cpp；在 Xcode 里开发请用 `DemoStudio.xcodeproj`（由 `project.yml` 生成，编译前会自动运行 `Scripts/build-whisper.sh`）。

同一套 Command Line Tools 还有另一个已知问题：`/Library/Developer/CommandLineTools/usr/include/swift/` 下曾同时存在 `module.modulemap`（旧版残留）和 `bridging.modulemap`，两者重复定义 `SwiftBridging` 模块，导致任何 Swift 代码都编译不过。已通过把旧文件改名为 `module.modulemap.bak` 解决。

## 第三方代码

- [whisper.cpp](https://github.com/ggml-org/whisper.cpp)（MIT）：本机 Whisper 语音识别。模型文件 `ggml-large-v3-turbo-q5_0.bin`（OpenAI Whisper，MIT）和 Silero VAD 模型（MIT）在首次使用时从 Hugging Face 下载，下载后会校验 SHA-256。
