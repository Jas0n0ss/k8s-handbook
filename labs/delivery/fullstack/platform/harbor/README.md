# Harbor：镜像仓库与机器人账号

对应文章：[CI 流水线](/delivery/fullstack/ci)

复用 [Harbor 章节](/platform/harbor) 的安装流程，本实战的差异：

- 暴露方式改为 Higress 转发，`expose.type=clusterIP`、关闭内置 TLS
- 存储类改为 Longhorn
- 项目 `shop`，机器人账号 `robot$ci` 只有推送/拉取权限

```bash
helm repo add harbor https://helm.goharbor.io
helm upgrade --install harbor harbor/harbor --version 1.19.4 -n harbor --create-namespace -f values.yaml
kubectl -n harbor rollout status deploy/harbor-core --timeout=10m
```

## 初始化项目与机器人

```bash
chmod +x bootstrap.sh
./bootstrap.sh
```

脚本会创建项目、机器人，并把 `harbor-pull` Secret 写进 `shop`、`tekton-pipelines`、`observability`。

## 节点信任自签证书

Harbor 关闭了内置 TLS，Higress 终止 TLS；但节点上的 containerd 仍需要信任 `harbor.home.arpa`，否则 kubelet 拉镜像失败：

```bash
kubectl -n higress-system get secret home-arpa-tls \
  -o jsonpath='{.data.tls\.crt}' | base64 -d | sudo tee /etc/containerd/certs.d/harbor.home.arpa/ca.crt
```

```bash
sudo systemctl restart containerd
```

Docker 客户端：

```bash
sudo mkdir -p /etc/docker/certs.d/harbor.home.arpa
# 同样写入 ca.crt 后
docker login harbor.home.arpa -u 'robot$ci'
```

## 验证

```bash
docker pull busybox:1.36
docker tag busybox:1.36 harbor.home.arpa/shop/busybox:test
docker push harbor.home.arpa/shop/busybox:test
curl -k -u 'robot$ci:<secret>' https://harbor.home.arpa/v2/shop/busybox/tags/list
```
