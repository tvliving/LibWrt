#!/bin/bash
# =============================================================================
# Glowrt 通用界面配置 —— 统一调取入口
# -----------------------------------------------------------------------------
# 这是「一套界面风格、全机型复用」的唯一对外接口。适配 / 移植新机型（或新源码树）
# 时，把整个 devices/common/ 目录拷过去，然后在构建流程里调取本脚本即可，
# 无需逐个脚本去改主题 / 语言 / 首页 / 包清单。
#
# 调取方式（在源码根目录执行）：
#   bash devices/common/ui.sh apply  [源码根目录] [.config]              # 生成 .config 之前
#   # make defconfig
#   bash devices/common/ui.sh force  [源码根目录] [.config]              # defconfig 之后
#   bash devices/common/ui.sh verify [源码根目录] [.config] [bin目录]    # 产物出炉后
#
# 四个阶段与各子命令含义：
#   apply   = prepare + config：vendor 主题/首页/软件中心包、打补丁、注入背景图、
#             uci-defaults、按容量注入扩展包，并把 profile 包清单写入 .config
#   force   = defconfig 把 bool 归一化后，强制写回核心包与语言开关（防“编译绿但没界面”）
#   verify  = 校验 .config / uci-defaults / 产物 manifest 是否真的落地
#   show    = 打印当前生效的 profile 参数（排障用）
#
# 兼容：旧 workflow 直接调 zero-common.sh 的 prepare|config|force|verify 仍然有效，
#      二者共用同一份 ui-profile.conf，行为完全一致。
# =============================================================================
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENGINE="$HERE/zero-common.sh"
PROFILE="$HERE/ui-profile.conf"

[ -f "$ENGINE" ] || { echo "::error::zero-common.sh 缺失（应在 devices/common/ 下）" >&2; exit 1; }
[ -f "$PROFILE" ] || echo "::warning::ui-profile.conf 缺失，将使用内置默认参数" >&2

CMD="${1:-}"
ARG2="${2:-.}"
ARG3="${3:-.config}"
ARG4="${4:-}"

usage() {
  cat <<'EOF'
用法: bash devices/common/ui.sh {apply|force|verify|show} [源码根目录] [.config] [bin目录]

  apply          编译前：vendor + 补丁 + 背景 + uci-defaults + 写入 .config
  force          defconfig 后：强制写回核心包与语言开关
  verify         编译后：校验 .config / uci-defaults / manifest
  show           打印当前生效的界面 profile 参数

示例:
  bash devices/common/ui.sh apply . .config
  make defconfig
  bash devices/common/ui.sh force . .config
  make -j$(nproc)
  bash devices/common/ui.sh verify . .config bin/targets/mediatek/filogic
EOF
}

# 归一化调用参数：兼容 zero-common.sh 的两种签名
#   apply <src> <cfg>   -> prepare <src> ; config <src> <cfg>
normalize() {
  local top cfg
  case "$ARG2" in
    *.config|*/.config) top="."; cfg="$ARG2" ;;
    *)                  top="$ARG2"; cfg="$ARG3" ;;
  esac
  TOP="$(cd "$top" && pwd)"
  CFG="$cfg"
  case "$CFG" in /*) ;; *) CFG="$TOP/$CFG" ;; esac
}

case "$CMD" in
  apply)
    normalize
    echo "========== [ui.sh] 应用 Glowrt 通用界面配置 =========="
    bash "$ENGINE" prepare "$TOP"
    bash "$ENGINE" config "$TOP" "$CFG"
    echo "========== [ui.sh] apply 完成，接下来请执行 make defconfig =========="
    ;;
  force)
    normalize
    bash "$ENGINE" force "$TOP" "$CFG"
    ;;
  verify)
    normalize
    bash "$ENGINE" verify "$TOP" "$CFG" "$ARG4"
    ;;
  show)
    # 只读取 profile，不改动源码树
    if [ -f "$PROFILE" ]; then
      echo "========== 当前生效的界面 profile: $PROFILE =========="
      grep -vE '^\s*(#|$)' "$PROFILE"
    else
      echo "未找到 $PROFILE，使用内置默认参数（argon / zh_cn / quickstart / ipk / 128M）"
    fi
    ;;
  -h|--help|help|"")
    usage
    ;;
  *)
    echo "::error::未知子命令: $CMD" >&2
    usage >&2
    exit 2
    ;;
esac
