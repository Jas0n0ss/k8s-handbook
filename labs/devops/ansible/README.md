# Ansible 配置管理：实验代码

本目录是 [Ansible 配置管理](https://k8s.404x.io/devops/ansible) 的配套代码。

| 路径 | 作用 |
| --- | --- |
| `ansible.cfg` | 默认 inventory、roles 路径、SSH pipelining |
| `inventory/hosts.yml` | 真实节点：3 台控制面 + 2 台 worker（`192.168.2.11–22`） |
| `inventory/docker.yml` | 本地测试：两个 Ubuntu 24.04 容器模拟节点 |
| `inventory/group_vars/all/` | 全局变量与 vault 示例 |
| `roles/node_baseline/` | kubeadm 节点准备：containerd、内核模块、sysctl、swap、kubelet/kubeadm/kubectl |
| `playbooks/node-baseline.yml` | 按 2 台一批滚动执行 role |
| `playbooks/k8s-apps.yml` | 用 kubernetes.core 安装 metrics-server 并部署示例应用 |
| `collections/requirements.yml` | kubernetes.core 6.6.0、community.docker 5.4.1 |

## 验证状态

```text
ansible-core 2.22.1 · kubernetes.core 6.6.0 · community.docker 5.4.1 · ansible-lint 26.11.1

ansible-lint                                   # Passed: 0 failure(s), 0 warning(s)，profile production
ansible-playbook --syntax-check playbooks/*.yml
ansible-playbook -i inventory/docker.yml playbooks/node-baseline.yml
  第一次：ok=9 changed=6 failed=0
  第二次：ok=9 changed=0 failed=0              # 幂等
```

`node-baseline.yml` 在 Ubuntu 24.04 容器上实际运行过（containerd 2.2.1），容器里跳过了内核、systemd 与 pkgs.k8s.io 相关步骤；`k8s-apps.yml` 只通过了语法检查与 lint，没有连真实集群运行。

## 本地测试

```bash
pip install -r requirements.txt
ansible-galaxy collection install -r collections/requirements.yml
docker run -d --name node-a ubuntu:24.04 sleep infinity
docker run -d --name node-b ubuntu:24.04 sleep infinity
docker exec node-a sh -c 'apt-get update && apt-get install -y python3'
docker exec node-b sh -c 'apt-get update && apt-get install -y python3'
ansible-playbook -i inventory/docker.yml playbooks/node-baseline.yml
```
