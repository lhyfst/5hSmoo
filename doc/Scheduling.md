# Late openings and continuation

[English](#english) · [简体中文](#简体中文)

## English

**Behavior in 0.5.7.** The time you set is when to **open** a window. The **reset** is the end of that window, about five hours after the first counted request. If the previous window is still running, even at 100% used, sending another request cannot start a new one.

**How late can a Mac open a window?** The default flexible strategy asks whether opening now would still give you fresh quota during the intended work period. When the target reset is inside a work period, it normally reserves the last 15% of that period for using the fresh quota. The cutoff is never earlier than the planned opening. When the target reset is outside all work periods, the default late allowance is 60 minutes. The strict strategy instead uses its configured tolerance (10 minutes by default). These are decision times, not guaranteed send times; the cutoff check allows 30 seconds of scheduling slack. A handled target is not served twice.

| Standard day: planned opening | Target reset | Latest ordinary opening, approximately (macOS, flexible) |
| --- | --- | --- |
| 05:00 | 10:00 | 06:24 |
| 10:00 | 15:00 | 12:15 |
| 15:00 | 20:00 | 17:15 |
| 20:00 | 01:00 next day | 21:00 |

For example, the 08:00–12:00 work period is four hours long. Reserving its last 36 minutes gives a latest useful reset of 11:24: to get that reset, open by about 06:24. If the old window ends at 06:02, the 05:00 opening can still happen. If it ends at 06:30, that opening is past its cutoff. Other scheduled openings remain separate. After waking, macOS can reassess an opening missed during that sleep if its target reset is still ahead. This can trigger an ordinary opening, not a continuation. It won’t use a future opening early.

**Does a continuation mark move with a late opening?** Not in 0.5.7. An **Open + continue** mark at 05:00 allows an eligible continuation from 05:00 through 05:03. Those three minutes are for checking the account, quota, and original conversation. In the 06:02 example the Mac can send the small opening request, but not the continuation. The 24-hour lookback searches *backward* for interrupted conversations; it does not extend the mark. Once 5hSmoo has attempted a continuation, it won’t send a separate opening request for that same opening, even if the continuation was refused.

**What if reset times differ by a few seconds?** When checking a continuation, 5hSmoo groups exhaustion readings from the same account and five-hour pool if their reset times are within five seconds of the latest reported end. It waits until that end has passed and recognizes a previously processed recovery even across a minute boundary. This does not extend the three-minute verification period or the 15-minute limit on how far an exhaustion reading can be from the interruption.

**What if the previous window ends a few seconds late on Windows?** If the tray was running at the scheduled minute and the previous window is about to end, 5hSmoo can wait for the reset and check twice again within the original deadline. Starting the app or waking the PC after a missed opening still does not catch it up.

**Proposed change (not in 0.5.7).** A continuation mark would follow that same opening until its ordinary cutoff. In the example, recovery at 06:02 could resume an eligible conversation; at 06:30 the opening and its mark would both be skipped. The mark would not move to the next opening.

**Does the screen have to stay on?** No. With the app running, Codex signed in and the computer online, locking the screen or turning off only the display does not stop scheduling. System sleep, hibernation, shutdown or quitting the app does. A closed lid matters only if the computer actually sleeps. 5hSmoo does not wake the machine, and a task that needs human approval still needs it.

On either platform, **Overview → Settings → Prevent idle sleep on AC power** is off by default. With a valid, enabled schedule and AC power, 5hSmoo asks the system not to sleep from inactivity. The display can turn off. Unplugging, disabling the schedule or quitting releases the request. It doesn’t change your power plan or guarantee operation if you close the lid or put the computer to sleep yourself.

**Launch at login** is separate. On Windows it registers a shortcut for the current user and starts 5hSmoo in the tray after sign-in, not at system boot. It doesn’t enable scheduled sending. If you move the portable folder, turn the option off first, then turn it back on from the new location.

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

**以下是 0.5.7 的实际行为。** 计划里填的是**开窗时刻**；**刷新点**是这次窗口的终点，在第一条计入额度的请求之后约五小时。上一窗还没结束时，即使已用 100%，也不能用一条新请求提前开启下一窗。

**Mac 最晚什么时候还会补开？** 默认的柔性策略看的是：现在开窗，五小时后刷新，对原工作段还有没有用？目标刷新点在工作段内时，通常留出末尾 15% 的时间使用新额度，且不会把截止算到原定开窗之前。目标刷新点不在任何工作段内时，默认最多迟到 60 分钟。如果选择严格策略，则按设定的容差判断，默认 10 分钟。这些是策略判断的边界，不保证到那个时刻一定发送；实现另留 30 秒调度余量。同一个已处理目标不会再执行一遍。

| 默认方案：计划开窗 | 目标刷新 | 普通开窗最晚约可补到（macOS 柔性策略） |
| --- | --- | --- |
| 05:00 | 10:00 | 06:24 |
| 10:00 | 15:00 | 12:15 |
| 15:00 | 20:00 | 17:15 |
| 20:00 | 次日 01:00 | 21:00 |

例如，08:00–12:00 的工作段有四小时，末尾 15% 是 36 分钟。想在 11:24 前拿到新额度，就要在约 06:24 前开窗。上一窗 06:02 结束，05:00 这一窗还有机会补开；若到 06:30 才结束，就已错过它的截止时间。后续时点仍各自判断。Mac 唤醒后，只会对这次睡眠期间错过、且目标刷新点尚未到达的开窗重新评估。重排只会普通开窗，不补做续跑，也不提前占用未来的开窗。

**补开会把续跑标记一起带过去吗？** 0.5.7 不会。05:00 标记「开窗＋继续」，只允许在 05:00 至 05:03 之间发起符合条件的续跑；三分钟留给账号、额度和原对话的核验。上例 06:02 可以发普通开窗请求，但不能续跑。「回查 24 小时」是往回找中断的对话，不是往后等 24 小时。同一次开窗一旦尝试过续跑，即使被拒绝，也不会再补发普通开窗请求。

**同一窗口的刷新时间相差几秒怎么办？** 核验续跑时，5hSmoo 会把同一账号、同一五小时额度池中，刷新时间与最晚报告值相差不超过 5 秒的耗尽读数视为同一窗。程序会等到最晚的刷新时间已过，即使读数跨越整分钟，也会识别已经处理过的恢复记录。续跑核验仍限 3 分钟，耗尽读数仍须在任务中断前后 15 分钟内。

**Windows 上一窗晚几秒结束怎么办？** 如果托盘运行时经过了计划时刻，且上一窗即将结束，5hSmoo 可以等到实际到期，再在原核验时限内重新读取两次额度。错过计划时刻后才启动或唤醒，仍然不补开。

**讨论中的改法（0.5.7 尚未实现）。** 续跑标记跟随同一次开窗，使用它原有的普通补开截止。上例若在 06:02 恢复额度，可以续跑符合条件的原对话；若在 06:30 才恢复，这次开窗和续跑一起跳过，标记不会转到下一窗。

**必须一直亮屏吗？** 不必。应用在运行、Codex 已登录、电脑联网且系统醒着时，锁屏或仅熄屏都可以调度。系统睡眠、休眠、关机或退出应用时不能执行。合盖要看系统是否真的睡眠；5hSmoo 不会唤醒电脑，也不会替你通过需要人工处理的审批。

两端都可在 **概览 → 设置 → 接电时防止自动睡眠** 开启此选项，默认为关。有有效计划、启用自动开窗且接电时，5hSmoo 才请求系统不要因空闲而入睡，屏幕仍可熄灭。拔电、停用计划或退出应用即解除。不更改系统电源方案，也不保证合盖或手动睡眠后仍可运行。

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
