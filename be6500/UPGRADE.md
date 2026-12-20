# BE6500 Pro v0.9.3 升级与恢复

## 存储故障期间暂停部署

只读诊断并做好受保护的异机备份。确认底层空间、加密卷和启动链恢复正常后，另约维护窗口。先核对 /data/auto_start.sh 的真实路径、原版启动项、计划任务、防火墙重载脚本和用户任务。清理历史设备绕过调用，保留 SSH 和托管入口。核对原版、旧槽和 local9 配置有无遗留直连规则。新版不改写用户配置。勿整份还原历史启动脚本。

## 从托管的 v0.9.1 或 v0.9.2 升级

核实当前 managed 状态、选中摘要和异机备份。通知用户代理将短暂中断。按下文第 3 步核验 ABI 3 管理包，替换 permanent.sh，配套文件一致则不重复写入。执行第 4 步 stage → upgrade，不重新初始化或迁移。仅换运行包无法移除旧钩子，降级运行包仍须保留新管理器。旧运行包可能重新限制配置上传，旧配置可能恢复直连，回退前先核对。

维护窗口分别验证服务重启、自愈、配置切换、升级、回退和冷启动。确认 IPv4 nat/mangle 与 IPv6 mangle 的 PREROUTING 无历史设备 RETURN，电视播放命中预期分组，其他设备、SSH、DNS 与面板正常。

## 0.9.0 失败后重试

先确认仍为 v0.8.0 managed，原服务健康，无并行维护。核对管理包摘要，若已安装同摘要管理器，无需重复替换。仅有 state/local9/{config.yaml,private.json,subscription.url}.new 且没有正式文件时，保留现场即可。管理器会重新从旧配置生成候选，每次写入前删除对应的 .new，健康通过才发布。若存在部分正式文件、异常权限或挂载，先核查，不要手动发布候选或清空 state。三格程序包已满时，只 discard 已确认不属于当前或回退的失败包。

重试请用 v0.9.3 的运行包和完整 SHA，按下方步骤预检、stage、upgrade。接管后确认三个正式文件已发布，再在维护窗口验证一次正常重启和防火墙重载。

## 适用范围

以下迁移步骤适用于本机已永久托管的 v0.8.0。初装、v0.7 直接升级、其他固件或磁盘布局均未覆盖。面板免密，允许 192.168.31.0/24 和回环访问。该网段内任一设备都能改配置或恢复原版，禁止公网映射。主面板和临时恢复页都使用 9998。

## 升级

1. Muse 复核提交、Actions 日志和产物。在电脑上执行 sha256sum -c SHA256SUMS，对照 manifest.json。备份管理器、当前运行包、摘要和 state 到受保护的位置，旧配置和令牌不可发到仓库或聊天。确认 v0.8 managed 正常、未停服、存储风险已解除。告知用户升级会短暂中断代理。
2. 用 /tmp 中已核验的包，不写 /data/other 或 other_vol。先离线检查旧数据。仅在私有临时目录解出新版运行包的 libs/local.lua，以下命令在该目录单独子 shell 执行。若失败就停止，不能以删除 profiles 或清空旧目录解决。

```sh
(
set -eu
umask 077
s=/data/userdisk/shellcrash-be6500/state
d=$(mktemp -d /tmp/sc-check.XXXXXX)
trap 'rm -f "$d/url" "$d/meta" "$d/out"; rmdir "$d"' EXIT
IFS= read -r i <"$s/direct/active"
IFS= read -r j <"$s/profiles/active"
case "$i:$j" in [abc]:[ab]) ;; *) exit 1;; esac
old=$s/direct/$i/config.yaml
lua libs/local.lua split "$old" "$d/url"
hash=$(sha256sum <"$d/url")
lua libs/local.lua migrate "$old" "$d/meta" "${hash%% *}"
hash=$(sha256sum <"$s/profiles/$j.url")
lua libs/local.lua render "$s/profiles/$j.yaml" "$s/profiles/$j.yaml" "$s/profiles/$j.url" "$d/out" "${hash%% *}" "$d/meta"
cmp -s "$d/out" /tmp/ShellCrash/config.yaml
)
```

3. 检查 /data/userdisk 可用空间至少 1100 KiB。管理包先解到私有临时目录，核验后先替换 permanent-slots.sh 再替换 permanent.sh，每个文件以 root 私有权限同目录原子替换。新版管理器支持 ABI 1/2/3，旧管理器不能启动 ABI 3。不得重跑 trial 或 provision。
4. 在 /data/shellcrash-be6500 核实 sh permanent.sh status。程序三槽满时只 discard 已退役包。SHA 设为已核实的 runtime.tar.gz 完整 SHA-256。执行 sh permanent.sh stage /tmp/runtime.tar.gz "$SHA"，成功后执行 sh permanent.sh upgrade "$SHA"。
5. 核实 managed、选中包摘要、面板构建、分组选择、订阅数量、全屋分流、自愈、DNS 与代理连通。首次迁移后 state/local9 应有 config.yaml、subscription.url、private.json（均为 600）。检查生效配置与升级前一致，不输出内容。不得在生产设备上挪走旧目录做隔离测试。
6. 失败先看 status，已自动恢复时停止操作。需要降级且仍托管时用新版管理器 upgrade 回保留的 v0.8 摘要，保留新版管理器，切勿覆盖为旧版。降级读取旧数据，两版配置不双向同步。紧急执行 sh permanent.sh rollback 会退出托管并移除开机入口。

## 运行行为

- 首次读取 v0.8 活动模板和订阅，旧 direct 只用于取得控制器密钥和原始缓存标识。普通启动、状态查询、自愈、替换不读取旧槽。保留历史目录供降级。配置未发布前断电，旧文件不变，启动中断标志可能使下一次接管跳过一次，优先确认原版是否正常。
- 下载模板后修改，保留两个占位符（若未设置密钥则无密钥占位符）。只接收不超过 256 KiB 的 UTF-8 分块 YAML。可改分组、分流、DNS、嗅探、日志等级、tcp-concurrent、unified-delay、geodata-mode、受限 HTTP 规则提供器。规则文件用 ./ruleset/ 下的单层文件名与 HTTPS 地址。保留必要嗅探排除域名和 DNS 监听。勿在注释或规则链接里放凭据。
- 上传模板和更换 HTTPS 订阅地址会短时重启，候选健康后才替换相应文件。手动刷新只调用 Mihomo 的 fleet PUT，不重启、不预下载，不因锁定节点消失而阻断更新。节点消失后允许重新选择，操作会先解除失效锁，不承诺出口恒定。
- 高级设置中的恢复原版会关闭面板并撤销开机接管，保留数据。删除配置需先停服，验证原版后才删除 local9 正式模板，保留订阅、控制器信息与旧版数据。202 仅表示已提交任务。成功删除后原地址提供临时上传页，最多十分钟，使用 RAM 内旧模板检查新文件，超时退出。重新接管成功后核对开机标记。不要在正式验收中无备份试删。
- 若入口超时、断电或接管失败，维持原版。Muse 通过 SSH 核实原版健康、无挂载冲突和维护任务，用备份的相同模板恢复 state/local9/config.yaml（同目录临时文件，root 600，校验后改名），保留 private.json 与 subscription.url。再用已核验摘要执行 sh permanent.sh activate "$SHA" 和 sh permanent.sh install。缺失模板备份时优先恢复 v0.8 旧包与旧状态。
