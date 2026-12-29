#!/usr/bin/env bash
# 按交互菜单配置 Bowel 路由组与规则（macOS / Linux）
# 1. 基础分组与分流规则（复用 Bowel 自带 24h 自动更新的 GeoSite.dat / GeoIP.dat）
# 2. 本机端口与进程分流分组（按 clash/cover-rule.js 导入本机 SOCKS5 节点并置顶分组，不写死出口）
# 3. 全部应用（1 + 2）
# - 零外部依赖（不依赖 jq / python3），支持重复运行（幂等），不含任何订阅或节点敏感信息

set -euo pipefail

# 补充 macOS 常见可执行文件路径
export PATH="${PATH}:/opt/homebrew/bin:/usr/local/bin:${HOME}/.local/bin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCAL_PROXY_FILE="${SCRIPT_DIR}/local-proxies.yaml"
PROCESS_GROUPS=("进程直连" "Local-7890" "Local-9999" "Local-20122" "Local-8899")
LOCAL_RULE_BASE_URL="https://raw.githubusercontent.com/rogetsun/proxy-config/main/clash/rules"
LOCAL_LOOPBACK_HOSTS=(
  "localhost.weixin.qq.com=127.0.0.1"
  "localhost.work.weixin.qq.com=127.0.0.1"
  "localhost.ptlogin2.qq.com=127.0.0.1"
  "localhost.sec.qq.com=127.0.0.1"
  "localhost.wbridge.wps.cn=127.0.0.1"
  "*.localhost=127.0.0.1"
)
LOCAL_LOOPBACK_FAKEIP_FILTERS=(
  "localhost.weixin.qq.com"
  "localhost.work.weixin.qq.com"
  "localhost.ptlogin2.qq.com"
  "localhost.sec.qq.com"
  "localhost.wbridge.wps.cn"
)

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

route_exists() {
  local json="$1"
  local name="$2"
  awk -v target="${name}" '
    function json_val(line,   s) {
      s = line
      sub(/^[^:]*:[[:space:]]*/, "", s)
      sub(/,[[:space:]]*$/, "", s)
      gsub(/^"|"$/, "", s)
      return s
    }
    function count_char(str, ch,   tmp) {
      tmp = str
      return gsub(ch, ch, tmp)
    }
    {
      opens = count_char($0, "{")
      closes = count_char($0, "}")
      if (depth == 2) {
        if (($0 ~ /"id"[[:space:]]*:/ || $0 ~ /"name"[[:space:]]*:/) && json_val($0) == target) {
          found = 1
          exit 0
        }
      }
      depth += opens - closes
    }
    END { exit (found ? 0 : 1) }
  ' <<<"${json}"
}

add_rule() {
  local target="$1"
  local route="$2"
  echo "[添加规则] ${target} -> ${route}"
  "${BOWEL}" rules add "${target}" "${route}"
}

# 从 `bowel providers --json` 中提取 local-proxies.yaml 对应的 Provider ID（零外部依赖，兼容 BSD/GNU awk）
find_local_provider_id() {
  "${BOWEL}" providers --json | awk '
    function json_val(line,   s) {
      s = line
      sub(/^[^:]*:[[:space:]]*/, "", s)
      sub(/,[[:space:]]*$/, "", s)
      gsub(/^"|"$/, "", s)
      return s
    }
    function count_char(str, ch,   tmp) {
      tmp = str
      return gsub(ch, ch, tmp)
    }
    {
      opens = count_char($0, "{")
      closes = count_char($0, "}")
      if (depth == 1 && opens > 0) {
        id = ""; name = ""; src = ""
      }
      if (depth == 2) {
        if ($0 ~ /"id"[[:space:]]*:/)     id = json_val($0)
        if ($0 ~ /"name"[[:space:]]*:/)   name = json_val($0)
        if ($0 ~ /"source"[[:space:]]*:/) src = json_val($0)
      }
      next_depth = depth + opens - closes
      if (depth == 2 && next_depth < 2) {
        if (id != "" && (name == "local-proxies" || src ~ /local-proxies\.yaml$/)) {
          print id
          exit
        }
      }
      depth = next_depth
    }
  '
}

# 从 `bowel routes --json` 中提取所有非直连、非拦截路由组的 ID（零外部依赖，兼容 BSD/GNU awk）
list_non_direct_route_ids() {
  "${BOWEL}" routes --json | awk '
    function json_val(line,   s) {
      s = line
      sub(/^[^:]*:[[:space:]]*/, "", s)
      sub(/,[[:space:]]*$/, "", s)
      gsub(/^"|"$/, "", s)
      return s
    }
    function count_char(str, ch,   tmp) {
      tmp = str
      return gsub(ch, ch, tmp)
    }
    {
      opens = count_char($0, "{")
      closes = count_char($0, "}")
      if (depth == 1 && opens > 0) {
        id = ""; direct = ""; reject = ""
      }
      if (depth == 2) {
        if ($0 ~ /"id"[[:space:]]*:/)     id = json_val($0)
        if ($0 ~ /"direct"[[:space:]]*:/) direct = json_val($0)
        if ($0 ~ /"reject"[[:space:]]*:/) reject = json_val($0)
      }
      next_depth = depth + opens - closes
      if (depth == 2 && next_depth < 2) {
        if (id != "" && direct == "false" && reject != "true") {
          print id
        }
      }
      depth = next_depth
    }
  '
}

# 增量合并字符串列表设置（零外部依赖，兼容 BSD/GNU awk）
# 用法：merge_string_list_setting <key> <item1> [item2 ...]
merge_string_list_setting() {
  local key="$1"
  shift
  local raw
  raw="$("${BOWEL}" settings get "${key}" --json)"

  local existing=()
  local line
  while IFS= read -r line; do
    [[ -n "${line}" ]] && existing+=("${line}")
  done < <(awk '
    {
      s = $0
      if (!in_arr) {
        if (index(s, "[") == 0) next
        in_arr = 1
        sub(/^[^[]*\[/, "", s)
      }
      if (index(s, "]") > 0) {
        sub(/\].*$/, "", s)
        in_arr = 0
      }
      while (match(s, /"([^"\\]|\\.)*"/)) {
        item = substr(s, RSTART + 1, RLENGTH - 2)
        gsub(/\\"/, "\"", item)
        gsub(/\\\\/, "\\", item)
        print item
        s = substr(s, RSTART + RLENGTH)
      }
    }
  ' <<<"${raw}")

  local changed=0
  local item item_lc item_host cur cur_lc cur_host found
  for item in "$@"; do
    item_lc="$(printf '%s' "${item}" | tr '[:upper:]' '[:lower:]')"
    item_host="${item_lc%%=*}"
    found=0
    if ((${#existing[@]} > 0)); then
      for cur in "${existing[@]}"; do
        cur_lc="$(printf '%s' "${cur}" | tr '[:upper:]' '[:lower:]')"
        if [[ "${cur_lc}" == "${item_lc}" ]]; then
          found=1
          break
        fi
        if [[ "${key}" == "hosts" && "${cur_lc}" == *=* && "${item_lc}" == *=* ]]; then
          cur_host="${cur_lc%%=*}"
          if [[ "${cur_host}" == "${item_host}" ]]; then
            found=1
            break
          fi
        fi
      done
    fi
    if [[ "${found}" -eq 1 ]]; then
      echo "[已存在 ${key}] ${item}"
    else
      existing+=("${item}")
      changed=1
      echo "[补齐 ${key}] ${item}"
    fi
  done

  if [[ "${changed}" -eq 1 ]]; then
    local json="["
    local first=1
    local esc
    for cur in "${existing[@]}"; do
      esc="${cur//\\/\\\\}"
      esc="${esc//\"/\\\"}"
      if [[ "${first}" -eq 1 ]]; then
        json+="\"${esc}\""
        first=0
      else
        json+=",\"${esc}\""
      fi
    done
    json+="]"
    "${BOWEL}" settings set "${key}" "${json}"
  fi
}

# 模块 1：基础分组与分流规则
apply_base_rules() {
  echo
  echo "=== 应用模块 1：基础分组与分流规则 ==="

  local routes_json
  routes_json="$("${BOWEL}" routes --json)"

  local g
  for g in "Google" "Telegram" "微软服务" "苹果服务"; do
    if route_exists "${routes_json}" "${g}"; then
      echo "[已存在] 分组 ${g}"
    else
      echo "[新建分组] ${g}"
      "${BOWEL}" route new "${g}"
    fi
  done

  # 若已存在前置进程分组，则 reject 排在最后一个前置分组之后，避免顶掉进程分组
  routes_json="$("${BOWEL}" routes --json)"
  local anchor=""
  for g in "Local-8899" "Local-20122" "Local-9999" "Local-7890" "进程直连"; do
    if route_exists "${routes_json}" "${g}"; then
      anchor="${g}"
      break
    fi
  done

  echo "[调整顺序] 按 mihomo 优先级排列基础分组..."
  if [[ -n "${anchor}" ]]; then
    "${BOWEL}" route move reject --after "${anchor}"
  else
    "${BOWEL}" route move reject --at 1
  fi
  "${BOWEL}" route move Google --after reject
  "${BOWEL}" route move Telegram --after Google
  "${BOWEL}" route move ai --after Telegram
  "${BOWEL}" route move media --after ai
  "${BOWEL}" route move dev --after media
  "${BOWEL}" route move 微软服务 --after dev
  "${BOWEL}" route move 苹果服务 --after 微软服务
  "${BOWEL}" route move direct --after 苹果服务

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

  for g in "Google" "Telegram" "ai" "media" "dev" "微软服务" "苹果服务"; do
    echo "[跟随默认出口] ${g}"
    "${BOWEL}" route follow "${g}" on
  done

  echo "[本机回环 DNS] 启用 useHosts 并增量补齐 hosts / fakeIpFilter"
  "${BOWEL}" settings set useHosts true
  merge_string_list_setting "hosts" "${LOCAL_LOOPBACK_HOSTS[@]}"
  merge_string_list_setting "fakeIpFilter" "${LOCAL_LOOPBACK_FAKEIP_FILTERS[@]}"

  echo "[切换模式] rule"
  "${BOWEL}" mode rule
  echo "基础分组与分流规则配置完成。"
}

# 模块 2：本机端口与进程分流分组
apply_process_rules() {
  echo
  echo "=== 应用模块 2：本机端口与进程分流分组 ==="

  if [[ ! -f "${LOCAL_PROXY_FILE}" ]]; then
    echo "错误：未找到本机节点文件：${LOCAL_PROXY_FILE}" >&2
    exit 1
  fi

  local local_provider_id
  local_provider_id="$(find_local_provider_id || true)"
  if [[ -z "${local_provider_id}" ]]; then
    echo "[导入节点] ${LOCAL_PROXY_FILE}"
    "${BOWEL}" providers add "${LOCAL_PROXY_FILE}"
    local_provider_id="$(find_local_provider_id || true)"
  else
    echo "[已存在] 本机节点 Provider (${local_provider_id})"
  fi

  local routes_json
  routes_json="$("${BOWEL}" routes --json)"

  local g
  for g in "${PROCESS_GROUPS[@]}"; do
    if route_exists "${routes_json}" "${g}"; then
      echo "[已存在] 分组 ${g}"
    else
      echo "[新建分组] ${g}"
      "${BOWEL}" route new "${g}"
    fi
  done

  echo "[调整顺序] 置顶进程直连与本机端口分组..."
  "${BOWEL}" route move 进程直连 --at 1
  "${BOWEL}" route move Local-7890 --after 进程直连
  "${BOWEL}" route move Local-9999 --after Local-7890
  "${BOWEL}" route move Local-20122 --after Local-9999
  "${BOWEL}" route move Local-8899 --after Local-20122

  echo "[设为直连] 进程直连"
  "${BOWEL}" route direct 进程直连 on

  local proc
  for proc in "xray" "sing-box" "verge-mihomo" "mihomo" "FlClashCore"; do
    echo "[添加应用规则] ${proc} -> 进程直连"
    "${BOWEL}" rules add "${proc}" 进程直连 --kind app
  done
  if [[ "$(uname -s)" == "Darwin" ]]; then
    echo "[添加应用规则] ToDesk.app -> 进程直连"
    "${BOWEL}" rules add "ToDesk.app" 进程直连 --kind app
  else
    echo "[添加应用规则] ToDesk -> 进程直连"
    "${BOWEL}" rules add "ToDesk" 进程直连 --kind app
  fi

  # 不写死 Local-* 分组出口，仅在自动测速范围中排除本机端口 Provider
  if [[ -n "${local_provider_id}" ]]; then
    local rid
    while IFS= read -r rid; do
      [[ -z "${rid}" ]] && continue
      echo "[排除自动测速] ${rid} 排除本机端口 Provider (${local_provider_id})"
      "${BOWEL}" route scope "${rid}" --providers "${local_provider_id}" --except
    done < <(list_non_direct_route_ids)
  else
    echo "警告：未能获取本机节点 Provider ID，已跳过自动测速范围排除。" >&2
  fi

  echo "[切换模式] rule"
  "${BOWEL}" mode rule

  echo
  echo "本机端口与进程分流分组配置完成。"
  echo "请在 Bowel 界面对应分组中点击「导入规则集」并粘贴以下链接（复用 clash/rules）："
  echo "  - Local-7890  : ${LOCAL_RULE_BASE_URL}/local-7890.list"
  echo "  - Local-9999  : ${LOCAL_RULE_BASE_URL}/local-9999.list"
  echo "  - Local-20122 : ${LOCAL_RULE_BASE_URL}/local-20122.list"
  echo "  - Local-8899  : ${LOCAL_RULE_BASE_URL}/local-8899.list"
  echo "说明：各 Local-* 分组出口未写死，可随时自由选择任意本机端口、机场节点或 Bowel 出口模式。"
}

# 交互式菜单
CHOICE="${1:-}"
if [[ -z "${CHOICE}" ]]; then
  echo "请选择要应用的 Bowel 配置："
  echo "  1. 仅应用「基础分组与分流规则」（Google / Telegram / AI / 流媒体 / 开发 / 微软 / 苹果）"
  echo "  2. 仅应用「本机端口与进程分流分组」（进程直连 + Local-7890/9999/20122/8899，置顶）"
  echo "  3. 全部应用（1 + 2）"
  echo "  0. 退出"
  read -r -p "请输入选项 [0-3]: " CHOICE
fi

case "${CHOICE}" in
  1)
    apply_base_rules
    ;;
  2)
    apply_process_rules
    ;;
  3)
    apply_base_rules
    apply_process_rules
    ;;
  0)
    echo "已退出。"
    exit 0
    ;;
  *)
    echo "错误：无效选项 '${CHOICE}'，请输入 0、1、2 或 3。" >&2
    exit 1
    ;;
esac
