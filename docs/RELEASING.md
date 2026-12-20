# 发布 macOS 客户端

## 本地打包（不需要 Apple 开发者账号）

```bash
./Scripts/make-dmg.sh                              # 版本号默认取 build-app.sh 里的值
DEMO_STUDIO_VERSION=0.4.1 ./Scripts/make-dmg.sh    # 指定版本号
```

产物在 `dist/`：

- `DemoStudio-<版本>-macOS.dmg`：通用二进制（Apple 芯片 + Intel），内含 App、「应用程序」快捷方式和《安装说明.txt》
- `DemoStudio-<版本>-macOS.dmg.sha256`：校验和

这个 DMG 使用临时签名（ad-hoc），没有经过 Apple 公证。用户第一次打开时 macOS 会拦截，需要到「系统设置 › 隐私与安全性」底部点「仍要打开」。之后正常使用；每次升级到新版本需要重新授权一次屏幕录制。

把 DMG 上传到 GitHub Release（网页上「Draft a new release」拖进去，或 `gh release create v0.4.1 dist/*`）就能给用户下载。

## 自动发布（GitHub Actions）

推送形如 `v0.4.1` 的标签会运行 `.github/workflows/release-macos.yml`，也可以在 Actions 页面手动对已有标签重跑。

- **配置了下面全部 secrets**：用 Xcode 归档通用版本，Developer ID 签名，提交 Apple 公证并 staple，发布 DMG、ZIP 和 SHA-256。用户打开时不会有任何警告。
- **没有配置**：工作流给出警告，改用 `Scripts/make-dmg.sh` 打临时签名的 DMG 发布，用户首次打开需按上面的步骤允许。

| Secret | 内容 |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12_BASE64` | Base64 编码的 Developer ID Application `.p12` 证书 |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | 导出 `.p12` 时设置的密码 |
| `APPLE_TEAM_ID` | Apple Developer Team ID |
| `APPLE_NOTARY_KEY_BASE64` | Base64 编码的 App Store Connect API `.p8` 密钥 |
| `APPLE_NOTARY_KEY_ID` | App Store Connect API Key ID |
| `APPLE_NOTARY_ISSUER_ID` | App Store Connect Issuer ID |

签名流程使用仓库里的 `DemoStudio.xcodeproj`。新增或删除源文件后，先运行 `./Scripts/generate-xcodeproj.sh` 重新生成并提交。

`Scripts/create-signing-identity.sh` 生成的本地自签名证书只用于开发（让屏幕录制授权在重新编译后不失效），Gatekeeper 不信任它，不能用来分发。

用户要求 macOS 14 或更新版本，首次使用时按提示授予屏幕录制、摄像头、麦克风和语音识别权限。
