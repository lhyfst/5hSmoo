# [<img src="Resources/Brand/AppIcon.svg" width="40" height="40" alt="5hSmoo logo">](Resources/Brand/AppIcon-1024.png "Full-size logo · 5h = five hours; Smoo = smoother") 5hSmoo [![Read in Simplified Chinese](Resources/Brand/Language-switch.svg)](README_zh.md "简体中文")

A *smoother* way to work with Codex’s *five-hour* limit. · [CLI reference](doc/CLI.md) · [MIT](LICENSE)

5hSmoo starts the **five-hour Codex quota window** early on macOS and Windows, so you can get fresh quota partway through your work. It can also resume tasks interrupted by the limit.

- **Automatic** — open a window when quota is available and no window is running. No schedule needed.
- **Scheduled** — choose opening times to aim for a reset during your workday.

**You don’t need to open the Codex desktop app.** Install Codex, sign in with your personal ChatGPT Plus account and leave 5hSmoo running with **Enable** on. Your computer needs to be awake and online. You can lock it or turn off the display.

## How it works

5hSmoo checks that no window is running before sending a small request to Codex. [The first counted request](https://help.openai.com/en/articles/20001516) starts the five-hour clock.

Suppose you work **08:00–12:00**. If your first request is at 08:00, the reset comes at 13:00, after you finish. **Open at 05:00 instead, and the reset falls at 10:00.** You can use the first window’s remaining quota before 10:00 and fresh quota for the rest of the morning.

![A 05:00 opening resets at 10:00. During an 08:00–12:00 work session, the first two hours use the remaining quota and the last two use fresh quota.](Resources/Brand/Window-timing-en.svg)

If you don’t have regular hours, choose **Automatic**. For example, if you wake your computer at 09:00 and start using Codex at 11:00, a window opened at 09:00 can reset at 14:00 instead of 16:00.

## Install

### macOS (stable)

**From an app package:** Open the [latest stable release](https://github.com/lhyfst/5hSmoo/releases/latest). If a notarized app ZIP is available for your computer, unzip it, drag `5hSmoo.app` into Applications, and open it. If there is no notarized app, extract the **macOS build-from-source ZIP** and run `bash scripts/build_app.sh` inside the extracted project (Swift 6 or newer).

**Build from source:** You’ll need Apple’s Command Line Tools with Swift 6 or newer. If they aren’t installed, run `xcode-select --install` first. Then run:

```sh
git clone https://github.com/lhyfst/5hSmoo
cd 5hSmoo
bash scripts/build_app.sh
```

Drag `out/5hSmoo.app` into Applications and open it.

**Have an agent install it:** Copy this prompt to your agent:

```text
Install 5hSmoo: https://github.com/lhyfst/5hSmoo
Prefer a notarized app from Releases. Verify its checksum, signature and notarization before installing.
If no suitable package is available for this computer, build and install from source.
Keep my schedule and automatic sending settings unchanged. Tell me the install path and version.
```

### Windows x64 (preview)

Windows requires the native [Codex CLI](https://developers.openai.com/codex/cli/) (`codex.exe`). Once signed in, you can close the terminal. Automatic opening and continuation are both off by default.

1. Download the **Windows x64 portable ZIP** and `SHA256SUMS.txt` from the [latest release](https://github.com/lhyfst/5hSmoo/releases/latest). The Windows preview is unsigned.
2. Check the ZIP with `Get-FileHash` in PowerShell and compare it with the matching entry in `SHA256SUMS.txt`. Extract it once, keep both executables and the DLLs together, and double-click **`5hSmoo.exe`**. The desktop app is in Chinese; `smoo.exe` is the [command-line interface](doc/CLI.md#windows-x64).

To uninstall, turn off launch at login if you enabled it, quit 5hSmoo, and delete the extracted folder. Your saved schedule stays in `%LOCALAPPDATA%\5hSmoo`.

## Set your schedule

From the menu bar or tray, open **Settings → Openings** (开窗 on Windows). Choose a mode, save it and turn on **Enable**. Edits stay in a draft until saved. Restore the last saved settings to discard changes. Switching modes keeps your plans.

**Automatic** checks on startup, on wake and about every ten minutes. It also checks at a known reset. A reading of 100% remaining alone never triggers a request. To resume interrupted work only at night, turn on continuation and choose **22:00–06:00**. Daytime openings still work as usual.

**Scheduled** lets you choose whether to open late while it’s still useful or skip a missed opening. [How late is too late?](doc/Scheduling.md)

1. **Mark your work hours.** Drag across the **Work** row to mark when you use Codex most.
2. **Choose when you want fresh quota.** Pick a reset time inside each work period.
3. **Count back five hours.** Click that earlier time in the **Openings** row. Drag an existing opening to move it, then save.

Neither mode requires AC power. For unattended use, **Overview → Settings → Prevent idle sleep on AC power** is optional.

<table align="center">
  <thead>
    <tr><th scope="col" align="center">Work hours</th><th scope="col" align="center">Target reset</th><th scope="col" align="center">Open at</th></tr>
  </thead>
  <tbody>
    <tr><td align="center">08:00–12:00</td><td align="center">10:00</td><td align="center"><strong>05:00</strong></td></tr>
    <tr><td align="center">13:00–18:00</td><td align="center">15:00</td><td align="center"><strong>10:00</strong></td></tr>
    <tr><td align="center">18:00–23:00</td><td align="center">20:00</td><td align="center"><strong>15:00</strong></td></tr>
  </tbody>
</table>

**Resume in the evening:** Enable continuation at marked openings. Add a fourth opening at **20:00**, choose **Open + continue** and save. Only the purple opening can resume eligible interrupted work. To allow continuation at all four times, choose **Every opening**.

![macOS example: the 20:00 opening is the only one marked for continuation.](Resources/Brand/Plan-evening-en.png)

**Have an agent set your schedule:** Copy this prompt to your agent:

```text
Set up my daily 5hSmoo schedule: https://github.com/lhyfst/5hSmoo
Use the CLI from my installed copy: Contents/Resources/bin/smoo inside the Mac app, or smoo.exe next to 5hSmoo.exe on Windows.
Read my plan and, if available, recent usage. Ask for my work hours if they’re unclear.
Aim for a reset midway through each work period; schedule the opening five hours earlier.
Show me the preview, including work hours, openings, resets and any existing continuation marks.
After I approve, save that preview using its revision and read the plan back. If it changed, ask again.
Keep my mode and permissions unchanged. Don’t add continuation marks. If I’m in Automatic mode, remind me the timeline only runs in Scheduled mode.
```

## TODO

- [ ] Add Linux support.
- [ ] Support five-hour sessions on [Claude Pro / Max (Claude Code)](https://support.claude.com/en/articles/11647753) and eligible models on [MiniMax M Plan Go / Explore / Build](https://platform.minimax.io/docs/m-plan/usage-rules).
- [ ] Track rolling five-hour usage on [GLM Coding Plan Lite / Pro / Max](https://docs.z.ai/devpack/overview) and [Kimi Code (Kimi Plus and above)](https://www.kimi.com/code/docs/en/kimi-code/membership.html).
