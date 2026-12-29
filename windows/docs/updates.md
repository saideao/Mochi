# 发布 Mochi for Windows 更新

Mac 和 Windows 共用一个版本号和 GitHub Release。两端在本机分别构建、签名和验证，无需 GitHub Actions。Windows 通过[签名清单](https://raw.githubusercontent.com/saideao/Mochi/main/updates/windows.json)检查更新。Mac 继续使用 `releases/latest/download/appcast.xml`。

## 构建与签名

在仓库根目录的 [Info.plist](../../Info.plist) 修改 `CFBundleShortVersionString`。Windows 构建程序自动读取该版本号。以下以 [0.11.4](https://github.com/saideao/Mochi/releases/tag/v0.11.4) 为例。在 Windows 上用 PowerShell 5.1 或 7 进入 `windows/` 目录。

使用原发布账户和已有签名密钥。密钥文件由 Windows DPAPI 按用户保护，保存在仓库外，切勿提交或打包。签名前检查版本和构建目录。脚本不会覆盖同名的签名清单。

```powershell
$keyFile = Read-Host '仓库外的签名密钥文件绝对路径'
.\build.ps1 -Package -SigningKeyFile $keyFile
```

脚本运行测试，生成便携版和更新包，再调用 [New-UpdateFeed.ps1](../tools/New-UpdateFeed.ps1) 生成并验证签名清单。签名覆盖版本号、下载地址和 EXE 的 SHA-256。预览版未对 EXE 做 Authenticode 签名。

| dist 下的文件 | 用途 |
| --- | --- |
| `Mochi-0.11.4-Windows-x64.zip` | 手动下载，解压得到 `Mochi.exe`、指南和许可文件 |
| `Mochi-0.11.4-Windows-x64.exe` | 供应用内更新下载，内容与 ZIP 里的 `Mochi.exe` 相同 |
| `feed-0.11.4.json` | 通过下载验证后发布到主分支的 `updates/windows.json` |

## 发布顺序

1. 在同一 `v<版本号>` Release 中上传 Windows 的 ZIP 和带版本号的 EXE。按[统一发布说明](../../Docs/Releasing.md)核对 Mac 的三个附件，再发布为 Latest。补充已有 Release 时保留原标签和所有 Mac 附件。
2. 从 GitHub 重新下载两份 Windows 文件，分别比对本地和下载文件的 SHA-256，确认 ZIP 内的 EXE 与独立 EXE 一致。确认 [Mac 更新清单](https://github.com/saideao/Mochi/releases/latest/download/appcast.xml) 仍指向正确版本。
3. 将签名清单原样复制到根目录的 `updates/windows.json`，再提交到 `main`。用前一版的更新组件检查线上清单，确认能下载、验签并安装。

0.11.4 的 Mac 标签早于 Windows 合仓，Windows 对应源码见 [windows-v0.11.4](https://github.com/saideao/Mochi/tree/windows-v0.11.4/windows)。0.1.2 用户可直接检查更新。0.1.1 用户需要退出程序，在原路径手动替换一次。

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
