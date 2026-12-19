# BE6500 Pro 托管版升级

仅针对已完成定制版永久托管的原厂固件设备，要求 ABI 1、原版 ShellCrash 保底、/data/other_vol/ShellCrash、/data/userdisk 和原开机链。面板无密码，仅限可信 192.168.31.0/24，路由器 192.168.31.1，端口 9998。管理器强制依赖本机已有的 root 所有的 `/data/other/tv-bypass.sh`，缺失会导致接管或恢复校验失败，不要用空脚本绕过。禁止公网暴露。同型号首次安装、不同固件或布局请勿直接执行。包内没有内核、个人配置或密钥。

1. 独立审核标签对应提交和构建记录。在电脑上核验发布来源并在附件目录执行 `sha256sum -c SHA256SUMS`。核对 manifest.json 和管理脚本差异。保留旧运行包、摘要和管理器备份。
2. 提前通知代理会中断几秒。确认服务正在托管且无并行维护。只向 /tmp 传送已核对的包，再次验摘要。管理包先解到临时目录。仅在需要时逐个原子替换 /data/shellcrash-be6500 下变化的管理文件，保持 root 私有权限。不要运行 trial.sh，不重新 provision，不写 /data/other。
3. 在 /data/shellcrash-be6500 执行 `sh permanent.sh status`。三槽满时只 discard 已退役包，保留当前与回退。用已核验的运行包摘要执行 `sh permanent.sh stage /tmp/runtime.tar.gz "$SHA"`，成功后执行 `sh permanent.sh upgrade "$SHA"`。SHA 须事先设为 runtime.tar.gz 的完整 SHA-256。
4. 核对 managed、面板提交、配置与选择、AI 固定出口、电视绕过、自愈和代理连通。失败先查 status，若已自动恢复则停止。仍托管时可用 upgrade 加上保留的旧摘要退回旧程序，再恢复配套管理器。紧急执行 `sh permanent.sh rollback` 会回到原版并移除接管入口。原版不保证组锁，核实出口前暂停依赖固定出口的应用。
