# Shipping a Mochi update

Mac and Windows share one GitHub Release and one version number, taken from `CFBundleShortVersionString` in the root [Info.plist](../Info.plist). Windows remains a preview. Build and sign each platform locally without GitHub Actions. The Mac and Windows updaters verify separate signed feeds.

## Adding Windows to 0.11.4

Keep the existing [v0.11.4 release](https://github.com/saideao/Mochi/releases/tag/v0.11.4), its tag and all three Mac assets intact. Attach only `Mochi-0.11.4-Windows-x64.zip` and `Mochi-0.11.4-Windows-x64.exe` to that release. Tag the Windows source commit `windows-v0.11.4` for reference only. Do not create a release for that tag. Follow the verification steps below before publishing the Windows manifest.

## Preparing future releases

1. Increase `CFBundleShortVersionString` in the root `Info.plist` once for both platforms. Increment the Mac build number (`CFBundleVersion`) too. Sparkle compares build numbers, so never reuse one.
2. Write release notes in `Docs/<version>.md`. Update both download links in each root README and the Windows guides.
3. Build both platforms from the same reviewed commit. Use one `v<version>` tag for the source and release.

### Windows preview

Follow the [Windows build guide](../windows/README.md) and [signing instructions](../windows/docs/updates.md). The signed Windows manifest must identify the versioned EXE in the shared release. The executable has no Authenticode signature.

## Mac packaging

Mochi for Mac uses [Sparkle 2](https://sparkle-project.org/documentation/) and GitHub Releases. All Mac packaging, signing and verification happen on the release Mac.

### What users see

The installed app checks the latest stable release once a day unless the user disables automatic checking. It shows a single menu item when an update is available. Selecting it opens Sparkle's release notes and installation controls. There is no unattended install. Source builds give the user a choice to review the official build or get the source instead. The offline build contains no updater.

Sparkle checks a signed feed bound to Mochi's bundle ID and verifies the ZIP before extraction. Use the DMG for a first install or a manual update. macOS handles Gatekeeper, Accessibility and Screen Recording separately. This build uses local code signing without Apple notarization.

### Release identity

Mochi 0.11.5 (build 26) uses the bundle ID `io.github.saideao.Mochi`. People using 0.11.0 or 0.11.1 need to [install this release manually once](0.11.5.md). Keep the bundle ID, public key and release URL stable for subsequent updates.

`./release.sh` defaults to the macOS Keychain account `io.github.saideao.Mochi`. If the signing key is already stored under another account, select it with `MOCHI_SPARKLE_ACCOUNT`. This changes only the Keychain lookup. The script checks the public key against `SUPublicEDKey` in `Info.plist` before building.

**Back up the signing key securely.** Never publish a private key, token or Keychain export. Losing the private key can require another manual install.

<details>
<summary>First setup for an independent fork</summary>

Choose a separate bundle ID, release repository and Keychain account. Set `MochiRepository` to your GitHub owner and repository name. Update the bundle ID in `Info.plist` and the build, install and release scripts. Use Sparkle's tools from the pinned release in a fresh temporary directory.

```sh
tools=$(./sparkle.sh "$(mktemp -d)/sparkle")
"$tools/bin/generate_keys" --account YOUR_BUNDLE_ID
```

Put the public `SUPublicEDKey` from the output in your fork's `Info.plist`. The private key stays in the login Keychain. See [Sparkle's key management guide](https://sparkle-project.org/documentation/).

</details>

### Build on the release Mac

Run these commands from the repository root with Apple's Command Line Tools installed.

```sh
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
./test.sh && ./release.sh "Docs/$version.md"
```

To sign with another existing Keychain account, set `MOCHI_SPARKLE_ACCOUNT` on the release command.

```sh
MOCHI_SPARKLE_ACCOUNT="YOUR_EXISTING_ACCOUNT" ./release.sh "Docs/$version.md"
```

The release script builds a universal app for Apple silicon and Intel. It checks the ZIP and feed signatures, feed metadata, download URL and DMG integrity. It refuses to overwrite an existing output directory. Keep prior builds separately if you need to rebuild a draft.

## Publishing a shared release

For each new version, create a draft GitHub Release for the shared `v<version>` tag. Attach the three Mac files from `build/releases/v<version>/` and both Windows files. Keep the names and contents unchanged. Mark the Windows build as a preview in the release notes and publish the shared release as **Latest**.

| Asset | Purpose |
| --- | --- |
| `Mochi-<version>.dmg` | Mac manual installation |
| `Mochi-<version>.zip` | Mac in-app update |
| `appcast.xml` | Signed Sparkle feed for Mac |
| `Mochi-<version>-Windows-x64.zip` | Windows portable download |
| `Mochi-<version>-Windows-x64.exe` | Windows in-app update |

## Verifying downloads and publishing the Windows manifest

1. Download all five assets and compare their SHA-256 digests with the local files. Confirm the [Mac feed](https://github.com/saideao/Mochi/releases/latest/download/appcast.xml) still points to the versioned Mac ZIP.
2. Check the Windows manifest signature, version, EXE URL and SHA-256. Confirm the EXE inside the portable ZIP matches the standalone download. For 0.11.4, the updater URL is `https://github.com/saideao/Mochi/releases/download/v0.11.4/Mochi-0.11.4-Windows-x64.exe`.
3. Only after these checks pass, commit the signed manifest unchanged as `updates/windows.json` on `main`. Verify the [published manifest](https://raw.githubusercontent.com/saideao/Mochi/main/updates/windows.json).
4. On Windows 0.1.2, use **Settings → Check for Updates…**. Windows 0.1.1 needs a one-time manual replacement of `Mochi.exe` at its original path. On Mac, test the update from a previous build with the same bundle ID, then confirm the version in **Settings → Copy Diagnostics**. Check manual installation and hook setup for Mac 0.11.0 and 0.11.1 separately.

## 中文速查

Mac 与 Windows 共用根目录 `Info.plist` 的 `CFBundleShortVersionString` 和同一个 GitHub Release。Windows 仍为预览版，两个平台分别在本地构建和签名。

**0.11.4 合仓时** 保留原有 `v0.11.4` 标签和三个 Mac 文件，在已有 Release 上追加 `Mochi-0.11.4-Windows-x64.zip` 和 `Mochi-0.11.4-Windows-x64.exe`。另用 `windows-v0.11.4` 标记 Windows 源码，不为它创建单独的 Release。

**后续版本** 只用一个 `v<版本号>` 标签。同步递增 Mac 的构建号 `CFBundleVersion`。原样上传两个平台的五个文件，将共用 Release 设为 Latest。按 [Windows 发版指南](../windows/docs/updates.md)核对下载文件和清单，确认 Mac 的 `appcast.xml` 仍指向对应版本的 Mac ZIP，再将独立签名的 Windows 清单提交到 `main` 分支的 `updates/windows.json`。

Windows 0.1.2 可在设置中检查更新，0.1.1 需手动替换原路径下的 `Mochi.exe` 一次。Mac 0.11.0 和 0.11.1 用户请按[升级说明](0.11.5.md)手动安装一次。

Mac 0.11.5（构建号 26）的应用标识和默认钥匙串账户均为 `io.github.saideao.Mochi`。如果签名密钥已保存在另一账户下，用 `MOCHI_SPARKLE_ACCOUNT` 指定该账户即可。请妥善备份私钥，切勿上传。
