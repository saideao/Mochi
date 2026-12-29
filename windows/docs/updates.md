# 发布 Mochi for Windows 更新

Windows 使用独立的[签名清单](https://raw.githubusercontent.com/saideao/Mochi/main/updates/windows.json)，在本地打包和发布，无需 GitHub Actions。**GitHub Latest 留给 Mac 正式版**，已安装的 Mac 客户端依赖 `releases/latest/download/appcast.xml`。

## 构建与签名

在 Windows 上用 PowerShell 5.1 或 7进入仓库的 `windows/` 目录。以下以 [0.1.2 Preview](https://github.com/saideao/Mochi/releases/tag/windows-v0.1.2) 为例。发新版时先递增 `CMakeLists.txt` 中的三段式版本号，同步更新下载链接和说明。

使用原发布账户和已有签名密钥。密钥文件由 Windows DPAPI 按用户保护，保存在仓库外，切勿提交或打包。签名前检查版本和构建目录。脚本不会覆盖同名的签名清单。

```powershell
$keyFile = Read-Host '仓库外的签名密钥文件绝对路径'
.\build.ps1 -Package -SigningKeyFile $keyFile
```

脚本运行测试，生成 `dist/Mochi.exe` 和 `dist/Mochi-Windows-x64.zip`，并调用 [`New-UpdateFeed.ps1`](../tools/New-UpdateFeed.ps1) 生成 `dist/feed-0.1.2.json`。签名覆盖版本号、EXE 下载地址和原始 EXE 的 SHA-256。此预览版未对 EXE 做 Authenticode 签名。

## 发布顺序

1. 核对清单中的版本号为 `0.1.2`，下载地址为 `https://github.com/saideao/Mochi/releases/download/windows-v0.1.2/Mochi.exe`，哈希与本地 EXE 一致。
2. 在对应提交上创建 `windows-v0.1.2` 标签。以 `--prerelease --latest=false` 发布，原样上传 `Mochi.exe` 和 `Mochi-Windows-x64.zip`。更新程序使用 EXE，手动下载使用 ZIP。
3. 从该预览版重新下载两个文件，分别比对本地和下载文件的 SHA-256，确认 ZIP 内的 EXE 与独立 EXE 一致。确认 [Mac 更新清单](https://github.com/saideao/Mochi/releases/latest/download/appcast.xml) 仍指向 Mac 正式版。
4. 验证通过后，将 `dist/feed-0.1.2.json` 原样复制到仓库根目录下的 `updates/windows.json`，再提交到 `main`。通过上方清单地址核对线上内容和签名。

Windows 0.1.1 用户需要退出程序，在原路径手动替换一次 `Mochi.exe`。0.1.2 起，默认每天检查更新，用户确认后才下载。

## 其他构建方式

CMake 默认使用官方地址和验签公钥。`.\build.ps1 -Offline` 关闭更新检查。独立发行时，用自己的清单地址和公钥同时指定 `-UpdateFeed` 与 `-UpdatePublicKey`。只为独立发行首次生成新密钥，后续版本沿用同一密钥。

```powershell
$keyFile = Read-Host '仓库外的新密钥文件绝对路径'
$publicKey = (.\tools\New-UpdateFeed.ps1 -GenerateKey -KeyFile $keyFile).PublicKey
$feedUrl = Read-Host '独立发行的 HTTPS 清单地址'
.\build.ps1 -Package -UpdateFeed $feedUrl -UpdatePublicKey $publicKey
```

## 离线验证

打包后，可使用一次性密钥检查清单签名和 EXE 哈希。示例地址仅参与签名，测试不会联网。

```powershell
$out = Join-Path .\build ("test-feed-{0}.json" -f [guid]::NewGuid())
$test = .\tools\New-UpdateFeed.ps1 -TestOnly -Exe .\dist\Mochi.exe `
    -Url 'https://updates.invalid/test/Mochi.exe' -OutFile $out
.\build\feed_test.exe --verify $test.OutFile $test.PublicKey .\dist\Mochi.exe
if ($LASTEXITCODE) { throw '离线验签失败' }
```
