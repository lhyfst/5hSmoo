<h1><img src="Resources/Brand/AppIcon.svg" width="40" height="40" align="middle" alt="">&nbsp;5hSmoo&nbsp;<sup><a href="README.md" title="简体中文">中文</a> · EN</sup></h1>

ChatGPT Plus has a five-hour usage limit for Codex. **5hSmoo** opens a quota window early so that the reset can fall in the middle of your work session. You can use what’s left in the first window, then start using the next. If the limit interrupts a task, 5hSmoo can resume it at a scheduled opening once quota is available again.

*A smoother way to work with Codex’s five-hour limit.* · [MIT](LICENSE)

## How it works

Once a window ends, [the first request that counts toward your quota](https://help.openai.com/en/articles/20001516) starts the next five-hour timer. Say you work **08:00–12:00**. A first request at 08:00 means no reset until 13:00. If 5hSmoo sends a small request at **05:00**, the reset falls at **10:00** instead: two hours of work with the first window’s remaining quota, then two with fresh quota. The five-hour and weekly limits stay the same.

![Opening at 05:00 puts the reset at 10:00. Use the first window from 08:00 to 10:00 and the second from 10:00 to noon.](Resources/Brand/Window-timing-en.svg)

## Install

### Install the packaged app

Open [GitHub Releases](https://github.com/lhyfst/5hSmoo/releases). If a notarized app is available for your Mac, download and unzip it, drag `5hSmoo.app` into Applications, and double-click it. **No Xcode required.** If you only see `Source code (zip)`, use the source instructions below.

### Build from source

You need Apple’s Command Line Tools with Swift 6 or newer, not the full Xcode app. If the tools aren’t installed, run `xcode-select --install` in Terminal. Once they’re ready, run:

```sh
git clone https://github.com/lhyfst/5hSmoo
cd 5hSmoo
bash scripts/build_app.sh
```

Drag `out/5hSmoo.app` into Applications and open it.

### Have an agent install it

Copy this prompt to your agent:

```text
Install 5hSmoo on this Mac: https://github.com/lhyfst/5hSmoo
Prefer a notarized app for this Mac from Releases. Verify the signature, notarization and checksum.
If only source is available, ask me before compiling. Once I agree, build and install it.
Install to ~/Applications and open it. Ask before replacing an existing copy.
Leave my schedule and automatic sending settings alone. Tell me the installed path and version.
```

## Set your daily schedule

Sign in to Codex with your personal ChatGPT Plus account, then open **5hSmoo → Settings → Plan** from the menu bar.

1. **Mark your work hours.** Drag across the **Work** row to mark when you use Codex most, for example 08:00–12:00 and 13:00–18:00.
2. **Pick your reset times.** When would fresh quota help? You might choose 10:00 for the morning and 15:00 for the afternoon.
3. **Enter the opening times.** Count back five hours from each reset. Click empty space on **Openings** to add a time, or drag an existing label. **Enter the opening, not the reset.**

| When I work | When I want fresh quota | Time to enter in Openings |
| --- | --- | --- |
| 08:00–12:00 | 10:00 | **05:00** |
| 13:00–18:00 | 15:00 | **10:00** |
| 18:00–23:00 | 20:00 | **15:00** |

When you’re ready, turn on **Automatic opening** in **Overview**. Leave the app running and your Mac awake at opening time. The example below adds **Open + continue at 20:00**: select that action on the 20:00 label and enable **Allow continuation at opening** in Overview. Work can then resume at 20:00, not five hours later. The other three times only open a window.

![Plan view: only the purple 20:00 opening can resume work. The chart shows usage intensity across the day.](Resources/Brand/Plan-evening-en.png)

### Have an agent set the schedule

Copy this prompt. The agent can find the app itself:

```text
Set up my daily 5hSmoo schedule on this Mac: https://github.com/lhyfst/5hSmoo
Locate the installed 5hSmoo.app and use its bundled Contents/Resources/bin/smoo.
Read my current plan and recent usage. If my work hours are unclear, ask me for them.
Aim for a reset in the middle of each work period and schedule an opening five hours earlier.
Preview the work hours, resets and openings, including which openings would resume tasks.
Once I confirm, save that preview and read the plan back to verify it. Don’t enable automatic opening or continuation for me.
```

## TODO

- [ ] Support Windows, Linux and other operating systems.
- [ ] Support five-hour sessions on [Claude Pro / Max (Claude Code)](https://support.claude.com/en/articles/11647753) and eligible models on [MiniMax M Plan Go / Explore / Build](https://platform.minimax.io/docs/m-plan/usage-rules).
- [ ] Track rolling five-hour usage on [GLM Coding Plan Lite / Pro / Max](https://docs.z.ai/devpack/overview) and [Kimi Code (Kimi Plus and above)](https://www.kimi.com/code/docs/en/kimi-code/membership.html).
