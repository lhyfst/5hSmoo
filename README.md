# [<img src="Resources/Brand/AppIcon.svg" width="40" height="40" alt="5hSmoo logo">](Resources/Brand/AppIcon-1024.png "Full-size logo · 5h = five hours; Smoo = smoother") 5hSmoo [![Read in Simplified Chinese](Resources/Brand/Language-switch.svg)](README_zh.md "简体中文")

A *smoother* way to work with Codex’s *five-hour* limit. · [CLI reference](doc/CLI.md) · [MIT](LICENSE)

Codex on ChatGPT Plus has a **five-hour quota window**. On macOS and Windows, 5hSmoo can open it early so the reset falls midway through your work session. Once quota is available again, tasks stopped by the limit can resume at an opening you’ve marked.

## How it works

You choose when to open a window. If no window is active at that time, 5hSmoo sends a small request to Codex. [That first counted request](https://help.openai.com/en/articles/20001516) starts the five-hour clock.

Suppose you work **08:00–12:00**. If your first request is at 08:00, the reset comes at 13:00, after you finish. **Open at 05:00 instead, and the reset falls at 10:00.** You can use the first window’s remaining quota before 10:00 and fresh quota for the rest of the morning.

![A 05:00 opening resets at 10:00. During an 08:00–12:00 work session, the first two hours use the remaining quota and the last two use fresh quota.](Resources/Brand/Window-timing-en.svg)

If an opening is missed, macOS may open the window later; Windows skips it. [Late openings and continuation](doc/Scheduling.md).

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

Automatic opening and continuation are both off by default. Planning and viewing quota do not turn them on.

1. Download the **Windows x64 portable ZIP** and `SHA256SUMS.txt` from the [latest release](https://github.com/lhyfst/5hSmoo/releases/latest). The Windows preview is unsigned.
2. Check the ZIP with `Get-FileHash` in PowerShell and compare it with the matching entry in `SHA256SUMS.txt`. Extract it once, keep both executables and the DLLs together, and double-click **`5hSmoo.exe`**. The desktop app is in Chinese; `smoo.exe` is the [command-line interface](doc/CLI.md#windows-x64).

To uninstall, turn off launch at login if you enabled it, quit 5hSmoo, and delete the extracted folder. Your saved schedule stays in `%LOCALAPPDATA%\5hSmoo`.

## Set your schedule

Open **Settings → Plan** from the 5hSmoo menu bar icon (macOS) or tray menu (Windows). In the Chinese Windows preview, Plan is the second tab.

1. **Mark your work hours.** Drag across the **Work** row to mark when you use Codex most.
2. **Choose when you want fresh quota.** Pick a reset time inside each work period.
3. **Count back five hours.** Click that earlier time in the **Openings** row. Drag an existing opening to move it.

Give a new plan a unique name. **Save plan** on macOS or preview and confirm on Windows to switch to it. Cancel to keep the current plan. On macOS, timeline edits to an existing plan still save automatically.

To run the plan, turn on **Enable** in the menu bar or tray menu and leave 5hSmoo running. Your computer needs to be awake and online at opening time; the screen can be off. For overnight use, **Overview → Settings** has an optional **Prevent idle sleep on AC power** switch.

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

**Resume in the evening:** Add a fourth opening at **20:00**, select it and choose **Open + continue**. Save the plan, then turn on **Allow continuation at opening** in Overview. Only the purple opening can resume an eligible interrupted task; the other three just open windows.

![macOS example: the 20:00 opening is the only one marked for continuation.](Resources/Brand/Plan-evening-en.png)

**Have an agent set your schedule:** Copy this prompt to your agent:

```text
Set up my daily 5hSmoo schedule: https://github.com/lhyfst/5hSmoo
Use the CLI from my installed copy: Contents/Resources/bin/smoo inside the Mac app, or smoo.exe next to 5hSmoo.exe on Windows.
Read my plan and, if available, recent usage. Ask for my work hours if they’re unclear.
Aim for a reset midway through each work period; schedule the opening five hours earlier.
Show me the preview, including work hours, openings, resets and any existing continuation marks.
After I approve, save that preview using its revision and read the plan back. If it changed, ask again.
Don’t enable automatic sending or add continuation marks for me.
```

## TODO

- [ ] Add Linux support.
- [ ] Support five-hour sessions on [Claude Pro / Max (Claude Code)](https://support.claude.com/en/articles/11647753) and eligible models on [MiniMax M Plan Go / Explore / Build](https://platform.minimax.io/docs/m-plan/usage-rules).
- [ ] Track rolling five-hour usage on [GLM Coding Plan Lite / Pro / Max](https://docs.z.ai/devpack/overview) and [Kimi Code (Kimi Plus and above)](https://www.kimi.com/code/docs/en/kimi-code/membership.html).
