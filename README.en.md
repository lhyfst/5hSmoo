# 5hSmoo

Codex on ChatGPT Plus has a five-hour usage limit. **5hSmoo** (Codex 5-hour limit smoother) opens a window early to bring the reset into the middle of your work session. You can use what’s left in one window, then draw on the next. Once quota is available again, the app can also resume a task stopped by the five-hour limit at an opening you’ve marked.

[简体中文](README.md) · [MIT](LICENSE)

## How it works

After a window ends, [the first request that counts toward the limit](https://help.openai.com/en/articles/20001516) starts the next five-hour window. 5hSmoo opens it by sending one small request at the time you choose.

![For the same eight-to-noon work session, A opens at eight and resets at one in the afternoon; B opens at five and resets at ten. Circles mark openings; diamonds mark resets.](Resources/Brand/Window-timing.svg)

The blue band is your **08:00–12:00** work session; the diamonds mark resets. In A, starting at 08:00 puts the reset at 13:00, after the session. In B, opening at 05:00 puts the **10:00 reset halfway through your morning**. Neither the five-hour cap nor the weekly cap changes.

## Install on your Mac

**You don’t need Xcode to install a prebuilt app.** If this repository’s **Releases** page lists a notarized app for your Mac, download it, unzip it and drag `5hSmoo.app` into Applications. Double-click to open it. `Source code (zip)` is not the app.

<details>
<summary>What if only source code is available?</summary>

1. Download and unzip the source. You only need [Apple’s Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools) with Swift 6 or newer to build it, not the full Xcode app. If needed, run `xcode-select --install` in Terminal.
2. In Terminal, type `cd` followed by a space, drag in the folder containing `Package.swift`, press Return and run `bash scripts/build_app.sh`.
3. Drag the resulting `out/5hSmoo.app` into Applications and double-click it.

Or give your agent the repository URL: “Install 5hSmoo. Prefer a notarized app; if only source is available, ask before building. Leave my schedule and automatic sending settings alone.”

</details>

## Set your schedule

1. Sign in to Codex with your personal ChatGPT Plus account. Click the 5hSmoo menu-bar icon → **Settings → Plan** and choose **Default plan**. Its daily openings are **05:00, 10:00, 15:00 and 20:00**.
2. Drag across **Work** to mark your busy hours. Click empty space on **Openings** to add a time, or drag a label to move it. Schedule the opening five hours before the reset you want.
3. Turn on **Automatic opening** in **Overview** and leave the app running and your Mac awake at the scheduled time. In the example below, only **20:00** is marked **Open + continue**: select that action on the time label and enable **Allow continuation at opening** in Overview. The other three times only open a window.

<img src="Resources/Brand/Plan-preview.png" width="720" alt="Plan view: 05:00, 10:00 and 15:00 only open a window. The purple 20:00 label also resumes work. The chart below shows usage across the day.">

<details>
<summary>Plan with an agent</summary>

Get the path to `smoo` from **Settings → More → Copy CLI path**. Ask: “Design a schedule around my work hours and recent usage. Show me the plan and wait for my approval before saving it.”

**Example preview:** `smoo plan preview --open 05:00,10:00,15:00,20:00 --json` previews those four example times without saving anything. Substitute your own times.

</details>

## TODO

- [ ] Support Windows, Linux and other operating systems.
- [ ] Add support for five-hour sessions on [Claude Pro / Max (Claude Code)](https://support.claude.com/en/articles/11647753) and eligible models on [MiniMax M Plan Go / Explore / Build](https://platform.minimax.io/docs/m-plan/usage-rules).
- [ ] Track rolling five-hour usage on [GLM Coding Plan Lite / Pro / Max](https://docs.z.ai/devpack/overview) and [Kimi Code (Kimi Plus and above)](https://www.kimi.com/code/docs/en/kimi-code/membership.html).
