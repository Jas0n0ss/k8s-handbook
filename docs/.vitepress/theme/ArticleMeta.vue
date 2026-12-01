<script setup lang="ts">
import { computed } from 'vue'
import { useData } from 'vitepress'

// 文章 frontmatter 中的层级、难度、时长、前置条件，显示为标题上方的一行标签
const { frontmatter } = useData()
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
  <div v-if="fields.length" class="article-meta">
    <span v-for="[k, v] in fields" :key="k" class="meta-item">
      <span class="meta-key">{{ k }}</span>
      <span class="meta-val">{{ v }}</span>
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
</style>
