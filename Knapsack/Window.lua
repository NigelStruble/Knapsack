local _, ns = ...
local L, C, DB = ns.L, ns.C, ns.DB
local Items, Categories, Sort, Scanner, Tiles, W, Skin = ns.Items, ns.Categories, ns.Sort, ns.Scanner, ns.Tiles, ns.W, ns.Skin
local Mail, BagBar = ns.Mail, ns.BagBar

-- The bags, bank, mail and guild vault windows. Bags, bank and mail show their
-- items in sections by category; the guild vault shows one section per tab.
-- Each window shows one owner: a character, or a guild for the vault. The
-- logged-in character's bags (and bank, while at the bank) are live; the rest
-- comes from the snapshots in the saved data.

local Window = {}
ns.Window = Window

local _G = _G
local ipairs, pairs, format, lower, sort = ipairs, pairs, string.format, string.lower, table.sort
local min, max, ceil, floor, tremove = math.min, math.max, math.ceil, math.floor, table.remove

local PAD = 8
local HEADER_H = 32
local FOOTER_H = 24
local TITLE_H = 18
local GAP = 4
local SECTION_GAP = 14
local ROW_GAP = 6
local MIN_WIDTH = 420
local SCROLLBAR = 12
local SEARCH_MIN, SEARCH_MAX = 60, 180
local COMBINE_ICON = "bags-button-autosort-up"
local COMBINE_FALLBACK = "Interface\\Icons\\INV_Misc_Bag_08"
local SEARCH_ICON = "Interface\\Common\\UI-Searchbox-Icon" -- where the client has no search atlas

local KINDS = {
	bags = {
		frameName = "KnapsackBagsFrame",
		title = L["Bags"],
		columns = "columns",
		anchor = "BOTTOMRIGHT",
		x = -90,
		y = 110,
	},
	bank = {
		frameName = "KnapsackBankFrame",
		title = L["Bank"],
		columns = "bankColumns",
		anchor = "TOPLEFT",
		x = 50,
		y = -110,
	},
	guild = {
		frameName = "KnapsackGuildFrame",
		title = L["Guild Vault"],
		columns = "bankColumns",
		anchor = "TOPLEFT",
		x = 90,
		y = -150,
	},
	mail = {
		frameName = "KnapsackMailFrame",
		title = L["Mail"],
		columns = "bankColumns",
		anchor = "TOPLEFT",
		x = 70,
		y = -130,
	},
	-- Every character's items at once: typing searches them all.
	find = {
		frameName = "KnapsackFindFrame",
		title = L["Find"],
		columns = "bankColumns",
		anchor = "TOPLEFT",
		x = 110,
		y = -170,
		finder = true,
	},
}

local MIN_FIND = 2 -- letters to type before the Find window searches

local prototype = {}

--------------------------------------------------------------------------------
-- Building sections
--------------------------------------------------------------------------------

-- Fills in what sorting and drawing need (see Sort.lua for the sort fields).
-- The price, for the price orders, is the auction price where the options ask
-- for it and an auction addon knows one, and the vendor price otherwise;
-- rec.priceSource says which ("auction" or "vendor").
local function Prepare(records)
	local settings = DB.settings
	local byPrice = Sort.ByPrice(settings.sortMode)
	local auction = byPrice and settings.priceSource == "auction"
	for _, rec in ipairs(records) do
		local info = Items.Get(rec.link, rec.itemID)
		rec.info = info
		rec.itemID = rec.itemID or info.itemID
		rec.quality = rec.quality or info.quality
		rec.sortQuality = rec.quality or -1
		rec.sortName = info.lowerName or ""
		rec.sortClass = info.classID or 99
		rec.sortSub = info.subClassID or 99
		if info.complete then
			rec.value = (info.sellPrice or 0) * rec.count
		else
			rec.value = nil
		end
		if byPrice then
			local each = auction and Items.AuctionPrice(rec.link) or nil
			local source = each and "auction" or nil
			if not each and info.complete then
				each, source = info.sellPrice or 0, "vendor"
			end
			rec.unitPrice, rec.priceSource = each, source
			rec.price = each and each * rec.count or nil
		end
	end
end
Window.Prepare = Prepare

--------------------------------------------------------------------------------
-- Merging
--------------------------------------------------------------------------------

-- All stacks of an item can be shown as one tile with their total. Gear is
-- not merged: every piece is looked at on its own.
local function Mergeable(rec)
	return not rec.info.isGear
end

-- Stacks of the same item merge, whoever made them (Wizard Oils from two
-- enchanters) and at whatever level they were recorded (see Items.Key).
local function MergeKey(rec)
	return Items.Key(rec.link)
end

-- The tile of merged stacks is the stack that should be used up first, with
-- .count the total and .stacks all of them: of items with charges (Wizard
-- Oil), the one with the fewest charges left; of other items, the smallest
-- stack. An item with no charges left goes last, as it cannot be used.
local NO_CHARGES = math.huge

local function Charges(rec)
	local charges = rec.charges
	if not charges or charges <= 0 then
		return NO_CHARGES
	end
	return charges
end

local function UseFirst(a, b)
	local ca, cb = Charges(a), Charges(b)
	if ca ~= cb then
		return ca < cb
	end
	if a.count ~= b.count then
		return a.count < b.count
	end
	return a.position < b.position
end

local function Merge(records)
	local groups, merged = {}, {}
	for _, rec in ipairs(records) do
		if Mergeable(rec) then
			local key = MergeKey(rec)
			rec.mergeKey = key
			local group = groups[key]
			if group then
				group[#group + 1] = rec
			else
				groups[key] = { rec }
				merged[#merged + 1] = rec
			end
		else
			merged[#merged + 1] = rec
		end
	end
	for i, rec in ipairs(merged) do
		local group = rec.mergeKey and groups[rec.mergeKey]
		if group and group[1] == rec and #group > 1 then
			sort(group, UseFirst)
			local first, total = group[1], 0
			for _, stack in ipairs(group) do
				total = total + stack.count
				if stack.isNew then
					first.isNew = true
				end
			end
			first.stacks = group
			first.count = total
			if first.value then
				first.value = (first.info.sellPrice or 0) * total
			end
			if first.unitPrice then
				first.price = first.unitPrice * total
			end
			merged[i] = first
		end
	end
	return merged
end
Window.Merge = Merge

-- Whether a window's records are merged. The live bags and bank are not
-- while a merchant, mailbox, trade, auction house, bank or guild vault is
-- open (see Scanner.PanelOpen): those take a merged tile's first stack only.
local function Merging(live)
	return DB.settings.mergeStacks and not (live and Scanner.PanelOpen())
end

-- What a section's items are worth together. An item's rec.worth is junk's
-- vendor value, or, while sorting by price, the price it is sorted by; its
-- tile shows it when rec.showWorth, and the section's title the total.
local function Worth(records)
	local total = 0
	for _, rec in ipairs(records) do
		total = total + (rec.worth or 0)
	end
	return total
end

local function ShowValues(section)
	local show = DB.settings.junkValueText
	for _, rec in ipairs(section.records) do
		rec.worth, rec.showWorth = rec.value, show
	end
	section.money = Worth(section.records)
end

-- rec.priced: the item is sorted by its price (see Tooltip.lua).
local function ShowPrices(section)
	local show = DB.settings.priceText
	for _, rec in ipairs(section.records) do
		rec.worth, rec.showWorth, rec.priced = rec.price, show, true
	end
	section.money = Worth(section.records)
end

-- A pinned item that is not there: its icon, faded, keeps its place in
-- Pinned (see Tiles.Set), so the pins after it never move.
local function Placeholder(itemID, own)
	local link = "item:" .. itemID
	local info = Items.Get(link, itemID)
	return {
		placeholder = true,
		itemID = itemID,
		link = link,
		info = info,
		quality = info.quality,
		count = 0,
		live = own, -- the logged-in character's: it can unpin it
		mergeKey = "pin:" .. itemID, -- what it is, for keeping places
		category = Categories.PINNED,
		unusable = false,
	}
end

local function ByPosition(a, b)
	return (a.position or 0) < (b.position or 0)
end

-- The records of Pinned: each pin in the order pinned, its stacks in bag
-- order, or its placeholder.
local function PinnedRecords(list, pins, own)
	local byPin = {}
	for _, rec in ipairs(list or {}) do
		local group = byPin[rec.itemID]
		if not group then
			group = {}
			byPin[rec.itemID] = group
		end
		group[#group + 1] = rec
	end
	local records, seen = {}, {}
	for _, itemID in ipairs(pins) do
		if not seen[itemID] then
			seen[itemID] = true
			local group = byPin[itemID]
			if group then
				sort(group, ByPosition)
				for _, rec in ipairs(group) do
					records[#records + 1] = rec
				end
			else
				records[#records + 1] = Placeholder(itemID, own)
			end
		end
	end
	return records
end

-- One section per category that has items, in the category list's order.
-- opts.merge: merge stacks; opts.own: the logged-in character's items, so
-- items it cannot use can be marked; opts.sortMode: one order for every
-- category, junk included; opts.newFirst: new items (rec.isNew) in a New
-- section before the rest; opts.pins: the item IDs the character pinned (the
-- bags only), which go in Pinned unless it is hidden. Junk shows its vendor
-- values; while sorting by price, everything shows its price.
local function CategorySections(records, opts)
	opts = opts or {}
	Prepare(records)
	if opts.merge then
		records = Merge(records)
	end
	local pins = opts.pins
	if pins and (#pins == 0 or Categories.IsHidden(Categories.PINNED)) then
		pins = nil
	end
	local isPinned = {}
	for _, itemID in ipairs(pins or {}) do
		isPinned[itemID] = true
	end
	local tint = opts.own and DB.settings.unusableTint
	for _, rec in ipairs(records) do
		rec.unusable = tint and Items.Unusable(rec.link, rec.info) or false
		-- New items too: a category's moves take its items wherever they show.
		rec.category = isPinned[rec.itemID] and Categories.PINNED or Categories.Classify(rec, rec.info)
	end
	local new
	if opts.newFirst then
		local rest = {}
		new = {}
		for _, rec in ipairs(records) do
			-- A pinned item stays in its place, new or not.
			local list = (rec.isNew and rec.category ~= Categories.PINNED) and new or rest
			list[#list + 1] = rec
		end
		records = rest
	end
	local groups = {}
	for _, rec in ipairs(records) do
		local key = rec.category
		local list = groups[key]
		if not list then
			list = {}
			groups[key] = list
		end
		list[#list + 1] = rec
	end
	local settings = DB.settings
	local mode = opts.sortMode or settings.sortMode
	local sections = {}
	for _, entry in ipairs(Categories.List()) do
		local list = groups[entry.key]
		if entry.key == Categories.PINNED then
			if pins then
				sections[#sections + 1] = { key = entry.key, title = entry.name, records = PinnedRecords(list, pins, opts.own), category = true }
			end
		elseif list then
			local section = { key = entry.key, title = entry.name, records = list, category = true }
			local order = mode
			if entry.key == "junk" then
				order = opts.sortMode or (settings.junkByValue and "value") or settings.sortMode
			end
			Sort.Items(list, order)
			if Sort.ByPrice(order) then
				ShowPrices(section)
			elseif entry.key == "junk" then
				ShowValues(section)
			end
			sections[#sections + 1] = section
		end
	end
	if new and #new > 0 then
		Sort.Items(new, mode)
		local section = { key = "new", title = L["New"], records = new }
		if Sort.ByPrice(mode) then
			ShowPrices(section)
		end
		table.insert(sections, 1, section)
	end
	return sections
end
Window.CategorySections = CategorySections

-- New items: those the game marks new, and they stay new until the bags
-- close, even once looked at, so they do not jump back into their categories
-- while being looked at.
function prototype:MarkNew(records)
	local recent = self.recent
	for _, rec in ipairs(records) do
		local key = Items.Key(rec.link)
		if C.IsNewItem(rec.bag, rec.slot) then
			recent[rec.position] = key
		end
		rec.isNew = recent[rec.position] == key
	end
end

-- The free space of each bag family, as one "Free" section (a full family
-- shows 0: see Scanner.Space).
local function FreeSection(free, live)
	local entries = {}
	for _, entry in pairs(free) do
		entry.live = live
		entries[#entries + 1] = entry
	end
	if #entries == 0 then
		return nil
	end
	sort(entries, function(a, b)
		return a.family < b.family
	end)
	return { key = "free", title = L["Free"], free = entries }
end

--------------------------------------------------------------------------------
-- Keeping places
--------------------------------------------------------------------------------

-- While the bags (or the bank, at the bank) stay open, nothing shown moves:
-- * an item that leaves (sold, deposited, disenchanted, used up) leaves a gap;
-- * an item that stays keeps its tile, even where its category would now put
--   it elsewhere (it just became new: loot landed on its stack), and when its
--   link changes (a level gained: items are told apart by Items.Key);
-- * an item that comes in takes the first gap in its own section (gear swapped
--   for what was worn, an item bought back), or else in "Just added", a
--   section at the very end, after the free space, where it otherwise goes
--   last;
-- * the free space stays, showing 0 when the bags are full (Scanner.Space);
-- * sections keep their widths, and Just added starts a row of its own (see
--   Draw), so nothing beside them moves;
-- * the window grows downward, its top-left corner held where it is (see
--   Pin): growing upward from its bottom-right corner moved everything.
-- Closing the window lays it out afresh, as do the broom and changing the
-- settings, the categories or whose items are shown. (After BetterBags'
-- "Preserve Empty Slots as Gaps".)

local VACANT = { gap = true } -- the place of an item that has gone
local ARRIVED = "arrived" -- the section of items that came in while open

-- What an entry is, and where: one tile per item when stacks are merged.
local function Hash(rec)
	return rec.mergeKey or MergeKey(rec)
end

local function Spot(rec)
	return rec.stacks and "merged" or rec.position
end

-- Puts an item that came in into the first gap of a section's records.
local function Fill(records, rec)
	for i, entry in ipairs(records) do
		if entry.gap then
			records[i] = rec
			return true
		end
	end
	return false
end

-- Puts the model's live items in the places they had at the last refresh,
-- and remembers the places for the next one. Where places were kept,
-- model.kept is set, and model.widths has the sections' widths (see Draw).
function prototype:KeepPlaces(model)
	local sections = model.sections
	if not (DB.settings.keepPlaces and model.live and sections and (self.kind == "bags" or self.kind == "bank")) then
		self.places = nil
		return
	end
	-- Merged tiles and single stacks do not match up: a change between them
	-- (a mailbox or the bank opening) starts afresh.
	local sig = tostring(self.ownerKey) .. "|" .. tostring(Merging(true))
	local places = self.places
	if places and places.sig == sig then
		-- Everything there is now, by what it is, in whatever section, and the
		-- section each item would be in if laid out afresh.
		local byHash, fresh, home, now, free = {}, {}, {}, {}, nil
		for _, section in ipairs(sections) do
			if section.free then
				free = section
			else
				now[section.key] = section
				for _, rec in ipairs(section.records) do
					fresh[#fresh + 1] = rec
					home[rec] = section.key
					local hash = Hash(rec)
					local list = byHash[hash]
					if not list then
						list = {}
						byHash[hash] = list
					end
					list[#list + 1] = rec
				end
			end
		end
		-- Each place takes the same item in the same slot, or else the same
		-- item moved to another slot; a place whose item has gone stays empty.
		local placed, used = {}, {}
		for pass = 1, 2 do
			for s, remembered in ipairs(places.sections) do
				local got = placed[s] or {}
				placed[s] = got
				for i, entry in ipairs(remembered.entries) do
					if entry.hash and not got[i] then
						for _, rec in ipairs(byHash[entry.hash] or {}) do
							if not used[rec] and (pass == 2 or Spot(rec) == entry.spot) then
								got[i], used[rec] = rec, true
								break
							end
						end
					end
				end
			end
		end
		local result, byKey, arrived = {}, {}, nil
		for s, remembered in ipairs(places.sections) do
			local records = {}
			for i = 1, #remembered.entries do
				records[i] = placed[s][i] or VACANT
			end
			local section = { key = remembered.key, title = remembered.title, category = remembered.category, records = records }
			byKey[remembered.key] = section
			if remembered.key == ARRIVED then
				arrived = section
			else
				result[#result + 1] = section
			end
		end
		result[#result + 1] = free
		-- What came in: into a gap in its own section, else into one in Just
		-- added, else after the rest of Just added. A pin's placeholder only
		-- goes in the gap its item left, and waits for the next fresh layout
		-- if there is none.
		for _, rec in ipairs(fresh) do
			if not used[rec] then
				local own = byKey[home[rec]]
				if not (own and Fill(own.records, rec)) and not rec.placeholder then
					arrived = arrived or { key = ARRIVED, title = L["Just added"], records = {} }
					if not Fill(arrived.records, rec) then
						arrived.records[#arrived.records + 1] = rec
					end
				end
			end
		end
		result[#result + 1] = arrived
		-- A title with a total shows what is in the section now.
		local byPrice = Sort.ByPrice(DB.settings.sortMode)
		for _, section in ipairs(result) do
			local latest = now[section.key]
			if (latest and latest.money) or (section == arrived and byPrice) then
				section.money = Worth(section.records)
			end
		end
		model.sections = result
		model.kept, model.widths = true, places.widths
		sections = result
	end
	local remembered = {}
	for _, section in ipairs(sections) do
		if not section.free then
			local entries = {}
			for i, rec in ipairs(section.records) do
				entries[i] = rec.gap and {} or { hash = Hash(rec), spot = Spot(rec) }
			end
			remembered[#remembered + 1] = { key = section.key, title = section.title, category = section.category, entries = entries }
		end
	end
	self.places = { sig = sig, sections = remembered }
end

-- The next refresh lays the window out afresh.
function prototype:ForgetPlaces()
	self.places = nil
end

-- A category section with that category's items in Just added too, for
-- moving the whole category from its title's menu.
function prototype:WholeCategory(section)
	local arrived
	for _, shown in ipairs(self.sections or {}) do
		if shown.key == ARRIVED then
			arrived = shown
		end
	end
	if not arrived then
		return section
	end
	local records = {}
	for _, rec in ipairs(section.records) do
		records[#records + 1] = rec
	end
	for _, rec in ipairs(arrived.records) do
		if not rec.gap and rec.category == section.key then
			records[#records + 1] = rec
		end
	end
	return { key = section.key, title = section.title, category = section.category, records = records }
end

local function CharacterName(key)
	local char = DB.Character(key)
	if not char then
		return key or "?"
	end
	return C.ColorText(DB.DisplayName(char) or key, C.ClassColor(char.class))
end

function prototype:BagsModel()
	local key = self.ownerKey
	local char = DB.Character(key)
	local live = key == DB.PlayerKey()
	local containers = live and Scanner.LiveBags() or (char and char.bags)
	if not containers then
		return { message = format(L["Nothing recorded for %s yet."], CharacterName(key)) }
	end
	local records = Scanner.Records(containers, live)
	if live then
		self:MarkNew(records)
	end
	local sections = CategorySections(records, {
		merge = Merging(live),
		own = live,
		newFirst = live and DB.settings.newFirst,
		pins = Categories.Pins(key), -- that character's own
	})
	local used, total, free = Scanner.Space(containers)
	sections[#sections + 1] = FreeSection(free, live)
	local footer = format(L["%d/%d slots"], used, total)
	if not live then
		footer = footer .. "  |cff808080" .. format(L["updated %s"], C.TimeAgo(char.bagsTime)) .. "|r"
	end
	return {
		sections = sections,
		footer = footer,
		money = live and GetMoney() or char.money,
		live = live,
		containers = containers, -- for the bag slots
	}
end

function prototype:MailModel()
	local key = self.ownerKey
	local mails = Mail.List(key)
	if not mails then
		return {
			message = format(L["Nothing is known about %s's mail yet. Open a mailbox once with this character, or send it something from another."], CharacterName(key)),
		}
	end
	local sections = CategorySections(Mail.Records(mails), { own = key == DB.PlayerKey(), sortMode = "expires" })
	local items, count, money = Mail.Totals(mails)
	local char = DB.Character(key)
	local footer = format(items == 1 and L["%d item"] or L["%d items"], items) .. ", " .. format(count == 1 and L["%d mail"] or L["%d mails"], count)
	local more = char.mail and char.mail.more or 0
	if more > 0 then
		footer = footer .. "  |cffffd100" .. format(L["%d more waiting"], more) .. "|r"
	end
	local seen = char.mail and char.mail.time
	footer = footer .. "  |cff808080" .. (seen and format(L["mailbox seen %s"], C.TimeAgo(seen)) or L["mailbox not seen yet"]) .. "|r"
	local message
	if count == 0 then
		message = L["The mailbox is empty."]
	elseif items == 0 then
		message = L["No items in the mail, only letters or gold."]
	end
	return { sections = sections, footer = footer, money = money > 0 and money or nil, message = message }
end

function prototype:BankModel()
	local key = self.ownerKey
	local char = DB.Character(key)
	local live = key == DB.PlayerKey() and Scanner.BankOpen()
	if live then
		local state = Scanner.BankState()
		if state == "none" then
			-- The game says what the first tab takes: on Forever it is free.
			local tab = C.NextBankTab()
			local text = L["This character has no bank tab yet."]
			local cost = tab and C.Clean(tab.tabCost)
			if tab then
				text = C.Clean(tab.purchasePromptBody) or text
				local title = C.Clean(tab.purchasePromptTitle)
				if title and title ~= "" then
					text = "|cffffd100" .. title .. "|r\n" .. text
				end
				if cost and cost > 0 then
					text = text .. "\n" .. format(L["It costs %s."], C.Money(cost))
				end
			end
			return { live = true, message = text, unlock = tab ~= nil, unlockCost = cost }
		elseif state == "loading" then
			return { live = true, message = L["The bank is still loading..."] }
		end
	end
	local containers = live and Scanner.LiveBank() or (char and char.bank)
	if not containers then
		return {
			message = format(L["%s's bank has not been recorded yet. Visit a banker once with this character."], CharacterName(key)),
		}
	end
	local own = key == DB.PlayerKey()
	local sections = CategorySections(Scanner.Records(containers, live), { merge = Merging(live), own = own })
	local used, total, free = Scanner.Space(containers)
	local message = #sections == 0 and L["The bank is empty."] or nil
	-- At the bank, items dragged onto the free space go into the bank.
	sections[#sections + 1] = FreeSection(free, live)
	local footer = format(L["%d/%d slots"], used, total)
	if not live then
		footer = footer .. "  |cff808080" .. format(L["updated %s"], C.TimeAgo(char.bankTime)) .. "|r"
	end
	return {
		sections = sections,
		footer = footer,
		live = live,
		message = message,
		containers = containers, -- for the bank bag slots (Classic)
		bankBagSlots = live and C.BankBagSlots() or (char and char.bankBagSlots),
	}
end

function prototype:GuildModel()
	local guild = DB.Guild(self.ownerKey)
	if not guild then
		return { message = L["No guild vault recorded yet. Open your guild vault once to record it."] }
	end
	local records = Scanner.GuildRecords(guild)
	Prepare(records)
	local byTab = {}
	for _, rec in ipairs(records) do
		local list = byTab[rec.tab]
		if not list then
			list = {}
			byTab[rec.tab] = list
		end
		list[#list + 1] = rec
	end
	local sections, unseen = {}, 0
	for tab = 1, #(guild.tabs or {}) do
		local stored = guild.tabs[tab]
		local list = byTab[tab]
		if list then
			sort(list, function(a, b)
				return a.position < b.position
			end)
			sections[#sections + 1] = { key = "tab" .. tab, title = stored.name or format(L["Tab %d"], tab), records = list }
		elseif stored.viewable and not stored.items then
			unseen = unseen + 1
		end
	end
	local footer = format(L["updated %s"], C.TimeAgo(guild.time))
	if unseen > 0 then
		footer = footer .. "  |cff808080" .. format(L["%d tabs not seen yet"], unseen) .. "|r"
	end
	if #sections == 0 then
		return { footer = footer, money = guild.money, message = L["The guild vault is empty, or none of its tabs could be seen."] }
	end
	return { sections = sections, footer = footer, money = guild.money }
end

--------------------------------------------------------------------------------
-- Finding an item anywhere
--------------------------------------------------------------------------------

-- Everywhere your items are, as { title, records }: what each character has
-- on, its bags, bank and mail (the logged-in character first), then each
-- guild vault. Gear is only known for characters that have logged in since
-- Knapsack began recording it.
local function Places()
	local places = {}
	local playerKey = DB.PlayerKey()
	local characters = DB.CharacterList()
	for i, entry in ipairs(characters) do
		if entry.key == playerKey then
			table.insert(characters, 1, tremove(characters, i))
			break
		end
	end
	for _, entry in ipairs(characters) do
		local key, char = entry.key, entry.char
		local own = key == playerKey
		local name = C.ColorText(DB.DisplayName(char) or key, C.ClassColor(char.class))
		local equipped = own and Scanner.LiveEquipped() or char.equipped
		if equipped then
			places[#places + 1] = { title = format(L["%s: equipped"], name), records = Scanner.EquippedRecords(equipped) }
		end
		local bags = own and Scanner.LiveBags() or char.bags
		if bags then
			places[#places + 1] = { title = format(L["%s: bags"], name), records = Scanner.Records(bags) }
		end
		local bank = (own and Scanner.BankOpen()) and Scanner.LiveBank() or char.bank
		if bank then
			places[#places + 1] = { title = format(L["%s: bank"], name), records = Scanner.Records(bank) }
		end
		local mails = Mail.List(key)
		if mails then
			places[#places + 1] = { title = format(L["%s: mail"], name), records = Mail.Records(mails) }
		end
	end
	for _, entry in ipairs(DB.GuildList()) do
		local name = "|cff40ff40" .. (entry.guild.name or entry.key) .. "|r"
		places[#places + 1] = { title = format(L["%s: guild vault"], name), records = Scanner.GuildRecords(entry.guild) }
	end
	return places
end

function prototype:FindModel()
	local test = self.searchTest
	if not test or #self.search < MIN_FIND then
		return { message = L["Type part of an item's name to find it on all your characters: equipped, in their bags, banks and mail, and in your guild vaults. Keywords work too: boe, soulbound, epic, ilvl>30 and more (point at the box)."] }
	end
	local sections, total = {}, 0
	for i, place in ipairs(Places()) do
		local records = place.records
		Prepare(records)
		local found = {}
		for _, rec in ipairs(records) do
			if test(rec) then
				found[#found + 1] = rec
			end
		end
		if #found > 0 then
			if DB.settings.mergeStacks then
				found = Merge(found)
			end
			Sort.Items(found, DB.settings.sortMode)
			for _, rec in ipairs(found) do
				total = total + rec.count
			end
			local section = { key = "place" .. i, title = place.title, records = found }
			if Sort.ByPrice(DB.settings.sortMode) then
				ShowPrices(section)
			end
			sections[#sections + 1] = section
		end
	end
	if #sections == 0 then
		return { message = format(L["None of your characters has anything called \"%s\"."], self.searchText) }
	end
	return { sections = sections, footer = format(L["%d found in %d places"], total, #sections) }
end

function prototype:BuildModel()
	if self.kind == "bags" then
		return self:BagsModel()
	elseif self.kind == "bank" then
		return self:BankModel()
	elseif self.kind == "mail" then
		return self:MailModel()
	elseif self.kind == "find" then
		return self:FindModel()
	end
	return self:GuildModel()
end

--------------------------------------------------------------------------------
-- Section titles
--------------------------------------------------------------------------------

local titlePool = {}

local function Title_OnEnter(self)
	local section = self.section
	if not section or not section.category then
		return
	end
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:SetText(section.title, 1, 1, 1)
	if section.key == Categories.PINNED then
		GameTooltip:AddLine(L["Pinned items keep their places, in the order you pinned them. Each character pins its own."], 0.8, 0.8, 0.8, true)
		GameTooltip:AddLine(L["Alt+right-click an item, or drop it here, to pin it. Middle-click or Alt+right-click a pinned item to unpin it."], 0.8, 0.8, 0.8, true)
	else
		GameTooltip:AddLine(L["Drop an item here to keep that item in this category."], 0.8, 0.8, 0.8, true)
		GameTooltip:AddLine(L["Middle-click an item to put it back where it belongs."], 0.8, 0.8, 0.8, true)
	end
	GameTooltip:AddLine(L["Drag this title onto another category to move this one there."], 0.6, 0.6, 0.6, true)
	GameTooltip:AddLine(L["Right-click for more: at the bank or a mailbox, to move all its items."], 0.6, 0.6, 0.6, true)
	GameTooltip:Show()
end

local function Title_OnLeave(self)
	if GameTooltip:IsOwned(self) then
		GameTooltip:Hide()
	end
end

-- An item held on the cursor and dropped on a title goes to that category.
local function Title_TakeItem(self)
	local section = self.section
	local kind, itemID = GetCursorInfo()
	if section and section.category and kind == "item" and itemID then
		ClearCursor()
		Categories.Assign(itemID, section.key)
		return true
	end
	return false
end

-- The categories the window shows just before and just after one. Moving a
-- category passes over the ones it does not show (nothing in them, or
-- hidden), so that every move can be seen.
local function ShownNeighbours(window, key)
	local shown = {}
	for _, section in ipairs(window and window.sections or {}) do
		if section.category then
			shown[#shown + 1] = section.key
		end
	end
	for i, k in ipairs(shown) do
		if k == key then
			return shown[i - 1], shown[i + 1]
		end
	end
end

local function Title_OnClick(self, button)
	if Title_TakeItem(self) then
		return
	end
	local section = self.section
	if button ~= "RightButton" or not section or not section.category then
		return
	end
	local key = section.key
	local window = self.window
	MenuUtil.CreateContextMenu(self, function(_, root)
		root:CreateTitle(Categories.Name(key))
		-- At the bank or a mailbox: move the whole category.
		if window and ns.Transfer.AddToMenu(root, window, window:WholeCategory(section)) then
			root:CreateDivider()
		end
		if key ~= Categories.CATCH_ALL then
			root:CreateButton(L["Hide this category"], function()
				Categories.SetHidden(key, true)
			end)
		end
		local before, after = ShownNeighbours(window, key)
		if before then
			root:CreateButton(L["Move up"], function()
				Categories.MoveTo(key, before)
			end)
		end
		if after then
			root:CreateButton(L["Move down"], function()
				Categories.MoveTo(key, after)
			end)
		end
		root:CreateButton(L["Category settings..."], function()
			ns.Options.Open("categories", key)
		end)
	end)
end

--------------------------------------------------------------------------------
-- Dragging a title moves its category
--------------------------------------------------------------------------------

-- Drag a category's title and let go over another category: it takes that
-- category's place. While dragging, its name follows the mouse and the
-- category whose place it would take is outlined. Over New it goes first,
-- over the free space or Just added last; let go anywhere else and nothing
-- moves.
-- This is not the game's own dragging: letting go of that over one of
-- Blizzard's item buttons hands the button the drop, and an item button takes
-- a drop as a click, which picks its item up. Instead the mouse is followed
-- from the press on the title until its button comes up.

local DRAG_DISTANCE = 6 -- how far the mouse goes before a press is a drag
local drag -- { window, key, x, y, moving }
local dragFrame -- follows the mouse, with the category's name
local dropBox -- outlines the category whose place it would take

-- The mouse in a window's content, from its top-left corner, downward.
local function MouseInContent(window)
	local content = window.content
	local left, top = content:GetLeft(), content:GetTop()
	if not (left and top) then
		return nil
	end
	local x, y = GetCursorPosition()
	local scale = content:GetEffectiveScale()
	return x / scale - left, top - y / scale
end

-- The section under the mouse, the space after it in its row and below it
-- down to the next row included. Nil away from the items.
function prototype:SectionAtMouse()
	if not self.scroll:IsMouseOver() then
		return nil
	end
	local x, y = MouseInContent(self)
	if not x then
		return nil
	end
	local found
	for _, section in ipairs(self.sections or {}) do
		local area = section.area
		if area then
			if area.top > y then
				break -- the rows after the mouse
			end
			if not found or area.top > found.area.top or area.left <= x then
				found = section -- the first in its row, or one starting left of the mouse
			end
		end
	end
	return found
end

-- The category a dragged one would take the place of: the one under the
-- mouse; over New, the first; over what comes after the categories (the free
-- space, Just added), the last.
function prototype:DropTarget()
	local over = self:SectionAtMouse()
	if not over or over.category then
		return over
	end
	local first, last, beforeAll
	for _, section in ipairs(self.sections) do
		if section == over and not first then
			beforeAll = true
		end
		if section.category then
			first = first or section
			last = section
		end
	end
	if beforeAll then
		return first
	end
	return last
end

local function EndDrag(drop)
	local ending = drag
	drag = nil
	dragFrame:Hide()
	dropBox:Hide()
	if drop and ending and ending.moving then
		local target = ending.window:DropTarget()
		if target and target.key ~= ending.key then
			Categories.MoveTo(ending.key, target.key)
		end
	end
end

local function Drag_OnUpdate()
	local current = drag
	if not current or not current.window:IsVisible() then
		EndDrag(false)
		return
	end
	if not IsMouseButtonDown("LeftButton") then
		EndDrag(true)
		return
	end
	local x, y = GetCursorPosition()
	if not current.moving then
		local dx, dy = x - current.x, y - current.y
		if dx * dx + dy * dy < DRAG_DISTANCE * DRAG_DISTANCE then
			return
		end
		current.moving = true
		dragFrame:SetAlpha(1)
	end
	local scale = UIParent:GetEffectiveScale()
	dragFrame:ClearAllPoints()
	dragFrame:SetPoint("LEFT", UIParent, "BOTTOMLEFT", x / scale + 16, y / scale)
	GameTooltip:Hide() -- items' tooltips, as the mouse passes over them
	local window = current.window
	local target = window:DropTarget()
	if target and target.key ~= current.key then
		local area = target.area
		dropBox:ClearAllPoints()
		dropBox:SetPoint("TOPLEFT", window.content, "TOPLEFT", area.left - 3, -(area.top - 3))
		dropBox:SetSize(area.width + 6, area.height + 6)
		dropBox:Show()
	else
		dropBox:Hide()
	end
end

local function CreateDragFrames()
	dragFrame = CreateFrame("Frame", nil, UIParent)
	dragFrame:SetFrameStrata("TOOLTIP")
	dragFrame:SetHeight(TITLE_H + 4)
	W.Background(dragFrame, W.COLORS.window)
	dragFrame.edges = W.Border(dragFrame)
	dragFrame.text = dragFrame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	dragFrame.text:SetPoint("LEFT", 6, 0)
	Skin.Font(dragFrame.text)
	dragFrame:SetScript("OnUpdate", Drag_OnUpdate)
	dragFrame:Hide()

	dropBox = CreateFrame("Frame", nil, UIParent)
	dropBox.fill = W.Background(dropBox, W.COLORS.accent, "ARTWORK")
	dropBox.edges = W.Border(dropBox)
	dropBox:Hide()
	Window.dragFrame, Window.dropBox = dragFrame, dropBox -- for the tests
end

-- A press on a title may be the start of a drag (see Drag_OnUpdate).
local function Title_OnMouseDown(self, button)
	local section, window = self.section, self.window
	if button ~= "LeftButton" or not (section and section.category and window) or GetCursorInfo() then
		return -- an item held goes into the category instead (Title_OnClick)
	end
	if not dragFrame then
		CreateDragFrames()
	end
	local x, y = GetCursorPosition()
	drag = { window = window, key = section.key, x = x, y = y }
	local accent = W.COLORS.accent -- the skin's, which can change
	for _, edge in ipairs(dragFrame.edges) do
		W.Paint(edge, accent)
	end
	for _, edge in ipairs(dropBox.edges) do
		W.Paint(edge, accent)
	end
	dropBox.fill:SetColorTexture(accent[1], accent[2], accent[3], 0.15)
	dragFrame.text:SetText(section.title)
	dragFrame:SetWidth(floor(dragFrame.text:GetStringWidth() + 12))
	dragFrame:SetAlpha(0) -- until the mouse moves
	dragFrame:Show()
	dropBox:SetParent(window.content)
	dropBox:SetFrameLevel(window.content:GetFrameLevel() + 10)
	dropBox:Hide()
end

local function NewTitle()
	local title = CreateFrame("Button", nil, UIParent)
	title:RegisterForClicks("AnyUp")
	title.text = title:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	title.text:SetPoint("LEFT", 1, 0)
	title.text:SetJustifyH("LEFT")
	title.text:SetWordWrap(false)
	title:SetScript("OnEnter", Title_OnEnter)
	title:SetScript("OnLeave", Title_OnLeave)
	title:SetScript("OnClick", Title_OnClick)
	title:SetScript("OnMouseDown", Title_OnMouseDown)
	title:SetScript("OnReceiveDrag", Title_TakeItem)
	Skin.Font(title.text)
	return title
end

function prototype:AcquireTitle(section)
	local title = tremove(titlePool) or NewTitle()
	title:SetParent(self.content)
	title:SetHeight(TITLE_H)
	title.section, title.window = section, self
	local count
	if section.free then
		count = 0
		for _, entry in ipairs(section.free) do
			count = count + entry.count
		end
	else
		count = 0
		for _, rec in ipairs(section.records) do
			if not (rec.gap or rec.placeholder) then
				count = count + 1
			end
		end
	end
	local text = section.title .. "  |cff808080" .. count .. "|r"
	if section.money and section.money > 0 then
		text = text .. "   " .. C.Money(section.money)
	end
	title.text:SetText(text)
	title.width = floor(title.text:GetStringWidth() + 6)
	title:EnableMouse(section.category == true)
	title:Show()
	self.titles[#self.titles + 1] = title
	return title
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------

function prototype:ReleaseTitles()
	for i = #self.titles, 1, -1 do
		local title = self.titles[i]
		title:Hide()
		title:ClearAllPoints()
		title.section = nil
		titlePool[#titlePool + 1] = title
		self.titles[i] = nil
	end
end

-- The tiles are drawn again where they are, the first over the first item and
-- so on, and Blizzard's button over a tile stays while the tile shows the same
-- slot. In the bags, every item sold or put in the bank draws the window a few
-- times in the next second, and hiding those buttons and showing them again
-- lost the click on the next item when it came then.
function prototype:Draw(model)
	local old = self.tiles
	self.tiles = {}
	self:ReleaseTitles()
	self.live = model.live and true or false -- its items can be used and moved
	self.sections = model.sections
	local settings = DB.settings
	local size = settings.tileSize
	local columns = max(4, settings[self.spec.columns] or 12)
	local fullWidth = columns * size + (columns - 1) * GAP
	local content = self.content
	local level = content:GetFrameLevel() + 2
	local compact = settings.compact
	local x, y, rowHeight = 0, 0, 0
	-- While places are kept, each section keeps the width it had, though its
	-- title's count or total changes (in a row of small sections, that would
	-- move the ones after it), and Just added, which grows as things come in,
	-- starts a row of its own, so growing never moves it.
	local keptWidths = model.kept and model.widths or nil
	local widths = {}

	local sections = model.sections or {}
	for _, section in ipairs(sections) do
		local items = section.records or section.free
		local count = #items
		local cols = min(count, columns)
		local rows = ceil(count / cols)
		local title = self:AcquireTitle(section)
		local arrived = section.key == ARRIVED
		local kept = keptWidths and not arrived and keptWidths[section.key]
		local width = min(fullWidth, max(cols * size + (cols - 1) * GAP, kept or title.width))
		widths[section.key] = width
		local height = TITLE_H + rows * size + (rows - 1) * GAP
		if x > 0 and (not compact or arrived or x + width > fullWidth) then
			y = y + rowHeight + ROW_GAP
			x, rowHeight = 0, 0
		end
		title:SetPoint("TOPLEFT", content, "TOPLEFT", x, -y)
		title:SetWidth(width)
		-- Where it is drawn, for dropping a dragged title on it.
		section.area = { left = x, top = y, width = width, height = height }
		for i, item in ipairs(items) do
			local n = #self.tiles + 1
			local tile = old[n]
			if tile then
				old[n] = nil
				Tiles.Keep(tile, level)
			else
				tile = Tiles.Acquire(content, level)
			end
			if section.free then
				Tiles.SetFree(tile, item, size)
			elseif item.gap then
				Tiles.SetGap(tile, size)
			else
				Tiles.Set(tile, item, size)
			end
			local col, row = (i - 1) % cols, floor((i - 1) / cols)
			tile:SetPoint("TOPLEFT", content, "TOPLEFT", x + col * (size + GAP), -(y + TITLE_H + row * (size + GAP)))
			if model.live and item.bag and item.slot then
				Tiles.Secure.Attach(tile, item.bag, item.slot)
			else
				Tiles.Secure.Detach(tile)
			end
			self.tiles[n] = tile
		end
		x = x + width + SECTION_GAP
		rowHeight = max(rowHeight, height)
	end
	for _, tile in pairs(old) do -- tiles no longer needed
		Tiles.Release(tile)
	end
	if self.places then
		self.places.widths = widths
	end
	local contentHeight = y + rowHeight

	if model.message then
		self.message:SetText(model.message)
		self.message:SetWidth(max(fullWidth, MIN_WIDTH - 2 * PAD) - 20)
		self.message:ClearAllPoints()
		self.message:SetPoint("TOPLEFT", content, "TOPLEFT", 10, -(contentHeight + (contentHeight > 0 and 10 or 16)))
		self.message:Show()
		contentHeight = contentHeight + ceil(self.message:GetStringHeight()) + 32
	else
		self.message:Hide()
	end
	-- The bank's first tab, when the character has none yet.
	local unlock = self.unlockButton
	if unlock then
		unlock:SetShown(model.unlock and model.message ~= nil)
		if unlock:IsShown() then
			unlock.text:SetText((model.unlockCost or 0) > 0 and L["Buy bank tab"] or L["Unlock bank tab"])
			unlock:ClearAllPoints()
			unlock:SetPoint("TOPLEFT", self.message, "BOTTOMLEFT", 0, -10)
			contentHeight = contentHeight + 34
		end
	end

	self.footer:SetText(model.footer or "")
	self.money:SetText(model.money and C.Money(model.money) or "")
	self.moneyButton:SetWidth(max(1, floor(self.money:GetStringWidth() + 4)))

	-- The bag slots, between the items and the footer.
	local bar = self.bagBar
	local barHeight = 0
	if bar then
		local wanted = settings[self.barSetting] and true or false
		local show = wanted and model.containers ~= nil
		bar:SetShown(show)
		self.bagToggle:SetSelected(wanted)
		if show then
			BagBar.Update(bar, model.containers, model.live, model.bankBagSlots)
			barHeight = BagBar.HEIGHT
		end
	end
	self.scroll:SetPoint("BOTTOMRIGHT", -PAD, FOOTER_H + 6 + barHeight)

	-- Size the window to its contents, scrolling past most of the screen
	-- height. While it keeps places it grows downward from its top-left
	-- corner (see Pin) and scrolls rather than run off the bottom of the
	-- screen, where the game would push it back up.
	if model.kept then
		self:Pin()
	else
		self:Unpin()
	end
	local scale = self:GetScale()
	local screen = UIParent:GetHeight() / scale
	local chrome = HEADER_H + FOOTER_H + 10 + barHeight
	local room = floor(screen * 0.8)
	if self.pinnedTop then
		room = min(room, floor(self.pinnedTop))
	end
	local visible = max(min(contentHeight, room - chrome), 40)
	local scrolling = contentHeight > visible
	local width = max(MIN_WIDTH, fullWidth + 2 * PAD + (scrolling and SCROLLBAR or 0))
	self:SetSize(width, visible + chrome)
	self.scroll:SetContentHeight(contentHeight, visible)
	self:LayoutHeader()

	self:ApplySearch()
	self:CheckTooltip()
end

-- A redraw can move Blizzard's buttons out from under the mouse; a tooltip
-- left behind for one of them would point at the wrong item.
function prototype:CheckTooltip()
	local owner = GameTooltip:GetOwner()
	if not owner then
		return
	end
	for _, tile in ipairs(self.tiles) do
		local button = Tiles.Secure.Attached(tile)
		if button == owner then
			if not button:IsMouseOver() then
				GameTooltip:Hide()
			end
			return
		end
	end
end

-- Whether a tile shows an item in the given bag (any of its stacks, when
-- merged), or that bag's free space.
local function InBag(tile, bag)
	local rec = tile.record
	if not rec then
		return tile.free ~= nil and tile.free.bag == bag
	end
	for _, stack in ipairs(rec.stacks or { rec }) do
		if stack.bag == bag then
			return true
		end
	end
	return false
end

-- Dims the tiles that do not match the search (see Search.lua), or, while the
-- mouse is on one of the bag slots, the items that are not in that bag.
function prototype:ApplySearch()
	local test, bag = self.searchTest, self.highlightBag
	for _, tile in ipairs(self.tiles) do
		local rec = tile.record
		local match = not test or (rec ~= nil and test(rec))
		if bag ~= nil then
			match = InBag(tile, bag)
		end
		Tiles.SetMatch(tile, match)
	end
end

function prototype:HighlightBag(bag)
	self.highlightBag = bag
	self:ApplySearch()
end

-- In the Find window typing searches everything again; elsewhere it dims
-- what does not match.
function prototype:SetSearch(text)
	self.searchText = text or ""
	self.search = lower(self.searchText)
	self.searchTest = ns.Search.Compile(self.search)
	if self.spec.finder then
		self:QueueFind()
	else
		self:ApplySearch()
	end
end

function prototype:UpdateCooldowns()
	for _, tile in ipairs(self.tiles) do
		Tiles.UpdateCooldown(tile)
	end
end

function prototype:Refresh()
	if not self:IsShown() then
		self.dirty = true
		return
	end
	self.dirty = false
	self:UpdateHeader()
	local model = self:BuildModel()
	self:KeepPlaces(model)
	self:Draw(model)
end

--------------------------------------------------------------------------------
-- Owner (whose bags, bank or guild vault)
--------------------------------------------------------------------------------

function prototype:DefaultOwner()
	if self.kind ~= "guild" then
		return DB.PlayerKey()
	end
	local char = DB.PlayerCharacter()
	if char and char.guild and DB.Guild(char.guild) then
		return char.guild
	end
	local list = DB.GuildList()
	return list[1] and list[1].key
end

function prototype:OwnerChoices()
	local choices = {}
	local player = DB.Player()
	local realm = player and player.realmName
	if self.kind == "guild" then
		for _, entry in ipairs(DB.GuildList()) do
			local text = entry.guild.name or entry.key
			if entry.guild.realm and entry.guild.realm ~= realm then
				text = text .. " |cff808080- " .. entry.guild.realm .. "|r"
			end
			choices[#choices + 1] = { value = entry.key, text = text }
		end
	else
		for _, entry in ipairs(DB.CharacterList()) do
			local char = entry.char
			local text = C.ColorText(DB.DisplayName(char) or entry.key, C.ClassColor(char.class))
			if char.realm and char.realm ~= realm then
				text = text .. " |cff808080- " .. char.realm .. "|r"
			end
			choices[#choices + 1] = { value = entry.key, text = text }
		end
	end
	return choices
end

function prototype:SetOwner(key)
	self.ownerKey = key or self:DefaultOwner()
	self.owner:Refresh()
	self:Refresh()
end

-- Header pieces that depend on the owner.
function prototype:UpdateHeader()
	local key = self.ownerKey
	local valid
	if self.kind == "guild" then
		valid = key ~= nil and DB.Guild(key) ~= nil
	else
		valid = key ~= nil and (key == DB.PlayerKey() or DB.Character(key) ~= nil)
	end
	if not valid then
		self.ownerKey = self:DefaultOwner()
	end
	self.owner:Refresh()
	if self.vaultButton then
		local char = DB.Character(self.ownerKey)
		self.vaultButton:SetActive(char and char.guild and DB.Guild(char.guild) ~= nil)
	end
	local own = self.ownerKey == DB.PlayerKey()
	if self.blizzardButton then
		self.blizzardButton:SetShown((ns.Takeover.bank and Scanner.BankOpen() and own) and true or false)
	end
	if self.combineButton then
		-- The bags can always be tidied; the bank only while at the bank.
		local show = own and (self.kind == "bags" or Scanner.BankOpen())
		self.combineButton:SetShown(show and true or false)
		self.combineButton:SetActive(not ns.Stack.Running())
	end
	self:LayoutHeader()
end

-- Buttons go left and right along the header; the search box takes what is
-- left in between, up to SEARCH_MAX, so a wide window keeps an empty stretch
-- of header to drag it by.
function prototype:LayoutHeader()
	local header = self.header
	-- The window's name is as wide as its text, in whatever font the skin gave it.
	local label = self.titleLabel
	if label then
		label:SetWidth(ceil(label.text:GetStringWidth()) + 6)
	end
	local left = PAD
	for _, widget in ipairs(self.leftWidgets) do
		if widget:IsShown() then
			widget:ClearAllPoints()
			widget:SetPoint("LEFT", header, "LEFT", left, 0)
			left = left + widget:GetWidth() + 4
		end
	end
	local right = 3
	for _, widget in ipairs(self.rightWidgets) do
		if widget:IsShown() then
			widget:ClearAllPoints()
			widget:SetPoint("RIGHT", header, "RIGHT", -right, 0)
			right = right + widget:GetWidth() + 4
		end
	end
	local room = self:GetWidth() - left - right - 8
	self.searchBox:ClearAllPoints()
	self.searchBox:SetPoint("RIGHT", header, "RIGHT", -(right + 4), 0)
	if self.spec.finder then
		self.searchBox:SetPoint("LEFT", header, "LEFT", left, 0) -- the whole header is for typing
	else
		self.searchBox:SetWidth(max(SEARCH_MIN, min(SEARCH_MAX, room)))
	end
end

--------------------------------------------------------------------------------
-- Position
--------------------------------------------------------------------------------

function prototype:RestorePosition()
	local spec = self.spec
	local saved = DB.positions[spec.frameName]
	self.pinnedTop = nil
	self:ClearAllPoints()
	if type(saved) == "table" and saved[1] then
		self:SetPoint(saved[1], UIParent, saved[1], saved[2] or 0, saved[3] or 0)
	else
		self:SetPoint(spec.anchor, UIParent, spec.anchor, spec.x, spec.y)
	end
end

-- The bags keep their bottom-right corner in place as they grow and shrink,
-- the other windows their top-left corner (but see Pin).
function prototype:SavePosition()
	local anchor = self.spec.anchor
	local scale = self:GetScale()
	local x, y
	if anchor == "BOTTOMRIGHT" then
		x = (self:GetRight() or 0) - UIParent:GetWidth() / scale
		y = self:GetBottom() or 0
	else
		x = self:GetLeft() or 0
		y = (self:GetTop() or 0) - UIParent:GetHeight() / scale
	end
	self.pinnedTop = nil
	self:ClearAllPoints()
	self:SetPoint(anchor, UIParent, anchor, x, y)
	DB.positions[self.spec.frameName] = { anchor, x, y }
end

-- While the window keeps places, it is held by its top-left corner where that
-- is now, so it grows downward and to the right, and nothing shown in it
-- moves (the bags would grow upward and to the left). Laid out afresh, it
-- goes back to where it was left.
function prototype:Pin()
	if self.pinnedTop then
		return
	end
	local left, top = self:GetLeft(), self:GetTop()
	if left and top then
		self:ClearAllPoints()
		self:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
		self.pinnedTop = top
	end
end

function prototype:Unpin()
	if self.pinnedTop then
		self:RestorePosition()
	end
end

function prototype:ApplyScale()
	self:SetScale(DB.settings.scale)
	self:RestorePosition()
end

--------------------------------------------------------------------------------
-- Creating a window
--------------------------------------------------------------------------------

local function SearchBox(parent, window)
	local box = CreateFrame("EditBox", nil, parent)
	box:SetHeight(20)
	box:SetAutoFocus(false)
	box:SetFontObject(GameFontHighlightSmall)
	box.bg = W.Background(box, W.COLORS.control)
	W.Border(box)
	box.icon = box:CreateTexture(nil, "OVERLAY")
	C.SetIcon(box.icon, "common-search-magnifyingglass", SEARCH_ICON)
	box.icon:SetSize(11, 11)
	box.icon:SetPoint("LEFT", 5, 0)
	box.placeholder = box:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	box.placeholder:SetPoint("LEFT", 18, 0)
	box.placeholder:SetText(L["Search"])

	-- The x at the end empties the box and lets go of the keyboard, like
	-- Escape does. It shows while there is text, or the box has the keyboard.
	box:SetTextInsets(18, 20, 0, 0)
	local clear = CreateFrame("Button", nil, box)
	clear:SetSize(16, 16)
	clear:SetPoint("RIGHT", -2, 0)
	clear.icon = clear:CreateTexture(nil, "ARTWORK")
	C.SetIcon(clear.icon, "common-search-clearbutton", "Interface\\FriendsFrame\\ClearBroadcastIcon")
	clear.icon:SetSize(10, 10)
	clear.icon:SetPoint("CENTER")
	clear.icon:SetAlpha(0.6)
	clear:SetScript("OnEnter", function(self)
		self.icon:SetAlpha(1)
	end)
	clear:SetScript("OnLeave", function(self)
		self.icon:SetAlpha(0.6)
	end)
	clear:SetScript("OnClick", function()
		box:SetText("")
		box:ClearFocus()
	end)
	clear:Hide()
	box.clear = clear
	local function UpdateClear(self)
		self.clear:SetShown(self:GetText() ~= "" or self:HasFocus())
	end

	box:SetScript("OnTextChanged", function(self)
		local text = self:GetText()
		self.placeholder:SetShown(text == "")
		UpdateClear(self)
		window:SetSearch(text)
	end)
	box:SetScript("OnEditFocusGained", UpdateClear)
	box:SetScript("OnEditFocusLost", UpdateClear)
	box:SetScript("OnEscapePressed", function(self)
		self:SetText("")
		self:ClearFocus()
	end)
	box:SetScript("OnEnterPressed", function(self)
		self:ClearFocus()
	end)
	-- What can be typed (see Search.lua).
	box:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:SetText(L["Search"], 1, 1, 1)
		GameTooltip:AddLine(L["Part of a name, or a keyword:"], 0.8, 0.8, 0.8)
		GameTooltip:AddLine("boe, bou, soulbound, tradable, junk, common, uncommon, rare, epic, legendary, gear, consumable, reagent, tradegoods, recipe, quest, new, charges, unusable", 1, 0.82, 0, true)
		GameTooltip:AddLine(L["An item level: ilvl>30, ilvl<=20. Several words must all match. ! turns a word around: !soulbound."], 0.8, 0.8, 0.8, true)
		GameTooltip:Show()
	end)
	box:SetScript("OnLeave", W.HideTooltip)
	return box
end

-- Unlocking (or buying) a bank tab has to happen in the game's own secure
-- code: Blizzard's purchase button (BankPanelPurchaseButtonScriptTemplate,
-- whose click opens the game's confirmation, which does it) lies over a
-- button that looks like the rest. Without it, the game's bank window does.
local function UnlockButton(parent)
	local button = W.Button(parent, L["Unlock bank tab"], 150, 24)
	local bankType = _G.Enum and _G.Enum.BankType and _G.Enum.BankType.Character
	local ok, secure = pcall(CreateFrame, "Button", nil, button, "BankPanelPurchaseButtonScriptTemplate")
	if ok and secure and bankType then
		secure:SetAttribute("overrideBankType", bankType)
		secure:SetAllPoints(button)
		secure:SetFrameLevel(button:GetFrameLevel() + 2)
		secure:HookScript("OnEnter", function()
			button:GetScript("OnEnter")(button)
		end)
		secure:HookScript("OnLeave", function()
			button:GetScript("OnLeave")(button)
		end)
		button.secure = secure
	else
		button:SetScript("OnClick", function()
			ns.Takeover.ToggleBlizzardBank()
		end)
	end
	button:Hide()
	return button
end

-- Blizzard's broom (its "Clean Up Bags" button) is a whole button, frame and
-- all, so it looks tiny at button size. Its frame is cropped off, so the
-- broom fills Knapsack's button.
local BROOM_CROP = 0.14

local function Broom(texture)
	texture:SetSize(18, 18)
	local atlas = _G.C_Texture and _G.C_Texture.GetAtlasInfo and _G.C_Texture.GetAtlasInfo(COMBINE_ICON)
	local file = atlas and (atlas.file or atlas.filename)
	if file and atlas.leftTexCoord then
		local l, r, t, b = atlas.leftTexCoord, atlas.rightTexCoord, atlas.topTexCoord, atlas.bottomTexCoord
		local x, y = (r - l) * BROOM_CROP, (b - t) * BROOM_CROP
		texture:SetTexture(file)
		texture:SetTexCoord(l + x, r - x, t + y, b - y)
	elseif atlas then
		texture:SetAtlas(COMBINE_ICON)
	else
		texture:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	end
end

function Window.Create(kind)
	local spec = KINDS[kind]
	local frame = CreateFrame("Frame", spec.frameName, UIParent)
	for name, method in pairs(prototype) do
		frame[name] = method
	end
	frame.kind, frame.spec = kind, spec
	frame.tiles, frame.titles, frame.buttons = {}, {}, {}
	frame.search, frame.searchText = "", ""
	frame.recent = {} -- [bag * 1000 + slot] = Items.Key, new items until the window closes
	frame:SetFrameStrata("MEDIUM")
	frame:SetToplevel(true)
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:SetSize(MIN_WIDTH, 200)
	frame:SetScale(DB.settings.scale)
	frame:RestorePosition()

	W.Background(frame, W.COLORS.window)
	W.Border(frame)
	local bar = frame:CreateTexture(nil, "BORDER")
	bar:SetPoint("TOPLEFT", 1, -1)
	bar:SetPoint("TOPRIGHT", -1, -1)
	bar:SetHeight(HEADER_H - 1)
	W.Paint(bar, W.COLORS.title)

	-- Drag any empty part of the window to move it: the header, the space
	-- between items and categories, or the footer.
	local function StartMoving()
		frame:StartMoving()
	end
	local function StopMoving()
		frame:StopMovingOrSizing()
		frame:SavePosition()
	end
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", StartMoving)
	frame:SetScript("OnDragStop", StopMoving)

	local header = CreateFrame("Frame", nil, frame)
	header:SetPoint("TOPLEFT")
	header:SetPoint("TOPRIGHT")
	header:SetHeight(HEADER_H)
	header:EnableMouse(true)
	header:RegisterForDrag("LeftButton")
	header:SetScript("OnDragStart", StartMoving)
	header:SetScript("OnDragStop", StopMoving)
	frame.header = header

	local close = CreateFrame("Button", nil, header, "UIPanelCloseButton")
	close:SetSize(24, 24)
	close:SetScript("OnClick", function()
		frame:Hide()
	end)
	frame.close = close

	frame.owner = W.Dropdown(header, nil, 130, function()
		return frame:OwnerChoices()
	end, function()
		return frame.ownerKey
	end, function(value)
		frame:SetOwner(value)
	end, { placeholder = spec.title })
	W.SetTooltip(frame.owner, spec.title, kind == "guild" and L["Choose which guild vault to look at."]
		or L["Choose whose items to look at. Other characters show what they had when you last played them."])

	-- LayoutHeader places these, left to right and right to left. The Find
	-- window is for everyone at once: no owner.
	frame.leftWidgets, frame.rightWidgets = { frame.owner }, { close }
	if spec.finder then
		frame.owner:Hide()
		frame.leftWidgets = {}
	end

	-- The bank, mail, guild vault and Find windows would look alike, so their
	-- header names them, after the character menu ("Vedek  Bank"). The bags
	-- have their Bank, Mail and Vault buttons instead. Not mouse-enabled: the
	-- header drags through it.
	if kind ~= "bags" then
		local label = CreateFrame("Frame", nil, header)
		label:SetHeight(22)
		label.text = label:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
		label.text:SetPoint("LEFT", 2, 0)
		label.text:SetText(spec.title)
		frame.titleLabel = label
		frame.leftWidgets[#frame.leftWidgets + 1] = label
	end
	local function AddButton(button, onRight)
		local list = onRight and frame.rightWidgets or frame.leftWidgets
		list[#list + 1] = button
		frame.buttons[#frame.buttons + 1] = button
		return button
	end

	if kind == "bags" then
		AddButton(W.Button(header, L["Bank"], 44, 22, function()
			ns.ToggleBank(frame.ownerKey)
		end, L["Show this character's bank, from anywhere."]))
		AddButton(W.Button(header, L["Mail"], 40, 22, function()
			ns.ToggleMail(frame.ownerKey)
		end, L["Show what waits in this character's mailbox, and when it goes back. Recorded at the mailbox, and when your characters mail each other."]))
		if C.hasGuildBank then
			frame.vaultButton = AddButton(W.Button(header, L["Vault"], 44, 22, function()
				local char = DB.Character(frame.ownerKey)
				ns.ToggleGuild(char and char.guild)
			end, L["Show this character's guild vault as it was when last opened. Open the guild vault once to record it."]))
			-- Keep the tooltip when disabled, so it can say why.
			frame.vaultButton:SetMotionScriptsWhileDisabled(true)
		end
		AddButton(W.IconButton(header, 22, "questlog-icon-setting", "Interface\\Icons\\INV_Misc_Gear_01", function()
			ns.Options.Toggle()
		end, L["Options"]), true)
	elseif kind == "bank" then
		frame.blizzardButton = AddButton(W.Button(header, L["Blizzard"], 60, 22, function()
			ns.Takeover.ToggleBlizzardBank()
		end, C.isClassic and L["Show the game's own bank window. Hiding it again ends the visit to the bank."]
			or L["Show the game's own bank window, to buy bank tabs or change their settings."]))
	end
	if kind == "bags" or kind == "bank" then
		-- Shift-click, at the bank: fill this side's partial stacks from the
		-- other side first.
		local text = kind == "bank"
			and (L["Fills up partial stacks of the same item in the bank, so they take fewer slots."] .. "\n"
				.. L["Shift-click to fill them up from your bags first."])
			or (L["Fills up partial stacks of the same item, so they take fewer slots."] .. "\n"
				.. L["Shift-click at the bank to fill them up from the bank first."])
		frame.combineButton = AddButton(W.IconButton(header, 22, COMBINE_FALLBACK, false, function()
			ns.Stack.Start(kind, IsShiftKeyDown())
		end, L["Combine stacks"], text), true)
		Broom(frame.combineButton.icon)
		frame.combineButton:SetMotionScriptsWhileDisabled(true)
	end
	if kind == "bags" then
		frame.findButton = AddButton(W.IconButton(header, 22, "common-search-magnifyingglass", SEARCH_ICON, function()
			ns.OpenFind(frame.searchBox:GetText())
		end, L["Find"], L["Find an item on all your characters: equipped, in their bags, banks and mail, and in your guild vaults."]), true)
	end

	frame.searchBox = SearchBox(header, frame)
	if spec.finder then
		frame.searchBox.placeholder:SetText(L["Name of the item to find"])
	end

	local scroll, content = W.ScrollFrame(frame)
	scroll:SetPoint("TOPLEFT", PAD, -(HEADER_H + 4))
	scroll:SetPoint("BOTTOMRIGHT", -PAD, FOOTER_H + 6)
	frame.scroll, frame.content = scroll, content

	-- Blizzard's buttons for the live items live inside the scrolling content.
	if kind == "bags" then
		Tiles.Secure.SetParent(C.BAGS, content)
	elseif kind == "bank" then
		Tiles.Secure.SetParent(C.BANK_BAGS, content)
	end

	frame.message = content:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	frame.message:SetJustifyH("LEFT")
	frame.message:SetTextColor(0.7, 0.7, 0.72)
	-- Classic has no bank tabs to unlock.
	if kind == "bank" and not C.isClassic then
		frame.unlockButton = UnlockButton(content)
		frame.buttons[#frame.buttons + 1] = frame.unlockButton
	end

	frame.footer = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.footer:SetPoint("BOTTOMLEFT", PAD, 8)

	-- The bags have their bag slots, and on Classic the bank its bank bag
	-- slots, shown and hidden with a button at the start of the footer.
	local bags, barTitle, barText, barIcon
	if kind == "bags" then
		frame.barSetting = "bagBar"
		bags, barIcon = C.BAGS, BagBar.ICON
		barTitle, barText = L["Bags"], L["Show or hide your bag slots, to change bags."]
	elseif kind == "bank" and C.isClassic then
		frame.barSetting = "bankBar"
		bags, barIcon = C.BANK_BAGS, BagBar.BANK_ICON
		barTitle, barText = L["Bank bags"], L["Show or hide the bank's bag slots, to change bank bags or buy more slots."]
	end
	if bags then
		frame.bagBar = BagBar.Create(frame, bags)
		frame.bagBar:SetPoint("BOTTOMLEFT", PAD, FOOTER_H + 4)
		frame.bagToggle = W.IconButton(frame, 18, barIcon, false, function()
			DB.Set(frame.barSetting, not DB.settings[frame.barSetting])
			frame:Refresh()
		end, barTitle, barText)
		frame.bagToggle:SetPoint("BOTTOMLEFT", PAD, 4)
		frame.bagToggle.icon:SetSize(14, 14)
		frame.buttons[#frame.buttons + 1] = frame.bagToggle
		frame.footer:ClearAllPoints()
		frame.footer:SetPoint("LEFT", frame.bagToggle, "RIGHT", 6, 0)
	end

	-- The gold. In the bags, pointing at it lists every character's gold.
	local moneyButton = CreateFrame("Button", nil, frame)
	moneyButton:SetPoint("BOTTOMRIGHT", -PAD, 4)
	moneyButton:SetSize(1, 18)
	frame.money = moneyButton:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	frame.money:SetPoint("RIGHT")
	frame.moneyButton = moneyButton
	if kind == "bags" then
		moneyButton:EnableMouse(true)
		moneyButton:SetScript("OnEnter", ns.Tooltip.ShowGold)
		moneyButton:SetScript("OnLeave", W.HideTooltip)
		moneyButton:RegisterForDrag("LeftButton")
		moneyButton:SetScript("OnDragStart", StartMoving)
		moneyButton:SetScript("OnDragStop", StopMoving)
	else
		moneyButton:EnableMouse(false)
	end

	frame.QueueRefresh = C.Debounce(0.05, function()
		frame:Refresh()
	end)
	-- Searching every character is not done on every key press.
	frame.QueueFind = C.Debounce(0.2, function()
		frame:Refresh()
	end)
	-- The time left on mail counts down while the window is open.
	if kind == "mail" then
		local elapsed = 0
		frame:SetScript("OnUpdate", function(self, delta)
			elapsed = elapsed + delta
			if elapsed >= 60 then
				elapsed = 0
				self:Refresh()
			end
		end)
	end
	frame:SetScript("OnShow", function(self)
		self:Refresh()
		if self.spec.finder then
			self.searchBox:SetFocus()
		end
	end)
	frame:SetScript("OnHide", function(self)
		self.recent = {}
		self:ForgetPlaces()
		if self.OnClosed then
			self:OnClosed()
		end
	end)

	_G.tinsert(_G.UISpecialFrames, spec.frameName)
	frame:Hide()

	Skin.Apply(function(S)
		if S.Shell then
			S.Shell(frame, { bottomBar = FOOTER_H + 4 })
		end
		if S.CloseButton then
			S.CloseButton(close)
		end
		if S.EditBox then
			S.EditBox(frame.searchBox)
		end
		if S.Button then
			S.Button(frame.owner.button)
			for _, button in ipairs(frame.buttons) do
				S.Button(button, { "icon" })
			end
		end
		Skin.Font(frame.footer)
		Skin.Font(frame.money)
		Skin.Font(frame.message)
		if frame.titleLabel then
			Skin.Font(frame.titleLabel.text)
			frame:LayoutHeader() -- the new font changes its width
		end
	end)
	return frame
end
