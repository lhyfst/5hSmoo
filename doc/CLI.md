# `smoo` CLI · 命令行指南

[English README](../README.md) · [中文首页](../README_zh.md)

## Opening modes · 开窗方式（macOS / Windows）

Preview one example at a time. Adjust the times as needed. On Windows use `.\smoo.exe` in place of `smoo`. 下列示例只预览，不会发送或写入。时间可改，Windows 请将命令名换成 `.\smoo.exe`。

```sh
smoo plan preview --mode automatic --continuation off --json
smoo plan preview --mode automatic --continuation on --hours 22:00-06:00 --json
smoo plan preview --mode scheduled --missed delay --resume marked --continuation on --json
smoo plan preview --mode scheduled --missed skip --resume every --continuation off --json
```

`--mode automatic` needs no profile. `--hours all` (default) or `HH:mm-HH:mm` limits **continuation starts**, not ordinary openings. `--mode scheduled` requires both `--missed delay|skip` and `--resume marked|every`. Delay with continuation enabled includes eligible late openings. For portable scripts, edit the timeline separately. A timeline edit alone never changes the mode.

自动模式无需方案。`--hours` 默认全天，仅限制发起续跑的时间，可跨午夜。定时模式须明确错过后补开或跳过，以及仅标记点或每次开窗。选择补开并授权续跑时，授权包含有效期内的补开。编辑时间轴和切换模式请分开预览，单改时间轴不改变模式。

**Only after explicit approval**, repeat the reviewed arguments with `plan apply` in place of `plan preview`, adding `--expect-revision N --confirm` using that preview’s `revision`. This sets continuation permission, **not** the background switch. If already enabled, the new mode can immediately send a request. On conflict, preview again. [Scheduling rules](Scheduling.md).

**本人确认后**才把 `plan preview` 换成 `plan apply`，保留其余参数并追加 `--expect-revision N --confirm`（N 为预览的 `revision`）。这会设置续跑授权，不改变后台总开关；若已经启用，保存后可能立即发送。遇到冲突重新预览。详见[调度规则](Scheduling.md#简体中文)。

## Windows x64

Open PowerShell in the extracted folder containing **both** executables and their DLLs. `5hSmoo.exe` is the desktop app; `smoo.exe` is the CLI. No `PATH` change is needed. Planning is offline; automatic opening and continuation each require explicit consent on this installation. 在完整解压的程序目录打开 PowerShell。下面四个示例只查看或预览，不授权、不发送。

```powershell
.\smoo.exe help
.\smoo.exe status --offline --json
.\smoo.exe plan show --json
.\smoo.exe plan preview --blocks '08:00-12:00' --open '05:00' --json
```

| Windows commands / 命令 | Effect / 用途 |
|---|---|
| `help`, `version` | Add `--json` to any command. Use `$env:QWS_LANG = 'en'` for English CLI output. 所有命令均支持 JSON；命令行默认中文。 |
| `status [--offline]` | Offline: no Codex call or cached reading (`source: none`). Live: reads quota without storing it. If discovery fails, set `$env:QWS_CODEX` to the absolute local path of your trusted, signed-in native `codex.exe`, not a `.cmd` shim. 离线无读数；实时查询不留历史。找不到 Codex 时，指定你已登录、可信的原生程序的本机绝对路径。 |
| `plan show`, `plan recommend [--blocks LIST]` | Show the current plan, or suggest openings from work hours without saving. 查看现有方案，或按工作时段推荐，不写入。 |
| `plan preview`, `plan apply` | Preview accepts `--blocks LIST`, `--open LIST`, `--name NAME` (`none` clears a list). To save, repeat the reviewed arguments with `apply --expect-revision N`, using the preview’s `revision`; on exit `3`, preview again. 预览后如需保存，用同一组参数和预览的修订号执行 `apply`；冲突时重新预览。 |
| `plan preview` / `apply` with `--new --name NAME` | Start a separate blank plan. Include both flags in the preview and confirmed apply; only apply saves and switches. Omit `--new` to edit the active plan. 新建方案从空白开始，预览和确认保存都要带上这两个参数。保存后才切换，不改变授权。 |
| `profile list`, `profile use ID_OR_NAME [--expect-revision N]` | List plans and templates; `use` saves the selection. 列出或切换方案；`standard-day` 是可选模板。 |
| `plan preview` / `apply` with `--continue-at LIST` | Mark a subset of `--open` (e.g. `20:00`); `none` clears the marks. 续跑只能标在已有开窗上，单独标记不授权发送。 |
| `automation show\|on\|off [--expect-revision N]` | `on` authorizes this installation to make scheduled requests using the eligible signed-in personal Plus account. `off` stops new openings **and** continuations. 显式开启才会发送；关闭后不会再触发。 |
| `continue show\|on\|off [--expect-revision N]` | Read or change continuation permission for the saved scope. Both grants are required. 续跑另行授权，只在允许的开窗时机执行。 |
| `settings keep-awake show\|on\|off [--expect-revision N]` | Read or set `keepAwakeOnAC` without changing the plan or either sending permission. Default: off. 只读或设置接电防空闲睡眠偏好，不授予开窗或续跑权。 |

For `automation on` or `continue on` with Automatic, delayed or every-opening settings, also supply `--confirm --expect-revision N`. 自动模式、允许补开或每次续跑时，Windows 启用授权还须加上确认参数和当前修订号。

Leave `5hSmoo.exe` running in the tray and the PC awake and online. Older schedules skip missed openings until the user confirms delay. `smoo.exe scheduler run` is the tray's child process, not a manual send command. 保持托盘运行、电脑醒着且联网；旧版计划在确认允许延迟前仍跳过错过的开窗。退出应用不会留下后台调度。

The GUI and CLI share `%LOCALAPPDATA%\5hSmoo` (`QWS_HOME` can override it with a private absolute local directory). 图形界面与 CLI 共用此计划目录。**The rest of this guide is for macOS only. 下文仅适用于 macOS。**

## macOS first run · macOS 从哪里开始

Installing `5hSmoo.app` does **not** add `smoo` to `PATH`. The bundled CLI shares the app’s plans and permissions. This example looks in `~/Applications`, then `/Applications`; set `SMOO` yourself if you use a different copy.

安装不会修改 `PATH`。下例会先找个人「应用程序」目录，再找系统的「应用程序」目录。若装在其他位置，把 `SMOO` 指向你正在用的那一份；路径含空格时保留双引号。

```sh
SMOO="$HOME/Applications/5hSmoo.app/Contents/Resources/bin/smoo"
[ -x "$SMOO" ] || SMOO="/Applications/5hSmoo.app/Contents/Resources/bin/smoo"
smoo() { "$SMOO" "$@"; }
smoo version
QWS_LANG=en smoo help
smoo status --offline --json
```

For a local build, the path from the repository root is `out/5hSmoo.app/Contents/Resources/bin/smoo`. The shell function above also lets you paste reviewed `smoo plan apply …` commands without installing anything globally. 本地构建可改用这个相对路径；上面的函数只在当前 shell 生效。

| If you want to… / 目的 | Start here / 命令 | Effect / 边界 |
|---|---|---|
| Inspect / 查看 | `status`, `doctor --redact`, `plan show` | No model request. Live status can record quota readings locally. 不发模型请求；实时额度读数可存入本机历史。 |
| Try a plan / 试算 | `plan recommend`, `plan preview`, `simulate` | No plan saved, no send. 不改方案，不开窗。 |
| Save a plan / 保存 | `plan apply` | Writes the active plan, not consent. An already-authorized app follows the new plan. 不开授权；已经获准运行的 App 会按新方案执行。 |
| Check a manual opening / 预检 | `anchor --dry-run` | Checks live readings; sends nothing. 只检查，不发送。 |
| Open or continue / 开窗或续跑 | `anchor --yes`, `automation on`, `continue on` | `--yes` requests a real one-off opening; `on` changes permissions for future scheduled sends. These are the user's decisions, not setup steps for an agent. 由本人决定；不要让代理代开授权。 |

## Plan: inspect → preview → save · 查看、预览、保存

The plan repeats every day in its configured time zone. **Opening** = when the app would start a window; **refresh** = its expected end five hours later. A refresh with no opening at that time sends nothing. 方案不分周几；开窗是起点，刷新是预计终点。仅刷新不发请求。

```sh
smoo plan show
smoo plan preview --blocks 08:00-12:00,13:00-18:00,18:00-23:00 \
  --open 05:00,10:00,15:00,20:00 --json
```

Inspect `windows` (`start`, `refresh`, `mode`) and `points`. For example, `20:00` opens a window ending at `01:00` the next day; `01:00` is not another request. Check any inherited continuation marks. **Only if you want to save it**, run the returned `applyCommand` in the shell above, then `smoo plan show --json`. If the revision changed, preview again rather than removing the guard.

看清预览的起止时间与各窗口的 `mode`（尤其是从现有方案保留的续跑标记）。例如 `20:00` 开窗，次日 `01:00` 仅刷新。想保存才执行输出中的 `applyCommand`，再用 `plan show --json` 核对。遇修订冲突请重新预览，不要去掉保护参数。

| Subcommand / 子命令 | What it does / 用途 |
|---|---|
| `plan show` (or `plan`) | Show saved profiles, the active plan, windows and marks. 查看现有方案、窗口及标记。 |
| `plan recommend` | Suggest openings from `--blocks` or saved work hours; add `--habit` to use recent turn times instead. No write. In JSON, `previewCommand` starts with `plan preview` (prepend `smoo`). 根据工作时段或使用习惯给建议，不保存；输出的预览参数前需加 `smoo`。 |
| `plan preview` | Show the proposed plan and a revision-guarded `applyCommand` starting with `smoo plan apply`. 输出拟定方案和可复核的保存命令，不写入。 |
| `plan apply` | Save changes to the active profile (create one if needed). The generated command pins openings and marks instead of rerunning recommendation. 保存当前方案；预览生成的命令固定开窗与标记，不重算推荐。 |

| Option / 参数 | Meaning / 规则 |
|---|---|
| `--blocks LIST` | Work periods, e.g. `08:00-12:00,13:00-18:00`. No overlaps; split overnight work at midnight (`22:00-24:00,00:00-02:00`). `none` clears work hours. 工作范围不是开窗点；不重叠，跨午夜分两段。 |
| `--open LIST` | **Start** times, e.g. `05:00,20:00`. Replaces all openings; `none` clears them and their marks. 开窗时刻整组替换；清空开窗也会清空标记。 |
| `--refresh LIST` | Legacy alternative: specify window **ends** instead (`01:00` → opening at `20:00` the previous day). Accepts `none`. Use one source of times: `--open` cannot accompany `--refresh` or `--recommend`. 旧参数填终点而非起点；不要混用开窗来源。 |
| `--continue-at LIST` | Replace the **entire** set of marked openings: `--continue-at 20:00` marks only the evening opening; `none` clears just the marks. Only actual openings in the resulting plan qualify. If omitted, unchanged openings retain their marks; moving/removing one loses its mark. 标记必须是开窗而非单纯刷新；移动不继承，省略不等于清空。旧 `--continue` 不再接受。 |
| `--recommend` | For `preview`/`apply`, compute suggested openings. Work hours stay unchanged unless `--blocks` is explicit; inferred hours are model inputs, not a replacement schedule. 在预览或保存时计算推荐；不显式传 `--blocks` 就不改工作时间。 |
| `--habit`, `--habit-scope all` / `work`, `--days N` | `--habit` uses recent turn times/durations, not messages. On `preview`/`apply` it requires `--recommend`. Both scope and days require `--habit`. Default: `all`, 28 days; `N` must be a positive integer. `work` filters to explicit or saved nonempty blocks. Need ≥3 active days and ≥10 turns in scope. 默认看全天；`work` 只看指定或已设时段，范围内样本不足会说明原因。 |
| `--name NAME`, `--timezone ZONE` | Name the active profile (quote spaces); use an IANA zone such as `Asia/Shanghai`, or `system` to follow the Mac. 方案名含空格需引号；可指定时区或跟随系统。 |
| `--expect-revision N` | `preview`/`apply`: require the integer config revision you reviewed. On conflict nothing is written (exit `3`). 要求修订号匹配，避免覆盖另一处的修改。 |
| `--from-recommendation SOURCE` | For generated **apply** snapshots only: requires `--open` and `--expect-revision`, without `--recommend`. Values: `workTime`, `habitAllDay`, `habitWorkHours`. Records the source, not permission to send. 仅记录采用来源，不重算习惯、不授权。 |

Use `--flag value`, not `--flag=value`. Supply each list as **one** argument: `--open 05:00,10:00`, not two `--open` flags. Opening, refresh and mark lists take distinct times from `00:00` through `23:59`; `24:00` is only a work-block end. Gaps under five hours may be saved with a warning; a still-active window cannot be opened again. 时间列表一次传完整，不能重复时刻；间隔不足五小时可保存，但到点可能跳过。

Two read-only alternatives / 两种只读试算：

```sh
smoo plan recommend --blocks 09:00-13:00,19:00-23:00
smoo plan recommend --habit --habit-scope work --blocks 09:00-13:00 --days 14 --json
```

## Profiles & strategies · 方案和策略

| Command (after `smoo`) / 命令 | Effect / 说明 |
|---|---|
| `profile list` | Saved profiles and available templates; names or IDs identify a profile (prefer ID in scripts). 列出已存方案及模板，脚本优先用 ID。 |
| `profile use NAME` | Switch the active plan. `standard-day` selects the built-in template or its saved copy without overwriting other profiles. 切换当前方案；模板不是自动启用的默认值。 |
| `profile new NAME [--copy]` | Create empty, or copy the active schedule and marks. An existing active profile stays selected; if this is the first saved profile, it becomes active. 新建空方案或复制当前方案，不替换已有当前项。 |
| `profile rename OLD NEW`, `profile delete NAME` | Rename/delete a saved profile. Cannot delete the last one; deleting the active one selects a remaining plan. 改名或删除；至少保留一份。 |
| `strategy list` | Lists IDs, selected strategy, parameter keys, defaults and inclusive ranges (`--json` for scripts). 查看可用策略和参数范围。 |
| `strategy use ID [--param key=value]… [--expect-revision N]` | Select a strategy; `--param` is repeatable, one numeric assignment per flag (last value for the same key wins). Use an integer revision: unlike `plan apply`, this command ignores a nonnumeric revision. 保存策略可重复传参数；修订保护请传整数。 |
| `strategy clear` | Clear the strategy: observe only. Only `targets` and `targets-strict` support background sending; `natural`, `earliest`, `protect-next`, `lookahead` do not. 取消策略后只观察；只有两种目标策略会在后台发送。 |

## Status, scheduling & continuation · 诊断、调度与续跑

| Command / 命令 | Effect / 说明 |
|---|---|
| `status [--confirm] [--offline]` | Window, next action and reason. Normally reads live; `--confirm` takes two reads ~25 s apart; `--offline` uses local readings only, even with `--confirm`. Check `source` (`live`, `cached`, `none`) and `readError`. 预测不是已确认的开窗；离线不会请求新读数。 |
| `doctor [--redact [--with-schedule]]` | Inspect runtime, login, route and config. For an issue, use `doctor --redact`: no paths, profile names or account IDs; schedule counts only. `--with-schedule` adds exact times to the redacted summary. 排查先用脱敏摘要；完整诊断或具体作息不要直接公开。 |
| `pause [--today]`, `resume` | Pause indefinitely, or until the next midnight in the **plan's** zone. `resume` lifts both pauses; it does not grant permissions. 当天暂停不会取消长期暂停；恢复也不补发错过的请求。 |
| `automation [status]`, `automation on`, `automation off` | View or change **background opening permission** (initially off). `on` picks `targets` only if no strategy is selected. A due opening needs a running menu-bar app, awake Mac, eligible currently signed-in personal Plus account and two reads confirming idle. 授权跟随这台 Mac 的计划和当前符合条件的登录账号；`off` 阻止新的后台开窗与续跑。 |
| `anchor --dry-run`, `anchor --yes` | Manual check vs. one real opening. Dry run sends nothing. `--yes` is separate one-time consent: only after checks pass, send the small `Reply with OK.` request and verify against quota readings. 不需开启后台授权；结果不明不会自动重发。 |
| `threads [--interrupted] [--limit N] [--show-titles]` | Inspect last-turn status without loading messages. Limit defaults to 15, clamped to 1–100 **before** filtering for quota interruptions. Titles and IDs hidden unless requested. 默认不显示标题和 ID；带 `--show-titles` 的结果留在本机。 |
| `continue [status]`, `continue on [--hours N]`, `continue off` | View or change **separate continuation permission**. Look back 1–72 whole hours; initially 24, omission keeps the saved value. `off` cancels unsent continuations, not ordinary openings or work already started. 查看或设置续跑总开关；已开始的任务须回原对话停止。 |

**A mark is not consent.** Both permissions must be on. At an opening within the allowed scope, 5hSmoo can resume eligible conversations interrupted by the five-hour limit, at most one per workspace. This may change files and consume quota. If none qualify, only an ordinary opening is considered. After attempting a continuation, no extra opener is sent.

**时点标记不是总授权。** 只有后台开窗和续跑均已授权，且本次开窗在允许范围内，才会继续因五小时额度耗尽而中断的原对话，每个工作区最多一条。续跑可能改项目、消耗额度。没有合格任务时只考虑普通开窗，尝试续跑后不会再发小请求。

## History & tools · 历史、模拟及工具

| Command / 命令 | Effect / 说明 |
|---|---|
| `stats [--weeks N]` | Observed peaks per weekly quota period and five-hour window statistics. Default 8 periods, clamped to 1–52. `isLowerBound` in JSON flags incomplete coverage near the end. 周用量是每个额度周期观测到的最高值，不是账户结算值。`isLowerBound` 表示周期末读数不完整。 |
| `usage [--weeks N] [--slot M]` | Average intensity by time of day. Default 4 weeks (clamped to 1–12); slot length **15, 30 or 60** minutes (default 30). `windowsPerHour: 1` means one window's worth used per hour, not one opening per hour; check `observed` for coverage. 没有读数不等于没有使用。 |
| `log [--tail N] [--kind KIND]` | Filter local events by kind, then take the last N (default 40, minimum 1). Kinds include `anchor`, `decision`, `power`, `read`, `notice`, `config`. 按类型过滤后取最近 N 条。 |
| `repair ledger` | Only for a damaged opening ledger: moves it aside, preserves the original, and removes that block on future checks. Healthy ledger: no change. 只修复损坏的开窗记录；不授予新权限。 |
| `simulate [OPTIONS]` | Offline comparison on synthetic scenarios, not real usage. `--scenario` and `--strategy` take `all` (defaults) or **one comma-separated list** of IDs. `--heavy-hours` = hours of heavy use per full window (default 3); `--days` = simulation days (28); `--poll` = simulated polling minutes (10). Use positive values. `--events` includes the timeline; repeat `--param key=value` for strategy-specific overrides. 离线模拟；天数与习惯分析各自独立，结果不保存为方案。 [Scenario IDs / 场景列表](../Sources/QWSCore/Sim/SyntheticScenarios.swift) |
| `language`, `language zh`, `language en` | Show language, or store one for app and CLI. Default `zh`; `QWS_LANG=en` or `QWS_LANG=zh` overrides it for one invocation. 只改显示；命令、JSON 字段、错误码不随语言改变。 |
| `version`, `help` | Version: `--version`, `-V`. Global help: no command, `--help`, `-h` (not per-command help). Aliases: `profiles`, `strategies`, `logs`, `sim`, `lang`. 查版本与总帮助；别名与原命令用法相同。 |

```sh
smoo usage --weeks 4 --slot 30 --json
smoo simulate --scenario heavy-alwayson --strategy natural,targets --days 7 --json
```

## JSON & exit status · 脚本约定

Add `--json` for one JSON result on stdout, including errors. Branch on `error.code`, not the translated `message`. For example, `smoo usage --slot 20 --json` exits `2` with `error.code` = `usage.slot`. Validate numeric arguments in scripts: a nonnumeric `--slot` falls back to 30, while an unsupported **integer** is rejected. 以退出码及稳定字段判断，不解析人类提示；脚本请自行校验数字类型。

| Exit | Meaning / 含义 |
|---|---|
| `0` | Command completed / 命令完成。For `anchor`, inspect `outcome` (`skipped`, `dry_run`, `attempted`) and, if attempted, `attempt.status`. For `doctor`, inspect `checks` in the full report. 成功退出不代表已发送或所有诊断均通过。 |
| `1` | Operation/data failure, e.g. `habit.not_enough` / 数据不足、存储或运行错误。 |
| `2` | Invalid usage or rejected input, e.g. `usage.plan`, `usage.slot` / 命令用法或输入不符。 |
| `3` | `config.revision_conflict`: reread and preview again / 修订冲突，重读后再预览。 |
| `4` | Required Codex runtime unavailable, or a command reports a Codex read failure / 所需运行时不可用或指定读取失败。 |
