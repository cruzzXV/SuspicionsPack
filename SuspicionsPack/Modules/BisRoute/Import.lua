-- SuspicionsPack — BiS Route: reading a wowsims or Wowhead gear planner link, and writing the text
-- wowsims' imports read (WoW: Forever only, see the .toc gate)
--
-- A wowsims.com/forever page keeps the whole sim in its address, after the "#":
-- base64url( zlib( protobuf IndividualSimSettings ) ). Of that, the list needs the player
-- (class, race, spec, name) and its 17 pieces of gear, and the EP weights when the link has its
-- own. Field numbers are wowsims' (proto/ui.proto, api.proto, common.proto).
--
-- Pure Lua apart from LibDeflate: the tests run it as the game does.

local SP = SuspicionsPack

local Import = {}
SP.BisImport = Import

local byte, char, sub, floor = string.byte, string.char, string.sub, math.floor

-- The 17 slots, in wowsims' ItemSlot order: the order of the link's gear.
Import.SLOTS = 17

-- ============================================================
-- base64url
-- ============================================================
local DECODE = {}
do
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
    for i = 1, #alphabet do DECODE[byte(alphabet, i)] = i - 1 end
    DECODE[byte("-")], DECODE[byte("_")] = 62, 63   -- url form
    DECODE[byte("+")], DECODE[byte("/")] = 62, 63   -- the plain form, if a site re-encoded it
end

-- Bytes, or nil when a character is not base64.
local function Base64(text)
    local out, n = {}, 0
    local bits, count = 0, 0
    for i = 1, #text do
        local b = byte(text, i)
        local v = DECODE[b]
        if v then
            bits = bits * 64 + v
            count = count + 6
            if count >= 8 then
                count = count - 8
                local value = floor(bits / 2 ^ count)
                bits = bits - value * 2 ^ count
                n = n + 1
                out[n] = char(value)
            end
        elseif b ~= 61 then   -- "=" pads the end
            return nil
        end
    end
    return table.concat(out)
end

-- ============================================================
-- Protobuf: the few wire types the messages use
-- ============================================================
-- A varint at `pos`: value, next position. Values past 2^53 lose their low bits; none we read
-- comes near. A negative int32 is sent as ten bytes: it comes back negative.
local function Varint(s, pos)
    local value, scale = 0, 1
    for i = pos, pos + 9 do
        local b = byte(s, i)
        if not b then return nil end
        value = value + (b % 128) * scale
        if b < 128 then
            if value >= 2 ^ 63 then value = value - 2 ^ 64 end
            return value, i + 1
        end
        scale = scale * 128
    end
    return nil
end

-- Little-endian IEEE 754 double at `pos`.
local function Double(s, pos)
    local b1, b2, b3, b4, b5, b6, b7, b8 = byte(s, pos, pos + 7)
    if not b8 then return nil end
    local sign = b8 >= 128 and -1 or 1
    local exponent = (b8 % 128) * 16 + floor(b7 / 16)
    local mantissa = ((((((b7 % 16) * 256 + b6) * 256 + b5) * 256 + b4) * 256 + b3) * 256 + b2) * 256 + b1
    if exponent == 0 then return sign * mantissa * 2 ^ -1074 end
    if exponent == 2047 then return nil end   -- infinity or NaN: not a weight
    return sign * (1 + mantissa / 2 ^ 52) * 2 ^ (exponent - 1023)
end

-- Calls fn(field, wire, value) for each field of a message: a number for wire types 0, 1 and 5
-- (1 as a double), the bytes for type 2. False when the bytes do not parse.
local function Fields(s, fn)
    local pos, len = 1, #s
    while pos <= len do
        local key
        key, pos = Varint(s, pos)
        if not key then return false end
        local field, wire = floor(key / 8), key % 8
        if wire == 0 then
            local v
            v, pos = Varint(s, pos)
            if not v then return false end
            fn(field, wire, v)
        elseif wire == 1 then
            local v = Double(s, pos)
            if pos + 7 > len then return false end
            fn(field, wire, v)
            pos = pos + 8
        elseif wire == 2 then
            local size
            size, pos = Varint(s, pos)
            if not size or size < 0 or pos + size - 1 > len then return false end
            fn(field, wire, sub(s, pos, pos + size - 1))
            pos = pos + size
        elseif wire == 5 then
            if pos + 3 > len then return false end
            fn(field, wire, nil)
            pos = pos + 4
        else
            return false
        end
    end
    return true
end

-- A packed repeated double (or the unpacked form, one field each).
local function Doubles(bytes)
    local list = {}
    for pos = 1, #bytes - 7, 8 do list[#list + 1] = Double(bytes, pos) or 0 end
    return list
end

-- ============================================================
-- The messages
-- ============================================================
-- Each class's specs, as Player's oneof spec fields (api.proto), and the spec each talent tree
-- means, in the game's tree order: false where a tree is two specs (Feral: cat or bear).
local CLASS_SPECS = {
    [1]  = { specs = { 37, 38 }, trees = { 37, 37, 38 } },            -- Warrior: DPS (Arms, Fury), Protection
    [2]  = { specs = { 21, 22, 23 }, trees = { 21, 22, 23 } },        -- Paladin: Holy, Protection, Retribution
    [3]  = { specs = { 17 } },                                         -- Hunter
    [4]  = { specs = { 29 } },                                         -- Rogue
    [5]  = { specs = { 55, 24 }, trees = { 55, 55, 24 } },            -- Priest: Healer (Discipline, Holy), DPS (Shadow)
    [7]  = { specs = { 30, 31, 32 }, trees = { 30, 31, 32 } },        -- Shaman: Elemental, Enhancement, Restoration
    [8]  = { specs = { 20 } },                                         -- Mage
    [9]  = { specs = { 35 } },                                         -- Warlock
    [11] = { specs = { 12, 13, 53, 14 }, trees = { 12, false, 14 } }, -- Druid: Balance, Feral cat and bear, Restoration
}
-- The spec fields a link can carry.
local SPEC_FIELDS = {}
for _, c in pairs(CLASS_SPECS) do
    for _, spec in ipairs(c.specs) do SPEC_FIELDS[spec] = true end
end

-- A class's specs, in tree order (empty for a class Forever does not have).
function Import.SpecsOf(class)
    local c = CLASS_SPECS[class]
    local out = {}
    for i, spec in ipairs(c and c.specs or {}) do out[i] = spec end
    return out
end

local function ReadItemSpec(bytes)
    local spec = { id = 0, suffix = 0, enchant = 0 }
    local ok = Fields(bytes, function(field, wire, v)
        if wire ~= 0 then return end
        if field == 1 then spec.id = v
        elseif field == 2 then spec.suffix = v
        elseif field == 3 then spec.enchant = v end
    end)
    return ok and spec or nil
end

local function ReadEquipment(bytes)
    local items = {}
    local ok = Fields(bytes, function(field, wire, v)
        if field == 1 and wire == 2 then
            items[#items + 1] = ReadItemSpec(v) or false
        end
    end)
    return ok and items or nil
end

local function ReadUnitStats(bytes)
    local stats, pseudo = {}, {}
    local ok = Fields(bytes, function(field, wire, v)
        local into = (field == 1 and stats) or (field == 2 and pseudo)
        if not into then return end
        if wire == 2 then
            for _, d in ipairs(Doubles(v)) do into[#into + 1] = d end
        elseif wire == 1 then
            into[#into + 1] = v
        end
    end)
    if not ok then return nil end
    -- As the data's weights: [index] = weight, zeros left out, indices from 0.
    local w, p, any = {}, {}, false
    for i, d in ipairs(stats) do if d ~= 0 then w[i - 1] = d; any = true end end
    for i, d in ipairs(pseudo) do if d ~= 0 then p[i - 1] = d; any = true end end
    return any and { w = w, p = p } or nil
end

local function ReadPlayer(bytes)
    local player = {}
    local equipment
    local ok = Fields(bytes, function(field, wire, v)
        if field == 1 and wire == 0 then player.race = v
        elseif field == 2 and wire == 0 then player.class = v
        elseif field == 3 and wire == 2 then equipment = v
        elseif field == 51 and wire == 2 then player.name = v
        elseif SPEC_FIELDS[field] and wire == 2 then player.spec = field
        end
    end)
    if not ok then return nil end
    player.items = equipment and ReadEquipment(equipment) or {}
    if equipment and not player.items then return nil end
    return player
end

-- ============================================================
-- A Wowhead gear planner link
-- ============================================================
-- wowhead.com/forever/gear-planner/<class>/<race>/<code>. The code's first character is its
-- format; format 5, the one Wowhead writes, holds six bits per character and numbers of variable
-- length, a number's leading bits saying how many characters follow. After the format: game
-- version, gender, level, the talents, two strings, then the items, each its flags, Wowhead's
-- slot, the item, then what its flags announce. After wowsims' reader of the same links
-- (ui/features/import-export/importers/wowhead_hash.ts, MIT). The link names no spec.
local WH_FORMAT = 5
local WH = {}
do
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
    for i = 1, #alphabet do WH[byte(alphabet, i)] = i - 1 end
end

-- Wowhead's inventory slots, as the list's 17 (the shirt, 4, and the tabard, 19, left out).
local WH_SLOTS = {
    [1] = 1, [2] = 2, [3] = 3, [15] = 4, [5] = 5, [9] = 6, [10] = 7, [6] = 8, [7] = 9, [8] = 10,
    [11] = 11, [12] = 12, [13] = 13, [14] = 14, [16] = 15, [17] = 16, [18] = 17,
}
local WH_CLASSES = {
    warrior = 1, paladin = 2, hunter = 3, rogue = 4, priest = 5, shaman = 7, mage = 8, warlock = 9, druid = 11,
}
-- As wowsims' Race (common.proto), the numbers its links give.
local WH_RACES = {
    ["blood-elf"] = 1, dwarf = 2, gnome = 3, human = 4, ["night-elf"] = 5, orc = 6, tauren = 7, troll = 8,
    undead = 9, ["high-order-skyborne"] = 10, ["windshaper-skyborne"] = 11,
}

-- The code's numbers, one by one: Number() reads the next (0 once the code runs out), Left() is
-- how many characters remain (below 0 when a number ran past the end).
local function WowheadReader(code)
    local chars = {}
    for i = 1, #code do
        local v = WH[byte(code, i)]
        if not v then return nil end
        chars[i] = v
    end
    local pos = 1
    local r = {}
    function r.Left() return #chars - pos + 1 end
    function r.Number()
        local first = chars[pos]
        pos = pos + 1
        if not first then return 0 end
        local extra, lead = 0, first
        while lead >= 32 do
            extra = extra + 1
            lead = (lead * 2) % 64
        end
        local value, offset = extra < 6 and first % 2 ^ (5 - extra) or 0, 0
        for n = 1, extra do
            offset = offset + 2 ^ (5 * n)
            value = value * 64 + (chars[pos] or 0)
            pos = pos + 1
        end
        return value + offset
    end
    function r.Skip(n) pos = pos + n end
    return r
end

-- The three trees' points: each tree its talent count, then its digits seven to a number, three
-- bits each.
local function WowheadTalents(r)
    local points = {}
    for tree = 1, 3 do
        local sum, count = 0, r.Number()
        while count > 0 and r.Left() > 0 do
            local packed = r.Number()
            for _ = 1, 7 do
                if count == 0 then break end
                sum = sum + packed % 8
                packed = floor(packed / 8)
                count = count - 1
            end
        end
        points[tree] = sum
    end
    return points
end

-- The spec of the tree with the most points, when that tree is one spec; a class with one spec
-- has it whatever the talents.
local function SpecOfTalents(class, points)
    local c = CLASS_SPECS[class]
    if not c then return nil end
    if #c.specs == 1 then return c.specs[1] end
    local best, most, tie = nil, 0, false
    for tree = 1, 3 do
        if points[tree] > most then best, most, tie = tree, points[tree], false
        elseif points[tree] == most and most > 0 then tie = true end
    end
    if not best or tie or not c.trees then return nil end
    return c.trees[best] or nil
end

local function DecodeWowhead(text)
    local path, rest = text:match("wowhead%.com/(.-)gear%-planner/?(.*)$")
    local forever = false
    for part in path:gmatch("[^/]+") do
        if part:lower() == "forever" then forever = true end
    end
    if not forever then
        -- Another game's planner; a two-letter first part is a language, the planner retail's.
        local first = path:match("^([%w%-]+)/")
        return nil, "whother", (first and #first > 2) and first or "retail"
    end
    local classSlug, raceSlug, code = rest:match("^([%a%-]+)/([%a%-]+)/?([%w_%-]*)")
    if not classSlug then return nil, "nogear" end
    local class = WH_CLASSES[classSlug:lower()]
    if not class then return nil, "class" end
    if code == "" then return nil, "nogear" end
    if WH[byte(code, 1)] ~= WH_FORMAT then return nil, "whformat" end
    local r = WowheadReader(code:sub(2))
    if not r then return nil, "cut" end
    r.Number()   -- game version (16: Forever)
    r.Number()   -- gender
    r.Number()   -- level
    local points = WowheadTalents(r)
    r.Skip(r.Number())   -- the talent calculator's own string
    r.Skip(r.Number())   -- and another
    if r.Left() <= 0 then return nil, "cut" end   -- even a planner with no gear writes its count

    local items, any = {}, false
    for slot = 1, Import.SLOTS do items[slot] = false end
    local count = r.Number()
    while count > 0 and r.Left() > 0 do
        local flags, slot, id = r.Number(), r.Number(), r.Number()
        local suffix = 0
        if floor(flags / 128) % 2 == 1 then
            local packed = r.Number()
            suffix = packed % 2 == 1 and -floor(packed / 2) or floor(packed / 2)
        end
        if floor(flags / 64) % 2 == 1 then r.Number() end      -- an upgrade
        if floor(flags / 32) % 2 == 1 then r.Number() end      -- a reforge
        for _ = 1, floor(flags / 4) % 8 do r.Number() end      -- gems
        for _ = 1, flags % 4 do r.Number() end                 -- enchants, as spells: not wowsims' numbers
        if r.Left() < 0 then return nil, "cut" end
        local mine = WH_SLOTS[slot]
        if mine and id > 0 then
            items[mine] = { id = id, suffix = suffix, enchant = 0 }
            any = true
        end
        count = count - 1
    end
    if count > 0 then return nil, "cut" end
    if not any then return nil, "nogear" end
    return {
        class  = class,
        race   = WH_RACES[raceSlug:lower()],
        spec   = SpecOfTalents(class, points),
        items  = items,
        source = "wowhead",
    }
end

-- ============================================================
-- The link
-- ============================================================
-- What a paste is: "forever" with the encoded part, another wowsims version, or not a link.
local function Split(text)
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return nil, "empty" end
    local version = text:match("wowsims%.com/([%w_%-]+)") or text:match("wowsims%.github%.io/([%w_%-]+)")
    local hash = text:match("#(.*)$")
    if version and version:lower() ~= "forever" then return nil, "other", version end
    if not version then
        -- The encoded part alone: zlib's header is 0x78 0x9C, "eJ" once encoded.
        if text:match("^eJ[%w%-_+/=]+$") then return text end
        return nil, "notlink"
    end
    if not hash then return nil, "cut" end
    return hash
end

-- The list in a link, or nil and why: "empty" (nothing pasted), "notlink", "other" (another
-- version of wowsims, named third), "cut" (damaged or incomplete), "nogear"; for a Wowhead link
-- also "whother" (another game's planner, named third), "whformat", "class".
-- A list: { class, race, spec, name, items = { [slot] = { id, suffix, enchant } or false },
-- weights = { w, p } when the link has its own, source = "wowhead" for a Wowhead link: its spec
-- comes from its talents, or nil, and the player picks it }.
function Import.Decode(text)
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if text:match("wowhead%.com/.-gear%-planner") then return DecodeWowhead(text) end
    local hash, why, detail = Split(text)
    if not hash then return nil, why, detail end
    local bytes = Base64(hash:gsub("%s", ""))
    if not bytes or #bytes < 2 then return nil, "cut" end
    local LibDeflate = LibStub and LibStub("LibDeflate", true)
    if not LibDeflate then return nil, "cut" end
    local raw = LibDeflate:DecompressZlib(bytes)
    if not raw then return nil, "cut" end

    local player, weights
    local ok = Fields(raw, function(field, wire, v)
        if wire ~= 2 then return end
        if field == 3 then player = ReadPlayer(v) or false
        elseif field == 10 then weights = ReadUnitStats(v) end
    end)
    if not ok or not player then return nil, "cut" end

    local items, any = {}, false
    for slot = 1, Import.SLOTS do
        local spec = player.items[slot]
        if spec and spec.id and spec.id > 0 then
            items[slot] = spec
            any = true
        else
            items[slot] = false
        end
    end
    if not any then return nil, "nogear" end
    return {
        class   = player.class,
        race    = player.race,
        spec    = player.spec,
        name    = player.name,
        items   = items,
        weights = weights,
    }
end

-- What to tell the player, for each reason Decode gives.
Import.MESSAGES = {
    empty    = "Paste a link from wowsims.com/forever or Wowhead's gear planner.",
    notlink  = "This is not a wowsims or Wowhead gear planner link.",
    other    = "This link is from wowsims %s, not Forever.",
    whother  = "This Wowhead planner is %s's, not Forever's.",
    whformat = "This Wowhead link is in an older format. Open it on Wowhead, then copy the address again.",
    class    = "This link is for a class Forever does not have.",
    cut      = "This link is cut or damaged. Copy it again from the address bar.",
    nogear   = "This link holds no gear.",
}

function Import.Message(why, detail)
    local text = Import.MESSAGES[why] or Import.MESSAGES.cut
    if why == "other" or why == "whother" then return text:format(detail or "?") end
    return text
end

-- ============================================================
-- Writing for wowsims: its JSON import and its Batch tab
-- ============================================================
-- The Batch tab sims every mix of the items it is given against the gear the sim wears. On the page a
-- list was made on, that gear is the list itself: the character's own gear goes in first.

-- An ItemSpec as wowsims' JSON reads it (proto/common.proto: id 1, random_suffix 2, enchant 3),
-- fields at 0 left out. No item: "{}", an empty slot.
local function SpecJSON(spec)
    if not spec or (spec.id or 0) <= 0 then return "{}" end
    local out = { ('"id":%d'):format(spec.id) }
    if (spec.enchant or 0) ~= 0 then out[#out + 1] = ('"enchant":%d'):format(spec.enchant) end
    if (spec.suffix or 0) ~= 0 then out[#out + 1] = ('"random_suffix":%d'):format(spec.suffix) end
    return "{" .. table.concat(out, ",") .. "}"
end

-- An item link's id, enchant and random suffix ("item:id:enchant:gem1:gem2:gem3:gem4:suffix:..."), read as
-- WowSimsExporter reads them; or nil. Only the "item:" part is split: the colour code newer clients put
-- before it ("|cnIQ4:") would shift every field. Never a secret value: the caller checks first.
function Import.ItemSpecOfLink(link)
    if type(link) ~= "string" then return nil end
    local body = link:match("item:([%-%d:]*)")
    if not body then return nil end
    local fields, n = {}, 0
    for v in (body .. ":"):gmatch("([^:]*):") do
        n = n + 1
        fields[n] = tonumber(v)
    end
    local id = fields[1]
    if not id or id <= 0 then return nil end
    return { id = id, enchant = fields[2] or 0, suffix = fields[7] or 0 }
end

-- wowsims' Import > JSON text for the gear worn: `specs` = the 17 slots, a spec or false. A JSON import
-- holding only the equipment changes only the gear; talents, rotation and race stay as they are.
function Import.GearJSON(specs)
    local items = {}
    for slot = 1, Import.SLOTS do items[slot] = SpecJSON(specs[slot]) end
    return '{"player":{"equipment":{"items":[' .. table.concat(items, ",") .. ']}}}'
end

-- The Batch tab's Import From Bags text: the list's pieces the character does not wear, and how many;
-- nil and 0 when every piece is worn. `worn` = the item worn in each of the 17 slots. Worn copies count
-- by item, so rings or trinkets worn the other way round, or a ring the list has twice, come out right.
function Import.BatchJSON(list, worn)
    local left = {}
    for slot = 1, Import.SLOTS do
        local id = worn and worn[slot]
        if id then left[id] = (left[id] or 0) + 1 end
    end
    local items = {}
    for slot = 1, Import.SLOTS do
        local spec = list.items[slot]
        if spec and (spec.id or 0) > 0 then
            if (left[spec.id] or 0) > 0 then
                left[spec.id] = left[spec.id] - 1
            else
                items[#items + 1] = SpecJSON(spec)
            end
        end
    end
    if #items == 0 then return nil, 0 end
    return '{"items":[' .. table.concat(items, ",") .. ']}', #items
end
