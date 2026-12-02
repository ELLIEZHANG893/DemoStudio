# Mac App Store 上架清单

Demo Studio 已按 **App Sandbox** 改造：无外部 `ffmpeg` / `whisper` 进程，音频与字幕仅用系统框架。

## 你需要准备的

1. **Apple Developer Program**（付费账号）
2. 在 [App Store Connect](https://appstoreconnect.apple.com) 创建 macOS App
3. 决定正式 **Bundle ID**（默认 `com.demostudio.recorder`，建议改成你自己的域名反向）
4. 准备截图、描述、关键词、隐私政策 URL（若审核要求）

## 本地一步步

### 1. 填 Team ID

编辑 `Packaging/Config.xcconfig`：

```
DEVELOPMENT_TEAM = 你的10位TeamID
```

如需改 Bundle ID，同时改：

- `Packaging/Config.xcconfig` → `PRODUCT_BUNDLE_IDENTIFIER`
- `Packaging/Info.plist` → `CFBundleIdentifier`
- `project.yml` → `PRODUCT_BUNDLE_IDENTIFIER`
- 然后重新运行 `./Scripts/generate-xcodeproj.sh`

### 2. 生成并打开 Xcode 工程

```bash
./Scripts/generate-xcodeproj.sh
open DemoStudio.xcodeproj
```

在 Xcode 里确认：

- Signing & Capabilities：Team 已选中，**App Sandbox** 已启用  
- Capabilities 应包含：Camera、Microphone、Outgoing Network、Movies folder（read/write）

### 3. 沙盒下自测（必须）

用 Xcode Run（不要只用旧的 `/Applications` 自签包）完整测一遍：

- [ ] 屏幕录制授权后能出画面  
- [ ] 摄像头画中画  
- [ ] 麦克风 + 系统音频有声  
- [ ] 录完写入 `~/Movies/DemoStudio/`  
- [ ] 语音识别权限弹窗 + 生成 SRT / `-字幕.mp4`（有声）

本地脚本构建也会带上 entitlements：

```bash
./Scripts/build-app.sh
```

上架请以 **Xcode Archive** 为准。

### 4. Archive 并上传

1. Xcode 菜单：**Product → Destination → Any Mac**  
2. **Product → Archive**  
3. Organizer → **Distribute App** → **App Store Connect**  
4. 或使用导出选项：`Packaging/ExportOptions-AppStore.plist`

### 5. App Store Connect / 审核注意

| 项 | 说明 |
|----|------|
| 权限文案 | Info.plist 已含摄像头 / 麦克风 / 语音识别说明 |
| 屏幕录制 | 无单独 entitlement，靠 TCC；审核备注里说明用途（内容创作演示录制） |
| 隐私营养标签 | 说明是否收集数据；当前不向开发者服务器上传音视频 |
| 语音识别 | 可能走 Apple 云端识别，需网络 client entitlement（已开） |
| 最低系统 | macOS 14+ |
| 年龄分级 | 按实际内容选 |

建议在审核备注写清：

> Demo Studio records the user’s screen (and optional camera/microphone) locally to produce demo videos with optional on-device/cloud speech captions. Media stays on device unless the user shares the exported file.

## 沙盒能力一览（`Packaging/DemoStudio.entitlements`）

- `app-sandbox`
- `device.camera` / `device.microphone`
- `network.client`（Speech 网络识别）
- `assets.movies.read-write`（`~/Movies/DemoStudio`）
- `files.user-selected.read-write`（Finder 选文件）

## 仍不能自动完成的部分

- 注册开发者账号与付款  
- App Store Connect 元数据、截图、提审点击  
- 若 Bundle ID 已被占用，需更换并重建 App ID  

完成 Team ID 与自测后，即可 Archive 上传提审。
