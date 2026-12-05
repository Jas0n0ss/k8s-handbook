import { defineConfig } from 'vitepress'
import { buildSidebar } from './sidebar'

// 与 GitHub 相同的标题锚点规则：仓库里写的 #锚点 在站点上同样有效
function githubSlug(s: string): string {
  return s
    .trim()
    .toLowerCase()
    .replace(/[^\p{L}\p{M}\p{N}\p{Pc}\- ]/gu, '')
    .replace(/ /g, '-')
}

// ```mermaid 代码块交给客户端组件渲染（跟随深浅色）
function mermaidFence(md: any) {
  const fence = md.renderer.rules.fence.bind(md.renderer.rules)
  md.renderer.rules.fence = (tokens: any, idx: number, options: any, env: any, self: any) => {
    const token = tokens[idx]
    if (token.info.trim() === 'mermaid') {
      return `<Mermaid code="${encodeURIComponent(token.content)}" />`
    }
    return fence(tokens, idx, options, env, self)
  }
}

export default defineConfig({
  lang: 'zh-CN',
  title: 'K8s 学习手册',
  description: '面向工程师的中文 Kubernetes 动手手册：从裸金属集群部署到平台能力、交付与生产运维',
  cleanUrls: true,
  lastUpdated: true,
  srcExclude: ['README.md'],
  head: [
    ['link', { rel: 'icon', href: '/favicon.ico', sizes: '32x32' }],
    ['link', { rel: 'icon', type: 'image/svg+xml', href: '/favicon.svg', sizes: 'any' }],
    ['link', { rel: 'apple-touch-icon', sizes: '180x180', href: '/apple-touch-icon.png' }],
    ['meta', { name: 'theme-color', content: '#326ce5' }],
  ],
  markdown: {
    anchor: { slugify: githubSlug },
    config: (md) => mermaidFence(md),
    container: {
      tipLabel: '提示',
      warningLabel: '注意',
      dangerLabel: '警告',
      infoLabel: '说明',
      detailsLabel: '展开',
    },
  },
  themeConfig: {
    logo: '/favicon.svg',
    nav: [
      { text: '学习路线', link: '/start/' },
      { text: '动手路线', link: '/start/hands-on-path' },
      { text: '集群部署', link: '/start/install/' },
      { text: '技术栈', link: '/tech/stack' },
      {
        text: '速查',
        items: [
          { text: '命令速查', link: '/appendix/cheatsheet' },
          { text: '排错手册', link: '/appendix/troubleshooting' },
          { text: '运维工具箱', link: '/appendix/ops-toolbox' },
          { text: '实验环境约定', link: '/appendix/lab-environment' },
          { text: '更新动态', link: '/changelog' },
        ],
      },
    ],
    sidebar: buildSidebar(),
    outline: { level: [2, 3], label: '本页目录' },
    socialLinks: [{ icon: 'github', link: 'https://github.com/Jas0n0ss/k8s-handbook' }],
    editLink: {
      pattern: 'https://github.com/Jas0n0ss/k8s-handbook/edit/main/docs/:path',
      text: '在 GitHub 上编辑此页',
    },
    lastUpdated: { text: '最后更新' },
    search: {
      provider: 'local',
      options: {
        miniSearch: {
          options: {
            // 中文没有空格分词，用浏览器内置的 Intl.Segmenter 切词
            tokenize: (text: string) => {
              const seg = new Intl.Segmenter('zh-CN', { granularity: 'word' })
              return Array.from(seg.segment(text))
                .filter((s) => s.isWordLike)
                .map((s) => s.segment)
            },
          },
        },
        translations: {
          button: { buttonText: '搜索', buttonAriaLabel: '搜索' },
          modal: {
            noResultsText: '没有找到相关结果',
            resetButtonTitle: '清除',
            footer: { selectText: '选择', navigateText: '切换', closeText: '关闭' },
          },
        },
      },
    },
    docFooter: { prev: '上一篇', next: '下一篇' },
    darkModeSwitchLabel: '外观',
    lightModeSwitchTitle: '切换到浅色',
    darkModeSwitchTitle: '切换到深色',
    sidebarMenuLabel: '目录',
    returnToTopLabel: '回到顶部',
    footer: {
      message: '示例中的 IP、域名和 ChangeMe 密码均为实验环境的值。',
      copyright: 'K8s 学习手册 · AGPL-3.0',
    },
  },
})
