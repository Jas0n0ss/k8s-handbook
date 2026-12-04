<script setup lang="ts">
// Mermaid 图：干净的文档插图样式（无卡片外框、标题作为图注），自适应栏宽。
// 写法：源码第一行 `%% title: 标题`，节点加 `:::frontend` / `:::backend` / `:::database` / `:::cloud`
// / `:::security` / `:::messagebus` / `:::external`，classDef 在渲染时自动注入。
// 排版：分别按横排 / 竖排各渲染一次，选择「文字够大且更紧凑」的方向；
// 窄屏放不下时点图可全屏放大（可横向滚动、双指缩放）。
import { computed, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import { useData } from 'vitepress'

const props = defineProps<{ code: string }>()
const { isDark } = useData()
const svg = ref('')
const rawSvg = ref('')
const zoomW = ref(640)
let naturalW = 0
let naturalH = 0
const error = ref('')
const zoomed = ref(false)
let seq = 0

const source = computed(() => decodeURIComponent(props.code))
const title = computed(() => source.value.match(/^%%\s*title:\s*(.+)$/m)?.[1]?.trim() ?? '')

// 宽屏时最多放大到原始尺寸的 1.15 倍，再大文字会比正文还粗
const MAX_SCALE = 1.0
// 缩到这个比例以下文字就不好读了，优先换方向
const MIN_SCALE = 0.75
// 全屏放大时，图太小的话放到这个倍率
const ZOOM_SCALE = 1.6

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
        background: 'transparent', primaryColor: '#0b1220', primaryTextColor: '#e2e8f0', primaryBorderColor: '#334155',
        lineColor: '#64748b', textColor: '#cbd5e1', clusterBkg: 'transparent', clusterBorder: 'transparent',
        edgeLabelBackground: '#020617', titleColor: '#94a3b8',
        actorBkg: '#0b1220', actorBorder: '#22d3ee', actorTextColor: '#e2e8f0', actorLineColor: '#334155',
        signalColor: '#94a3b8', signalTextColor: '#e2e8f0', noteBkgColor: '#172033', noteBorderColor: '#334155',
        noteTextColor: '#cbd5e1', sequenceNumberColor: '#020617', labelBoxBkgColor: '#0b1220',
      }
    : {
        background: 'transparent', primaryColor: '#ffffff', primaryTextColor: '#0f172a', primaryBorderColor: '#cbd5e1',
        lineColor: '#94a3b8', textColor: '#334155', clusterBkg: 'transparent', clusterBorder: 'transparent',
        edgeLabelBackground: '#ffffff', titleColor: '#64748b',
        actorBkg: '#ffffff', actorBorder: '#0891b2', actorTextColor: '#0f172a', actorLineColor: '#cbd5e1',
        signalColor: '#64748b', signalTextColor: '#0f172a', noteBkgColor: '#f1f5f9', noteBorderColor: '#cbd5e1',
        noteTextColor: '#334155', sequenceNumberColor: '#ffffff', labelBoxBkgColor: '#ffffff',
      }
}

const canvas = ref<HTMLElement | null>(null)
let lastRoom = 0

type Dims = { w: number; h: number }

function dims(markup: string): Dims {
  const vb = markup.match(/viewBox="[-\d.]+ [-\d.]+ ([\d.]+) ([\d.]+)"/)
  if (vb) return { w: parseFloat(vb[1]), h: parseFloat(vb[2]) }
  const m = markup.match(/max-width:\s*([\d.]+)px/)
  return { w: m ? parseFloat(m[1]) : 0, h: 0 }
}

// 把 Mermaid 写死的 max-width 换成自适应宽度
function responsive(markup: string, natural: number): string {
  const m = markup.match(/max-width:\s*([\d.]+)px/)
  if (!m) return markup
  return markup.replace(m[0], `width: min(100%, ${Math.round(natural * MAX_SCALE)}px); max-width: 100%`)
}

function fit(d: Dims, room: number) {
  const scale = d.w > 0 ? Math.min(MAX_SCALE, room / d.w) : 1
  return { scale, h: d.h * scale, fits: scale >= MIN_SCALE }
}

// 横向优先：横排放得下（字不小于 0.8 倍）就用横排；
// 实在放不下再退回竖排，形成「横竖结合」的整体版式。
const HORIZ_MIN_SCALE = 0.8
function pickDirection(a: Dims, b: Dims, room: number, aHorizontal: boolean): 'a' | 'b' {
  const fa = fit(a, room)
  const fb = fit(b, room)
  if (aHorizontal && fa.scale >= HORIZ_MIN_SCALE) return 'a'
  if (!aHorizontal && fb.scale >= HORIZ_MIN_SCALE) return 'b'
  if (fa.fits !== fb.fits) return fa.fits ? 'a' : 'b'
  return fa.scale >= fb.scale ? 'a' : 'b'
}

function flipDir(dir: string) {
  return dir === 'LR' ? 'TB' : dir === 'TB' ? 'LR' : dir === 'RL' ? 'BT' : 'RL'
}

async function render() {
  try {
    const { default: mermaid } = await import('mermaid')
    // 手机等窄栏：标签换行更早、间距更紧，让图更窄
    const narrow = (canvas.value?.clientWidth ?? 680) < 480
    // 竖排给更宽的换行宽度（避免中文拆成孤立单字）；横排更紧凑，别让整行过长
    const wrapWide = narrow ? 200 : 240
    const wrapNarrow = narrow ? 150 : 170
    const isHorizontal = (d: string) => d === 'LR' || d === 'RL'
    const initMermaid = (horizontal: boolean) =>
      mermaid.initialize({
        startOnLoad: false,
        securityLevel: 'strict',
        theme: 'base',
        // Mermaid 12 的 base 主题默认是 neo look（阴影 + 渐变描边），压成经典平面样式
        look: 'classic',
        themeVariables: { ...themeVariables(isDark.value), fontFamily: 'inherit', fontSize: '13px' },
        flowchart: narrow
          ? { curve: 'linear', nodeSpacing: horizontal ? 18 : 24, rankSpacing: horizontal ? 34 : 40, padding: 14, diagramPadding: 6, htmlLabels: true, wrappingWidth: horizontal ? wrapNarrow : wrapWide }
          : { curve: 'linear', nodeSpacing: horizontal ? 18 : 24, rankSpacing: horizontal ? 34 : 40, padding: 14, diagramPadding: 8, htmlLabels: true, wrappingWidth: horizontal ? wrapNarrow : wrapWide },
        sequence: { mirrorActors: false, actorMargin: narrow ? 8 : 20, messageMargin: 30, boxMargin: 6, noteMargin: 6, wrap: true, width: narrow ? 64 : 96, height: 40 },
        state: { padding: 10 },
      })

    const room = (canvas.value?.clientWidth ?? 680) - 8
    const code = withClassDefs(source.value, isDark.value)
    const id = () => `mermaid-${Math.random().toString(36).slice(2)}-${seq++}`
    const dir = code.match(/^(\s*flowchart\s+)(LR|TB|RL|BT)/m)
    initMermaid(isHorizontal(dir?.[2] ?? 'TB'))
    const result = await mermaid.render(id(), code)
    const baseDims = dims(result.svg)
    let chosen = { svg: result.svg, d: baseDims }

    // 横排 / 竖排各排一次，取更合理的方向
    if (dir && room > 0 && baseDims.w > 0) {
      const flipped = code.replace(dir[0], dir[1] + flipDir(dir[2]))
      initMermaid(isHorizontal(flipDir(dir[2])))
      const alt = await mermaid.render(id(), flipped)
      const altDims = dims(alt.svg)
      const aHorizontal = isHorizontal(dir[2])
      if (pickDirection(baseDims, altDims, room, aHorizontal) === 'b') chosen = { svg: alt.svg, d: altDims }
    }

    lastRoom = room
    // 放大视图用原始 SVG，去掉 Mermaid 写死的 max-width，宽度交给外层容器
    rawSvg.value = chosen.svg.replace(/max-width:\s*[\d.]+px;?/g, '')
    naturalW = chosen.d.w
    naturalH = chosen.d.h
    svg.value = responsive(chosen.svg, chosen.d.w)
    error.value = ''
  } catch (e) {
    error.value = String(e)
  }
}

// 旋转屏幕、调整窗口后栏宽变化较大时重新排版
let timer: ReturnType<typeof setTimeout> | undefined
function onResize() {
  clearTimeout(timer)
  timer = setTimeout(() => {
    const room = (canvas.value?.clientWidth ?? 0) - 8
    if (room > 0 && Math.abs(room - lastRoom) > 80) render()
  }, 300)
}

// 打开放大视图时按屏幕大小定宽度：至少原始大小，最多 1.6 倍，再大就滚动
function openZoom() {
  if (!svg.value) return
  const vw = window.innerWidth * 0.92
  const vh = window.innerHeight * 0.78
  const scale = Math.min(1.6, Math.max(1, Math.min(vw / (naturalW || 1), vh / (naturalH || 1))))
  zoomW.value = Math.round((naturalW || 640) * scale)
  zoomed.value = true
}

function onKey(e: KeyboardEvent) {
  if (e.key === 'Escape') zoomed.value = false
}

onMounted(() => {
  render()
  window.addEventListener('resize', onResize)
  window.addEventListener('keydown', onKey)
})
onBeforeUnmount(() => {
  window.removeEventListener('resize', onResize)
  window.removeEventListener('keydown', onKey)
})
watch(isDark, render)
</script>

<template>
  <figure class="mermaid-diagram">
    <div
      ref="canvas"
      class="mermaid-canvas"
      :class="{ clickable: !!svg }"
      role="button"
      tabindex="0"
      :aria-label="title ? `放大查看：${title}` : '放大查看流程图'"
      @click="openZoom"
      @keydown.enter="openZoom"
      @keydown.space.prevent="openZoom"
    >
      <div v-if="svg" class="mermaid-svg" v-html="svg" />
      <pre v-else-if="error" class="mermaid-error">{{ error }}</pre>
      <div v-else class="mermaid-loading">图表加载中…</div>
    </div>
    <figcaption v-if="title" class="mermaid-caption">{{ title }}</figcaption>
  </figure>

  <Teleport to="body">
    <div v-if="zoomed" class="mermaid-zoom" role="dialog" aria-modal="true" :aria-label="title || '流程图'" @click.self="zoomed = false">
      <div class="mermaid-zoom-panel">
        <button class="mermaid-zoom-close" type="button" aria-label="关闭" @click="zoomed = false">✕</button>
        <div class="mermaid-zoom-canvas">
          <div class="mermaid-zoom-inner" :style="{ width: zoomW + 'px' }" v-html="rawSvg" />
        </div>
        <p v-if="title" class="mermaid-zoom-caption">{{ title }}</p>
      </div>
    </div>
  </Teleport>
</template>

<style scoped>
.mermaid-diagram {
  margin: 28px auto;
  max-width: 100%;
}
/* 宽屏上插图可比正文栏略宽（两侧仍留 ~46px，不进入侧栏和目录区），
   让 5–6 步的横向流程不用缩字就能排成一条线 */
@media (min-width: 1440px) {
  .mermaid-diagram {
    position: relative;
    left: 50%;
    width: min(820px, calc(100vw - 28rem));
    max-width: none;
    transform: translateX(-50%);
  }
}
.mermaid-canvas {
  text-align: center;
  overflow-x: auto;
  overflow-y: hidden;
  scrollbar-width: thin;
}
.mermaid-canvas.clickable {
  cursor: zoom-in;
}
.mermaid-canvas.clickable:focus-visible {
  outline: 2px solid var(--vp-c-brand-1);
  outline-offset: 4px;
  border-radius: 6px;
}
.mermaid-svg :deep(svg) {
  display: block;
  height: auto;
  margin: 0 auto;
  max-width: 100%;
}
.mermaid-caption {
  margin-top: 10px;
  text-align: center;
  font-size: 13px;
  line-height: 1.5;
  color: var(--vp-c-text-3);
}
/* 卡片与分组框圆角 */
.mermaid-svg :deep(.node rect),
.mermaid-svg :deep(.cluster rect),
.mermaid-svg :deep(rect.actor),
.mermaid-svg :deep(.note) {
  rx: 8px;
  ry: 8px;
}
/* VitePress 正文的 p 有外边距和 28px 行高，Mermaid 量文字时没有这些样式；
   不重置的话文字会被挤出卡片、与连线重叠 */
.mermaid-svg :deep(foreignObject p),
.mermaid-svg :deep(foreignObject div),
.mermaid-svg :deep(foreignObject span),
.mermaid-zoom-canvas :deep(foreignObject p),
.mermaid-zoom-canvas :deep(foreignObject div),
.mermaid-zoom-canvas :deep(foreignObject span) {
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

/* 全屏放大：按原始宽度渲染，横向滚动，手机上也能看清 13px 的字 */
.mermaid-zoom {
  position: fixed;
  inset: 0;
  z-index: 100;
  display: grid;
  place-items: center;
  padding: 4vh 2vw;
  background: rgba(2, 6, 23, 0.62);
  backdrop-filter: blur(4px);
}
.mermaid-zoom-panel {
  position: relative;
  max-width: 96vw;
  max-height: 92vh;
  display: flex;
  flex-direction: column;
  padding: 14px;
  border-radius: 14px;
  background: var(--vp-c-bg);
  box-shadow: 0 24px 60px rgba(2, 6, 23, 0.35);
}
.mermaid-zoom-close {
  position: absolute;
  top: -14px;
  right: -14px;
  width: 36px;
  height: 36px;
  border-radius: 50%;
  border: 1px solid var(--vp-c-divider);
  background: var(--vp-c-bg);
  color: var(--vp-c-text-1);
  font-size: 16px;
  line-height: 1;
  cursor: pointer;
}
.mermaid-zoom-canvas {
  overflow: auto;
  max-width: 100%;
  max-height: 78vh;
  overscroll-behavior: contain;
}
.mermaid-zoom-inner :deep(svg) {
  display: block;
  width: 100%;
  height: auto;
}
.mermaid-zoom-caption {
  margin: 10px 0 0;
  text-align: center;
  font-size: 13px;
  color: var(--vp-c-text-3);
}
</style>
