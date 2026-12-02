-- hwTrafficDev: the dev-only test harness (tools/harness). Never shipped in the player zip.
-- 'manual' keeps hwTrafficDev_harness loaded across level changes; the mod manager loads it after the modScripts.
setExtensionUnloadMode('hwTrafficDev_harness', 'manual')
