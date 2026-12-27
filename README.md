# Sing-box-Pre

VPS 一键安装与管理 sing-box，支持 Reality、Argo 隧道、Hysteria2、TUIC、WARP 分流和 HTTPS 订阅，可搭配 [Pre-cfy](https://github.com/Pretic/Pre-cfy) 优选 Cloudflare 节点。

## 安装

在 VPS 上使用 root 执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Pretic/Sing-box-Pre/main/sing-box.sh)
```

首次安装默认启用临时 Argo 隧道。交互安装开始时填写 VPS 名称，回车使用默认名称；安装完成后通过 `sb → 5` 或 `sb -c` 查看节点和订阅。需要固定隧道时，可进入 `sb → 4 → 4` 配置。临时隧道暂不可用时，基础节点和订阅仍可完成安装。

NAT VPS 可指定服务商分配的端口：

```bash
PORT=你的端口 bash <(curl -fsSL https://raw.githubusercontent.com/Pretic/Sing-box-Pre/main/sing-box.sh)
```

`PORT` 用于 Reality，后面三个端口依次用于 HTTP 订阅、TUIC、HY2。按启用的协议配置端口映射。

## 常用命令

```bash
sb              # 打开管理菜单
sb -c           # 查看节点和订阅链接
sb --update     # 更新脚本
sb --repair     # 修复托管服务配置，或继续未完成的安装
sb --recover    # 恢复中断的订阅事务
sb -r           # 刷新临时 Argo 隧道
sb --cfy        # Cloudflare 节点优选
sb -h           # 查看帮助
```

WARP 在主菜单 `8` 中管理，`8 → 6` 更换 IPv4 出口。详细设置见 [WARP 使用说明](docs/WARP.md)。

已有安装升级：

```bash
sb --update && sb --repair
```

`--repair` 会更新已识别的旧 Argo 服务配置；完整安装的节点凭据和运行中的连接保持不变。若提示存在未完成事务，先执行 `sb --recover`，按结果继续修复。

| 菜单 | 用途 |
| --- | --- |
| `sb → 4 → 7` | 切换 Argo 的 Auto、HTTP2 或 QUIC 传输协议 |
| `sb → 6 → 6` | 修改 Argo 优选域名、IP 和端口 |
| `sb → 6 → 7 / 8` | 分别更新 IPv4 / IPv6 直连节点 |
| `sb → 6 → 9` | 恢复 IPv4 与 IPv6 双栈直连节点 |

无交互安装可设置 `ARGO_MODE=quick`、`fixed` 或 `none`；固定隧道同时提供 `ARGO_DOMAIN` 和 `ARGO_AUTH`。`ARGO_PROTOCOL` 支持 `auto`、`http2`、`quic`，新安装默认 `auto`，升级保留已有协议。

## HTTPS 订阅

准备自己的域名和固定 Cloudflare Tunnel。已有固定 Argo 域名可以直接复用。

| 菜单 | 用途 |
| --- | --- |
| `sb → 4 → 4` | 配置固定 Tunnel |
| `sb → 7 → 6` | 开启 Cloudflare HTTPS 订阅 |
| `sb → 7 → 5` | 查看订阅地址 |

把生成的 HTTPS 链接导入客户端即可。CFY 优选结果也会更新到这条订阅。

域名和路由填写方法见 [HTTPS 订阅设置](docs/HTTPS.md)。

## 致谢

基于 [eooce/Sing-box](https://github.com/eooce/Sing-box)；WARP 注册传输参考 [ViRb3/wgcf](https://github.com/ViRb3/wgcf)。相关许可见 [组件说明](warp-adapter/README.md)。
