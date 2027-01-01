# Opening modes and continuation

[English](#english) · [简体中文](#简体中文)

## English

**Automatic** needs no timetable. With background opening enabled, 5hSmoo checks on startup, on wake, after reconnecting, around a known reset and roughly every ten minutes. These are checks, not ten-minute sends. Even with 100% remaining, a window may be running. Two fresh readings must confirm that the five-hour reset is moving with the clock. An active window, insufficient weekly quota, a missing login or an uncertain reading prevents a new opening.

**Scheduled** uses the saved timeline. The time you set is when to **open** a window. The **reset** is about five hours after the first counted request. While editing, the previous settings remain in effect. Saving a mode does not turn on background sending, but if already enabled, the new settings can act immediately.

- **Skip** requires the running scheduler to see the opening time. Starting or waking afterward does not catch it up. An on-time check can take up to three minutes to verify the previous reset, account, quota and conversation.
- **Delay** can open a window late while the reset would still be useful. By default it leaves the last 15% of a work period for fresh quota, or allows up to 60 minutes for a reset outside work periods. It preserves the on-time verification interval. A previous target cannot be served after its reset or more than once.

| Standard day: planned opening | Target reset | Approximate cutoff with delay |
| --- | --- | --- |
| 05:00 | 10:00 | 06:24 |
| 10:00 | 15:00 | 12:15 |
| 15:00 | 20:00 | 17:15 |
| 20:00 | 01:00 next day | 21:00 |

For example, 15% of 08:00–12:00 is 36 minutes. To get a reset by 11:24, the window must open by about 06:24. If the previous window ends at 06:02, the 05:00 opening may still work. At 06:30 it is too late. These are deadlines, not guaranteed send times.

**Continuation is optional and separate from opening.** It can resume eligible conversations interrupted by the five-hour limit, at most one per workspace. Continuing can change project files and use quota. If nothing qualifies, only an ordinary opening is considered. Once a continuation is attempted, no extra opener is sent for that opening.

- Automatic: allow starts all day or within a local time range. **22:00–06:00** includes 22:00 but not 06:00. The actual send time counts. The range does not trigger work at 22:00, stop running work at 06:00 or restrict ordinary openings.
- Scheduled: choose marked openings or every opening. With explicit permission to continue at delayed openings, the same deadline covers both actions. A mark never carries over to a different opening.
- The lookback (24 hours by default) searches backward for interruptions. A matching exhaustion reading must be within 15 minutes of the interruption. Reset readings for the same account and five-hour pool can differ by up to five seconds. 5hSmoo waits for the latest end and recognizes a processed recovery across minute boundaries.

**Upgrading:** Existing plans, marks and permissions are retained. Older schedules keep their previous behavior until you explicitly choose new settings: Windows skips missed openings; macOS can reassess missed openings on wake. An old continuation mark alone does not authorize delayed or automatic continuation. Once you save the new mode settings, use this version or newer to edit them; older versions cannot interpret the new configuration.

**Does the screen have to stay on?** No. With the app running, Codex signed in and the computer online, locking the screen or turning off only the display does not stop scheduling. System sleep, hibernation, shutdown or quitting the app does. A closed lid matters only if the computer actually sleeps. 5hSmoo does not wake the machine, and a task that needs human approval still needs it.

On either platform, **Overview → Settings → Prevent idle sleep on AC power** is off by default. With background opening enabled and AC power, 5hSmoo can ask the system not to sleep from inactivity. Unplugging, disabling opening or quitting releases the request. It doesn’t change your power plan or guarantee operation if you close the lid or put the computer to sleep yourself.

**Launch at login** is separate. On Windows it registers a shortcut for the current user and starts 5hSmoo in the tray after sign-in, not at system boot. It doesn’t enable sending. If you move the portable folder, turn the option off first, then turn it back on from the new location.

### macOS menu bar icon

Read the two bars as one symbol, not as separate five-hour and weekly quota gauges. Click the icon to see the latest reading or check whether **Enable** is on.

| Icon | Meaning |
| --- | --- |
| Upper bar filled, lower bar outlined | No active five-hour window has been identified. This also appears before the first reading; it doesn’t mean automatic opening is off. |
| Both bars filled | A five-hour window is counting down, whether you or 5hSmoo opened it. |
| Both bars outlined with a slash | Scheduling is paused. An existing quota window can still be counting down. |
| Both bars filled with a dot at the upper right | Needs attention: a read error left the window state unknown, or the local opening log cannot be read. |

[Back to the English README](../README.md)

## 简体中文

**自动开窗**不用排时间。启用后，5hSmoo 会在启动、唤醒、恢复联网和已知窗口到期时检查，平时约每 10 分钟检查一次。检查不等于发送。即使剩余 100%，也可能已经开窗。只有两次新读数确认五小时刷新时间随当前时间后移，才认定空闲。已有窗口在计时、周额度不足、未登录或读数不确定时都不开新窗。

**定时开窗**按已保存的时间轴运行。填的是**开窗时刻**，**刷新点**在第一条计入额度的请求之后约五小时。编辑期间仍按上次保存的配置运行。保存开窗方式不会打开后台总开关；如果已经启用，新设置可能立即执行。

- **跳过**：运行中的调度器须在计划时刻到达时开始处理。错过后才启动或唤醒不补开。准时开始的检查有最多三分钟核验上一窗到期、账号、额度和原对话。
- **自动延迟**：只在补开仍有用时尝试。目标刷新点在工作段内时，默认留出末尾 15% 的时间使用新额度；不在工作段内时，默认最多延迟 60 分钟。准时核验时间仍保留。超过目标刷新点不补开，已处理的开窗不会重复执行。

| 默认方案：计划开窗 | 目标刷新 | 自动延迟最晚约可补到 |
| --- | --- | --- |
| 05:00 | 10:00 | 06:24 |
| 10:00 | 15:00 | 12:15 |
| 15:00 | 20:00 | 17:15 |
| 20:00 | 次日 01:00 | 21:00 |

例如，08:00–12:00 的工作段有四小时，末尾 15% 是 36 分钟。想在 11:24 前拿到新额度，就要在约 06:24 前开窗。上一窗 06:02 结束，05:00 这一窗还有机会补开；若到 06:30 才结束，就已错过截止时间。截止时间不代表一定会发送。

**自动续跑需要单独授权。** 只尝试恢复因五小时额度耗尽而中断、符合条件的原对话，每个工作区最多一条。续跑可能修改项目并消耗额度。没有合格任务时只考虑普通开窗；同一次开窗尝试过续跑，就不再补发小请求。

- 自动模式：全天，或指定本地时间段。**22:00–06:00** 包含 22:00、不含 06:00，以实际发起续跑的时刻为准。不会在 22:00 主动启动任务，也不会在 06:00 打断正在执行的任务。普通开窗不受这个时段限制。
- 定时模式：指定开窗点，或每次开窗。明确同意延迟续跑后，补开与续跑共用该次开窗的截止时间，标记不会转移到下一窗。
- 回查时间（默认 24 小时）是往回查找中断任务。耗尽读数须在中断前后 15 分钟内。同一账号、同一五小时额度池的刷新时间允许最多 5 秒偏差，等到最晚时间已过再处理；跨分钟仍会识别已处理的恢复记录。

**升级说明：** 已有方案、标记和授权保留。在你明确选择新设置前，旧版定时计划沿用原有行为：Windows 错过即跳过，macOS 唤醒后可重新评估错过的开窗。旧标记不自动授权延迟续跑或自动模式续跑。保存新模式后，请使用本版或更新版本编辑，旧版无法识别新配置。

**必须一直亮屏吗？** 不必。应用在运行、Codex 已登录、电脑联网且系统醒着时，锁屏或仅熄屏都可以调度。系统睡眠、休眠、关机或退出应用时不能执行。合盖要看系统是否真的睡眠；5hSmoo 不会唤醒电脑，也不会替你通过需要人工处理的审批。

两端都可在 **概览 → 设置 → 接电时防止自动睡眠** 开启此选项，默认为关。启用后台开窗且接电时，5hSmoo 可以请求系统不要因空闲而入睡。拔电、停用开窗或退出应用即解除。不更改系统电源方案，也不保证合盖或手动睡眠后仍可运行。

「开机自动启动」是独立选项。Windows 会为当前用户登记一个快捷方式，在登录后启动托盘，不是在登录前运行，也不授权发送。如果要移动便携目录，先关闭该项，再从新位置重新开启。

### macOS 菜单栏图标

上下两条要合起来看，不是分别表示五小时额度和周额度。点开图标，可以查看最近读数和「启用」开关。

| 图标样式 | 含义 |
| --- | --- |
| 上实心、下空心 | 尚未识别到正在计时的五小时窗口。刚启动、还没读到数据时也会这样显示，不代表自动开窗已关闭。 |
| 上下都实心 | 五小时窗口正在计时，无论是你使用 Codex 开的，还是 5hSmoo 按计划开的。 |
| 上下都空心，带斜线 | 调度已暂停；已有的额度窗口仍可继续计时。 |
| 上下都实心，右上角有圆点 | 需要留意：读取额度出错，无法判断窗口状态，或本地开窗记录无法读取。 |

[返回中文首页](../README_zh.md)
