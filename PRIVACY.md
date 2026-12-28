# 5hSmoo · 隐私与卸载 · Privacy and uninstall

5hSmoo 是独立的第三方工具，不注册账号、不保存或复制你的 Codex 凭据，也没有自己的云端服务。它通过本机已安装的官方 Codex 运行时取得所需状态；Codex 运行时自身如何联网由 Codex 决定。

## 读取什么 / What is read

- 通过 `codex app-server` 读取额度：账号类型（如 `chatgpt`）、套餐名、额度百分比、窗长、刷新时间、普通用量许可、账号 ID。
  账号 ID 在本机加盐哈希成匿名标识后才保存，原值不落盘。它只用于关联记录、发现执行途中换号，**不是**允许哪个账号发送的条件。
- 「按我的习惯」只读取当前账号近期回合的开始时间与时长（或结束时间），不读取正文。两种分析范围共用这份临时时间记录，切换范围不写方案；只有点「采用」才在本机方案记下开窗时间与推荐来源。`smoo threads` 和自动继续读取最后一轮的状态、时间及错误码，同样用 `itemsView: notLoaded`，不加载回合正文。
  对话列表的响应可能自带标题和首条消息的摘要：本程序**不使用、不显示、不保存**摘要；标题只在你加 `--show-titles` 时在本机显示，从不保存。
- 不读邮箱、姓名、令牌或任何对话正文。

## 发送什么 / What is sent

- **自动开窗**（开启后）或手动 `smoo anchor --yes`：通过官方 `codex exec` 发送一条 `Reply with OK.`，消耗少量订阅额度。
- **开窗时可自动继续**（另行授权，默认关闭）：只在你标为「开窗＋继续」的计划开窗点，确认五小时额度已恢复后，向符合条件的原对话各发送一次固定消息（授权时可见）。续跑会消耗额度、可能修改原项目；不改变原有审批与沙箱策略，不替你批准权限。对话由桌面版占用时，消息通过官方 `codex queue` 交给它。仅刷新、周额度恢复和手动读取数据都不会发起续跑。
- 不上传方案、统计或遥测。个人方案保存在下表的本机 `config.json`；默认方案来自程序内的通用模板，打包不读取个人数据目录。仅在你主动选择时，才交给系统浏览器打开项目主页、Issues 或 Releases，或交给邮件客户端撰写反馈。App 不在后台检查版本，也不下载或安装更新。

## 保存在哪里 / Where data is stored

`~/Library/Application Support/QuotaWindowScheduler/`（开发版为 `QuotaWindowScheduler-Dev/`），文件权限 0600：

| 文件 | 内容 | 保留 |
|---|---|---|
| `config.json` | 方案、开关、界面语言 | 直到你修改 |
| `state.json` | 本机安装标识（盐）、最近几条读数、睡眠记录、通知去重 | 滚动保留 |
| `history.jsonl` | 每 10 分钟一条读数：额度百分比与时间、当时方案的工作时间、策略、暂停状态、账号类型、匿名账号标识、额度池 | 约 120 天；文件超过约 4 MB 时清理旧数据（不是每天准时清理） |
| `anchors.json` | 开窗记录：时间、状态码、目标时刻、匿名账号标识 | 最近 300 条 |
| `continuations.json` | 自动继续记录：匿名账号标识、对话 ID、被中断回合 ID、新回合 ID、时间与状态；最近一次检查的计数与跳过原因码。**不含对话内容** | 最近 500 条 |
| `events.jsonl` | 调试日志：开窗、继续、跳过原因、睡眠唤醒、读取失败（原因码，不含服务器原文） | 滚动保留 |
| `anchor-sandbox/` | `codex exec` 运行用的空目录 | — |

## 停止与卸载 / Stop and uninstall

1. 暂停全部计划动作：`smoo pause`，今天暂停：`smoo pause --today`。关闭自动开窗：概览开关或 `smoo automation off`；只关闭自动继续：概览开关或 `smoo continue off`。已开始的任务请在原对话里停止。
2. 退出：菜单栏 → 退出（关闭主窗口不会退出）。
3. 关闭开机启动：概览开关，或 系统设置 → 通用 → 登录项。
4. 删除 App：把 `5hSmoo.app` 移到废纸篓。
5. 清除数据（可选）：删除上面的数据目录。保留它则重新安装后沿用原设置、统计和防重记录。

## 报告问题时 / When reporting a problem

只贴 `smoo doctor --redact` 的输出——它不含路径、方案名、账号标识、对话标题，默认也不含具体作息时间（只有数量；加 `--with-schedule` 才包含）。不要公开粘贴原始数据目录、`smoo threads --show-titles` 的输出或个人截图。

---

5hSmoo is an independent third-party tool: no account of its own, no copy of your Codex credentials, no cloud service. It reads the quota through the official Codex runtime on your Mac. The account id is hashed locally and only links records; it is not a condition for sending. Conversation listings may carry a preview; it is never used, shown or stored, and turn contents are never loaded. Auto-continue is off by default. Only at a marked scheduled opening, after a verified 5-hour recovery, may it send each eligible original conversation one fixed message. It can keep changing your project and uses quota; it does not grant permission for new actions. Personal plans and readings stay in the local folder above and are not build inputs. GitHub links open in your browser and feedback opens in your mail client only when you choose them; the app does not check for, download or install updates in the background. To uninstall completely, quit the app and remove both the app and its local data. Share only `smoo doctor --redact` output when reporting problems.
