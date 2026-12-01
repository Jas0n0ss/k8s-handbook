# 生产级集群部署工具

本仓库其他目录都假设「已经有一个集群」。这一部分解决前面那一步：怎样把几台机器变成一个可以长期运行、能升级、能恢复的 Kubernetes 集群。

## 工具一览

| 工具 | 方式 | 控制面高可用 | 操作系统 | 适合 | 本仓库 |
| --- | --- | --- | --- | --- | --- |
| [kubeadm](/start/install/kubeadm) | 官方引导工具，逐台执行命令 | 手动（kube-vip / 外部 LB） | 任意 Linux | 理解每个组件；其他工具的底层 | 完整 HA 步骤 + 脚本 |
| [Kubespray](/start/install/kubespray) | Ansible playbook 批量部署 | 内置 | 主流发行版 | 已有虚拟机或物理机、熟悉 Ansible 的团队 | inventory + 变量示例 |
| [kubeasz](/start/install/kubeasz) | Ansible + 二进制，`ezdown` / `ezctl` 一键部署 | 内置（kube-lb，可选 ex_lb） | 主流发行版 | 国内网络、想要中文文档和离线安装 | 完整步骤 + inventory |
| [RKE2](/start/install/rke2) | 单二进制 + systemd，安全加固默认开启 | 内置（需固定注册地址） | 主流发行版 | 合规要求（CIS、FIPS）、与 Rancher 配合 | 配置文件 + HA 步骤 |
| [k3s](/start/install/k3s) | 单二进制，极轻量 | 内置 embedded etcd | 主流发行版、ARM | 边缘、树莓派、家用小主机 | 配置文件 + HA 步骤 |
| [Talos Linux](/start/install/talos) | 专为 K8s 设计的不可变 OS，只能通过 API 管理 | 内置 VIP | 自带 OS | 追求不可变基础设施、少运维 | 配置生成 + VIP |
| [Cluster API](/start/install/cluster-api) | 用 Kubernetes 管理 Kubernetes（声明式） | 由 provider 实现 | 由 provider 决定 | 多集群、云上或虚拟化平台批量交付 | 本地 Docker provider 实验 |
| KubeKey | KubeSphere 出品的一键部署 | 内置 | 主流发行版 | 国内网络环境、配合 KubeSphere | 见下文 |
| Sealos | 以镜像方式打包整个集群 | 内置 | 主流发行版 | 存量离线环境（集群镜像停在 v1.33） | 见下文 |

各工具当前对应的 Kubernetes 版本不同：Kubespray v2.32 和 kubeasz 3.7.0 对应 1.36，RKE2、k3s、Talos 已支持 1.37。跟着各页的版本说明走，不要混用。

学习用的单机集群（kind、minikube、k3d）见 [K8s 周边大全](/appendix/ecosystem#4-本地--轻量集群)。

## 怎么选

<ArchifyDiagram name="start-install-index-m1" title="选择部署工具" />

建议的学习顺序：先用 kubeadm 手动搭一次（理解证书、etcd、静态 Pod、kubelet 的关系），再用 kubeasz、Kubespray 或 RKE2 做日常环境。

如果主要障碍是网络：kubeasz 自带国内镜像和离线包，最省事；Kubespray 需要节点能访问 `registry.k8s.io` 和 `quay.io`，或者自己准备镜像仓库。

## 生产环境检查清单

无论用哪个工具，上线前逐项确认：

| 类别 | 检查项 |
| --- | --- |
| 控制面 | 3 个控制面节点（etcd 需要奇数个成员），API Server 前有 VIP 或负载均衡 |
| etcd | 定期快照并存放到集群外；做过一次恢复演练（见 [etcd 备份](/start/etcd-backup)） |
| 证书 | 知道证书何时过期（kubeadm 默认 1 年），升级或 `kubeadm certs renew` 会续期 |
| 升级 | 一次只跨一个小版本；先控制面后工作节点；节点升级前 `kubectl drain` |
| 节点 | 关闭 swap 或正确配置 swap 支持；时间同步（chrony）；内核参数和模块持久化 |
| 网络 | Pod CIDR、Service CIDR 不与物理网络冲突；CNI 支持 NetworkPolicy |
| 资源 | kubelet 设置 `systemReserved` / `kubeReserved`，避免系统进程被挤死 |
| 安全 | RBAC 最小权限；Pod Security Admission 至少 `baseline`；审计日志 |
| 恢复 | 应用数据备份（[Velero](/platform/velero)）+ 集群配置在 Git 中（[Argo CD](/tech/argocd-lab)） |

## KubeKey 与 Sealos 速览

KubeKey（v4）：KubeSphere 出品，镜像源对国内网络友好，支持命令行和 Web 安装界面。

```bash
curl -sfL https://get-kk.kubesphere.io | sh -
```

```bash
./kk create cluster
```

图形化安装（v4.0.0 起）：

```bash
./kk web --schema-path web-installer/schema --ui-path web-installer/dist
```

文档：https://github.com/kubesphere/kubekey

Sealos：曾以「把整个集群打成镜像」的方式流行（`sealos run labring/kubernetes:<版本> ...`），但项目已转向桌面端应用交付，`labring/kubernetes` 集群镜像停留在 v1.33。新集群不建议再用它部署 Kubernetes 本身，存量离线环境可继续参考 https://sealos.io/docs 。

## 本仓库的示例网络规划

| 项 | 值 |
| --- | --- |
| 控制面节点 | `192.168.2.11`–`192.168.2.13` |
| 工作节点 | `192.168.2.21` 起 |
| API Server VIP | `192.168.2.100` |
| NFS 服务器 | `192.168.2.101` |
| MetalLB 地址池 | `192.168.2.210`–`192.168.2.250` |
| Pod CIDR | `10.244.0.0/16` |
| Service CIDR | `10.96.0.0/12` |

表中的 VIP `192.168.2.100` 主要给 kubeadm、RKE2、k3s、Talos 使用；kubeasz 默认用节点上的 kube-lb，不需要提前创建 VIP。
