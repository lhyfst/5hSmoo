# [<img src="Resources/Brand/AppIcon.svg" width="40" height="40" alt="5hSmoo 图标">](Resources/Brand/AppIcon-1024.png "查看大图 · 5h 指五小时，Smoo 取自 smoother") 5hSmoo [![切换到英文](Resources/Brand/Language-switch.svg)](README.md "English")

A *smoother* way to work with Codex’s *five-hour* limit. · [CLI 命令手册](doc/CLI.md) · [MIT](LICENSE)

ChatGPT Plus 有五小时额度限制。在 macOS 和 Windows 上，5hSmoo 都能帮你提前开启 Codex 的 **5h 额度窗口**，尽量让额度在工作中途刷新。如果任务因限额中断，额度恢复后也可以在你选定的开窗时刻自动续跑。

**到点时，5hSmoo 必须在运行，电脑必须保持唤醒并联网。** 锁屏或熄屏都没关系，只要系统没有睡眠。MacBook 合盖睡眠或关机时，5hSmoo 不能开窗或续跑，也不会自动唤醒电脑。

## 工作原理

到了你设定的开窗时间，如果没有窗口在计时，5hSmoo 就向 Codex 发一条小请求。Codex 从[第一条计入额度的请求](https://help.openai.com/en/articles/20001516)开始计时，五小时后刷新。

假设你 **08:00–12:00** 集中工作。08:00 开工才发第一条请求，要到 13:00 才刷新。**改在 05:00 开窗，10:00 就能刷新**：上午前两小时用第一窗的余量，后两小时用新一窗的额度。

![05:00 开窗，10:00 刷新。在 08:00–12:00 的工作时段里，前两小时用第一窗余量，后两小时用第二窗额度。](Resources/Brand/Window-timing.svg)

上一窗还在计时时，不会强开新窗。错过计划时刻后，macOS 可能补开，Windows 会跳过；当前版本的补开不会顺延续跑授权。详见[开窗延期与续跑规则](doc/Scheduling.md#简体中文)。

## 安装

### macOS 稳定版

**从安装包安装：** 打开[最新稳定版 Release](https://github.com/lhyfst/5hSmoo/releases/latest)。如果有适合本机的已公证 App 压缩包，解压后把 `5hSmoo.app` 拖进「应用程序」，双击打开即可。如果只有 `Source code (zip)`，请从源码安装。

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

1. 登录 GitHub，打开 [Windows 预览版构建页](https://github.com/lhyfst/5hSmoo/actions/workflows/windows.yml?query=is%3Asuccess)，选择一次成功的构建，在 **Artifacts** 下下载 **`5hSmoo-Windows-x64`**。预览版尚未签名。
2. 解压下载的文件。在 PowerShell 中运行 `Get-FileHash .\5hSmoo-Windows-x64.zip`，与随附 `.sha256` 文件中的校验值核对，再解压内层 ZIP。保留同目录的两个程序和 DLL。双击 **`5hSmoo.exe`** 打开图形界面；`smoo.exe` 是[命令行工具](doc/CLI.md#windows-x64)。
3. 填好工作时段和开窗时刻，点「预览草稿」，核对后再点「保存预览」。需要到点开窗时，用个人 Plus 账号登录原生 Codex CLI，开启「自动开窗」，并让托盘保持运行、电脑保持唤醒。错过的开窗不会补发。
4. 想在某一窗续跑，就把该时刻也填进「续跑时刻」，保存后再开启「自动续跑」。例如只填 **20:00**。如果 5hSmoo 观测到五小时额度耗尽并恢复，到点时会续跑符合条件的原对话，而不是另外再发一条开窗请求。

卸载时退出程序、删除解压的程序目录即可。已保存的计划仍在 `%LOCALAPPDATA%\5hSmoo`。

## 在 macOS 上设置每日计划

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

- [ ] 支持 Linux。
- [ ] 适配 [Claude Pro / Max（Claude Code）](https://support.claude.com/en/articles/11647753) 和 [MiniMax M Plan Go / Explore / Build](https://platform.minimax.cn/docs/m-plan/usage-rules) 适用模型的五小时会话窗口。
- [ ] 支持 [GLM Coding Plan Lite / Pro / Max](https://docs.bigmodel.cn/cn/coding-plan/overview)、[Kimi Code（Kimi Plus 及以上）](https://www.kimi.com/zh-cn/help/kimi-code/benefits) 的滚动五小时额度统计。
