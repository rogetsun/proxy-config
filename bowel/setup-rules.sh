#!/usr/bin/env bash
# 按桌面 mihomo.yaml 分流逻辑配置 Bowel 默认路由组与 GEOSITE/GEOIP 规则（macOS / Linux）
# - 复用 Bowel 自带 24h 自动更新的 GeoSite.dat / GeoIP.dat
# - 所有业务分组统一跟随默认出口（default）
# - 零外部依赖（不依赖 jq / python3），支持重复运行（幂等），不含任何订阅或节点敏感信息

set -euo pipefail

# 补充 macOS 常见可执行文件路径
export PATH="${PATH}:/opt/homebrew/bin:/usr/local/bin:${HOME}/.local/bin"

# 查找 bowel 可执行文件
find_bowel() {
  if [[ -n "${BOWEL_BIN:-}" ]]; then
    if [[ -x "${BOWEL_BIN}" ]]; then
      printf '%s\n' "${BOWEL_BIN}"
      return 0
    fi
    echo "错误：BOWEL_BIN 指向的文件不可执行：${BOWEL_BIN}" >&2
    exit 1
  fi

  if command -v bowel >/dev/null 2>&1; then
    command -v bowel
    return 0
  fi

  local candidate
  for candidate in \
    "/Applications/Bowel.app/Contents/MacOS/bowel" \
    "/Applications/Bowel.app/Contents/MacOS/Bowel" \
    "${HOME}/Applications/Bowel.app/Contents/MacOS/bowel" \
    "${HOME}/Applications/Bowel.app/Contents/MacOS/Bowel"
  do
    if [[ -x "${candidate}" ]]; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done

  echo "错误：未找到 bowel 可执行文件。请确认已安装 Bowel，或通过 BOWEL_BIN=/path/to/bowel 指定路径。" >&2
  exit 1
}

BOWEL="$(find_bowel)"

# 1. 新建缺失的路由组
ROUTES_JSON="$("${BOWEL}" routes --json)"

route_exists() {
  local name="$1"
  grep -Fq "\"name\": \"${name}\"" <<<"${ROUTES_JSON}" \
    || grep -Fq "\"name\":\"${name}\"" <<<"${ROUTES_JSON}"
}

for g in "Google" "Telegram" "微软服务" "苹果服务"; do
  if route_exists "${g}"; then
    echo "[已存在] 分组 ${g}"
  else
    echo "[新建分组] ${g}"
    "${BOWEL}" route new "${g}"
  fi
done

# 2. 按优先级从上到下调整 10 个路由组顺序（default 固定垫底）
echo "[调整顺序] 按 mihomo 优先级排列分组..."
"${BOWEL}" route move reject --at 1
"${BOWEL}" route move Google --before ai
"${BOWEL}" route move Telegram --after Google
"${BOWEL}" route move media --after ai
"${BOWEL}" route move dev --after media
"${BOWEL}" route move 微软服务 --after dev
"${BOWEL}" route move 苹果服务 --after 微软服务
"${BOWEL}" route move direct --after 苹果服务

# 3. 补齐 GEOSITE / GEOIP 规则（bowel rules add 本身幂等）
add_rule() {
  local target="$1"
  local route="$2"
  echo "[添加规则] ${target} -> ${route}"
  "${BOWEL}" rules add "${target}" "${route}"
}

add_rule "geosite:category-ads-all" "reject"
add_rule "geosite:google-gemini"    "Google"
add_rule "geosite:youtube"          "Google"
add_rule "geosite:google"           "Google"
add_rule "geosite:category-ai-!cn"  "ai"
# media 内置已包含 geo:youtube / geo:netflix 等流媒体服务，无需重复添加
add_rule "geosite:github"           "dev"
add_rule "geosite:telegram"         "Telegram"
add_rule "geoip:telegram"           "Telegram" # 默认 no-resolve
add_rule "geosite:microsoft"        "微软服务"
add_rule "geosite:apple"            "苹果服务"

# 4. 设置出口策略：所有业务分组统一跟随默认出口
for g in "Google" "Telegram" "ai" "media" "dev" "微软服务" "苹果服务"; do
  echo "[跟随默认出口] ${g}"
  "${BOWEL}" route follow "${g}" on
done

# 5. 切换到规则模式
echo "[切换模式] rule"
"${BOWEL}" mode rule

echo "配置完成。"
