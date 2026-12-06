---
level: "L4 · 实战"
difficulty: "进阶"
duration: "70 分钟"
prereq: "Linux 基础、SSH、YAML；了解 kubeadm 节点准备"
verified: "2026-12 · ansible-core 2.22.1 · Ubuntu 24.04 容器（node-baseline）"
---

# Ansible 配置管理

> Terraform 负责「机器存在」，Ansible 负责「机器上装了什么、配成什么样」。在 Kubernetes 场景里，Ansible 最常见的用途是准备节点：装 containerd、改内核参数、关 swap、固定 kubelet 版本；其次是在集群建好后批量部署组件。这一章从 DevOps 的角度讲 Ansible：inventory、role、幂等、滚动执行、密钥和测试，并用一个真实跑过的节点准备 role 演示。

::: info 本文清单
代码位于 [`labs/devops/ansible/`](https://github.com/Jas0n0ss/k8s-handbook/tree/main/labs/devops/ansible)。`node-baseline.yml` 已在两个 Ubuntu 24.04 容器上实际运行，第二次运行 `changed=0`；`k8s-apps.yml` 通过了 `--syntax-check` 与 ansible-lint（production 配置），未连真实集群运行。
:::

## 你将学到

- 写一份按角色分组的 inventory，用 `group_vars` 区分环境与节点类型。
- 把节点准备写成 role：默认值、任务、模板、handler 各司其职。
- 理解幂等：为什么第二次运行必须是 `changed=0`，怎么用 `--check --diff` 预览变更。
- 用 `serial` 与 `max_fail_percentage` 滚动修改节点，失败时停在第一批。
- 用 `kubernetes.core` 集合以声明式方式部署 Helm chart 和 Kubernetes 资源。
- 用 Ansible Vault 管理密钥，用 ansible-lint 与容器测试把检查放进 CI。

## 为什么需要它

kubeadm 文档里的节点准备步骤大约有十几条命令。手工在 5 台机器上执行一遍不难，难的是三个月后：新加的第 6 台少了一条 sysctl，Pod 跨节点不通；有人在某台机器上 `apt upgrade` 把 kubelet 升到了下一个小版本，和控制面版本不匹配；containerd 的 cgroup 驱动配置在一半机器上是 `systemd`，另一半是 `cgroupfs`。

Shell 脚本能把命令串起来，但它描述的是「要执行什么」，第二次执行会再追加一行配置、再下载一次密钥。Ansible 的模块描述的是「最终应该是什么状态」：文件内容应当是这样、包应当是这个版本、服务应当是启动的。已经满足就什么都不做，这就是幂等。它让「再跑一遍」变成安全操作，也让配置漂移可以被检测。

## 核心概念

### Ansible 在工具链中的位置

| 工具 | 管什么 | 状态在哪里 |
| --- | --- | --- |
| Terraform | 云资源：VM、网络、负载均衡、托管集群 | state 文件 |
| Ansible | 操作系统内：包、文件、服务、用户、内核参数 | 目标机器本身 |
| Helm / Argo CD | 集群内：Deployment、Service、CRD | Kubernetes API |

Ansible 没有 state 文件，每次运行都会实时检查目标机器。好处是没有 state 需要保护和迁移；代价是它只管你写了的东西，删掉一个任务并不会把之前装的包卸载掉，要显式写一个 `state: absent` 的任务。

[Kubespray](../start/install/kubespray) 本身就是一组 Ansible playbook。理解本章的 role 结构之后，读 Kubespray 的代码会容易很多；需要完整的生产集群部署时直接用 Kubespray，自己写 role 适合补充公司特有的基线（审计 agent、内核参数、证书）。

### inventory：主机与分组

```yaml [inventory/hosts.yml]
all:
  vars:
    ansible_user: ops
    ansible_become: true
  children:
    k8s_control_plane:
      hosts:
        cp-1: { ansible_host: 192.168.2.11 }
        cp-2: { ansible_host: 192.168.2.12 }
        cp-3: { ansible_host: 192.168.2.13 }
    k8s_workers:
      hosts:
        worker-1: { ansible_host: 192.168.2.21 }
        worker-2: { ansible_host: 192.168.2.22 }
    k8s_nodes:
      children:
        k8s_control_plane:
        k8s_workers:
```

分组按「角色」而不是按「机房」或「编号」：playbook 写 `hosts: k8s_nodes`，新加机器只改 inventory。变量放在 `group_vars/<组名>/` 目录里，优先级从低到高是 role 默认值 → `group_vars/all` → `group_vars/<组>` → `host_vars/<主机>` → 命令行 `-e`。云上的机器经常变化，可以用动态 inventory 插件（如 `amazon.aws.aws_ec2`）按标签自动生成分组。

### role：可复用的单元

```text
roles/node_baseline/
├── defaults/main.yml      # 可被覆盖的默认值，role 的「接口」
├── tasks/main.yml         # 主流程
├── tasks/kube-packages.yml
├── templates/             # Jinja2 模板
├── handlers/main.yml      # 被 notify 触发、每次运行最多执行一次
└── meta/main.yml          # 平台、依赖、最低版本
```

`defaults/main.yml` 是 role 的接口，和 Terraform 模块的 `variables.tf` 地位相同：

```yaml [roles/node_baseline/defaults/main.yml]
node_baseline_kubernetes_version: "1.37.3"
node_baseline_manage_kernel: true
node_baseline_manage_services: true
node_baseline_install_kube_packages: true

node_baseline_sysctl:
  net.bridge.bridge-nf-call-iptables: 1
  net.bridge.bridge-nf-call-ip6tables: 1
  net.ipv4.ip_forward: 1
```

变量统一加 role 名前缀（`node_baseline_`），避免和其他 role 冲突，ansible-lint 的 production 配置也会检查这一点。

### 幂等与 handler

同样是「写一行配置」，两种写法的结果完全不同：

```yaml
# 不幂等：每次运行都追加一行
- name: Enable ip_forward
  ansible.builtin.shell: echo "net.ipv4.ip_forward = 1" >> /etc/sysctl.conf

# 幂等：文件内容由模板决定，内容相同就不改
- name: Persist sysctl settings
  ansible.builtin.template:
    src: k8s-sysctl.conf.j2
    dest: /etc/sysctl.d/99-kubernetes.conf
    mode: "0644"
  notify: Apply sysctl
```

`notify` 只在任务结果为 `changed` 时触发 handler。sysctl 文件没变，就不执行 `sysctl --system`；containerd 配置没变，就不重启 containerd。这让 playbook 可以每天跑一次做巡检而不打扰业务。

必须用 `command` 或 `shell` 时，给它幂等的条件：`creates:` 指定一个文件，存在就跳过；或者用 `changed_when` 明确告诉 Ansible 什么情况算变更。

```yaml [roles/node_baseline/tasks/main.yml]
- name: Generate default containerd config
  ansible.builtin.shell: containerd config default > /etc/containerd/config.toml
  args:
    creates: /etc/containerd/config.toml
  notify: Restart containerd

- name: Use systemd cgroup driver for runc
  ansible.builtin.replace:
    path: /etc/containerd/config.toml
    regexp: '(\s+)SystemdCgroup = false'
    replace: '\1SystemdCgroup = true'
  notify: Restart containerd
```

### 版本固定

kubelet、kubeadm、kubectl 必须和控制面版本匹配，而且不能被 `apt upgrade` 顺手升级：

```yaml [roles/node_baseline/tasks/kube-packages.yml]
- name: Install pinned kubelet, kubeadm and kubectl
  ansible.builtin.apt:
    name:
      - "kubelet={{ node_baseline_kubernetes_version }}-*"
      - "kubeadm={{ node_baseline_kubernetes_version }}-*"
      - "kubectl={{ node_baseline_kubernetes_version }}-*"
    state: present
    allow_change_held_packages: true

- name: Hold Kubernetes packages
  ansible.builtin.dpkg_selections:
    name: "{{ item }}"
    selection: hold
  loop: [kubelet, kubeadm, kubectl]
```

升级时只改 `node_baseline_kubernetes_version` 一个变量。注意这只是装包，kubeadm 的升级流程（`kubeadm upgrade plan/apply`、逐台排空）仍然要按 [集群升级](../start/upgrade) 一章执行。

### 滚动执行

```yaml [playbooks/node-baseline.yml]
- name: Prepare Kubernetes nodes
  hosts: k8s_nodes
  become: true
  serial: 2
  max_fail_percentage: 0
  roles:
    - node_baseline
```

默认情况下 Ansible 同时在所有主机上执行每个任务。对正在运行的集群，这意味着一个错误的 containerd 配置会同时重启所有节点的运行时。`serial: 2` 让 Ansible 一次只处理 2 台，这一批全部完成再进入下一批；`max_fail_percentage: 0` 让任何一台失败就停止后续批次。控制面节点可以再保守一点，单独一个 play 用 `serial: 1`。

### 用 Ansible 管集群里的资源

`kubernetes.core` 集合让 Ansible 可以直接调用 Kubernetes API 和 Helm：

```yaml [playbooks/k8s-apps.yml]
- name: Install metrics-server
  kubernetes.core.helm:
    name: metrics-server
    chart_ref: metrics-server/metrics-server
    chart_version: "{{ metrics_server_chart_version }}"
    release_namespace: kube-system
    wait: true

- name: Deploy demo app
  kubernetes.core.k8s:
    state: present
    namespace: "{{ app_namespace }}"
    template: templates/whoami.yaml.j2
    apply: true
    wait: true
    wait_condition:
      type: Available
      status: "True"
```

它适合「集群初始化」这类一次性或低频的工作：装 CNI、metrics-server、cert-manager，创建命名空间与 RBAC。业务应用的持续交付仍然交给 [GitOps](../tech/gitops)：Ansible 运行完就结束了，没有人持续对比集群现状与期望状态；Argo CD 会一直盯着。一个常见的分工是 Ansible 把 Argo CD 本身装上，之后的一切交给 Argo CD。

### 密钥：Ansible Vault

```bash
cp inventory/group_vars/all/vault.yml.example inventory/group_vars/all/vault.yml
ansible-vault encrypt inventory/group_vars/all/vault.yml
```

加密后的文件可以提交到 Git，运行时用 `--ask-vault-pass` 或 `--vault-password-file` 解密。两条约定能省很多麻烦：vault 里的变量统一加 `vault_` 前缀，在普通变量文件里写 `registry_password: "{{ vault_registry_password }}"` 引用，这样 `grep` 就能看出哪些值来自 vault；CI 里的 vault 密码放在 CI 平台的密钥存储里，通过文件传给 `--vault-password-file`，不要放进环境变量的明文日志。已经有 HashiCorp Vault 或云厂商密钥服务的团队，可以用对应的 lookup 插件运行时读取，不在仓库里保存任何密文。

### 测试与 CI

| 层次 | 工具 | 发现什么 |
| --- | --- | --- |
| 语法 | `ansible-playbook --syntax-check` | YAML 错误、未知模块 |
| 规范 | ansible-lint（production 配置） | 非幂等的 `shell`、缺少 `mode`、变量未加前缀、使用短模块名 |
| 预演 | `--check --diff` | 在真实机器上会改哪些文件、改成什么样 |
| 集成 | 容器或 VM 里真实运行两次 | 任务能否成功、第二次是否 `changed=0` |

Molecule 是 role 集成测试的标准框架，它把「起容器 → 运行 role → 再运行一次检查幂等 → 验证 → 销毁」封装成一条命令。本章的实验用最朴素的方式做同样的事，便于看清每一步。

## 动手实验

### 实验一：准备环境与本地「节点」

**目标**：不需要虚拟机，用两个 Ubuntu 24.04 容器模拟节点。

**环境**：Python 3.10+、Docker；代码位于 `labs/devops/ansible/`。

```bash
cd labs/devops/ansible
pip install -r requirements.txt
ansible-galaxy collection install -r collections/requirements.yml
```

```bash
docker run -d --name node-a ubuntu:24.04 sleep infinity
docker run -d --name node-b ubuntu:24.04 sleep infinity
```

```bash
docker exec node-a sh -c 'apt-get update && apt-get install -y python3'
docker exec node-b sh -c 'apt-get update && apt-get install -y python3'
```

`inventory/docker.yml` 用 `community.docker.docker` 连接插件直接 `docker exec` 进容器，不需要 SSH。容器里没有 systemd，也不能改宿主机内核，所以这份 inventory 关掉了 `node_baseline_manage_kernel`、`node_baseline_manage_services` 与 `node_baseline_install_kube_packages`。

### 实验二：静态检查

**目标**：在运行之前发现问题。

```bash
ansible-playbook --syntax-check -i inventory/docker.yml playbooks/node-baseline.yml playbooks/k8s-apps.yml
```

```bash
ansible-lint
```

预期输出：

```text
Passed: 0 failure(s), 0 warning(s) in 16 files processed of 19 encountered. Profile 'production' was required, and it passed.
```

试着把 `Persist sysctl settings` 任务改成上文那种 `shell: echo ... >>` 的写法再跑 lint，会看到 `no-changed-when` 规则报错：这个 `shell` 任务每次都会被当成变更。

### 实验三：第一次运行

**目标**：role 在两个节点上执行成功。

```bash
ansible-playbook -i inventory/docker.yml playbooks/node-baseline.yml
```

预期最后的汇总：

```text
PLAY RECAP *********************************************************************
node-a                     : ok=9    changed=6    unreachable=0    failed=0    skipped=6    rescued=0    ignored=0
node-b                     : ok=9    changed=6    unreachable=0    failed=0    skipped=6    rescued=0    ignored=0
```

6 个 `changed` 分别是：安装软件包、创建配置目录、写内核模块配置、写 sysctl 配置、生成 containerd 默认配置、把 cgroup 驱动改成 systemd。6 个 `skipped` 是被关掉的内核、swap、服务与 Kubernetes 软件包步骤，以及两个 handler。确认结果：

```bash
docker exec node-a grep -n SystemdCgroup /etc/containerd/config.toml
docker exec node-a cat /etc/sysctl.d/99-kubernetes.conf
```

```text
109:            SystemdCgroup = true
# Ansible managed
fs.inotify.max_user_instances = 8192
fs.inotify.max_user_watches = 524288
net.bridge.bridge-nf-call-ip6tables = 1
net.bridge.bridge-nf-call-iptables = 1
net.ipv4.ip_forward = 1
```

Ubuntu 24.04 仓库里的 containerd 已经是 2.x（实验时为 2.2.1），默认配置里仍然有 `SystemdCgroup = false` 这一行，`replace` 任务把它改成了 `true`。

### 实验四：验证幂等

**目标**：第二次运行什么都不改。

```bash
ansible-playbook -i inventory/docker.yml playbooks/node-baseline.yml
```

```text
node-a                     : ok=9    changed=0    unreachable=0    failed=0    skipped=4    rescued=0    ignored=0
node-b                     : ok=9    changed=0    unreachable=0    failed=0    skipped=4    rescued=0    ignored=0
```

`changed=0` 是 role 合格的最低标准。handler 也没有被触发，所以 `skipped` 比第一次少了两个。如果某个任务每次都报 `changed`，它要么不是幂等的，要么缺了 `changed_when`。

### 实验五：用 check 与 diff 预览变更

**目标**：在改动生效之前，看到每台机器上会改什么。

给 sysctl 加一项 `vm.max_map_count`（Elasticsearch 之类的负载需要），用 `--check --diff` 预演：

```bash
ansible-playbook -i inventory/docker.yml playbooks/node-baseline.yml --check --diff --limit node-a \
  -e '{"node_baseline_sysctl":{"net.bridge.bridge-nf-call-iptables":1,"net.bridge.bridge-nf-call-ip6tables":1,"net.ipv4.ip_forward":1,"fs.inotify.max_user_instances":8192,"fs.inotify.max_user_watches":524288,"vm.max_map_count":262144}}'
```

```text
TASK [node_baseline : Persist sysctl settings] *********************************
--- before: /etc/sysctl.d/99-kubernetes.conf
+++ after: /root/.ansible/tmp/ansible-local-xxxx/k8s-sysctl.conf.j2
@@ -4,3 +4,4 @@
 net.bridge.bridge-nf-call-ip6tables = 1
 net.bridge.bridge-nf-call-iptables = 1
 net.ipv4.ip_forward = 1
+vm.max_map_count = 262144

changed: [node-a]
```

check 模式不会真正写文件。把这个 diff 贴到变更评审里，和 Terraform 的 plan 是同样的作用。真实环境里把新值写进 `group_vars`，而不是用 `-e`。

### 实验六：在真实节点上运行

**目标**：把 role 用在 kubeadm 节点上。

**环境**：5 台 Ubuntu 24.04 虚拟机，IP 与 [实验环境约定](../appendix/lab-environment) 一致，`ops` 用户可以免密 sudo。

```bash
ansible k8s_nodes -m ansible.builtin.ping
```

```bash
ansible-playbook playbooks/node-baseline.yml --check --diff
ansible-playbook playbooks/node-baseline.yml
```

这一次默认 inventory 是 `inventory/hosts.yml`，内核模块、sysctl、swap、containerd 重启和 Kubernetes 软件包步骤都会执行，执行顺序按 `serial: 2` 分三批。完成后验证：

```bash
ansible k8s_nodes -m ansible.builtin.command -a "kubeadm version -o short"
ansible k8s_nodes -m ansible.builtin.command -a "sysctl net.ipv4.ip_forward"
```

每台都应输出 `v1.37.3` 和 `net.ipv4.ip_forward = 1`。接下来按 [kubeadm 安装](../start/install/kubeadm) 一章初始化集群。集群就绪后：

```bash
ansible-playbook playbooks/k8s-apps.yml
```

最后一个任务输出 `whoami 2/2 ready` 即完成。

### 清理

```bash
docker stop node-a node-b
docker container prune -f
```

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| `Destination directory /etc/modules-load.d does not exist` | 精简镜像或最小化安装没有这个目录 | 先用 `file` 任务创建目录（本 role 已处理） |
| `sudo: not found` | 目标机器是容器或没有 sudo | 容器 inventory 设 `ansible_become: false` |
| 第二次运行仍有 `changed` | `shell`/`command` 没有 `creates` 或 `changed_when` | 改用对应模块，或补上条件 |
| `kubeadm init` 报 cgroup 驱动不一致 | containerd 仍是 `cgroupfs` | 确认 `SystemdCgroup = true` 且 containerd 已重启 |
| apt 报 `held packages were changed` | 升级被 hold 的包 | 任务里加 `allow_change_held_packages: true` |
| `kubernetes.core.k8s` 报 `Failed to import the required Python library (kubernetes)` | 控制机缺 Python 客户端 | `pip install kubernetes` |

## 进阶挑战

1. 用 Molecule 改写实验三与实验四，在 CI 里自动运行「converge → idempotence → verify」。
2. 把 `inventory/hosts.yml` 换成 `amazon.aws.aws_ec2` 动态 inventory，按 `Role=k8s-node` 标签自动发现 EC2 节点。
3. 给 role 加一个 `node_baseline_registry_mirrors` 变量，生成 containerd 的 `hosts.toml`，把 `docker.io` 指向内网 Harbor。
4. 写一个每天运行的 `--check` 任务，任何主机出现 `changed` 就发告警，作为节点配置的漂移检测。

## 小结

Ansible 在 Kubernetes 体系里的位置很清楚：Terraform 把机器建出来，Ansible 把机器配成节点，Helm 和 Argo CD 接管集群里的一切。写好 Ansible 的关键是幂等：用模块描述状态而不是用 shell 堆命令，用 handler 只在必要时重启服务，用 `--check --diff` 在变更前看到结果，用 `serial` 让失败停在第一批。

做到第二次运行 `changed=0`，「再跑一遍」就成了最便宜的修复手段和巡检手段。

## 延伸阅读

- [Terraform 工程实践](terraform)：Ansible 之前的那一层，以及同样的测试与 CI 思路。
- [Kubespray](../start/install/kubespray)：用 Ansible 部署完整生产集群。
- [kubeadm 安装](../start/install/kubeadm)：节点准备之后的集群初始化步骤。
- [基础设施即代码：Terraform、Cluster API 与 Crossplane](iac)：配置管理在三层 IaC 中的位置。
- [Ansible 文档：Tips and tricks](https://docs.ansible.com/ansible/latest/tips_tricks/index.html)：目录结构、变量优先级与滚动更新的官方建议。
