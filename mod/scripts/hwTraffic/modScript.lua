-- hwTraffic: executed by the game's mod manager once the mod is mounted. 'manual' keeps hwTraffic_main loaded
-- across level changes; the mod manager loads every 'manual' extension right after the modScripts.
setExtensionUnloadMode('hwTraffic_main', 'manual')
