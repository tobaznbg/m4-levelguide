-- "Fehler melden" (03.12.2026: "einen Button, womit Spieler melden können, dass die Quest oder der Schritt des Guides
-- spinnt"): a small dialog with an optional line of text; the report goes into the recorder as an event
--   { e = "bug", q = quest, i = step index, k = step kind, g = guide (plan id), n = step text, txt = what the
--     player wrote, src = "list" | "log", lvl, m = map, x, y }
-- and reaches the planner with the next upload, like the ratings. Two buttons open it: "Melden" on the step block of
-- the quest list (QuestList.lua, ns.ReportOpen) and one right of "Zurück" in the quest details of the map's quest log.

local _, ns = ...

local function where()
	local m = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
	local p = m and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(m, "player")
	if p and p.GetXY then
		local x, y = p:GetXY()
		if x and y then return m, math.floor(x * 1000 + 0.5) / 10, math.floor(y * 1000 + 0.5) / 10 end
	end
	return m
end

local function send(ctx, text)
	local steps, idx, pid
	if ns.GuideState then steps, idx, pid = ns.GuideState() end
	local s = steps and idx and steps[idx]
	text = text and text:gsub("^%s+", ""):gsub("%s+$", "") or ""
	local m, x, y = where()
	local ev = {
		e = "bug", src = ctx.src, q = ctx.q or (s and s.q), i = idx, k = s and s.k, g = pid,
		n = s and s.n, txt = text ~= "" and text:sub(1, 250) or nil, lvl = UnitLevel("player"), m = m, x = x, y = y,
	}
	if ns.Record then ns.Record(ev) end
	local what = ctx.title or (ev.q and (C_QuestLog.GetTitleForQuestID(ev.q) or ("Quest " .. ev.q))) or ("Schritt " .. tostring(idx or "?"))
	print(("|cff34c759m4lg|r: Fehler zu „%s“ gemeldet – geht beim nächsten Hochladen an den Planer. Danke!"):format(what))
end

StaticPopupDialogs["M4LG_REPORT"] = {
	text = "Was spinnt bei „%s“?\n|cff8e8e93(optional, z. B. „NPC nicht da“, „droppt nicht“, „falscher Ort“)|r",
	button1 = "Melden", button3 = "Solo nicht machbar", button2 = CANCEL or "Abbrechen",
	hasEditBox = true, editBoxWidth = 260, maxLetters = 250,
	timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
	OnShow = function(self)
		local eb = self.editBox or self.EditBox
		if eb then eb:SetText(""); eb:SetFocus() end
	end,
	OnAccept = function(self, ctx)
		local eb = self.editBox or self.EditBox
		send(ctx or {}, eb and eb:GetText())
	end,
	-- "Solo nicht machbar" (03.12.2026): rated "gruppe" like in the rating menu (the guide passes it over), the
	-- text goes along as a report
	OnAlt = function(self, ctx)
		ctx = ctx or {}
		local eb = self.editBox or self.EditBox
		local q = ctx.q
		if not q and ns.GuideState then
			local steps, idx = ns.GuideState()
			local s = steps and idx and steps[idx]
			q = s and s.q
		end
		local txt = eb and eb:GetText() or ""
		if txt:match("%S") then send(ctx, "[solo nicht machbar] " .. txt) end
		if q and ns.RateQuest then ns.RateQuest(q, "gruppe")
		else print("|cff34c759m4lg|r: keine Quest zu diesem Schritt – nicht bewertet.") end
	end,
	EditBoxOnEnterPressed = function(self)
		local p = self:GetParent()
		send(p.data or {}, self:GetText())
		p:Hide()
	end,
	EditBoxOnEscapePressed = function(self) self:GetParent():Hide() end,
}

-- q: the quest (nil: the guide's current step); src: where the button was
ns.ReportOpen = function(q, src)
	local title
	if q then title = C_QuestLog.GetTitleForQuestID(q) or ("Quest " .. q) end
	if not title then
		local steps, idx
		if ns.GuideState then steps, idx = ns.GuideState() end
		local s = steps and idx and steps[idx]
		title = s and ((s.q and C_QuestLog.GetTitleForQuestID(s.q)) or s.n) or "diesen Schritt"
		title = title:gsub("%s*%(.*$", "")
	end
	StaticPopup_Show("M4LG_REPORT", title, nil, { q = q, src = src, title = title })
end

-- the quest details of the map's quest log: a button right of "Zurück"
local function detailQuest()
	local q = QuestMapFrame_GetDetailQuestID and QuestMapFrame_GetDetailQuestID()
	if (not q or q == 0) and QuestMapFrame and QuestMapFrame.DetailsFrame then q = QuestMapFrame.DetailsFrame.questID end
	if (not q or q == 0) and C_QuestLog.GetSelectedQuest then q = C_QuestLog.GetSelectedQuest() end
	if q and q ~= 0 then return q end
end
local hooked
local function hookDetails()
	if hooked then return true end
	local df = QuestMapFrame and QuestMapFrame.DetailsFrame
	local back = df and (df.BackButton or (df.BackFrame and df.BackFrame.BackButton))
	if not back then return false end
	hooked = true
	local b = CreateFrame("Button", nil, back:GetParent(), "UIPanelButtonTemplate")
	b:SetText("Fehler melden")
	b:SetSize(math.max(100, (b:GetFontString() and b:GetFontString():GetStringWidth() or 80) + 24), back:GetHeight() > 0 and back:GetHeight() or 22)
	b:SetPoint("LEFT", back, "RIGHT", 4, 0)
	b:SetFrameLevel(back:GetFrameLevel())
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:AddLine("Fehler melden", 1, 1, 1)
		GameTooltip:AddLine("Quest oder Guide-Schritt spinnt? Geht an den Planer.", 0.8, 0.8, 0.8, true)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	b:SetScript("OnClick", function() ns.ReportOpen(detailQuest(), "log") end)
	return true
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("ADDON_LOADED")
f:SetScript("OnEvent", function(self)
	if hookDetails() then self:UnregisterAllEvents() end
end)
