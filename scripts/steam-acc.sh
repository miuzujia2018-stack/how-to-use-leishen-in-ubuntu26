#!/usr/bin/env bash
# 雷神加速 Steam：把 Steam 放进 ~/.proton 的独立网络里跑。
# 重启后点桌面图标或执行本脚本都可以，可重复执行。
set -uo pipefail

PREFIX="$HOME/.proton"
LEIGOD="$PREFIX/pfx/drive_c/Program Files (x86)/LeiGod_Acc/leigod.exe"
WRAPPER="$(command -v shorin-proton-wrapper)"
WAIT_ACCEL=180          # 等你在雷神里点加速的秒数

# pasta 会把宿主机上的本地代理端口转发进 netns，代理变量一旦带进去
# Steam 的商店页面就会绕过雷神，所以六组变量全部剥掉。
noproxy=(
  -u http_proxy -u https_proxy -u all_proxy
  -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY
  -u no_proxy -u NO_PROXY
)

notify() { command -v notify-send >/dev/null 2>&1 && notify-send -t 8000 'Steam 加速器' "$1"; }
die() { printf '%s\n' "$*" >&2; notify "$*"; exit 1; }

# 图标被连点两次会互相打架，抢不到锁就直接放弃
exec 9>/tmp/steam-acc.lock
flock -n 9 || { notify '已经在运行了，等它跑完。'; exit 0; }

[[ -x "$WRAPPER" ]] || die '找不到 shorin-proton-wrapper'
[[ -x "$LEIGOD" ]] || die "找不到雷神：$LEIGOD"
grep -qx 'netns=1' "$PREFIX/.shorin-proton-wrapper.conf" 2>/dev/null \
  || die "前置环境没开独立网络，先执行：$WRAPPER --netns on -p $PREFIX"

# 1) 在独立网络里起雷神
if pgrep -f 'leigod\.exe' >/dev/null 2>&1; then
  printf '· 雷神已在运行\n'
else
# wrapper 的 `env <命令>` 形式是给 Linux 程序用的；leigod.exe 走这条路会被
# bash 当脚本硬解析（"not found"），必须让 wrapper 直接用 Proton 起它。
  printf '→ 在独立网络里启动雷神…\n'
  # 9>&- 必须加：否则后台子进程继承锁 fd，雷神不退出就永远占着锁
  setsid env "${noproxy[@]}" "$WRAPPER" -p "$PREFIX" "$LEIGOD" 9>&- >/dev/null 2>&1 &
  notify '雷神正在启动，请在窗口里选 Steam 商店/社区、模式三节点，点加速。'
fi

# 2) 判定加速真的接管了网络。雷神按游戏加速时未必放行商店域名，
#    商店能不能直连不作判据：那只会把「隧道没建成」伪装成「已经能用了」。
run_in_ns() { "$WRAPPER" -p "$PREFIX" env "${noproxy[@]}" "$@"; }
egress_of() {
  run_in_ns curl -sS --noproxy '*' -m 10 https://api.ip.sb/jsonip 2>/dev/null \
    | sed -e 's/.*"ip":"//' -e 's/".*//'
}
store_open() {
  run_in_ns curl -fsS --noproxy '*' -m 15 -o /dev/null https://store.steampowered.com 2>/dev/null
}
# pasta 在 ns 里克隆宿主网卡名（wlp0s20f3），所以只有真隧道才会出现 tun/utun/tap。
tunnel_in_ns() {
  run_in_ns sh -c 'ip -o link 2>/dev/null' 2>/dev/null \
    | grep -Eo '(utun|tun|tap)[0-9]+' | head -1
}

HOST_EGRESS="$(curl -sS --noproxy '*' -m 10 https://api.ip.sb/jsonip 2>/dev/null \
  | sed -e 's/.*"ip":"//' -e 's/".*//')"
NS_EGRESS=''

accel_ready() {
  NS_EGRESS="$(egress_of)"
  [[ -n "$NS_EGRESS" && "$NS_EGRESS" != "$HOST_EGRESS" ]] && return 0
  [[ -n "$(tunnel_in_ns)" ]]
}

if ! accel_ready; then
  printf '!! 等你在雷神里点加速（最多 %s 秒）…\n' "$WAIT_ACCEL"
  for ((i = 0; i < WAIT_ACCEL / 5; i++)); do
    sleep 5
    accel_ready && break
  done
  accel_ready || die '加速还没接管网络（出口 IP 没变、ns 里也没有隧道网卡），Steam 先不起。雷神的隧道要靠 TUN 设备，TUNSETIFF 被拒时就永远等不到。'
fi

printf '· 加速已生效：本机 %s → 隧道 %s' "$HOST_EGRESS" "$NS_EGRESS"
store_open && printf '（商店可直连）' || printf '（商店未放行，只加速了所选对象）'
printf '\n'

# 3) 宿主网络里的 Steam 永远不走加速器，必须退掉
host_ns="$(readlink /proc/self/ns/net)"
steam_in_ns=0
for p in $(pgrep -f 'steamrt64/stea[m]'); do
  ns="$(readlink "/proc/$p/ns/net" 2>/dev/null)" || continue
  if [[ "$ns" == "$host_ns" ]]; then
    printf '→ 关闭普通网络里的 Steam…\n'
    timeout 30 steam -shutdown 2>/dev/null
    for ((i = 0; i < 30; i++)); do
      pgrep -f 'steamrt64/stea[m]' >/dev/null 2>&1 || break
      sleep 1
    done
    break
  else
    steam_in_ns=1
  fi
done

# 4) Steam 进独立网络；带 steam:// 链接时（图标右键「商店」之类）一并转进去
if [[ $steam_in_ns -eq 1 ]]; then
  printf '· Steam 已在独立网络里\n'
  if (($#)); then
    run_in_ns steam "$@"
    exit 0
  fi
else
  printf '→ 在独立网络里启动 Steam…\n'
  setsid "$WRAPPER" -p "$PREFIX" env "${noproxy[@]}" steam "$@" 9>&- >/tmp/steam-netns.log 2>&1 &
  sleep 25
fi

# 5) 交付验证：Steam 的包确实从雷神的虚拟网卡走
acc_dev=''
for p in $(pgrep -f 'steamrt64/stea[m]'); do
  dev="$(awk 'NR > 2 {print $1}' "/proc/$p/net/dev" 2>/dev/null \
        | grep -Eom1 '(utun|tun|tap)[0-9]+')"
  [[ -n "$dev" ]] && { acc_dev="$dev"; printf '✔ Steam (pid %s) 在接管网卡 %s 的网络里\n' "$p" "$dev"; break; }
done
if [[ -n "$acc_dev" ]]; then
  notify 'Steam 已在加速网络里，商店可以直接打开了。'
else
  die 'Steam 起来了但 ns 里没有任何隧道网卡，加速实际没接管。别用商店，先查雷神引擎。'
fi

# Steam 会重写自己在菜单里的启动项，被改回 /usr/bin/steam 就修回来
icon="$HOME/.local/share/applications/steam.desktop"
if grep -q '^Exec=/usr/bin/steam' "$icon" 2>/dev/null; then
  sed -i 's|^Exec=/usr/bin/steam|Exec='"$HOME"'/bin/steam-acc.sh|g' "$icon"
  printf '· 菜单启动项被 Steam 改回去了，已修回脚本\n'
fi
