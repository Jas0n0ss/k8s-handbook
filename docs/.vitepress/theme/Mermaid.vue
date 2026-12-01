<script setup lang="ts">
import { onMounted, ref, watch } from 'vue'
import { useData } from 'vitepress'

const props = defineProps<{ code: string }>()
const { isDark } = useData()
const svg = ref('')
const error = ref('')
let seq = 0

async function render() {
  try {
    const { default: mermaid } = await import('mermaid')
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: 'strict',
      theme: isDark.value ? 'dark' : 'neutral',
      fontFamily: 'inherit',
    })
    const id = `mermaid-${Math.random().toString(36).slice(2)}-${seq++}`
    const result = await mermaid.render(id, decodeURIComponent(props.code))
    svg.value = result.svg
    error.value = ''
  } catch (e) {
    error.value = String(e)
  }
}

onMounted(render)
watch(isDark, render)
</script>

<template>
  <div class="mermaid-diagram">
    <div v-if="svg" v-html="svg" />
    <pre v-else-if="error" class="mermaid-error">{{ error }}</pre>
    <div v-else class="mermaid-loading">图表加载中…</div>
  </div>
</template>

<style scoped>
.mermaid-diagram {
  margin: 20px 0;
  padding: 16px;
  border: 1px solid var(--vp-c-divider);
  border-radius: 12px;
  background: var(--vp-c-bg-soft);
  overflow-x: auto;
  text-align: center;
}
.mermaid-diagram :deep(svg) {
  max-width: 100%;
  height: auto;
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
