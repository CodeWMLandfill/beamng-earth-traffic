<!-- "Traffic" pause menu tab, first button: the mod's master switch and our pool of real vehicles. -->
<template>
  <BngCard class="hw-card">
    <BngCardHeading type="ribbon">Traffic</BngCardHeading>
    <div class="hw-body" v-if="state">
      <BngSwitch :modelValue="state.enabled" @update:modelValue="v => set('enabled', v)">
        Realistic highway traffic {{ state.enabled ? "on" : "off" }}
      </BngSwitch>
      <p class="hw-note">
        Turning it on spawns the traffic pool when you reach a highway. Turning it off deletes the pool and gives the
        game's own traffic back.
      </p>
      <template v-if="state.enabled">
        <BngCardHeading>Status</BngCardHeading>
        <p>{{ state.status }}</p>
        <p v-if="state.onCorridor">Around you: {{ state.cars.real || 0 }} LOD Soft Body, {{ state.cars.puppets || 0 }} LOD 1</p>
        <p class="hw-note">LOD Soft Body: physics cars. LOD 1: moving models. LOD 2: far cars and lights. LOD 3: simulated, not drawn.</p>
        <BngCardHeading>Other roads</BngCardHeading>
        <BngSwitch :modelValue="!!state.values.worldTraffic" @update:modelValue="v => set('worldTraffic', v)">
          Game traffic off the highways {{ state.values.worldTraffic ? "on" : "off" }}
        </BngSwitch>
        <p class="hw-note">
          The game's own traffic drives every road that is not a highway. Its cars that reach a highway are moved
          elsewhere when you can't see them.
        </p>
        <p v-if="worldLine">{{ worldLine }}</p>
        <BngCardHeading>Traffic pool</BngCardHeading>
        <p>{{ poolLine }}</p>
        <table class="hw-table" v-if="state.pool.kinds.length">
          <tr><th>Kind</th><th>In pool</th><th>Free</th></tr>
          <tr v-for="k in state.pool.kinds" :key="k.name">
            <td>{{ label(k.name) }}</td><td>{{ k.total }}</td><td>{{ k.free }}</td>
          </tr>
        </table>
        <p class="hw-warn" v-for="m in state.pool.missing" :key="m">{{ m }}</p>
        <BngButton label="Respawn pool" @click="set('respawnPool', true)" />
      </template>
      <p class="hw-note">Version {{ state.version }}</p>
    </div>
    <div class="hw-body" v-else-if="loaded">
      <p>The traffic mod is not loaded.</p>
    </div>
  </BngCard>
</template>

<script setup>
import { computed } from "vue"
import { BngButton, BngCard, BngCardHeading, BngSwitch } from "@/common/components/base"
import { useTraffic, KIND_LABEL } from "./useTraffic.js"

const { state, loaded, set } = useTraffic()
const label = n => KIND_LABEL[n] || n
const worldLine = computed(() => {
  const w = state.value && state.value.world
  if (!w || !state.value.values.worldTraffic) return ""
  if (w.state === "failed") return `Could not start the game traffic${w.err ? `: ${w.err}` : ""}.`
  if (w.state === "starting") return "Starting the game traffic..."
  if (w.state !== "on") return "Starts once you are in a level."
  return `${w.active} of ${w.total} game traffic cars active` + (w.target != null ? ` (share ${w.target})` : "") + "."
})
const poolLine = computed(() => {
  const p = state.value && state.value.pool
  if (!p) return ""
  if (p.state === "spawning") return `Spawning: ${p.spawned} so far...`
  if (p.state === "idle") return "Spawns when you are on a highway."
  if (p.state === "released") return "Deleted. Press Respawn pool to bring it back."
  return `${p.total} vehicles ready${p.failed ? `, ${p.failed} failed to spawn` : ""}.`
})
</script>

<style scoped lang="scss">
.hw-card { width: 100%; }
.hw-body { padding: 1em; display: flex; flex-direction: column; gap: 0.5em; }
.hw-note { opacity: 0.7; font-size: 0.9em; }
.hw-warn { color: #ffb84d; font-size: 0.9em; }
.hw-table { border-collapse: collapse; }
.hw-table th, .hw-table td { text-align: left; padding: 0.15em 1em 0.15em 0; }
</style>
