<!-- "Traffic" pause menu tab, Performance: how much traffic your PC draws. Saved at once. -->
<template>
  <BngCard class="hw-card">
    <BngCardHeading type="ribbon">Performance</BngCardHeading>
    <div class="hw-body" v-if="state">
      <BngCardHeading>Detail preset</BngCardHeading>
      <div class="hw-row">
        <BngButton v-for="p in state.presets" :key="p" :label="p + (state.preset === p ? ' (current)' : '')"
          :accent="state.preset === p ? ACCENTS.primary : undefined" @click="set('preset', p)" />
      </div>
      <p class="hw-note">How many distant cars are drawn and how far. Low suits a laptop or Steam Deck.</p>

      <BngSwitch :modelValue="!!v.autoEnabled" @update:modelValue="x => set('autoEnabled', x)">
        Cut distant cars automatically when the frame rate drops
      </BngSwitch>
      <label>Keep the frame rate above: {{ fps }} fps</label>
      <BngSlider :min="30" :max="144" :step="1" :modelValue="fps" @update:modelValue="x => (last['autoTargetFrame_ms'] = x)" @change="x => set('autoTargetFrame_ms', 1000 / num(x, 'autoTargetFrame_ms'))" />
      <p class="hw-note">Now {{ nowFps }} fps, distant cars at {{ Math.round((state.autoScale || 1) * 100) }}%.</p>

      <BngCardHeading>Real cars</BngCardHeading>
      <label>Real (physics) cars around you: {{ v.realSlots }}</label>
      <BngSlider :min="1" :max="10" :step="1" :modelValue="v.realSlots" @update:modelValue="x => (last['realSlots'] = x)" @change="x => set('realSlots', num(x, 'realSlots'))" />
      <label>Cars kept ready for an instant swap: {{ v.standby }}</label>
      <BngSlider :min="0" :max="4" :step="1" :modelValue="v.standby" @update:modelValue="x => (last['standby'] = x)" @change="x => set('standby', num(x, 'standby'))" />
      <label>Pool size: {{ Math.round((v.poolScale || 1) * 100) }}% ({{ poolCount }} vehicles)</label>
      <BngSlider :min="0.5" :max="1.5" :step="0.1" :modelValue="v.poolScale" @update:modelValue="x => (last['poolScale'] = x)" @change="x => set('poolScale', num(x, 'poolScale'))" />
      <p class="hw-note">
        Parked pool cars cost no physics, only memory. A new pool size applies after Respawn pool on the Traffic page.
      </p>

      <BngCardHeading>Distant cars</BngCardHeading>
      <label>Distance shown as moving models: {{ Math.round(v.puppetRange_m || 0) }} m</label>
      <BngSlider :min="150" :max="600" :step="25" :modelValue="v.puppetRange_m" @update:modelValue="x => (last['puppetRange_m'] = x)" @change="x => set('puppetRange_m', num(x, 'puppetRange_m'))" />
    </div>
  </BngCard>
</template>

<script setup>
import { computed } from "vue"
import { ACCENTS, BngButton, BngCard, BngCardHeading, BngSlider, BngSwitch } from "@/common/components/base"
import { useTraffic } from "./useTraffic.js"

const { state, set } = useTraffic()
// the slider's change event may not carry the value: keep the last one it reported
const last = {}
const num = (x, k) => (typeof x === "number" ? x : last[k])
const v = computed(() => (state.value && state.value.values) || {})
const fps = computed(() => Math.round(1000 / (v.value.autoTargetFrame_ms || 16.7)))
const nowFps = computed(() => (state.value && state.value.frameMs > 0 ? Math.round(1000 / state.value.frameMs) : "-"))
const poolCount = computed(() => ((state.value && state.value.pool.base) || []).reduce((a, n) => a + Math.max(1, Math.round(n * (v.value.poolScale || 1))), 0))
</script>

<style scoped lang="scss">
.hw-card { width: 100%; }
.hw-body { padding: 1em; display: flex; flex-direction: column; gap: 0.5em; }
.hw-row { display: flex; gap: 0.5em; flex-wrap: wrap; }
.hw-note { opacity: 0.7; font-size: 0.9em; }
</style>
