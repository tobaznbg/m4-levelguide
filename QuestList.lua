-- QuestList: our own quest list in the guide window's look (30.11.2026: "make the quest log clearer and more like the
-- level guide") - instead of Blizzard's objective tracker, which is hidden while the list is on (setting "questList").
-- Ordered by the plan, in groups:
--   Jetzt          the quest of the current step (or of the accept / turn-in a walk leads to)
--   Abgabe bereit  finished quests, in the order the plan turns them in, with the NPC to go to
--   Abgabe später  finished quests the plan turns in later, not at the next stop (with the clock)
--   Offen          the plan's other quests, in plan order, with their open objectives
--   Nicht im Plan  quests the plan does not have (folded at first)
--   Gruppe & Dungeon  dungeon / raid / group quests (folded at first)
-- Each row: our step icon (? when finished, the quest item's icon, else sword / bag / cog), the level in the game's
-- difficulty colour, the title, the progress right. Hover: all objectives and the plan step; click: the quest's
-- details on the world map. A click on a group's heading folds it (kept in M4LevelGuideDB.questList.fold).
-- The guide's step (03.12.2026: "das Navi-Overlay sauber nativ mit dem Questlog einbauen ... direkt an den Quests unter
-- der Minimap"): while the guide is on, "Jetzt" holds the step itself instead of its quest row - like a block of
-- Blizzard's objective tracker: what to do and the distance in the small top line, the quest, the NPC, the objectives
-- indented, then dim the quest's time; rate and < > as small buttons. No frame of its own (the list's ground). Left
-- of it the NPC's portrait (03.12.2026: "wo ist mein NPC-Bild hin?"), small, setting navPortrait. The
-- texts are the step window's (ns.GuideView, Guide.lua), which is hidden then unless the setting navWindow is on.
local ADDON, ns = ...

local W, MAX_H = 330, 480   -- (as wide as the navi window with its portrait, docked on top - Guide.lua WIN_W)
local ICONS = "Interface\\AddOns\\m4-levelguide\\media\\icons\\"
local ICON = {
	done = "Interface\\GossipFrame\\ActiveQuestIcon", monster = ICONS .. "kill", item = ICONS .. "loot",
	object = ICONS .. "object", use = ICONS .. "use", other = ICONS .. "walk",
}
local GROUPS = {
	{ key = "now", title = "Jetzt" },
	{ key = "done", title = "Abgabe bereit" },
	{ key = "later", title = "Abgabe später" },
	{ key = "open", title = "Offen" },
	{ key = "free", title = "Nicht im Plan", folded = true },
	{ key = "group", title = "Gruppe & Dungeon", folded = true },
}
local GROUP_TAG = { [1] = true, [62] = true, [81] = true, [85] = true, [88] = true, [89] = true }   -- group, raid, dungeon, heroic, raid (10/25)

local function db()
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.questList = M4LevelGuideDB.questList or {}
	local d = M4LevelGuideDB.questList
	d.fold = d.fold or {}
	return d
end
local function folded(g)
	local v = db().fold[g.key]
	if v == nil then return g.folded and true or false end
	return v
end
local function enabled() return not ns.Setting or ns.Setting("questList") ~= false end

-- objective text without its count ("Name getötet: 0/13" / "0/13 Name")
local function objName(o)
	local t = type(o.text) == "string" and o.text or ""
	t = t:gsub("%s*:?%s*%d+%s*/%s*%d+%s*$", ""):gsub("^%s*%d+%s*/%s*%d+%s*", "")
	return t
end
local function count(o)
	if o.numRequired and o.numRequired > 0 then return ("%d/%d"):format(o.numFulfilled or 0, o.numRequired) end
	return nil
end

-- the quests in the log, with what the plan says about them
local function collect()
	local steps, idx = nil, 1
	if ns.GuideState then steps, idx = ns.GuideState() end
	idx = idx or 1
	-- per quest: the plan's next step with it (from the current one on), else the first; and the turn-in NPC
	local order, turnNpc = {}, {}
	if steps then
		for j, s in ipairs(steps) do
			if s.q then
				if j >= idx and not order[s.q] then order[s.q] = j end
				if s.k == "turnin" and s.npc and not turnNpc[s.q] then turnNpc[s.q] = s.npc end
			end
		end
		for j, s in ipairs(steps) do if s.q and not order[s.q] then order[s.q] = j end end
	end
	-- later turn-ins (like the map's clock, MapRoute.lua laterTurnins): the plan's turn-in is not at the next stop
	-- (the walks up to the first place, then that NPC's accepts / turn-ins in a row); with the time until it
	local turnAt, turnIn, nextStop = {}, {}, {}
	if steps then
		local k = idx
		while steps[k] and steps[k].k == "travel" do k = k + 1 end
		local first = steps[k]
		if first then
			nextStop[k] = true
			local j = k + 1
			while first.npc and steps[j] and (steps[j].k == "accept" or steps[j].k == "turnin") and steps[j].npc == first.npc do
				nextStop[j] = true
				j = j + 1
			end
		end
		local secs = 0
		for j = idx, #steps do
			local s = steps[j]
			if s.k == "turnin" and s.q and not turnAt[s.q] then turnAt[s.q], turnIn[s.q] = j, secs end
			secs = secs + (tonumber(s.s) or 0)
		end
	end
	local nowQ
	local cur = steps and steps[idx]
	if cur then
		nowQ = cur.q
		if not nowQ and cur.k == "travel" then
			local n = steps[idx + 1]
			if n and (n.k == "accept" or n.k == "turnin") then nowQ = n.q end
		end
	end
	local out = { now = {}, done = {}, later = {}, open = {}, free = {}, group = {} }
	local total = 0
	for i = 1, C_QuestLog.GetNumQuestLogEntries() do
		local info = C_QuestLog.GetInfo(i)
		if info and not info.isHeader and not info.isHidden and info.questID and info.questID > 0 then
			local q = info.questID
			total = total + 1
			local tag = C_QuestLog.GetQuestTagInfo and C_QuestLog.GetQuestTagInfo(q)
			local e = {
				q = q, title = info.title or C_QuestLog.GetTitleForQuestID(q) or tostring(q), level = info.level,
				done = C_QuestLog.IsComplete(q) and true or false, step = order[q], npc = turnNpc[q],
				objs = C_QuestLog.GetQuestObjectives(q) or {},
			}
			if e.done and turnAt[q] and not nextStop[turnAt[q]] then e.later, e.turnStep, e.turnIn = true, turnAt[q], turnIn[q] end
			local g
			if nowQ and q == nowQ then g = "now"
			elseif tag and GROUP_TAG[tag.tagID] and not order[q] then g = "group"
			elseif not order[q] then g = "free"
			elseif e.done and e.later then g = "later"
			elseif e.done then g = "done"
			else g = "open" end
			table.insert(out[g], e)
		end
	end
	local function byPlan(a, b)
		if (a.step or 1e9) ~= (b.step or 1e9) then return (a.step or 1e9) < (b.step or 1e9) end
		return a.q < b.q
	end
	local function byLevel(a, b)
		if (a.level or 0) ~= (b.level or 0) then return (a.level or 0) < (b.level or 0) end
		return a.q < b.q
	end
	table.sort(out.done, byPlan); table.sort(out.later, byPlan); table.sort(out.open, byPlan)
	table.sort(out.free, byLevel); table.sort(out.group, byLevel)
	return out, total
end

local function iconOf(e)
	if e.done then return ICON.done end
	if ns.QuestItem then
		local ok, id, _, icon = pcall(ns.QuestItem, e.q)
		if ok and id then return icon or ICON.use end
	end
	for _, o in ipairs(e.objs) do
		if not o.finished then return ICON[o.type] or ICON.other end
	end
	return ICON.other
end

local function levelText(level)
	if not level or level <= 0 then return "" end
	local c = GetQuestDifficultyColor and GetQuestDifficultyColor(level)
	if c then return ("|cff%02x%02x%02x%d|r "):format(c.r * 255, c.g * 255, c.b * 255, level) end
	return level .. " "
end

-- frame -------------------------------------------------------------------------------------------------------------
-- a click on a quest opens the game's quest log at it (03.12.2026: "wenn man aufs Quest drückt, sollte auch der
-- Questlog aufgehen"): the classic log frame where the client has one, else the map's quest details
local function openQuest(q)
	if InCombatLockdown() then return end
	-- Forever's "Karte & Questlog" (the map with the quest log beside it): straight to the quest's details
	if QuestMapFrame_OpenToQuestDetails and pcall(QuestMapFrame_OpenToQuestDetails, q) then return end
	local idx = (C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(q)) or (GetQuestLogIndexByID and GetQuestLogIndexByID(q))
	if QuestLogFrame and idx and idx > 0 then
		if not QuestLogFrame:IsShown() then ShowUIPanel(QuestLogFrame) end
		if QuestLog_SetSelection then pcall(QuestLog_SetSelection, idx) end
		if QuestLog_Update then pcall(QuestLog_Update) end
		return
	end
end
ns.OpenQuest = openQuest   -- (the navi window's click too, Guide.lua)
local frame, heads, rows = nil, {}, {}
local refresh, nav

local function ground(a) frame:SetBackdropColor(0, 0, 0, a) end

local function newHead(i)
	local b = CreateFrame("Button", nil, frame.content)
	b:SetSize(W - 16, 18)
	b.sign = b:CreateTexture(nil, "ARTWORK")
	b.sign:SetSize(11, 11)
	b.sign:SetPoint("LEFT", 0, 0)
	b.text = b:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	b.text:SetPoint("LEFT", b.sign, "RIGHT", 4, 0)
	b.line = b:CreateTexture(nil, "ARTWORK")
	b.line:SetColorTexture(1, 0.82, 0, 0.2)
	b.line:SetHeight(1)
	b.line:SetPoint("LEFT", b.text, "RIGHT", 6, 0)
	b.line:SetPoint("RIGHT", b, "RIGHT", 0, 0)
	b:SetScript("OnClick", function(self)
		db().fold[self.g.key] = not folded(self.g)
		refresh()
	end)
	b:SetScript("OnEnter", function(self) self.text:SetTextColor(1, 1, 1); ground(0.6) end)
	b:SetScript("OnLeave", function(self) self.text:SetTextColor(1, 0.82, 0); if not frame:IsMouseOver() then ground(0.35) end end)
	heads[i] = b
	return b
end

local function showTip(row)
	local e = row.e
	if not e then return end
	GameTooltip:SetOwner(row, "ANCHOR_LEFT")
	GameTooltip:AddLine(e.title, 1, 1, 1)
	for _, o in ipairs(e.objs) do
		local c = o.finished and 0.5 or 1
		GameTooltip:AddDoubleLine(objName(o), count(o) or (o.finished and "fertig" or ""), c, c, c, c, c, c)
	end
	if e.later then
		local fmt = ns.GuideAPI and ns.GuideAPI.fmtTime
		GameTooltip:AddLine(("Später abgeben%s – Schritt %d%s"):format(e.npc and (" bei " .. e.npc) or "", e.turnStep,
			(fmt and (e.turnIn or 0) > 0) and (", in ca. " .. fmt(e.turnIn)) or ""), 1, 0.82, 0, true)
		GameTooltip:AddLine("Der Plan gibt sie ab, wenn du ohnehin dort bist. Jetzt abgeben geht auch.", 0.7, 0.7, 0.7, true)
	elseif e.done then GameTooltip:AddLine("Bereit zur Abgabe" .. (e.npc and (" bei " .. e.npc) or ""), 0.2, 0.8, 0.35) end
	if e.step then GameTooltip:AddLine(("Im Plan: Schritt %d"):format(e.step), 1, 0.82, 0)
	else GameTooltip:AddLine("Nicht im Plan", 0.6, 0.6, 0.6) end
	GameTooltip:AddLine("Klick: Details auf der Karte", 0.5, 0.5, 0.5)
	GameTooltip:Show()
end

local function newRow(i)
	local b = CreateFrame("Button", nil, frame.content)
	b:SetWidth(W - 16)
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetSize(14, 14)
	b.icon:SetPoint("TOPLEFT", 0, -1)
	-- a later turn-in: the map's clock on the "?" (lower right)
	b.clock = b:CreateTexture(nil, "OVERLAY")
	b.clock:SetSize(10, 10)
	b.clock:SetPoint("CENTER", b.icon, "BOTTOMRIGHT", -1, 2)
	b.clock:SetTexture(ICONS .. "clock")
	b.right = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	b.right:SetPoint("TOPRIGHT", 0, -2)
	b.right:SetJustifyH("RIGHT")
	b.title = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	b.title:SetPoint("TOPLEFT", b.icon, "TOPRIGHT", 5, 0)
	b.title:SetPoint("RIGHT", b.right, "LEFT", -6, 0)
	b.title:SetJustifyH("LEFT")
	b.title:SetWordWrap(false)
	b.sub = b:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	b.sub:SetPoint("TOPLEFT", b.title, "BOTTOMLEFT", 0, -2)
	b.sub:SetPoint("RIGHT", b, "RIGHT", 0, 0)
	b.sub:SetJustifyH("LEFT")
	if b.sub.SetSpacing then b.sub:SetSpacing(2) end
	b:SetScript("OnEnter", function(self) self.title:SetTextColor(1, 0.82, 0); ground(0.6); showTip(self) end)
	b:SetScript("OnLeave", function(self)
		self.title:SetTextColor(self.dim and 0.6 or 1, self.dim and 0.6 or 1, self.dim and 0.6 or 1)
		GameTooltip:Hide()
		if not frame:IsMouseOver() then ground(0.35) end
	end)
	b:SetScript("OnClick", function(self)
		local q = self.e and self.e.q
		if q then openQuest(q) end
	end)
	-- the quest's item to use (30.11.2026: "I can't press the quest items any more" - Blizzard's tracker, which had
	-- them, is hidden): a secure button over the row's icon; set up, moved, shown and hidden only out of combat
	local it = CreateFrame("Button", nil, b, "SecureActionButtonTemplate")
	it:SetSize(18, 18)
	-- anchored to the row itself, over the icon (14 px at 0,-1): a secure button anchored to the icon texture made
	-- the game refuse the SetPoint (30.11.2026)
	it:SetPoint("TOPLEFT", b, "TOPLEFT", -2, 1)
	it:SetAttribute("type", "item")
	it:RegisterForClicks("AnyUp", "AnyDown")
	it.icon = it:CreateTexture(nil, "ARTWORK")
	it.icon:SetAllPoints()
	it.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	it:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	it:SetPushedTexture("Interface\\Buttons\\UI-Quickslot-Depress")
	it.border = it:CreateTexture(nil, "OVERLAY")
	it.border:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
	it.border:SetBlendMode("ADD")
	it.border:SetVertexColor(1, 0.82, 0)
	it.border:SetPoint("CENTER")
	it.border:SetSize(34, 34)
	it.count = it:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	it.count:SetPoint("BOTTOMRIGHT", 3, -2)
	it.cd = CreateFrame("Cooldown", nil, it, "CooldownFrameTemplate")
	it.cd:SetAllPoints()
	it:SetScript("OnEnter", function(self)
		if not self.itemId then return end
		ground(0.6)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:SetItemByID(self.itemId)
		GameTooltip:AddLine("Klick: benutzen", 0.2, 1, 0.2)
		GameTooltip:Show()
	end)
	it:SetScript("OnLeave", function() GameTooltip:Hide(); if not frame:IsMouseOver() then ground(0.35) end end)
	it:Hide()
	b.item = it
	rows[i] = b
	return b
end

local function itemCooldown(it)
	if not it.itemId then return end
	local start, dur = 0, 0
	if C_Container and C_Container.GetItemCooldown then start, dur = C_Container.GetItemCooldown(it.itemId)
	elseif GetItemCooldown then start, dur = GetItemCooldown(it.itemId) end
	if start and dur and dur > 0 then it.cd:SetCooldown(start, dur) else it.cd:Clear() end
end

-- items in the bags: C_Item.GetItemCount (the old global GetItemCount is gone in this client - 30.11.2026 it broke the
-- whole list)
local function itemCount(id)
	local f = (C_Item and C_Item.GetItemCount) or rawget(_G, "GetItemCount")
	return f and f(id) or 0
end

-- the row's item button: only out of combat (secure)
local function setItem(b, e)
	local it = b.item
	local id, icon
	if not e.done and ns.QuestItem then
		local ok, i_, _, ic = pcall(ns.QuestItem, e.q)
		if ok and i_ and (itemCount(i_) or 0) > 0 then id, icon = i_, ic end
	end
	if id then
		if it.itemId ~= id then
			it:SetAttribute("item", "item:" .. id)
			it.itemId = id
		end
		it.icon:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
		local n = itemCount(id) or 0
		it.count:SetText(n > 1 and n or "")
		itemCooldown(it)
		it:Show()
		b.icon:Hide()
	else
		it.itemId = nil
		it:Hide()
		b.icon:Show()
	end
end

-- textOnly (in combat): the texts only - no height, no item button (the rows hold secure buttons then)
local function fillRow(b, e, g, textOnly)
	b.e, b.g = e, g
	b.dim = g.key == "free" or g.key == "group"
	if not textOnly then local ok = pcall(setItem, b, e); if not ok then b.item:Hide(); b.icon:Show() end end
	b.icon:SetTexture(iconOf(e))
	b.icon:SetDesaturated(b.dim)
	b.clock:SetShown(e.later and true or false)
	b.title:SetText(levelText(e.level) .. e.title)
	local c = b.dim and 0.6 or 1
	b.title:SetTextColor(c, c, c)
	local open = {}
	for _, o in ipairs(e.objs) do if not o.finished then open[#open + 1] = o end end
	local sub = {}
	if e.done then
		b.right:SetText(e.npc and ("|cffffd100" .. e.npc .. "|r") or "|cff33cc59fertig|r")
	elseif #open == 1 and g.key ~= "now" then
		b.right:SetText(count(open[1]) or "")
	else
		b.right:SetText("")
		for k, o in ipairs(open) do
			if k > 3 then sub[#sub + 1] = ("… %d weitere"):format(#open - 3); break end
			local n = count(o)
			sub[#sub + 1] = objName(o) .. (n and ("  |cffffffff" .. n .. "|r") or "")
		end
	end
	-- the right text takes what it needs; the title the rest
	b.right:SetWidth(0)
	local rw = (b.right.GetUnboundedStringWidth and b.right:GetUnboundedStringWidth()) or b.right:GetStringWidth() or 0
	b.right:SetWidth(math.min(140, rw + 2))
	b.sub:SetText(table.concat(sub, "\n"))
	b.sub:SetShown(#sub > 0)
	local h = 18 + (#sub > 0 and (#sub * 13 + 1) or 0)
	if not textOnly then b:SetHeight(h) end
	return h
end

-- the step block ----------------------------------------------------------------------------------------------------
local NAV_ORDER = { { "head", 0 }, { "name", 3 }, { "who", 2 }, { "objs", 4 }, { "npc", 4 }, { "hint", 3 } }
local PORT, PORT_GAP = 64, 8   -- the NPC portrait left of the block (px), and the room to the text
local function portraitOn() return not ns.Setting or ns.Setting("navPortrait") ~= false end
-- the NPC as a model (the same as the floating window's, Guide.lua showPortrait): a creature the client has no data
-- of yet stays empty and is asked again after 2 s
local function setPortrait(n, id)
	local m = n.port.model
	local empty = not (m.GetModelFileID and m:GetModelFileID())
	if n.port.id ~= id or (empty and GetTime() - (n.port.at or 0) > 2) then
		n.port.id, n.port.at = id, GetTime()
		if m.ClearModel then m:ClearModel() end
		pcall(m.SetCreature, m, id)
		if m.SetPortraitZoom then m:SetPortraitZoom(0.65) end
		if m.SetCamDistanceScale then m:SetCamDistanceScale(1) end
	end
end
local function navButton(parent, w, h)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(w, h)
	return b
end
local function newNav()
	local n = CreateFrame("Button", nil, frame.content)
	n:SetWidth(W - 16)
	n:RegisterForClicks("LeftButtonUp")
	local function fs(font, indent, wrap)
		local t = n:CreateFontString(nil, "OVERLAY", font)
		t:SetJustifyH("LEFT"); t:SetWidth(W - 16 - (indent or 0)); t:SetWordWrap(wrap ~= false)
		t.indent = indent or 0
		return t
	end
	-- top line: what to do (gold, small) and the way still to go (white, right)
	n.dist = n:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	n.dist:SetPoint("TOPRIGHT", 0, 0); n.dist:SetJustifyH("RIGHT")
	n.head = fs("GameFontNormalSmall", 0, false)
	n.head:SetPoint("RIGHT", n.dist, "LEFT", -6, 0)
	-- the quest: like the tracker's quest titles
	n.name = fs("GameFontNormal", 0)
	if n.name.SetMaxLines then n.name:SetMaxLines(2) end
	n.who = fs("GameFontHighlightSmall", 0, false)
	n.who:SetTextColor(0.8, 0.8, 0.8)
	n.objs = fs("GameFontHighlightSmall", 10)
	if n.objs.SetSpacing then n.objs:SetSpacing(2) end
	n.npc = fs("GameFontDisableSmall", 0, false)
	n.npc:SetWidth(W - 16 - 96)
	n.hint = fs("GameFontRedSmall", 0)
	-- the NPC portrait: a model in a thin tooltip border (a 3D model cannot be masked round)
	local pf = CreateFrame("Frame", nil, n, "BackdropTemplate")
	pf:SetSize(PORT, PORT)
	pf:SetPoint("TOPLEFT", 0, 0)
	if pf.SetBackdrop then
		pf:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
			edgeSize = 10, insets = { left = 2, right = 2, top = 2, bottom = 2 } })
		pf:SetBackdropColor(0, 0, 0, 0.5)
		pf:SetBackdropBorderColor(0.6, 0.6, 0.6, 0.9)
	end
	pf.model = CreateFrame("PlayerModel", nil, pf)
	pf.model:SetPoint("TOPLEFT", 2, -2)
	pf.model:SetPoint("BOTTOMRIGHT", -2, 2)
	pf:Hide()
	n.port = pf
	-- bottom right: rate, back, on (dim until the mouse is on them)
	local function arrow(dir, fn)
		local b = navButton(n, 16, 16)
		b:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. dir .. "Page-Up")
		b:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. dir .. "Page-Down")
		b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
		b:SetAlpha(0.6)
		b:SetScript("OnEnter", function(self)
			self:SetAlpha(1)
			GameTooltip:SetOwner(self, "ANCHOR_LEFT")
			GameTooltip:AddLine(dir == "Next" and "Schritt überspringen" or "Einen Schritt zurück", 1, 1, 1)
			GameTooltip:Show()
		end)
		b:SetScript("OnLeave", function(self) self:SetAlpha(0.6); GameTooltip:Hide() end)
		b:SetScript("OnClick", fn)
		return b
	end
	n.nextBtn = arrow("Next", function() if ns.GuideNav then ns.GuideNav.next() end end)
	n.prevBtn = arrow("Prev", function() if ns.GuideNav then ns.GuideNav.prev() end end)
	n.rateBtn = navButton(n, 50, 14)
	local rt = n.rateBtn:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	rt:SetPoint("RIGHT"); rt:SetText("Bewerten")
	n.rateBtn:SetFontString(rt)
	n.rateBtn:SetScript("OnEnter", function() rt:SetTextColor(1, 0.82, 0) end)
	n.rateBtn:SetScript("OnLeave", function() rt:SetTextColor(0.5, 0.5, 0.5) end)
	n.rateBtn:SetScript("OnClick", function(self) if ns.GuideNav then ns.GuideNav.rate(self) end end)
	n:SetScript("OnEnter", function(self)
		ground(0.6)
		if not (self.q and C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(self.q)) then return end
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:AddLine(C_QuestLog.GetTitleForQuestID(self.q) or tostring(self.q), 1, 1, 1)
		GameTooltip:AddLine("Klick: Details auf der Karte", 0.5, 0.5, 0.5)
		GameTooltip:Show()
	end)
	n:SetScript("OnLeave", function() GameTooltip:Hide(); if not frame:IsMouseOver() then ground(0.35) end end)
	n:SetScript("OnClick", function(self)
		local q = self.q
		if q then openQuest(q) end
	end)
	-- the distance follows every few frames; any other change of the step lays the list out again
	local acc = 0
	n:SetScript("OnUpdate", function(self, el)
		acc = acc + el
		if acc < 0.1 then return end
		acc = 0
		local d = ns.GuideDist and ns.GuideDist() or ""
		if d ~= self.distText then self.distText = d; self.dist:SetText(d) end
		local v = ns.GuideView and ns.GuideView()
		local key = v and table.concat({ v.head, v.name, v.who, v.objs, v.npc, v.hint, tostring(v.rate), tostring(v.pid) }, "\031") or "off"
		if key ~= self.key then self.key = key; if self.onChange then self.onChange() end end
		if self.port:IsShown() and self.port.id then setPortrait(self, self.port.id) end   -- (an empty model asked again)
	end)
	nav = n
	return n
end

-- fills the step block and lays it out; returns its height. textOnly (in combat): the rows below hold secure
-- buttons and cannot move - the texts change, but the lines are held to what was laid out (the rest when the fight ends)
local function fillNav(v, textOnly)
	local n = nav or newNav()
	n.q = v.q
	n.key = table.concat({ v.head, v.name, v.who, v.objs, v.npc, v.hint, tostring(v.rate), tostring(v.pid) }, "\031")
	n.distText = v.dist
	n.dist:SetText(v.dist)
	for _, e in ipairs(NAV_ORDER) do n[e[1]]:SetText(v[e[1]] or "") end
	n.rateBtn:SetShown(v.rate)
	n.nextBtn:SetShown(v.stepping); n.prevBtn:SetShown(v.stepping)
	if textOnly then
		-- the portrait only where the layout left room for it
		if n.portRoom and v.pid and portraitOn() then setPortrait(n, v.pid); n.port:Show() else n.port:Hide() end
		for _, e in ipairs(NAV_ORDER) do
			local el = n[e[1]]
			if el.SetMaxLines and el.lines then el:SetMaxLines(math.max(1, e[1] == "name" and math.min(2, el.lines) or el.lines)) end
		end
		return n.height or 0
	end
	-- top line: the action left of the distance (the distance takes what it needs)
	n.dist:SetWidth(0)
	local dw = (n.dist.GetUnboundedStringWidth and n.dist:GetUnboundedStringWidth()) or n.dist:GetStringWidth() or 0
	n.dist:SetWidth(math.min(110, dw + 2))
	-- the portrait left, the text column right of it
	local port = v.pid and portraitOn() and true or false
	n.portRoom = port
	if port then setPortrait(n, v.pid); n.port:Show() else n.port:Hide() end
	local px = port and (PORT + PORT_GAP) or 0
	n.head:ClearAllPoints()
	n.head:SetPoint("TOPLEFT", px, 0)
	n.head:SetPoint("RIGHT", n.dist, "LEFT", -6, 0)
	local h, prev = 0, nil
	for _, e in ipairs(NAV_ORDER) do
		local el, gap = n[e[1]], e[2]
		if e[1] ~= "head" then el:SetWidth(W - 16 - px - el.indent - (e[1] == "npc" and 96 or 0)) end
		if el.SetMaxLines then el:SetMaxLines(e[1] == "name" and 2 or 0) end
		local shown = (el:GetText() or "") ~= ""
		el:SetShown(shown)
		el.lines = nil
		if shown then
			if prev then
				el:ClearAllPoints()
				el:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", el.indent - (prev.indent or 0), -gap)
				h = h + gap
			elseif e[1] ~= "head" then
				-- no action line (e.g. leaving a cave): the first line under the distance's line, if there is one
				local top = (n.dist:GetText() or "") ~= "" and 14 or 0
				el:ClearAllPoints()
				el:SetPoint("TOPLEFT", n, "TOPLEFT", px + el.indent, -top)
				h = h + top
			end
			if e[1] == "head" and (n.dist:GetText() or "") == "" then el:SetPoint("RIGHT", n, "RIGHT", 0, 0) end
			h = h + math.max(el:GetStringHeight() or 0, e[1] == "head" and 12 or 0)
			el.lines = el.GetNumLines and el:GetNumLines() or nil
			prev = el
		end
	end
	h = math.max(h, 12)
	-- (the text beside the portrait is mostly taller; else the block is as tall as the portrait)
	if port then h = math.max(h, PORT) end
	-- the buttons: on the dim time line, else a line of their own
	n.nextBtn:ClearAllPoints()
	if n.npc:IsShown() then
		n.nextBtn:SetPoint("RIGHT", n.npc, "RIGHT", 96, 0)
	else
		n.nextBtn:SetPoint("TOPRIGHT", n, "TOPRIGHT", 0, -h - 4)
		h = h + 20
	end
	n.prevBtn:ClearAllPoints(); n.prevBtn:SetPoint("RIGHT", n.nextBtn, "LEFT", -2, 0)
	n.rateBtn:ClearAllPoints(); n.rateBtn:SetPoint("RIGHT", n.prevBtn, "LEFT", -6, 0)
	n.height = math.floor(h + 2.5)
	n:SetHeight(n.height)
	return n.height
end

local function countText(total)
	return ("Quests  |cffffffff%d|r / %d"):format(total, (C_QuestLog.GetMaxNumQuestsCanAccept and C_QuestLog.GetMaxNumQuestsCanAccept()) or 25)
end

-- in combat: the rows hold secure item buttons, so nothing may move, grow, show or hide - only the shown rows'
-- texts follow the progress; the whole list is laid out again when the fight ends
local function textRefresh()
	local data, total = collect()
	local byQ = {}
	for _, g in ipairs(GROUPS) do for _, e in ipairs(data[g.key]) do byQ[e.q] = e end end
	frame.count:SetText(countText(total))
	for _, r in ipairs(rows) do
		if r:IsShown() and r.e and r.g and byQ[r.e.q] then fillRow(r, byQ[r.e.q], r.g, true) end
	end
	local v = nav and nav:IsShown() and ns.GuideView and ns.GuideView()
	if v then fillNav(v, true) end
end

refresh = function()
	if not frame then return end
	if InCombatLockdown() then
		frame.dirty = true
		if frame:IsShown() then textRefresh() end
		return
	end
	frame.dirty = false
	if not enabled() then frame:Hide(); return end
	local data, total = collect()
	-- the guide's step: "Jetzt" holds it instead of its quest's row (also with an empty quest log - the first accept)
	local view = ns.GuideView and ns.GuideView()
	-- (03.12.2026: the navi window over the list shows the step big - the list leaves out its "Jetzt")
	if view or (ns.GuideNavShown and ns.GuideNavShown()) then data.now = {} end
	if total == 0 and not view then frame:Hide(); return end
	frame:Show()
	frame.count:SetText(countText(total))
	-- all quests in the scroll area (30.11.2026: "show all quests to scroll through, not '… 2 weitere'"); the window
	-- grows up to MAX_H, beyond that the mouse wheel scrolls
	local y, hi, ri = 0, 0, 0
	for _, h in ipairs(heads) do h:Hide() end
	for _, r in ipairs(rows) do r:Hide() end
	if nav then nav:Hide() end
	if not frame.collapsed then
		for _, g in ipairs(GROUPS) do
			local list = data[g.key]
			local step = view and g.key == "now"
			if #list > 0 or step then
				hi = hi + 1
				local h = heads[hi] or newHead(hi)
				h.g = g
				h.text:SetText(step and g.title:upper() or ("%s  |cff8a8a8a%d|r"):format(g.title:upper(), #list))
				h.sign:SetTexture(folded(g) and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
				h:ClearAllPoints()
				h:SetPoint("TOPLEFT", 8, y)
				h:Show()
				y = y - 20
				if step and not folded(g) then
					local nh = fillNav(view)
					nav:ClearAllPoints()
					nav:SetPoint("TOPLEFT", 8, y)
					nav:Show()
					y = y - nh - 6
				end
				if not folded(g) then
					for _, e in ipairs(list) do
						ri = ri + 1
						local r = rows[ri] or newRow(ri)
						local rh = fillRow(r, e, g)
						r:ClearAllPoints()
						r:SetPoint("TOPLEFT", 8, y)
						r:Show()
						y = y - rh - 3
					end
				end
				y = y - 4
			end
		end
	end
	local full = -y
	local view = math.min(full, MAX_H)
	frame.content:SetHeight(math.max(full, 1))
	frame.scroll:SetShown(not frame.collapsed)
	frame.scroll:SetHeight(math.max(view, 1))
	frame.maxScroll = math.max(0, full - view)
	frame.scroll:SetVerticalScroll(math.min(frame.scroll:GetVerticalScroll(), frame.maxScroll))
	frame.updateThumb()
	frame:SetHeight(frame.collapsed and 26 or (view + 34))
end

local pending = false
-- an error is said once in the chat (30.11.2026: the list stayed empty and nothing said why - the client's own error
-- display is off)
local said = {}
local function safe(fn)
	local ok, err = pcall(fn)
	if not ok and not said[tostring(err)] then
		said[tostring(err)] = true
		print("|cffff5555m4lg Questliste:|r " .. tostring(err))
	end
	return ok
end
local function later()
	if pending then return end
	pending = true
	C_Timer.After(0.2, function() pending = false; safe(refresh) end)
end

local function build()
	frame = CreateFrame("Frame", "M4LGQuestList", UIParent, "BackdropTemplate")
	frame:SetSize(W, 60)
	frame:SetFrameStrata("LOW")
	frame:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
	frame:SetBackdropColor(0, 0, 0, 0.35)
	frame:SetClampedToScreen(true)
	frame:EnableMouse(true); frame:SetMovable(true); frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnEnter", function() ground(0.6) end)
	frame:SetScript("OnLeave", function(self) if not self:IsMouseOver() then ground(0.35) end end)
	frame:SetScript("OnDragStart", function(self) if not InCombatLockdown() then self:StartMoving() end end)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		-- kept by its top right corner (03.12.2026: wider, a list kept by its left edge ran off the screen's right side)
		local r, t = self:GetRight(), self:GetTop()
		if r and t then
			self:ClearAllPoints(); self:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", r, t)
			db().point = { r, t, "right" }
		end
	end)
	local p = db().point
	if p and p[3] == "right" then frame:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", p[1], p[2])
	elseif p then   -- an old place (its left edge at 300 px wide): the same right edge
		frame:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", p[1] + 300, p[2]); db().point = { p[1] + 300, p[2], "right" }
	else frame:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -40, -250) end
	frame.count = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	frame.count:SetPoint("TOPLEFT", 10, -8)
	-- fold all (the window's own minus / plus, top right)
	local fold = CreateFrame("Button", nil, frame)
	fold:SetSize(14, 14)
	fold:SetPoint("TOPRIGHT", -8, -7)
	local function sign() fold:SetNormalTexture(frame.collapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up") end
	fold:SetHighlightTexture("Interface\\Buttons\\UI-PlusButton-Hilight", "ADD")
	frame.collapsed = db().collapsed and true or false
	sign()
	fold:SetScript("OnClick", function()
		frame.collapsed = not frame.collapsed
		db().collapsed = frame.collapsed
		sign()
		refresh()
	end)
	-- the scroll area: the rows live in frame.content; mouse wheel scrolls, a thin gold bar right shows where
	local sf = CreateFrame("ScrollFrame", nil, frame)
	sf:SetPoint("TOPLEFT", 0, -28)
	sf:SetPoint("TOPRIGHT", 0, -28)
	sf:SetHeight(1)
	local content = CreateFrame("Frame", nil, sf)
	content:SetSize(W, 1)
	sf:SetScrollChild(content)
	frame.scroll, frame.content, frame.maxScroll = sf, content, 0
	local thumb = frame:CreateTexture(nil, "OVERLAY")
	thumb:SetColorTexture(1, 0.82, 0, 0.35)
	thumb:SetWidth(2)
	frame.updateThumb = function()
		local max_, h = frame.maxScroll or 0, sf:GetHeight() or 1
		if max_ <= 0 or frame.collapsed then thumb:Hide(); return end
		local th = math.max(16, h * h / (h + max_))
		thumb:SetHeight(th)
		thumb:ClearAllPoints()
		thumb:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -2, -((h - th) * sf:GetVerticalScroll() / max_))
		thumb:Show()
	end
	sf:EnableMouseWheel(true)
	sf:SetScript("OnMouseWheel", function(self, delta)
		if InCombatLockdown() then return end   -- (scrolling moves the secure item buttons)
		local v = math.max(0, math.min(frame.maxScroll or 0, self:GetVerticalScroll() - delta * 40))
		self:SetVerticalScroll(v)
		frame.updateThumb()
	end)
	frame:Hide()
	-- the step block's texts changed (Guide.lua refreshes them): the list is laid out again
	newNav()
	nav.onChange = later
	nav:Hide()
end

-- Blizzard's objective tracker: parked in a hidden frame while our list is on (never in combat: its item buttons are
-- secure - the change waits for the fight's end)
local parking = CreateFrame("Frame")
parking:Hide()
local blizzParent
local function blizzard()
	local t = rawget(_G, "ObjectiveTrackerFrame")
	if not t then return end
	if InCombatLockdown() then parking:RegisterEvent("PLAYER_REGEN_ENABLED"); return end
	if enabled() then
		if t:GetParent() ~= parking then blizzParent = blizzParent or t:GetParent(); t:SetParent(parking) end
	elseif t:GetParent() == parking then
		t:SetParent(blizzParent or UIParent)
		t:Show()
	end
end
parking:SetScript("OnEvent", function(self) self:UnregisterEvent("PLAYER_REGEN_ENABLED"); blizzard() end)

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "QUEST_LOG_UPDATE", "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN",
	"UNIT_QUEST_LOG_CHANGED", "PLAYER_LEVEL_UP", "PLAYER_REGEN_ENABLED", "BAG_UPDATE_DELAYED", "BAG_UPDATE_COOLDOWN",
	"GET_ITEM_INFO_RECEIVED" }) do ev:RegisterEvent(e) end
ev:SetScript("OnEvent", function(_, e, unit)
	if e == "UNIT_QUEST_LOG_CHANGED" and unit ~= "player" then return end
	if e == "BAG_UPDATE_COOLDOWN" then
		for _, r in ipairs(rows) do if r.item and r.item:IsShown() then itemCooldown(r.item) end end
		return
	end
	if e == "PLAYER_REGEN_ENABLED" and not (frame and frame.dirty) then return end
	if e == "PLAYER_LOGIN" then
		safe(build)
		blizzard()
		C_Timer.After(1, blizzard)   -- (the tracker may be set up after us)
	end
	later()
end)
if ns.On then
	ns.On("step", later)
	ns.On("guide", later)
	ns.On("guideview", later)
	ns.On("settings", function(key)
		if key == "questList" then blizzard(); later() end
		if key == "navPortrait" then later() end
	end)
end
