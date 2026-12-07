# macOS Releases

Push a version tag such as `v0.3.0` to run `.github/workflows/release-macos.yml`. The workflow archives a universal arm64 + x86_64 app, signs it with Developer ID, submits it to Apple notarization, and publishes a DMG, ZIP, and SHA-256 checksums to GitHub Releases. A workflow dispatch can rebuild an existing tag.

Before the first release, add these repository **Actions secrets**:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12_BASE64` | Base64 encoded Developer ID Application `.p12` certificate |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | Password used when exporting the `.p12` |
| `APPLE_TEAM_ID` | Apple Developer Team ID |
| `APPLE_NOTARY_KEY_BASE64` | Base64 encoded App Store Connect API `.p8` key |
| `APPLE_NOTARY_KEY_ID` | App Store Connect API key ID |
| `APPLE_NOTARY_ISSUER_ID` | App Store Connect issuer ID |

The local self-signed identity created by `Scripts/create-signing-identity.sh` is for development only. It is not trusted by Gatekeeper and cannot sign a public download. Release jobs intentionally stop before publishing when the Developer ID or notarization secrets are missing.

After the first successful run, download the current installer from [GitHub Releases](https://github.com/ELLIEZHANG893/DemoStudio/releases/latest). Users can mount the DMG, drag **Demo Studio.app** into Applications, then grant Screen & System Audio Recording, Camera, Microphone, and Speech Recognition access when prompted. The app requires macOS 14 or later.
