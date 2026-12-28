<h1><img src="Resources/Brand/AppIcon.svg" width="40" height="40" align="middle" alt="">&nbsp;5hSmoo&nbsp;<sup>中文 · <a href="README.en.md" title="English">EN</a></sup></h1>

ChatGPT Plus 有五小时额度限制。**5hSmoo** 通过提前开启 Codex 的额度窗口，尽量把刷新点安排在工作时段中间，让你在同一段工作时间里用到前后两轮五小时额度。额度恢复后，它还能在你指定的开窗时刻自动续跑因额度不足而中断的任务。

*5h 指五小时，Smoo 取自 smoother。* · [MIT](LICENSE)

## 工作原理

上一窗结束后，[第一条计入额度的请求](https://help.openai.com/en/articles/20001516)才开始下一轮五小时计时。如果你 **08:00–12:00** 工作，08:00 开工才发第一条请求，额度要到 13:00 才刷新。让 5hSmoo 在 **05:00** 先发一条小请求，刷新点就落在 **10:00**：上午前两小时用第一窗的余量，后两小时用新一窗。每窗和每周的上限都不变。

![05:00 开窗，10:00 刷新。08:00–10:00 用第一窗剩余额度，10:00–12:00 用第二窗额度。](Resources/Brand/Window-timing.svg)

## 安装

### 从安装包安装

打开 [GitHub Releases](https://github.com/lhyfst/5hSmoo/releases)。如果有适合你 Mac 的已公证 App 压缩包，下载并解压，把 `5hSmoo.app` 拖进「应用程序」，双击打开。**不需要 Xcode。** 如果只有 `Source code (zip)`，请按下面的源码方式安装。

### 从源码安装

需要带 Swift 6 或更新版本的 Apple 命令行工具，不必安装完整 Xcode。如果还没装，在终端运行 `xcode-select --install`。安装完成后运行：

```sh
git clone https://github.com/lhyfst/5hSmoo
cd 5hSmoo
bash scripts/build_app.sh
```

把生成的 `out/5hSmoo.app` 拖进「应用程序」并打开。

### 让 Agent 安装

复制下面这段发给你的 Agent：

```text
帮我在这台 Mac 上安装 5hSmoo：https://github.com/lhyfst/5hSmoo
优先用 Releases 中适合本机的已公证 App，核对签名、公证和校验值后再安装。
如果只有源码，先问我是否本机编译；我同意后，请完成构建和安装。
安装到 ~/Applications 并打开。替换已有版本前先问我，不改动我的计划或自动发送设置。
最后告诉我安装位置和版本。
```

## 设置每日计划

用个人 ChatGPT Plus 账号登录 Codex，然后点菜单栏里的 **5hSmoo → 设置 → 计划**。

1. **先定工作时段。** 在「工作」行拖出你集中使用 Codex 的时间。比如上午 08:00–12:00，下午 13:00–18:00。
2. **再选刷新点。** 问自己：「我希望几点拿到新一轮额度？」上午可以选 10:00，下午可以选 15:00。
3. **最后填开窗时间。** 从每个刷新点往前推五小时，在「开窗」行点空白处添加时间，或拖动已有标签。**这里填开窗时间，不是刷新时间。**

| 我的工作时段 | 我想几点刷新 | 在「开窗」行填 |
| --- | --- | --- |
| 08:00–12:00 | 10:00 | **05:00** |
| 13:00–18:00 | 15:00 | **10:00** |
| 18:00–23:00 | 20:00 | **15:00** |

排好后，到「概览」开启「自动开窗」，让 App 保持运行、Mac 在开窗时保持唤醒。下图还安排了 **20:00 开窗＋继续**：点 20:00 标签选择这个动作，再在「概览」开启「开窗时可自动继续」。这样任务可以在晚上八点续跑，不用等到这窗结束。其他三个时点只开窗。

![计划页：只有 20:00 的紫色标签会续跑任务。下方曲线显示一整天的用量强度。](Resources/Brand/Plan-evening-zh.png)

### 让 Agent 帮你排计划

复制下面这段即可，不用自己找命令行路径：

```text
帮我设置这台 Mac 上的 5hSmoo 每日计划：https://github.com/lhyfst/5hSmoo
请自己找到已安装的 5hSmoo.app，使用包内的 Contents/Resources/bin/smoo。
先读取当前方案和近期用量。如果还不清楚我的工作时段，只问我工作时间。
把目标刷新点放在每段工作时间中间，往前推五小时安排开窗。
先预览，列出「工作时段 → 刷新点 → 开窗时间」，并标明哪些时点会续跑。
我确认后就按预览保存，再读回方案核对。不要替我新增自动开窗或续跑授权。
```

## TODO

- [ ] 支持 Windows、Linux 等更多操作系统。
- [ ] 适配 [Claude Pro / Max（Claude Code）](https://support.claude.com/en/articles/11647753) 和 [MiniMax M Plan Go / Explore / Build](https://platform.minimax.cn/docs/m-plan/usage-rules) 适用模型的五小时会话窗口。
- [ ] 支持 [GLM Coding Plan Lite / Pro / Max](https://docs.bigmodel.cn/cn/coding-plan/overview)、[Kimi Code（Kimi Plus 及以上）](https://www.kimi.com/zh-cn/help/kimi-code/benefits) 的滚动五小时额度统计。
