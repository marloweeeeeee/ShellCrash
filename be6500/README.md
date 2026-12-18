# ShellCrash BE6500 Pro 定制版（laobai 分支）

小米 BE6500 Pro 原厂固件专用。原版 ShellCrash 保留保底，
开机原版先行、定制版健康后接管，失败自动退回原版。

- 面板：http://192.168.31.1:9998（局域网直达，无密码，CGI 只放行局域网与回环）
- 配置槽：/data/userdisk/shellcrash-be6500/state（三槽，坏更新保当前与上一版）
- 管理器与程序包：/data/shellcrash-be6500
- 一键回原版：sh /data/shellcrash-be6500/permanent.sh rollback
- 验收与生命周期细节见 README-permanent.md

仓库不含节点、订阅与密钥。版本以 tag 为准，与路由器运行包摘要对应。
