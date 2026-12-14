# 在 Ubuntu 26.04 上用雷神加速器加速 Linux 原生 Steam

把 **Windows 版雷神加速器（LeiGod，正版客户端）** 放在一个独立的网络命名空间里运行，
让 **Linux 原生 Steam** 的全部流量从雷神建好的隧道里走。
点一下桌面图标即可：自动拉起雷神 → 等你确认加速 → 自动把 Steam 送进加速网络。

> 本文验证环境：Ubuntu 26.04，雷神 11.3.3.5 + 引擎 2.1.26.1，2026-12-14 实测通过。
> 文中所有 IP、账号均为占位符（如 `<本机出口IP>`、`<加速节点IP>`），不涉及任何账号、令牌、手机号等信息。
> 本文不传播雷神加速器本体及任何引擎文件——请使用官网下载的正版安装包自行安装登录。

## 目录

1. [最终效果](#1-最终效果)
2. [原理](#2-原理)
3. [前置环境](#3-前置环境)
4. [第一步：包装器 + 独立网络](#4-第一步包装器--独立网络)
5. [第二步：安装正版雷神](#5-第二步安装正版雷神)
6. [第三步：禁止自动更新（重要）](#6-第三步禁止自动更新重要)
7. [第四步：一键脚本 steam-acc.sh](#7-第四步一键脚本-steam-accsh)
8. [验收：用真实流量说话，别信 UI](#8-验收用真实流量说话别信-ui)
9. [常见坑](#9-常见坑)
10. [安全与可逆性](#10-安全与可逆性)

## 1. 最终效果

- 点 Steam 桌面图标 → 雷神窗口自动出现 → 在窗口里点一次「加速」→ 脚本自动判定接管成功 → Steam 在加速网络里打开，商店直连。
- 加速真实生效的证据（不是 UI 上的「加速中」三个字）：
  - 独立网络里出现 `utun` 虚拟网卡（`172.21.0.2/24`）；
  - 出现 8 条 `via 172.21.0.1 dev utun*` 的分裂路由，覆盖全部 IPv4；
  - 独立网络里的出口 IP 从 `<本机出口IP>` 变成 `<加速节点IP>`；
  - Steam 进程的 socket 本地地址全部是 `172.21.0.2`，包括连 Steam 服务器 `*:27025` 的连接。
- **宿主机路由、其他应用完全不受影响**，全程不需要 root。

## 2. 原理

```
┌──────────────────────── 宿主机 (Ubuntu 26.04) ────────────────────────┐
│  浏览器 / 其他应用  →  照常走家里宽带（出口 = <本机出口IP>）           │
│                                                                        │
│  ┌───────── shorin-proton-wrapper 的网络命名空间 (netns=1) ─────────┐ │
│  │  leigod.exe / leishenSdk.exe（雷神引擎，Wine 里跑）              │ │
│  │        │ 引擎成功后创建 utun233 = 172.21.0.2                     │ │
│  │        ▼                                                         │ │
│  │  原生 steam —— 所有 IPv4 路由 → via 172.21.0.1 dev utun233       │ │
│  │        │                                                         │ │
│  │        ▼  出口 = <加速节点IP>（雷神节点）                        │ │
│  └────────┼─────────────────────────────────────────────────────────┘ │
└───────────┼─────────────────────────────────────────────────────────────┘
            ▼
      雷神加速节点 → Steam 服务器
```

关键点：

- [shorin-proton-wrapper](https://github.com/SHORiN-KiWATA/shorin-proton-wrapper) 用 pasta/passt 给整个 Wine/Proton 环境套了一个 network namespace（下文称「独立网络」），Wine、雷神、Steam 全部生存在里面。
- 雷神引擎在接管成功时会创建真正的 TUN 设备（Wine 把它呈现成 `utun*`）并注入 172.21.0.x 路由——只要这些存在，隧道就是真的。
- pasta 会把宿主机网卡名克隆进独立网络（比如你的 Wi-Fi 卡叫 `wlp0s20f3`，ns 里也有同名接口），所以**「ns 里有网卡」不代表有隧道，只有 `tun/utun/tap` 前缀才是隧道**——脚本的判据就是按这个写的。

## 3. 前置环境

- Ubuntu 26.04，已安装 Linux 原生 Steam（发行版官方包）。
- 已安装 shorin-proton-wrapper（按上游 README 安装，附带任意较新的 Proton/GE-Proton，例如 WE-Proton）。
- 一个正版雷神账号（官网注册，自行登录；本文不涉及）。

## 4. 第一步：包装器 + 独立网络

```bash
# 用 ~/.proton 作为 prefix；开启独立网络
shorin-proton-wrapper --netns on -p ~/.proton
cat ~/.proton/.shorin-proton-wrapper.conf   # 应包含 netns=1
```

## 5. 第二步：安装正版雷神

从雷神官网下载 Windows 安装包（`.exe`），用包装器直接安装：

```bash
shorin-proton-wrapper -p ~/.proton ~/Downloads/LeiGodSetup.<版本>.exe
```

按安装向导走完，启动后登录自己的正版账号。安装完成后主程序位于：

```
~/.proton/pfx/drive_c/Program Files (x86)/LeiGod_Acc/leigod.exe
```

> 提示：安装包里带一个 7z 自解压外壳，个别版本需要用带 SFX 支持的 7-Zip 解包——但正常安装不需要你手动解。

## 6. 第三步：禁止自动更新（重要）

**这是整个方案最脆弱的一环。** 雷神的自更新会在后台换引擎文件；某次更新推的引擎（本文遇到的 2.1.26.2）在 Wine 下会在创建 TUN 设备后 2 秒左右崩溃（SIGSEGV），表现是点加速报「加速超时（10013）」、永远建不成隧道。对策：

```bash
SDK="$HOME/.proton/pfx/drive_c/Program Files (x86)/LeiGod_Acc/resources/leishenSdk"

# 1) 在一个已知正常的版本上，把整套引擎文件备份一份（目录名按版本区分）
cp -a "$SDK" ~/leigod-engine-good-$(date +%Y%m%d)

# 2) 锁死更新落地目录与引擎文件
chmod 555 "$SDK/update" "$HOME/.proton/pfx/drive_c/Program Files (x86)/LeiGod_Acc/update"
chmod 444 "$SDK"/*.dll "$SDK"/*.exe
```

要点：

- 更新器每次启动都会联网校验，**改 hosts 屏蔽没用**——Wine 的 curl 不走 prefix 的 hosts 文件；只有把更新落地目录设成只读（555）才拦得住。
- 万一已经被坏版本污染：用备份的 `leishenSdk/` 整目录回滚，再补一遍上面的 chmod。回滚后主日志（`resources/llogs/main-*.log`，明文）里的 `V4.0.x init ... "engine_version"` 应显示你回滚到的版本号，且「startAcc error {"code":10013...}」不再出现。
- 保留备份目录，出问题随时 `cp -a` 回来。

## 7. 第四步：一键脚本 steam-acc.sh

本仓库 [scripts/steam-acc.sh](scripts/steam-acc.sh) 就是成品。它做的事：

1. 抢锁防止连点打架（`flock`）；
2. 雷神没在跑就在独立网络里拉起它（注意：`leigod.exe` 要用包装器的「直接起 Windows 程序」方式，不能用包装器的 `env` 形式）；
3. **等加速真的接管网络**（最多 180 秒）：判据只有两条——独立网络里出口 IP 变了，或出现了 `tun/utun/tap` 网卡。「商店能不能打开」刻意不作判据（按游戏加速时雷神未必放行商店域名，会把「隧道没建成」伪装成「能用」）；
4. 退出宿主网络里的 Steam（它在宿主网络永远不走加速器）；
5. 在独立网络里启动 Steam；
6. 交付验证：Steam 进程的 `/proc/<pid>/net/dev` 里必须出现隧道网卡，否则报错而不是假装成功；
7. Steam 会擅自把菜单启动项改回 `/usr/bin/steam`，脚本发现后自动修回。

安装到桌面图标：

```bash
chmod +x ~/bin/steam-acc.sh
# 把 steam 桌面项的 Exec 改为脚本（脚本自己也会持续修复这一行）
sed -i 's|^Exec=/usr/bin/steam|Exec='$HOME'/bin/steam-acc.sh|g' ~/.local/share/applications/steam.desktop
```

**使用流程**：点 Steam 图标 → 雷神窗口出现 → 在雷神里选 Steam 相关条目、点「加速」→ 剩下的全自动。脚本会等 3 分钟，足够你在窗口里点完。

## 8. 验收：用真实流量说话，别信 UI

UI 显示「加速中」+ 漂亮的 ping 数字，**不等于**隧道建立（本文曾连续 50 分钟 UI 正常但一条隧道都没有）。用包装器进独立网络实测：

```bash
W=shorin-proton-wrapper; P=~/.proton

"$W" -p "$P" env ip -o addr | grep -E 'utun|tun|tap'
#   3: utun233  inet 172.21.0.2/24 scope global utun233        ← 隧道网卡

"$W" -p "$P" env ip route | grep 'via 172.21.0'
#   1.0.0.0/8 via 172.21.0.1 dev utun233 proto static
#   2.0.0.0/7 via 172.21.0.1 dev utun233 proto static   （共 8 条，覆盖全部 IPv4）

# ns 内出口应变为加速节点 IP；宿主机出口应保持不变
"$W" -p "$P" env curl -s --noproxy '*' https://api.ip.sb/jsonip   # {"ip":"<加速节点IP>"}
curl -s --noproxy '*' https://api.ip.sb/jsonip                     # {"ip":"<本机出口IP>"}

# Steam 运行时的连接必须全部以 172.21.0.2 为本地地址
"$W" -p "$P" env ss -tnp state established | grep 172.21.0.2
#   172.21.0.2:xxxxx  <Steam服务器IP>:27025   ← Steam 服务器
```

## 9. 常见坑

- **UI「加速中」但 ns 里啥都没有**：模式三（进程接管型）尤其容易出现——UI 只反映「节点握手成功」，转发组件可能根本没加载。处理：点「停止加速」→ 重新点「加速」；多次无效就按第 6 节回滚引擎版本。
- **代理变量会废掉加速**：pasta 会把宿主机代理端口转发进 ns，若把 `http_proxy` 等带进去，Steam 会绕过雷神直连。脚本里六组代理变量全部剥掉，别删那段。
- **`127.0.0.1:10908` 不是 HTTP/SOCKS 代理**：雷神引擎在本机监听的私有端口，别想着拿 curl 当代理测——测不通，也不是验收判据。
- **别去破引擎日志**：`leishenSdk/log/` 下的 `Logic*`、`ping.log`、`pip*.log` 都是加密的；排障看 `resources/llogs/`（明文）即可。
- **`/dev/net/tun` 设备**：ns 里应有 `10:200` 的 tun 控制设备（包装器默认带）；缺了它引擎永远起不了隧道。
- **探测命名空间要正确**：必须在 `shorin-proton-wrapper -p ~/.proton env ...` 里跑探测命令；直接 `ip netns list` 之类看不到它。可用 `readlink /proc/<leishenSdk的pid>/ns/net` 与探测命令输出的 ns 号比对，确认看到的是同一个网络。

## 10. 安全与可逆性

- 全程无 root、无 sudo：独立网络、TUN、路由注入都发生在网络命名空间内部；
- 宿主机路由表零改动，其他设备/应用不受任何影响；
- 所有改动都可通过「恢复备份目录 + chmod 回普通权限」完全回滚；
- 本仓库不包含任何雷神二进制、账号、令牌、真实 IP——只有文档与你自己机器上的启动脚本。
