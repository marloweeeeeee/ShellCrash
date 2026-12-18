# BE6500 Pro 0.4.3 试装版

适用于现有的 Mihomo、Mix、iptables 局域网配置。原版安装器不会自动使用定制包。试装脚本只做临时挂载，重启后挂载消失。不要把上游脚本升级功能当作定制版升级入口。

在开发机仓库根目录构建和测试。最后一条需要 BusyBox。

~~~sh
python3 be6500/build.py
python3 be6500/test_preview.py
TEST_SHELL="busybox ash" python3 be6500/test_preview.py
~~~

## 配置操作

菜单 6 支持粘贴完整 YAML 的 HTTPS 直链、回车刷新、输入 r 回退和输入 0 返回。云端文件必须包含路由器端口、DNS、TUN 等设置，按 router.example.yaml 的分行格式书写。示例只做直连。设置面板监听范围和验证密钥时要与路由器配置一致。

在已运行定制版的安装目录使用以下接口。apply 只从标准输入读一行链接，避免把密钥放进命令行参数。不要把链接写入仓库或日志。

| 调用 | 行为 |
|---|---|
| sh menu.sh profile status | 输出 JSON，包含当前槽位、应用时间（Unix 秒）、进程状态和是否有回退文件 |
| sh menu.sh profile apply | 从标准输入读取完整链接，校验并应用 |
| sh menu.sh profile refresh | 重新下载已保存的链接 |
| sh menu.sh profile rollback | 使用上一版的本地 YAML 和原链接，无需重新下载 YAML |

状态中的 running 仅代表内核进程存在。回退仍会校验配置并重新启动，外部规则资源可能需要网络。配置管理只保留当前版和上一版，第三个位置用于试运行新配置。第一次迁移旧版单行索引时，历史槽位未经过确认，首次成功更新后才开放回退。更新失败会保留已确认的索引并尝试恢复原服务。回退后再次刷新会从回退版本的链接获取当前云端内容。

## 试装边界

必须重新构建并配套使用本次 dist/trial.sh 和压缩包。不要复用旧版试装脚本。构建机上运行测试，挂载测试需要 Linux 的 unshare 用户和挂载命名空间。服务和控制器用替身，挂载和卸载使用真实系统调用。请勿直接以 root 身份执行 test_mount.sh。

1. 将包和脚本传到路由器 /tmp。在安装目录外运行 sh /tmp/trial.sh stage /tmp/ShellCrash-BE6500Pro-v0.4.3-preview.tar.gz。先验证摘要和 MemAvailable（至少 96 MiB）。独立 tmpfs 挂在 /tmp/ShellCrash-be6500-trial，容量上限 20 MiB，准备完成至少保留 12 MiB。这里只保存程序、必要设置、SSH 文件和规则缓存副本。配置和缓存不能外传。不会复制内核、ui 目录和正在使用的 cache.db。试装时请重新选择节点，回滚后沿用原版选择。stage 失败时尝试卸载整个试装卷并删除空目录。
2. 确认原服务和 SSH 正常，再在交互式终端运行 sh /tmp/trial.sh trial。原版内核只读绑定到独立路径，并在原目录被覆盖前核对文件身份和只读状态。绑定或校验失败时不停止原服务，不回退到复制内核。输入仅供本次使用的配置直链，请勿记录或上传终端内容。试装不需要 external-ui 和 external-ui-url，请从云端 YAML 去掉这两项，避免内核自行下载面板。规则文件和缓存使用相对路径，不要指定闪存绝对路径。
3. 试装期间仍使用原有 SSH、UCI 和开机入口。三槽位、节点选择及新缓存只在本次试装中保留。试装器不向 /data/other 写入。原服务和固件自身仍可能在那里写入。已有卷的 I/O 异常原因尚未确诊。
4. 关闭面板并退出安装目录，运行 sh /tmp/trial.sh rollback。先卸载试装绑定，再释放内核绑定并重启原版。核对 DNS、SSH 和原版服务后用 sh /tmp/trial.sh cleanup 释放内存卷。cleanup 会丢弃试装数据，运行中的副本拒绝清理。重启也会丢弃所有临时挂载和试装数据。

## Web 配置面板

试装版不依赖 Zashboard。面板只显示可手动选择的策略组，点击节点后用控制器回读结果确认。测延迟只在点击时测试当前组，最多三个并发请求，测试目标为 https://www.gstatic.com/generate_204 。普通测速返回 404 时按节点名查找唯一的 provider，单独测试该节点。跨源重名时跳过。未测得结果不代表节点一定不可用。切换不主动断开已有连接。

仅在试装副本激活后可用。面板以独立的 uhttpd 前台进程运行，需要固件支持 CGI。不会更改小米 nginx 或 Zashboard。先在电脑上建立 SSH 本地转发，示例使用路由器默认 LAN 地址。

~~~sh
ssh -L 127.0.0.1:9998:127.0.0.1:9998 root@192.168.31.1
~~~

在该 SSH 会话中执行下列命令，保持会话打开。

~~~sh
sh /data/other_vol/ShellCrash/panel.sh
~~~

浏览器访问 http://127.0.0.1:9998/ 。只支持此地址和端口。面板依赖 SSH 控制访问，没有额外登录，路由器和转发电脑上的本机进程也能调用接口。不要将监听地址改为通配地址。操作完成后按 Ctrl+C 关闭，务必在撤销试装前退出面板，以免阻止卸载。不要在面板中粘贴来源不可信的配置。

配置链接通过请求正文传入，不从状态接口返回。点击更新或恢复可能短暂断网。连接中断后应先重新读取状态，避免重复提交。恢复上一版只切换配置，不撤销试装。

在开发机运行 node be6500/test_panel.js 验证界面交互。Python 测试包含 CGI 模拟请求。两者都不能验证真机 uhttpd 的 CGI 环境变量、超时行为或手机排版。复审时还需从转发端实际验证状态、刷新和失败处理，并确认局域网无法直接访问 9998。

当 DOCUMENT_ROOT 缺失或错误时，CGI 以 SCRIPT_FILENAME 为候选，并与脚本真实路径核对。两个变量都不可用会拒绝请求，请在目标固件上优先验证。

## 永久安装前的只读预检

这不是安装器，不会写入目标卷、挂载文件系统或改变现役服务。复审时将 `storage-preflight.sh` 放入路由器的 `/tmp`，以实机 `/proc/mounts` 确认的规范挂载路径为参数。不要根据 `df` 的别名猜路径。

~~~sh
sh /tmp/storage-preflight.sh /path/to/confirmed-mount
~~~

脚本报告挂载、空间和相关目录的汇总大小，不读取配置或密钥内容。本版保留当前和上一版，校验新配置后先清理未引用槽的旧文件，再写候选。三份 YAML 的文件大小合计上限为 6 MiB，不含归档、索引、缓存、文件系统开销和 UBIFS 回收滞后；即使有剩余空间，也不能证明卷健康或开机时已经挂载。不满足条件时保留原版，不改开机入口。

开发机可在 `be6500` 目录运行 `sh test-storage-preflight.sh`，测试不使用真实路由器或配置。

另有只读身份核对模式：`sh /tmp/storage-preflight.sh --guard`。它只认本机挂载表中
`/data/userdisk` 对应的 `ubi24:plugin`（UBIFS、rw）；`/userdisk` 是同一卷的别名，不重复计算。
成功仅表示检查当时的挂载身份匹配，不检查容量、写入健康或启动时序，也不会创建目录或改开机入口。
后续任何安装器都必须在写入前重新验证，不能凭这次输出放行。

### 持久槽候选检查（不激活、不写入）

在已切换到内存试装后，可用 `sh /tmp/storage-preflight.sh --state-candidate ARCHIVE_SHA256 EXTRA_RESERVE_KIB`
只读检查：同一只读挂载门槛、当前内存试装的绑定与摘要标记、预先创建的私有空 state 目录（含仅所有者可写的父目录），以及
6 MiB YAML 上限之外是否报有明确指定的余量。摘要必须来自本次经审核的试装包；余量是审核者有依据指定的参数，
不是安装建议。此命令不建目录、不保存标记、不切换配置、不检查服务健康，开机也不会执行它。

下一阶段先由审核者单独确认实机服务和已提交索引，再考虑从内存试装只复制已经提交的配置槽到专用目录，
校验完后才发布索引；不在接管前的 seed 步骤写入。初次只从空目录开始，暂不自动加载或回写持久状态。
启用前仍需验收隔离快照，并另外实现及验收掉电/失败恢复与真实切换后的门禁。原版和普通试装行为未变。

### 单次快照原型（尚未实机验收，不要在路由器执行）

`trial-profile-snapshot.sh` 独立于试装脚本及运行包，默认不执行任何工作。明确授权后才考虑配套的
`--snapshot ARCHIVE_SHA256 EXTRA_RESERVE_KIB`；它会在已切换的试装会话中持有原试装锁和配置锁，
确认运行中的 YAML 与正式索引相符，并调用现有 TUN、DNS、监听端口、控制器和 provider 就绪检查。
只从已确认的当前/上一版复制 YAML、直链和索引，私有暂存并逐字节复核，在同卷上一次改名发布
`shellcrash-be6500/state/snapshot`。已有内容不覆盖；失败不发布，不清理无关文件。
YAML 和直链可能含凭据，因此不回显、不共享、不自动读取或恢复；也不改固件、SSH、启动项或原版。
原子发布不等于经过掉电耐久验证。请先用合成数据执行 `test-trial-profile-snapshot.sh`，不要为此写实机。

### 离线恢复前预检（只读，不恢复）

新快照发布前会生成并核对 `INTEGRITY`，其内容是索引与已提交槽文件的汇总摘要，不含配置、URL
或各文件单独的摘要。对可信、静止的离线副本，运行
`sh be6500/trial-profile-verify.sh --verify /绝对路径/snapshot`。它会拒绝缺失或未封存的旧快照、
结构异常、软硬链接及摘要不符（包括文件大小不变的损坏）。不要给来源不明或未验证的旧快照补封后当作已验证。
这个封存只核对内容与本地摘要是否一致，不能证明来源可信，也不校验 Mihomo 是否能启动、是否能联网或能否恢复。
检查不触碰原版、不切换或写入配置，失败也不会自动选择其他快照。

### 手动离线恢复演练（仅合成数据，不接管设备）

在能创建用户、挂载、网络和 PID 命名空间的 amd64 Linux 开发机上，以非 root 用户运行。
使用经独立核验的静态 Mihomo 二进制，并从可信来源取得它的 SHA-256；匹配摘要只证明文件一致，不证明来源可信。

```sh
sh be6500/test-offline-profile-rehearsal.sh be6500/offline-profile-rehearsal.sh /绝对路径/mihomo 可信二进制的64位SHA256
```

测试器自己创建合成快照，与实际路由器、UCI、配置和开机脚本无关。底层命令必须显式使用
`--synthetic-rehearsal`。先核对封存，复制到新建的私有 tmpfs，复核同一份封存；再在无外部接口、无路由、
无主机目录的 chroot 中将 YAML 从标准输入交给核心 `-t -f - -d /work`。任何能力不可用时直接拒绝，
不会改用主机校验。负例覆盖无效 YAML 和缺数据的地理规则；后者可能试图下载，但隔离环境不会访问外部网络。
不回显 YAML、URL 或核心日志。退出后临时状态随隔离命名空间消失。

此演练没有启动、切换、应用或恢复服务。离线通过仅表示所用核心的配置校验返回成功，不代表路由器实机
可用、provider 可达、重启可恢复或快照来源可信。继续沿用现有试装及人工审核分工。

### ARM64 隔离能力预检（仅检查命名空间，不运行核心）

开发侧候选为 [Debian trixie arm64 的 busybox-static](https://packages.debian.org/trixie/arm64/busybox-static/download)，
版本 `1:1.37.0-6+b9`。不要把网页公布的同源摘要当作签名：用独立信任的 Debian archive keyring
验证 trixie `InRelease`，用已验证元数据的 SHA-256 检查 `main/binary-arm64/Packages.xz`，
再核对包索引中的架构、版本、文件名和 SHA-256，离线解包而非安装。已核对的这条链为：

- `pool/main/b/busybox/busybox-static_1.37.0-6+b9_arm64.deb`：
  `c833be48abfa16bc19c4966ec93e289ff1ce5d2f1476cad3a57bd105378cd15c`
- 包内 `usr/bin/busybox`（AArch64 静态 ELF）：
  `7d93682be37cf6ed46699f6fff546b80bf133cf8ec342c2d04bc23387f78bc34`

BusyBox 的 [该版本源码](https://sources.debian.org/src/busybox/1:1.37.0-6/util-linux/unshare.c/) 和
ARM64 可执行文件的帮助均显示支持 `-U/-r/-n/-p/-f`，但没有 `--kill-child`。
实测 AMD64 同版本即使用 `-m --propagation unchanged` 也会尝试调用 mount 并报错；
因此这条预检完全不传 `-m`，不挂载，也不声称验证了挂载隔离。

`arm64-namespace-preflight.sh` 默认拒绝执行。开发侧可用经核验的 AMD64 同版本工具跑
`sh be6500/test-arm64-namespace-preflight.sh be6500/arm64-namespace-preflight.sh /绝对路径/amd64-busybox 已核验的64位SHA256`。
以后需要检查 ARM64 目标时，由实机审核方另行获准后，才使用 `--arm64 /绝对路径/arm64-busybox`。
成功只表示被测内核中创建了独立的用户、网络和 PID 命名空间，挂载命名空间保持不变；
检查不运行 Mihomo、不访问 URL、不创建目录、不改开机。QEMU 用户态最多确认 ARM 可执行文件的参数，
开发机的成功也不能代替 BE6500 Pro 内核、tmpfs、chroot 或清理能力的实测。

## 永久安装预览

永久接管与原 v0.4.3 试装包是不同交付物。审核、构建和合并实机验收见
[永久安装预览](README-permanent.md)。此链接不代表设备已安装。
