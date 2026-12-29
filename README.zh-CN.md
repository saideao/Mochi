<p align="center">
  <img src="Docs/mochi.png" width="100" alt="">
</p>
<h1 align="center">Mochi</h1>
<p align="center">多个 Agent 的状态一眼看清，窗口一点就到眼前。</p>
<p align="center">
  <a href="https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5.dmg"><strong>下载 Mac 版</strong></a> ·
  <a href="https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5-Windows-x64.zip"><strong>下载 Windows 11 x64 预览版</strong></a> ·
  <a href="README.md"><strong>English</strong></a>
</p>
<p align="center">
  <a href="#功能">Mac 版功能</a> ·
  <a href="#从源码构建">构建 Mac 版</a> ·
  <a href="windows/README.md">Windows 版指南</a>
</p>

<p align="center">
  <img src="Docs/preview.png" width="860" alt="Mochi 的 Mac 版菜单中，Codex 已完成，Claude 等你批准，Antigravity 和 Orca 正在运行。顶部菜单栏的笑脸为示例。">
</p>

## Windows 11 x64 预览版

[0.11.5 便携预览版](https://github.com/saideao/Mochi/releases/tag/v0.11.5)仅支持 **Codex、Claude Code 和 Antigravity**。解压 `Mochi-0.11.5-Windows-x64.zip`，运行 `Mochi.exe` 即可。该程序尚未使用 Authenticode 签名。

Windows 版使用[独立签名的更新清单](windows/docs/updates.md)。

- **Windows 0.1.2 及以上版本**　选择**设置 → 检查更新…**。
- **Windows 0.1.1**　先退出 Mochi，用压缩包中的 `Mochi.exe` 替换原路径下的程序，再重新打开。只需手动替换这一次。

## Mac

### 功能

Codex 在跑测试，Claude 等你批准，刚才那个项目的窗口又被盖住了。打开 Mochi，直接选你要回去的窗口，省得在 Dock 里挨个找。

- **切换应用**　点菜单里的一行，或按对应的数字键。想从菜单栏直接切换，在**设置**里勾选**在状态栏展开图标**。左键点图标切换，右键打开菜单。
- **选择窗口**　同一个 Agent 开了好几个窗口？按住 <kbd>⌥</kbd> 点 Mochi，或选择**铺开全部窗口**，再点预览把那个窗口带到最前。也可以按 <kbd>1</kbd> 到 <kbd>9</kbd>，或用方向键加回车。按 <kbd>Esc</kbd> 取消，原有窗口的位置和大小都不变。
- **查看状态**　黄点 **1**、蓝点 **2** 表示有一个会话等你批准，另外两个正在运行。同一应用的多个会话分别计数，菜单打开时也会更新。没有提示音或弹窗。

点右上角的齿轮，在**选择要收纳的应用**里只留下常用的 Agent。macOS 26 上的菜单采用 Liquid Glass 材质。较早的系统或开启「减少透明度」时，菜单使用标准弹出面板材质。

| 圆点 | 含义 |
| --- | --- |
| 黄色 | 等你批准。Mochi 趴下，露出小爪子。请回到对应的编程助手里审核操作。 |
| 橙色 | 实心表示等你回答，Mochi 会歪头，旁边出现小问号。空心表示可能在等你。 |
| 蓝色 | 运行中。 |
| 绿色 | 刚完成。如果你正看着这个应用，绿点会保留约 10 秒。 |
| 无 | 空闲或暂时读不到状态。 |

两项系统权限都可选。macOS 14 及以上允许**录屏**后，每次铺开时才会为每个窗口截一次图，画面只放在内存中。未授权时显示应用图标。允许**辅助功能**后，可以切到同一应用的具体窗口。无法可靠区分时只切到应用，不能指定标签页。

### 安装

如果你在用 Mochi 0.11.0 或 0.11.1，请[先关闭 Hook，再手动安装一次](Docs/0.11.5.md)。

1. 下载 [**Mochi-0.11.5.dmg**](https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5.dmg)。支持 macOS 13 及以上，同一个安装包适用于 Apple 芯片（`arm64`）和 Intel 芯片（`x86_64`）的 Mac。Mac 版应用内更新使用 `Mochi-0.11.5.zip`。
2. 把 **Mochi.app** 拖进「应用程序」，推出磁盘映像，再从「应用程序」打开 Mochi。菜单栏会出现一张小脸。

当前版本使用本地签名，尚未经过 Apple 公证。如果 macOS 提示无法验证开发者，请先核对下载来源。确认来自本仓库且信任这个安装包后，再到**系统设置 → 隐私与安全性**选择「仍要打开」。若系统提示含有恶意软件或应用已损坏，请停止安装。

### 支持的编程助手

打开常用的应用就能开始。想更快、更准确地看到状态，可以在**设置 → 更准的状态**里逐个开启 Hook。Mochi 不会替你批准任何操作。

| 编程助手 | 不开 Hook | 开启 Hook 后 |
| --- | --- | --- |
| Claude Code、Codex | 从本地会话识别运行、完成和提问，批准状态靠推断 | 直接收到批准请求 |
| Antigravity | 读取本地会话，命令的批准通常约 14 秒后能推断出来 | 运行状态更及时 |
| DeepSeek Harness | 连续写入停止 30 秒后估算为已完成 | 运行、等批准、完成 |
| OpenCode、Pi、WorkBuddy、Muse Code | 显示应用已打开 | 运行、等批准、完成。Pi 的提示归为等你回答。 |
| CodeBuddy CLI、Qwen Code、Kimi Code | 显示能识别的终端进程 | 运行、等批准、完成 |
| Orca | 使用能识别到的进程和本地会话信息 | 接收底层助手的事件 |
| 其他应用，包括 Meta Muse | 显示应用已打开 | — |

**Codex 需要单独审核。** 在「更准的状态」里打开「Codex 授权指南…」。到 Codex 桌面版的 **Settings → Hooks** 或在 CLI 输入 `/hooks`，对照指南逐项核对 `UserPromptSubmit`、`PermissionRequest`、`Stop` 的命令。新开会话发一条消息，再打开指南查看最近回调时间。Mochi 里打勾只代表配置已写入本机。

**Orca 原生状态**默认关闭，选择「开启全部 Hook」也不会开启它。单独勾选后，只有 Orca 正在运行且被收纳时，Mochi 才会只读查询其本地数据库，补充标签页和后台任务的状态。此功能依赖 Orca 的数据库格式。

<details>
<summary>查看 Hook 配置文件、备份和重启步骤</summary>

修改已有配置前，Mochi 会保留首次备份 `.mochi-backup` 和上次修改前的 `.mochi-latest-backup`。如果你改过配置目录，实际路径可能与下表不同。

| 编程助手 | 默认文件 | 接下来 |
| --- | --- | --- |
| Claude Code | `~/.claude/settings.json` | — |
| Codex | `~/.codex/hooks.json` | [审核 Hook](https://developers.openai.com/codex/hooks/#review-and-trust-hooks) |
| Antigravity | `~/.gemini/config/hooks.json` | 重新打开 |
| DeepSeek Harness | `~/.dsh/cordis.patch.yml` | 重新打开 |
| OpenCode | `~/.config/opencode/plugins/mochi.js` | 重新打开 |
| Pi | `~/.pi/agent/extensions/mochi.js` | 重新打开 |
| WorkBuddy | `~/.workbuddy/settings.json` | 完全退出再打开 |
| Muse Code | `~/.config/muse/settings.json` | 重新打开 |
| CodeBuddy CLI | `~/.codebuddy/settings.json` | 新开会话 |
| Qwen Code | `~/.qwen/settings.json` | 新开会话或重新加载 Hook |
| Kimi Code | `~/.kimi-code/config.toml` | 新开会话 |

遇到无法确认归属的同名插件或不支持的 Kimi 多行配置，Mochi 会保留原文件。DeepSeek 还会用到 `~/Library/Application Support/Mochi/deepseek.mjs`。

</details>

### 本地数据与排查

Mochi 读取本机的进程信息和会话日志。Hook 在 `~/Library/Application Support/Mochi/events` 记录状态、时间、会话编号、进程号、工作目录和所在应用。Mochi 不上传对话或窗口预览。检查更新时会访问 GitHub。

工具调用连续 90 秒没有动静，可能会被标成「可能在等你」。有些助手在命令执行完之前仍会显示「等你批准」。终端标题能唯一匹配项目时才显示该项目的状态。只在云端运行的任务不会显示。

**设置 → 复制诊断信息**会列出已识别的应用、Hook 配置和最近回调，不包含文件夹名或对话内容。卸载前先关闭 Hook，再退出 Mochi，移除 `Mochi.app`。

### 更新

DMG 版和默认源码版安装到 `/Applications` 或 `~/Applications` 后，每天会自动检查一次 GitHub 上的新版本。有更新时，菜单里才会出现提醒。你可以在「设置」中关闭自动检查，也可以随时点**设置 → 检查更新…**。

安装前需要你确认。自编译版还会先让你选择「查看官方更新」或「查看源码」。安装官方发行版会替换当前应用，保留你的源码文件。更新后 macOS 可能要求重新授权。

### 从源码构建

请使用 Swift 6 或更高版本。如果还没有 Apple 命令行工具，先运行 `xcode-select --install`。在仓库根目录选择下面一条命令执行，完成后打开 `~/Applications/Mochi.app`。

```sh
./install.sh                        # 带更新检查
MOCHI_CHANNEL=offline ./install.sh  # 不含 Sparkle 和更新检查
```

默认构建首次需要联网下载 [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle)，并核对预设的 SHA-256 校验值。离线构建会跳过这一步。

`./install.sh` 在替换现有应用前，会把它备份到 `~/Library/Application Support/Mochi/Backups`。

运行 `./test.sh` 执行测试。只想构建时，运行 `./build.sh` 即可生成 `build/Mochi.app`，不会安装。打包流程见[发布指南](Docs/Releasing.md)。

## 致谢

Hook 通知的设计参考了 [Open Vibe Island](https://github.com/Octane0411/open-vibe-island/blob/da67b31037fe33b95bd4d8658783d6a3f4bc9b1c/docs/architecture.md)。会话日志的格式参考了 [Muster](https://github.com/josefchen/muster)（MIT）。

[MIT 许可证](LICENSE)
