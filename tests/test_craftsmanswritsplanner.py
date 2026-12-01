"""Feature tests for Craftsman's Writs Planner on the fake WoW client.

Needs lupa (pip install lupa) and the wow-addon skill harness (or set WOW_HARNESS).
Run: python tests/test_craftsmanswritsplanner.py
Passing means the logic works against a fake API (fake Auctionator, auction house, quest log
and TomTom); it does not prove the real client behaves the same.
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

FAKES = r"""
OWN = {}            -- [itemID] = { bags, bank }
PRICES = {}         -- Auctionator prices [itemID] = copper
SHOPPING = nil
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
    GetAuctionAgeByItemID = function() return 0 end,
    ConvertToSearchString = function(caller, term) return term.searchString .. "#" .. tostring(term.quantity) end,
    CreateShoppingList = function(caller, name, strings) SHOPPING = { name = name, strings = strings } end,
} } }
C_Reputation = { GetFactionDataByID = function(id) return { name = "Faction" .. id } end }

-- Auction house
BROWSE, FULL, MORE_REQUESTS, SEARCHED = {}, true, 0, nil
C_AuctionHouse = {
    GetBrowseResults = function() return BROWSE end,
    HasFullBrowseResults = function() return FULL end,
    RequestMoreBrowseResults = function() MORE_REQUESTS = MORE_REQUESTS + 1 end,
}
function MakeAH()
    AuctionHouseFrame = CreateFrame("Frame", "AuctionHouseFrame", UIParent)
    AuctionHouseFrame.SelectBrowseResult = function() end
    AuctionHouseFrame.SearchBar = CreateFrame("Frame", nil, AuctionHouseFrame)
    AuctionHouseFrame.SearchBar.SearchBox = CreateFrame("EditBox", nil, AuctionHouseFrame.SearchBar)
    AuctionHouseFrame.SearchBar.StartSearch = function(self) SEARCHED = self.SearchBox:GetText() end
    AuctionHouseFrame:Show()
end
function Listing(id, price, qty) return { itemKey = { itemID = id }, minPrice = price, totalQuantity = qty } end

-- Quest log and maps
QUESTS = {}         -- [questID] = { objectives = {...}, waypoint = { map, x, y } }
QUEST_ORDER = {}
C_QuestLog = {
    GetQuestObjectives = function(q) return QUESTS[q] and QUESTS[q].objectives end,
    GetNextWaypoint = function(q) local w = QUESTS[q] and QUESTS[q].waypoint; if w then return w[1], w[2], w[3] end end,
    GetNumQuestLogEntries = function() return #QUEST_ORDER end,
    GetInfo = function(i) return QUEST_ORDER[i] and { questID = QUEST_ORDER[i] } end,
}
MAPS = {
    [1415] = { name = "Eastern Kingdoms", mapType = 2, parentMapID = 947 },
    [1414] = { name = "Kalimdor", mapType = 2, parentMapID = 947 },
    [947] = { name = "Azeroth", mapType = 1, parentMapID = 0 },
    [1417] = { name = "Arathi Highlands", mapType = 3, parentMapID = 1415 },
    [1446] = { name = "Tanaris", mapType = 3, parentMapID = 1414 },
}
C_Map = { GetMapInfo = function(m) return MAPS[m] end }

-- TomTom
WAYPOINTS = {}
TomTom = { AddWaypoint = function(self, m, x, y, opts) WAYPOINTS[#WAYPOINTS + 1] = { m = m, x = x, y = y, title = opts.title } end }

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


def session(saved="", faction="Horde", name="Tester", setup=""):
    lua = lua51.LuaRuntime(unpack_returned_tuples=True)
    sc = lua.execute("return { player = { faction = '%s', name = '%s', level = 40 } }" % (faction, name))
    lua.eval("function(h, t, s) local f = assert(loadfile(h)); f(t, s) end")(HARNESS, TOC, sc)
    lua.execute(FAKES)
    if saved:
        lua.execute(saved)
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

# 2. Grouping
g.CraftsmansWritsPlannerDB.onlyAvailable = False
comp = L(ns.Companions(w)[0])
first = ids(comp[:4])
check("same zone first: the other Arathi writs lead the list",
      sorted(first) == sorted([ALYCE_1, 264039, 264048, MUGGOL_2]))
check("only the same continent", all(e["info"]["cont"] == 0 for e in comp) and len(comp) > 20)
check("the writ itself isn't listed", WISDOM not in ids(comp))
g.CraftsmansWritsPlannerDB.onlyAvailable = True
check("only-available with nothing listed: empty", len(L(ns.Companions(w)[0])) == 0)
g.OWN[MUGGOL_2] = lua.table(1)
comp = L(ns.Companions(w)[0])
check("a writ in your bags counts as available", ids(comp) == [MUGGOL_2] and comp[0]["avail"] == "owned")

# 3. Auction house listings
g.MakeAH()
g.Fire("ADDON_LOADED", "Blizzard_AuctionHouseUI")
g.RunSlash("/writs scan")
check("scan searches the AH for writs", g.SEARCHED == "Craftsman's Writ")
g.BROWSE = lua.table(g.Listing(ALYCE_1, 25000, 2), g.Listing(LESSER_MANA, 9000, 1), g.Listing(2447, 50, 20))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
g.FlushTimers()
lst = lua.eval("function(ns, id) return {ns.Listing(id)} end")
p = L(lst(ns, ALYCE_1))
check("listing remembered with price and quantity", p[:2] == [25000, 2])
check("scan reports how many writs it found", any("found 2 different writs" in c for c in chat(g)))
comp = L(ns.Companions(w)[0])
check("listed writ now grouped, same zone, with writ price", ALYCE_1 in ids(comp)
      and [e for e in comp if e["info"]["id"] == ALYCE_1][0]["cost"]["writCost"] == 25000)
# a later full scan without Alyce's writ marks it gone
g.RunSlash("/writs scan")
g.BROWSE = lua.table(g.Listing(LESSER_MANA, 9000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check("writ missing from a full scan counts as gone", L(lst(ns, ALYCE_1))[1] == 0)
# old listings expire
g.BROWSE = lua.table(g.Listing(ALYCE_1, 26000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
g.NOW = g.NOW + 7 * 3600
check("listing older than 6 hours isn't current", L(lst(ns, ALYCE_1))[0] is None)
g.NOW = g.NOW - 7 * 3600
# partial results ask for more
g.RunSlash("/writs scan")
g.FULL = False
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check("incomplete results request more", g.MORE_REQUESTS == 1)
g.FULL = True
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED")

# 4. Clicking a writ in the AH list opens the planner on it
g.AuctionHouseFrame.SelectBrowseResult(g.AuctionHouseFrame, lua.table_from({"itemKey": lua.table_from({"itemID": LESSER_MANA})}))
g.FlushTimers()
win = g.CraftsmansWritsPlannerWindow
check("AH click opens the planner", win is not None and win.IsShown(win))
check("planner focused on the clicked writ", "Lesser Mana Potion" in strip(win.focusTitle.GetText(win.focusTitle)))
g.AuctionHouseFrame.SelectBrowseResult(g.AuctionHouseFrame, lua.table_from({"itemKey": lua.table_from({"itemID": 2447})}))
check("clicking a non-writ leaves the focus alone", "Lesser Mana Potion" in strip(win.focusTitle.GetText(win.focusTitle)))

done(g)

# 5. Alt-click anywhere
lua, g = session(setup="HandleModifiedItemClick = function() end")
ns = g.ADDON_NS
g.ALT = True
g.HandleModifiedItemClick("|cff1eff00|Hitem:%d::::::::40:::::|h[Writ]|h|r" % WISDOM)
win = g.CraftsmansWritsPlannerWindow
check("Alt-click on a writ link opens the planner", win is not None and win.IsShown(win)
      and "Elixir of Wisdom" in strip(win.focusTitle.GetText(win.focusTitle)))
g.ALT = False
win.Hide(win)
g.HandleModifiedItemClick("|cff1eff00|Hitem:%d::::::::40:::::|h[Writ]|h|r" % LESSER_MANA)
check("plain modified click (no Alt) does nothing", not win.IsShown(win))

# 6. Tooltip
lines = L(g.Hover(WISDOM))
text = "\n".join(lines)
check("tooltip: customer and place", "Deliver to Muggol Breezebeard, Arathi Highlands (48.7, 55.8)" in text)
check("tooltip: item wanted", "Wants: Elixir of Wisdom" in text)
check("tooltip: reward from rep data", "Reward: 75 Faction2586, 75 Faction2587 reputation" in text)
check("tooltip: continent summary", re.search(r"\d+ other writs deliver in Eastern Kingdoms: 4 in Arathi Highlands", text) is not None)
check("tooltip: same-zone writs named (3 by default)", sum(1 for l in lines if l.startswith("   ")) == 3)
check("tooltip: no lines for other items", L(g.Hover(2447)) == [])
check("tooltip: unknown customer explained", "not in Questie's data yet" in "\n".join(L(g.Hover(CIRCLET))))
g.CraftsmansWritsPlannerDB.tooltip = False
check("tooltip option off: nothing added", L(g.Hover(WISDOM)) == [])
g.CraftsmansWritsPlannerDB.tooltip = True

# 7. Faction reach
lua.execute("local ns = ADDON_NS; ns.TOWNS[45] = { { 'Testhold', 'Alliance', 48.7, 55.8, 3 } }")
reach = lua.eval("function(ns, id, f) return ns.Reachable(ns.Writ(id), f) end")
check("customer in an Alliance town is hard for the Horde", reach(ns, WISDOM, "Horde")[0] is False)
check("...and fine for the Alliance", reach(ns, WISDOM, "Alliance") is True)
g.CraftsmansWritsPlannerDB.onlyAvailable = False
check("hard-to-reach writs are skipped when grouping (Horde)",
      MUGGOL_2 not in ids(L(ns.Companions(ns.Writ(ALYCE_1))[0])))
g.CraftsmansWritsPlannerDB.hideHard = False
check("...and shown when the option is off", MUGGOL_2 in ids(L(ns.Companions(ns.Writ(ALYCE_1))[0])))
check("tooltip warns about the town", "Hard to reach: the customer is in Testhold, a Alliance town." in "\n".join(L(g.Hover(WISDOM))))

# 8. Learning from the quest log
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
      c["located"] and c["zone"] == "Tanaris" and c["cont"] == 1 and abs(c["x"] - 51.2) < 0.01)
check("learn reports what it found", any("learned 2 new things" in l for l in chat(g)))

# 9. Cost
g.PRICES[ELIXIR_OF_WISDOM] = 100
g.OWN[ELIXIR_OF_WISDOM] = lua.table(2)
g.BROWSE = lua.table(g.Listing(WISDOM, 5000, 1))
g.Fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
cost = ns.Cost(ns.Writ(WISDOM))
check("cost = writ price + (5 - 2 owned) x item price", cost["writCost"] == 5000 and cost["itemCost"] == 300
      and cost["total"] == 5300 and cost["complete"])
g.OWN[WISDOM] = lua.table(1)
cost = ns.Cost(ns.Writ(WISDOM))
check("owning the writ makes it free", cost["writCost"] == 0 and cost["total"] == 300)

# 10. Trip: shopping list and waypoints
db = g.CraftsmansWritsPlannerDB
db.plan[WISDOM] = True
db.plan[ALYCE_1] = True
g.RunSlash("/writs shop")
s = g.SHOPPING
strings = sorted(L(s.strings)) if s else []
check("shopping list: writs you don't have + items still needed",
      s is not None and s.name == "Craftsman's Writs" and strings == sorted([
          "Craftsman's Writ: " + ns.Writ(ALYCE_1)["wantsName"] + "#1", "Elixir of Wisdom#3",
          ns.Writ(ALYCE_1)["wantsName"] + "#1"]))
g.RunSlash("/writs waypoints")
wp = L(g.WAYPOINTS)
check("one TomTom waypoint per customer (via map-name lookup)", len(wp) == 2 and wp[0].m == 1417
      and abs(wp[0].x - 0.4868) < 0.001 or (len(wp) == 2 and wp[1].m == 1417))

# 11. Planner window in both modes
ns.OpenPlanner(WISDOM, "plan")
win = g.CraftsmansWritsPlannerWindow
rows = [r for r in L(win.rows) if r.IsShown(r)]
check("planner shows rows (headers + writs)", len(rows) > 3 and rows[0].entry.header is not None)
win.list._scripts.OnMouseWheel(win.list, -1)
check("scrolling moves the list", "of" in strip(win.scrollText.GetText(win.scrollText)))
check("trip summary counts the planned writs", "Trip: 2 writs" in strip(win.summary.GetText(win.summary)))
ns.OpenPlanner(None, "mine")
check("My writs lists the writs in your bags",
      "1 writ in your bags" in strip(win.focusTitle.GetText(win.focusTitle))
      and any(r.entry and r.entry.info and r.entry.info.id == WISDOM for r in L(win.rows) if r.IsShown(r)))
saved = g.SaveVariables()
done(g)

# 12. Reload keeps what was learned and planned; another character sees this one's writs
lua, g = session(saved=saved, faction="Alliance", name="Alt")
ns = g.ADDON_NS
check("learned count survives a reload", ns.Writ(WISDOM)["qty"] == 5)
check("trip survives a reload", g.CraftsmansWritsPlannerDB.plan[WISDOM] is True)
alts = L(ns.AltWrits())
check("other character's writs are listed", any(a["name"] == "Tester-Testrealm" and a["info"]["id"] == WISDOM for a in alts))
done(g)

# 13. Junk saved settings are repaired
junk = """CraftsmansWritsPlannerDB = { tooltip = "yes", listingHours = 900, plan = { [264012] = true, [1] = true, x = 5 },
  learned = { [264012] = { qty = -3 }, [264125] = { map = 1446, x = 50, y = 20, zone = 7 }, foo = 1 },
  listings = { Testrealm = { [264012] = { "a", 1, 2 }, [264013] = { 100, 1, 5 } } }, chars = "bad",
  windowPosition = { "TOPLEFT" }, minimapAngle = 1/0 }"""
lua, g = session(saved=junk)
db = g.CraftsmansWritsPlannerDB
check("bad values replaced by defaults", db.tooltip is True and db.listingHours == 48 and db.minimapAngle == 215)
check("plan keeps only real writs", L(lua.eval("function(t) local o = {} for k in pairs(t) do o[#o+1] = k end return o end")(db.plan)) == [WISDOM])
check("bad learned entries dropped", db.learned[WISDOM] is None and db.learned[CIRCLET] is None)
check("bad listings dropped, good kept", db.listings.Testrealm[WISDOM] is None and db.listings.Testrealm[LESSER_MANA] is not None)
check("bad position dropped", db.windowPosition is None)
g.RunSlash("/writs")
g.RunSlash("/writs status")
g.RunSlash("/writs list")
g.RunSlash("/writs mine")
g.RunSlash("/writs options")
g.RunSlash("/writs minimap")
g.RunSlash("/writs reset")
done(g)

check("no Lua errors in any session", len(all_errors) == 0)
for e in all_errors:
    print("   ", e)
print()
print("%d failed" % len(failures) if failures else "ALL PASSED")
sys.exit(1 if failures else 0)
