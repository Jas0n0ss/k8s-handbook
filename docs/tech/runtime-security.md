---
level: "L4 · 实战"
difficulty: "进阶"
duration: "85 分钟"
prereq: "Pod Security、Linux 内核基础、容器运行时"
---

# 运行时安全：seccomp、AppArmor 与 eBPF 检测

> 镜像扫描和准入策略只能保证「进去的是什么」，管不了「跑起来之后干了什么」。这一章从容器被攻破之后的视角出发：先用 capabilities、seccomp、AppArmor 和 SecurityContext 缩小爆炸半径，再用 Falco 与 Tetragon 的 eBPF 传感器发现、告警并阻断异常进程、文件与网络行为。

## 你将学到

- 容器被攻破后的五类高发行为，以及每类行为留下的信号
- namespace、capabilities、seccomp、AppArmor、SELinux、user namespace 各自管什么
- 把 Pod Security Standards 的条目翻译成 SecurityContext 字段
- 自定义 seccomp profile 的下发、audit 与收紧流程
- Falco 0.45 的驱动选择、规则编写与例外处理
- Tetragon 1.8 TracingPolicy 的过滤字段与 SIGKILL 阻断
- 从告警到隔离、取证、删除、复盘的响应流程

## 为什么需要它

容器共享宿主机内核，隔离强度取决于你给了它多少原语。默认的 Deployment 往往同时具备 root 用户、可写根文件系统、默认 capabilities 和 `Unconfined` seccomp——攻击者拿到一个应用漏洞，就等于拿到一个带网络的 root shell。下表是应急响应里最常见的五种现场：

| 场景 | 典型信号 | 现有控制 |
| --- | --- | --- |
| 挖矿 | 外联 3333/4444 等端口、CPU 打满、`/tmp` 出现二进制 | 出站 NetworkPolicy、Tetragon 端口阻断 |
| 反弹 shell | 容器内出现 `sh`/`bash`，父进程是应用进程 | Falco shell 规则、Tetragon exec 策略 |
| 读凭据 | 读取 `/etc/shadow`、`/var/run/secrets` | 非 root、只读根、Falco 文件规则 |
| 逃逸到宿主机 | `privileged`、hostPath、hostPID、`CAP_SYS_ADMIN` | PSA、drop ALL、seccomp、AppArmor |
| 滥用 SA Token | 调用 API 创建特权 Pod、读 Secret | 关闭自动挂载、RBAC |

```mermaid
%% title: 容器被攻破后的推进路线
flowchart LR
  vuln["镜像或应用漏洞"]:::external
  exec["容器内执行<br/>shell 与工具"]:::backend
  abuse["提权与横向<br/>滥用 SA token"]:::security
  detect["eBPF 检测<br/>Falco / Tetragon"]:::security
  vuln --> exec --> abuse --> detect
```

预防层决定「攻破一个容器能拿到多少」，检测层决定「多久发现」。两者都缺时，挖矿可能跑满一周才被账单发现；只有检测没有加固时，攻击者用一个 `privileged` Pod 就能绕过所有 syscall 规则。

## 核心概念

### Linux 隔离原语

| 原语 | 管什么 | 被放大后的后果 |
| --- | --- | --- |
| namespace | PID、网络、挂载、IPC、UTS、user | hostPID/hostNetwork 直接看到宿主机进程与网卡 |
| cgroup | CPU、内存、设备访问 | 资源耗尽、设备节点直通 |
| capabilities | 把 root 权限切成细粒度能力 | `SYS_ADMIN` 近似 root，可 mount、可逃逸 |
| seccomp | 系统调用白名单 | 默认无过滤时可调用任意 syscall |
| AppArmor | 路径、网络、mount 的强制访问控制 | 未启用时任意读写容器内文件 |
| SELinux | 基于标签的强制访问控制 | 未启用时无法做类型级隔离 |
| user namespace | 容器内 uid 0 映射到宿主非 0 | 未启用时容器 root 就是宿主 root（受限） |

`privileged: true` 会同时打开大部分开关：全部 capabilities、关闭 seccomp 与 AppArmor、允许访问所有设备。它是排障工具，不该出现在业务命名空间。

### 从 PSA 到 SecurityContext

Pod Security Standards 是命名空间级的准入基线，粒度到 Pod 模板；它管不了运行中的行为，但能把「出厂配置」压到安全区间：

| 控制项 | restricted 要求 | 对应字段 |
| --- | --- | --- |
| 运行用户 | 禁止 root | `runAsNonRoot: true` + `runAsUser` |
| 提权 | 禁止 | `allowPrivilegeEscalation: false` |
| capabilities | 只保留 `NET_BIND_SERVICE` | `capabilities.drop: ["ALL"]` |
| 系统调用 | 不能是 Unconfined | `seccompProfile.type: RuntimeDefault` |
| 宿主资源 | 禁止 hostPath/hostNetwork/hostPID | 删除对应字段 |
| 根文件系统 | 不强制，但应只读 | `readOnlyRootFilesystem: true` |

`automountServiceAccountToken: false` 不属 PSA，却是收益最高的一行：大部分应用不需要访问 API Server，关掉 Token 后攻击者拿到 shell 也无法直接创建特权 Pod。

### seccomp 与 AppArmor

seccomp 用 profile 描述允许的系统调用，有三种来源：

| 类型 | 来源 | 适用 |
| --- | --- | --- |
| `RuntimeDefault` | 容器运行时内置 | 默认选择，覆盖大多数业务 |
| `Localhost` | 节点上的 JSON 文件 | 按应用裁剪 syscall |
| `Unconfined` | 不过滤 | 仅排障，禁止进生产 |

`localhostProfile` 是相对 kubelet seccomp 根目录（默认 `/var/lib/kubelet/seccomp/`）的路径，例如 `profiles/audit.json`，写绝对路径会被拒绝。profile 里两个动作最容易混淆：

- `SCMP_ACT_ERRNO`：拒绝并返回 errno，**不产生审计日志**；
- `SCMP_ACT_LOG`：放行并记录一条 audit 事件，用于建立基线。

调优顺序是先 `LOG` 观察真实调用，再改成 `ERRNO`；直接上 `ERRNO` 会把「被拦了」和「应用本来就不调」混在一起。

AppArmor 从 Kubernetes v1.30 起 GA，用 `securityContext.appArmorProfile` 声明。它与 seccomp 的分工：seccomp 看系统调用号与参数，AppArmor 看文件路径、网络和 mount 操作。这里的 `localhostProfile` 是**节点上已加载的 profile 名**，不是文件路径，需要先用 `apparmor_parser` 加载。SELinux 在 RHEL/OpenShift 系更常见，思路相同：给进程和文件打标签，由内核按策略放行。

### RuntimeClass 与强隔离

普通 runc 容器共享内核，seccomp 再严也挡不住内核漏洞。对多租户、CI 构建、不可信代码，用 RuntimeClass 切到用户态内核或轻量虚拟机：`runtimeClassName: gvisor` 对应节点上的 `runsc` handler，`kata` 对应轻量虚拟机。代价是系统调用兼容性与 I/O 性能，只给真正不可信的工作负载用，不要全集群默认。运行时细节见 [发行版、CRI 与本地集群](runtime-cri)。

### 检测层：Falco 与 Tetragon

| 维度 | Falco | Tetragon |
| --- | --- | --- |
| 定位 | 运行时威胁检测，规则生态大 | 可观测 + 内核内阻断 |
| 规则 | YAML condition + output | TracingPolicy CRD |
| 阻断 | 依赖 Falcosidekick/Talon 响应 | `action: Sigkill` 内核内同步终止 |
| 驱动 | kmod / ebpf / modern_ebpf | 自带 eBPF，依赖 BTF |
| 元数据 | 容器运行时 socket + k8s 字段 | 直接读 Pod/Namespace 身份 |

Falco 的三种驱动：`kmod` 编译内核模块、需要内核头文件，适合老内核；`ebpf` 是旧版探针、同样需要头文件；`modern_ebpf` 用 CO-RE + BTF，内核 5.8+，免头文件，是当前默认选择。

Tetragon 的 TracingPolicy 常用字段：

| 字段 | 作用 |
| --- | --- |
| `kprobes` / `lsmhooks` | 挂载点，如 `tcp_connect`、`bprm_check_security` |
| `selectors` | 过滤条件，多个条件之间是 AND |
| `matchArgs` | 按参数过滤，支持 `Equal`、`Prefix`、`DPort` 等 |
| `matchBinaries` | 按可执行文件路径过滤 |
| `matchNamespaces` | 按 Linux namespace 过滤，不是 Kubernetes 命名空间 |
| `matchActions` | 命中后的动作：`Post`、`Sigkill`、`Override` |

::: warning 命名空间过滤容易写错
`matchNamespaces` 匹配的是 PID、Mnt、Net 等 Linux namespace（可写 inode 或 `host_ns`），与 `kubectl -n` 无关。要把策略限制在某个 Kubernetes 命名空间，用 `TracingPolicyNamespaced` 或 `matchWorkloads`。
:::

## 动手实验

**环境**：Kubernetes v1.37（kind 或 kubeadm 均可），containerd 2.4，单节点即可；Falco 需要内核 5.8+ 与 BTF，Tetragon 需要 BTF。清单位于 `labs/security/runtime-security/`。

```bash
kind create cluster --name runtime-lab --image kindest/node:v1.37.0
cd k8s-handbook/labs/security/runtime-security
```

### 实验一：建立攻击面

**目标**：先创建一个"事故现场"式的特权 Pod，确认它在 privileged 命名空间能落地、在 restricted 命名空间被拒。

```bash
kubectl apply -f 00-namespace.yaml -f 10-restricted-pod.yaml
kubectl auth can-i create pods -n runtime-lab
kubectl -n runtime-hardened run psa-test --image=busybox:1.36 --privileged --restart=Never
```

```text
namespace/runtime-lab created
namespace/runtime-hardened created
pod/unsafe-shell created
pod/hardened-web created
yes
Error from server (Forbidden): pods "psa-test" is forbidden: violates PodSecurity
"restricted:latest": privileged (container "psa-test" must not set
securityContext.privileged=true), allowPrivilegeEscalation != false, ...
```

`unsafe-shell` 具备 privileged、root、可写根、hostPID 和宿主机根目录挂载，能创建只是因为 `runtime-lab` 的标签是 `enforce=privileged`。看看它实际拿到了什么：

```bash
kubectl -n runtime-lab exec unsafe-shell -- grep -E 'CapEff|Seccomp' /proc/1/status
kubectl -n runtime-lab exec unsafe-shell -- head -1 /host/etc/shadow
```

```text
CapEff:	000001ffffffffff
Seccomp:	0
root:!:19xxx:0:99999:7:::
```

`Seccomp: 0` 表示没有过滤器，`CapEff` 是全量 capabilities，`/host` 就是宿主机根文件系统——三行输出同时命中了「读凭据」和「逃逸」。

### 实验二：加固同一个工作负载

**目标**：把同样的服务改成非 root、drop ALL、只读根、`RuntimeDefault` seccomp + AppArmor，逐项验证限制生效。

```bash
kubectl -n runtime-hardened exec hardened-web -- grep -E 'Uid|CapEff|Seccomp|NoNewPrivs' /proc/1/status
kubectl -n runtime-hardened exec hardened-web -- cat /etc/shadow
kubectl -n runtime-hardened exec hardened-web -- touch /etc/test
```

```text
Uid:	65532	65532	65532	65532
CapEff:	0000000000000000
NoNewPrivs:	1
Seccomp:	2
cat: can't open '/etc/shadow': Permission denied
touch: /etc/test: Read-only file system
```

`Seccomp: 2` 表示 filter 模式已启用，`CapEff` 全 0 说明 capabilities 已清空。

::: tip capsh 不是每个镜像都有
`capsh --print` 需要镜像里有 libcap；busybox、distroless 都没有。等价的判断是 `/proc/self/status` 里的 `CapEff`（当前生效）与 `CapBnd`（边界）。有 libcap 的镜像里，`capsh --print` 的 `Current:` 为空即表示 drop ALL 生效。
:::

AppArmor 是否真的启用取决于节点内核，读 `cat /sys/module/apparmor/parameters/enabled`，输出 `Y` 表示可用。macOS 上的 Docker Desktop、部分托管节点没有 AppArmor，Pod 可能因 profile 不存在而起不来；遇到这种情况先删掉 `appArmorProfile` 字段，restricted 并不强制它。

### 实验三：自定义 seccomp profile

**目标**：用 `SCMP_ACT_LOG` + 默认 `ERRNO` 的 profile 观察被拦与放行的系统调用，理解「先审计、后收紧」。

profile 通过 ConfigMap 下发，再由一个特权安装器写到节点目录——kubelet 只认节点上的文件，不认 Pod 里的挂载：

```bash
kubectl -n runtime-lab create configmap seccomp-audit --from-file=audit.json=11-seccomp-audit.json
```

```yaml [seccomp-installer.yaml]
apiVersion: v1
kind: Pod
metadata:
  name: seccomp-installer
  namespace: runtime-lab
spec:
  restartPolicy: Never
  containers:
    - name: install
      image: busybox:1.36
      command: ["sh", "-c", "mkdir -p /seccomp/profiles && cp /profile/audit.json /seccomp/profiles/"]
      securityContext:
        privileged: true
      volumeMounts:
        - name: host-seccomp
          mountPath: /seccomp
        - name: profile
          mountPath: /profile
  volumes:
    - name: host-seccomp
      hostPath:
        path: /var/lib/kubelet/seccomp
        type: DirectoryOrCreate
    - name: profile
      configMap:
        name: seccomp-audit
```

```bash
kubectl apply -f seccomp-installer.yaml
kubectl -n runtime-lab wait --for=jsonpath='{.status.phase}'=Succeeded pod/seccomp-installer --timeout=120s
kubectl apply -f 12-seccomp-localhost-pod.yaml
kubectl -n runtime-hardened exec seccomp-audit -- grep Seccomp /proc/1/status
```

```text
Seccomp:	2
Seccomp_filters:	1
```

多节点集群里安装器只会落在一个节点；给安装器加 `nodeName` 逐台执行，或给 Pod 加同样的 `nodeSelector`。

触发两个不同动作的调用：

```bash
kubectl -n runtime-hardened exec seccomp-audit -- chroot / /bin/true
kubectl -n runtime-hardened exec seccomp-audit -- unshare -m true
```

```text
chroot: can't change root directory to '/': Operation not permitted
unshare: unshare(0x20000): Operation not permitted
```

`chroot` 不在白名单、落入默认 `ERRNO`，失败但**没有日志**；`unshare` 在 `LOG` 组里，会被记录。用一个特权 Pod 读内核日志：

```bash
kubectl -n runtime-lab run dmesg --image=busybox:1.36 --privileged --restart=Never -- dmesg
kubectl -n runtime-lab logs dmesg | grep -i 'seccomp\|audit' | tail -2
```

```text
audit: type=1326 audit(1764...): auid=4294967295 uid=65532 gid=65532
pid=... comm="unshare" exe="/bin/busybox" arch=c000003e syscall=272 code=0x7ffc0000
```

`syscall=272` 是 x86_64 的 `unshare`，arm64 上是 97、arch 为 `c00000b7`。确认基线后，把 profile 里 `LOG` 组的动作改成 `ERRNO`，重建 Pod 即可从审计切到阻断；遇到「起了但某个功能报 EPERM」，把对应 syscall 从 `ERRNO` 移回 `LOG` 再观察。

### 实验四：Falco 检测

**目标**：用 modern eBPF 驱动跑起 Falco，命中交互 shell、`/tmp` 执行、矿池端口和 `/etc/shadow` 读取四类行为。

```bash
helm repo add falcosecurity https://falcosecurity.github.io/charts && helm repo update
kubectl create namespace falco
kubectl apply -f 21-falco-custom-rules.yaml
helm upgrade --install falco falcosecurity/falco -n falco --version 9.2.2 -f 20-falco-values.yaml
kubectl -n falco rollout status ds/falco --timeout=180s
```

`20-falco-values.yaml` 的关键三项是 `driver.kind: modern_ebpf`、`driver.modernEbpf.leastPrivileged: true`（只用 BPF、SYS_RESOURCE、PERFMON、SYS_PTRACE 四个 capability）和 `json_output: true`。节点内核不支持时 Falco 起不来，先把 `leastPrivileged` 改回 `false` 定位。确认版本与驱动：

```bash
kubectl -n falco logs ds/falco -c falco | grep -iE 'falco version|modern' | head -3
```

```text
Falco version: 0.45.2
modern_bpf: engine started
```

四个自定义规则见 `21-falco-custom-rules.yaml`。逐条触发：

```bash
kubectl -n runtime-lab exec attack-sim -- /bin/sh -c 'id'
kubectl -n runtime-lab exec attack-sim -- sh -c 'cp /bin/busybox /tmp/bx && /tmp/bx true'
kubectl -n runtime-lab exec attack-sim -- nc -w 2 127.0.0.1 3333
kubectl -n runtime-lab exec attack-sim -- cat /etc/shadow
```

容器里的 root 能读到 `/etc/shadow`，这正是运行时规则要抓的行为。查看结构化告警：

```bash
kubectl -n falco logs ds/falco -c falco --tail=300 | grep '^{' | jq -c '{priority, rule, output}' | tail -4
```

```json
{"priority":"Warning","rule":"Shell Spawned in Container","output":"容器内启动 shell (ns=runtime-lab pod=attack-sim proc=sh ...)"}
{"priority":"Warning","rule":"Executable Run From Tmp","output":"从 /tmp 执行 (ns=runtime-lab pod=attack-sim exe=/tmp/bx ...)"}
{"priority":"Critical","rule":"Outbound Mining Pool Connection","output":"疑似矿池连接 (ns=runtime-lab pod=attack-sim ... sport=3333)"}
{"priority":"Critical","rule":"Read Shadow File in Container","output":"读取 /etc/shadow (ns=runtime-lab pod=attack-sim ...)"}
```

::: warning 规则命中靠字段，不靠想象
`k8s.ns.name` 来自容器运行时 socket，容器刚启动时可能短暂为空；`fd.sip.name` 需要 DNS 解析缓存，直连 IP 时为空。写规则前先用 `jq` 看一次真实字段，再决定条件。
:::

### 实验五：Tetragon 阻断

**目标**：用 TracingPolicyNamespaced 在 `runtime-lab` 内阻断 shell 执行与 4444/3333 出站，验证进程被 SIGKILL。

```bash
helm repo add cilium https://helm.cilium.io && helm repo update
helm install tetragon cilium/tetragon -n kube-system --version 1.8.0
kubectl -n kube-system rollout status ds/tetragon -w
kubectl apply -f 30-tetragon-exec-policy.yaml -f 31-tetragon-network-policy.yaml
kubectl -n runtime-lab get tracingpoliciesnamespaced
```

```text
NAME                  AGE
block-mining-egress   8s
block-shell-exec      8s
```

exec 策略挂在 `sys_execve` 上，用 string 参数匹配即将执行的二进制路径：

```yaml [30-tetragon-exec-policy.yaml（节选）]
spec:
  kprobes:
    - call: "sys_execve"
      syscall: true
      args:
        - index: 0
          type: "string"
      selectors:
        - matchArgs:
            - index: 0
              operator: "Postfix"
              values: ["/bin/sh", "/bin/bash", "/bin/dash"]
          matchActions:
            - action: Sigkill
```

网络策略则用 `tcp_connect` 的 sock 参数匹配目的端口，完整文件见 `31-tetragon-network-policy.yaml`。打开事件流：

```bash
kubectl exec -n kube-system ds/tetragon -c tetragon -- tetra getevents -o compact
```

另开一个终端触发 shell 与连接：

```bash
kubectl -n runtime-lab exec attack-sim -- /bin/sh -c 'id'
kubectl -n runtime-lab exec attack-sim -- nc -w 2 127.0.0.1 4444
```

```text
command terminated with exit code 137
command terminated with exit code 137
```

`tetra` 侧看到进程启动后立即被 SIGKILL（为排版省略了行首事件图标）：

```text
process runtime-lab/attack-sim /bin/sh -c id
exit    runtime-lab/attack-sim /bin/sh -c id SIGKILL
connect runtime-lab/attack-sim /usr/bin/nc tcp 127.0.0.1:48912 -> 127.0.0.1:4444
exit    runtime-lab/attack-sim /usr/bin/nc SIGKILL
```

两个策略都只作用于 `runtime-lab`，`kube-system` 与 `falco` 不受影响。对比实验四：Falco 记录并告警，Tetragon 直接终止——Falco 的规则更丰富，Tetragon 的阻断更靠前。

### 实验六：响应演练

**目标**：把一次「挖矿告警」走完隔离、取证、删除、复盘四步。

```mermaid
%% title: 告警到复盘的闭环
flowchart TB
  alert["运行时告警"]:::messagebus
  triage{"影响面评估"}:::security
  kill["Tetragon 阻断"]:::security
  isolate["NetworkPolicy 隔离"]:::backend
  forensic["取证<br/>debug / digest"]:::database
  tune["规则调优与例外"]:::cloud
  alert --> triage
  triage -->|"进程仍在跑"| kill
  triage -->|"已外联"| isolate
  kill --> forensic
  isolate --> forensic
  forensic --> tune
  tune -.->|"回灌规则"| alert
```

**步骤 1 · 隔离**：先切断横向移动，再谈取证。空规则列表表示全部拒绝：

```bash
kubectl apply -f - <<'EOF'
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: isolate-attack-sim
  namespace: runtime-lab
spec:
  podSelector:
    matchLabels:
      app: attack-sim
  policyTypes: ["Ingress", "Egress"]
EOF
```

::: tip CNI 必须支持 NetworkPolicy
kind 默认的 kindnet 对 NetworkPolicy 支持有限，隔离可能不生效；换成 Calico/Cilium，或直接跳过这一步验证。
:::

**步骤 2 · 取证**：保存镜像 digest、进程环境和一份进程状态。保留原始证据，不要先登录节点改现场：

```bash
kubectl -n runtime-lab get pod attack-sim -o jsonpath='{.status.containerStatuses[0].imageID}{"\n"}'
kubectl -n runtime-lab exec attack-sim -- cat /proc/1/environ | tr '\0' '\n' | sort
kubectl debug -n runtime-lab attack-sim -it --image=busybox:1.36 --target=toolbox --profile=general -- cat /proc/1/status
```

```text
docker.io/library/busybox@sha256:...
HOSTNAME=attack-sim
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
Name:	sleep
State:	S (sleeping)
Seccomp:	2
```

**步骤 3 · 删除与复盘**：删掉工作负载，确认没有同镜像的其它副本，再清空命名空间：

```bash
kubectl -n runtime-lab delete pod attack-sim --grace-period=0 --force
kubectl get pods -A -o wide | grep -i busybox
kubectl delete -f 30-tetragon-exec-policy.yaml -f 31-tetragon-network-policy.yaml
kubectl delete namespace runtime-lab runtime-hardened
```

复盘的产物是三样：一条时间线（Falco 告警、Tetragon 阻断、Pod 创建时间）、一份镜像 digest 与 Pod 原始 YAML、一条新增或收紧的规则。缺了第三条，同样的攻击下次还会成功。

### 实验七：调优与开销

Falco 侧先调 `priority`，再用 `exceptions` 精确豁免，而不是关规则：

```yaml
      exceptions:
        - name: platform_debug
          fields: [k8s.ns.name, proc.name]
          comps: [in, in]
          values:
            - [kube-system, sh]
            - [falco, sh]
```

Tetragon 侧把范围收窄到命名空间或二进制；`matchNamespaces` 用来区分宿主机命名空间与容器命名空间，防止策略误伤节点进程：

```yaml
          matchNamespaces:
            - namespace: Pid
              operator: NotIn
              values: ["host_ns"]
```

开销评估用固定基准，不用感觉：在传感器开/关两种状态下跑同一组 syscall 密集任务（如 `hackbench`、`fio` 小文件），对比 P99 与节点 CPU，同时看 Falco 的 `syscall_event_drops` 与 Tetragon 的 BPF 程序统计。传感器本身的开销通常远小于「事件全量送到用户态」的开销，`leastPrivileged`、`base_syscalls` 和内核内过滤都在减少这条路径上的流量：

```bash
kubectl top pod -n falco
kubectl top pod -n kube-system -l app.kubernetes.io/name=tetragon
```

## 常见问题与排错

| 现象 | 原因 | 处理 |
| --- | --- | --- |
| Pod 卡在 `CreateContainerError` | seccomp 文件不在节点路径 | 检查 `/var/lib/kubelet/seccomp/profiles/` 与 `localhostProfile` |
| Pod 报 AppArmor profile 不存在 | 节点未启用 AppArmor | 看 `/sys/module/apparmor/parameters/enabled`，不支持就删字段 |
| Falco `CrashLoopBackOff` | 内核无 BTF 或 capability 不足 | 换 `kmod` 驱动，或 `leastPrivileged: false` 定位 |
| Falco 无告警 | 规则未加载 / 字段为空 | 看 `logs` 里的规则数，用 `jq` 看真实字段 |
| TracingPolicy 不生效 | 策略在别的命名空间 / 内核不支持该 hook | `get tracingpoliciesnamespaced -A`，换 `matchBinaries` 或 `sys_execve` 的 string 参数 |
| `kubectl exec` 全部 137 | exec 策略把 shell 也杀了 | 用 `-- /bin/cat` 直连二进制，排障时先删策略 |
| `dmesg` 看不到 seccomp 记录 | 节点 audit 未开启 | 用 `LOG` 动作 + 特权 Pod 读 `/dev/kmsg` |

## 进阶挑战

1. 给 `unsafe-shell` 写一条 Kyverno 策略，禁止非系统命名空间使用 `privileged` 与 hostPath，见 [Kyverno：策略即代码](kyverno-lab)。
2. 把 seccomp profile 收紧为 allowlist，只保留应用实际调用的 syscall，并用 Falco 验证没有新增 `EPERM`。
3. 用 Tetragon 的 `matchBinaries` 只阻断 `nc`/`curl` 发起的 4444 连接，放行其它进程，比较误报。
4. 把 Falco 告警接到 Alertmanager，按 `priority` 分级路由，见 [Prometheus 与告警](../platform/prometheus-stack)。
5. 在节点安装 gVisor，比较普通 Pod 与 `runtimeClassName: gvisor` 的启动时间、syscall 兼容性与逃逸难度。

## 小结

- 运行时安全分两段：加固决定爆炸半径，检测决定发现时间。
- capabilities、seccomp、AppArmor 各管一层，`privileged` 会把它们一起关掉。
- PSA 负责出厂配置，运行中的行为要靠 eBPF 传感器补。
- Falco 强在规则生态与告警，Tetragon 强在内核内过滤与 SIGKILL 阻断。
- 告警要落到分级、隔离、取证、复盘的流程，否则只是一堆日志。

## 延伸阅读

- [认证与安全](../core/security)：SecurityContext、PSA 与 RBAC 基础
- [发行版、CRI 与本地集群](runtime-cri)：RuntimeClass 与强隔离运行时
- [策略、密钥与供应链安全](policy-secrets)：运行时安全在整条链路中的位置
- [Falco 文档](https://falco.org/docs/)
- [Tetragon 文档](https://tetragon.io/docs/)
- [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/)
