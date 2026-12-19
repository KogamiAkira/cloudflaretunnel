#!/usr/bin/env bash
set -euo pipefail

IS_ROOT=false
if [ "$(id -u)" -eq 0 ]; then
  IS_ROOT=true
fi

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[1;33m'
cyan='\033[1;36m'
bold='\033[1m'
re='\033[0m'

if $IS_ROOT; then
    CRED_DIR="/root/.cloudflared"
else
    CRED_DIR="$HOME/.cloudflared"
fi
CLOUD_BIN="${CRED_DIR}/cloudflared"
TOKEN_FILE="${CRED_DIR}/token"
MODE_FILE="${CRED_DIR}/tunnel_mode"
DOMAIN_FILE="${CRED_DIR}/domain"

check_running() {
    systemctl is-active --quiet cloudflared 2>/dev/null && return 0
    systemctl --user is-active --quiet cloudflared 2>/dev/null && return 0
    return 1
}

get_temp_domain() {
    journalctl -u cloudflared -n 300 --no-pager 2>/dev/null \
        | grep -oE '[a-zA-Z0-9-]+\.trycloudflare\.com' \
        | tail -n 1 || true
}

verify_temp_domain() {
    local d="$1"
    [ -z "$d" ] && return 1
    curl -sI -m 10 "https://${d}" >/dev/null 2>&1
}

get_service_unit() {
    local unit_file
    if $IS_ROOT; then
        unit_file="/etc/systemd/system/cloudflared.service"
    else
        unit_file="$HOME/.config/systemd/user/cloudflared.service"
    fi
    [ -f "$unit_file" ] && echo "$unit_file"
}

get_current_protocol() {
    local unit_file proto
    unit_file=$(get_service_unit 2>/dev/null || true)
    proto=""
    if [ -n "$unit_file" ]; then
        proto=$(grep -E '^ExecStart=' "$unit_file" 2>/dev/null | sed -nE 's/.*--protocol[ =]([^ ]+).*/\1/p' | head -n 1 || true)
    fi
    echo "${proto:-auto}"
}

get_edge_nodes() {
    local port data rows
    for port in 20241 20242 20243 20244 20245; do
        data=$(curl -s --max-time 1 "http://127.0.0.1:${port}/metrics" 2>/dev/null || true)
        rows=$(awk '
                /^cloudflared_tunnel_server_locations/ && $NF == 1 {
                    cid = $0; sub(/^.*connection_id="/, "", cid); sub(/".*$/, "", cid)
                    loc = $0; sub(/^.*edge_location="/, "", loc); sub(/".*$/, "", loc)
                    print cid, loc
                }' <<< "$data")
        if [ -n "$rows" ]; then
            printf '%s\n' "$rows"
            return 0
        fi
    done
    return 1
}

edge_city_name() {
    case "${1%%[0-9]*}" in
        nrt|hnd) echo "东京" ;;
        kix|itm) echo "大阪" ;;
        icn) echo "首尔" ;;
        hkg) echo "香港" ;;
        tpe) echo "台北" ;;
        sin) echo "新加坡" ;;
        lax) echo "洛杉矶" ;;
        sjc) echo "圣何塞" ;;
        sea) echo "西雅图" ;;
        dfw) echo "达拉斯" ;;
        ord) echo "芝加哥" ;;
        iad) echo "华盛顿" ;;
        ewr) echo "纽约" ;;
        lhr) echo "伦敦" ;;
        fra) echo "法兰克福" ;;
        cdg) echo "巴黎" ;;
        ams) echo "阿姆斯特丹" ;;
        *) ;;
    esac
}

show_edge_summary() {
    local edges cid loc city out
    edges=$(get_edge_nodes || true)
    if [ -z "$edges" ]; then
        echo -e " 当前边缘节点: ${yellow}未获取到${re}"
        return 0
    fi
    out=""
    while read -r cid loc; do
        city=$(edge_city_name "$loc")
        if [ -n "$city" ]; then
            out="${out} ${loc}(${city})"
        else
            out="${out} ${loc}"
        fi
    done <<< "$edges"
    echo -e " 当前边缘节点:${green}${out}${re}"
}

show_status_box() {
    echo -e "${cyan}------------------------------------------${re}"
    if [ ! -x "$CLOUD_BIN" ]; then
        echo -e " 当前状态: ${yellow}未安装${re}"
        echo -e " 请安装固定隧道或临时隧道"
    elif ! check_running; then
        echo -e " 当前状态: ${yellow}服务未运行${re}"
    else
        local mode domain
        local proto
        mode=$(cat "$MODE_FILE" 2>/dev/null || echo "")
        if [ "$mode" = "fixed" ]; then
            echo -e " 当前状态: ${yellow}固定隧道${re}"
            domain=$(cat "$DOMAIN_FILE" 2>/dev/null || echo "")
            if [ -n "$domain" ]; then
                echo -e " 当前域名: ${green}${bold}${domain}${re}"
            else
                echo -e " 当前域名: ${yellow}未记录${re}"
            fi
        elif [ "$mode" = "temp" ]; then
            echo -e " 当前状态: ${yellow}临时隧道${re}"
            domain=$(get_temp_domain)
            if [ -n "$domain" ]; then
                echo -e " 当前域名: ${green}${bold}${domain}${re}"
                if verify_temp_domain "$domain"; then
                    echo -e " 状态: ${green}有效${re}"
                else
                    echo -e " 状态: ${yellow}无效或未就绪${re}"
                fi
            else
                echo -e " 当前域名: ${yellow}未获取到${re}"
            fi
        else
            echo -e " 当前状态: ${green}服务运行中${re}"
        fi
        proto=$(get_current_protocol)
        echo -e " 当前协议: ${green}${proto}${re}"
        show_edge_summary
    fi
    echo -e "${cyan}------------------------------------------${re}"
}

install_deps() {
    if [ -f /etc/debian_version ]; then
        apt update -y && apt install -y wget curl || true
    elif [ -f /etc/redhat-release ]; then
        yum install -y wget curl || true
    fi
}

install_cloudflared() {
    mkdir -p "$CRED_DIR"
    chmod 700 "$CRED_DIR"
    if [ -x "$CLOUD_BIN" ]; then
        echo "→ 已检测到: $CLOUD_BIN"
        return
    fi
    echo "→ 正在安装 cloudflared 到 $CLOUD_BIN ..."
    ARCH=$(uname -m)
    case "$ARCH" in
        x86_64|amd64) FILE="cloudflared-linux-amd64" ;;
        aarch64|arm64) FILE="cloudflared-linux-arm64" ;;
        *) echo "不支持的架构" >&2; exit 1 ;;
    esac
    wget -q -O "$CLOUD_BIN" "https://github.com/cloudflare/cloudflared/releases/latest/download/${FILE}"
    chmod +x "$CLOUD_BIN"
    echo "→ ✅ cloudflared 安装完成"
}

update_cloudflared() {
    if [ ! -x "$CLOUD_BIN" ]; then
        echo -e "${red}未检测到 cloudflared，请先选 1 或 2 安装${re}"
        return 1
    fi

    local OLD_VERSION TMP_BIN BAK_BIN NEW_VERSION
    OLD_VERSION=$("$CLOUD_BIN" --version 2>/dev/null | head -n 1 || true)
    echo "→ 当前版本: ${OLD_VERSION:-未知}"

    ARCH=$(uname -m)
    case "$ARCH" in
        x86_64|amd64) FILE="cloudflared-linux-amd64" ;;
        aarch64|arm64) FILE="cloudflared-linux-arm64" ;;
        *) echo "不支持的架构" >&2; return 1 ;;
    esac

    TMP_BIN="${CLOUD_BIN}.new"
    BAK_BIN="${CLOUD_BIN}.bak"
    echo "→ 正在下载最新版本 cloudflared ..."
    if ! wget -q -O "$TMP_BIN" "https://github.com/cloudflare/cloudflared/releases/latest/download/${FILE}"; then
        rm -f "$TMP_BIN"
        echo -e "${red}✖ 下载失败，请检查网络后重试${re}"
        return 1
    fi
    chmod +x "$TMP_BIN"
    if ! "$TMP_BIN" --version >/dev/null 2>&1; then
        rm -f "$TMP_BIN"
        echo -e "${red}✖ 下载的程序无法运行，已取消更新${re}"
        return 1
    fi

    local WAS_RUNNING=false
    if check_running; then
        WAS_RUNNING=true
        echo "→ 正在停止 cloudflared 服务..."
        systemctl stop cloudflared 2>/dev/null || systemctl --user stop cloudflared 2>/dev/null || true
    fi

    cp -a "$CLOUD_BIN" "$BAK_BIN" 2>/dev/null || true
    if ! mv -f "$TMP_BIN" "$CLOUD_BIN"; then
        rm -f "$TMP_BIN"
        echo -e "${red}✖ 替换 cloudflared 失败，原程序未受影响${re}"
        if [ "$WAS_RUNNING" = true ]; then
            systemctl start cloudflared 2>/dev/null || systemctl --user start cloudflared 2>/dev/null || true
        fi
        return 1
    fi
    chmod +x "$CLOUD_BIN"

    NEW_VERSION=$("$CLOUD_BIN" --version 2>/dev/null | head -n 1 || true)
    echo "→ 新版本: ${NEW_VERSION:-未知}"

    if [ "$WAS_RUNNING" = true ]; then
        echo "→ 正在重启 cloudflared 服务..."
        systemctl start cloudflared 2>/dev/null || systemctl --user start cloudflared 2>/dev/null || true
        sleep 4
        if check_running; then
            echo -e "\n🎉 ✅ CloudflareTunnel 更新完成，服务运行正常"
            rm -f "$BAK_BIN"
        else
            echo -e "\n${yellow}⚠ 更新完成，但服务未正常运行${re}"
            echo "查看日志： journalctl -u cloudflared -n 30"
            if [ -f "$BAK_BIN" ]; then
                echo "→ 正在回滚到旧版本..."
                mv -f "$BAK_BIN" "$CLOUD_BIN" 2>/dev/null || true
                chmod +x "$CLOUD_BIN" 2>/dev/null || true
                systemctl start cloudflared 2>/dev/null || systemctl --user start cloudflared 2>/dev/null || true
                sleep 3
                if check_running; then
                    echo -e "${yellow}⚠ 已回滚，服务已恢复运行${re}"
                else
                    echo -e "${red}✖ 回滚后服务仍未运行，请查看日志${re}"
                fi
            fi
        fi
    else
        echo -e "\n🎉 ✅ CloudflareTunnel 更新完成（服务原本未运行）"
        rm -f "$BAK_BIN"
    fi
}

choose_edge() {
    echo -e "\n请选择边缘协议："
    echo "1. quic"
    echo "2. http2"
    echo "3. auto"
    read -r -p "选择 (1/2/3，默认 3)： " EDGE_CHOICE
    EDGE_CHOICE=${EDGE_CHOICE:-3}
    case "$EDGE_CHOICE" in
        1) EDGE_PROTO="quic" ;;
        2) EDGE_PROTO="http2" ;;
        *) EDGE_PROTO="auto" ;;
    esac
    echo "→ 边缘协议已设为: ${EDGE_PROTO}"
}

restart_cloudflared_service() {
    if $IS_ROOT; then
        systemctl daemon-reload || return 1
        systemctl restart cloudflared
    else
        systemctl --user daemon-reload || return 1
        systemctl --user restart cloudflared
    fi
}

switch_protocol() {
    local unit_file cur choice new_proto start_ts ok i reg new_pid conn_count proto_count
    unit_file=$(get_service_unit 2>/dev/null || true)
    if [ -z "$unit_file" ]; then
        echo -e "${red}✖ 未找到 cloudflared 服务文件，请先安装隧道${re}"
        return 1
    fi

    cur=$(get_current_protocol)
    echo -e "当前协议: ${green}${cur}${re}"
    echo "请选择要切换的协议："
    echo "  1. quic  UDP"
    echo "  2. http2 TCP"
    echo "  3. auto  自动"
    read -r -p "选择 (1/2/3)： " choice || { echo "已取消"; return 0; }

    case "$choice" in
        1) new_proto="quic" ;;
        2) new_proto="http2" ;;
        3) new_proto="auto" ;;
        *) echo "已取消"; return 0 ;;
    esac

    if [ "$new_proto" = "$cur" ]; then
        echo -e "${yellow}当前协议已经是 ${new_proto}，无需切换${re}"
        return 0
    fi

    if ! cp -a "$unit_file" "${unit_file}.bak" 2>/dev/null; then
        echo -e "${red}✖ 备份服务文件失败，已取消切换${re}"
        return 1
    fi

    if grep -q -- '--protocol' "$unit_file"; then
        if ! sed -i -E "s#(--protocol[ =])[A-Za-z0-9_]+#\1${new_proto}#" "$unit_file"; then
            echo -e "${red}✖ 修改服务文件失败，已恢复原配置${re}"
            cp -a "${unit_file}.bak" "$unit_file" 2>/dev/null || true
            return 1
        fi
    else
        if ! sed -i -E "s#(^ExecStart=.*tunnel)#\1 --protocol ${new_proto}#" "$unit_file"; then
            echo -e "${red}✖ 修改服务文件失败，已恢复原配置${re}"
            cp -a "${unit_file}.bak" "$unit_file" 2>/dev/null || true
            return 1
        fi
    fi

    if ! grep -Eq -- "--protocol[ =]${new_proto}([[:space:]]|$)" "$unit_file"; then
        echo -e "${red}✖ 修改服务文件失败，已恢复原配置${re}"
        cp -a "${unit_file}.bak" "$unit_file" 2>/dev/null || true
        return 1
    fi

    echo "→ 正在切换协议: ${cur} → ${new_proto}"
    echo "→ 正在重启 cloudflared 服务..."
    start_ts=$(date +%s)
    if ! restart_cloudflared_service; then
        echo -e "${red}✖ 重启 cloudflared 服务失败，已恢复原配置${re}"
        cp -a "${unit_file}.bak" "$unit_file" 2>/dev/null || true
        restart_cloudflared_service || true
        return 1
    fi

    ok=false
    for i in 1 2 3 4 5 6 7 8 9 10; do
        sleep 1
        if check_running; then ok=true; break; fi
    done

    reg=""
    conn_count=0
    proto_count=0
    if [ "$ok" = true ]; then
        new_pid=$(systemctl show -p MainPID --value cloudflared 2>/dev/null || true)
        for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
            if $IS_ROOT; then
                reg=$(journalctl -u cloudflared _PID="$new_pid" --since "@${start_ts}" --no-pager 2>/dev/null | grep 'Registered tunnel connection' | tail -n 4 || true)
            else
                reg=$(journalctl --user -u cloudflared _PID="$new_pid" --since "@${start_ts}" --no-pager 2>/dev/null | grep 'Registered tunnel connection' | tail -n 4 || true)
            fi
            conn_count=$(printf '%s\n' "$reg" | grep -c 'Registered tunnel connection' || true)
            if [ "$conn_count" -ge 4 ]; then
                break
            fi
            sleep 1
        done
        if [ "$new_proto" = "auto" ]; then
            proto_count=$(printf '%s\n' "$reg" | grep -cE 'protocol=(quic|http2)' || true)
        else
            proto_count=$(printf '%s\n' "$reg" | grep -cE "protocol=${new_proto}" || true)
        fi
        if [ "$conn_count" -lt 4 ] || [ "$proto_count" -ne "$conn_count" ]; then
            ok=false
        fi
    fi

    if [ "$ok" = true ]; then
        echo -e "\n🎉 ✅ 协议已切换为 ${new_proto}"
        rm -f "${unit_file}.bak"
    else
        echo -e "\n✖ 切换后服务未正常运行，正在恢复原配置..."
        cp -a "${unit_file}.bak" "$unit_file" 2>/dev/null || true
        restart_cloudflared_service || true
        echo "查看日志： journalctl -u cloudflared -n 30"
        return 1
    fi
}

write_service() {
    local EXEC_CMD="$1"
    if $IS_ROOT; then
        cat > /etc/systemd/system/cloudflared.service <<EOF
[Unit]
Description=Cloudflare Tunnel Service
After=network-online.target

[Service]
Type=simple
ExecStart=${EXEC_CMD}
Restart=on-failure
RestartSec=5s
User=root
WorkingDirectory=${CRED_DIR}

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload
        systemctl enable --now cloudflared
    else
        mkdir -p "$HOME/.config/systemd/user"
        cat > "$HOME/.config/systemd/user/cloudflared.service" <<EOF
[Unit]
Description=Cloudflare Tunnel Service (user)
After=network-online.target

[Service]
Type=simple
ExecStart=${EXEC_CMD}
Restart=on-failure
RestartSec=5s
WorkingDirectory=${CRED_DIR}

[Install]
WantedBy=default.target
EOF
        systemctl --user daemon-reload
        systemctl --user enable --now cloudflared
    fi
}

while true; do
    clear
    echo -e "${cyan}"
    echo "=========================================="
    echo "          Cloudflare Tunnel"
    echo "=========================================="
    echo -e "${re}"
    echo -e "${bold}${green}1. 安装 Cloudflare Tunnel 固定隧道${re}"
    echo -e "${bold}${yellow}2. 安装 Cloudflare Tunnel 临时隧道${re}"
    echo -e "${bold}${yellow}3. 重置临时域名${re}"
    echo -e "${bold}${red}4. 卸载 Cloudflare Tunnel${re}"
    echo -e "${bold}${cyan}5. 更新 CloudflareTunnel${re}"
    echo -e "${bold}${cyan}6. 切换隧道协议 quic/http2${re}"
    echo -e "${bold}${cyan}7. 退出脚本${re}"
    echo
    show_status_box
    echo

    read -r -p "→ 请选择操作: " ACTION
    echo

    case "$ACTION" in
        1)
            echo -e "\n🟢 安装固定隧道...\n"
            install_deps
            install_cloudflared

            while true; do
                read -r -p "请输入绑定域名（Public Hostname）： " DOMAIN
                [ -n "$DOMAIN" ] && break
                echo -e "${red}域名不能为空${re}"
            done
            printf "%s" "$DOMAIN" > "$DOMAIN_FILE"

            choose_edge

            echo -e "\n请选择凭证方式："
            echo "1. Cloudflare Token（推荐）"
            echo "2. credentials JSON"
            read -r -p "选择 (1/2) 默认 1： " MODE
            MODE=${MODE:-1}

            if [ "$MODE" = "1" ]; then
                while true; do
                    read -r -p "请输入 Cloudflare Tunnel Token（以 eyJ 开头）： " TUNNEL_TOKEN
                    [ -n "$TUNNEL_TOKEN" ] && break
                    echo -e "${red}必须输入 Token${re}"
                done
                printf "%s" "$TUNNEL_TOKEN" > "$TOKEN_FILE"
                chmod 600 "$TOKEN_FILE"
                echo "✅ Token 已保存到 $TOKEN_FILE"
                EXEC_CMD="$CLOUD_BIN tunnel --no-autoupdate --protocol ${EDGE_PROTO} run --token-file ${TOKEN_FILE}"
            else
                echo "请粘贴 credentials JSON（输完按回车两次结束）："
                JSON_CONTENT=""
                while IFS= read -r line; do
                    [ -z "$line" ] && break
                    JSON_CONTENT="${JSON_CONTENT}${line}\n"
                done
                CREDENTIAL_FILE="$CRED_DIR/$(date +%Y%m%d-%H%M%S)-tunnel.json"
                printf "%b" "$JSON_CONTENT" > "$CREDENTIAL_FILE"
                chmod 600 "$CREDENTIAL_FILE"
                echo "✅ 凭证已保存: $CREDENTIAL_FILE"
                EXEC_CMD="$CLOUD_BIN tunnel --no-autoupdate --protocol ${EDGE_PROTO} run --credentials-file ${CREDENTIAL_FILE}"
            fi

            echo "fixed" > "$MODE_FILE"
            write_service "$EXEC_CMD"
            sleep 4
            if check_running; then
                echo -e "\n🎉 ✅ 固定隧道启动成功！"
                echo "查看日志： journalctl -u cloudflared -f"
            else
                echo -e "\n✖ 启动失败： journalctl -u cloudflared -n 30"
            fi
            exit 0
            ;;
        2)
            echo -e "\n🟢 安装临时隧道...\n"
            install_deps
            install_cloudflared

            while true; do
                read -r -p "请输入本地监听端口： " PORT
                if [ -n "$PORT" ] && [[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ]; then
                    break
                fi
                echo -e "${red}请输入有效的端口号（1-65535）${re}"
            done
            choose_edge

            EXEC_CMD="$CLOUD_BIN tunnel --no-autoupdate --protocol ${EDGE_PROTO} --url http://127.0.0.1:${PORT}"
            echo "temp" > "$MODE_FILE"
            rm -f "$DOMAIN_FILE"
            write_service "$EXEC_CMD"
            sleep 10
            if check_running; then
                echo -e "\n🎉 ✅ 临时隧道启动成功！"
                domain=$(get_temp_domain)
                if [ -n "$domain" ]; then
                    echo -e "🔗 临时域名: ${green}${bold}${domain}${re}"
                    if verify_temp_domain "$domain"; then
                        echo -e "状态: ${green}有效${re}"
                    else
                        echo -e "状态: ${yellow}无效或未就绪${re}"
                    fi
                else
                    echo "临时域名获取失败，请用选项 3 重置"
                fi
            else
                echo -e "\n✖ 启动失败： journalctl -u cloudflared -n 30"
            fi
            exit 0
            ;;
        3)
            echo -e "\n${yellow}🔄 重置临时域名...${re}"
            if [ ! -x "$CLOUD_BIN" ]; then
                echo -e "${red}未安装 cloudflared，请先选 2 安装临时隧道${re}"
                exit 1
            fi
            if ! check_running; then
                echo -e "${red}服务未运行，请先选 2 安装临时隧道${re}"
                exit 1
            fi
            mode=$(cat "$MODE_FILE" 2>/dev/null || echo "")
            if [ "$mode" != "temp" ]; then
                echo -e "${yellow}当前不是临时隧道模式，无法重置临时域名${re}"
                exit 1
            fi
            systemctl restart cloudflared 2>/dev/null || systemctl --user restart cloudflared 2>/dev/null || true
            echo "服务已重启，等待新域名..."
            sleep 10
            domain=$(get_temp_domain)
            if [ -n "$domain" ]; then
                echo "=========================================="
                echo -e "🔗 最新临时域名: ${green}${bold}${domain}${re}"
                if verify_temp_domain "$domain"; then
                    echo -e "验证: ${green}有效${re}"
                else
                    echo -e "验证: ${yellow}无效或未就绪${re}"
                fi
                echo "=========================================="
            else
                echo -e "${red}临时域名获取失败，请稍后重试${re}"
            fi
            exit 0
            ;;
        4)
            echo -e "\n🔴 开始卸载..."
            if $IS_ROOT; then
                systemctl disable --now cloudflared 2>/dev/null || true
                rm -f /etc/systemd/system/cloudflared.service
                rm -rf /root/.cloudflared
                systemctl daemon-reload 2>/dev/null || true
                echo
                echo "✅ 已卸载"
                echo "删除内容："
                echo "  - /etc/systemd/system/cloudflared.service"
                echo "  - /root/.cloudflared"
            else
                systemctl --user disable --now cloudflared 2>/dev/null || true
                rm -f "$HOME/.config/systemd/user/cloudflared.service"
                rm -rf "$HOME/.cloudflared"
                systemctl --user daemon-reload 2>/dev/null || true
                echo
                echo "✅ 已卸载"
                echo "删除内容："
                echo "  - $HOME/.config/systemd/user/cloudflared.service"
                echo "  - $HOME/.cloudflared"
            fi
            echo
            exit 0
            ;;
        5)
            echo -e "\n🔄 更新 CloudflareTunnel...\n"
            install_deps
            update_cloudflared || true
            exit 0
            ;;
        6)
            echo -e "\n🔄 切换隧道协议...\n"
            if [ ! -x "$CLOUD_BIN" ]; then
                echo -e "${red}未安装 cloudflared，请先选 1 或 2 安装${re}"
                exit 1
            fi
            if ! check_running; then
                echo -e "${red}服务未运行，请先安装/启动隧道${re}"
                exit 1
            fi
            switch_protocol
            exit 0
            ;;
        7)
            echo "👋 已退出"
            exit 0
            ;;
        *)
            echo "👋 已退出"
            exit 0
            ;;
    esac
done
