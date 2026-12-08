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
    keywords = "bis best in slot wowsims wowhead gear planner sim list gear route dungeon boss drop loot vendor reals " ..
               "currency quest craft alternative upgrade tooltip alert roll",
    tip      = "Imports a best-in-slot list from wowsims.com/forever or Wowhead's gear planner and turns it into a route: which dungeon to run, in what order, and where each piece comes from.",
    build = function(parent)
        local page, db, c1 = GUI.ModulePage(parent, "bisRoute", "BisRoute",
            "BiS Route",
            "Paste a wowsims.com/forever or Wowhead gear planner link and get a route to your best-in-slot gear: the " ..
            "dungeons in order, the bosses, the quests, the vendors and what they cost.",
            nil, "Reminders")

        c1:Toggle{ key = "remind", label = "On entering a dungeon",
                   desc = "Lists the pieces this dungeon still has for you, and who drops them." }
        c1:Toggle{ key = "tooltip", label = "Tooltip line",
                   desc = "Says in an item's tooltip which step of the route it is, and where it comes from." }
        local alert = c1:Toggle{ key = "alert", label = "Alert when a piece drops",
                   desc = "A banner when a piece of your list is in the loot window or up for a roll." }
        page:Gate(alert, c1:Toggle{ key = "alertSound", label = "With a sound" })
        c1:Toggle{ key = "alternatives", label = "Good alternatives",
                   desc = "The same, calmer, for an item that beats what you wear while that slot's BiS is not yours yet." }
        local reals = c1:Toggle{ key = "reals", label = "Loot the real",
                   desc = "A banner when you kill a boss in Blackrock Depths or a dungeon after it, the first time today for that boss: each drops a real once a day. Not when your reals are at the cap." }
        page:Gate(reals, c1:Toggle{ key = "realsSound", label = "With a sound" })
        c1:ButtonRow{
            text  = "Open",
            width = 100,
            desc  = "Opens the route, where lists are imported. Also /spack bis.",
            onClick = function()
                if SP.BisRoute then SP.BisRoute.Toggle() end
            end,
        }

        local c2 = page:Card("Good to know")
        c2:Note("On wowsims.com/forever or Wowhead's gear planner, set up your gear, then copy the page's address: the whole list is in it. A Wowhead link does not say its spec: pick it when you import.")
        c2:Note("Each character keeps its own lists, one of them active.")
        c2:Note("The order is set when a list is imported or made active, and at login. It does not move while you play: pieces are only ticked off.")
        c2:Note("Pix Xizzix's prices in reals come with the pack. Any vendor you open is read again, for all your characters; one you never opened may show its pieces without a price.")
        c2:Note("Alternatives are ranked with the list's own stat weights from wowsims, else its spec's. Trinkets and items with an effect are left out: weights cannot rank them.")
        c2:Note("Item data from wowsims (MIT license).")

        page:Finish()
    end,
}
