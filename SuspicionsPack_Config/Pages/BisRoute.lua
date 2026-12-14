-- SuspicionsPack Options — BiS Route (WoW: Forever only)
--
-- Listed only where the module is: the .toc line carries the same
-- [AllowLoadGameType camelot][ExcludeLoadGameType standard, classic] gate.
--
-- The lists themselves are in the module's window (/spack bis); these are only
-- its reminders. The module reads them live, so the page's standard onChange
-- (BisRoute:Refresh) has nothing to redraw.

local ADDON, ns = ...
local GUI = ns.GUI
local SP  = SuspicionsPack

GUI.RegisterPage{
    id       = "bisroute",
    name     = "BiS Route",
    category = "items",
    dbKey    = "bisRoute",
    keywords = "bis best in slot wowsims wowhead gear planner sim batch list gear route dungeon boss tracker kill drop " ..
               "loot vendor reals currency quest craft alternative upgrade change piece tooltip alert roll",
    tip      = "Imports a best-in-slot list and shows where each piece comes from.",
    build = function(parent)
        local page, db, c1 = GUI.ModulePage(parent, "bisRoute", "BisRoute",
            "BiS Route",
            "Paste a wowsims.com/forever or Wowhead gear planner link and see where each piece of your best-in-slot gear comes from.",
            nil, "Reminders")

        c1:Toggle{ key = "remind", label = "Boss tracker in dungeons",
                   desc = "In a dungeon, the bosses that drop a piece you need, ticked as they die." }
        c1:Toggle{ key = "tooltip", label = "Tooltip line",
                   desc = "Whether an item is on your list, and where it comes from." }
        local alert = c1:Toggle{ key = "alert", label = "Alert when a piece drops",
                   desc = "A banner when a piece of your list drops, a small note when a boss you kill doesn't drop it." }
        page:Gate(alert, c1:Toggle{ key = "alertSound", label = "With a sound" })
        c1:Toggle{ key = "alternatives", label = "Good alternatives",
                   desc = "The same for an item that beats what you wear." }
        local reals = c1:Toggle{ key = "reals", label = "Loot the real",
                   desc = "A banner when a boss with today's real dies, unless you are at the cap." }
        page:Gate(reals, c1:Toggle{ key = "realsSound", label = "With a sound" })
        c1:ButtonRow{
            text  = "Open",
            width = 100,
            desc  = "Also /spack bis.",
            onClick = function()
                if SP.BisRoute then SP.BisRoute.Toggle() end
            end,
        }

        local c3 = page:Card("Marks")
        c3:Toggle{ key = "marksMerchant", label = "At a vendor",
                   desc = "Your list's pieces framed in gold, with what you are short." }
        c3:Toggle{ key = "marksQuests", label = "Quest rewards",
                   desc = "The reward on your list, else the best one for you. DialogueUI too." }
        c3:Toggle{ key = "marksSheet", label = "Character sheet",
                   desc = "Worn, still to get, or better in your bags." }

        local c2 = page:Card("Good to know")
        c2:Note("wowsims.com/forever: Export > Link. Wowhead gear planner: the page's address, then pick the spec.")
        c2:Note("To sim the list: from the list menu, copy your gear into wowsims' Import > JSON and the list into the Batch tab's Import From Bags. Then Equip a result, Export > Link, and Update from a link.")
        c2:Note("Item data from wowsims (MIT license). Drop chances from Icy Veins, reals per boss from Method.")

        page:Finish()
    end,
}
