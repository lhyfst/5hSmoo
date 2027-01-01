# [<img src="Resources/Brand/AppIcon.svg" width="40" height="40" alt="5hSmoo 图标">](Resources/Brand/AppIcon-1024.png "查看大图 · 5h 指五小时，Smoo 取自 smoother") 5hSmoo [![切换到英文](Resources/Brand/Language-switch.svg)](README.md "English")

A *smoother* way to work with Codex’s *five-hour* limit. · [CLI 命令手册](doc/CLI.md) · [MIT](LICENSE)

ChatGPT Plus 有五小时额度限制。在 macOS 和 Windows 上，5hSmoo 都能帮你提前开启 Codex 的 **5h 额度窗口**，尽量让额度在工作中途刷新。如果任务因限额中断，额度恢复后也可以在你选定的开窗时刻自动续跑。

## 工作原理

到了你设定的开窗时间，如果没有窗口在计时，5hSmoo 就向 Codex 发一条小请求。Codex 从[第一条计入额度的请求](https://help.openai.com/en/articles/20001516)开始计时，五小时后刷新。

假设你 **08:00–12:00** 集中工作。08:00 开工才发第一条请求，要到 13:00 才刷新。**改在 05:00 开窗，10:00 就能刷新**：上午前两小时用第一窗的余量，后两小时用新一窗的额度。

![05:00 开窗，10:00 刷新。在 08:00–12:00 的工作时段里，前两小时用第一窗余量，后两小时用第二窗额度。](Resources/Brand/Window-timing.svg)

错过计划时刻后，macOS 可能补开，Windows 会跳过。详见[开窗延期与续跑规则](doc/Scheduling.md#简体中文)。

## 安装

### macOS 稳定版

**从安装包安装：** 打开[最新稳定版 Release](https://github.com/lhyfst/5hSmoo/releases/latest)。如果有适合本机的已公证 App 压缩包，解压后把 `5hSmoo.app` 拖进「应用程序」，双击打开即可。如果没有已公证的 App，下载 **macOS 源码构建 ZIP**，解压后在项目目录运行 `bash scripts/build_app.sh`（需要 Swift 6 或更新版本）。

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
优先用 Releases 里适合本机的已公证 App，核对校验值、签名和公证后安装。
没有合适的安装包，就从源码编译安装。不要改动我的计划和自动发送设置。
最后告诉我安装位置和版本。
```

### Windows x64 预览版

自动开窗和自动续跑默认都关闭。排计划、查额度不会打开这两个开关。

1. 从[最新 Release](https://github.com/lhyfst/5hSmoo/releases/latest) 下载 **Windows x64 便携 ZIP** 和 `SHA256SUMS.txt`。Windows 预览版尚未签名。
2. 在 PowerShell 中用 `Get-FileHash` 核对 ZIP 与 `SHA256SUMS.txt` 中同名文件的校验值。解压一次，保留同目录的两个程序和 DLL，双击 **`5hSmoo.exe`** 打开图形界面；`smoo.exe` 是[命令行工具](doc/CLI.md#windows-x64)。

卸载前，如果开过「开机自动启动」，先把它关闭，再退出程序、删除解压目录。已保存的计划仍在 `%LOCALAPPDATA%\5hSmoo`。

## 设置每日计划

从 5hSmoo 的菜单栏图标（macOS）或托盘菜单（Windows）打开 **设置 → 计划**。

1. **定工作时段。** 在「工作」行拖出你集中使用 Codex 的时间。
2. **选刷新点。** 在每段工作时间里，选一个你最希望拿到新额度的时刻。
3. **往前推五小时。** 在「开窗」行点这个较早的时刻，或拖动已有开窗点。

新建方案时，填一个不重复的名称。macOS 点「保存方案」，Windows 点「预览草稿」后确认「保存预览」，保存后才会切换。取消新建会保留当前方案。macOS 编辑已有方案的时间轴仍会自动保存。

要让计划生效，打开菜单栏或托盘里的「启用」，并让 5hSmoo 保持运行。开窗时电脑需要醒着并联网，屏幕可以熄灭。接电过夜时，可以在「概览 → 设置」打开「接电时防止自动睡眠」。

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

**晚上想接着跑任务？** 在 **20:00** 多加一次开窗，点它选「开窗＋继续」。保存计划，再在「概览」打开「开窗时可自动继续」。这样只有紫色的 20:00 可以续跑符合条件的中断任务，其他三个时点只开窗。

![macOS 计划页示例：只有 20:00 标为紫色的「开窗＋继续」。](Resources/Brand/Plan-evening-zh.png)

**让 Agent 帮你排计划：** 复制这段提示词发给你的 Agent：

```text
帮我设置 5hSmoo 每日计划：https://github.com/lhyfst/5hSmoo
使用我已安装的 5hSmoo 自带的 CLI：Mac 用 App 包内的 Contents/Resources/bin/smoo，Windows 用 5hSmoo.exe 同目录的 smoo.exe。
读取现有计划；如果有近期用量，也一并参考。工作时段不清楚再问我。
把刷新点尽量放在每段工作时间中间，往前推五小时安排开窗。
先预览工作时段、开窗、刷新和已有的续跑标记。等我确认，再按这份预览的修订号保存并读回核对。
如果期间计划变了，重新预览让我确认。不要替我启用自动发送或新增续跑标记。
```

## TODO

- [ ] 支持 Linux。
- [ ] 适配 [Claude Pro / Max（Claude Code）](https://support.claude.com/en/articles/11647753) 和 [MiniMax M Plan Go / Explore / Build](https://platform.minimax.cn/docs/m-plan/usage-rules) 适用模型的五小时会话窗口。
- [ ] 支持 [GLM Coding Plan Lite / Pro / Max](https://docs.bigmodel.cn/cn/coding-plan/overview)、[Kimi Code（Kimi Plus 及以上）](https://www.kimi.com/zh-cn/help/kimi-code/benefits) 的滚动五小时额度统计。
