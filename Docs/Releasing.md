# Shipping a Mochi update

Mochi uses [Sparkle 2](https://sparkle-project.org/documentation/) and GitHub Releases. All packaging, signing and verification happen on the release Mac. You don't need GitHub Actions, a separate update server or an App Store listing.

## What users see

The installed app checks the latest stable release once a day unless the user disables automatic checking. It shows a single menu item when an update is available. Selecting it opens Sparkle's release notes and installation controls. There is no unattended install. Source builds give the user a choice to review the official build or get the source instead. The offline build contains no updater.

Sparkle checks a signed feed bound to Mochi's bundle ID and verifies the ZIP before extraction. Use the DMG for a first install or a manual update. macOS handles Gatekeeper, Accessibility and Screen Recording separately. This build uses local code signing without Apple notarization.

## Release identity

Mochi 0.11.4 (build 25) uses the bundle ID `io.github.saideao.Mochi`. People using 0.11.0 or 0.11.1 need to [install this release manually once](0.11.4.md). Keep the bundle ID, public key and release URL stable for subsequent updates.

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

## Prepare a release locally

1. In `Info.plist`, increase the human-facing version (`CFBundleShortVersionString`) and the integer build number (`CFBundleVersion`). Sparkle compares the build number. Never reuse it.
2. Write release notes in Markdown, for example `Docs/0.11.4.md`. Update the download filename in both READMEs.
3. Run the following in the project directory with Apple's Command Line Tools installed.

```sh
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
./test.sh && ./release.sh "Docs/$version.md"
```

To sign with another existing Keychain account, set `MOCHI_SPARKLE_ACCOUNT` on the release command.

```sh
MOCHI_SPARKLE_ACCOUNT="YOUR_EXISTING_ACCOUNT" ./release.sh "Docs/$version.md"
```

The release script builds a universal app for Apple silicon and Intel. It checks the ZIP and feed signatures, feed metadata, download URL and DMG integrity. It refuses to overwrite an existing output directory. Keep prior builds separately if you need to rebuild a draft.

## Publish the three files together

Push the reviewed commit and a tag named `v<version>` to the intended repository using your release account. Create a **draft** release for that tag on GitHub. Attach all three files from `build/releases/v<version>/` without editing or renaming them.

| File | Used for |
| --- | --- |
| `Mochi-<version>.dmg` | First installation or manual update |
| `Mochi-<version>.zip` | Verified in-app update |
| `appcast.xml` | Signed version information, release notes and ZIP signature |

Publish as the latest stable release. The installed app uses the [latest feed](https://github.com/saideao/Mochi/releases/latest/download/appcast.xml). Each feed points to a version-specific ZIP. An older release or a prerelease won't automatically replace the latest stable feed.

After publishing, download all three assets from GitHub and compare their SHA-256 digests with the local files. Test manual installation and hook setup from 0.11.0 or 0.11.1 on a test Mac. Also check in-app updates from the previous build with the same bundle ID. Confirm a single reminder appears, then install, relaunch and verify the new version in **Settings → Copy Diagnostics**.

## 中文速查

Mochi 0.11.4（构建号 25）的应用标识和默认钥匙串账户均为 `io.github.saideao.Mochi`。如果签名密钥已保存在另一账户下，用 `MOCHI_SPARKLE_ACCOUNT` 指定该账户即可，应用标识保持不变。请妥善备份私钥，切勿上传。

日常发版时，递增 `Info.plist` 的版本号和构建号，写好更新说明，再执行上面的测试和打包命令。在 GitHub 为对应的 `v版本号` 标签创建发布草稿，原样上传 DMG、ZIP 和 `appcast.xml`，核对后发布为最新正式版。

发布后比对线上文件校验值。从 0.11.0 或 0.11.1 验证手动安装和重新开启 Hook 的流程，再用相同应用标识的上一版验证更新、安装和重启。
