# Shipping a Mochi update

Mochi uses [Sparkle 2](https://sparkle-project.org/documentation/) and GitHub Releases. All packaging, signing and verification happen on the release Mac. You don't need GitHub Actions, a separate update server or an App Store listing.

## What users see

The installed app checks the latest stable release once a day unless the user disables automatic checking. It shows a single menu item when an update is available. Selecting it opens Sparkle's release notes and installation controls. There is no unattended install. Source builds give the user a choice to review the official build or get the source instead. The offline build contains no updater.

Sparkle checks a signed feed bound to Mochi's bundle ID and verifies the ZIP before extraction. The DMG is only for first-time installation. Sparkle signatures authenticate updates to an existing copy of the app. macOS still handles Gatekeeper, Accessibility and Screen Recording separately. This build uses local code signing without Apple notarization.

## Release identity

The existing release uses the macOS Keychain account `io.github.pal-menubar`. **Keep this key and back it up securely.** Never publish private keys, tokens or Keychain exports. Only the public key belongs in `Info.plist`. Losing the private key can require a manual reinstall for existing users.

`./release.sh` checks the existing public key before building. It does not create a replacement key. The original maintainer should keep the same bundle ID, executable, public key and release URL across versions. An existing install may use the legacy Pal command for hooks.

<details>
<summary>First setup for an independent fork</summary>

Use your own bundle ID, distribution channel and key account. Review the legacy install and hook migration paths before installing a fork alongside Mochi. Set `MochiRepository` to the public GitHub owner and repository name. Update the account in `release.sh` to match your new bundle ID. In a fresh temporary directory, use Sparkle's tools from the pinned release.

```sh
tools=$(./sparkle.sh "$(mktemp -d)/sparkle")
"$tools/bin/generate_keys" --account YOUR_BUNDLE_ID
```

Put the public `SUPublicEDKey` from the output in your fork's `Info.plist`. The private key stays in the login Keychain. See [Sparkle's key management guide](https://sparkle-project.org/documentation/).

</details>

## Prepare a release locally

1. In `Info.plist`, increase the human-facing version (`CFBundleShortVersionString`) and the integer build number (`CFBundleVersion`). Sparkle compares the build number. Never reuse it.
2. Write release notes in Markdown, for example `Docs/0.11.0.md`. Update the download filename in both READMEs.
3. Run the following in the project directory with Apple's Command Line Tools installed.

```sh
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
./test.sh && ./release.sh "Docs/$version.md"
```

The release script builds a universal app for Apple silicon and Intel. It checks the ZIP and feed signatures, feed metadata, download URL and DMG integrity. It refuses to overwrite an existing output directory. Keep prior builds separately if you need to rebuild a draft.

## Publish the three files together

Push the reviewed commit and a tag named `v<version>` to the intended repository using your release account. Create a **draft** release for that tag on GitHub. Attach all three files from `build/releases/v<version>/` without editing or renaming them.

| File | Used for |
| --- | --- |
| `Mochi-<version>.dmg` | First installation |
| `Mochi-<version>.zip` | Verified in-app update |
| `appcast.xml` | Signed version information, release notes and ZIP signature |

Publish as the latest stable release. The installed app uses the [latest feed](https://github.com/saideao/Mochi/releases/latest/download/appcast.xml). Each feed points to a version-specific ZIP. An older release or a prerelease won't automatically replace the latest stable feed.

After publishing, download all three assets from GitHub and compare their SHA-256 digests with the local files. Check the previous build on a test Mac. Confirm a single reminder appears, then install, relaunch and verify the new version in **Settings → Copy Diagnostics**. A build predating Sparkle needs one manual upgrade.

## 中文速查

日常发版只需提高 `Info.plist` 的版本号和构建号，写好更新说明，再执行上面的测试和打包命令。第一次运行时会下载并校验固定版本的 Sparkle。签名使用本机钥匙串中已有的专用密钥。请妥善备份私钥，切勿上传。

在 GitHub 选择对应的 `v版本号` 标签，先创建草稿，将打包目录中的 DMG、ZIP 和 `appcast.xml` 原样上传，核对后发布为最新正式版。改动任何文件都应重新打包和签名。发布后比对线上文件校验值，再用上一版检查更新、安装和重启。整个流程在本机完成，不使用 GitHub Actions。
