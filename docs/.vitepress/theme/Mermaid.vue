<script setup lang="ts">
// Mermaid 静态图：按类型着色的圆角卡片、点阵画布、标题栏，跟随站点深浅色。
// 写法：源码第一行 `%% title: 标题`，节点加 `:::frontend` / `:::backend` / `:::database` / `:::cloud`
// / `:::security` / `:::messagebus` / `:::external`，classDef 在渲染时自动注入。
// 尺寸：宽度 = min(栏宽, 原始宽度 × 1.2)，窄屏等比收缩、宽屏适度放大，SVG 等比缩放所以文字不会溢出卡片；
// 栏宽明显不够时自动换成另一个方向（横排↔竖排），取更宽松的一种。
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useData } from 'vitepress'

const props = defineProps<{ code: string }>()
const { isDark } = useData()
const svg = ref('')
const error = ref('')
let seq = 0

const source = computed(() => decodeURIComponent(props.code))
const title = computed(() => source.value.match(/^%%\s*title:\s*(.+)$/m)?.[1]?.trim() ?? '')

// 宽屏时最多放大到原始尺寸的 1.2 倍
const MAX_SCALE = 1.2

// 调色板：[深色描边, 深色底, 浅色描边, 浅色底]
const PALETTE: Record<string, [string, string, string, string]> = {
  frontend: ['#22d3ee', '#06222b', '#0891b2', '#ecfeff'],
  backend: ['#34d399', '#06231b', '#059669', '#ecfdf5'],
  database: ['#a78bfa', '#17112e', '#7c3aed', '#f5f3ff'],
  cloud: ['#fbbf24', '#241a05', '#d97706', '#fffbeb'],
  security: ['#fb7185', '#2a0b14', '#e11d48', '#fff1f2'],
  messagebus: ['#fb923c', '#261306', '#ea580c', '#fff7ed'],
  external: ['#94a3b8', '#0f172a', '#64748b', '#f8fafc'],
}

function classDefs(dark: boolean): string[] {
  return Object.entries(PALETTE).map(([name, [ds, df, ls, lf]]) => {
    const [stroke, fill] = dark ? [ds, df] : [ls, lf]
    return `classDef ${name} fill:${fill},stroke:${stroke},stroke-width:1.5px,color:${dark ? '#e2e8f0' : '#0f172a'}`
  })
}

function withClassDefs(src: string, dark: boolean): string {
  const lines = src.split('\n')
  const i = lines.findIndex((l) => /^\s*(flowchart|graph|stateDiagram)/.test(l))
  if (i < 0) return src
  lines.splice(i + 1, 0, ...classDefs(dark).map((d) => '  ' + d))
  return lines.join('\n')
}

function themeVariables(dark: boolean) {
  return dark
    ? {
        background: '#020617', primaryColor: '#0b1220', primaryTextColor: '#e2e8f0', primaryBorderColor: '#334155',
        lineColor: '#64748b', textColor: '#cbd5e1', clusterBkg: '#0a1222', clusterBorder: '#1e293b',
        edgeLabelBackground: '#0b1220', titleColor: '#94a3b8',
        actorBkg: '#0b1220', actorBorder: '#22d3ee', actorTextColor: '#e2e8f0', actorLineColor: '#334155',
        signalColor: '#94a3b8', signalTextColor: '#e2e8f0', noteBkgColor: '#172033', noteBorderColor: '#334155',
        noteTextColor: '#cbd5e1', sequenceNumberColor: '#020617', labelBoxBkgColor: '#0b1220',
      }
    : {
        background: '#ffffff', primaryColor: '#ffffff', primaryTextColor: '#0f172a', primaryBorderColor: '#cbd5e1',
        lineColor: '#94a3b8', textColor: '#334155', clusterBkg: '#f8fafc', clusterBorder: '#e2e8f0',
        edgeLabelBackground: '#ffffff', titleColor: '#64748b',
        actorBkg: '#ffffff', actorBorder: '#0891b2', actorTextColor: '#0f172a', actorLineColor: '#cbd5e1',
        signalColor: '#64748b', signalTextColor: '#0f172a', noteBkgColor: '#f1f5f9', noteBorderColor: '#cbd5e1',
        noteTextColor: '#334155', sequenceNumberColor: '#ffffff', labelBoxBkgColor: '#ffffff',
      }
}

const canvas = ref<HTMLElement | null>(null)
let lastRoom = 0

function naturalWidth(markup: string): number {
  const m = markup.match(/max-width:\s*([\d.]+)px/)
  return m ? parseFloat(m[1]) : 0
}

// 把 Mermaid 写死的 max-width 换成自适应宽度
function responsive(markup: string): string {
  const m = markup.match(/max-width:\s*([\d.]+)px/)
  if (!m) return markup
  const natural = parseFloat(m[1])
  return markup.replace(
    m[0],
    `width: min(100%, ${Math.round(natural * MAX_SCALE)}px); max-width: 100%`,
  )
}

async function render() {
  try {
    const { default: mermaid } = await import('mermaid')
    // 手机等窄栏：标签换行更早、间距更紧，让图更窄
    const narrow = (canvas.value?.clientWidth ?? 680) < 480
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      theme: 'base',
      themeVariables: { ...themeVariables(isDark.value), fontFamily: 'inherit', fontSize: '13px' },
      flowchart: narrow
        ? { curve: 'basis', nodeSpacing: 12, rankSpacing: 26, padding: 8, diagramPadding: 4, htmlLabels: true, wrappingWidth: 96 }
        : { curve: 'basis', nodeSpacing: 24, rankSpacing: 38, padding: 12, diagramPadding: 8, htmlLabels: true, wrappingWidth: 170 },
      sequence: { mirrorActors: false, actorMargin: narrow ? 8 : 20, messageMargin: 30, boxMargin: 6, noteMargin: 6, wrap: true, width: narrow ? 64 : 96, height: 40 },
      state: { padding: 10 },
    })
    const code = withClassDefs(source.value, isDark.value)
    let result = await mermaid.render(`mermaid-${Math.random().toString(36).slice(2)}-${seq++}`, code)
    // 栏宽不够（会缩到 85% 以下）时，按另一个方向再排一次，取缩放后更大的那个：
    // 横排的长流程改竖排，竖排的宽分叉改横排。桌面宽度下保持原设计。
    const room = (canvas.value?.clientWidth ?? 680) - 28
    const width = naturalWidth(result.svg)
    const dir = code.match(/^(\s*flowchart\s+)(LR|TB)/m)
    if (dir && width * 0.85 > room) {
      const flipped = code.replace(dir[0], dir[1] + (dir[2] === 'LR' ? 'TB' : 'LR'))
      const alt = await mermaid.render(`mermaid-${Math.random().toString(36).slice(2)}-${seq++}`, flipped)
      if (naturalWidth(alt.svg) < width) result = alt
    }
    lastRoom = room
    svg.value = responsive(result.svg)
    error.value = ''
  } catch (e) {
    error.value = String(e)
  }
}

// 旋转屏幕、调整窗口后栏宽变化较大时重新选择方向
let timer: ReturnType<typeof setTimeout> | undefined
function onResize() {
  clearTimeout(timer)
  timer = setTimeout(() => {
    const room = (canvas.value?.clientWidth ?? 0) - 28
    if (room > 0 && Math.abs(room - lastRoom) > 80) render()
  }, 300)
}

onMounted(() => {
  render()
  window.addEventListener('resize', onResize)
})
onBeforeUnmount(() => window.removeEventListener('resize', onResize))
watch(isDark, render)
</script>

<template>
  <figure class="mermaid-diagram" :class="{ dark: isDark }">
    <header v-if="title" class="mermaid-title"><span class="dot" />{{ title }}</header>
    <div ref="canvas" class="mermaid-canvas">
      <div v-if="svg" class="mermaid-svg" v-html="svg" />
      <pre v-else-if="error" class="mermaid-error">{{ error }}</pre>
      <div v-else class="mermaid-loading">图表加载中…</div>
    </div>
  </figure>
</template>

<style scoped>
.mermaid-diagram {
  margin: 20px 0;
  border: 1px solid #e2e8f0;
  border-radius: 14px;
  background: #ffffff;
  overflow: hidden;
}
.mermaid-diagram.dark {
  border-color: #1e293b;
  background: #020617;
}
.mermaid-title {
  display: flex;
  align-items: center;
  gap: 10px;
  padding: 14px 18px 0;
  font-size: 15px;
  font-weight: 600;
  color: #0f172a;
}
.dark .mermaid-title {
  color: #e2e8f0;
}
.mermaid-title .dot {
  flex: none;
  width: 8px;
  height: 8px;
  border-radius: 50%;
  background: #0891b2;
  box-shadow: 0 0 0 4px rgba(8, 145, 178, 0.15);
}
.dark .mermaid-title .dot {
  background: #22d3ee;
  box-shadow: 0 0 0 4px rgba(34, 211, 238, 0.15);
}
.mermaid-canvas {
  margin: 12px;
  padding: 18px 14px;
  border-radius: 10px;
  background-color: #f8fafc;
  background-image: radial-gradient(#e2e7ec 1px, transparent 1px);
  background-size: 16px 16px;
  overflow: hidden;
  text-align: center;
}
.dark .mermaid-canvas {
  background-color: #050b1a;
  background-image: radial-gradient(#1e293b 1px, transparent 1px);
}
.mermaid-svg :deep(svg) {
  height: auto;
  margin: 0 auto;
}
/* 卡片与分组框圆角 */
.mermaid-svg :deep(.node rect),
.mermaid-svg :deep(.cluster rect),
.mermaid-svg :deep(rect.actor),
.mermaid-svg :deep(.note) {
  rx: 10px;
  ry: 10px;
}
/* VitePress 正文的 p 有外边距和 28px 行高，Mermaid 量文字时没有这些样式；
   不重置的话文字会被挤出卡片、与连线重叠 */
.mermaid-svg :deep(foreignObject p),
.mermaid-svg :deep(foreignObject div),
.mermaid-svg :deep(foreignObject span) {
  margin: 0;
  line-height: 1.5;
}
.mermaid-loading {
  color: var(--vp-c-text-3);
  font-size: 14px;
}
.mermaid-error {
  text-align: left;
  color: var(--vp-c-danger-1);
  white-space: pre-wrap;
}
</style>
