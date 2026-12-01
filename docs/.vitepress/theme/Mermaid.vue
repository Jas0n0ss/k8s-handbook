<script setup lang="ts">
// 静态 Mermaid 图：配色、卡片、标题栏与 archify 保持一致，跟随站点深浅色。
// 源码第一行可写 `%% title: 标题`；节点用 `:::frontend` 等类型 class，classDef 在渲染时自动注入。
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useData } from 'vitepress'

const props = defineProps<{ code: string }>()
const { isDark } = useData()
const svg = ref('')
const error = ref('')
let seq = 0

const source = computed(() => decodeURIComponent(props.code))
const title = computed(() => source.value.match(/^%%\s*title:\s*(.+)$/m)?.[1]?.trim() ?? '')

// archify classic 调色板：[深色描边, 深色底, 浅色描边, 浅色底]
const PALETTE: Record<string, [string, string, string, string]> = {
  frontend: ['#22d3ee', '#06222b', '#0891b2', '#ecfeff'],
  backend: ['#34d399', '#06231b', '#059669', '#ecfdf5'],
  database: ['#a78bfa', '#17112e', '#7c3aed', '#f5f3ff'],
  cloud: ['#fbbf24', '#241a05', '#d97706', '#fffbeb'],
  security: ['#fb7185', '#2a0b14', '#e11d48', '#fff1f2'],
  messagebus: ['#fb923c', '#261306', '#ea580c', '#fff7ed'],
  external: ['#94a3b8', '#0f172a', '#64748b', '#f8fafc'],
}
const STATE_TYPE: Record<string, string> = {
  st_start: 'frontend', st_active: 'backend', st_waiting: 'cloud', st_decision: 'messagebus',
  st_success: 'backend', st_failure: 'security', st_neutral: 'external', st_external: 'external',
}

function classDefs(dark: boolean): string[] {
  const line = (name: string, type: string) => {
    const [ds, df, ls, lf] = PALETTE[type]
    const [stroke, fill] = dark ? [ds, df] : [ls, lf]
    const text = dark ? '#e2e8f0' : '#0f172a'
    return `classDef ${name} fill:${fill},stroke:${stroke},stroke-width:1.5px,color:${text}`
  }
  const defs = Object.keys(PALETTE).map((t) => line(t, t))
  defs.push(...Object.entries(STATE_TYPE).map(([n, t]) => line(n, t)))
  defs.push(`classDef exceptionLane fill:${dark ? '#1a0a10' : '#fff7f8'},stroke:${dark ? '#fb7185' : '#e11d48'},stroke-dasharray:5 4`)
  return defs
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

// 先按源码方向（通常 LR）渲染；放不下当前栏宽时改成 TB 再渲染一次，始终不缩小、不横向滚动
const canvas = ref<HTMLElement | null>(null)
let lastRoom = 0

function naturalWidth(markup: string): number {
  const m = markup.match(/max-width:\s*([\d.]+)px/) || markup.match(/viewBox="[\d.-]+ [\d.-]+ ([\d.]+)/)
  return m ? parseFloat(m[1]) : 0
}

async function render() {
  try {
    const { default: mermaid } = await import('mermaid')
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      theme: 'base',
      themeVariables: { ...themeVariables(isDark.value), fontFamily: 'inherit', fontSize: '13px' },
      flowchart: { curve: 'basis', nodeSpacing: 26, rankSpacing: 42, padding: 12, diagramPadding: 8, htmlLabels: true },
      sequence: { mirrorActors: false, actorMargin: 48, messageMargin: 34, boxMargin: 8, noteMargin: 8 },
      state: { padding: 10 },
    })
    const room = (canvas.value?.clientWidth ?? 680) - 28
    lastRoom = room
    const base = withClassDefs(source.value, isDark.value)
    // 候选：原方向 → 换方向 → 去掉泳道框后两个方向；取第一个放得下的，都放不下取最窄的
    const candidates = [base]
    if (/^\s*flowchart\s+(LR|TB)/m.test(base)) {
      const flip = (src: string) =>
        src.replace(/^(\s*flowchart\s+)(LR|TB)/m, (_, p, d) => p + (d === 'LR' ? 'TB' : 'LR'))
      const flat = base
        .split('\n')
        .filter((l) => !/^\s*subgraph\b/.test(l) && !/^\s*end\s*$/.test(l) && !/^\s*class L_\w+ /.test(l))
        .join('\n')
      // 最后再试一轮紧凑间距（只影响仍放不下的宽图）
      const tight = (src: string) =>
        "%%{init: {'flowchart': {'nodeSpacing': 12, 'rankSpacing': 26, 'padding': 8}}}%%\n" + src
      candidates.push(flip(base), flat, flip(flat), tight(flat), tight(flip(flat)))
    }
    let result: { svg: string } | undefined
    let best: { svg: string; w: number } | undefined
    for (const code of candidates) {
      const r = await mermaid.render(`mermaid-${Math.random().toString(36).slice(2)}-${seq++}`, code)
      const w = naturalWidth(r.svg)
      if (w <= room) {
        result = r
        break
      }
      if (!best || w < best.w) best = { svg: r.svg, w }
    }
    result ??= best
    svg.value = result!.svg
    shrunk.value = naturalWidth(result!.svg) * 0.8 > room
    error.value = ''
  } catch (e) {
    error.value = String(e)
  }
}

// 窄屏上被缩得太小的图：点击后全屏按原始尺寸查看（可双指缩放），页面本身不横向滚动
const shrunk = ref(false)
const zoomed = ref(false)
const naturalPx = computed(() => `${Math.ceil(naturalWidth(svg.value))}px`)
function openZoom() {
  if (shrunk.value) zoomed.value = true
}

// 栏宽变化明显时（旋转屏幕、打开侧栏）重新选择方向
let resizeTimer: ReturnType<typeof setTimeout> | undefined
function onResize() {
  clearTimeout(resizeTimer)
  resizeTimer = setTimeout(() => {
    const room = (canvas.value?.clientWidth ?? 0) - 28
    if (room > 0 && Math.abs(room - lastRoom) > 60) render()
  }, 250)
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
    <div ref="canvas" class="mermaid-canvas" :class="{ zoomable: shrunk }" @click="openZoom">
      <div v-if="svg" class="mermaid-svg" v-html="svg" />
      <pre v-else-if="error" class="mermaid-error">{{ error }}</pre>
      <div v-else class="mermaid-loading">图表加载中…</div>
    </div>
    <figcaption v-if="shrunk" class="mermaid-hint">点击图片放大查看</figcaption>
    <Teleport to="body">
      <div v-if="zoomed" class="mermaid-zoom" :class="{ dark: isDark }" @click="zoomed = false">
        <button class="mermaid-zoom-close" aria-label="关闭">×</button>
        <div class="mermaid-zoom-body" :style="{ '--natural-width': naturalPx }" @click.stop v-html="svg" />
      </div>
    </Teleport>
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
  padding: 18px 12px;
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
  max-width: 100%;
  height: auto;
}
/* 卡片圆角与 archify 一致 */
.mermaid-svg :deep(.node rect),
.mermaid-svg :deep(.cluster rect),
.mermaid-svg :deep(rect.actor),
.mermaid-svg :deep(.note) {
  rx: 10px;
  ry: 10px;
}
/* VitePress 给正文里的 p 加了外边距和 28px 行高；Mermaid 量文字时没有这些样式，
   不重置的话文字会被挤出卡片（截字、与连线重叠） */
.mermaid-svg :deep(foreignObject p),
.mermaid-svg :deep(foreignObject div),
.mermaid-svg :deep(foreignObject span) {
  margin: 0;
  line-height: 1.5;
}
.mermaid-canvas.zoomable {
  cursor: zoom-in;
}
.mermaid-hint {
  margin: -4px 16px 10px;
  font-size: 12px;
  text-align: right;
  color: #94a3b8;
}
.mermaid-zoom {
  position: fixed;
  inset: 0;
  z-index: 200;
  background: #f8fafc;
  overflow: auto;
  -webkit-overflow-scrolling: touch;
}
.mermaid-zoom.dark {
  background: #020617;
}
.mermaid-zoom-body {
  display: block;
  width: max-content;
  padding: 56px 20px 24px;
}
.mermaid-zoom-body :deep(svg) {
  max-width: none !important;
  width: var(--natural-width) !important;
  height: auto;
}
.mermaid-zoom-body :deep(foreignObject p),
.mermaid-zoom-body :deep(foreignObject div),
.mermaid-zoom-body :deep(foreignObject span) {
  margin: 0;
  line-height: 1.5;
}
.mermaid-zoom-close {
  position: fixed;
  top: 12px;
  right: 16px;
  width: 36px;
  height: 36px;
  border-radius: 50%;
  font-size: 22px;
  line-height: 36px;
  color: #64748b;
  background: rgba(148, 163, 184, 0.18);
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
