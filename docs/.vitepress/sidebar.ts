import fs from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

// 全书结构：篇 -> 章。章的标题读取自文章的 H1，避免两处维护。
// 带 children 的条目在侧边栏中可展开。
type Entry = string | { page: string; children: string[] }
type Part = { title: string; link?: string; items: Entry[] }

export const STRUCTURE: Part[] = [
  {
    title: '基础与集群',
    link: '/part1',
    items: [
      'start/foundation',
      'start/index',
      'start/hands-on-path',
      'start/environment',
      'start/cluster-install',
      {
        page: 'start/install/index',
        children: [
          'start/install/kubeadm',
          'start/install/kubespray',
          'start/install/kubeasz',
          'start/install/rke2',
          'start/install/k3s',
          'start/install/talos',
          'start/install/cluster-api',
        ],
      },
      'start/upgrade',
      'start/etcd-backup',
      'start/first-app',
    ],
  },
  {
    title: '核心对象',
    link: '/part2',
    items: [
      'core/index',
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
  {
    title: '平台能力',
    link: '/part3',
    items: [
      'platform/index',
      'platform/scheduling',
      'platform/scheduling-policy',
      { page: 'platform/prometheus', children: ['platform/prometheus-stack'] },
      { page: 'platform/logging', children: ['platform/loki-alloy'] },
      { page: 'platform/tracing', children: ['platform/otel-operator', 'platform/tempo', 'platform/k8s-tracing'] },
      'platform/efk',
      { page: 'platform/cni', children: ['platform/network-quickref'] },
      {
        page: 'platform/loadbalancer',
        children: ['platform/metallb', 'platform/traefik', 'platform/ingress-nginx-migration'],
      },
      'platform/ingress-contour',
      {
        page: 'platform/storage-addons',
        children: ['platform/storage-quickref', 'platform/local-path', 'platform/nfs-provisioner'],
      },
      { page: 'platform/storage-ceph-longhorn', children: ['platform/longhorn'] },
      'platform/cert-manager',
      { page: 'platform/backup', children: ['platform/velero'] },
      'platform/rancher',
      'platform/harbor',
      'platform/karmada',
      'platform/extension',
    ],
  },
  {
    title: '交付与实战',
    link: '/part4',
    items: [
      'delivery/index',
      'delivery/helm',
      'delivery/kustomize',
      'delivery/jenkins',
      'delivery/gitlab',
      'delivery/wordpress',
      'delivery/microservices',
      'delivery/alibaba-microservices',
      {
        page: 'delivery/fullstack/index',
        children: [
          'delivery/fullstack/repos',
          'delivery/fullstack/ci',
          'delivery/fullstack/gitops',
          'delivery/fullstack/gateway',
          'delivery/fullstack/mesh',
          'delivery/fullstack/data',
          'delivery/fullstack/observability',
          'delivery/fullstack/runbook',
        ],
      },
      'delivery/private-cloud',
      'delivery/dashboards',
      'delivery/lunatv',
    ],
  },
  { title: '技术栈总览', link: '/tech/stack', items: [] },
  {
    title: 'DevOps 工程体系',
    link: '/devops/',
    items: ['devops/ci-cd', 'devops/iac', 'devops/release', 'devops/sre', 'devops/supply-chain', 'devops/platform', 'devops/golden-path'],
  },
  { title: '集群与运行时', link: '/tech/runtime', items: ['tech/runtime-cri'] },
  {
    title: '网络与 Service Mesh',
    link: '/tech/networking',
    items: ['tech/gateway-api', 'tech/gateway-api-lab', 'tech/service-mesh'],
  },
  { title: '存储与数据', link: '/tech/storage', items: ['tech/data-operators'] },
  { title: '交付与 GitOps', link: '/tech/delivery', items: ['tech/gitops', 'tech/argocd-lab'] },
  { title: '可观测性', link: '/tech/observability', items: ['tech/tracing'] },
  {
    title: '安全与策略',
    link: '/tech/security',
    items: ['tech/policy-secrets', 'tech/kyverno-lab', 'tech/trivy-operator'],
  },
  {
    title: '伸缩与平台工程',
    link: '/tech/scaling-platform',
    items: ['tech/autoscaler', 'tech/platform-engineering'],
  },
  { title: 'Serverless 与 AI', link: '/tech/serverless-ai', items: ['tech/serverless-ai-stack'] },
  {
    title: '附录与速查',
    link: '/part5',
    items: [
      'appendix/cheatsheet',
      'appendix/troubleshooting',
      'appendix/ops-toolbox',
      'appendix/glossary',
      'appendix/ecosystem',
      'appendix/lab-environment',
      'appendix/book-map',
      'appendix/source-map',
      'appendix/demos-review',
      'changelog',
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

export function buildSidebar() {
  return STRUCTURE.map((part, pi) => {
    const n = pi + 1
    let ci = 0
    const items = part.items.map((e) => {
      ci++
      const num = `${n}.${ci}`
      if (typeof e === 'string') return { text: `${num} ${titleOf(e)}`, link: linkOf(e) }
      return {
        text: `${num} ${titleOf(e.page)}`,
        link: linkOf(e.page),
        collapsed: true,
        items: e.children.map((c, k) => ({ text: `${num}.${k + 1} ${titleOf(c)}`, link: linkOf(c) })),
      }
    })
    return {
      text: `${n} ${part.title}`,
      link: part.link,
      collapsed: true,
      items,
    }
  })
}
