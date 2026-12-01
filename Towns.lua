local _, ns = ...

-- Faction towns with guards, by zone (AreaTable ID): { name, faction that owns it, x, y, radius }.
-- A customer standing within `radius` map units of a town is hard to reach for the other
-- faction, so the planner doesn't recommend that writ to them. Coordinates are the town centre
-- on the zone map (0-100); radius roughly covers the guarded area.
--
-- Hand-maintained. None of the customers known today stands inside one of these; the list
-- is here so customers added later (or learned in game) are checked too.
ns.TOWNS = {
    [3] = { { "Kargath", "Horde", 3.5, 47.5, 5 } },
    [4] = { { "Nethergarde Keep", "Alliance", 63.5, 17.5, 5 } },
    [8] = { { "Stonard", "Horde", 46.5, 54.5, 6 } },
    [10] = { { "Darkshire", "Alliance", 75.0, 47.0, 6 } },
    [11] = { { "Menethil Harbor", "Alliance", 10.0, 59.5, 7 } },
    [15] = {
        { "Theramore Isle", "Alliance", 67.0, 48.0, 8 },
        { "Brackenwall Village", "Horde", 36.0, 31.0, 5 },
    },
    [16] = {
        { "Talrendis Point", "Alliance", 12.0, 77.5, 4 },
        { "Valormok", "Horde", 22.0, 51.0, 4 },
    },
    [28] = { { "Chillwind Camp", "Alliance", 43.0, 84.5, 4 } },
    [33] = {
        { "Grom'gol Base Camp", "Horde", 32.5, 29.0, 5 },
        { "Rebel Camp", "Alliance", 38.0, 4.0, 4 },
    },
    [45] = {
        { "Refuge Pointe", "Alliance", 46.0, 46.0, 4 },
        { "Hammerfall", "Horde", 73.5, 33.0, 5 },
    },
    [46] = {
        { "Morgan's Vigil", "Alliance", 84.5, 68.5, 5 },
        { "Flame Crest", "Horde", 65.5, 24.0, 4 },
    },
    [47] = {
        { "Aerie Peak", "Alliance", 13.5, 45.5, 6 },
        { "Revantusk Village", "Horde", 78.0, 80.0, 5 },
    },
    [267] = {
        { "Southshore", "Alliance", 51.0, 57.5, 6 },
        { "Tarren Mill", "Horde", 62.0, 20.0, 5 },
    },
    [331] = {
        { "Astranaar", "Alliance", 36.5, 50.0, 5 },
        { "Forest Song", "Alliance", 86.0, 44.0, 4 },
        { "Splintertree Post", "Horde", 73.0, 61.0, 4 },
        { "Zoram'gar Outpost", "Horde", 12.0, 34.0, 4 },
    },
    [357] = {
        { "Feathermoon Stronghold", "Alliance", 30.5, 45.0, 5 },
        { "Camp Mojache", "Horde", 75.0, 44.0, 5 },
    },
    [361] = {
        { "Talonbranch Glade", "Alliance", 62.5, 25.0, 4 },
        { "Bloodvenom Post", "Horde", 34.5, 53.0, 4 },
    },
    [400] = { { "Freewind Post", "Horde", 46.0, 50.5, 5 } },
    [405] = {
        { "Nijel's Point", "Alliance", 66.0, 8.0, 6 },
        { "Shadowprey Village", "Horde", 24.0, 70.0, 6 },
    },
    [406] = {
        { "Stonetalon Peak", "Alliance", 37.0, 8.5, 5 },
        { "Sun Rock Retreat", "Horde", 47.0, 61.0, 5 },
    },
}
