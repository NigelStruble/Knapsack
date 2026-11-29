local _, ns = ...
local C, DB = ns.C, ns.DB

-- Reads the bags, bank and guild vault, and keeps a snapshot of each in the
-- saved data, so they can be looked at from other characters and away from
-- the bank.
--
-- A container snapshot:
--   { size = 16, family = 0, items = { [slot] = { link = "...", count = 5, quality = 1 } } }
-- Items with charges also have .charges, the number left, soulbound items
-- .bound, and gear the character has worn .worn (see below).
-- A character stores .bags and .bank as [bagID] = container (containers have
-- .name, bags and Classic bank bags also the .link of the bag itself, bank
-- tabs an .icon), plus .bagsTime and .bankTime, and on Classic .bankBagSlots,
-- the bank bag slots bought. The mail is in .mail (see Mail.lua). The gear the
-- character has on is in .equipped[slot] = { link, count, quality, bound }
-- (1 head ... 19 tabard), with .equippedTime. A guild vault stores
-- .tabs[tab] = { name, icon, viewable, items, time }, .money and .time.

local Scanner = {}
ns.Scanner = Scanner

local _G = _G
local ipairs, pairs, next, wipe, time, sort = ipairs, pairs, next, wipe, time, table.sort
local tremove = table.remove

--------------------------------------------------------------------------------
-- Gear the character has worn, and gear in its equipment sets
--------------------------------------------------------------------------------

-- Gear counts as worn once the character has had it on: the GUID of each item
-- in its equipment slots is noted, at login and whenever its gear changes, in
-- char.worn[guid] = when last seen. Gear in one of its equipment sets counts
-- too. Gear never worn is what the character only picked up. Items not seen
-- for a year are forgotten.
local WORN_KEEP = 365 * 86400

local function WornList()
	local char = DB.PlayerCharacter()
	if not char then
		return nil
	end
	char.worn = char.worn or {}
	return char.worn
end

-- An equipment set is one of the game's (the equipment manager of the Retail
-- engine Forever runs on, which is where ItemRack Forever keeps its sets) or
-- one of ItemRack's own. ItemRack, made for clients with no equipment manager
-- (Anniversary), keeps them in ItemRackUser.Sets[name].equip[slot] = the
-- item's string without its "item:"; the sets named "~..." are its own
-- workings (the combat queue). As in ItemRack's own tooltips, an item in the
-- bags is in a set when it is the item saved there, with the same enchant and
-- gems, whatever level the set was saved at (see Items.Key). A set saved by
-- item ID alone, as older versions of ItemRack did, takes any copy. Returns
-- { keys = [Items.Key] = true, ids = [itemID] = true }, or nil without
-- ItemRack.
local function ItemRackItems()
	local user = _G.ItemRackUser
	local sets = type(user) == "table" and user.Sets
	if type(sets) ~= "table" then
		return nil
	end
	local items = { keys = {}, ids = {} }
	for name, set in pairs(sets) do
		local equip = type(name) == "string" and name:sub(1, 1) ~= "~" and type(set) == "table" and set.equip
		if type(equip) == "table" then
			for _, id in pairs(equip) do
				id = tostring(id)
				local itemID = tonumber(id:match("^(%d+)"))
				if itemID and itemID > 0 then
					if id:find(":", 1, true) then
						items.keys[ns.Items.Key("item:" .. id)] = true
					else
						items.ids[itemID] = true
					end
				end
			end
		end
	end
	return items
end

-- Whether the gear in a bag slot is in one of the character's equipment sets.
-- itemRack: from ItemRackItems.
local function InSet(itemRack, bag, slot, link, itemID)
	if C.InEquipmentSet(bag, slot) then
		return true
	end
	return itemRack ~= nil and (itemRack.keys[ns.Items.Key(link)] or itemRack.ids[itemID]) == true
end

-- Whether the gear in a bag slot is gear the character has worn. worn: from
-- WornList.
local function Worn(worn, bag, slot, inSet)
	local guid = worn and C.BagItemGUID(bag, slot)
	if guid and worn[guid] then
		worn[guid] = time() -- still around: kept another year
		return true
	end
	return inSet
end

--------------------------------------------------------------------------------
-- Reading containers
--------------------------------------------------------------------------------

-- extra: also note what only matters in the live bags (locked items, quest
-- items); none of it is saved.
local function ReadContainer(bag, extra)
	local size = C.NumSlots(bag)
	local container = { size = size, family = size > 0 and C.BagFamily(bag) or 0, items = {} }
	local worn = size > 0 and WornList()
	local itemRack = size > 0 and ItemRackItems() or nil
	if size > 0 then
		container.name = C.Clean(C.BagName(bag))
		container.link = C.BagLink(bag) -- the bag itself, if it is one worn in a slot
	end
	for slot = 1, size do
		local info = C.ContainerItem(bag, slot)
		local link = info and C.Clean(info.hyperlink)
		if link then
			local item = { link = link, count = info.stackCount or 1, quality = C.Clean(info.quality) }
			item.charges = ns.Items.Charges(link, info.itemID, C.BagTooltip, bag, slot)
			item.bound = C.Clean(info.isBound) and true or nil -- soulbound, so not Bind on Equip any more
			if ns.Items.Get(link, info.itemID).isGear then
				item.inSet = InSet(itemRack, bag, slot, link, info.itemID) or nil
				item.worn = Worn(worn, bag, slot, item.inSet) or nil
			end
			if extra then
				item.itemID = info.itemID
				item.icon = info.iconFileID
				item.locked = info.isLocked
				local quest = C.QuestInfo(bag, slot)
				if quest then
					item.isQuest = (quest.isQuestItem or quest.questID) and true or false
					item.questStarter = (quest.questID and not quest.isActive) and true or false
				end
			end
			container.items[slot] = item
		end
	end
	return container
end

local function ReadContainers(bags, extra)
	local containers = {}
	for _, bag in ipairs(bags) do
		local container = ReadContainer(bag, extra)
		if container.size > 0 then
			containers[bag] = container
		end
	end
	return containers
end

-- The copy that goes in the saved data, without the live-only fields.
local function Strip(containers)
	local copy = {}
	for bag, container in pairs(containers) do
		local items = {}
		for slot, item in pairs(container.items) do
			items[slot] = { link = item.link, count = item.count, quality = item.quality, charges = item.charges, bound = item.bound, worn = item.worn, inSet = item.inSet }
		end
		copy[bag] = {
			size = container.size,
			family = container.family,
			items = items,
			name = container.name,
			icon = container.icon,
			link = container.link,
		}
	end
	return copy
end
Scanner.Strip = Strip

--------------------------------------------------------------------------------
-- Records: one per item, for windows to sort and draw
--------------------------------------------------------------------------------

function Scanner.Records(containers, live)
	local records = {}
	for bag, container in pairs(containers) do
		for slot, item in pairs(container.items) do
			records[#records + 1] = {
				link = item.link,
				count = item.count or 1,
				quality = item.quality,
				charges = item.charges,
				bound = item.bound,
				worn = item.worn,
				inSet = item.inSet,
				itemID = item.itemID,
				icon = item.icon,
				bag = bag,
				slot = slot,
				position = bag * 1000 + slot,
				live = live,
				locked = item.locked,
				isQuest = item.isQuest,
				questStarter = item.questStarter,
			}
		end
	end
	return records
end

function Scanner.GuildRecords(guild)
	local records = {}
	for tab, stored in pairs(guild and guild.tabs or {}) do
		for slot, item in pairs(stored.items or {}) do
			records[#records + 1] = {
				link = item.link,
				count = item.count or 1,
				quality = item.quality,
				tab = tab,
				position = tab * 1000 + slot,
			}
		end
	end
	return records
end

-- Used and total slots of normal bags, and the free slots of each bag family:
-- free[family] = { count, bag, slot, name, family } where bag and slot are the
-- first free one and name is that bag's name. Every family the bags have is
-- there, a full one with count 0 and no bag or slot (named after its first
-- bag), so the free space does not come and go as the bags fill up and empty
-- (see Window.lua: keeping places). The Classic keyring is left out: it grows
-- by four slots whenever it fills up, so it always has a few free ones, which
-- are not room anything else can use.
function Scanner.Space(containers)
	local used, total, free = 0, 0, {}
	local bags = {}
	for bag in pairs(containers) do
		if bag ~= C.KEYRING then
			bags[#bags + 1] = bag
		end
	end
	sort(bags)
	for _, bag in ipairs(bags) do
		local container = containers[bag]
		local family = container.family or 0
		local entry = free[family]
		if not entry then
			entry = { count = 0, name = container.name, family = family }
			free[family] = entry
		end
		for slot = 1, container.size or 0 do
			if container.items[slot] then
				if family == 0 then
					used = used + 1
				end
			else
				if entry.count == 0 then
					entry.bag, entry.slot, entry.name = bag, slot, container.name
				end
				entry.count = entry.count + 1
			end
		end
		if family == 0 then
			total = total + (container.size or 0)
		end
	end
	return used, total, free
end

--------------------------------------------------------------------------------
-- The player's bags
--------------------------------------------------------------------------------

local liveBags
local bagsDirty = true

-- Between leaving the world (a loading screen, or logging out) and entering
-- it again, the client may already have emptied the bags and gold: nothing is
-- recorded then, or a logout would record a character with empty bags.
local inWorld = false

-- The latest read of the player's bags (read again after any change).
function Scanner.LiveBags()
	if bagsDirty or not liveBags then
		liveBags = ReadContainers(C.BAGS, true)
		bagsDirty = false
	end
	return liveBags
end

-- Records the bags, and tells the windows they changed. Should the character
-- not be known (see DB.Player), there is nothing to record them in, but the
-- live bags shown are still drawn again.
function Scanner.SaveBags()
	-- The backpack always has slots; none means the bags are not loaded.
	if not inWorld or C.NumSlots(C.BAGS[1]) == 0 then
		return
	end
	local char = DB.PlayerCharacter()
	if char then
		char.bags = Strip(Scanner.LiveBags())
		char.bagsTime = time()
	end
	ns.Send("bags", DB.PlayerKey())
end

local QueueBags = C.Debounce(0.1, Scanner.SaveBags)

function Scanner.BagsChanged()
	bagsDirty = true
	QueueBags()
end

--------------------------------------------------------------------------------
-- Item panels
--------------------------------------------------------------------------------

-- Windows that take items from the bags one slot at a time: a merchant, the
-- mailbox's send page, trade, the auction house, the bank and the guild vault.
-- A merged tile only hands over the stack under it, so while one of these is
-- open the live bags show every stack on its own (see Window.lua): at a
-- merchant, selling a merged tile's stacks one after another meant waiting
-- for the tile to be drawn with the next stack. "panels" is sent when that
-- changes.
local panels = {}

local function SetPanel(key, open)
	open = open and true or nil
	if panels[key] == open then
		return
	end
	panels[key] = open
	ns.Send("panels")
end

function Scanner.PanelOpen()
	return next(panels) ~= nil
end

-- Only the send page of the mailbox counts. Its frame may load with the
-- mailbox, so it is looked for each time the mailbox opens.
local sendMailHooked = false

local function SendMailFrame()
	local frame = _G.SendMailFrame
	if frame and not sendMailHooked and frame.HookScript then
		sendMailHooked = true
		frame:HookScript("OnShow", function()
			SetPanel("mail", true)
		end)
		frame:HookScript("OnHide", function()
			SetPanel("mail", false)
		end)
	end
	return sendMailHooked and frame or nil
end

C.On("MAIL_SHOW", function()
	local frame = SendMailFrame()
	SetPanel("mail", not frame or frame:IsShown())
end)
C.On("MAIL_CLOSED", function()
	SetPanel("mail", false)
end)
C.On("MERCHANT_SHOW", function()
	SetPanel("merchant", true)
end)
C.On("MERCHANT_CLOSED", function()
	SetPanel("merchant", false)
end)
C.On("TRADE_SHOW", function()
	SetPanel("trade", true)
end)
C.On("TRADE_CLOSED", function()
	SetPanel("trade", false)
end)
C.On("AUCTION_HOUSE_SHOW", function()
	SetPanel("auction", true)
end)
C.On("AUCTION_HOUSE_CLOSED", function()
	SetPanel("auction", false)
end)

--------------------------------------------------------------------------------
-- The bank
--------------------------------------------------------------------------------

local bankOpen = false

function Scanner.BankOpen()
	return bankOpen
end

-- The player's bank tabs, read now. Only meaningful at the bank.
function Scanner.LiveBank()
	local containers = ReadContainers(C.BANK_BAGS, true)
	local tabs = C.BankTabs()
	for bag, container in pairs(containers) do
		local tab = tabs[bag]
		if tab then
			container.name, container.icon = tab.name, tab.icon
		end
	end
	return containers
end

-- The bank as the client has it right now, at the bank: "ready", "loading"
-- (its tabs have not arrived yet: a moment after the bank opens) or "none"
-- (the character has no bank tab yet: on Forever even the free first one has
-- to be unlocked). Nil away from the bank. Until the bank has been open a
-- couple of seconds, no tabs means they have not arrived.
local GRACE = 2
local bankOpenedAt = 0

function Scanner.BankState()
	if not bankOpen then
		return nil
	end
	for _, bag in ipairs(C.BANK_BAGS) do
		if C.NumSlots(bag) > 0 then
			return "ready"
		end
	end
	if GetTime() - bankOpenedAt >= GRACE and C.BankTabCount() == 0 then
		return "none"
	end
	return "loading"
end

function Scanner.SaveBank()
	-- Away from the bank the client does not know its contents: never save then.
	-- Nor while it is still loading: that would record an empty bank.
	if not bankOpen or not inWorld or Scanner.BankState() == "loading" then
		return
	end
	local char = DB.PlayerCharacter()
	if char then
		char.bank = Strip(Scanner.LiveBank())
		char.bankTime = time()
		char.bankBagSlots = C.BankBagSlots()
	end
	ns.Send("bank", DB.PlayerKey())
end

local QueueBank = C.Debounce(0.1, Scanner.SaveBank)

-- The bank's tabs can arrive a moment after the bank opens: it is looked at
-- again until they have (up to ten seconds), then recorded and redrawn.
local function WaitForBank(tries)
	if not bankOpen then
		return
	end
	if Scanner.BankState() == "loading" and tries > 0 then
		C_Timer.After(0.5, function()
			WaitForBank(tries - 1)
		end)
	else
		Scanner.SaveBank()
		ns.Send("bank", DB.PlayerKey())
	end
end

local function BankOpened()
	if bankOpen then
		return
	end
	bankOpen = true
	bankOpenedAt = GetTime()
	SetPanel("bank", true)
	ns.Send("bankOpened")
	QueueBank()
	WaitForBank(20)
	-- Items can follow a moment after the tabs.
	C_Timer.After(1.5, Scanner.SaveBank)
end

local function BankClosed()
	if not bankOpen then
		return
	end
	bankOpen = false
	SetPanel("bank", false)
	ns.Send("bankClosed")
end

--------------------------------------------------------------------------------
-- The guild vault
--------------------------------------------------------------------------------

-- The server only sends a vault tab when asked (QueryGuildBankTab), and only
-- while the vault is open. Every viewable tab is asked for, one after another;
-- a tab is saved once it has arrived.

local guildOpen = false
local tabsLoaded = {} -- [tab] = true once the server has sent it this visit
local queriedAt = {} -- [tab] = GetTime() of our request
local queue = {}
local waitingTab

function Scanner.GuildOpen()
	return guildOpen
end

function Scanner.SaveGuild()
	if not guildOpen or not inWorld then
		return
	end
	local key = DB.PlayerGuildKey()
	if not key then
		return
	end
	local guild = DB.Guild(key, true)
	guild.name = C.Clean((GetGuildInfo("player"))) or guild.name
	local player = DB.Player()
	guild.realm = player and player.realmName or guild.realm
	guild.faction = UnitFactionGroup("player")
	guild.money = C.Clean(GetGuildBankMoney()) or guild.money
	guild.time = time()
	guild.tabs = guild.tabs or {}

	local numTabs = GetNumGuildBankTabs() or 0
	for tab = 1, numTabs do
		local name, icon, viewable = GetGuildBankTabInfo(tab)
		local stored = guild.tabs[tab] or {}
		guild.tabs[tab] = stored
		stored.name, stored.icon, stored.viewable = name, icon, viewable and true or false
		if viewable and tabsLoaded[tab] then
			local items, count = {}, 0
			for slot = 1, C.GUILD_BANK_SLOTS do
				local link = C.Clean(GetGuildBankItemLink(tab, slot))
				if link then
					local _, stack, _, _, quality = GetGuildBankItemInfo(tab, slot)
					items[slot] = { link = link, count = stack or 1, quality = C.Clean(quality) }
					count = count + 1
				end
			end
			-- An empty read just after asking may only mean the tab has not
			-- arrived yet; keep the old snapshot until the answer is trusted.
			local settled = GetTime() - (queriedAt[tab] or 0) >= 2
			if count > 0 or settled or not stored.items or not next(stored.items) then
				stored.items = items
				stored.time = time()
			end
		end
	end
	for tab = #guild.tabs, numTabs + 1, -1 do
		guild.tabs[tab] = nil
	end

	local char = DB.PlayerCharacter()
	if char then
		char.guild = key
	end
	ns.Send("guild", key)
end

local QueueGuild = C.Debounce(0.2, Scanner.SaveGuild)

local function QueryNext()
	waitingTab = nil
	if not guildOpen then
		return
	end
	local tab = tremove(queue, 1)
	if not tab then
		return
	end
	waitingTab = tab
	queriedAt[tab] = GetTime()
	QueryGuildBankTab(tab)
	-- If the server never answers, move on.
	C_Timer.After(3, function()
		if waitingTab == tab then
			QueryNext()
		end
	end)
end

local function GuildOpened()
	if guildOpen or not C.hasGuildBank then
		return
	end
	guildOpen = true
	SetPanel("guild", true)
	wipe(tabsLoaded)
	wipe(queriedAt)
	wipe(queue)
	for tab = 1, GetNumGuildBankTabs() or 0 do
		local _, _, viewable = GetGuildBankTabInfo(tab)
		if viewable then
			queue[#queue + 1] = tab
		end
	end
	QueryNext()
	-- Settled reads of every asked tab.
	C_Timer.After(2.5, QueueGuild)
end

local function GuildClosed()
	guildOpen = false
	SetPanel("guild", false)
	waitingTab = nil
	wipe(queue)
end

local function GuildSlotsChanged()
	if not guildOpen then
		return
	end
	local current = _G.GetCurrentGuildBankTab and _G.GetCurrentGuildBankTab()
	if current and current > 0 then
		tabsLoaded[current] = true -- the tab the game's window shows is loaded
	end
	if waitingTab then
		tabsLoaded[waitingTab] = true
		waitingTab = false
		C_Timer.After(0.3, QueryNext)
	end
	QueueGuild()
end

--------------------------------------------------------------------------------
-- The gear the character has on
--------------------------------------------------------------------------------

local FIRST_EQUIPPED, LAST_EQUIPPED = _G.INVSLOT_FIRST_EQUIPPED or 1, _G.INVSLOT_LAST_EQUIPPED or 19

-- What the player has on, as [slot] = { link, count, quality, bound }: 1 head
-- ... 19 tabard. The Classic ammo slot (0) only points at ammo in the bags,
-- which are searched anyway, so it is left out.
function Scanner.LiveEquipped()
	local equipped = {}
	for slot = FIRST_EQUIPPED, LAST_EQUIPPED do
		local link, quality, count = C.EquippedItem(slot)
		if link then
			equipped[slot] = { link = link, count = count, quality = quality, bound = C.EquippedItemBound(slot) or nil }
		end
	end
	return equipped
end

-- Records of the gear a character has on, for the Find window. All of it is
-- worn, of course.
function Scanner.EquippedRecords(equipped)
	local records = {}
	for slot, item in pairs(equipped) do
		records[#records + 1] = {
			link = item.link,
			count = item.count or 1,
			quality = item.quality,
			bound = item.bound,
			worn = true,
			equipSlot = slot,
			position = slot,
		}
	end
	return records
end

-- Records the gear the character has on, and notes its GUIDs as worn. If any
-- of it is new, the bags and bank are read again, so it shows as worn once it
-- is taken off. As with the bags, nothing is recorded between leaving the
-- world and entering it again, when the client may have emptied them.
local function NoteEquipped()
	if not inWorld then
		return
	end
	local char = DB.PlayerCharacter()
	if char then
		char.equipped = Scanner.LiveEquipped()
		char.equippedTime = time()
	end
	local worn, added = WornList(), false
	if worn then
		local now = time()
		for slot = FIRST_EQUIPPED, LAST_EQUIPPED do
			local guid = C.EquippedItemGUID(slot)
			if guid then
				added = added or not worn[guid]
				worn[guid] = now
			end
		end
	end
	if added then
		Scanner.BagsChanged()
		if bankOpen then
			QueueBank()
		end
	end
	ns.Send("equipped", DB.PlayerKey())
end

-- Forgets gear not seen for a year.
local function PruneWorn()
	local worn = WornList()
	local oldest = time() - WORN_KEEP
	for guid, seen in pairs(worn or {}) do
		if type(seen) ~= "number" or seen < oldest then
			worn[guid] = nil
		end
	end
end

--------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------

C.On("PLAYER_ENTERING_WORLD", function()
	inWorld = true
	DB.UpdatePlayerInfo()
	PruneWorn()
	NoteEquipped()
	Scanner.BagsChanged()
end)

-- Gear put on or taken off.
C.On("PLAYER_EQUIPMENT_CHANGED", C.Debounce(0.2, NoteEquipped))

-- An equipment set saved, changed or deleted: which gear is in a set, and so
-- counts as worn.
local function SetsChanged()
	Scanner.BagsChanged()
	if bankOpen then
		QueueBank()
	end
end
C.On("EQUIPMENT_SETS_CHANGED", SetsChanged)

-- ItemRack tells other addons when one of its own sets is saved or deleted.
C.On("PLAYER_LOGIN", function()
	local itemRack = _G.ItemRack
	local listen = type(itemRack) == "table" and itemRack.RegisterExternalEventListener
	if type(listen) == "function" then
		for _, event in ipairs({ "ITEMRACK_SET_SAVED", "ITEMRACK_SET_DELETED" }) do
			pcall(listen, itemRack, event, SetsChanged)
		end
	end
end)

C.On("PLAYER_LEAVING_WORLD", function()
	inWorld = false
end)

C.On("BAG_UPDATE", function(_, bag)
	if C.isBag[bag] then
		Scanner.BagsChanged()
	elseif C.isBankBag[bag] and bankOpen then
		QueueBank()
	end
end)

C.On("BAG_UPDATE_DELAYED", function()
	Scanner.BagsChanged()
	if bankOpen then
		QueueBank()
	end
end)

C.On("ITEM_LOCK_CHANGED", function(_, bag)
	if bag and C.isBankBag[bag] then
		if bankOpen then
			QueueBank()
		end
	else
		Scanner.BagsChanged()
	end
end)

-- Using up a charge may not change anything else in the bags, so after the
-- player casts the spell of an item with charges the bags are read again.
do
	local casts = CreateFrame("Frame")
	if pcall(casts.RegisterUnitEvent, casts, "UNIT_SPELLCAST_SUCCEEDED", "player") then
		casts:SetScript("OnEvent", function(_, _, unit, _, spellID)
			if unit == "player" and ns.Items.IsChargeSpell(C.Clean(spellID)) then
				C_Timer.After(0.5, Scanner.BagsChanged)
			end
		end)
	end
end

-- Items that had not loaded when the bags were read (their charges could not
-- be read yet) are read again once they have.
ns.Listen("items", function()
	Scanner.BagsChanged()
	if bankOpen then
		QueueBank()
	end
end)

C.On("BAG_NEW_ITEMS_UPDATED", Scanner.BagsChanged)
C.On("BAG_CONTAINER_UPDATE", Scanner.BagsChanged)
C.On("BAG_UPDATE_COOLDOWN", function()
	ns.Send("cooldowns")
end)

C.On("PLAYER_MONEY", function()
	if not inWorld then
		return
	end
	local char = DB.PlayerCharacter()
	if char then
		char.money = GetMoney()
	end
	ns.Send("money", DB.PlayerKey())
end)

C.On("PLAYER_LEVEL_UP", function(_, level)
	local char = DB.PlayerCharacter()
	if char then
		char.level = C.Clean(level) or UnitLevel("player")
	end
end)

C.On("PLAYER_GUILD_UPDATE", function(_, unit)
	if inWorld and (unit == nil or unit == "player") then
		DB.UpdatePlayerInfo()
		ns.Send("guildChanged")
	end
end)

-- Nothing else is recorded at logout: by then the bags are empty and the gold
-- is 0. Every change was recorded as it happened.
C.On("PLAYER_LOGOUT", function()
	local char = DB.PlayerCharacter()
	if char then
		char.seen = time()
	end
end)

C.On("BANKFRAME_OPENED", BankOpened)
C.On("BANKFRAME_CLOSED", BankClosed)
C.On("PLAYERBANKSLOTS_CHANGED", function()
	if bankOpen then
		QueueBank()
	end
end)
-- Classic: a bank bag slot bought, or a bank bag put in or taken out.
C.On("PLAYERBANKBAGSLOTS_CHANGED", function()
	if bankOpen then
		QueueBank()
	end
end)
-- A tab bought or unlocked: recorded, and the bank window drawn again even
-- if the new tab is still empty.
C.On("BANK_TABS_CHANGED", function()
	if bankOpen then
		QueueBank()
		ns.Send("bank", DB.PlayerKey())
	end
end)
C.On("BANK_TAB_SETTINGS_UPDATED", function()
	if bankOpen then
		QueueBank()
	end
end)

C.On("GUILDBANKFRAME_OPENED", GuildOpened)
C.On("GUILDBANKFRAME_CLOSED", GuildClosed)
C.On("GUILDBANKBAGSLOTS_CHANGED", GuildSlotsChanged)
C.On("GUILDBANK_UPDATE_MONEY", function()
	if guildOpen then
		QueueGuild()
	end
end)
C.On("GUILDBANK_UPDATE_TABS", function()
	if guildOpen then
		QueueGuild()
	end
end)

C.On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(_, kind)
	kind = C.Clean(kind)
	if kind == nil then
		return
	end
	if kind == C.BANKER then
		BankOpened()
	elseif kind == C.GUILD_BANKER then
		GuildOpened()
	end
end)

C.On("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(_, kind)
	kind = C.Clean(kind)
	if kind == nil then
		return
	end
	if kind == C.BANKER then
		BankClosed()
	elseif kind == C.GUILD_BANKER then
		GuildClosed()
	end
end)
