#!/bin/bash
#
# GOST 一键部署管理脚本
# OneKey GOST Deployment Script
# 
# 项目地址: https://github.com/go-gost/gost (v3) / https://github.com/ginuerzh/gost (v2)
# 脚本版本: 2.0.1
# 支持系统: CentOS 7+, Debian 9+, Ubuntu 18.04+
#

# ==================== 全局变量 ====================
SCRIPT_VERSION="2.0.1"

# v2 默认版本与仓库
GOST_V2_DEFAULT_VERSION="2.12.0"
GOST_V2_REPO="ginuerzh/gost"

# v3 默认版本与仓库
GOST_V3_DEFAULT_VERSION="3.3.3"
GOST_V3_REPO="go-gost/gost"

# 通用路径（v2/v3 同路径互斥）
GOST_INSTALL_PATH="/usr/local/bin/gost"
GOST_CONFIG_DIR="/etc/gost"
GOST_RAW_CONFIG="${GOST_CONFIG_DIR}/rawconf"
GOST_VERSION_MARK="${GOST_CONFIG_DIR}/.major_version"
GOST_SERVICE_FILE="/etc/systemd/system/gost.service"
GOST_CERT_DIR="${HOME}/gost_cert"

# 内置 GitHub 加速镜像列表（按顺序尝试，失败自动回退直连）
GOST_MIRRORS=(
    "https://gh-proxy.org/"
    "https://gh-proxy.com/"
    "https://hk.gh-proxy.com/"
    "https://edgeone.gh-proxy.com/"
)

# 动态字段（根据 GOST_MAJOR 在 load_version_context 里赋值）
GOST_MAJOR=""          # 2 或 3
GOST_CONFIG_FILE=""    # v2: config.json   v3: gost.yml
GOST_GITHUB_REPO=""
GOST_DOWNLOAD_URL=""
GOST_DEFAULT_VERSION=""

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
PURPLE='\033[0;35m'
CYAN='\033[0;36m'
WHITE='\033[0;37m'
NC='\033[0m' # No Color
BOLD='\033[1m'

# ==================== 工具函数 ====================

print_info() {
    echo -e "${GREEN}[信息]${NC} $1"
}

print_warn() {
    echo -e "${YELLOW}[警告]${NC} $1"
}

print_error() {
    echo -e "${RED}[错误]${NC} $1"
}

print_success() {
    echo -e "${GREEN}[成功]${NC} $1"
}

print_line() {
    echo -e "${CYAN}────────────────────────────────────────────────────────${NC}"
}

print_header() {
    clear
    echo -e "${CYAN}"
    echo "╔══════════════════════════════════════════════════════════╗"
    echo "║                                                          ║"
    echo "║          GOST 一键部署管理脚本 v${SCRIPT_VERSION}                  ║"
    echo "║          OneKey GOST Deployment Script                   ║"
    echo "║                                                          ║"
    echo "╚══════════════════════════════════════════════════════════╝"
    echo -e "${NC}"
}

confirm() {
    local prompt="$1"
    local default="${2:-n}"
    local answer
    
    if [[ "$default" == "y" ]]; then
        prompt="$prompt [Y/n]: "
    else
        prompt="$prompt [y/N]: "
    fi
    
    read -r -p "$prompt" answer
    answer=${answer:-$default}
    
    [[ "$answer" =~ ^[Yy]$ ]]
}

# ==================== 版本上下文 ====================

# 根据 GOST_MAJOR(2/3) 设置对应的仓库、配置文件名、下载地址等
load_version_context() {
    case "$GOST_MAJOR" in
        2)
            GOST_GITHUB_REPO="$GOST_V2_REPO"
            GOST_DEFAULT_VERSION="$GOST_V2_DEFAULT_VERSION"
            GOST_CONFIG_FILE="${GOST_CONFIG_DIR}/config.json"
            ;;
        3)
            GOST_GITHUB_REPO="$GOST_V3_REPO"
            GOST_DEFAULT_VERSION="$GOST_V3_DEFAULT_VERSION"
            GOST_CONFIG_FILE="${GOST_CONFIG_DIR}/gost.yml"
            ;;
        *)
            # 尚未确定版本，暂不设置
            GOST_GITHUB_REPO=""
            GOST_DEFAULT_VERSION=""
            GOST_CONFIG_FILE=""
            return 1
            ;;
    esac
    GOST_DOWNLOAD_URL="https://github.com/${GOST_GITHUB_REPO}/releases/download"
    return 0
}

# 提取已安装 GOST 的纯版本号（兼容 "gost 2.12.0 (...)"、"gost v2.11.5"、"gost version 3.x.x"）
parse_gost_version_output() {
    local line="$1"
    local token
    token=$(printf '%s\n' "$line" | awk '{ if ($2 == "version") print $3; else print $2 }')
    token="${token#v}"
    token="${token#V}"
    printf '%s' "$token"
}

# 检测已安装的 GOST 主版本号（2 或 3）
detect_installed_major() {
    if [[ ! -f "$GOST_INSTALL_PATH" ]]; then
        echo ""
        return
    fi

    # 优先读取版本标记文件
    if [[ -f "$GOST_VERSION_MARK" ]]; then
        local m
        m=$(tr -d '[:space:]' < "$GOST_VERSION_MARK" 2>/dev/null)
        if [[ "$m" == "2" || "$m" == "3" ]]; then
            echo "$m"
            return
        fi
    fi

    # 仅从主版本 token 推断，避免误匹配括号内 Go 编译版本（如 go1.23.x 中的 "3."）
    local ver_output parsed_ver
    ver_output=$($GOST_INSTALL_PATH -V 2>&1 | head -n 1)
    parsed_ver=$(parse_gost_version_output "$ver_output")
    if [[ "$parsed_ver" == 3.* ]]; then
        echo "3"
    elif [[ "$parsed_ver" == 2.* ]]; then
        echo "2"
    else
        echo ""
    fi
}

# 持久化主版本号
mark_major_version() {
    mkdir -p "$GOST_CONFIG_DIR"
    echo "$1" > "$GOST_VERSION_MARK"
}

# ==================== 系统检测 ====================

check_root() {
    if [[ $EUID -ne 0 ]]; then
        print_error "此脚本需要 root 权限运行"
        print_info "请使用 sudo ./gost.sh 或切换到 root 用户"
        exit 1
    fi
}

check_system() {
    if [[ -f /etc/redhat-release ]]; then
        OS="centos"
        if command -v dnf >/dev/null 2>&1; then
            PM="dnf"
        else
            PM="yum"
        fi
    elif grep -qi "debian" /etc/os-release 2>/dev/null; then
        OS="debian"
        PM="apt-get"
    elif grep -qi "ubuntu" /etc/os-release 2>/dev/null; then
        OS="ubuntu"
        PM="apt-get"
    else
        print_error "不支持的操作系统"
        print_info "支持的系统: CentOS 7+, Debian 9+, Ubuntu 18.04+"
        exit 1
    fi
    print_info "检测到系统: ${OS}"
}

check_arch() {
    ARCH=$(uname -m)
    case $ARCH in
        x86_64)
            ARCH="amd64"
            ;;
        aarch64)
            ARCH="arm64"
            ;;
        armv7l)
            ARCH="armv7"
            ;;
        armv6l)
            ARCH="armv6"
            ;;
        armv5*)
            ARCH="armv5"
            ;;
        i386|i686)
            ARCH="386"
            ;;
        *)
            print_error "不支持的 CPU 架构: $ARCH"
            print_info "支持的架构: amd64, arm64, armv7, armv6, armv5, 386"
            exit 1
            ;;
    esac
    print_info "检测到架构: ${ARCH}"
}

install_dependencies() {
    local missing_pkgs=()
    local need_install=false

    command -v curl >/dev/null 2>&1 || { missing_pkgs+=("curl"); need_install=true; }
    command -v tar >/dev/null 2>&1 || { missing_pkgs+=("tar"); need_install=true; }
    command -v gzip >/dev/null 2>&1 || { missing_pkgs+=("gzip"); need_install=true; }

    if [[ "$need_install" == true ]]; then
        print_info "安装缺失依赖: ${missing_pkgs[*]}..."
        if [[ "$PM" == "apt-get" ]]; then
            apt-get update -qq > /dev/null 2>&1 || true
            apt-get install -y -qq "${missing_pkgs[@]}" ca-certificates > /dev/null 2>&1 || true
        elif [[ "$PM" == "dnf" ]] || [[ "$PM" == "yum" ]]; then
            "$PM" install -y -q "${missing_pkgs[@]}" ca-certificates > /dev/null 2>&1 || true
        fi
    fi

    # 校验核心工具是否可用（至少需具备 curl 或 wget，以及 tar 和 gzip）
    local still_missing=()
    if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
        still_missing+=("curl/wget")
    fi
    command -v tar >/dev/null 2>&1 || still_missing+=("tar")
    command -v gzip >/dev/null 2>&1 || still_missing+=("gzip")

    if [[ ${#still_missing[@]} -gt 0 ]]; then
        print_error "缺少必要依赖: ${still_missing[*]}，请手动安装后重试"
        return 1
    fi

    print_success "依赖检查通过"
    return 0
}

# ==================== 版本管理 ====================

normalize_version() {
    local ver="$1"
    ver=$(printf '%s' "$ver" | tr -d '[:space:]')
    ver="${ver#v}"
    ver="${ver#V}"
    printf '%s' "$ver"
}

is_valid_version() {
    local ver="$1"
    [[ "$ver" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)*([-.][0-9A-Za-z.]+)?$ ]]
}

get_latest_version() {
    local latest=""
    local location=""

    if command -v curl >/dev/null 2>&1; then
        # 优先通过 releases/latest 的 302 重定向获取最新版本号，避免触发 GitHub API 速率限制
        location=$(curl -fsSI --connect-timeout 10 --max-time 15 "https://github.com/${GOST_GITHUB_REPO}/releases/latest" 2>/dev/null \
            | tr -d '\r' | awk 'tolower($1)=="location:"{print $2; exit}')
        if [[ -n "$location" ]] && [[ "$location" == *"/releases/tag/"* ]]; then
            latest=$(normalize_version "${location##*/releases/tag/}")
        fi

        # 回退到 GitHub API
        if ! is_valid_version "$latest"; then
            latest=$(curl -fsSL --connect-timeout 10 --max-time 15 "https://api.github.com/repos/${GOST_GITHUB_REPO}/releases/latest" 2>/dev/null \
                | grep -m1 '"tag_name"' | sed -E 's/.*"v?([^"]+)".*/\1/')
            latest=$(normalize_version "$latest")
        fi
    fi

    if ! is_valid_version "$latest"; then
        latest="$GOST_DEFAULT_VERSION"
        print_warn "无法获取最新版本，使用默认版本: v${latest}" >&2
    fi

    echo "$latest"
}

get_installed_version() {
    if [[ -f "$GOST_INSTALL_PATH" ]]; then
        local ver_output
        ver_output=$($GOST_INSTALL_PATH -V 2>&1 | head -n 1)
        parse_gost_version_output "$ver_output"
    else
        echo ""
    fi
}

# ==================== 安装功能 ====================

normalize_mirror_prefix() {
    local prefix="$1"
    prefix=$(printf '%s' "$prefix" | tr -d '[:space:]')
    if [[ -n "$prefix" ]] && [[ "$prefix" != */ ]]; then
        prefix="${prefix}/"
    fi
    printf '%s' "$prefix"
}

download_file() {
    local url="$1"
    local output="$2"

    if command -v curl >/dev/null 2>&1; then
        curl -fL --connect-timeout 15 --max-time 180 --retry 2 --retry-delay 2 \
            --progress-bar -o "$output" "$url"
        return $?
    elif command -v wget >/dev/null 2>&1; then
        # 避免使用 --show-progress，兼容 CentOS 7 (wget 1.14) 及 BusyBox wget
        wget -T 15 -t 3 -O "$output" "$url"
        return $?
    else
        print_error "未找到 curl 或 wget，无法执行下载"
        return 1
    fi
}

verify_gost_binary() {
    local bin_path="$1"
    if [[ ! -s "$bin_path" ]]; then
        return 1
    fi

    # 校验 ELF 魔数，防止失效镜像返回 HTTP 200 HTML 页面导致误判成功
    if command -v od >/dev/null 2>&1; then
        local magic
        magic=$(od -An -tx1 -N4 "$bin_path" 2>/dev/null | tr -d ' \r\n')
        if [[ "$magic" != "7f454c46" ]]; then
            return 1
        fi
    fi

    chmod +x "$bin_path" 2>/dev/null || return 1
    return 0
}

try_download_gost_asset() {
    local version="$1"
    local mirror_prefix="$2"
    local work_dir="$3"
    local dest_bin="$4"

    local legacy_arch="$ARCH"
    if [[ "$ARCH" == "arm64" ]]; then
        # GOST v2.11.x 及更早版本中 ARM64 资产命名为 armv8
        legacy_arch="armv8"
    fi

    local tar_filename="gost_${version}_linux_${ARCH}.tar.gz"
    local gz_filename="gost-linux-${legacy_arch}-${version}.gz"
    local formats=()

    if [[ "$GOST_MAJOR" == "3" ]]; then
        formats=("tar")
    elif [[ "$version" =~ ^2\.([0-9]|1[01])(\.|$) ]]; then
        formats=("gz" "tar")
    else
        formats=("tar" "gz")
    fi

    local fmt
    for fmt in "${formats[@]}"; do
        rm -rf "${work_dir:?}/"* 2>/dev/null || true

        if [[ "$fmt" == "tar" ]]; then
            local raw_url="${GOST_DOWNLOAD_URL}/v${version}/${tar_filename}"
            local download_url="${mirror_prefix}${raw_url}"
            local archive_path="${work_dir}/${tar_filename}"

            print_info "下载地址: ${download_url}"
            local rc=0
            download_file "$download_url" "$archive_path" || rc=$?
            if [[ $rc -eq 0 ]]; then
                if tar -xzf "$archive_path" -C "$work_dir" 2>/dev/null; then
                    local extracted_bin=""
                    if [[ -f "${work_dir}/gost" ]]; then
                        extracted_bin="${work_dir}/gost"
                    else
                        extracted_bin=$(find "$work_dir" -maxdepth 2 -type f -name "gost" 2>/dev/null | head -n 1)
                    fi

                    if [[ -n "$extracted_bin" ]] && verify_gost_binary "$extracted_bin"; then
                        cp -f "$extracted_bin" "$dest_bin" && chmod +x "$dest_bin"
                        return 0
                    else
                        print_warn "下载文件校验失败，可能镜像返回了无效内容"
                        return 1
                    fi
                else
                    print_warn "压缩包解压失败，将尝试其他源"
                    return 1
                fi
            elif [[ $rc -ne 22 ]] && command -v curl >/dev/null 2>&1; then
                print_warn "当前下载源连接异常 (curl 退出码: ${rc})，切换下一候选源"
                return 1
            fi
        else
            local raw_url="${GOST_DOWNLOAD_URL}/v${version}/${gz_filename}"
            local download_url="${mirror_prefix}${raw_url}"
            local archive_path="${work_dir}/${gz_filename}"
            local extracted_bin="${work_dir}/gost-linux-${legacy_arch}-${version}"

            print_info "下载地址: ${download_url}"
            local rc=0
            download_file "$download_url" "$archive_path" || rc=$?
            if [[ $rc -eq 0 ]]; then
                if gunzip -f "$archive_path" 2>/dev/null && verify_gost_binary "$extracted_bin"; then
                    cp -f "$extracted_bin" "$dest_bin" && chmod +x "$dest_bin"
                    return 0
                else
                    print_warn "旧格式压缩包解压或校验失败，将尝试其他源"
                    return 1
                fi
            elif [[ $rc -ne 22 ]] && command -v curl >/dev/null 2>&1; then
                print_warn "当前下载源连接异常 (curl 退出码: ${rc})，切换下一候选源"
                return 1
            fi
        fi
    done

    return 1
}

download_gost() {
    local version
    version=$(normalize_version "$1")
    local use_mirror="$2"
    local custom_mirror="$3"
    local dest_bin="${4:-/tmp/gost}"

    if ! is_valid_version "$version"; then
        print_error "无效的版本号: $1"
        return 1
    fi

    local work_dir
    work_dir=$(mktemp -d /tmp/gost_download.XXXXXX) || {
        print_error "无法创建临时下载目录"
        return 1
    }

    local prefixes=()
    local normalized_custom=""

    if [[ -n "$custom_mirror" ]]; then
        normalized_custom=$(normalize_mirror_prefix "$custom_mirror")
        [[ -n "$normalized_custom" ]] && prefixes+=("$normalized_custom")
    elif [[ -n "${GOST_MIRROR:-}" ]]; then
        normalized_custom=$(normalize_mirror_prefix "$GOST_MIRROR")
        [[ -n "$normalized_custom" ]] && prefixes+=("$normalized_custom")
    fi

    if [[ "$use_mirror" == "y" ]]; then
        local m
        for m in "${GOST_MIRRORS[@]}"; do
            if [[ "$m" != "$normalized_custom" ]]; then
                prefixes+=("$m")
            fi
        done
    fi
    # 始终保留 GitHub 直连作为兜底源
    prefixes+=("")

    print_info "正在下载 GOST v${version} (${ARCH})..."

    local prefix
    for prefix in "${prefixes[@]}"; do
        if [[ -n "$prefix" ]]; then
            print_info "尝试镜像源: ${prefix}"
        else
            print_info "尝试 GitHub 直连下载..."
        fi

        if try_download_gost_asset "$version" "$prefix" "$work_dir" "$dest_bin"; then
            rm -rf "$work_dir"
            print_success "下载并校验完成"
            return 0
        fi
    done

    # 若用户初始选择直连且失败，提供一次切换镜像重试机会
    if [[ "$use_mirror" != "y" ]] && [[ -t 0 ]]; then
        echo ""
        print_warn "直连 GitHub 下载失败（国内网络访问 release-assets.githubusercontent.com 可能受限）"
        if confirm "是否尝试使用内置加速镜像重试?" "y"; then
            for prefix in "${GOST_MIRRORS[@]}"; do
                print_info "尝试镜像源: ${prefix}"
                if try_download_gost_asset "$version" "$prefix" "$work_dir" "$dest_bin"; then
                    rm -rf "$work_dir"
                    print_success "下载并校验完成"
                    return 0
                fi
            done
        fi
    fi

    rm -rf "$work_dir"
    print_error "下载失败，请检查网络连通性（github.com 与 release-assets.githubusercontent.com），或通过环境变量 GOST_MIRROR 指定可用代理前缀后重试"
    return 1
}

install_gost() {
    print_header
    print_line
    echo -e "${BOLD}安装 GOST (v${GOST_MAJOR})${NC}"
    print_line
    
    # 检查是否已安装
    local installed_ver installed_major
    installed_ver=$(get_installed_version)
    installed_major=$(detect_installed_major)

    if [[ -n "$installed_ver" ]]; then
        print_warn "检测到已安装 GOST v${installed_ver} (主版本 v${installed_major:-?})"
        if [[ -n "$installed_major" && "$installed_major" != "$GOST_MAJOR" ]]; then
            print_warn "当前菜单为 v${GOST_MAJOR}，将覆盖已有的 v${installed_major} 安装"
            print_warn "v2 和 v3 配置文件格式不兼容，建议先卸载旧版本或保留配置备份"
        fi
        if ! confirm "是否覆盖安装?"; then
            return
        fi
    fi
    
    check_system
    check_arch
    if ! install_dependencies; then
        print_error "依赖准备失败，终止安装"
        return 1
    fi
    
    # 获取版本
    echo ""
    print_info "正在获取最新版本信息..."
    local latest_ver
    latest_ver=$(get_latest_version)
    
    echo ""
    echo -e "可用版本 (GOST v${GOST_MAJOR}):"
    echo -e "  [1] 最新版本 v${latest_ver} ${GREEN}(推荐)${NC}"
    echo -e "  [2] 默认稳定版本 v${GOST_DEFAULT_VERSION}"
    echo -e "  [3] 自定义版本"
    echo ""
    read -r -p "请选择 [1-3] (默认: 1): " ver_choice
    ver_choice=${ver_choice:-1}
    
    local install_ver
    case $ver_choice in
        1) install_ver="$latest_ver" ;;
        2) install_ver="$GOST_DEFAULT_VERSION" ;;
        3)
            read -r -p "请输入版本号 (如 ${GOST_DEFAULT_VERSION}): " install_ver
            install_ver=$(normalize_version "$install_ver")
            if ! is_valid_version "$install_ver"; then
                print_error "无效的版本号，请输入类似 ${GOST_DEFAULT_VERSION} 的版本号"
                return 1
            fi
            ;;
        *) install_ver="$latest_ver" ;;
    esac
    
    # 下载源选择
    echo ""
    local use_mirror="n"
    local custom_mirror=""
    if confirm "是否使用国内镜像加速下载? (国内服务器推荐)"; then
        use_mirror="y"
        read -r -p "可选自定义镜像前缀 (直接回车使用内置镜像列表): " custom_mirror
    fi
    
    # 下载
    echo ""
    local staged_bin="/tmp/gost_new_$$"
    if ! download_gost "$install_ver" "$use_mirror" "$custom_mirror" "$staged_bin"; then
        rm -f "$staged_bin"
        print_error "安装失败"
        return 1
    fi

    # 停止可能存在的旧服务
    systemctl stop gost 2>/dev/null || true

    # 安装
    print_info "安装 GOST..."
    if ! mv -f "$staged_bin" "$GOST_INSTALL_PATH" || ! chmod +x "$GOST_INSTALL_PATH"; then
        rm -f "$staged_bin"
        print_error "写入 ${GOST_INSTALL_PATH} 失败"
        return 1
    fi
    
    # 创建配置目录
    mkdir -p "$GOST_CONFIG_DIR"

    # 记录主版本号
    mark_major_version "$GOST_MAJOR"
    
    # 创建原始配置文件并同步生成对应版本配置
    touch "$GOST_RAW_CONFIG"
    if [[ ! -f "$GOST_CONFIG_FILE" || -s "$GOST_RAW_CONFIG" ]]; then
        generate_config
    fi
    
    # 创建 systemd 服务
    create_service
    
    # 启用服务
    systemctl daemon-reload
    systemctl enable gost > /dev/null 2>&1
    
    echo ""
    print_line
    print_success "GOST v${install_ver} 安装成功!"
    print_line
    echo -e "  主版本:   v${GOST_MAJOR}"
    echo -e "  安装路径: ${GOST_INSTALL_PATH}"
    echo -e "  配置目录: ${GOST_CONFIG_DIR}"
    echo -e "  配置文件: ${GOST_CONFIG_FILE}"
    echo -e "  服务文件: ${GOST_SERVICE_FILE}"
    print_line
    echo ""
    print_info "使用 './gost.sh' 管理 GOST 服务和配置"
}

create_service() {
    local doc_url exec_cmd
    if [[ "$GOST_MAJOR" == "3" ]]; then
        doc_url="https://gost.run"
        # v3 使用 -C 加载 yaml/json 配置文件
        exec_cmd="${GOST_INSTALL_PATH} -C ${GOST_CONFIG_FILE}"
    else
        doc_url="https://v2.gost.run"
        exec_cmd="${GOST_INSTALL_PATH} -C ${GOST_CONFIG_FILE}"
    fi

    cat > "$GOST_SERVICE_FILE" << EOF
[Unit]
Description=GOST Proxy Service (v${GOST_MAJOR})
Documentation=${doc_url}
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=${exec_cmd}
Restart=always
RestartSec=5
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
    print_success "systemd 服务创建完成"
}

# ==================== 卸载功能 ====================

uninstall_gost() {
    print_header
    print_line
    echo -e "${BOLD}卸载 GOST (v${GOST_MAJOR})${NC}"
    print_line
    
    if [[ ! -f "$GOST_INSTALL_PATH" ]]; then
        print_warn "GOST 未安装"
        return
    fi
    
    echo ""
    print_warn "此操作将删除 GOST 及其所有配置文件"
    if ! confirm "确定要卸载吗?"; then
        print_info "取消卸载"
        return
    fi
    
    # 停止服务
    systemctl stop gost 2>/dev/null || true
    systemctl disable gost 2>/dev/null || true
    
    # 删除文件
    rm -f "$GOST_INSTALL_PATH"
    rm -f "$GOST_SERVICE_FILE"
    
    # 询问是否删除配置
    echo ""
    if confirm "是否同时删除配置文件?"; then
        rm -rf "$GOST_CONFIG_DIR"
        print_info "配置文件已删除"
    else
        print_info "配置文件已保留在 ${GOST_CONFIG_DIR}"
    fi
    
    # 询问是否删除证书
    if [[ -d "$GOST_CERT_DIR" ]]; then
        if confirm "是否删除证书文件?"; then
            rm -rf "$GOST_CERT_DIR"
            print_info "证书文件已删除"
        fi
    fi
    
    systemctl daemon-reload
    
    echo ""
    print_success "GOST 已成功卸载"
}

# ==================== 服务管理 ====================

start_gost() {
    if [[ ! -f "$GOST_INSTALL_PATH" ]]; then
        print_error "GOST 未安装，请先安装"
        return 1
    fi
    
    systemctl start gost
    sleep 1
    
    if systemctl is-active --quiet gost; then
        print_success "GOST 已启动"
    else
        print_error "GOST 启动失败"
        print_info "查看日志: journalctl -u gost -n 20"
    fi
}

stop_gost() {
    systemctl stop gost
    print_success "GOST 已停止"
}

restart_gost() {
    if [[ ! -f "$GOST_INSTALL_PATH" ]]; then
        print_error "GOST 未安装，请先安装"
        return 1
    fi

    local installed_major
    installed_major=$(detect_installed_major)
    if [[ -n "$installed_major" && "$installed_major" != "$GOST_MAJOR" ]]; then
        print_error "当前菜单模式为 v${GOST_MAJOR}，但已安装的是 GOST v${installed_major}"
        print_info "请先通过菜单 [14] 切回 v${installed_major}，或通过菜单 [1] 重新安装 GOST v${GOST_MAJOR}"
        return 1
    fi
    
    # 重新生成配置文件
    generate_config
    
    systemctl restart gost
    sleep 1
    
    if systemctl is-active --quiet gost; then
        print_success "GOST 已重启"
    else
        print_error "GOST 重启失败"
        print_info "查看日志: journalctl -u gost -n 20"
    fi
}

status_gost() {
    print_header
    print_line
    echo -e "${BOLD}GOST 状态${NC}"
    print_line
    
    # 版本信息
    local installed_ver
    installed_ver=$(get_installed_version)
    if [[ -n "$installed_ver" ]]; then
        echo -e "  版本: ${GREEN}v${installed_ver}${NC}"
    else
        echo -e "  版本: ${RED}未安装${NC}"
        return
    fi
    
    # 服务状态
    if systemctl is-active --quiet gost; then
        echo -e "  状态: ${GREEN}运行中${NC}"
    else
        echo -e "  状态: ${RED}已停止${NC}"
    fi
    
    # 开机自启
    if systemctl is-enabled --quiet gost 2>/dev/null; then
        echo -e "  开机自启: ${GREEN}已启用${NC}"
    else
        echo -e "  开机自启: ${YELLOW}未启用${NC}"
    fi
    
    # 配置数量
    local config_count=0
    if [[ -f "$GOST_RAW_CONFIG" ]]; then
        config_count=$(grep -c . "$GOST_RAW_CONFIG" 2>/dev/null || echo "0")
    fi
    echo -e "  转发规则: ${config_count} 条"
    
    print_line
    echo ""
    
    # 显示详细状态
    systemctl status gost --no-pager 2>/dev/null || true
}

show_logs() {
    print_header
    print_line
    echo -e "${BOLD}GOST 日志${NC}"
    print_line
    echo ""
    
    echo -e "显示最近 50 条日志 (按 Ctrl+C 退出实时查看)"
    echo ""
    
    journalctl -u gost -n 50 --no-pager
    
    echo ""
    if confirm "是否实时查看日志?"; then
        journalctl -u gost -f
    fi
}

# ==================== 配置管理 ====================

add_config() {
    print_header
    print_line
    echo -e "${BOLD}添加转发规则 (GOST v${GOST_MAJOR})${NC}"
    print_line
    echo ""
    echo -e "请选择配置类型:"
    echo ""
    echo -e "  ${GREEN}[1]${NC} TCP/UDP 端口转发 (不加密)"
    echo -e "      ${CYAN}说明: 将本机端口流量转发到目标地址${NC}"
    echo ""
    echo -e "  ${GREEN}[2]${NC} 加密隧道转发 (中转机)"
    if [[ "$GOST_MAJOR" == "3" ]]; then
        echo -e "      ${CYAN}说明: 加密流量后转发到落地机，支持 TLS/WS/WSS/gRPC/QUIC${NC}"
    else
        echo -e "      ${CYAN}说明: 加密流量后转发到落地机，支持 TLS/WS/WSS${NC}"
    fi
    echo ""
    echo -e "  ${GREEN}[3]${NC} 解密隧道接收 (落地机)"
    echo -e "      ${CYAN}说明: 接收并解密来自中转机的流量${NC}"
    echo ""
    echo -e "  ${GREEN}[4]${NC} HTTP/SOCKS5 代理服务"
    echo -e "      ${CYAN}说明: 在本机启动代理服务器${NC}"
    echo ""
    echo -e "  ${GREEN}[5]${NC} Shadowsocks 代理"
    echo -e "      ${CYAN}说明: 启动 Shadowsocks 服务${NC}"
    echo ""
    echo -e "  ${GREEN}[6]${NC} 负载均衡"
    echo -e "      ${CYAN}说明: 将流量分发到多个后端服务器${NC}"

    local max_choice=6
    if [[ "$GOST_MAJOR" == "3" ]]; then
        echo ""
        echo -e "  ${BOLD}━━ v3 独有协议 ━━${NC}"
        echo ""
        echo -e "  ${GREEN}[7]${NC} SNI 代理"
        echo -e "      ${CYAN}说明: 基于 TLS SNI 的透明转发，无需解密${NC}"
        echo ""
        echo -e "  ${GREEN}[8]${NC} 反向代理隧道 (内网穿透)"
        echo -e "      ${CYAN}说明: 将内网服务通过跳板机暴露到公网${NC}"
        max_choice=8
    fi

    echo ""
    echo -e "  ${GREEN}[0]${NC} 返回主菜单"
    echo ""
    print_line
    
    read -r -p "请选择 [0-${max_choice}]: " config_type
    
    case $config_type in
        1) add_forward_config ;;
        2) add_encrypt_config ;;
        3) add_decrypt_config ;;
        4) add_proxy_config ;;
        5) add_ss_config ;;
        6) add_loadbalance_config ;;
        7)
            if [[ "$GOST_MAJOR" == "3" ]]; then
                add_sni_config
            else
                print_error "无效选择"
            fi
            ;;
        8)
            if [[ "$GOST_MAJOR" == "3" ]]; then
                add_rtcp_config
            else
                print_error "无效选择"
            fi
            ;;
        0) return ;;
        *) print_error "无效选择" ;;
    esac
}

add_forward_config() {
    echo ""
    print_line
    echo -e "${BOLD}TCP/UDP 端口转发配置${NC}"
    print_line
    echo ""
    
    read -r -p "请输入本地监听端口: " local_port
    if ! [[ "$local_port" =~ ^[0-9]+$ ]] || [[ "$local_port" -lt 1 ]] || [[ "$local_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    read -r -p "请输入目标 IP 或域名: " target_ip
    if [[ -z "$target_ip" ]]; then
        print_error "目标地址不能为空"
        return
    fi
    
    read -r -p "请输入目标端口: " target_port
    if ! [[ "$target_port" =~ ^[0-9]+$ ]] || [[ "$target_port" -lt 1 ]] || [[ "$target_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    # 保存配置
    echo "forward/${local_port}#${target_ip}#${target_port}" >> "$GOST_RAW_CONFIG"
    
    # 重新生成配置并重启
    generate_config
    restart_gost
    
    echo ""
    print_success "端口转发配置已添加"
    echo -e "  本地端口 ${local_port} → ${target_ip}:${target_port}"
}

add_encrypt_config() {
    echo ""
    print_line
    echo -e "${BOLD}加密隧道转发配置 (中转机)${NC}"
    print_line
    echo ""
    
    echo -e "请选择加密类型:"
    echo -e "  [1] TLS 隧道"
    echo -e "  [2] WebSocket (WS) 隧道"
    echo -e "  [3] WebSocket + TLS (WSS) 隧道"
    local max_enc=3
    if [[ "$GOST_MAJOR" == "3" ]]; then
        echo -e "  [4] gRPC 隧道 ${GREEN}(v3)${NC}"
        echo -e "  [5] QUIC 隧道 ${GREEN}(v3, 基于 UDP)${NC}"
        max_enc=5
    fi
    echo ""
    read -r -p "请选择 [1-${max_enc}]: " encrypt_type
    
    local encrypt_name
    case $encrypt_type in
        1) encrypt_name="tls" ;;
        2) encrypt_name="ws" ;;
        3) encrypt_name="wss" ;;
        4)
            if [[ "$GOST_MAJOR" == "3" ]]; then
                encrypt_name="grpc"
            else
                print_error "无效选择"; return
            fi
            ;;
        5)
            if [[ "$GOST_MAJOR" == "3" ]]; then
                encrypt_name="quic"
            else
                print_error "无效选择"; return
            fi
            ;;
        *) print_error "无效选择"; return ;;
    esac
    
    read -r -p "请输入本地监听端口: " local_port
    if ! [[ "$local_port" =~ ^[0-9]+$ ]] || [[ "$local_port" -lt 1 ]] || [[ "$local_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    read -r -p "请输入落地机 IP 或域名: " target_ip
    if [[ -z "$target_ip" ]]; then
        print_error "目标地址不能为空"
        return
    fi
    
    read -r -p "请输入落地机端口: " target_port
    if ! [[ "$target_port" =~ ^[0-9]+$ ]] || [[ "$target_port" -lt 1 ]] || [[ "$target_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    local secure=""
    if [[ "$encrypt_name" == "tls" || "$encrypt_name" == "wss" || "$encrypt_name" == "grpc" || "$encrypt_name" == "quic" ]]; then
        if confirm "落地机是否使用自定义证书? (启用证书校验，落地机地址需填写与证书匹配的域名)"; then
            secure="?secure=true"
        fi
    fi
    
    # 保存配置
    echo "encrypt_${encrypt_name}/${local_port}#${target_ip}#${target_port}${secure}" >> "$GOST_RAW_CONFIG"
    
    generate_config
    restart_gost
    
    echo ""
    print_success "加密隧道配置已添加"
    echo -e "  本地端口 ${local_port} → relay+${encrypt_name}://${target_ip}:${target_port}"
}

add_decrypt_config() {
    echo ""
    print_line
    echo -e "${BOLD}解密隧道接收配置 (落地机)${NC}"
    print_line
    echo ""
    
    echo -e "请选择解密类型 (需与中转机对应):"
    echo -e "  [1] TLS 解密"
    echo -e "  [2] WebSocket (WS) 解密"
    echo -e "  [3] WebSocket + TLS (WSS) 解密"
    local max_dec=3
    if [[ "$GOST_MAJOR" == "3" ]]; then
        echo -e "  [4] gRPC 解密 ${GREEN}(v3)${NC}"
        echo -e "  [5] QUIC 解密 ${GREEN}(v3)${NC}"
        max_dec=5
    fi
    echo ""
    read -r -p "请选择 [1-${max_dec}]: " decrypt_type
    
    local decrypt_name
    case $decrypt_type in
        1) decrypt_name="tls" ;;
        2) decrypt_name="ws" ;;
        3) decrypt_name="wss" ;;
        4)
            if [[ "$GOST_MAJOR" == "3" ]]; then decrypt_name="grpc"; else print_error "无效选择"; return; fi
            ;;
        5)
            if [[ "$GOST_MAJOR" == "3" ]]; then decrypt_name="quic"; else print_error "无效选择"; return; fi
            ;;
        *) print_error "无效选择"; return ;;
    esac
    
    read -r -p "请输入监听端口: " local_port
    if ! [[ "$local_port" =~ ^[0-9]+$ ]] || [[ "$local_port" -lt 1 ]] || [[ "$local_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    read -r -p "请输入转发目标 IP (本机服务填 127.0.0.1): " target_ip
    if [[ -z "$target_ip" ]]; then
        print_error "目标地址不能为空"
        return
    fi
    
    read -r -p "请输入转发目标端口: " target_port
    if ! [[ "$target_port" =~ ^[0-9]+$ ]] || [[ "$target_port" -lt 1 ]] || [[ "$target_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    # 保存配置
    echo "decrypt_${decrypt_name}/${local_port}#${target_ip}#${target_port}" >> "$GOST_RAW_CONFIG"
    
    generate_config
    restart_gost
    
    echo ""
    print_success "解密隧道配置已添加"
    echo -e "  监听 relay+${decrypt_name}://:${local_port} → ${target_ip}:${target_port}"
}

add_proxy_config() {
    echo ""
    print_line
    echo -e "${BOLD}HTTP/SOCKS5 代理配置${NC}"
    print_line
    echo ""
    
    echo -e "请选择代理类型:"
    echo -e "  [1] HTTP 代理"
    echo -e "  [2] SOCKS5 代理"
    echo -e "  [3] HTTP + SOCKS5 (同端口)"
    echo ""
    read -r -p "请选择 [1-3]: " proxy_type
    
    local proxy_name
    case $proxy_type in
        1) proxy_name="http" ;;
        2) proxy_name="socks5" ;;
        3) proxy_name="auto" ;;
        *) print_error "无效选择"; return ;;
    esac
    
    read -r -p "请输入监听端口: " local_port
    if ! [[ "$local_port" =~ ^[0-9]+$ ]] || [[ "$local_port" -lt 1 ]] || [[ "$local_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    local auth=""
    if confirm "是否设置认证?"; then
        read -r -p "请输入用户名: " username
        read -r -s -p "请输入密码: " password
        echo ""
        if [[ "$username" == *"#"* ]] || [[ "$password" == *"#"* ]]; then
            print_error "用户名和密码不支持包含 '#' 字符"
            return
        fi
        auth="${username}:${password}@"
    fi

    local extra=""
    if [[ "$GOST_MAJOR" == "3" && "$proxy_name" == "socks5" ]]; then
        if confirm "是否允许反向隧道绑定 (BIND，用作 rtcp 跳板机时选 y)?"; then
            extra="bind=true"
        fi
    fi
    
    # 保存配置
    echo "proxy_${proxy_name}/${local_port}#${auth}#${extra}" >> "$GOST_RAW_CONFIG"
    
    generate_config
    restart_gost
    
    echo ""
    print_success "代理服务配置已添加"
    if [[ -n "$auth" ]]; then
        echo -e "  ${proxy_name}://${username}:****@:${local_port}"
    else
        echo -e "  ${proxy_name}://:${local_port}"
    fi
}

add_ss_config() {
    echo ""
    print_line
    echo -e "${BOLD}Shadowsocks 配置${NC}"
    print_line
    echo ""
    
    read -r -p "请输入监听端口: " local_port
    if ! [[ "$local_port" =~ ^[0-9]+$ ]] || [[ "$local_port" -lt 1 ]] || [[ "$local_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    read -r -s -p "请输入密码: " password
    echo ""
    
    if [[ -z "$password" ]]; then
        print_error "密码不能为空"
        return
    fi
    if [[ "$password" == *"#"* ]]; then
        print_error "密码不支持包含 '#' 字符"
        return
    fi
    
    echo ""
    echo -e "请选择加密方式:"
    echo -e "  [1] aes-256-gcm ${GREEN}(推荐)${NC}"
    echo -e "  [2] chacha20-ietf-poly1305 ${GREEN}(推荐)${NC}"
    echo -e "  [3] aes-128-gcm"
    echo -e "  [4] aes-256-cfb"
    echo -e "  [5] aes-128-cfb"
    echo -e "  [6] chacha20"
    echo ""
    read -r -p "请选择 [1-6] (默认: 1): " cipher_choice
    cipher_choice=${cipher_choice:-1}
    
    local cipher
    case $cipher_choice in
        1) cipher="aes-256-gcm" ;;
        2) cipher="chacha20-ietf-poly1305" ;;
        3) cipher="aes-128-gcm" ;;
        4) cipher="aes-256-cfb" ;;
        5) cipher="aes-128-cfb" ;;
        6) cipher="chacha20" ;;
        *) cipher="aes-256-gcm" ;;
    esac
    
    # 保存配置
    echo "ss/${local_port}#${cipher}#${password}" >> "$GOST_RAW_CONFIG"
    
    generate_config
    restart_gost
    
    echo ""
    print_success "Shadowsocks 配置已添加"
    echo -e "  ss://${cipher}:****@:${local_port}"
    
    # 获取公网 IP
    local public_ip
    public_ip=$(curl -s ifconfig.me 2>/dev/null || curl -s ip.sb 2>/dev/null || echo "YOUR_IP")
    
    # 生成分享链接
    local ss_link
    ss_link=$(echo -n "${cipher}:${password}@${public_ip}:${local_port}" | base64 -w 0 2>/dev/null || echo -n "${cipher}:${password}@${public_ip}:${local_port}" | base64)
    echo ""
    echo -e "  分享链接: ss://${ss_link}"
}

add_loadbalance_config() {
    echo ""
    print_line
    echo -e "${BOLD}负载均衡配置${NC}"
    print_line
    echo ""
    
    read -r -p "请输入本地监听端口: " local_port
    if ! [[ "$local_port" =~ ^[0-9]+$ ]] || [[ "$local_port" -lt 1 ]] || [[ "$local_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi
    
    echo ""
    echo -e "请选择负载均衡策略:"
    echo -e "  [1] round - 轮询"
    echo -e "  [2] random - 随机"
    echo -e "  [3] fifo - 顺序优先"
    echo ""
    read -r -p "请选择 [1-3] (默认: 1): " strategy_choice
    strategy_choice=${strategy_choice:-1}
    
    local strategy
    case $strategy_choice in
        1) strategy="round" ;;
        2) strategy="random" ;;
        3) strategy="fifo" ;;
        *) strategy="round" ;;
    esac
    
    echo ""
    echo -e "请输入后端服务器列表 (格式: IP:端口)"
    echo -e "输入空行结束"
    
    local servers=""
    local count=0
    while true; do
        read -r -p "服务器 $((count+1)): " server
        if [[ -z "$server" ]]; then
            if [[ $count -lt 2 ]]; then
                print_warn "至少需要 2 个后端服务器"
                continue
            fi
            break
        fi
        if [[ $count -gt 0 ]]; then
            servers="${servers},"
        fi
        servers="${servers}${server}"
        ((count++))
    done
    
    # 保存配置
    echo "lb_${strategy}/${local_port}#${servers}#" >> "$GOST_RAW_CONFIG"
    
    generate_config
    restart_gost
    
    echo ""
    print_success "负载均衡配置已添加"
    echo -e "  策略: ${strategy}"
    echo -e "  后端: ${servers}"
}

# ---------------- v3 独有配置函数 ----------------

add_sni_config() {
    echo ""
    print_line
    echo -e "${BOLD}SNI 代理配置 (v3)${NC}"
    print_line
    echo ""
    echo -e "${CYAN}说明: SNI 代理根据 TLS 握手中的 SNI 域名转发流量，不需要解密证书。${NC}"
    echo -e "${CYAN}      常用于 443 端口同时中转多个 HTTPS 站点。${NC}"
    echo ""

    read -r -p "请输入本地监听端口 (通常为 443): " local_port
    if ! [[ "$local_port" =~ ^[0-9]+$ ]] || [[ "$local_port" -lt 1 ]] || [[ "$local_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi

    # SNI 使用 param1/param2 留空
    echo "sni/${local_port}##" >> "$GOST_RAW_CONFIG"

    generate_config
    restart_gost

    echo ""
    print_success "SNI 代理配置已添加"
    echo -e "  监听端口: ${local_port}  (基于 SNI 域名透明转发)"
}

add_rtcp_config() {
    echo ""
    print_line
    echo -e "${BOLD}反向代理隧道配置 (v3)${NC}"
    print_line
    echo ""
    echo -e "${CYAN}说明: 在内网机器上运行本配置，通过公网跳板机暴露内网服务。${NC}"
    echo -e "${CYAN}典型场景: 家里内网 SSH 暴露到公网访问。${NC}"
    echo ""

    read -r -p "请输入跳板机上要监听的公网端口 (如 2222): " local_port
    if ! [[ "$local_port" =~ ^[0-9]+$ ]] || [[ "$local_port" -lt 1 ]] || [[ "$local_port" -gt 65535 ]]; then
        print_error "无效的端口号"
        return
    fi

    read -r -p "请输入内网目标服务地址 (如 127.0.0.1:22): " target
    if [[ -z "$target" ]]; then
        print_error "目标地址不能为空"
        return
    fi

    echo ""
    echo -e "请选择跳板机协议:"
    echo -e "  [1] SOCKS5"
    echo -e "  [2] Relay (GOST v3 原生)"
    echo ""
    read -r -p "请选择 [1-2] (默认: 1): " jp_choice
    jp_choice=${jp_choice:-1}

    local jump_proto
    case "$jp_choice" in
        1) jump_proto="socks5" ;;
        2) jump_proto="relay" ;;
        *) jump_proto="socks5" ;;
    esac

    read -r -p "请输入跳板机地址 (格式: IP:端口): " jump_addr
    if [[ -z "$jump_addr" ]]; then
        print_error "跳板机地址不能为空"
        return
    fi

    # rtcp/LOCAL_PORT#TARGET#JUMP_URL
    echo "rtcp/${local_port}#${target}#${jump_proto}://${jump_addr}" >> "$GOST_RAW_CONFIG"

    generate_config
    restart_gost

    echo ""
    print_success "反向代理隧道配置已添加"
    echo -e "  跳板机 :${local_port}  →  本机 ${target}"
    echo -e "  通过 ${jump_proto}://${jump_addr} 建立隧道"
    echo ""
    print_warn "注意: 跳板机必须运行 GOST 服务端并显式开启 BIND 权限，否则连接会被拒绝"
    print_info "      快速命令示例: gost -L \"${jump_proto}://:端口?bind=true\""
    print_info "      或在跳板机 gost.yml 中为 handler(type: ${jump_proto}) 配置 metadata: { bind: true }，listener.type 为 tcp"
}

show_config() {
    print_header
    print_line
    echo -e "${BOLD}当前配置列表${NC}"
    print_line
    
    if [[ ! -f "$GOST_RAW_CONFIG" ]] || [[ ! -s "$GOST_RAW_CONFIG" ]]; then
        echo ""
        print_warn "暂无配置"
        return
    fi
    
    echo ""
    printf "%-4s %-20s %-12s %-30s\n" "序号" "类型" "本地端口" "目标地址"
    print_line
    
    local i=1
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        
        local config_type="${line%%/*}"
        local rest="${line#*/}"
        local local_port="${rest%%#*}"
        rest="${rest#*#}"
        local target="${rest%%#*}"
        local extra="${rest#*#}"
        
        local type_display
        case $config_type in
            forward) type_display="端口转发" ;;
            encrypt_tls) type_display="TLS加密隧道" ;;
            encrypt_ws) type_display="WS加密隧道" ;;
            encrypt_wss) type_display="WSS加密隧道" ;;
            encrypt_grpc) type_display="gRPC加密隧道" ;;
            encrypt_quic) type_display="QUIC加密隧道" ;;
            decrypt_tls) type_display="TLS解密" ;;
            decrypt_ws) type_display="WS解密" ;;
            decrypt_wss) type_display="WSS解密" ;;
            decrypt_grpc) type_display="gRPC解密" ;;
            decrypt_quic) type_display="QUIC解密" ;;
            proxy_http) type_display="HTTP代理" ;;
            proxy_socks5) type_display="SOCKS5代理" ;;
            proxy_auto) type_display="HTTP/SOCKS5" ;;
            ss) type_display="Shadowsocks" ;;
            lb_*) type_display="负载均衡" ;;
            sni) type_display="SNI代理" ;;
            rtcp) type_display="反向隧道" ;;
            *) type_display="$config_type" ;;
        esac
        
        local target_display
        if [[ "$config_type" == "ss" ]]; then
            target_display="${target}:****"
        elif [[ "$config_type" == proxy_* ]]; then
            if [[ -n "$target" ]]; then
                target_display="认证: ${target%%:*}"
            else
                target_display="无认证"
            fi
        elif [[ "$config_type" == lb_* ]]; then
            target_display="${target}"
        elif [[ "$config_type" == "sni" ]]; then
            target_display="SNI 透明转发"
        elif [[ "$config_type" == "rtcp" ]]; then
            target_display="${target} via ${extra}"
        else
            target_display="${target}:${extra%%\?*}"
        fi
        
        printf "%-4s %-20s %-12s %-30s\n" "[$i]" "$type_display" "$local_port" "$target_display"
        ((i++))
    done < "$GOST_RAW_CONFIG"
    
    print_line
    echo ""
}

delete_config() {
    show_config
    
    if [[ ! -f "$GOST_RAW_CONFIG" ]] || [[ ! -s "$GOST_RAW_CONFIG" ]]; then
        return
    fi
    
    local total
    total=$(grep -c . "$GOST_RAW_CONFIG" 2>/dev/null || echo "0")
    
    if [[ "$total" -eq 0 ]]; then
        return
    fi
    
    read -r -p "请输入要删除的配置序号 (1-${total}): " del_num
    
    if ! [[ "$del_num" =~ ^[0-9]+$ ]] || [[ "$del_num" -lt 1 ]] || [[ "$del_num" -gt "$total" ]]; then
        print_error "无效的序号"
        return
    fi
    
    # 按非空行序号删除，与 show_config 展示的编号保持一致
    local tmp_raw="/tmp/gost_rawconf_$$"
    awk -v target="$del_num" 'NF > 0 { count++; if (count == target) next; print }' "$GOST_RAW_CONFIG" > "$tmp_raw" \
        && mv -f "$tmp_raw" "$GOST_RAW_CONFIG"
    
    generate_config
    restart_gost
    
    print_success "配置已删除"
}

# ==================== 配置生成 ====================

json_escape() {
    local str="$1"
    str="${str//\\/\\\\}"
    str="${str//\"/\\\"}"
    printf '%s' "$str"
}

yaml_escape() {
    json_escape "$1"
}

generate_config() {
    if [[ "$GOST_MAJOR" == "3" ]]; then
        generate_config_v3
    else
        generate_config_v2
    fi
}

generate_config_v2() {
    # 如果原始配置文件不存在或为空，生成空配置
    if [[ ! -f "$GOST_RAW_CONFIG" ]] || [[ ! -s "$GOST_RAW_CONFIG" ]]; then
        cat > "$GOST_CONFIG_FILE" << 'EOF'
{
    "Debug": false,
    "Retries": 3,
    "ServeNodes": [],
    "ChainNodes": [],
    "Routes": []
}
EOF
        return
    fi
    
    # 临时文件
    local tmp_serve="/tmp/gost_serve_$$"
    local tmp_routes="/tmp/gost_routes_$$"
    
    > "$tmp_serve"
    > "$tmp_routes"
    
    local serve_count=0
    local route_count=0
    
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        
        local config_type="${line%%/*}"
        local rest="${line#*/}"
        local local_port="${rest%%#*}"
        rest="${rest#*#}"
        local param1="${rest%%#*}"
        local param2="${rest#*#}"
        
        case $config_type in
            forward)
                # TCP/UDP 端口转发
                local escaped_target
                escaped_target=$(json_escape "${param1}:${param2}")
                if [[ $serve_count -gt 0 ]]; then
                    echo "," >> "$tmp_serve"
                fi
                echo "        \"tcp://:${local_port}/${escaped_target}\"," >> "$tmp_serve"
                echo -n "        \"udp://:${local_port}/${escaped_target}\"" >> "$tmp_serve"
                ((serve_count++))
                ;;
            
            encrypt_tls|encrypt_ws|encrypt_wss)
                # 加密隧道 - 需要使用 Routes
                local transport="${config_type#encrypt_}"
                local secure_param=""
                if [[ "$param2" == *"secure=true"* ]]; then
                    secure_param="?secure=true"
                    param2="${param2%%\?*}"
                fi
                local escaped_chain
                escaped_chain=$(json_escape "relay+${transport}://${param1}:${param2}${secure_param}")
                
                if [[ $route_count -gt 0 ]]; then
                    echo "," >> "$tmp_routes"
                fi
                cat >> "$tmp_routes" << EOF
        {
            "Retries": 3,
            "ServeNodes": [
                "tcp://:${local_port}",
                "udp://:${local_port}"
            ],
            "ChainNodes": [
                "${escaped_chain}"
            ]
        }
EOF
                ((route_count++))
                ;;
            
            decrypt_tls|decrypt_ws|decrypt_wss)
                # 解密隧道
                local transport="${config_type#decrypt_}"
                local cert_param=""
                if [[ "$transport" != "ws" ]] && [[ -f "${GOST_CERT_DIR}/cert.pem" ]] && [[ -f "${GOST_CERT_DIR}/key.pem" ]]; then
                    cert_param="?cert=${GOST_CERT_DIR}/cert.pem&key=${GOST_CERT_DIR}/key.pem"
                fi
                local escaped_node
                escaped_node=$(json_escape "relay+${transport}://:${local_port}/${param1}:${param2}${cert_param}")
                
                if [[ $serve_count -gt 0 ]]; then
                    echo "," >> "$tmp_serve"
                fi
                echo -n "        \"${escaped_node}\"" >> "$tmp_serve"
                ((serve_count++))
                ;;
            
            proxy_http)
                local escaped_auth
                escaped_auth=$(json_escape "$param1")
                if [[ $serve_count -gt 0 ]]; then
                    echo "," >> "$tmp_serve"
                fi
                if [[ -n "$param1" ]]; then
                    echo -n "        \"http://${escaped_auth}:${local_port}\"" >> "$tmp_serve"
                else
                    echo -n "        \"http://:${local_port}\"" >> "$tmp_serve"
                fi
                ((serve_count++))
                ;;
            
            proxy_socks5)
                local escaped_auth
                escaped_auth=$(json_escape "$param1")
                if [[ $serve_count -gt 0 ]]; then
                    echo "," >> "$tmp_serve"
                fi
                if [[ -n "$param1" ]]; then
                    echo -n "        \"socks5://${escaped_auth}:${local_port}\"" >> "$tmp_serve"
                else
                    echo -n "        \"socks5://:${local_port}\"" >> "$tmp_serve"
                fi
                ((serve_count++))
                ;;
            
            proxy_auto)
                local escaped_auth
                escaped_auth=$(json_escape "$param1")
                if [[ $serve_count -gt 0 ]]; then
                    echo "," >> "$tmp_serve"
                fi
                if [[ -n "$param1" ]]; then
                    echo -n "        \"${escaped_auth}:${local_port}\"" >> "$tmp_serve"
                else
                    echo -n "        \":${local_port}\"" >> "$tmp_serve"
                fi
                ((serve_count++))
                ;;
            
            ss)
                local escaped_ss
                escaped_ss=$(json_escape "ss://${param1}:${param2}@:${local_port}")
                if [[ $serve_count -gt 0 ]]; then
                    echo "," >> "$tmp_serve"
                fi
                echo -n "        \"${escaped_ss}\"" >> "$tmp_serve"
                ((serve_count++))
                ;;
            
            lb_*)
                # 负载均衡
                local strategy="${config_type#lb_}"
                local servers="$param1"
                
                if [[ $route_count -gt 0 ]]; then
                    echo "," >> "$tmp_routes"
                fi
                
                cat >> "$tmp_routes" << EOF
        {
            "Retries": 3,
            "ServeNodes": [
                "tcp://:${local_port}?ip=${servers}&strategy=${strategy}",
                "udp://:${local_port}?ip=${servers}&strategy=${strategy}"
            ]
        }
EOF
                ((route_count++))
                ;;
        esac
        
    done < "$GOST_RAW_CONFIG"
    
    # 生成最终配置文件
    cat > "$GOST_CONFIG_FILE" << EOF
{
    "Debug": false,
    "Retries": 3,
    "ServeNodes": [
EOF
    
    if [[ -s "$tmp_serve" ]]; then
        cat "$tmp_serve" >> "$GOST_CONFIG_FILE"
        echo "" >> "$GOST_CONFIG_FILE"
    fi
    
    cat >> "$GOST_CONFIG_FILE" << EOF
    ],
    "ChainNodes": [],
    "Routes": [
EOF
    
    if [[ -s "$tmp_routes" ]]; then
        cat "$tmp_routes" >> "$GOST_CONFIG_FILE"
    fi
    
    cat >> "$GOST_CONFIG_FILE" << EOF
    ]
}
EOF
    
    # 清理临时文件
    rm -f "$tmp_serve" "$tmp_routes"
}

# -------------------- v3 YAML 配置生成 --------------------

generate_config_v3() {
    local tmp_services="/tmp/gost_services_$$"
    local tmp_chains="/tmp/gost_chains_$$"
    : > "$tmp_services"
    : > "$tmp_chains"

    local idx=0
    local has_chain_for_cert=0

    # 证书文件路径（v3 需要写到 listener.tls 里）
    local cert_file="${GOST_CERT_DIR}/cert.pem"
    local key_file="${GOST_CERT_DIR}/key.pem"
    local has_cert=0
    if [[ -f "$cert_file" && -f "$key_file" ]]; then
        has_cert=1
    fi

    if [[ -f "$GOST_RAW_CONFIG" && -s "$GOST_RAW_CONFIG" ]]; then
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue

            local config_type="${line%%/*}"
            local rest="${line#*/}"
            local local_port="${rest%%#*}"
            rest="${rest#*#}"
            local param1="${rest%%#*}"
            local param2="${rest#*#}"

            local svc_name="svc-${idx}"
            local chain_name="chain-${idx}"

            case "$config_type" in
                forward)
                    # TCP + UDP 端口转发
                    local escaped_target
                    escaped_target=$(yaml_escape "${param1}:${param2}")
                    cat >> "$tmp_services" << EOF
- name: ${svc_name}-tcp
  addr: ":${local_port}"
  handler:
    type: tcp
  listener:
    type: tcp
  forwarder:
    nodes:
    - name: target-0
      addr: "${escaped_target}"
- name: ${svc_name}-udp
  addr: ":${local_port}"
  handler:
    type: udp
  listener:
    type: udp
  forwarder:
    nodes:
    - name: target-0
      addr: "${escaped_target}"
EOF
                    ;;

                encrypt_tls|encrypt_ws|encrypt_wss|encrypt_grpc|encrypt_quic)
                    # 中转机：入口监听 TCP + UDP 原始流量，通过转发链经 relay+${transport} 发往落地机
                    local transport="${config_type#encrypt_}"
                    local dialer_type="$transport"
                    local enable_secure=0
                    if [[ "$param2" == *"secure=true"* ]]; then
                        enable_secure=1
                        param2="${param2%%\?*}"
                    fi
                    local escaped_host escaped_addr
                    escaped_host=$(yaml_escape "${param1}")
                    escaped_addr=$(yaml_escape "${param1}:${param2}")

                    cat >> "$tmp_services" << EOF
- name: ${svc_name}-tcp
  addr: ":${local_port}"
  handler:
    type: tcp
    chain: ${chain_name}
  listener:
    type: tcp
- name: ${svc_name}-udp
  addr: ":${local_port}"
  handler:
    type: udp
    chain: ${chain_name}
  listener:
    type: udp
EOF

                    {
                        echo "- name: ${chain_name}"
                        echo "  hops:"
                        echo "  - name: hop-0"
                        echo "    nodes:"
                        echo "    - name: node-0"
                        echo "      addr: \"${escaped_addr}\""
                        echo "      connector:"
                        echo "        type: relay"
                        echo "      dialer:"
                        echo "        type: ${dialer_type}"
                        if [[ "$dialer_type" == "grpc" ]]; then
                            # GOST v3 gRPC 默认为明文(insecure: true)，显式关闭以启用 TLS 加密
                            echo "        metadata:"
                            echo "          insecure: \"false\""
                        fi
                        if [[ "$enable_secure" == "1" ]]; then
                            echo "        tls:"
                            echo "          secure: true"
                            echo "          serverName: \"${escaped_host}\""
                        fi
                    } >> "$tmp_chains"
                    ;;

                decrypt_tls|decrypt_ws|decrypt_wss|decrypt_grpc|decrypt_quic)
                    # 落地机：relay handler + 对应 listener + forwarder
                    local transport="${config_type#decrypt_}"
                    local listener_type="$transport"
                    local escaped_target escaped_cert escaped_key
                    escaped_target=$(yaml_escape "${param1}:${param2}")
                    escaped_cert=$(yaml_escape "${cert_file}")
                    escaped_key=$(yaml_escape "${key_file}")

                    cat >> "$tmp_services" << EOF
- name: ${svc_name}
  addr: ":${local_port}"
  handler:
    type: relay
  listener:
    type: ${listener_type}
EOF
                    if [[ "$transport" == "grpc" ]]; then
                        cat >> "$tmp_services" << 'EOF'
    metadata:
      insecure: "false"
EOF
                    fi
                    if [[ "$has_cert" == "1" && ( "$transport" == "tls" || "$transport" == "wss" || "$transport" == "grpc" || "$transport" == "quic" ) ]]; then
                        cat >> "$tmp_services" << EOF
    tls:
      certFile: "${escaped_cert}"
      keyFile: "${escaped_key}"
EOF
                    fi
                    cat >> "$tmp_services" << EOF
  forwarder:
    nodes:
    - name: target-0
      addr: "${escaped_target}"
EOF
                    ;;

                proxy_http|proxy_socks5|proxy_auto)
                    local handler_type
                    case "$config_type" in
                        proxy_http) handler_type="http" ;;
                        proxy_socks5) handler_type="socks5" ;;
                        proxy_auto) handler_type="auto" ;;
                    esac

                    cat >> "$tmp_services" << EOF
- name: ${svc_name}
  addr: ":${local_port}"
  handler:
    type: ${handler_type}
EOF
                    if [[ -n "$param1" && "$param1" == *:* ]]; then
                        local u="${param1%%:*}"
                        local p="${param1#*:}"
                        p="${p%@}"
                        local escaped_u escaped_p
                        escaped_u=$(yaml_escape "$u")
                        escaped_p=$(yaml_escape "$p")
                        cat >> "$tmp_services" << EOF
    auth:
      username: "${escaped_u}"
      password: "${escaped_p}"
EOF
                    fi
                    if [[ "$config_type" == "proxy_socks5" && "$param2" == *"bind=true"* ]]; then
                        cat >> "$tmp_services" << 'EOF'
    metadata:
      bind: true
EOF
                    fi
                    cat >> "$tmp_services" << EOF
  listener:
    type: tcp
EOF
                    ;;

                ss)
                    # GOST v3 Shadowsocks: 加密算法写在 auth.username，密码写在 auth.password
                    local escaped_cipher escaped_pwd
                    escaped_cipher=$(yaml_escape "${param1}")
                    escaped_pwd=$(yaml_escape "${param2}")
                    cat >> "$tmp_services" << EOF
- name: ${svc_name}
  addr: ":${local_port}"
  handler:
    type: ss
    auth:
      username: "${escaped_cipher}"
      password: "${escaped_pwd}"
  listener:
    type: tcp
- name: ${svc_name}-udp
  addr: ":${local_port}"
  handler:
    type: ssu
    auth:
      username: "${escaped_cipher}"
      password: "${escaped_pwd}"
  listener:
    type: udp
EOF
                    ;;

                lb_*)
                    # 负载均衡: forwarder.nodes 列表 + selector
                    local strategy="${config_type#lb_}"
                    local servers="$param1"
                    local node_yaml=""
                    local n=0
                    IFS=',' read -ra arr <<< "$servers"
                    for s in "${arr[@]}"; do
                        local escaped_s
                        escaped_s=$(yaml_escape "$s")
                        node_yaml+="    - name: target-${n}
      addr: \"${escaped_s}\"
"
                        n=$((n + 1))
                    done

                    cat >> "$tmp_services" << EOF
- name: ${svc_name}-tcp
  addr: ":${local_port}"
  handler:
    type: tcp
  listener:
    type: tcp
  forwarder:
    nodes:
${node_yaml%$'\n'}
    selector:
      strategy: ${strategy}
      maxFails: 1
      failTimeout: 30s
- name: ${svc_name}-udp
  addr: ":${local_port}"
  handler:
    type: udp
  listener:
    type: udp
  forwarder:
    nodes:
${node_yaml%$'\n'}
    selector:
      strategy: ${strategy}
      maxFails: 1
      failTimeout: 30s
EOF
                    ;;

                sni)
                    # SNI 代理 (v3 独有)：handler=sni
                    # param1=无（留空），param2=未使用
                    cat >> "$tmp_services" << EOF
- name: ${svc_name}
  addr: ":${local_port}"
  handler:
    type: sni
  listener:
    type: tcp
EOF
                    ;;

                rtcp)
                    # 反向 TCP 隧道 (v3 独有)
                    # param1=目标本地服务(如 127.0.0.1:22)  param2=跳板节点(如 socks5://1.2.3.4:1080)
                    local jump_addr="${param2#*://}"
                    local jump_proto="${param2%%://*}"
                    local escaped_target escaped_jump
                    escaped_target=$(yaml_escape "${param1}")
                    escaped_jump=$(yaml_escape "${jump_addr}")
                    cat >> "$tmp_services" << EOF
- name: ${svc_name}
  addr: ":${local_port}"
  handler:
    type: rtcp
  listener:
    type: rtcp
    chain: ${chain_name}
  forwarder:
    nodes:
    - name: target-0
      addr: "${escaped_target}"
EOF
                    {
                        echo "- name: ${chain_name}"
                        echo "  hops:"
                        echo "  - name: hop-0"
                        echo "    nodes:"
                        echo "    - name: node-0"
                        echo "      addr: \"${escaped_jump}\""
                        echo "      connector:"
                        echo "        type: ${jump_proto}"
                        echo "      dialer:"
                        echo "        type: tcp"
                    } >> "$tmp_chains"
                    ;;
            esac

            idx=$((idx + 1))
        done < "$GOST_RAW_CONFIG"
    fi

    # 组装最终 YAML
    {
        echo "# GOST v3 configuration (auto-generated by gost.sh)"
        echo "# Do not edit by hand. Use the script menu to manage rules."
        echo ""

        if [[ -s "$tmp_services" ]]; then
            echo "services:"
            cat "$tmp_services"
        else
            echo "services: []"
        fi

        echo ""

        if [[ -s "$tmp_chains" ]]; then
            echo "chains:"
            cat "$tmp_chains"
        else
            echo "chains: []"
        fi

        echo ""
        echo "log:"
        echo "  level: info"
        echo "  format: text"
    } > "$GOST_CONFIG_FILE"

    rm -f "$tmp_services" "$tmp_chains"
}

# ==================== 高级功能 ====================

manage_cert() {
    print_header
    print_line
    echo -e "${BOLD}TLS 证书管理${NC}"
    print_line
    echo ""
    echo -e "  [1] ACME 自动申请证书 (需要域名)"
    echo -e "  [2] 手动上传证书"
    echo -e "  [3] 查看当前证书"
    echo -e "  [4] 删除证书"
    echo -e "  [0] 返回"
    echo ""
    print_line
    
    read -r -p "请选择 [0-4]: " cert_choice
    
    case $cert_choice in
        1) acme_cert ;;
        2) manual_cert ;;
        3) show_cert ;;
        4) delete_cert ;;
        0) return ;;
        *) print_error "无效选择" ;;
    esac
}

acme_cert() {
    echo ""
    print_info "ACME 证书申请"
    echo ""
    
    read -r -p "请输入域名: " domain
    if [[ -z "$domain" ]]; then
        print_error "域名不能为空"
        return
    fi
    
    read -r -p "请输入邮箱 (用于证书注册和通知): " email
    if [[ -z "$email" ]]; then
        print_error "邮箱不能为空"
        return
    fi
    
    # 安装依赖
    if [[ "$PM" == "apt-get" ]]; then
        apt-get install -y -qq socat curl > /dev/null 2>&1 || true
    elif [[ "$PM" == "dnf" ]] || [[ "$PM" == "yum" ]]; then
        "$PM" install -y -q socat curl > /dev/null 2>&1 || true
    fi
    
    # 安装 acme.sh
    if [[ ! -f "${HOME}/.acme.sh/acme.sh" ]]; then
        print_info "安装 acme.sh..."
        if ! curl -fsSL --connect-timeout 15 https://get.acme.sh | sh -s email="$email"; then
            print_error "acme.sh 安装失败"
            return
        fi
    fi
    
    echo ""
    echo -e "请选择验证方式:"
    echo -e "  [1] HTTP 验证 (需要 80 端口可用)"
    echo -e "  [2] Cloudflare DNS 验证"
    echo ""
    read -r -p "请选择 [1-2]: " verify_method
    
    mkdir -p "$GOST_CERT_DIR"
    
    case $verify_method in
        1)
            print_info "使用 HTTP 验证申请证书..."
            print_warn "请确保 80 端口未被占用"
            
            if "${HOME}/.acme.sh/acme.sh" --issue -d "$domain" --standalone \
                --keylength ec-256 --force; then
                
                "${HOME}/.acme.sh/acme.sh" --installcert -d "$domain" \
                    --cert-file "${GOST_CERT_DIR}/cert.pem" \
                    --key-file "${GOST_CERT_DIR}/key.pem" \
                    --fullchain-file "${GOST_CERT_DIR}/fullchain.pem" \
                    --ecc --force
                
                print_success "证书申请成功!"
                echo -e "  证书目录: ${GOST_CERT_DIR}"
            else
                print_error "证书申请失败"
                return
            fi
            ;;
        2)
            read -r -p "请输入 Cloudflare API Key: " cf_key
            read -r -p "请输入 Cloudflare Email: " cf_email
            
            export CF_Key="$cf_key"
            export CF_Email="$cf_email"
            
            print_info "使用 Cloudflare DNS 验证申请证书..."
            
            if "${HOME}/.acme.sh/acme.sh" --issue -d "$domain" --dns dns_cf \
                --keylength ec-256 --force; then
                
                "${HOME}/.acme.sh/acme.sh" --installcert -d "$domain" \
                    --cert-file "${GOST_CERT_DIR}/cert.pem" \
                    --key-file "${GOST_CERT_DIR}/key.pem" \
                    --fullchain-file "${GOST_CERT_DIR}/fullchain.pem" \
                    --ecc --force
                
                print_success "证书申请成功!"
                echo -e "  证书目录: ${GOST_CERT_DIR}"
            else
                print_error "证书申请失败"
                return
            fi
            ;;
        *)
            print_error "无效选择"
            return
            ;;
    esac
    
    if [[ -f "${GOST_CERT_DIR}/cert.pem" ]]; then
        print_info "重启 GOST 以应用证书..."
        generate_config
        restart_gost
    fi
}

manual_cert() {
    echo ""
    print_info "手动上传证书"
    echo ""
    
    mkdir -p "$GOST_CERT_DIR"
    
    echo -e "请将证书文件上传到以下位置:"
    echo -e "  证书文件: ${GOST_CERT_DIR}/cert.pem"
    echo -e "  私钥文件: ${GOST_CERT_DIR}/key.pem"
    echo ""
    print_info "上传完成后，重启 GOST 即可生效"
}

show_cert() {
    echo ""
    if [[ -f "${GOST_CERT_DIR}/cert.pem" ]]; then
        print_info "当前证书信息:"
        openssl x509 -in "${GOST_CERT_DIR}/cert.pem" -noout -subject -dates 2>/dev/null || echo "无法读取证书信息"
    else
        print_warn "未配置自定义证书"
    fi
}

delete_cert() {
    if [[ -d "$GOST_CERT_DIR" ]]; then
        if confirm "确定要删除证书吗?"; then
            rm -rf "$GOST_CERT_DIR"
            print_success "证书已删除"
            generate_config
            restart_gost
        fi
    else
        print_warn "未配置自定义证书"
    fi
}

manage_cron() {
    print_header
    print_line
    echo -e "${BOLD}定时重启设置${NC}"
    print_line
    echo ""
    echo -e "  [1] 添加定时重启任务"
    echo -e "  [2] 查看当前定时任务"
    echo -e "  [3] 删除定时重启任务"
    echo -e "  [0] 返回"
    echo ""
    print_line
    
    read -r -p "请选择 [0-3]: " cron_choice
    
    case $cron_choice in
        1)
            echo ""
            echo -e "请选择重启周期:"
            echo -e "  [1] 每 N 小时重启"
            echo -e "  [2] 每天固定时间重启"
            echo ""
            read -r -p "请选择 [1-2]: " period_type
            
            case $period_type in
                1)
                    read -r -p "每几小时重启一次: " hours
                    if [[ "$hours" =~ ^[0-9]+$ ]] && [[ "$hours" -ge 1 ]] && [[ "$hours" -le 23 ]]; then
                        (crontab -l 2>/dev/null | grep -v "gost"; echo "0 */${hours} * * * systemctl restart gost") | crontab -
                        print_success "已设置每 ${hours} 小时重启"
                    else
                        print_error "无效的小时数"
                    fi
                    ;;
                2)
                    read -r -p "每天几点重启 (0-23): " hour
                    if [[ "$hour" =~ ^[0-9]+$ ]] && [[ "$hour" -ge 0 ]] && [[ "$hour" -le 23 ]]; then
                        (crontab -l 2>/dev/null | grep -v "gost"; echo "0 ${hour} * * * systemctl restart gost") | crontab -
                        print_success "已设置每天 ${hour}:00 重启"
                    else
                        print_error "无效的小时数"
                    fi
                    ;;
                *)
                    print_error "无效选择"
                    ;;
            esac
            ;;
        2)
            echo ""
            print_info "当前 GOST 相关定时任务:"
            crontab -l 2>/dev/null | grep "gost" || echo "无定时任务"
            ;;
        3)
            crontab -l 2>/dev/null | grep -v "gost" | crontab -
            print_success "定时重启任务已删除"
            ;;
        0)
            return
            ;;
        *)
            print_error "无效选择"
            ;;
    esac
}

# ==================== 更新功能 ====================

update_gost() {
    print_header
    print_line
    echo -e "${BOLD}更新 GOST (v${GOST_MAJOR})${NC}"
    print_line
    
    local installed_ver
    installed_ver=$(get_installed_version)
    
    if [[ -z "$installed_ver" ]]; then
        print_error "GOST 未安装"
        return
    fi
    
    echo ""
    print_info "当前版本: v${installed_ver}"
    print_info "正在检查最新版本..."
    
    local latest_ver
    latest_ver=$(get_latest_version)
    
    echo -e "最新版本: v${latest_ver}"
    echo ""
    
    if [[ "$installed_ver" == "$latest_ver" ]]; then
        print_success "已是最新版本"
        return
    fi
    
    if confirm "是否更新到 v${latest_ver}?"; then
        # 检查架构和下载依赖
        check_arch
        if ! install_dependencies; then
            print_error "依赖准备失败，取消更新"
            return 1
        fi
        
        local use_mirror="n"
        local custom_mirror=""
        if confirm "是否使用国内镜像加速?"; then
            use_mirror="y"
            read -r -p "可选自定义镜像前缀 (直接回车使用内置镜像列表): " custom_mirror
        fi
        
        # 先下载校验通过后再停止服务，减少服务中断时间
        local staged_bin="/tmp/gost_update_$$"
        if download_gost "$latest_ver" "$use_mirror" "$custom_mirror" "$staged_bin"; then
            # 备份配置
            if [[ -d "$GOST_CONFIG_DIR" ]]; then
                local backup_dir="/tmp/gost_backup_$(date +%Y%m%d%H%M%S)"
                cp -r "$GOST_CONFIG_DIR" "$backup_dir"
                print_info "配置已备份到: ${backup_dir}"
            fi
            
            # 停止服务并替换二进制
            systemctl stop gost 2>/dev/null || true
            if mv -f "$staged_bin" "$GOST_INSTALL_PATH" && chmod +x "$GOST_INSTALL_PATH"; then
                mark_major_version "$GOST_MAJOR"
                create_service
                systemctl daemon-reload
                systemctl start gost
                print_success "更新完成! 当前版本: v${latest_ver}"
            else
                rm -f "$staged_bin"
                print_error "替换二进制文件失败"
                systemctl start gost 2>/dev/null || true
            fi
        else
            rm -f "$staged_bin"
            print_error "更新失败"
        fi
    fi
}

# ==================== 主菜单 ====================

show_menu() {
    print_header
    
    # 显示状态摘要
    local installed_ver
    installed_ver=$(get_installed_version)
    
    echo -e "  当前模式: ${CYAN}GOST v${GOST_MAJOR}${NC}"
    if [[ -n "$installed_ver" ]]; then
        local installed_major
        installed_major=$(detect_installed_major)
        echo -e "  已安装版本: ${GREEN}v${installed_ver}${NC} (主版本 v${installed_major:-?})"
        if [[ -n "$installed_major" && "$installed_major" != "$GOST_MAJOR" ]]; then
            echo -e "  ${YELLOW}⚠ 菜单模式与已安装版本不一致${NC}"
        fi
        if systemctl is-active --quiet gost 2>/dev/null; then
            echo -e "  运行状态: ${GREEN}运行中${NC}"
        else
            echo -e "  运行状态: ${RED}已停止${NC}"
        fi
    else
        echo -e "  状态: ${YELLOW}未安装${NC}"
    fi
    
    print_line
    echo ""
    echo -e "  ${BOLD}安装管理${NC}"
    echo -e "    ${GREEN}[1]${NC} 安装 GOST"
    echo -e "    ${GREEN}[2]${NC} 更新 GOST"
    echo -e "    ${GREEN}[3]${NC} 卸载 GOST"
    echo ""
    echo -e "  ${BOLD}服务控制${NC}"
    echo -e "    ${GREEN}[4]${NC} 启动    ${GREEN}[5]${NC} 停止    ${GREEN}[6]${NC} 重启"
    echo -e "    ${GREEN}[7]${NC} 状态    ${GREEN}[8]${NC} 日志"
    echo ""
    echo -e "  ${BOLD}配置管理${NC}"
    echo -e "    ${GREEN}[9]${NC}  添加转发规则"
    echo -e "    ${GREEN}[10]${NC} 查看当前配置"
    echo -e "    ${GREEN}[11]${NC} 删除转发规则"
    echo ""
    echo -e "  ${BOLD}高级功能${NC}"
    echo -e "    ${GREEN}[12]${NC} TLS 证书管理"
    echo -e "    ${GREEN}[13]${NC} 定时重启设置"
    echo -e "    ${GREEN}[14]${NC} 切换 v2/v3 菜单模式"
    echo ""
    echo -e "    ${GREEN}[0]${NC}  退出"
    echo ""
    print_line
}

# ==================== 版本选择界面 ====================

show_version_selector() {
    print_header
    echo -e "  ${BOLD}请选择 GOST 版本${NC}"
    print_line
    echo ""
    echo -e "  ${GREEN}[1]${NC} ${BOLD}GOST v2${NC}  (ginuerzh/gost)"
    echo -e "      ${CYAN}• 协议: TCP/UDP/TLS/WS/WSS/HTTP/SOCKS5/SS${NC}"
    echo -e "      ${CYAN}• 配置: JSON (ServeNodes/Routes/ChainNodes)${NC}"
    echo -e "      ${CYAN}• 特点: 成熟稳定，社区教程多${NC}"
    echo -e "      ${YELLOW}• 状态: 原作者已基本停止维护${NC}"
    echo ""
    echo -e "  ${GREEN}[2]${NC} ${BOLD}GOST v3${NC}  (go-gost/gost) ${GREEN}[推荐]${NC}"
    echo -e "      ${CYAN}• 协议: v2 全部 + gRPC/QUIC/HTTP2/HTTP3/KCP/SSH/SNI${NC}"
    echo -e "      ${CYAN}         + 反向代理隧道/TUN/TAP/透明代理${NC}"
    echo -e "      ${CYAN}• 配置: YAML (services/chains，结构化、模块化)${NC}"
    echo -e "      ${CYAN}• 特点: 支持 Web API 动态配置、热加载、限速、监控指标${NC}"
    echo -e "      ${GREEN}• 状态: 活跃维护 (当前稳定版 v${GOST_V3_DEFAULT_VERSION})${NC}"
    echo ""
    print_line
    echo -e "  ${YELLOW}提示${NC}: v2 与 v3 配置文件格式不兼容，二进制与配置同路径互斥。"
    echo -e "        同一时间只能运行一个版本；切换版本建议先卸载或备份配置。"
    echo ""

    # 如果已安装，将主版本号正确映射到菜单编号 ([1]=v2, [2]=v3)
    local installed_major
    installed_major=$(detect_installed_major)
    local default_choice="2"
    if [[ "$installed_major" == "2" ]]; then
        default_choice="1"
    elif [[ "$installed_major" == "3" ]]; then
        default_choice="2"
    fi
    if [[ -n "$installed_major" ]]; then
        echo -e "  ${CYAN}检测到已安装 GOST v${installed_major}，默认选择 [${default_choice}]${NC}"
        echo ""
    fi

    read -r -p "请选择 [1-2] (默认: ${default_choice}): " v_choice
    v_choice=${v_choice:-$default_choice}

    case "$v_choice" in
        1) GOST_MAJOR="2" ;;
        2) GOST_MAJOR="3" ;;
        *)
            print_error "无效选择"
            sleep 1
            show_version_selector
            return
            ;;
    esac

    load_version_context
    print_success "已进入 GOST v${GOST_MAJOR} 菜单模式"
    sleep 1
}

main() {
    check_root
    
    # 检测系统 (静默)
    if [[ -f /etc/redhat-release ]]; then
        OS="centos"
        if command -v dnf >/dev/null 2>&1; then
            PM="dnf"
        else
            PM="yum"
        fi
    elif grep -qi "debian" /etc/os-release 2>/dev/null; then
        OS="debian"
        PM="apt-get"
    elif grep -qi "ubuntu" /etc/os-release 2>/dev/null; then
        OS="ubuntu"
        PM="apt-get"
    fi

    # 启动时必须先选择版本
    show_version_selector

    while true; do
        show_menu
        read -r -p "请选择 [0-14]: " choice
        
        case $choice in
            1) install_gost ;;
            2) update_gost ;;
            3) uninstall_gost ;;
            4) start_gost ;;
            5) stop_gost ;;
            6) restart_gost ;;
            7) status_gost ;;
            8) show_logs ;;
            9) add_config ;;
            10) show_config ;;
            11) delete_config ;;
            12) manage_cert ;;
            13) manage_cron ;;
            14) show_version_selector ;;
            0)
                echo ""
                print_info "感谢使用，再见!"
                exit 0
                ;;
            *)
                print_error "无效选择，请重新输入"
                ;;
        esac
        
        echo ""
        read -r -p "按 Enter 键继续..."
    done
}

# 运行主程序
main "$@"
