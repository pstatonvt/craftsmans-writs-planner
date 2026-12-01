local ADDON_NAME, ns = ...
local ADDON_TITLE = "Craftsman's Writs Planner"

-- Craftsman's Writs Planner: hover or click a Craftsman's Writ and see which other writs deliver
-- to customers on the same continent, so you can buy a batch and hand them all in on one trip.
--
-- How writs work: buy a writ, buy or craft the item it asks for, and deliver both to the
-- customer marked on your map. Data.lua (generated from QuestieDB by tools/gen_data.py) knows
-- each writ's item and customer; what Questie doesn't know (how many items, some customers) is
-- learned from your quest log when you read a writ, and kept account-wide.
--
-- Client notes (Forever, 12.x engine): the auction house is the modern C_AuctionHouse one.
-- Nothing here needs combat; every client read goes through pcall and secret-value checks.

-------------------------------------------------------------------------------
-- Style
-------------------------------------------------------------------------------
local FONT = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
local MEDIA = "Interface\\AddOns\\" .. ADDON_NAME .. "\\media\\"
local WRIT_ICON = "Interface\\Icons\\INV_Scroll_03"
local WRIT_PREFIX = "Craftsman's Writ: "
local WRIT_SEARCH = "Craftsman's Writ"

local ACCENT = { 1.00, 0.49, 0.04 }
local DANGER = { 0.85, 0.25, 0.25 }
local GOOD = { 0.32, 0.86, 0.42 }
local PANEL_BG = { 0.06, 0.06, 0.07, 0.97 }
local PANEL_BORDER = { 0, 0, 0, 1 }
local HEADER_BG = { 0.10, 0.10, 0.12, 1 }
local WIDGET_BG = { 0.13, 0.13, 0.15, 1 }
local WIDGET_BORDER = { 0.30, 0.30, 0.32, 1 }
local ROW_BG = { 0.09, 0.09, 0.10, 1 }
local ROW_PLANNED = { 0.16, 0.11, 0.06, 1 }
local TEXT_MAIN = { 0.92, 0.92, 0.92 }
local TEXT_DIM = { 0.58, 0.58, 0.62 }

local C_ACCENT, C_DIM, C_GOOD, C_WARN, C_BAD = "|cffff7d0a", "|cff94949e", "|cff52dc6b", "|cffff9933", "|cffdf4040"

-------------------------------------------------------------------------------
-- Saved variables (CraftsmansWritsPlannerDB, account-wide)
-------------------------------------------------------------------------------
local DEFAULTS = {
    tooltip = true,          -- add the planner section to writ tooltips
    showInCombat = false,
    tooltipNearby = 3,       -- writs in the same zone named on the tooltip
    hideHard = true,         -- don't recommend writs whose customer is in an enemy town
    onlyAvailable = true,    -- group list: only writs listed on the AH or in your bags
    listingHours = 6,        -- an AH listing counts as current for this long
    autoOpen = true,         -- open the planner beside the auction house
    countBank = true,
    showMinimap = true,
    minimapAngle = 215,
}
local BOOLEANS = { "tooltip", "showInCombat", "hideHard", "onlyAvailable", "autoOpen", "countBank", "showMinimap" }
local LIMITS = { tooltipNearby = { 0, 8 }, listingHours = { 1, 48 } }
local MAX_CHARS = 60

local db

local function IsNumber(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function SanitizePosition(p)
    if type(p) ~= "table" or type(p[1]) ~= "string" or not IsNumber(p[3]) or not IsNumber(p[4]) then
        return nil
    end
    return { p[1], type(p[2]) == "string" and p[2] or p[1], p[3], p[4] }
end

-- { [writ id] = true } from a saved set; drops anything that isn't a known writ.
local function SanitizeWritSet(t)
    local out = {}
    if type(t) == "table" then
        for id, v in pairs(t) do
            if v == true and type(id) == "number" and ns.WRITS[id] then out[id] = true end
        end
    end
    return out
end

-- What the addon learned from the quest log: how many items each writ wants, and where the
-- customers Questie doesn't know stand.
local function SanitizeLearned(t)
    local out = {}
    if type(t) ~= "table" then return out end
    for id, l in pairs(t) do
        if type(id) == "number" and ns.WRITS[id] and type(l) == "table" then
            local e = {}
            if IsNumber(l.qty) and l.qty >= 1 and l.qty <= 1000 then e.qty = math.floor(l.qty) end
            if IsNumber(l.map) and IsNumber(l.x) and IsNumber(l.y) and type(l.zone) == "string" then
                e.map, e.x, e.y, e.zone = l.map, l.x, l.y, l.zone:sub(1, 80)
                if type(l.cont) == "number" and ns.CONTINENTS[l.cont] then e.cont = l.cont end
            end
            if next(e) then out[id] = e end
        end
    end
    return out
end

-- Auction house listings per realm: [realm][writ id] = { price, quantity, time seen }.
local function SanitizeListings(t)
    local out = {}
    if type(t) ~= "table" then return out end
    for realm, list in pairs(t) do
        if type(realm) == "string" and type(list) == "table" then
            local clean = {}
            for id, l in pairs(list) do
                if type(id) == "number" and ns.WRITS[id] and type(l) == "table" and IsNumber(l[1]) and IsNumber(l[2])
                    and IsNumber(l[3]) then
                    clean[id] = { math.max(0, l[1]), math.max(0, l[2]), l[3] }
                end
            end
            out[realm:sub(1, 60)] = clean
        end
    end
    return out
end

-- Writs each character carries: [name-realm] = { faction, time, { [writ id] = count } }.
local function SanitizeChars(t)
    local out, n = {}, 0
    if type(t) ~= "table" then return out end
    for key, c in pairs(t) do
        if n >= MAX_CHARS then break end
        if type(key) == "string" and type(c) == "table" and IsNumber(c[2]) and type(c[3]) == "table" then
            local writs = {}
            for id, count in pairs(c[3]) do
                if type(id) == "number" and ns.WRITS[id] and IsNumber(count) and count > 0 then
                    writs[id] = math.floor(count)
                end
            end
            if next(writs) then
                out[key:sub(1, 60)] = { type(c[1]) == "string" and c[1] or "?", c[2], writs }
                n = n + 1
            end
        end
    end
    return out
end

local function SanitizeDB(d)
    for _, key in ipairs(BOOLEANS) do
        if type(d[key]) ~= "boolean" then d[key] = DEFAULTS[key] end
    end
    for key, r in pairs(LIMITS) do
        d[key] = IsNumber(d[key]) and math.floor(math.max(r[1], math.min(r[2], d[key])) + 0.5) or DEFAULTS[key]
    end
    d.minimapAngle = IsNumber(d.minimapAngle) and (d.minimapAngle % 360) or DEFAULTS.minimapAngle
    d.windowPosition = SanitizePosition(d.windowPosition)
    d.optionsPosition = SanitizePosition(d.optionsPosition)
    d.plan = SanitizeWritSet(d.plan)
    d.learned = SanitizeLearned(d.learned)
    d.listings = SanitizeListings(d.listings)
    d.chars = SanitizeChars(d.chars)
    if type(d.hinted) ~= "boolean" then d.hinted = nil end
end

local function LoadSaved()
    if type(CraftsmansWritsPlannerDB) ~= "table" then CraftsmansWritsPlannerDB = {} end
    db = CraftsmansWritsPlannerDB
    SanitizeDB(db)
end

-------------------------------------------------------------------------------
-- Chat and errors
-------------------------------------------------------------------------------
local function Print(msg)
    print(C_ACCENT .. ADDON_TITLE .. "|r: " .. msg)
end

local reportedErrors = 0
local function ReportError(err)
    if reportedErrors >= 3 then return end
    reportedErrors = reportedErrors + 1
    Print("error (please report it): " .. tostring(err))
end

local function Safe(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then ReportError(err) end
    return ok
end

-------------------------------------------------------------------------------
-- Reading the client safely
-------------------------------------------------------------------------------
local function IsSecret(v)
    if issecretvalue then
        local ok, s = pcall(issecretvalue, v)
        if ok and s == true then return true end
    end
    if issecrettable then
        local ok, s = pcall(issecrettable, v)
        if ok and s == true then return true end
    end
    return false
end

-- t[key] as a plain value, or nil when t is secret, the read raises, or the value is secret.
local function Field(t, key)
    if type(t) ~= "table" or IsSecret(t) then return nil end
    local ok, v = pcall(function() return t[key] end)
    if not ok or IsSecret(v) then return nil end
    return v
end

local function Call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local res = { pcall(fn, ...) }
    if not res[1] then return nil end
    for i = 2, #res do
        if IsSecret(res[i]) then return nil end
    end
    return unpack(res, 2)
end

local function InCombat()
    return Call(InCombatLockdown) and true or false
end

local function Now()
    local t = Call(time)
    return IsNumber(t) and t or 0
end

local function PlayerFaction()
    local f = Call(UnitFactionGroup, "player")
    return type(f) == "string" and f or nil
end

local function CharKey()
    local name = Call(UnitName, "player")
    local realm = Call(GetRealmName)
    if type(name) ~= "string" then return nil end
    return name .. "-" .. (type(realm) == "string" and realm or "?")
end

local function RealmKey()
    local realm = Call(GetRealmName)
    return type(realm) == "string" and realm ~= "" and realm or "?"
end

local function ItemName(id, fallback)
    local n = Call(C_Item and C_Item.GetItemNameByID, id)
    if type(n) == "string" and n ~= "" then return n end
    n = Call(GetItemInfo, id)
    if type(n) == "string" and n ~= "" then return n end
    return fallback or ("item " .. tostring(id))
end

local function ItemIcon(id)
    local icon = Call((C_Item and C_Item.GetItemIconByID) or GetItemIcon, id)
    return icon or WRIT_ICON
end

local function RequestItem(id)
    Call(C_Item and C_Item.RequestLoadItemDataByID, id)
end

local function Owned(id, withBank)
    if withBank == nil then withBank = db.countBank end
    local fn = C_Item and C_Item.GetItemCount
    local n = Call(fn, id, withBank)
    if IsNumber(n) then return n end
    n = Call(GetItemCount, id, withBank)
    return IsNumber(n) and n or 0
end

local function ShiftDown() return Call(IsShiftKeyDown) and true or false end
local function AltDown() return Call(IsAltKeyDown) and true or false end
local function ControlDown() return Call(IsControlKeyDown) and true or false end

-------------------------------------------------------------------------------
-- Auctionator prices (public API v1; callerID is our addon name)
-------------------------------------------------------------------------------
local function AuctionatorAPI()
    local a = rawget(_G, "Auctionator")
    local api = type(a) == "table" and type(a.API) == "table" and a.API.v1
    if type(api) == "table" and type(api.GetAuctionPriceByItemID) == "function" then return api end
    return nil
end

local function AuctionatorPrice(id)
    local api = AuctionatorAPI()
    if not api then return nil end
    local p = Call(api.GetAuctionPriceByItemID, ADDON_NAME, id)
    return (IsNumber(p) and p > 0) and p or nil
end

local function AuctionatorAge(id)
    local api = AuctionatorAPI()
    if not api then return nil end
    local a = Call(api.GetAuctionAgeByItemID, ADDON_NAME, id)
    return IsNumber(a) and a or nil
end

-------------------------------------------------------------------------------
-- Formatting
-------------------------------------------------------------------------------
local function Money(copper)
    copper = math.floor((copper or 0) + 0.5)
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local parts = {}
    if g > 0 then parts[#parts + 1] = "|cffffd700" .. g .. "g|r" end
    if s > 0 then parts[#parts + 1] = "|cffc7c7cf" .. s .. "s|r" end
    if c > 0 or #parts == 0 then parts[#parts + 1] = "|cffeda55f" .. c .. "c|r" end
    return table.concat(parts, " ")
end

local function Ago(seconds)
    if seconds < 3600 then return math.max(1, math.floor(seconds / 60)) .. " min ago" end
    if seconds < 86400 then return math.floor(seconds / 3600) .. " h ago" end
    return math.floor(seconds / 86400) .. " d ago"
end

local function Coords(x, y)
    return string.format("%.1f, %.1f", x, y)
end

-------------------------------------------------------------------------------
-- Writs: what each one wants and where it goes
-------------------------------------------------------------------------------
local WRIT_IDS = {}
local WRIT_BY_QUEST = {}
for id, w in pairs(ns.WRITS) do
    WRIT_IDS[#WRIT_IDS + 1] = id
    if w[1] then WRIT_BY_QUEST[w[1]] = id end
end
table.sort(WRIT_IDS)

local function IsWrit(id) return type(id) == "number" and ns.WRITS[id] ~= nil end

-- Everything known about one writ, Questie's data merged with what was learned in game.
-- Returns nil for anything that isn't a writ.
local function Writ(id)
    local w = ns.WRITS[id]
    if not w then return nil end
    local info = {
        id = id, quest = w[1], wants = w[2], wantsName = w[3], rep = w[5],
        name = WRIT_PREFIX .. w[3],
    }
    local learned = db and db.learned[id]
    info.qty = learned and learned.qty
    local c = w[4] and ns.CUSTOMERS[w[4]]
    if c then
        local zone = ns.ZONES[c[3]]
        info.customer = c[1]
        info.title = c[2]
        info.areaID = c[3]
        info.x, info.y = c[4], c[5]
        info.friendly = c[6]
        info.zone = zone and zone[1] or ("zone " .. c[3])
        info.cont = zone and zone[2] or nil
    elseif learned and learned.map then
        info.customer = nil
        info.mapID = learned.map
        info.x, info.y = learned.x, learned.y
        info.zone = learned.zone
        info.cont = learned.cont
        info.learnedSpot = true
    end
    info.located = info.zone ~= nil
    return info
end

-- Can the player's faction get to this customer without fighting through guards?
-- Returns true, or false and the reason.
local function Reachable(info, faction)
    faction = faction or PlayerFaction()
    if not info.located or not faction then return true end
    local f = info.friendly
    if (f == "A" and faction == "Horde") or (f == "H" and faction == "Alliance") then
        return false, "the customer is unfriendly to the " .. faction
    end
    local towns = info.areaID and ns.TOWNS[info.areaID]
    if towns then
        for _, t in ipairs(towns) do
            if t[2] ~= faction then
                local dx, dy = info.x - t[3], info.y - t[4]
                if dx * dx + dy * dy <= t[5] * t[5] then
                    return false, "the customer is in " .. t[1] .. ", a " .. t[2] .. " town"
                end
            end
        end
    end
    return true
end

local function FactionName(id)
    local fn = C_Reputation and C_Reputation.GetFactionDataByID
    local data = Call(fn, id)
    local name = Field(data, "name")
    if type(name) == "string" and name ~= "" then return name end
    name = Call(GetFactionInfoByID, id)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

-- "75 reputation with X" for the factions this client knows the name of.
local function RewardText(info)
    if not info.rep or #info.rep == 0 then return nil end
    local parts = {}
    for _, r in ipairs(info.rep) do
        local name = FactionName(r[1])
        if name then parts[#parts + 1] = r[2] .. " " .. name end
    end
    if #parts == 0 then return info.rep[1][2] .. " reputation" end
    return table.concat(parts, ", ") .. " reputation"
end

-------------------------------------------------------------------------------
-- Auction house listings (our own record of writ searches, per realm)
-------------------------------------------------------------------------------
local function Listings()
    local key = RealmKey()
    db.listings[key] = db.listings[key] or {}
    return db.listings[key]
end

-- Price and quantity on the AH, when seen within the last `listingHours`.
-- Returns price, quantity, age in seconds; price is nil when it isn't current.
local function Listing(id)
    local l = Listings()[id]
    if not l then return nil end
    local age = math.max(0, Now() - l[3])
    if age > db.listingHours * 3600 then return nil, nil, age end
    if l[2] <= 0 then return nil, 0, age end
    return l[1], l[2], age
end

local lastWritScan -- time of the last complete writ search this session

-- Price to buy the writ: our listing first, then Auctionator's last price.
local function WritPrice(id)
    local p, n = Listing(id)
    if p then return p, n, "listing" end
    if n == 0 then return nil, 0, "gone" end
    local ap = AuctionatorPrice(id)
    if ap then return ap, nil, "auctionator" end
    return nil, nil, nil
end

-- Is it buyable now (a current listing) or already yours?
local function Availability(id)
    local have = Owned(id)
    if have > 0 then return "owned", have end
    local p, n = Listing(id)
    if p then return "listed", n end
    if n == 0 then return "gone", 0 end
    return "unknown", nil
end

-------------------------------------------------------------------------------
-- Costing a writ
-------------------------------------------------------------------------------
-- What it costs to finish one writ: the writ itself (unless you have it) plus the items you
-- still need. Fields: writCost, itemUnit, need, have, qty (nil when unknown), itemCost, total,
-- complete (every part priced).
local function Cost(info, opts)
    opts = opts or {}
    local r = { have = Owned(info.wants) }
    local qty = info.qty or 1
    r.qtyKnown = info.qty ~= nil
    r.qty = qty
    r.need = math.max(0, qty - r.have)
    r.itemUnit = AuctionatorPrice(info.wants)
    r.itemCost = (r.need == 0) and 0 or (r.itemUnit and r.itemUnit * r.need or nil)
    local ownedWrit = opts.ownedWrit
    if ownedWrit == nil then ownedWrit = Owned(info.id) > 0 end
    if ownedWrit then
        r.writCost = 0
    else
        r.writCost = WritPrice(info.id)
    end
    r.complete = r.writCost ~= nil and r.itemCost ~= nil
    r.total = (r.writCost or 0) + (r.itemCost or 0)
    return r
end

local function CostText(c)
    if c.writCost == 0 and c.need == 0 then return C_GOOD .. "ready|r" end
    if c.total == 0 and not c.complete then return C_DIM .. "no price|r" end
    return Money(c.total) .. (c.complete and "" or (C_DIM .. "+?|r"))
end

-------------------------------------------------------------------------------
-- Grouping: which writs go well with this one
-------------------------------------------------------------------------------
-- Other writs whose customers are on the same continent as `focus`. Same zone first, then
-- zones with the most candidates, then cheapest. Each entry: { info, cost, avail, reach, why }.
-- opts.all ignores the "only listed or owned" filter; opts.limit caps the result.
local function Companions(focus, opts)
    opts = opts or {}
    local out, perZone = {}, {}
    if not focus or not focus.located or focus.cont == nil then return out end
    local faction = PlayerFaction()
    local onlyAvailable = db.onlyAvailable and not opts.all
    for _, id in ipairs(WRIT_IDS) do
        if id ~= focus.id then
            local info = Writ(id)
            if info.located and info.cont == focus.cont then
                local reach, why = Reachable(info, faction)
                local avail, n = Availability(id)
                local keep = true
                if not reach and db.hideHard then keep = false end
                if onlyAvailable and avail ~= "owned" and avail ~= "listed" then keep = false end
                if keep then
                    out[#out + 1] = { info = info, reach = reach, why = why, avail = avail, count = n,
                        cost = Cost(info, { ownedWrit = avail == "owned" }) }
                    perZone[info.zone] = (perZone[info.zone] or 0) + 1
                end
            end
        end
    end
    table.sort(out, function(a, b)
        local az, bz = a.info.zone == focus.zone, b.info.zone == focus.zone
        if az ~= bz then return az end
        if a.info.zone ~= b.info.zone then
            local na, nb = perZone[a.info.zone], perZone[b.info.zone]
            if na ~= nb then return na > nb end
            return a.info.zone < b.info.zone
        end
        if a.info.customer ~= b.info.customer then
            return (a.info.customer or "") < (b.info.customer or "")
        end
        return a.info.wantsName < b.info.wantsName
    end)
    if opts.limit and #out > opts.limit then
        for i = #out, opts.limit + 1, -1 do out[i] = nil end
    end
    return out, perZone
end

-- Writs in your bags (and bank), grouped by continent then zone.
local function CarriedWrits()
    local rows = {}
    for _, id in ipairs(WRIT_IDS) do
        local n = Owned(id)
        if n > 0 then
            local info = Writ(id)
            rows[#rows + 1] = { info = info, count = n, cost = Cost(info, { ownedWrit = true }) }
        end
    end
    table.sort(rows, function(a, b)
        local ca, cb = a.info.cont or 99, b.info.cont or 99
        if ca ~= cb then return ca < cb end
        local za, zb = a.info.zone or "~", b.info.zone or "~"
        if za ~= zb then return za < zb end
        return a.info.wantsName < b.info.wantsName
    end)
    return rows
end

-------------------------------------------------------------------------------
-- Learning from the quest log
-------------------------------------------------------------------------------
-- The continent index (0 Eastern Kingdoms, 1 Kalimdor) a UI map is on, when one is known.
local CONTINENT_INDEX = {}
for i, name in pairs(ns.CONTINENTS) do CONTINENT_INDEX[name] = i end

local function MapInfo(mapID)
    return Call(C_Map and C_Map.GetMapInfo, mapID)
end

local function ContinentOfMap(mapID)
    local guard = 0
    while mapID and guard < 10 do
        guard = guard + 1
        local info = MapInfo(mapID)
        if type(info) ~= "table" then return nil end
        local name, mapType = Field(info, "name"), Field(info, "mapType")
        if mapType == 2 and type(name) == "string" then return CONTINENT_INDEX[name] end
        mapID = Field(info, "parentMapID")
        if mapID == 0 then return nil end
    end
    return nil
end

local function LearnFromQuest(questID)
    local id = WRIT_BY_QUEST[questID]
    if not id then return false end
    local info = Writ(id)
    local entry = db.learned[id] or {}
    local changed = false
    local objectives = Call(C_QuestLog and C_QuestLog.GetQuestObjectives, questID)
    if type(objectives) == "table" then
        local wantedName = ItemName(info.wants, info.wantsName)
        local writName = ItemName(id, info.name)
        local candidates = {}
        for _, o in ipairs(objectives) do
            local text, required = Field(o, "text"), Field(o, "numRequired")
            if type(text) == "string" and IsNumber(required) and required >= 1 and not text:find(writName, 1, true) then
                candidates[#candidates + 1] = { text = text, required = required }
            end
        end
        local pick
        for _, c in ipairs(candidates) do
            if c.text:find(wantedName, 1, true) then pick = c end
        end
        if not pick and #candidates == 1 then pick = candidates[1] end
        if pick and entry.qty ~= pick.required then
            entry.qty = math.floor(pick.required)
            changed = true
        end
    end
    -- Customers Questie doesn't know: take the quest's map marker.
    if not info.located or info.learnedSpot then
        local mapID, x, y = Call(C_QuestLog and C_QuestLog.GetNextWaypoint, questID)
        if IsNumber(mapID) and mapID > 0 and IsNumber(x) and IsNumber(y) and x > 0 and y > 0 then
            local mi = MapInfo(mapID)
            local zone = Field(mi, "name")
            if type(zone) == "string" and (entry.map ~= mapID or math.abs((entry.x or 0) - x * 100) > 0.5) then
                entry.map, entry.x, entry.y, entry.zone = mapID, x * 100, y * 100, zone
                entry.cont = ContinentOfMap(mapID)
                changed = true
            end
        end
    end
    if next(entry) then db.learned[id] = entry end
    return changed
end

local function LearnFromQuestLog()
    local n = Call(C_QuestLog and C_QuestLog.GetNumQuestLogEntries)
    if not IsNumber(n) then return 0 end
    local learned = 0
    for i = 1, math.min(n, 200) do
        local qi = Call(C_QuestLog.GetInfo, i)
        local questID = Field(qi, "questID")
        if IsNumber(questID) and WRIT_BY_QUEST[questID] and LearnFromQuest(questID) then
            learned = learned + 1
        end
    end
    return learned
end

-------------------------------------------------------------------------------
-- Other characters' writs
-------------------------------------------------------------------------------
local function SaveCharacterWrits()
    local key = CharKey()
    if not key then return end
    local writs = {}
    for _, id in ipairs(WRIT_IDS) do
        local n = Owned(id, true)
        if n > 0 then writs[id] = n end
    end
    if next(writs) then
        db.chars[key] = { PlayerFaction() or "?", Now(), writs }
    else
        db.chars[key] = nil
    end
end

-- { { name, faction, info, count }, ... } for writs on your other characters.
local function AltWrits()
    local me, out = CharKey(), {}
    for key, c in pairs(db.chars) do
        if key ~= me then
            for id, n in pairs(c[3]) do
                out[#out + 1] = { name = key, faction = c[1], info = Writ(id), count = n }
            end
        end
    end
    table.sort(out, function(a, b)
        if a.name ~= b.name then return a.name < b.name end
        return a.info.wantsName < b.info.wantsName
    end)
    return out
end

-------------------------------------------------------------------------------
-- Waypoints
-------------------------------------------------------------------------------
-- AreaTable zone -> UI map ID: Questie's table when it is loaded, otherwise a name match.
local uiMapByName
local function UiMapForArea(areaID, zoneName)
    local loader = rawget(_G, "QuestieLoader")
    if type(loader) == "table" and type(loader.ImportModule) == "function" then
        local okZ, zoneDB = pcall(loader.ImportModule, loader, "ZoneDB")
        if okZ and type(zoneDB) == "table" and type(zoneDB.GetUiMapIdByAreaId) == "function" then
            local m = Call(zoneDB.GetUiMapIdByAreaId, zoneDB, areaID)
            if IsNumber(m) and m > 0 then return m end
        end
    end
    if not uiMapByName then
        uiMapByName = {}
        for m = 1, 2600 do
            local mi = MapInfo(m)
            local name, mapType = Field(mi, "name"), Field(mi, "mapType")
            if type(name) == "string" and mapType == 3 and not uiMapByName[name] then uiMapByName[name] = m end
        end
    end
    return zoneName and uiMapByName[zoneName] or nil
end

local function MapFor(info)
    if info.mapID then return info.mapID end
    if info.areaID then return UiMapForArea(info.areaID, info.zone) end
    return nil
end

-- Waypoints for every writ in `infos` (one per customer). Returns how many were placed.
local function AddWaypoints(infos)
    local tomtom = rawget(_G, "TomTom")
    local seen, placed, lines = {}, 0, {}
    for _, info in ipairs(infos) do
        if info.located then
            local key = (info.customer or info.name) .. "@" .. info.zone
            if not seen[key] then
                seen[key] = true
                local title = (info.customer or "Writ customer") .. " (" .. info.wantsName .. ")"
                lines[#lines + 1] = (info.customer or info.wantsName) .. ": " .. info.zone .. " " .. Coords(info.x, info.y)
                local mapID = MapFor(info)
                if mapID and type(tomtom) == "table" and type(tomtom.AddWaypoint) == "function" then
                    local ok = pcall(tomtom.AddWaypoint, tomtom, mapID, info.x / 100, info.y / 100,
                        { title = title, persistent = false, minimap = true, world = true })
                    if ok then placed = placed + 1 end
                end
            end
        end
    end
    if placed == 0 and #lines > 0 then
        -- No TomTom: one built-in map pin for the first stop, the rest in chat.
        local first
        for _, info in ipairs(infos) do
            if info.located then first = info break end
        end
        local mapID = first and MapFor(first)
        local point = mapID and Call(UiMapPoint and UiMapPoint.CreateFromCoordinates, mapID, first.x / 100, first.y / 100)
        if point and C_Map and type(C_Map.SetUserWaypoint) == "function" and pcall(C_Map.SetUserWaypoint, point) then
            Call(C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint, true)
            placed = 1
        end
    end
    if #lines > 0 then
        Print((type(tomtom) == "table" and "TomTom waypoints" or "stops") .. " (" .. #lines .. "):")
        for _, l in ipairs(lines) do print("  " .. l) end
    end
    return placed, #lines
end

-------------------------------------------------------------------------------
-- Auction house: searching and reading writ listings
-------------------------------------------------------------------------------
local function AHFrame()
    local f = rawget(_G, "AuctionHouseFrame")
    if type(f) == "table" and f.IsShown and f:IsShown() then return f end
    return nil
end

-- Runs a normal AH search for `text`, as if typed into the search box.
local function SearchAH(text)
    local f = AHFrame()
    if not f then
        Print("open the auction house first.")
        return false
    end
    if InCombat() then return false end
    if type(f.SetDisplayMode) == "function" and rawget(_G, "AuctionHouseFrameDisplayMode") then
        pcall(f.SetDisplayMode, f, AuctionHouseFrameDisplayMode.Buy)
    end
    local bar = f.SearchBar
    local box = bar and bar.SearchBox
    if box and box.SetText then pcall(box.SetText, box, text) end
    if bar and type(bar.StartSearch) == "function" then
        local ok = pcall(bar.StartSearch, bar)
        if ok then return true end
    end
    Print("couldn't start the search: type \"" .. text .. "\" in the search box instead.")
    return false
end

local scanning = false -- our own "Craftsman's Writ" search is in progress

local function ScanWrits()
    if SearchAH(WRIT_SEARCH) then
        scanning = true
        return true
    end
    return false
end

-- Reads writs out of whatever the browse list shows. A complete writ search also marks writs
-- that weren't in it as gone.
local RefreshPlanner
local function ReadBrowseResults()
    local results = Call(C_AuctionHouse and C_AuctionHouse.GetBrowseResults)
    if type(results) ~= "table" then return 0 end
    local listings, now, found = Listings(), Now(), {}
    local n = 0
    for _, r in ipairs(results) do
        local key = Field(r, "itemKey")
        local id = Field(key, "itemID")
        if IsWrit(id) then
            local price, qty = Field(r, "minPrice"), Field(r, "totalQuantity")
            if IsNumber(price) and IsNumber(qty) then
                listings[id] = { price, qty, now }
                found[id] = true
                n = n + 1
            end
        end
    end
    if scanning then
        local full = Call(C_AuctionHouse.HasFullBrowseResults)
        if full == false then
            Call(C_AuctionHouse.RequestMoreBrowseResults)
        else
            scanning = false
            lastWritScan = now
            for _, id in ipairs(WRIT_IDS) do
                if not found[id] and listings[id] then listings[id] = { listings[id][1], 0, now } end
            end
            local count = 0
            for id in pairs(found) do count = count + 1 end
            Print("found " .. count .. " different writs on the auction house.")
        end
    end
    return n
end

-------------------------------------------------------------------------------
-- Tooltip
-------------------------------------------------------------------------------
local hookMode = "none"
local writTooltip, writTooltipItem

local function TT(tt, text, color, wrap)
    color = color or TEXT_MAIN
    tt:AddLine(text, color[1], color[2], color[3], wrap and true or false)
end

local function AddWritLines(tt, id)
    if not db or not db.tooltip then return false end
    if InCombat() and not db.showInCombat then return false end
    local info = Writ(id)
    if not info then return false end
    tt:AddLine(" ")
    TT(tt, ADDON_TITLE, ACCENT)
    if info.located then
        local who = info.customer and (info.customer .. ", ") or ""
        TT(tt, "Deliver to " .. who .. info.zone .. " (" .. Coords(info.x, info.y) .. ")" ..
            (info.learnedSpot and C_DIM .. " learned|r" or ""), TEXT_MAIN, true)
    else
        TT(tt, "Customer: not in Questie's data yet. Read the writ once (right-click it) and the " ..
            "addon learns where it goes.", TEXT_DIM, true)
    end
    local c = Cost(info)
    local qtyText = (info.qty and (info.qty .. "x ") or "") .. ItemName(info.wants, info.wantsName)
    local itemPart
    if c.need == 0 then
        itemPart = C_GOOD .. "you have " .. (info.qty and "enough" or "one") .. "|r"
    elseif c.itemUnit then
        itemPart = Money(c.itemUnit) .. C_DIM .. " each|r" ..
            (c.have > 0 and (C_DIM .. " (have " .. c.have .. ")|r") or "")
    else
        itemPart = C_DIM .. "no price|r"
    end
    tt:AddDoubleLine("Wants: " .. qtyText, itemPart, TEXT_MAIN[1], TEXT_MAIN[2], TEXT_MAIN[3], 1, 1, 1)
    if not info.qty then
        TT(tt, "How many: learned when you read the writ.", TEXT_DIM)
    end
    local reward = RewardText(info)
    if reward then TT(tt, "Reward: " .. reward, GOOD, true) end
    local reach, why = Reachable(info)
    if not reach then TT(tt, "Hard to reach: " .. why .. ".", DANGER, true) end

    if info.located and info.cont ~= nil then
        local list, perZone = Companions(info, { all = true })
        local sameZone, listed, owned, total = 0, 0, 0, 0
        for _, e in ipairs(list) do
            total = total + 1
            if e.info.zone == info.zone then sameZone = sameZone + 1 end
            if e.avail == "listed" then listed = listed + 1 elseif e.avail == "owned" then owned = owned + 1 end
        end
        local contName = ns.CONTINENTS[info.cont] or "this continent"
        TT(tt, total .. " other writs deliver in " .. contName .. ": " .. sameZone .. " in " .. info.zone ..
            (listed > 0 and (", " .. C_GOOD .. listed .. " listed now|r") or "") ..
            (owned > 0 and (", " .. owned .. " in your bags") or ""), TEXT_MAIN, true)
        local shown = 0
        for _, e in ipairs(list) do
            if shown >= db.tooltipNearby or e.info.zone ~= info.zone then break end
            shown = shown + 1
            local tag = e.avail == "owned" and (C_GOOD .. "have|r") or (e.avail == "listed" and Money(e.cost.writCost or 0) or C_DIM .. "-|r")
            tt:AddDoubleLine("   " .. e.info.wantsName .. C_DIM .. "  " .. (e.info.customer or "") .. "|r", tag,
                TEXT_MAIN[1], TEXT_MAIN[2], TEXT_MAIN[3], 1, 1, 1)
        end
    end
    TT(tt, "Alt-click: plan a trip around this writ", TEXT_DIM)
    return true
end

local function IsOurTooltip(tt)
    if tt ~= GameTooltip and tt ~= ItemRefTooltip then return false end
    if tt.IsForbidden then
        local ok, f = pcall(tt.IsForbidden, tt)
        if ok and f then return false end
    end
    return true
end

local function OnItemTooltip(tt, id)
    if type(id) ~= "number" or IsSecret(id) or not IsOurTooltip(tt) then return end
    if AddWritLines(tt, id) then
        writTooltip, writTooltipItem = tt, id
        if tt.IsShown and tt:IsShown() then tt:Show() end
    elseif tt == writTooltip then
        writTooltip, writTooltipItem = nil, nil
    end
end

local function LinkItemID(link)
    if type(link) ~= "string" or IsSecret(link) then return nil end
    return tonumber(link:match("item:(%d+)"))
end

local function HookTooltips()
    local tdp = rawget(_G, "TooltipDataProcessor")
    local itemType = Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item
    if type(tdp) == "table" and type(tdp.AddTooltipPostCall) == "function" and itemType ~= nil then
        local ok = pcall(tdp.AddTooltipPostCall, itemType, function(tt, data)
            local okRun, err = pcall(OnItemTooltip, tt, Field(data, "id"))
            if not okRun then ReportError(err) end
        end)
        if ok then hookMode = "TooltipDataProcessor" end
    end
    for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
        if tt and tt.HookScript then
            pcall(tt.HookScript, tt, "OnHide", function(self)
                if self == writTooltip then writTooltip, writTooltipItem = nil, nil end
            end)
        end
    end
    if hookMode ~= "none" then return end
    for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
        if tt and tt.HookScript then
            pcall(tt.HookScript, tt, "OnTooltipSetItem", function(self)
                local okRun, err = pcall(function()
                    local _, link = self:GetItem()
                    OnItemTooltip(self, LinkItemID(link))
                end)
                if not okRun then ReportError(err) end
            end)
            hookMode = "OnTooltipSetItem"
        end
    end
end

-------------------------------------------------------------------------------
-- UI helpers (the house style, shared with Waylaid Crate Costs)
-------------------------------------------------------------------------------
local function SetTexColor(tex, c, a)
    tex:SetColorTexture(c[1], c[2], c[3], a or c[4] or 1)
end

local function AddBackdrop(frame, bgColor, borderColor)
    local border = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
    border:SetAllPoints(frame)
    SetTexColor(border, borderColor)
    local bg = frame:CreateTexture(nil, "BACKGROUND", nil, -7)
    bg:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
    bg:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)
    SetTexColor(bg, bgColor)
    return bg, border
end

local function CreateText(parent, size, color, justify, flags)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(FONT, size, flags or "")
    fs:SetTextColor(color[1], color[2], color[3])
    fs:SetJustifyH(justify or "LEFT")
    if fs.SetWordWrap then fs:SetWordWrap(false) end
    return fs
end

local function ShowTooltip(owner, text)
    if not text then return end
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:SetText(text, 1, 1, 1, 1, true)
    GameTooltip:Show()
end

local function SetButtonEnabled(b, enabled)
    b:SetEnabled(enabled)
    local c = enabled and TEXT_MAIN or TEXT_DIM
    b.label:SetTextColor(c[1], c[2], c[3])
end

local function CreateFlatButton(parent, text, w, h)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(w, h)
    b.bgTex, b.borderTex = AddBackdrop(b, WIDGET_BG, PANEL_BORDER)
    b.label = CreateText(b, 11, TEXT_MAIN, "CENTER")
    b.label:SetPoint("CENTER", b, "CENTER", 0, 0)
    b.label:SetText(text)
    b.hoverColor = ACCENT
    b.restColor = PANEL_BORDER
    b:SetScript("OnEnter", function(self)
        if self:IsEnabled() then SetTexColor(self.borderTex, self.hoverColor) end
        ShowTooltip(self, self.tooltip)
    end)
    b:SetScript("OnLeave", function(self)
        SetTexColor(self.borderTex, self.restColor)
        GameTooltip:Hide()
    end)
    b:SetScript("OnMouseDown", function(self)
        if self:IsEnabled() then self.label:SetPoint("CENTER", self, "CENTER", 1, -1) end
    end)
    b:SetScript("OnMouseUp", function(self) self.label:SetPoint("CENTER", self, "CENTER", 0, 0) end)
    return b
end

local function CreateSectionHeader(parent, text, y)
    local fs = CreateText(parent, 10, ACCENT)
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 16, y)
    fs:SetText(string.upper(text))
    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetHeight(1)
    line:SetPoint("LEFT", fs, "RIGHT", 8, 0)
    line:SetPoint("RIGHT", parent, "RIGHT", -16, 0)
    line:SetColorTexture(1, 1, 1, 0.08)
    return fs
end

local function CreateCheckbox(parent, label, getter, setter, tooltip)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(120, 18)
    local box = CreateFrame("Frame", nil, b)
    box:SetSize(14, 14)
    box:SetPoint("LEFT", b, "LEFT", 0, 0)
    local _, border = AddBackdrop(box, WIDGET_BG, WIDGET_BORDER)
    local mark = box:CreateTexture(nil, "ARTWORK")
    mark:SetPoint("TOPLEFT", box, "TOPLEFT", 3, -3)
    mark:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -3, 3)
    SetTexColor(mark, ACCENT)
    local text = CreateText(b, 11, TEXT_MAIN)
    text:SetPoint("LEFT", box, "RIGHT", 8, 0)
    text:SetText(label)
    b.label = text
    b:SetWidth(14 + 8 + math.ceil(text:GetStringWidth()) + 4)

    function b:Refresh() mark:SetShown(getter() and true or false) end
    b:SetScript("OnClick", function(self)
        setter(not getter())
        self:Refresh()
    end)
    b:SetScript("OnEnter", function(self)
        SetTexColor(border, ACCENT)
        ShowTooltip(self, tooltip)
    end)
    b:SetScript("OnLeave", function()
        SetTexColor(border, WIDGET_BORDER)
        GameTooltip:Hide()
    end)
    b:Refresh()
    return b
end

local function CreateSlider(parent, label, minV, maxV, step, formatter, getter, setter, tooltip)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(190, 34)
    holder:EnableMouse(true)
    holder:SetScript("OnEnter", function(self) ShowTooltip(self, tooltip) end)
    holder:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local title = CreateText(holder, 11, TEXT_DIM)
    title:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, 0)
    title:SetText(label)
    local valueText = CreateText(holder, 11, TEXT_MAIN, "RIGHT")
    valueText:SetPoint("TOPRIGHT", holder, "TOPRIGHT", 0, 0)

    local s = CreateFrame("Slider", nil, holder)
    s:SetOrientation("HORIZONTAL")
    s:SetHeight(14)
    s:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 0, 0)
    s:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 0)
    s:SetHitRectInsets(0, 0, -4, -4)

    local track = s:CreateTexture(nil, "BACKGROUND")
    track:SetHeight(4)
    track:SetPoint("LEFT", s, "LEFT", 0, 0)
    track:SetPoint("RIGHT", s, "RIGHT", 0, 0)
    track:SetColorTexture(0.20, 0.20, 0.22, 1)

    s:SetThumbTexture("Interface\\Buttons\\WHITE8x8")
    local thumb = s:GetThumbTexture()
    thumb:SetSize(8, 14)
    thumb:SetVertexColor(0.95, 0.95, 0.95, 1)
    thumb:SetDrawLayer("OVERLAY")

    local fill = s:CreateTexture(nil, "ARTWORK")
    fill:SetHeight(4)
    fill:SetPoint("LEFT", track, "LEFT", 0, 0)
    fill:SetPoint("RIGHT", thumb, "CENTER", 0, 0)
    SetTexColor(fill, ACCENT)

    s:SetMinMaxValues(minV, maxV)
    s:SetValueStep(step)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end

    local function Snap(v)
        return math.floor((v - minV) / step + 0.5) * step + minV
    end

    s:SetScript("OnValueChanged", function(_, v)
        if not IsNumber(v) then return end
        v = Snap(v)
        valueText:SetText(formatter(v))
        if v ~= getter() then setter(v) end
    end)
    s:EnableMouseWheel(true)
    s:SetScript("OnMouseWheel", function(self, delta)
        self:SetValue(math.min(maxV, math.max(minV, self:GetValue() + delta * step)))
    end)
    holder.slider = s

    function holder:Refresh()
        s:SetValue(getter())
        valueText:SetText(formatter(getter()))
    end
    holder:Refresh()
    return holder
end

local function ApplyFramePosition(frame, key, point, x, y)
    frame:ClearAllPoints()
    local p = db[key]
    if p then
        frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        frame:SetPoint(point, UIParent, point, x, y)
    end
end

local function SaveFramePosition(frame, key)
    local x, y = frame:GetLeft(), frame:GetTop()
    if not x or not y then return end
    local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
    db[key] = { "TOPLEFT", "BOTTOMLEFT", x * scale, y * scale }
end

local function GetVersion()
    local fn = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
    local v = Call(fn, ADDON_NAME, "Version")
    return type(v) == "string" and v or nil
end

-- A dark window with a title bar that drags it; Esc closes it.
local function CreateWindow(name, w, h, positionKey, defaultX, defaultY, subtitleText, onMoved)
    local f = CreateFrame("Frame", name, UIParent)
    f:SetSize(w, h)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    if f.SetDontSavePosition then f:SetDontSavePosition(true) end
    f:EnableMouse(true)
    f:Hide()
    AddBackdrop(f, PANEL_BG, PANEL_BORDER)
    if UISpecialFrames then table.insert(UISpecialFrames, name) end
    ApplyFramePosition(f, positionKey, "CENTER", defaultX, defaultY)

    local bar = CreateFrame("Frame", nil, f)
    bar:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    bar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -1, -1)
    bar:SetHeight(32)
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function() f:StartMoving() end)
    bar:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        SaveFramePosition(f, positionKey)
        ApplyFramePosition(f, positionKey, "CENTER", defaultX, defaultY)
        if onMoved then onMoved(f) end
    end)
    local barBg = bar:CreateTexture(nil, "BACKGROUND")
    barBg:SetAllPoints(bar)
    SetTexColor(barBg, HEADER_BG)
    local line = bar:CreateTexture(nil, "ARTWORK")
    line:SetHeight(1)
    line:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    line:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
    SetTexColor(line, ACCENT, 0.8)

    local logo = bar:CreateTexture(nil, "ARTWORK")
    logo:SetTexture(MEDIA .. "icon")
    logo:SetSize(20, 20)
    logo:SetPoint("LEFT", bar, "LEFT", 8, 0)
    local title = CreateText(bar, 14, ACCENT)
    title:SetPoint("LEFT", logo, "RIGHT", 6, 0)
    title:SetText(ADDON_TITLE)
    if subtitleText then
        local sub = CreateText(bar, 11, TEXT_DIM)
        sub:SetPoint("LEFT", title, "RIGHT", 6, -1)
        sub:SetText(subtitleText)
    end

    local close = CreateFlatButton(bar, "X", 20, 20)
    close:SetPoint("RIGHT", bar, "RIGHT", -6, 0)
    close.hoverColor = DANGER
    close:SetScript("OnClick", function() f:Hide() end)
    f.titleBar = bar
    f.closeButton = close
    return f
end

-------------------------------------------------------------------------------
-- Shopping list (Auctionator)
-------------------------------------------------------------------------------
local SHOPPING_LIST_NAME = "Craftsman's Writs"

local function PlannedInfos()
    local out = {}
    for _, id in ipairs(WRIT_IDS) do
        if db.plan[id] then out[#out + 1] = Writ(id) end
    end
    return out
end

local function MakeShoppingList(infos)
    local api = AuctionatorAPI()
    if not api or type(api.CreateShoppingList) ~= "function" or type(api.ConvertToSearchString) ~= "function" then
        Print("making a shopping list needs Auctionator.")
        return false
    end
    if #infos == 0 then
        Print("nothing planned yet: tick some writs in the planner first.")
        return false
    end
    local strings, parts, items = {}, {}, {}
    local function Add(name, qty)
        local ok, s = pcall(api.ConvertToSearchString, ADDON_NAME, { searchString = name, isExact = true, quantity = qty })
        if ok and type(s) == "string" then
            strings[#strings + 1] = s
            parts[#parts + 1] = qty .. " " .. name
        end
    end
    for _, info in ipairs(infos) do
        if Owned(info.id) == 0 then Add(ItemName(info.id, info.name), 1) end
        local c = Cost(info)
        if c.need > 0 then
            items[info.wants] = items[info.wants] or { name = ItemName(info.wants, info.wantsName), qty = 0 }
            items[info.wants].qty = items[info.wants].qty + c.need
        end
    end
    for _, it in pairs(items) do Add(it.name, it.qty) end
    if #strings == 0 then
        Print("you already have everything for the planned writs.")
        return false
    end
    local ok, err = pcall(api.CreateShoppingList, ADDON_NAME, SHOPPING_LIST_NAME, strings)
    if not ok then
        Print("Auctionator refused the shopping list: " .. tostring(err))
        return false
    end
    Print("made the Auctionator shopping list \"" .. SHOPPING_LIST_NAME .. "\": " .. table.concat(parts, ", ") ..
        ". Open Auctionator's Shopping tab at the auction house.")
    return true
end

-------------------------------------------------------------------------------
-- Planner window
-------------------------------------------------------------------------------
local VISIBLE_ROWS = 13
local ROW_H = 30
local HEADER_H = 20
local planner, options
local focusID         -- the writ the "Plan" view is built around
local mode = "plan"   -- "plan" or "mine"
local scrollOffset = 0
local RefreshOptions, UpdateMinimapButton, OpenOptions

-- The list the window shows: section headers and writ rows.
local function BuildEntries()
    local entries = {}
    if mode == "mine" then
        local rows = CarriedWrits()
        local lastZone
        for _, r in ipairs(rows) do
            local zone = r.info.zone or "Location unknown"
            if zone ~= lastZone then
                local cont = r.info.cont and ns.CONTINENTS[r.info.cont]
                entries[#entries + 1] = { header = zone .. (cont and (C_DIM .. "  " .. cont .. "|r") or "") }
                lastZone = zone
            end
            entries[#entries + 1] = { info = r.info, cost = r.cost, avail = "owned", count = r.count, reach = true }
        end
        local alts = AltWrits()
        if #alts > 0 then
            entries[#entries + 1] = { header = "On your other characters" }
            for _, a in ipairs(alts) do
                entries[#entries + 1] = { info = a.info, alt = a.name, count = a.count, reach = true }
            end
        end
        return entries
    end
    local focus = focusID and Writ(focusID)
    if not focus then return entries end
    local list = Companions(focus)
    local lastZone
    for _, e in ipairs(list) do
        if e.info.zone ~= lastZone then
            local n = 0
            for _, x in ipairs(list) do if x.info.zone == e.info.zone then n = n + 1 end end
            entries[#entries + 1] = { header = e.info.zone .. C_DIM .. "  " .. n .. (n == 1 and " writ" or " writs") ..
                (e.info.zone == focus.zone and ", same zone" or "") .. "|r" }
            lastZone = e.info.zone
        end
        entries[#entries + 1] = e
    end
    return entries
end

local function FocusHeader(f)
    local focus = focusID and Writ(focusID)
    if mode == "mine" then
        local rows = CarriedWrits()
        local total, unpriced = 0, 0
        for _, r in ipairs(rows) do
            if r.cost.itemCost then total = total + r.cost.itemCost else unpriced = unpriced + 1 end
        end
        f.focusIcon:SetTexture(WRIT_ICON)
        f.focusTitle:SetText(#rows .. (#rows == 1 and " writ" or " writs") .. " in your bags")
        f.focusSub:SetText(#rows > 0 and ("Items still to buy: " .. Money(total) ..
            (unpriced > 0 and (C_DIM .. " (+" .. unpriced .. " without a price)|r") or "")) or
            "Buy a writ, then hover or Alt-click it to plan a trip.")
        f.focusCost:SetText("")
        return
    end
    if not focus then
        f.focusIcon:SetTexture(WRIT_ICON)
        f.focusTitle:SetText("No writ picked yet")
        f.focusSub:SetText("Click a writ in the auction house list, or Alt-click one anywhere.")
        f.focusCost:SetText("")
        return
    end
    RequestItem(focus.id)
    f.focusIcon:SetTexture(ItemIcon(focus.id))
    f.focusTitle:SetText(focus.wantsName .. (focus.qty and (C_DIM .. "  x" .. focus.qty .. "|r") or ""))
    if focus.located then
        local reach, why = Reachable(focus)
        f.focusSub:SetText((focus.customer and (focus.customer .. ", ") or "") .. focus.zone .. " " ..
            Coords(focus.x, focus.y) .. (reach and "" or ("  " .. C_BAD .. "hard to reach|r")))
        f.focusSub.why = why
    else
        f.focusSub:SetText(C_DIM .. "Customer not known yet: read the writ once to learn it.|r")
    end
    f.focusCost:SetText(CostText(Cost(focus)))
end

local function PlannedSummary()
    local infos = PlannedInfos()
    local total, unpriced = 0, 0
    for _, info in ipairs(infos) do
        local c = Cost(info)
        total = total + c.total
        if not c.complete then unpriced = unpriced + 1 end
    end
    return infos, total, unpriced
end

local function UpdateRow(r, e)
    r.entry = e
    if e.header then
        r.isHeader = true
        r.bg:Hide(); r.border:Hide()
        r.icon:Hide(); r.check:Hide(); r.sub:Hide(); r.cost:Hide()
        r.title:ClearAllPoints()
        r.title:SetPoint("LEFT", r, "LEFT", 4, 0)
        r.title:SetFont(FONT, 10, "")
        r.title:SetTextColor(ACCENT[1], ACCENT[2], ACCENT[3])
        r.title:SetText(e.header)
        r:SetHeight(HEADER_H - 2)
        return
    end
    r.isHeader = false
    r.bg:Show(); r.border:Show(); r.icon:Show(); r.sub:Show(); r.cost:Show()
    r:SetHeight(ROW_H - 2)
    local info = e.info
    local planned = db.plan[info.id] and not e.alt
    SetTexColor(r.bg, planned and ROW_PLANNED or ROW_BG)
    r.check:SetShown(not e.alt)
    r.checkMark:SetShown(planned and true or false)
    r.title:ClearAllPoints()
    r.title:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 6, 1)
    r.title:SetPoint("RIGHT", r.cost, "LEFT", -6, 0)
    r.title:SetFont(FONT, 12, "")
    local dimmed = (e.reach == false) or e.alt
    local tc = dimmed and TEXT_DIM or TEXT_MAIN
    r.title:SetTextColor(tc[1], tc[2], tc[3])
    RequestItem(info.id)
    r.icon:SetTexture(ItemIcon(info.id))
    r.title:SetText(info.wantsName .. (info.qty and (C_DIM .. " x" .. info.qty .. "|r") or "") ..
        ((e.count and e.count > 1) and (C_DIM .. "  (" .. e.count .. " writs)|r") or ""))
    local sub
    if e.alt then
        sub = e.alt .. (info.zone and (" · " .. info.zone) or "")
    elseif info.located then
        sub = (info.customer and (info.customer .. " · ") or "") .. Coords(info.x, info.y)
        if e.reach == false then sub = sub .. "  " .. C_BAD .. "hard to reach|r" end
    else
        sub = "customer not known yet"
    end
    r.sub:SetText(sub)
    if e.alt then
        r.cost:SetText("")
    elseif e.avail == "owned" then
        r.cost:SetText((e.cost.need == 0) and (C_GOOD .. "ready|r") or (C_GOOD .. "have writ|r  " .. CostText(e.cost)))
    elseif e.avail == "listed" then
        r.cost:SetText(CostText(e.cost))
    else
        r.cost:SetText(C_DIM .. "not listed|r" .. (e.cost.complete and ("  " .. CostText(e.cost)) or ""))
    end
end

local function LayoutRows(f)
    local entries = BuildEntries()
    local maxOffset = math.max(0, #entries - VISIBLE_ROWS)
    if scrollOffset > maxOffset then scrollOffset = maxOffset end
    if scrollOffset < 0 then scrollOffset = 0 end
    local y = 0
    for i = 1, VISIBLE_ROWS do
        local r, e = f.rows[i], entries[i + scrollOffset]
        if e then
            UpdateRow(r, e)
            r:ClearAllPoints()
            r:SetPoint("TOPLEFT", f.list, "TOPLEFT", 0, -y)
            r:SetPoint("RIGHT", f.list, "RIGHT", 0, 0)
            y = y + (e.header and HEADER_H or ROW_H)
            r:Show()
        else
            r.entry = nil
            r:Hide()
        end
    end
    f.empty:SetShown(#entries == 0)
    if #entries == 0 then
        if mode == "mine" then
            f.empty:SetText("No writs in your bags" .. (next(db.chars) and " or on other characters" or "") .. ".")
        elseif not focusID then
            f.empty:SetText("Hover a writ to see its customer.\nClick one in the auction house list (or Alt-click\nany writ) to plan a trip around it.")
        elseif not Writ(focusID).located then
            f.empty:SetText("This writ's customer isn't known yet,\nso there's nothing to group it with.")
        elseif db.onlyAvailable then
            f.empty:SetText("No other writs for this continent are listed\nor in your bags. Press \"Scan writs\" at the\nauction house, or untick \"Only listed\".")
        else
            f.empty:SetText("No other writs deliver on this continent.")
        end
    end
    f.scrollText:SetText(#entries > VISIBLE_ROWS and
        ((scrollOffset + 1) .. "-" .. math.min(#entries, scrollOffset + VISIBLE_ROWS) .. " of " .. #entries) or "")
end

local function RowClicked(r, button)
    local e = r.entry
    if not e or e.header then return end
    local info = e.info
    if ShiftDown() then
        SearchAH(ItemName(info.id, info.name))
    elseif ControlDown() then
        SearchAH(ItemName(info.wants, info.wantsName))
    elseif button == "RightButton" then
        if not e.alt then db.plan[info.id] = (not db.plan[info.id]) or nil end
        RefreshPlanner()
    else
        focusID, mode, scrollOffset = info.id, "plan", 0
        RefreshPlanner()
    end
end

local function DockPlanner(f)
    local ah = AHFrame()
    f:ClearAllPoints()
    if ah and not db.windowPosition then
        f:SetPoint("TOPLEFT", ah, "TOPRIGHT", 4, 0)
    else
        ApplyFramePosition(f, "windowPosition", "CENTER", 260, 40)
    end
end

local function CreatePlanner()
    local version = GetVersion()
    local f = CreateWindow("CraftsmansWritsPlannerWindow", 400, 560, "windowPosition", 260, 40,
        version and ("v" .. version) or nil)

    -- Mode tabs
    local function Tab(text, key, x, tip)
        local b = CreateFlatButton(f, text, 120, 22)
        b:SetPoint("TOPLEFT", f, "TOPLEFT", x, -40)
        b.tooltip = tip
        b:SetScript("OnClick", function()
            mode, scrollOffset = key, 0
            RefreshPlanner()
        end)
        b.key = key
        return b
    end
    f.tabs = {
        Tab("Plan a trip", "plan", 12, "Writs that deliver on the same continent as the one you picked."),
        Tab("My writs", "mine", 136, "Writs in your bags (and on your other characters), by zone."),
    }

    -- The writ the plan is built around
    local head = CreateFrame("Button", nil, f)
    head:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -70)
    head:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    head:SetHeight(44)
    AddBackdrop(head, ROW_BG, PANEL_BORDER)
    f.focusIcon = head:CreateTexture(nil, "ARTWORK")
    f.focusIcon:SetSize(34, 34)
    f.focusIcon:SetPoint("LEFT", head, "LEFT", 5, 0)
    f.focusTitle = CreateText(head, 13, ACCENT)
    f.focusTitle:SetPoint("TOPLEFT", f.focusIcon, "TOPRIGHT", 8, -2)
    f.focusTitle:SetPoint("RIGHT", head, "RIGHT", -80, 0)
    f.focusSub = CreateText(head, 10, TEXT_DIM)
    f.focusSub:SetPoint("BOTTOMLEFT", f.focusIcon, "BOTTOMRIGHT", 8, 2)
    f.focusSub:SetPoint("RIGHT", head, "RIGHT", -8, 0)
    f.focusCost = CreateText(head, 12, TEXT_MAIN, "RIGHT")
    f.focusCost:SetPoint("TOPRIGHT", head, "TOPRIGHT", -8, -6)
    head:SetScript("OnEnter", function(self)
        if mode == "plan" and focusID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if not pcall(GameTooltip.SetItemByID, GameTooltip, focusID) then GameTooltip:Hide() end
        end
    end)
    head:SetScript("OnLeave", function() GameTooltip:Hide() end)
    head:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    head:SetScript("OnClick", function(_, button)
        if mode ~= "plan" or not focusID then return end
        if ShiftDown() then
            SearchAH(ItemName(focusID, Writ(focusID).name))
        elseif ControlDown() then
            local info = Writ(focusID)
            SearchAH(ItemName(info.wants, info.wantsName))
        elseif button == "RightButton" then
            db.plan[focusID] = (not db.plan[focusID]) or nil
            RefreshPlanner()
        end
    end)
    f.head = head

    -- Filter
    f.onlyBox = CreateCheckbox(f, "Only listed or in bags", function() return db.onlyAvailable end, function(v)
        db.onlyAvailable = v
        RefreshOptions()
        RefreshPlanner()
    end, "On: only writs on the auction house now (from your last search) or in your bags.\n" ..
        "Off: every writ for this continent.")
    f.onlyBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -122)
    f.scrollText = CreateText(f, 10, TEXT_DIM, "RIGHT")
    f.scrollText:SetPoint("TOPRIGHT", f, "TOPRIGHT", -14, -126)

    -- Rows
    local list = CreateFrame("Frame", nil, f)
    list:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -146)
    list:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    list:SetHeight(VISIBLE_ROWS * ROW_H)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
        scrollOffset = scrollOffset - delta * 3
        LayoutRows(f)
    end)
    f.list = list
    f.rows = {}
    for i = 1, VISIBLE_ROWS do
        local r = CreateFrame("Button", nil, list)
        r:SetHeight(ROW_H - 2)
        r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        r.bg, r.border = AddBackdrop(r, ROW_BG, PANEL_BORDER)
        r.check = CreateFrame("Button", nil, r)
        r.check:SetSize(14, 14)
        r.check:SetPoint("LEFT", r, "LEFT", 6, 0)
        AddBackdrop(r.check, WIDGET_BG, WIDGET_BORDER)
        r.checkMark = r.check:CreateTexture(nil, "ARTWORK")
        r.checkMark:SetPoint("TOPLEFT", r.check, "TOPLEFT", 3, -3)
        r.checkMark:SetPoint("BOTTOMRIGHT", r.check, "BOTTOMRIGHT", -3, 3)
        SetTexColor(r.checkMark, ACCENT)
        r.check:SetScript("OnClick", function()
            local e = r.entry
            if e and e.info and not e.alt then
                db.plan[e.info.id] = (not db.plan[e.info.id]) or nil
                RefreshPlanner()
            end
        end)
        r.check:SetScript("OnEnter", function(self) ShowTooltip(self, "Add to or remove from your trip.") end)
        r.check:SetScript("OnLeave", function() GameTooltip:Hide() end)
        r.icon = r:CreateTexture(nil, "ARTWORK")
        r.icon:SetSize(22, 22)
        r.icon:SetPoint("LEFT", r.check, "RIGHT", 6, 0)
        r.cost = CreateText(r, 11, TEXT_MAIN, "RIGHT")
        r.cost:SetPoint("RIGHT", r, "RIGHT", -6, 0)
        r.title = CreateText(r, 12, TEXT_MAIN)
        r.sub = CreateText(r, 10, TEXT_DIM)
        r.sub:SetPoint("BOTTOMLEFT", r.icon, "BOTTOMRIGHT", 6, -1)
        r.sub:SetPoint("RIGHT", r.cost, "LEFT", -6, 0)
        r:SetScript("OnClick", function(self, button) Safe(RowClicked, self, button) end)
        r:SetScript("OnEnter", function(self)
            local e = self.entry
            if not e or e.header then return end
            SetTexColor(self.border, ACCENT)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if not pcall(GameTooltip.SetItemByID, GameTooltip, e.info.id) then GameTooltip:SetText(e.info.name) end
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Click: plan around this writ", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
            if not e.alt then
                GameTooltip:AddLine("Right-click: add to / remove from your trip", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
            end
            GameTooltip:AddLine("Shift-click: search the AH for the writ", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
            GameTooltip:AddLine("Ctrl-click: search the AH for the item", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
            GameTooltip:Show()
        end)
        r:SetScript("OnLeave", function(self)
            SetTexColor(self.border, PANEL_BORDER)
            GameTooltip:Hide()
        end)
        r:Hide()
        f.rows[i] = r
    end
    f.empty = CreateText(f, 12, TEXT_DIM, "CENTER")
    f.empty:SetPoint("TOP", list, "TOP", 0, -40)
    if f.empty.SetWordWrap then f.empty:SetWordWrap(true) end

    -- Trip summary and actions
    f.summary = CreateText(f, 11, TEXT_MAIN)
    f.summary:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 44)
    f.summary:SetPoint("RIGHT", f, "RIGHT", -14, 0)

    local scan = CreateFlatButton(f, "Scan writs", 84, 22)
    scan:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 12)
    scan.tooltip = "Search the auction house for \"" .. WRIT_SEARCH .. "\" and remember which writs are listed and their prices.\n" ..
        "Any search you do yourself that shows writs is remembered too."
    scan:SetScript("OnClick", function() Safe(ScanWrits) end)
    f.scanButton = scan
    local way = CreateFlatButton(f, "Waypoints", 84, 22)
    way:SetPoint("LEFT", scan, "RIGHT", 6, 0)
    way.tooltip = "Set a waypoint for every customer in your trip (TomTom if you have it), and list the stops in chat."
    way:SetScript("OnClick", function()
        Safe(function()
            local infos = PlannedInfos()
            if #infos == 0 and focusID then infos = { Writ(focusID) } end
            if #infos == 0 then Print("nothing planned yet.") return end
            AddWaypoints(infos)
        end)
    end)
    f.wayButton = way
    local shop = CreateFlatButton(f, "Shopping list", 96, 22)
    shop:SetPoint("LEFT", way, "RIGHT", 6, 0)
    shop.tooltip = "Make an Auctionator shopping list called \"" .. SHOPPING_LIST_NAME ..
        "\" with the writs in your trip that you don't have yet and the items they ask for (minus what you have).\n" ..
        "It replaces the list from last time."
    shop:SetScript("OnClick", function() Safe(MakeShoppingList, PlannedInfos()) end)
    f.shopButton = shop
    local clear = CreateFlatButton(f, "Clear", 56, 22)
    clear:SetPoint("LEFT", shop, "RIGHT", 6, 0)
    clear.tooltip = "Empty your trip."
    clear:SetScript("OnClick", function()
        db.plan = {}
        RefreshPlanner()
    end)
    f.clearButton = clear
    local opts = CreateFlatButton(f.titleBar, "Options", 64, 20)
    opts:SetPoint("RIGHT", f.closeButton, "LEFT", -6, 0)
    opts.tooltip = "Tooltip, filter and minimap options."
    opts:SetScript("OnClick", function() OpenOptions() end)

    function f:Refresh()
        for _, t in ipairs(self.tabs) do
            local active = t.key == mode
            SetTexColor(t.borderTex, active and ACCENT or PANEL_BORDER)
            t.restColor = active and ACCENT or PANEL_BORDER
            t.label:SetTextColor(unpack(active and ACCENT or TEXT_MAIN))
        end
        self.onlyBox:SetShown(mode == "plan")
        self.onlyBox:Refresh()
        FocusHeader(self)
        LayoutRows(self)
        local infos, total, unpriced = PlannedSummary()
        if #infos > 0 then
            self.summary:SetText("Trip: " .. #infos .. (#infos == 1 and " writ, " or " writs, ") .. Money(total) ..
                (unpriced > 0 and (C_DIM .. " (+" .. unpriced .. " not fully priced)|r") or "") ..
                C_DIM .. "   right-click rows to add|r")
        else
            self.summary:SetText(C_DIM .. "Tick writs (or right-click them) to build a trip.|r")
        end
        SetButtonEnabled(self.scanButton, AHFrame() ~= nil)
        SetButtonEnabled(self.shopButton, AuctionatorAPI() ~= nil and #infos > 0)
        SetButtonEnabled(self.clearButton, #infos > 0)
    end
    f:SetScript("OnShow", function(self) Safe(self.Refresh, self) end)
    return f
end

local function GetPlanner()
    if not planner then planner = CreatePlanner() end
    return planner
end

RefreshPlanner = function()
    if planner and planner:IsShown() then Safe(planner.Refresh, planner) end
end

local function OpenPlanner(id, newMode)
    local f = GetPlanner()
    if id then focusID = id end
    if newMode then mode = newMode end
    scrollOffset = 0
    DockPlanner(f)
    if f:IsShown() then RefreshPlanner() else f:Show() end
end

local function TogglePlanner()
    local f = GetPlanner()
    if f:IsShown() then f:Hide() else OpenPlanner() end
end

-------------------------------------------------------------------------------
-- Options window and Settings page
-------------------------------------------------------------------------------
local function CreateOptions()
    local version = GetVersion()
    local f = CreateWindow("CraftsmansWritsPlannerOptions", 440, 356, "optionsPosition", -240, 40,
        "Options" .. (version and ("   v" .. version) or ""))
    local controls = {}
    local function Track(c) controls[#controls + 1] = c; return c end
    local function DbCheck(label, key, x, y, tooltip, after)
        local cb = CreateCheckbox(f, label, function() return db[key] end, function(v)
            db[key] = v
            if after then after() end
            RefreshOptions()
            RefreshPlanner()
        end, tooltip)
        cb:SetPoint("TOPLEFT", f, "TOPLEFT", x, y)
        return Track(cb)
    end

    CreateSectionHeader(f, "Tooltip", -46)
    DbCheck("Show planner info on writs", "tooltip", 16, -64,
        "Add the customer, the item, its price and nearby writs when you hover a Craftsman's Writ.")
    DbCheck("Show in combat", "showInCombat", 260, -64, "Off: the extra lines are left out while you're in combat.")
    local near = CreateSlider(f, "Same-zone writs named", 0, 8, 1, function(v) return tostring(v) end,
        function() return db.tooltipNearby end, function(v) db.tooltipNearby = v end,
        "How many writs for the same zone the tooltip lists by name.")
    near:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -92)
    Track(near)

    CreateSectionHeader(f, "Planning", -142)
    DbCheck("Skip hard-to-reach customers", "hideHard", 16, -160,
        "Don't recommend writs whose customer stands in a town of the other faction.\n" ..
        "Their tooltip still says where they are.")
    DbCheck("Open beside the auction house", "autoOpen", 240, -160,
        "Open the planner next to the auction house whenever you visit it.")
    DbCheck("Count my bank", "countBank", 16, -182,
        "Count writs and items in your bank as well as your bags.")
    local hours = CreateSlider(f, "Listings count as current for", 1, 48, 1,
        function(v) return v .. (v == 1 and " hour" or " hours") end,
        function() return db.listingHours end, function(v) db.listingHours = v; RefreshPlanner() end,
        "After this long, a writ seen on the auction house no longer counts as listed.\nPress Scan writs to refresh.")
    hours:SetPoint("TOPLEFT", f, "TOPLEFT", 240, -180)
    Track(hours)

    CreateSectionHeader(f, "General", -232)
    DbCheck("Minimap button", "showMinimap", 16, -250,
        "Show the planner button on the minimap.\nYou can also type /writs minimap.",
        function() UpdateMinimapButton() end)
    local win = CreateFlatButton(f, "Planner", 90, 22)
    win:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -280)
    win.tooltip = "Open the planner (/writs)."
    win:SetScript("OnClick", function() OpenPlanner() end)
    local learn = CreateFlatButton(f, "Learn from quests", 120, 22)
    learn:SetPoint("LEFT", win, "RIGHT", 8, 0)
    learn.tooltip = "Read the writ quests in your quest log for item counts and unknown customers (/writs learn)."
    learn:SetScript("OnClick", function() SlashCmdList.CRAFTSMANSWRITSPLANNER("learn") end)
    local reset = CreateFlatButton(f, "Reset positions", 110, 22)
    reset:SetPoint("LEFT", learn, "RIGHT", 8, 0)
    reset.tooltip = "Put both windows back in their starting places (the planner docks to the auction house again)."
    reset:SetScript("OnClick", function() SlashCmdList.CRAFTSMANSWRITSPLANNER("reset") end)

    f.footer = CreateText(f, 10, TEXT_DIM)
    f.footer:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 12)
    f.footer:SetText("/writs help for commands   ·   item prices come from Auctionator")

    function f:Refresh()
        for _, c in ipairs(controls) do c:Refresh() end
    end
    f:SetScript("OnShow", function(self) self:Refresh() end)
    return f
end

RefreshOptions = function()
    if options and options:IsShown() then options:Refresh() end
end

OpenOptions = function()
    if not options then options = CreateOptions() end
    options:Show()
end

local function ToggleOptions()
    if not options then options = CreateOptions() end
    options:SetShown(not options:IsShown())
end

local function RegisterSettingsPage()
    local panel = CreateFrame("Frame")
    panel.name = ADDON_TITLE
    local title = CreateText(panel, 16, ACCENT)
    title:SetPoint("TOPLEFT", panel, "TOPLEFT", 16, -16)
    title:SetText(ADDON_TITLE)
    local desc = CreateText(panel, 12, TEXT_MAIN)
    desc:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -10)
    if desc.SetWordWrap then desc:SetWordWrap(true) end
    desc:SetText("Hover a Craftsman's Writ to see its customer and which other writs deliver nearby.\n" ..
        "Click one in the auction house list, or Alt-click it anywhere, to plan a trip around it.\n\n" ..
        "All settings are in the planner's Options window. You can also type /writs.")
    local function CloseSettings()
        if not InCombat() and HideUIPanel then
            if SettingsPanel and SettingsPanel:IsShown() then
                pcall(HideUIPanel, SettingsPanel)
            elseif InterfaceOptionsFrame and InterfaceOptionsFrame:IsShown() then
                pcall(HideUIPanel, InterfaceOptionsFrame)
            end
        end
    end
    local open = CreateFlatButton(panel, "Open Options", 120, 24)
    open:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -14)
    open:SetScript("OnClick", function() CloseSettings(); OpenOptions() end)
    local win = CreateFlatButton(panel, "Planner", 120, 24)
    win:SetPoint("LEFT", open, "RIGHT", 8, 0)
    win:SetScript("OnClick", function() CloseSettings(); OpenPlanner() end)
    if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
        Settings.RegisterAddOnCategory(Settings.RegisterCanvasLayoutCategory(panel, ADDON_TITLE))
    elseif InterfaceOptions_AddCategory then
        InterfaceOptions_AddCategory(panel)
    end
end

-------------------------------------------------------------------------------
-- Minimap button (Keyring and other collectors pick up *MinimapButton with .icon)
-------------------------------------------------------------------------------
local minimapButton

local function PositionMinimapButton()
    local angle = math.rad(db.minimapAngle)
    local radius = (Minimap:GetWidth() or 140) / 2 + 10
    minimapButton:ClearAllPoints()
    minimapButton:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function CreateMinimapButton()
    if not Minimap or minimapButton then return end
    local b = CreateFrame("Button", "CraftsmansWritsPlannerMinimapButton", Minimap)
    b:SetSize(31, 31)
    b:SetFrameStrata("MEDIUM")
    b:SetFrameLevel(8)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:RegisterForDrag("LeftButton")
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    bg:SetSize(20, 20)
    bg:SetPoint("TOPLEFT", b, "TOPLEFT", 7, -5)
    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetTexture(MEDIA .. "icon")
    icon:SetSize(18, 18)
    icon:SetPoint("TOPLEFT", b, "TOPLEFT", 7, -6)
    b.icon = icon
    local border = b:CreateTexture(nil, "OVERLAY")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0)

    b:SetScript("OnClick", function(_, button)
        if button == "RightButton" then ToggleOptions() else TogglePlanner() end
    end)
    b:SetScript("OnDragStart", function(self)
        self:SetScript("OnUpdate", function()
            local mx, my = Minimap:GetCenter()
            local cx, cy = GetCursorPosition()
            local scale = Minimap:GetEffectiveScale()
            if mx and cx then
                db.minimapAngle = math.deg(math.atan2(cy / scale - my, cx / scale - mx)) % 360
                PositionMinimapButton()
            end
        end)
    end)
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine(ADDON_TITLE, ACCENT[1], ACCENT[2], ACCENT[3])
        local ok, rows = pcall(CarriedWrits)
        if ok then
            GameTooltip:AddLine(#rows .. (#rows == 1 and " writ" or " writs") .. " in your bags", 1, 1, 1)
        end
        local okP, infos = pcall(PlannedInfos)
        if okP and #infos > 0 then GameTooltip:AddLine(#infos .. " in your trip", 1, 1, 1) end
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Left-click: planner", 1, 1, 1)
        GameTooltip:AddLine("Right-click: options", 1, 1, 1)
        GameTooltip:AddLine("Drag: move this button", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    minimapButton = b
end

UpdateMinimapButton = function()
    if not minimapButton then return end
    if db.showMinimap then
        PositionMinimapButton()
        minimapButton:Show()
    else
        minimapButton:Hide()
    end
end

-------------------------------------------------------------------------------
-- Clicks: auction house rows and Alt-click on any writ
-------------------------------------------------------------------------------
local ahHooked = false

local function HookAuctionHouse()
    if ahHooked then return end
    local f = rawget(_G, "AuctionHouseFrame")
    if type(f) ~= "table" or type(f.SelectBrowseResult) ~= "function" then return end
    ahHooked = true
    hooksecurefunc(f, "SelectBrowseResult", function(_, result)
        Safe(function()
            local id = Field(Field(result, "itemKey"), "itemID")
            if IsWrit(id) then OpenPlanner(id, "plan") end
        end)
    end)
end

local function HookModifiedClicks()
    if type(hooksecurefunc) ~= "function" or type(rawget(_G, "HandleModifiedItemClick")) ~= "function" then return end
    hooksecurefunc("HandleModifiedItemClick", function(link)
        Safe(function()
            if not AltDown() then return end
            local id = LinkItemID(link)
            if IsWrit(id) then OpenPlanner(id, "plan") end
        end)
    end)
end

-------------------------------------------------------------------------------
-- Slash commands
-------------------------------------------------------------------------------
local initialized = false

local function Mark(v)
    if v == true then return C_GOOD .. "yes|r" end
    if v == false then return C_BAD .. "no|r" end
    return C_DIM .. tostring(v) .. "|r"
end

local function PrintStatus()
    local build = GetBuildInfo and select(1, GetBuildInfo()) or "?"
    Print("status (client " .. tostring(build) .. ", addon " .. tostring(GetVersion() or "?") .. ")")
    local located, learnedQty = 0, 0
    for _, id in ipairs(WRIT_IDS) do
        local info = Writ(id)
        if info.located then located = located + 1 end
        if info.qty then learnedQty = learnedQty + 1 end
    end
    print("  Writs known: " .. #WRIT_IDS .. ", customers located: " .. located .. ", item counts learned: " .. learnedQty)
    print("  Auctionator: " .. Mark(AuctionatorAPI() ~= nil) .. "   TomTom: " .. Mark(type(rawget(_G, "TomTom")) == "table") ..
        "   Questie zones: " .. Mark(type(rawget(_G, "QuestieLoader")) == "table"))
    local listed, newest = 0, nil
    for _, l in pairs(Listings()) do
        if l[2] > 0 then listed = listed + 1 end
        if not newest or l[3] > newest then newest = l[3] end
    end
    print("  AH listings remembered on " .. RealmKey() .. ": " .. listed ..
        (newest and ("   last seen " .. Ago(math.max(0, Now() - newest))) or ""))
    print("  Tooltip hook: " .. Mark(hookMode) .. "   AH click hook: " .. Mark(ahHooked) ..
        "   faction: " .. tostring(PlayerFaction()))
    print("  In bags: " .. #CarriedWrits() .. " writs   in trip: " .. #PlannedInfos())
end

local function PrintList()
    local rows = CarriedWrits()
    if #rows == 0 then
        Print("no Craftsman's Writs in your bags.")
        return
    end
    Print("writs in your bags:")
    for _, r in ipairs(rows) do
        local i = r.info
        print("  " .. i.wantsName .. (i.qty and (" x" .. i.qty) or "") .. ": " ..
            (i.located and ((i.customer or "?") .. ", " .. i.zone .. " " .. Coords(i.x, i.y)) or "customer unknown") ..
            "  " .. CostText(r.cost))
    end
end

local function PrintHelp()
    Print("commands:")
    print("  /writs - open or close the planner")
    print("  /writs mine - the planner's My writs page")
    print("  /writs options - open the options window")
    print("  /writs list - print the writs in your bags and where they go")
    print("  /writs scan - search the auction house for writs (at the AH)")
    print("  /writs waypoints - waypoints for every writ in your trip")
    print("  /writs shop - Auctionator shopping list for your trip")
    print("  /writs learn - read item counts and customers from your quest log")
    print("  /writs status - what the addon can see on this client")
    print("  /writs minimap - show or hide the minimap button")
    print("  /writs reset - reset window positions")
    print("  Alt-click any writ (bags, chat, AH) to plan a trip around it.")
end

SLASH_CRAFTSMANSWRITSPLANNER1 = "/writs"
SLASH_CRAFTSMANSWRITSPLANNER2 = "/cwp"
SLASH_CRAFTSMANSWRITSPLANNER3 = "/writplanner"
SlashCmdList.CRAFTSMANSWRITSPLANNER = function(msg)
    if not initialized then
        Print("still loading, try again in a moment.")
        return
    end
    local line = string.lower((msg or ""):match("^%s*(.-)%s*$"))
    local cmd = line:match("^(%S*)")
    if cmd == "" then
        TogglePlanner()
    elseif cmd == "mine" or cmd == "bags" then
        OpenPlanner(nil, "mine")
    elseif cmd == "options" or cmd == "config" or cmd == "settings" then
        OpenOptions()
    elseif cmd == "list" then
        PrintList()
    elseif cmd == "scan" then
        if ScanWrits() then OpenPlanner() end
    elseif cmd == "waypoints" or cmd == "way" then
        local infos = PlannedInfos()
        if #infos == 0 then
            for _, r in ipairs(CarriedWrits()) do infos[#infos + 1] = r.info end
        end
        if #infos == 0 then Print("nothing planned and no writs in your bags.") else AddWaypoints(infos) end
    elseif cmd == "shop" then
        MakeShoppingList(PlannedInfos())
    elseif cmd == "learn" then
        local n = LearnFromQuestLog()
        Print(n > 0 and ("learned " .. n .. (n == 1 and " new thing" or " new things") .. " from your quest log.")
            or "nothing new in your quest log. Right-click a writ to read it, then try again.")
        RefreshPlanner()
    elseif cmd == "status" then
        PrintStatus()
    elseif cmd == "minimap" then
        db.showMinimap = not db.showMinimap
        UpdateMinimapButton()
        RefreshOptions()
        Print(db.showMinimap and "minimap button shown." or "minimap button hidden. Type /writs minimap to bring it back.")
    elseif cmd == "reset" then
        db.windowPosition, db.optionsPosition = nil, nil
        if planner then DockPlanner(planner) end
        if options then ApplyFramePosition(options, "optionsPosition", "CENTER", -240, 40) end
        Print("window positions reset.")
    else
        PrintHelp()
    end
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local pending = {}

local function TryRegister(event)
    return (pcall(eventFrame.RegisterEvent, eventFrame, event))
end

-- Runs fn once, `delay` seconds after the last request with the same key.
local function Debounce(key, delay, fn)
    if pending[key] then return end
    pending[key] = true
    C_Timer.After(delay, function()
        pending[key] = nil
        Safe(fn)
    end)
end

local function Initialize()
    LoadSaved()
    HookTooltips()
    HookModifiedClicks()
    HookAuctionHouse()
    for _, e in ipairs({ "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "ADDON_LOADED", "AUCTION_HOUSE_SHOW",
        "AUCTION_HOUSE_CLOSED", "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
        "QUEST_ACCEPTED", "QUEST_LOG_UPDATE", "PLAYER_LOGOUT" }) do
        TryRegister(e)
    end
    Safe(RegisterSettingsPage)
    Safe(CreateMinimapButton)
    Safe(UpdateMinimapButton)
    initialized = true
end

local handlers = {
    BAG_UPDATE_DELAYED = function()
        Debounce("bags", 0.5, function()
            SaveCharacterWrits()
            RefreshPlanner()
        end)
    end,
    ADDON_LOADED = function(name)
        if name == "Blizzard_AuctionHouseUI" then HookAuctionHouse() end
    end,
    AUCTION_HOUSE_SHOW = function()
        HookAuctionHouse()
        if db.autoOpen then C_Timer.After(0, function() Safe(OpenPlanner) end) else RefreshPlanner() end
    end,
    AUCTION_HOUSE_CLOSED = function()
        scanning = false
        if planner and planner:IsShown() and db.autoOpen and not db.windowPosition then
            planner:Hide()
        else
            RefreshPlanner()
        end
    end,
    AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = function()
        if ReadBrowseResults() > 0 or not scanning then Debounce("ah", 0.3, RefreshPlanner) end
    end,
    AUCTION_HOUSE_BROWSE_RESULTS_ADDED = function()
        if ReadBrowseResults() > 0 then Debounce("ah", 0.3, RefreshPlanner) end
    end,
    QUEST_ACCEPTED = function(a, b)
        local questID = IsNumber(b) and b or a -- (questID) on new clients, (logIndex, questID) on old ones
        if IsNumber(questID) and WRIT_BY_QUEST[questID] then
            C_Timer.After(1, function()
                Safe(function()
                    if LearnFromQuest(questID) then RefreshPlanner() end
                end)
            end)
        end
    end,
    QUEST_LOG_UPDATE = function()
        Debounce("questlog", 2, function()
            if LearnFromQuestLog() > 0 then RefreshPlanner() end
        end)
    end,
    PLAYER_ENTERING_WORLD = function()
        Debounce("bags", 2, SaveCharacterWrits)
        if not db.hinted then
            db.hinted = true
            C_Timer.After(5, function()
                Print("ready. Hover a Craftsman's Writ to see where it goes; /writs opens the planner.")
            end)
        end
    end,
    PLAYER_LOGOUT = function() SaveCharacterWrits() end,
}

eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:SetScript("OnEvent", function(_, event, ...)
    if event == "PLAYER_LOGIN" then
        local ok, err = pcall(Initialize)
        if not ok then Print("failed to load: " .. tostring(err)) end
        return
    end
    if not initialized then return end
    local handler = handlers[event]
    if handler then Safe(handler, ...) end
end)

-- For the feature tests (not used by the addon itself).
ns.Writ, ns.Companions, ns.Cost, ns.Reachable, ns.CarriedWrits = Writ, Companions, Cost, Reachable, CarriedWrits
ns.AddWritLines, ns.ReadBrowseResults, ns.LearnFromQuest, ns.AltWrits = AddWritLines, ReadBrowseResults, LearnFromQuest, AltWrits
ns.OpenPlanner, ns.MakeShoppingList, ns.AddWaypoints = OpenPlanner, MakeShoppingList, AddWaypoints
ns.Listing = Listing
