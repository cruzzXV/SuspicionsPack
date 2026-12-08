-- SuspicionsPack — BiS Route: the route, and what counts as a good alternative (WoW: Forever)
--
-- Pure Lua: everything it needs from the game comes in a context table, so the tests run it as
-- the game does. BisRoute.lua builds that context.
--
-- The route (tasks/todo.md, "Trajet : la règle"):
--   1. Every missing piece's sources become stops: an instance (or its wing), the vendors of a
--      zone, crafting, a reputation, the quests of a zone, a class quest, PvP, the world.
--   2. Greedy: the stop that gives the most missing pieces for its effort goes first, and takes
--      them; a piece's other sources are kept as "also".
--   3. A vendor that wants a currency: what the wallet pays now is a first step, cheapest first;
--      the rest waits for after the dungeons, with what is left to earn.
--   4. Order: buying and crafting, dungeons (neighbours together, by level), the rest of the
--      vendors, raids, quests, then reputation, PvP and world drops. Between trips, more pieces
--      first.
-- It is built once, at import, at a change of list and at login: it never moves while you play.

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

-- Effort of a stop, for the greedy choice, and the stage of the route it belongs to.
Route.COST = { vendor = 1, craft = 1, dungeon = 2, quest = 2, classquest = 3, raid = 4, rep = 5, pvp = 5, world = 6 }
Route.TIER = { vendor = 0, craft = 0, dungeon = 1, vendorLater = 1.5, raid = 2, quest = 3, classquest = 3,
               rep = 4, pvp = 4, world = 4 }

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

-- For the tests: forget what was parsed (the data was swapped).
function Route.ClearCache() itemCache = {} end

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

-- Each boss drops a Tarnished Undermine Real once a day, in the dungeons from Blackrock Depths' level
-- up (the Dungeon Journal's note on the real). Raids are not dungeons.
local REALS_FROM = 48
function Route.DropsReals(mapID)
    for _, inst in pairs(Data().instances) do
        if inst.map == mapID then return not inst.raid and (inst.level or 0) >= REALS_FROM end
    end
    return false
end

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

-- Whether `price` fits in what is left after `spent` ({ [currency] = n, gold = copper }).
local function Affordable(price, ctx, spent)
    if price.n and price.n > 0 and price.c then
        if (ctx.wallet(price.c) or 0) - (spent[price.c] or 0) < price.n then return false end
    end
    if price.g and price.g > 0 then
        if (ctx.money() or 0) - (spent.gold or 0) < price.g then return false end
    end
    return true
end

local function Spend(price, spent)
    if price.n and price.n > 0 and price.c then spent[price.c] = (spent[price.c] or 0) + price.n end
    if price.g and price.g > 0 then spent.gold = (spent.gold or 0) + price.g end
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

-- `list`: { items = { [slot] = { id } or false } }. `ctx`: faction, class, owned(itemID),
-- wallet(currency), money(), prices.
-- Returns the stops in order: { key, kind, zone, wing, got = { itemIDs }, pieces =
-- { [itemID] = { stops of that piece here } }, also = { [itemID] = { other keys } }, trip (same trip
-- as the stop before), spend, need, spent, unpriced = { [itemID] = true } }.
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

    -- Vendors: what the wallet pays now, cheapest first; the rest after the dungeons.
    local i = 1
    while i <= #chosen do
        local stop = chosen[i]
        if stop.kind == "vendor" then
            local priced = {}
            for _, id in ipairs(stop.got) do
                if Route.Price(id, ctx) then priced[#priced + 1] = id end
            end
            local spent, now, later = {}, {}, {}
            local order = {}
            for _, id in ipairs(stop.got) do order[#order + 1] = id end
            local function Amount(id)
                local p = Route.Price(id, ctx)
                return p and ((p.n or 0) * 1e9 + (p.g or 0)) or -1
            end
            sort(order, function(a, b)
                local x, y = Amount(a), Amount(b)
                if x ~= y then return x < y end
                return slotOf[a] < slotOf[b]
            end)
            stop.unpriced = {}
            for _, id in ipairs(order) do
                local price = Route.Price(id, ctx)
                if not price then
                    stop.unpriced[id] = true
                    now[#now + 1] = id
                elseif Affordable(price, ctx, spent) then
                    Spend(price, spent)
                    now[#now + 1] = id
                else
                    later[#later + 1] = id
                end
            end
            stop.spend = spent
            if #later > 0 then
                local need = {}
                for _, id in ipairs(later) do Spend(Route.Price(id, ctx), need) end
                local wait = { key = stop.key .. ":later", kind = "vendorLater", zone = stop.zone,
                               pieces = stop.pieces, also = stop.also, got = later, need = need, spent = spent }
                if #now > 0 then
                    stop.got = now
                    table.insert(chosen, i + 1, wait)
                    i = i + 1
                else
                    chosen[i] = wait
                end
            else
                stop.got = now
            end
        end
        i = i + 1
    end

    -- Trips: instances next to each other stay together, by level inside a trip.
    local groups, groupList = {}, {}
    for _, stop in ipairs(chosen) do
        local id = ((stop.kind == "dungeon" or stop.kind == "raid") and Data().clusters[stop.zone]) or stop.key
        local g = groups[id]
        if not g then
            g = { id = id, tier = Route.TIER[stop.kind], stops = {} }
            groups[id] = g
            groupList[#groupList + 1] = g
        end
        g.stops[#g.stops + 1] = stop
    end
    for _, g in ipairs(groupList) do
        sort(g.stops, function(a, b)
            local la, lb = Route.Level(a), Route.Level(b)
            if la ~= lb then return la < lb end
            local oa, ob = LfgOrder(a), LfgOrder(b)
            if oa ~= ob then return oa < ob end
            return a.key < b.key
        end)
        g.n, g.level = 0, math.huge
        for _, stop in ipairs(g.stops) do
            g.n = g.n + #stop.got
            g.level = math.min(g.level, Route.Level(stop))
        end
    end
    sort(groupList, function(a, b)
        if a.tier ~= b.tier then return a.tier < b.tier end
        if a.n ~= b.n then return a.n > b.n end
        if a.level ~= b.level then return a.level < b.level end
        return a.id < b.id
    end)

    local route = {}
    for _, g in ipairs(groupList) do
        for n, stop in ipairs(g.stops) do
            stop.trip = n > 1
            stop.taken = nil
            route[#route + 1] = stop
        end
    end
    route.nowhere = nowhere
    return route
end

-- The step a piece is in, and the stop: nil when it is not on the route.
function Route.StepOf(route, itemID)
    for i, stop in ipairs(route) do
        for _, id in ipairs(stop.got) do
            if id == itemID then return i, stop end
        end
    end
end

-- The first step with a piece still missing.
function Route.Next(route, owned)
    for i, stop in ipairs(route) do
        for _, id in ipairs(stop.got) do
            if not owned(id) then return i, stop end
        end
    end
end

-- The route's steps inside the instance whose map is `mapID`.
function Route.StepsIn(route, mapID)
    local steps = {}
    for i, stop in ipairs(route) do
        local inst = stop.zone and Data().instances[stop.zone]
        if inst and inst.map == mapID and (stop.kind == "dungeon" or stop.kind == "raid") then
            steps[#steps + 1] = i
        end
    end
    return steps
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
