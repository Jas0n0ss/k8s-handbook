---
level: "L3 · 平台"
difficulty: "进阶"
duration: "35 分钟"
prereq: "RBAC、Pod Security、镜像基础"
---

# 安全与策略

> Kubernetes 安全是分层防御：身份认证 → 授权 → 准入 → 密钥 → 镜像 → 运行时。任何一层缺失，其他层都会被绕过。这一域把「策略即代码、密钥管理、供应链、运行时安全」放在同一条链路上看。

## 技术栈地图

- **认证授权**：RBAC、OIDC、SPIFFE/SPIRE。
- **策略即代码**：Kyverno、OPA Gatekeeper、Pod Security Admission、Kubescape。
- **密钥管理**：External Secrets Operator、Vault、Sealed Secrets、SOPS。
- **证书**：cert-manager。
- **镜像 / 供应链**：Trivy、Grype、Cosign/Sigstore、SLSA。
- **原生准入**：ValidatingAdmissionPolicy、MutatingAdmissionPolicy（CEL）。
- **运行时安全**：Falco、Tetragon、AppArmor/SELinux。

## 选型要点

先启用 Pod Security Admission 与最小权限 RBAC，再考虑 Kyverno/Gatekeeper；策略要进 Git、要测试、要有豁免流程。密钥不要进 Git，用 ESO/Vault 或 Sealed Secrets。供应链安全至少做到「扫描 + 签名 + 准入校验」三件事。

## 本篇章节

- [策略、密钥与供应链安全](policy-secrets)
- [原生准入策略：ValidatingAdmissionPolicy 与 CEL](admission-policy)
- [Kyverno：策略即代码](kyverno-lab)
- [Trivy Operator：持续安全扫描](trivy-operator)
- [运行时安全：seccomp、AppArmor 与 eBPF 检测](runtime-security)

## 关联章节

- [认证与安全](../core/security)：RBAC、SecurityContext、PSA、准入。
- [cert-manager](../platform/cert-manager)：证书自动签发与轮换。
- [Secret 与静态加密](../core/config)：Secret 管理与加密。
- [密钥与身份](../delivery/fullstack/secrets-oidc)：External Secrets、Vault、Sealed Secrets 与 OIDC。
- [供应链签名与准入](../delivery/fullstack/supply-chain)：Cosign、SBOM、Kyverno `verifyImages`。
- [韧性验证](../delivery/fullstack/resilience)：Chaos Mesh、k6 与备份恢复。
