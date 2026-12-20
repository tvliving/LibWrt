#!/bin/bash
# Glowrt 通用定制：argon 主题 + LuCI + 中文 + quickstart 首页 + 128M+ 软件包
# 包格式统一为 IPK/opkg（不使用 APK）
#
# 用法（在 OpenWrt 源码根目录执行）：
#   bash devices/common/zero-common.sh prepare
#   bash devices/common/zero-common.sh config  .config
#   # make defconfig
#   bash devices/common/zero-common.sh force   .config
#   # make
#   bash devices/common/zero-common.sh verify  .config bin/targets/...
#
# 设计原则：
#   1. 所有 workflow 共用这一份脚本，避免“日志说有、镜像里没有”的假成功；
#   2. 小闪存机型只装基础 Web / 中文 / argon / 首页；ttyd / nginx / iStore 只对 >=128M 注入；
#   3. 强制中文用 uci-defaults 固定，不依赖 Kconfig 依赖链把语言包保留下来；
#   4. prepare 带标记，config 会在缺标记时自动补做，兼容旧 workflow 的调用顺序。

set -euo pipefail

CMD="${1:-}"
ARG2="${2:-.}"

# 兼容两种调用：
#   zero-common.sh config .config                 -> 源码根目录 = .，配置 = .config
#   zero-common.sh config <src-root> [.config]    -> 源码根目录 = <src-root>
case "$ARG2" in
  *.config|*/.config)
    TOP="."
    CFG="$ARG2"
    BIN="${3:-}"
    ;;
  *)
    TOP="$ARG2"
    CFG="${3:-.config}"
    BIN="${4:-}"
    ;;
esac

TOP="$(cd "$TOP" && pwd)"

# 调用方可能传入带源码根前缀的配置/产物路径(如 verify openwrt openwrt/.config bin/...)，
# 而下面会 cd 进 TOP，若不去重会变成 openwrt/openwrt/.config 导致「编译成功但校验假失败」。
# 统一在这里把以 "$TOP/" 开头的路径剥掉前缀，保持相对 TOP。
case "$CFG" in "$TOP"/*) CFG="${CFG#$TOP/}" ;; esac
case "$BIN" in "$TOP"/*) BIN="${BIN#$TOP/}" ;; esac

cd "$TOP"

COMMON_DIR="$TOP/devices/common"
PACKAGES_COMMON="$COMMON_DIR/packages-common.txt"
MARKER="$TOP/.zero-vendor/.prepared"

# ---- 载入通用界面 Profile（单一事实来源）----
# 若存在 ui-profile.conf，则以它为唯一参数来源；缺省值与当前已验证行为完全一致，
# 因此不了解 profile 的旧机型 / 旧 workflow 调用本脚本时行为保持不变（向后兼容）。
PROFILE_FILE="$COMMON_DIR/ui-profile.conf"
[ -f "$PROFILE_FILE" ] && . "$PROFILE_FILE"

# 所有变量给出与历史硬编码一致的默认值
BRAND="${BRAND:-Glowrt}"
PKG_FORMAT="${PKG_FORMAT:-ipk}"
# 管理后台（缺省 = 历史默认，未配置 profile 时不改动，保持向后兼容）
ADMIN_IP="${ADMIN_IP:-}"
ADMIN_USER="${ADMIN_USER:-root}"
ADMIN_PASS="${ADMIN_PASS:-}"
ADMIN_PASS_HASH="${ADMIN_PASS_HASH:-}"
# 后台 IP/密码/主机名改写开关；LibWrt 设为 0 保持原厂设置（不在六项需求内）
ADMIN_CHANGE="${ADMIN_CHANGE:-1}"
# WiFi 品牌 SSID 改写开关；LibWrt 设为 0（不在六项需求内）
WIFI_BRAND="${WIFI_BRAND:-1}"
THEME="${THEME:-argon}"
THEME_CONFIG="${THEME_CONFIG:-luci-app-argon-config}"
LOGIN_BG="${LOGIN_BG:-glowrt-login.png}"
LANG="${LANG:-zh_cn}"
LUCI_LANG_KCONFIG="${LUCI_LANG_KCONFIG:-CONFIG_LUCI_LANG_zh_Hans=y}"
HOMEPAGE="${HOMEPAGE:-quickstart}"
NETWORK_GUIDE="${NETWORK_GUIDE:-1}"
HOME_ISTORE_ENTRY="${HOME_ISTORE_ENTRY:-1}"
ISTORE="${ISTORE:-1}"
ISTORE_MIN_FLASH_MB="${ISTORE_MIN_FLASH_MB:-128}"
PKG_CORE="${PKG_CORE:-opkg luci luci-base luci-compat luci-mod-admin-full rpcd uhttpd uhttpd-mod-ubus}"
PKG_THEME="${PKG_THEME:-luci-theme-argon luci-app-argon-config luci-i18n-argon-config-zh-cn}"
PKG_LANG="${PKG_LANG:-luci-i18n-base-zh-cn luci-i18n-ttyd-zh-cn}"
PKG_HOME="${PKG_HOME:-quickstart luci-app-quickstart luci-lua-runtime}"
PKG_EXTRA="${PKG_EXTRA:-ca-certificates wget-ssl curl}"
VENDOR_KIDDEN9_URL="${VENDOR_KIDDEN9_URL:-https://github.com/kiddin9/op-packages.git}"
VENDOR_KIDDEN9_BRANCH="${VENDOR_KIDDEN9_BRANCH:-main}"
VENDOR_THEME_CONFIG_URL="${VENDOR_THEME_CONFIG_URL:-https://github.com/jerrykuku/luci-app-argon-config.git}"
VENDOR_THEME_CONFIG_BRANCH="${VENDOR_THEME_CONFIG_BRANCH:-master}"

log() { echo "[zero-common] $*"; }
die() { echo "::error::[zero-common] $*" >&2; exit 1; }

# ImmortalWrt/OpenWrt 的 make defconfig 会把 bool 关闭项规范化成
#   "# CONFIG_X is not set"（而不是 CONFIG_X=n），把 kmod/库规范化成 "=m"。
# 校验脚本必须同时识别这几种等价形式，否则会出现「编译成功但校验假失败」。
pkg_on() {
  grep -qE "^CONFIG_PACKAGE_${1}=[ym]$" "$CFG"
}
apk_off() {
  grep -qE '^CONFIG_USE_APK=n$' "$CFG" || grep -qE '^# CONFIG_USE_APK is not set$' "$CFG"
}

vendor_from() {
  local url="$1" branch="$2" cache="$3"
  shift 3
  local pkgs="$*"
  [ -n "$pkgs" ] || return 0
  if [ ! -d "$cache/.git" ]; then
    log "vendor 克隆 $url ($branch)"
    ok=0
    for i in 1 2 3; do
      rm -rf "$cache"
      if git clone -q --depth 1 --filter=blob:none --sparse -b "$branch" "$url" "$cache"; then ok=1; break; fi
      echo "::warning::[zero-common] vendor 克隆第 $i 次失败，重试"
      sleep 10
    done
    [ "$ok" -eq 1 ] || die "vendor 克隆 $url 连续失败"
  fi
  git -C "$cache" sparse-checkout set $pkgs >/dev/null 2>&1 || true
  for p in $pkgs; do
    local src=""
    if [ -d "$cache/$p" ]; then
      src="$cache/$p"
    elif [ -f "$cache/Makefile" ] && [ "$(basename "${url%.git}")" = "$p" ]; then
      # jerrykuku/luci-app-argon-config 这类仓库的包就在仓库根目录
      src="$cache"
    fi
    [ -n "$src" ] || continue
    rm -rf "package/feeds/istore/$p" "package/feeds/kiddin9/$p" \
           "package/feeds/luci/$p" "package/$p"
    mkdir -p package
    cp -a "$src" "package/$p"
  done
}

cmd_patch_quickstart() {
  log "修正 quickstart 首页与中文（HOMEPAGE=${HOMEPAGE}, NETWORK_GUIDE=${NETWORK_GUIDE}）"
  local ctrl="package/luci-app-quickstart/luasrc/controller/quickstart.lua"
  [ -f "$ctrl" ] || die "quickstart controller 缺失"
  # 语言代码：zh_cn -> zh-cn（Vue 前端用连字符）；auto 时保持英文不写死
  local vue_lang="${LANG/_/-}"
  [ "$LANG" = "auto" ] && vue_lang="en"
  GLOWRT_VUE_LANG="$vue_lang" GLOWRT_NETWORK_GUIDE="$NETWORK_GUIDE" python3 <<'PY'
import io, os, re
ctrl = 'package/luci-app-quickstart/luasrc/controller/quickstart.lua'
vue_lang = os.environ.get('GLOWRT_VUE_LANG', 'zh-cn')
net_guide = os.environ.get('GLOWRT_NETWORK_GUIDE', '1') == '1'
s = io.open(ctrl, encoding='utf-8', errors='replace').read()
s = s.replace('if luci.sys.call("pgrep quickstart >/dev/null") == 0 then', 'if true then', 1)
s = s.replace('luci.http.redirect(luci.dispatcher.build_url("admin", "status"))',
              'luci.template.render("quickstart/home")', 1)
s, n = re.subn(
    r'entry\(\{"admin", "quickstart"\}, template\("quickstart/home"\)[^\n]*?\)\.leaf = true',
    'entry({"admin", "quickstart"}, template("quickstart/home"), _("首页"), 1).leaf = true', s)
s = re.sub(r'i18n\.translate\(\s*["\']quickstart_vue_lang["\']\s*\)', '"%s"' % vue_lang, s)
if net_guide:
    s = s.replace('_("NetworkGuide")', '"网络向导"')
s = s.replace('_("NetworkPort")', '"网口配置"').replace('_("QuickStart")', '"快速启动"')
io.open(ctrl, 'w', encoding='utf-8', newline='\n').write(s)
if n == 0:
    print('::warning::[zero-common] quickstart controller entry 未匹配到，首页可能不生效')

for root, _, files in os.walk('package/luci-app-quickstart'):
    for fn in files:
        p = os.path.join(root, fn)
        if not (p.endswith('.htm') or p.endswith('.json')):
            continue
        try:
            t = io.open(p, encoding='utf-8', errors='replace').read()
        except Exception:
            continue
        old = t
        t = re.sub(r'i18n\.translate\(\s*["\']quickstart_vue_lang["\']\s*\)', '"%s"' % vue_lang, t)
        t = t.replace('"title": "QuickStart"', '"title": "快速启动"')
        if net_guide:
            t = t.replace('_("NetworkGuide")', '"网络向导"')
        t = t.replace('_("NetworkPort")', '"网口配置"')
        if t != old:
            io.open(p, 'w', encoding='utf-8', newline='\n').write(t)
PY
  grep -q 'template("quickstart/home"), _("首页"), 1' "$ctrl" \
    || die "quickstart 首页 entry 未生效"

  # 首页启动器加入 iStore 快捷入口
  local launcher
  launcher="$(find package -type f \( -path '*/quickstart/home-launcher.json' \
    -o -path '*/etc/quickstart/home-launcher.json' \) 2>/dev/null | head -n1 || true)"
  if [ -n "$launcher" ] && [ "$HOME_ISTORE_ENTRY" = "1" ] && [ "$ISTORE" = "1" ]; then
    python3 - "$launcher" <<'PY'
import json, sys
p = sys.argv[1]
try:
    with open(p, encoding='utf-8') as f:
        d = json.load(f)
except Exception as e:
    print('::warning::[zero-common] home-launcher.json 解析失败: %s' % e)
    sys.exit(0)
v = d.setdefault('value', {})
fav = v.setdefault('favorites', [])
links = v.setdefault('links', [])
lid = 'user-link:istore'
if lid not in fav:
    fav.insert(0, lid)
if not any(x.get('id') == lid for x in links):
    links.insert(0, {'id': lid, 'name': 'iStore 软件中心',
                     'url': 'http://localhost/cgi-bin/luci/admin/store',
                     'glyph': 'store'})
with open(p, 'w', encoding='utf-8', newline='\n') as f:
    json.dump(d, f, ensure_ascii=False, separators=(',', ':'))
PY
  fi
}

cmd_admin() {
  log "设置管理后台：IP=${ADMIN_IP:-未配置} 用户=${ADMIN_USER} 密码=${ADMIN_PASS:-未配置}"
  # 向后兼容：IP/密码未配置时各自跳过（下方有空值保护），主机名始终应用为 BRAND。

  # ---- 1) 强制 LAN 口管理地址 + 系统主机名：改写 config_generate ----
  # 该脚本在首启由 preinit/82_config_generate 调用生成 /etc/config/network。
  # 采用强制覆盖（把整行 lan) ipad=... 替换），无论 board.json 是否带 ipaddr 都锁定。
  local cg="$TOP/package/base-files/files/bin/config_generate"
  [ -f "$cg" ] && python3 - "$cg" "$ADMIN_IP" "$BRAND" <<'PY'
import io, re, sys
path, ip, brand = sys.argv[1], sys.argv[2], sys.argv[3]
s = io.open(path, encoding='utf-8', errors='replace').read()
# ---- 1) LAN 口管理地址 ----
if ip:
    old = 'lan) ipad=${ipaddr:-"192.168.1.1"} ;;'
    new = 'lan) ipad="%s" ;;' % ip
    if old in s:
        s = s.replace(old, new, 1)
    elif ('lan) ipad="%s" ;;' % ip) not in s:
        # 上游改了写法时，兜底：在 lan) 分支内强制赋值
        s, n = re.subn(r'(lan\) ipad=\$\{ipaddr:-[^}]*\})', 'lan) ipad="%s" /* Glowrt */' % ip, s, count=1)
        if n == 0:
            print('::warning::[zero-common] config_generate 未匹配 lan 默认 IP，后台地址可能未改')
    print('[zero-common] config_generate LAN IP -> %s' % ip)
# ---- 2) 系统主机名：OpenWrt/ImmortalWrt -> BRAND（状态页「主机名」）----
# 上游写法：set system.@system[-1].hostname='OpenWrt'（immortalwrt 为 'ImmortalWrt'）。
# 用通用正则覆盖两种默认值 + 已品牌化值，幂等。
s, n = re.subn(r"(set system\.@system\[-1\]\.hostname=')[^']*(')", r'\g<1>%s\g<2>' % brand, s)
# 防止 board.json 里若带 hostname 字段在首启又把默认值覆盖掉：把该覆盖语句改为写入 BRAND。
s = re.sub(r'(uci -q set "system\.@system\[-1\]\.hostname=)\$hostname(")',
           r'\g<1>%s\g<2>' % brand, s)
if n:
    print('[zero-common] config_generate hostname -> %s' % brand)
io.open(path, 'w', encoding='utf-8', newline='\n').write(s)
PY

  # ---- 2) 写 root 密码到 shadow（MD5-crypt hash）----
  # 空密码 root::: 会导致首次登录无密码；这里直接写 hash，离线镜像即为 root/root。
  local sh="$TOP/package/base-files/files/etc/shadow"
  [ -n "$ADMIN_PASS_HASH" ] && [ -n "$ADMIN_USER" ] && [ -f "$sh" ] \
    && python3 - "$sh" "$ADMIN_USER" "$ADMIN_PASS_HASH" <<'PY'
import io, re, sys
path, user, hashed = sys.argv[1], sys.argv[2], sys.argv[3]
s = io.open(path, encoding='utf-8', errors='replace').read()
# 保留原有字段结构（过期/锁定策略），只替换密码字段
pat = re.compile(r'^%s:[^:]*:' % re.escape(user), re.M)
if pat.search(s):
    s = pat.sub('%s:%s:' % (user, hashed), s, count=1)
else:
    s = s.rstrip('\n') + '\n%s:%s:0:99999:7:::\n' % (user, hashed)
io.open(path, 'w', encoding='utf-8', newline='\n').write(s)
print('[zero-common] shadow 已写入 %s 密码 hash' % user)
PY
}

cmd_uci_defaults() {
  log "写入默认主题/中文/quickstart uci-defaults"
  mkdir -p files/etc/uci-defaults
  # 主题显示名：argon -> Argon（首字母大写），供 luci.themes.<Name> 使用
  local theme_name
  theme_name="$(printf '%s' "$THEME" | sed 's/^./\U&/')"
  local lang_name="$LANG"
  local lang_label='简体中文 (Simplified Chinese)'
  [ "$LANG" = "auto" ] && lang_label='auto'
  cat > files/etc/uci-defaults/zzz-zero-defaults <<SH
#!/bin/sh
# ${BRAND} 通用首启：${THEME} 主题 + ${LANG} + ${HOMEPAGE} 首页
uci -q batch <<-EOT
	set luci.main.lang='${lang_name}'
	set luci.main.mediaurlbase='/luci-static/${THEME}'
	set luci.themes.${theme_name}='/luci-static/${THEME}'
	set luci.languages.${lang_name}='${lang_label}'
	commit luci
EOT
[ -x /etc/init.d/taskd ] && {
	/etc/init.d/taskd enable
	/etc/init.d/taskd start >/dev/null 2>&1 || true
}
[ -x /etc/init.d/quickstart ] && {
	/etc/init.d/quickstart enable
	/etc/init.d/quickstart start >/dev/null 2>&1 || true
}
exit 0
SH
  chmod 755 files/etc/uci-defaults/zzz-zero-defaults
  # 清掉旧 vantage 主题强制脚本，避免覆盖 argon
  rm -f files/etc/uci-defaults/99-luci-theme-vantage \
        files/etc/uci-defaults/99-default-theme \
        files/usr/share/luci/menu.d/zzz-kwrt-homepage.json
}

cmd_prepare() {
  [ -f "$MARKER" ] && { log "prepare 已执行，跳过"; return 0; }
  log "准备 argon / quickstart / iStore / nginx 依赖包"
  mkdir -p "$TOP/.zero-vendor"

  # kiddin9 提供 argon、quickstart、iStore、nginx；jerrykuku 提供 argon-config 兼容包
  # 包清单与源地址全部来自 ui-profile.conf（缺省值 = 历史硬编码）
  KIDDEN9_PKGS="luci-theme-argon luci-app-store luci-lib-taskd luci-lib-xterm taskd luci-app-quickstart quickstart luci-nginx luci-i18n-store-zh-cn"
  JERRY_PKGS="$THEME_CONFIG"

  vendor_from "$VENDOR_KIDDEN9_URL" "$VENDOR_KIDDEN9_BRANCH" \
    "$TOP/.zero-vendor/kiddin9-op-packages" $KIDDEN9_PKGS
  vendor_from "$VENDOR_THEME_CONFIG_URL" "$VENDOR_THEME_CONFIG_BRANCH" \
    "$TOP/.zero-vendor/luci-app-argon-config" $JERRY_PKGS

  for p in luci-theme-argon quickstart luci-app-quickstart luci-nginx \
           luci-app-store luci-app-argon-config taskd luci-lib-taskd; do
    [ -f "package/$p/Makefile" ] || die "$p vendor 失败"
  done

  # 品牌 UI：路由器登录图标 + Glowrt 文案 + iStore 提到主菜单
  if [ -f "$COMMON_DIR/ui-brand.sh" ]; then
    bash "$COMMON_DIR/ui-brand.sh" "$TOP"
  fi

  # 自定义 Argon 登录背景图：argon 的 ucode 会扫描 background/ 下的
  # jpg/png/webp 随机选一张做登录页背景。把仓库内置背景图放进去。
  local bg_src="$COMMON_DIR/background"
  local bg_dir="package/luci-theme-${THEME}/htdocs/luci-static/${THEME}/background"
  if [ -n "$LOGIN_BG" ] && [ -d "$bg_src" ]; then
    mkdir -p "$bg_dir"
    local f
    for f in "$bg_src"/*.png "$bg_src"/*.jpg "$bg_src"/*.jpeg \
             "$bg_src"/*.webp "$bg_src"/*.gif; do
      [ -f "$f" ] || continue
      cp -f "$f" "$bg_dir/"
    done
    log "已安装 $(find "$bg_dir" -maxdepth 1 -type f \( -name '*.png' -o -name '*.jpg' -o -name '*.webp' \) | wc -l) 张自定义登录背景图"
  fi

  # iStore 的 Makefile 带 @(x86_64||aarch64) 架构约束，defconfig 会静默丢包
  sed -i 's#@(x86_64||aarch64) ##' package/luci-app-store/Makefile
  grep -q '@(x86_64||aarch64)' package/luci-app-store/Makefile \
    && die "iStore 架构约束未去掉"

  # 0.18.0-r1-r53 这种双 -r 版本号在 APK/IPK 下都不合法，统一成 0.18.0
  sed -i 's/^\(PKG_VERSION:=\).*-r1$/\10.18.0/' package/luci-app-quickstart/Makefile
  grep -qE '^PKG_VERSION:=0\.18\.0$' package/luci-app-quickstart/Makefile \
    || die "luci-app-quickstart 版本号未修正"

  # quickstart 依赖 shadow-useradd，25.12 只有 shadow-utils 子包
  sed -i 's/+shadow-useradd //' package/quickstart/Makefile 2>/dev/null || true

  cmd_patch_quickstart

  # >=128M 机型注入 iStore / ttyd / nginx（按 DEVICE_PACKAGES，避免小闪存撑爆）
  # 包清单 / 容量门槛来自 ui-profile.conf；ISTORE=0 时完全跳过注入
  if [ "$ISTORE" = "1" ]; then
    local mks
    mks="$(find target/linux -type f -path '*/image/*.mk' 2>/dev/null | sort | tr '\n' ' ')"
    [ -n "$mks" ] || die "没有找到 target/linux/*/image/*.mk"
    GLOWRT_128M_PACKAGES="$PKG_128M" GLOWRT_128M_MIN_MB="$ISTORE_MIN_FLASH_MB" \
      python3 devices/common/inject-extra-128m.py $mks
  else
    log "ui-profile.conf: ISTORE=0，跳过 128M 软件包注入"
  fi

  cmd_uci_defaults
  if [ "$ADMIN_CHANGE" = "1" ]; then
    cmd_admin
  else
    log "ADMIN_CHANGE=0，跳过后台 IP/密码/主机名改写（保持原厂）"
  fi
  mkdir -p "$(dirname "$MARKER")"
  : > "$MARKER"
  log "prepare 完成"
}

cmd_prebuild_lmo_tools() {
  # 独立中文包由 luci.mk 生成，po2lmo/jsmin 必须可用
  [ -x staging_dir/host/bin/po2lmo ] && return 0
  local lbsrc=""
  local d
  for d in feeds/kiddin9/luci-base/src feeds/luci/modules/luci-base/src; do
    [ -f "$d/Makefile" ] && [ -f "$d/po2lmo.c" ] && { lbsrc="$d"; break; }
  done
  [ -n "$lbsrc" ] || return 0
  log "预编译 po2lmo / jsmin: $lbsrc"
  make -C "$lbsrc" clean po2lmo jsmin >/dev/null 2>&1 || true
  if [ -f "$lbsrc/po2lmo" ] && [ -f "$lbsrc/jsmin" ]; then
    mkdir -p staging_dir/host/bin
    cp -f "$lbsrc/po2lmo" "$lbsrc/jsmin" staging_dir/host/bin/
    chmod +x staging_dir/host/bin/po2lmo staging_dir/host/bin/jsmin
  fi
}

cmd_config() {
  [ -f "$MARKER" ] || cmd_prepare
  log "写入通用软件包配置到 $CFG"
  mkdir -p "$(dirname "$CFG")"
  touch "$CFG"
  # 统一收口：profile 声明的包（去重由 grep 保证，不重复写）
  local pkg
  for pkg in $PKG_CORE $PKG_THEME $PKG_LANG $PKG_HOME $PKG_EXTRA; do
    grep -qE "^CONFIG_PACKAGE_${pkg}=[ym]$" "$CFG" || echo "CONFIG_PACKAGE_${pkg}=y" >> "$CFG"
  done
  # 兼容旧机型：仍读取 packages-common.txt（含 '-' 排除项）
  if [ -f "$PACKAGES_COMMON" ]; then
    while IFS= read -r pkg || [ -n "$pkg" ]; do
      pkg="$(printf '%s' "$pkg" | tr -d '\r' | sed 's/[[:space:]]*$//')"
      case "$pkg" in ''|'#'*) continue ;; esac
      case "$pkg" in -*)
        grep -qxF "${pkg}=y" "$CFG" || echo "${pkg}=y" >> "$CFG"
        continue
        ;;
      esac
      grep -qE "^CONFIG_PACKAGE_${pkg}=[ym]$" "$CFG" || echo "CONFIG_PACKAGE_${pkg}=y" >> "$CFG"
    done < "$PACKAGES_COMMON"
  fi
  # 界面语言开关来自 profile
  grep -qE "^${LUCI_LANG_KCONFIG}$" "$CFG" || echo "$LUCI_LANG_KCONFIG" >> "$CFG"
  # 统一包格式：ipk（默认）关闭 APK 并确保 opkg；apk 模式则相反
  if [ "$PKG_FORMAT" = "apk" ]; then
    sed -i -e 's/^# CONFIG_USE_APK is not set$/CONFIG_USE_APK=y/' -e 's/^CONFIG_USE_APK=n$/CONFIG_USE_APK=y/' "$CFG"
    grep -qE '^CONFIG_USE_APK=y$' "$CFG" || echo 'CONFIG_USE_APK=y' >> "$CFG"
  else
    sed -i -E 's/^(CONFIG_USE_APK=[yn]|# CONFIG_USE_APK is not set)$/# CONFIG_USE_APK is not set/' "$CFG"
    grep -qE '^# CONFIG_USE_APK is not set$' "$CFG" || echo '# CONFIG_USE_APK is not set' >> "$CFG"
    grep -qE '^CONFIG_PACKAGE_opkg=y$' "$CFG" || echo 'CONFIG_PACKAGE_opkg=y' >> "$CFG"
  fi
  # 全量中文包候选，Kconfig 会只保留已选应用的语言包
  if [ -f tmp/.config-package.in ]; then
    awk '/^[[:space:]]*config PACKAGE_luci-i18n-.+-zh-cn$/{print "CONFIG_"$2"=y"}' \
      tmp/.config-package.in >> "$CFG"
  fi
  cmd_prebuild_lmo_tools
}

force_on() {
  local p="$1" k="CONFIG_PACKAGE_$1"
  grep -qE "^${k}=y$" "$CFG" && return 0
  if [ -f tmp/.config-package.in ] \
     && ! grep -qE "^[[:space:]]*config ${k}$" tmp/.config-package.in 2>/dev/null; then
    return 0
  fi
  sed -i "s|^# ${k} is not set$|${k}=y|" "$CFG"
  grep -qE "^${k}=y$" "$CFG" || echo "${k}=y" >> "$CFG"
}

cmd_force() {
  log "defconfig 后强制写回核心包（按 ui-profile.conf）"
  local p
  # 核心 Web + 主题 + 首页 + 语言 全部来自 profile 清单
  for p in $PKG_CORE $PKG_THEME $PKG_HOME $PKG_LANG; do
    force_on "$p"
  done
  force_on "$THEME_CONFIG"
  # 包格式：ipk 确保 opkg 在、APK 关；apk 模式反之
  if [ "$PKG_FORMAT" = "apk" ]; then
    sed -i -e 's/^# CONFIG_USE_APK is not set$/CONFIG_USE_APK=y/' -e 's/^CONFIG_USE_APK=n$/CONFIG_USE_APK=y/' "$CFG"
    grep -qE '^CONFIG_USE_APK=y$' "$CFG" || echo 'CONFIG_USE_APK=y' >> "$CFG"
  else
    sed -i -E 's/^(CONFIG_USE_APK=[yn]|# CONFIG_USE_APK is not set)$/# CONFIG_USE_APK is not set/' "$CFG"
    grep -qE '^# CONFIG_USE_APK is not set$' "$CFG" || echo '# CONFIG_USE_APK is not set' >> "$CFG"
    force_on opkg
  fi
  grep -qE "^${LUCI_LANG_KCONFIG}$" "$CFG" || echo "$LUCI_LANG_KCONFIG" >> "$CFG"
  cmd_uci_defaults
}

# mtk798x（mediatek filogic / mt798x）WiFi 必选包：配置层强制校验，杜绝「编译绿但没无线」
check_mtk798x_wifi() {
  local target_mtk=0 p
  grep -qE '^CONFIG_TARGET_mediatek_filogic=y$' "$CFG" && target_mtk=1
  grep -qE '^CONFIG_TARGET_mediatek_mt798x=y$' "$CFG" && target_mtk=1
  [ "$target_mtk" -eq 1 ] || return 0
  # 闭源 mt_wifi 栈（S20 这类）与开源 mt76 栈二选一，满足其一即可
  if pkg_on kmod-mt_wifi || pkg_on luci-app-mtwifi-cfg; then
    log "mtk798x WiFi：使用闭源 mt_wifi 栈"
    for p in wifi-scripts wireless-regdb; do
      pkg_on "$p" \
        || { echo "::error::[zero-common] mtk798x 闭源 WiFi 缺 ${p}"; missing=1; }
    done
    return 0
  fi
  # 驱动/固件/脚本可以是 =m（内核模块），只要选中即可，不要求 =y
  for p in kmod-mt7915e wifi-scripts wireless-regdb; do
    pkg_on "$p" \
      || { echo "::error::[zero-common] mtk798x WiFi 必需包 ${p} 未进 .config，刷机后无无线"; missing=1; }
  done
  # iwinfo 只影响 LuCI 状态页的无线信息展示，新版常由 luci 依赖带入而不显式出现在 .config；
  # 驱动与 wpad 均已就位，缺它不影响无线启用，故降级为 warning，避免误判整机构建失败。
  pkg_on iwinfo || echo "::warning::[zero-common] iwinfo 未选中（无线功能不受影响）"
  grep -qE '^CONFIG_PACKAGE_(wpad-basic-mbedtls|wpad-openssl|wpad-wolfssl|hostapd)=[ym]$' "$CFG" \
    || { echo "::error::[zero-common] mtk798x 缺 wpad/hostapd，WiFi 无法启用"; missing=1; }
  log "mtk798x WiFi：开源 mt76 栈校验通过"
}

cmd_verify() {
  log "校验配置与产物（按 ui-profile.conf）"
  local missing=0 p
  for p in $PKG_CORE $PKG_THEME $PKG_HOME; do
    grep -qE "^CONFIG_PACKAGE_${p}=y$" "$CFG" || { echo "::error::[zero-common] ${p} 未进 .config"; missing=1; }
  done
  grep -qE "^${LUCI_LANG_KCONFIG}$" "$CFG" || { echo "::error::[zero-common] 中文开关未生效"; missing=1; }
  # IPK 强校验：APK 必须关、opkg 必须在（apk 模式反之）
  if [ "$PKG_FORMAT" = "apk" ]; then
    grep -qE '^CONFIG_USE_APK=y$' "$CFG" || { echo "::error::[zero-common] CONFIG_USE_APK 未开启"; missing=1; }
  else
    apk_off || { echo "::error::[zero-common] CONFIG_USE_APK 未关闭（仍在用 APK）"; missing=1; }
    grep -qE '^CONFIG_PACKAGE_opkg=y$' "$CFG" || { echo "::error::[zero-common] opkg 未选中，不会有 ipk 包"; missing=1; }
  fi
  [ -f files/etc/uci-defaults/zzz-zero-defaults ] || { echo "::error::[zero-common] zzz-zero-defaults 缺失"; missing=1; }
  grep -q "luci-static/${THEME}" files/etc/uci-defaults/zzz-zero-defaults || { echo "::error::[zero-common] 默认主题不是 ${THEME}"; missing=1; }
  grep -q 'luci.main.lang' files/etc/uci-defaults/zzz-zero-defaults || { echo "::error::[zero-common] 强制语言缺失"; missing=1; }
  # WiFi 品牌 SSID 校验：mac80211.uc 已注入按 band 的品牌 SSID
  if [ "$WIFI_BRAND" = "1" ] \
     && [ -f "$TOP/package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc" ]; then
    grep -q 'glowrt_ssid' "$TOP/package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc" \
      || { echo "::error::[zero-common] WiFi 品牌 SSID 未注入 mac80211.uc"; missing=1; }
  fi
  # 管理后台校验：LAN IP + 主机名 + root 密码 hash
  if [ -n "$ADMIN_IP" ]; then
    grep -q "lan) ipad=\"${ADMIN_IP}\"" "$TOP/package/base-files/files/bin/config_generate" \
      || { echo "::error::[zero-common] 后台地址未生效（config_generate 非 ${ADMIN_IP}）"; missing=1; }
  fi
  if [ "$ADMIN_CHANGE" = "1" ]; then
    grep -q "hostname='${BRAND}'" "$TOP/package/base-files/files/bin/config_generate" \
      || { echo "::error::[zero-common] 主机名未生效（config_generate 非 ${BRAND}）"; missing=1; }
  fi
  if [ -n "$ADMIN_PASS_HASH" ]; then
    grep -q "^${ADMIN_USER}:${ADMIN_PASS_HASH}:" "$TOP/package/base-files/files/etc/shadow" \
      || { echo "::error::[zero-common] ${ADMIN_USER} 密码未生效（shadow 未写入 hash）"; missing=1; }
  fi
  # 自定义登录背景（若仓库提供了背景图，应已随 prepare 安装）
  if [ -n "$LOGIN_BG" ] && [ -d "$COMMON_DIR/background" ] \
     && ls "$COMMON_DIR/background"/*.png "$COMMON_DIR/background"/*.jpg >/dev/null 2>&1; then
    [ -f "package/luci-theme-${THEME}/htdocs/luci-static/${THEME}/background/${LOGIN_BG}" ] \
      || { echo "::warning::[zero-common] 自定义登录背景 ${LOGIN_BG} 未安装到 ${THEME} background 目录"; }
  fi
  check_mtk798x_wifi
  if [ -n "$BIN" ] && [ -d "$BIN" ]; then
    local mans mp
    mans="$(find "$BIN" -maxdepth 1 -type f -name '*.manifest' 2>/dev/null | tr '\n' ' ')"
    if [ -n "$mans" ]; then
      for mp in luci-theme-${THEME} luci-app-quickstart quickstart; do
        grep -qs "^${mp} " $mans || { echo "::error::[zero-common] manifest 里没有 ${mp}"; missing=1; }
      done
      grep -qs '^luci-compat ' $mans || echo "::warning::[zero-common] manifest 里未见 luci-compat（架构/依赖原因）"
      if [ "$PKG_FORMAT" = "ipk" ]; then
        grep -qs '^opkg ' $mans || { echo "::error::[zero-common] manifest 里没有 opkg（包格式不是 ipk）"; missing=1; }
        if grep -qs '^apk-mbedtls ' $mans; then
          echo "::error::[zero-common] manifest 里仍有 apk-mbedtls，包格式未切成 ipk"; missing=1
        fi
      fi
    fi
  fi
  [ "$missing" -eq 0 ] || die "校验失败"
  log "校验通过：${THEME} + LuCI + ${LANG} + ${HOMEPAGE} + ${PKG_FORMAT^^} 已落地"
}

case "$CMD" in
  prepare) cmd_prepare ;;
  config)  cmd_config ;;
  force)   cmd_force ;;
  verify)  cmd_verify ;;
  *) echo "用法: $0 {prepare|config|force|verify} [源码根目录] [.config] [bin目录]" >&2; exit 2 ;;
esac
