#!/bin/bash
# ================================================================
# diy-part2.sh —— 默认值定制
#   1) 时区 CST-8 / Asia/Shanghai（含升级保留配置的 uci-defaults）
#   1a) 主机名 = 机型名（去掉 4GE / 2P5G / CU / CT 后缀）
#   2) 固件版本只追加构建时间
#   4) LuCI 默认语言 zh_cn（翻译包只注册语言选项，不会自动切换）
#   5) WiFi 首次开机默认关闭（WIFI_FIRST_BOOT=off，fork 默认；=on 恢复上游启用行为，2bis 段）
#
# 注：面板 LED（PON/WiFi/USB/FXS）、机身按钮（reset/rfkill/lights_toggle/WPS）
#     均由上游 DTS + base-files（rc.button、rc.wps）+ rtl9617c-pon-control 的
#     pon-leds.uc 管理，本仓库不再覆盖。
#
# 运行目录：上游源码根目录；时机：.config 已写入、make defconfig 之前。
# 写入 .config 的 CONFIG_PACKAGE_* 会由随后的 defconfig 展开。
# ================================================================

set -euo pipefail

FW_BUILD_TIME="${FW_BUILD_TIME:-}"
FW_DESC_SUFFIX="${FW_DESC_SUFFIX:-}"

echo "=========================================="
echo "默认值定制 (diy-part2.sh)"
echo "=========================================="

# 1. 首次开机生成的 /etc/config/system
CFG="package/base-files/files/bin/config_generate"
if [ -f "$CFG" ]; then
  sed -i -E "s/(set system\.@system\[-1\]\.timezone=).*/\1'CST-8'/" "$CFG"
  sed -i -E "s/(set system\.@system\[-1\]\.zonename=).*/\1'Asia\/Shanghai'/" "$CFG"
  echo "✅ config_generate 默认时区 -> CST-8 / Asia/Shanghai"
else
  echo "::warning::未找到 $CFG，跳过"
fi

# 1a. 主机名 = 机型名：去掉网口与形态后缀（4GE / 2P5G / CU / CT）。
#     youhua_pt1570_h10_cu_2p5g -> PT1570-H10
#     youhua_pt1570_r10_4ge     -> PT1570-R10
#     youhua_pt1500_h01_2p5g    -> PT1500-H01
#     tianyi_tyfza1_4ge         -> TYFZA1
#     tianyi_tyfza1_2p5g_asic   -> TYFZA1
profile_hostname() {
  printf '%s' "${1:-}" \
    | tr '[:lower:]' '[:upper:]' \
    | sed -E 's/^(TIANYI|YOUHUA)_//; s/_(4GE|2P5G|CU|CT|ASIC)//g; s/_/-/g'
}

HOSTNAME_MODEL="$(profile_hostname "${PROFILE:-}")"
if [ -n "$HOSTNAME_MODEL" ] && [ -f "$CFG" ]; then
  # config_generate 首次开机生成 /etc/config/system 时写死 hostname，
  # 从源头改掉，避免首次开机仍是 OpenWrt / ImmortalWrt。
  sed -i -E "s/(set system\.@system\[-1\]\.hostname=).*/\1'${HOSTNAME_MODEL}'/" "$CFG"
  echo "✅ 默认主机名 -> $HOSTNAME_MODEL (profile=${PROFILE:-})"
else
  echo "::warning::无法确定主机名（PROFILE='${PROFILE:-}'），跳过"
fi

mkdir -p files/etc/uci-defaults
cat > files/etc/uci-defaults/99-timezone-cn <<'EOF'
#!/bin/sh
uci -q batch <<'UCI'
set system.@system[0].zonename='Asia/Shanghai'
set system.@system[0].timezone='CST-8'
commit system
UCI
exit 0
EOF
chmod +x files/etc/uci-defaults/99-timezone-cn
echo "✅ uci-defaults 时区脚本已写入"

# 1a2. 保留配置升级（sysupgrade -c）时 /etc/config/system 已存在，
#      config_generate 不会再跑，主机名会沿用旧值。这里仅当仍是默认值时改成机型名，
#      不覆盖用户手动改过的主机名。
if [ -n "$HOSTNAME_MODEL" ]; then
  cat > files/etc/uci-defaults/96-hostname-model <<EOF
#!/bin/sh
cur="\$(uci -q get system.@system[0].hostname)"
case "\$cur" in
  ''|OpenWrt|ImmortalWrt)
    uci -q set system.@system[0].hostname='${HOSTNAME_MODEL}'
    uci -q commit system
    ;;
esac
exit 0
EOF
  chmod +x files/etc/uci-defaults/96-hostname-model
  echo "✅ uci-defaults 主机名兜底 -> $HOSTNAME_MODEL"
fi

# 1b. LuCI 默认语言：翻译包安装后只在语言下拉框注册 zh_cn，不会自动切换。
#     仅在未设置或 auto 时写入 zh_cn，不覆盖用户已手动选好的语言。
cat > files/etc/uci-defaults/98-luci-lang-cn <<'EOF'
#!/bin/sh
lang="$(uci -q get luci.main.lang)"
case "$lang" in
  ''|auto)
    uci -q set luci.main.lang='zh_cn'
    uci -q commit luci
    ;;
esac
exit 0
EOF
chmod +x files/etc/uci-defaults/98-luci-lang-cn
echo "✅ uci-defaults LuCI 默认语言 -> zh_cn"

# 1c. 默认主题兜底：优先 Argon；若源码树/feeds 没有 Argon（lyq1996 上游已删
#     kenzok8 feed），diy-part1.sh 会拉入 Fluent，这里就把 Fluent 设为默认。
#     fluent-config 设置页内置在 luci-theme-fluent 主包内，无需单独包。
#     处理三种情况（不覆盖用户手动选过的有效主题）：
#       - 首次开机 mediaurlbase 为空 / bootstrap -> 设为默认主题
#       - 保留配置升级后旧主题（如旧版固件的 Argon）已不在固件中 -> 回退默认主题
#       - 清理 /etc/config/luci 中指向已卸载主题的 luci.themes.* 残留条目
if find feeds package -maxdepth 6 -type d -name "luci-theme-argon" 2>/dev/null | grep -q .; then
  DEF_THEME_NAME='Argon'
  DEF_THEME_BASE='/luci-static/argon'
else
  DEF_THEME_NAME='Fluent'
  DEF_THEME_BASE='/luci-static/fluent'
fi
cat > files/etc/uci-defaults/97-luci-theme-default <<'EOF'
#!/bin/sh
# 默认主题兜底 / 失效主题回退（由 diy-part2.sh 按固件实际主题生成）
cur="$(uci -q get luci.main.mediaurlbase 2>/dev/null || true)"
changed=0
need_default=0
case "$cur" in
  ''|'/luci-static/bootstrap'|'/luci-static/bootstrap-dark')
    need_default=1 ;;
  /luci-static/*)
    d="${cur#/luci-static/}"
    [ -d "/www/luci-static/${d%%/*}" ] || need_default=1 ;;
  *)
    need_default=1 ;;
esac

# 清理已卸载主题的残留注册项（保留配置升级后仍会留在 /etc/config/luci）
for name in $(uci -q show luci.themes 2>/dev/null | sed -n 's/^luci\.themes\.\([^=]*\)=.*/\1/p'); do
  base="$(uci -q get "luci.themes.$name" 2>/dev/null || true)"
  case "$base" in
    /luci-static/*)
      d="${base#/luci-static/}"
      if [ ! -d "/www/luci-static/${d%%/*}" ]; then
        uci -q delete "luci.themes.$name"
        changed=1
      fi ;;
  esac
done

if [ "$need_default" = 1 ]; then
  uci -q set luci.themes.__DEF_THEME_NAME__=__DEF_THEME_BASE__
  uci -q set luci.main.mediaurlbase=__DEF_THEME_BASE__
  changed=1
fi
[ "$changed" = 1 ] && uci -q commit luci
exit 0
EOF
sed -i "s|__DEF_THEME_NAME__|${DEF_THEME_NAME}|g; s|__DEF_THEME_BASE__|${DEF_THEME_BASE}|g" files/etc/uci-defaults/97-luci-theme-default
chmod +x files/etc/uci-defaults/97-luci-theme-default
echo "✅ uci-defaults 默认主题兜底 -> $DEF_THEME_NAME ($DEF_THEME_BASE)"

# 时区数据库（时区脚本与 LuCI 需要）
if [ -f .config ]; then
  pkg=zoneinfo-asia
  sed -i "/^CONFIG_PACKAGE_${pkg}=/d; /^# CONFIG_PACKAGE_${pkg} is not set/d" .config
  echo "CONFIG_PACKAGE_${pkg}=y" >> .config
  echo "✅ $pkg 已加入 .config"
fi

# 2bis. WiFi 首次开机默认启用。
#   上游 ucode detect 脚本 mac80211.uc 生成 /etc/config/wireless：
#   - lyq1996/rtl9617c-openwrt (refactor)：disabled='${defaults ? 0 : 1}'，
#     本仓库 board.d/04_wireless 只设国家码 CN、无默认 SSID，defaults 为空
#     -> disabled=1，首次开机 WiFi 不启动。
#   - crysister/rtl9617c-immortalwrt (master)：已是 disabled='0'（无需改）。
#   编译期统一改成 '0'：全新配置首次开机即带出启用的 AP，跟源码无关。
DETECT_UC="package/network/config/wifi-scripts/files/lib/wifi/mac80211.uc"
# lonelylose fork: WIFI_FIRST_BOOT=off（默认）时反过来把首次开机 WiFi 关掉。
#   上游默认 SSID "ImmortalWrt" 且 encryption=none，本机当主路由用，
#   首次开机不能带出一个桥到 LAN 的开放热点；需要时登录后再配 SSID/密码并启用。
WIFI_FIRST_BOOT="${WIFI_FIRST_BOOT:-off}"
if [ -f "$DETECT_UC" ]; then
  if [ "$WIFI_FIRST_BOOT" = off ]; then
    sed -i "s/disabled='\${defaults ? 0 : 1}'/disabled='1'/; s/\(set \${si}\.disabled=\)'0'/\1'1'/" "$DETECT_UC"
    if grep -qF "disabled='0'" "$DETECT_UC"; then
      echo "::error::$DETECT_UC 仍含 disabled='0'，WiFi 默认关闭补丁未生效" >&2
      exit 1
    fi
    echo "✅ WiFi 首次开机默认关闭：$DETECT_UC disabled -> 1"
  elif grep -qF "disabled='\${defaults ? 0 : 1}'" "$DETECT_UC"; then
    sed -i "s/disabled='\${defaults ? 0 : 1}'/disabled='0'/" "$DETECT_UC"
    echo "✅ WiFi 首次开机启用：$DETECT_UC disabled -> 0"
  else
    echo "✅ WiFi 首次开机启用：$DETECT_UC 已是 disabled=0，无需修改"
  fi
else
  echo "::warning::未找到 $DETECT_UC，跳过编译期 WiFi 默认值补丁"
fi

# 3. 固件版本信息：只追加构建时间（不带作者）
[ -z "$FW_BUILD_TIME" ] && FW_BUILD_TIME="$(TZ="${TZ:-Asia/Shanghai}" date '+%m-%d')"
VER_CODE="$(sed -n 's/^CONFIG_VERSION_CODE="\(.*\)"$/\1/p' .config 2>/dev/null || true)"
if [ -n "$VER_CODE" ]; then
  DESC_BODY='%D %V %C'
else
  DESC_BODY='%D %V'
fi
[ -z "$FW_DESC_SUFFIX" ] && FW_DESC_SUFFIX="· ${FW_BUILD_TIME}"

FW_DESC_LINE="DISTRIB_DESCRIPTION='${DESC_BODY} ${FW_DESC_SUFFIX}'"
OSREL_LINE="OPENWRT_RELEASE=\"${DESC_BODY} ${FW_DESC_SUFFIX}\""
export FW_DESC_LINE OSREL_LINE

RELEASE_TPL="package/base-files/files/etc/openwrt_release"
OSREL_TPL="package/base-files/files/usr/lib/os-release"
# 用环境变量传文本：作者名带 / | # & 也不会破坏语法（sed 会炸）。
# 优先 perl（GitHub runner 自带），本地无 perl 时用 python3 兜底。
replace_line() {
  local file="$1" pattern="$2" value="$3"
  if command -v perl >/dev/null 2>&1; then
    REPLACE_FILE="$file" REPLACE_PATTERN="$pattern" REPLACE_VALUE="$value" \
      perl -i -pe 's/$ENV{REPLACE_PATTERN}/$ENV{REPLACE_VALUE}/' "$file"
  else
    REPLACE_FILE="$file" REPLACE_PATTERN="$pattern" REPLACE_VALUE="$value" \
      python3 -c 'import os,re
p=os.environ["REPLACE_FILE"]
s=open(p,encoding="utf-8").read()
s=re.sub(os.environ["REPLACE_PATTERN"],lambda m:os.environ["REPLACE_VALUE"],s,flags=re.M)
open(p,"w",encoding="utf-8").write(s)'
  fi
}

if [ -f "$RELEASE_TPL" ]; then
  replace_line "$RELEASE_TPL" '^DISTRIB_DESCRIPTION=.*' "$FW_DESC_LINE"
  echo "✅ 固件版本 -> $FW_DESC_LINE"
else
  echo "::warning::未找到 $RELEASE_TPL，固件版本不带构建信息"
fi
if [ -f "$OSREL_TPL" ]; then
  replace_line "$OSREL_TPL" '^OPENWRT_RELEASE=.*' "$OSREL_LINE"
  echo "✅ os-release 已同步"
fi

echo "🎉 diy-part2.sh 完成 (hostname=${HOSTNAME_MODEL:-?})"
