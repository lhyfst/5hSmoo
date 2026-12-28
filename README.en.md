# 5hSmoo

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
English | [简体中文](README.md)

**5hSmoo** (Codex 5-hour limit smoother) is an open-source macOS menu-bar utility designed to keep your development flowing.

Its sole purpose: **By actively aligning the "opening" of your 5-hour quota windows, it ensures your OpenAI/Codex limits reset right when you need them—preventing mid-session interruptions during high-intensity work.**

---

## Why do you need it?

If you use ChatGPT Plus or Codex heavily, you’ve likely run into this frustrating roadblock:
> You start working at **09:00**. You are in the zone, writing code until **11:30**, when a message pops up: "You've reached your limit. Try again after **14:00**." Your momentum is completely crushed for the next two and a half hours.

### Why does this happen? (The default disadvantageous mechanism)
According to [OpenAI's official usage notes](https://help.openai.com/en/articles/20001516), Codex's 5-hour quota windows **do not reset at fixed times**. Instead, after a previous window expires and becomes idle, the **very first counted request** you send starts the next 5-hour timer.

This means:
* If you send your first query at 09:00, your quota window begins at 09:00 and resets at **14:00**.
* If you hit your limit at 11:30, you must wait until 14:00. For your entire morning session, you effectively have only one window of quota.

### How 5hSmoo solves it
5hSmoo lets you schedule automated, lightweight "openings". It runs in the background and sends a tiny request (`Reply with OK.`) ahead of your work session (e.g., at **05:00** in the morning) to pre-trigger the 5-hour window.

See the difference:

| Strategy | Morning Session (09:00 – 12:00) Experience | Available Quota in Prime Hours |
| :--- | :--- | :--- |
| **No Early Opening** (Default) | The window starts at 09:00. You run out at 11:30 and **must wait until 14:00** for a reset. | 1 window of quota (Interrupted) |
| **05:00 Early Opening** (5hSmoo) | At 09:00, 4 hours of the morning window have elapsed. You use the remaining quota, and **it resets smoothly at 10:00** to carry you through the session. | **2 windows of quota** (Uninterrupted) |

> **Note:** 5hSmoo **does not increase your total quota limit**. It simply shifts the reset times, transferring your mandatory idle waiting periods to hours when you are asleep or not working. If you are a light user who never hits limits, you don't need this tool.

---

## Getting Started

### 1. Build from Source (Recommended)
This utility is written natively for macOS and verified on Apple Silicon (macOS 15+). You will need Xcode 16+ (which includes the Swift 6+ toolchain) and Python 3.

```bash
# 1. Clone the repository
git clone https://github.com/heyuan/5hSmoo.git
cd 5hSmoo

# 2. Build and assemble the app bundle
bash scripts/build_app.sh

# 3. Launch the app
open out/5hSmoo.app
```
Once built, the app will run natively in your macOS menu bar. You can drag `out/5hSmoo.app` to your `/Applications` folder for daily use.

### 2. Prompt for your AI Agent (If you prefer to automate)
Copy and paste this prompt to your development agent (Cursor, Windsurf, Devin, or local copilot) to handle the setup:

> Please help me build and run 5hSmoo from this repository:
> 1. Verify that the current platform is macOS.
> 2. Run `bash scripts/build_app.sh` at the project root.
> 3. Once built, launch the application by running `open out/5hSmoo.app`.
> 4. Report back when done. Do not alter my system security settings, my schedule, or enable automatic openings/continuation without asking.

---

## Configuring Your Schedule

Once running, click the menu-bar icon → **Settings** to open the main window:

1. **Pick a Plan**: In the **Plan** tab, we provide a **Default Plan** tailored for standard working hours. Click the "..." button next to the plan name and select **Reset default plan** to apply it instantly.
   * **Openings**: `05:00`, `10:00`, `15:00`, `20:00`
   * **Work Hours**: `08:00–12:00`, `13:00–18:00`, `18:00–23:00`
2. **Fine-tuning**:
   * Drag your mouse across the **Work** row to highlight your busy periods.
   * Click any empty space on the **Openings** row to add an opening time; drag the labels to adjust them.
   * **Golden Rule**: *To get a refresh at time X, count back 5 hours and schedule an opening at X-5.*
3. **Open + Continue (Optional)**:
   Click any scheduled opening label to toggle its action. The default is "Open only". If you want the app to prioritize resuming tasks that were paused due to quota exhaustion at a specific time, choose "Open + continue" (typically best for the last window before you stop working, e.g., 20:00).
4. **Go Live**:
   Go back to the **Overview** tab and switch on **Automatic opening**.

<img src="Resources/Brand/Plan-preview.png" width="720" alt="5hSmoo Schedule Configuration Interface">

*(Note: All schedule and usage data shown in the screenshot are synthetic examples.)*

### 🤖 Let Your Agent Optimize Your Plan
5hSmoo includes a complete CLI. Copy its executable path by choosing **Settings → More → Copy CLI path**, then let your agent analyze your usage history and design a custom plan:

> My 5hSmoo CLI path is `/path/to/smoo`. Analyze my recent usage by running `smoo usage --weeks 4`, then design a custom schedule. Run `smoo plan preview --open 05:00,10:00,15:00,20:00 --json` to show me a preview first, and wait for my confirmation before applying.

---

## Privacy & Security

* **100% Local**: All your usage statistics and plan configurations are stored locally at `~/Library/Application Support/QuotaWindowScheduler/`. No external server uploads ever.
* **Minimal Footprint**: Openings send a bare-minimum `Reply with OK.` request.
* **Zero Intrusion**: 5hSmoo does not alter your proxies, read conversation messages (it only reads conversation metadata from the local app-server), or touch system credentials or sleep settings.
* See [PRIVACY.md](PRIVACY.md) for more details.

---

## Roadmap & TODO

- [ ] Support Windows and other OS platforms
- [ ] Add compatibility for more subscription services with five-hour quota models
- [ ] Improve smooth scheduling algorithms for complex time zones and sleep states

---

## Feedback & Contributing

* **Found a Bug?** Please file an issue directly under [GitHub Issues](https://github.com/heyuan/5hSmoo/issues).
* **Sensitive Disclosures?** If you need to report something privately, email us at [lhyfst@gmail.com](mailto:lhyfst@gmail.com).
* Check out [CONTRIBUTING.md](CONTRIBUTING.md) to get involved. Thank you for your support!
