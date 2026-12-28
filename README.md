# 5hSmoo

用 ChatGPT Plus 跑 Codex，有五小时额度限制。**5hSmoo**（Codex 5-hour limit smoother）提前开窗，尽量把刷新点安排在工作时段中间，让你在同一段工作时间里先用上一窗的剩余额度，再用新一窗。额度恢复后，它也能在你标记的开窗时刻，自动续上因五小时限额中断的任务。

[English](README.en.md) · [MIT](LICENSE)

## 工作原理

上一窗结束后，[第一条计入额度的请求](https://help.openai.com/en/articles/20001516)会启动新的五小时窗口。5hSmoo 在你设定的时间发一条很小的请求，这就是「开窗」。

![同样是上午八点到十二点工作：A 从八点开窗到十三点刷新；B 从五点开窗到十点刷新。圆点表示开窗，菱形表示刷新。](Resources/Brand/Window-timing.svg)

蓝底是 **08:00–12:00** 的工作时段，菱形是刷新点。A 在 08:00 开工才开窗，要等到 13:00 刷新；B 在 05:00 开窗，**10:00 正好在工作中段刷新**。变的是刷新时间，不是每窗或每周的额度上限。

## 安装到 Mac

**安装打包好的 App 不需要 Xcode。** 在本仓库的 **Releases** 中，如果有适合你 Mac 的已公证安装包，下载、解压，把 `5hSmoo.app` 拖到「应用程序」并打开即可。`Source code (zip)` 是源码，不是安装包。

<details>
<summary>只有源码时怎么安装？</summary>

1. 下载并解压源码。编译只需带 Swift 6 或更新版本的 [Apple 命令行工具](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)，不用安装完整 Xcode。没有工具时，在终端运行 `xcode-select --install`。
2. 在终端输入 `cd` 和一个空格，把含 `Package.swift` 的文件夹拖进去，按回车，再运行 `bash scripts/build_app.sh`。
3. 把生成的 `out/5hSmoo.app` 拖到「应用程序」，双击打开。

也可以把仓库链接发给 Agent：「帮我安装 5hSmoo，优先用已公证的 App；只有源码时先问我再编译。不要改我的计划或启用自动发送。」

</details>

## 使用

1. 用个人 ChatGPT Plus 账号登录 Codex。点菜单栏里的 5hSmoo → **设置 → 计划**，选择「默认方案」：每天 **05:00、10:00、15:00、20:00** 开窗。
2. 在「工作」行拖出自己的忙碌时段；在「开窗」行点空白处添加时间，拖动标签调整。想在几点刷新，就往前数五小时设开窗。
3. 在「概览」开启「自动开窗」，并让 Mac 在开窗时保持唤醒、App 保持运行。下图只有 **20:00** 是「开窗＋继续」：点该时间选中这个动作，再在「概览」允许自动继续。其他三个时点只开窗。

<img src="Resources/Brand/Plan-preview.png" width="720" alt="计划页：05:00、10:00、15:00 只开窗，20:00 的紫色标签表示开窗并继续任务；下方是全天用量曲线。">

<details>
<summary>让 Agent 帮你排计划</summary>

在「设置 → 更多 → 复制命令行路径」取得 `smoo` 的路径，告诉 Agent：「根据我的工作时段和近期用量设计方案，先给我看，等我确认再保存。」

**预览示例：** `smoo plan preview --open 05:00,10:00,15:00,20:00 --json` 只预览这四个示例时刻，不会改动计划。把时间换成适合你的即可。

</details>

## TODO

- [ ] 支持 Windows、Linux 等更多操作系统。
- [ ] 适配更多五小时会话窗口：[Claude Pro / Max（Claude Code）](https://support.claude.com/en/articles/11647753) 和 [MiniMax M Plan Go / Explore / Build](https://platform.minimax.cn/docs/m-plan/usage-rules) 的适用模型。
- [ ] 支持滚动五小时额度的统计：[GLM Coding Plan Lite / Pro / Max](https://docs.bigmodel.cn/cn/coding-plan/overview)、[Kimi Code（Kimi Plus 及以上）](https://www.kimi.com/zh-cn/help/kimi-code/benefits)。
