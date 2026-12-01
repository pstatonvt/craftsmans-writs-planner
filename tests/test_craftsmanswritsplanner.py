"""Feature tests for Craftsman's Writs Planner on the fake WoW client.

Needs lupa (pip install lupa) and the wow-addon skill harness (or set WOW_HARNESS).
Run: python tests/test_craftsmanswritsplanner.py
Passing means the logic works against a fake API (fake Auctionator, auction house, quest log,
maps and TomTom); it does not prove the real client behaves the same.
"""
import os
import re
import sys

from lupa import lua51

try:
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
except Exception:
    pass

HARNESS = os.environ.get("WOW_HARNESS", os.path.expanduser("~/.claude/skills/wow-addon/scripts/wow_harness.lua"))
TOC = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "CraftsmansWritsPlanner.toc")
failures = []
all_errors = []

WISDOM, ALYCE_1, MUGGOL_2, CIRCLET, LESSER_MANA = 264012, 264030, 264021, 264125, 264013
ELIXIR_OF_WISDOM = 3383
WRIT_QUERY = "Craftsman's Writ"

FAKES = r"""
OWN = {}            -- [itemID] = { bags, bank }
PRICES = {}         -- Auctionator prices [itemID] = copper
SHOPPING, MULTISEARCH = nil, nil
ALT, CTRL, SHIFT = false, false, false
TT_CALLBACKS = {}
NOW = 1796000000
time = function() return NOW end
IsAltKeyDown = function() return ALT end
IsControlKeyDown = function() return CTRL end
IsShiftKeyDown = function() return SHIFT end
Enum = { TooltipDataType = { Item = 0 } }
TooltipDataProcessor = { AddTooltipPostCall = function(kind, fn) TT_CALLBACKS[#TT_CALLBACKS + 1] = fn end }
C_Item.GetItemCount = function(id, bank)
    local o = OWN[id]
    if not o then return 0 end
    return (o[1] or 0) + (bank and (o[2] or 0) or 0)
end
Auctionator = { API = { v1 = {
    GetAuctionPriceByItemID = function(caller, id) assert(type(caller) == "string" and caller ~= ""); return PRICES[id] end,
    ConvertToSearchString = function(caller, term) return term.searchString .. "#" .. tostring(term.quantity) end,
    CreateShoppingList = function(caller, name, strings) SHOPPING = { name = name, strings = strings } end,
    MultiSearchExact = function(caller, terms) MULTISEARCH = terms[1] end,
} } }
C_Reputation = { GetFactionDataByID = function(id) return { name = "Faction" .. id } end }

-- Auction house
BROWSE, FULL, MORE_REQUESTS, QUERIES, READY = {}, true, 0, {}, true
C_AuctionHouse = {
    GetBrowseResults = function() return BROWSE end,
    HasFullBrowseResults = function() return FULL end,
    RequestMoreBrowseResults = function() MORE_REQUESTS = MORE_REQUESTS + 1 end,
    SendBrowseQuery = function(q) QUERIES[#QUERIES + 1] = q.searchString end,
    IsThrottledMessageSystemReady = function() return READY end,
}
function MakeAH()
    AuctionHouseFrame = CreateFrame("Frame", "AuctionHouseFrame", UIParent)
    AuctionHouseFrame.SelectBrowseResult = function() end
    AuctionHouseFrame.SearchBar = CreateFrame("Frame", nil, AuctionHouseFrame)
    AuctionHouseFrame.SearchBar.SearchBox = CreateFrame("EditBox", nil, AuctionHouseFrame.SearchBar)
    AuctionHouseFrame.SearchBar.StartSearch = function(self) end
    AuctionHouseFrame:Show()
end
function Listing(id, price, qty) return { itemKey = { itemID = id }, minPrice = price, totalQuantity = qty } end

-- Quest log, quest frame and maps
QUESTS, QUEST_ORDER, QUEST_FRAME_ID, NPC_NAME = {}, {}, nil, nil
C_QuestLog = {
    GetQuestObjectives = function(q) return QUESTS[q] and QUESTS[q].objectives end,
    GetNextWaypoint = function(q) local w = QUESTS[q] and QUESTS[q].waypoint; if w then return w[1], w[2], w[3] end end,
    GetNumQuestLogEntries = function() return #QUEST_ORDER end,
    GetInfo = function(i) return QUEST_ORDER[i] and { questID = QUEST_ORDER[i] } end,
}
GetQuestID = function() return QUEST_FRAME_ID end
local realUnitName = UnitName
UnitName = function(u) if u == "npc" then return NPC_NAME end return realUnitName(u) end
MAPS = {
    [1415] = { name = "Eastern Kingdoms", mapType = 2, parentMapID = 947 },
    [1414] = { name = "Kalimdor", mapType = 2, parentMapID = 947 },
    [947] = { name = "Azeroth", mapType = 1, parentMapID = 0 },
    [1417] = { name = "Arathi Highlands", mapType = 3, parentMapID = 1415 },
    [1446] = { name = "Tanaris", mapType = 3, parentMapID = 1414 },
    [1448] = { name = "Felwood", mapType = 3, parentMapID = 1414 },
}
PLAYER_MAP, PLAYER_X, PLAYER_Y = 1448, 0.40, 0.55
C_Map = {
    GetMapInfo = function(m) return MAPS[m] end,
    GetBestMapForUnit = function() return PLAYER_MAP end,
    GetPlayerMapPosition = function() return { GetXY = function() return PLAYER_X, PLAYER_Y end } end,
}

-- TomTom
WAYPOINTS = {}
TomTom = {
    AddWaypoint = function(self, m, x, y, opts) WAYPOINTS[#WAYPOINTS + 1] = { m = m, x = x, y = y, title = opts.title } end,
}

TT_LINES = {}
local function rec(_, l, r) TT_LINES[#TT_LINES + 1] = tostring(l or "") .. (r and ("  ||  " .. tostring(r)) or "") end
GameTooltip.AddLine = function(self, l) rec(self, l) end
GameTooltip.AddDoubleLine = function(self, l, r) rec(self, l, r) end
function Hover(id)
    TT_LINES = {}
    for _, fn in ipairs(TT_CALLBACKS) do fn(GameTooltip, { id = id }) end
    local out = {}
    for i, l in ipairs(TT_LINES) do out[i] = (l:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
    return out
end
"""


def check(name, cond):
    print(("PASS " if cond else "FAIL ") + name)
    if not cond:
        failures.append(name)


def L(t):
    return [t[i] for i in range(1, len(t) + 1)] if t is not None else []


def strip(s):
    return re.sub(r"\|c[0-9a-fA-F]{8}|\|r", "", str(s))


def session(faction="Horde", name="Tester", setup=""):
    lua = lua51.LuaRuntime(unpack_returned_tuples=True)
    sc = lua.execute("return { player = { faction = '%s', name = '%s', level = 40 } }" % (faction, name))
    lua.eval("function(h, t, s) local f = assert(loadfile(h)); f(t, s) end")(HARNESS, TOC, sc)
    lua.execute(FAKES)
    if setup:
        lua.execute(setup)
    g = lua.globals()
    g.Login()
    g.FlushTimers()
    return lua, g


def done(g):
    all_errors.extend(L(g.ERRORS))


def chat(g):
    return [strip(line) for line in L(g.Chat())]


def ids(entries):
    return [e["info"]["id"] for e in entries]


def comp(ns, writ):
    return L(ns.Companions(writ)[0])


def listing(lua, ns, id):
    return L(lua.eval("function(ns, id) return {ns.Listing(id)} end")(ns, id))


# 1. Data
lua, g = session()
ns = g.ADDON_NS
writs = lua.eval("(function(ns) local n, located, bad = 0, 0, 0 for id in pairs(ns.WRITS) do n = n + 1 "
                 "local w = ns.Writ(id) if w.located then located = located + 1 "
                 "if w.cont ~= 0 and w.cont ~= 1 then bad = bad + 1 end end end return n, located, bad end)")(ns)
check("150 writs, 137 with a customer, all on a known continent", writs == (150, 137, 0))
w = ns.Writ(WISDOM)
check("Elixir of Wisdom goes to Muggol Breezebeard in Arathi (Eastern Kingdoms)",
      w["customer"] == "Muggol Breezebeard" and w["zone"] == "Arathi Highlands" and w["cont"] == 0
      and w["wants"] == ELIXIR_OF_WISDOM)
check("Radiant Circlet's customer is unknown", ns.Writ(CIRCLET)["located"] is False)
check("not a writ -> nil", ns.Writ(2447) is None)

# 2. Layout: the list ends above the trip summary, which ends above the buttons
lay = ns.LAYOUT
list_bottom = lay.listTop + lay.listH
summary_bottom = lay.winH - lay.summaryBottom
summary_top = summary_bottom - 14  # 11pt text is about 14px tall
buttons_top = lay.winH - lay.buttonsTop
check("list ends above the trip summary", list_bottom <= summary_top - 4)
check("trip summary ends above the buttons", summary_bottom <= buttons_top - 4)

# 3. Grouping
g.CraftsmansWritsPlannerDB.onlyAvailable = False
c = comp(ns, w)
check("same zone first: the other Arathi writs lead the list",
      sorted(ids(c[:4])) == sorted([ALYCE_1, 264039, 264048, MUGGOL_2]))
check("only the same continent", all(e["info"]["cont"] == 0 for e in c) and len(c) > 20)
check("the writ itself isn't listed", WISDOM not in ids(c))
g.CraftsmansWritsPlannerDB.onlyAvailable = True
g.Fire("BAG_UPDATE_DELAYED")  # setting changed behind the UI's back: drop cached results
check("only-available with nothing listed: empty", len(comp(ns, w)) == 0)
g.OWN[MUGGOL_2] = lua.table(1)
g.Fire("BAG_UPDATE_DELAYED")
c = comp(ns, w)
check("a writ in your bags counts as available", ids(c) == [MUGGOL_2] and c[0]["avail"] == "owned")

# 4. Scanning the auction house
g.MakeAH()
g.Fire("ADDON_LOADED", "Blizzard_AuctionHouseUI")
g.RunSlash("/writs scan")
check("scan sends its own query", L(g.QUERIES) == [WRIT_QUERY])
g.BROWSE = lua.table(g.Listing(ALYCE_1, 25000, 2), g.Listing(LESSER_MANA, 9000, 1), g.Listing(2447, 50, 20))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check("listing remembered with price and quantity", listing(lua, ns, ALYCE_1)[:2] == [25000, 2])
check("scan reports how many writs it found", any("found 2 different writs" in x for x in chat(g)))
c = comp(ns, w)
check("listed writ now grouped, with its price", ALYCE_1 in ids(c)
      and [e for e in c if e["info"]["id"] == ALYCE_1][0]["cost"]["writCost"] == 25000)

g.RunSlash("/writs scan")
g.BROWSE = lua.table(g.Listing(LESSER_MANA, 9000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check("writ missing from a complete scan counts as gone", listing(lua, ns, ALYCE_1)[1] == 0)

# A search of your own during a scan cancels it: its results never mark writs gone.
g.BROWSE = lua.table(g.Listing(ALYCE_1, 26000, 1), g.Listing(LESSER_MANA, 9000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
g.RunSlash("/writs scan")
g.C_AuctionHouse.SendBrowseQuery(lua.table_from({"searchString": "Elixir of Wisdom"}))
g.BROWSE = lua.table(g.Listing(LESSER_MANA, 9000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check("someone else's search cancels the scan: nothing marked gone", listing(lua, ns, ALYCE_1)[:2] == [26000, 1])

# A scan whose results have no writs at all keeps earlier listings.
g.RunSlash("/writs scan")
g.BROWSE = lua.table(g.Listing(2447, 50, 20))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check("a scan that finds no writs marks nothing gone", listing(lua, ns, ALYCE_1)[:2] == [26000, 1])

# A scan that never completes gives up after the timeout and marks nothing gone.
g.RunSlash("/writs scan")
g.FULL = False
g.BROWSE = lua.table(g.Listing(LESSER_MANA, 9000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check("incomplete results ask for more", g.MORE_REQUESTS == 1)
g.FlushTimers()
check("stalled scan times out with a message", any("didn't finish" in x for x in chat(g)))
g.FULL = True
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check("after a timeout, later results mark nothing gone", listing(lua, ns, ALYCE_1)[:2] == [26000, 1])

# The throttle: the query waits until the auction house is ready.
g.READY = False
before = len(L(g.QUERIES))
g.RunSlash("/writs scan")
check("throttled: no query sent yet", len(L(g.QUERIES)) == before)
g.READY = True
g.Fire("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
check("throttle ready: query sent", len(L(g.QUERIES)) == before + 1)
g.Fire("AUCTION_HOUSE_CLOSED")

g.NOW = g.NOW + 7 * 3600
check("listing older than 6 hours isn't current", listing(lua, ns, ALYCE_1)[0] is None)
g.NOW = g.NOW - 7 * 3600

# 5. Clicking a writ in the AH list opens the planner on it; Shift-click searches via Auctionator
g.AuctionHouseFrame.Show(g.AuctionHouseFrame)
g.AuctionHouseFrame.SelectBrowseResult(g.AuctionHouseFrame, lua.table_from({"itemKey": lua.table_from({"itemID": LESSER_MANA})}))
g.FlushTimers()
win = g.CraftsmansWritsPlannerWindow
check("AH click opens the planner", win is not None and win.IsShown(win))
check("planner focused on the clicked writ", "Lesser Mana Potion" in strip(win.focusTitle.GetText(win.focusTitle)))
g.AuctionHouseFrame.SelectBrowseResult(g.AuctionHouseFrame, lua.table_from({"itemKey": lua.table_from({"itemID": 2447})}))
check("clicking a non-writ leaves the focus alone", "Lesser Mana Potion" in strip(win.focusTitle.GetText(win.focusTitle)))
g.SHIFT = True
win.head._scripts.OnClick(win.head, "LeftButton")
g.SHIFT = False
check("Shift-click on the header searches with Auctionator", g.MULTISEARCH == "Craftsman's Writ: Lesser Mana Potion")
done(g)

# 6. Opened with the auction house: closes with it, wherever it was dragged
lua, g = session(setup="CraftsmansWritsPlannerDB = { windowPosition = { 'TOPLEFT', 'BOTTOMLEFT', 50, 600 } }")
g.MakeAH()
g.Fire("AUCTION_HOUSE_SHOW")
g.FlushTimers()
win = g.CraftsmansWritsPlannerWindow
check("auto-opens with the auction house", win is not None and win.IsShown(win))
g.Fire("AUCTION_HOUSE_CLOSED")
check("...and closes with it even after being moved", not win.IsShown(win))
g.RunSlash("/writs")
g.Fire("AUCTION_HOUSE_CLOSED")
check("a planner you opened yourself stays open", win.IsShown(win))
done(g)

# 7. Alt-click
lua, g = session(setup="HandleModifiedItemClick = function() end")
ns = g.ADDON_NS
link = "|cff1eff00|Hitem:%d::::::::40:::::|h[Writ]|h|r"
g.ALT = True
g.HandleModifiedItemClick(link % WISDOM)
win = g.CraftsmansWritsPlannerWindow
check("Alt-click on a writ link opens the planner", win is not None and win.IsShown(win)
      and "Elixir of Wisdom" in strip(win.focusTitle.GetText(win.focusTitle)))
win.Hide(win)
g.MakeAH()
g.HandleModifiedItemClick(link % WISDOM, lua.table_from({"bag": 0, "slot": 1}))
check("Alt-click on a bag writ at the AH is left to Auctionator", not win.IsShown(win))
g.ALT = False
g.HandleModifiedItemClick(link % LESSER_MANA)
check("plain modified click (no Alt) does nothing", not win.IsShown(win))

# 8. Tooltip
lines = L(g.Hover(WISDOM))
text = "\n".join(lines)
check("tooltip: customer and place", "Deliver to Muggol Breezebeard, Arathi Highlands (48.7, 55.8)" in text)
check("tooltip: item wanted, count unknown", "Wants: x? Elixir of Wisdom" in text)
check("tooltip: only your side's reputation (Horde)", "Reward: 75 Faction2587 reputation" in text
      and "Faction2586" not in text)
check("tooltip: continent summary",
      re.search(r"\d+ other writs deliver in Eastern Kingdoms: 4 in Arathi Highlands", text) is not None)
check("tooltip: same-zone writs named (3 by default)", sum(1 for x in lines if x.startswith("   ")) == 3)
check("tooltip: no lines for other items", L(g.Hover(2447)) == [])
check("tooltip: unknown customer explained", "not in Questie's data yet" in "\n".join(L(g.Hover(CIRCLET))))
g.CraftsmansWritsPlannerDB.tooltip = False
check("tooltip option off: nothing added", L(g.Hover(WISDOM)) == [])
g.CraftsmansWritsPlannerDB.tooltip = True
done(g)

# 9. Faction towns (real data)
lua, g = session()
ns = g.ADDON_NS
hidden = lua.eval("""function(ns, faction)
    local out = {}
    for id in pairs(ns.WRITS) do
        local w = ns.Writ(id)
        if w.located and not ns.Reachable(w, faction) then out[#out + 1] = w.customer end
    end
    table.sort(out)
    return out
end""")
check("no current customer is in a faction town (Horde)", L(hidden(ns, "Horde")) == [])
check("no current customer is in a faction town (Alliance)", L(hidden(ns, "Alliance")) == [])
check("neutral hubs (Gadgetzan) aren't towns", lua.eval("function(ns) return ns.TOWNS[440] == nil end")(ns))
reach = lua.eval("function(ns, id, f) return ns.Reachable(ns.Writ(id), f) end")
lua.execute("local ns = ADDON_NS; ns.TOWNS[45] = { { 'flight master Test', 'Alliance', 48.7, 55.8 } }")
check("customer next to an Alliance-only flight master is hard for the Horde", reach(ns, WISDOM, "Horde")[0] is False)
check("...and fine for the Alliance", reach(ns, WISDOM, "Alliance") is True)
g.CraftsmansWritsPlannerDB.onlyAvailable = False
g.Fire("BAG_UPDATE_DELAYED")
check("hard-to-reach writs are skipped when grouping", MUGGOL_2 not in ids(comp(ns, ns.Writ(ALYCE_1))))
g.CraftsmansWritsPlannerDB.hideHard = False
g.Fire("BAG_UPDATE_DELAYED")
check("...and shown when the option is off", MUGGOL_2 in ids(comp(ns, ns.Writ(ALYCE_1))))
check("tooltip says why", "Hard to reach: the customer is in a Alliance town (next to flight master Test)." in
      "\n".join(L(g.Hover(WISDOM))))
done(g)

# 10. Learning: counts and markers from the quest log, exact spots from handing in
lua, g = session()
ns = g.ADDON_NS
lua.execute("""
QUESTS[94212] = { objectives = {
    { text = "Craftsman's Writ: Elixir of Wisdom: 1/1", type = "item", numRequired = 1 },
    { text = "Elixir of Wisdom: 0/5", type = "item", numRequired = 5 },
} }
QUESTS[94325] = { objectives = { { text = "Radiant Circlet: 0/2", type = "item", numRequired = 2 } },
                  waypoint = { 1446, 0.512, 0.287 } }
QUEST_ORDER = { 94212, 94325 }
""")
g.RunSlash("/writs learn")
check("learned item count from the quest objectives", ns.Writ(WISDOM)["qty"] == 5)
c = ns.Writ(CIRCLET)
check("learned an unknown customer's spot from the map marker",
      c["located"] and c["zone"] == "Tanaris" and c["cont"] == 1 and abs(c["x"] - 51.2) < 0.01
      and c["learnedSpot"] == "marker")
check("learn reports what it found", any("learned from 2 writs" in x for x in chat(g)))
g.QUEST_FRAME_ID = 94325
g.NPC_NAME = "Telva Brightforge"
g.Fire("QUEST_COMPLETE")
c = ns.Writ(CIRCLET)
check("handing in replaces the marker with where you stood, and names the customer",
      c["zone"] == "Felwood" and abs(c["x"] - 40) < 0.01 and c["learnedSpot"] == "turnin"
      and c["customer"] == "Telva Brightforge" and c["cont"] == 1)
g.RunSlash("/writs learn")
check("a later marker never overwrites a hand-in spot", ns.Writ(CIRCLET)["zone"] == "Felwood")
g.QUEST_FRAME_ID = 94212
g.Fire("QUEST_COMPLETE")
check("hand-in doesn't touch customers Questie already knows", ns.Writ(WISDOM)["zone"] == "Arathi Highlands")

# 11. Costs
g.PRICES[ELIXIR_OF_WISDOM] = 100
g.OWN[ELIXIR_OF_WISDOM] = lua.table(2)
g.MakeAH()
g.BROWSE = lua.table(g.Listing(WISDOM, 5000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
cost = ns.Cost(ns.Writ(WISDOM))
check("cost = writ price + (5 - 2 owned) x item price", cost["writCost"] == 5000 and cost["itemCost"] == 300
      and cost["total"] == 5300 and cost["complete"])
lesser = ns.Writ(LESSER_MANA)
g.PRICES[lesser["wants"]] = 40
g.BROWSE = lua.table(g.Listing(LESSER_MANA, 1000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
cost = ns.Cost(lesser)
check("unknown count: priced as one and marked +?", cost["total"] == 1040 and not cost["complete"]
      and "+?" in strip(ns.CostText(cost)))
g.OWN[WISDOM] = lua.table(2)
g.Fire("BAG_UPDATE_DELAYED")
row = [r for r in L(ns.CarriedWrits()) if r["info"]["id"] == WISDOM][0]
check("carrying two of a writ costs two lots of items", row["count"] == 2 and row["cost"]["need"] == 8
      and row["cost"]["itemCost"] == 800)

# 12. Trip: shopping list and waypoints
db = g.CraftsmansWritsPlannerDB
db.plan[WISDOM] = True
db.plan[ALYCE_1] = True
g.RunSlash("/writs shop")
s = g.SHOPPING
alyce = ns.Writ(ALYCE_1)
check("shopping list: writs you don't have + items still needed",
      s is not None and s.name == "Craftsman's Writs" and sorted(L(s.strings)) == sorted([
          "Craftsman's Writ: " + alyce["wantsName"] + "#1", "Elixir of Wisdom#3", alyce["wantsName"] + "#1"]))
check("shopping list warns about unknown counts", any("item count isn't known yet" in x for x in chat(g)))
g.RunSlash("/writs waypoints")
wp = L(g.WAYPOINTS)
mug = {x.title: x for x in wp}.get("Muggol Breezebeard (Elixir of Wisdom)")
check("one TomTom waypoint per customer", len(wp) == 2)
check("waypoint on the right map and spot", mug is not None and mug.m == 1417 and abs(mug.x - 0.4868) < 0.001
      and abs(mug.y - 0.5578) < 0.001)
g.RunSlash("/writs waypoints")
check("pressing it again doesn't duplicate them", len(L(g.WAYPOINTS)) == 2
      and any("0 TomTom waypoints added, 2 already set" in x for x in chat(g)))

# 13. Planner window in both modes
ns.OpenPlanner(WISDOM, "plan")
win = g.CraftsmansWritsPlannerWindow
win.onlyBox._scripts.OnClick(win.onlyBox)  # untick "Only listed or in bags", as a player would
check("the filter checkbox turns the setting off", db.onlyAvailable is False)
rows = [r for r in L(win.rows) if r.IsShown(r)]
check("planner shows rows (headers + writs)", len(rows) > 3 and rows[0].entry.header is not None)
check("row text has a width, so it can't run under the price", (rows[1].title.GetWidth(rows[1].title) or 0) > 0)
g.ENTRIES_BEFORE = win.entries
win.list._scripts.OnMouseWheel(win.list, -1)
same = lua.eval("function(w) return rawequal(w.entries, ENTRIES_BEFORE) end")(win)
check("scrolling moves the list without rebuilding it", same
      and strip(win.scrollText.GetText(win.scrollText)).startswith("4-"))
check("trip summary counts the planned writs", "Trip: 2 writs" in strip(win.summary.GetText(win.summary)))
ns.OpenPlanner(None, "mine")
check("My writs lists the writs in your bags",
      "1 writ in your bags" in strip(win.focusTitle.GetText(win.focusTitle))
      and any(r.entry and r.entry.info and r.entry.info.id == WISDOM for r in L(win.rows) if r.IsShown(r)))
saved = g.SaveVariables()
done(g)

# 14. Reload keeps what was learned and planned; another character sees this one's writs
lua, g = session(setup=saved, faction="Alliance", name="Alt")
ns = g.ADDON_NS
check("learned count survives a reload", ns.Writ(WISDOM)["qty"] == 5)
check("hand-in spot survives a reload", ns.Writ(CIRCLET)["learnedSpot"] == "turnin")
check("trip survives a reload", g.CraftsmansWritsPlannerDB.plan[WISDOM] is True)
alts = L(ns.AltWrits())
check("other character's writs are listed",
      any(a["name"] == "Tester-Testrealm" and a["info"]["id"] == WISDOM for a in alts))
check("listings are kept per faction: the Alliance alt doesn't see Horde listings", listing(lua, ns, WISDOM) == [])
reward = ns.RewardText(ns.Writ(WISDOM)) or ""
check("Alliance sees only its own reputation", "Faction2586" in reward and "Faction2587" not in reward)
done(g)

# 15. Junk saved settings are repaired; very old listings dropped
junk = """CraftsmansWritsPlannerDB = { tooltip = "yes", listingHours = 900, plan = { [264012] = true, [1] = true, x = 5 },
  learned = { [264012] = { qty = -3 }, [264125] = { map = 1446, x = 50, y = 20, zone = 7 }, foo = 1 },
  listings = { ["Testrealm-Horde"] = { [264012] = { "a", 1, 2 }, [264013] = { 100, 1, NOW - 3600 },
                                       [264014] = { 100, 1, NOW - 30 * 86400 } } }, chars = "bad",
  windowPosition = { "TOPLEFT" }, minimapAngle = 1/0 }"""
lua, g = session(setup="NOW = 1796000000\n" + junk)
db = g.CraftsmansWritsPlannerDB
check("bad values replaced by defaults", db.tooltip is True and db.listingHours == 48 and db.minimapAngle == 215)
check("plan keeps only real writs",
      L(lua.eval("function(t) local o = {} for k in pairs(t) do o[#o+1] = k end return o end")(db.plan)) == [WISDOM])
check("bad learned entries dropped", db.learned[WISDOM] is None and db.learned[CIRCLET] is None)
horde = db.listings["Testrealm-Horde"]
check("bad and month-old listings dropped, good kept", horde is not None and horde[WISDOM] is None
      and horde[264014] is None and horde[LESSER_MANA] is not None)
check("bad position dropped", db.windowPosition is None)
for cmd in ("/writs", "/writs status", "/writs list", "/writs mine", "/writs options", "/writs minimap",
            "/writs reset", "/writs scan", "/writs waypoints", "/writs help"):
    g.RunSlash(cmd)
done(g)

# 16. Call keeps every result, even after a nil
lua, g = session()
check("Call keeps values after a nil", lua.eval("function(ns) local a, b, c = ns.Call(function() return 1, nil, 3 end) "
                                                 "return c end")(g.ADDON_NS) == 3)
done(g)

# 17. The "Plan a trip" header says what it is, and can be cleared
lua, g = session()
ns = g.ADDON_NS
ns.OpenPlanner(None, "plan")
win = g.CraftsmansWritsPlannerWindow
title = lambda: strip(win.focusTitle.GetText(win.focusTitle))
check("header caption reads PLANNING AROUND", win.focusCaption.IsShown(win.focusCaption)
      and win.focusCaption.GetText(win.focusCaption) == "PLANNING AROUND")
check("nothing picked: no clear button or change hint", title() == "No writ picked yet"
      and not win.focusClear.IsShown(win.focusClear) and not win.focusHint.IsShown(win.focusHint))
ns.OpenPlanner(WISDOM, "plan")
check("writ picked: clear button and change hint shown", "Elixir of Wisdom" in title()
      and win.focusClear.IsShown(win.focusClear) and win.focusHint.IsShown(win.focusHint))
g.TT_LINES = lua.table()
win.head._scripts.OnEnter(win.head)
tip = "\n".join(L(g.TT_LINES))
check("header tooltip explains the list is grouped around it", "grouped around this writ" in tip
      and "Click another writ" in tip)
win.focusClear._scripts.OnClick(win.focusClear, "LeftButton")
check("clear button goes back to No writ picked yet", title() == "No writ picked yet"
      and not win.focusClear.IsShown(win.focusClear))
ns.OpenPlanner(None, "plan")
check("opening again doesn't bring the cleared writ back", title() == "No writ picked yet")
ns.OpenPlanner(WISDOM, "mine")
check("My writs hides the caption, hint and clear button", not win.focusCaption.IsShown(win.focusCaption)
      and not win.focusHint.IsShown(win.focusHint) and not win.focusClear.IsShown(win.focusClear))
ns.OpenPlanner(None, "plan")
check("back on Plan a trip the picked writ and caption return", "Elixir of Wisdom" in title()
      and win.focusCaption.IsShown(win.focusCaption))
done(g)

# 18. Writs handed in today
DAILY = """RESET = 5 * 3600 + 12 * 60
GetQuestResetTime = function() return RESET end
COMPLETED = {}
C_QuestLog.IsQuestFlaggedCompleted = function(q) return COMPLETED[q] == true end
"""
lua, g = session(setup=DAILY)
ns = g.ADDON_NS
db = g.CraftsmansWritsPlannerDB
quest = lambda id: ns.WRITS[id][1]
db.onlyAvailable = False
check("not done before handing in", ns.DoneToday(WISDOM) is False)
db.plan[WISDOM] = True
g.Fire("QUEST_TURNED_IN", quest(WISDOM))
check("hand-in takes the writ out of the trip", db.plan[WISDOM] is None)
mine = db.done["Tester-Testrealm"]
check("hand-in recorded until the daily reset", mine is not None and mine[WISDOM] == g.NOW + g.RESET)
check("done today after handing in", ns.DoneToday(WISDOM) is True)
text = "\n".join(L(g.Hover(WISDOM)))
check("tooltip says it was handed in today and when it resets",
      "Handed in today on this character" in text and "in 5h 12m" in text)
arathi = [e["info"]["id"] for e in comp(ns, ns.Writ(WISDOM)) if e["info"]["zone"] == "Arathi Highlands"]
other = arathi[0]
entries = comp(ns, ns.Writ(other))
same = [e for e in entries if e["info"]["zone"] == "Arathi Highlands"]
check("done writ is marked and listed last in its zone", same[-1]["info"]["id"] == WISDOM and same[-1]["done"] is True
      and all(not e["done"] for e in same[:-1]))
other_tip = "\n".join(L(g.Hover(other)))
check("tooltip counts leave out done writs", re.search(r"%d in Arathi Highlands" % (len(same) - 1), other_tip) is not None
      and "Elixir of Wisdom" not in other_tip.split("Arathi Highlands", 2)[-1])
ns.OpenPlanner(other, "plan")
win = g.CraftsmansWritsPlannerWindow
row = next(r for r in L(win.rows) if r.IsShown(r) and r.entry and r.entry.info and r.entry.info.id == WISDOM)
check("planner row says done today, with no trip checkbox", "done today" in strip(row.cost.GetText(row.cost))
      and not row.check.IsShown(row.check) and "resets in 5h 12m" in strip(row.sub.GetText(row.sub)))
head = next(r for r in L(win.rows) if r.IsShown(r) and r.entry and r.entry.header)
check("zone header counts the done writ", "1 done today" in strip(head.entry.header))
row._scripts.OnClick(row, "RightButton")
check("a done writ can't be added to the trip", db.plan[WISDOM] is None
      and any("already handed in" in x for x in chat(g)))
row.check._scripts.OnClick(row.check)
check("...not with the checkbox either", db.plan[WISDOM] is None)
ns.OpenPlanner(WISDOM, "plan")
check("focus header marks a done writ", "done today" in strip(win.focusSub.GetText(win.focusSub)))
db.plan[LESSER_MANA] = True
g.COMPLETED[quest(LESSER_MANA)] = True
check("the game's own completed flag counts too", ns.DoneToday(LESSER_MANA) is True)
check("trip leaves out writs done today", len(L(ns.PlannedCosts()[0])) == 0)
g.RunSlash("/writs status")
check("/writs status counts today's hand-ins", any("Handed in today on this character: 2" in x for x in chat(g)))
saved = g.SaveVariables()
g.NOW = g.NOW + g.RESET + 1
g.COMPLETED[quest(LESSER_MANA)] = None
check("after the reset it can be done again", ns.DoneToday(WISDOM) is False and ns.DoneToday(LESSER_MANA) is False)
done(g)
lua, g = session(setup=DAILY + "\n" + saved)
check("record survives a reload", g.ADDON_NS.DoneToday(WISDOM) is True)
done(g)
lua, g = session(setup=DAILY + "\n" + saved + "\nNOW = NOW + RESET + 1")
check("expired record dropped at login", g.CraftsmansWritsPlannerDB.done["Tester-Testrealm"] is None)
done(g)

check("no Lua errors in any session", len(all_errors) == 0)
for e in all_errors:
    print("   ", e)
print()
print("%d failed" % len(failures) if failures else "ALL PASSED")
sys.exit(1 if failures else 0)
