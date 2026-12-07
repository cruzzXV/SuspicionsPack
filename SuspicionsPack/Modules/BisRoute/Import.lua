-- SuspicionsPack — BiS Route: reading a wowsims link (WoW: Forever only, see the .toc gate)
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
-- The oneof spec fields of Player (api.proto): the ones a link can carry.
local SPEC_FIELDS = {
    [12] = true, [13] = true, [53] = true, [14] = true, [17] = true, [20] = true, [21] = true,
    [22] = true, [23] = true, [24] = true, [55] = true, [29] = true, [30] = true, [31] = true,
    [32] = true, [35] = true, [37] = true, [38] = true,
}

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
-- version of wowsims, named third), "cut" (damaged or incomplete), "nogear".
-- A list: { class, race, spec, name, items = { [slot] = { id, suffix, enchant } or false },
-- weights = { w, p } when the link has its own }.
function Import.Decode(text)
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
    empty   = "Paste a link from wowsims.com/forever.",
    notlink = "This is not a wowsims link.",
    other   = "This link is from wowsims %s, not Forever.",
    cut     = "This link is cut or damaged. Copy it again from the address bar.",
    nogear  = "This link holds no gear.",
}

function Import.Message(why, detail)
    local text = Import.MESSAGES[why] or Import.MESSAGES.cut
    if why == "other" then return text:format(detail or "?") end
    return text
end
