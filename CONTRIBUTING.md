# 参与开发 · Contributing

欢迎通过这个仓库的 **Issues** 提交可复现的问题或建议，通过 PR 提交修复；贡献按 [MIT](LICENSE) 许可。敏感问题请发邮件至 [lhyfst@gmail.com](mailto:lhyfst@gmail.com)，不要附身份凭据、对话内容或个人读数。

## 本地验证 / Local checks

在仓库根目录运行（macOS、Swift 6+、Python 3）。开发和 CI 一律使用仓库的假 Codex；不要使用真实账号、真实配置、个人证书或发行密钥：

```sh
export QWS_HOME="$(mktemp -d)" CODEX_HOME="$(mktemp -d)"
export QWS_CODEX="$PWD/tools/fake-codex/codex" QWS_REQUIRE_FAKE=1
swift test
scripts/smoke.sh
scripts/build_app.sh debug
```

已登录的 macOS 桌面还可运行 `bash tools/ui-qa/plan.sh`：用合成数据点击原生计划页，验证采用和撤销推荐会正确恢复续跑标记，并在 `.build/ui-qa/` 输出仅含该视图的示例图。The optional native UI check does not launch the scheduler or read the screen.

- `Sources/QWSCore/` 负责方案、推荐、记录和统计；`Sources/QWSCodex/` 对接官方客户端；`Sources/QWSApp/` 和 `Sources/smoo/` 是界面与命令行。功能不应让 CLI 与 App 作出不同的派发决定。
- 改动发送路径必须附带回归，并确认撤掉修复时测试会失败。保持 `--json` 字段和错误码稳定；若需更改，请说明迁移方法。
- Do not develop or test against a real account. The commands above isolate both the app and Codex homes. Test dispatch changes against the bundled fake and verify that a regression test fails without the fix. Keep CLI JSON and error codes stable.
- Report bugs and suggestions in Issues; email sensitive reports privately to [lhyfst@gmail.com](mailto:lhyfst@gmail.com). Contributions are accepted under the [MIT license](LICENSE).

## 发行 / Distribution

- 只从复核过的源码提交构建。`out/`、`.build/`、个人工作区、Application Support、签名材料均不是源码。用空数据目录检查首次体验；CI 检查两类 App 的身份、资源白名单和内置 MIT 许可证。不要把本机 ad-hoc 构建上传为安装包。
- `scripts/build_app.sh` 提供本机构建；`SMOO_GITHUB_REPOSITORY=OWNER/5hSmoo` 可在不含 GitHub origin 的源码快照构建时指定链接归属，请替换成自己的真实仓库。没有可验证仓库来源时邮件仍可使用。
- 对外分发另走 `scripts/release_macos.sh --help` 所述的显式流程。它需要 Developer ID Application 证书、对应团队及预配置的公证钥匙串 profile。普通 PR 和 CI 不运行公证或发布。
- Only attach a Developer ID–signed, notarized and stapled app ZIP and its checksum to a GitHub Release. Record the build architecture, tested macOS versions and signing Team ID in the release notes, and confirm a download and first launch on a clean Mac. If those checks are unavailable, publish **source only**. The app itself does not install updates.
