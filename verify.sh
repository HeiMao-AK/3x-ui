#!/usr/bin/env bash
# ==============================================================================
#  verify.sh — 验证 my-install.sh 能否正常运行（只做检查与模拟，不真正安装）
#
#  用法：
#    bash verify.sh              # 全部检查（含联网核对）
#    bash verify.sh --offline    # 只做静态检查 + 本地模拟运行
#    bash verify.sh 路径/脚本.sh  # 指定要检查的脚本
#
#  检查内容：
#    [静态]  文件存在、LF 换行、bash -n 语法、关键配置是否已替换
#    [联网]  raw / jsDelivr 地址是否可下载且与本地哈希一致；上游各回退线路是否可用
#    [模拟]  用桩 curl 与假安装器把脚本的 10 条主要分支各跑一遍
# ==============================================================================

set -u

# 兼容两种运行方式：bash verify.sh（脚本文件） 与 bash <(curl -Ls .../verify.sh)（管道）
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)" || SCRIPT_DIR=""
[[ -n "$SCRIPT_DIR" ]] || SCRIPT_DIR="$PWD"
if [[ -f "$SCRIPT_DIR/my-install.sh" ]]; then
    TARGET="$SCRIPT_DIR/my-install.sh"
elif [[ -f "$PWD/my-install.sh" ]]; then
    TARGET="$PWD/my-install.sh"
else
    TARGET="$SCRIPT_DIR/my-install.sh"   # 不存在时交给后面的静态检查报错
fi
OFFLINE=0
for arg in "$@"; do
    case "$arg" in
        --offline) OFFLINE=1 ;;
        -h|--help) sed -n '2,16p' "${BASH_SOURCE[0]:-$0}"; exit 0 ;;
        *) TARGET="$arg" ;;
    esac
done

PASS=0; FAIL=0; WARN=0
pass() { PASS=$((PASS+1)); echo -e "  \033[0;32m[PASS]\033[0m $*"; }
fail() { FAIL=$((FAIL+1)); echo -e "  \033[0;31m[FAIL]\033[0m $*"; }
warn() { WARN=$((WARN+1)); echo -e "  \033[0;33m[WARN]\033[0m $*"; }
section() { echo; echo -e "\033[1;36m==== $* ====\033[0m"; }

# 联网下载：默认走环境代理，失败时尝试本机系统代理 127.0.0.1:17891
fetch() { # fetch <url> <outfile> -> 输出 HTTP 状态码
    local url="$1" out="$2" code
    code="$(curl -sL --max-time 25 -o "$out" -w '%{http_code}' "$url" 2>/dev/null || true)"
    if [[ "$code" != "200" ]]; then
        local code2
        code2="$(curl -sL --max-time 25 -x http://127.0.0.1:17891 -o "$out" -w '%{http_code}' "$url" 2>/dev/null || true)"
        [[ "$code2" == "200" ]] && code="200"
    fi
    echo "$code"
}
sha() { sha256sum "$1" 2>/dev/null | awk '{print $1}'; }

# ============================================================== 一、静态检查 ==
section "静态检查：$TARGET"

if [[ ! -f "$TARGET" ]]; then
    echo "  [FAIL] 文件不存在：$TARGET"; exit 1
fi
if [[ -s "$TARGET" ]]; then pass "文件存在，大小 $(wc -c < "$TARGET") 字节，$(wc -l < "$TARGET") 行"; else fail "文件为空"; fi

if head -n 1 "$TARGET" | grep -q '^#!/usr/bin/env bash$'; then pass "首行 shebang 为 #!/usr/bin/env bash"; else fail "首行 shebang 不正确"; fi

if grep -q $'\r' "$TARGET"; then fail "检测到 CRLF 换行（Linux 上会报 $'\\r': command not found），请转成 LF"; else pass "换行符为 LF（无 Windows CRLF）"; fi

if bash -n "$TARGET" 2>/tmp/verify_syntax_err.$$; then pass "bash -n 语法检查通过"; else fail "bash -n 语法错误：$(cat /tmp/verify_syntax_err.$$)"; fi
rm -f /tmp/verify_syntax_err.$$

OWNER_VAL="$(grep -E '^OWNER=' "$TARGET" | head -1 | cut -d= -f2- | tr -d '"'"'" )"
REPO_VAL="$(grep -E '^REPO=' "$TARGET" | head -1 | cut -d= -f2- | tr -d '"'"'" )"
PORT_VAL="$(grep -E '^DEFAULT_PANEL_PORT=' "$TARGET" | head -1 | cut -d= -f2- | tr -d '"'"'" )"
if [[ -n "$OWNER_VAL" && "$OWNER_VAL" != __GITHUB_OWNER__* ]]; then pass "OWNER 已填好：$OWNER_VAL"; else fail "OWNER 未替换（仍为占位符或为空）：$OWNER_VAL"; fi
if [[ "$REPO_VAL" == "3x-ui" ]]; then pass "REPO = $REPO_VAL"; else warn "REPO 为 $REPO_VAL（预期 3x-ui）"; fi
if [[ "$PORT_VAL" =~ ^[0-9]+$ ]] && (( PORT_VAL >= 1 && PORT_VAL <= 65535 )); then pass "DEFAULT_PANEL_PORT = $PORT_VAL"; else fail "DEFAULT_PANEL_PORT 无效：$PORT_VAL"; fi

for kw in 'EUID' 'XUI_NONINTERACTIVE=1' 'install-result.env' 'XUI_PANEL_PORT' 'cdn.jsdelivr.net' 'raw.githubusercontent.com'; do
    if grep -q -- "$kw" "$TARGET"; then pass "包含关键逻辑：$kw"; else fail "缺少关键逻辑：$kw"; fi
done

if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -S warning "$TARGET" >/tmp/verify_sc.$$ 2>&1; then pass "shellcheck 无 warning 及以上问题"; else warn "shellcheck 提示（非致命）：$(head -3 /tmp/verify_sc.$$ | tr '\n' ' ')"; fi
    rm -f /tmp/verify_sc.$$
else
    warn "本机未安装 shellcheck，跳过该项"
fi

# ============================================================== 二、联网核对 ==
if [[ "$OFFLINE" -eq 0 ]]; then
    section "联网核对：脚本地址与上游回退线路"
    LOCAL_SHA="$(sha "$TARGET")"
    TMPD="$(mktemp -d /tmp/verify-net.XXXXXX)"

    RAW_FORK="https://raw.githubusercontent.com/${OWNER_VAL}/${REPO_VAL}/main/my-install.sh"
    CDN_FORK="https://cdn.jsdelivr.net/gh/${OWNER_VAL}/${REPO_VAL}@main/my-install.sh"
    c="$(fetch "$RAW_FORK" "$TMPD/raw_fork.sh")"
    if [[ "$c" == "200" && -s "$TMPD/raw_fork.sh" ]]; then
        if [[ "$(sha "$TMPD/raw_fork.sh")" == "$LOCAL_SHA" ]]; then pass "raw 地址可用且与本地一致：$RAW_FORK"
        else warn "raw 地址可访问但与本地内容不同（远端可能还是旧版/上传的不是这个文件）；远端 sha=${LOCAL_SHA:0:12} 本地=$LOCAL_SHA"; fi
    else fail "raw 地址不可用（HTTP $c）：$RAW_FORK"; fi

    c="$(fetch "$CDN_FORK" "$TMPD/cdn_fork.sh")"
    if [[ "$c" == "200" && -s "$TMPD/cdn_fork.sh" ]]; then
        if [[ "$(sha "$TMPD/cdn_fork.sh")" == "$LOCAL_SHA" ]]; then pass "jsDelivr 备用地址可用且与本地一致：$CDN_FORK"
        else warn "jsDelivr 地址可访问但内容与本地不同"; fi
    else fail "jsDelivr 备用地址不可用（HTTP $c）：$CDN_FORK"; fi

    # 脚本真正要下载的官方安装器，逐一核对 4 条线路
    URLS=(
        "fork|https://raw.githubusercontent.com/${OWNER_VAL}/${REPO_VAL}/main/install.sh"
        "upstream|https://raw.githubusercontent.com/MHSanaei/3x-ui/main/install.sh"
        "github-raw|https://github.com/MHSanaei/3x-ui/raw/main/install.sh"
        "jsdelivr|https://cdn.jsdelivr.net/gh/MHSanaei/3x-ui@main/install.sh"
    )
    for item in "${URLS[@]}"; do
        label="${item%%|*}"; url="${item#*|}"
        out="$TMPD/inst_$label.sh"
        c="$(fetch "$url" "$out")"
        if [[ "$c" == "200" && -s "$out" && "$(head -n 1 "$out")" == '#!'* ]]; then pass "安装器线路 $label 可用（HTTP 200，$(wc -c < "$out") 字节）：$url"
        else fail "安装器线路 $label 不可用（HTTP $c）：$url"; fi
    done
    rm -rf "$TMPD"
else
    section "联网核对：--offline 已跳过"
fi

# ============================================================== 三、模拟运行 ==
section "模拟运行：桩 curl + 假安装器（不会真正安装任何东西）"

WORK="$(mktemp -d /tmp/verify-run.XXXXXX)"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
mkdir -p "$WORK/bin"

# 假安装器：记录收到的参数与环境变量后直接退出
cat > "$WORK/payload-install.sh" <<'EOF'
#!/usr/bin/env bash
{
    printf 'ARGS:%s\n' "$*"
    printf 'ENV:NONINTERACTIVE=%s PORT=%s USER=%s PASS=%s BASE=%s DB=%s IP=%s\n' \
        "${XUI_NONINTERACTIVE:-}" "${XUI_PANEL_PORT:-}" "${XUI_USERNAME:-}" "${XUI_PASSWORD:-}" \
        "${XUI_WEB_BASE_PATH:-}" "${XUI_DB_TYPE:-}" "${XUI_SERVER_IP:-}"
} >> "$MOCK_INSTALL_LOG"
exit "${MOCK_INSTALL_EXIT:-0}"
EOF

# 桩 curl：记录请求的 URL，按 CURL_FAIL_PATTERNS 决定失败或返回假安装器
cat > "$WORK/bin/curl" <<'EOF'
#!/usr/bin/env bash
out=""; url=""
while (($#)); do
    case "$1" in
        -o) out="$2"; shift 2 ;;
        --retry|--retry-delay|--connect-timeout|--max-time) shift 2 ;;
        -*) shift ;;
        *) url="$1"; shift ;;
    esac
done
printf '%s\n' "$url" >> "$CURL_LOG"
for pat in ${CURL_FAIL_PATTERNS:-}; do
    case "$url" in *"$pat"*) exit 22 ;; esac
done
[[ -n "$out" ]] && cat "$CURL_STUB_PAYLOAD" > "$out"
exit 0
EOF
chmod +x "$WORK/bin/curl"

# 生成“可模拟副本”：绕过 root 检查，把结果文件改到临时目录（其余一字不改）
MOCK="$WORK/mock.sh"
VERIFY_RESULT_FILE="$WORK/result.env" awk '
    /EUID/ && /-eq 0/ { print "true  # [verify] 模拟副本绕过 root 检查"; next }
    /^RESULT_FILE=/  { print "RESULT_FILE=\"" ENVIRON["VERIFY_RESULT_FILE"] "\""; next }
    { print }
' "$TARGET" > "$MOCK"
if bash -n "$MOCK"; then pass "模拟副本生成成功（仅绕过 root 检查与结果文件路径）"; else fail "模拟副本语法错误"; fi

# 运行一次模拟：mk_run <失败模式串> <安装器退出码> [env 赋值...]
OUT="$WORK/out.txt"
CURL_LOG="$WORK/curl.log"; INST_LOG="$WORK/inst.log"
export CURL_LOG INST_LOG CURL_STUB_PAYLOAD="$WORK/payload-install.sh" MOCK_INSTALL_LOG="$WORK/inst.log"
rc=0
run_mock() {
    local failpat="$1" instexit="$2"; shift 2
    : > "$CURL_LOG"; : > "$INST_LOG"; : > "$OUT"
    env PATH="$WORK/bin:$PATH" CURL_FAIL_PATTERNS="$failpat" MOCK_INSTALL_EXIT="$instexit" "$@" \
        bash "$MOCK" > "$OUT" 2>&1
    rc=$?
}
out_has() { grep -qF -- "$1" "$OUT"; }

# T1 非 root 直接拒绝（对原脚本执行，立刻退出，无副作用）
bash "$TARGET" > "$OUT" 2>&1; rc=$?
if [[ "$rc" -ne 0 ]] && out_has "请使用 root"; then pass "T1 非 root 运行时正确拒绝并提示（rc=$rc）"; else fail "T1 非 root 检查未生效（rc=$rc）"; fi

# T2 默认参数：latest + 54321 + 优先 fork 地址
rm -f "$WORK/result.env"
cat > "$WORK/result.env" <<'EOF'
XUI_ACCESS_URL="http://203.0.113.10:54321/abcdef"
XUI_PANEL_PORT="54321"
XUI_USERNAME="mockuser"
XUI_PASSWORD="mockpass123"
EOF
run_mock "" 0
if [[ "$rc" -eq 0 ]] && out_has "==================== 3X-UI 安装完成 ====================" && out_has "http://203.0.113.10:54321/abcdef" && out_has "mockuser"; then
    pass "T2 默认安装：退出 0，成功展示结果文件中的地址/用户名/密码"
else fail "T2 默认安装异常（rc=$rc）：$(tail -3 "$OUT" | tr '\n' ' ')"; fi
if [[ "$(cat "$CURL_LOG")" == "https://raw.githubusercontent.com/${OWNER_VAL}/${REPO_VAL}/main/install.sh" ]]; then
    pass "T2 首个下载地址为你的 fork raw 地址"
else fail "T2 下载顺序异常：$(tr '\n' ' ' < "$CURL_LOG")"; fi
if grep -qF "ENV:NONINTERACTIVE=1 PORT=54321" "$INST_LOG" && grep -qF "ARGS:" "$INST_LOG" && [[ "$(sed -n 's/^ARGS://p' "$INST_LOG")" == "" ]]; then
    pass "T2 传给安装器的环境正确：无人值守、端口 54321、不带版本参数（latest）"
else fail "T2 环境/参数异常：$(tr '\n' ' ' < "$INST_LOG")"; fi

# T3 指定版本 v3.12.0：installer ref 用同版本号，并作为参数传入
run_mock "" 0 XUI_VERSION=v3.12.0
if [[ "$rc" -eq 0 ]] && grep -q '/v3.12.0/install.sh' "$CURL_LOG" && [[ "$(sed -n 's/^ARGS://p' "$INST_LOG")" == "v3.12.0" ]]; then
    pass "T3 指定版本：下载 ref 与安装器参数均为 v3.12.0"
else fail "T3 版本参数处理异常（rc=$rc）：$(tr '\n' ' ' < "$CURL_LOG") | $(tr '\n' ' ' < "$INST_LOG")"; fi

# T4 fork 地址失败 → 自动回退到上游
run_mock "${OWNER_VAL}" 0
if [[ "$rc" -eq 0 ]] && out_has "来源：https://raw.githubusercontent.com/MHSanaei/3x-ui/main/install.sh" && [[ "$(wc -l < "$CURL_LOG")" -eq 2 ]]; then
    pass "T4 fork 地址失败时自动回退到上游 raw，并标出实际来源"
else fail "T4 回退逻辑异常（rc=$rc），请求记录：$(tr '\n' ' ' < "$CURL_LOG")"; fi

# T5 全部线路失败 → 明确报错退出
run_mock "install.sh" 0
if [[ "$rc" -ne 0 ]] && out_has "所有下载地址均失败"; then
    pass "T5 所有下载地址失败时正确报错退出（rc=$rc，共尝试 $(wc -l < "$CURL_LOG") 个地址）"
else fail "T5 全部失败分支异常（rc=$rc）"; fi

# T6 非法端口
run_mock "" 0 XUI_PANEL_PORT=99999
if [[ "$rc" -ne 0 ]] && out_has "XUI_PANEL_PORT 无效" && [[ ! -s "$CURL_LOG" ]]; then pass "T6 非法端口 99999 在下载前即被拦截（rc=$rc）"; else fail "T6 端口校验异常（rc=$rc）"; fi

# T7 非法版本
run_mock "" 0 XUI_VERSION=abc
if [[ "$rc" -ne 0 ]] && out_has "XUI_VERSION 格式无效" && [[ ! -s "$CURL_LOG" ]]; then pass "T7 非法版本号 abc 被拦截（rc=$rc）"; else fail "T7 版本校验异常（rc=$rc）"; fi

# T8 安装器自身失败
run_mock "" 3
if [[ "$rc" -ne 0 ]] && out_has "安装器返回错误（退出码 3）"; then pass "T8 安装器失败时脚本返回非 0 并提示退出码"; else fail "T8 安装器失败分支异常（rc=$rc）"; fi

# T9 无结果文件 → 走 warn 分支，整体仍算成功
rm -f "$WORK/result.env"
run_mock "" 0
if [[ "$rc" -eq 0 ]] && out_has "未找到安装结果文件" && out_has "x-ui settings"; then pass "T9 无结果文件时给出提示并正常结束（rc=0）"; else fail "T9 无结果文件分支异常（rc=$rc）"; fi

# T10 自定义环境变量透传（含 Web 根路径去掉首尾斜杠）
run_mock "" 0 XUI_USERNAME=admin XUI_PASSWORD='p@ss w0rd' XUI_WEB_BASE_PATH=/panel/ XUI_DB_TYPE=postgres XUI_SERVER_IP=1.2.3.4
if [[ "$rc" -eq 0 ]] && grep -qF "USER=admin PASS=p@ss w0rd BASE=panel DB=postgres IP=1.2.3.4" "$INST_LOG"; then
    pass "T10 用户名/密码/根路径（去首尾斜杠）/数据库/IP 均正确透传"
else fail "T10 环境变量透传异常：$(tr '\n' ' ' < "$INST_LOG")"; fi

# ============================================================== 汇总 =========
echo
echo -e "\033[1m================ 汇总：PASS=$PASS  FAIL=$FAIL  WARN=$WARN ================\033[0m"
if [[ "$FAIL" -eq 0 ]]; then
    echo "结论：脚本通过全部检查。"
    exit 0
else
    echo "结论：存在 $FAIL 项失败，请按上方 [FAIL] 项修复。"
    exit 1
fi
