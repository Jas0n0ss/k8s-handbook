<script setup lang="ts">
// 嵌入 archify 生成的交互式流程图（docs/public/diagrams/<name>.html）
// 同源 iframe：完整 Viewer（可缩放、可聚焦节点）；宽图可拖动，详情通过新窗口打开。
import { computed, onBeforeUnmount, ref, watch } from 'vue'
import { useData, withBase } from 'vitepress'

const props = defineProps<{ name: string; title?: string; height?: number }>()
const { isDark } = useData()

const frame = ref<HTMLIFrameElement | null>(null)
const height = ref(props.height ?? 520)
const src = computed(() => withBase(`/diagrams/${props.name}.html`))
const href = computed(() => withBase(`/diagrams/${props.name}.html`))
let observer: ResizeObserver | undefined

function doc(): Document | null {
  try {
    return frame.value?.contentDocument ?? null
  } catch {
    return null
  }
}

function syncTheme() {
  const d = doc()
  if (d) d.documentElement.setAttribute('data-theme', isDark.value ? 'dark' : 'light')
}

// 嵌入时只保留经典风格与动效开关：隐藏主题切换（跟随站点）、风格菜单、演示模式和导出
function trimChrome() {
  const d = doc()
  if (!d || d.getElementById('handbook-embed-style')) return
  const style = d.createElement('style')
  style.id = 'handbook-embed-style'
  style.textContent = '#btn-theme,.preset-wrap,#btn-present,.export-wrap{display:none!important}'
  d.head.appendChild(style)
}

function measure() {
  if (props.height) return
  const d = doc()
  if (!d) return
  const h = d.documentElement.scrollHeight
  if (h > 0 && Math.abs(h - height.value) > 4) height.value = Math.min(h, 1600)
}

function onLoad() {
  trimChrome()
  syncTheme()
  measure()
  const d = doc()
  if (d && 'ResizeObserver' in window) {
    observer?.disconnect()
    observer = new ResizeObserver(measure)
    observer.observe(d.body)
  }
}

watch(isDark, syncTheme)
onBeforeUnmount(() => observer?.disconnect())
</script>

<template>
  <figure class="archify-diagram">
    <iframe
      ref="frame"
      :src="src"
      :title="title || name"
      loading="lazy"
      :style="{ height: height + 'px' }"
      @load="onLoad"
    />
    <figcaption>
      <span class="hint">可拖动或用右下角缩放</span>
      <a :href="href" target="_blank" rel="noopener">在新窗口中打开交互图</a>
    </figcaption>
  </figure>
</template>

<style scoped>
.archify-diagram {
  margin: 16px 0;
}
.archify-diagram iframe {
  display: block;
  width: 100%;
  border: 1px solid var(--vp-c-divider);
  border-radius: 8px;
  background: var(--vp-c-bg-soft);
}
.archify-diagram figcaption {
  margin-top: 6px;
  font-size: 12px;
  text-align: right;
}
.archify-diagram figcaption .hint {
  margin-right: 12px;
  color: var(--vp-c-text-3);
}
.archify-diagram figcaption a {
  color: var(--vp-c-text-2);
}
</style>
