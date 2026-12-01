// Shared state for the "Traffic" pause menu cards: polls hwTraffic_main.uiState() once a second while a card is
// shown, and sends changes with hwTraffic_main.uiSet(key, value) (mod/lua/ge/extensions/hwTraffic/main.lua).
// The game's typed Lua bridge only knows its own functions, so this uses runRaw (as the game's own Options page does).
import { ref, onMounted, onUnmounted } from "vue"
import { runRaw, serialize } from "@/bridge/libs/Lua.js"

const MAIN = "extensions.hwTraffic_main"

function clean(s) {
  if (!s || typeof s !== "object") return null
  const list = x => (Array.isArray(x) ? x : x && typeof x === "object" ? Object.values(x) : [])
  s.pool = s.pool || {}
  s.pool.kinds = list(s.pool.kinds)
  s.pool.missing = list(s.pool.missing)
  s.pool.base = list(s.pool.base)
  s.presets = list(s.presets)
  s.values = s.values || {}
  s.match = s.match || {}
  s.cars = s.cars || {}
  return s
}

export function useTraffic() {
  const state = ref(null)
  const loaded = ref(false)
  let timer = null

  async function refresh() {
    const s = await runRaw(`${MAIN} and ${MAIN}.uiState()`)
    state.value = clean(s)
    loaded.value = true
  }

  async function set(key, value) {
    const s = await runRaw(`${MAIN} and ${MAIN}.uiSet(${serialize(key)}, ${serialize(value)})`)
    const c = clean(s)
    if (c) state.value = c
  }

  onMounted(() => {
    refresh()
    timer = setInterval(refresh, 1000)
  })
  onUnmounted(() => {
    if (timer) clearInterval(timer)
    timer = null
  })

  return { state, loaded, refresh, set }
}

export const KIND_LABEL = {
  sedan: "Sedan", sedan_full: "Full-size sedan", sedan_hatch: "Hatchback", sedan_wagon: "Estate",
  suv: "SUV", suv_cross: "Crossover", pickup: "Pickup", pickup_crew: "Crew-cab pickup",
  van: "Van", van_mini: "Minivan", truck: "Semi + trailer",
}
