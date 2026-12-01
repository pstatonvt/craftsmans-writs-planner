local ADDON_NAME, ns = ...

-- Craftsman's Writs Planner: hover or click a Craftsman's Writ and see which other writs deliver
-- to customers on the same continent, so you can buy a batch and hand them all in on one trip.
--
-- How writs work: buy a writ, buy or craft the item it asks for, and deliver both to the
-- customer marked on your map. Data.lua (generated from QuestieDB by tools/gen_data.py) knows
-- each writ's item and customer. What nobody's data has (how many items a writ wants, and 13
-- customers) is learned in game: counts from the quest log when you read a writ, customers'
-- places from the map marker and, exactly, from where you stand when you hand one in.
--
-- Client notes (Forever, 12.x engine): the auction house is the modern C_AuctionHouse one and is
-- throttled. Nothing here needs combat; every client read goes through pcall and secret checks.

local UI = ns.UI
local ADDON_TITLE = UI.TITLE
local ACCENT, DANGER, GOOD = UI.ACCENT, UI.DANGER, UI.GOOD
local PANEL_BORDER, ROW_BG, ROW_PLANNED = UI.PANEL_BORDER, UI.ROW_BG, UI.ROW_PLANNED
local WIDGET_BG, WIDGET_BORDER = UI.WIDGET_BG, UI.WIDGET_BORDER
local TEXT_MAIN, TEXT_DIM = UI.TEXT_MAIN, UI.TEXT_DIM
local C_ACCENT, C_DIM, C_GOOD, C_BAD = UI.C_ACCENT, UI.C_DIM, UI.C_GOOD, UI.C_BAD
local SetTexColor, AddBackdrop, CreateText = UI.SetTexColor, UI.AddBackdrop, UI.CreateText
local ShowTooltip, CreateFlatButton, SetButtonEnabled = UI.ShowTooltip, UI.CreateFlatButton, UI.SetButtonEnabled

local WRIT_ICON = "Interface\\Icons\\INV_Scroll_03"
local WRIT_PREFIX = "Craftsman's Writ: "
local WRIT_SEARCH = "Craftsman's Writ"
local TOWN_RADIUS = 5        -- map units around a faction-only flight master or inn
local SCAN_TIMEOUT = 20      -- seconds before an unfinished writ scan is abandoned
local CACHE_SECONDS = 2      -- grouping results are reused this long unless something changed
local LISTING_KEEP_DAYS = 7  -- older remembered listings are dropped at login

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

-- What was learned in game: item counts, and where customers stand when Questie doesn't know.
-- src is "turnin" (where you stood handing it in: exact) or "marker" (the quest's map marker).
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
                e.src = (l.src == "turnin") and "turnin" or "marker"
                if type(l.who) == "string" and l.who ~= "" then e.who = l.who:sub(1, 60) end
            end
            if next(e) then out[id] = e end
        end
    end
    return out
end

-- Auction house listings per realm and faction: [key][writ id] = { price, quantity, time seen }.
local function SanitizeListings(t, now)
    local out = {}
    if type(t) ~= "table" then return out end
    for key, list in pairs(t) do
        if type(key) == "string" and type(list) == "table" then
            local clean = {}
            for id, l in pairs(list) do
                if type(id) == "number" and ns.WRITS[id] and type(l) == "table" and IsNumber(l[1]) and IsNumber(l[2])
                    and IsNumber(l[3]) and (not now or now - l[3] < LISTING_KEEP_DAYS * 86400) then
                    clean[id] = { math.max(0, l[1]), math.max(0, l[2]), l[3] }
                end
            end
            if next(clean) then out[key:sub(1, 80)] = clean end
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

-- Writs handed in today, per character: [name-realm] = { [writ id] = time the daily reset clears it }.
-- Writs are daily quests, so this backs up the game's own "completed today" flag.
local function SanitizeDone(t, now)
    local out, n = {}, 0
    if type(t) ~= "table" then return out end
    for key, list in pairs(t) do
        if n >= MAX_CHARS then break end
        if type(key) == "string" and type(list) == "table" then
            local clean = {}
            for id, untilT in pairs(list) do
                if type(id) == "number" and ns.WRITS[id] and IsNumber(untilT)
                    and (not now or (untilT > now and untilT <= now + 90000)) then
                    clean[id] = untilT
                end
            end
            if next(clean) then
                out[key:sub(1, 60)] = clean
                n = n + 1
            end
        end
    end
    return out
end

local function SanitizeDB(d, now)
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
    d.listings = SanitizeListings(d.listings, now)
    d.chars = SanitizeChars(d.chars)
    d.done = SanitizeDone(d.done, now)
    if type(d.hinted) ~= "boolean" then d.hinted = nil end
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

local function Pack(ok, ...)
    return ok, select("#", ...), { ... }
end

-- fn(...)'s results, or nil when fn is missing, raises, or returns any secret value.
-- Keeps every result, including ones after a nil.
local function Call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, n, res = Pack(pcall(fn, ...))
    if not ok then return nil end
    for i = 1, n do
        if IsSecret(res[i]) then return nil end
    end
    return unpack(res, 1, n)
end

local function InCombat()
    return Call(InCombatLockdown) and true or false
end

local function Now()
    local t = Call(time)
    return IsNumber(t) and t or 0
end

local function Clock()
    local t = Call(GetTime)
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
    local n = Call(C_Item and C_Item.GetItemCount, id, withBank)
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

-- "x5", or "x?" while the count hasn't been learned.
local function QtyTag(info)
    return info.qty and ("x" .. info.qty) or "x?"
end

-------------------------------------------------------------------------------
-- Change tracking: grouping results are cached until bags, listings or settings change
-------------------------------------------------------------------------------
local dataVersion = 0
local function Invalidate() dataVersion = dataVersion + 1 end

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
        info.customer = learned.who
        info.mapID = learned.map
        info.x, info.y = learned.x, learned.y
        info.zone = learned.zone
        info.cont = learned.cont
        info.learnedSpot = learned.src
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
                if dx * dx + dy * dy <= TOWN_RADIUS * TOWN_RADIUS then
                    return false, "the customer is in a " .. t[2] .. " town (next to " .. t[1] .. ")"
                end
            end
        end
    end
    return true
end

local function FactionName(id)
    local data = Call(C_Reputation and C_Reputation.GetFactionDataByID, id)
    local name = Field(data, "name")
    if type(name) == "string" and name ~= "" then return name end
    name = Call(GetFactionInfoByID, id)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

-- "75 Azeroth Commerce Authority reputation", only for the faction the player's side earns.
local function RewardText(info)
    if not info.rep or #info.rep == 0 then return nil end
    local faction = PlayerFaction()
    local parts = {}
    for _, r in ipairs(info.rep) do
        local side = ns.REP_SIDE and ns.REP_SIDE[r[1]]
        if not side or not faction or side == faction then
            local name = FactionName(r[1])
            parts[#parts + 1] = r[2] .. " " .. (name and (name .. " reputation") or "reputation")
        end
    end
    if #parts == 0 then return nil end
    return table.concat(parts, ", ")
end

-------------------------------------------------------------------------------
-- Auction house listings (our record of writ searches, per realm and faction)
-------------------------------------------------------------------------------
local function ListingKey()
    local realm = Call(GetRealmName)
    realm = (type(realm) == "string" and realm ~= "") and realm or "?"
    return realm .. "-" .. (PlayerFaction() or "?")
end

local function Listings()
    local key = ListingKey()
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

-- Price to buy the writ: our listing first, then Auctionator's last price.
local function WritPrice(id)
    local p, n = Listing(id)
    if p then return p end
    if n == 0 then return nil end
    return AuctionatorPrice(id)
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
-- Daily hand-ins: every writ is a daily quest (Questie's questFlags 4096), so each character
-- can hand each writ in once per day
-------------------------------------------------------------------------------
-- Seconds until the daily quest reset, or nil when the client doesn't say.
local function ResetIn()
    local s = Call(GetQuestResetTime)
    if IsNumber(s) and s > 0 and s <= 90000 then return s end
    return nil
end

-- "in 5h 12m" until the daily reset, or nil when unknown.
local function ResetText()
    local s = ResetIn()
    if not s then return nil end
    local h, m = math.floor(s / 3600), math.floor((s % 3600) / 60)
    if h > 0 then return "in " .. h .. "h " .. m .. "m" end
    return "in " .. math.max(1, m) .. "m"
end

-- Handed in today on this character? The game's own flag first, then our record of the hand-in.
local function DoneToday(id)
    local w = ns.WRITS[id]
    if not w or not db then return false end
    local flagged = Call(C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted, w[1])
    if flagged == nil then flagged = Call(IsQuestFlaggedCompleted, w[1]) end
    if flagged == true then return true end
    local key = CharKey()
    local mine = key and db.done[key]
    local untilT = mine and mine[id]
    return untilT ~= nil and untilT > Now()
end

-- A writ was handed in: remember it until the daily reset and take it out of the trip.
local function RecordHandIn(questID)
    local id = WRIT_BY_QUEST[questID]
    if not id then return false end
    db.plan[id] = nil
    local s, key = ResetIn(), CharKey()
    if s and key then
        db.done[key] = db.done[key] or {}
        db.done[key][id] = Now() + s
    end
    Invalidate()
    return true
end

-------------------------------------------------------------------------------
-- Costing a writ
-------------------------------------------------------------------------------
-- What it costs to finish `writs` copies of one writ (default 1): the writ itself unless you
-- have it, plus the items still needed. `stock` (optional, itemID -> count left) shares what you
-- own between several writs that want the same item.
-- Fields: writCost, itemUnit, qty, qtyKnown, have, need, itemCost, total, complete, ready.
local function Cost(info, opts)
    opts = opts or {}
    local writs = opts.writs or 1
    local have
    if opts.stock then
        if opts.stock[info.wants] == nil then opts.stock[info.wants] = Owned(info.wants) end
        have = opts.stock[info.wants]
    else
        have = Owned(info.wants)
    end
    local r = { have = have, qtyKnown = info.qty ~= nil }
    r.qty = (info.qty or 1) * writs
    r.need = math.max(0, r.qty - have)
    if opts.stock then opts.stock[info.wants] = math.max(0, have - r.qty) end
    r.itemUnit = AuctionatorPrice(info.wants)
    r.itemCost = (r.need == 0) and 0 or (r.itemUnit and r.itemUnit * r.need or nil)
    local ownedWrit = opts.ownedWrit
    if ownedWrit == nil then ownedWrit = Owned(info.id) > 0 end
    r.writCost = ownedWrit and 0 or WritPrice(info.id)
    r.complete = r.writCost ~= nil and r.itemCost ~= nil and r.qtyKnown
    r.ready = r.writCost == 0 and r.need == 0 and r.qtyKnown
    r.total = (r.writCost or 0) + (r.itemCost or 0)
    return r
end

-- Unknown item counts are priced as one item and marked "+?".
local function CostText(c)
    if c.ready then return C_GOOD .. "ready|r" end
    if c.writCost == 0 and c.need == 0 then return C_DIM .. "have " .. c.have .. ", count ?|r" end
    if c.total == 0 and not c.complete then return C_DIM .. "no price|r" end
    return Money(c.total) .. (c.complete and "" or (C_DIM .. " +?|r"))
end

-------------------------------------------------------------------------------
-- Grouping: which writs go well with this one
-------------------------------------------------------------------------------
local companionCache = {}

-- Other writs whose customers are on the same continent as `focus`. Same zone first, then zones
-- with the most candidates, then by customer. Each entry: { info, reach, why, avail, count, cost }.
-- opts.all ignores the "only listed or owned" filter; opts.cheap leaves out `cost` (the tooltip
-- only needs counts). Writs handed in today get `done` and go last in their zone. Also returns
-- the number of entries per zone (not counting done ones) and the done ones per zone.
-- Results are cached briefly.
local function Companions(focus, opts)
    opts = opts or {}
    if not focus or not focus.located or focus.cont == nil then return {}, {} end
    local key = focus.id .. (opts.all and "a" or "") .. (opts.cheap and "c" or "")
    local hit = companionCache[key]
    if hit and hit.version == dataVersion and Clock() - hit.time < CACHE_SECONDS then
        return hit.list, hit.perZone, hit.doneZone
    end
    local out, perZone, doneZone = {}, {}, {}
    local faction = PlayerFaction()
    local onlyAvailable = db.onlyAvailable and not opts.all
    for _, id in ipairs(WRIT_IDS) do
        if id ~= focus.id then
            local info = Writ(id)
            if info.located and info.cont == focus.cont then
                local reach, why = Reachable(info, faction)
                local keep = reach or not db.hideHard
                local avail, n
                if keep then
                    avail, n = Availability(id)
                    if onlyAvailable and avail ~= "owned" and avail ~= "listed" then keep = false end
                end
                if keep then
                    local e = { info = info, reach = reach, why = why, avail = avail, count = n, done = DoneToday(id) }
                    if not opts.cheap then e.cost = Cost(info, { ownedWrit = avail == "owned" }) end
                    out[#out + 1] = e
                    local counts = e.done and doneZone or perZone
                    counts[info.zone] = (counts[info.zone] or 0) + 1
                end
            end
        end
    end
    table.sort(out, function(a, b)
        local az, bz = a.info.zone == focus.zone, b.info.zone == focus.zone
        if az ~= bz then return az end
        if a.info.zone ~= b.info.zone then
            local na, nb = perZone[a.info.zone] or 0, perZone[b.info.zone] or 0
            if na ~= nb then return na > nb end
            return a.info.zone < b.info.zone
        end
        if a.done ~= b.done then return b.done end
        if a.info.customer ~= b.info.customer then
            return (a.info.customer or "") < (b.info.customer or "")
        end
        return a.info.wantsName < b.info.wantsName
    end)
    companionCache[key] = { version = dataVersion, time = Clock(), list = out, perZone = perZone, doneZone = doneZone }
    return out, perZone, doneZone
end

-- Writs in your bags (and bank), grouped by continent then zone. Items you own are shared out
-- so two writs never count the same stack, and carrying two of a writ costs two lots of items.
local function CarriedWrits()
    local rows = {}
    for _, id in ipairs(WRIT_IDS) do
        local n = Owned(id)
        if n > 0 then rows[#rows + 1] = { info = Writ(id), count = n } end
    end
    table.sort(rows, function(a, b)
        local ca, cb = a.info.cont or 99, b.info.cont or 99
        if ca ~= cb then return ca < cb end
        local za, zb = a.info.zone or "~", b.info.zone or "~"
        if za ~= zb then return za < zb end
        return a.info.wantsName < b.info.wantsName
    end)
    local stock = {}
    for _, r in ipairs(rows) do
        r.cost = Cost(r.info, { ownedWrit = true, writs = r.count, stock = stock })
    end
    return rows
end

local function PlannedInfos()
    local out = {}
    for _, id in ipairs(WRIT_IDS) do
        if db.plan[id] and not DoneToday(id) then out[#out + 1] = Writ(id) end
    end
    return out
end

-- The planned writs with costs that share what you own. Returns infos, costs, total, unpriced.
local function PlannedCosts()
    local infos, costs, stock = PlannedInfos(), {}, {}
    local total, unpriced = 0, 0
    for i, info in ipairs(infos) do
        local c = Cost(info, { stock = stock })
        costs[i] = c
        total = total + c.total
        if not c.complete then unpriced = unpriced + 1 end
    end
    return infos, costs, total, unpriced
end

-------------------------------------------------------------------------------
-- Maps
-------------------------------------------------------------------------------
-- Continent index (0 Eastern Kingdoms, 1 Kalimdor) by UI map ID, with the names as a fallback.
local CONTINENT_BY_MAP = { [1415] = 0, [1414] = 1, [13] = 0, [12] = 1 }
local CONTINENT_BY_NAME = {}
for i, name in pairs(ns.CONTINENTS) do CONTINENT_BY_NAME[name] = i end

local function MapInfo(mapID)
    return Call(C_Map and C_Map.GetMapInfo, mapID)
end

local function ContinentOfMap(mapID)
    local guard = 0
    while IsNumber(mapID) and mapID > 0 and guard < 10 do
        guard = guard + 1
        if CONTINENT_BY_MAP[mapID] then return CONTINENT_BY_MAP[mapID] end
        local info = MapInfo(mapID)
        if type(info) ~= "table" then return nil end
        local name, mapType = Field(info, "name"), Field(info, "mapType")
        if mapType == 2 then return type(name) == "string" and CONTINENT_BY_NAME[name] or nil end
        mapID = Field(info, "parentMapID")
    end
    return nil
end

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
        for m = 1, 5000 do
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

-------------------------------------------------------------------------------
-- Learning from the quest log and from handing writs in
-------------------------------------------------------------------------------
local function LearnCount(questID, id, info, entry)
    local objectives = Call(C_QuestLog and C_QuestLog.GetQuestObjectives, questID)
    if type(objectives) ~= "table" then return false end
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
    if pick and entry.qty ~= math.floor(pick.required) then
        entry.qty = math.floor(pick.required)
        return true
    end
    return false
end

-- The quest's next map marker. Only for customers Questie doesn't know, and never over a spot
-- learned at hand-in (the marker can point at a boat or portal on the way).
local function LearnMarker(questID, info, entry)
    if info.located and not info.learnedSpot then return false end
    if entry.src == "turnin" then return false end
    local mapID, x, y = Call(C_QuestLog and C_QuestLog.GetNextWaypoint, questID)
    if not (IsNumber(mapID) and mapID > 0 and IsNumber(x) and IsNumber(y) and x > 0 and y > 0) then return false end
    local zone = Field(MapInfo(mapID), "name")
    if type(zone) ~= "string" then return false end
    if entry.map == mapID and math.abs((entry.x or 0) - x * 100) < 0.5 and math.abs((entry.y or 0) - y * 100) < 0.5 then
        return false
    end
    entry.map, entry.x, entry.y, entry.zone, entry.src = mapID, x * 100, y * 100, zone, "marker"
    entry.cont = ContinentOfMap(mapID)
    return true
end

local function LearnFromQuest(questID)
    local id = WRIT_BY_QUEST[questID]
    if not id then return false end
    local info = Writ(id)
    local entry = db.learned[id] or {}
    local a = LearnCount(questID, id, info, entry)
    local b = LearnMarker(questID, info, entry)
    if next(entry) then db.learned[id] = entry end
    if a or b then Invalidate() end
    return a or b
end

local function LearnFromQuestLog()
    local n = Call(C_QuestLog and C_QuestLog.GetNumQuestLogEntries)
    if not IsNumber(n) then return 0 end
    local learned = 0
    for i = 1, math.min(n, 200) do
        local questID = Field(Call(C_QuestLog.GetInfo, i), "questID")
        if IsNumber(questID) and WRIT_BY_QUEST[questID] and LearnFromQuest(questID) then
            learned = learned + 1
        end
    end
    return learned
end

-- Handing a writ in: where you stand is where the customer is. Exact, so it replaces a marker.
local function LearnHandIn(questID)
    local id = WRIT_BY_QUEST[questID]
    if not id then return false end
    local info = Writ(id)
    if info.located and not info.learnedSpot then return false end
    local entry = db.learned[id] or {}
    if entry.src == "turnin" then return false end
    local mapID = Call(C_Map and C_Map.GetBestMapForUnit, "player")
    if not IsNumber(mapID) then return false end
    local pos = Call(C_Map.GetPlayerMapPosition, mapID, "player")
    local x, y
    if type(pos) == "table" and type(pos.GetXY) == "function" then x, y = Call(pos.GetXY, pos) end
    if not (IsNumber(x) and IsNumber(y) and x > 0 and y > 0) then return false end
    local zone = Field(MapInfo(mapID), "name")
    if type(zone) ~= "string" then return false end
    local who = Call(UnitName, "npc")
    if type(who) ~= "string" or who == "" then who = Call(UnitName, "target") end
    entry.map, entry.x, entry.y, entry.zone, entry.src = mapID, x * 100, y * 100, zone, "turnin"
    entry.cont = ContinentOfMap(mapID)
    entry.who = (type(who) == "string" and who ~= "") and who or nil
    db.learned[id] = entry
    Invalidate()
    return true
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
local placedThisSession = {}

-- Waypoints for every writ in `infos` (one per customer). Skips ones already placed.
-- Returns placed, already set, without a map.
local function AddWaypoints(infos)
    local tomtom = rawget(_G, "TomTom")
    local hasTomTom = type(tomtom) == "table" and type(tomtom.AddWaypoint) == "function"
    local seen, lines = {}, {}
    local placed, already, noMap = 0, 0, 0
    local firstStop
    for _, info in ipairs(infos) do
        if info.located then
            local key = (info.customer or info.name) .. "@" .. info.zone
            if not seen[key] then
                seen[key] = true
                firstStop = firstStop or info
                lines[#lines + 1] = (info.customer or info.wantsName) .. ": " .. info.zone .. " " .. Coords(info.x, info.y)
                if hasTomTom then
                    local mapID = MapFor(info)
                    local title = (info.customer or "Writ customer") .. " (" .. info.wantsName .. ")"
                    local x, y = info.x / 100, info.y / 100
                    if not mapID then
                        noMap = noMap + 1
                    elseif placedThisSession[key] or (type(tomtom.WaypointExists) == "function"
                        and Call(tomtom.WaypointExists, tomtom, mapID, x, y, title)) then
                        already = already + 1
                    elseif pcall(tomtom.AddWaypoint, tomtom, mapID, x, y,
                        { title = title, persistent = false, minimap = true, world = true }) then
                        placedThisSession[key] = true
                        placed = placed + 1
                    end
                end
            end
        end
    end
    if not hasTomTom and firstStop then
        -- No TomTom: the game's own map pin for the first stop; every stop is listed in chat.
        local mapID = MapFor(firstStop)
        local point = mapID and Call(UiMapPoint and UiMapPoint.CreateFromCoordinates, mapID, firstStop.x / 100, firstStop.y / 100)
        if point and C_Map and type(C_Map.SetUserWaypoint) == "function" and pcall(C_Map.SetUserWaypoint, point) then
            Call(C_SuperTrack and C_SuperTrack.SetSuperTrackedUserWaypoint, true)
            placed = 1
        else
            noMap = 1
        end
    end
    if #lines == 0 then
        Print("none of these writs has a known customer yet.")
        return 0, 0, 0
    end
    local summary
    if hasTomTom then
        summary = placed .. " TomTom " .. (placed == 1 and "waypoint" or "waypoints") .. " added" ..
            (already > 0 and (", " .. already .. " already set") or "") ..
            (noMap > 0 and (", " .. noMap .. " without a map (see the list)") or "")
    else
        summary = placed == 1 and "map pin set on the first stop (install TomTom for one per stop)" or
            "couldn't set a map pin; here are the stops"
    end
    Print(summary .. ":")
    for _, l in ipairs(lines) do print("  " .. l) end
    return placed, already, noMap
end

-------------------------------------------------------------------------------
-- Auction house: scanning for writs and showing searches
-------------------------------------------------------------------------------
local RefreshPlanner

local function AHFrame()
    local f = rawget(_G, "AuctionHouseFrame")
    if type(f) == "table" and f.IsShown and f:IsShown() then return f end
    return nil
end

-- Shows the auction house results for `text`: in Auctionator's Shopping tab when it is loaded
-- (Auctionator draws its own tabs over Blizzard's), otherwise in the Blizzard search box.
local function ShowSearch(text)
    if not AHFrame() then
        Print("open the auction house first.")
        return false
    end
    local api = AuctionatorAPI()
    if api and type(api.MultiSearchExact) == "function" and pcall(api.MultiSearchExact, ADDON_NAME, { text }) then
        return true
    end
    local f = AHFrame()
    local bar = f.SearchBar
    local box = bar and bar.SearchBox
    if not api and type(f.SetDisplayMode) == "function" and rawget(_G, "AuctionHouseFrameDisplayMode") then
        pcall(f.SetDisplayMode, f, AuctionHouseFrameDisplayMode.Buy)
    end
    if box and box.SetText then pcall(box.SetText, box, text) end
    if bar and type(bar.StartSearch) == "function" and pcall(bar.StartSearch, bar) then return true end
    Print("couldn't start the search: type \"" .. text .. "\" in the search box instead.")
    return false
end

-- Our own writ scan: a browse query with no filters, sent directly (so the category and filters
-- you have selected don't matter). Any other search sent meanwhile cancels it, it gives up after
-- SCAN_TIMEOUT seconds, and it waits for the AH's throttle between requests.
local scan               -- { token, sent, found = { [id] = true } } while a scan runs
local scanToken = 0
local sendingOwnQuery = false
local whenThrottleReady  -- function waiting for AUCTION_HOUSE_THROTTLED_SYSTEM_READY

local function ThrottleReady()
    return Call(C_AuctionHouse and C_AuctionHouse.IsThrottledMessageSystemReady) ~= false
end

local function WhenReady(fn)
    if ThrottleReady() then
        fn()
    else
        whenThrottleReady = fn
    end
end

local function EndScan(message)
    scan = nil
    whenThrottleReady = nil
    if message then Print(message) end
    Invalidate()
    RefreshPlanner()
end

local function ScanWrits()
    if not AHFrame() then
        Print("open the auction house first.")
        return false
    end
    local send = C_AuctionHouse and C_AuctionHouse.SendBrowseQuery
    if type(send) ~= "function" then
        Print("this client can't search the auction house for addons. Search for \"" .. WRIT_SEARCH ..
            "\" yourself: the writs it shows are remembered.")
        return false
    end
    scanToken = scanToken + 1
    local token = scanToken
    scan = { token = token, found = {} }
    WhenReady(function()
        if not scan or scan.token ~= token then return end
        sendingOwnQuery = true
        local ok, err = pcall(send, { searchString = WRIT_SEARCH, sorts = {}, filters = {}, itemClassFilters = {} })
        sendingOwnQuery = false
        if ok then
            scan.sent = true
        else
            EndScan("the auction house refused the search: " .. tostring(err))
        end
    end)
    C_Timer.After(SCAN_TIMEOUT, function()
        if scan and scan.token == token then
            EndScan("the writ scan didn't finish, so no writ was marked as sold out. Try again in a moment.")
        end
    end)
    Print("scanning the auction house for writs...")
    return true
end

-- Any browse query we didn't send ourselves means the results are no longer our scan's.
local function OnBrowseQuerySent()
    if scan and not sendingOwnQuery then
        scan = nil
        whenThrottleReady = nil
    end
end

local function CountKeys(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- Reads writs out of whatever the browse list shows (your own searches count too). When our scan
-- has all its results, writs it didn't find are marked gone, but only if it found at least one.
local function ReadBrowseResults()
    local results = Call(C_AuctionHouse and C_AuctionHouse.GetBrowseResults)
    if type(results) ~= "table" then return 0 end
    local listings, now = Listings(), Now()
    local n = 0
    for _, r in ipairs(results) do
        local id = Field(Field(r, "itemKey"), "itemID")
        if IsWrit(id) then
            local price, qty = Field(r, "minPrice"), Field(r, "totalQuantity")
            if IsNumber(price) and IsNumber(qty) then
                listings[id] = { price, qty, now }
                if scan and scan.sent then scan.found[id] = true end
                n = n + 1
            end
        end
    end
    if n > 0 then Invalidate() end
    if scan and scan.sent then
        local full = Call(C_AuctionHouse.HasFullBrowseResults)
        if full == false then
            local token = scan.token
            WhenReady(function()
                if scan and scan.token == token then Call(C_AuctionHouse.RequestMoreBrowseResults) end
            end)
        elseif full == true then
            local count = CountKeys(scan.found)
            if count > 0 then
                for _, id in ipairs(WRIT_IDS) do
                    if not scan.found[id] and listings[id] then listings[id] = { listings[id][1], 0, now } end
                end
                EndScan("found " .. count .. " different writs on the auction house.")
            else
                EndScan("no writs found on the auction house. Earlier listings are kept until they expire.")
            end
        end
        -- full == nil: can't tell yet; the timeout ends the scan if nothing more arrives.
    end
    return n
end

-------------------------------------------------------------------------------
-- Tooltip
-------------------------------------------------------------------------------
local hookMode = "none"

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
            (info.learnedSpot == "marker" and (C_DIM .. " from the map marker|r") or ""), TEXT_MAIN, true)
    else
        TT(tt, "Customer: not in Questie's data yet. Read the writ (right-click it) or hand one in " ..
            "and the addon learns where it goes.", TEXT_DIM, true)
    end
    if DoneToday(id) then
        local when = ResetText()
        TT(tt, "Handed in today on this character. You can hand it in again " ..
            (when and ("after the daily reset, " .. when) or "after the daily reset") .. ".", DANGER, true)
    end
    local c = Cost(info)
    local itemPart
    if c.need == 0 and c.qtyKnown then
        itemPart = C_GOOD .. "you have enough|r"
    elseif c.itemUnit then
        itemPart = Money(c.itemUnit) .. C_DIM .. " each|r" ..
            (c.have > 0 and (C_DIM .. " (have " .. c.have .. ")|r") or "")
    else
        itemPart = C_DIM .. "no price|r" .. (c.have > 0 and (C_DIM .. " (have " .. c.have .. ")|r") or "")
    end
    tt:AddDoubleLine("Wants: " .. QtyTag(info) .. " " .. ItemName(info.wants, info.wantsName), itemPart,
        TEXT_MAIN[1], TEXT_MAIN[2], TEXT_MAIN[3], 1, 1, 1)
    if not info.qty then TT(tt, "How many: learned when you read the writ.", TEXT_DIM) end
    local reward = RewardText(info)
    if reward then TT(tt, "Reward: " .. reward, GOOD, true) end
    local reach, why = Reachable(info)
    if not reach then TT(tt, "Hard to reach: " .. why .. ".", DANGER, true) end

    if info.located and info.cont ~= nil then
        local list = Companions(info, { all = true, cheap = true })
        local sameZone, listed, owned, open = 0, 0, 0, 0
        for _, e in ipairs(list) do
            if not e.done then
                open = open + 1
                if e.info.zone == info.zone then sameZone = sameZone + 1 end
                if e.avail == "listed" then listed = listed + 1 elseif e.avail == "owned" then owned = owned + 1 end
            end
        end
        local contName = ns.CONTINENTS[info.cont] or "this continent"
        TT(tt, open .. " other writs deliver in " .. contName .. ": " .. sameZone .. " in " .. info.zone ..
            (listed > 0 and (", " .. C_GOOD .. listed .. " listed now|r") or "") ..
            (owned > 0 and (", " .. owned .. " in your bags") or ""), TEXT_MAIN, true)
        local shown = 0
        for _, e in ipairs(list) do
            if shown >= db.tooltipNearby or e.info.zone ~= info.zone or e.done then break end
            shown = shown + 1
            local tag
            if e.avail == "owned" then
                tag = C_GOOD .. "have|r"
            elseif e.avail == "listed" then
                tag = Money(WritPrice(e.info.id) or 0)
            else
                tag = C_DIM .. "-|r"
            end
            tt:AddDoubleLine("   " .. e.info.wantsName .. C_DIM .. "  " .. (e.info.customer or "") .. "|r", tag,
                TEXT_MAIN[1], TEXT_MAIN[2], TEXT_MAIN[3], 1, 1, 1)
        end
    elseif info.located then
        TT(tt, "Continent unknown, so it can't be grouped yet.", TEXT_DIM)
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
    if AddWritLines(tt, id) and tt.IsShown and tt:IsShown() then tt:Show() end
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
        if ok then
            hookMode = "TooltipDataProcessor"
            return
        end
    end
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
-- Shopping list (Auctionator)
-------------------------------------------------------------------------------
local SHOPPING_LIST_NAME = "Craftsman's Writs"

local function MakeShoppingList()
    local api = AuctionatorAPI()
    if not api or type(api.CreateShoppingList) ~= "function" or type(api.ConvertToSearchString) ~= "function" then
        Print("making a shopping list needs Auctionator.")
        return false
    end
    local infos, costs = PlannedCosts()
    if #infos == 0 then
        Print("nothing planned yet: tick some writs in the planner first.")
        return false
    end
    local strings, parts, items, order = {}, {}, {}, {}
    local unknownCounts = 0
    local function Add(name, qty)
        local ok, s = pcall(api.ConvertToSearchString, ADDON_NAME, { searchString = name, isExact = true, quantity = qty })
        if ok and type(s) == "string" then
            strings[#strings + 1] = s
            parts[#parts + 1] = qty .. " " .. name
        end
    end
    for i, info in ipairs(infos) do
        if Owned(info.id) == 0 then Add(ItemName(info.id, info.name), 1) end
        local c = costs[i]
        if not c.qtyKnown then unknownCounts = unknownCounts + 1 end
        if c.need > 0 then
            if not items[info.wants] then
                items[info.wants] = { name = ItemName(info.wants, info.wantsName), qty = 0 }
                order[#order + 1] = items[info.wants]
            end
            items[info.wants].qty = items[info.wants].qty + c.need
        end
    end
    for _, it in ipairs(order) do Add(it.name, it.qty) end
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
    if unknownCounts > 0 then
        Print(unknownCounts .. (unknownCounts == 1 and " writ's" or " writs'") .. " item count isn't known yet, " ..
            "so the list has one of each. Read the writ to learn how many it wants.")
    end
    return true
end

-------------------------------------------------------------------------------
-- Planner window
-------------------------------------------------------------------------------
-- Layout (pixels). The list must end above the trip summary, which ends above the buttons.
local WIN_W, WIN_H = 400, 600
local LIST_TOP = 146
local VISIBLE_ROWS, ROW_H, HEADER_H = 13, 30, 20
local SUMMARY_BOTTOM, BUTTONS_BOTTOM, BUTTON_H = 44, 12, 22
local LIST_W = WIN_W - 24
local ROW_TEXT_LEFT = 54  -- check 6+14, gap 6, icon 22, gap 6
local HEAD_TEXT_LEFT = 47 -- icon 5+34, gap 8
ns.LAYOUT = { winH = WIN_H, listTop = LIST_TOP, listH = VISIBLE_ROWS * ROW_H, summaryBottom = SUMMARY_BOTTOM,
    buttonsTop = BUTTONS_BOTTOM + BUTTON_H }

local planner, options
local focusID          -- the writ the "Plan" view is built around
local mode = "plan"    -- "plan" or "mine"
local scrollOffset = 0
local openedByAH = false
local RefreshOptions, UpdateMinimapButton, OpenOptions

-- The list the window shows: section headers and writ rows.
local function BuildEntries()
    local entries = {}
    if mode == "mine" then
        local lastZone
        for _, r in ipairs(CarriedWrits()) do
            local zone = r.info.zone or "Location unknown"
            if zone ~= lastZone then
                local cont = r.info.cont and ns.CONTINENTS[r.info.cont]
                entries[#entries + 1] = { header = zone .. (cont and (C_DIM .. "  " .. cont .. "|r") or "") }
                lastZone = zone
            end
            entries[#entries + 1] = { info = r.info, cost = r.cost, avail = "owned", count = r.count, reach = true,
                done = DoneToday(r.info.id) }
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
    local list, perZone, doneZone = Companions(focus)
    local lastZone
    for _, e in ipairs(list) do
        if e.info.zone ~= lastZone then
            local n, d = perZone[e.info.zone] or 0, doneZone[e.info.zone] or 0
            entries[#entries + 1] = { header = e.info.zone .. C_DIM .. "  " .. n .. (n == 1 and " writ" or " writs") ..
                (d > 0 and (", " .. d .. " done today") or "") ..
                (e.info.zone == focus.zone and ", same zone" or "") .. "|r" }
            lastZone = e.info.zone
        end
        entries[#entries + 1] = e
    end
    return entries
end

local function FocusHeader(f)
    local planMode = mode ~= "mine"
    f.focusCaption:SetShown(planMode)
    f.focusHint:SetShown(planMode and focusID ~= nil)
    f.focusClear:SetShown(planMode and focusID ~= nil)
    if not planMode then
        local rows = CarriedWrits()
        local total, unpriced = 0, 0
        for _, r in ipairs(rows) do
            total = total + (r.cost.itemCost or 0)
            if not r.cost.complete and not r.cost.ready then unpriced = unpriced + 1 end
        end
        f.focusIcon:SetTexture(WRIT_ICON)
        f.focusTitle:SetText(#rows .. (#rows == 1 and " writ" or " writs") .. " in your bags")
        f.focusSub:SetText(#rows > 0 and ("Items still to buy: " .. Money(total) ..
            (unpriced > 0 and (C_DIM .. " +? (" .. unpriced .. " not fully known)|r") or "")) or
            "Buy a writ, then hover or Alt-click it to plan a trip.")
        f.focusCost:SetText("")
        return
    end
    local focus = focusID and Writ(focusID)
    if not focus then
        f.focusIcon:SetTexture(WRIT_ICON)
        f.focusTitle:SetText("No writ picked yet")
        f.focusSub:SetText("Click a writ in the auction house list, or Alt-click one.")
        f.focusCost:SetText("")
        return
    end
    RequestItem(focus.id)
    f.focusIcon:SetTexture(ItemIcon(focus.id))
    f.focusTitle:SetText(focus.wantsName .. C_DIM .. "  " .. QtyTag(focus) .. "|r")
    if focus.located then
        local reach = Reachable(focus)
        f.focusSub:SetText((focus.customer and (focus.customer .. ", ") or "") .. focus.zone .. " " ..
            Coords(focus.x, focus.y) .. (reach and "" or ("  " .. C_BAD .. "hard to reach|r")) ..
            (DoneToday(focus.id) and ("  " .. C_BAD .. "done today|r") or ""))
    else
        f.focusSub:SetText(C_DIM .. "Customer not known yet: read the writ or hand one in.|r" ..
            (DoneToday(focus.id) and ("  " .. C_BAD .. "done today|r") or ""))
    end
    f.focusCost:SetText(CostText(Cost(focus)))
end

local function UpdateRow(r, e)
    r.entry = e
    if e.header then
        r.bg:Hide(); r.border:Hide()
        r.icon:Hide(); r.check:Hide(); r.sub:Hide(); r.cost:Hide()
        r.title:ClearAllPoints()
        r.title:SetPoint("LEFT", r, "LEFT", 4, 0)
        r.title:SetWidth(LIST_W - 8)
        r.title:SetFont(UI.FONT, 10, "")
        r.title:SetTextColor(ACCENT[1], ACCENT[2], ACCENT[3])
        r.title:SetText(e.header)
        r:SetHeight(HEADER_H - 2)
        return
    end
    r.bg:Show(); r.border:Show(); r.icon:Show(); r.sub:Show(); r.cost:Show()
    r:SetHeight(ROW_H - 2)
    local info = e.info
    local planned = db.plan[info.id] and not e.alt and not e.done
    SetTexColor(r.bg, planned and ROW_PLANNED or ROW_BG)
    r.check:SetShown(not e.alt and not e.done)
    r.checkMark:SetShown(planned and true or false)

    if e.alt then
        r.cost:SetText("")
    elseif e.done then
        r.cost:SetText(C_BAD .. "done today|r")
    elseif e.avail == "owned" then
        r.cost:SetText(e.cost.ready and (C_GOOD .. "ready|r") or (C_GOOD .. "have writ|r  " .. CostText(e.cost)))
    elseif e.avail == "listed" then
        r.cost:SetText(CostText(e.cost))
    else
        r.cost:SetText(C_DIM .. "not listed|r" .. (e.cost and e.cost.complete and ("  " .. CostText(e.cost)) or ""))
    end
    local textW = math.max(60, LIST_W - ROW_TEXT_LEFT - 12 - math.ceil(r.cost:GetStringWidth() or 0))

    r.title:ClearAllPoints()
    r.title:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 6, 1)
    r.title:SetWidth(textW)
    r.title:SetFont(UI.FONT, 12, "")
    local tc = ((e.reach == false) or e.alt or e.done) and TEXT_DIM or TEXT_MAIN
    r.title:SetTextColor(tc[1], tc[2], tc[3])
    RequestItem(info.id)
    r.icon:SetTexture(ItemIcon(info.id))
    r.title:SetText(info.wantsName .. C_DIM .. " " .. QtyTag(info) .. "|r" ..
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
    if e.done then
        local when = ResetText()
        sub = sub .. (when and ("  " .. C_DIM .. "· resets " .. when .. "|r") or "")
    end
    r.sub:SetWidth(textW)
    r.sub:SetText(sub)
end

local function EmptyText(f)
    if mode == "mine" then
        return "No writs in your bags" .. (next(db.chars) and " or on other characters" or "") .. "."
    end
    if not focusID then
        return "Hover a writ to see its customer.\nClick one in the auction house list (or Alt-click\nany writ) to plan a trip around it."
    end
    local focus = Writ(focusID)
    if not focus.located then
        return "This writ's customer isn't known yet,\nso there's nothing to group it with.\nRead the writ, or hand one in, to learn it."
    end
    if focus.cont == nil then
        return "This customer's continent isn't known,\nso there's nothing to group it with yet."
    end
    if db.onlyAvailable then
        return "No other writs for this continent are listed\nor in your bags. Press \"Scan writs\" at the\nauction house, or untick \"Only listed\"."
    end
    return "No other writs deliver on this continent."
end

-- Places the visible rows from the entries built by the last Refresh (scrolling only lands here).
local function LayoutRows(f)
    local entries = f.entries or {}
    local maxOffset = math.max(0, #entries - VISIBLE_ROWS)
    scrollOffset = math.max(0, math.min(scrollOffset, maxOffset))
    local y = 0
    for i = 1, VISIBLE_ROWS do
        local r, e = f.rows[i], entries[i + scrollOffset]
        if e then
            UpdateRow(r, e)
            r:ClearAllPoints()
            r:SetPoint("TOPLEFT", f.list, "TOPLEFT", 0, -y)
            r:SetPoint("TOPRIGHT", f.list, "TOPRIGHT", 0, -y)
            y = y + (e.header and HEADER_H or ROW_H)
            r:Show()
        else
            r.entry = nil
            r:Hide()
        end
    end
    f.empty:SetShown(#entries == 0)
    if #entries == 0 then f.empty:SetText(EmptyText(f)) end
    f.scrollText:SetText(#entries > VISIBLE_ROWS and
        ((scrollOffset + 1) .. "-" .. math.min(#entries, scrollOffset + VISIBLE_ROWS) .. " of " .. #entries) or "")
end

local function TogglePlanned(id)
    if not db.plan[id] and DoneToday(id) then
        local info, when = Writ(id), ResetText()
        Print("you've already handed in " .. (info and info.wantsName or "that writ") ..
            " today on this character. It can go in a trip again after the daily reset" ..
            (when and (", " .. when) or "") .. ".")
        return
    end
    db.plan[id] = (not db.plan[id]) or nil
    RefreshPlanner()
end

local function RowClicked(r, button)
    local e = r.entry
    if not e or e.header then return end
    local info = e.info
    if ShiftDown() then
        ShowSearch(ItemName(info.id, info.name))
    elseif ControlDown() then
        ShowSearch(ItemName(info.wants, info.wantsName))
    elseif button == "RightButton" then
        if not e.alt then TogglePlanned(info.id) end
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
        UI.ApplyFramePosition(f, "windowPosition", "CENTER", 260, 40)
    end
end

local function CreatePlanner()
    local version = (function()
        local v = Call((C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata, ADDON_NAME, "Version")
        return type(v) == "string" and v or nil
    end)()
    local f = UI.CreateWindow("CraftsmansWritsPlannerWindow", WIN_W, WIN_H, "windowPosition", 260, 40,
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
    head:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -75)
    head:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -75)
    head:SetHeight(42)
    -- Says what the box is: the writ the list below is grouped around.
    f.focusCaption = CreateText(f, 9, ACCENT)
    f.focusCaption:SetPoint("BOTTOMLEFT", head, "TOPLEFT", 1, 2)
    f.focusCaption:SetText("PLANNING AROUND")
    f.focusHint = CreateText(f, 9, TEXT_DIM, "RIGHT")
    f.focusHint:SetPoint("BOTTOMRIGHT", head, "TOPRIGHT", -1, 2)
    f.focusHint:SetText("click another writ to change it")
    AddBackdrop(head, ROW_BG, PANEL_BORDER)
    f.focusIcon = head:CreateTexture(nil, "ARTWORK")
    f.focusIcon:SetSize(34, 34)
    f.focusIcon:SetPoint("LEFT", head, "LEFT", 5, 0)
    f.focusCost = CreateText(head, 12, TEXT_MAIN, "RIGHT")
    f.focusCost:SetPoint("TOPRIGHT", head, "TOPRIGHT", -8, -6)
    f.focusTitle = CreateText(head, 13, ACCENT)
    f.focusTitle:SetPoint("TOPLEFT", f.focusIcon, "TOPRIGHT", 8, -2)
    f.focusTitle:SetWidth(LIST_W - HEAD_TEXT_LEFT - 90)
    f.focusSub = CreateText(head, 10, TEXT_DIM)
    f.focusSub:SetPoint("BOTTOMLEFT", f.focusIcon, "BOTTOMRIGHT", 8, 2)
    f.focusSub:SetWidth(LIST_W - HEAD_TEXT_LEFT - 30)
    -- Small x: go back to "No writ picked yet"
    local unpick = CreateFlatButton(head, "x", 16, 16)
    unpick:SetPoint("BOTTOMRIGHT", head, "BOTTOMRIGHT", -4, 4)
    unpick.tooltip = "Stop planning around this writ.\nClick any writ (here, in the auction house list, " ..
        "or Alt-click one) to pick another."
    unpick:SetScript("OnClick", function()
        focusID, scrollOffset = nil, 0
        GameTooltip:Hide()
        RefreshPlanner()
    end)
    f.focusClear = unpick
    head:SetScript("OnEnter", function(self)
        if mode == "plan" and focusID then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if not pcall(GameTooltip.SetItemByID, GameTooltip, focusID) then GameTooltip:SetText(ADDON_TITLE) end
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("The list below is grouped around this writ.", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3], true)
            GameTooltip:AddLine("Click another writ to plan around it instead.", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3], true)
            GameTooltip:AddLine("Right-click: add to / remove from your trip", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
            GameTooltip:AddLine("Shift-click: search the AH for the writ", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
            GameTooltip:AddLine("Ctrl-click: search the AH for the item", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
            GameTooltip:Show()
        end
    end)
    head:SetScript("OnLeave", function() GameTooltip:Hide() end)
    head:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    head:SetScript("OnClick", function(_, button)
        if mode ~= "plan" or not focusID then return end
        local info = Writ(focusID)
        if ShiftDown() then
            ShowSearch(ItemName(focusID, info.name))
        elseif ControlDown() then
            ShowSearch(ItemName(info.wants, info.wantsName))
        elseif button == "RightButton" then
            TogglePlanned(focusID)
        end
    end)
    f.head = head

    -- Filter
    f.onlyBox = UI.CreateCheckbox(f, "Only listed or in bags", function() return db.onlyAvailable end, function(v)
        db.onlyAvailable = v
        Invalidate()
        RefreshOptions()
        RefreshPlanner()
    end, "On: only writs on the auction house now (from your last search) or in your bags.\n" ..
        "Off: every writ for this continent.")
    f.onlyBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -122)
    f.scrollText = CreateText(f, 10, TEXT_DIM, "RIGHT")
    f.scrollText:SetPoint("TOPRIGHT", f, "TOPRIGHT", -14, -126)

    -- Rows
    local list = CreateFrame("Frame", nil, f)
    list:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -LIST_TOP)
    list:SetSize(LIST_W, VISIBLE_ROWS * ROW_H)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, delta)
        scrollOffset = scrollOffset - delta * 3
        Safe(LayoutRows, f)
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
            if e and e.info and not e.alt then TogglePlanned(e.info.id) end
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
        r:SetScript("OnClick", function(self, button) Safe(RowClicked, self, button) end)
        r:SetScript("OnEnter", function(self)
            local e = self.entry
            if not e or e.header then return end
            SetTexColor(self.border, ACCENT)
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            if not pcall(GameTooltip.SetItemByID, GameTooltip, e.info.id) then GameTooltip:SetText(e.info.name) end
            GameTooltip:AddLine(" ")
            GameTooltip:AddLine("Click: plan around this writ", TEXT_DIM[1], TEXT_DIM[2], TEXT_DIM[3])
            if e.done then
                GameTooltip:AddLine("Handed in today: can't be added to a trip until the daily reset",
                    DANGER[1], DANGER[2], DANGER[3], true)
            elseif not e.alt then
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
    f.empty:SetWidth(LIST_W - 20)
    if f.empty.SetWordWrap then f.empty:SetWordWrap(true) end

    -- Trip summary and actions
    f.summary = CreateText(f, 11, TEXT_MAIN)
    f.summary:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, SUMMARY_BOTTOM)
    f.summary:SetWidth(WIN_W - 28)

    local scanB = CreateFlatButton(f, "Scan writs", 84, BUTTON_H)
    scanB:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, BUTTONS_BOTTOM)
    scanB.tooltip = "Search the whole auction house for \"" .. WRIT_SEARCH .. "\" (your category and filters don't " ..
        "matter) and remember which writs are listed and their prices.\nAny search of your own that shows writs is remembered too."
    scanB:SetScript("OnClick", function() Safe(ScanWrits) end)
    f.scanButton = scanB
    local way = CreateFlatButton(f, "Waypoints", 84, BUTTON_H)
    way:SetPoint("LEFT", scanB, "RIGHT", 6, 0)
    way.tooltip = "Set a waypoint for every customer in your trip (TomTom if you have it), and list the stops in chat."
    way:SetScript("OnClick", function()
        Safe(function()
            local infos = PlannedInfos()
            if #infos == 0 and focusID then infos = { Writ(focusID) } end
            if #infos == 0 then Print("nothing planned yet.") return end
            AddWaypoints(infos)
        end)
    end)
    local shop = CreateFlatButton(f, "Shopping list", 96, BUTTON_H)
    shop:SetPoint("LEFT", way, "RIGHT", 6, 0)
    shop.tooltip = "Make an Auctionator shopping list called \"" .. SHOPPING_LIST_NAME ..
        "\" with the writs in your trip that you don't have yet and the items they ask for (minus what you have).\n" ..
        "It replaces the list from last time."
    shop:SetScript("OnClick", function() Safe(MakeShoppingList) end)
    f.shopButton = shop
    local clear = CreateFlatButton(f, "Clear", 56, BUTTON_H)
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
            t.restColor = active and ACCENT or PANEL_BORDER
            SetTexColor(t.borderTex, t.restColor)
            local c = active and ACCENT or TEXT_MAIN
            t.label:SetTextColor(c[1], c[2], c[3])
        end
        self.onlyBox:SetShown(mode == "plan")
        self.onlyBox:Refresh()
        FocusHeader(self)
        self.entries = BuildEntries()
        LayoutRows(self)
        local infos, _, total, unpriced = PlannedCosts()
        if #infos > 0 then
            self.summary:SetText("Trip: " .. #infos .. (#infos == 1 and " writ, " or " writs, ") .. Money(total) ..
                (unpriced > 0 and (C_DIM .. " +? (" .. unpriced .. " not fully known)|r") or ""))
        else
            self.summary:SetText(C_DIM .. "Tick writs (or right-click them) to build a trip.|r")
        end
        SetButtonEnabled(self.scanButton, AHFrame() ~= nil)
        SetButtonEnabled(self.shopButton, AuctionatorAPI() ~= nil and #infos > 0)
        SetButtonEnabled(self.clearButton, #infos > 0)
    end
    f:SetScript("OnShow", function(self) Safe(self.Refresh, self) end)
    f:SetScript("OnHide", function() openedByAH = false end)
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
    local v = Call((C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata, ADDON_NAME, "Version")
    local f = UI.CreateWindow("CraftsmansWritsPlannerOptions", 440, 356, "optionsPosition", -240, 40,
        "Options" .. (type(v) == "string" and ("   v" .. v) or ""))
    local controls = {}
    local function Track(c) controls[#controls + 1] = c; return c end
    local function DbCheck(label, key, x, y, tooltip, after)
        local cb = UI.CreateCheckbox(f, label, function() return db[key] end, function(val)
            db[key] = val
            Invalidate()
            if after then after() end
            RefreshOptions()
            RefreshPlanner()
        end, tooltip)
        cb:SetPoint("TOPLEFT", f, "TOPLEFT", x, y)
        return Track(cb)
    end

    UI.CreateSectionHeader(f, "Tooltip", -46)
    DbCheck("Show planner info on writs", "tooltip", 16, -64,
        "Add the customer, the item, its price and nearby writs when you hover a Craftsman's Writ.")
    DbCheck("Show in combat", "showInCombat", 260, -64, "Off: the extra lines are left out while you're in combat.")
    local near = UI.CreateSlider(f, "Same-zone writs named", 0, 8, 1, function(n) return tostring(n) end,
        function() return db.tooltipNearby end, function(n) db.tooltipNearby = n end,
        "How many writs for the same zone the tooltip lists by name.")
    near:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -92)
    Track(near)

    UI.CreateSectionHeader(f, "Planning", -142)
    DbCheck("Skip hard-to-reach customers", "hideHard", 16, -160,
        "Don't recommend writs whose customer stands in a town of the other faction.\n" ..
        "Their tooltip still says where they are.")
    DbCheck("Open beside the auction house", "autoOpen", 240, -160,
        "Open the planner next to the auction house whenever you visit it, and close it when you leave.")
    DbCheck("Count my bank", "countBank", 16, -182,
        "Count writs and items in your bank as well as your bags.")
    local hours = UI.CreateSlider(f, "Listings count as current for", 1, 48, 1,
        function(n) return n .. (n == 1 and " hour" or " hours") end,
        function() return db.listingHours end, function(n) db.listingHours = n; Invalidate(); RefreshPlanner() end,
        "After this long, a writ seen on the auction house no longer counts as listed.\nPress Scan writs to refresh.")
    hours:SetPoint("TOPLEFT", f, "TOPLEFT", 240, -180)
    Track(hours)

    UI.CreateSectionHeader(f, "General", -232)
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

    local footer = CreateText(f, 10, TEXT_DIM)
    footer:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 16, 12)
    footer:SetText("/writs help for commands   ·   item prices come from Auctionator")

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
        "Click one in the auction house list, or Alt-click it, to plan a trip around it.\n\n" ..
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
    icon:SetTexture(UI.MEDIA .. "icon")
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
local ahHooked, queryHooked = false, false

local function HookAuctionHouse()
    if not queryHooked and type(C_AuctionHouse) == "table" and type(C_AuctionHouse.SendBrowseQuery) == "function" then
        queryHooked = true
        hooksecurefunc(C_AuctionHouse, "SendBrowseQuery", function() Safe(OnBrowseQuerySent) end)
    end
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

-- Alt-click on a writ link (chat, quest rewards, bags away from the AH). At the auction house a
-- bag click (one with an item location) is left alone: Auctionator's default "select for selling"
-- shortcut is Alt-click too, and clicking the writ in the AH list already opens the planner.
local function HookModifiedClicks()
    if type(hooksecurefunc) ~= "function" or type(rawget(_G, "HandleModifiedItemClick")) ~= "function" then return end
    hooksecurefunc("HandleModifiedItemClick", function(link, itemLocation)
        Safe(function()
            if not AltDown() then return end
            if itemLocation ~= nil and AHFrame() then return end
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
    local v = Call((C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata, ADDON_NAME, "Version")
    Print("status (client " .. tostring(build) .. ", addon " .. tostring(v or "?") .. ")")
    local located, learnedQty, learnedSpot = 0, 0, 0
    for _, id in ipairs(WRIT_IDS) do
        local info = Writ(id)
        if info.located then located = located + 1 end
        if info.qty then learnedQty = learnedQty + 1 end
        if info.learnedSpot then learnedSpot = learnedSpot + 1 end
    end
    print("  Writs known: " .. #WRIT_IDS .. ", customers located: " .. located .. " (" .. learnedSpot ..
        " learned in game), item counts learned: " .. learnedQty)
    print("  Auctionator: " .. Mark(AuctionatorAPI() ~= nil) .. "   TomTom: " .. Mark(type(rawget(_G, "TomTom")) == "table") ..
        "   Questie zones: " .. Mark(type(rawget(_G, "QuestieLoader")) == "table"))
    local listed, newest = 0, nil
    for _, l in pairs(Listings()) do
        if l[2] > 0 then listed = listed + 1 end
        if not newest or l[3] > newest then newest = l[3] end
    end
    print("  AH listings remembered for " .. ListingKey() .. ": " .. listed ..
        (newest and ("   last seen " .. Ago(math.max(0, Now() - newest))) or ""))
    print("  Tooltip hook: " .. Mark(hookMode) .. "   AH click hook: " .. Mark(ahHooked) ..
        "   query hook: " .. Mark(queryHooked) .. "   scan running: " .. Mark(scan ~= nil))
    local doneN = 0
    for _, id in ipairs(WRIT_IDS) do
        if DoneToday(id) then doneN = doneN + 1 end
    end
    local when = ResetText()
    print("  Faction: " .. tostring(PlayerFaction()) .. "   in bags: " .. #CarriedWrits() ..
        " writs   in trip: " .. #PlannedInfos())
    print("  Handed in today on this character: " .. doneN .. (when and ("   daily reset " .. when) or ""))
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
        print("  " .. i.wantsName .. " " .. QtyTag(i) .. ": " ..
            (i.located and ((i.customer or "?") .. ", " .. i.zone .. " " .. Coords(i.x, i.y)) or "customer unknown") ..
            "  " .. (DoneToday(i.id) and (C_BAD .. "done today|r") or CostText(r.cost)))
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
    print("  Alt-click a writ (chat, or bags away from the AH) to plan a trip around it.")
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
            for _, r in ipairs(CarriedWrits()) do
                if not DoneToday(r.info.id) then infos[#infos + 1] = r.info end
            end
        end
        if #infos == 0 then Print("nothing planned and no writs in your bags.") else AddWaypoints(infos) end
    elseif cmd == "shop" then
        MakeShoppingList()
    elseif cmd == "learn" then
        local n = LearnFromQuestLog()
        Print(n > 0 and ("learned from " .. n .. (n == 1 and " writ" or " writs") .. " in your quest log.")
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
        if options then UI.ApplyFramePosition(options, "optionsPosition", "CENTER", -240, 40) end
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

-- Runs fn once, `delay` seconds after the first request with the same key.
local function Debounce(key, delay, fn)
    if pending[key] then return end
    pending[key] = true
    C_Timer.After(delay, function()
        pending[key] = nil
        Safe(fn)
    end)
end

local function Initialize()
    if type(CraftsmansWritsPlannerDB) ~= "table" then CraftsmansWritsPlannerDB = {} end
    db = CraftsmansWritsPlannerDB
    SanitizeDB(db, Now())
    ns.db = db
    HookTooltips()
    HookModifiedClicks()
    HookAuctionHouse()
    for _, e in ipairs({ "BAG_UPDATE_DELAYED", "PLAYER_ENTERING_WORLD", "ADDON_LOADED", "AUCTION_HOUSE_SHOW",
        "AUCTION_HOUSE_CLOSED", "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
        "AUCTION_HOUSE_THROTTLED_SYSTEM_READY", "QUEST_ACCEPTED", "QUEST_COMPLETE", "QUEST_TURNED_IN",
        "PLAYER_LOGOUT" }) do
        TryRegister(e)
    end
    Safe(RegisterSettingsPage)
    Safe(CreateMinimapButton)
    Safe(UpdateMinimapButton)
    initialized = true
end

local function LearnLater(questID, delay)
    C_Timer.After(delay, function()
        Safe(function()
            if LearnFromQuest(questID) then RefreshPlanner() end
        end)
    end)
end

local handlers = {
    BAG_UPDATE_DELAYED = function()
        Invalidate()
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
        if db.autoOpen and not (planner and planner:IsShown()) then
            C_Timer.After(0, function()
                Safe(function()
                    OpenPlanner()
                    openedByAH = true
                end)
            end)
        else
            RefreshPlanner()
        end
    end,
    AUCTION_HOUSE_CLOSED = function()
        scan, whenThrottleReady = nil, nil
        if planner and planner:IsShown() and openedByAH then
            planner:Hide()
        else
            RefreshPlanner()
        end
    end,
    AUCTION_HOUSE_BROWSE_RESULTS_UPDATED = function()
        if ReadBrowseResults() > 0 then Debounce("ah", 0.3, RefreshPlanner) end
    end,
    AUCTION_HOUSE_BROWSE_RESULTS_ADDED = function()
        if ReadBrowseResults() > 0 then Debounce("ah", 0.3, RefreshPlanner) end
    end,
    AUCTION_HOUSE_THROTTLED_SYSTEM_READY = function()
        local fn = whenThrottleReady
        whenThrottleReady = nil
        if fn then fn() end
    end,
    QUEST_ACCEPTED = function(a, b)
        local questID = IsNumber(b) and b or a -- (questID) on new clients, (logIndex, questID) on old ones
        if IsNumber(questID) and WRIT_BY_QUEST[questID] then
            -- Objectives can arrive a moment after the quest does.
            LearnLater(questID, 1)
            LearnLater(questID, 4)
        end
    end,
    QUEST_COMPLETE = function()
        -- The reward screen is open: the customer is the "npc" unit and you are standing next to them.
        local questID = Call(GetQuestID)
        if IsNumber(questID) and LearnHandIn(questID) then RefreshPlanner() end
    end,
    QUEST_TURNED_IN = function(questID)
        if not IsNumber(questID) then return end
        local learned = LearnHandIn(questID)
        if RecordHandIn(questID) or learned then RefreshPlanner() end
    end,
    PLAYER_ENTERING_WORLD = function()
        Debounce("bags", 2, SaveCharacterWrits)
        Debounce("questlog", 5, function()
            if LearnFromQuestLog() > 0 then RefreshPlanner() end
        end)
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
ns.Writ, ns.Companions, ns.Cost, ns.CostText, ns.Reachable = Writ, Companions, Cost, CostText, Reachable
ns.CarriedWrits, ns.PlannedCosts, ns.AltWrits, ns.RewardText = CarriedWrits, PlannedCosts, AltWrits, RewardText
ns.AddWritLines, ns.ReadBrowseResults, ns.LearnFromQuest, ns.LearnHandIn = AddWritLines, ReadBrowseResults, LearnFromQuest, LearnHandIn
ns.DoneToday, ns.RecordHandIn = DoneToday, RecordHandIn
ns.OpenPlanner, ns.MakeShoppingList, ns.AddWaypoints, ns.Listing, ns.Call = OpenPlanner, MakeShoppingList, AddWaypoints, Listing, Call
