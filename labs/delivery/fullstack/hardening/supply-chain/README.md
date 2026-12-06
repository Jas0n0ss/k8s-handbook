# Cosign + Kyverno 验签

```bash
helm repo add kyverno https://kyverno.github.io/kyverno/
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 -n kyverno --create-namespace
./install.sh
```

`install.sh` 生成 Cosign 密钥、写入 `tekton-pipelines/cosign-key`，并用公钥渲染 Kyverno 策略。
流水线参数 `sign-image=true` 时，Tekton 会在 Buildah 之后对 digest 签名。
默认 `Audit`；确认存量镜像已签名后执行 `ENFORCE=true ./install.sh`，未签名镜像会被拒绝。
