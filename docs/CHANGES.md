# Changes

## 0.2.0 (fixes from the first in-game test, 2026-12-01)

Reported: puppets in the sky; unused game AI cars coming back with their own logic; cars weaving instead of keeping
their lane; real cars crashing into each other; the player crashing into puppets.

**Which cars are real (tiers.lua)**
- Safety bubble round the player: any model car in your lane or the next one, within 35 m ahead / 20 m behind
  (plus 2.5 s of closing speed), must be real. These go first, skip the "wait until hidden" rule, can take the slot
  of any real car outside the bubble at once, and up to 3 can swap in one frame.
- Earlier promotion: 7 s ahead when slots are free (was 5), 4 s when busy (was 3); forced swap at 2 s (was 1).
- Demotion only outside the bubble, at reach time over 9 s (was 6), and only when the car is out of view or more
  than 30 m away. A car right next to you no longer turns into a puppet.

**No crashes at the swap (real.lua, micro.lua)**
- A swap-in needs clear space: 2 m ahead and behind and 0.6 m beside, against you and every real car. If the spot
  is taken the swap waits.
- The swapped-in car lands on its lane centre heading along the road (a car caught mid lane change landed
  diagonally between lanes).
- A model car can no longer sit inside a real car or you: it is pushed out along its lane.

**Puppets in the sky (new ground.lua)**
- Road height comes from a profile built outward from your own wheels, every 10 m, with short rays that start only
  2.5 m above the expected road. v1 cast rays from high up and landed puppets on overpasses and sign gantries.
- Swapped-in real cars use the same height. The elevation calibration now uses the road under your car only.
- Standby real cars wait 2 km to the side and 600 m up (were 400 m straight above you, visible in the sky).

**Unused game AI cars (real.lua)**
- Taken out of the game's vehicle pool as well as its traffic list, and their AI is switched off.
- A watchdog checks every second: a parked car that the game switched on or moved is parked again, and traffic
  cars the game spawns later are taken over too.

**Weaving (micro.lua, real.lua)**
- Model cars: no change straight back to the lane just left within 30 s, and a 7 to 13 s pause after each change.
- Lane positions no longer jump half a lane where the OSM lane count changes (blended over 120 m).
- A real car on a lane line no longer flips lanes every frame in the model (hysteresis).
- AI routes: waypoints every 150 m on the carriageway centreline, and only nodes on our carriageway (v1 sometimes
  picked a ramp node and the AI crossed lanes to reach it). Routes are re-planned less often.

**Debug window**: the Tiers tab shows the bubble (cars in it, bubble swaps, waits, blocked swaps), re-parked cars,
late takeovers, rejected route nodes and the road height profile.

**Retest**: see "Retest after 0.2" in docs/TESTING.md.
