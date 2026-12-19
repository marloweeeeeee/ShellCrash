# BE6500 托管版发布

在 laobai 上提交修复即可生成短期测试包。普通提交不改 VERSION，设置页只显示简短版本号，可通过 HTML 中的 data-revision 核对提交短码。发布时同步填写 VERSION 和 CHANGELOG.md。运行包保留 permanent-preview 后缀以兼容现有管理器。样式、脚本、图标的 URL 使用各自的内容摘要。HTML 使用提交时间和历史版本时间下限。同秒构建、降级或 iOS 主屏幕图标缓存仍可能需要强制刷新或重新添加。

在干净的 Linux Git 检出中运行 `sh be6500/ci.sh`。需要 Python 3.10+、Node 20+、Lua 5.1 和 cjson、非 standalone 版 BusyBox、可用的用户与挂载命名空间。输出目录 dist/release 必须为空。单独打包用 `python3 -B be6500/release.py dist/release`。用相同提交和工具链复核摘要。归档检查覆盖已知敏感文件与部分链接格式，仍须人工审查。

仅在审核通过后给目标提交打 `be6500-v$(cat be6500/VERSION)` 标签并推送。仓库需启用 Actions 和构建证明。建议限制该前缀的标签创建与修改权限。工作流检查提交属于 laobai 历史且版本匹配，重新测试，发布同一次构建的 6 个附件。旧标签不得移动或覆盖。测试构建不发布，发布不触发部署。

在下载目录执行 `gh attestation verify runtime.tar.gz --repo marloweeeeeee/ShellCrash`，对 manager.tar.gz 和 SHA256SUMS 同样验证，核对预期标签、提交和工作流，再按 [升级说明](UPGRADE.md) 操作。仅 SHA 一致无法证明来源。不得把 CI 成功当作实机验收。
