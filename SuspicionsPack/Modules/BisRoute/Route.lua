-- SuspicionsPack — BiS Route: where each piece is had, which bosses drop them, and what counts as
-- a good alternative or another pick for a slot (WoW: Forever)
--
-- Pure Lua: everything it needs from the game comes in a context table, so the tests run it as
-- the game does. BisRoute.lua builds that context.
--
-- The route: the places a list's missing pieces come from, no steps, no order to follow.
--   1. Every missing piece's sources become places: an instance (or its wing), the vendors of a
--      zone, crafting, a reputation, the quests of a zone, a class quest, PvP, the world.
--   2. Greedy: the place that gives the most missing pieces for its effort takes them; a piece's
--      other sources are kept as "also".
--   3. Shown by kind (buying and crafting, dungeons, raids, quests, then reputation, PvP and world
--      drops), by level inside a kind. A vendor's pieces cheapest first, with what they cost.
-- It is built at import, at a change of list or of a piece, and at login: a piece looted is only
-- ticked, it never moves the others.

local SP = SuspicionsPack

local Route = {}
SP.BisRoute_Route = Route

local floor, tonumber, sort = math.floor, tonumber, table.sort

-- The 17 slots of a list (wowsims' ItemSlot order).
Route.SLOT = {
    HEAD = 1, NECK = 2, SHOULDER = 3, BACK = 4, CHEST = 5, WRIST = 6, HANDS = 7, WAIST = 8, LEGS = 9,
    FEET = 10, FINGER1 = 11, FINGER2 = 12, TRINKET1 = 13, TRINKET2 = 14, MAINHAND = 15, OFFHAND = 16,
    RANGED = 17,
}

-- Effort of a place, for the greedy choice, and the kind it is shown with.
Route.COST = { vendor = 1, craft = 1, dungeon = 2, quest = 2, classquest = 3, raid = 4, rep = 5, pvp = 5, world = 6 }
Route.TIER = { vendor = 0, craft = 0, dungeon = 1, raid = 2, quest = 3, classquest = 3, rep = 4, pvp = 4, world = 4 }

-- Quest sorts (a quest's negative zone) that are a class's quests: the class ID.
Route.CLASS_SORT = { [-61] = 9, [-81] = 1, [-82] = 7, [-141] = 2, [-161] = 8, [-162] = 4, [-261] = 3,
                     [-262] = 5, [-263] = 11 }

-- Below this item level the data ranks nothing: an item that low is beaten by anything ranked.
Route.MIN_ILVL = 45

local function Data() return SP.BisRouteData end

-- ============================================================
-- Reading the data
-- ============================================================
-- The rest of `id`'s line in one of the data's long strings, or nil.
local function Find(blob, id)
    if not blob then return nil end
    local key = "\n" .. id .. "\t"
    local _, e = blob:find(key, 1, true)
    if not e then return nil end
    local stop = blob:find("\n", e + 1, true)
    return blob:sub(e + 1, (stop or #blob + 1) - 1)
end
Route.Find = Find

local itemCache = {}   -- [itemID] = { sources, gear } or false

local function Split(text, sep)
    local list = {}
    if not text or text == "" then return list end
    local from = 1
    while true do
        local at = text:find(sep, from, true)
        list[#list + 1] = text:sub(from, (at or #text + 1) - 1)
        if not at then return list end
        from = at + 1
    end
end

local function ParseSource(text)
    local f = Split(text, ":")
    local kind = f[1]
    if kind == "d" then
        return { kind = "drop", npc = tonumber(f[2]) or 0, zone = tonumber(f[3]) or 0,
                 difficulty = tonumber(f[4]) or 0, name = f[5] }
    elseif kind == "q" then
        return { kind = "quest", quest = tonumber(f[2]) or 0, zone = tonumber(f[3]) or 0, faction = tonumber(f[4]) or 0 }
    elseif kind == "v" then
        return { kind = "vendor", npc = tonumber(f[2]) or 0, zone = tonumber(f[3]) or 0, faction = tonumber(f[4]) or 0 }
    elseif kind == "c" then
        return { kind = "craft", profession = tonumber(f[2]) or 0, spell = tonumber(f[3]) or 0 }
    elseif kind == "r" then
        return { kind = "rep", faction = tonumber(f[2]) or 0, standing = tonumber(f[3]) or 0 }
    elseif kind == "p" then
        return { kind = "pvp" }
    end
end

local function ParseGear(text)
    if not text or text == "" then return nil end
    local f = Split(text, ";")
    local gear = {
        type = tonumber(f[1]) or 0, armor = tonumber(f[2]) or 0, weapon = tonumber(f[3]) or 0,
        hand = tonumber(f[4]) or 0, ranged = tonumber(f[5]) or 0, classes = {},
        faction = tonumber(f[7]) or 0, effect = f[8] == "1", stats = {}, dps = tonumber(f[10]) or 0,
    }
    for _, c in ipairs(Split(f[6], ",")) do gear.classes[tonumber(c)] = true end
    for _, pair in ipairs(Split(f[9], ",")) do
        local k, v = pair:match("^(%d+)=([%d%.%-]+)$")
        if k then gear.stats[tonumber(k)] = tonumber(v) end
    end
    gear.anyClass = next(gear.classes) == nil
    return gear
end

local function Item(itemID)
    local entry = itemCache[itemID]
    if entry == nil then
        local line = Find(Data().items, itemID)
        if line then
            local tab = line:find("\t", 1, true)
            local sources = {}
            for _, s in ipairs(Split(tab and line:sub(1, tab - 1) or line, ";")) do
                sources[#sources + 1] = ParseSource(s)
            end
            entry = { sources = sources, gear = ParseGear(tab and line:sub(tab + 1)) }
        else
            entry = false
        end
        itemCache[itemID] = entry
    end
    return entry or nil
end

function Route.Sources(itemID)
    local entry = Item(itemID)
    return entry and entry.sources or {}
end

function Route.Gear(itemID)
    local entry = Item(itemID)
    return entry and entry.gear
end

function Route.NpcName(id) return Find(Data().npcs, id) end
function Route.QuestName(id) return Find(Data().quests, id) end

-- Drop chances per kill, in percent, before group loot rolls (Icy Veins' Forever database).
-- Only for drops the data knows, and not for raid bosses: Icy Veins gives none for them.
local chanceCache = {}   -- [itemID] = { [npc] = percent } or false

function Route.Chances(itemID)
    local chances = chanceCache[itemID]
    if chances == nil then
        chances = false
        local line = Find(Data().chances, itemID)
        if line then
            chances = {}
            for npc, pct in line:gmatch("(%d+)=([%d%.]+)") do chances[tonumber(npc)] = tonumber(pct) end
        end
        chanceCache[itemID] = chances
    end
    return chances or nil
end

function Route.Chance(itemID, npc)
    local chances = Route.Chances(itemID)
    return chances and chances[npc]
end

-- The chance a run gives at least one of these drops, from each one's chance (percents).
function Route.RunChance(pcts)
    local none = 1
    for _, pct in ipairs(pcts) do none = none * (1 - pct / 100) end
    return (1 - none) * 100
end

-- For the tests: forget what was parsed (the data was swapped).
function Route.ClearCache() itemCache = {}; chanceCache = {} end

-- ============================================================
-- Instances
-- ============================================================
function Route.Instance(zone) return Data().instances[zone] end

-- A stop's level: its wing's, else its instance's; 0 outside instances.
function Route.Level(stop)
    local inst = stop.zone and Data().instances[stop.zone]
    if not inst then return 0 end
    if stop.wing and stop.wing > 0 and inst.wings and inst.wings[stop.wing] then return inst.wings[stop.wing] end
    return inst.level or 0
end

-- The Tarnished Undermine Reals a boss gives once a day, by the encounter its death fires in that
-- instance's map; 0 for none. Many dungeon bosses give none (Dire Maul's guards, the first ones of
-- Blackrock Depths), no raid boss does.
function Route.RealsOf(encounterID, mapID)
    local here = (Data().reals or {})[mapID]
    return here and here[encounterID] or 0
end

function Route.DropsReals(mapID) return (Data().reals or {})[mapID] ~= nil end

local function LfgOrder(stop)
    if stop.wing and stop.wing > 0 then return stop.wing end
    local inst = stop.zone and Data().instances[stop.zone]
    return inst and inst.lfg or 0
end

-- ============================================================
-- A piece's stops
-- ============================================================
-- Each source of `itemID` as { key, kind, ... } for this character, or nothing when it cannot
-- use it (the other faction's quest or vendor, another class's quest).
function Route.StopsOf(itemID, ctx)
    local D = Data()
    local out = {}
    for _, s in ipairs(Route.Sources(itemID)) do
        if s.kind == "drop" then
            local inst = s.difficulty > 0 and D.instances[s.zone]
            if inst then
                local wing = D.wingOfNpc[s.npc] or 0
                out[#out + 1] = { key = "i:" .. s.zone .. ":" .. wing, kind = inst.raid and "raid" or "dungeon",
                                  zone = s.zone, wing = wing, source = s }
            else
                out[#out + 1] = { key = "world", kind = "world", source = s }
            end
        elseif s.kind == "quest" then
            local mine = s.faction == 0 or s.faction == ctx.faction
            local inst = s.zone > 0 and D.instances[s.zone]
            if not mine then
                -- the other faction's
            elseif inst then
                local wing = D.wingOfQuest[s.quest] or 0
                out[#out + 1] = { key = "i:" .. s.zone .. ":" .. wing, kind = inst.raid and "raid" or "dungeon",
                                  zone = s.zone, wing = wing, source = s }
            elseif s.zone < 0 then
                local cls = Route.CLASS_SORT[s.zone]
                if cls == ctx.class then
                    out[#out + 1] = { key = "cq", kind = "classquest", class = cls, source = s }
                elseif not cls then
                    out[#out + 1] = { key = "q:" .. s.zone, kind = "quest", zone = s.zone, source = s }
                end
            else
                out[#out + 1] = { key = "q:" .. s.zone, kind = "quest", zone = s.zone, source = s }
            end
        elseif s.kind == "vendor" then
            if s.faction == 0 or s.faction == ctx.faction then
                out[#out + 1] = { key = "v:" .. s.zone, kind = "vendor", zone = s.zone, source = s }
            end
        elseif s.kind == "craft" then
            out[#out + 1] = { key = "craft", kind = "craft", source = s }
        elseif s.kind == "rep" then
            out[#out + 1] = { key = "r:" .. s.faction, kind = "rep", source = s }
        elseif s.kind == "pvp" then
            out[#out + 1] = { key = "pvp", kind = "pvp", source = s }
        end
    end
    return out
end

-- ============================================================
-- Prices
-- ============================================================
-- What a vendor asks for `itemID`: { c = currency, n = amount, g = copper }, learned in game
-- first, else shipped; nil when nobody has looked yet.
function Route.Price(itemID, ctx)
    local learned = ctx.prices and ctx.prices[itemID]
    if learned then return learned end
    return Data().prices[itemID]
end

-- `price` added to `into` ({ [currency] = n, gold = copper }).
local function AddPrice(price, into)
    if price.n and price.n > 0 and price.c then into[price.c] = (into[price.c] or 0) + price.n end
    if price.g and price.g > 0 then into.gold = (into.gold or 0) + price.g end
end

-- ============================================================
-- The route
-- ============================================================
local function SortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    return keys
end

-- `list`: { items = { [slot] = { id } or false } }. `ctx`: faction, class, owned(itemID), prices.
-- Returns the places: { key, kind, zone, wing, got = { itemIDs }, pieces = { [itemID] = { sources of
-- that piece here } }, also = { [itemID] = { other keys } }; for a vendor, cost = { [currency] = n,
-- gold = copper } of all its pieces and unpriced = { [itemID] = true } }, and route.nowhere.
function Route.Build(list, ctx)
    local slotOf = {}
    local missing = {}
    for slot = 1, 17 do
        local spec = list.items[slot]
        if spec and spec.id and not slotOf[spec.id] then
            slotOf[spec.id] = slot
            if not ctx.owned(spec.id) then missing[#missing + 1] = spec.id end
        end
    end

    -- Every stop, with the pieces it can give.
    local stops = {}
    for _, id in ipairs(missing) do
        for _, s in ipairs(Route.StopsOf(id, ctx)) do
            local stop = stops[s.key]
            if not stop then
                stop = { key = s.key, kind = s.kind, zone = s.zone, wing = s.wing, class = s.class, pieces = {} }
                stops[s.key] = stop
            end
            local here = stop.pieces[id]
            if not here then here = {}; stop.pieces[id] = here end
            here[#here + 1] = s.source
        end
    end
    local keys = SortedKeys(stops)

    -- Greedy: most pieces for the effort; a tie goes to the lower level.
    local left, leftCount = {}, 0
    for _, id in ipairs(missing) do left[id] = true; leftCount = leftCount + 1 end
    local chosen = {}
    while leftCount > 0 do
        local best, bestScore
        for _, key in ipairs(keys) do
            local stop = stops[key]
            if not stop.taken then
                local n = 0
                for id in pairs(stop.pieces) do if left[id] then n = n + 1 end end
                if n > 0 then
                    local score = n / Route.COST[stop.kind]
                    if not best or score > bestScore
                        or (score == bestScore and Route.Level(stop) < Route.Level(best)) then
                        best, bestScore = stop, score
                    end
                end
            end
        end
        if not best then break end   -- what is left has no source for this character
        best.taken = true
        local got = {}
        for id in pairs(best.pieces) do
            if left[id] then got[#got + 1] = id; left[id] = nil; leftCount = leftCount - 1 end
        end
        sort(got, function(a, b) return slotOf[a] < slotOf[b] end)
        best.got = got
        chosen[#chosen + 1] = best
    end

    local nowhere = {}   -- pieces with no source this character can use
    for id in pairs(left) do nowhere[#nowhere + 1] = id end
    sort(nowhere, function(a, b) return slotOf[a] < slotOf[b] end)

    for _, stop in ipairs(chosen) do
        stop.also = {}
        for _, id in ipairs(stop.got) do
            local others = {}
            for _, key in ipairs(keys) do
                if key ~= stop.key and stops[key].pieces[id] then others[#others + 1] = key end
            end
            stop.also[id] = others
        end
    end

    -- Vendors: their pieces cheapest first (those with no price yet first: their vendor is to be
    -- opened), and what they all cost.
    for _, stop in ipairs(chosen) do
        if stop.kind == "vendor" then
            local function Amount(id)
                local p = Route.Price(id, ctx)
                return p and ((p.n or 0) * 1e9 + (p.g or 0)) or -1
            end
            sort(stop.got, function(a, b)
                local x, y = Amount(a), Amount(b)
                if x ~= y then return x < y end
                return slotOf[a] < slotOf[b]
            end)
            stop.cost, stop.unpriced = {}, {}
            for _, id in ipairs(stop.got) do
                local price = Route.Price(id, ctx)
                if price then AddPrice(price, stop.cost) else stop.unpriced[id] = true end
            end
        end
    end

    -- By kind, then level, then the game's own order of its dungeons.
    sort(chosen, function(a, b)
        local ta, tb = Route.TIER[a.kind], Route.TIER[b.kind]
        if ta ~= tb then return ta < tb end
        local la, lb = Route.Level(a), Route.Level(b)
        if la ~= lb then return la < lb end
        local oa, ob = LfgOrder(a), LfgOrder(b)
        if oa ~= ob then return oa < ob end
        return a.key < b.key
    end)
    for _, stop in ipairs(chosen) do stop.taken = nil end
    chosen.nowhere = nowhere
    return chosen
end

-- The place a piece is in: nil when it is not on the route.
function Route.StopOf(route, itemID)
    for _, stop in ipairs(route) do
        for _, id in ipairs(stop.got) do
            if id == itemID then return stop end
        end
    end
end

-- ============================================================
-- Bosses
-- ============================================================
-- [encounterID] = { npcs }, from the data's bosses; built the first time a kill is heard.
local npcsOfEncounter
function Route.NpcsOfEncounter(encounterID)
    if not npcsOfEncounter then
        npcsOfEncounter = {}
        for npc, b in pairs(Data().bosses or {}) do
            for k = 2, #b do
                local list = npcsOfEncounter[b[k]]
                if not list then list = {}; npcsOfEncounter[b[k]] = list end
                list[#list + 1] = npc
            end
        end
        for _, list in pairs(npcsOfEncounter) do sort(list) end
    end
    return npcsOfEncounter[encounterID] or {}
end

-- The zones (instances of the data) whose map is `mapID`.
function Route.ZonesOfMap(mapID)
    local zones = {}
    for zone, inst in pairs(Data().instances) do
        if inst.map == mapID then zones[#zones + 1] = zone end
    end
    sort(zones)
    return zones
end

-- What is left to get in the instance of `zones` (from ZonesOfMap, or found by name): one row per
-- boss with the list's missing pieces it drops, in the instance's order (encounters first, then
-- bosses whose death the game does not tell), then the instance's quests, then trash.
-- Row: { kind = "boss" | "quest" | "trash", npc, quest, name, order, pieces = { itemIDs by slot } }.
-- `ctx`: faction, owned(itemID).
function Route.BossesIn(list, zones, ctx)
    local here = {}
    for _, z in ipairs(zones) do here[z] = true end
    local rows, byKey, slotOf = {}, {}, {}
    local function Row(key, fill)
        local row = byKey[key]
        if not row then
            row = fill
            row.pieces = {}
            byKey[key] = row
            rows[#rows + 1] = row
        end
        return row
    end
    local function Add(row, id)
        for _, have in ipairs(row.pieces) do if have == id then return end end
        row.pieces[#row.pieces + 1] = id
    end
    for slot = 1, 17 do
        local spec = list.items[slot]
        local id = spec and spec.id
        if id and not slotOf[id] then
            slotOf[id] = slot
            if not ctx.owned(id) then
                for _, s in ipairs(Route.Sources(id)) do
                    if s.kind == "drop" and s.difficulty > 0 and here[s.zone] then
                        if s.npc > 0 then
                            local b = (Data().bosses or {})[s.npc]
                            Add(Row("b" .. s.npc, { kind = "boss", npc = s.npc, order = b and b[1] }), id)
                        else
                            local name = s.name or "Trash"
                            Add(Row("t" .. name, { kind = "trash", name = name }), id)
                        end
                    elseif s.kind == "quest" and here[s.zone] and (s.faction == 0 or s.faction == ctx.faction) then
                        Add(Row("q" .. s.quest, { kind = "quest", quest = s.quest }), id)
                    end
                end
            end
        end
    end
    local RANK = { boss = 1, quest = 3, trash = 4 }
    local function Rank(row) return (row.kind == "boss" and not row.order) and 2 or RANK[row.kind] end
    sort(rows, function(a, b)
        local ra, rb = Rank(a), Rank(b)
        if ra ~= rb then return ra < rb end
        if a.order and b.order and a.order ~= b.order then return a.order < b.order end
        if a.kind == "boss" then
            local na, nb = Route.NpcName(a.npc) or "", Route.NpcName(b.npc) or ""
            if na ~= nb then return na < nb end
            return a.npc < b.npc
        end
        if a.kind == "quest" then return a.quest < b.quest end
        return a.name < b.name
    end)
    for _, row in ipairs(rows) do
        sort(row.pieces, function(a, b) return slotOf[a] < slotOf[b] end)
    end
    return rows
end

-- ============================================================
-- Alternatives
-- ============================================================
-- The spec's weights: the link's own first, else the data's for its spec; nil when wowsims
-- ranks nothing for it.
function Route.Weights(list)
    if list.weights and list.weights.w then return list.weights end
    local spec = list.spec and Data().specs[list.spec]
    if spec and spec.w then return { w = spec.w, p = spec.p or {} } end
end

-- The pseudo stat a weapon's DPS counts as, in a slot.
local DPS_OF_SLOT = { [15] = 0, [16] = 1, [17] = 2 }

-- An item's EP in `slot`, as the wowsims site sums it; nil when it cannot be ranked (no data,
-- or an effect the weights do not count).
function Route.EP(itemID, weights, slot)
    local gear = Route.Gear(itemID)
    if not gear or gear.effect then return nil end
    local ep = 0
    for stat, value in pairs(gear.stats) do
        ep = ep + value * (weights.w[stat] or 0)
    end
    local pseudo = DPS_OF_SLOT[slot]
    if gear.dps > 0 and pseudo then ep = ep + gear.dps * ((weights.p or {})[pseudo] or 0) end
    return ep
end

-- The list's slots an item can go in, given what the list holds there.
local function SlotsFor(gear, list)
    local t = gear.type
    if t >= 1 and t <= 10 then return { t } end
    if t == 11 then return { 11, 12 } end
    if t == 12 then return {} end                   -- trinkets: wowsims ranks none
    if t == 14 then return { 17 } end
    if t == 13 then
        local main = list.items[15] and Route.Gear(list.items[15].id)
        local listTwoHand = main and main.hand == 4
        local hasOff = list.items[16] and true or false
        if gear.hand == 4 then return (listTwoHand or not main) and not hasOff and { 15 } or {} end
        if gear.hand == 1 then return (not listTwoHand) and { 15 } or {} end
        if gear.hand == 3 then return hasOff and { 16 } or {} end
        if gear.hand == 2 then
            local slots = {}
            if not listTwoHand then slots[#slots + 1] = 15 end
            if hasOff then slots[#slots + 1] = 16 end
            return slots
        end
    end
    return {}
end

-- What is worn in a slot, as an EP to beat: 0 for nothing or an item too low to be ranked; nil
-- when it cannot be ranked (an effect, random bonuses).
local function WornEP(itemID, weights, slot, ctx)
    if not itemID then return 0 end
    local ep = Route.EP(itemID, weights, slot)
    if ep then return ep end
    local gear = Route.Gear(itemID)
    if not gear and ctx.itemLevel and (ctx.itemLevel(itemID) or 0) > 0
        and ctx.itemLevel(itemID) < Route.MIN_ILVL then
        return 0
    end
    return nil
end

-- Whether `itemID` is a good alternative for `list` right now: same slot, usable, beats in EP
-- what is worn there while that slot's BiS is not yours. Returns { slot, ep, worn, bis, bisEP }
-- or nil. `ctx`: class, faction, owned(itemID), worn(slot) → itemID, canWear(gear) → bool,
-- itemLevel(itemID).
function Route.Alternative(list, itemID, ctx)
    local weights = Route.Weights(list)
    if not weights then return nil end
    local gear = Route.Gear(itemID)
    if not gear or gear.effect then return nil end
    if not gear.anyClass and not gear.classes[ctx.class] then return nil end
    if gear.faction ~= 0 and gear.faction ~= ctx.faction then return nil end
    if ctx.canWear and not ctx.canWear(gear) then return nil end

    local best
    for _, slot in ipairs(SlotsFor(gear, list)) do
        local bis = list.items[slot]
        if bis and bis.id ~= itemID and not ctx.owned(bis.id) then
            local ep = Route.EP(itemID, weights, slot)
            local worn
            if slot == 11 or slot == 12 then
                -- The weaker of the two rings is the one it would replace.
                local a = WornEP(ctx.worn(11), weights, 11, ctx)
                local b = WornEP(ctx.worn(12), weights, 12, ctx)
                if a and b then worn = math.min(a, b) end
                if ctx.worn(11) == itemID or ctx.worn(12) == itemID then worn = nil end
            else
                if ctx.worn(slot) ~= itemID then worn = WornEP(ctx.worn(slot), weights, slot, ctx) end
            end
            if ep and worn and ep > worn and (not best or ep - worn > best.ep - best.worn) then
                best = { slot = slot, ep = ep, worn = worn, bis = bis.id, bisEP = Route.EP(bis.id, weights, slot) }
            end
        end
    end
    return best
end

-- Rounded as the site shows EP.
function Route.Round(ep) return floor(ep + 0.5) end

-- ============================================================
-- What each piece gains
-- ============================================================
-- Each piece of the list against what is worn in its slot, with the list's weights. Rings and
-- trinkets: a piece worn in either slot of the pair is matched with that slot, the rest slot by slot.
-- Returns nil without weights, else
--   [slot] = { ep, worn, gain } (gain 0 for a piece worn) or { unranked = true } (no EP for the
--   piece or for what is worn: a trinket, an effect, random bonuses);
--   wornSum, bisSum: over the slots both sides are ranked; unranked: those slots, in order;
--   top: [slot] = true for the three biggest gains.
function Route.Gains(list, ctx)
    local weights = Route.Weights(list)
    if not weights then return nil end
    local against = {}
    for slot = 1, 17 do against[slot] = ctx.worn(slot) end
    for _, pair in ipairs({ { 11, 12 }, { 13, 14 } }) do
        local a, b = pair[1], pair[2]
        local pa, pb = list.items[a] and list.items[a].id, list.items[b] and list.items[b].id
        local wa, wb = against[a], against[b]
        if (pa and pa == wb and pa ~= wa) or (pb and pb == wa and pb ~= wb) then
            against[a], against[b] = wb, wa
        end
    end
    local out = { wornSum = 0, bisSum = 0, unranked = {}, top = {} }
    local gaining = {}
    for slot = 1, 17 do
        local piece = list.items[slot]
        if piece then
            local ep = Route.EP(piece.id, weights, slot)
            local worn = ep and (against[slot] == piece.id and ep or WornEP(against[slot], weights, slot, ctx))
            if not worn then
                out[slot] = { unranked = true }
                out.unranked[#out.unranked + 1] = slot
            else
                out[slot] = { ep = ep, worn = worn, gain = ep - worn }
                out.wornSum, out.bisSum = out.wornSum + worn, out.bisSum + ep
                if ep - worn > 0 then gaining[#gaining + 1] = slot end
            end
        end
    end
    sort(gaining, function(a, b)
        if out[a].gain ~= out[b].gain then return out[a].gain > out[b].gain end
        return a < b
    end)
    for i = 1, math.min(3, #gaining) do out.top[gaining[i]] = true end
    return out
end

-- ============================================================
-- Another piece for a slot
-- ============================================================
-- The item types (wowsims' ItemType) a list slot takes; SlotsFor then says yes or no.
local TYPE_OF_SLOT = { [11] = 11, [12] = 11, [13] = 12, [14] = 12, [15] = 13, [16] = 13, [17] = 14 }

-- The pieces that could go in `slot` instead of the list's, best EP first, at most `n`: ranked with
-- the list's weights, worn by this character (class, faction, proficiencies), with a source it can
-- use. Returns { { id, ep } }, or nil and why: "trinket" (wowsims ranks none), "weights" (none for
-- this spec). `ctx`: class, faction, canWear(gear), as Alternative.
function Route.Candidates(list, slot, ctx, n)
    if slot == 13 or slot == 14 then return nil, "trinket" end
    local weights = Route.Weights(list)
    if not weights then return nil, "weights" end
    local want = TYPE_OF_SLOT[slot] or slot
    local current = list.items[slot] and list.items[slot].id
    local other = (slot == 11 and list.items[12]) or (slot == 12 and list.items[11]) or nil
    local found = {}
    for idText, typeText in Data().items:gmatch("\n(%d+)\t[^\t\n]*\t(%d+);[^\n]*") do
        local id = tonumber(idText)
        if tonumber(typeText) == want and id ~= current and not (other and other.id == id) then
            local gear = Route.Gear(id)
            local fits = false
            for _, s in ipairs(gear and SlotsFor(gear, list) or {}) do if s == slot then fits = true end end
            if fits and not gear.effect and (gear.anyClass or gear.classes[ctx.class])
                and (gear.faction == 0 or gear.faction == ctx.faction)
                and (not ctx.canWear or ctx.canWear(gear)) and #Route.StopsOf(id, ctx) > 0 then
                local ep = Route.EP(id, weights, slot)
                if ep then found[#found + 1] = { id = id, ep = ep } end
            end
        end
    end
    sort(found, function(a, b)
        if a.ep ~= b.ep then return a.ep > b.ep end
        return a.id < b.id
    end)
    for k = #found, (n or #found) + 1, -1 do found[k] = nil end
    return found
end

-- Whether an item of `equipLoc` (the game's INVTYPE_*) goes in a list slot.
local SLOT_FITS = {
    { INVTYPE_HEAD = true }, { INVTYPE_NECK = true }, { INVTYPE_SHOULDER = true }, { INVTYPE_CLOAK = true },
    { INVTYPE_CHEST = true, INVTYPE_ROBE = true }, { INVTYPE_WRIST = true }, { INVTYPE_HAND = true },
    { INVTYPE_WAIST = true }, { INVTYPE_LEGS = true }, { INVTYPE_FEET = true },
    { INVTYPE_FINGER = true }, { INVTYPE_FINGER = true }, { INVTYPE_TRINKET = true }, { INVTYPE_TRINKET = true },
    { INVTYPE_WEAPON = true, INVTYPE_2HWEAPON = true, INVTYPE_WEAPONMAINHAND = true },
    { INVTYPE_WEAPON = true, INVTYPE_WEAPONOFFHAND = true, INVTYPE_SHIELD = true, INVTYPE_HOLDABLE = true },
    { INVTYPE_RANGED = true, INVTYPE_RANGEDRIGHT = true, INVTYPE_THROWN = true, INVTYPE_RELIC = true },
}
function Route.SlotFits(slot, equipLoc)
    return SLOT_FITS[slot] and SLOT_FITS[slot][equipLoc] or false
end
