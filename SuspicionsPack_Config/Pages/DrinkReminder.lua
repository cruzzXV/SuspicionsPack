-- SuspicionsPack Options — Drink reminder (WoW: Forever only)
--
-- Listed only where the module is: the .toc line carries the same
-- [AllowLoadGameType camelot][ExcludeLoadGameType standard, classic] gate.

local ADDON, ns = ...
local GUI = ns.GUI

-- The classes with mana, in the order the toggles are listed.
local CLASSES = {
    { token = "PRIEST",  label = "Priest"  },
    { token = "DRUID",   label = "Druid"   },
    { token = "SHAMAN",  label = "Shaman"  },
    { token = "PALADIN", label = "Paladin" },
    { token = "WARLOCK", label = "Warlock" },
    { token = "HUNTER",  label = "Hunter"  },
    { token = "MAGE",    label = "Mage"    },
}

GUI.RegisterPage{
    id       = "drinkreminder",
    name     = "Drink reminder",
    category = "items",
    dbKey    = "drinkReminder",
    keywords = "drink drinks water mana rest resting inn capital city vendor innkeeper buy restock reminder",
    tip      = "Shows BUY DRINKS in an inn or a city when you carry too few drinks of your level.",
    build = function(parent)
        local page, db, c1 = GUI.ModulePage(parent, "drinkReminder", "DrinkReminder",
            "Drink reminder",
            "Reminds you to buy drinks in a rest area: an inn or a city. Never shown during combat.")

        c1:Slider{
            key   = "threshold",
            label = "Remind below",
            desc  = "Counts drinks restoring at least as much as the vendor's water for your level.",
            min = 1, max = 100, step = 1,
        }
        c1:EditBox{
            key    = "warningText",
            label  = "Reminder text",
            maxLen = 64,
        }

        local defaults = page.defaults and page.defaults.classes
        local cClasses = page:Card("Classes", nil, defaults)
        for _, c in ipairs(CLASSES) do
            cClasses:Toggle{ db = db.classes, key = c.token, label = c.label }
        end

        local c2 = page:Card("Appearance")
        c2:FontDropdown{ key = "fontFace", label = "Font face" }
        c2:Pair(
            { kind = "slider",   key = "fontSize",    label = "Font size", min = 8, max = 60, step = 1 },
            { kind = "dropdown", key = "fontOutline", label = "Outline", options = GUI.OUTLINES })
        c2:ColorSource{
            label    = "Text colour",
            srcKey   = "colorSource",
            colorKey = "color",
        }

        local c3 = page:Card("Position")
        c3:AnchorRow{}
        c3:Pair(
            { kind = "slider", key = "x", label = "X offset", min = -2000, max = 2000, step = 1 },
            { kind = "slider", key = "y", label = "Y offset", min = -2000, max = 2000, step = 1 })

        page:Finish()
    end,
}
