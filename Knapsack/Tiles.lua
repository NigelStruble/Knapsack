local _, ns = ...
local L, C, W, DB = ns.L, ns.C, ns.W, ns.DB

-- Item tiles: how an item looks in a window (icon, quality border, stack
-- count, item level or a mail item's time left, vendor value or price, BoE /
-- BoU, cooldown, new-item glow, quest marker, red for items the character
-- cannot use).
--
-- A tile never handles clicks on the player's own items itself. For an item in
-- the player's bags (or bank, at the bank), one of Blizzard's own container
-- item buttons (ContainerFrameItemButtonTemplate, or on Classic
-- BankItemButtonGenericTemplate for the bank's own slots) lies over the tile,
-- invisible, so using, moving, selling, splitting and depositing items all run
-- Blizzard's own code, exactly as in the default bags. To keep that code
-- untainted, those buttons:
--   * are only ever created out of combat (one per bag slot, kept for good),
--   * get their bag from their parent's ID and their slot from their own ID,
--     both set once when they are created,
--   * are never written into: everything Knapsack tracks about them lives in
--     the tables in this file.
-- Tiles for other characters, snapshots and the guild vault show the item's
-- tooltip themselves and handle shift-click (link) and control-click (try on),
-- as do the faded places of pinned items that are not there.

local Tiles = {}
ns.Tiles = Tiles

local _G = _G
local ipairs, setmetatable, getmetatable, format, tremove, floor = ipairs, setmetatable, getmetatable, string.format, table.remove, math.floor

local QUESTION_MARK = 134400
local QUEST_BANG = _G.TEXTURE_ITEM_QUEST_BANG or "Interface\\ContainerFrame\\UI-Icon-QuestBang"
local WORN_CHECK = "Interface\\RaidFrame\\ReadyCheck-Ready"
local GLOW_ATLAS = "bags-glow-white"
local hasGlowAtlas = _G.C_Texture and _G.C_Texture.GetAtlasInfo and _G.C_Texture.GetAtlasInfo(GLOW_ATLAS) ~= nil
local BORDER_PLAIN = { 0.2, 0.2, 0.22 }
local BORDER_QUEST = { 1, 0.82, 0 }
local SLOT_BG = { 0.05, 0.05, 0.06, 0.9 }
local FREE_BG = { 0.12, 0.12, 0.14, 0.9 }
local UNUSABLE = { 1, 0.3, 0.3 }
local TRADABLE = { 0.45, 1, 0.45 } -- the BoE / BoU mark
local DIMMED = 0.25
local FADED = 0.35 -- the icon of a pinned item that is not there

-- Alt+right-click pins and unpins: Alt alone, so a shift- or control-click
-- stays the game's own.
local function AltOnly()
	return IsAltKeyDown() and not IsShiftKeyDown() and not IsControlKeyDown()
end

--------------------------------------------------------------------------------
-- Tooltips for tiles that handle the mouse themselves
--------------------------------------------------------------------------------

local function Anchor(owner)
	GameTooltip:SetOwner(owner, "ANCHOR_NONE")
	local calculate = _G.ContainerFrameItemButton_CalculateItemTooltipAnchors
	if calculate then
		calculate(owner, GameTooltip)
	else
		GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	end
end

local function ShowTooltip(tile)
	local rec, free = tile.record, tile.free
	if rec then
		Anchor(tile)
		if rec.live and rec.bag then
			C.SetTooltipBagItem(GameTooltip, rec.bag, rec.slot)
		else
			GameTooltip:SetHyperlink(rec.link)
		end
		if rec.placeholder then
			GameTooltip:AddLine(L["Pinned. None in the bags."], 1, 0.82, 0, true)
			if rec.live then
				GameTooltip:AddLine(L["Middle-click or Alt+right-click to unpin it."], 0.6, 0.6, 0.6, true)
			end
		end
		GameTooltip:Show()
	elseif free then
		GameTooltip:SetOwner(tile, "ANCHOR_RIGHT")
		GameTooltip:SetText(free.name or L["Free slots"], 1, 1, 1)
		GameTooltip:AddLine(format(L["%d free slots"], free.count), 0.8, 0.8, 0.8)
		if free.live and free.bag then
			GameTooltip:AddLine(L["Drop an item here to put it in an empty slot."], 0.6, 0.6, 0.6, true)
		end
		GameTooltip:Show()
	end
end

local function Tile_OnEnter(self)
	self.hover:Show()
	ShowTooltip(self)
end

-- A tile drawn again with its tooltip showing: the tooltip shows what the
-- tile shows now, or goes if that is nothing.
local function RefreshTooltip(tile)
	if GameTooltip:IsOwned(tile) then
		GameTooltip:Hide()
		ShowTooltip(tile)
	end
end

local function Tile_OnLeave(self)
	self.hover:Hide()
	if GameTooltip:IsOwned(self) then
		GameTooltip:Hide()
	end
end

local function Tile_OnClick(self, button)
	local rec = self.record
	if not rec then
		return
	end
	if rec.placeholder then
		-- Only the character playing changes its own pins.
		if rec.live and (button == "MiddleButton" or (button == "RightButton" and AltOnly())) then
			ns.Categories.Unpin(rec.itemID)
		elseif IsModifiedClick() then
			local _, link = C.ItemInfo(rec.itemID)
			HandleModifiedItemClick(link or rec.link)
		end
	elseif button == "MiddleButton" then
		ns.Categories.Unassign(rec.itemID)
	elseif IsModifiedClick() then
		HandleModifiedItemClick(rec.link)
	end
end

--------------------------------------------------------------------------------
-- Tiles
--------------------------------------------------------------------------------

local pool = {}
local isTile = setmetatable({}, { __mode = "k" })

local function SetBorder(tile, r, g, b)
	for _, edge in ipairs(tile.border) do
		edge:SetColorTexture(r, g, b, 1)
	end
end

-- The quality border is a whole number of screen pixels at any scale (a
-- fraction of a pixel can come out as nothing), and the icon sits inside it.
local function SizeBorder(tile)
	local pixels = DB.settings.borderSize or 2
	local size = pixels * C.PixelSize(tile)
	if tile.borderSize == size then
		return
	end
	tile.borderSize = size
	local edges = tile.border
	edges[1]:SetHeight(size)
	edges[2]:SetHeight(size)
	edges[3]:SetWidth(size)
	edges[4]:SetWidth(size)
	tile.icon:ClearAllPoints()
	tile.icon:SetPoint("TOPLEFT", size, -size)
	tile.icon:SetPoint("BOTTOMRIGHT", -size, size)
	local inset = size + 1
	tile.count:ClearAllPoints()
	tile.count:SetPoint("BOTTOMRIGHT", -inset, inset)
	tile.value:ClearAllPoints()
	tile.value:SetPoint("BOTTOMLEFT", inset, inset)
	tile.level:ClearAllPoints()
	tile.level:SetPoint("TOPLEFT", inset, -inset)
	tile.quest:ClearAllPoints()
	tile.quest:SetPoint("TOPRIGHT", -size, -size)
	tile.worn:ClearAllPoints()
	tile.worn:SetPoint("BOTTOMRIGHT", -inset, inset)
end

local function NewTile()
	local tile = CreateFrame("Button", nil, UIParent)
	tile:RegisterForClicks("AnyUp")
	tile.bg = tile:CreateTexture(nil, "BACKGROUND")
	tile.bg:SetAllPoints()
	tile.icon = tile:CreateTexture(nil, "ARTWORK")
	tile.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	tile.border = W.Border(tile, BORDER_PLAIN)

	tile.cooldown = CreateFrame("Cooldown", nil, tile, "CooldownFrameTemplate")
	tile.cooldown:SetAllPoints(tile.icon)

	-- Text and markers sit above the cooldown swipe.
	local overlay = CreateFrame("Frame", nil, tile)
	overlay:SetAllPoints()
	tile.overlay = overlay
	tile.count = overlay:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	tile.count:SetJustifyH("RIGHT")
	tile.value = overlay:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
	tile.value:SetJustifyH("LEFT")
	tile.level = overlay:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
	tile.level:SetJustifyH("LEFT")
	-- BoE / BoU, top right, when the item's price is in the bottom left.
	tile.bind = overlay:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
	tile.bind:SetJustifyH("RIGHT")
	tile.bind:SetTextColor(TRADABLE[1], TRADABLE[2], TRADABLE[3])
	tile.quest = overlay:CreateTexture(nil, "OVERLAY")
	tile.quest:SetTexture(QUEST_BANG)
	tile.quest:SetSize(14, 14)
	-- Gear the character has worn: a check where a stack count would be (gear
	-- does not stack).
	tile.worn = overlay:CreateTexture(nil, "OVERLAY")
	tile.worn:SetTexture(WORN_CHECK)
	tile.worn:SetSize(12, 12)
	tile.glow = overlay:CreateTexture(nil, "OVERLAY")
	tile.glow:SetAllPoints()
	if hasGlowAtlas then
		tile.glow:SetAtlas(GLOW_ATLAS)
	else
		tile.glow:SetColorTexture(1, 1, 1, 0.3)
	end
	tile.glow:SetBlendMode("ADD")
	tile.hover = overlay:CreateTexture(nil, "OVERLAY")
	tile.hover:SetAllPoints()
	tile.hover:SetColorTexture(1, 1, 1, 0.14)

	tile:SetScript("OnEnter", Tile_OnEnter)
	tile:SetScript("OnLeave", Tile_OnLeave)
	tile:SetScript("OnClick", Tile_OnClick)
	isTile[tile] = true
	return tile
end

function Tiles.Acquire(parent, level)
	local tile = tremove(pool) or NewTile()
	tile:SetParent(parent)
	tile:SetFrameLevel(level)
	tile.cooldown:SetFrameLevel(level + 1)
	tile.overlay:SetFrameLevel(level + 2)
	tile:EnableMouse(true)
	tile:SetAlpha(1)
	tile:Show()
	return tile
end

-- A tile drawn again, for whatever goes in its place now (see Window.lua:
-- Draw). It is not hidden, and the button over it stays until another item
-- needs it, so that a click under way is not lost.
function Tiles.Keep(tile, level)
	if tile:GetFrameLevel() ~= level then
		tile:SetFrameLevel(level)
		tile.cooldown:SetFrameLevel(level + 1)
		tile.overlay:SetFrameLevel(level + 2)
	end
	tile:ClearAllPoints()
end

function Tiles.Release(tile)
	Tiles.Secure.Detach(tile)
	tile:Hide()
	tile:ClearAllPoints()
	tile.record, tile.free, tile.gap = nil, nil, nil
	if GameTooltip:IsOwned(tile) then
		GameTooltip:Hide()
	end
	pool[#pool + 1] = tile
end

function Tiles.UpdateCooldown(tile)
	local rec = tile.record
	if rec and rec.live and rec.bag then
		local start, duration, enable = C.ItemCooldown(rec.bag, rec.slot)
		start, duration = C.Clean(start), C.Clean(duration)
		if start and duration and duration > 0 and start > 0 and enable ~= 0 then
			tile.cooldown:SetCooldown(start, duration)
			tile.cooldown:Show()
			return
		end
	end
	tile.cooldown:Hide()
end

-- A merged tile (see Window.lua: merging) stands for several stacks.
local function IsNew(rec)
	local stacks = rec.stacks
	if not stacks then
		return C.IsNewItem(rec.bag, rec.slot)
	end
	for _, stack in ipairs(stacks) do
		if C.IsNewItem(stack.bag, stack.slot) then
			return true
		end
	end
	return false
end

local function CountText(count)
	if count >= 10000 then
		return floor(count / 1000) .. "k"
	end
	return count > 1 and count or ""
end

-- "BoE" or "BoU" on items that can still be traded, if marked.
local function BindText(rec, info)
	if not (DB.settings.bindMarker and info) then
		return nil
	end
	local Categories = ns.Categories
	if Categories.HasBinding("boe", rec, info) then
		return L["BoE"]
	elseif Categories.HasBinding("bou", rec, info) then
		return L["BoU"]
	end
	return nil
end

-- The BoE / BoU mark top right, or beside the quest mark drawn there.
local function PlaceBind(tile, quest)
	tile.bind:ClearAllPoints()
	if quest then
		tile.bind:SetPoint("TOPRIGHT", tile.quest, "TOPLEFT", 0, 0)
	else
		local inset = (tile.borderSize or 0) + 1
		tile.bind:SetPoint("TOPRIGHT", -inset, -inset)
	end
end

-- A pinned item that is not there (see Window.lua: Placeholder) holds its
-- place: its icon, faded and colorless, with 0 for its count.
local function SetPlaceholder(tile)
	tile.icon:SetDesaturated(true)
	tile.icon:SetVertexColor(1, 1, 1)
	tile.icon:SetAlpha(FADED)
	tile.icon:Show()
	SetBorder(tile, BORDER_PLAIN[1], BORDER_PLAIN[2], BORDER_PLAIN[3])
	tile.count:SetText("0")
	tile.count:SetTextColor(0.6, 0.6, 0.6)
	tile.value:SetText("")
	tile.bind:SetText("")
	tile.level:SetText("")
	tile.quest:Hide()
	tile.worn:Hide()
	tile.glow:Hide()
	tile.cooldown:Hide()
	tile.hover:Hide()
	RefreshTooltip(tile)
end

-- Draws an item. rec comes from a window (see Window.lua: Prepare).
function Tiles.Set(tile, rec, size)
	tile.record, tile.free, tile.gap = rec, nil, nil
	tile:SetSize(size, size)
	SizeBorder(tile)
	tile.bg:SetColorTexture(SLOT_BG[1], SLOT_BG[2], SLOT_BG[3], SLOT_BG[4])

	local info = rec.info
	tile.icon:SetTexture(rec.icon or (info and info.icon) or QUESTION_MARK)
	if rec.placeholder then
		SetPlaceholder(tile)
		return
	end
	tile.icon:SetAlpha(1)
	tile.count:SetTextColor(1, 1, 1)
	-- Locked items (being moved) are colorless; items the character cannot
	-- use are colorless and red.
	tile.icon:SetDesaturated((rec.locked or rec.unusable) and true or false)
	if rec.unusable then
		tile.icon:SetVertexColor(UNUSABLE[1], UNUSABLE[2], UNUSABLE[3])
	else
		tile.icon:SetVertexColor(1, 1, 1)
	end
	tile.icon:Show()

	local quality = rec.quality
	if rec.isQuest then
		SetBorder(tile, BORDER_QUEST[1], BORDER_QUEST[2], BORDER_QUEST[3])
	elseif quality and quality ~= 1 then
		SetBorder(tile, C.QualityColor(quality))
	else
		SetBorder(tile, BORDER_PLAIN[1], BORDER_PLAIN[2], BORDER_PLAIN[3])
	end

	tile.count:SetText(CountText(rec.count))
	-- Bottom left: what the item is worth (junk's vendor value, or the price
	-- it is sorted by; see Window.lua), else "BoE" / "BoU", which then moves
	-- top right.
	local worth = rec.showWorth and rec.worth and rec.worth > 0 and rec.worth
	local bind = BindText(rec, info)
	tile.value:SetTextColor(1, 1, 1)
	tile.bind:SetText("")
	if worth then
		tile.value:SetText(C.ShortMoney(worth))
		if bind then
			PlaceBind(tile, rec.questStarter)
			tile.bind:SetText(bind)
		end
	elseif bind then
		tile.value:SetText(bind)
		tile.value:SetTextColor(TRADABLE[1], TRADABLE[2], TRADABLE[3])
	else
		tile.value:SetText("")
	end
	-- Top left: how long a mail item has left, or the item level of gear.
	local level = info and info.showLevel and info.itemLevel
	if rec.expires then
		local left = rec.expires - time()
		tile.level:SetText(C.ShortTime(left))
		if left < 86400 then
			tile.level:SetTextColor(1, 0.25, 0.25)
		elseif left < 3 * 86400 then
			tile.level:SetTextColor(1, 0.6, 0.1)
		else
			tile.level:SetTextColor(0.9, 0.9, 0.9)
		end
	elseif level and level > 0 and DB.settings.itemLevel then
		tile.level:SetText(level)
		tile.level:SetTextColor(C.QualityColor(quality or 1))
	else
		tile.level:SetText("")
	end
	tile.quest:SetShown(rec.questStarter and true or false)
	tile.worn:SetShown((DB.settings.wornMarker and rec.worn) and true or false)

	-- New items glow until the mouse passes over them, like the default bags.
	if rec.live and C.isBag[rec.bag] and IsNew(rec) then
		tile.glow:SetVertexColor(C.QualityColor(quality and quality > 1 and quality or 1))
		tile.glow:Show()
	else
		tile.glow:Hide()
	end
	Tiles.UpdateCooldown(tile)
	tile.hover:Hide()
	RefreshTooltip(tile)
end

-- Draws the place of an item that has left while the window stays open (see
-- Window.lua: keeping places): an empty slot, so the items around it stay put.
function Tiles.SetGap(tile, size)
	tile.record, tile.free, tile.gap = nil, nil, true
	tile:SetSize(size, size)
	SizeBorder(tile)
	tile.bg:SetColorTexture(FREE_BG[1], FREE_BG[2], FREE_BG[3], FREE_BG[4])
	tile.icon:Hide()
	SetBorder(tile, BORDER_PLAIN[1], BORDER_PLAIN[2], BORDER_PLAIN[3])
	tile.count:SetText("")
	tile.value:SetText("")
	tile.bind:SetText("")
	tile.level:SetText("")
	tile.quest:Hide()
	tile.worn:Hide()
	tile.glow:Hide()
	tile.cooldown:Hide()
	tile.hover:Hide()
	RefreshTooltip(tile)
end

-- Draws the free slots of one bag family: entry = { count, bag, slot, name,
-- live }, with count 0 and no bag or slot when that family is full.
function Tiles.SetFree(tile, entry, size)
	tile.record, tile.free, tile.gap = nil, entry, nil
	tile:SetSize(size, size)
	SizeBorder(tile)
	tile.bg:SetColorTexture(FREE_BG[1], FREE_BG[2], FREE_BG[3], FREE_BG[4])
	tile.icon:Hide()
	SetBorder(tile, BORDER_PLAIN[1], BORDER_PLAIN[2], BORDER_PLAIN[3])
	tile.count:SetText(entry.count)
	tile.value:SetText("")
	tile.bind:SetText("")
	tile.level:SetText("")
	tile.quest:Hide()
	tile.worn:Hide()
	tile.glow:Hide()
	tile.cooldown:Hide()
	tile.hover:Hide()
	RefreshTooltip(tile)
end

-- Dims tiles that do not match the search.
function Tiles.SetMatch(tile, match)
	tile:SetAlpha(match and 1 or DIMMED)
end

--------------------------------------------------------------------------------
-- Blizzard's item buttons over the tiles
--------------------------------------------------------------------------------

local Secure = {}
Tiles.Secure = Secure

local holders = {} -- [bag] = frame whose ID is the bag, parent of its buttons
local buttons = {} -- [bag] = { [slot] = button }
local tileOf = setmetatable({}, { __mode = "k" }) -- [button] = the tile it lies over
local buttonOf = setmetatable({}, { __mode = "k" }) -- [tile] = its button

-- True when a button was needed in combat, where none can be made. Windows
-- redraw after combat to put the missing ones in.
Secure.short = false

local function Secure_OnEnter(button)
	local tile = tileOf[button]
	if not tile then
		return
	end
	tile.hover:Show()
	-- Blizzard's code just cleared the new-item flag of the button's slot; a
	-- merged tile clears its other stacks too.
	tile.glow:Hide()
	local stacks = tile.record and tile.record.stacks
	if stacks then
		for _, stack in ipairs(stacks) do
			C.RemoveNewItem(stack.bag, stack.slot)
		end
	end
	if tile.free then
		ShowTooltip(tile)
	end
end

local function Secure_OnLeave(button)
	local tile = tileOf[button]
	if tile then
		tile.hover:Hide()
	end
end

-- Middle-click puts an item back where it belongs: unpinned, or out of the
-- category it was dragged into. Alt+right-click pins it or unpins it; the
-- game's own code does nothing on a modified right-click, so the item is not
-- used, sold or put in the bank.
local function Secure_OnMouseUp(button, mouseButton)
	local tile = tileOf[button]
	local rec = tile and tile.record
	if not rec then
		return
	end
	if mouseButton == "MiddleButton" then
		ns.Categories.PutBack(rec.itemID)
	elseif mouseButton == "RightButton" and AltOnly() then
		ns.Categories.TogglePin(rec.itemID)
	end
end

-- Buttons for these bags live in parent (a window's content frame), so they
-- are clipped by its scrolling and hidden with it.
function Secure.SetParent(bags, parent)
	for _, bag in ipairs(bags) do
		if not holders[bag] then
			local holder = CreateFrame("Frame", nil, parent)
			holder:SetID(bag)
			holder:SetSize(1, 1)
			holder:SetPoint("TOPLEFT")
			holders[bag] = holder
		end
	end
end

local function Create(bag, slot)
	local holder = holders[bag]
	if not holder or InCombatLockdown() then
		return nil
	end
	-- The Classic bank's own slots have their own template; bags and bank bags
	-- (and Retail's bank tabs) use the bags' one.
	local template = (bag == C.BANK_CONTAINER) and "BankItemButtonGenericTemplate" or "ContainerFrameItemButtonTemplate"
	local button = CreateFrame("ItemButton", nil, holder, template)
	button:SetID(slot)
	-- The tile underneath draws everything, so the button is made invisible,
	-- with the frame's own SetAlpha: the template's SetAlpha (ItemButtonMixin)
	-- only fades the icon and count, and would leave its slot frame and the
	-- blue shop-item glow showing over the tile.
	getmetatable(button).__index.SetAlpha(button, 0)
	-- Let the mouse wheel reach the window's scrolling.
	button:SetScript("OnMouseWheel", nil)
	button:EnableMouseWheel(false)
	button:HookScript("OnEnter", Secure_OnEnter)
	button:HookScript("OnLeave", Secure_OnLeave)
	button:HookScript("OnMouseUp", Secure_OnMouseUp)
	button:Hide()
	buttons[bag] = buttons[bag] or {}
	buttons[bag][slot] = button
	return button
end

-- Makes the buttons for slots 1 to count of a bag, out of combat.
function Secure.Prepare(bag, count)
	for slot = 1, count do
		if not (buttons[bag] and buttons[bag][slot]) and not Create(bag, slot) then
			Secure.short = true
			return false
		end
	end
	return true
end

function Secure.Get(bag, slot)
	return buttons[bag] and buttons[bag][slot]
end

-- Lays the button for bag/slot over the tile. Returns nil (and the tile keeps
-- the mouse) when the button cannot be made yet because of combat. A button
-- already over the tile is left as it is: hiding it, even for a moment, would
-- lose a click under way.
function Secure.Attach(tile, bag, slot)
	local button = Secure.Get(bag, slot) or Create(bag, slot)
	if not button then
		Secure.Detach(tile)
		Secure.short = true
		return nil
	end
	if buttonOf[tile] == button and tileOf[button] == tile then
		local level = tile:GetFrameLevel() + 5
		if button:GetFrameLevel() ~= level then
			button:SetFrameLevel(level)
		end
		return button
	end
	Secure.Detach(tile) -- the button of what the tile showed before
	local previous = tileOf[button]
	if previous and previous ~= tile then
		buttonOf[previous] = nil
		previous:EnableMouse(true)
	end
	button:ClearAllPoints()
	button:SetAllPoints(tile)
	button:SetFrameLevel(tile:GetFrameLevel() + 5)
	button:Show()
	tileOf[button] = tile
	buttonOf[tile] = button
	tile:EnableMouse(false)
	return button
end

function Secure.Detach(tile)
	local button = buttonOf[tile]
	if not button then
		return
	end
	buttonOf[tile] = nil
	tile:EnableMouse(true)
	if tileOf[button] == tile then
		tileOf[button] = nil
		button:Hide()
		button:ClearAllPoints()
	end
end

function Secure.Attached(tile)
	return buttonOf[tile]
end

-- The item shown by a tile, or by the tile under one of Blizzard's buttons,
-- for adding to its tooltip (see Tooltip.lua). Nil for anything else.
function Tiles.RecordFor(frame)
	if not frame then
		return nil
	end
	local tile = tileOf[frame] or (isTile[frame] and frame)
	return tile and tile.record
end
