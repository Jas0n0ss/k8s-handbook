import { h } from 'vue'
import DefaultTheme from 'vitepress/theme'
import type { Theme } from 'vitepress'
import ArticleMeta from './ArticleMeta.vue'
import Mermaid from './Mermaid.vue'
import ArchifyDiagram from './ArchifyDiagram.vue'
import './style.css'

export default {
  extends: DefaultTheme,
  Layout: () =>
    h(DefaultTheme.Layout, null, {
      // 文章标题上方显示层级 / 难度 / 时长 / 前置条件
      'doc-before': () => h(ArticleMeta),
    }),
  enhanceApp({ app }) {
    app.component('Mermaid', Mermaid)
    app.component('ArchifyDiagram', ArchifyDiagram)
  },
} satisfies Theme
