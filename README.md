# Cloudflare Tunnel 管理脚本

一个 Linux 下使用的 Cloudflare Tunnel 交互式管理脚本：固定隧道、临时隧道、状态查看、协议切换、更新和卸载都在一个菜单里完成，不用手动改 systemd 服务。

## 功能特点

- **固定隧道**：输入 Public Hostname，选择协议，支持 Cloudflare Tunnel Token 或 credentials JSON 两种凭证方式
- **临时隧道**：基于 `trycloudflare.com`，支持一键重置临时域名
- **协议切换**：`quic` / `http2` / `auto` 随时切换，不用重新安装
- **边缘节点显示**：主菜单直接显示当前连接的 Cloudflare 边缘节点，例如 `nrt16(东京)`
- **其他**：更新 cloudflared、卸载隧道
- **root / 普通用户**：root 使用系统级 systemd 服务，普通用户使用 `systemctl --user`

## 环境要求

- Linux + systemd
- `x86_64` / `amd64` 或 `aarch64` / `arm64`
- root 或 sudo 权限（用普通用户运行则使用用户级 systemd）

## 快速开始

curl：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/KogamiAkira/cloudflaretunnel/main/cloudflaretunnel.sh)
```

wget：

```bash
bash <(wget -qO- https://raw.githubusercontent.com/KogamiAkira/cloudflaretunnel/main/cloudflaretunnel.sh)
```

## 菜单

| 选项 | 功能 |
| --- | --- |
| 1 | 安装 Cloudflare Tunnel 固定隧道 |
| 2 | 安装 Cloudflare Tunnel 临时隧道 |
| 3 | 重置临时域名 |
| 4 | 卸载 Cloudflare Tunnel |
| 5 | 更新 CloudflareTunnel |
| 6 | 切换隧道协议 quic/http2 |
| 7 | 退出脚本 |

主菜单的状态栏会显示：当前状态、当前域名、当前协议、当前边缘节点。

## 隧道协议

- `quic`：基于 UDP，延迟通常更低；如果网络限制 UDP 可换 `http2`
- `http2`：基于 TCP，兼容性更好
- `auto`：由 cloudflared 自动选择

选择「6. 切换隧道协议」后会修改 cloudflared 的 systemd 启动项中的 `--protocol` 参数，然后 `daemon-reload` 并重启服务。脚本会检查重启后的 4 条 `Registered tunnel connection` 日志是否都是所选协议：成功则删除临时备份，失败则自动恢复原配置。选择当前相同的协议会直接提示「无需切换」，不会重启服务。

## 边缘节点显示

节点信息来自 cloudflared 在 `127.0.0.1:20241`～`20245` 上提供的本地 metrics 接口。固定隧道和临时隧道都适用；两者安装完都会退出脚本，重新运行脚本回到主菜单就能看到。

```bash
curl -s http://127.0.0.1:20241/metrics | grep '^cloudflared_tunnel_server_locations'
```

脚本只读取数值为 `1` 的 `edge_location`，并用机场三字码显示城市（如 `nrt16(东京)`）。4 条 HA 连接可能落在同一节点，城市重复是正常的。如果显示「未获取到」，请先确认 cloudflared 服务正在运行。

## 常用文件

| 路径 | 说明 |
| --- | --- |
| `/root/.cloudflared/cloudflared` | cloudflared 程序 |
| `/root/.cloudflared/token` | Token 凭证（权限 600） |
| `/root/.cloudflared/tunnel_mode` | 当前隧道模式 |
| `/root/.cloudflared/domain` | 固定隧道域名 |
| `/etc/systemd/system/cloudflared.service` | systemd 服务文件 |
| `/etc/systemd/system/cloudflared.service.bak` | 切换协议时的临时备份，成功后自动删除 |

普通用户运行时，对应路径为 `$HOME/.cloudflared/` 和 `$HOME/.config/systemd/user/cloudflared.service`。查看日志：`journalctl -u cloudflared -n 30 -f`。

## 注意事项

- 请勿把 `token`、credentials JSON 或其他含密钥的文件上传到 GitHub。
- 切换协议会重启 cloudflared，期间连接会短暂中断。
- 本项目是个人脚本，不是 Cloudflare 官方项目；使用前请自行阅读脚本，风险自担。

## License

MIT
