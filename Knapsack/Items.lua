local ADDON, ns = ...
local C = ns.C

-- Item details for display, sorting and categories, cached by item link.
-- What C_Item.GetItemInfoInstant knows (icon, item class) is there at once. The
-- name, quality and vendor price come from GetItemInfo, which is empty until
-- the client has loaded the item; those are requested, and "items" is sent
-- when they arrive so open windows can redraw.

local Items = {}
ns.Items = Items

local _G = _G
local ipairs, pairs, type, lower = ipairs, pairs, type, string.lower

local ItemClass = (_G.Enum and _G.Enum.ItemClass) or {}
local WEAPON, ARMOR, RECIPE = ItemClass.Weapon or 2, ItemClass.Armor or 4, ItemClass.Recipe or 9
local BOOK = ((_G.Enum and _G.Enum.ItemRecipeSubclass) or {}).Book or 0 -- a class's spells, such as a Codex

-- Equipment slots that are not worn gear, and worn gear without an item level
-- worth showing.
local NOT_GEAR = { [""] = true, INVTYPE_NON_EQUIP_IGNORE = true, INVTYPE_BAG = true, INVTYPE_QUIVER = true, INVTYPE_AMMO = true }
local NO_LEVEL = { INVTYPE_BODY = true, INVTYPE_TABARD = true }

local cache = {} -- [link] = info
local waiting = {} -- [itemID] = true while a load is requested

local function Complete(info, link)
	local name, _, quality, itemLevel, minLevel, _, _, maxStack, _, _, sellPrice, _, _, bindType = C.ItemInfo(link)
	if not name then
		return false
	end
	info.name = name
	info.lowerName = lower(name)
	info.quality = quality
	info.itemLevel = C.DetailedItemLevel(link) or itemLevel
	info.minLevel = minLevel -- the level the item itself asks for
	info.maxStack = maxStack
	info.sellPrice = sellPrice or 0
	info.bindType = bindType -- Enum.ItemBind: 1 on pickup, 2 on equip, 3 on use, 4 quest
	info.complete = true
	return true
end

-- itemID is the fallback for links that are not item links (caged pets,
-- keystones). The returned table is shared; do not change it.
--   isGear     worn equipment: weapons and armor, rings, trinkets, ...
--   showLevel  gear whose item level is worth showing (not shirts, tabards)
function Items.Get(link, itemID)
	local info = cache[link]
	if info and info.complete then
		return info
	end
	if not info then
		info = {}
		local id, _, _, equipLoc, icon, classID, subClassID = C.ItemInfoInstant(link)
		if not id and itemID then
			id, _, _, equipLoc, icon, classID, subClassID = C.ItemInfoInstant(itemID)
		end
		info.itemID = id or itemID or C.ItemIDFromLink(link)
		info.equipLoc, info.icon = equipLoc, icon
		info.classID, info.subClassID = classID, subClassID
		info.isGear = (classID == WEAPON or classID == ARMOR) and not NOT_GEAR[equipLoc or ""]
		info.showLevel = info.isGear and not NO_LEVEL[equipLoc]
		local name = C.NameFromLink(link)
		info.name = name
		info.lowerName = name and lower(name) or ""
		cache[link] = info
	end
	if not Complete(info, link) and info.itemID and not waiting[info.itemID] then
		waiting[info.itemID] = true
		C.RequestItem(info.itemID)
	end
	return info
end

C.On("GET_ITEM_INFO_RECEIVED", function(_, itemID, success)
	if itemID and waiting[itemID] then
		if success == false then
			return -- the server has no such item: it is not asked for again
		end
		waiting[itemID] = nil
		ns.Send("items")
	end
end)

--------------------------------------------------------------------------------
-- What an item is
--------------------------------------------------------------------------------

-- A link says more than what the item is: the level and specialization of
-- the character the game made the link for, so every link in the bags
-- changes when the character levels up, and on Forever who made a crafted
-- item that does not stack (Wizard Oils from two enchanters). Items.Key is
-- the link's item string without those: the same key, the same item.
--   item:id:enchant:gem1:gem2:gem3:gem4:suffix:unique:LEVEL:SPEC:...
local LINKED_FOR = "^(item:" .. ("[^:]*:"):rep(8) .. ")[^:]*:[^:]*"
local MAKER = "Player%-%d+%-%x+"

function Items.Key(link)
	local key = (link:match("|H(.-)|h") or link):gsub(MAKER, "")
	return (key:gsub(LINKED_FOR, "%1:"))
end

--------------------------------------------------------------------------------
-- Items the character cannot use
--------------------------------------------------------------------------------

-- The game writes what stops you using an item in red in its tooltip: a level,
-- class or skill you do not have, armor you cannot wear ("Plate"), a weapon
-- you cannot wield ("Sword"). A few red lines say nothing about using it.
local IGNORED = {}
for _, key in ipairs({ "ITEM_SCRAPABLE_NOT", "ITEM_DISENCHANT_NOT_DISENCHANTABLE", "CANNOT_UNEQUIP_COMBAT" }) do
	local text = _G[key]
	if type(text) == "string" then
		IGNORED[text] = true
	end
end
local DURABILITY = C.FormatPatterns(_G.DURABILITY_TEMPLATE) -- red when broken, still wearable

-- A recipe's tooltip also shows the item it makes, colored for the character
-- too: a level it has not reached, armor it cannot wear. None of that stops it
-- learning the recipe. The recipe's own lines are red for what does: a
-- profession, skill, specialization or reputation it lacks, or "Already
-- known". So for a recipe, level, class and race lines are left out, and so is
-- the right side, where armor and weapon types go; the recipe's own level is
-- in its item info. Clients put the made item's lines in different places, so
-- where a line is says nothing. (The game's IsUsableItem says no to recipes
-- the character can learn, so it is no help.)
local MADE_ITEM = {}
for _, key in ipairs({ "ITEM_MIN_LEVEL", "ITEM_LEVEL_RANGE", "ITEM_LEVEL_RANGE_CURRENT", "ITEM_CLASSES_ALLOWED", "ITEM_RACES_ALLOWED" }) do
	for _, pattern in ipairs(C.FormatPatterns(_G[key])) do
		MADE_ITEM[#MADE_ITEM + 1] = pattern
	end
end
local RETRIEVING = _G.RETRIEVING_ITEM_INFO -- red, in place of a made item still loading

local function IsRed(color)
	if type(color) ~= "table" then
		return false
	end
	local r, g, b = C.Clean(color.r), C.Clean(color.g), C.Clean(color.b)
	return (r and g and b and r > 0.9 and g < 0.2 and b < 0.2) and true or false
end

-- A line's text as the tooltip draws it, or nil.
local function LineText(text)
	text = C.Clean(text)
	return type(text) == "string" and C.PlainText(text) or nil
end

local function Harmless(text)
	return text and (IGNORED[text] or C.MatchesAny(text, DURABILITY))
end

local function HasRedLine(lines)
	for _, line in ipairs(lines) do
		if IsRed(line.leftColor) and not Harmless(LineText(line.leftText)) then
			return true
		end
		if IsRed(line.rightColor) then
			return true
		end
	end
	return false
end

-- For a recipe: whether one of its own lines is red, and whether the item it
-- makes is still loading.
local function RecipeRedLine(lines)
	local red, loading = false, false
	for _, line in ipairs(lines) do
		local text = LineText(line.leftText)
		if text and text == RETRIEVING then
			loading = true
		elseif IsRed(line.leftColor) and not Harmless(text) and not (text and C.MatchesAny(text, MADE_ITEM)) then
			red = true
		end
	end
	return red, loading
end

local unusable = {} -- [link] = true or false, for the logged-in character
local redRecipes = {} -- [link] = info, for the recipes in unusable that are red

-- True when the logged-in character cannot use the item: gear it cannot wear
-- or wield, recipes it cannot learn, and items it lacks the level or skill to
-- use. Nil while that cannot be told yet (the item has not loaded).
function Items.Unusable(link, info)
	local known = unusable[link]
	if known ~= nil then
		return known
	end
	if not info.complete then
		return nil
	end
	local result = false
	if info.classID == RECIPE and info.subClassID ~= BOOK then
		local lines = C.LinkTooltip(link)
		if not lines then
			return nil
		end
		local red, loading = RecipeRedLine(lines)
		result = red or (info.minLevel or 0) > (C.Clean(_G.UnitLevel("player")) or 0)
		if loading then
			return result -- not kept, so the next redraw reads it again
		end
		if result then
			redRecipes[link] = info
		end
	elseif info.isGear or info.classID == RECIPE or C.ItemSpell(link) then
		-- Books too: a book makes nothing, so all of its red lines count.
		local lines = C.LinkTooltip(link)
		if not lines then
			return nil
		end
		result = HasRedLine(lines)
	end
	unusable[link] = result
	return result
end

-- Levels, skills (a profession's skill-up too) and spells (a specialization
-- such as Armorsmith, a recipe learned) change what can be used. The 11.0
-- engine renamed the event for a spell learned to LEARNED_SPELL_IN_SKILL_LINE,
-- which Forever has; a client without one of these events never sends it.
local function Relearn()
	_G.wipe(unusable)
	_G.wipe(redRecipes)
	ns.Send("items")
end
for _, event in ipairs({ "PLAYER_LEVEL_UP", "SKILL_LINES_CHANGED", "NEW_RECIPE_LEARNED", "LEARNED_SPELL_IN_TAB",
	"LEARNED_SPELL_IN_SKILL_LINE" }) do
	C.On(event, C.Debounce(0.5, Relearn))
end

-- Reaching a standing can make a recipe learnable. Reputation changes all the
-- time (with each kill for a faction), so only the red recipes are read again,
-- and windows redraw only when one of them is no longer red.
local function RecheckRecipes()
	local list = {}
	for link, info in pairs(redRecipes) do
		list[#list + 1] = { link = link, info = info }
	end
	local changed = false
	for _, recipe in ipairs(list) do
		unusable[recipe.link], redRecipes[recipe.link] = nil, nil
		if Items.Unusable(recipe.link, recipe.info) ~= true then
			changed = true
		end
	end
	if changed then
		ns.Send("items")
	end
end
C.On("UPDATE_FACTION", C.Debounce(1, RecheckRecipes))

--------------------------------------------------------------------------------
-- Items with charges
--------------------------------------------------------------------------------

-- Items such as Wizard Oil have charges, and each one can have a different
-- number left. Only the tooltip of the item in its bag slot says how many
-- ("5 Charges"); a link's tooltip leaves them out. So the bags and bank are
-- read with their charges, which are recorded with the rest (see Scanner.lua).
local CHARGES = C.FormatPatterns(lower(_G.ITEM_SPELL_CHARGES or "%d |4Charge:Charges;"))
local NO_CHARGES = lower(_G.ITEM_SPELL_CHARGES_NONE or "No charges")

local hasCharges = {} -- [itemID] = true or false
local chargeSpells = {} -- [spellID] = true for the spells of items with charges

-- The number of charges a tooltip line gives, or nil.
local function ChargesIn(text)
	text = C.Clean(text)
	if type(text) ~= "string" then
		return nil
	end
	text = lower(C.PlainText(text))
	if text == NO_CHARGES then
		return 0
	end
	return C.MatchNumber(text, CHARGES)
end
Items.ChargesIn = ChargesIn

-- The charges left on an item, or nil for an item without charges. read(a, b)
-- gives the tooltip lines of the item where it is: C.BagTooltip(bag, slot),
-- C.InboxTooltip(mail, attachment), C.SendMailTooltip(attachment). itemID may
-- be nil. Each kind of item's tooltip is read once to learn whether it has
-- charges; after that only those with charges are read.
function Items.Charges(link, itemID, read, a, b)
	local info = Items.Get(link, itemID)
	local id = info.itemID
	if not id or info.isGear or hasCharges[id] == false then
		return nil
	end
	if hasCharges[id] == nil and not info.complete then
		return nil -- read again once the item has loaded
	end
	local lines = read(a, b)
	if not lines then
		return nil
	end
	for _, line in ipairs(lines) do
		local left = ChargesIn(line.leftText)
		if left then
			if not hasCharges[id] then
				hasCharges[id] = true
				local _, spellID = C.ItemSpell(link)
				if spellID then
					chargeSpells[spellID] = true
				end
			end
			return left
		end
	end
	hasCharges[id] = false
	return nil
end

-- Whether a spell the player cast may have used up a charge.
function Items.IsChargeSpell(spellID)
	return spellID ~= nil and chargeSpells[spellID] == true
end

--------------------------------------------------------------------------------
-- Auction prices
--------------------------------------------------------------------------------

-- What an item sells for on the auction house, one of it, as an auction addon
-- knows it: Auctionator, then TradeSkillMaster (its market value). Nil when
-- neither is loaded or neither has seen the item. Kept a minute per link, as
-- sorting asks for every item at each redraw.
local AUCTION_KEEP = 60
local auctionPrices, auctionTimes = {}, {}

local function Priced(ok, price)
	return ok and type(price) == "number" and price > 0 and price or nil
end

local function FromAuctionator(link)
	local auctionator = _G.Auctionator
	local api = auctionator and auctionator.API and auctionator.API.v1
	if api and api.GetAuctionPriceByItemLink then
		return Priced(pcall(api.GetAuctionPriceByItemLink, ADDON, link))
	end
	return nil
end

local function FromTSM(link)
	local api = _G.TSM_API
	if api and api.GetCustomPriceValue and api.ToItemString then
		local ok, itemString = pcall(api.ToItemString, link)
		if ok and itemString then
			return Priced(pcall(api.GetCustomPriceValue, "DBMarket", itemString))
		end
	end
	return nil
end

function Items.AuctionPrice(link)
	local now = GetTime()
	local at = auctionTimes[link]
	if at and now - at < AUCTION_KEEP then
		return auctionPrices[link] or nil
	end
	local price = FromAuctionator(link) or FromTSM(link)
	auctionPrices[link], auctionTimes[link] = price or false, now
	return price
end

-- The auction addon prices come from, by name, or nil.
function Items.AuctionSource()
	local auctionator = _G.Auctionator
	if auctionator and auctionator.API and auctionator.API.v1 and auctionator.API.v1.GetAuctionPriceByItemLink then
		return "Auctionator"
	elseif _G.TSM_API and _G.TSM_API.GetCustomPriceValue then
		return "TradeSkillMaster"
	end
	return nil
end
