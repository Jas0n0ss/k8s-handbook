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

各工具装出来的 Kubernetes 版本不同，跟着各页的版本说明走，不要混用：

| 工具 | 本文对应的 Kubernetes 版本 |
| --- | --- |
| kubeadm | v1.37.3（`kubeadm-config.yaml` 里固定） |
| Kubespray v2.32 / kubeasz 3.7.1 | 1.36 |
| RKE2 / k3s | 安装脚本默认装当时最新的 stable（目前是 1.37）；要固定版本用 `INSTALL_RKE2_VERSION` / `INSTALL_K3S_VERSION` |
| Talos v1.14 | 1.37 |
| Cluster API 本地实验 | v1.37.0 |

学习用的单机集群（kind、minikube、k3d）见 [K8s 周边大全](/appendix/ecosystem#4-本地--轻量集群)。

## 怎么选

```mermaid
%% title: 选择部署工具
flowchart TB
  subgraph g0[" "]
    direction LR
    q0{{"只是学原理？"}}:::security -- 是 --> ka("kubeadm"):::backend
  end
  subgraph g1[" "]
    direction LR
    q1{{"批量交付很多集群？"}}:::security -- 是 --> ca("Cluster API"):::cloud
  end
  subgraph g2[" "]
    direction LR
    q2{{"边缘 / 小主机？"}}:::security -- 是 --> k3("k3s"):::frontend
  end
  subgraph g3[" "]
    direction LR
    q3{{"国内网络、要中文文档？"}}:::security -- 是 --> kz("kubeasz"):::backend
  end
  subgraph g4[" "]
    direction LR
    q4{{"团队熟悉 Ansible？"}}:::security -- 是 --> ks("Kubespray"):::backend
  end
  subgraph g5[" "]
    direction LR
    q5{{"要开箱加固？"}}:::security -- 是 --> r2("RKE2"):::security
  end
  ta("Talos<br/>不可变 OS"):::external
  g0 -- 否 --> g1
  g1 -- 否 --> g2
  g2 -- 否 --> g3
  g3 -- 否 --> g4
  g4 -- 否 --> g5
  g5 -- 否 --> ta
```

只有 3 台机器：3 台都做控制面并兼跑业务。kubeasz 按其页面「最少节点」一行配置；k3s、RKE2 的控制面默认就能调度业务 Pod；kubeadm 需要去掉控制面的污点（`kubectl taint nodes --all node-role.kubernetes.io/control-plane-`）。

建议的学习顺序：先用 kubeadm 手动搭一次（理解证书、etcd、静态 Pod、kubelet 的关系），再用 kubeasz、Kubespray 或 RKE2 做日常环境。

如果主要障碍是网络：kubeasz 自带国内镜像和离线包，最省事；Kubespray 需要节点能访问 `registry.k8s.io` 和 `quay.io`，或者自己准备镜像仓库。

## 部署完成后的统一验收

各页的「验收」一节给的是该工具特有的检查，装完之后再跑一遍下面这组通用检查，结果都正常才算可用：

1. 节点全部 `Ready`：`kubectl get nodes`
2. 系统组件全部 Running：`kubectl -n kube-system get pods`
3. API Server 健康：`kubectl get --raw='/readyz?verbose' | tail -1`，最后一行应是 `readyz check passed`
4. DNS 与网络可用：

   ```bash
   kubectl run dns-test --rm -it --restart=Never --image=busybox:1.38 -- nslookup kubernetes.default
   ```

   能解析出 `kubernetes.default.svc.cluster.local` 的地址即可。

5. 能跑起一个应用：按 [第一个应用](/start/first-app) 部署 demoapp 并访问成功。

## 常见术语

| 术语 | 一句话解释 |
| --- | --- |
| 控制面 / 工作节点 | 控制面运行 API Server、etcd、调度器等管理组件；工作节点运行业务 Pod |
| 堆叠 etcd | etcd 和控制面组件装在同一批机器上，省机器，本手册默认这种拓扑 |
| VIP | 一个不属于任何单台机器的虚拟 IP，哪台控制面活着就由哪台接管，客户端只认这个地址 |
| 静态 Pod | kubelet 直接读取本机 `/etc/kubernetes/manifests/` 下的文件运行的 Pod，不经过 API Server |
| ARP 宣告 | 在局域网里广播「这个 IP 在我这台机器上」，kube-vip、MetalLB 的 L2 模式靠它实现 VIP |
| cordon / drain | cordon 把节点标记为不可调度；drain 在 cordon 之后再把节点上的 Pod 赶走，升级、维护前使用 |
| inventory / playbook | Ansible 的两个概念：inventory 是机器清单，playbook 是要在这些机器上执行的步骤 |
| ipvs / strictARP | ipvs 是 kube-proxy 的一种转发模式；用 ipvs 时 MetalLB 的 L2 模式要求开启 strictARP |
| SAN（tls-san） | 证书里允许的访问地址列表，用来访问 API Server 的 IP 和域名都要写进去 |
| CIS / FIPS | CIS 是安全加固基线，FIPS 是美国政府的加密标准，RKE2 可以直接满足 |
| CNI | 给 Pod 分配 IP、打通 Pod 网络的插件，如 Calico、Cilium；装好之前节点是 `NotReady` |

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

与 [实验环境约定](/appendix/lab-environment) 一致，各工具页都按这张表配置：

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
