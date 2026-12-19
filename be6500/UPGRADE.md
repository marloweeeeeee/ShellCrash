# BE6500 Pro 托管版升级

仅针对已完成定制版永久托管的原厂固件设备，管理器支持 ABI 1 和 2，v0.8 运行包要求 ABI 2 管理器、原版 ShellCrash 保底、/data/other_vol/ShellCrash、/data/userdisk 和原开机链。面板无密码，仅限可信 192.168.31.0/24，路由器 192.168.31.1，端口 9998。管理器强制依赖本机已有的 root 所有的 `/data/other/tv-bypass.sh`，缺失会导致接管或恢复校验失败，不要用空脚本绕过。禁止公网暴露。同型号首次安装、不同固件或布局请勿直接执行。包内没有内核、个人配置或密钥。

1. 独立审核标签对应提交和构建记录。在电脑上核验发布来源并在附件目录执行 `sha256sum -c SHA256SUMS`。核对 manifest.json 和管理脚本差异。保留旧运行包、摘要和管理器备份。
2. 提前通知代理会中断几秒。确认服务正在托管且无并行维护。只向 /tmp 传送已核对的包，再次验摘要。管理包先解到临时目录。仅在需要时逐个原子替换 /data/shellcrash-be6500 下变化的管理文件，保持 root 私有权限。不要运行 trial.sh，不重新 provision，不写 /data/other。
3. 在 /data/shellcrash-be6500 执行 `sh permanent.sh status`。三槽满时只 discard 已退役包，保留当前与回退。用已核验的运行包摘要执行 `sh permanent.sh stage /tmp/runtime.tar.gz "$SHA"`，成功后执行 `sh permanent.sh upgrade "$SHA"`。SHA 须事先设为 runtime.tar.gz 的完整 SHA-256。
4. 核对 managed、面板提交、配置与选择、AI 固定出口、电视绕过、自愈和代理连通。失败先查 status，若已自动恢复则停止。仍托管时可用 upgrade 加上保留的旧摘要退回旧程序，再恢复配套管理器。紧急执行 `sh permanent.sh rollback` 会回到原版并移除接管入口。原版不保证组锁，核实出口前暂停依赖固定出口的应用。

## 0.7 → 0.8 特别步骤

- 本次必须先备份并替换 permanent.sh 和 permanent-slots.sh，按清单核对其余文件。旧管理器无法安全启动 ABI 2。不要清空 state/direct。新版从旧 active 对应的 config.yaml 提取受保护基线和控制器密钥，后续启动仍依赖这个文件。降级只读取旧数据，不能同步新版配置改动。
- 升级前在路由器私有 tmpfs 目录做离线预检。将新版运行包的 libs/local.lua 解出，OLD 指向旧 active 的 config.yaml，执行下列命令。任何一步失败均暂停升级。不发送文件内容或订阅地址。另确认当前 controller 可读 fleet，返回 name 为 fleet 且 proxies 非空。

```sh
umask 077
d=$(mktemp -d /tmp/sc-check.XXXXXX) || exit 1
trap 'rm -rf "$d"' EXIT
lua libs/local.lua split "$OLD" "$d/template" "$d/url" &&
lua libs/local.lua render "$OLD" "$d/template" "$d/url" "$d/out" &&
cmp -s "$OLD" "$d/out" || exit 1
```

- 仅支持单个 HTTP 类型 fleet、HTTPS 直链、普通分块 YAML。用面板下载模板后编辑，保留占位符。允许修改 rules、proxy-groups、sniffer、dns，保留电视直连及其前序规则、嗅探排除域名和 DNS 监听。其余段保持原样。下载会拒绝部分带凭据配置，请勿在注释中存放秘密。
- 模板和地址分开保存于 state/profiles。上传或换地址需服务运行，可能短时断网，验证后才发布索引。失败检查原服务和锁定出口。无手动配置回退，不能删除唯一有效配置。所有内网允许的设备均可免密变更配置。
- 验收时检查更新订阅仅触发一次 fleet 更新，核对数量、更新时间、运行时长、AI 实际出口、电视绕过。测试重复点击、无效地址和坏模板。手动更新后才校验锁定，无法撤销内核已经接受的节点列表，订阅发布端须保留锁定节点及其实际出口。
