# Drive 2 fixes, round 2 (2026-12-04)

In-game results of f68587e (0.9.3-test+drive2), compared with 0.9.3:

| check | 0.9.3 | f68587e |
| --- | --- | --- |
| contact-i405: model cars the player drove into | 8 | 3 |
| contact-noon: model cars the player drove into | 2 | 5 |
| lanes-i405: drawn car to game lane centre, p50 / p95 | 0.35 / 1.79 m | 0.00 / 0.24 m |

Every model car driven into was in the bubble, reach 0, same or next lane, with all 5 slots full. The events show
soft bodies given up at reach 0.5-0.9 s (margin 0.5 s over a must car at 0.0-0.4 s), which were then driven into as
models a moment later, and residents of 0.07 s given up again (churn). Others failed to bind: "blocked by player" (the
model was already inside him) or "blocked by real N" (a soft body pushed into the model's spot).

## A. Contact

A1. `tiers.worldReach` becomes a box test: the time until the padded boxes of the player and the car meet, in the
player's frame (along / across his heading), the car's box widened by its yaw to him, the relative velocity per axis
(slab test: entry = max of the per-axis entries, contact only if entry <= exit). Across, the player can steer toward
the car at `steerMargin_ms` (1.5 m/s) on top of the relative velocity. Touching (inside both padded extents) = 0.
A car one lane over that he is not steering into is no longer "touching" (0.9.3+drive2: a 5.6 m circle), a car he
will pass metres to the side is never reached. (contrarian 2 #2)
Used for: soft-body priority (rk), the must car (ck), the guard's reach for a closing car, the gap override.

A2. The step-2 "road graph gap" demotion gets the same override as the promotion (a bubble car the player reaches
within gapOverride_s is not demoted for a gap): no promote / demote loop. (contrarian 2 #1)

A3. The cooling bypass (retry at once) only for a must car with box reach <= `forceRetry_s` (1.0 s), not lane reach
< 3 s. A soft body younger than minResidency_s is given up for a must car only if rk >= ck + 2 x evictMargin_s.
(contrarian 2 #3)

A4. Last resort, when the cap and the priorities leave no slot: a must car with no free slot, no soft body to give
up, and box reach under `giveWay_s` (0.4 s) or already overlapping the player, is hidden (model object hidden at
once, which also removes its collision) and stays hidden until it gets a slot or the player is clear of it (box
reach huge and more than 15 m away), then fades back in. It is never drawn inside the player. Counted
(`tiers.stats.gaveWay`) and logged ('giveWay' event). A hidden car is not a phase car in the probe.
Rationale: the owner's rules are "never touch a model" and "never exceed the cap"; when more cars than the cap are
within half a second of the player (a ram into a jam), one of the two has to give, and the cap was ruled fixed.

A5. `real.blockedAt`: the player as an oriented box from his real heading and size (OOBB), separating-axis test
with the forced gaps, instead of a road-aligned 2.0 m-wide box. (contrarian 2 #4)

A6. Forced semi bind: the trailer box is tested too. (contrarian 2 #11)

A7. worldReach cached per car per frame. (contrarian 2 #9)

## B. Lanes (I-405 passes; robustness)

B1. Continuity: a new sample whose `a` differs from a known neighbour's by more than `JUMP_M` (1.0 m) takes the
candidate (edge / alignment) nearest the neighbour; a re-measure keeps the sample's alignment unless the old one is
gone. (contrarian 2 #5)

B2. Stream reload: each new grid sample is set from the old map at the projected old s (a + the shift between the
lines), not only samples that land within 2 m of the old grid. (contrarian 2 #7)

B3. A gap bounded by known samples on both sides is interpolated linearly; hold / fade only toward an open side.
(contrarian 2 #8)

## C. Jitter

C1. Heading of a drawn model car from the finite difference of two mapped, interpolated positions (s +/- 1 m), not
the 5 Hz lateral rate. (contrarian 2 #6)

C2. The ground height refresh (zr) eases toward its target every frame instead of a blend step every 20 frames.
(contrarian 2 #10)

## Tests first (each fails on f68587e where the bug is real)

- test_priority: beside-in-the-next-lane soft body is evictable (A1); a car passing 5 m to the side has reach huge
  (A1); gap demotion override (A2); young soft body kept within 2 x margin (A3); give-way hides the must car with no
  slot and shows it again when clear (A4).
- test_real (blockedAt): a yawed player blocks a forced stand-in his road-aligned box would allow (A5).
- test_lanefix: alignment does not flip on a re-measure; a neighbour-consistent candidate is taken (B1); reload keeps
  every sample (B2); a gap between two known samples is interpolated (B3).
- test_micro: heading during a lane change has no step at the 5 Hz step boundary (C1).
- test_ground: zr changes by less than x per frame (C2).

## Changes after the contrarian pass on this plan

- Soft bodies are ranked by the box reach alone (the lane reach is 0 for every car beside him in the next lane, so a
  `min` with it kept them all unevictable). The lane reach and the bubble still decide who wants a slot first.
- "Must" (may take any soft body's slot) is now: box reach under `mustReach_s` (1.5 s) or overlapping him. A bubble car
  further out still ranks first for a free slot but does not evict. In a jam the bubble held 6-10 cars against 5 slots.
- Box reach: along, a player at a standstill can pull away (`t = sqrt(2 d / a)`, a = 3 m/s^2); across, the pad is
  0.3 m (a 1.0 m pad made the next lane "inside"); the car's own lateral rate (lane change) is included.
- Model cars have no collision (TSStatic, collisionType None): "touching" one is driving through its mesh. A4 (give
  way) is therefore a visible hide: the car is hidden at once (no ghost fade inside him), skipped by the drawing code
  while flagged, shown again (faded in) once he is clear of it (not overlapping, box reach over 1 s), and every give-way
  is counted and reported as its own number in the contact runs, not hidden in the pass count.
- worldReach cache keyed on car, frame and carriageway. The oriented-box and trailer tests only for forced binds.
