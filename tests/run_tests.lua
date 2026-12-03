-- Runs Knapsack against the mock client in tests/mock_wow.lua.
-- Usage, from the repository root:  lua5.1 tests/run_tests.lua

package.path = "tests/?.lua;" .. package.path
local Mock = require("mock_wow")

local ADDON_DIR = "Knapsack"
local ADDON = "Knapsack"
local passed, failed = 0, 0
local current

local function check(condition, message, ...)
	if condition then
		passed = passed + 1
	else
		failed = failed + 1
		print(("    FAIL [%s] " .. message):format(current, ...))
	end
	return condition
end

local function equal(actual, expected, what)
	return check(actual == expected, "%s: expected %s, got %s", what, tostring(expected), tostring(actual))
end

local function test(name, func)
	current = name
	local before = failed
	local ok, err = xpcall(func, debug.traceback)
	if not ok then
		failed = failed + 1
		print("    ERROR " .. tostring(err))
	end
	print(((ok and failed == before) and "ok     " or "FAILED ") .. name)
end

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local function Plain(text)
	return ((text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
end

local function StandardBags(state)
	state.containers[0] = {
		size = 16,
		name = "Backpack",
		items = {
			[1] = { id = 6948 }, -- Hearthstone: Miscellaneous
			[2] = { id = 2589, count = 20 }, -- Linen Cloth: Trade Goods
			[3] = { id = 858, count = 5 }, -- Lesser Healing Potion: Consumables
			[4] = { id = 5635, count = 3 }, -- Sharp Claw: junk, 105c
			[5] = { id = 4865, count = 10 }, -- Ruined Pelt: junk, 50c
			[6] = { id = 3300 }, -- Rabbit's Foot: junk, 20c
			[7] = { id = 2210 }, -- Battered Buckler: grey armor, junk, 3c
			[8] = { id = 12345 }, -- green sword: Equipment
			[9] = { id = 11000, quest = true, questID = 123, questActive = false }, -- starts a quest
		},
	}
	state.containers[1] = { size = 16, name = "Linen Bag", items = { [1] = { id = 4540, count = 4 } } }
	state.containers[2] = { size = 20, family = 1, name = "Light Quiver", items = { [1] = { id = 2512, count = 200 } } }
end

local function Start(setup, options)
	local env, state = Mock.New(options)
	StandardBags(state)
	if setup then
		setup(env, state)
	end
	env.KnapsackDB = state.saved
	local ns = Mock.LoadAddon(env, state, ADDON_DIR, ADDON)
	Mock.Fire(state, "ADDON_LOADED", ADDON)
	Mock.Fire(state, "PLAYER_LOGIN")
	Mock.Fire(state, "PLAYER_ENTERING_WORLD", true, false)
	Mock.Advance(state, 1)
	return { env = env, state = state, ns = ns }
end

local function NoErrors(client)
	for _, err in ipairs(client.state.errors) do
		print("    Lua error: " .. err)
	end
	for _, violation in ipairs(client.state.violations) do
		print("    Taint rule broken: " .. violation)
	end
	check(#client.state.errors == 0, "%d Lua error(s)", #client.state.errors)
	check(#client.state.violations == 0, "%d taint rule(s) broken", #client.state.violations)
	client.state.errors = {}
end

local function OpenBags(client)
	client.state.time = client.state.time + 1
	client.env.ToggleAllBags()
	Mock.Advance(client.state, 0.2)
	return client.ns.bags
end

-- Section titles of a window, in order, without counts and money.
local function Titles(window)
	local titles = {}
	for i, title in ipairs(window.titles) do
		titles[i] = title.section.title
	end
	return table.concat(titles, ", ")
end

local function Section(window, key)
	for _, title in ipairs(window.titles) do
		if title.section.key == key then
			return title.section, title
		end
	end
end

-- The names of a section's items, "-" for the place of one that has gone.
local function Names(records)
	local names = {}
	for i, rec in ipairs(records) do
		names[i] = rec.gap and "-" or rec.info.name
	end
	return table.concat(names, ", ")
end

-- How many items a section shows, not counting places left by items gone.
local function Shown(section)
	local count = 0
	for _, rec in ipairs(section and section.records or {}) do
		if not rec.gap then
			count = count + 1
		end
	end
	return count
end

local function TileFor(window, itemID)
	for _, tile in ipairs(window.tiles) do
		if tile.record and tile.record.itemID == itemID then
			return tile
		end
	end
end

local function Other(saved)
	saved.characters = saved.characters or {}
	saved.characters["Aria-Doomhowl"] = {
		name = "Aria",
		realm = "Doomhowl",
		class = "MAGE",
		level = 42,
		money = 50000,
		guild = "Knights-Doomhowl",
		bagsTime = 1790000000 - 7200,
		bags = {
			[0] = {
				size = 16,
				family = 0,
				items = {
					[1] = { link = Mock.Link(2589), count = 7, quality = 1 },
					[2] = { link = Mock.Link(5635), count = 1, quality = 0 },
				},
			},
		},
		bankTime = 1790000000 - 86400 * 3,
		bank = {
			[6] = {
				size = 98,
				family = 0,
				name = "Tab 1",
				items = { [5] = { link = Mock.Link(2589), count = 40, quality = 1 } },
			},
		},
	}
	return saved
end

--------------------------------------------------------------------------------
-- Loading and taking over
--------------------------------------------------------------------------------

test("loads cleanly and takes over the bags and bank", function()
	local client = Start()
	NoErrors(client)
	local env, ns = client.env, client.ns
	check(ns.bags and ns.bank and ns.guild, "three windows")
	check(ns.Takeover.bags, "bags taken over")
	check(ns.Takeover.bank, "bank taken over")
	check(env.ContainerFrame1:GetParent() ~= env.UIParent, "Blizzard's bags moved out of sight")
	check(env.BankFrame:GetParent() ~= env.UIParent, "Blizzard's bank moved out of sight")
	check(env.BankFrame:IsShown(), "but never hidden")
	check((client.state.secureButtons or 0) >= 34, "item buttons prepared for every bag slot")
end)

test("Forever is told by its interface number, whatever its project ID", function()
	-- An October 2026 Forever update made WOW_PROJECT_ID differ from
	-- WOW_PROJECT_MAINLINE, and Knapsack took Forever for a Classic client:
	-- the Classic bank's button template does not exist there.
	local client = Start(function(_, state)
		state.containers[6] = { size = 98, name = "Tab One", items = { [1] = { id = 4306, count = 20 } } }
	end, { projectID = 2 })
	local state, ns = client.state, client.ns
	check(ns.C.isForever and not ns.C.isClassic, "Forever, the Retail engine")
	equal(ns.C.KEYRING, nil, "no keyring")
	equal(ns.C.BANK_CONTAINER, nil, "no Classic bank container")
	equal(ns.C.BANK_BAGS[1], 6, "the bank is its tabs")
	state.atBank = true
	state.interaction[8] = true
	Mock.Fire(state, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 8)
	Mock.Advance(state, 2)
	local button = ns.Tiles.Secure.Attached(TileFor(ns.bank, 4306))
	check(button and button.__template == "ContainerFrameItemButtonTemplate" and button:GetParent():GetID() == 6,
		"a bank tab's button")
	NoErrors(client)
	-- And Anniversary is still Classic.
	local anniversary = Start(nil, { classic = true })
	check(anniversary.ns.C.isClassic and not anniversary.ns.C.isForever, "Anniversary: Classic")
	NoErrors(anniversary)
end)

test("ToggleAllBags opens and closes the bags", function()
	local client = Start()
	local bags = OpenBags(client)
	check(bags:IsShown(), "open")
	equal(client.state.blizzard.ToggleAllBags, nil, "Blizzard's own toggle not used")
	OpenBags(client)
	check(not bags:IsShown(), "closed")
	NoErrors(client)
end)

test("one key press through two hooks toggles once", function()
	local client = Start()
	client.env.ToggleAllBags()
	client.env.ToggleBackpack()
	check(client.ns.bags:IsShown(), "still open")
end)

test("a vendor opens and closes the bags, but not bags the player opened", function()
	local client = Start()
	local env, bags = client.env, client.ns.bags
	env.OpenAllBags(env.MerchantFrame)
	check(bags:IsShown(), "opened by the vendor")
	env.CloseAllBags(env.MerchantFrame)
	check(not bags:IsShown(), "closed with the vendor")
	OpenBags(client)
	env.OpenAllBags(env.MerchantFrame)
	env.CloseAllBags(env.MerchantFrame)
	check(bags:IsShown(), "the player's own bags stay open")
	NoErrors(client)
end)

test("another bag addon: Knapsack only records", function()
	local client = Start(function(_, state)
		state.loadedAddons.EllesmereUIBags = true
	end)
	local env, ns = client.env, client.ns
	check(not ns.Takeover.bags, "not taken over")
	equal(ns.Takeover.other, "EllesmereUI Bags", "names the other addon")
	env.ToggleAllBags()
	equal(client.state.blizzard.ToggleAllBags, 1, "the game's own toggle still runs")
	check(not ns.bags:IsShown(), "Knapsack stays closed")
	check(client.state.chat[1] and client.state.chat[1]:find("EllesmereUI Bags", 1, true), "says why in chat")
	env.SlashCmdList.KNAPSACK("")
	check(ns.bags:IsShown(), "/knapsack opens it")
	Mock.Fire(client.state, "BAG_UPDATE", 0)
	Mock.Advance(client.state, 1)
	check(env.KnapsackDB.characters["Vedek-Doomhowl"].bags[0], "bags still recorded")
	NoErrors(client)
end)

test("the other bag addon named Satchel is another bag addon", function()
	local client = Start(function(_, state)
		state.loadedAddons.Satchel = true
	end)
	check(not client.ns.Takeover.bags, "not taken over")
	equal(client.ns.Takeover.other, "Satchel", "names it")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Categories and sorting
--------------------------------------------------------------------------------

test("items go into categories, junk last, free space at the end", function()
	local client = Start()
	local bags = OpenBags(client)
	equal(Titles(bags), "Equipment, Consumables, Trade Goods, Quest Items, Ammo, Miscellaneous, Junk, Free", "sections")
	equal(Names(Section(bags, "equipment").records), "Green Sword of the Monkey", "grey armor is junk, not equipment")
	equal(Names(Section(bags, "consumables").records), "Lesser Healing Potion, Tough Hunk of Bread", "consumables")
	equal(Names(Section(bags, "quest").records), "Shadowforge Key", "quest item")
	NoErrors(client)
end)

test("spell reagents have their own category", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 17029, count = 12 }
	end)
	local bags = OpenBags(client)
	equal(Names(Section(bags, "reagents").records), "Sacred Candle", "reagents")
	check(not Names(Section(bags, "tradegoods").records):find("Candle", 1, true), "not with the cloth")
	NoErrors(client)
end)

test("junk is sorted by vendor value, cheapest first", function()
	local client = Start()
	local bags = OpenBags(client)
	local junk, title = Section(bags, "junk")
	equal(Names(junk.records), "Battered Buckler, Rabbit's Foot, Ruined Pelt, Sharp Claw", "order (3c, 20c, 50c, 105c)")
	equal(junk.money, 178, "total value")
	check(title.text:GetText():find("0g 1s 78c", 1, true), "total in the title: " .. tostring(title.text:GetText()))
	local tile = TileFor(bags, 4865)
	equal(Plain(tile.value:GetText()), "50c", "value of the whole stack on the item")
	equal(Plain(TileFor(bags, 5635).value:GetText()), "1s", "only the largest coin")
	equal(TileFor(bags, 858).value:GetText(), "", "no value on other items")
	NoErrors(client)
end)

test("junk whose price is not loaded yet goes last until it arrives", function()
	local client = Start(function(_, state)
		state.unloaded[9999] = true
		state.containers[0].items[10] = { id = 9999 }
	end)
	local state = client.state
	local bags = OpenBags(client)
	-- The quality comes from the bag, so it is junk already.
	equal(Names(Section(bags, "junk").records), "Battered Buckler, Rabbit's Foot, Ruined Pelt, Sharp Claw, Mystery Trinket", "unknown price last")
	check(state.requested[9999], "the item was asked for")
	state.unloaded[9999] = nil
	Mock.Fire(state, "GET_ITEM_INFO_RECEIVED", 9999, true)
	Mock.Advance(state, 0.2)
	-- Items stay put while the bags are open (keeping places)...
	equal(Names(Section(bags, "junk").records), "Battered Buckler, Rabbit's Foot, Ruined Pelt, Sharp Claw, Mystery Trinket", "in place while open")
	-- ...and are sorted again when they next open.
	OpenBags(client)
	OpenBags(client)
	equal(Names(Section(bags, "junk").records), "Battered Buckler, Mystery Trinket, Rabbit's Foot, Ruined Pelt, Sharp Claw", "sorted by its price (7c)")
	NoErrors(client)
end)

test("junk sorted like the rest when the option is off", function()
	local client = Start(function(_, state)
		state.saved = { settings = { junkByValue = false, sortMode = "name" } }
	end)
	local bags = OpenBags(client)
	equal(Names(Section(bags, "junk").records), "Battered Buckler, Rabbit's Foot, Ruined Pelt, Sharp Claw", "by name")
	client.ns.DB.Set("junkValueText", false)
	client.ns.Send("settings")
	Mock.Advance(client.state, 0.2)
	equal(TileFor(bags, 4865).value:GetText(), "", "no value text")
end)

test("hiding Junk sends grey items back to their type", function()
	local client = Start()
	local ns = client.ns
	ns.Categories.SetHidden("junk", true)
	local bags = OpenBags(client)
	check(not Section(bags, "junk"), "no junk section")
	equal(Names(Section(bags, "equipment").records), "Green Sword of the Monkey, Battered Buckler", "grey armor is equipment again")
	check(Names(Section(bags, "misc").records):find("Sharp Claw", 1, true), "grey misc in Miscellaneous")
	NoErrors(client)
end)

test("custom categories take items by their rules", function()
	local client = Start()
	local Categories = client.ns.Categories
	local green = Categories.AddCustom("Greens", { quality = 2 })
	local cloth = Categories.AddCustom("Cloth", { text = "CLOTH" })
	local empty = Categories.AddCustom("Keepers", {})
	local bags = OpenBags(client)
	equal(Names(Section(bags, green).records), "Green Sword of the Monkey", "quality rule")
	equal(Names(Section(bags, cloth).records), "Linen Cloth", "name rule, not case sensitive")
	check(not Section(bags, empty), "a category without rules is empty")
	check(not Section(bags, "equipment"), "equipment is left empty")
	local list = Categories.List()
	equal(list[#list - 1].key, "misc", "new categories go before Miscellaneous")
	Categories.DeleteCustom(green)
	Mock.Advance(client.state, 0.2)
	check(Section(bags, "equipment"), "deleting gives the item back")
	NoErrors(client)
end)

test("dropping an item on a title keeps it there; middle-click undoes it", function()
	local client = Start()
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	local _, title = Section(bags, "consumables")
	state.cursor = 6948 -- Hearthstone on the cursor
	Mock.CallScript(title, "OnReceiveDrag")
	equal(state.cursor, nil, "cursor cleared")
	Mock.Advance(state, 0.2)
	equal(Names(Section(bags, "consumables").records), "Lesser Healing Potion, Tough Hunk of Bread, Hearthstone", "moved")
	equal(ns.Categories.Assigned(6948), "consumables", "remembered")

	local tile = TileFor(bags, 6948)
	local button = ns.Tiles.Secure.Attached(tile)
	Mock.CallScript(button, "OnMouseUp", "MiddleButton")
	Mock.Advance(state, 0.2)
	equal(ns.Categories.Assigned(6948), nil, "forgotten")
	check(Names(Section(bags, "misc").records):find("Hearthstone", 1, true), "back in Miscellaneous")
	NoErrors(client)
end)

test("category title menu", function()
	local client = Start()
	local bags = OpenBags(client)
	local _, title = Section(bags, "junk")
	Mock.Click(title, "RightButton")
	local menu = client.state.menus[#client.state.menus]
	check(menu and menu:Find("Hide this category"), "menu with hide")
	menu:Find("Move up").callback()
	Mock.Advance(client.state, 0.2)
	equal(Titles(bags), "Equipment, Consumables, Trade Goods, Quest Items, Ammo, Junk, Miscellaneous, Free", "moved up")
	-- Its settings open on that category: an item dropped in its box goes in it.
	menu:Find("Category settings...").callback()
	client.state.cursor = 6948
	Mock.CallScript(client.env.KnapsackOptionsFrame.pages[2].items.add, "OnReceiveDrag")
	equal(client.ns.Categories.Assigned(6948), "junk", "the settings show Junk")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Blizzard's item buttons
--------------------------------------------------------------------------------

test("every live item has Blizzard's button for its bag slot", function()
	local client = Start()
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	local attached = 0
	for _, tile in ipairs(bags.tiles) do
		local button = ns.Tiles.Secure.Attached(tile)
		if button then
			attached = attached + 1
			check(not tile:IsMouseEnabled(), "the tile leaves the mouse to the button")
			if tile.record then
				equal(button:GetParent():GetID(), tile.record.bag, "bag from the parent")
				equal(button:GetID(), tile.record.slot, "slot")
			end
		end
	end
	equal(attached, #bags.tiles, "all tiles")
	local tile = TileFor(bags, 6948)
	Mock.Click(ns.Tiles.Secure.Attached(tile), "RightButton")
	local used = state.used[1]
	check(used and used.bag == 0 and used.slot == 1, "clicking runs Blizzard's code for that slot")
	NoErrors(client)
end)

-- In-game report (2026-11-28): selling items one after another at a vendor,
-- or moving them to and from the bank, a click within a second or so of the
-- last one did nothing. Each change in the bags draws the window again, a few
-- times in that second, and every redraw hid Blizzard's buttons over the
-- items and showed them again, which loses a click under way.
test("a click under way survives the bags being drawn again", function()
	local client = Start()
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	local button = ns.Tiles.Secure.Attached(TileFor(bags, 858)) -- the potions
	Mock.Press(state, button, "RightButton")
	-- The claws, sold the moment before, leave the bags.
	state.containers[0].items[4] = nil
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
	Mock.Release(state)
	local used = state.used[#state.used]
	check(used and used.bag == 0 and used.slot == 3, "the potions are clicked")
	check(ns.Tiles.Secure.Attached(TileFor(bags, 858)) == button, "under the same button")
	NoErrors(client)
end)

test("drawn again, every tile has its own button and no other", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	local function CheckButtons(when)
		local attached = 0
		for _, tile in ipairs(bags.tiles) do
			local button = ns.Tiles.Secure.Attached(tile)
			local where = tile.record or tile.free
			if button then
				attached = attached + 1
				check(where, "no button over a gap: " .. when)
				if where then
					equal(button:GetParent():GetID() .. "/" .. button:GetID(), where.bag .. "/" .. where.slot, "the slot of what the tile shows: " .. when)
				end
			end
		end
		local shown = 0
		for bag = 0, 4 do
			for slot = 1, 36 do
				local button = ns.Tiles.Secure.Get(bag, slot)
				if button and button:IsShown() then
					shown = shown + 1
				end
			end
		end
		equal(shown, attached, "no button left over a tile it no longer belongs to: " .. when)
	end
	-- The bread eaten: its place is a gap.
	state.containers[1].items[1] = nil
	Mock.Fire(state, "BAG_UPDATE", 1)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
	CheckButtons("a gap")
	-- Sorted another way: every tile shows another item.
	ns.DB.Set("sortMode", "name")
	ns.Send("settings")
	Mock.Advance(state, 0.2)
	CheckButtons("sorted by name")
	-- Another character's bags: fewer tiles, none with a button.
	bags:SetOwner("Aria-Doomhowl")
	Mock.Advance(state, 0.2)
	CheckButtons("another character's bags")
	NoErrors(client)
end)

test("in combat, a tile whose slot has no button yet keeps no other", function()
	local client = Start()
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	local tile = TileFor(bags, 6948)
	local button = ns.Tiles.Secure.Attached(tile)
	check(button, "the Hearthstone's button")
	state.combat = true
	ns.Tiles.Secure.Attach(tile, 3, 1) -- a slot of a bag never seen, so no button
	equal(ns.Tiles.Secure.Attached(tile), nil, "no button over the tile")
	check(not button:IsShown(), "the Hearthstone's is put away")
	check(tile:IsMouseEnabled(), "the tile shows the tooltip itself")
	NoErrors(client)
end)

test("a tooltip over a tile follows what the tile shows when it is drawn again", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local state, ns, env = client.state, client.ns, client.env
	local bags = OpenBags(client)
	-- The free space: its count goes up as an item leaves.
	local free
	for _, tile in ipairs(bags.tiles) do
		if tile.free and tile.free.family == 0 then
			free = tile
		end
	end
	Mock.Enter(state, ns.Tiles.Secure.Attached(free))
	check(Plain(env.GameTooltip:Text()):find("22 free slots", 1, true), "22 free")
	state.containers[0].items[4] = nil
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
	check(Plain(env.GameTooltip:Text()):find("23 free slots", 1, true), "23 free: " .. Plain(env.GameTooltip:Text()))
	-- Another character's bags: the first tile shows another item once her
	-- cloth is gone.
	bags:SetOwner("Aria-Doomhowl")
	Mock.Advance(state, 0.2)
	local first = bags.tiles[1]
	equal(first.record.itemID, 2589, "her cloth first")
	Mock.Enter(state, first)
	equal(env.GameTooltip.item, 2589, "its tooltip")
	env.KnapsackDB.characters["Aria-Doomhowl"].bags[0].items[1] = nil
	ns.Send("bags", "Aria-Doomhowl")
	Mock.Advance(state, 0.2)
	equal(first.record and first.record.itemID, 5635, "the claw there now")
	equal(env.GameTooltip.item, 5635, "and in the tooltip")
	NoErrors(client)
end)

test("the free space tile holds the first free slot's button", function()
	local client = Start()
	local bags = OpenBags(client)
	local free = Section(bags, "free").free
	equal(#free, 2, "normal bags and the quiver")
	equal(free[1].count, 22, "free normal slots")
	equal(free[1].bag .. "/" .. free[1].slot, "0/10", "first free slot")
	equal(free[2].count, 19, "free quiver slots")
	local found
	for _, tile in ipairs(bags.tiles) do
		if tile.free == free[1] then
			found = client.ns.Tiles.Secure.Attached(tile)
		end
	end
	check(found and found:GetID() == 10 and found:GetParent():GetID() == 0, "drop target for items")
	equal(bags.footer:GetText(), "10/32 slots", "footer counts normal bags")
end)

test("no buttons are made in combat; they come after it", function()
	local client = Start(function(_, state)
		state.combat = true
	end)
	local state, ns = client.state, client.ns
	equal(state.secureButtons or 0, 0, "none made at login in combat")
	local bags = OpenBags(client)
	check(#bags.tiles > 0, "items still shown")
	local tile = TileFor(bags, 6948)
	check(not ns.Tiles.Secure.Attached(tile), "no button yet")
	check(tile:IsMouseEnabled(), "the tile shows the tooltip itself")
	Mock.Enter(state, tile)
	equal(client.env.GameTooltip.item, 6948, "tooltip")
	state.combat = false
	Mock.Fire(state, "PLAYER_REGEN_ENABLED")
	check(ns.Tiles.Secure.Attached(TileFor(bags, 6948)), "button after combat")
	NoErrors(client)
end)

test("new items glow until the mouse passes over them", function()
	local client = Start(function(_, state)
		state.containers[0].items[2].new = true
	end)
	local bags = OpenBags(client)
	local tile = TileFor(bags, 2589)
	check(tile.glow:IsShown(), "glows")
	check(not TileFor(bags, 858).glow:IsShown(), "old items do not")
	Mock.Enter(client.state, client.ns.Tiles.Secure.Attached(tile))
	check(not tile.glow:IsShown(), "stops on hover")
	check(tile.hover:IsShown(), "hover highlight")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Snapshots, other characters
--------------------------------------------------------------------------------

test("the bags are recorded for other characters to see", function()
	local client = Start()
	local state, env = client.state, client.env
	state.containers[1].items[2] = { id = 4306, count = 3 }
	Mock.Fire(state, "BAG_UPDATE", 1)
	Mock.Advance(state, 0.5)
	local char = env.KnapsackDB.characters["Vedek-Doomhowl"]
	equal(char.class, "PRIEST", "class")
	equal(char.money, 123456, "money")
	local item = char.bags[1].items[2]
	check(item and item.link:find("Silk Cloth", 1, true) and item.count == 3, "new item recorded")
	check(char.bags[0].items[1].locked == nil, "live-only fields are not saved")
	NoErrors(client)
end)

test("another character's bags, from the snapshot", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local ns = client.ns
	local bags = OpenBags(client)
	bags:SetOwner("Aria-Doomhowl")
	equal(Titles(bags), "Trade Goods, Junk, Free", "her sections")
	local tile = TileFor(bags, 2589)
	check(not ns.Tiles.Secure.Attached(tile), "no item buttons for other characters")
	check(tile:IsMouseEnabled(), "the tile handles the mouse")
	Mock.Enter(client.state, tile)
	equal(client.env.GameTooltip.item, 2589, "tooltip from the link")
	client.state.modified = true
	Mock.Click(tile, "LeftButton")
	check(client.state.linked and client.state.linked:find("Linen Cloth", 1, true), "shift-click links it")
	check(bags.footer:GetText():find("2 hours ago", 1, true), "when it was recorded: " .. bags.footer:GetText())
	equal(bags.money:GetText(), "5g 0s 0c", "her money")
	-- Choices list everyone.
	local choices = bags:OwnerChoices()
	equal(#choices, 2, "two characters")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- The bank
--------------------------------------------------------------------------------

local function Bank(state)
	state.containers[6] = { size = 98, name = "Tab One", items = { [1] = { id = 4306, count = 20 }, [2] = { id = 7070, count = 5 } } }
	state.containers[7] = { size = 98, name = "Tab Two", items = { [3] = { id = 5635, count = 2 } } }
end

local function VisitBank(client)
	local state = client.state
	state.atBank = true
	state.interaction[8] = true
	Mock.Fire(state, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 8)
	Mock.Advance(state, 2)
end

local function LeaveBank(client)
	local state = client.state
	state.atBank = false
	state.interaction[8] = nil
	Mock.Fire(state, "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 8)
	Mock.Advance(state, 0.5)
end

test("the bank is recorded at the bank and shown live there", function()
	local client = Start(function(_, state)
		Bank(state)
	end)
	local state, env, ns = client.state, client.env, client.ns
	VisitBank(client)
	local char = env.KnapsackDB.characters["Vedek-Doomhowl"]
	check(char.bank and char.bank[6] and char.bank[7], "both tabs recorded")
	equal(char.bank[6].name, "Tab One", "tab name")
	check(ns.bank:IsShown(), "bank window opened")
	check(ns.bags:IsShown(), "bags opened with it")
	local tile = TileFor(ns.bank, 4306)
	local button = tile and ns.Tiles.Secure.Attached(tile)
	check(button and button:GetParent():GetID() == 6 and button:GetID() == 1, "Blizzard's button for the bank slot")
	equal(Titles(ns.bank), "Trade Goods, Junk, Free", "bank by category")
	equal(ns.bank.footer:GetText(), "3/196 slots", "slots")
	LeaveBank(client)
	check(not ns.bank:IsShown(), "closes when leaving")
	check(not ns.bags:IsShown(), "bags close too")
	NoErrors(client)
end)

test("bank buttons only for slots in use, plus a drop target", function()
	local client = Start(function(_, state)
		Bank(state)
	end)
	local state, ns = client.state, client.ns
	local before = state.secureButtons
	VisitBank(client)
	equal(state.secureButtons - before, 4, "three items and the free space, not 196 slots")
	local free = Section(ns.bank, "free").free[1]
	equal(free.count, 193, "free bank slots")
	equal(free.bag .. "/" .. free.slot, "6/3", "first free bank slot")
	local target
	for _, tile in ipairs(ns.bank.tiles) do
		if tile.free then
			target = ns.Tiles.Secure.Attached(tile)
		end
	end
	check(target and target:GetParent():GetID() == 6 and target:GetID() == 3, "items dropped there go into the bank")
	NoErrors(client)
end)

test("closing Knapsack's bank window ends the visit", function()
	local client = Start(function(_, state)
		Bank(state)
	end)
	VisitBank(client)
	client.ns.bank:Hide()
	equal(client.state.closedBank, 1, "C_Bank.CloseBankFrame")
	LeaveBank(client)
	equal(client.state.closedBank, 1, "only once")
	NoErrors(client)
end)

test("the bank from anywhere, and never recorded away from it", function()
	local client = Start(function(_, state)
		Bank(state)
	end)
	local state, env, ns = client.state, client.env, client.ns
	VisitBank(client)
	LeaveBank(client)
	state.containers[6].items[1] = nil -- the client forgets once away
	Mock.Fire(state, "BAG_UPDATE", 6)
	Mock.Advance(state, 1)
	check(env.KnapsackDB.characters["Vedek-Doomhowl"].bank[6].items[1], "snapshot kept")
	state.time = state.time + 3600
	ns.ToggleBank()
	check(ns.bank:IsShown(), "opens away from the bank")
	local tile = TileFor(ns.bank, 4306)
	check(tile and not ns.Tiles.Secure.Attached(tile), "from the snapshot, without item buttons")
	check(ns.bank.footer:GetText():find("updated", 1, true), "says when")
	NoErrors(client)
end)

test("another character's bank from the bags window", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local bags = OpenBags(client)
	bags:SetOwner("Aria-Doomhowl")
	Mock.Click(bags.buttons[1])
	local bank = client.ns.bank
	check(bank:IsShown(), "bank window")
	equal(bank.ownerKey, "Aria-Doomhowl", "hers")
	equal(Titles(bank), "Trade Goods, Free", "her bank")
	check(bank.footer:GetText():find("3 days ago", 1, true), "age: " .. bank.footer:GetText())
	NoErrors(client)
end)

test("without the bank takeover the game's bank window is used", function()
	local client = Start(function(_, state)
		Bank(state)
		state.saved = { settings = { replaceBank = false } }
	end)
	local env, ns = client.env, client.ns
	check(not ns.Takeover.bank, "not taken over")
	equal(env.BankFrame:GetParent(), env.UIParent, "Blizzard's bank left alone")
	VisitBank(client)
	check(not ns.bank:IsShown(), "Knapsack's bank stays closed")
	check(env.KnapsackDB.characters["Vedek-Doomhowl"].bank[6], "but it is recorded")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- The guild vault
--------------------------------------------------------------------------------

local function Guild(state)
	state.guild = {
		name = "Knights",
		money = 9876543,
		tabs = {
			{ name = "Mats", items = { [1] = { id = 2589, count = 200 }, [14] = { id = 4306, count = 20 } } },
			{ name = "Officers", viewable = false, items = { [1] = { id = 12345 } } },
			{ name = "Potions", items = { [2] = { id = 858, count = 20 } } },
		},
	}
end

local function OpenVault(client)
	local state = client.state
	state.interaction[10] = true
	Mock.Fire(state, "PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 10)
end

-- The server answers the last request.
local function Serve(client)
	local state = client.state
	local tab = state.guildQueries[#state.guildQueries]
	state.guildLoaded[tab] = true
	Mock.Fire(state, "GUILDBANKBAGSLOTS_CHANGED")
	Mock.Advance(state, 0.5)
	return tab
end

test("every tab of the guild vault it can see is recorded", function()
	local client = Start(function(_, state)
		Guild(state)
	end)
	local state, env, ns = client.state, client.env, client.ns
	OpenVault(client)
	equal(state.guildQueries[1], 1, "asks for the first tab")
	equal(Serve(client), 1, "first answer")
	equal(state.guildQueries[2], 3, "then the next viewable tab, skipping Officers")
	Serve(client)
	Mock.Advance(state, 3)
	local guild = env.KnapsackDB.guilds["Knights-Doomhowl"]
	check(guild, "recorded")
	equal(guild.money, 9876543, "money")
	equal(guild.tabs[1].items[14].count, 20, "tab 1")
	equal(guild.tabs[3].items[2].count, 20, "tab 3")
	check(not guild.tabs[2].items, "not the tab it cannot see")
	equal(env.KnapsackDB.characters["Vedek-Doomhowl"].guild, "Knights-Doomhowl", "the character's guild")

	ns.ToggleGuild()
	local window = ns.guild
	check(window:IsShown(), "vault window")
	equal(Titles(window), "Mats, Potions", "one section per tab")
	equal(window.money:GetText(), "987g 65s 43c", "guild money")
	NoErrors(client)
end)

test("an empty read right after asking keeps the old tab", function()
	local client = Start(function(_, state)
		Guild(state)
		state.saved = {
			guilds = {
				["Knights-Doomhowl"] = {
					name = "Knights",
					tabs = { { name = "Mats", viewable = true, items = { [1] = { link = Mock.Link(2589), count = 100 } } } },
				},
			},
		}
	end)
	local state, env = client.state, client.env
	OpenVault(client)
	-- An answer arrives, but it was for something else: tab 1 is not loaded.
	Mock.Fire(state, "GUILDBANKBAGSLOTS_CHANGED")
	Mock.Advance(state, 0.5)
	local tab = env.KnapsackDB.guilds["Knights-Doomhowl"].tabs[1]
	equal(tab.items[1] and tab.items[1].count, 100, "old snapshot kept")
	NoErrors(client)
end)

test("the Vault button follows the character's guild", function()
	local client = Start(function(_, state)
		state.saved = Other({})
		state.saved.guilds = { ["Knights-Doomhowl"] = { name = "Knights", time = 1790000000, tabs = {} } }
	end)
	local bags = OpenBags(client)
	local vault = client.ns.bags.vaultButton
	check(not vault:IsEnabled(), "Vedek has no guild")
	bags:SetOwner("Aria-Doomhowl")
	check(vault:IsEnabled(), "Aria does")
	Mock.Click(vault)
	check(client.ns.guild:IsShown(), "opens her vault")
	check(client.ns.guild.message:IsShown(), "which is empty")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Tooltips, search, layout
--------------------------------------------------------------------------------

test("tooltips list every character's and vault's count", function()
	local client = Start(function(_, state)
		state.saved = Other({})
		state.saved.guilds = {
			["Knights-Doomhowl"] = {
				name = "Knights",
				tabs = { { items = { [1] = { link = Mock.Link(2589), count = 200 } } } },
			},
		}
	end)
	local tip = client.env.GameTooltip
	tip:SetOwner(client.env.UIParent)
	tip:SetHyperlink(Mock.Link(2589))
	local text = Plain(tip:Text())
	check(text:find("Vedek | 20 (bags 20)", 1, true), "mine\n" .. text)
	check(text:find("Aria | 47 (bags 7, bank 40)", 1, true), "hers\n" .. text)
	check(text:find("Knights | 200 (guild vault)", 1, true), "vault\n" .. text)
	check(text:find("Total | 267", 1, true), "total\n" .. text)
	client.ns.DB.Set("tooltipCounts", false)
	tip:SetHyperlink(Mock.Link(2589))
	equal(#tip.lines, 1, "can be turned off")
	NoErrors(client)
end)

test("search dims what does not match", function()
	local client = Start()
	local bags = OpenBags(client)
	bags.searchBox:SetText("cloth")
	equal(TileFor(bags, 2589):GetAlpha(), 1, "Linen Cloth matches")
	check(TileFor(bags, 858):GetAlpha() < 1, "potion dimmed")
	bags.searchBox:SetText("")
	equal(TileFor(bags, 858):GetAlpha(), 1, "cleared")
end)

test("small categories sit side by side", function()
	local client = Start()
	local bags = OpenBags(client)
	local _, equipment = Section(bags, "equipment")
	local _, consumables = Section(bags, "consumables")
	local _, ey = select(2, equipment:GetPoint())
	local x1, y1 = select(4, equipment:GetPoint())
	local x2, y2 = select(4, consumables:GetPoint())
	equal(y1, y2, "same row")
	check(x2 > x1, "consumables to the right")
	client.ns.DB.Set("compact", false)
	client.ns.Send("settings")
	Mock.Advance(client.state, 0.2)
	local _, consumables2 = Section(bags, "consumables")
	local _, y3 = select(4, consumables2:GetPoint())
	check(y3 < y1, "each on its own row when off")
	NoErrors(client)
end)

test("the scroll bar only shows when the items do not fit", function()
	local client = Start(function(_, state)
		state.mailbox = { { sender = "Aria", subject = "Hi", daysLeft = 5 } } -- a letter: the window shows a message
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	check(not bags.scroll.bar:IsShown(), "the bags fit")
	Mock.Fire(state, "MAIL_SHOW")
	Mock.Fire(state, "MAIL_INBOX_UPDATE")
	Mock.Fire(state, "MAIL_CLOSED")
	ns.ToggleMail()
	check(ns.mail.message:IsShown() and not ns.mail.scroll.bar:IsShown(), "a message fits too")
	local swords = {}
	for slot = 1, 260 do
		swords[slot] = { id = 12345 } -- gear is never merged: 260 tiles
	end
	state.containers[3] = { size = 260, name = "Big Bag", items = swords }
	Mock.Fire(state, "BAG_UPDATE", 3)
	Mock.Advance(state, 1)
	check(bags.scroll.bar:IsShown(), "shown when they do not")
	NoErrors(client)
end)

test("columns and item size set the width", function()
	local client = Start()
	local bags = OpenBags(client)
	local width = bags:GetWidth()
	client.ns.DB.Set("columns", 16)
	client.ns.Send("settings")
	Mock.Advance(client.state, 0.2)
	check(bags:GetWidth() > width, "wider")
	equal(bags:GetWidth(), 16 * 36 + 15 * 4 + 16, "16 items of 36 with 4 between, plus the edges")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Options and skinning
--------------------------------------------------------------------------------

test("the options window works", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local ns = client.ns
	ns.Options.Open("categories")
	check(_G.KnapsackOptionsFrame == nil, "no globals leak into the test runner")
	local frame = client.env.KnapsackOptionsFrame
	check(frame and frame:IsShown(), "open")
	local key = ns.Categories.AddCustom("Test", { class = 7 })
	ns.Options:RefreshCategories()
	ns.Options.Open("characters")
	ns.Options.Toggle()
	check(not frame:IsShown(), "toggles closed")
	check(ns.Categories.Custom(key).class == 7, "rules kept")
	NoErrors(client)
end)

-- User request (2026-11-27): a new category without rules is not in the bags
-- until something is in it, so it had no title to drop an item on.
test("items go into a category from the options window", function()
	local client = Start()
	local state, ns = client.state, client.ns
	local Categories = ns.Categories
	local bags = OpenBags(client)
	local key = Categories.AddCustom("Keepers", {})
	Mock.Advance(state, 0.2)
	check(not Section(bags, key), "a new category without rules is not in the bags")

	ns.Options.Open("categories", key)
	local page = client.env.KnapsackOptionsFrame.pages[2]
	local items = page.items
	local function Shown()
		local ids = {}
		for _, button in ipairs(items.buttons) do
			if button:IsShown() then
				ids[#ids + 1] = button.itemID
			end
		end
		return table.concat(ids, ", ")
	end
	equal(Shown(), "", "nothing in it yet")
	check(items.add:IsShown(), "a slot to drop items on")

	state.cursor = 6948 -- the Hearthstone, picked up from the bags
	Mock.CallScript(items.add, "OnReceiveDrag")
	equal(state.cursor, nil, "it goes back where it was")
	equal(Categories.Assigned(6948), key, "and into the category")
	equal(Shown(), "6948", "shown in the box")
	Mock.Advance(state, 0.2)
	equal(Names(Section(bags, key).records), "Hearthstone", "the category is in the bags now")

	-- Picked up and clicked on the slot, or dropped anywhere in the box; the
	-- box lists them by name.
	state.cursor = 858
	Mock.Click(items.add)
	state.cursor = 4540
	Mock.CallScript(items, "OnReceiveDrag")
	equal(Shown(), "6948, 858, 4540", "Hearthstone, Lesser Healing Potion, Tough Hunk of Bread")
	Mock.Click(items.add)
	equal(Shown(), "6948, 858, 4540", "a click with nothing held adds nothing")
	-- On an item already there, from its own tooltip's hint: right-click.
	Mock.Enter(state, items.buttons[2])
	check(Plain(client.env.GameTooltip:Text()):find("Right-click to take it out", 1, true), "the tooltip says how to take it out")
	Mock.Click(items.buttons[2], "RightButton")
	equal(Categories.Assigned(858), nil, "the potion taken out")
	equal(Shown(), "6948, 4540", "and gone from the box")
	Mock.Click(items.buttons[1])
	equal(Categories.Assigned(6948), key, "a left-click takes nothing out")

	-- An item dropped on a category in the list goes into that one, which is
	-- then shown.
	local junk
	for _, row in ipairs(page.rows) do
		if row:IsShown() and row.key == "junk" then
			junk = row
		end
	end
	state.cursor = 2589
	Mock.CallScript(junk, "OnReceiveDrag")
	equal(state.cursor, nil, "the cloth goes back where it was")
	equal(Categories.Assigned(2589), "junk", "and into Junk")
	equal(Shown(), "2589", "Junk shown, with the cloth")
	NoErrors(client)
end)

test("EllesmereUI's skin is used when it is there", function()
	local calls = {}
	local client = Start(function(env)
		env.EllesmereUI = {
			RegisterSkin = function(name, callback)
				calls.name = name
				calls.callback = callback
			end,
		}
	end)
	equal(calls.name, "Knapsack", "registered")
	local shells, boxes = 0, 0
	calls.callback({
		Shell = function()
			shells = shells + 1
		end,
		EditBox = function()
			boxes = boxes + 1
		end,
		Button = function() end,
		CloseButton = function() end,
		GetAccentColor = function()
			return 1, 0, 0
		end,
	})
	equal(shells, 5, "the five windows")
	equal(boxes, 5, "their search boxes")
	equal(client.ns.W.COLORS.accent[1], 1, "the accent color")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- First in-game report (2026-09-26)
--------------------------------------------------------------------------------

local function near(a, b)
	return type(a) == "number" and type(b) == "number" and math.abs(a - b) < 1e-6
end

local function Refresh(client)
	client.ns.Send("settings")
	Mock.Advance(client.state, 0.2)
end

local function Setting(client, key, value)
	client.ns.DB.Set(key, value)
	Refresh(client)
end

-- How many tiles show the item.
local function TileCount(window, itemID)
	local n = 0
	for _, tile in ipairs(window.tiles) do
		if tile.record and tile.record.itemID == itemID then
			n = n + 1
		end
	end
	return n
end

-- Stack sizes of an item across the given bags, smallest first: "7,20".
local function Stacks(state, itemID)
	local counts = {}
	for _, c in pairs(state.containers) do
		for _, item in pairs(c.items) do
			if item.id == itemID then
				counts[#counts + 1] = item.count or 1
			end
		end
	end
	table.sort(counts)
	return table.concat(counts, ",")
end

-- Lets the server answer rounds of moves.
local function Settle(client, rounds)
	for _ = 1, rounds or 5 do
		Mock.Fire(client.state, "BAG_UPDATE_DELAYED")
		Mock.Advance(client.state, 0.3)
	end
end

test("Blizzard's item buttons are invisible, not just their icons", function()
	local client = Start()
	local bags = OpenBags(client)
	local checked = 0
	for _, tile in ipairs(bags.tiles) do
		local button = client.ns.Tiles.Secure.Attached(tile)
		if button then
			checked = checked + 1
			equal(button:GetAlpha(), 0, "the button's own alpha")
		end
	end
	check(checked >= 10, "every item's button")
	NoErrors(client)
end)

test("logging out keeps the recorded bags and gold", function()
	local client = Start()
	local state, env = client.state, client.env
	local char = env.KnapsackDB.characters["Vedek-Doomhowl"]
	check(char.bags[0] and char.bags[0].items[1], "recorded while playing")
	-- On the way out the client empties the bags and the gold.
	Mock.Fire(state, "PLAYER_LEAVING_WORLD")
	state.containers = {}
	state.money = 0
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Fire(state, "PLAYER_MONEY")
	Mock.Fire(state, "PLAYER_GUILD_UPDATE", "player")
	Mock.Advance(state, 1)
	Mock.Fire(state, "PLAYER_LOGOUT")
	check(char.bags[0] and char.bags[0].items[1] and char.bags[0].items[1].link:find("Hearthstone", 1, true), "bags kept")
	equal(char.money, 123456, "gold kept")
	check(char.seen, "last seen")
	NoErrors(client)
end)

test("bags not loaded yet do not replace the recorded ones", function()
	local saved
	local client = Start(function(_, state)
		saved = {
			characters = {
				["Vedek-Doomhowl"] = {
					name = "Vedek",
					bags = { [0] = { size = 16, family = 0, items = { [1] = { link = Mock.Link(6948), count = 1, quality = 1 } } } },
				},
			},
		}
		state.saved = saved
		state.containers = {} -- the client has not sent the bags yet
	end)
	local state = client.state
	local char = client.env.KnapsackDB.characters["Vedek-Doomhowl"]
	check(char.bags[0] and char.bags[0].items[1], "last session's bags kept at login")
	StandardBags(state)
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Advance(state, 1)
	check(char.bags[1] and char.bags[0].items[2], "recorded once they arrive")
	NoErrors(client)
end)

test("the whole window can be dragged, and the header has room for it", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local bags = OpenBags(client)
	check(bags:GetScript("OnDragStart"), "the window itself")
	check(bags.header:GetScript("OnDragStart"), "the header")
	check(bags.moneyButton:GetScript("OnDragStart"), "the gold")
	local width = bags.searchBox:GetWidth()
	check(width >= 60 and width <= 180, "the search box leaves room: " .. width)
	Mock.CallScript(bags, "OnDragStop")
	check(client.env.KnapsackDB.positions.KnapsackBagsFrame, "the new position is kept")
	check(bags.combineButton:IsShown(), "combine stacks, for the player's bags")
	bags:SetOwner("Aria-Doomhowl")
	check(not bags.combineButton:IsShown(), "not for other characters")
	NoErrors(client)
end)

test("the bank, mail, guild vault and Find windows say what they are", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local ns = client.ns
	local titles = { bank = "Bank", mail = "Mail", guild = "Guild Vault", find = "Find" }
	for kind, title in pairs(titles) do
		local window = ns[kind]
		local label = window.titleLabel
		equal(label and label.text:GetText(), title, kind .. " window's name")
		-- Right after the character menu; the Find window has none.
		check(window.leftWidgets[window.spec.finder and 1 or 2] == label, "%s: the name follows the character menu", kind)
	end
	equal(ns.bags.titleLabel, nil, "the bags have their Bank, Mail and Vault buttons instead")
	ns.ToggleBank()
	local label, owner = ns.bank.titleLabel, ns.bank.owner
	local _, _, _, ownerX = owner:GetPoint(1)
	local _, _, _, labelX = label:GetPoint(1)
	equal(ownerX, 8, "the character menu first")
	check(label:GetWidth() > 0 and labelX >= ownerX + owner:GetWidth(), "then the name: %s", tostring(labelX))
	check(not label:IsMouseEnabled(), "the header still drags by the name")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Keeping places
--------------------------------------------------------------------------------

-- An item leaves the bags (sold, deposited, used up) and the game says so.
local function Remove(client, bag, slot)
	local state = client.state
	state.containers[bag].items[slot] = nil
	Mock.Fire(state, "BAG_UPDATE", bag)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
end

local function Put(client, bag, slot, item)
	local state = client.state
	state.containers[bag].items[slot] = item
	Mock.Fire(state, "BAG_UPDATE", bag)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
end

local function Gaps(window)
	local count = 0
	for _, tile in ipairs(window.tiles) do
		if tile.gap then
			count = count + 1
		end
	end
	return count
end

-- Where each item's tile is in the window, by item ID.
local function TilePlaces(window)
	local places = {}
	for _, tile in ipairs(window.tiles) do
		if tile.record and tile.record.itemID then
			local _, _, _, x, y = tile:GetPoint(1)
			places[tile.record.itemID] = x .. "," .. y
		end
	end
	return places
end

local function Unmoved(window, before, what)
	local now = TilePlaces(window)
	for id, place in pairs(before) do
		if now[id] ~= place then
			return check(false, "%s: item %d went from %s to %s", what, id, place, tostring(now[id]))
		end
	end
	return check(true, what)
end

-- Where a window's top-left corner is on the screen. The tiles are placed
-- from it: if it moves, they all do.
local function Corner(window)
	return window:GetLeft() .. "," .. window:GetTop()
end

-- The tile of the free space in the bags' own slots.
local function FreeTile(window)
	for _, tile in ipairs(window.tiles) do
		if tile.free and tile.free.family == 0 then
			return tile
		end
	end
end

test("an item sold from the open bags leaves a gap; the rest stay put", function()
	local client = Start()
	local ns = client.ns
	local bags = OpenBags(client)
	equal(Names(Section(bags, "consumables").records), "Lesser Healing Potion, Tough Hunk of Bread", "before")
	local _, _, _, breadX, breadY = TileFor(bags, 4540):GetPoint(1)
	local _, _, _, swordX, swordY = TileFor(bags, 12345):GetPoint(1)

	Remove(client, 0, 3) -- the potions
	local section, title = Section(bags, "consumables")
	equal(Names(section.records), "-, Tough Hunk of Bread", "the potions' place stays, empty")
	check(Plain(title.text:GetText()):find("Consumables  1", 1, true), "the title counts what is there: " .. Plain(title.text:GetText()))
	equal(Gaps(bags), 1, "one gap")
	local _, _, _, x, y = TileFor(bags, 4540):GetPoint(1)
	check(x == breadX and y == breadY, "the bread did not move")
	_, _, _, x, y = TileFor(bags, 12345):GetPoint(1)
	check(x == swordX and y == swordY, "nor did anything else")
	local button = ns.Tiles.Secure.Attached(TileFor(bags, 4540))
	check(button and button:GetParent():GetID() == 1 and button:GetID() == 1, "Blizzard's button is still the bread's")

	-- A whole category sold: its places stay until the bags close.
	for slot = 4, 7 do
		Remove(client, 0, slot)
	end
	equal(Names(Section(bags, "junk").records), "-, -, -, -", "the junk's places")
	_, _, _, x, y = TileFor(bags, 4540):GetPoint(1)
	check(x == breadX and y == breadY, "the bread still did not move")

	-- An item moved to another slot keeps its place; potions bought take the
	-- empty place in their category.
	local bread = client.state.containers[1].items[1]
	client.state.containers[1].items[1] = nil
	Put(client, 1, 5, bread)
	equal(Names(Section(bags, "consumables").records), "-, Tough Hunk of Bread", "moved, in its place")
	Put(client, 0, 12, { id = 858, count = 2 })
	equal(Names(Section(bags, "consumables").records), "Lesser Healing Potion, Tough Hunk of Bread", "the new potions in the empty place")
	equal(Section(bags, "arrived"), nil, "nothing just added")
	_, _, _, x, y = TileFor(bags, 4540):GetPoint(1)
	check(x == breadX and y == breadY, "the moved bread kept its place")
	button = ns.Tiles.Secure.Attached(TileFor(bags, 4540))
	check(button and button:GetParent():GetID() == 1 and button:GetID() == 5, "with the button of its new slot")

	-- Closing the bags tidies up.
	OpenBags(client)
	OpenBags(client)
	equal(Gaps(bags), 0, "no gaps after reopening")
	equal(Names(Section(bags, "consumables").records), "Lesser Healing Potion, Tough Hunk of Bread", "sorted again")
	check(not Section(bags, "junk"), "no empty junk section")
	check(not Section(bags, "arrived"), "no Just added")
	NoErrors(client)
end)

test("disenchanting: loot landing in the bags moves nothing", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 7070, count = 3 } -- Elemental Water, the "dust"
	end)
	local state = client.state
	local bags = OpenBags(client)
	local function At(id)
		local tile = TileFor(bags, id)
		local _, _, _, x, y = tile:GetPoint(1)
		return x .. "," .. y
	end
	local free
	for _, tile in ipairs(bags.tiles) do
		if tile.free and tile.free.family == 0 then
			free = tile
		end
	end
	local _, _, _, freeX, freeY = free:GetPoint(1)
	local before = { water = At(7070), linen = At(2589), potion = At(858), key = At(11000), claw = At(5635) }

	-- The sword is disenchanted: it goes, its dust lands on the dust already
	-- there (marking that stack new), and a kind of dust never seen before
	-- this session comes too.
	state.containers[0].items[8] = nil
	state.containers[1].items[2] = { id = 7070, count = 5, new = true }
	state.unloaded[4306] = true
	state.containers[1].items[3] = { id = 4306, count = 2, new = true }
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Fire(state, "BAG_UPDATE", 1)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
	equal(Names(Section(bags, "equipment").records), "-", "the sword's place stays")
	equal(Section(bags, "new"), nil, "no New section pushing everything down")
	for what, at in pairs(before) do
		equal(At(({ water = 7070, linen = 2589, potion = 858, key = 11000, claw = 5635 })[what]), at, what .. " in place")
	end
	check(TileFor(bags, 7070).glow:IsShown(), "the dust it landed on glows as new")
	equal(TileFor(bags, 7070).record.count, 5, "with its new count")
	equal(Names(Section(bags, "arrived").records), "Silk Cloth", "the new kind of dust, just added")
	local _, _, _, x, y = free:GetPoint(1)
	check(x == freeX and y == freeY, "even the free space stays put")

	-- Its item data arriving, and a skill going up, move nothing either.
	state.unloaded[4306] = nil
	Mock.Fire(state, "GET_ITEM_INFO_RECEIVED", 4306, true)
	Mock.Fire(state, "SKILL_LINES_CHANGED")
	Mock.Advance(state, 1)
	equal(Names(Section(bags, "equipment").records), "-", "the gap stays")
	for what, at in pairs(before) do
		equal(At(({ water = 7070, linen = 2589, potion = 858, key = 11000, claw = 5635 })[what]), at, what .. " still in place")
	end
	NoErrors(client)
end)

test("levelling up with the bags open moves nothing", function()
	-- Every link the game gives out names the character's level, and on
	-- Forever its specialization: a level gained changes them all.
	local client = Start(function(_, state)
		state.player.level = 31
		state.containers[0].items[2].new = true -- Linen Cloth
		state.containers[1].items[2] = { id = 4306, count = 5 } -- Silk Cloth, in two stacks
		state.containers[1].items[3] = { id = 4306, count = 6 }
	end)
	local state = client.state
	local bags = OpenBags(client)
	local titles, before = Titles(bags), TilePlaces(bags)
	state.containers[0].items[2].new = nil -- the linen looked at: the game no longer marks it new

	state.player.level = 32
	Mock.Fire(state, "PLAYER_LEVEL_UP", 32)
	Mock.Advance(state, 1)
	check(TileFor(bags, 2589).record.link:find("::::::::32:", 1, true), "the links name the new level")
	equal(Section(bags, "arrived"), nil, "nothing just added")
	equal(Titles(bags), titles, "the same sections")
	Unmoved(bags, before, "every item where it was")
	equal(Names(Section(bags, "new").records), "Linen Cloth", "the linen still new")
	equal(TileFor(bags, 4306).count:GetText(), "11", "the silk still one tile")

	-- Loot after it is all that is just added.
	Put(client, 0, 12, { id = 7070, count = 2 })
	equal(Names(Section(bags, "arrived").records), "Elemental Water", "the loot, just added")

	-- A new specialization changes every link too.
	before = TilePlaces(bags)
	before[3300] = nil -- the Rabbit's Foot, sold
	state.player.spec = 1490
	Remove(client, 0, 6)
	check(TileFor(bags, 2589).record.link:find(":1490:", 1, true), "the links name the new specialization")
	equal(Names(Section(bags, "arrived").records), "Elemental Water", "still only the loot")
	equal(Names(Section(bags, "junk").records), "Battered Buckler, -, Ruined Pelt, Sharp Claw", "the foot's place stays")
	Unmoved(bags, before, "the rest where they were")

	-- With places not kept, a new item stays new all the same.
	Setting(client, "keepPlaces", false)
	state.player.level = 33
	Mock.Fire(state, "PLAYER_LEVEL_UP", 33)
	Mock.Advance(state, 1)
	local new = Section(bags, "new")
	equal(new and Names(new.records), "Linen Cloth", "the linen still new without keeping places")
	NoErrors(client)
end)

test("what comes in takes an empty place: in its own category, else in Just added", function()
	local client = Start()
	local bags = OpenBags(client)
	local _, _, _, potionX, potionY = TileFor(bags, 858):GetPoint(1)
	Remove(client, 0, 3) -- the potions, drunk
	Put(client, 0, 12, { id = 13446, count = 2 }) -- other potions, bought
	equal(Names(Section(bags, "consumables").records), "Major Healing Potion, Tough Hunk of Bread", "in the empty place")
	local _, _, _, x, y = TileFor(bags, 13446):GetPoint(1)
	check(x == potionX and y == potionY, "where the old potions were")
	equal(Section(bags, "arrived"), nil, "nothing just added")

	-- No empty place in Trade Goods: the water goes in Just added.
	Put(client, 0, 13, { id = 7070, count = 2 })
	equal(Names(Section(bags, "arrived").records), "Elemental Water", "just added")
	equal(Section(bags, "arrived").money, nil, "no total unless sorting by price")
	check(Titles(bags):find("Free, Just added$"), "at the very end: " .. Titles(bags))
	-- An empty place in Just added takes the next one in.
	Remove(client, 0, 13)
	equal(Names(Section(bags, "arrived").records), "-", "the water's place stays")
	Put(client, 0, 14, { id = 4306, count = 3 })
	equal(Names(Section(bags, "arrived").records), "Silk Cloth", "the silk in it")

	-- Totals count what fills a place: claws sold, a trinket looted.
	Remove(client, 0, 4)
	Put(client, 0, 15, { id = 9999 })
	local junk = Section(bags, "junk")
	equal(Names(junk.records), "Battered Buckler, Rabbit's Foot, Ruined Pelt, Mystery Trinket", "the trinket where the claws were")
	equal(junk.money, 80, "3c, 20c, 50c and 7c")
	NoErrors(client)
end)

test("full bags: a clam opened gives a slot back, and the free space shows it where it was", function()
	local client = Start(function(_, state)
		state.containers[2] = nil -- no quiver: the bags' own slots are all the room there is
		local backpack, bag = state.containers[0].items, state.containers[1].items
		backpack[10] = { id = 5523 } -- Small Barnacled Clam
		bag[2] = { id = 5503, count = 3 } -- Clam Meat
		for slot = 11, 16 do
			backpack[slot] = { id = 4306, count = 20 } -- Silk Cloth in all the rest
		end
		for slot = 3, 16 do
			bag[slot] = { id = 4306, count = 20 }
		end
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	equal(bags.footer:GetText(), "32/32 slots", "full")
	local free = FreeTile(bags)
	equal(free and free.count:GetText(), "0", "the free space shows none")
	check(free and not ns.Tiles.Secure.Attached(free), "and has no slot to drop on")
	Mock.Enter(state, free)
	local text = Plain(client.env.GameTooltip:Text())
	check(text:find("0 free slots", 1, true) and not text:find("Drop an item", 1, true), "its tooltip says so\n" .. text)
	local titles, corner, before = Titles(bags), Corner(bags), TilePlaces(bags)
	before[5523] = nil -- the clam, opened
	local _, _, _, freeX, freeY = free:GetPoint(1)

	-- The clam goes; its meat lands on the meat already there.
	state.containers[0].items[10] = nil
	state.containers[1].items[2] = { id = 5503, count = 4, new = true }
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Fire(state, "BAG_UPDATE", 1)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
	equal(Titles(bags), titles, "no section came or went")
	free = FreeTile(bags)
	equal(free and free.count:GetText(), "1", "one free slot")
	local _, _, _, x, y = free:GetPoint(1)
	check(x == freeX and y == freeY, "where the free space was")
	local button = ns.Tiles.Secure.Attached(free)
	check(button and button:GetParent():GetID() == 0 and button:GetID() == 10, "the clam's slot to drop on")
	Mock.Enter(state, button)
	text = Plain(client.env.GameTooltip:Text())
	check(text:find("1 free slots", 1, true) and text:find("Drop an item", 1, true), "its tooltip says so\n" .. text)
	equal(Gaps(bags), 1, "the clam's place stays")
	equal(TileFor(bags, 5503).count:GetText(), "4", "the meat on its stack")
	Unmoved(bags, before, "nothing else moved")
	equal(Corner(bags), corner, "nor did the window")
	NoErrors(client)
end)

test("a title's count or total changing moves nothing beside it", function()
	local client = Start(function(_, state)
		state.saved = { settings = { sortMode = "priceHigh" } } -- titles with totals
	end)
	local bags = OpenBags(client)
	local _, equipment = Section(bags, "equipment")
	local _, consumables = Section(bags, "consumables")
	local _, _, _, ex, ey = equipment:GetPoint(1)
	local _, _, _, cx, cy = consumables:GetPoint(1)
	check(cy == ey and cx > ex, "side by side")
	local before = TilePlaces(bags)
	before[12345] = nil
	Remove(client, 0, 8) -- the sword sold: "Equipment  0", with no total
	_, consumables = Section(bags, "consumables")
	local _, _, _, x, y = consumables:GetPoint(1)
	check(x == cx and y == cy, "Consumables did not move: %s,%s", tostring(x), tostring(y))
	Unmoved(bags, before, "nor did anything else")
	NoErrors(client)
end)

test("the open bags grow downward: nothing shown moves on the screen", function()
	local client = Start()
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	equal((bags:GetPoint(1)), "BOTTOMRIGHT", "placed by the bottom-right corner")
	equal(bags:GetBottom(), 110, "where it is kept")
	local corner, height, before = Corner(bags), bags:GetHeight(), TilePlaces(bags)
	Put(client, 0, 12, { id = 7070, count = 2 }) -- loot: Just added, on a row of its own
	check(bags:GetHeight() > height, "taller")
	equal(Corner(bags), corner, "its top-left corner stays")
	Unmoved(bags, before, "and so does everything in it")
	-- Just added grows where it is.
	before = TilePlaces(bags)
	Put(client, 0, 13, { id = 4306, count = 3 })
	Put(client, 0, 14, { id = 17029, count = 2 })
	equal(Names(Section(bags, "arrived").records), "Elemental Water, Silk Cloth, Sacred Candle", "three just added")
	Unmoved(bags, before, "the water did not move")
	equal(Corner(bags), corner, "nor did the window")
	-- Closed and opened again, it is back by its bottom-right corner.
	OpenBags(client)
	OpenBags(client)
	equal((bags:GetPoint(1)), "BOTTOMRIGHT", "by the bottom-right corner again")
	equal(bags:GetBottom(), 110, "where it was left")

	-- Dragged while it keeps places, it is held where it was dropped.
	Remove(client, 0, 14)
	Mock.CallScript(bags, "OnDragStop")
	corner = Corner(bags)
	Put(client, 0, 15, { id = 2210 })
	Put(client, 0, 16, { id = 1411 })
	equal(Corner(bags), corner, "still")

	-- Near the bottom of the screen it scrolls rather than run off it, where
	-- the game would push it back up.
	OpenBags(client) -- closes
	ns.DB.positions.KnapsackBagsFrame = { "BOTTOMRIGHT", -90, 20 }
	bags:RestorePosition()
	OpenBags(client)
	corner = Corner(bags)
	for slot = 10, 16 do
		state.containers[0].items[slot] = { id = 12345 } -- swords: gear is never merged
	end
	for slot = 2, 16 do
		state.containers[1].items[slot] = { id = 12345 }
	end
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Fire(state, "BAG_UPDATE", 1)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
	equal(Shown(Section(bags, "arrived")), 22, "22 swords just added")
	check(bags.scroll.bar:IsShown(), "scrolling")
	equal(Corner(bags), corner, "the corner still stays")
	NoErrors(client)
end)

-- In-game report (2026-11-20): after a Forever patch the client gave no realm
-- all session, Knapsack could not tell the character, recorded nothing, and
-- the open bags never changed: a sold item stayed, an item put on kept its
-- icon while the tooltip showed the one taken off.
test("no realm from the client: the character keeps its record and the open bags change", function()
	local client = Start(function(_, state)
		state.player.realm = ""
		state.saved = { characters = {
			["Vedek-Doomhowl"] = { name = "Vedek", realm = "Doom Howl", seen = 1790000000 - 3600, bagsTime = 1790000000 - 3600 },
			["Vedek-Oldrealm"] = { name = "Vedek", realm = "Oldrealm", seen = 1790000000 - 86400 * 30 }, -- before a realm rename
		} }
	end)
	local state, ns = client.state, client.ns
	equal(ns.DB.PlayerKey(), "Vedek-Doomhowl", "the record seen last")
	local char = client.env.KnapsackDB.characters["Vedek-Doomhowl"]
	equal(ns.DB.Player().realmName, "Doom Howl", "its realm's name, as the record has it")
	equal(char.guid, "Player-4618-0000ABCD", "its GUID noted, to find it by")
	local bags = OpenBags(client)
	local before = char.bagsTime
	Remove(client, 0, 4) -- the Sharp Claws, sold
	equal(Names(Section(bags, "junk").records), "Battered Buckler, Rabbit's Foot, Ruined Pelt, -", "the sold claws leave a gap")
	-- The sword put on, the helm worn before taken off into its slot.
	Put(client, 0, 8, { id = 10205 })
	check(TileFor(bags, 10205) and not TileFor(bags, 12345), "the helm shows, not the sword")
	check(char.bagsTime > before and not char.bags[0].items[4], "recorded")
	char.seen = nil
	Mock.Fire(state, "PLAYER_LOGOUT")
	check(char.seen, "seen at logout")
	NoErrors(client)
end)

test("only the normalized realm missing: the realm's name without its spaces", function()
	local client = Start(function(_, state)
		state.player.realm = "Doom Howl"
		state.player.normalizedRealm = ""
	end)
	equal(client.ns.DB.PlayerKey(), "Vedek-DoomHowl", "as the client would normalize it")
	NoErrors(client)
end)

test("no realm and no record yet: named by the GUID's realm number, moved once the realm is back", function()
	local client = Start(function(_, state)
		state.player.realm = ""
	end)
	local saved = client.env.KnapsackDB
	equal(client.ns.DB.PlayerKey(), "Vedek-4618", "the realm's number from the GUID")
	check(saved.characters["Vedek-4618"].bags, "the bags recorded")
	-- The next session has the realm again.
	client = Start(function(_, state)
		state.saved = saved
	end)
	saved = client.env.KnapsackDB
	equal(client.ns.DB.PlayerKey(), "Vedek-Doomhowl", "the realm's own key")
	check(saved.characters["Vedek-Doomhowl"].guid and not saved.characters["Vedek-4618"], "the record moved")
	-- Without the realm once more, its GUID finds it, though another Vedek was
	-- seen since.
	saved.characters["Vedek-Elsewhere"] = { name = "Vedek", seen = 1790000000 + 86400 * 365 }
	client = Start(function(_, state)
		state.player.realm = ""
		state.saved = saved
	end)
	equal(client.ns.DB.PlayerKey(), "Vedek-Doomhowl", "found by its GUID")
	NoErrors(client)
end)

-- In game (2026-11-22): two characters called Vedek Md, a level 60 on Realm 1
-- and a level 6 on Realm 5 last played in October. With no realm, the one
-- played longer ago must not take the other's record for being seen less
-- recently.
test("no realm: a character with the same name and surname keeps its own record", function()
	local recent, old = 1790000000 - 3600, 1790000000 - 86400 * 30
	local function Saved()
		return { characters = {
			["Vedek Md-Realm1"] = { name = "Vedek", surname = "Md", realm = "Realm 1", level = 60,
				guid = "Player-6796-000A1BAC", seen = recent, bagsTime = recent },
			["Vedek Md-Realm5"] = { name = "Vedek", surname = "Md", realm = "Realm 5", level = 6, seen = old, bagsTime = old },
		} }
	end
	local client = Start(function(_, state)
		state.player.realm = ""
		state.player.surname = "Md"
		state.player.guid = "Player-6931-00040C3B"
		state.saved = Saved()
	end)
	local chars = client.env.KnapsackDB.characters
	equal(client.ns.DB.PlayerKey(), "Vedek Md-Realm5", "not the record with the other's GUID")
	equal(chars["Vedek Md-Realm5"].guid, "Player-6931-00040C3B", "its own GUID noted")
	check(chars["Vedek Md-Realm5"].bagsTime > old, "its bags recorded")
	equal(chars["Vedek Md-Realm1"].guid, "Player-6796-000A1BAC", "the other keeps its GUID")
	equal(chars["Vedek Md-Realm1"].bagsTime, recent, "and its bags")
	equal(chars["Vedek Md-Realm1"].level, 60, "and its level")
	NoErrors(client)

	-- A third one, with no record yet, gets a record of its own.
	client = Start(function(_, state)
		state.player.realm = ""
		state.player.surname = "Md"
		state.player.guid = "Player-7001-00000001"
		state.saved = Saved()
		state.saved.characters["Vedek Md-Realm5"].guid = "Player-6931-00040C3B"
	end)
	equal(client.ns.DB.PlayerKey(), "Vedek Md-7001", "named by its GUID's realm number")
	NoErrors(client)
end)

test("a character Knapsack cannot tell at all still sees its open bags change", function()
	local client = Start(function(_, state)
		state.player.realm = ""
		state.player.guid = nil
	end)
	local state, ns = client.state, client.ns
	equal(ns.DB.PlayerKey(), nil, "no character")
	local bags = OpenBags(client)
	Remove(client, 0, 4)
	equal(Names(Section(bags, "junk").records), "Battered Buckler, Rabbit's Foot, Ruined Pelt, -", "the gap shows")
	Put(client, 0, 12, { id = 7070, count = 2 })
	equal(Names(Section(bags, "arrived").records), "Elemental Water", "and loot")
	state.money = 654321 -- a sale
	Mock.Fire(state, "PLAYER_MONEY")
	Mock.Advance(state, 0.2)
	check(Plain(bags.money:GetText()):find("65g 43s 21c", 1, true), "and the gold: " .. Plain(bags.money:GetText()))
	equal(next(client.env.KnapsackDB.characters), nil, "with nothing recorded")

	-- The bank window too, at the bank.
	Bank(state)
	VisitBank(client)
	state.containers[6].items[2] = nil
	Mock.Fire(state, "BAG_UPDATE", 6)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 1)
	check(not TileFor(ns.bank, 7070), "the water taken out of the bank is gone from it")

	-- The realm known later on: the windows, opened without it, still follow,
	-- laid out afresh now that they know whose items they show.
	state.player.realm = "Doomhowl"
	state.containers[6].items[1] = nil -- the bank's silk, taken out
	Mock.Fire(state, "BAG_UPDATE", 6)
	Remove(client, 0, 5) -- the pelt, sold
	check(not TileFor(ns.bank, 4306), "the silk gone from the bank window")
	check(not Names(Section(bags, "junk").records):find("Ruined Pelt", 1, true), "the pelt gone from the bags")
	check(client.env.KnapsackDB.characters["Vedek-Doomhowl"], "and the bags are recorded now")
	LeaveBank(client)
	NoErrors(client)
end)

test("the broom and the settings lay the bags out afresh; the option turns gaps off", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 4306, count = 5 }
		state.containers[1].items[3] = { id = 4306, count = 6 }
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	Remove(client, 0, 3)
	equal(Gaps(bags), 1, "a gap")
	Mock.Click(bags.combineButton)
	Settle(client)
	Mock.Advance(state, 0.5)
	equal(Gaps(bags), 0, "the broom tidies up")

	Remove(client, 0, 4)
	equal(Gaps(bags), 1, "another gap")
	Setting(client, "compact", false)
	equal(Gaps(bags), 0, "a setting changed: laid out afresh")

	Setting(client, "keepPlaces", false)
	Remove(client, 0, 5)
	equal(Gaps(bags), 0, "with the option off, the rest move up")
	ns.DB.Set("keepPlaces", true)
	NoErrors(client)
end)

test("the bank window keeps places too; the bank opening lays the bags out afresh", function()
	local client = Start(function(_, state)
		Bank(state)
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	Remove(client, 0, 3)
	equal(Gaps(bags), 1, "a gap in the bags")
	VisitBank(client)
	equal(Gaps(bags), 0, "stacks come apart at the bank: laid out afresh")

	-- At the bank every stack is a tile of its own: one moved to another slot
	-- keeps its place.
	local _, _, _, breadX, breadY = TileFor(bags, 4540):GetPoint(1)
	local bread = state.containers[1].items[1]
	state.containers[1].items[1] = nil
	Put(client, 1, 6, bread)
	local _, _, _, x, y = TileFor(bags, 4540):GetPoint(1)
	check(x == breadX and y == breadY, "a stack moved to another slot keeps its place")

	local section = Section(ns.bank, "tradegoods")
	local before = Names(section.records)
	state.containers[6].items[1] = nil -- the silk, taken out
	Mock.Fire(state, "BAG_UPDATE", 6)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 1)
	equal(Names(Section(ns.bank, "tradegoods").records), (before:gsub("Silk Cloth", "-")), "the silk's place stays in the bank window")
	LeaveBank(client)
	ns.ToggleBank()
	equal(Gaps(ns.bank), 0, "away from the bank, the recorded bank has no gaps")
	NoErrors(client)
end)

test("a bank window left open after the bank closes shows the record without gaps", function()
	-- The game's bank window at the bank, Knapsack's opened by hand, and
	-- stacks never merged, so nothing else starts it afresh.
	local client = Start(function(_, state)
		Bank(state)
		state.saved = { settings = { replaceBank = false, mergeStacks = false } }
	end)
	local state, ns = client.state, client.ns
	VisitBank(client)
	ns.ToggleBank()
	state.containers[6].items[1] = nil
	Mock.Fire(state, "BAG_UPDATE", 6)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 1)
	equal(Gaps(ns.bank), 1, "a gap at the bank")
	LeaveBank(client)
	check(ns.bank:IsShown(), "still open")
	equal(Gaps(ns.bank), 0, "the record has no gaps")
	NoErrors(client)
end)

test("the quality border is whole screen pixels, with the icon inside", function()
	local client = Start()
	local bags = OpenBags(client)
	local pixel = 768 / 1080
	local tile = TileFor(bags, 12345)
	check(near(tile.border[1]:GetHeight(), 2 * pixel), "two pixels: " .. tostring(tile.border[1]:GetHeight()))
	check(near(tile.border[3]:GetWidth(), 2 * pixel), "on every side")
	local _, _, _, x, y = tile.icon:GetPoint(1)
	check(near(x, 2 * pixel) and near(y, -2 * pixel), "the icon inside it")
	equal(tile.border[1].__color[2], 1, "green for an uncommon item")
	Setting(client, "borderSize", 3)
	tile = TileFor(bags, 12345)
	check(near(tile.border[1]:GetHeight(), 3 * pixel), "three pixels")
	-- It keeps its size in pixels when the window is scaled.
	Setting(client, "scale", 1.5)
	tile = TileFor(bags, 12345)
	tile.GetEffectiveScale = function()
		return 1.5
	end
	client.ns.Tiles.Set(tile, tile.record, 36)
	check(near(tile.border[1]:GetHeight(), 3 * pixel / 1.5), "still three pixels")
	NoErrors(client)
end)

test("item levels on gear", function()
	local client = Start(function(_, state)
		state.containers[1].items[5] = { id = 16060 } -- a shirt
		state.containers[1].items[6] = { id = 4336 } -- a bag
	end)
	local bags = OpenBags(client)
	equal(TileFor(bags, 12345).level:GetText(), "25", "the sword")
	equal(TileFor(bags, 2210).level:GetText(), "5", "grey armor too")
	equal(TileFor(bags, 2589).level:GetText(), "", "not on cloth")
	equal(TileFor(bags, 16060).level:GetText(), "", "not on a shirt")
	equal(TileFor(bags, 4336).level:GetText(), "", "not on a bag")
	Setting(client, "itemLevel", false)
	equal(TileFor(bags, 12345).level:GetText(), "", "can be turned off")
	NoErrors(client)
end)

test("items the character cannot use are red", function()
	local client = Start(function(_, state)
		state.containers[1].items[5] = { id = 10205 } -- plate, and Vedek is a priest
		state.containers[1].items[6] = { id = 13446, count = 2 } -- a potion above his level
		state.saved = Other({})
		state.saved.characters["Aria-Doomhowl"].bags[0].items[3] = { link = Mock.Link(10205), count = 1, quality = 2 }
	end)
	local bags = OpenBags(client)
	local helm = TileFor(bags, 10205)
	check(helm.record.unusable, "plate")
	check(helm.icon:IsDesaturated(), "colorless")
	equal(helm.icon.__vertex[2], 0.3, "and red")
	check(TileFor(bags, 13446).record.unusable, "a potion above the character's level")
	local sword = TileFor(bags, 12345)
	check(not sword.record.unusable, "not for red durability or disenchant lines")
	check(not sword.icon:IsDesaturated(), "in color")
	equal(sword.icon.__vertex[2], 1, "untinted")
	check(not TileFor(bags, 2589).record.unusable, "cloth")
	bags:SetOwner("Aria-Doomhowl")
	check(not TileFor(bags, 10205).record.unusable, "not on other characters' items")
	bags:SetOwner(client.ns.DB.PlayerKey())
	Setting(client, "unusableTint", false)
	check(not TileFor(bags, 10205).icon:IsDesaturated(), "can be turned off")
	NoErrors(client)
end)

-- Recipes in a priest's bags, by what their tooltips say (see the mock's
-- ITEM_EXTRA): what each makes is in their tooltips too, with its own red lines.
local function RecipeBags(state)
	local items = state.containers[1].items
	items[2] = { id = 10320 } -- tailoring: the headband it makes asks for level 43
	items[3] = { id = 8398 } -- leatherworking: the gloves are leather
	items[4] = { id = 12682 } -- blacksmithing, which Vedek does not have
	items[5] = { id = 3735 } -- already known
	items[6] = { id = 9298 } -- the recipe itself asks for level 50
	items[7] = { id = 18600 } -- a mage's book
	items[8] = { id = 17414 } -- a priest's book for level 60
end

local function RecipesRed(bags)
	return function(itemID)
		local tile = TileFor(bags, itemID)
		check(tile, "item %d in the bags", itemID)
		return tile and tile.record.unusable
	end
end

test("recipes are red only for what stops the character learning them", function()
	local client = Start(function(_, state)
		state.player.level = 40
		RecipeBags(state)
	end)
	local state = client.state
	local bags = OpenBags(client)
	local Red = RecipesRed(bags)
	check(not Red(10320), "one it can learn, though what it makes is above its level")
	check(not TileFor(bags, 10320).icon:IsDesaturated(), "in color")
	check(not Red(8398), "nor for armor it cannot wear")
	check(Red(12682), "a profession it does not have")
	check(TileFor(bags, 12682).icon:IsDesaturated(), "colorless")
	check(Red(3735), "already known")
	check(Red(9298), "a recipe above its level")
	check(Red(18600), "another class's book")
	check(Red(17414), "its own class's book above its level")

	state.player.level = 60
	Mock.Fire(state, "PLAYER_LEVEL_UP", 60)
	Mock.Advance(state, 1)
	Red = RecipesRed(bags)
	check(not Red(9298), "the recipe at its level")
	check(not Red(17414), "the book at its level")
	check(not Red(10320), "still the headband")
	check(Red(12682), "still blacksmithing")
	check(Red(18600), "still the mage's book")
	NoErrors(client)
end)

test("a recipe whose made item is still loading", function()
	local client = Start(function(_, state)
		state.player.level = 40
		RecipeBags(state)
		state.retrieving = { [10320] = true, [12682] = true }
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	local Red = RecipesRed(bags)
	check(not Red(10320), "one it can learn is not red")
	check(Red(12682), "one it cannot is")
	-- How often a recipe's tooltip is read in one redraw.
	local function Reads(itemID)
		local before = state.linkReads[itemID] or 0
		ns.Send("items")
		Mock.Advance(state, 0.2)
		return state.linkReads[itemID] - before
	end
	check(Reads(10320) > 0, "not kept while it loads: read again on the next redraw")
	state.retrieving = nil
	check(Reads(10320) > 0, "read once more when loaded")
	equal(Reads(10320), 0, "and then kept")
	Red = RecipesRed(bags)
	check(not Red(10320), "still not red")
	check(Red(12682), "still red")
	NoErrors(client)
end)

-- A skill-up changes no link, unlike a level-up, so only the game's event can
-- take a recipe's red away.
test("a skill-up to a recipe's skill takes its red away", function()
	local client = Start(function(_, state)
		state.skills.Tailoring = 199
		state.containers[1].items[2] = { id = 10320 } -- asks for Tailoring (200)
	end)
	local state = client.state
	local bags = OpenBags(client)
	check(TileFor(bags, 10320).record.unusable, "red at 199")
	state.skills.Tailoring = 200
	Mock.Fire(state, "SKILL_LINES_CHANGED")
	Mock.Advance(state, 1)
	check(not TileFor(bags, 10320).record.unusable, "not at 200, with the bags still open")
	check(not TileFor(bags, 10320).icon:IsDesaturated(), "in color")
	NoErrors(client)
end)

test("a spell learned turns the other books for it red", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 17414 } -- Codex: Prayer of Fortitude II
	end)
	local state = client.state
	local bags = OpenBags(client)
	check(not TileFor(bags, 17414).record.unusable, "a level 60 priest can learn it")
	state.spells["Prayer of Fortitude (Rank 2)"] = true
	Mock.Fire(state, "LEARNED_SPELL_IN_SKILL_LINE", 21564, 1, false) -- the 11.0 engine's name
	Mock.Advance(state, 1)
	check(TileFor(bags, 17414).record.unusable, "already known")
	NoErrors(client)
end)

test("reaching a recipe's reputation takes its red away", function()
	local client = Start(function(_, state)
		state.skills.Tailoring = 300
		state.containers[1].items[2] = { id = 19203 } -- asks for Argent Dawn - Honored
		state.containers[1].items[3] = { id = 12682 } -- blacksmithing, which Vedek does not have
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	check(TileFor(bags, 19203).record.unusable, "red before Honored")
	local sent = 0
	ns.Listen("items", function()
		sent = sent + 1
	end)
	local gearReads = state.linkReads[12345]
	Mock.Fire(state, "UPDATE_FACTION")
	Mock.Advance(state, 2)
	equal(sent, 0, "reputation gained, no standing reached: nothing redrawn")
	state.reputations["Argent Dawn"] = true
	Mock.Fire(state, "UPDATE_FACTION")
	Mock.Advance(state, 2)
	equal(sent, 1, "Honored: redrawn")
	check(not TileFor(bags, 19203).record.unusable, "no longer red")
	check(TileFor(bags, 12682).record.unusable, "blacksmithing still is")
	equal(state.linkReads[12345], gearReads, "only red recipes are read again")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Pinned items
--------------------------------------------------------------------------------

-- Alt+right-click on an item's own button, as the game sends it; keys adds
-- shift or control.
local function AltRightClick(client, window, itemID, keys)
	local state = client.state
	local button = client.ns.Tiles.Secure.Attached(TileFor(window, itemID))
	state.alt, state.shift, state.control = true, keys and keys.shift, keys and keys.control
	Mock.CallScript(button, "OnMouseUp", "RightButton")
	state.alt, state.shift, state.control = nil, nil, nil
	Mock.Advance(state, 0.2)
end

-- The names in Pinned, a placeholder's in brackets; nil without Pinned.
local function Pinned(window)
	local section = Section(window, "pinned")
	if not section then
		return nil
	end
	local names = {}
	for i, rec in ipairs(section.records) do
		names[i] = rec.gap and "-" or rec.placeholder and ("(" .. rec.info.name .. ")") or rec.info.name
	end
	return table.concat(names, ", ")
end

local function PinsOf(env, key)
	return table.concat(env.KnapsackDB.characters[key].pins or {}, " ")
end

test("Alt+right-click pins an item: Pinned comes first, in the order pinned", function()
	local client = Start()
	local state, ns, env = client.state, client.ns, client.env
	local bags = OpenBags(client)
	AltRightClick(client, bags, 858) -- Lesser Healing Potion
	AltRightClick(client, bags, 6948) -- Hearthstone
	equal(Titles(bags), "Pinned, Equipment, Consumables, Trade Goods, Quest Items, Ammo, Junk, Free", "a section of its own, first")
	equal(Pinned(bags), "Lesser Healing Potion, Hearthstone", "in the order pinned")
	equal(PinsOf(env, "Vedek-Doomhowl"), "858 6948", "saved with the character")
	Setting(client, "sortMode", "name")
	equal(Pinned(bags), "Lesser Healing Potion, Hearthstone", "never sorted")
	-- Only Alt: with shift or control it is the game's own click.
	AltRightClick(client, bags, 2589, { shift = true })
	equal(Pinned(bags), "Lesser Healing Potion, Hearthstone", "not with shift")
	AltRightClick(client, bags, 2589, { control = true })
	equal(Pinned(bags), "Lesser Healing Potion, Hearthstone", "not with control")
	Mock.CallScript(ns.Tiles.Secure.Attached(TileFor(bags, 2589)), "OnMouseUp", "RightButton")
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), "Lesser Healing Potion, Hearthstone", "not without Alt")

	AltRightClick(client, bags, 858)
	equal(Pinned(bags), "Hearthstone", "Alt+right-click again unpins")
	check(Names(Section(bags, "consumables").records):find("Lesser Healing Potion", 1, true), "back in Consumables")
	Mock.CallScript(ns.Tiles.Secure.Attached(TileFor(bags, 6948)), "OnMouseUp", "MiddleButton")
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), nil, "middle-click unpins too, and no pins, no Pinned")
	check(Names(Section(bags, "misc").records):find("Hearthstone", 1, true), "back in Miscellaneous")
	NoErrors(client)
end)

test("a pinned item not in the bags keeps its place, faded", function()
	local client = Start(function(_, state)
		-- Major Healing Potions: none in the bags.
		state.saved = { characters = { ["Vedek-Doomhowl"] = { pins = { 6948, 13446, 858 } } } }
	end)
	local state, ns, env = client.state, client.ns, client.env
	local bags = OpenBags(client)
	equal(Pinned(bags), "Hearthstone, (Major Healing Potion), Lesser Healing Potion", "its place held")
	local tile = TileFor(bags, 13446)
	check(tile.icon:IsDesaturated(), "colorless")
	check(tile.icon:GetAlpha() < 0.5, "faded")
	equal(tile.count:GetText(), "0", "none there")
	check(not ns.Tiles.Secure.Attached(tile), "no game button over it: nothing to use")
	equal(TileFor(bags, 6948).icon:GetAlpha(), 1, "the items there are not faded")
	local _, title = Section(bags, "pinned")
	check(Plain(title.text:GetText()):find("Pinned  2", 1, true), "the title counts what is there")
	Mock.Enter(state, tile)
	check(Plain(env.GameTooltip:Text()):find("Pinned. None in the bags.", 1, true), "its tooltip says so")
	Mock.Leave(state, tile)

	-- Used up with the bags open: nothing moves.
	local before = TilePlaces(bags)
	state.containers[0].items[3] = nil -- the Lesser Healing Potions
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
	equal(Pinned(bags), "Hearthstone, (Major Healing Potion), (Lesser Healing Potion)", "its place held")
	Unmoved(bags, before, "every item where it was")
	-- Bought again: back in its place.
	state.containers[1].items[5] = { id = 858, count = 5 }
	Mock.Fire(state, "BAG_UPDATE", 1)
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Mock.Advance(state, 0.5)
	equal(Pinned(bags), "Hearthstone, (Major Healing Potion), Lesser Healing Potion", "back in its place")
	Unmoved(bags, before, "still")
	equal(TileFor(bags, 858).icon:GetAlpha(), 1, "no longer faded")
	equal(tostring(TileFor(bags, 858).count:GetText()), "5", "its count")
	-- Closed and opened again: the same.
	client.env.ToggleAllBags()
	Mock.Advance(state, 0.2)
	bags = OpenBags(client)
	equal(Pinned(bags), "Hearthstone, (Major Healing Potion), Lesser Healing Potion", "laid out afresh")

	Mock.Click(TileFor(bags, 13446), "MiddleButton")
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), "Hearthstone, Lesser Healing Potion", "middle-click unpins a placeholder")
	ns.Categories.Pin(13446)
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), "Hearthstone, Lesser Healing Potion, (Major Healing Potion)", "pinned again, last")
	Mock.Click(TileFor(bags, 13446), "RightButton")
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), "Hearthstone, Lesser Healing Potion, (Major Healing Potion)", "a right-click alone does nothing")
	state.alt = true
	Mock.Click(TileFor(bags, 13446), "RightButton")
	state.alt = nil
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), "Hearthstone, Lesser Healing Potion", "Alt+right-click unpins it too")
	NoErrors(client)
end)

test("dropping an item on Pinned's title, or in its box in the options, pins it", function()
	local client = Start(function(_, state)
		state.saved = { characters = { ["Vedek-Doomhowl"] = { pins = { 858 } } } }
	end)
	local state, ns, env = client.state, client.ns, client.env
	local bags = OpenBags(client)
	local _, title = Section(bags, "pinned")
	state.cursor = 6948
	Mock.CallScript(title, "OnReceiveDrag")
	equal(state.cursor, nil, "cursor cleared")
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), "Lesser Healing Potion, Hearthstone", "pinned last")
	equal(ns.Categories.Assigned(6948), nil, "not put in a category")

	-- Its settings show the pins in order, in the box.
	_, title = Section(bags, "pinned")
	Mock.Click(title, "RightButton")
	state.menus[#state.menus]:Find("Category settings..."):callback()
	local page = env.KnapsackOptionsFrame.pages[2]
	local items = page.items
	equal(items.buttons[1].itemID, 858, "the potions first, as pinned")
	equal(items.buttons[2].itemID, 6948, "then the Hearthstone")
	state.cursor = 2589
	Mock.Click(items.add)
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), "Lesser Healing Potion, Hearthstone, Linen Cloth", "pinned from the options")
	Mock.Click(items.buttons[1], "RightButton")
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), "Hearthstone, Linen Cloth", "right-click in the box unpins")
	equal(PinsOf(env, "Vedek-Doomhowl"), "6948 2589", "saved")
	equal(page.forget.text:GetText(), "Unpin all", "and a button to unpin them all")
	Mock.Click(page.forget)
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), nil, "all unpinned")
	equal(PinsOf(env, "Vedek-Doomhowl"), "", "saved")
	NoErrors(client)
end)

test("Pinned moves and hides like any category; each character pins its own", function()
	local client = Start(function(_, state)
		-- Sacred Candles: pinned by both, and neither has any.
		state.saved = Other({ characters = { ["Vedek-Doomhowl"] = { pins = { 6948, 17029 } } } })
		state.saved.characters["Aria-Doomhowl"].pins = { 5635, 17029 }
	end)
	local state, ns, env = client.state, client.ns, client.env
	local bags = OpenBags(client)
	equal(Pinned(bags), "Hearthstone, (Sacred Candle)", "Vedek's own")
	bags:SetOwner("Aria-Doomhowl")
	equal(Pinned(bags), "Sharp Claw, (Sacred Candle)", "Aria's own, in her bags")
	Mock.Click(TileFor(bags, 17029), "MiddleButton")
	state.alt = true
	Mock.Click(TileFor(bags, 17029), "RightButton")
	state.alt = nil
	Mock.Advance(state, 0.2)
	equal(PinsOf(env, "Aria-Doomhowl"), "5635 17029", "her pins are hers to change")
	equal(PinsOf(env, "Vedek-Doomhowl"), "6948 17029", "and clicking hers does not change Vedek's")
	bags:SetOwner(ns.DB.PlayerKey())

	local _, title = Section(bags, "pinned")
	Mock.Click(title, "RightButton")
	state.menus[#state.menus]:Find("Move down"):callback()
	Mock.Advance(state, 0.2)
	equal(Titles(bags), "Equipment, Pinned, Consumables, Trade Goods, Quest Items, Ammo, Junk, Free", "one click: below Equipment")
	ns.Categories.SetHidden("pinned", true)
	Mock.Advance(state, 0.2)
	equal(Pinned(bags), nil, "hidden")
	check(Names(Section(bags, "misc").records):find("Hearthstone", 1, true), "its items go where they would go")
	equal(PinsOf(env, "Vedek-Doomhowl"), "6948 17029", "still pinned")
	NoErrors(client)
end)

test("pinned items are only pinned in the bags; Pinned's menu at the bank moves what is there", function()
	local client = Start(function(_, state)
		Bank(state)
		state.containers[0].items[1].new = true -- the Hearthstone, just looted
		state.saved = { characters = { ["Vedek-Doomhowl"] = { pins = { 4306, 6948 } } } } -- Silk Cloth is in the bank
	end)
	local state, ns = client.state, client.ns
	VisitBank(client)
	local bags = ns.bags
	equal(Pinned(bags), "(Silk Cloth), Hearthstone", "the Silk Cloth's place in the bags")
	equal(Section(bags, "new"), nil, "a new item that is pinned stays pinned")
	equal(Titles(ns.bank), "Trade Goods, Junk, Free", "the bank by category, as ever")
	local _, title = Section(bags, "pinned")
	Mock.Click(title, "RightButton")
	state.menus[#state.menus]:Find("Put all in the bank"):callback()
	Settle(client)
	equal(Pinned(bags), "(Silk Cloth), (Hearthstone)", "the Hearthstone went in; the place held")
	check(TileFor(ns.bank, 6948), "in the bank")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Moving categories
--------------------------------------------------------------------------------

-- Clicks "Move up" or "Move down" in a title's menu; false when it has none.
local function MenuMove(client, window, key, label)
	local state = client.state
	local _, title = Section(window, key)
	Mock.Click(title, "RightButton")
	local entry = state.menus[#state.menus]:Find(label)
	if not entry then
		return false
	end
	entry:callback()
	Mock.Advance(state, 0.2)
	return true
end

local function OrderKeys(ns)
	local keys = {}
	for i, entry in ipairs(ns.Categories.List()) do
		keys[i] = entry.key
	end
	return table.concat(keys, " ")
end

test("Move up and Move down pass the categories the window does not show", function()
	local client = Start(function(_, state)
		state.saved = { characters = { ["Vedek-Doomhowl"] = { pins = { 6948 } } } }
	end)
	local ns = client.ns
	local bags = OpenBags(client)
	equal(Titles(bags), "Pinned, Equipment, Consumables, Trade Goods, Quest Items, Ammo, Junk, Free", "as it starts")
	equal(MenuMove(client, bags, "pinned", "Move up"), false, "the first has no Move up")
	MenuMove(client, bags, "pinned", "Move down")
	equal(Titles(bags), "Equipment, Pinned, Consumables, Trade Goods, Quest Items, Ammo, Junk, Free",
		"past Equipment, not only past Equipment Sets, which has nothing in it")
	MenuMove(client, bags, "ammo", "Move down")
	equal(Titles(bags), "Equipment, Pinned, Consumables, Trade Goods, Quest Items, Junk, Ammo, Free",
		"past Junk, over the empty Bags, Keys and Miscellaneous")
	equal(MenuMove(client, bags, "ammo", "Move down"), false, "the last has no Move down")
	MenuMove(client, bags, "junk", "Move up")
	equal(Titles(bags), "Equipment, Pinned, Consumables, Trade Goods, Junk, Quest Items, Ammo, Free", "up past Quest Items")
	equal(OrderKeys(ns), "sets equipment pinned consumables reagents tradegoods recipes junk quest containers keys misc ammo",
		"the categories not shown keep their places")
	NoErrors(client)
end)

-- The mouse over a point of a window's items: x across and y down from the
-- top-left corner of its content.
local function MouseAt(client, window, x, y)
	local state, content = client.state, window.content
	state.mouseX, state.mouseY = content:GetLeft() + x, content:GetTop() - y
	state.mouseOver = window.scroll
end

-- The mouse just inside a section's top-left corner.
local function MouseOn(client, window, key)
	local area = Section(window, key).area
	MouseAt(client, window, area.left + 4, area.top + 4)
end

-- The game draws a frame: a drag under way follows the mouse.
local function NextFrame(client)
	local frame = client.ns.Window.dragFrame
	if frame and frame:IsShown() then
		Mock.CallScript(frame, "OnUpdate", 0.02)
	end
end

-- A mouse button goes down on a section's title.
local function PressTitle(client, window, key, button)
	local _, title = Section(window, key)
	MouseOn(client, window, key)
	client.state.mouseDown = button or "LeftButton"
	Mock.CallScript(title, "OnMouseDown", button or "LeftButton")
	NextFrame(client)
end

-- The mouse button comes up, wherever the mouse is.
local function LetGo(client)
	client.state.mouseDown = nil
	NextFrame(client)
	Mock.Advance(client.state, 0.2)
end

local function DragTitle(client, window, key, onto)
	PressTitle(client, window, key)
	MouseOn(client, window, onto)
	NextFrame(client)
	LetGo(client)
end

test("dragging a category's title onto another puts it in that one's place", function()
	local client = Start(function(_, state)
		state.saved = { characters = { ["Vedek-Doomhowl"] = { pins = { 6948 } } } }
		state.containers[1].items[1].new = true -- the bread, in New
	end)
	local state, ns, env = client.state, client.ns, client.env
	local bags = OpenBags(client)
	equal(Titles(bags), "New, Pinned, Equipment, Consumables, Trade Goods, Quest Items, Ammo, Junk, Free", "as it starts")

	local _, title = Section(bags, "pinned")
	Mock.Enter(state, title)
	check(env.GameTooltip:IsShown(), "pointing at the title shows its tooltip")
	check(env.GameTooltip:Text():find("Drag this title", 1, true), "which says it can be dragged")
	PressTitle(client, bags, "pinned")
	local ghost, box = ns.Window.dragFrame, ns.Window.dropBox
	equal(ghost:GetAlpha(), 0, "a press alone shows nothing")
	check(env.GameTooltip:IsShown(), "nor hides the tooltip")
	MouseOn(client, bags, "consumables")
	NextFrame(client)
	equal(ghost:GetAlpha(), 1, "once the mouse moves, the category's name follows it")
	equal(ghost.text:GetText(), "Pinned", "its name")
	check(not env.GameTooltip:IsShown(), "tooltips are out of the way")
	local function Outlines(key)
		local area = Section(bags, key).area
		local _, anchor, _, x, y = box:GetPoint(1)
		return box:IsShown() and anchor == bags.content and x == area.left - 3 and y == -(area.top - 3)
	end
	check(Outlines("consumables"), "the category whose place it would take is outlined")
	MouseOn(client, bags, "tradegoods")
	NextFrame(client)
	check(Outlines("tradegoods"), "the outline follows the mouse")
	equal(Titles(bags), "New, Pinned, Equipment, Consumables, Trade Goods, Quest Items, Ammo, Junk, Free", "nothing moves yet")
	LetGo(client)
	equal(Titles(bags), "New, Equipment, Consumables, Trade Goods, Pinned, Quest Items, Ammo, Junk, Free",
		"let go: down the bags, it goes after the one it is dropped on")
	check(not ghost:IsShown() and not box:IsShown(), "and the drag is over")

	DragTitle(client, bags, "junk", "consumables")
	equal(Titles(bags), "New, Equipment, Junk, Consumables, Trade Goods, Pinned, Quest Items, Ammo, Free", "up the bags, before it")
	DragTitle(client, bags, "pinned", "new")
	equal(Titles(bags), "New, Pinned, Equipment, Junk, Consumables, Trade Goods, Quest Items, Ammo, Free", "over New: first")
	DragTitle(client, bags, "equipment", "free")
	equal(Titles(bags), "New, Pinned, Junk, Consumables, Trade Goods, Quest Items, Ammo, Equipment, Free",
		"over the free space: last")
	equal(OrderKeys(ns), "sets pinned junk consumables reagents tradegoods recipes quest ammo equipment containers keys misc",
		"saved")

	-- The space after a section in its row, and below it, is the section's.
	PressTitle(client, bags, "pinned")
	local area = Section(bags, "junk").area
	MouseAt(client, bags, area.left + area.width + 6, area.top + area.height + 3)
	NextFrame(client)
	check(Outlines("junk"), "beside and below Junk")
	LetGo(client)
	equal(Titles(bags), "New, Junk, Pinned, Consumables, Trade Goods, Quest Items, Ammo, Equipment, Free", "Junk's place")
	NoErrors(client)
end)

test("a category's title dragged nowhere, or held with an item, moves nothing", function()
	local client = Start(function(_, state)
		state.saved = { characters = { ["Vedek-Doomhowl"] = { pins = { 6948 } } } }
	end)
	local state, ns, env = client.state, client.ns, client.env
	local bags = OpenBags(client)
	local start = "Pinned, Equipment, Consumables, Trade Goods, Quest Items, Ammo, Junk, Free"
	equal(Titles(bags), start, "as it starts")

	PressTitle(client, bags, "junk")
	MouseOn(client, bags, "ammo")
	NextFrame(client)
	state.mouseOver = nil -- off the items: over the header, or out of the window
	NextFrame(client)
	check(not ns.Window.dropBox:IsShown(), "away from the items nothing is outlined")
	LetGo(client)
	equal(Titles(bags), start, "let go away from the items")

	PressTitle(client, bags, "junk")
	local area = Section(bags, "junk").area
	MouseAt(client, bags, area.left + 4, area.top + 30)
	NextFrame(client)
	check(ns.Window.dragFrame:GetAlpha() == 1 and not ns.Window.dropBox:IsShown(), "over itself nothing is outlined")
	LetGo(client)
	equal(Titles(bags), start, "let go over itself")

	PressTitle(client, bags, "junk", "RightButton")
	MouseOn(client, bags, "ammo")
	NextFrame(client)
	LetGo(client)
	equal(Titles(bags), start, "the right button does not drag")

	state.cursor = 2589 -- Linen Cloth, picked up
	PressTitle(client, bags, "junk")
	MouseOn(client, bags, "ammo")
	NextFrame(client)
	LetGo(client)
	equal(Titles(bags), start, "holding an item, a press is no drag")
	local _, ammo = Section(bags, "ammo")
	Mock.Click(ammo)
	Mock.Advance(state, 0.2)
	equal(state.cursor, nil, "the item goes where it is dropped")
	equal(ns.Categories.Assigned(2589), "ammo", "into that category")
	ns.Categories.Unassign(2589)
	Mock.Advance(state, 0.2)

	PressTitle(client, bags, "junk")
	MouseOn(client, bags, "ammo")
	NextFrame(client)
	env.ToggleAllBags() -- closed while dragging
	Mock.Advance(state, 0.2)
	NextFrame(client)
	check(not ns.Window.dragFrame:IsShown() and not ns.Window.dropBox:IsShown(), "closing the bags ends the drag")
	LetGo(client)
	bags = OpenBags(client)
	equal(Titles(bags), start, "and moves nothing")
	NoErrors(client)
end)

test("stacks of the same item show as one", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 2589, count = 5 }
		state.containers[1].items[3] = { id = 2589, count = 12 }
	end)
	local ns = client.ns
	local bags = OpenBags(client)
	local records = Section(bags, "tradegoods").records
	equal(#records, 1, "one tile")
	equal(records[1].count, 37, "the total")
	equal(#records[1].stacks, 3, "three stacks")
	equal(TileFor(bags, 2589).count:GetText(), "37", "shown")
	local button = ns.Tiles.Secure.Attached(TileFor(bags, 2589))
	check(button:GetParent():GetID() == 1 and button:GetID() == 2, "using it takes the smallest stack first")
	Setting(client, "mergeStacks", false)
	equal(TileCount(bags, 2589), 3, "can be turned off")
	NoErrors(client)
end)

test("gear is never merged; potions are", function()
	local client = Start(function(_, state)
		state.containers[1].items[4] = { id = 12345 } -- a second sword
		state.containers[1].items[5] = { id = 858, count = 3 } -- potions have a spell, but no charges
	end)
	local bags = OpenBags(client)
	equal(TileCount(bags, 12345), 2, "each sword on its own")
	equal(TileCount(bags, 858), 1, "potions merged")
	equal(TileFor(bags, 858).count:GetText(), "8", "5 and 3")
	NoErrors(client)
end)

test("merged items with charges use the one with the fewest left", function()
	-- Oils made by different enchanters have different links.
	local A, B = "Player-4618-00AB97C1", "Player-4618-007DCB49"
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 20749, charges = 5, crafter = A } -- Brilliant Wizard Oil
		state.containers[1].items[3] = { id = 20749, charges = 2, crafter = B }
		state.containers[1].items[4] = { id = 20749, charges = 0 } -- kept with no charges: cannot be used
		state.containers[1].items[5] = { id = 20749, charges = 4, crafter = A }
	end)
	local state, env, ns = client.state, client.env, client.ns
	local bags = OpenBags(client)
	equal(TileCount(bags, 20749), 1, "one tile")
	local tile = TileFor(bags, 20749)
	equal(tile.count:GetText(), "4", "four oils")
	local button = ns.Tiles.Secure.Attached(tile)
	check(button:GetParent():GetID() == 1 and button:GetID() == 3, "using it uses the oil with 2 charges")
	Mock.Enter(state, button)
	local text = Plain(env.GameTooltip:Text())
	check(text:find("Charges: 0, 2, 4, 5  (the one with 2 is used first)", 1, true), "every oil's charges\n" .. text)

	-- Used down to 1 charge, it is still the one; used up, the next fewest.
	state.containers[1].items[3].charges = 1
	Mock.Fire(state, "UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 1000 + 20749)
	Mock.Advance(state, 1)
	button = ns.Tiles.Secure.Attached(TileFor(bags, 20749))
	equal(button:GetID(), 3, "still the one with the fewest")
	equal(env.KnapsackDB.characters["Vedek-Doomhowl"].bags[1].items[3].charges, 1, "recorded after the cast")
	state.containers[1].items[3] = nil
	Mock.Fire(state, "BAG_UPDATE", 1)
	Mock.Advance(state, 1)
	button = ns.Tiles.Secure.Attached(TileFor(bags, 20749))
	equal(button:GetID(), 5, "then the one with 4")
	NoErrors(client)
end)

test("other characters' items show their recorded charges", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 20749, charges = 3 }
		state.saved = Other({})
		local items = state.saved.characters["Aria-Doomhowl"].bags[0].items
		items[3] = { link = Mock.Link(20749), count = 1, quality = 1, charges = 4 }
		items[4] = { link = Mock.Link(20749), count = 1, quality = 1, charges = 1 }
		items[5] = { link = Mock.Link(20749), count = 1, quality = 1 } -- recorded before charges were
	end)
	local state, env = client.state, client.env
	equal(env.KnapsackDB.characters["Vedek-Doomhowl"].bags[1].items[2].charges, 3, "charges are recorded")
	local bags = OpenBags(client)
	bags:SetOwner("Aria-Doomhowl")
	Mock.Enter(state, TileFor(bags, 20749))
	local text = Plain(env.GameTooltip:Text())
	check(text:find("Charges: 1, 4", 1, true), "hers, merged\n" .. text)
	check(not text:find("used first", 1, true), "nothing is used from here")
	Mock.Leave(state, TileFor(bags, 20749))
	client.ns.DB.Set("mergeStacks", false)
	Refresh(client)
	for _, tile in ipairs(bags.tiles) do
		if tile.record and tile.record.charges == 4 then
			Mock.Enter(state, tile)
		end
	end
	text = Plain(env.GameTooltip:Text())
	check(text:find("4 |4Charge:Charges;", 1, true), "one of hers on its own\n" .. text)
	NoErrors(client)
end)

test("an item's key leaves out who its link was made for", function()
	local client = Start()
	local Key = client.ns.Items.Key
	equal(Key(Mock.Link(2589, nil, 31, 1487)), Key(Mock.Link(2589, nil, 32, 1490)), "another level and specialization")
	equal(Key(Mock.Link(20749, "Player-4618-00AB97C1")), Key(Mock.Link(20749, "Player-4618-007DCB49")), "another maker")
	equal(Key("|cffffffff|Hitem:2589::::::::60:1487:::::::::|h[]|h|r"), Key(Mock.Link(2589)), "a name not loaded yet")
	-- Anniversary's links have a level and no specialization.
	equal(Key("|cff1eff00|Hitem:23112::::::::70::::::::::|h[Golden Draenite]|h|r"),
		Key("|cff1eff00|Hitem:23112::::::::65::::::::::|h[Golden Draenite]|h|r"), "Anniversary")
	check(Key(Mock.Link(2589)) ~= Key(Mock.Link(4306)), "another item")
	check(Key("|cff1eff00|Hitem:12345:1900:::::::60:1487:::::::::|h[Green Sword of the Monkey]|h|r") ~= Key(Mock.Link(12345)),
		"an enchanted one")
	check(Key("|cff1eff00|Hitem:12345::::::-19:600:60:1487:::::::::|h[Green Sword of the Monkey]|h|r") ~= Key(Mock.Link(12345)),
		"another random suffix")
	NoErrors(client)
end)

test("other characters' stacks are merged too", function()
	local client = Start(function(_, state)
		state.saved = Other({})
		state.saved.characters["Aria-Doomhowl"].bags[0].items[3] = { link = Mock.Link(2589), count = 20, quality = 1 }
		-- One recorded a level earlier: its link names that level.
		state.saved.characters["Aria-Doomhowl"].bags[0].items[4] = { link = Mock.Link(2589, nil, 41), count = 3, quality = 1 }
	end)
	local bags = OpenBags(client)
	bags:SetOwner("Aria-Doomhowl")
	equal(TileCount(bags, 2589), 1, "one tile")
	equal(TileFor(bags, 2589).count:GetText(), "30", "the total")
	-- Her merged tile still shows the item's tooltip.
	Mock.Enter(client.state, TileFor(bags, 2589))
	equal(client.env.GameTooltip.item, 2589, "tooltip")
	NoErrors(client)
end)

-- A merchant too (2026-11-28): selling a merged tile sold its first stack,
-- and the next click on it sold nothing until the tile was drawn again.
test("merging stops while a merchant, mailbox, trade, auction house or bank is open", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 2589, count = 5 }
		Bank(state)
	end)
	local state = client.state
	local bags = OpenBags(client)
	equal(TileCount(bags, 2589), 1, "merged")
	for _, pair in ipairs({ { "MERCHANT_SHOW", "MERCHANT_CLOSED" }, { "MAIL_SHOW", "MAIL_CLOSED" }, { "TRADE_SHOW", "TRADE_CLOSED" }, { "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED" } }) do
		Mock.Fire(state, pair[1])
		Mock.Advance(state, 0.2)
		equal(TileCount(bags, 2589), 2, "apart: " .. pair[1])
		local button = client.ns.Tiles.Secure.Attached(TileFor(bags, 2589))
		check(button, "each stack has its own button")
		Mock.Fire(state, pair[2])
		Mock.Advance(state, 0.2)
		equal(TileCount(bags, 2589), 1, "merged again: " .. pair[2])
	end
	VisitBank(client)
	equal(TileCount(bags, 2589), 2, "apart at the bank")
	LeaveBank(client)
	check(bags:IsShown(), "the player's own bags stay open")
	equal(TileCount(bags, 2589), 1, "merged after it")
	NoErrors(client)
end)

test("only the mailbox's send page stops merging", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 2589, count = 5 }
	end)
	local state, env = client.state, client.env
	local send = env.CreateFrame("Frame", "SendMailFrame", env.UIParent)
	send:Hide()
	local bags = OpenBags(client)
	Mock.Fire(state, "MAIL_SHOW")
	Mock.Advance(state, 0.2)
	equal(TileCount(bags, 2589), 1, "the inbox does not")
	send:Show()
	Mock.Advance(state, 0.2)
	equal(TileCount(bags, 2589), 2, "the send page does")
	send:Hide()
	Mock.Advance(state, 0.2)
	equal(TileCount(bags, 2589), 1, "back to the inbox")
	NoErrors(client)
end)

test("a merged tile glows for any new stack, and hovering clears them all", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 2589, count = 5 }
		state.containers[0].items[2].new = true -- the stack of 20, not the one under the tile
	end)
	local state = client.state
	local bags = OpenBags(client)
	local tile = TileFor(bags, 2589)
	check(tile.glow:IsShown(), "glows")
	Mock.Enter(state, client.ns.Tiles.Secure.Attached(tile))
	check(not state.containers[0].items[2].new, "every stack is seen")
	client.ns.bags:Refresh()
	check(not TileFor(bags, 2589).glow:IsShown(), "and stays that way")
	NoErrors(client)
end)

test("combine stacks fills up partial stacks", function()
	local client = Start(function(_, state)
		state.containers[0].items[2].count = 7 -- Linen Cloth 7 + 8 + 16
		state.containers[1].items[2] = { id = 2589, count = 8 }
		state.containers[1].items[3] = { id = 2589, count = 16 }
		state.containers[1].items[4] = { id = 4306, count = 15 } -- Silk Cloth 15 + 12
		state.containers[1].items[5] = { id = 4306, count = 12 }
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	Mock.Click(bags.combineButton)
	check(not bags.combineButton:IsEnabled(), "the button waits while it runs")
	Settle(client)
	equal(Stacks(state, 2589), "11,20", "Linen Cloth")
	equal(Stacks(state, 4306), "7,20", "Silk Cloth")
	check(not ns.Stack.Running(), "done")
	check(bags.combineButton:IsEnabled(), "the button is back")
	check(state.chat[#state.chat]:find("Stacks combined", 1, true), "says so")
	equal(state.cursor, nil, "nothing left on the cursor")
	NoErrors(client)
end)

test("combine stacks: nothing to do, combat, stacks that will not go together", function()
	local client = Start()
	local state, ns = client.state, client.ns
	ns.Stack.Start("bags")
	check(state.chat[#state.chat]:find("No stacks to combine", 1, true), "nothing to do")
	equal(#state.moves, 0, "no moves")

	state.containers[0].items[10] = { id = 2589, count = 7, bound = true }
	state.containers[1].items[2] = { id = 2589, count = 8 }
	state.combat = true
	ns.Stack.Start("bags")
	check(not ns.Stack.Running(), "not in combat")
	check(state.chat[#state.chat]:find("combat", 1, true), "says why")
	equal(#state.moves, 0, "nothing moved")
	state.combat = false

	-- Soulbound and unbound stacks never go together (they would only swap
	-- places), so they are left alone.
	ns.Stack.Start("bags")
	Settle(client)
	check(not ns.Stack.Running(), "finished")
	equal(#state.moves, 0, "not even tried")
	check(state.chat[#state.chat]:find("No stacks to combine", 1, true), "nothing to combine")
	NoErrors(client)
end)

test("combine stacks in the bank, at the bank", function()
	local client = Start(function(_, state)
		Bank(state)
		state.containers[7].items[4] = { id = 4306, count = 5 }
		state.containers[7].items[5] = { id = 4306, count = 6 }
	end)
	local state, ns = client.state, client.ns
	ns.Stack.Start("bank")
	check(state.chat[#state.chat]:find("at the bank", 1, true), "not away from it")
	VisitBank(client)
	check(ns.bank.combineButton:IsShown(), "a button at the bank")
	Mock.Click(ns.bank.combineButton)
	Settle(client)
	equal(Stacks(state, 4306), "11,20", "Silk Cloth in the bank")
	LeaveBank(client)
	ns.ToggleBank()
	check(not ns.bank.combineButton:IsShown(), "no button away from the bank")
	NoErrors(client)
end)

test("shift-clicking the bank's broom fills its partial stacks from the bags", function()
	local client = Start(function(_, state)
		Bank(state) -- Silk Cloth 20 (full) and Elemental Water 5 in tab one, Sharp Claw 2 in tab two
		state.containers[1].items[2] = { id = 7070, count = 3 }
		state.containers[1].items[3] = { id = 7070, count = 20 }
		state.containers[1].items[4] = { id = 7070, count = 2, bound = true } -- never goes onto unbound water
		state.containers[1].items[5] = { id = 4306, count = 4 } -- the bank's silk is full already
	end)
	local state, ns = client.state, client.ns
	VisitBank(client)
	check(ns.bank.combineButton.tipText:find("Shift-click", 1, true), "the tooltip says how")
	state.shift = true
	Mock.Click(ns.bank.combineButton)
	state.shift = false
	Settle(client)
	check(not ns.Stack.Running(), "done")
	equal(state.containers[6].items[2].count, 20, "the bank's water is full")
	equal(Stacks(state, 7070), "2,8,20", "the bags' smallest water went first; the soulbound water stayed")
	equal(state.containers[1].items[2], nil, "a bag slot freed")
	equal(Stacks(state, 5635), "5", "the bank's claws took the bags' claws")
	equal(state.containers[0].items[4], nil, "none left in the bags")
	equal(state.containers[1].items[5].count, 4, "silk stays: nothing to fill")
	check(state.chat[#state.chat]:find("Filled up stacks in the bank from the bags", 1, true), "says so: " .. state.chat[#state.chat])
	equal(state.cursor, nil, "nothing left on the cursor")
	NoErrors(client)
end)

test("shift-clicking the bags' broom at the bank fills them from the bank", function()
	local client = Start(function(_, state)
		Bank(state)
		state.containers[6].items[4] = { id = 858, count = 7 } -- Lesser Healing Potions; the bags have 5
		state.containers[6].items[5] = { id = 858, count = 12 }
		state.containers[1].items[2] = { id = 4306, count = 3 } -- silk: the bags' partial stacks
		state.containers[1].items[3] = { id = 4306, count = 4 }
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	state.shift = true
	Mock.Click(bags.combineButton)
	check(state.chat[#state.chat]:find("at the bank", 1, true), "only at the bank: " .. state.chat[#state.chat])
	equal(#state.moves, 0, "nothing moved away from it")
	VisitBank(client)
	Mock.Click(bags.combineButton)
	state.shift = false
	Settle(client)
	equal(state.containers[0].items[3].count, 20, "the bags' potions are full")
	equal(Stacks(state, 858), "4,20", "the bank's smaller stack went first")
	-- The bags' silk (3 and 4) is filled from the bank's full stack of 20.
	equal(Stacks(state, 4306), "7,20", "the bags' silk filled up")
	equal(state.containers[6].items[1], nil, "all of the bank's silk went")
	equal(Stacks(state, 5635), "5", "the bags' claws took the bank's")
	check(state.chat[#state.chat]:find("Filled up stacks in the bags from the bank", 1, true), "says so: " .. state.chat[#state.chat])
	NoErrors(client)
end)

test("pointing at the gold lists every character's gold", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local bags = OpenBags(client)
	local tip = client.env.GameTooltip
	Mock.Enter(client.state, bags.moneyButton)
	check(tip:IsShown(), "tooltip")
	local text = Plain(tip:Text())
	check(text:find("Vedek | 12g 34s 56c", 1, true), "mine\n" .. text)
	check(text:find("Aria | 5g 0s 0c", 1, true), "hers\n" .. text)
	check(text:find("Total | 17g 34s 56c", 1, true), "total\n" .. text)
	check((text:find("Vedek", 1, true) or 99) < (text:find("Aria", 1, true) or 0), "most first")
	Mock.Leave(client.state, bags.moneyButton)
	check(not tip:IsShown(), "hidden again")
	NoErrors(client)
end)

test("charges and other tooltip lines are recognised", function()
	local client = Start()
	local C = client.ns.C
	local charges = C.FormatPatterns("%d |4Charge:Charges;")
	equal(#charges, 2, "one pattern per form")
	check(C.MatchesAny("5 Charges", charges), "5 Charges")
	check(C.MatchesAny("1 Charge", charges), "1 Charge")
	equal(C.MatchNumber("12 Charges", charges), 12, "the number")
	equal(C.MatchNumber("1 Charge", charges), 1, "one")
	equal(C.MatchNumber("Charges", charges), nil, "no number")
	-- Tooltip data may hold the text as drawn, or as the game keeps it.
	local ChargesIn = client.ns.Items.ChargesIn
	equal(ChargesIn("4 Charges"), 4, "as drawn")
	equal(ChargesIn("1 Charge"), 1, "one, as drawn")
	equal(ChargesIn("4 |4Charge:Charges;"), 4, "before drawing")
	equal(ChargesIn("1 |4Charge:Charges;"), 1, "one, before drawing")
	equal(ChargesIn("|cffffffff5 |4Charge:Charges;|r"), 5, "with a color code")
	equal(ChargesIn("|cnIQ1:3 Charges|r"), 3, "with a named color")
	equal(ChargesIn("No charges"), 0, "none left")
	equal(ChargesIn("Use: Increases spell damage by up to 8."), nil, "other lines")
	equal(ChargesIn("20 Slot Bag"), nil, "bag sizes")
	check(not C.MatchesAny("10 Armor", charges), "not other numbers")
	check(not C.MatchesAny("20 Slot Bag", charges), "not bag sizes")
	check(C.MatchesAny("Durability 0 / 45", C.FormatPatterns("Durability %d / %d")), "durability")
	check(C.MatchesAny("Costs 5% more", C.FormatPatterns("Costs %d%% more")), "a literal percent")
	NoErrors(client)
end)

test("charges are read once the item has loaded", function()
	local client = Start(function(_, state)
		state.unloaded[20749] = true
		state.containers[1].items[2] = { id = 20749, charges = 3 }
	end)
	local state, env = client.state, client.env
	local saved = env.KnapsackDB.characters["Vedek-Doomhowl"].bags[1].items[2]
	equal(saved.charges, nil, "not before")
	check(state.requested[20749], "the item was asked for")
	state.unloaded[20749] = nil
	Mock.Fire(state, "GET_ITEM_INFO_RECEIVED", 20749, true)
	Mock.Advance(state, 1)
	saved = env.KnapsackDB.characters["Vedek-Doomhowl"].bags[1].items[2]
	equal(saved.charges, 3, "recorded once it has loaded")
	NoErrors(client)
end)

test("an item the server does not have is not asked for again and again", function()
	local client = Start(function(_, state)
		state.unloaded[9999] = true
		state.containers[0].items[10] = { id = 9999 }
	end)
	local state = client.state
	local asked = 0
	local request = client.env.C_Item.RequestLoadItemDataByID
	client.env.C_Item.RequestLoadItemDataByID = function(id)
		asked = asked + 1
		request(id)
	end
	Mock.Fire(state, "GET_ITEM_INFO_RECEIVED", 9999, false)
	Mock.Advance(state, 1)
	Mock.Fire(state, "BAG_UPDATE", 0)
	Mock.Advance(state, 1)
	equal(asked, 0, "given up on")
	NoErrors(client)
end)

test("/knapsack charges shows what the game gives and what is read from it", function()
	local client = Start(function(_, state)
		state.containers[1].items[2] = { id = 20749, charges = 4 }
	end)
	local state = client.state
	client.env.SlashCmdList.KNAPSACK("charges")
	local line = state.chat[#state.chat]
	check(line:find("1/2", 1, true), "the slot: " .. line)
	check(line:find("||4Charge:Charges;", 1, true), "the line as given, escape codes shown: " .. line)
	check(line:find("= 4", 1, true), "what is read: " .. line)
	client.state.containers[1].items[2] = nil
	client.env.SlashCmdList.KNAPSACK("charges")
	check(state.chat[#state.chat]:find("No item", 1, true), "says when there is none")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Binding, and finding an item anywhere
--------------------------------------------------------------------------------

test("a category of Bind on Equip items that are not bound yet", function()
	local client = Start(function(_, state)
		state.containers[1].items[4] = { id = 12345, bound = true } -- a second sword, worn once
		state.containers[1].items[5] = { id = 10205 } -- plate, Bind on Equip
	end)
	local ns = client.ns
	local boe = ns.Categories.AddCustom("BoE", { bind = "boe" })
	local bags = OpenBags(client)
	equal(Names(Section(bags, boe).records), "Green Sword of the Monkey, Thick Plate Helm", "the unbound Bind on Equip gear")
	equal(Names(Section(bags, "equipment").records), "Green Sword of the Monkey", "the bound sword stays with the rest")
	equal(client.env.KnapsackDB.characters["Vedek-Doomhowl"].bags[1].items[4].bound, true, "soulbound is recorded")
	-- The other binding choices are rules too.
	ns.Categories.SetRules(boe, { bind = "bound" })
	Mock.Advance(client.state, 0.2)
	equal(Names(Section(bags, boe).records), "Green Sword of the Monkey", "only the soulbound sword")
	NoErrors(client)
end)

local function WithGuild(state)
	state.saved = Other({})
	state.saved.guilds = {
		["Knights-Doomhowl"] = { name = "Knights", time = 1790000000, tabs = { { name = "Mats", items = { [3] = { link = Mock.Link(2589), count = 200 } } } } },
	}
	state.saved.characters["Aria-Doomhowl"].mail = {
		time = 1790000000,
		mails = { { sender = "Vedek", expires = 1790000000 + 86400 * 10, returns = true, items = { { link = Mock.Link(2589), count = 5 } } } },
	}
end

test("Find searches every character, the mail and the guild vaults", function()
	local client = Start(function(_, state)
		WithGuild(state)
	end)
	local state, env, ns = client.state, client.env, client.ns
	env.SlashCmdList.KNAPSACK("find Linen")
	Mock.Advance(state, 0.5)
	local find = ns.find
	check(find:IsShown(), "the Find window")
	local titles = {}
	for i, title in ipairs(find.titles) do
		titles[i] = Plain(title.section.title)
	end
	equal(table.concat(titles, "; "), "Vedek: bags; Aria: bags; Aria: bank; Aria: mail; Knights: guild vault", "every place with Linen Cloth, mine first")
	equal(find.footer:GetText(), "272 found in 5 places", "how many in all")
	local tile = TileFor(find, 2589)
	Mock.Enter(state, tile)
	check(Plain(env.GameTooltip:Text()):find("Aria | 52 (bags 7, bank 40, mail 5)", 1, true), "the tooltip says where the rest is")

	find.searchBox:SetText("zzz")
	Mock.Advance(state, 0.5)
	check(find.message:IsShown() and find.message:GetText():find("zzz", 1, true), "says when nothing has that name")
	find.searchBox:SetText("l")
	Mock.Advance(state, 0.5)
	equal(#find.tiles, 0, "one letter is not searched")
	NoErrors(client)
end)

test("the magnifier in the bags finds what the bags are searching for", function()
	local client = Start(function(_, state)
		WithGuild(state)
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	bags.searchBox:SetText("cloth")
	Mock.Click(bags.findButton)
	Mock.Advance(state, 0.5)
	check(ns.find:IsShown(), "opens Find")
	equal(ns.find.searchBox:GetText(), "cloth", "with the same text")
	check(TileFor(ns.find, 2589), "and the results")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Search keywords, trade marks, new items, moving a category
--------------------------------------------------------------------------------

-- Names of the items whose tiles are not dimmed.
local function Lit(window)
	local names = {}
	for _, tile in ipairs(window.tiles) do
		if tile.record and tile:GetAlpha() == 1 then
			names[#names + 1] = tile.record.info.name
		end
	end
	table.sort(names)
	return table.concat(names, ", ")
end

test("search keywords", function()
	local client = Start(function(_, state)
		state.containers[1].items[4] = { id = 12345, bound = true } -- a sword worn once
	end)
	local bags = OpenBags(client)
	local function Search(text)
		bags.searchBox:SetText(text)
		return Lit(bags)
	end
	equal(Search("boe"), "Green Sword of the Monkey", "boe: the sword not bound yet, not the worn one")
	equal(Search("soulbound"), "Green Sword of the Monkey", "soulbound: the worn one")
	equal(Search("junk"), "Battered Buckler, Rabbit's Foot, Ruined Pelt, Sharp Claw", "junk")
	equal(Search("ilvl>20"), "Green Sword of the Monkey, Green Sword of the Monkey", "item level")
	equal(Search("ilvl<10 gear"), "Battered Buckler", "item level and gear")
	equal(Search("linen cloth"), "Linen Cloth", "several words")
	check(not Search("!junk"):find("Pelt", 1, true), "! turns a word around")
	equal(Search("#linen"), "", "# means a keyword, and linen is not one")
	equal(Search("epic"), "", "no epics")
	equal(Search(""), Lit(bags), "nothing typed: everything")
	NoErrors(client)
end)

test("Find understands the keywords too", function()
	local client = Start(function(_, state)
		WithGuild(state)
	end)
	client.ns.OpenFind("boe")
	Mock.Advance(client.state, 0.5)
	check(TileFor(client.ns.find, 12345), "the unbound sword")
	equal(TileFor(client.ns.find, 2589), nil, "no cloth")
	NoErrors(client)
end)

-- The Find window's places, in order, without colors.
local function FindPlaces(find)
	local titles = {}
	for i, title in ipairs(find.titles) do
		titles[i] = Plain(title.section.title)
	end
	return table.concat(titles, "; ")
end

-- The names of the items Find shows in one place, or nil if it shows none.
local function FoundIn(find, place)
	for _, title in ipairs(find.titles) do
		if Plain(title.section.title) == place then
			return Names(title.section.records)
		end
	end
	return nil
end

-- User request (2026-11-23): Find should show the gear that is equipped too.
test("Find shows the gear each character has on", function()
	local client = Start(function(_, state)
		state.equipped[1] = { id = 10205 } -- the helm, on at login
		state.equipped[18] = { id = 2512, count = 150 } -- a stack in the ranged slot (throwing weapons)
		state.saved = Other({})
		state.saved.characters["Aria-Doomhowl"].equipped = { [16] = { link = Mock.Link(1411), count = 1, quality = 0 } }
	end)
	local state, ns = client.state, client.ns
	local char = client.env.KnapsackDB.characters["Vedek-Doomhowl"]
	check(char.equipped[1] and char.equipped[1].link:find("Thick Plate Helm", 1, true) and char.equippedTime, "recorded at login")
	equal(char.equipped[18].count, 150, "with a stack's count")
	equal(char.equipped[1].quality, 2, "and the quality")

	ns.OpenFind("helm")
	Mock.Advance(state, 0.5)
	local find = ns.find
	equal(FindPlaces(find), "Vedek: equipped", "where the helm is")
	find.searchBox:SetText("staff")
	Mock.Advance(state, 0.5)
	equal(FindPlaces(find), "Aria: equipped", "Aria's staff, as recorded when she last played")
	find.searchBox:SetText("arrow")
	Mock.Advance(state, 0.5)
	equal(FindPlaces(find), "Vedek: equipped; Vedek: bags", "what a character has on comes before its bags")
	equal(find.footer:GetText(), "350 found in 2 places", "the stack counted")

	-- The sword put on while Find is open: it goes from the bags to the gear.
	find.searchBox:SetText("monkey")
	Mock.Advance(state, 0.5)
	equal(FindPlaces(find), "Vedek: bags", "the sword in the bags")
	Mock.Equip(state, 0, 8, 16)
	Mock.Advance(state, 0.5)
	equal(FindPlaces(find), "Vedek: equipped", "the sword put on")
	check(char.equipped[16] and char.equipped[16].link:find("Monkey", 1, true), "and recorded")

	-- A helm destroyed while worn changes the gear and nothing in the bags.
	find.searchBox:SetText("helm")
	Mock.Advance(state, 0.5)
	state.equipped[1] = nil
	Mock.Fire(state, "PLAYER_EQUIPMENT_CHANGED", 1, false)
	Mock.Advance(state, 0.5)
	check(find.message:IsShown() and find.message:GetText():find("helm", 1, true), "the helm is gone from Find")
	equal(char.equipped[1], nil, "and from the record")
	NoErrors(client)
end)

test("Find: gear that is on is worn, and bound if it binds", function()
	local function Client(noIsBound)
		return Start(function(env, state)
			state.containers[0].items[8] = nil
			state.equipped[16] = { id = 12345 } -- Bind on Equip: putting it on bound it
			state.equipped[4] = { id = 16060 } -- a shirt that never binds
			if noIsBound then
				env.C_Item.IsBound = nil
			end
		end)
	end
	local client = Client()
	local function Search(text)
		client.ns.OpenFind(text)
		Mock.Advance(client.state, 0.5)
		return FoundIn(client.ns.find, "Vedek: equipped") or ""
	end
	equal(Search("boe"), "", "no BoE on the sword that was put on")
	equal(Search("soulbound"), "Green Sword of the Monkey", "it is soulbound")
	equal(Search("tradable"), "Common White Shirt", "the shirt is not")
	local worn = Search("worn")
	check(worn:find("Monkey", 1, true) and worn:find("Shirt", 1, true), "all of it is worn: " .. worn)
	equal(Search("unworn"), "", "none of it unworn")
	NoErrors(client)

	-- A client that cannot say counts gear that is on as bound.
	client = Client(true)
	local bound = Search("soulbound")
	check(bound:find("Monkey", 1, true) and bound:find("Shirt", 1, true), "both bound: " .. bound)
	NoErrors(client)
end)

test("the gear is not recorded while leaving the world", function()
	local client = Start(function(_, state)
		state.equipped[1] = { id = 10205 }
	end)
	local state = client.state
	local char = client.env.KnapsackDB.characters["Vedek-Doomhowl"]
	Mock.Fire(state, "PLAYER_LEAVING_WORLD")
	state.equipped[1] = nil -- on the way out, the client may empty everything
	Mock.Fire(state, "PLAYER_EQUIPMENT_CHANGED", 1, false)
	Mock.Advance(state, 0.5)
	check(char.equipped[1], "the helm still recorded")
	NoErrors(client)
end)

test("items that can still be traded say BoE", function()
	local client = Start(function(_, state)
		state.containers[1].items[4] = { id = 12345, bound = true }
	end)
	local bags = OpenBags(client)
	local unbound, bound
	for _, tile in ipairs(bags.tiles) do
		if tile.record and tile.record.itemID == 12345 then
			if tile.record.bound then
				bound = tile
			else
				unbound = tile
			end
		end
	end
	equal(unbound.value:GetText(), "BoE", "not bound yet")
	equal(bound.value:GetText(), "", "soulbound")
	equal(TileFor(bags, 2589).value:GetText(), "", "cloth never binds")
	Setting(client, "bindMarker", false)
	equal(TileFor(bags, 12345).value:GetText(), "", "can be turned off")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Sorting by price
--------------------------------------------------------------------------------

-- Trade goods: Linen Cloth 20 x 13c = 260c, Silk Cloth 1 + 2 (merged) x 150c =
-- 450c, Elemental Water 1 x 100c.
local function Goods(_, state)
	state.containers[1].items[2] = { id = 4306, count = 1 }
	state.containers[1].items[3] = { id = 4306, count = 2 }
	state.containers[1].items[4] = { id = 7070, count = 1 }
end

test("sorting by price: what a whole stack sells for, most or least first", function()
	local client = Start(Goods)
	local bags = OpenBags(client)
	equal(Names(Section(bags, "tradegoods").records), "Elemental Water, Linen Cloth, Silk Cloth", "by quality")
	Setting(client, "sortMode", "priceHigh")
	equal(Names(Section(bags, "tradegoods").records), "Silk Cloth, Linen Cloth, Elemental Water", "most valuable first, merged stacks whole")
	Setting(client, "sortMode", "priceLow")
	equal(Names(Section(bags, "tradegoods").records), "Elemental Water, Linen Cloth, Silk Cloth", "least valuable first")
	Setting(client, "mergeStacks", false)
	equal(Names(Section(bags, "tradegoods").records), "Elemental Water, Silk Cloth, Linen Cloth, Silk Cloth", "stack by stack: 100, 150, 260, 300")
	NoErrors(client)
end)

test("sorting by auction price: Auctionator's, else the vendor price", function()
	local asked
	local client = Start(function(env, state)
		Goods(env, state)
		env.Auctionator = { API = { v1 = {
			GetAuctionPriceByItemLink = function(caller, link)
				asked = caller
				local id = tonumber(link:match("item:(%d+)"))
				if id == 2589 then
					return 1 -- Linen Cloth: 1c each on the auction house
				elseif id == 4306 then
					return 400
				end
				return nil -- Elemental Water: no auction price known
			end,
		} } }
		state.saved = { settings = { sortMode = "priceHigh", priceSource = "auction" } }
	end)
	local bags = OpenBags(client)
	equal(Names(Section(bags, "tradegoods").records), "Silk Cloth, Elemental Water, Linen Cloth", "silk 1200, water 100 (vendor), linen 20")
	equal(asked, "Knapsack", "Auctionator is told who asks")
	Setting(client, "priceSource", "vendor")
	equal(Names(Section(bags, "tradegoods").records), "Silk Cloth, Linen Cloth, Elemental Water", "vendor prices again")
	NoErrors(client)
end)

test("sorting by auction price: TradeSkillMaster's market value", function()
	local sources = {}
	local client = Start(function(env, state)
		Goods(env, state)
		env.TSM_API = {
			ToItemString = function(link)
				return "i:" .. link:match("item:(%d+)")
			end,
			GetCustomPriceValue = function(source, itemString)
				sources[#sources + 1] = source
				return itemString == "i:7070" and 9999 or nil
			end,
		}
		state.saved = { settings = { sortMode = "priceHigh", priceSource = "auction" } }
	end)
	local bags = OpenBags(client)
	equal(Names(Section(bags, "tradegoods").records), "Elemental Water, Silk Cloth, Linen Cloth", "water at its market value first")
	equal(sources[1], "DBMarket", "the market value")
	equal(client.ns.Items.AuctionSource(), "TradeSkillMaster", "named in the options")
	NoErrors(client)
end)

test("sorting by price: each item shows its price, each title its total", function()
	local client = Start(function(env, state)
		Goods(env, state)
		state.containers[1].items[6] = { id = 17029, count = 2, new = true } -- Sacred Candles, 37c each
		state.saved = { settings = { sortMode = "priceHigh" } }
	end)
	local bags = OpenBags(client)
	equal(Section(bags, "new").money, 74, "the New section has its total")
	equal(Plain(TileFor(bags, 17029).value:GetText()), "74c", "and its items their prices")
	local goods, title = Section(bags, "tradegoods")
	equal(Plain(TileFor(bags, 4306).value:GetText()), "4s", "silk: 3 x 150c, merged")
	equal(Plain(TileFor(bags, 2589).value:GetText()), "2s", "linen: 20 x 13c")
	equal(Plain(TileFor(bags, 7070).value:GetText()), "1s", "water")
	equal(goods.money, 810, "what the trade goods are worth together")
	check(title.text:GetText():find("0g 8s 10c", 1, true), "in the title: " .. tostring(title.text:GetText()))
	equal(Section(bags, "consumables").money, 29, "potions 25c and bread 4c")
	equal(TileFor(bags, 6948).value:GetText(), "", "no price on what sells for nothing")
	local _, misc = Section(bags, "misc")
	check(not misc.text:GetText():find("0g", 1, true), "nor a total of nothing: " .. misc.text:GetText())
	equal(Section(bags, "junk").money, 178, "junk keeps its vendor value")
	-- The sword's price takes the corner of its BoE mark, which moves up.
	local sword = TileFor(bags, 12345)
	equal(Plain(sword.value:GetText()), "10s", "the sword's price")
	equal(sword.bind:GetText(), "BoE", "BoE")
	equal((sword.bind:GetPoint(1)), "TOPRIGHT", "top right")

	Setting(client, "priceText", false)
	equal(TileFor(bags, 2589).value:GetText(), "", "prices can be hidden")
	equal(TileFor(bags, 12345).value:GetText(), "BoE", "BoE back in its corner")
	equal(TileFor(bags, 12345).bind:GetText(), "", "and only there")
	equal(Section(bags, "tradegoods").money, 810, "the totals stay")

	Setting(client, "priceText", true)
	Setting(client, "sortMode", "quality")
	equal(TileFor(bags, 2589).value:GetText(), "", "no prices when not sorting by price")
	equal(Section(bags, "tradegoods").money, nil, "nor totals")
	equal(Section(bags, "junk").money, 178, "but junk's")
	NoErrors(client)
end)

test("sorting by price: BoE goes beside a quest mark", function()
	local client = Start(function(_, state)
		-- A BoE sword that starts a quest.
		state.containers[1].items[5] = { id = 12345, quest = true, questID = 124, questActive = false }
		state.saved = { settings = { sortMode = "priceHigh" } }
	end)
	local bags = OpenBags(client)
	local starter
	for _, tile in ipairs(bags.tiles) do
		if tile.record and tile.record.itemID == 12345 and tile.record.questStarter then
			starter = tile
		end
	end
	check(starter and starter.quest:IsShown(), "the quest mark")
	equal(starter.bind:GetText(), "BoE", "BoE")
	local _, relativeTo, relativePoint = starter.bind:GetPoint(1)
	check(relativeTo == starter.quest and relativePoint == "TOPLEFT", "beside the quest mark")
	NoErrors(client)
end)

test("sorting by auction price: the price used is shown; the tooltip says when it is the vendor's", function()
	local client = Start(function(env, state)
		Goods(env, state)
		env.Auctionator = { API = { v1 = {
			GetAuctionPriceByItemLink = function(_, link)
				local id = tonumber(link:match("item:(%d+)"))
				if id == 2589 then
					return 1 -- Linen Cloth
				elseif id == 4306 then
					return 400 -- Silk Cloth
				elseif id == 5635 then
					return 1000 -- Sharp Claw, junk
				end
				return nil -- Elemental Water: none known
			end,
		} } }
		state.saved = { settings = { sortMode = "priceHigh", priceSource = "auction" } }
	end)
	local state, env, ns = client.state, client.env, client.ns
	local bags = OpenBags(client)
	equal(Plain(TileFor(bags, 4306).value:GetText()), "12s", "silk at auction: 3 x 400c")
	equal(Plain(TileFor(bags, 2589).value:GetText()), "20c", "linen at auction: 20 x 1c")
	equal(Plain(TileFor(bags, 7070).value:GetText()), "1s", "water at its vendor price")
	equal(Section(bags, "tradegoods").money, 1320, "the total of the prices used")
	local function Tooltip(id)
		Mock.Enter(state, ns.Tiles.Secure.Attached(TileFor(bags, id)))
		return Plain(env.GameTooltip:Text())
	end
	check(Tooltip(7070):find("Sorted by its vendor price: Auctionator has no auction price for it.", 1, true), "the water's tooltip says why: " .. Tooltip(7070))
	check(not Tooltip(4306):find("Sorted by", 1, true), "the silk's says nothing")

	-- Junk keeps its vendor value, unless it is sorted by price too.
	equal(Plain(TileFor(bags, 5635).value:GetText()), "1s", "junk: its vendor value, 3 x 35c")
	check(not Tooltip(4865):find("Sorted by", 1, true), "junk sorted by vendor value says nothing, auction price or not")
	Setting(client, "junkByValue", false)
	equal(Plain(TileFor(bags, 5635).value:GetText()), "30s", "junk sorted by price: its auction price")
	equal(Section(bags, "junk").money, 3000 + 50 + 20 + 3, "and the total of the prices used")

	Setting(client, "priceSource", "vendor")
	check(not Tooltip(7070):find("Sorted by", 1, true), "sorting by vendor price says nothing")

	-- No auction addon at all.
	local other = Start(function(_, otherState)
		otherState.saved = { settings = { sortMode = "priceHigh", priceSource = "auction" } }
	end)
	local otherBags = OpenBags(other)
	Mock.Enter(other.state, other.ns.Tiles.Secure.Attached(TileFor(otherBags, 2589)))
	check(Plain(other.env.GameTooltip:Text()):find("Sorted by its vendor price: no auction addon is installed.", 1, true), "says there is none")
	equal(Plain(TileFor(otherBags, 2589).value:GetText()), "2s", "and shows the vendor price")
	NoErrors(client)
	NoErrors(other)
end)

test("sorting by price: totals follow what is left while the bags stay open", function()
	local client = Start(function(env, state)
		Goods(env, state)
		state.saved = { settings = { sortMode = "priceHigh" } }
	end)
	local bags = OpenBags(client)
	equal(Section(bags, "tradegoods").money, 810, "before")
	Remove(client, 0, 2) -- the linen, sold
	local goods, title = Section(bags, "tradegoods")
	equal(Names(goods.records), "Silk Cloth, -, Elemental Water", "its place stays")
	equal(goods.money, 550, "the total of what is left")
	check(title.text:GetText():find("0g 5s 50c", 1, true), "in the title: " .. tostring(title.text:GetText()))
	-- Loot lands on the water: new now, but it stays, and counts, in its place.
	Put(client, 1, 4, { id = 7070, count = 3, new = true })
	goods = Section(bags, "tradegoods")
	equal(Names(goods.records), "Silk Cloth, -, Elemental Water", "the water stays put")
	equal(goods.money, 750, "silk 450c and water now 300c")
	Put(client, 0, 12, { id = 17029, count = 2 }) -- two Sacred Candles, 37c each
	local arrived = Section(bags, "arrived")
	equal(Names(arrived.records), "Sacred Candle", "just added")
	equal(arrived.money, 74, "with a total too")
	equal(Plain(TileFor(bags, 17029).value:GetText()), "74c", "and its price")
	-- The sword, with its price and BoE mark, sold: its gap shows neither.
	Remove(client, 0, 8)
	for _, tile in ipairs(bags.tiles) do
		if tile.gap or tile.free then
			equal(tile.bind:GetText(), "", "no BoE on an empty place")
			equal(tile.value:GetText(), "", "nor a price")
		end
	end
	NoErrors(client)
end)

test("Find shows prices and each place's total while sorting by price", function()
	local client = Start(function(_, state)
		state.saved = Other({ settings = { sortMode = "priceHigh" } })
	end)
	local state, env, ns = client.state, client.env, client.ns
	env.SlashCmdList.KNAPSACK("find Linen")
	Mock.Advance(state, 0.5)
	local find = ns.find
	local places = {}
	for i, title in ipairs(find.titles) do
		places[i] = Plain(title.section.title) .. " " .. tostring(title.section.money)
	end
	equal(table.concat(places, "; "), "Vedek: bags 260; Aria: bags 91; Aria: bank 520", "each place's linen")
	equal(Plain(TileFor(find, 2589).value:GetText()), "2s", "with its price")
	NoErrors(client)
end)

test("short money: thousands of gold fit the corner", function()
	local C = Start().ns.C
	equal(Plain(C.ShortMoney(9999999)), "999g", "999 gold")
	equal(Plain(C.ShortMoney(10000000)), "1k", "1000 gold")
	equal(Plain(C.ShortMoney(15990000)), "1.5k", "1599 gold, never rounded up")
	equal(Plain(C.ShortMoney(123450000)), "12k", "12345 gold")
	equal(Plain(C.ShortMoney(150)), "1s", "silver")
end)

--------------------------------------------------------------------------------
-- Gear the character has worn
--------------------------------------------------------------------------------

local function WornTiles(window)
	local names = {}
	for _, tile in ipairs(window.tiles) do
		if tile.record and tile.worn:IsShown() then
			names[#names + 1] = tile.record.info.name
		end
	end
	table.sort(names)
	return table.concat(names, ", ")
end

test("gear the character has worn is marked; gear it only picked up is not", function()
	local client = Start(function(_, state)
		state.containers[1].items[5] = { id = 10205 } -- a helm, picked up
		state.containers[1].items[6] = { id = 12345 } -- a second green sword, never worn
	end)
	local state, env, ns = client.state, client.env, client.ns
	local bags = OpenBags(client)
	equal(WornTiles(bags), "", "nothing worn yet")

	-- The first sword goes on and comes off again.
	Mock.Equip(state, 0, 8, 16)
	Mock.Advance(state, 0.5)
	Mock.Unequip(state, 16, 0, 8)
	Mock.Advance(state, 0.5)
	equal(WornTiles(bags), "Green Sword of the Monkey", "the sword it wore")
	local swords = 0
	for _, tile in ipairs(bags.tiles) do
		if tile.record and tile.record.itemID == 12345 then
			swords = swords + 1
		end
	end
	equal(swords, 2, "two swords, told apart: the other was never worn")
	check(env.KnapsackDB.characters["Vedek-Doomhowl"].bags[0].items[8].worn, "recorded, for other characters to see")
	check(next(env.KnapsackDB.characters["Vedek-Doomhowl"].worn), "the worn gear is remembered")

	-- Its tooltip says what the check means.
	local worn
	for _, tile in ipairs(bags.tiles) do
		if tile.worn:IsShown() then
			worn = tile
		end
	end
	Mock.Enter(state, ns.Tiles.Secure.Attached(worn))
	check(Plain(env.GameTooltip:Text()):find("You have worn this.", 1, true), "tooltip: " .. Plain(env.GameTooltip:Text()))

	-- Search keywords.
	bags:SetSearch("worn")
	equal(Lit(bags), "Green Sword of the Monkey", "worn")
	bags:SetSearch("unworn")
	equal(Lit(bags), "Battered Buckler, Green Sword of the Monkey, Thick Plate Helm", "gear never worn: the other sword, the helm and the grey shield")
	bags:SetSearch("")

	-- A category for gear to get rid of.
	local key = ns.Categories.AddCustom("Gear to sell", { worn = "unworn" })
	Mock.Advance(state, 0.2)
	equal(Names(Section(bags, key).records), "Green Sword of the Monkey, Thick Plate Helm, Battered Buckler", "the gear never worn, grey gear included")
	equal(Names(Section(bags, "equipment").records), "Green Sword of the Monkey", "the worn sword stays in Equipment")

	Setting(client, "wornMarker", false)
	equal(WornTiles(bags), "", "the mark can be turned off")
	NoErrors(client)
end)

test("worn: gear on at login, equipment sets, and gear not seen for a year", function()
	local client = Start(function(_, state)
		state.equipped[1] = { id = 10205 } -- the helm, on at login
		state.containers[1].items[5] = { id = 16060, inSet = "Fishing" } -- a shirt in an equipment set
		state.saved = { characters = { ["Vedek-Doomhowl"] = { name = "Vedek", worn = {
			["Item-4618-0-OLD"] = 1790000000 - 400 * 86400,
			["Item-4618-0-RECENT"] = 1790000000 - 10 * 86400,
		} } } }
	end)
	local state, env = client.state, client.env
	local bags = OpenBags(client)
	equal(WornTiles(bags), "Common White Shirt", "gear in an equipment set counts as worn")
	Mock.Unequip(state, 1, 1, 6)
	Mock.Advance(state, 0.5)
	equal(WornTiles(bags), "Common White Shirt, Thick Plate Helm", "the helm it had on at login, now taken off")
	local worn = env.KnapsackDB.characters["Vedek-Doomhowl"].worn
	equal(worn["Item-4618-0-OLD"], nil, "gear not seen for a year is forgotten")
	check(worn["Item-4618-0-RECENT"], "the rest is kept")
	NoErrors(client)
end)

-- The names of a section's items, in alphabetical order.
local function NameSet(section)
	local names = {}
	for _, rec in ipairs(section and section.records or {}) do
		if not rec.gap then
			names[#names + 1] = rec.info.name
		end
	end
	table.sort(names)
	return table.concat(names, ", ")
end

test("gear in an equipment set has a category of its own, first", function()
	local client = Start(function(_, state)
		state.containers[1].items[5] = { id = 16060, inSet = "Fishing" } -- a shirt in a set
		state.containers[1].items[6] = { id = 1411, inSet = "Fishing" } -- a grey staff in it too
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	equal(Titles(bags):match("^[^,]+"), "Equipment Sets", "first")
	equal(NameSet(Section(bags, "sets")), "Common White Shirt, Withered Staff", "the set's gear, grey or not")
	equal(Names(Section(bags, "equipment").records), "Green Sword of the Monkey", "the rest of the gear")
	check(not Names(Section(bags, "junk").records):find("Staff", 1, true), "the staff is not junk")
	local items = client.env.KnapsackDB.characters["Vedek-Doomhowl"].bags[1].items
	check(items[5].inSet and items[6].inSet and not items[1].inSet, "recorded, for other characters to see")

	-- A category of your own takes what its rules match first.
	local shirts = ns.Categories.AddCustom("Shirts", { text = "shirt" })
	Mock.Advance(state, 0.2)
	equal(Names(Section(bags, shirts).records), "Common White Shirt", "the shirt in your own category")
	ns.Categories.DeleteCustom(shirts)
	Mock.Advance(state, 0.2)

	-- The shirt taken out of the set.
	state.containers[1].items[5].inSet = nil
	Mock.Fire(state, "EQUIPMENT_SETS_CHANGED")
	Mock.Advance(state, 0.5)
	equal(client.env.KnapsackDB.characters["Vedek-Doomhowl"].bags[1].items[5].inSet, nil, "noted at once")
	OpenBags(client)
	OpenBags(client)
	equal(NameSet(Section(bags, "sets")), "Withered Staff", "the shirt back with the rest")

	-- An item dropped on another title stays there; the category can be hidden.
	ns.Categories.Assign(1411, "equipment")
	Mock.Advance(state, 0.2)
	equal(Section(bags, "sets"), nil, "the staff dropped on Equipment")
	ns.Categories.Unassign(1411)
	ns.Categories.SetHidden("sets", true)
	Mock.Advance(state, 0.2)
	check(Names(Section(bags, "junk").records):find("Staff", 1, true), "hidden: the staff is junk again")
	NoErrors(client)
end)

test("another character's gear in a set is under Equipment Sets too", function()
	local client = Start(function(_, state)
		state.saved = Other({})
		state.saved.characters["Aria-Doomhowl"].bags[0].items[3] = { link = Mock.Link(16060), count = 1, quality = 1, inSet = true }
	end)
	local bags = OpenBags(client)
	bags:SetOwner("Aria-Doomhowl")
	equal(Names(Section(bags, "sets").records), "Common White Shirt", "from her record")
	NoErrors(client)
end)

test("a new built-in category goes before the one it comes before by default", function()
	local client = Start(function(_, state)
		-- Saved before Equipment Sets existed, with Equipment moved down.
		state.saved = { categories = { order = {
			"consumables", "equipment", "reagents", "tradegoods", "recipes", "quest", "ammo", "containers", "keys", "misc", "junk",
		} } }
	end)
	local keys = {}
	for _, entry in ipairs(client.ns.Categories.List()) do
		keys[#keys + 1] = entry.key
	end
	equal(table.concat(keys, " "), "pinned consumables sets equipment reagents tradegoods recipes quest ammo containers keys misc junk",
		"Equipment Sets next to Equipment, and Pinned first")
	NoErrors(client)
end)

test("new items go first until the bags close", function()
	local client = Start(function(_, state)
		state.containers[0].items[2].new = true -- Linen Cloth
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	equal(Titles(bags):match("^[^,]+"), "New", "a New section first")
	equal(Names(Section(bags, "new").records), "Linen Cloth", "with the new cloth")
	check(not Section(bags, "tradegoods"), "not also in Trade Goods")
	-- Pointing at it clears the game's new-item flag.
	Mock.Enter(state, ns.Tiles.Secure.Attached(TileFor(bags, 2589)))
	state.containers[0].items[2].new = nil
	bags:Refresh()
	check(Section(bags, "new"), "still new after a look")
	OpenBags(client) -- closes
	OpenBags(client)
	check(not Section(bags, "new"), "not after the bags closed")
	check(Names(Section(bags, "tradegoods").records):find("Linen", 1, true), "back in its category")
	state.containers[0].items[3].new = true
	Setting(client, "newFirst", false)
	check(not Section(bags, "new"), "can be turned off")
	NoErrors(client)
end)

-- Right-clicks a category's title and picks a menu entry.
local function MenuEntry(client, window, key, label)
	local _, title = Section(window, key)
	Mock.Click(title, "RightButton")
	local menu = client.state.menus[#client.state.menus]
	for _, child in ipairs(menu.children) do
		if child.text and Plain(child.text) == label then
			return child
		end
	end
end

test("a whole category into the bank and back out", function()
	local client = Start(function(_, state)
		Bank(state)
		state.containers[1].items[2] = { id = 4306, count = 5 } -- Silk Cloth, to go on the bank's 20
		state.containers[1].items[3] = { id = 7070, count = 2 } -- Elemental Water, onto the bank's 5
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	check(not MenuEntry(client, bags, "tradegoods", "Put all in the bank"), "only at the bank")
	VisitBank(client)
	local entry = MenuEntry(client, bags, "tradegoods", "Put all in the bank")
	check(entry, "at the bank")
	entry.callback()
	Settle(client)
	equal(Shown(Section(bags, "tradegoods")), 0, "no trade goods left in the bags")
	check(state.containers[6].items[3] and state.containers[6].items[3].id == 2589, "Linen Cloth went to a free bank slot")
	local silk = state.containers[6].items[4]
	check(state.containers[6].items[1].count == 20 and silk and silk.id == 4306 and silk.count == 5, "the silk too: the bank's silk stack is full")
	equal(state.containers[6].items[2].count, 7, "Elemental Water onto its part stack")
	check(state.chat[#state.chat]:find("Moved 3 items to the bank", 1, true), "says so: " .. state.chat[#state.chat])
	-- The arrows are not trade goods: they stay in the quiver.
	equal(state.containers[2].items[1].id, 2512, "arrows stay")

	entry = MenuEntry(client, ns.bank, "tradegoods", "Take all out of the bank")
	check(entry, "and out again from the bank window")
	entry.callback()
	Settle(client)
	check(Shown(Section(bags, "arrived")) > 0, "back in the bags, under Just added while they stay open")
	for _, item in pairs(state.containers[2].items) do
		equal(item.id, 2512, "nothing but arrows in the quiver")
	end
	NoErrors(client)
end)

test("a bank still loading is waited for, and not recorded empty", function()
	local client = Start(function(_, state)
		Bank(state)
		state.saved = {
			characters = {
				["Vedek-Doomhowl"] = { name = "Vedek", bankTime = 1790000000, bank = { [6] = { size = 98, family = 0, items = { [1] = { link = Mock.Link(4306), count = 20 } } } } },
			},
		}
	end)
	local state, env, ns = client.state, client.env, client.ns
	state.bankLoading = true -- the tabs arrive a moment after the bank opens
	VisitBank(client)
	check(ns.bank.message:IsShown() and ns.bank.message:GetText():find("loading", 1, true), "the bank says it is loading")
	check(env.KnapsackDB.characters["Vedek-Doomhowl"].bank[6].items[1], "the recorded bank is kept meanwhile")
	local entry = MenuEntry(client, ns.bags, "tradegoods", "Put all in the bank")
	entry.callback()
	Mock.Advance(state, 1)
	check(ns.Transfer.Running(), "putting things in waits for it")
	state.bankLoading = false
	Mock.Fire(state, "BAG_UPDATE_DELAYED")
	Settle(client)
	check(not ns.Transfer.Running(), "then goes ahead")
	check(state.containers[6].items[3] and state.containers[6].items[3].id == 2589, "the cloth is in the bank")
	check(not ns.bank.message:IsShown(), "the bank shows its items")
	NoErrors(client)
end)

test("a new character's free first bank tab is unlocked from Knapsack", function()
	local client = Start() -- no bank tab yet
	local state, env, ns = client.state, client.env, client.ns
	VisitBank(client)
	Mock.Advance(state, 1)
	local bank = ns.bank
	local text = bank.message:GetText() or ""
	check(text:find("Your first bank tab is free.", 1, true), "the game's own words: " .. text)
	check(not text:lower():find("buy", 1, true), "no talk of buying a free tab")
	check(bank.unlockButton:IsShown(), "an unlock button")
	equal(bank.unlockButton.text:GetText(), "Unlock bank tab", "that says unlock")
	MenuEntry(client, ns.bags, "tradegoods", "Put all in the bank").callback()
	check(state.chat[#state.chat]:find("unlock it in the bank window", 1, true), "putting things in says so: " .. state.chat[#state.chat])
	check(not ns.Transfer.Running(), "nothing moves")

	-- The click goes to Blizzard's own purchase button, which asks the game.
	Mock.Click(bank.unlockButton.secure)
	equal(state.tabPrompt, 0, "the game's confirmation, for the character bank")
	state.containers[6] = { size = 48, items = {} } -- the game gives the tab
	Mock.Fire(state, "BANK_TABS_CHANGED")
	Mock.Advance(state, 0.5)
	check(not bank.unlockButton:IsShown(), "no button once it is there")
	equal(bank.footer:GetText(), "0/48 slots", "48 empty slots")
	check(not env.BankPanel.MoneyDisplay.__events.PLAYER_MONEY, "Blizzard's hidden tab cost display no longer listens for gold")
	NoErrors(client)
end)

test("a bank tab that costs gold says so", function()
	local client = Start(function(_, state)
		state.nextBankTab = { tabCost = 50000, canAfford = true, purchasePromptBody = "Buy another bank tab?" }
	end)
	VisitBank(client)
	Mock.Advance(client.state, 1)
	local bank = client.ns.bank
	check(bank.message:GetText():find("It costs 5g 0s 0c.", 1, true), "the cost: " .. bank.message:GetText())
	equal(bank.unlockButton.text:GetText(), "Buy bank tab", "a buy button")
	NoErrors(client)
end)

test("the x in the search box clears it and lets go of the keyboard", function()
	local client = Start()
	local bags = OpenBags(client)
	local box = bags.searchBox
	check(not box.clear:IsShown(), "hidden when there is nothing to clear")
	box:SetFocus()
	check(box.clear:IsShown(), "shown while the box has the keyboard")
	box:SetText("cloth")
	check(TileFor(bags, 858):GetAlpha() < 1, "searching")
	Mock.Click(box.clear)
	equal(box:GetText(), "", "emptied")
	check(not box:HasFocus(), "the keyboard is let go")
	check(not box.clear:IsShown(), "and the x hides")
	equal(TileFor(bags, 858):GetAlpha(), 1, "everything shows again")
	NoErrors(client)
end)

test("mail a whole category to one of your characters", function()
	local client = Start(function(_, state)
		state.saved = Other({})
		-- 14 stacks of cloth: two mails.
		for slot = 1, 13 do
			state.containers[1].items[slot + 1] = { id = 4306, count = slot }
		end
		state.containers[1].items[15] = { id = 2589, count = 1, bound = true } -- cannot be mailed
	end)
	local state, env, ns = client.state, client.env, client.ns
	local bags = OpenBags(client)
	Mock.Fire(state, "MAIL_SHOW")
	Mock.Advance(state, 0.2)
	local mailTo = MenuEntry(client, bags, "tradegoods", "Mail all to")
	check(mailTo, "at the mailbox")
	local aria
	for _, child in ipairs(mailTo.children) do
		if Plain(child.text) == "Aria" then
			aria = child
		end
	end
	check(aria, "to Aria")
	aria.callback()
	local dialog = env.KnapsackConfirmDialog
	check(dialog:IsShown() and dialog.text:GetText():find("Mail 14 items", 1, true), "asks first: " .. tostring(dialog.text:GetText()))
	Mock.Click(dialog.yes)
	Mock.Advance(state, 1)
	equal(#state.sentMail, 1, "the first mail")
	equal(state.sentMail[1].recipient, "Aria", "to her")
	equal(state.sentMail[1].items, 12, "full")
	Mock.DeliverMail(state)
	Mock.Advance(state, 2)
	equal(#state.sentMail, 2, "the second mail")
	equal(state.sentMail[2].items, 2, "the rest")
	Mock.DeliverMail(state)
	Mock.Advance(state, 1)
	check(state.chat[#state.chat]:find("Mailed 14 items to Aria", 1, true), "says so: " .. state.chat[#state.chat])
	local mails = env.KnapsackDB.characters["Aria-Doomhowl"].mail.mails
	equal(#mails, 2, "both in her mail")
	check(state.containers[1].items[15], "the soulbound cloth stayed")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Bag slots
--------------------------------------------------------------------------------

local function WornBags(state)
	state.containers[1].bagItem = 4238 -- Linen Bag
	state.containers[2].bagItem = 2101 -- Light Quiver
end

test("the bag slots show the bags worn, and change them", function()
	local client = Start(function(_, state)
		WornBags(state)
	end)
	local state, env = client.state, client.env
	local bags = OpenBags(client)
	check(not bags.bagBar:IsShown(), "hidden at first")
	local height = bags:GetHeight()
	Mock.Click(bags.bagToggle)
	check(bags.bagBar:IsShown(), "shown")
	equal(env.KnapsackDB.settings.bagBar, true, "remembered")
	check(bags:GetHeight() > height, "the window makes room for them")
	local slots = bags.bagBar.slots
	equal(slots[1].bag, 0, "the backpack first")
	check(slots[2].link and slots[2].link:find("Linen Bag", 1, true), "the bag in the first bag slot")
	equal(slots[2].count:GetText(), "16", "its size")
	equal(slots[4].link, nil, "an empty bag slot")
	check(not slots[6]:IsShown(), "no reagent bag slot without a reagent bag")

	-- Pointing at a bag shows its items.
	Mock.Enter(state, slots[2])
	equal(env.GameTooltip.item, 4238, "the bag's tooltip")
	equal(TileFor(bags, 4540):GetAlpha(), 1, "the bread is in it")
	check(TileFor(bags, 2589):GetAlpha() < 1, "the cloth is not")
	Mock.Leave(state, slots[2])
	equal(TileFor(bags, 2589):GetAlpha(), 1, "back to normal")

	-- Changing bags, as with the game's own bag slots.
	Mock.CallScript(slots[2], "OnDragStart")
	equal(state.bagMoves[1], "pickup 31", "a bag is picked up")
	Mock.CallScript(slots[4], "OnReceiveDrag")
	equal(state.bagMoves[2], "put 33", "and put in another slot")
	state.cursor = 2589
	Mock.Click(slots[1])
	equal(state.bagMoves[3], "put backpack", "an item clicked onto the backpack goes into it")
	Mock.Click(bags.bagToggle)
	check(not bags.bagBar:IsShown(), "hidden again")
	NoErrors(client)
end)

test("another character's bag slots, as recorded", function()
	local client = Start(function(_, state)
		WornBags(state)
		state.saved = Other({ settings = { bagBar = true } })
		state.saved.characters["Aria-Doomhowl"].bags[1] = { size = 10, family = 0, items = {}, link = Mock.Link(4238) }
	end)
	local state = client.state
	local bags = OpenBags(client)
	check(bags.bagBar:IsShown(), "shown")
	bags:SetOwner("Aria-Doomhowl")
	local slot = bags.bagBar.slots[2]
	check(slot.link and slot.link:find("Linen Bag", 1, true), "her bag")
	equal(slot.count:GetText(), "10", "its size")
	Mock.CallScript(slot, "OnDragStart")
	equal(#state.bagMoves, 0, "not something to pick up")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Mail
--------------------------------------------------------------------------------

local function OpenMailbox(client, mails)
	local state = client.state
	state.mailbox = mails
	Mock.Fire(state, "MAIL_SHOW")
	Mock.Fire(state, "MAIL_INBOX_UPDATE")
	Mock.Advance(state, 0.5)
end

local function TooltipOf(client, tile)
	Mock.Enter(client.state, tile)
	return Plain(client.env.GameTooltip:Text())
end

test("the mailbox is recorded, with when each item goes back", function()
	local client = Start()
	local state, env, ns = client.state, client.env, client.ns
	OpenMailbox(client, {
		{ sender = "Aria", subject = "Cloth", daysLeft = 29.5, items = { { id = 2589, count = 20 }, { id = 4306, count = 5 } } },
		{ sender = "Auction House", subject = "Auction won", daysLeft = 0.51, canDelete = true, items = { { id = 12345 } } },
		{ sender = "Aria", subject = "Gold", money = 50000, daysLeft = 10 },
		{ sender = "Aria", subject = "Pay me", cod = 20000, daysLeft = 2.5, items = { { id = 20749, charges = 2 } } },
	})
	Mock.Fire(state, "MAIL_CLOSED")
	local mail = env.KnapsackDB.characters["Vedek-Doomhowl"].mail
	check(mail and #mail.mails == 4, "four mails")
	equal(mail.mails[4].items[1].charges, 2, "charges of mailed items too")

	ns.ToggleMail()
	local window = ns.mail
	check(window:IsShown(), "the mail window")
	equal(Titles(window), "Equipment, Consumables, Trade Goods", "by category")
	equal(TileFor(window, 12345).level:GetText(), "12h", "time left on the item, not its item level")
	equal(TileFor(window, 2589).level:GetText(), "29d", "cloth")
	equal(TileFor(window, 20749).level:GetText(), "2d", "the cash on delivery oil")
	local text = TooltipOf(client, TileFor(window, 12345))
	check(text:find("Mail from Auction House", 1, true), "who from\n" .. text)
	check(text:find("Deleted in 12 hours", 1, true), "auction mail is deleted\n" .. text)
	text = TooltipOf(client, TileFor(window, 2589))
	check(text:find("Goes back to Aria in 29 days", 1, true), "player mail goes back\n" .. text)
	text = TooltipOf(client, TileFor(window, 20749))
	check(text:find("Cash on delivery: 2g 0s 0c", 1, true), "cash on delivery\n" .. text)
	check(text:find("2 |4Charge:Charges;", 1, true), "charges\n" .. text)
	check(window.footer:GetText():find("4 items, 4 mails", 1, true), "footer: " .. window.footer:GetText())
	equal(window.money:GetText(), "5g 0s 0c", "gold in the mail")

	-- Taking items out changes what is recorded.
	Mock.Fire(state, "MAIL_SHOW")
	table.remove(state.mailbox, 1)
	Mock.Fire(state, "MAIL_INBOX_UPDATE")
	Mock.Advance(state, 0.5)
	equal(TileFor(window, 2589), nil, "the cloth was taken")
	NoErrors(client)
end)

test("a mailbox closed at once is still recorded", function()
	local client = Start()
	local state, env = client.state, client.env
	state.mailbox = { { sender = "Aria", subject = "Quick", daysLeft = 5, items = { { id = 2589, count = 2 } } } }
	Mock.Fire(state, "MAIL_SHOW")
	Mock.Fire(state, "MAIL_INBOX_UPDATE")
	Mock.Fire(state, "MAIL_CLOSED")
	local mail = env.KnapsackDB.characters["Vedek-Doomhowl"].mail
	check(mail and #mail.mails == 1, "recorded as it closed")
	Mock.Advance(state, 1)
	NoErrors(client)
end)

test("the mailbox is not recorded away from it", function()
	local client = Start()
	local state, env = client.state, client.env
	state.mailbox = { { sender = "Aria", subject = "Hi", items = { { id = 2589 } } } }
	Mock.Fire(state, "MAIL_INBOX_UPDATE")
	Mock.Advance(state, 0.5)
	equal(env.KnapsackDB.characters["Vedek-Doomhowl"].mail, nil, "nothing recorded")
	client.ns.ToggleMail()
	check(client.ns.mail.message:IsShown(), "says so")
	NoErrors(client)
end)

test("mail sent to another of your characters is in its mailbox at once", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local state, env, ns = client.state, client.env, client.ns
	state.sendMail = { items = { [1] = { id = 20749, charges = 3 }, [3] = { id = 2589, count = 10 } }, money = 1000 }
	env.SendMail("aria", "Oil for you", "")
	Mock.Fire(state, "MAIL_SEND_SUCCESS")
	Mock.Advance(state, 0.2)
	local mails = env.KnapsackDB.characters["Aria-Doomhowl"].mail.mails
	equal(#mails, 1, "in her mailbox")
	equal(mails[1].sender, "Vedek", "from me")
	equal(mails[1].items[1].charges, 3, "with the oil's charges")
	check(mails[1].returns, "goes back if not collected")

	ns.ToggleMail("Aria-Doomhowl")
	local text = TooltipOf(client, TileFor(ns.mail, 2589))
	check(text:find("Goes back to Vedek in", 1, true), "when\n" .. text)
	check(text:find("not seen in the mailbox yet", 1, true), "not seen yet\n" .. text)
	check(text:find("Aria | 57 (bags 7, bank 40, mail 10)", 1, true), "counted with her items\n" .. text)

	-- Not to strangers, and not when sending fails.
	env.SendMail("Stranger", "Hi", "")
	Mock.Fire(state, "MAIL_SEND_SUCCESS")
	env.SendMail("Aria-Doomhowl", "Again", "")
	Mock.Fire(state, "MAIL_FAILED")
	Mock.Fire(state, "MAIL_SEND_SUCCESS")
	equal(#env.KnapsackDB.characters["Aria-Doomhowl"].mail.mails, 1, "nothing else delivered")
	equal(#state.sentMail, 3, "the game's own SendMail still ran")
	NoErrors(client)
end)

test("Forever surnames: mail to \"First Last\" reaches your character", function()
	local client = Start(function(_, state)
		state.player.surname = "Md"
		state.saved = Other({})
		-- Mail from "Vedek Md" she did not collect in time.
		state.saved.characters["Aria-Doomhowl"].mail = {
			time = 1790000000 - 40 * 86400,
			mails = { { sender = "Vedek Md", expires = 1790000000 - 86400, returns = true, items = { { link = Mock.Link(4306), count = 1 } } } },
		}
	end)
	local state, env = client.state, client.env
	local chars = env.KnapsackDB.characters
	equal(client.ns.DB.PlayerKey(), "Vedek Md-Doomhowl", "recorded as First Last")
	equal(chars["Vedek Md-Doomhowl"].surname, "Md", "my surname is recorded")
	check(chars["Vedek Md-Doomhowl"].bags[0], "with my bags")
	client.ns.ToggleMail()
	check(TileFor(client.ns.mail, 4306), "mail from \"Vedek Md\" came back to me")
	-- How many mails she has been sent.
	local function Send(to)
		env.SendMail(to, "Hi", "")
		Mock.Fire(state, "MAIL_SEND_SUCCESS")
		local sent = 0
		for _, mail in ipairs(chars["Aria-Doomhowl"].mail.mails) do
			if mail.sent then
				sent = sent + 1
			end
		end
		return sent
	end
	state.sendMail = { items = { [1] = { id = 2589, count = 1 } } }
	-- Her surname is not known yet: the first name decides, and her surname
	-- is learned from the mail.
	equal(Send("Aria Brightwind"), 1, "to First Last")
	equal(chars["Aria-Doomhowl"].surname, "Brightwind", "her surname learned")
	equal(chars["Aria-Doomhowl"].mail.mails[2].sender, "Vedek Md", "from First Last")
	equal(Send("aria brightwind-Doomhowl"), 2, "with the realm, in any case")
	equal(Send("Aria"), 3, "by first name")
	equal(Send("Aria Smith"), 3, "not someone else with her first name")
	NoErrors(client)
end)

test("a record from before surnames moves to First Last", function()
	local client = Start(function(_, state)
		state.player.surname = "Md"
		state.saved = {
			characters = {
				["Vedek-Doomhowl"] = { name = "Vedek", money = 5, bankTime = 1790000000, bank = { [6] = { size = 98, family = 0, items = {} } } },
			},
		}
	end)
	local chars = client.env.KnapsackDB.characters
	equal(chars["Vedek-Doomhowl"], nil, "the old record is gone")
	local char = chars["Vedek Md-Doomhowl"]
	check(char and char.bank and char.bank[6], "its bank moved with it")
	NoErrors(client)

	-- An old record that another Vedek's mail named differently stays his.
	client = Start(function(_, state)
		state.player.surname = "Md"
		state.saved = { characters = { ["Vedek-Doomhowl"] = { name = "Vedek", surname = "Smith" } } }
	end)
	chars = client.env.KnapsackDB.characters
	check(chars["Vedek-Doomhowl"], "Vedek Smith's record is left alone")
	check(chars["Vedek Md-Doomhowl"], "Vedek Md has his own")
	NoErrors(client)
end)

test("characters with the same first name are kept apart and named in full", function()
	local client = Start(function(_, state)
		state.player.surname = "Md"
		state.saved = Other({})
		local chars = state.saved.characters
		chars["Aria-Doomhowl"].surname = "Brightwind"
		chars["Vedek Smith-Doomhowl"] = {
			name = "Vedek",
			surname = "Smith",
			realm = "Doomhowl",
			class = "WARRIOR",
			bags = { [0] = { size = 16, family = 0, items = { [1] = { link = Mock.Link(2589), count = 3 } } } },
		}
	end)
	local state, env, ns = client.state, client.env, client.ns
	local bags = OpenBags(client)
	local names = {}
	for _, choice in ipairs(bags:OwnerChoices()) do
		names[#names + 1] = Plain(choice.text)
	end
	table.sort(names)
	equal(table.concat(names, ", "), "Aria, Vedek Md, Vedek Smith", "both Vedeks in full; Aria's first name is enough")
	local tip = env.GameTooltip
	tip:SetOwner(env.UIParent)
	tip:SetHyperlink(Mock.Link(2589))
	local text = Plain(tip:Text())
	check(text:find("Vedek Md | 20 (bags 20)", 1, true) and text:find("Vedek Smith | 3 (bags 3)", 1, true), "counted apart\n" .. text)

	-- Surnames everywhere, when asked for.
	ns.DB.Set("showSurnames", true)
	names = {}
	for _, choice in ipairs(bags:OwnerChoices()) do
		names[#names + 1] = Plain(choice.text)
	end
	table.sort(names)
	equal(table.concat(names, ", "), "Aria Brightwind, Vedek Md, Vedek Smith", "every surname shown")

	-- Mail to "Vedek" could be for either: it goes to neither.
	state.sendMail = { items = { [1] = { id = 2589, count = 1 } } }
	env.SendMail("Vedek", "Which one?", "")
	Mock.Fire(state, "MAIL_SEND_SUCCESS")
	equal(env.KnapsackDB.characters["Vedek Smith-Doomhowl"].mail, nil, "not recorded for a guess")
	env.SendMail("Vedek Smith", "For you", "")
	Mock.Fire(state, "MAIL_SEND_SUCCESS")
	local mail = env.KnapsackDB.characters["Vedek Smith-Doomhowl"].mail
	check(mail and #mail.mails == 1 and mail.mails[1].sender == "Vedek Md", "Vedek Md's mail to Vedek Smith")
	NoErrors(client)
end)

test("the dropdown highlight does not hide the names", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local bags = OpenBags(client)
	Mock.Click(bags.owner.button)
	local menu = client.env.KnapsackDropDownMenu
	check(menu and menu:IsShown(), "the list opened")
	local highlight = menu.buttons[1].highlight
	check(highlight.__color[4] < 0.5, "only a tint over the name and check mark")
	NoErrors(client)
end)

test("mail not collected in time goes back to its sender", function()
	local now = 1790000000
	local client = Start(function(_, state)
		state.saved = Other({})
		state.saved.characters["Aria-Doomhowl"].mail = {
			time = now - 40 * 86400,
			mails = {
				{ sender = "Vedek", subject = "Old", expires = now - 5 * 86400, returns = true, items = { { link = Mock.Link(2589), count = 3 } } },
				{ sender = "Vedek", subject = "New", expires = now + 20 * 86400, returns = true, items = { { link = Mock.Link(4306), count = 2 } } },
				{ sender = "Someone", subject = "Gone", expires = now - 86400, returns = false, items = { { link = Mock.Link(858) } } },
			},
		}
	end)
	local ns = client.ns
	ns.ToggleMail("Aria-Doomhowl")
	check(TileFor(ns.mail, 4306), "hers: what has not expired")
	equal(TileFor(ns.mail, 2589), nil, "not what went back")
	equal(TileFor(ns.mail, 858), nil, "nor what was deleted")
	ns.ToggleMail("Vedek-Doomhowl")
	local tile = TileFor(ns.mail, 2589)
	check(tile, "the cloth is back in my mailbox")
	local text = TooltipOf(client, tile)
	check(text:find("Deleted in 24 days", 1, true), "returned mail is deleted 30 days after it came back\n" .. text)
	check(text:find("not collected in time", 1, true), "why it is there\n" .. text)
	NoErrors(client)
end)

test("returning a mail from one of your characters puts it in theirs", function()
	local client = Start(function(_, state)
		state.saved = Other({})
	end)
	local state, env = client.state, client.env
	OpenMailbox(client, {
		{ sender = "Aria", subject = "Here", daysLeft = 20, items = { { id = 4306, count = 4 } } },
		{ sender = "Aria", subject = "Returned already", daysLeft = 20, returned = true, items = { { id = 858 } } },
	})
	env.ReturnInboxItem(1)
	env.ReturnInboxItem(2) -- mail that came back cannot go back again
	Mock.Advance(state, 0.2)
	local mails = env.KnapsackDB.characters["Aria-Doomhowl"].mail.mails
	equal(#mails, 1, "back in her mailbox")
	equal(mails[1].sender, "Vedek", "from me")
	check(mails[1].returned and not mails[1].returns, "deleted when it expires")
	equal(mails[1].items[1].count, 4, "the silk")
	NoErrors(client)
end)

--------------------------------------------------------------------------------
-- Classic (Burning Crusade Classic Anniversary)
--------------------------------------------------------------------------------

-- A key on the keyring.
local function ClassicBags(state)
	state.containers[-2] = { size = 32, items = { [1] = { id = 5396 } } }
end

-- The bank's own 28 slots, and a bank bag in the first of two bank bag slots
-- bought.
local function ClassicBank(state)
	state.containers[-1] = { size = 28, items = { [1] = { id = 4306, count = 20 }, [2] = { id = 7070, count = 5 } } }
	state.containers[5] = { size = 16, name = "Linen Bag", bagItem = 4238, items = { [3] = { id = 5635, count = 2 } } }
	state.bankBagSlots = 2
end

local function StartClassic(setup)
	return Start(function(env, state)
		ClassicBags(state)
		if setup then
			setup(env, state)
		end
	end, { classic = true })
end

-- Classic's bank opens and closes with BANKFRAME_OPENED and BANKFRAME_CLOSED.
local function VisitClassicBank(client)
	client.state.atBank = true
	Mock.Fire(client.state, "BANKFRAME_OPENED")
	Mock.Advance(client.state, 2)
end

local function LeaveClassicBank(client)
	client.state.atBank = false
	Mock.Fire(client.state, "BANKFRAME_CLOSED")
	Mock.Advance(client.state, 0.5)
end

test("Classic: loads cleanly and takes over the bags and bank", function()
	local client = StartClassic()
	NoErrors(client)
	local state, env, ns = client.state, client.env, client.ns
	check(ns.C.isClassic and not ns.C.isForever, "a Classic client")
	check(ns.Takeover.bags and ns.Takeover.bank, "bags and bank taken over")
	check(env.BankFrame:GetParent() ~= env.UIParent, "Blizzard's bank moved out of sight")
	equal(env.C_TooltipInfo, nil, "no tooltip data on Classic")
	equal(#state.tooltipCalls, 0, "TooltipDataProcessor not relied on")
	check((state.secureButtons or 0) >= 16 + 16 + 20 + 32, "item buttons for every bag slot, the keyring's too")
	equal(ns.bank.unlockButton, nil, "no bank tab to unlock")
	-- The keyring button opens and closes Knapsack's bags, once a press.
	state.time = state.time + 1
	env.ToggleKeyRing()
	check(ns.bags:IsShown(), "the keyring button opens the bags")
	state.time = state.time + 1
	env.ToggleKeyRing()
	check(not ns.bags:IsShown(), "and closes them")
	NoErrors(client)
end)

test("Classic: keys on the keyring are in Keys; its free slots are not free space", function()
	local client = StartClassic()
	local state, env, ns = client.state, client.env, client.ns
	local bags = OpenBags(client)
	equal(Titles(bags), "Equipment, Consumables, Trade Goods, Quest Items, Ammo, Keys, Miscellaneous, Junk, Free", "sections")
	equal(Names(Section(bags, "keys").records), "Key to Searing Gorge", "the key")
	local button = ns.Tiles.Secure.Attached(TileFor(bags, 5396))
	check(button and button:GetParent():GetID() == -2 and button:GetID() == 1, "Blizzard's button for the keyring slot")
	equal(bags.footer:GetText(), "10/32 slots", "the keyring is not bag space")
	-- The keyring grows as keys are added, so it always has a few free slots.
	local free = Section(bags, "free").free
	for _, entry in ipairs(free) do
		check(entry.bag ~= -2, "no free tile for the keyring")
	end
	equal(#free, 2, "the bags' and the quiver's free slots only")
	check(#bags.bagBar.slots == 5, "no keyring among the bag slots")
	-- The key's tooltip, the way Blizzard's keyring shows it.
	Mock.Enter(state, button)
	local text = Plain(env.GameTooltip:Text())
	check(text:find("Key to Searing Gorge", 1, true), "the key's tooltip\n" .. text)
	check(text:find("Vedek | 1 (bags 1)", 1, true), "and who has it\n" .. text)
	local lines = ns.C.BagTooltip(-2, 1)
	check(lines and lines[1].leftText == "Key to Searing Gorge", "its tooltip lines can be read, for charges")
	local char = env.KnapsackDB.characters["Vedek-Doomhowl"]
	check(char.bags[-2] and char.bags[-2].family == 256, "recorded, as the keyring")
	NoErrors(client)
end)

test("Classic: with ElvUI's bags on Knapsack only records; with them off it takes over", function()
	local client = StartClassic(function(env)
		env.ElvUI = { { private = { bags = { enable = true } } } }
	end)
	local ns = client.ns
	check(not ns.Takeover.bags, "not taken over")
	equal(ns.Takeover.other, "ElvUI", "names ElvUI")
	ns.Options.Open("general")
	local found = false
	for _, frame in ipairs(client.state.frames) do
		local text = rawget(frame, "__text")
		if text and text:find("Turn off Bags in ElvUI's options", 1, true) then
			found = true
		end
	end
	check(found, "the options say how to change that")
	NoErrors(client)

	client = StartClassic(function(env)
		env.ElvUI = { { private = { bags = { enable = false } } } }
	end)
	check(client.ns.Takeover.bags and client.ns.Takeover.other == nil, "taken over with ElvUI's bags off")
	NoErrors(client)
end)

test("Classic: no keyring where the game has it turned off", function()
	local client = StartClassic(function(_, state)
		state.keyringEnabled = false
		state.containers[-2].items = {}
	end)
	local bags = OpenBags(client)
	for _, entry in ipairs(Section(bags, "free").free) do
		check(entry.family ~= 256, "no keyring space")
	end
	equal(client.env.KnapsackDB.characters["Vedek-Doomhowl"].bags[-2], nil, "nothing recorded for it")
	NoErrors(client)
end)

test("Classic: the bank's own slots and bank bags, recorded and shown", function()
	local client = StartClassic(function(_, state)
		ClassicBank(state)
		state.containers[-1].items[4] = { id = 20749, charges = 2 }
	end)
	local state, env, ns = client.state, client.env, client.ns
	VisitClassicBank(client)
	check(ns.bank:IsShown() and ns.bags:IsShown(), "the bank window opened, and the bags")
	local char = env.KnapsackDB.characters["Vedek-Doomhowl"]
	check(char.bank and char.bank[-1] and char.bank[5], "the bank's own slots and the bank bag recorded")
	check(char.bank[5].link and char.bank[5].link:find("Linen Bag", 1, true), "the bank bag itself")
	equal(char.bankBagSlots, 2, "bank bag slots bought")
	equal(char.bank[-1].items[4].charges, 2, "charges in the bank's own slots")
	equal(Titles(ns.bank), "Consumables, Trade Goods, Junk, Free", "by category")
	equal(ns.bank.footer:GetText(), "4/44 slots", "28 of its own and 16 in the bag")
	local button = ns.Tiles.Secure.Attached(TileFor(ns.bank, 4306))
	check(button and button.__template == "BankItemButtonGenericTemplate" and button:GetID() == 1, "Blizzard's bank slot button")
	local bagButton = ns.Tiles.Secure.Attached(TileFor(ns.bank, 5635))
	check(bagButton and bagButton.__template == "ContainerFrameItemButtonTemplate" and bagButton:GetParent():GetID() == 5,
		"a bag's button for the bank bag")
	local free = Section(ns.bank, "free").free[1]
	equal(free.bag .. "/" .. free.slot, "-1/3", "items dropped go into the bank's own slots first")
	-- A bank slot's tooltip: the item, and who has how many.
	Mock.Enter(state, button)
	local text = Plain(env.GameTooltip:Text())
	check(text:find("Silk Cloth", 1, true) and text:find("Vedek | 20 (bank 20)", 1, true), "tooltip with counts\n" .. text)
	Mock.Leave(state, button)
	-- Closing Knapsack's bank window ends the visit.
	ns.bank:Hide()
	equal(state.closedBank, 1, "CloseBankFrame")
	LeaveClassicBank(client)
	state.time = state.time + 3600
	ns.ToggleBank()
	local tile = TileFor(ns.bank, 4306)
	check(tile and not ns.Tiles.Secure.Attached(tile), "the recorded bank away from it")
	NoErrors(client)
end)

test("Classic: charges and unusable items are read from the game's tooltip lines", function()
	local client = StartClassic(function(_, state)
		state.containers[1].items[2] = { id = 20749, charges = 5 }
		state.containers[1].items[3] = { id = 20749, charges = 3 }
		state.containers[1].items[5] = { id = 10205 } -- plate, and Vedek is a priest
		state.containers[1].items[6] = { id = 13446, count = 2 } -- a potion above his level
	end)
	local env = client.env
	local bags = OpenBags(client)
	local oil = TileFor(bags, 20749)
	check(oil and oil.record.stacks and #oil.record.stacks == 2, "one tile for both oils")
	equal(oil and oil.record.charges, 3, "the one with the fewest charges is used first")
	local items = env.KnapsackDB.characters["Vedek-Doomhowl"].bags[1].items
	equal(items[2].charges, 5, "recorded")
	equal(items[3].charges, 3, "both")
	check(TileFor(bags, 10205).record.unusable, "plate: red on the right")
	check(TileFor(bags, 13446).record.unusable, "a potion above the character's level: a red line")
	check(not TileFor(bags, 12345).record.unusable, "not for red durability or disenchant lines")
	check(env.KnapsackScanTooltip and not env.KnapsackScanTooltip:IsShown(), "read with a hidden tooltip")
	NoErrors(client)
end)

test("Classic: recipes are red only for what stops the character learning them", function()
	local client = StartClassic(function(_, state)
		state.player.level = 40
		RecipeBags(state)
	end)
	local Red = RecipesRed(OpenBags(client))
	check(not Red(10320), "one it can learn, though what it makes is above its level")
	check(not Red(8398), "nor for armor it cannot wear")
	check(Red(12682), "a profession it does not have")
	check(Red(3735), "already known")
	check(Red(9298), "a recipe above its level")
	check(Red(18600), "another class's book")
	check(Red(17414), "its own class's book above its level")
	NoErrors(client)
end)

test("Classic: pinned items too", function()
	local client = StartClassic(function(_, state)
		state.saved = { characters = { ["Vedek-Doomhowl"] = { pins = { 6948, 13446 } } } }
	end)
	local bags = OpenBags(client)
	equal(Pinned(bags), "Hearthstone, (Major Healing Potion)", "pinned, with the potions' place held")
	AltRightClick(client, bags, 858)
	equal(Pinned(bags), "Hearthstone, (Major Healing Potion), Lesser Healing Potion", "Alt+right-click pins")
	NoErrors(client)
end)

test("Classic: item tooltips list every character's count", function()
	local client = StartClassic(function(_, state)
		state.saved = Other({})
	end)
	local state, env = client.state, client.env
	local bags = OpenBags(client)
	Mock.Enter(state, client.ns.Tiles.Secure.Attached(TileFor(bags, 2589)))
	local text = Plain(env.GameTooltip:Text())
	check(text:find("Vedek | 20 (bags 20)", 1, true), "mine\n" .. text)
	check(text:find("Aria | 47 (bags 7, bank 40)", 1, true), "hers\n" .. text)
	check(text:find("Total | 67", 1, true), "total\n" .. text)
	env.ItemRefTooltip:SetOwner(env.UIParent)
	env.ItemRefTooltip:SetHyperlink(Mock.Link(2589))
	text = Plain(env.ItemRefTooltip:Text())
	check(text:find("Aria | 47", 1, true), "a link's tooltip too\n" .. text)
	NoErrors(client)
end)

test("Classic: a whole category into the bank and back out", function()
	local client = StartClassic(function(_, state)
		ClassicBank(state)
	end)
	local state, ns = client.state, client.ns
	local bags = OpenBags(client)
	VisitClassicBank(client)
	local entry = MenuEntry(client, bags, "tradegoods", "Put all in the bank")
	check(entry, "at the bank")
	entry.callback()
	Settle(client)
	equal(Shown(Section(bags, "tradegoods")), 0, "no trade goods left in the bags")
	local moved = state.containers[-1].items[3]
	check(moved and moved.id == 2589, "the cloth went into the bank's own slots")
	check(state.chat[#state.chat]:find("Moved 1 items to the bank", 1, true), "says so: " .. state.chat[#state.chat])
	entry = MenuEntry(client, ns.bank, "tradegoods", "Take all out of the bank")
	check(entry, "and out again from the bank window")
	entry.callback()
	Settle(client)
	local left = state.containers[-1].items
	check(not left[1] and not left[2] and not left[3], "out of the bank's own slots")
	check(Shown(Section(bags, "arrived")) > 0, "back in the bags, under Just added while they stay open")
	NoErrors(client)
end)

test("Classic: combine stacks in the bank's own slots and bank bags", function()
	local client = StartClassic(function(_, state)
		ClassicBank(state)
		state.containers[-1].items[3] = { id = 4306, count = 5 }
		state.containers[5].items[4] = { id = 4306, count = 6 }
	end)
	local state, ns = client.state, client.ns
	VisitClassicBank(client)
	Mock.Click(ns.bank.combineButton)
	Settle(client)
	equal(Stacks(state, 4306), "11,20", "Silk Cloth in the bank")
	NoErrors(client)
end)

test("Classic: /knapsack fill bank fills the bank's own slots and bank bags from the bags", function()
	local client = StartClassic(function(_, state)
		ClassicBank(state) -- Elemental Water 5 in the bank's own slots, Sharp Claw 2 in the bank bag
		state.containers[1].items[2] = { id = 7070, count = 10 }
	end)
	local state, env = client.state, client.env
	VisitClassicBank(client)
	env.SlashCmdList.KNAPSACK("fill bank")
	Settle(client)
	equal(state.containers[-1].items[2].count, 15, "the water in the bank's own slots")
	equal(state.containers[1].items[2], nil, "all of the bags' water went")
	equal(state.containers[5].items[3].count, 5, "the claws in the bank bag took the bags' claws")
	equal(state.containers[0].items[4], nil, "none left in the bags")
	NoErrors(client)
end)

test("Classic: the bank's bag slots change bank bags and buy more", function()
	local client = StartClassic(function(_, state)
		ClassicBank(state)
		state.saved = { settings = { bankBar = true } }
	end)
	local state, env, ns = client.state, client.env, client.ns
	VisitClassicBank(client)
	local bank = ns.bank
	check(bank.bagBar and bank.bagBar:IsShown(), "shown")
	local slots = bank.bagBar.slots
	equal(#slots, 8, "the bank's own slots and seven bank bag slots")
	equal(slots[1].bag, -1, "the bank's own slots first")
	equal(slots[1].count:GetText(), "28", "how many")
	check(slots[2].link and slots[2].link:find("Linen Bag", 1, true), "the bag in the first bank bag slot")
	check(not slots[3].forSale and slots[3].link == nil, "a bought slot without a bag")
	check(slots[4].forSale and slots[8].forSale, "slots not bought yet")

	-- Pointing at the bank's own slots shows their items.
	Mock.Enter(state, slots[1])
	equal(TileFor(bank, 4306):GetAlpha(), 1, "the silk is in them")
	check(TileFor(bank, 5635):GetAlpha() < 1, "the claws are not")
	Mock.Leave(state, slots[1])

	-- Changing bank bags, as with the game's own.
	Mock.CallScript(slots[2], "OnDragStart")
	equal(state.bagMoves[1], "pickup 68", "a bank bag is picked up")
	Mock.CallScript(slots[3], "OnReceiveDrag")
	equal(state.bagMoves[2], "put 69", "and put in another bank bag slot")
	-- An item clicked onto the bank's own slots goes into the first free one.
	env.C_Container.PickupContainerItem(0, 2) -- the Linen Cloth
	Mock.Click(slots[1])
	local moved = state.containers[-1].items[3]
	check(moved and moved.id == 2589, "into the bank")

	-- Buying the next bank bag slot, after asking.
	Mock.Enter(state, slots[6])
	local text = Plain(env.GameTooltip:Text())
	check(text:find("costs 10g 0s 0c", 1, true), "what the next one costs\n" .. text)
	Mock.Leave(state, slots[6])
	Mock.Click(slots[6])
	local dialog = env.KnapsackConfirmDialog
	check(dialog and dialog:IsShown() and dialog.text:GetText():find("10g 0s 0c", 1, true), "asks first")
	Mock.Click(dialog.yes)
	Mock.Advance(state, 1)
	equal(state.bankBagSlots, 3, "bought")
	equal(state.money, 123456 - 100000, "for its price")
	check(not slots[4].forSale and slots[5].forSale, "the next slot is bought, not the one clicked")
	-- Without the gold for the next one it says so, and asks nothing.
	state.money = 5
	Mock.Click(slots[5])
	check(not dialog:IsShown(), "no question")
	check(state.chat[#state.chat]:find("not have enough gold", 1, true), "says why: " .. state.chat[#state.chat])

	-- Away from the bank the slots are as recorded, and nothing is bought.
	LeaveClassicBank(client)
	ns.ToggleBank()
	check(bank.bagBar:IsShown() and slots[5].forSale and not slots[5].live, "as recorded")
	Mock.Click(slots[5])
	check(not dialog:IsShown(), "nothing to buy away from the bank")
	Mock.Click(bank.bagToggle)
	check(not bank.bagBar:IsShown(), "hidden with its button")
	equal(env.KnapsackDB.settings.bankBar, false, "remembered")
	NoErrors(client)
end)

test("Classic: a bag goes into the bank bag slot it is dropped on", function()
	-- One bank bag slot bought, with no bag in it yet.
	local client = StartClassic(function(_, state)
		state.containers[-1] = { size = 28, items = {} }
		state.bankBagSlots = 1
		state.saved = { settings = { bankBar = true } }
	end)
	local state, ns = client.state, client.ns
	equal(table.concat(ns.C.BANK_BAGS, ","), "-1,5,6,7,8,9,10,11", "the bank's containers, not the enum's")
	VisitClassicBank(client)
	local slots = ns.bank.bagBar.slots
	local first = slots[2]
	equal(first.bag, 5, "the first bank bag slot is container 5")
	check(first:IsShown() and not first.forSale, "shown, and bought, though empty")
	check(slots[3].forSale, "the second is not bought")
	state.cursor = 4238 -- a Linen Bag held
	Mock.CallScript(first, "OnReceiveDrag")
	equal(state.bagMoves[1], "put 68", "into the first bank bag slot")
	NoErrors(client)
end)

test("Classic: the mailbox is read through the game's tooltip lines too", function()
	local client = StartClassic()
	OpenMailbox(client, {
		{ sender = "Aria", subject = "Oil", daysLeft = 10, items = { { id = 20749, charges = 2 } } },
	})
	Mock.Fire(client.state, "MAIL_CLOSED")
	local mail = client.env.KnapsackDB.characters["Vedek-Doomhowl"].mail
	equal(mail and mail.mails[1].items[1].charges, 2, "charges of mailed items")
	NoErrors(client)
end)

test("Classic: worn gear is marked too (the game has no equipment sets there)", function()
	local client = StartClassic()
	local state = client.state
	local bags = OpenBags(client)
	Mock.Equip(state, 0, 8, 16)
	Mock.Advance(state, 0.5)
	Mock.Unequip(state, 16, 0, 8)
	Mock.Advance(state, 0.5)
	check(TileFor(bags, 12345).worn:IsShown(), "the sword it wore")
	check(not TileFor(bags, 2210).worn:IsShown(), "the shield it did not")
	NoErrors(client)
end)

test("Classic: ItemRack's sets fill Equipment Sets", function()
	local listeners = {}
	local client = StartClassic(function(env, state)
		-- ItemRack's "heal", saved at level 70: the shirt and the staff in the
		-- bags, and an enchanted shield (the shield in the bags has none).
		state.containers[1].items[5] = { id = 16060 }
		state.containers[1].items[6] = { id = 1411 }
		env.ItemRackUser = { Sets = {
			heal = { equip = {
				[0] = "2512::::::::70::::::::::", -- the arrows: ammo, not gear
				[4] = "16060::::::::70::::::::::",
				[16] = "1411::::::::70::::::::::",
				[17] = "2210:1900:::::::70::::::::::",
				[1] = 0,
			} },
			["~CombatQueue"] = { equip = { [16] = "12345::::::::70::::::::::" } }, -- ItemRack's own workings
		} }
		env.ItemRack = {
			RegisterExternalEventListener = function(_, event, handler)
				listeners[event] = handler
			end,
		}
	end)
	local env, state = client.env, client.state
	local bags = OpenBags(client)
	equal(NameSet(Section(bags, "sets")), "Common White Shirt, Withered Staff", "the set's gear")
	check(Names(Section(bags, "junk").records):find("Buckler", 1, true), "not a shield enchanted otherwise")
	equal(Names(Section(bags, "equipment").records), "Green Sword of the Monkey", "nor the combat queue's sword")
	equal(Names(Section(bags, "ammo").records), "Rough Arrow", "ammo in a set stays ammo")
	equal(WornTiles(bags), "Common White Shirt, Withered Staff", "gear in a set counts as worn")
	check(listeners.ITEMRACK_SET_SAVED and listeners.ITEMRACK_SET_DELETED, "ItemRack says when its sets change")

	-- A set saved with the sword (by item ID alone, as older versions did), and
	-- "heal" deleted.
	env.ItemRackUser.Sets.dps = { equip = { [16] = "12345" } }
	listeners.ITEMRACK_SET_SAVED("ITEMRACK_SET_SAVED", "dps")
	Mock.Advance(state, 0.5)
	check(env.KnapsackDB.characters["Vedek-Doomhowl"].bags[0].items[8].inSet, "the sword is in a set now")
	env.ItemRackUser.Sets.heal = nil
	listeners.ITEMRACK_SET_DELETED("ITEMRACK_SET_DELETED", "heal")
	Mock.Advance(state, 0.5)
	OpenBags(client)
	OpenBags(client)
	equal(NameSet(Section(bags, "sets")), "Green Sword of the Monkey", "only the sword's set is left")
	NoErrors(client)
end)

--------------------------------------------------------------------------------

print(("\n%d passed, %d failed"):format(passed, failed))
if failed > 0 then
	os.exit(1)
end
