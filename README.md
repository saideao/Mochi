<p align="center">
  <img src="Docs/mochi.png" width="100" alt="">
</p>
<h1 align="center">Mochi</h1>
<p align="center">Check your coding agents at a glance and bring a window forward with a click.</p>
<p align="center">
  <a href="https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5.dmg"><strong>Download for Mac</strong></a> ·
  <a href="https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5-Windows-x64.zip"><strong>Download for Windows 11 x64 (Preview)</strong></a> ·
  <a href="README.zh-CN.md"><strong>简体中文</strong></a>
</p>
<p align="center">
  <a href="#features">Mac features</a> ·
  <a href="#build-from-source">Build for Mac</a> ·
  <a href="windows/README.md">Windows guide</a>
</p>

<p align="center">
  <img src="Docs/preview.png" width="860" alt="Mochi for Mac shows Codex as Done, Claude as Needs approval, and Antigravity and Orca as Working. The smiling face in the menu bar is an example.">
</p>

## Windows 11 x64 Preview

The portable [0.11.5 preview](https://github.com/saideao/Mochi/releases/tag/v0.11.5) supports **Codex, Claude Code and Antigravity** only. Extract `Mochi-0.11.5-Windows-x64.zip` and run `Mochi.exe`. The executable has no Authenticode signature.

Windows updates use a [separately signed manifest](windows/docs/updates.md).

- **Windows 0.1.2 or later** — Choose **Settings → Check for Updates…**.
- **Windows 0.1.1** — Quit Mochi, replace `Mochi.exe` at its original path with the copy from the ZIP, then reopen it. You only need to do this once.

## Mac

### Features

Codex is running tests, Claude needs your approval, and the project window you just had open is buried behind three others. Open Mochi and pick the window you want without hunting through the Dock.

- **Switch apps.** Click an agent or press its number. For one-click switching straight from the menu bar, enable **Settings → Show Icons in Menu Bar**. Right-click an icon to open the menu.
- **Pick a window.** If an agent has several windows, hold <kbd>⌥</kbd> and click Mochi or choose **Show All Windows**. Click a preview to bring that window to the front, press <kbd>1</kbd>–<kbd>9</kbd>, or use the arrows and <kbd>Return</kbd>. Press <kbd>Esc</kbd> to cancel. Windows keep their original size and position.
- **Check progress.** A yellow **1** and a blue **2** mean one session needs approval and two are working. Mochi counts sessions separately, even in the same app. Status updates in place without sounds or pop-ups.

Click the gear in the upper right and select **Choose Apps** to keep just the agents you use. On macOS 26, the menu uses Liquid Glass. Earlier versions and Macs with Reduce Transparency enabled use the standard popover material.

| Indicator | What it means |
| --- | --- |
| Yellow | An agent needs approval. Mochi lies down with its paws out. Review the action in the agent itself. |
| Orange | A solid dot means an agent needs an answer. Mochi tilts its head beside a small question mark. A ring means the agent may be waiting. |
| Blue | Work is in progress. |
| Green | A turn finished. If you're already looking at the app, green stays for about 10 seconds. |
| No dot | Idle or no status available. |

Both permissions are optional. **Screen Recording** on macOS 14 or later enables one in-memory snapshot per window when you open the overview. Otherwise you see app icons. **Accessibility** lets Mochi raise a specific window. If it can't identify one reliably, it brings the app forward. It can't select individual tabs.

### Install

If you use Mochi 0.11.0 or 0.11.1, [turn off your hooks and install this update manually once](Docs/0.11.5.md).

1. Download [**Mochi-0.11.5.dmg**](https://github.com/saideao/Mochi/releases/download/v0.11.5/Mochi-0.11.5.dmg). This universal build runs on macOS 13 or later on Apple silicon (`arm64`) and Intel (`x86_64`). The Mac updater uses `Mochi-0.11.5.zip`.
2. Drag **Mochi.app** to **Applications**, eject the disk image, then open Mochi from Applications. Look for its face in the menu bar.

Mochi is signed locally and hasn't been notarized by Apple. If macOS can't verify the developer, check that the DMG came from this repository. Use **System Settings → Privacy & Security → Open Anyway** only if you trust the download. Stop if macOS reports malware or a damaged app.

### Agent support

Start with the apps you already have open. For faster, more reliable status, enable individual hooks in **Settings → More Accurate Status**. Mochi never approves actions for you.

| Agent | Without hooks | With hooks |
| --- | --- | --- |
| Claude Code, Codex | Progress, completion and questions from local sessions. Approvals are inferred. | Direct approval events |
| Antigravity | Local sessions. Command approvals are inferred, typically after 14 seconds. | Faster activity updates |
| DeepSeek Harness | Estimates completion after 30 seconds without writes | Progress, approval and completion |
| OpenCode, Pi, WorkBuddy, Muse Code | App is open | Progress, approval and completion. Pi prompts appear as questions. |
| CodeBuddy CLI, Qwen Code, Kimi Code | Recognized terminal processes | Progress, approval and completion |
| Orca | Process and session information when available | Events from the underlying agents |
| Other apps, including Meta Muse | App is open | — |

**Codex** needs a separate review. Open **Codex Hook Guide…** under **More Accurate Status**. Compare each command with Codex **Settings → Hooks** or type `/hooks` in the CLI. Review `UserPromptSubmit`, `PermissionRequest` and `Stop`. Send a message in a new session and reopen the guide to check the last callback. A checkmark in Mochi confirms local configuration only.

**Orca Native Status** is off by default, even when you enable all hooks. Turn it on separately to read tab and background task status from Orca's local database while Orca is running and selected. This depends on Orca's database format.

<details>
<summary>Hook files, backups and restart steps</summary>

Mochi backs up existing settings before editing. It keeps the original `.mochi-backup` and the most recent `.mochi-latest-backup`. Custom configuration directories can change these default paths.

| Agent | Default file | Next step |
| --- | --- | --- |
| Claude Code | `~/.claude/settings.json` | — |
| Codex | `~/.codex/hooks.json` | [Review the hooks](https://developers.openai.com/codex/hooks/#review-and-trust-hooks) |
| Antigravity | `~/.gemini/config/hooks.json` | Reopen |
| DeepSeek Harness | `~/.dsh/cordis.patch.yml` | Reopen |
| OpenCode | `~/.config/opencode/plugins/mochi.js` | Reopen |
| Pi | `~/.pi/agent/extensions/mochi.js` | Reopen |
| WorkBuddy | `~/.workbuddy/settings.json` | Quit fully and reopen |
| Muse Code | `~/.config/muse/settings.json` | Reopen |
| CodeBuddy CLI | `~/.codebuddy/settings.json` | Start a new session |
| Qwen Code | `~/.qwen/settings.json` | Start a new session or reload hooks |
| Kimi Code | `~/.kimi-code/config.toml` | Start a new session |

Mochi leaves unrecognized custom plugins and unsupported multiline Kimi settings alone. DeepSeek also uses `~/Library/Application Support/Mochi/deepseek.mjs`.

</details>

### Local data and diagnostics

Mochi reads local process information and session logs. Hooks write status, timestamps, session and process IDs, working directory and host app to `~/Library/Application Support/Mochi/events`. Mochi never uploads conversations or window previews. Update checks contact GitHub.

A quiet tool call can look like a prompt after 90 seconds. Some agents keep showing an approval until the command finishes. A terminal window gets a project-specific label only when its title uniquely identifies the project. Cloud-only tasks are outside Mochi's view.

**Settings → Copy Diagnostics** lists detected apps, hook configuration and recent callbacks without folder names or conversation text. To uninstall, turn off hooks first, quit Mochi, then remove `Mochi.app`.

### Updates

The DMG and default source builds check GitHub daily when installed in `/Applications` or `~/Applications`. The menu shows a notice only when an update is available. Disable automatic checks in **Settings**, or choose **Settings → Check for Updates…** at any time.

Installation requires confirmation. Source builds first ask you to choose **Review Official Update** or **View Source**. Installing the release replaces your compiled app and leaves your source files intact. macOS may ask you to grant permissions again after an update.

### Build from source

Use Swift 6 or newer. Install Apple’s Command Line Tools with `xcode-select --install` if needed. From the repository root, run one of these commands. Open `~/Applications/Mochi.app` afterwards.

```sh
./install.sh                        # With update checks
MOCHI_CHANNEL=offline ./install.sh  # Without Sparkle or update checks
```

The default build downloads [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle) on first use and verifies its pinned SHA-256 checksum. The offline build skips that download.

Before replacing an existing installation, `./install.sh` backs up the app in `~/Library/Application Support/Mochi/Backups`.

Run `./test.sh` for tests or `./build.sh` to build `build/Mochi.app` without installing it. See [Releasing](Docs/Releasing.md) for packaging instructions.

## Credits

[Open Vibe Island](https://github.com/Octane0411/open-vibe-island/blob/da67b31037fe33b95bd4d8658783d6a3f4bc9b1c/docs/architecture.md) inspired the hook notifications. [Muster](https://github.com/josefchen/muster) (MIT) informed the session log readers.

[MIT License](LICENSE)
