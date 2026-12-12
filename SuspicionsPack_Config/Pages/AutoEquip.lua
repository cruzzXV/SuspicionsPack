-- SuspicionsPack Options — Auto equip (WoW: Forever only)
--
-- Listed only where the module is: the .toc line carries the same
-- [AllowLoadGameType camelot][ExcludeLoadGameType standard, classic] gate.

local ADDON, ns = ...
local GUI = ns.GUI

-- Inventory slots 13 and 14.
local SLOTS = {
    { key = 13, label = "Trinket 1" },
    { key = 14, label = "Trinket 2" },
}

GUI.RegisterPage{
    id       = "autoequip",
    name     = "Auto equip",
    category = "items",
    dbKey    = "autoEquip",
    keywords = "auto equip gear swap trinket argent dawn commission scourgestone scholomance stratholme",
    tip      = "Puts on the Argent Dawn Commission in Scholomance and Stratholme.",
    build = function(parent)
        local page, db, c1 = GUI.ModulePage(parent, "autoEquip", "AutoEquip",
            "Auto equip",
            "Puts on the Argent Dawn Commission as you enter Scholomance or Stratholme. " ..
            "Waits for the end of a fight.",
            nil, "Argent Dawn Commission")

        c1:Dropdown{ key = "slot", label = "Trinket slot", options = SLOTS }
        c1:Toggle{ key = "restore", label = "Put the old trinket back when you leave" }

        page:Finish()
    end,
}
