"""Builds Data.lua: every Craftsman's Writ, the item it asks for, and where its customer stands.

Source: the QuestieDB addon installed in the game (QuestieDB_Forever.toc packs every quest, NPC,
object and item as base64 CBOR in "## X-<Kind>-<id>-<field>:" lines) and Questie's zone lookup.
Run it again after Questie updates to pick up customers it didn't know before:

    python tools/gen_data.py [path to the AddOns folder]
"""
import base64
import math
import collections
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from cbor_mini import decode  # noqa: E402

ADDONS = sys.argv[1] if len(sys.argv) > 1 else r"C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns"
QUESTIE_DB = os.path.join(ADDONS, "QuestieDB", "QuestieDB_Forever.toc")
ZONE_LOOKUP = os.path.join(ADDONS, "Questie", "Localization", "lookups", "lookupZones.lua")
OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Data.lua")

WRIT_PREFIX = "Craftsman's Writ: "
SEALED_WRIT = 248206

# QuestieDB field numbers (src/meta/*Meta.lua)
Q_NAME, Q_FINISHED_BY, Q_OBJECTIVES, Q_REP = 1, 3, 10, 26
N_NAME, N_SPAWNS, N_ZONE, N_FRIENDLY, N_SUBNAME = 1, 7, 9, 13, 14
O_NAME, O_SPAWNS = 1, 4
I_NAME, I_START_QUEST = 1, 5

N_FLAGS = 15
NPC_FLAG_FLIGHT_MASTER, NPC_FLAG_INNKEEPER = 8, 128  # Questie's classic-style npcFlags on this client

CONTINENT_NAMES = {0: "Eastern Kingdoms", 1: "Kalimdor"}

# Writ reputation factions and the side each belongs to (client Faction table, build 1.60.1:
# 2586 "Azeroth Commerce Authority" supplies the Alliance, 2587 "Durotar Supply and Logistics" the Horde).
REP_SIDE = {2586: "Alliance", 2587: "Horde"}

# A flight master or innkeeper that only one faction may use marks a guarded faction town, unless
# the other faction has one within this many map units (shared neutral hubs like Gadgetzan).
SHARED_HUB_DISTANCE = 8


def load_records():
    recs = collections.defaultdict(dict)
    with open(QUESTIE_DB, encoding="utf-8", errors="ignore") as f:
        for line in f:
            m = re.match(r"## X-(Quest|Npc|Item|Object)-(\d+)-(\w+): (\S+)", line)
            if m:
                recs[(m.group(1), int(m.group(2)))][m.group(3)] = m.group(4)
    return recs


def text(v):
    if isinstance(v, bytes):
        return v.decode("utf-8", errors="replace")
    if isinstance(v, list):
        return [text(x) for x in v]
    if isinstance(v, dict):
        return {k: text(x) for k, x in v.items()}
    return v


def record(recs, kind, i):
    raw = recs.get((kind, i))
    if not raw:
        return None
    out = {}
    for field, value in raw.items():
        try:
            d = text(decode(base64.b64decode(value + "=" * (-len(value) % 4))))
        except Exception:
            continue
        if field == "S":
            if isinstance(d, dict):
                out.update({k: v for k, v in d.items() if isinstance(k, int)})
        else:
            out[int(field)] = d
    return out


def load_zones():
    """AreaTable ID -> (name, continent index) for the two old-world continents."""
    zones, continent = {}, None
    with open(ZONE_LOOKUP, encoding="utf-8") as f:
        for line in f:
            m = re.match(r"^    \[(\d+)\]=\{", line)
            if m:
                continent = int(m.group(1))
                continue
            if re.match(r"^    \},?", line) or line.startswith("}"):
                continent = None
                continue
            m = re.match(r'^        \[(\d+)\]="(.*)",', line)
            if m and continent in CONTINENT_NAMES:
                zones.setdefault(int(m.group(1)), (m.group(2), continent))
            if line.startswith("l10n.") and "zoneLookup" not in line and zones:
                break
    return zones


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def first_spawn(spawns):
    """(zone, x, y) of the first spawn point, or None."""
    if not isinstance(spawns, dict):
        return None
    for zone, points in spawns.items():
        if isinstance(points, list) and points and isinstance(points[0], list) and len(points[0]) >= 2:
            return zone, round(points[0][0], 2), round(points[0][1], 2)
    return None


def faction_towns(recs):
    """[(zone, x, y, side, label)] for flight masters and inns only one faction can use."""
    points = []
    for (kind, npc_id) in recs:
        if kind != "Npc":
            continue
        npc = record(recs, "Npc", npc_id)
        flags = npc and npc.get(N_FLAGS)
        friendly = npc and npc.get(N_FRIENDLY)
        if not isinstance(flags, int) or friendly not in ("A", "H"):
            continue
        if not flags & (NPC_FLAG_FLIGHT_MASTER | NPC_FLAG_INNKEEPER):
            continue
        spot = first_spawn(npc.get(N_SPAWNS))
        if not spot:
            continue
        name = npc.get(N_NAME) or "?"
        label = ("flight master " + name) if flags & NPC_FLAG_FLIGHT_MASTER else name
        points.append((spot[0], spot[1], spot[2], "Alliance" if friendly == "A" else "Horde", label))
    towns = []
    for p in points:
        shared = any(q[0] == p[0] and q[3] != p[3] and math.hypot(p[1] - q[1], p[2] - q[2]) < SHARED_HUB_DISTANCE
                     for q in points)
        if not shared:
            towns.append(p)
    return sorted(towns)


def main():
    recs = load_records()
    zones = load_zones()
    towns = faction_towns(recs)
    writs, customers, used_zones = [], {}, set()
    missing = []
    for (kind, item_id) in sorted(recs):
        if kind != "Item":
            continue
        item = record(recs, "Item", item_id)
        name = item and item.get(I_NAME)
        if not isinstance(name, str) or not name.startswith(WRIT_PREFIX):
            continue
        quest_id = item.get(I_START_QUEST)
        quest = record(recs, "Quest", quest_id) if quest_id else None
        wants, rep, cust = None, [], None
        if quest:
            objectives = (quest.get(Q_OBJECTIVES) or {}).get(3) or []
            others = [o[0] for o in objectives if isinstance(o, list) and o and o[0] != item_id]
            wants = others[0] if others else None
            rep = [r for r in (quest.get(Q_REP) or []) if isinstance(r, list) and len(r) == 2]
            fb = quest.get(Q_FINISHED_BY) or []
            npcs = fb[0] if len(fb) > 0 and fb[0] else []
            objs = fb[1] if len(fb) > 1 and fb[1] else []
            if npcs:
                npc = record(recs, "Npc", npcs[0])
                spot = npc and first_spawn(npc.get(N_SPAWNS))
                if spot:
                    cust = "n%d" % npcs[0]
                    customers[cust] = (npc.get(N_NAME) or "?", npc.get(N_SUBNAME), spot, npc.get(N_FRIENDLY))
            elif objs:
                obj = record(recs, "Object", objs[0])
                spot = obj and first_spawn(obj.get(O_SPAWNS))
                if spot:
                    cust = "o%d" % objs[0]
                    customers[cust] = (obj.get(O_NAME) or "?", None, spot, "AH")
        if cust:
            used_zones.add(customers[cust][2][0])
        else:
            missing.append(name)
        wants_name = None
        if wants:
            w = record(recs, "Item", wants)
            wants_name = w and w.get(I_NAME)
        writs.append((item_id, quest_id, name[len(WRIT_PREFIX):], wants, wants_name, cust, rep))

    lines = [
        "-- AUTO-GENERATED by tools/gen_data.py from the installed QuestieDB. Do not edit by hand;",
        "-- run the script again after Questie updates.",
        "local _, ns = ...",
        "",
        "-- [writ item] = { quest, wanted item, wanted item name, customer key, { {faction, rep}, ... } }",
        "-- The writ's own name is \"Craftsman's Writ: \" .. its wanted item's name.",
        "ns.WRITS = {",
    ]
    for item_id, quest_id, short, wants, wants_name, cust, rep in writs:
        rep_txt = "{" + ", ".join("{%d, %d}" % (r[0], r[1]) for r in rep) + "}"
        lines.append("    [%d] = { %s, %s, %s, %s, %s },  -- %s" % (
            item_id, quest_id or "nil", wants or "nil", lua_str(wants_name or short),
            lua_str(cust) if cust else "nil", rep_txt, short))
    lines += [
        "}",
        "",
        "-- [customer key] = { name, title, zone (AreaTable ID), x, y, friendly to (\"A\", \"H\", \"AH\" or nil) }",
        "-- Keys: n<npc id> for people, o<object id> for things you hand the goods to.",
        "ns.CUSTOMERS = {",
    ]
    for key in sorted(customers, key=lambda k: (customers[k][2][0], customers[k][0])):
        name, sub, (zone, x, y), friendly = customers[key]
        lines.append("    %s = { %s, %s, %d, %.2f, %.2f, %s }," % (
            key, lua_str(name), lua_str(sub) if sub else "nil", zone, x, y, lua_str(friendly) if friendly else "nil"))
    lines += [
        "}",
        "",
        "-- [zone] = { name, continent } for the zones customers stand in",
        "ns.CONTINENTS = { [0] = \"Eastern Kingdoms\", [1] = \"Kalimdor\" }",
        "ns.ZONES = {",
    ]
    for z in sorted(used_zones):
        zname, cont = zones.get(z, ("Zone " + str(z), -1))
        lines.append("    [%d] = { %s, %d }," % (z, lua_str(zname), cont))
    lines += [
        "}",
        "",
        "-- Reputation factions writs reward, and the side that earns each",
        "ns.REP_SIDE = { " + ", ".join("[%d] = %s" % (k, lua_str(v)) for k, v in sorted(REP_SIDE.items())) + " }",
        "",
        "-- [zone] = { { label, faction, x, y }, ... }: flight masters and inns only one faction can use,",
        "-- so a guarded town of that faction. Neutral hubs with both factions' services are left out.",
        "ns.TOWNS = {",
    ]
    by_zone = collections.defaultdict(list)
    for zone, x, y, side, label in towns:
        by_zone[zone].append((label, side, x, y))
    for zone in sorted(by_zone):
        entries = ", ".join("{ %s, %s, %.2f, %.2f }" % (lua_str(l), lua_str(s), x, y) for l, s, x, y in by_zone[zone])
        lines.append("    [%d] = { %s }," % (zone, entries))
    lines += ["}", "", "ns.SEALED_WRIT = %d" % SEALED_WRIT, ""]
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines))
    unknown_zones = [z for z in used_zones if z not in zones]
    print("%d writs, %d customers, %d zones, %d faction towns -> %s" % (len(writs), len(customers), len(used_zones), len(towns), OUT))
    print("no customer location (%d): %s" % (len(missing), ", ".join(missing)))
    if unknown_zones:
        print("zones without a continent:", unknown_zones)


if __name__ == "__main__":
    main()
