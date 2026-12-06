import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

// 全书结构：篇 -> 模块 -> 章节。
// 一级只保留 5 个学习阶段；模块用 landing page 作为可展开节点，章节挂在模块下。
type Entry = string | { page: string; title?: string; children?: Entry[] }
type Part = { title: string; link?: string; items: Entry[] }

export const STRUCTURE: Part[] = [
  {
    title: '入门与集群',
    link: '/part1',
    items: [
      {
        page: 'start/index',
        title: '学习路径',
        children: ['start/foundation', 'start/hands-on-path', 'start/environment'],
      },
      {
        page: 'start/cluster-install',
        title: '集群安装',
        children: [
          'start/install/index',
          'start/install/virtualization',
          'start/install/kubeadm',
          'start/install/kubespray',
          'start/install/kubeasz',
          'start/install/kubekey',
          'start/install/sealos',
          'start/install/rke2',
          'start/install/k3s',
          'start/install/talos',
          'start/install/cluster-api',
        ],
      },
      {
        page: 'start/upgrade',
        title: '集群运维',
        children: ['start/etcd-backup'],
      },
      'start/first-app',
    ],
  },
  {
    title: '核心与平台',
    link: '/part2',
    items: [
      {
        page: 'core/index',
        title: '核心对象',
        children: [
          'core/resources',
          'core/pod',
          'core/workloads',
          'core/statefulset',
          'core/config',
          'core/storage',
          'core/network',
          'core/security',
        ],
      },
      'platform/index',
      {
        page: 'platform/scheduling',
        title: '调度与弹性',
        children: ['platform/scheduling-policy'],
      },
      {
        page: 'platform/cni',
        title: '容器网络与 CNI',
        children: ['platform/network-quickref'],
      },
      {
        page: 'platform/loadbalancer',
        title: '入口与网关',
        children: [
          'platform/metallb',
          'platform/traefik',
          'platform/ingress-nginx-migration',
          'platform/ingress-contour',
          'tech/gateway-api',
          'tech/gateway-api-lab',
        ],
      },
      {
        page: 'platform/storage-addons',
        title: '存储与持久化',
        children: [
          'platform/storage-quickref',
          'platform/local-path',
          'platform/nfs-provisioner',
          'platform/storage-ceph-longhorn',
          'platform/distributed-block-storage',
          'platform/longhorn',
        ],
      },
      {
        page: 'platform/prometheus',
        title: '可观测性',
        children: [
          'platform/prometheus-stack',
          'platform/logging',
          'platform/loki-alloy',
          'platform/tracing',
          'platform/otel-operator',
          'platform/tempo',
          'platform/k8s-tracing',
          'platform/efk',
        ],
      },
      {
        page: 'platform/backup',
        title: '备份与证书',
        children: ['platform/velero', 'platform/cert-manager'],
      },
      {
        page: 'platform/rancher',
        title: '集群管理与多集群',
        children: ['platform/harbor', 'platform/karmada', 'platform/extension'],
      },
    ],
  },
  {
    title: '交付与实战',
    link: '/part3',
    items: [
      {
        page: 'delivery/index',
        title: '打包与模板',
        children: ['delivery/helm', 'delivery/kustomize'],
      },
      {
        page: 'delivery/jenkins',
        title: 'CI/CD 平台',
        children: ['delivery/gitlab'],
      },
      {
        page: 'devops/index',
        title: 'DevOps 工程',
        children: [
          'devops/ci-cd',
          'devops/iac',
          'devops/terraform',
          'devops/ansible',
          'devops/release',
          'devops/sre',
          'devops/supply-chain',
          'devops/platform',
          'devops/golden-path',
        ],
      },
      {
        page: 'tech/delivery',
        title: 'GitOps',
        children: ['tech/gitops', 'tech/argocd-lab'],
      },
      {
        page: 'delivery/fullstack/index',
        title: '生产级全链路',
        children: [
          'delivery/fullstack/repos',
          'delivery/fullstack/ci',
          'delivery/fullstack/gitops',
          'delivery/fullstack/gateway',
          'delivery/fullstack/mesh',
          'delivery/fullstack/data',
          'delivery/fullstack/observability',
          'delivery/fullstack/runbook',
          'delivery/fullstack/secrets-oidc',
          'delivery/fullstack/supply-chain',
          'delivery/fullstack/resilience',
          'delivery/fullstack/tracing',
        ],
      },
      {
        page: 'delivery/wordpress',
        title: '传统应用',
        children: [
          'delivery/gitea',
          'delivery/ghost',
          'delivery/nextcloud',
          'delivery/moontvplus',
        ],
      },
      {
        page: 'homelab/index',
        title: 'Homelab 自托管',
        children: [
          'homelab/ai',
          'homelab/media',
          'homelab/observability',
          'homelab/network',
          'homelab/toolbox',
          'homelab/gitops',
        ],
      },
      {
        page: 'delivery/microservices',
        title: '微服务',
        children: ['delivery/alibaba-microservices'],
      },
      {
        page: 'delivery/private-cloud',
        title: '平台化案例',
        children: ['delivery/dashboards'],
      },
    ],
  },
  {
    title: '技术栈进阶',
    link: '/part4',
    items: [
      'tech/stack',
      {
        page: 'tech/runtime',
        title: '运行时',
        children: ['tech/runtime-cri'],
      },
      {
        page: 'tech/networking',
        title: '网络与 Service Mesh',
        children: ['tech/service-mesh', 'tech/istio'],
      },
      {
        page: 'tech/storage',
        title: '存储与数据',
        children: ['tech/data-operators'],
      },
      {
        page: 'tech/observability',
        title: '可观测性',
        children: ['tech/tracing'],
      },
      {
        page: 'tech/security',
        title: '安全与策略',
        children: ['tech/policy-secrets', 'tech/admission-policy', 'tech/kyverno-lab', 'tech/trivy-operator', 'tech/runtime-security'],
      },
      {
        page: 'tech/scaling-platform',
        title: '伸缩与平台工程',
        children: ['tech/autoscaler', 'tech/operator-dev', 'tech/platform-engineering'],
      },
      {
        page: 'tech/serverless-ai',
        title: 'Serverless 与 AI',
        children: ['tech/serverless-ai-stack', 'tech/ai-gpu'],
      },
      {
        page: 'tech/azure',
        title: 'Azure 与 Terraform',
        children: ['tech/terraform-aks', 'tech/aks', 'tech/azure-devops'],
      },
      {
        page: 'tech/aws',
        title: 'AWS 与 EKS',
        children: ['tech/terraform-eks', 'tech/eks', 'tech/eks-github-actions'],
      },
    ],
  },
  {
    title: '附录与速查',
    link: '/part5',
    items: [
      {
        page: 'appendix/cheatsheet',
        title: '速查与排错',
        children: ['appendix/troubleshooting', 'appendix/ops-toolbox'],
      },
      {
        page: 'appendix/glossary',
        title: '参考与索引',
        children: [
          'appendix/ecosystem',
          'appendix/lab-environment',
          'appendix/book-map',
          'appendix/source-map',
          'appendix/demos-review',
          'changelog',
        ],
      },
    ],
  },
]

const DOCS = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..')

export function titleOf(page: string): string {
  const file = path.join(DOCS, page + '.md')
  try {
    const m = fs.readFileSync(file, 'utf8').match(/^#\s+(.+)$/m)
    return m ? m[1].trim() : page
  } catch {
    return page
  }
}

export function linkOf(page: string): string {
  return '/' + (page.endsWith('/index') ? page.slice(0, -'index'.length) : page)
}

function buildEntries(entries: Entry[], prefix: string): any[] {
  return entries.map((entry, index) => {
    const num = `${prefix}.${index + 1}`
    if (typeof entry === 'string') {
      return { text: `${num} ${titleOf(entry)}`, link: linkOf(entry) }
    }
    const node: any = { text: `${num} ${entry.title ?? titleOf(entry.page)}`, link: linkOf(entry.page) }
    if (entry.children?.length) {
      node.collapsed = true
      node.items = buildEntries(entry.children, num)
    }
    return node
  })
}

export function buildSidebar() {
  return STRUCTURE.map((part, index) => {
    const n = index + 1
    const node: any = {
      text: `${n} ${part.title}`,
      collapsed: true,
      items: buildEntries(part.items, `${n}`),
    }
    if (part.link) {
      node.link = part.link
    }
    return node
  })
}
