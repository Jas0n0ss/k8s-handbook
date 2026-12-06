<script setup lang="ts">
import { computed } from 'vue'
import { useData } from 'vitepress'

// 文章 frontmatter 中的层级、难度、时长、前置条件，显示为标题上方的一行标签
// verified：实验最近一次实机跑通的记录，例如 "2026-12 · v1.37.3 · kind"；写 false 表示还没有实机验证
const { frontmatter } = useData()
const verified = computed(() => {
  const v = frontmatter.value.verified
  if (v === undefined || v === null || v === '') return null
  return v === false ? { ok: false, text: '未实机验证' } : { ok: true, text: String(v) }
})
const fields = computed(() =>
  [
    ['层级', frontmatter.value.level],
    ['难度', frontmatter.value.difficulty],
    ['预计', frontmatter.value.duration],
    ['周期', frontmatter.value.period],
    ['前置', frontmatter.value.prereq],
  ].filter(([, v]) => v),
)
</script>

<template>
  <div v-if="fields.length || verified" class="article-meta">
    <span v-for="[k, v] in fields" :key="k" class="meta-item">
      <span class="meta-key">{{ k }}</span>
      <span class="meta-val">{{ v }}</span>
    </span>
    <span v-if="verified" class="meta-item" :class="verified.ok ? 'is-verified' : 'is-unverified'">
      <span class="meta-key">验证</span>
      <span class="meta-val">{{ verified.text }}</span>
    </span>
  </div>
</template>

<style scoped>
.article-meta {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-bottom: 20px;
}
.meta-item {
  display: inline-flex;
  border: 1px solid var(--vp-c-divider);
  border-radius: 999px;
  overflow: hidden;
  font-size: 12px;
  line-height: 22px;
}
.meta-key {
  padding: 0 8px;
  background: var(--vp-c-brand-soft);
  color: var(--vp-c-brand-1);
  font-weight: 600;
}
.meta-val {
  padding: 0 10px;
  color: var(--vp-c-text-2);
}
.is-verified .meta-key {
  background: var(--vp-c-green-soft);
  color: var(--vp-c-green-1);
}
.is-unverified .meta-key {
  background: var(--vp-c-yellow-soft);
  color: var(--vp-c-yellow-1);
}
</style>
