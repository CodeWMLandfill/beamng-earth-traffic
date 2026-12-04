<!-- "Traffic" pause menu tab, Debug: the debug window, overlays, car matching switches and swap statistics. -->
<template>
  <BngCard class="hw-card">
    <BngCardHeading type="ribbon">Debug</BngCardHeading>
    <div class="hw-body" v-if="state">
      <BngSwitch :modelValue="!!v.debugMode" @update:modelValue="x => set('debugMode', x)">Debug mode (costs frame time; off: no cost at all)</BngSwitch>
      <template v-if="v.debugMode">
        <BngSwitch :modelValue="!!v.showUI" @update:modelValue="x => set('showUI', x)">Debug window (all tabs and tunables)</BngSwitch>
        <BngSwitch :modelValue="!!v.showMap" @update:modelValue="x => set('showMap', x)">Traffic map window (everything simulated round you)</BngSwitch>
        <BngSwitch :modelValue="!!v.showOverlays" @update:modelValue="x => set('showOverlays', x)">World overlays (LODs, swaps)</BngSwitch>
      </template>

      <BngCardHeading>Car matching</BngCardHeading>
      <BngSwitch :modelValue="!!v.matchCars" @update:modelValue="x => set('matchCars', x)">
        LOD Soft Body uses the same kind of car as the LOD 1 model (off: any free car)
      </BngSwitch>
      <label>How strict: {{ strictLabel }} ({{ (v.matchMaxCost || 0).toFixed(1) }})</label>
      <BngSlider :min="1" :max="8" :step="0.5" :modelValue="v.matchMaxCost" @update:modelValue="x => (last['matchMaxCost'] = x)" @change="x => set('matchMaxCost', num(x, 'matchMaxCost'))" />
      <BngSwitch :modelValue="!!v.ownPool" @update:modelValue="x => set('ownPool', x)">
        Spawn our own pool (every kind, semis included)
      </BngSwitch>
      <BngSwitch :modelValue="!!v.autoTakeover" @update:modelValue="x => set('autoTakeover', x)">
        Also use the game's own traffic cars
      </BngSwitch>

      <BngCardHeading>Swaps so far</BngCardHeading>
      <table class="hw-table">
        <tr><td>Swaps</td><td>{{ m.matched || 0 }}</td></tr>
        <tr><td>Same kind of car</td><td>{{ samePct }}</td></tr>
        <tr><td>Waited for a matching car</td><td>{{ m.noMatch || 0 }}</td></tr>
        <tr><td>Closest free car used (car about to touch you)</td><td>{{ m.forcedMismatch || 0 }}</td></tr>
        <tr><td>Average match cost</td><td>{{ (m.avgCost || 0).toFixed(2) }}</td></tr>
        <tr><td>Last trailer hitch</td><td>{{ m.couple || "-" }}</td></tr>
      </table>
      <p class="hw-warn" v-if="state.pauseTab">Pause tab: {{ state.pauseTab }}</p>
      <p class="hw-note">Logs: settings/hwTraffic/logs in your BeamNG user folder.</p>
    </div>
  </BngCard>
</template>

<script setup>
import { computed } from "vue"
import { BngCard, BngCardHeading, BngSlider, BngSwitch } from "@/common/components/base"
import { useTraffic } from "./useTraffic.js"

const { state, set } = useTraffic()
// the slider's change event may not carry the value: keep the last one it reported
const last = {}
const num = (x, k) => (typeof x === "number" ? x : last[k])
const v = computed(() => (state.value && state.value.values) || {})
const m = computed(() => (state.value && state.value.match) || {})
const samePct = computed(() => (m.value.matched ? Math.round((100 * m.value.sameBody) / m.value.matched) + "%" : "-"))
const strictLabel = computed(() => {
  const c = v.value.matchMaxCost || 4
  return c <= 1.5 ? "same model look only" : c <= 3.5 ? "same kind" : c <= 5 ? "similar size" : "loose"
})
</script>

<style scoped lang="scss">
.hw-card { width: 100%; }
.hw-body { padding: 1em; display: flex; flex-direction: column; gap: 0.5em; }
.hw-note { opacity: 0.7; font-size: 0.9em; }
.hw-warn { color: #ffb84d; font-size: 0.9em; }
.hw-table td { padding: 0.15em 1em 0.15em 0; }
</style>
