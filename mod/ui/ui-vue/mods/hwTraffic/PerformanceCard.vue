<!-- "Traffic" pause menu tab, Performance: how much traffic your PC draws. Saved at once. -->
<template>
  <BngCard class="hw-card">
    <BngCardHeading type="ribbon">Performance</BngCardHeading>
    <div class="hw-body" v-if="state">
      <BngCardHeading>Now</BngCardHeading>
      <table class="hw-table">
        <tr><th>Level</th><th>Cars</th><th>Cap</th><th>Range now</th><th>Max</th></tr>
        <tr v-for="l in state.lods" :key="l.name">
          <td>{{ l.name }}</td><td>{{ l.now ?? "-" }}</td><td>{{ l.cap ?? "-" }}</td>
          <td>{{ km(l.range) }}</td><td>{{ km(l.maxRange) }}</td>
        </tr>
      </table>
      <p class="hw-note">Each level fills its cap with the nearest cars first, so its range shrinks in heavy traffic and
        reaches out to the max on quiet roads.</p>

      <BngCardHeading>Detail preset</BngCardHeading>
      <div class="hw-row">
        <BngButton v-for="p in state.presets" :key="p" :label="p + (state.preset === p ? ' (current)' : '')"
          :accent="state.preset === p ? ACCENTS.primary : undefined" @click="set('preset', p)" />
      </div>
      <p class="hw-note">How many LOD 1 and LOD 2 cars are drawn and how far. Low suits a laptop or Steam Deck.</p>

      <BngSwitch :modelValue="!!v.autoEnabled" @update:modelValue="x => set('autoEnabled', x)">
        Trim LOD 1 and LOD 2 automatically when the frame rate drops
      </BngSwitch>
      <label>Keep the frame rate above: {{ fps }} fps</label>
      <BngSlider :min="30" :max="144" :step="1" :modelValue="fps" @update:modelValue="x => (last['autoTargetFrame_ms'] = x)" @change="x => set('autoTargetFrame_ms', 1000 / num(x, 'autoTargetFrame_ms'))" />
      <p class="hw-note">Now {{ nowFps }} fps, LOD 1 and LOD 2 at {{ Math.round((state.autoScale || 1) * 100) }}%.</p>

      <BngCardHeading>LOD Soft Body</BngCardHeading>
      <label>LOD Soft Body (physics) cars around you: {{ v.realSlots }}</label>
      <BngSlider :min="1" :max="10" :step="1" :modelValue="v.realSlots" @update:modelValue="x => (last['realSlots'] = x)" @change="x => set('realSlots', num(x, 'realSlots'))" />
      <label>Cars kept ready for an instant swap: {{ v.standby }}</label>
      <BngSlider :min="0" :max="4" :step="1" :modelValue="v.standby" @update:modelValue="x => (last['standby'] = x)" @change="x => set('standby', num(x, 'standby'))" />
      <label>Game traffic cars on other roads: {{ v.worldMax }}</label>
      <BngSlider :min="0" :max="10" :step="1" :modelValue="v.worldMax" @update:modelValue="x => (last['worldMax'] = x)" @change="x => set('worldMax', num(x, 'worldMax'))" />
      <label>... while you are on a highway: {{ v.worldNearHighway }}</label>
      <BngSlider :min="0" :max="10" :step="1" :modelValue="v.worldNearHighway" @update:modelValue="x => (last['worldNearHighway'] = x)"
        @change="x => set('worldNearHighway', num(x, 'worldNearHighway'))" />
      <p class="hw-note">
        Highway soft bodies and the game's traffic share 10 physics cars. On a highway the highway traffic comes first.
      </p>

      <BngSlider :min="11" :max="40" :step="1" :modelValue="v.poolSize" @update:modelValue="x => (last['poolSize'] = x)"
        @change="x => set('poolSize', num(x, 'poolSize'))" />
      <p class="hw-note">
        LOD Soft Body cars of every kind, a semi included. A bigger pool means a car of the right kind is free more often. Parked
        pool cars cost no physics, only memory. Changes apply at once: missing cars spawn, spare parked ones are deleted.
      </p>

      <BngCardHeading>LOD 1 (moving models)</BngCardHeading>
      <label>Max LOD 1 models: {{ v.puppetCap }}</label>
      <BngSlider :min="10" :max="300" :step="10" :modelValue="v.puppetCap" @update:modelValue="x => (last['puppetCap'] = x)"
        @change="x => set('puppetCap', num(x, 'puppetCap'))" />
      <label>LOD 1 max range: {{ Math.round(v.puppetRange_m || 0) }} m</label>
      <BngSlider :min="150" :max="600" :step="25" :modelValue="v.puppetRange_m" @update:modelValue="x => (last['puppetRange_m'] = x)" @change="x => set('puppetRange_m', num(x, 'puppetRange_m'))" />

      <BngCardHeading>LOD 2 (far cars, lights at night)</BngCardHeading>
      <label>Max LOD 2 cars: {{ v.impostorCap }}</label>
      <BngSlider :min="0" :max="5000" :step="100" :modelValue="v.impostorCap" @update:modelValue="x => (last['impostorCap'] = x)"
        @change="x => set('impostorCap', num(x, 'impostorCap'))" />
      <label>LOD 2 max range by day: {{ ((v.impostorRangeDay_m || 0) / 1000).toFixed(1) }} km</label>
      <BngSlider :min="1000" :max="10000" :step="500" :modelValue="v.impostorRangeDay_m"
        @update:modelValue="x => (last['impostorRangeDay_m'] = x)" @change="x => set('impostorRangeDay_m', num(x, 'impostorRangeDay_m'))" />
      <label>LOD 2 max range at night: {{ ((v.impostorRangeNight_m || 0) / 1000).toFixed(1) }} km</label>
      <BngSlider :min="1000" :max="10000" :step="500" :modelValue="v.impostorRangeNight_m"
        @update:modelValue="x => (last['impostorRangeNight_m'] = x)" @change="x => set('impostorRangeNight_m', num(x, 'impostorRangeNight_m'))" />
      <p class="hw-note">These start from the preset. Changing one makes the preset Custom. With automatic trimming on, the game may
        draw fewer when the frame rate drops.</p>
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
const km = m => ((m || 0) / 1000).toFixed(1) + " km"
const fps = computed(() => Math.round(1000 / (v.value.autoTargetFrame_ms || 16.7)))
const nowFps = computed(() => (state.value && state.value.frameMs > 0 ? Math.round(1000 / state.value.frameMs) : "-"))
</script>

<style scoped lang="scss">
.hw-card { width: 100%; }
.hw-body { padding: 1em; display: flex; flex-direction: column; gap: 0.5em; }
.hw-row { display: flex; gap: 0.5em; flex-wrap: wrap; }
.hw-note { opacity: 0.7; font-size: 0.9em; }
.hw-table { border-collapse: collapse; }
.hw-table th, .hw-table td { text-align: left; padding: 0.15em 1em 0.15em 0; }
</style>
