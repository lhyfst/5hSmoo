# [<img src="Resources/Brand/AppIcon.svg" width="40" height="40" alt="5hSmoo logo">](Resources/Brand/AppIcon-1024.png "Full-size logo · 5h = five hours; Smoo = smoother") 5hSmoo [![Read in Simplified Chinese](Resources/Brand/Language-switch.svg)](README_zh.md "简体中文")

A *smoother* way to work with Codex’s *five-hour* limit. · [CLI reference](doc/CLI.md) · [MIT](LICENSE)

Codex on ChatGPT Plus has a **five-hour quota window**. On macOS and Windows, 5hSmoo can open it early so the reset falls midway through your work session. Once quota is available again, tasks stopped by the limit can resume at an opening you’ve marked.

**At the scheduled time, 5hSmoo must be running and your computer must be awake and online.** The screen can be locked or off. If your MacBook is asleep with the lid closed, or shut down, 5hSmoo cannot open a window or resume a task. It does not wake your Mac.

## How it works

You choose when to open a window. If no window is active at that time, 5hSmoo sends a small request to Codex. [That first counted request](https://help.openai.com/en/articles/20001516) starts the five-hour clock.

Suppose you work **08:00–12:00**. If your first request is at 08:00, the reset comes at 13:00, after you finish. **Open at 05:00 instead, and the reset falls at 10:00.** You can use the first window’s remaining quota before 10:00 and fresh quota for the rest of the morning.

![A 05:00 opening resets at 10:00. During an 08:00–12:00 work session, the first two hours use the remaining quota and the last two use fresh quota.](Resources/Brand/Window-timing-en.svg)

If the previous window is still active, 5hSmoo won’t start another. On macOS a late opening may still be useful; Windows skips missed openings. A late opening does not carry permission to resume a task. [How late openings and continuation work](doc/Scheduling.md).

## Install

### macOS (stable)

**From an app package:** Open the [latest stable release](https://github.com/lhyfst/5hSmoo/releases/latest). If a notarized app ZIP is available for your computer, unzip it, drag `5hSmoo.app` into Applications, and open it. If you see only `Source code (zip)`, build from source instead.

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

1. Sign in to GitHub and open [Windows preview builds](https://github.com/lhyfst/5hSmoo/actions/workflows/windows.yml?query=is%3Asuccess). Choose a successful run and download **`5hSmoo-Windows-x64`** under **Artifacts**. The preview is unsigned.
2. Extract the download. In PowerShell, run `Get-FileHash .\5hSmoo-Windows-x64.zip` and compare the result with the included `.sha256` file. Extract the inner ZIP and keep both executables and the DLLs together. Double-click **`5hSmoo.exe`** to open the desktop app (currently in Chinese); `smoo.exe` is the [command-line interface](doc/CLI.md#windows-x64).
3. Enter your work hours and opening times, preview the schedule, then save it. To open windows automatically, sign in to the native Codex CLI with your personal Plus account and enable automatic opening. Keep 5hSmoo running in the tray and the PC awake. Missed openings are skipped.
4. For an opening that should also resume an interrupted task, mark that time in the schedule and separately enable continuation. For example, mark only **20:00**. If 5hSmoo observed the five-hour quota run out and recover, it can resume an eligible conversation instead of sending the small opening request.

To uninstall, quit the app and delete the extracted folder. Your saved schedule stays in `%LOCALAPPDATA%\5hSmoo`.

## Set your schedule on macOS

Open **5hSmoo → Settings → Plan**.

1. **Mark your work hours.** Drag across the **Work** row to mark when you use Codex most.
2. **Choose when you want fresh quota.** Pick a time inside each work period, not after it ends.
3. **Count back five hours.** Click the **Openings** row to add that earlier time, or drag a label to move it. Turn on **Automatic opening** in **Overview** and leave the app running and your computer awake at opening time.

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

**Resume in the evening:** the plan below adds a fourth opening at **20:00**. Select that time, choose **Open + continue**, and enable **Allow continuation at opening** in Overview. Only the purple opening can resume an interrupted task; the other three just open windows.

![Plan view with a single purple Open + continue marker at 20:00 and a usage curve across the day.](Resources/Brand/Plan-evening-en.png)

**Have an agent set your schedule:** Copy this prompt to your agent:

```text
Set up my daily 5hSmoo schedule: https://github.com/lhyfst/5hSmoo
Find the installed 5hSmoo.app and use its Contents/Resources/bin/smoo.
Read my plan and recent usage. Ask for my work hours only if they’re unclear.
Aim for a reset in the middle of each work period. Open five hours earlier.
Preview my work hours, resets, openings and any continuation marks.
Wait for my approval, then save the preview and read the plan back to verify it.
Don’t enable automatic sending or add continuation marks for me.
```

## TODO

- [ ] Add Linux support.
- [ ] Support five-hour sessions on [Claude Pro / Max (Claude Code)](https://support.claude.com/en/articles/11647753) and eligible models on [MiniMax M Plan Go / Explore / Build](https://platform.minimax.io/docs/m-plan/usage-rules).
- [ ] Track rolling five-hour usage on [GLM Coding Plan Lite / Pro / Max](https://docs.z.ai/devpack/overview) and [Kimi Code (Kimi Plus and above)](https://www.kimi.com/code/docs/en/kimi-code/membership.html).
