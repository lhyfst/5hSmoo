# ![](Resources/Brand/AppIcon-40.png "5h = five hours; Smoo = smoother") 5hSmoo [![Read in Simplified Chinese](Resources/Brand/Language-switch.svg)](README_zh.md "简体中文")

A smoother way to work with Codex’s five-hour limit. · v0.4.1 · [MIT](LICENSE)

Codex on ChatGPT Plus has a five-hour usage limit. 5hSmoo is a Mac menu-bar app that opens a window early so the reset can fall in the middle of your work session. You can use what’s left in the first window, then draw on the next. If a task hits the limit, the app can resume it at a scheduled opening once quota is available again.

## How it works

After a window ends, [the next request that counts toward your quota](https://help.openai.com/en/articles/20001516) starts a new five-hour timer. 5hSmoo sends that small request at the time you choose.

![A 05:00 opening resets at 10:00. During an 08:00–12:00 work session, the first two hours use the remaining quota and the last two use fresh quota.](Resources/Brand/Window-timing-en.svg)

For an **08:00–12:00** session, an 08:00 opening resets at 13:00, after you finish. A **05:00 opening resets at 10:00**, halfway through your morning. The timing changes; the five-hour and weekly limits do not.

## Install on macOS

**From an app package:** Open [Releases](https://github.com/lhyfst/5hSmoo/releases). If a notarized app ZIP is listed for your Mac, unzip it, drag `5hSmoo.app` into Applications and open it. No Xcode needed. If you see only `Source code (zip)`, use the source instructions below.

<details>
<summary>Build v0.4.1 from source</summary>

Use Apple’s Command Line Tools with Swift 6 or newer; you don’t need the full Xcode app. If the tools aren’t installed, run `xcode-select --install` first. Then run:

```sh
git clone --branch v0.4.1 https://github.com/lhyfst/5hSmoo
cd 5hSmoo
bash scripts/build_app.sh
```

Drag `out/5hSmoo.app` into Applications and double-click it. Its icon appears in the menu bar.

</details>

<details>
<summary>Have an agent install it · copy prompt</summary>

```text
Install 5hSmoo v0.4.1 on this Mac: https://github.com/lhyfst/5hSmoo
Prefer the notarized app for my Mac from Releases.
Verify its checksum, signing identity and notarization before installing.
If only source is available, ask before building that tag.
Install to ~/Applications and open it. Ask before replacing an existing copy.
Leave my schedule and automatic sending settings alone. Report the path and version.
```

</details>

## Set your schedule

Sign in to Codex with your personal ChatGPT Plus account. In the menu bar, open **5hSmoo → Settings → Plan**.

1. **Mark your work hours.** Drag across the **Work** row to mark when you use Codex most.
2. **Choose when you want fresh quota.** Pick a time inside each work period, not after it ends.
3. **Count back five hours.** Click the **Openings** row to add that earlier time, or drag a label to move it. Turn on **Automatic opening** in **Overview** and leave the app running and your Mac awake at opening time.

| Work hours | Desired reset | Opening to enter |
| :--- | :--- | :--- |
| 08:00–12:00 | 10:00 | **05:00** |
| 13:00–18:00 | 15:00 | **10:00** |
| 18:00–23:00 | 20:00 | **15:00** |

**Resume in the evening:** the plan below adds a fourth opening at **20:00**. Select that time, choose **Open + continue**, and enable **Allow continuation at opening** in Overview. Only the purple opening can resume an interrupted task; the other three just open windows.

![Plan view with a single purple Open + continue marker at 20:00 and a usage curve across the day.](Resources/Brand/Plan-evening-en.png)

<details>
<summary>Have an agent set my schedule · copy prompt</summary>

```text
Set up my daily 5hSmoo schedule: https://github.com/lhyfst/5hSmoo
Find the installed 5hSmoo.app and use its Contents/Resources/bin/smoo.
Read my plan and recent usage. Ask for my work hours only if they’re unclear.
Aim for a reset in the middle of each work period. Open five hours earlier.
Preview my work hours, resets, openings and any continuation marks.
Wait for my approval, then save the preview and read the plan back to verify it.
Don’t enable automatic sending or add continuation marks for me.
```

</details>

## TODO

- [ ] Support Windows and Linux.
- [ ] Support five-hour sessions on [Claude Pro / Max (Claude Code)](https://support.claude.com/en/articles/11647753) and eligible models on [MiniMax M Plan Go / Explore / Build](https://platform.minimax.io/docs/m-plan/usage-rules).
- [ ] Track rolling five-hour usage on [GLM Coding Plan Lite / Pro / Max](https://docs.z.ai/devpack/overview) and [Kimi Code (Kimi Plus and above)](https://www.kimi.com/code/docs/en/kimi-code/membership.html).
