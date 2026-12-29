# Mochi for Windows quick start

**0.11.5 Preview · Windows 11 x64** is a portable app for Codex, Claude Code and Antigravity only. [Download Mochi-0.11.5-Windows-x64.zip](https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5-Windows-x64.zip) and extract it to a permanent folder you can write to. The executable has no Authenticode signature. Check the download source before opening `Mochi.exe`.

**On 0.1.2 or later?** Choose **Check for Updates…** in the gear menu.

**Upgrading from 0.1.1?** Quit Mochi, manually replace `Mochi.exe` at its original path, then reopen it. You only need to do this once.

The panel opens on first launch. Press **Esc** to hide it. Click Mochi in the system tray or double-click the program again to reopen it. If the face is hidden under **∧**, drag it next to the clock.

## Switch languages

One executable includes both languages. On first launch, Mochi uses Simplified Chinese if your Windows display language is Chinese and English otherwise. In the gear menu, open **语言 / Language** and choose **跟随系统 / System default**, **简体中文**, or **English**. Your choice takes effect immediately and persists across restarts. Launch with `--zh` or `--en` to override the language for one run. Preview mode (`--preview`) does not save language changes.

## Check status and switch windows

Press **A** to open the picker, **Esc** to go back or hide the panel, and **Q** to quit. Check the title when the correct window is uncertain. To see sample activity, run `.\Mochi.exe --preview` in PowerShell from the extracted folder. Preview leaves your real sessions untouched.

- Click a row or press **1–9** to switch. You can also use **↑ ↓** and **Enter**. If several windows match, use the window picker to choose by title. For terminals and editors, you may still need to select the right tab.
- **Yellow with paws** means a request needs approval. **Orange with a question mark** means an agent needs input. Approval takes priority. An orange ring signals a possible wait, blue means working, and green means recently finished. The summary counts sessions in the highest-priority state and those still running.
- **Open** means Mochi found a window without a local task status to show. Remote sessions and regular Claude chats may only show a window. Without hooks, a long command may look like a pending request. Review and answer requests in the original app.
- Right-click Mochi or click the gear to choose which agents to show or enable **Alt + Shift + M**. The global shortcut is off by default.

## Optional hooks

Mochi starts in read-only mode. For faster status updates, enable hooks for individual agents in Settings. After setup, send a test message in a new session and check the status. Mochi never approves requests for you.

| Agent | Default configuration | After enabling |
| --- | --- | --- |
| Codex | `%USERPROFILE%\.codex\hooks.json` | Open Hooks in desktop settings or type `/hooks` in the CLI. Verify that each command points to your copy of Mochi before trusting it. The commands use PowerShell syntax and may fail under other shells. |
| Claude Code | `%USERPROFILE%\.claude\settings.json` | Use a version that supports direct execution with `command` and `args`. Start a new session. |
| Antigravity | `%USERPROFILE%\.gemini\config\hooks.json` | Reopen the app and choose This computer. Hooks run through `cmd.exe`. Avoid `%` and `!` in the program path. |

Mochi respects `CODEX_HOME` and `CLAUDE_CONFIG_DIR` for configuration and logs. Before changing an existing file, it saves the original and most recent pre-change copies beside it with the suffixes `.mochi-backup` and `.mochi-latest-backup`. Keep these full configuration backups private.

## Updates

Mochi checks the [signed Windows update manifest](https://raw.githubusercontent.com/saideao/Mochi/main/updates/windows.json) daily by default. In the gear menu, turn off **Automatically Check for Updates** or choose **Check for Updates…** at any time. Sample mode (`--preview`) skips update checks.

When a new version appears in the menu, Mochi asks before downloading it. Mochi verifies the manifest signature and checks the downloaded file against its SHA-256 hash before replacing the executable in place and restarting.

## Local data and removal

Mochi reads window and process information and local session logs under Codex’s `sessions`, Claude Code’s `projects`, and Antigravity’s `brain`. Hooks store the latest status, timestamp, session ID, and available working directory and host details in `%LOCALAPPDATA%\Mochi\events`. Mochi does not upload or save conversation text.

Before moving or removing Mochi, disable its hooks in the old copy, then choose **Quit Mochi**. Quitting alone leaves hooks in place. After moving, you can enable hooks at the new location. To uninstall, delete the extracted folder. You can also remove `%LOCALAPPDATA%\Mochi` and unneeded backup copies. Keep each agent’s own configuration files.
