-- Quest items to be used (28.11.2026: "Brutlingessenz" - use the Draco-Incarcinatrix 900 on the broodlings, the
-- window only said "Brutlingessenz: 0/8"):
--  * ns.QuestItem(q) -> item id, name, icon of the item quest q wants used, or nil
--    (the plan's: plan.mobs2 kind 3; else the quest log's own quest item where the client has one; else a usable
--    item in the bags whose name stands in the quest's text),
--  * a big item button right of the step window and a key (Tastenbelegung > AddOns > m4-levelguide) that use it
--    on the target; the step window says what to do (Guide.lua), the mobs carry the item's icon (MapRoute.lua).
-- Using needs the click or the key press (secure button, set up out of combat).

local ADDON, ns = ...

_G["BINDING_NAME_CLICK M4LGItemButton:LeftButton"] = "Quest-Gegenstand des Schritts benutzen"

local cache = {}   -- q -> { id, name, icon } or false

local function itemName(id)
	if C_Item and C_Item.GetItemNameByID then return C_Item.GetItemNameByID(id) end
	return (GetItemInfo(id))
end
local function itemIcon(id)
	if C_Item and C_Item.GetItemIconByID then return C_Item.GetItemIconByID(id) end
	return select(10, GetItemInfo(id))
end
local function usable(id)
	local f = (C_Item and C_Item.GetItemSpell) or GetItemSpell
	return f and f(id) ~= nil
end

-- description and objectives of a quest in the log (selecting it for the moment, then back)
local selectedAt   -- selecting may fire QUEST_LOG_UPDATE itself: that one must not start a new search
local function questText(idx)
	if not (SelectQuestLogEntry and GetQuestLogQuestText) then return "" end
	selectedAt = GetTime()
	local before = GetQuestLogSelection and GetQuestLogSelection()
	SelectQuestLogEntry(idx)
	local desc, obj = GetQuestLogQuestText()
	if before then SelectQuestLogEntry(before) end
	return ((desc or "") .. "\n" .. (obj or "")):lower()
end

local function bagItems()
	local ids, num, getId = {}, C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots,
		C_Container and C_Container.GetContainerItemID or GetContainerItemID
	for bag = 0, (NUM_BAG_SLOTS or 4) do
		for slot = 1, (num(bag) or 0) do
			local id = getId(bag, slot)
			if id then ids[id] = true end
		end
	end
	return ids
end

-- the item the plan says to use for quest q (plan.mobs2 entries of kind 3: npc, quest, 3, item)
local function planItem(q)
	local plan = ns.CurrentPlan and ns.CurrentPlan()
	local list = plan and plan.mobs2
	if type(list) ~= "table" then return end
	for i = 1, #list - 3, 4 do
		if list[i + 1] == q and list[i + 2] == 3 and (list[i + 3] or 0) ~= 0 then return list[i + 3] end
	end
end

local function find(q)
	local idx = C_QuestLog.GetLogIndexForQuestID(q)
	if not idx then return false end
	local pid = planItem(q)
	if pid then
		local name = itemName(pid)
		if not name and C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(pid) end
		return { pid, name, itemIcon(pid) }
	end
	if GetQuestLogSpecialItemInfo then
		local link = GetQuestLogSpecialItemInfo(idx)
		local id = link and tonumber(link:match("item:(%d+)"))
		if id then
			-- the name from the link itself: the item may not be cached yet (28.11.2026: the window said "Gegenstand")
			local name = itemName(id) or link:match("|h%[(.-)%]|h")
			if not name and C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
			return { id, name, itemIcon(id) }
		end
	end
	local text = questText(idx)
	if text == "" then return false end
	for id in pairs(bagItems()) do
		local name = itemName(id)
		if name and #name > 3 and usable(id) and text:find(name:lower(), 1, true) then
			return { id, name, itemIcon(id) }
		end
	end
	return false
end

ns.QuestItem = function(q)
	if not q then return end
	if cache[q] == nil then
		local ok, r = pcall(find, q)
		cache[q] = ok and r or false
	end
	local c = cache[q]
	if c then
		c[2] = c[2] or itemName(c[1])
		c[3] = c[3] or itemIcon(c[1])
		return c[1], c[2], c[3]
	end
end

-- item button ---------------------------------------------------------------------------------------------------
local btn = CreateFrame("Button", "M4LGItemButton", UIParent, "SecureActionButtonTemplate")
btn:SetSize(44, 44)
btn:SetAttribute("type", "item")
btn:RegisterForClicks("AnyUp", "AnyDown")
btn:Hide()
btn.icon = btn:CreateTexture(nil, "ARTWORK")
btn.icon:SetAllPoints()
btn.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
btn:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
btn:SetPushedTexture("Interface\\Buttons\\UI-Quickslot-Depress")
btn.border = btn:CreateTexture(nil, "OVERLAY")
btn.border:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
btn.border:SetBlendMode("ADD")
btn.border:SetVertexColor(1, 0.82, 0)
btn.border:SetPoint("CENTER")
btn.border:SetSize(80, 80)
btn.count = btn:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
btn.count:SetPoint("BOTTOMRIGHT", -2, 2)
btn.label = btn:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
btn.label:SetPoint("TOP", btn, "BOTTOM", 0, -2)
btn.label:SetText("Benutzen")
btn.cd = CreateFrame("Cooldown", nil, btn, "CooldownFrameTemplate")
btn.cd:SetAllPoints()
btn:SetScript("OnEnter", function(self)
	if not self.itemId then return end
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:SetItemByID(self.itemId)
	GameTooltip:AddLine("Erst den Gegner anvisieren, dann klicken. Taste: Tastenbelegung > AddOns > m4-levelguide.", 0.2, 1, 0.2, true)
	GameTooltip:Show()
end)
btn:SetScript("OnLeave", function() GameTooltip:Hide() end)

local function stepQuest()
	if not ns.GuideState then return end
	local steps, idx = ns.GuideState()
	local s = steps and idx and steps[idx]
	if s and s.q and (s.k == "objective" or s.k == "grind") and C_QuestLog.GetLogIndexForQuestID(s.q)
		and not C_QuestLog.IsComplete(s.q) then
		return s.q
	end
end

local pending, shownId = false, nil
-- the frame the button sits beside: the floating step window, else the quest list that shows the step (03.12.2026)
local function host()
	local win = _G.M4LGGuideFrame
	if win and win:IsShown() then return win end
	local ql = _G.M4LGQuestList
	if ql and ql:IsShown() and ns.GuideView and ns.GuideView() then return ql end
end
local function update()
	if InCombatLockdown() then pending = true; return end
	pending = false
	local q = stepQuest()
	local id, _, icon = ns.QuestItem(q)
	local win = host()
	if not (id and win and win:GetRight()) then btn:Hide(); shownId = nil; return end
	-- on the side of the window with more room (the quest tracker usually sits at the right edge of the screen)
	local s = win:GetEffectiveScale() / UIParent:GetEffectiveScale()
	local left, right, top = win:GetLeft() * s, win:GetRight() * s, win:GetTop() * s
	ns.questItemSide = (left > UIParent:GetWidth() - right) and "links" or "rechts"
	btn:ClearAllPoints()
	if ns.questItemSide == "links" then
		btn:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", left - 6, top - 6)
	else
		btn:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", right + 6, top - 6)
	end
	if shownId ~= id then
		btn:SetAttribute("item", "item:" .. id)
		btn.itemId, shownId = id, id
		btn.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
	end
	-- (C_Item.GetItemCount: the old global is gone in this client - 30.11.2026 the error here kept the button away)
	local count = (C_Item and C_Item.GetItemCount) or rawget(_G, "GetItemCount")
	local n = count and count(id) or 0
	btn.count:SetText(n > 1 and n or "")
	btn:Show()
end

local function updateCooldown()
	if not (btn:IsShown() and btn.itemId) then return end
	local start, dur = 0, 0
	if C_Container and C_Container.GetItemCooldown then start, dur = C_Container.GetItemCooldown(btn.itemId)
	elseif GetItemCooldown then start, dur = GetItemCooldown(btn.itemId) end
	if start and dur and dur > 0 then btn.cd:SetCooldown(start, dur) else btn.cd:Clear() end
end

-- another guide: its plan may name other items
if ns.On then ns.On("guide", function() wipe(cache) end) end

local f = CreateFrame("Frame")
for _, ev in ipairs({ "BAG_UPDATE_DELAYED", "QUEST_LOG_UPDATE", "PLAYER_REGEN_ENABLED", "GET_ITEM_INFO_RECEIVED",
	"BAG_UPDATE_COOLDOWN" }) do
	f:RegisterEvent(ev)
end
local later = false
f:SetScript("OnEvent", function(_, ev)
	if ev == "BAG_UPDATE_COOLDOWN" then updateCooldown(); return end
	if ev == "QUEST_LOG_UPDATE" and selectedAt and GetTime() - selectedAt < 1 then return end
	if ev ~= "PLAYER_REGEN_ENABLED" then wipe(cache) end
	if later then return end
	later = true
	C_Timer.After(0.5, function() later = false; update(); updateCooldown() end)
end)

-- the step changes in Guide.lua, the window moves or closes
local lastKey
C_Timer.NewTicker(0.5, function()
	local win = host()
	local key = tostring((stepQuest())) .. ":" .. (win and win:GetRight()
		and (math.floor(win:GetRight()) .. ":" .. math.floor(win:GetTop())) or "off")
	if key ~= lastKey or pending then lastKey = key; update() end
end)
