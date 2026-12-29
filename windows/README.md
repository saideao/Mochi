# Mochi for Windows

**Windows 11 x64 · 0.11.5 Preview**　[下载便携版 ZIP](https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5-Windows-x64.zip) · [中文使用指南](docs/zh-CN.md) · [English quick start](docs/en-US.md)

Mochi 把 **Codex、Claude Code 和 Antigravity** 的状态放进系统托盘。点击小脸打开面板，按 **1–9** 切换窗口。当前预览版仅支持这三个 Agent。默认只读本地会话，Hook 可按需开启。

## 开始使用

将 `Mochi-0.11.5-Windows-x64.zip` 解压到有写入权限的固定目录，双击 `Mochi.exe`。程序尚未使用 Authenticode 签名，请先核对下载来源。点击齿轮，在「语言 / Language」中切换简体中文或英文。

**从 0.1.2 或更高版本升级**可直接点击齿轮菜单中的「检查更新…」。

**从 0.1.1 升级**需要手动替换一次。退出 Mochi，将新版 `Mochi.exe` 放到原路径覆盖旧版，再重新打开。若要更换目录，先在原位置关闭 Hook，迁移后再开启。

从 0.1.2 起，Mochi 默认每天检查一次[Windows 更新清单](https://raw.githubusercontent.com/saideao/Mochi/main/updates/windows.json)。在齿轮菜单中可关闭「自动检查更新」或手动检查。Mochi 验证清单签名，征得同意后才下载程序，核对文件的 SHA-256 后原位替换并重启。

## Quick start

This portable preview supports Codex, Claude Code and Antigravity only. [Download the ZIP](https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5-Windows-x64.zip), extract it to a writable folder and open `Mochi.exe`. The executable has no Authenticode signature. Click Mochi in the system tray and press **1–9** to switch windows.

**On 0.1.2 or later?** Choose **Check for Updates…** in the gear menu.

**Upgrading from 0.1.1?** Quit Mochi and manually replace `Mochi.exe` at its original path once. Reopen it to use the new updater. Mochi checks a signed manifest daily by default and asks before downloading an update. You can turn off automatic checks in the gear menu.

## 从源码构建

在 Windows 11 x64 上安装 Visual Studio C++ Build Tools（MSVC x64）、Windows 11 SDK、CMake 3.24+、Ninja 和 PowerShell 5.1 或 7。保留仓库目录结构。构建时从 [Info.plist](../Info.plist) 读取版本号，直接使用 [`../Resources`](../Resources/) 中与 Mac 版共用的六张表情。在 `windows/` 目录运行以下命令即可测试、打包和预览两个语言版本。

```powershell
.\build.ps1 -Test
.\build.ps1 -Package
& .\dist\Mochi.exe --preview --zh
& .\dist\Mochi.exe --preview --en
```

- `-Package` 会构建、测试并生成 `dist/Mochi.exe` 和 `dist/Mochi-0.11.5-Windows-x64.zip`。ZIP 内含中英文使用指南和许可证。
- `--preview` 使用示例会话，按 **Esc** 退出。该模式不检查更新。
- CMake 默认启用官方更新源。运行 `.\build.ps1 -Offline` 可构建不检查更新的版本。自定义更新源时同时传入 `-UpdateFeed` 和 `-UpdatePublicKey`。签名与发版步骤见[发布指南](docs/updates.md)。
