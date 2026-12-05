-- The NPC that is next (the accept / turn-in step shown, or the first one after only walking steps):
--  * a quest symbol (yellow ! to accept, ? to turn in) above his nameplate (friendly NPC nameplates must be on:
--    /m4lg plaketten),
--  (the button / key that targeted him is gone: 28.11.2026, it did not work - "rausdamit")
--  * in his dialog (gossip / quest greeting) the step's quests get a green highlight.
-- The plan names NPCs in English, the game in its own language: an NPC talked to who offers / takes the step's
-- quest (or has the plan's name) is remembered by id and name (M4LevelGuideDB.npcSeen[plan name]), from then on he
-- is found by id. A step may carry the id itself (s.nid, when the companion sends it).
-- Nothing here acts on its own: targeting needs the click or the key press (secure button, out of combat set up).

local ADDON, ns = ...

local LOOK = 4   -- how many steps ahead the next NPC may be (only walking steps in between)
local ICON = { accept = "Interface\\GossipFrame\\AvailableQuestIcon", turnin = "Interface\\GossipFrame\\ActiveQuestIcon" }
local ICON_SIZE = 26

BINDING_HEADER_M4LG = "m4-levelguide"

local function isSecret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end
local function sameName(a, b) return a ~= nil and b ~= nil and a:lower() == b:lower() end

-- the step whose NPC is next, and its index
local function targetStep()
	if not ns.GuideState then return end
	local steps, idx = ns.GuideState()
	if not (steps and idx) then return end
	for j = idx, math.min(#steps, idx + LOOK) do
		local s = steps[j]
		if not s then return end
		if s.npc and (s.k == "accept" or s.k == "turnin") then return s, j end
		if s.k ~= "travel" then return end
	end
end

local function seen(s)
	local db = M4LevelGuideDB and M4LevelGuideDB.npcSeen
	return db and s.npc and db[s.npc]
end

-- npc id and name in the game's language, as far as known
local function known(s)
	local k = seen(s)
	local id = tonumber(s.nid) or (k and k.id)
	local name = (k and k.name) or (id and M4LevelGuideDB and M4LevelGuideDB.npcNames and M4LevelGuideDB.npcNames[id])
	return id, name
end

-- true / false, nil when the unit cannot be read now (in combat GUIDs and names can be secret on this client)
local function isStepNpc(unit, s)
	local g = UnitGUID(unit)
	if not g or isSecret(g) then return nil end
	local typ, _, _, _, _, id = strsplit("-", g)
	if typ ~= "Creature" then return false end
	local nid, lname = known(s)
	if nid then return tonumber(id) == nid end
	local nm = UnitName(unit)
	if isSecret(nm) then return nil end
	return sameName(nm, s.npc) or sameName(nm, lname)
end

-- nameplate symbol --------------------------------------------------------------------------------------------
local cur, curIdx            -- the step marked
local markedUnit, markedName -- the nameplate unit showing him, his name there

local function holderFor(plate)
	local h = plate.m4lgNpcIcon
	if h then return h end
	-- as the quest symbols in MapRoute.lua: a frame without parent, strata HIGH, then hung on the plate
	h = CreateFrame("Frame")
	h:SetFrameStrata("HIGH")
	h:SetFrameLevel(12)
	h:SetSize(ICON_SIZE, ICON_SIZE)
	h:EnableMouse(false)
	h:SetParent(plate)
	h:SetPoint("BOTTOM", plate, "TOP", 0, -2)
	h.tex = h:CreateTexture(nil, "ARTWORK")
	h.tex:SetAllPoints(h)
	-- a slow bob, easier to spot in a crowd
	local ag = h:CreateAnimationGroup()
	ag:SetLooping("BOUNCE")
	local a = ag:CreateAnimation("Translation")
	a:SetOffset(0, 6); a:SetDuration(0.6); a:SetSmoothing("IN_OUT")
	h.anim = ag
	plate.m4lgNpcIcon = h
	return h
end

local function updatePlate(unit)
	if not (unit and C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return end
	-- not in instances (nameplates there are protected; touching them broke Blizzard's own, 28.11.2026), never a
	-- forbidden plate
	if IsInInstance and IsInInstance() then return end
	local plate = C_NamePlate.GetNamePlateForUnit(unit)
	if plate and plate.IsForbidden and plate:IsForbidden() then return end
	if not plate then return end
	local hit = cur and isStepNpc(unit, cur)
	if hit == nil and cur then return end   -- not readable now: keep what is shown
	local h = plate.m4lgNpcIcon
	if not hit then
		if h then h:Hide(); h.anim:Stop() end
		if markedUnit == unit then markedUnit, markedName = nil, nil end
		return
	end
	h = holderFor(plate)
	h.tex:SetTexture(ICON[cur.k] or ICON.accept)
	h:Show(); h.anim:Play()
	markedUnit = unit
	local nm = UnitName(unit)
	if nm and not isSecret(nm) then markedName = nm end
end

local function updateAllPlates()
	if not (C_NamePlate and C_NamePlate.GetNamePlates) then return end
	for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
		local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
		if unit then updatePlate(unit) end
	end
end

-- (no target button any more; updateButton stays as the place the events call)
local pending = false
local function updateButton() pending = false end

-- quests in the NPC's dialog ----------------------------------------------------------------------------------
-- the quests of the run of accept / turn-in steps at the marked NPC: ids and titles (game language when cached)
local function stepQuests()
	if not cur then return end
	local steps = ns.GuideState()
	local ids, titles = {}, {}
	local j = curIdx
	while steps[j] and steps[j].q and (steps[j].k == "accept" or steps[j].k == "turnin") and steps[j].npc == cur.npc do
		local q = steps[j].q
		ids[q] = true
		local t = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(q)
		if t and t ~= "" then titles[t:lower()] = true end
		if steps[j].n then titles[steps[j].n:lower()] = true end
		j = j + 1
	end
	return ids, titles
end

local function glow(b, on)
	if not b.m4lgGlow then
		if not on then return end
		local t = b:CreateTexture(nil, "OVERLAY")
		t:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
		t:SetBlendMode("ADD")
		t:SetVertexColor(0.2, 1, 0.2, 0.9)
		t:SetAllPoints(b)
		b.m4lgGlow = t
	end
	b.m4lgGlow:SetShown(on)
end

local function buttonText(b)
	local t = b.GetText and b:GetText()
	if not t then return end
	return (t:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("^%s+", ""):gsub("%s+$", "")):lower()
end

local function mark(b, ids, titles)
	if not (b and b.IsShown and b:IsShown()) then return end
	-- the list entry's own data first: a reused button may still carry an old questID (05.12.2026)
	local q = (b.GetElementData and (function()
		local d = b:GetElementData()
		return d and d.info and d.info.questID
	end)()) or b.questID
	local t = buttonText(b)
	glow(b, ids ~= nil and ((q and ids[q]) or (t and titles[t])) or false)
end

local function markDialog()
	local ids, titles = stepQuests()
	-- also every quest the plan accepts later in this part, up to the next flight / hearthstone (05.12.2026: "wenn man
	-- die später eh annimmt, dann bitte auch gleich gelb") - taken now, the guide passes over their accepts later
	local steps, idx
	if ns.GuideState then steps, idx = ns.GuideState() end   -- (not "a and f()": that keeps only steps)
	if steps and idx then
		ids, titles = ids or {}, titles or {}
		for j = idx, #steps do
			local t = steps[j]
			if j > idx and (t.k == "fly" or t.k == "hearth") then break end
			-- (not once taken: in the log it is a quest in progress, 05.12.2026)
			if t.k == "accept" and t.q and not C_QuestLog.GetLogIndexForQuestID(t.q) then
				ids[t.q] = true
				if t.n then titles[t.n:lower()] = true end
				local tt = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(t.q)
				if tt and tt ~= "" then titles[tt:lower()] = true end
			end
		end
	end
	-- gossip (scroll box in newer clients, numbered buttons in older)
	local gp = GossipFrame and GossipFrame.GreetingPanel
	if gp and gp.ScrollBox and gp.ScrollBox.ForEachFrame then
		gp.ScrollBox:ForEachFrame(function(b) mark(b, ids, titles) end)
	end
	for i = 1, 32 do
		local b = _G["GossipTitleButton" .. i]
		if not b then break end
		mark(b, ids, titles)
	end
	-- quest greeting (several quests without gossip)
	local qp = QuestFrameGreetingPanel
	if qp and qp.titleButtonPool and qp.titleButtonPool.EnumerateActive then
		for b in qp.titleButtonPool:EnumerateActive() do mark(b, ids, titles) end
	end
	for i = 1, 32 do
		local b = _G["QuestTitleButton" .. i]
		if not b then break end
		mark(b, ids, titles)
	end
end

-- learning the NPC: the one talked to offers / takes one of the step's quests, or has the plan's name
local function offersStepQuest(ev, ids)
	if ev == "GOSSIP_SHOW" and C_GossipInfo then
		for _, list in ipairs({ C_GossipInfo.GetAvailableQuests and C_GossipInfo.GetAvailableQuests() or {},
			C_GossipInfo.GetActiveQuests and C_GossipInfo.GetActiveQuests() or {} }) do
			for _, qi in ipairs(list) do if qi.questID and ids[qi.questID] then return true end end
		end
	elseif (ev == "QUEST_DETAIL" or ev == "QUEST_PROGRESS" or ev == "QUEST_COMPLETE") and GetQuestID then
		local q = GetQuestID()
		return q ~= nil and ids[q] == true
	end
	return false
end

local function learn(ev)
	if not cur or not cur.npc then return end
	local g, nm = UnitGUID("npc"), UnitName("npc")
	if not g or isSecret(g) or isSecret(nm) then return end
	local typ, _, _, _, _, id = strsplit("-", g)
	id = tonumber(id)
	if typ ~= "Creature" or not id then return end
	local ids = stepQuests() or {}
	if not (sameName(nm, cur.npc) or offersStepQuest(ev, ids)) then return end
	M4LevelGuideDB.npcSeen = M4LevelGuideDB.npcSeen or {}
	local k = M4LevelGuideDB.npcSeen[cur.npc]
	if k and k.id == id and k.name == nm then return end
	M4LevelGuideDB.npcSeen[cur.npc] = { id = id, name = nm }
	markedName = nm
	updateAllPlates()
	updateButton()
end

-- friendly NPC nameplates ------------------------------------------------------------------------------------
local CVAR = "nameplateShowFriendlyNPCs"
local hinted = false
local function hintPlates()
	if hinted or not cur then return end
	hinted = true
	if GetCVar(CVAR) ~= nil and not GetCVarBool(CVAR) then
		print("|cff34c759m4lg|r: Damit der nächste NPC ein Symbol über dem Kopf bekommt, müssen Namensplaketten für "
			.. "freundliche NPCs an sein: |cffffd100/m4lg plaketten|r schaltet sie an (oder aus).")
	end
end

M4LG_PlateCmd = function()
	if GetCVar(CVAR) == nil then print("|cff34c759m4lg|r: dieser Client kennt keine Plaketten für freundliche NPCs."); return end
	if InCombatLockdown() then print("|cff34c759m4lg|r: erst nach dem Kampf."); return end
	SetCVar(CVAR, GetCVarBool(CVAR) and "0" or "1")
	print("|cff34c759m4lg|r: Namensplaketten freundlicher NPCs " .. (GetCVarBool(CVAR) and "an" or "aus") .. ".")
end

-- events -------------------------------------------------------------------------------------------------------
local function stepChanged()
	local s, j = targetStep()
	if s == cur and j == curIdx then return false end
	cur, curIdx, markedUnit, markedName = s, j, nil, nil
	updateAllPlates()
	updateButton()
	hintPlates()
	return true
end

local f = CreateFrame("Frame")
for _, ev in ipairs({ "NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED", "PLAYER_REGEN_ENABLED", "GOSSIP_SHOW",
	"QUEST_GREETING", "QUEST_DETAIL", "QUEST_PROGRESS", "QUEST_COMPLETE", "PLAYER_ENTERING_WORLD" }) do
	f:RegisterEvent(ev)
end
f:SetScript("OnEvent", function(_, ev, unit)
	if ev == "NAME_PLATE_UNIT_ADDED" then
		pcall(updatePlate, unit)
		if markedUnit == unit then updateButton() end
	elseif ev == "NAME_PLATE_UNIT_REMOVED" then
		local plate = C_NamePlate.GetNamePlateForUnit(unit)
		if plate and plate.IsForbidden and plate:IsForbidden() then plate = nil end
		if plate and plate.m4lgNpcIcon then plate.m4lgNpcIcon:Hide(); plate.m4lgNpcIcon.anim:Stop() end
		if markedUnit == unit then markedUnit = nil end
	elseif ev == "PLAYER_REGEN_ENABLED" then
		pcall(updateAllPlates)
		if pending then updateButton() end
	elseif ev == "PLAYER_ENTERING_WORLD" then
		C_Timer.After(2, function() stepChanged(); updateButton() end)
	else
		pcall(learn, ev)
		if ev == "GOSSIP_SHOW" or ev == "QUEST_GREETING" then
			-- the dialog fills its buttons on the same event: look once it is drawn
			C_Timer.After(0, function() pcall(markDialog) end)
			C_Timer.After(0.15, function() pcall(markDialog) end)
		end
	end
end)

-- while a dialog is open its list can change (04.12.2026: a new gossip line came in, the buttons were reused and the
-- yellow highlight sat on the speech bubble instead of the quest): marked again five times a second
C_Timer.NewTicker(0.2, function()
	if (GossipFrame and GossipFrame:IsShown()) or (QuestFrameGreetingPanel and QuestFrameGreetingPanel:IsShown()) then
		pcall(markDialog)
	end
end)

-- the current step changes in Guide.lua (ticked off, skipped, another guide); the window may have moved or closed
local lastWin
C_Timer.NewTicker(0.5, function()
	local changed = stepChanged()
	local win = _G.M4LGGuideFrame
	local key = win and win:IsShown() and win:GetLeft() and (math.floor(win:GetLeft()) .. ":" .. math.floor(win:GetBottom())) or "off"
	if not changed and key ~= lastWin then updateButton() end
	lastWin = key
end)
