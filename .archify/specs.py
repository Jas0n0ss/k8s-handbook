#!/usr/bin/env python3
"""Archify 图源：每个函数调用描述一张图，生成 .archify/<name>/candidate.json。

W  = workflow（泳道 + 列，列号 0..5）
SEQ = sequence
LC = lifecycle
节点元组：(id, lane, col, type, label, sublabel[, yOffset])
边元组：(from, to[, label[, variant[, role]]])
"""
import json, os, sys

ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = 'docs/public/diagrams'
SPECS = {}


def W(name, title, lanes, nodes, edges, main=None):
    ls = []
    for l in lanes:
        d = {'id': l[0], 'label': l[1]}
        if len(l) > 2 and l[2]:
            d['variant'] = 'exception'
        ls.append(d)
    ns = []
    for n in nodes:
        d = {'id': n[0], 'lane': n[1], 'col': n[2], 'type': n[3], 'label': n[4]}
        if len(n) > 5 and n[5]:
            d['sublabel'] = n[5]
        if len(n) > 6 and n[6]:
            d['yOffset'] = n[6]
        ns.append(d)
    es = []
    for i, e in enumerate(edges):
        d = {'id': f'e{i+1}-{e[0]}-{e[1]}', 'from': e[0], 'to': e[1]}
        if len(e) > 2 and e[2]:
            d['label'] = e[2]
        if len(e) > 3 and e[3]:
            d['variant'] = e[3]
        if len(e) > 4 and e[4]:
            d['role'] = e[4]
        es.append(d)
    doc = {
        'schema_version': 2,
        'diagram_type': 'workflow',
        'meta': {'title': title, 'locale': 'zh-CN', 'quality_profile': 'showcase', 'output': f'{OUT}/{name}.html'},
        'lanes': ls,
        'nodes': ns,
        'edges': es,
    }
    if main:
        doc['mainPath'] = main
    SPECS[name] = ('workflow', doc)


def SEQ(name, title, participants, messages, segments=None):
    ps = [{'id': p[0], 'type': p[1], 'label': p[2], **({'sublabel': p[3]} if len(p) > 3 and p[3] else {})} for p in participants]
    ms = []
    y = 170
    for i, m in enumerate(messages):
        d = {'id': f'm{i+1}', 'from': m[0], 'to': m[1], 'y': y, 'label': m[2]}
        if len(m) > 3 and m[3]:
            d['variant'] = m[3]
        if len(m) > 4 and m[4]:
            d['note'] = m[4]
            y += 58
        else:
            y += 34
        ms.append(d)
    doc = {
        'schema_version': 1,
        'diagram_type': 'sequence',
        'meta': {'title': title, 'locale': 'zh-CN', 'quality_profile': 'showcase', 'output': f'{OUT}/{name}.html'},
        'participants': ps,
        'messages': ms,
    }
    if segments:
        doc['segments'] = [{'from': s[0], 'to': s[1], 'label': s[2]} for s in segments]
    SPECS[name] = ('sequence', doc)


def LC(name, title, main, states, transitions):
    st = []
    for s in states:
        d = {'id': s[0], 'type': s[1], 'label': s[2]}
        if len(s) > 3 and s[3]:
            d['sublabel'] = s[3]
        st.append(d)
    tr = [{'id': f't{i+1}', 'from': t[0], 'to': t[1], 'label': t[2]} for i, t in enumerate(transitions)]
    doc = {
        'schema_version': 3,
        'diagram_type': 'lifecycle',
        'meta': {'title': title, 'locale': 'zh-CN', 'quality_profile': 'showcase', 'output': f'{OUT}/{name}.html'},
        'mainPath': main,
        'states': st,
        'transitions': tr,
    }
    SPECS[name] = ('lifecycle', doc)


# ---------------------------------------------------------------- start/
W('start-index-1', '学习路线：五个阶段',
  [('path', '学习阶段')],
  [('env', 'path', 0, 'external', '01 环境', '3–5 天'),
   ('core', 'path', 1, 'backend', '02 核心对象', '2 周'),
   ('plat', 'path', 2, 'cloud', '03 平台能力', '3 周'),
   ('deliv', 'path', 3, 'messagebus', '04 交付实战', '2 周'),
   ('prod', 'path', 4, 'security', '05 生产化', '持续')],
  [('env', 'core'), ('core', 'plat'), ('plat', 'deliv'), ('deliv', 'prod')],
  ['env', 'core', 'plat', 'deliv', 'prod'])

W('start-hands-on-path-m1', '动手路线：部署 → 理解 → 学习 → 掌握',
  [('stage', '阶段'), ('topic', '重点内容')],
  [('s1', 'stage', 0, 'external', '阶段 1 · 部署'),
   ('s2', 'stage', 1, 'backend', '阶段 2 · 理解'),
   ('s3', 'stage', 2, 'cloud', '阶段 3 · 学习'),
   ('s4', 'stage', 3, 'security', '阶段 4 · 掌握'),
   ('a1', 'topic', 0, 'frontend', 'kind / k3s', 'kubeadm'),
   ('a2', 'topic', 1, 'frontend', '网络 存储', '入口'),
   ('a3', 'topic', 2, 'frontend', 'GitOps 监控', '日志 备份 安全'),
   ('a4', 'topic', 3, 'frontend', 'HA 升级', '故障演练 认证')],
  [('s1', 's2'), ('s2', 's3'), ('s3', 's4'),
   ('s1', 'a1', '', 'dashed', 'branch'), ('s2', 'a2', '', 'dashed', 'branch'),
   ('s3', 'a3', '', 'dashed', 'branch'), ('s4', 'a4', '', 'dashed', 'branch')],
  ['s1', 's2', 's3', 's4'])

W('start-foundation-1', 'Kubernetes 组件关系',
  [('cp', '控制平面'), ('node', '工作节点'), ('plug', '插件接口')],
  [('sch', 'cp', 0, 'backend', 'kube-scheduler', '选节点'),
   ('cm', 'cp', 1, 'backend', 'controller-manager', '调谐循环'),
   ('api', 'cp', 2, 'security', 'kube-apiserver', '唯一入口'),
   ('etcd', 'cp', 3, 'database', 'etcd', '集群状态'),
   ('kl', 'node', 2, 'backend', 'kubelet', '管理 Pod'),
   ('cr', 'node', 3, 'backend', 'containerd', 'CRI 实现'),
   ('rc', 'node', 4, 'backend', 'runc', 'OCI 运行时'),
   ('kp', 'node', 1, 'messagebus', 'kube-proxy', 'Service 规则'),
   ('cni', 'plug', 1, 'cloud', 'CNI 插件', '分配 Pod IP'),
   ('csi', 'plug', 3, 'database', 'CSI 驱动', '挂载卷')],
  [('sch', 'api', '绑定 Pod'), ('cm', 'api', 'watch / 写 status'), ('api', 'etcd', '读写'),
   ('api', 'kl', '下发 PodSpec', 'emphasis'), ('kl', 'cr', 'CRI'), ('cr', 'rc', 'OCI'),
   ('cni', 'kl', 'Pod 网络', 'dashed'), ('csi', 'cr', '卷', 'dashed'), ('kp', 'kl', '', 'dashed')],
  ['api', 'kl', 'cr', 'rc'])

W('start-foundation-2', 'Pod 网络：跨节点通信与 Service 访问',
  [('n1', '节点 1'), ('fabric', '节点之间'), ('n2', '节点 2')],
  [('pa', 'n1', 0, 'frontend', 'Pod A', '10.244.1.5'),
   ('br1', 'n1', 1, 'backend', 'cni0 网桥', 'veth 对'),
   ('dns', 'n1', 3, 'security', 'CoreDNS', '解析 Service 名'),
   ('rt', 'fabric', 2, 'cloud', '路由 / overlay 隧道', 'VXLAN / BGP'),
   ('kp', 'fabric', 4, 'messagebus', 'kube-proxy / eBPF', 'Service VIP 转发'),
   ('br2', 'n2', 3, 'backend', 'cni0 网桥'),
   ('pb', 'n2', 4, 'frontend', 'Pod B', '10.244.2.7')],
  [('pa', 'br1', 'veth'), ('br1', 'rt'), ('rt', 'br2'), ('br2', 'pb'),
   ('dns', 'pa', '解析', 'dashed', 'return'), ('pa', 'kp', '访问 Service VIP', 'dashed', 'branch'), ('kp', 'pb', 'DNAT', 'dashed')],
  ['pa', 'br1', 'rt', 'br2', 'pb'])

W('start-first-app-1', '第一个应用：从客户端到 Pod',
  [('edge', '入口'), ('svc', '服务'), ('work', '工作负载')],
  [('u', 'edge', 0, 'external', '客户端'),
   ('ing', 'edge', 1, 'frontend', 'Ingress', 'demo.home.arpa'),
   ('s', 'svc', 2, 'messagebus', 'Service', 'demoapp'),
   ('p1', 'work', 3, 'backend', 'Pod v1', '副本 1'),
   ('p2', 'work', 3, 'backend', 'Pod v1', '副本 2', 72),
   ('d', 'work', 5, 'cloud', 'Deployment', 'replicas: 2')],
  [('u', 'ing'), ('ing', 's', 'Host 路由'), ('s', 'p1', '负载均衡'), ('s', 'p2'),
   ('d', 'p1', '管理', 'dashed', 'return'), ('d', 'p2', '', 'dashed', 'return')],
  ['u', 'ing', 's', 'p1'])

W('start-upgrade-1', 'kubeadm 集群升级顺序',
  [('cp', '控制平面'), ('wk', '工作节点')],
  [('bk', 'cp', 0, 'database', '备份', 'etcd 快照 + 清单'),
   ('apply', 'cp', 1, 'security', 'kubeadm upgrade apply', '升级控制面组件'),
   ('cpk', 'cp', 2, 'backend', '升级 kubelet', '控制面节点'),
   ('drain', 'wk', 3, 'messagebus', 'drain worker', '逐台进行'),
   ('wup', 'wk', 4, 'backend', '升级 kubeadm / kubelet', 'upgrade node'),
   ('unc', 'wk', 5, 'cloud', 'uncordon', '跑验证清单')],
  [('bk', 'apply'), ('apply', 'cpk'), ('cpk', 'drain'), ('drain', 'wup'), ('wup', 'unc'),
   ('unc', 'drain', '下一台', 'dashed', 'return')],
  ['bk', 'apply', 'cpk', 'drain', 'wup', 'unc'])

W('start-install-index-m1', '选择部署工具',
  [('q', '问题'), ('tool', '推荐工具')],
  [('q1', 'q', 0, 'security', '目的？'),
   ('q2', 'q', 2, 'security', '机器类型？'),
   ('q3', 'q', 4, 'security', '运维偏好？'),
   ('ka', 'tool', 0, 'backend', 'kubeadm', '学习原理'),
   ('ca', 'tool', 1, 'cloud', 'Cluster API', '批量交付集群'),
   ('k3', 'tool', 2, 'frontend', 'k3s', '边缘 / 资源少'),
   ('ks', 'tool', 3, 'backend', 'kubeasz / Kubespray', 'Ansible · 中文 / 英文'),
   ('r2', 'tool', 4, 'security', 'RKE2', '开箱加固'),
   ('ta', 'tool', 5, 'external', 'Talos', '不管操作系统')],
  [('q1', 'ka', '学习原理'), ('q1', 'ca', '批量多集群'), ('q1', 'q2', '长期运行'),
   ('q2', 'k3', '边缘'), ('q2', 'q3', '服务器 / VM'),
   ('q3', 'ks', 'Ansible'), ('q3', 'r2', '配合 Rancher'), ('q3', 'ta', '不可变 OS')],
  ['q1', 'q2', 'q3', 'ta'])

W('start-install-kubeadm-m1', 'kubeadm 高可用拓扑：堆叠 etcd + kube-vip',
  [('entry', '入口'), ('cp', '控制平面（每台：apiserver + etcd）'), ('wk', '工作节点')],
  [('w1', 'entry', 0, 'external', 'worker-1', '192.168.2.21'),
   ('w2', 'entry', 0, 'external', 'worker-2', '192.168.2.22', 72),
   ('vip', 'entry', 2, 'security', 'VIP :6443', '192.168.2.100 · kube-vip'),
   ('cp1', 'cp', 3, 'backend', 'cp-1', '192.168.2.11'),
   ('cp2', 'cp', 4, 'backend', 'cp-2', '192.168.2.12'),
   ('cp3', 'cp', 5, 'backend', 'cp-3', '192.168.2.13'),
   ('e', 'wk', 4, 'database', 'etcd 集群', '3 成员 Raft')],
  [('w1', 'vip'), ('w2', 'vip'), ('vip', 'cp1'), ('vip', 'cp2'), ('vip', 'cp3'),
   ('cp1', 'e', '', 'dashed'), ('cp2', 'e', '', 'dashed'), ('cp3', 'e', '', 'dashed')],
  ['w1', 'vip', 'cp1'])

W('start-install-cluster-api-m1', 'Cluster API：用一个管理集群创建多个集群',
  [('in', '声明'), ('mgmt', '管理集群'), ('out', '工作负载集群')],
  [('yaml', 'in', 0, 'external', 'Cluster YAML', 'MachineDeployment'),
   ('capi', 'mgmt', 1, 'backend', 'CAPI 核心控制器'),
   ('kcp', 'mgmt', 2, 'security', 'KubeadmControlPlane'),
   ('infra', 'mgmt', 3, 'cloud', 'Infrastructure Provider', 'Docker / vSphere / AWS'),
   ('wa', 'out', 4, 'frontend', '集群 A'),
   ('wb', 'out', 5, 'frontend', '集群 B')],
  [('yaml', 'capi', 'kubectl apply'), ('capi', 'kcp'), ('kcp', 'infra'),
   ('infra', 'wa', '创建机器并引导'), ('infra', 'wb', '创建机器并引导')],
  ['yaml', 'capi', 'kcp', 'infra', 'wa'])

W('start-install-kubeadm-m2', 'kubeadm 高可用部署流程',
  [('node', '每台节点'), ('cp', '第一台控制面'), ('join', '其余节点')],
  [('prep', 'node', 0, 'external', '准备系统', 'swap / 内核 / containerd'),
   ('kv', 'cp', 1, 'security', 'kube-vip', 'VIP 192.168.2.100'),
   ('init', 'cp', 2, 'backend', 'kubeadm init', '上传证书'),
   ('cni', 'cp', 3, 'cloud', '安装 CNI', 'Cilium'),
   ('j1', 'join', 3, 'messagebus', '加入控制面', '--control-plane'),
   ('j2', 'join', 4, 'messagebus', '加入工作节点', 'kubeadm join'),
   ('ver', 'join', 5, 'frontend', '验收', 'Ready + CoreDNS')],
  [('prep', 'kv'), ('kv', 'init'), ('init', 'cni'), ('cni', 'j1'), ('cni', 'j2'),
   ('j1', 'ver'), ('j2', 'ver')],
  ['prep', 'kv', 'init', 'cni', 'j2', 'ver'])

W('start-install-kubeasz-m1', 'kubeasz 部署流程',
  [('deploy', '部署节点（cp-1）'), ('node', '集群节点')],
  [('down', 'deploy', 0, 'external', 'ezdown -D', '代码 / 二进制 / 镜像'),
   ('ctr', 'deploy', 1, 'cloud', 'ezdown -S', '启动 kubeasz 容器'),
   ('new', 'deploy', 2, 'security', 'ezctl new', '生成 hosts / config'),
   ('edit', 'deploy', 3, 'backend', '改 hosts + config.yml', 'IP、网段、CNI'),
   ('setup', 'deploy', 4, 'messagebus', 'ezctl setup all', 'Ansible 分步安装'),
   ('ver', 'deploy', 5, 'frontend', '验收', 'Ready + 插件'),
   ('prep', 'node', 3, 'cloud', '节点就绪', 'SSH / 时间 / swap')],
  [('down', 'ctr'), ('ctr', 'new'), ('new', 'edit'), ('edit', 'setup'),
   ('prep', 'setup', '前置'), ('setup', 'ver')],
  ['down', 'ctr', 'new', 'edit', 'setup', 'ver'])

W('start-install-kubespray-m1', 'Kubespray 部署流程',
  [('ctl', '控制机'), ('node', '节点')],
  [('prep', 'node', 0, 'cloud', '节点准备', 'Python / 时间 / swap'),
   ('inv', 'ctl', 0, 'external', 'inventory', '3 控制面 + 2 工作节点'),
   ('ping', 'ctl', 1, 'security', 'ansible ping', 'SSH 免密'),
   ('run', 'ctl', 2, 'messagebus', 'cluster.yml', '安装全部组件'),
   ('kube', 'node', 3, 'backend', 'kubeadm + CNI', '由 playbook 驱动'),
   ('ver', 'ctl', 5, 'frontend', '验收', 'get nodes / pods')],
  [('prep', 'inv', '先做'), ('inv', 'ping'), ('ping', 'run'), ('run', 'kube'),
   ('kube', 'ver')],
  ['inv', 'ping', 'run', 'kube', 'ver'])

W('start-install-rke2-m1', 'RKE2 高可用部署流程',
  [('lb', '固定注册地址'), ('cp', '控制面'), ('wk', '工作节点')],
  [('vip', 'lb', 0, 'security', 'VIP :9345 / :6443', 'kube-vip 或外部 LB'),
   ('s1', 'cp', 1, 'backend', '首台 server', '生成 token'),
   ('s2', 'cp', 3, 'backend', '其余 server', 'server: VIP'),
   ('agent', 'wk', 4, 'messagebus', 'rke2-agent', 'token + server'),
   ('ver', 'wk', 5, 'frontend', '验收', 'Ready + CoreDNS')],
  [('vip', 's1', '注册地址'), ('s1', 's2', '加入'), ('s2', 'agent', '注册'),
   ('agent', 'ver')],
  ['vip', 's1', 's2', 'agent', 'ver'])

W('start-install-k3s-m1', 'k3s 高可用部署流程',
  [('cp', '控制面'), ('wk', '工作节点')],
  [('s1', 'cp', 0, 'backend', '首台 server', 'cluster-init: true'),
   ('e', 'cp', 1, 'database', 'embedded etcd', '3 成员'),
   ('s2', 'cp', 2, 'backend', '其余 server', 'server: VIP'),
   ('agent', 'wk', 4, 'messagebus', 'k3s agent', 'K3S_URL + TOKEN'),
   ('ver', 'wk', 5, 'frontend', '验收', 'Ready + CoreDNS')],
  [('s1', 'e'), ('e', 's2'), ('s2', 'agent'), ('agent', 'ver')],
  ['s1', 'e', 's2', 'agent', 'ver'])

W('start-install-talos-m1', 'Talos 部署流程',
  [('boot', '引导'), ('cp', '控制面'), ('wk', '工作节点')],
  [('iso', 'boot', 0, 'external', '启动 ISO', '维护模式 + DHCP'),
   ('gen', 'cp', 1, 'security', '生成配置', 'talosctl gen config'),
   ('ap', 'cp', 2, 'backend', 'apply-config', 'controlplane.yaml'),
   ('boot1', 'cp', 3, 'database', 'bootstrap etcd', '只执行一次'),
   ('kc', 'wk', 4, 'cloud', 'kubeconfig + CNI', 'Cilium'),
   ('ver', 'wk', 5, 'frontend', '验收', 'talosctl health')],
  [('iso', 'gen'), ('gen', 'ap'), ('ap', 'boot1'), ('boot1', 'kc'), ('kc', 'ver')],
  ['iso', 'gen', 'ap', 'boot1', 'kc', 'ver'])

W('start-install-cluster-api-m2', 'Cluster API 本地实验流程',
  [('mgmt', '管理集群'), ('work', '工作负载集群')],
  [('kind', 'mgmt', 0, 'external', 'kind 建管理集群', 'capi-mgmt'),
   ('init', 'mgmt', 1, 'security', 'clusterctl init', 'docker provider'),
   ('gen', 'mgmt', 2, 'backend', 'generate cluster', 'capi-demo.yaml'),
   ('apply', 'mgmt', 3, 'messagebus', 'kubectl apply', '创建机器'),
   ('kc', 'work', 4, 'cloud', '取 kubeconfig', '+ Cilium'),
   ('ver', 'work', 5, 'frontend', '验收', 'clusterctl describe')],
  [('kind', 'init'), ('init', 'gen'), ('gen', 'apply'), ('apply', 'kc'), ('kc', 'ver')],
  ['kind', 'init', 'gen', 'apply', 'kc', 'ver'])

# ---------------------------------------------------------------- core/
W('core-index-1', '控制循环：期望状态与实际状态',
  [('state', '状态'), ('ctrl', '控制器')],
  [('spec', 'state', 0, 'frontend', '期望状态', 'spec'),
   ('status', 'state', 3, 'database', '实际状态', 'status'),
   ('cmp', 'ctrl', 1, 'security', '比较', 'watch 变化'),
   ('noop', 'ctrl', 2, 'external', '什么都不做'),
   ('act', 'ctrl', 2, 'backend', '采取行动', '创建 / 删除 / 更新', 80)],
  [('spec', 'cmp'), ('status', 'cmp', '', '', 'return'), ('cmp', 'noop', '一致'),
   ('cmp', 'act', '不一致', 'emphasis'), ('act', 'status', '改变现实')],
  ['spec', 'cmp', 'act', 'status'])

W('core-index-2', '控制平面与节点的通信关系',
  [('client', '客户端'), ('cp', '控制平面'), ('node', '节点')],
  [('u', 'client', 0, 'external', 'kubectl', 'API 客户端'),
   ('api', 'cp', 1, 'security', 'kube-apiserver'),
   ('etcd', 'cp', 0, 'database', 'etcd'),
   ('sch', 'cp', 2, 'backend', 'kube-scheduler'),
   ('cm', 'cp', 3, 'backend', 'controller-manager'),
   ('k1', 'node', 2, 'backend', 'kubelet', 'node-01'),
   ('k2', 'node', 3, 'backend', 'kubelet', 'node-02')],
  [('u', 'api', 'REST'), ('api', 'etcd', '读写'), ('sch', 'api', '绑定 Pod', '', 'return'),
   ('cm', 'api', 'watch / 更新', '', 'return'), ('api', 'k1', 'watch'), ('api', 'k2', 'watch')],
  ['u', 'api', 'k1'])

SEQ('core-index-3', '一次 kubectl apply 背后发生了什么',
    [('u', 'external', 'kubectl'), ('a', 'security', 'API Server'), ('e', 'database', 'etcd'),
     ('c', 'backend', 'Deployment 控制器'), ('s', 'backend', 'Scheduler'), ('k', 'backend', 'kubelet'),
     ('r', 'cloud', 'containerd')],
    [('u', 'a', 'POST deployments', 'emphasis', '认证 → 授权 → 准入'),
     ('a', 'e', '写入 Deployment'),
     ('a', 'u', '201 Created', 'return'),
     ('c', 'a', 'watch 到新对象，创建 ReplicaSet / Pod'),
     ('s', 'a', '为 Pending Pod 绑定 node-01'),
     ('k', 'a', 'watch 到本节点的 Pod'),
     ('k', 'r', '创建 sandbox、拉镜像、启动容器', 'emphasis'),
     ('k', 'a', '更新 Pod status', 'return')])

LC('core-pod-1', 'Pod 生命周期',
   ['pending', 'running', 'succeeded'],
   [('pending', 'start', 'Pending', '等待调度 / 拉镜像'),
    ('running', 'active', 'Running', '至少一个容器在运行'),
    ('succeeded', 'success', 'Succeeded', '全部容器正常退出'),
    ('failed', 'failure', 'Failed', '非 0 退出 / OOM'),
    ('unknown', 'neutral', 'Unknown', '节点失联')],
   [('pending', 'running', '调度成功 + 容器启动'),
    ('running', 'succeeded', '正常退出（Job）'),
    ('running', 'failed', '非 0 退出 / OOM'),
    ('failed', 'running', '重启策略允许'),
    ('running', 'unknown', '节点失联')])

W('core-resources-1', 'API 分组与资源',
  [('entry', '入口'), ('group', 'API 组'), ('res', '资源')],
  [('k', 'entry', 0, 'external', 'kubectl'),
   ('api', 'entry', 1, 'security', 'kube-apiserver'),
   ('core', 'group', 1, 'backend', '/api/v1', '核心组'),
   ('apps', 'group', 2, 'backend', '/apis/apps/v1'),
   ('batch', 'group', 3, 'backend', '/apis/batch/v1'),
   ('net', 'group', 4, 'backend', 'networking.k8s.io/v1'),
   ('crd', 'group', 5, 'messagebus', 'shop.example.com/v1', 'CRD'),
   ('p', 'res', 1, 'database', 'pods services', 'namespaces nodes'),
   ('w', 'res', 2, 'database', 'deployments', 'statefulsets daemonsets'),
   ('j', 'res', 3, 'database', 'jobs', 'cronjobs'),
   ('i', 'res', 4, 'database', 'ingresses', 'networkpolicies'),
   ('x', 'res', 5, 'database', '自定义对象')],
  [('k', 'api'), ('api', 'core'), ('api', 'apps'), ('api', 'batch'), ('api', 'net'), ('api', 'crd'),
   ('core', 'p'), ('apps', 'w'), ('batch', 'j'), ('net', 'i'), ('crd', 'x')],
  ['k', 'api', 'apps', 'w'])

W('core-security-1', 'API 请求的三道关卡',
  [('req', '请求处理链')],
  [('u', 'req', 0, 'external', '请求'),
   ('authn', 'req', 1, 'security', '认证', '你是谁'),
   ('authz', 'req', 2, 'security', '授权', '你能做什么'),
   ('adm', 'req', 3, 'security', '准入', '请求是否合规'),
   ('exec', 'req', 4, 'database', '持久化 / 执行', '写入 etcd'),
   ('audit', 'req', 5, 'messagebus', '审计日志')],
  [('u', 'authn'), ('authn', 'authz'), ('authz', 'adm'), ('adm', 'exec'), ('exec', 'audit')],
  ['u', 'authn', 'authz', 'adm', 'exec', 'audit'])

W('core-storage-1', '卷、PVC、PV 与 StorageClass',
  [('pod', 'Pod 侧'), ('direct', '直接卷'), ('claim', '持久化声明'), ('backend', '存储后端')],
  [('p', 'pod', 0, 'frontend', 'Pod'),
   ('v', 'pod', 1, 'backend', 'volumes'),
   ('e', 'direct', 2, 'external', 'emptyDir', '随 Pod 消失'),
   ('h', 'direct', 3, 'external', 'hostPath', '绑定节点'),
   ('n', 'direct', 4, 'external', 'nfs', '直连 NFS'),
   ('pvc', 'claim', 2, 'messagebus', 'PVC', '申请容量'),
   ('pv', 'claim', 3, 'database', 'PV', '实际卷'),
   ('sc', 'claim', 4, 'cloud', 'StorageClass', '供给模板'),
   ('csi', 'backend', 4, 'backend', 'CSI Driver'),
   ('d', 'backend', 5, 'database', '云盘 / 本地盘 / NFS')],
  [('p', 'v'), ('v', 'e'), ('v', 'h'), ('v', 'n'), ('v', 'pvc'), ('pvc', 'pv', '绑定'),
   ('pv', 'sc', '', 'dashed'), ('sc', 'csi', '动态创建'), ('csi', 'd')],
  ['p', 'v', 'pvc', 'pv', 'sc', 'csi', 'd'])

W('core-workloads-1', '选择工作负载类型',
  [('q', '判断'), ('ans', '控制器')],
  [('q1', 'q', 0, 'security', '需要长期运行？'),
   ('q2', 'q', 1, 'security', '一次性任务？'),
   ('q3', 'q', 2, 'security', '每个节点都要？'),
   ('q4', 'q', 3, 'security', '需要稳定身份 / 独立存储？'),
   ('job', 'ans', 1, 'backend', 'Job'),
   ('cron', 'ans', 2, 'backend', 'CronJob'),
   ('ds', 'ans', 3, 'cloud', 'DaemonSet'),
   ('sts', 'ans', 4, 'database', 'StatefulSet'),
   ('dep', 'ans', 5, 'frontend', 'Deployment')],
  [('q1', 'q2', '否'), ('q1', 'q3', '是'), ('q2', 'job', '是'), ('q2', 'cron', '定时'),
   ('q3', 'ds', '是'), ('q3', 'q4', '否'), ('q4', 'sts', '是'), ('q4', 'dep', '否')],
  ['q1', 'q3', 'q4', 'dep'])

W('core-network-1', '跨节点 Pod 通信',
  [('n1', 'Node 1'), ('n2', 'Node 2')],
  [('pa', 'n1', 0, 'frontend', 'Pod A', '10.244.1.10'),
   ('v1', 'n1', 1, 'backend', 'veth'),
   ('b1', 'n1', 2, 'cloud', 'cni0 / 路由'),
   ('b2', 'n2', 3, 'cloud', 'cni0 / 路由'),
   ('v2', 'n2', 4, 'backend', 'veth'),
   ('pb', 'n2', 5, 'frontend', 'Pod B', '10.244.2.20')],
  [('pa', 'v1'), ('v1', 'b1'), ('b1', 'b2', 'VXLAN / BGP / 路由', 'emphasis'), ('b2', 'v2'), ('v2', 'pb')],
  ['pa', 'v1', 'b1', 'b2', 'v2', 'pb'])

# ---------------------------------------------------------------- platform/
W('platform-index-1', '平台能力分层',
  [('base', '集群底座'), ('infra', '基础设施'), ('svc', '平台服务'), ('ops', '运营能力')],
  [('k', 'base', 0, 'cloud', 'Kubernetes v1.37'),
   ('cni', 'base', 1, 'backend', 'CNI', 'Calico / Cilium'),
   ('lb', 'infra', 2, 'messagebus', 'MetalLB'),
   ('sc', 'infra', 3, 'database', 'StorageClass', 'local-path / NFS CSI'),
   ('ms', 'infra', 1, 'backend', 'metrics-server'),
   ('ing', 'svc', 2, 'frontend', 'Traefik', 'Ingress / Gateway API'),
   ('cm', 'svc', 3, 'security', 'cert-manager'),
   ('obs', 'svc', 4, 'backend', '可观测性', 'Prometheus / Loki / Tempo'),
   ('bk', 'ops', 4, 'database', 'Velero'),
   ('ka', 'ops', 5, 'cloud', 'Karmada', '多集群')],
  [('k', 'cni'), ('cni', 'lb'), ('cni', 'ms'), ('cni', 'sc'), ('lb', 'ing'), ('ing', 'cm'),
   ('sc', 'obs'), ('sc', 'bk'), ('obs', 'bk', '', 'dashed'), ('k', 'ka', '', 'dashed')],
  ['k', 'cni', 'lb', 'ing', 'cm'])

W('platform-prometheus-1', 'kube-prometheus-stack 数据流',
  [('src', '指标来源'), ('core', '采集与存储'), ('use', '消费者')],
  [('app', 'src', 0, 'frontend', 'demoapp', '/metrics'),
   ('ksm', 'src', 1, 'backend', 'kube-state-metrics', '对象状态'),
   ('ne', 'src', 2, 'backend', 'node-exporter', '节点指标'),
   ('sm', 'core', 1, 'messagebus', 'ServiceMonitor', '声明抓取目标'),
   ('p', 'core', 2, 'database', 'Prometheus'),
   ('am', 'use', 3, 'security', 'Alertmanager'),
   ('g', 'use', 4, 'frontend', 'Grafana'),
   ('ad', 'use', 3, 'backend', 'prometheus-adapter', '', 80),
   ('hpa', 'use', 5, 'cloud', 'HPA', '自定义指标')],
  [('app', 'sm'), ('sm', 'p', '生成抓取配置'), ('ksm', 'p'), ('ne', 'p'),
   ('p', 'am', '告警'), ('p', 'g', 'PromQL'), ('p', 'ad'), ('ad', 'hpa', 'custom.metrics')],
  ['app', 'sm', 'p', 'g'])

W('platform-logging-1', 'Loki 日志链路',
  [('collect', '采集'), ('loki', 'Loki'), ('store', '存储与查询')],
  [('al', 'collect', 0, 'backend', 'Alloy', 'DaemonSet'),
   ('gw', 'loki', 1, 'security', 'loki-gateway'),
   ('d', 'loki', 2, 'backend', 'distributor'),
   ('i', 'loki', 3, 'backend', 'ingester'),
   ('s', 'store', 4, 'database', '对象存储', 'SeaweedFS S3'),
   ('q', 'store', 3, 'backend', 'querier'),
   ('g', 'collect', 1, 'frontend', 'Grafana')],
  [('al', 'gw', 'push'), ('gw', 'd'), ('d', 'i'), ('i', 's', '刷块'), ('q', 's', '读块'),
   ('g', 'gw', 'LogQL', 'dashed'), ('gw', 'q', '', 'dashed')],
  ['al', 'gw', 'd', 'i', 's'])

W('platform-loki-alloy-m1', 'Loki + Alloy：集群日志',
  [('src', '来源'), ('pipe', '处理与查询')],
  [('p', 'src', 0, 'frontend', 'Pod 日志'),
   ('ev', 'src', 0, 'messagebus', 'Kubernetes Events', '', 72),
   ('a', 'pipe', 1, 'backend', 'Grafana Alloy'),
   ('l', 'pipe', 2, 'database', 'Loki', '单体模式'),
   ('g', 'pipe', 3, 'frontend', 'Grafana')],
  [('p', 'a'), ('ev', 'a'), ('a', 'l', 'push'), ('l', 'g', 'LogQL')],
  ['p', 'a', 'l', 'g'])

W('platform-efk-1', 'EFK 日志链路',
  [('node', '每个节点'), ('es', 'Elasticsearch'), ('ui', '查询')],
  [('p', 'node', 0, 'frontend', 'Pod stdout/stderr'),
   ('f', 'node', 1, 'external', '/var/log/containers'),
   ('j', 'node', 1, 'external', 'journald', 'kubelet', 72),
   ('fb', 'node', 2, 'backend', 'Fluent Bit', 'DaemonSet'),
   ('co', 'es', 3, 'security', 'ES coordinating', ':9200'),
   ('da', 'es', 4, 'database', 'ES data 节点'),
   ('kb', 'ui', 3, 'frontend', 'Kibana', ':5601')],
  [('p', 'f'), ('f', 'fb'), ('j', 'fb'), ('fb', 'co', 'k8s-cluster-* / k8s-node-*'), ('co', 'da'),
   ('kb', 'co', '查询')],
  ['p', 'f', 'fb', 'co', 'da'])

W('platform-tracing-m1', 'Collector 的 agent 与 gateway 形态',
  [('node', '节点'), ('gw', '网关'), ('be', '后端')],
  [('a1', 'node', 0, 'frontend', '应用 Pod'),
   ('a2', 'node', 0, 'frontend', '应用 Pod', '', 72),
   ('ag', 'node', 1, 'backend', 'Collector agent', 'DaemonSet'),
   ('a3', 'gw', 1, 'frontend', '应用 Pod', '直连网关'),
   ('g', 'gw', 2, 'security', 'Collector gateway', '采样 / 脱敏 / 路由'),
   ('t', 'be', 3, 'database', 'Tempo', '全量'),
   ('j', 'be', 4, 'database', 'Jaeger', '采样后')],
  [('a1', 'ag', 'OTLP'), ('a2', 'ag'), ('ag', 'g'), ('a3', 'g', 'OTLP'), ('g', 't', '全量'), ('g', 'j', '采样后')],
  ['a1', 'ag', 'g', 't'])

SEQ('platform-otel-operator-m1', 'Operator 自动注入的过程',
    [('u', 'external', 'Deployment 控制器'), ('api', 'security', 'API Server'),
     ('w', 'backend', 'Operator webhook'), ('k', 'cloud', 'kubelet')],
    [('u', 'api', '创建 Pod（带 inject-python 注解）', 'emphasis'),
     ('api', 'w', 'AdmissionReview（mutating）', 'default', '查找同 namespace 的 Instrumentation'),
     ('w', 'api', 'JSONPatch：init 容器 + emptyDir + OTEL_* 变量', 'return'),
     ('api', 'k', '调度修改后的 Pod'),
     ('k', 'api', 'Pod Running', 'return', 'init 容器拷贝埋点库；应用以 PYTHONPATH 加载')])

W('platform-tempo-m1', 'trace、指标、日志三者联动',
  [('app', '应用'), ('pipe', '采集与存储'), ('ui', '查询')],
  [('a', 'app', 0, 'frontend', 'frontend / backend', '自动埋点'),
   ('col', 'pipe', 1, 'backend', 'otel-collector'),
   ('t', 'pipe', 2, 'database', 'Tempo'),
   ('j', 'pipe', 2, 'database', 'Jaeger', '', 80),
   ('p', 'pipe', 3, 'database', 'Prometheus'),
   ('al', 'app', 1, 'backend', 'Alloy'),
   ('l', 'app', 3, 'database', 'Loki'),
   ('g', 'ui', 4, 'frontend', 'Grafana')],
  [('a', 'col', 'OTLP'), ('col', 't', '全量'), ('col', 'j', '尾部采样'), ('t', 'p', 'metrics-generator'),
   ('a', 'al', 'stdout'), ('al', 'l'), ('g', 't', '', 'dashed'), ('g', 'p', '', 'dashed'), ('g', 'l', '', 'dashed')],
  ['a', 'col', 't', 'p'])

W('platform-scheduling-1', 'KEDA 事件驱动扩缩容',
  [('src', '事件源'), ('keda', 'KEDA'), ('k8s', 'Kubernetes')],
  [('src', 'src', 0, 'external', '事件源', 'cron / Kafka / Prometheus'),
   ('op', 'keda', 1, 'backend', 'KEDA Operator'),
   ('so', 'keda', 2, 'messagebus', 'ScaledObject'),
   ('ma', 'keda', 3, 'backend', 'Metrics API'),
   ('hpa', 'k8s', 3, 'cloud', 'HPA', 'KEDA 托管'),
   ('dep', 'k8s', 4, 'frontend', 'Deployment', '0 ↔ N')],
  [('src', 'op', '轮询'), ('op', 'so', '读取'), ('so', 'hpa', '生成'), ('op', 'ma'), ('ma', 'hpa', 'external.metrics'),
   ('hpa', 'dep', '扩缩')],
  ['src', 'op', 'so', 'hpa', 'dep'])

W('platform-scheduling-policy-1', '调度框架的扩展点',
  [('cycle', '调度周期'), ('fail', '无可行节点'), ('bind', '绑定周期')],
  [('q', 'cycle', 0, 'external', '入队排序', 'QueueSort'),
   ('pf', 'cycle', 1, 'backend', 'PreFilter'),
   ('f', 'cycle', 2, 'security', 'Filter', '硬约束'),
   ('s', 'cycle', 3, 'backend', 'Score', '打分'),
   ('post', 'fail', 2, 'security', 'PostFilter', '抢占'),
   ('pend', 'fail', 3, 'external', 'Pending', 'FailedScheduling 事件'),
   ('r', 'bind', 4, 'messagebus', 'Reserve / Permit'),
   ('b', 'bind', 5, 'cloud', 'Bind', '写入 nodeName')],
  [('q', 'pf'), ('pf', 'f'), ('f', 's', '有可行节点'), ('f', 'post', '全部不可行', 'security'),
   ('post', 'f', '腾出空间', 'dashed', 'return'), ('post', 'pend', '失败', 'security'), ('s', 'r'), ('r', 'b')],
  ['q', 'pf', 'f', 's', 'r', 'b'])

W('platform-cni-1', 'Pod 报文的转发路径',
  [('src', '源节点'), ('path', '转发方式'), ('dst', '目的')],
  [('a', 'src', 0, 'frontend', 'Pod A 发出报文'),
   ('v', 'src', 1, 'backend', 'veth 进入宿主机'),
   ('same', 'src', 2, 'security', '同节点？'),
   ('mode', 'path', 3, 'security', '封装模式'),
   ('tun', 'path', 4, 'cloud', 'IPIP / VXLAN 隧道'),
   ('bgp', 'path', 4, 'cloud', 'BGP 下一跳', '', 80),
   ('local', 'dst', 3, 'backend', '查路由', '直接转发'),
   ('peer', 'dst', 5, 'frontend', '对端 veth → Pod B')],
  [('a', 'v'), ('v', 'same'), ('same', 'local', '是'), ('same', 'mode', '否'),
   ('mode', 'tun', 'overlay'), ('mode', 'bgp', 'BGP'), ('tun', 'peer'), ('bgp', 'peer'), ('local', 'peer')],
  ['a', 'v', 'same', 'mode', 'tun', 'peer'])

W('platform-loadbalancer-1', '裸金属 LoadBalancer 的请求路径',
  [('ext', '集群外'), ('node', '节点'), ('pod', 'Pod')],
  [('c', 'ext', 0, 'external', '客户端'),
   ('dns', 'ext', 1, 'security', 'DNS', '*.home.arpa'),
   ('vip', 'ext', 2, 'messagebus', 'MetalLB VIP', '192.168.2.210'),
   ('n', 'node', 3, 'cloud', '持有 VIP 的节点', 'L2 ARP / BGP ECMP'),
   ('kp', 'node', 4, 'backend', 'kube-proxy / eBPF'),
   ('tr', 'pod', 4, 'frontend', 'Traefik Pod'),
   ('app', 'pod', 5, 'backend', '业务 Pod')],
  [('c', 'dns'), ('dns', 'vip', '解析'), ('vip', 'n'), ('n', 'kp'), ('kp', 'tr', 'Service'), ('tr', 'app', 'Host 路由')],
  ['c', 'dns', 'vip', 'n', 'kp', 'tr', 'app'])

W('platform-ingress-contour-1', 'Contour：控制面与 Envoy 数据面',
  [('data', '数据面'), ('ctrl', '控制面')],
  [('u', 'data', 0, 'external', '客户端'),
   ('e', 'data', 1, 'frontend', 'Envoy', 'DaemonSet :80/:443'),
   ('s', 'data', 3, 'backend', 'Service demoapp'),
   ('c', 'ctrl', 2, 'security', 'contour 控制器'),
   ('a', 'ctrl', 3, 'cloud', 'kube-apiserver', 'Ingress / HTTPProxy'),
   ('k', 'ctrl', 4, 'database', 'Secret', 'TLS 证书')],
  [('u', 'e'), ('e', 's', 'HTTP / HTTPS'), ('c', 'a', 'watch'), ('c', 'k', '读取证书'), ('c', 'e', 'xDS :8001', 'emphasis', 'return')],
  ['u', 'e', 's'])

W('platform-storage-addons-1-flow', '_', [('x', 'x')], [('a', 'x', 0, 'backend', 'a')], [])
del SPECS['platform-storage-addons-1-flow']

SEQ('platform-storage-addons-1', 'CSI 动态供给与挂载',
    [('u', 'external', '用户'), ('a', 'security', 'API Server'), ('p', 'backend', 'external-provisioner'),
     ('s', 'database', '存储系统'), ('n', 'cloud', 'node plugin')],
    [('u', 'a', '创建 PVC', 'emphasis'),
     ('a', 'p', 'watch 到未绑定 PVC'),
     ('p', 's', 'CreateVolume'),
     ('s', 'p', '返回 volumeId', 'return'),
     ('p', 'a', '创建 PV 并绑定'),
     ('u', 'a', '创建使用该 PVC 的 Pod', 'emphasis'),
     ('a', 'n', '调度到节点后触发挂载'),
     ('n', 's', 'NodeStage / NodePublish')])

W('platform-storage-ceph-longhorn-1', 'Longhorn 卷的组成',
  [('k8s', 'Kubernetes'), ('lh', 'Longhorn'), ('rep', '副本（分布在不同节点）')],
  [('pvc', 'k8s', 0, 'frontend', 'PVC'),
   ('pod', 'k8s', 4, 'frontend', 'Pod'),
   ('p', 'lh', 1, 'backend', 'CSI provisioner'),
   ('m', 'lh', 2, 'backend', 'longhorn-manager', 'DaemonSet'),
   ('v', 'lh', 3, 'messagebus', 'Volume CR'),
   ('e', 'lh', 4, 'security', 'Engine', '每卷一个'),
   ('r1', 'rep', 3, 'database', 'Replica A'),
   ('r2', 'rep', 4, 'database', 'Replica B'),
   ('r3', 'rep', 5, 'database', 'Replica C')],
  [('pvc', 'p'), ('p', 'm'), ('m', 'v'), ('v', 'e'), ('e', 'r1', '同步写'), ('e', 'r2'), ('e', 'r3'),
   ('e', 'pod', '块设备', 'dashed', 'return')],
  ['pvc', 'p', 'm', 'v', 'e', 'r3'])

W('platform-cert-manager-1', 'cert-manager 签发证书的流程',
  [('req', '申请'), ('sign', '签发'), ('use', '使用')],
  [('i', 'req', 0, 'frontend', 'Certificate', '或 Ingress 注解'),
   ('cr', 'req', 1, 'messagebus', 'CertificateRequest'),
   ('is', 'sign', 2, 'security', 'Issuer / ClusterIssuer'),
   ('ca', 'sign', 3, 'cloud', 'CA', '自签 / 私有 CA / ACME'),
   ('s', 'use', 4, 'database', 'Secret', 'tls.crt / tls.key'),
   ('w', 'use', 5, 'frontend', 'Ingress / Pod', '引用或挂载')],
  [('i', 'cr'), ('cr', 'is'), ('is', 'ca'), ('ca', 's', '签名'), ('s', 'w')],
  ['i', 'cr', 'is', 'ca', 's', 'w'])

W('platform-backup-1', 'Velero 备份的两条数据路径',
  [('ctrl', 'Velero'), ('k8s', '集群'), ('store', '存储')],
  [('s', 'ctrl', 0, 'backend', 'velero server'),
   ('n', 'ctrl', 1, 'backend', 'node-agent', 'DaemonSet · Kopia'),
   ('api', 'k8s', 1, 'security', 'kube-apiserver', 'Backup CR / 资源清单'),
   ('pv', 'k8s', 2, 'database', 'Pod 卷', '文件数据'),
   ('vsc', 'k8s', 3, 'messagebus', 'CSI 快照', 'VolumeSnapshotContent'),
   ('o', 'store', 4, 'database', '对象存储', 'SeaweedFS S3'),
   ('pvc', 'store', 5, 'cloud', '新 PVC', '恢复')],
  [('s', 'api', 'watch / 导出清单'), ('s', 'vsc', '请求快照'), ('n', 'pv', '读取卷目录'), ('n', 'o', 'Kopia 上传'),
   ('api', 'o', 'tar 清单', 'dashed'), ('vsc', 'pvc', 'dataSource 重建')],
  ['s', 'vsc', 'pvc'])

W('platform-velero-m1', 'Velero + SeaweedFS',
  [('src', '备份来源'), ('dst', '存储与恢复')],
  [('v', 'src', 0, 'backend', 'Velero', '资源清单'),
   ('n', 'src', 0, 'backend', 'node-agent / Kopia', 'PV 文件数据', 72),
   ('s', 'dst', 1, 'database', 'SeaweedFS S3', 'bucket: velero'),
   ('c', 'dst', 2, 'cloud', '同集群或新集群')],
  [('v', 's'), ('n', 's'), ('s', 'c', 'restore')],
  ['v', 's', 'c'])

W('platform-extension-1', '扩展 Kubernetes API 的三种方式',
  [('client', '客户端'), ('api', 'API Server'), ('store', '存储')],
  [('u', 'client', 0, 'external', 'kubectl / client-go'),
   ('c', 'client', 2, 'backend', 'Controller / Operator', 'watch + reconcile'),
   ('a', 'api', 1, 'security', 'kube-apiserver'),
   ('x', 'api', 3, 'backend', 'extension apiserver', 'APIService 代理'),
   ('e', 'store', 2, 'database', 'etcd', '内置资源 + CRD'),
   ('d', 'store', 4, 'database', '自有存储')],
  [('u', 'a'), ('a', 'e', '内置 / CRD'), ('a', 'x', '聚合层代理'), ('x', 'd'), ('c', 'a', 'watch', '', 'return')],
  ['u', 'a', 'x', 'd'])

W('platform-karmada-1', 'Karmada 多集群分发',
  [('ctrl', 'Karmada 控制面'), ('member', '成员集群')],
  [('u', 'ctrl', 0, 'external', 'kubectl / GitOps'),
   ('a', 'ctrl', 1, 'security', 'karmada-apiserver', '+ etcd'),
   ('cm', 'ctrl', 2, 'backend', 'controller-manager'),
   ('b', 'ctrl', 3, 'messagebus', 'ResourceBinding / Work'),
   ('sch', 'ctrl', 4, 'backend', 'scheduler'),
   ('m1', 'member', 5, 'cloud', '成员集群 kube02'),
   ('m2', 'member', 4, 'cloud', '成员集群 kube03')],
  [('u', 'a'), ('a', 'cm'), ('cm', 'b'), ('b', 'sch'), ('sch', 'm1', '分发'), ('sch', 'm2', '分发'),
   ('m1', 'cm', '状态回流', 'dashed', 'return')],
  ['u', 'a', 'cm', 'b', 'sch', 'm1'])

W('platform-network-quickref-m1', '默认网络：Pod 之间全通',
  [('net', 'Cluster Network')],
  [('a', 'net', 0, 'frontend', 'Pod A'), ('b', 'net', 1, 'frontend', 'Pod B'), ('c', 'net', 2, 'frontend', 'Pod C')],
  [('a', 'b'), ('b', 'c')], ['a', 'b', 'c'])

W('platform-network-quickref-m2', 'NetworkPolicy：只放行指定来源',
  [('net', 'Cluster Network'), ('deny', '被拒绝', True)],
  [('fe', 'net', 0, 'frontend', 'frontend Pod'), ('be', 'net', 1, 'backend', 'backend Pod'),
   ('db', 'net', 2, 'database', 'Database Pod'), ('r', 'deny', 0, 'external', 'rogue Pod')],
  [('fe', 'be', '允许'), ('be', 'db'), ('r', 'be', '拒绝', 'security', 'error')], ['fe', 'be', 'db'])

W('platform-network-quickref-m3', 'Cilium：eBPF 数据面',
  [('node', '节点（eBPF 数据面）'), ('obs', '可观测性')],
  [('fe', 'node', 0, 'frontend', 'frontend Pod'), ('be', 'node', 1, 'backend', 'backend Pod'),
   ('db', 'node', 2, 'database', 'Database Pod'), ('h', 'obs', 1, 'messagebus', 'Hubble', '流量可视化')],
  [('fe', 'be', 'eBPF 转发 + 策略'), ('be', 'db'), ('be', 'h', '流日志', 'dashed', 'branch')], ['fe', 'be', 'db'])

W('platform-network-quickref-m4', 'Calico：BGP 路由 + Service',
  [('net', 'Cluster Network'), ('route', '节点路由')],
  [('fe', 'net', 0, 'frontend', 'frontend Pod'), ('svc', 'net', 1, 'messagebus', 'Service', 'IPVS 代理'),
   ('be', 'net', 2, 'backend', 'backend Pod'), ('db', 'net', 3, 'database', 'Database Pod'),
   ('bgp', 'route', 1, 'cloud', 'BGP', '节点间 Pod 网段互通')],
  [('fe', 'svc'), ('svc', 'be'), ('be', 'db'), ('bgp', 'svc', '', 'dashed', 'return')], ['fe', 'svc', 'be', 'db'])

W('platform-network-quickref-m5', 'Istio Sidecar 模式',
  [('mesh', 'Cluster Network（Sidecar 模式）')],
  [('ig', 'mesh', 0, 'security', 'Ingress Gateway'), ('fe', 'mesh', 1, 'frontend', 'frontend Pod'),
   ('e1', 'mesh', 2, 'messagebus', 'Sidecar Proxy'), ('be', 'mesh', 3, 'backend', 'backend Pod'),
   ('e2', 'mesh', 4, 'messagebus', 'Sidecar Proxy'), ('db', 'mesh', 5, 'database', 'Database Pod')],
  [('ig', 'fe'), ('fe', 'e1'), ('e1', 'be', 'mTLS'), ('be', 'e2'), ('e2', 'db', 'mTLS')],
  ['ig', 'fe', 'e1', 'be', 'e2', 'db'])

W('platform-network-quickref-m6', 'Ingress / Gateway 七层入口',
  [('net', 'Cluster Network')],
  [('u', 'net', 0, 'external', '外部客户端'), ('i', 'net', 1, 'frontend', 'Traefik / Gateway'),
   ('s', 'net', 2, 'messagebus', 'ClusterIP Service'), ('p', 'net', 3, 'backend', '后端 Pod')],
  [('u', 'i', 'HTTP'), ('i', 's', 'Host / Path'), ('s', 'p')], ['u', 'i', 's', 'p'])

W('platform-network-quickref-m7', 'LoadBalancer 四层入口',
  [('net', 'Cluster Network')],
  [('u', 'net', 0, 'external', '外部客户端'), ('lb', 'net', 1, 'cloud', 'MetalLB IP'),
   ('s', 'net', 2, 'messagebus', 'LoadBalancer Service'), ('p', 'net', 3, 'backend', '后端 Pod')],
  [('u', 'lb', 'TCP'), ('lb', 's'), ('s', 'p')], ['u', 'lb', 's', 'p'])

# ---------------------------------------------------------------- delivery/
W('delivery-helm-1', 'Helm 的渲染、发布与回滚',
  [('in', '输入'), ('helm', 'Helm'), ('cluster', '集群')],
  [('c', 'in', 0, 'frontend', 'Chart 模板'),
   ('v', 'in', 0, 'frontend', 'values', '-f / --set', 72),
   ('r', 'helm', 1, 'backend', 'helm template', '渲染'),
   ('k', 'cluster', 2, 'security', 'kube-apiserver'),
   ('s', 'cluster', 3, 'database', 'Release Secret', 'v1 … vN')],
  [('c', 'r'), ('v', 'r'), ('r', 'k', 'apply'), ('k', 's', '记录版本'), ('s', 'k', 'helm rollback', 'dashed', 'return')],
  ['c', 'r', 'k', 's'])

W('delivery-jenkins-1', 'Jenkins 在 Kubernetes 上动态创建 agent',
  [('entry', '入口'), ('ctrl', 'Jenkins'), ('k8s', 'Kubernetes')],
  [('u', 'entry', 0, 'external', '浏览器'),
   ('s', 'entry', 1, 'frontend', 'Ingress', 'jenkins.home.arpa'),
   ('c', 'ctrl', 2, 'backend', 'controller Pod', 'jenkins:lts-jdk21'),
   ('api', 'k8s', 3, 'security', 'kube-apiserver'),
   ('a', 'k8s', 4, 'cloud', 'agent Pod', 'jnlp + maven')],
  [('u', 's'), ('s', 'c', ':8080'), ('c', 'api', '创建 Pod'), ('api', 'a'), ('a', 'c', 'WebSocket / 50000 回连', 'dashed', 'return')],
  ['u', 's', 'c', 'api', 'a'])

W('delivery-gitlab-1', 'GitLab Omnibus on Kubernetes',
  [('entry', '入口'), ('app', 'GitLab'), ('data', '持久化')],
  [('u', 'entry', 0, 'external', '浏览器 / git'),
   ('ing', 'entry', 1, 'frontend', 'Traefik Ingress', 'gitlab.home.arpa'),
   ('ssh', 'entry', 2, 'messagebus', 'gitlab-ssh', '192.168.2.211:22'),
   ('g', 'app', 3, 'backend', 'gitlab-0', 'Omnibus StatefulSet'),
   ('r', 'app', 4, 'cloud', 'gitlab-runner', 'K8s executor'),
   ('cfg', 'data', 2, 'database', 'PVC config', '/etc/gitlab'),
   ('dat', 'data', 3, 'database', 'PVC data', '/var/opt/gitlab'),
   ('job', 'data', 5, 'frontend', 'Job Pod', '每个 Job 一个')],
  [('u', 'ing', 'HTTP'), ('ing', 'g'), ('u', 'ssh', 'SSH'), ('ssh', 'g'), ('g', 'cfg', '', 'dashed'), ('g', 'dat', '', 'dashed'),
   ('r', 'g', '轮询任务', '', 'return'), ('r', 'job', '创建')],
  ['u', 'ing', 'g', 'dat'])

W('delivery-wordpress-1', 'WordPress + MySQL 的请求与存储',
  [('entry', '入口'), ('app', '应用'), ('data', '存储')],
  [('b', 'entry', 0, 'external', '浏览器'),
   ('i', 'entry', 1, 'frontend', 'Traefik Ingress', 'blog.home.arpa'),
   ('w', 'app', 2, 'backend', 'wordpress × 2', 'Deployment'),
   ('m', 'app', 3, 'database', 'mysql-0', 'headless mysql'),
   ('u', 'data', 2, 'database', 'wordpress-html', 'RWX · nfs-csi'),
   ('p', 'data', 3, 'database', 'data-mysql-0', 'RWO'),
   ('bk', 'data', 4, 'messagebus', '备份 CronJob', 'mysqldump')],
  [('b', 'i'), ('i', 'w'), ('w', 'm', 'mysql-0.mysql:3306'), ('w', 'u', '/var/www/html', 'dashed'), ('m', 'p', '', 'dashed'),
   ('bk', 'm', '每日导出', '', 'return')],
  ['b', 'i', 'w', 'm', 'p'])

W('delivery-microservices-1', 'Online Boutique 调用关系',
  [('entry', '入口'), ('svc', '业务服务'), ('dep', '依赖与观测')],
  [('u', 'entry', 0, 'external', '用户 / loadgenerator'),
   ('fe', 'entry', 1, 'frontend', 'frontend', 'Go'),
   ('co', 'svc', 2, 'backend', 'checkoutservice', '下单编排'),
   ('cart', 'svc', 3, 'backend', 'cartservice', 'C#'),
   ('pay', 'svc', 4, 'security', 'paymentservice', 'Node.js'),
   ('ship', 'svc', 4, 'backend', 'shipping / email', '', 80),
   ('cur', 'svc', 1, 'backend', 'currency / catalog', '推荐 / 广告', 160),
   ('r', 'dep', 3, 'database', 'redis-cart'),
   ('oc', 'dep', 2, 'messagebus', 'OTel Collector'),
   ('j', 'dep', 4, 'database', 'Jaeger', 'tracing 命名空间')],
  [('u', 'fe', 'HTTP'), ('fe', 'co', 'gRPC'), ('fe', 'cur', 'gRPC'), ('co', 'cart'), ('co', 'pay'), ('co', 'ship'),
   ('cart', 'r'), ('co', 'oc', 'OTLP', 'dashed'), ('oc', 'j', 'jaeger.tracing.svc', 'dashed')],
  ['u', 'fe', 'co', 'cart', 'r'])

W('delivery-microservices-m1', '链路数据：shop → Collector → Jaeger',
  [('shop', 'namespace shop'), ('tracing', 'namespace tracing')],
  [('fe', 'shop', 0, 'frontend', 'frontend'),
   ('co', 'shop', 0, 'backend', 'checkoutservice', '', 72),
   ('pay', 'shop', 0, 'backend', 'paymentservice', '', 144),
   ('oc', 'shop', 1, 'messagebus', 'opentelemetrycollector', ':4317'),
   ('j', 'tracing', 2, 'database', 'jaeger', ':4317'),
   ('ui', 'tracing', 3, 'frontend', 'Jaeger UI', ':16686')],
  [('fe', 'oc'), ('co', 'oc'), ('pay', 'oc'), ('oc', 'j', 'jaeger.tracing.svc:4317', 'emphasis'), ('j', 'ui')],
  ['fe', 'oc', 'j', 'ui'])

W('delivery-dashboards-1', '集群面板：身份决定权限',
  [('user', '浏览器'), ('panel', '面板'), ('k8s', 'Kubernetes')],
  [('b', 'user', 0, 'external', '用户'),
   ('ing', 'user', 1, 'frontend', 'Traefik Ingress', '*.home.arpa'),
   ('hl', 'panel', 2, 'frontend', 'Headlamp', '登录 Token 的身份'),
   ('kb', 'panel', 2, 'backend', 'Kuboard', '导入集群的身份', 80),
   ('api', 'k8s', 3, 'security', 'kube-apiserver', 'RBAC'),
   ('v', 'k8s', 4, 'database', 'ClusterRole view', '只读'),
   ('e', 'k8s', 5, 'database', 'RoleBinding edit', '仅 dev')],
  [('b', 'ing'), ('ing', 'hl'), ('ing', 'kb'), ('hl', 'api', 'Bearer Token'), ('kb', 'api', '长期 Token'),
   ('api', 'v', '鉴权'), ('api', 'e', '鉴权')],
  ['b', 'ing', 'hl', 'api', 'v'])

W('delivery-private-cloud-1', '私有云的分层交付',
  [('infra', '主机与集群'), ('plat', '平台层'), ('biz', '工具与业务')],
  [('h', 'infra', 0, 'external', '6 台主机', 'prepare-node'),
   ('k', 'infra', 1, 'security', 'kubeadm + Calico', '控制平面'),
   ('lb', 'plat', 2, 'messagebus', 'MetalLB + Traefik', '192.168.2.210'),
   ('st', 'plat', 3, 'database', '存储', 'local-path + NFS CSI'),
   ('ms', 'plat', 4, 'backend', 'metrics-server'),
   ('tool', 'biz', 4, 'frontend', 'Headlamp / GitLab', '', 80),
   ('app', 'biz', 5, 'cloud', 'WordPress / 商城'),
   ('acc', 'plat', 5, 'security', 'acceptance.sh', '按层验收')],
  [('h', 'k'), ('k', 'lb'), ('lb', 'st'), ('st', 'ms'), ('ms', 'tool'), ('tool', 'app'), ('ms', 'acc', '', 'dashed')],
  ['h', 'k', 'lb', 'st', 'ms', 'tool', 'app'])

# ---------------------------------------------------------------- appendix/ devops/ tech/
W('appendix-troubleshooting-1', '排障五步法',
  [('flow', '排障循环')],
  [('a', 'flow', 0, 'external', '定义现象'), ('b', 'flow', 1, 'security', '确定边界'),
   ('c', 'flow', 2, 'database', '收集证据'), ('d', 'flow', 3, 'backend', '提出假设'),
   ('e', 'flow', 4, 'cloud', '验证并修复')],
  [('a', 'b'), ('b', 'c'), ('c', 'd'), ('d', 'e'), ('e', 'c', '未解决', 'dashed', 'return')],
  ['a', 'b', 'c', 'd', 'e'])

W('appendix-lab-environment-m1', '实验环境组件依赖',
  [('net', '网络与入口'), ('plat', '平台'), ('gov', '治理与业务'), ('store', '存储与观测')],
  [('cni', 'net', 0, 'cloud', 'CNI'), ('lb', 'net', 1, 'messagebus', 'MetalLB'),
   ('tr', 'net', 2, 'frontend', 'Traefik', '+ Gateway API'), ('cm', 'net', 3, 'security', 'cert-manager'),
   ('ar', 'plat', 2, 'cloud', 'Argo CD'), ('hb', 'plat', 3, 'database', 'Harbor', '依赖存储'), ('ra', 'plat', 4, 'frontend', 'Rancher'),
   ('app', 'gov', 2, 'frontend', '业务应用'), ('ky', 'gov', 3, 'security', 'Kyverno'), ('tv', 'gov', 4, 'security', 'Trivy Operator'),
   ('st', 'store', 0, 'database', '存储', 'local-path / NFS / Longhorn'),
   ('ve', 'store', 1, 'database', 'Velero', '+ SeaweedFS'),
   ('pr', 'store', 2, 'backend', 'Prometheus', '+ Grafana'), ('lo', 'store', 3, 'backend', 'Loki + Alloy')],
  [('cni', 'lb'), ('lb', 'tr'), ('tr', 'cm'), ('cni', 'st'), ('st', 've'), ('st', 'pr'), ('pr', 'lo'),
   ('tr', 'ar'), ('cm', 'hb'), ('cm', 'ra'), ('ar', 'app'), ('ar', 'ky'), ('hb', 'tv')],
  ['cni', 'lb', 'tr', 'ar', 'app'])

W('appendix-ops-toolbox-m1', '运维工具全景',
  [('dev', '开发与交付'), ('k8s', 'Kubernetes 集群'), ('ops', '运维与安全')],
  [('iac', 'dev', 0, 'external', 'IaC', 'Terraform / Ansible'),
   ('git', 'dev', 1, 'frontend', 'Git'),
   ('ci', 'dev', 2, 'backend', 'CI 构建', 'BuildKit / Kaniko'),
   ('reg', 'dev', 3, 'database', '镜像仓库', 'Harbor'),
   ('go', 'dev', 2, 'cloud', 'GitOps', 'Argo CD', 80),
   ('api', 'k8s', 2, 'security', 'API Server'),
   ('etcd', 'k8s', 1, 'database', 'etcd'),
   ('kl', 'k8s', 3, 'backend', 'kubelet'),
   ('cri', 'k8s', 4, 'backend', 'containerd', 'CRI'),
   ('cni', 'k8s', 5, 'cloud', 'CNI / CSI', '网络与存储'),
   ('obs', 'ops', 3, 'backend', '可观测性', 'Prometheus / Loki / Grafana'),
   ('sec', 'ops', 4, 'security', '安全', 'Kyverno / Trivy / RBAC'),
   ('bak', 'ops', 5, 'database', '备份', 'Velero / etcd 快照')],
  [('git', 'ci'), ('ci', 'reg'), ('git', 'go'), ('go', 'api', '同步'), ('iac', 'etcd', '建集群', 'dashed'),
   ('api', 'etcd'), ('api', 'kl'), ('kl', 'cri'), ('kl', 'cni'), ('reg', 'cri', '拉镜像', 'dashed'),
   ('kl', 'obs', '', 'dashed'), ('api', 'sec', '', 'dashed'), ('api', 'bak', '', 'dashed')],
  ['git', 'ci', 'reg', 'cri'])

W('devops-index-1', 'DevOps 闭环',
  [('build', '交付'), ('run', '运行与反馈')],
  [('p', 'build', 0, 'external', 'Plan', '需求与容量'), ('c', 'build', 1, 'frontend', 'Code', '分支与评审'),
   ('b', 'build', 2, 'backend', 'Build', '构建与制品'), ('t', 'build', 3, 'security', 'Test', '测试与扫描'),
   ('r', 'build', 4, 'messagebus', 'Release', '版本与审批'), ('d', 'build', 5, 'cloud', 'Deploy', 'GitOps 与灰度'),
   ('o', 'run', 5, 'backend', 'Operate', 'SRE 与值班'), ('m', 'run', 3, 'database', 'Observe', '指标 / 日志 / 链路'),
   ('f', 'run', 1, 'frontend', 'Feedback', '复盘与改进')],
  [('p', 'c'), ('c', 'b'), ('b', 't'), ('t', 'r'), ('r', 'd'), ('d', 'o'), ('o', 'm', '', '', 'return'),
   ('m', 'f', '', '', 'return'), ('f', 'p', '下一轮', 'dashed', 'return')],
  ['p', 'c', 'b', 't', 'r', 'd', 'o'])

W('devops-sre-1', '事故响应流程',
  [('resp', '响应'), ('learn', '复盘')],
  [('a', 'resp', 0, 'external', '检测', '告警 / 用户报告'), ('b', 'resp', 1, 'security', '分级', 'SEV1–4'),
   ('c', 'resp', 2, 'messagebus', '召集 IC', '指挥 + 沟通'), ('d', 'resp', 3, 'backend', '止血', '回滚 / 降级 / 扩容'),
   ('e', 'resp', 4, 'cloud', '恢复验证', 'SLI 回到正常'),
   ('f', 'learn', 4, 'frontend', '复盘', '无责'), ('g', 'learn', 5, 'database', '改进项', '有负责人和期限')],
  [('a', 'b'), ('b', 'c'), ('c', 'd'), ('d', 'e'), ('e', 'f'), ('f', 'g')],
  ['a', 'b', 'c', 'd', 'e', 'f', 'g'])

W('devops-golden-path-1', '黄金路径：从提交到 SLO',
  [('ci', '持续集成'), ('cd', 'GitOps 发布'), ('obs', '验证')],
  [('dev', 'ci', 0, 'external', '应用仓库', 'commit'),
   ('ci', 'ci', 1, 'backend', 'CI', 'build / test / scan / sign'),
   ('reg', 'ci', 2, 'database', '镜像仓库', 'digest + SBOM'),
   ('gop', 'cd', 2, 'frontend', 'GitOps 仓库', '更新 digest'),
   ('argo', 'cd', 3, 'cloud', 'Argo CD', 'sync'),
   ('roll', 'cd', 4, 'messagebus', 'Argo Rollouts', 'canary'),
   ('prom', 'obs', 4, 'backend', 'Prometheus', '错误率 / P95'),
   ('prod', 'obs', 5, 'cloud', '100% 流量'),
   ('abort', 'cd', 5, 'security', 'abort + 回滚'),
   ('slo', 'obs', 3, 'security', 'SLO / 错误预算')],
  [('dev', 'ci'), ('ci', 'reg', '推送'), ('ci', 'gop', '提交 digest'), ('gop', 'argo'), ('argo', 'roll'),
   ('roll', 'prom', '分析'), ('prom', 'prod', '达标'), ('prom', 'abort', '失败', 'security', 'error'),
   ('prod', 'slo', '', 'dashed', 'return')],
  ['dev', 'ci', 'gop', 'argo', 'roll', 'prom', 'prod'])

W('tech-stack-1', 'Kubernetes 技术栈全景',
  [('top', '使用者'), ('core', '控制面'), ('iface', '标准接口与能力')],
  [('app', 'top', 0, 'external', '应用与平台团队'),
   ('del', 'top', 1, 'cloud', '交付 / GitOps'),
   ('pe', 'top', 3, 'frontend', '平台工程', '基础设施 / 门户 / 多集群'),
   ('k', 'core', 2, 'security', 'Kubernetes API', '控制面'),
   ('cri', 'iface', 0, 'backend', 'CRI', '容器运行时'),
   ('cni', 'iface', 1, 'cloud', 'CNI', 'Pod 网络'),
   ('csi', 'iface', 2, 'database', 'CSI', '持久存储'),
   ('obs', 'iface', 3, 'backend', '可观测性', '指标 / 日志 / 链路'),
   ('sec', 'iface', 4, 'security', '安全与策略', '认证 / 准入 / 供应链'),
   ('edge', 'iface', 5, 'messagebus', '边缘 / Serverless / AI')],
  [('app', 'del'), ('del', 'k'), ('pe', 'k'), ('k', 'cri'), ('k', 'cni'), ('k', 'csi'), ('k', 'obs'), ('k', 'sec'), ('k', 'edge')],
  ['app', 'del', 'k', 'csi'])

W('tech-gateway-api-1', 'Gateway API 的角色分层',
  [('infra', '基础设施提供者'), ('ops', '集群运维'), ('dev', '应用开发')],
  [('gc', 'infra', 0, 'cloud', 'GatewayClass', 'eg'),
   ('g', 'ops', 1, 'security', 'Gateway', 'prod-gw'),
   ('r1', 'dev', 2, 'frontend', 'HTTPRoute', 'demoapp'),
   ('r2', 'dev', 2, 'frontend', 'HTTPRoute', 'api', 80),
   ('s1', 'dev', 3, 'backend', 'demoapp-v1'),
   ('s2', 'dev', 4, 'backend', 'demoapp-v2'),
   ('s3', 'dev', 3, 'backend', 'api', '', 80)],
  [('gc', 'g'), ('g', 'r1', 'parentRefs', '', 'return'), ('g', 'r2', '', '', 'return'),
   ('r1', 's1', '90%'), ('r1', 's2', '10%'), ('r2', 's3')],
  ['gc', 'g', 'r1', 's1'])

W('tech-service-mesh-1', '服务网格：控制面与 sidecar',
  [('cp', '控制面'), ('pa', 'Pod A'), ('pb', 'Pod B')],
  [('i', 'cp', 2, 'security', 'istiod', '证书签发 + xDS'),
   ('a', 'pa', 0, 'frontend', 'app 容器'),
   ('sa', 'pa', 1, 'messagebus', 'sidecar 代理'),
   ('sb', 'pb', 3, 'messagebus', 'sidecar 代理'),
   ('b', 'pb', 4, 'backend', 'app 容器')],
  [('a', 'sa'), ('sa', 'sb', '双向 TLS', 'emphasis'), ('sb', 'b'),
   ('i', 'sa', '证书 + 配置', 'dashed'), ('i', 'sb', '证书 + 配置', 'dashed')],
  ['a', 'sa', 'sb', 'b'])

W('tech-tracing-1', '可观测性数据流',
  [('app', '应用'), ('trace', '链路与展示'), ('sig', '指标与日志')],
  [('a', 'app', 0, 'frontend', '业务 Pod', 'OTel SDK'),
   ('col', 'trace', 1, 'backend', 'OTel Collector', '采样 / 脱敏'),
   ('t', 'trace', 2, 'database', 'Tempo'),
   ('j', 'trace', 2, 'database', 'Jaeger', '', 80),
   ('g', 'trace', 4, 'frontend', 'Grafana'),
   ('am', 'trace', 5, 'security', 'Alertmanager'),
   ('p', 'sig', 2, 'database', 'Prometheus', '/metrics'),
   ('l', 'sig', 3, 'database', 'Loki', 'stdout + trace_id')],
  [('a', 'col', 'OTLP'), ('col', 't'), ('col', 'j'), ('a', 'p', '', 'dashed'), ('a', 'l', '', 'dashed'),
   ('t', 'g'), ('p', 'g'), ('l', 'g'), ('g', 'am', '告警')],
  ['a', 'col', 't', 'g', 'am'])

W('tech-platform-engineering-1', '平台工程：从门户到集群',
  [('dev', '开发者'), ('plat', '平台层'), ('run', '运行环境')],
  [('d', 'dev', 0, 'external', '应用团队'),
   ('p', 'dev', 1, 'frontend', 'Backstage', '模板 / 门户'),
   ('api', 'plat', 2, 'security', 'Golden Path API', 'Claim / Application'),
   ('xp', 'plat', 3, 'cloud', 'Crossplane', '云资源'),
   ('git', 'plat', 2, 'database', 'GitOps 仓库', '', 80),
   ('cd', 'plat', 3, 'backend', 'Argo CD / Fleet', '', 80),
   ('cloud', 'run', 4, 'cloud', '云 API'),
   ('k', 'run', 3, 'messagebus', 'Karmada', '放置策略'),
   ('c1', 'run', 5, 'cloud', '成员集群 / 边缘')],
  [('d', 'p'), ('p', 'api'), ('api', 'xp'), ('api', 'git'), ('git', 'cd'), ('cd', 'k'), ('k', 'c1'), ('xp', 'cloud')],
  ['d', 'p', 'api', 'xp', 'cloud'])


W('platform-k8s-tracing-m1', 'Kubernetes 组件的两条链路',
  [('cp', '控制面节点'), ('wk', '工作节点'), ('be', '后端')],
  [('api', 'cp', 0, 'security', 'kube-apiserver', '自身 span 也发往 agent'),
   ('etcd', 'cp', 1, 'database', 'etcd'),
   ('wh', 'cp', 1, 'backend', '准入 webhook', '', 80),
   ('a1', 'cp', 3, 'messagebus', 'Collector agent', '127.0.0.1:4317'),
   ('kl', 'wk', 0, 'backend', 'kubelet', '自身 span 也发往 agent'),
   ('ctd', 'wk', 1, 'cloud', 'containerd', 'OTEL_* 环境变量'),
   ('a2', 'wk', 3, 'messagebus', 'Collector agent', '127.0.0.1:4317/4318'),
   ('j', 'be', 4, 'database', 'Jaeger / Tempo')],
  [('api', 'etcd', 'gRPC + 上下文'), ('api', 'wh', '准入'), ('kl', 'ctd', 'CRI + 上下文'),
   ('etcd', 'a1', 'OTLP', 'dashed'), ('wh', 'a1', '', 'dashed'), ('ctd', 'a2', 'OTLP', 'dashed'),
   ('a1', 'j'), ('a2', 'j')],
  ['api', 'etcd', 'a1', 'j'])


if __name__ == '__main__':
    only = set(sys.argv[1:])
    for name, (kind, doc) in SPECS.items():
        if only and name not in only:
            continue
        d = os.path.join(ROOT, name)
        os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, 'candidate.json'), 'w') as f:
            json.dump(doc, f, ensure_ascii=False, indent=2)
        print(kind, name)
