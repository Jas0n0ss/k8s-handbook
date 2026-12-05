# Istio 实验：流量、身份与可观测性

对应文章：[Istio：流量、身份与可观测性](/tech/istio)

```bash
./install.sh
./verify.sh
```

| 文件 | 用途 |
| --- | --- |
| `namespace.yaml` | 创建 `istio-lab`，开启 sidecar 注入 |
| `echo.yaml` | echo v1/v2 + Service，用于灰度和故障注入 |
| `gateway.yaml` | Gateway + 入口 VirtualService |
| `traffic-split.yaml` | DestinationRule subset + 90/10 权重 |
| `fault-injection.yaml` | 50% 503 故障注入 |
| `httpbin.yaml` | 超时/重试实验 |
| `retry-timeout.yaml` | 1s 超时 + 重试 |
| `peer-authn.yaml` | 命名空间 STRICT mTLS |
| `clients.yaml` | curl-client / intruder 两个身份 |
| `authz.yaml` | 只允许 curl-client |
| `telemetry.yaml` | 指标 + 访问日志 |
| `service-entry.yaml` | 外部域名 ServiceEntry 示例 |
| `install.sh` / `verify.sh` / `cleanup.sh` | 安装、验证、清理 |

清理：

```bash
./cleanup.sh          # 只删实验命名空间
./cleanup.sh --all    # 连 Istio 一起卸载
```
