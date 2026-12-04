<script setup lang="ts">
import { computed } from 'vue'

type StepInput = string | { label: string; tone?: string }
type Step = { label: string; tone: string }

const props = withDefaults(
  defineProps<{ title?: string; steps: StepInput[]; perRow?: number }>(),
  { perRow: 3 }
)

const parsed = computed<Step[]>(() =>
  props.steps.map((step) => {
    if (typeof step !== 'string') return { label: step.label, tone: step.tone ?? 'backend' }
    const [label, tone = 'backend'] = step.split('|')
    return { label, tone }
  })
)

const rows = computed<Step[][]>(() => {
  const n = Math.max(1, props.perRow)
  const out: Step[][] = []
  for (let i = 0; i < parsed.value.length; i += n) out.push(parsed.value.slice(i, i + n))
  return out
})

const maxCols = computed(() => Math.max(...rows.value.map((row) => row.length), 1))
const figureStyle = computed(() => ({
  '--step-card-w': `calc((100% - ${(maxCols.value - 1) * 18}px) / ${maxCols.value})`
}))

const GAP = 18
function connectorStyle(ri: number) {
  const side = (ri - 1) % 2 === 0 ? 'right' : 'left'
  const x = side === 'right' ? 'calc(100% - var(--step-card-w) / 2)' : 'calc(var(--step-card-w) / 2)'
  return { '--side-x': x }
}
</script>

<template>
  <figure class="step-flow" :style="figureStyle">
    <div v-for="(row, ri) in rows" :key="ri" class="step-block">
      <div v-if="ri > 0" class="step-u" :style="connectorStyle(ri)" aria-hidden="true">
        <span class="u-line u-link"></span>
      </div>
      <div class="step-row" :class="{ 'is-reverse': ri % 2 === 1 }">
        <template v-for="(step, ci) in row" :key="ci">
          <div class="step-card" :class="`tone-${step.tone}`" v-html="step.label"></div>
          <div v-if="ci < row.length - 1" class="step-arrow" aria-hidden="true"></div>
        </template>
      </div>
    </div>
    <figcaption v-if="title" class="step-caption">{{ title }}</figcaption>
  </figure>
</template>

<style scoped>
.step-flow {
  margin: 28px auto;
  max-width: 100%;
}
.step-block {
  position: relative;
}
.step-row.is-reverse {
  flex-direction: row-reverse;
}
.step-row {
  display: flex;
  align-items: stretch;
  justify-content: flex-start;
  gap: 0;
}
.step-card {
  flex: 0 0 var(--step-card-w);
  min-width: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  min-height: 58px;
  padding: 9px 8px;
  border: 1.5px solid color-mix(in srgb, var(--tone) 55%, transparent);
  border-radius: 8px;
  background: color-mix(in srgb, var(--tone) 10%, var(--vp-c-bg));
  color: var(--vp-c-text-1);
  font-size: 13px;
  line-height: 1.45;
  text-align: center;
  overflow-wrap: anywhere;
}
.step-arrow {
  position: relative;
  flex: 0 0 18px;
  align-self: center;
  height: 1.5px;
  background: var(--vp-c-text-3);
}
.step-arrow::after {
  content: '';
  position: absolute;
  right: -1px;
  top: 50%;
  transform: translateY(-50%);
  border: 4px solid transparent;
  border-left-color: var(--vp-c-text-3);
}
.step-row.is-reverse .step-arrow::after {
  right: auto;
  left: -1px;
  border-left-color: transparent;
  border-right-color: var(--vp-c-text-3);
}
.step-u {
  position: relative;
  height: 34px;
}
.u-line {
  position: absolute;
  pointer-events: none;
}
.u-link {
  top: 0;
  bottom: 0;
  left: var(--side-x);
  border-left: 2px solid var(--vp-c-text-3);
}
.u-link::after {
  content: '';
  position: absolute;
  left: -5px;
  bottom: -1px;
  border: 5px solid transparent;
  border-top-color: var(--vp-c-text-3);
}
.step-caption {
  margin-top: 10px;
  color: var(--vp-c-text-3);
  font-size: 13px;
  text-align: center;
}
.tone-frontend { --tone: #22d3ee; }
.tone-backend { --tone: #22c55e; }
.tone-database { --tone: #a78bfa; }
.tone-cloud { --tone: #f59e0b; }
.tone-security { --tone: #fb7185; }
.tone-messagebus { --tone: #60a5fa; }
.tone-external { --tone: #94a3b8; }
</style>
