# [<img src="Resources/Brand/AppIcon.svg" width="40" height="40" alt="5hSmoo 图标">](Resources/Brand/AppIcon-1024.png "查看大图 · 5h 指五小时，Smoo 取自 smoother") 5hSmoo [![切换到英文](Resources/Brand/Language-switch.svg)](README.md "English")

A smoother way to work with Codex’s five-hour limit. · [CLI 命令手册](CLI.md) · [MIT](LICENSE)

ChatGPT Plus 有五小时额度限制。5hSmoo 帮你提前开启 Codex 的 **5h 额度窗口**（开窗），尽量把刷新点安排在工作时段中间，让你在同一段工作时间里用到前后两窗的额度。额度恢复后，它也能在你指定的开窗时刻自动续跑因限额中断的任务。

## 工作原理

上一窗结束后，[第一条计入额度的请求](https://help.openai.com/en/articles/20001516)才会启动下一轮五小时计时。5hSmoo 在你选定的时间发一条小请求，提前开始计时。

![05:00 开窗，10:00 刷新。在 08:00–12:00 的工作时段里，前两小时用第一窗余量，后两小时用第二窗额度。](Resources/Brand/Window-timing.svg)

假设你 **08:00–12:00** 集中工作。08:00 开工才开窗，要到 13:00 才刷新；**05:00 提前开窗，10:00 就能换到新一窗**，正好是上午工作的中点。

## 安装

**从安装包安装：** 打开 [Releases](https://github.com/lhyfst/5hSmoo/releases)。如果有适合本机的已公证 App 压缩包，解压后把 `5hSmoo.app` 拖进「应用程序」，双击打开即可。如果只有 `Source code (zip)`，请从源码安装。

**从源码安装：** 编译需要带 Swift 6 或更新版本的 Apple 命令行工具。没有工具时，先在终端运行 `xcode-select --install`。然后运行：

```sh
git clone https://github.com/lhyfst/5hSmoo
cd 5hSmoo
bash scripts/build_app.sh
```

把生成的 `out/5hSmoo.app` 拖进「应用程序」并打开。

**让 Agent 安装：** 复制这段提示词发给你的 Agent：

```text
帮我安装 5hSmoo：https://github.com/lhyfst/5hSmoo
优先用 Releases 里适合本机的已公证 App，核对校验值、签名和公证。
如果只有源码，先问我是否编译；我同意后，完成构建、安装并打开应用。
覆盖已有版本前先问我，不改我的计划和自动发送设置。最后告诉我安装位置和版本。
```

## 设置每日计划

打开 **5hSmoo → 设置 → 计划**。

1. **定工作时段。** 在「工作」行拖出你集中使用 Codex 的时间。
2. **选刷新点。** 在每段工作时间里，选一个你最希望拿到新额度的时刻。
3. **往前推五小时，填开窗时间。** 在「开窗」行点空白处添加这个时刻，或拖动已有标签。排好后，在「概览」打开「自动开窗」；到点时让应用保持运行、电脑保持唤醒。

<table align="center">
  <thead>
    <tr><th scope="col" align="center">工作时段</th><th scope="col" align="center">目标刷新点</th><th scope="col" align="center">应填的开窗时间</th></tr>
  </thead>
  <tbody>
    <tr><td align="center">08:00–12:00</td><td align="center">10:00</td><td align="center"><strong>05:00</strong></td></tr>
    <tr><td align="center">13:00–18:00</td><td align="center">15:00</td><td align="center"><strong>10:00</strong></td></tr>
    <tr><td align="center">18:00–23:00</td><td align="center">20:00</td><td align="center"><strong>15:00</strong></td></tr>
  </tbody>
</table>

**晚上想接着跑任务？** 下图在 **20:00** 多加了一次开窗。点这个时间，选「开窗＋继续」，再在「概览」打开「开窗时可自动继续」。只有紫色的 20:00 能续跑任务，其他三个时点只开窗。

![计划页：只有 20:00 是紫色「开窗＋继续」，下方曲线显示全天用量强度。](Resources/Brand/Plan-evening-zh.png)

**让 Agent 帮你排计划：** 复制这段提示词发给你的 Agent：

```text
帮我设置 5hSmoo 每日计划：https://github.com/lhyfst/5hSmoo
请自行找到已安装的 5hSmoo.app，使用包内的 Contents/Resources/bin/smoo。
读取我当前的计划和近期用量。不确定我的工作时段时，再问我。
把刷新点尽量放在每段工作时间中间，往前推五小时安排开窗。
先列出工作时段、刷新点、开窗时间和续跑标记，等我确认。
确认后保存这份预览，再读回核对。不要替我启用自动发送或新增续跑标记。
```

## TODO

- [ ] 支持 Windows、Linux 等更多操作系统。
- [ ] 适配 [Claude Pro / Max（Claude Code）](https://support.claude.com/en/articles/11647753) 和 [MiniMax M Plan Go / Explore / Build](https://platform.minimax.cn/docs/m-plan/usage-rules) 适用模型的五小时会话窗口。
- [ ] 支持 [GLM Coding Plan Lite / Pro / Max](https://docs.bigmodel.cn/cn/coding-plan/overview)、[Kimi Code（Kimi Plus 及以上）](https://www.kimi.com/zh-cn/help/kimi-code/benefits) 的滚动五小时额度统计。
