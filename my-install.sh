#!/usr/bin/env bash
# ==============================================================================
#  3X-UI 个人定制一键安装脚本（my-install.sh）
#
#  作用：在全新的 Linux 服务器上以无人值守方式一键安装 3X-UI 面板。
#        安装器从你的 GitHub fork 优先获取，失败时回退到上游官方仓库。
#        安装完成后自动打印面板地址、用户名、密码。
#
#  用法（需 root）：
#    bash <(curl -Ls https://raw.githubusercontent.com/<你的GitHub用户名>/3x-ui/main/my-install.sh)
#
#  可选环境变量：
#    XUI_VERSION=v3.12.0    指定版本；默认 latest（最新稳定版），dev-latest 为开发版
#    XUI_PANEL_PORT=54321   面板端口，默认 54321
#    XUI_USERNAME=admin     面板用户名，默认随机 10 位
#    XUI_PASSWORD=xxxx      面板密码，默认随机 10 位
#    XUI_WEB_BASE_PATH=xxx  Web 根路径（不带斜杠），默认随机 18 位
#    XUI_DB_TYPE=postgres   数据库类型，默认 sqlite
#    XUI_SERVER_IP=1.2.3.4  手动指定公网 IP（用于拼接访问地址，默认自动探测）
# ==============================================================================

set -u

# ============================== 可自定义配置 ==================================
# 你的 GitHub 用户名与 fork 的仓库名（由 setup-fork.sh 自动替换）
OWNER="HeiMao-AK"
REPO="3x-ui"

# 安装包与官方安装器的上游仓库（一般不用改）
UPSTREAM_OWNER="MHSanaei"
UPSTREAM_REPO="3x-ui"

# 默认面板端口（可用环境变量 XUI_PANEL_PORT 覆盖）
DEFAULT_PANEL_PORT="54321"
# ==============================================================================

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
cyan='\033[0;36m'
bold='\033[1m'
plain='\033[0m'

info() { echo -e "${cyan}[信息]${plain} $*"; }
ok()   { echo -e "${green}[完成]${plain} $*"; }
warn() { echo -e "${yellow}[提示]${plain} $*"; }
die()  { echo -e "${red}[错误]${plain} $*" >&2; exit 1; }

echo -e "${cyan}"
cat <<'BANNER'
   ______      _    _   _   _  ___  ___
  |___  /     | |  | | | | | |/ _ \|_ _|
     / / _  __| |  | |_| | | | | | || |
    / / | |/ _` |  |  _  | | | | | || |
   / /__| | (_| |  | | | | | |_| | || |
  /_____|_|\__,_|  |_| |_|_|\___/|___|

        3X-UI 个人定制一键安装脚本
BANNER
echo -e "${plain}"

# ---------------------------------------------------------------- 基础检查 ---
[[ "${EUID:-$(id -u)}" -eq 0 ]] || die "请使用 root 运行本脚本（例如：curl -Ls <脚本地址> | sudo bash）"

ensure_curl() {
    command -v curl >/dev/null 2>&1 && return 0
    warn "未检测到 curl，尝试自动安装..."
    if command -v apt-get >/dev/null 2>&1; then
        apt-get update -qq && apt-get install -y -qq curl ca-certificates
    elif command -v dnf >/dev/null 2>&1; then
        dnf install -y -q curl ca-certificates
    elif command -v yum >/dev/null 2>&1; then
        yum install -y -q curl ca-certificates
    elif command -v apk >/dev/null 2>&1; then
        apk add --no-cache curl ca-certificates
    elif command -v pacman >/dev/null 2>&1; then
        pacman -Sy --noconfirm curl ca-certificates
    fi
    command -v curl >/dev/null 2>&1 || die "curl 安装失败，请先手动安装 curl 后重试"
}
ensure_curl

# ------------------------------------------------------------ 参数校验 -------
VERSION="${XUI_VERSION:-latest}"
case "$VERSION" in
    latest)     VERSION_ARG="" ;;
    dev-latest) VERSION_ARG="dev-latest" ;;
    v*)
        [[ "$VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "XUI_VERSION 格式无效：${VERSION}（示例：v3.12.0）"
        VERSION_ARG="$VERSION"
        ;;
    *) die "XUI_VERSION 格式无效：${VERSION}（可用：latest、v3.12.0、dev-latest）" ;;
esac

PANEL_PORT="${XUI_PANEL_PORT:-$DEFAULT_PANEL_PORT}"
if ! [[ "$PANEL_PORT" =~ ^[1-9][0-9]{0,4}$ ]] || (( PANEL_PORT > 65535 )); then
    die "XUI_PANEL_PORT 无效：${PANEL_PORT}（应为 1-65535 的整数）"
fi

if [[ -n "${XUI_WEB_BASE_PATH:-}" ]]; then
    XUI_WEB_BASE_PATH="${XUI_WEB_BASE_PATH#/}"
    XUI_WEB_BASE_PATH="${XUI_WEB_BASE_PATH%/}"
fi

# 官方 install.sh 取哪个 git ref：指定版本时用同名 tag，否则用 main
INSTALLER_REF="${XUI_INSTALLER_REF:-}"
if [[ -z "$INSTALLER_REF" ]]; then
    if [[ "$VERSION_ARG" == v* ]]; then INSTALLER_REF="$VERSION"; else INSTALLER_REF="main"; fi
fi
[[ "$INSTALLER_REF" =~ ^[A-Za-z0-9._/-]+$ ]] || die "XUI_INSTALLER_REF 含非法字符：${INSTALLER_REF}"

# ------------------------------------------------------------ 下载安装器 -----
TMP_SCRIPT="$(mktemp /tmp/3x-ui-install.XXXXXX)" || die "无法创建临时文件"
cleanup() { rm -f "$TMP_SCRIPT"; }
trap cleanup EXIT

INSTALL_URLS=()
# 优先使用自己 fork 里的 install.sh（fork 同步了上游时与官方一致）
if [[ "$OWNER" != __GITHUB_OWNER__* && -n "$OWNER" ]]; then
    INSTALL_URLS+=("https://raw.githubusercontent.com/${OWNER}/${REPO}/${INSTALLER_REF}/install.sh")
fi
# 回退到上游官方仓库（多个地址互为备份）
INSTALL_URLS+=(
    "https://raw.githubusercontent.com/${UPSTREAM_OWNER}/${UPSTREAM_REPO}/${INSTALLER_REF}/install.sh"
    "https://github.com/${UPSTREAM_OWNER}/${UPSTREAM_REPO}/raw/${INSTALLER_REF}/install.sh"
    "https://cdn.jsdelivr.net/gh/${UPSTREAM_OWNER}/${UPSTREAM_REPO}@${INSTALLER_REF}/install.sh"
)

INSTALLER_URL=""
for u in "${INSTALL_URLS[@]}"; do
    info "尝试下载官方安装器：$u"
    if curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 120 -o "$TMP_SCRIPT" "$u" 2>/dev/null \
        && [[ -s "$TMP_SCRIPT" ]] && head -n 1 "$TMP_SCRIPT" | grep -q '^#!'; then
        INSTALLER_URL="$u"
        break
    fi
    warn "下载失败，尝试下一个地址..."
done
[[ -n "$INSTALLER_URL" ]] || die "所有下载地址均失败，请检查服务器能否访问 GitHub 后重试"
ok "安装器已下载（来源：${INSTALLER_URL}）"

# ------------------------------------------------------------ 执行安装 -------
export XUI_NONINTERACTIVE=1
export XUI_PANEL_PORT="$PANEL_PORT"
[[ -n "${XUI_USERNAME:-}" ]] && export XUI_USERNAME
[[ -n "${XUI_PASSWORD:-}" ]] && export XUI_PASSWORD
[[ -n "${XUI_WEB_BASE_PATH:-}" ]] && export XUI_WEB_BASE_PATH
[[ -n "${XUI_DB_TYPE:-}" ]] && export XUI_DB_TYPE
[[ -n "${XUI_SERVER_IP:-}" ]] && export XUI_SERVER_IP

echo
info "安装模式：无人值守（全程无需回车）"
info "目标版本：${VERSION}"
info "面板端口：${PANEL_PORT}"
if [[ -n "${XUI_USERNAME:-}" ]]; then info "面板用户：${XUI_USERNAME}"; else info "面板用户：随机生成"; fi
if [[ -n "${XUI_PASSWORD:-}" ]]; then info "面板密码：${XUI_PASSWORD}"; else info "面板密码：随机生成"; fi
info "数据库  ：${XUI_DB_TYPE:-sqlite}"
echo
info "开始安装，可能需要 1-3 分钟，请耐心等待..."
echo "------------------------------------------------------------"

set +u
if [[ -n "$VERSION_ARG" ]]; then
    bash "$TMP_SCRIPT" "$VERSION_ARG"
    rc=$?
else
    bash "$TMP_SCRIPT"
    rc=$?
fi
echo "------------------------------------------------------------"
[[ "$rc" -eq 0 ]] || die "安装器返回错误（退出码 ${rc}），请查看上方日志后重试"

# ------------------------------------------------------------ 结果展示 -------
RESULT_FILE="/etc/x-ui/install-result.env"
echo
if [[ -r "$RESULT_FILE" ]]; then
    (
        # shellcheck disable=SC1090
        . "$RESULT_FILE"
        echo -e "${green}${bold}==================== 3X-UI 安装完成 ====================${plain}"
        echo -e "  面板地址 : ${cyan}${XUI_ACCESS_URL:-未知}${plain}"
        echo -e "  用户名   : ${cyan}${XUI_USERNAME:-未知}${plain}"
        echo -e "  密码     : ${cyan}${XUI_PASSWORD:-未知}${plain}"
        echo -e "  管理命令 : ${cyan}x-ui${plain}（输入后回车打开管理菜单）"
        echo -e "${green}=======================================================${plain}"
        echo
        echo -e "${yellow}安全提示：首次登录后请及时修改账号密码，并建议在面板设置里开启 HTTPS。${plain}"
        if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
            echo -e "${yellow}检测到 ufw 防火墙已启用，如无法访问面板请先放行端口：ufw allow ${XUI_PANEL_PORT}/tcp${plain}"
        fi
    )
else
    warn "未找到安装结果文件 ${RESULT_FILE}"
    warn "请执行 x-ui settings 查看当前面板地址、用户名与密码。"
fi
