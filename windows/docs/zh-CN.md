# Mochi for Windows 快速指南

**0.11.5 便携预览版 · Windows 11 x64** 仅支持 Codex、Claude Code 和 Antigravity。[下载 Mochi-0.11.5-Windows-x64.zip](https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5-Windows-x64.zip)，解压到自己有写入权限的固定目录。程序尚未使用 Authenticode 签名，请先核对下载来源，再双击 `Mochi.exe`。

**从 0.1.2 或更高版本升级**可直接点击齿轮菜单中的「检查更新…」。

**从 0.1.1 升级**需要手动替换一次。退出 Mochi，用新版替换原路径下的 `Mochi.exe`，再重新打开。

首次运行会打开面板。用 **Esc** 收起，单击系统托盘里的 Mochi 或再次双击程序即可打开。如果小脸藏在任务栏的 **∧** 里，可以把它拖到时钟旁。

## 切换语言

同一个程序内置简体中文和英文。首次启动跟随当前用户的 Windows 显示语言，中文环境显示简体中文，其他环境显示英文。打开齿轮菜单中的「语言 / Language」，选择「跟随系统 / System default」「简体中文」或「English」。选择立即生效并保留到下次启动。启动参数 `--zh` 和 `--en` 可临时指定语言。预览模式 `--preview` 不保存语言选择。

## 查看状态和切换窗口

**A** 打开选择器，**Esc** 返回或收起，**Q** 退出。多个窗口或归属不明确时，请先核对窗口标题。只想看示例时，可以在解压目录用 PowerShell 运行 `.\Mochi.exe --preview`。预览不会操作真实会话。

- 点击一行或按 **1–9** 跳转，也可以用 **↑ ↓** 选择，按 **Enter** 确认。多个窗口都可能匹配时，用「选择窗口」按标题挑选。终端和编辑器可能只能切回宿主窗口，仍需手动选择标签页。
- **黄点和双爪**表示等你批准。**橙点和问号**表示等你回答。两项同时出现时，托盘先显示双爪。橙圈表示可能在等你，蓝点表示运行中，绿点表示刚完成。摘要按会话统计最高优先级和运行中的数量。
- 「已打开」表示发现了窗口，但没有可显示的本地任务状态。远程会话或普通 Claude 聊天可能只显示窗口。只有本地日志时，长命令可能被误判为等待。请回到原应用确认、回答或审批。
- 右键单击 Mochi 或点击面板里的齿轮打开设置。可以选择显示哪些 Agent，并启用默认关闭的全局快捷键 **Alt + Shift + M**。

## 可选 Hook

默认只读。需要更及时的状态时，在设置中按 Agent 开启 Hook。配置写入成功后，新建会话并发送一条测试消息，核对状态变化。Mochi 不代替你审批。

| Agent | 默认配置文件 | 启用后 |
| --- | --- | --- |
| Codex | `%USERPROFILE%\.codex\hooks.json` | 在桌面端的设置中打开 Hooks，或在 CLI 输入 `/hooks`。核对命令指向刚解压的程序，确认后再信任。命令使用 PowerShell 语法，其他 Shell 可能无法执行。 |
| Claude Code | `%USERPROFILE%\.claude\settings.json` | 使用支持直接执行 `command` 和 `args` 的版本，新开会话。 |
| Antigravity | `%USERPROFILE%\.gemini\config\hooks.json` | 重新打开应用，选择本机运行。命令由 `cmd.exe` 执行，程序路径请避开 `%` 和 `!`。 |

设置了 `CODEX_HOME` 或 `CLAUDE_CONFIG_DIR` 时，Mochi 从相应目录读取配置和日志。修改已有配置前，Mochi 在原文件名后追加 `.mochi-backup` 和 `.mochi-latest-backup`，分别保留首次和最近一次变更前的副本。备份包含原配置，请妥善保管。

## 更新

Mochi 默认每天检查一次[已签名的 Windows 更新清单](https://raw.githubusercontent.com/saideao/Mochi/main/updates/windows.json)。在齿轮菜单中可以关闭「自动检查更新」，也可以随时点「检查更新…」。示例模式（`--preview`）不检查更新。

Mochi 验证清单签名后，会在设置菜单里提示可用的新版本。只有你同意后才会下载。下载文件的 SHA-256 与清单一致后，Mochi 才会原位替换程序并重启。

## 本机数据与移除

Mochi 在本机读取窗口和进程信息、Codex 的 `sessions`、Claude Code 的 `projects` 及 Antigravity 的 `brain` 会话日志。Hook 在 `%LOCALAPPDATA%\Mochi\events` 保存各会话的最新状态、时间、会话标识及可用的工作目录和宿主信息。Mochi 不上传对话，也不保存对话正文。

移动或删除程序前，先在原位置用旧版关闭已启用的 Hook，再选择「退出 Mochi」。直接退出不会撤销 Hook。迁移后可在新位置重新启用。卸载时删除解压目录即可。需要清理本地数据时可另行删除 `%LOCALAPPDATA%\Mochi` 和不再需要的配置备份，请保留各 Agent 自己的配置文件。
