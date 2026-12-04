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
-- The look is Forever's own objective tracker (03.12.2026: "das ist das original questlog overlay. wir weichen schon
-- ordentlich ab"), built from the same parts as Blizzard_ObjectiveTracker in the 1.60 client (read from its CASC):
-- no ground; on top the tracker's header bar (atlas ui-questtracker-primary-objective-header, ObjectiveTrackerHeaderFont,
-- the red collapse-all button), each group a module header (UI-QuestTracker-Secondary-Objective-Header, the small
-- minus right); each quest a block: the POI circle left ("…" in progress, "?" ready), "[8] Title" in the difficulty
-- colour, the objectives as "- " lines (ObjectiveTrackerLineFont, 0.8 grey; done ones grey with the tracker's check);
-- the quest item as the tracker's item button at the right edge. Spacing as the tracker's module (blocks 10 apart,
-- lines 4, 10 under a header). Missing atlases fall back to plain textures.
local ADDON, ns = ...

local W, MAX_H = 330, 290   -- (as wide as the navi window with its portrait, docked on top - Guide.lua WIN_W)
local ICONS = "Interface\\AddOns\\m4-levelguide\\media\\icons\\"
local ICON = { done = "Interface\\GossipFrame\\ActiveQuestIcon", open = "Interface\\GossipFrame\\IncompleteQuestIcon" }
-- the tracker's geometry (Blizzard_ObjectiveTrackerModule.lua / Container.lua)
local TOP_H, MOD_TOP = 32, 38          -- the header bar; where the first group starts
local HEAD_H, FROM_HEAD = 20, 5        -- a group's header, the room under it to the first quest (small labels, 03.12.2026)
local BLOCK_GAP, LINE_GAP = 10, 4      -- between quests, between a quest's lines
local TX = 33                          -- the quest titles' left edge (the POI circle left of it)
local TEXT_X = 14                      -- the headers' text
-- Blizzard's colours (OBJECTIVE_TRACKER_COLOR)
local C_NORMAL, C_HIGH, C_DONE = { 0.8, 0.8, 0.8 }, { 1, 1, 1 }, { 0.6, 0.6, 0.6 }
-- a font object of the tracker where the client has it
local function font(name, fallback) return (rawget(_G, name) and name) or fallback end
-- an atlas where the client has it (false: the caller falls back)
local function atlas(tex, name, useSize)
	if C_Texture and C_Texture.GetAtlasInfo and not C_Texture.GetAtlasInfo(name) then return false end
	local ok, r = pcall(tex.SetAtlas, tex, name, useSize)
	return ok and r ~= false
end
local function atlasHeight(name, default)
	local info = C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(name)
	return (info and info.height and info.height > 0) and info.height or default
end
ns.TrackerAtlas = atlas   -- (the navi window's header bar, Guide.lua)

-- a dark ground that fades out at every edge (03.12.2026: "ein dunkler Hintergrund, der an allen Kanten ausfadet"),
-- behind the quest list and the navi window docked on it: nine pieces - a solid middle, gradients along the
-- edges, the corners fading along both (a vertical gradient over a horizontal one)
local BG_A, BG_FADE = 0.55, 64   -- (64: "stärker ausfaden")
local function grad(t, dir, a1, a2)
	if t.SetGradient and CreateColor then
		pcall(t.SetGradient, t, dir, CreateColor(0, 0, 0, a1), CreateColor(0, 0, 0, a2))
	elseif t.SetGradientAlpha then
		t:SetGradientAlpha(dir, 0, 0, 0, a1, 0, 0, 0, a2)
	end
end
local function fadeGround(parent)
	local g = CreateFrame("Frame", nil, UIParent)
	g:SetFrameStrata("BACKGROUND")
	local function piece()
		local t = g:CreateTexture(nil, "BACKGROUND")
		t:SetTexture("Interface\\Buttons\\WHITE8X8")
		return t
	end
	local F = BG_FADE
	local mid = piece(); mid:SetPoint("TOPLEFT", F, -F); mid:SetPoint("BOTTOMRIGHT", -F, F); mid:SetVertexColor(0, 0, 0, BG_A)
	local l = piece(); l:SetPoint("TOPLEFT", 0, -F); l:SetPoint("BOTTOMRIGHT", g, "BOTTOMLEFT", F, F); grad(l, "HORIZONTAL", 0, BG_A)
	local r = piece(); r:SetPoint("TOPRIGHT", 0, -F); r:SetPoint("BOTTOMLEFT", g, "BOTTOMRIGHT", -F, F); grad(r, "HORIZONTAL", BG_A, 0)
	local t = piece(); t:SetPoint("TOPLEFT", F, 0); t:SetPoint("BOTTOMRIGHT", g, "TOPRIGHT", -F, -F); grad(t, "VERTICAL", BG_A, 0)
	local b = piece(); b:SetPoint("BOTTOMLEFT", F, 0); b:SetPoint("TOPRIGHT", g, "BOTTOMRIGHT", -F, F); grad(b, "VERTICAL", 0, BG_A)
	-- corners: fading along both edges (03.12.2026: one-way corner gradients left dark blocks) - stripes across
	-- the corner, each a gradient along the corner's other axis up to the ground's alpha times the stripe's place
	local N = 16
	local sw = F / N
	for i = 1, N do
		local a = BG_A * (i - 0.5) / N   -- (toward the middle: stripe N)
		local off = (i - 1) * sw
		-- top left / bottom left: stripes from the left edge inwards, gradient vertical
		local t1 = piece(); t1:SetSize(sw, F); t1:SetPoint("TOPLEFT", off, 0); grad(t1, "VERTICAL", a, 0)
		local t2 = piece(); t2:SetSize(sw, F); t2:SetPoint("BOTTOMLEFT", off, 0); grad(t2, "VERTICAL", 0, a)
		-- top right / bottom right: stripes from the right edge inwards
		local t3 = piece(); t3:SetSize(sw, F); t3:SetPoint("TOPRIGHT", -off, 0); grad(t3, "VERTICAL", a, 0)
		local t4 = piece(); t4:SetSize(sw, F); t4:SetPoint("BOTTOMRIGHT", -off, 0); grad(t4, "VERTICAL", 0, a)
	end
	return g
end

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
-- the stack's place per character (03.12.2026: a new twink had it in the middle of the screen - the place was one for
-- the account, in screen units, and the twink's UI scale differs); a character without one starts where Blizzard's
-- tracker is (blizzPos, read before it is parked). The old account-wide place goes to the first character of level 20+.
local blizzPos
local function charKey()
	if M4LG_CharKey then return M4LG_CharKey() end
	local name, realm = UnitFullName("player")
	return ((realm and realm ~= "") and realm or "?") .. "-" .. (name or "?")
end
local function getPoint()
	local d = db()
	d.points = d.points or {}
	local k = charKey()
	if not d.points[k] and d.point and (UnitLevel("player") or 0) >= 20 then
		local p = d.point
		if p[3] ~= "right" then p = { p[1] + 300, p[2], "right" } end   -- an old place: its left edge at 300 px
		d.points[k] = p
		d.point = nil
	end
	return d.points[k]
end
local function setPoint(p)
	local d = db()
	d.points = d.points or {}
	d.points[charKey()] = p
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
-- a quest hidden in the game's quest log (not tracked) stays out of the list too (03.12.2026: "wenn ich Quests im
-- richtigen Questlog ausblende, sollen sie auch nicht im Tracker stehen"); a client without the watch API: all
local function watched(q, i)
	if C_QuestLog.GetQuestWatchType then return C_QuestLog.GetQuestWatchType(q) ~= nil end
	if IsQuestWatched and i then return IsQuestWatched(i) and true or false end
	return true
end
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
		-- (the count "Quests 19/40" is the log's: hidden quests count too)
		if info and not info.isHeader and not info.isHidden and info.questID and info.questID > 0 then total = total + 1 end
		if info and not info.isHeader and not info.isHidden and info.questID and info.questID > 0 and watched(info.questID, i) then
			local q = info.questID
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

-- "[8] Title" in the quest's difficulty colour, as the tracker writes it (the client's own
-- SetQuestTitleLevelAndDifficultyColor where it has it); a quest of the player's level in the tracker's title gold
local function trackerTitle(q, title, level)
	local f = rawget(_G, "SetQuestTitleLevelAndDifficultyColor")
	if f and q then
		local ok, t = pcall(f, q, title)
		if ok and type(t) == "string" and t ~= "" then return t end
	end
	if not level or level <= 0 then return title end
	local c = GetQuestDifficultyColor and GetQuestDifficultyColor(level)
	local s = ("[%d] %s"):format(level, title)
	if c and not (c.r > 0.95 and c.g > 0.95 and c.b < 0.1) then
		return ("|cff%02x%02x%02x%s|r"):format(c.r * 255, c.g * 255, c.b * 255, s)
	end
	return s
end
-- a quest in the log by its id as the tracker writes it (nil when it is not in the log): the navi window's quest
ns.TrackerQuestTitle = function(q, title)
	local idx = C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(q)
	local info = idx and C_QuestLog.GetInfo(idx)
	if not info then return nil end
	return trackerTitle(q, title or info.title, info.level)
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

-- the right-click menu of a quest, as Blizzard's tracker has it: focus, open, share, link in chat, stop tracking,
-- abandon (with the game's own confirmation). The modern menu (MenuUtil) where the client has it, else a dropdown.
do
	local function logIndex(q)
		return (C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(q)) or (GetQuestLogIndexByID and GetQuestLogIndexByID(q))
	end
	local function selectQuest(q)
		if C_QuestLog.SetSelectedQuest then pcall(C_QuestLog.SetSelectedQuest, q) end
		local idx = logIndex(q)
		if idx and SelectQuestLogEntry then pcall(SelectQuestLogEntry, idx) end
	end
	local function title(q) return C_QuestLog.GetTitleForQuestID(q) or ("Quest " .. q) end
	local function shareable(q)
		if not IsInGroup or not IsInGroup() then return false end
		if C_QuestLog.IsPushableQuest then return C_QuestLog.IsPushableQuest(q) and true or false end
		if not (logIndex(q) and GetQuestLogPushable) then return false end
		selectQuest(q)
		return GetQuestLogPushable() and true or false
	end
	local function entries(q)
		local list = {}
		local focus = C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID and C_SuperTrack.GetSuperTrackedQuestID() == q
		if C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
			list[#list + 1] = { focus and "Fokus entfernen" or "Fokus setzen", function()
				pcall(C_SuperTrack.SetSuperTrackedQuestID, focus and 0 or q)   -- (the list follows SUPER_TRACKING_CHANGED)
			end }
		end
		list[#list + 1] = { "Questdetails öffnen", function() openQuest(q) end }
		list[#list + 1] = { "Quest teilen", function()
			selectQuest(q)
			if QuestLogPushQuest then QuestLogPushQuest() end
		end, not shareable(q) }
		list[#list + 1] = { "Im Chat verlinken", function()
			local link = GetQuestLink and GetQuestLink(q)
			if not link then local idx = logIndex(q); link = idx and GetQuestLink and GetQuestLink(idx) end
			if link and ChatEdit_InsertLink then
				if not ChatEdit_InsertLink(link) and ChatFrame_OpenChat then ChatFrame_OpenChat(link) end
			end
		end }
		local watched = (C_QuestLog.GetQuestWatchType and C_QuestLog.GetQuestWatchType(q) ~= nil)
			or (IsQuestWatched and logIndex(q) and IsQuestWatched(logIndex(q)))
		if watched and (C_QuestLog.RemoveQuestWatch or RemoveQuestWatch) then
			list[#list + 1] = { "Verfolgung beenden", function()
				if C_QuestLog.RemoveQuestWatch then pcall(C_QuestLog.RemoveQuestWatch, q) else pcall(RemoveQuestWatch, logIndex(q)) end
			end }
		end
		list[#list + 1] = { "|cffff4040Quest abbrechen|r", function()
			selectQuest(q)
			if C_QuestLog.SetAbandonQuest then C_QuestLog.SetAbandonQuest() elseif SetAbandonQuest then SetAbandonQuest() end
			local name = (C_QuestLog.GetAbandonQuest and title(q)) or (GetAbandonQuestName and GetAbandonQuestName()) or title(q)
			StaticPopup_Show("ABANDON_QUEST", name)
		end }
		return list
	end
	local dd
	ns.QuestMenu = function(owner, q)
		if InCombatLockdown() then return end
		local list = entries(q)
		if MenuUtil and MenuUtil.CreateContextMenu then
			MenuUtil.CreateContextMenu(owner, function(_, root)
				root:CreateTitle(title(q))
				for _, e in ipairs(list) do
					local b = root:CreateButton(e[1], e[2])
					if e[3] and b.SetEnabled then b:SetEnabled(false) end
				end
			end)
			return
		end
		if not (UIDropDownMenu_Initialize and ToggleDropDownMenu) then return end
		dd = dd or CreateFrame("Frame", "M4LGQuestMenu", UIParent, "UIDropDownMenuTemplate")
		UIDropDownMenu_Initialize(dd, function()
			local info = UIDropDownMenu_CreateInfo()
			info.text, info.isTitle, info.notCheckable = title(q), true, true
			UIDropDownMenu_AddButton(info)
			for _, e in ipairs(list) do
				info = UIDropDownMenu_CreateInfo()
				info.text, info.func, info.notCheckable, info.disabled = e[1], e[2], true, e[3]
				UIDropDownMenu_AddButton(info)
			end
		end, "MENU")
		ToggleDropDownMenu(1, nil, dd, "cursor", 0, 0)
	end
end
local frame, heads, rows = nil, {}, {}
-- the ground spans the list and, docked on it, the navi window (one ground, no seam between them)
local function placeGround()
	local g = frame and frame.ground
	if not g then return end
	if not frame:IsShown() then g:Hide() return end
	local nav = _G.M4LGGuideFrame
	local up = 0
	if nav and nav:IsShown() and nav.docked and nav:GetTop() and frame:GetTop() then up = nav:GetTop() - frame:GetTop() end
	local h = BG_FADE / 2
	g:ClearAllPoints()
	g:SetPoint("TOPLEFT", frame, "TOPLEFT", -h, up + h)
	g:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", h, -h)
	g:Show()
end
-- the stack under the minimap (03.12.2026: "das Fenster soll von oben nach unten wachsen"): the saved place is the
-- stack's top right corner - the navi window docked there, the list right under it; without the window the list
-- there. Both grow downwards.
local lastDocked
local function stack()
	if not frame then return end
	local p = getPoint() or blizzPos
	local r, t = p and p[3] == "right" and p[1], p and p[3] == "right" and p[2]
	local nav = _G.M4LGGuideFrame
	local docked = (nav and nav:IsShown() and nav.docked) and true or false
	local function at(f)
		if r then f:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", r, t) else f:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -40, -250) end
	end
	-- the list hangs on the screen, not on the window (03.12.2026: in a fight the window could not grow - the list
	-- with its secure item buttons hung on it, so the game refused the window's new size and its text ran over the
	-- list): its place is worked out from the window's height, again out of combat when that changed
	if docked then
		nav:ClearAllPoints(); at(nav)
	end
	-- (03.12.2026: the list ran under the navi window now and then - the window docked or grew in a fight, the list
	-- could not move then, and "lastDocked" already said it had: kept only once the list really moved)
	if InCombatLockdown() then return end
	lastDocked = docked
	frame:ClearAllPoints()
	if docked and r then
		frame:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", r, t - (nav:GetHeight() or 0) - 4)
	elseif docked then
		frame:SetPoint("TOPRIGHT", nav, "BOTTOMRIGHT", 0, -4)   -- (no saved place yet: once, before the first drag)
	else
		at(frame)
	end
	frame.stackNavH = docked and math.floor((nav:GetHeight() or 0) + 0.5) or nil
end
ns.QuestListStack = stack
-- moving the stack (03.12.2026: "Fenster lässt sich nicht mehr verschieben" - the list hung on the navi window and
-- could not be dragged): its root - the docked navi window, else the list - moves; its top right is saved
local function stackRoot()
	local nav = _G.M4LGGuideFrame
	if nav and nav:IsShown() and nav.docked then return nav end
	return frame
end
ns.StackDragStart = function()
	if InCombatLockdown() or not frame then return end
	local r = stackRoot()
	if r ~= frame then frame:ClearAllPoints(); frame:SetPoint("TOPRIGHT", r, "BOTTOMRIGHT", 0, -4) end   -- (follows the drag)
	r:SetMovable(true); r:StartMoving(); r.isMoving = true
end
ns.StackDragStop = function()
	if not frame then return end
	local r = stackRoot()
	r:StopMovingOrSizing()
	C_Timer.After(0.1, function() r.isMoving = nil end)   -- (the navi window's click after a drag is no click)
	local x, y = r:GetRight(), r:GetTop()
	if x and y then setPoint({ x, y, "right" }) end
	stack()
end
local refresh, nav

-- a group's header: the tracker's module header (gold text on its bar with the gold line, the small minus / plus right)
local function setFoldSign(btn, isFolded)
	local n, p = btn:GetNormalTexture(), btn:GetPushedTexture()
	local key = isFolded and "expand" or "collapse"
	if not (n and atlas(n, "ui-questtrackerbutton-secondary-" .. key, true)) then
		btn:SetNormalTexture(isFolded and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
		return
	end
	if p then atlas(p, "ui-questtrackerbutton-secondary-" .. key .. "-pressed", true) end
end
local function newHead(i)
	local b = CreateFrame("Button", nil, frame.content)
	b:SetSize(W, 18)
	-- 03.12.2026 ("Quests und direkt danach Abgabe später ist Quatsch - die Unterkategorien müssen anders sein"):
	-- a group is a small grey label under the "Quests" header - upper case, its count, no line
	local SUB = { 0.62, 0.62, 0.62 }
	b.sub = SUB
	b.bg = b:CreateTexture(nil, "BACKGROUND")
	b.bg:SetPoint("LEFT"); b.bg:SetPoint("RIGHT")
	if false then   -- (03.12.2026: the stretched atlas bar looked odd - text and a thin gold line, as Forever's "Quests")
		b.bg:SetHeight(atlasHeight("UI-QuestTracker-Secondary-Objective-Header", 26))
	else
		b.bg:Hide()
	end
	b.text = b:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	b.text:SetPoint("LEFT", TEXT_X, 0)
	b.text:SetJustifyH("LEFT"); b.text:SetWordWrap(false)
	b.text:SetTextColor(SUB[1], SUB[2], SUB[3])
	-- the small minus / plus (a button of its own as in the tracker; its click is the header's)
	b.sign = CreateFrame("Button", nil, b)
	b.sign:SetSize(12, 12)
	b.sign:SetPoint("RIGHT", -2, 0)
	b.sign:SetAlpha(0.55)
	b.sign:SetNormalTexture("Interface\\Buttons\\UI-MinusButton-Up")
	b.sign:SetPushedTexture("Interface\\Buttons\\UI-MinusButton-Down")
	local hl = b.sign:CreateTexture(nil, "HIGHLIGHT")
	if atlas(hl, "ui-questtrackerbutton-yellow-highlight", true) then hl:SetBlendMode("ADD"); hl:SetPoint("CENTER") else hl:Hide() end
	local function toggle(self)
		local h = self.g and self or self:GetParent()
		db().fold[h.g.key] = not folded(h.g)
		refresh()
	end
	b:SetScript("OnClick", toggle)
	b.sign:SetScript("OnClick", toggle)
	b:SetScript("OnEnter", function(self) self.text:SetTextColor(1, 1, 1) end)
	b:SetScript("OnLeave", function(self) self.text:SetTextColor(SUB[1], SUB[2], SUB[3]) end)
	-- the mouse wheel over a header scrolls the list (03.12.2026: "der Scroll ist buggy" - the rows and headers
	-- took the wheel and the list scrolled only between them)
	b:EnableMouseWheel(true); b:SetScript("OnMouseWheel", function(_, d) if frame.wheel then frame.wheel(d) end end)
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
	GameTooltip:AddLine("Klick: im Questlog öffnen", 0.5, 0.5, 0.5)
	GameTooltip:Show()
end

-- the title's colour where the client's text has none (Blizzard's OBJECTIVE_TRACKER_BLOCK_HEADER_COLOR; under the
-- mouse NORMAL_FONT_COLOR)
local function titleColor(b, hover)
	local c = (not hover and rawget(_G, "OBJECTIVE_TRACKER_BLOCK_HEADER_COLOR")) or rawget(_G, "NORMAL_FONT_COLOR")
	if c then b.title:SetTextColor(c.r, c.g, c.b) else b.title:SetTextColor(1, 0.82, 0) end
end
-- a quest's objective line: the dash, the text right of it (wrapped lines stay right of the dash), the check left
local function lineOf(b, k)
	local l = b.lines[k]
	if l then return l end
	l = {}
	l.dash = b:CreateFontString(nil, "ARTWORK", font("ObjectiveTrackerLineFont", "GameFontHighlight"))
	l.dash:SetText(rawget(_G, "QUEST_DASH") or "- ")
	l.text = b:CreateFontString(nil, "ARTWORK", font("ObjectiveTrackerLineFont", "GameFontHighlight"))
	l.text:SetJustifyH("LEFT"); l.text:SetJustifyV("TOP")
	l.text:SetPoint("TOPLEFT", l.dash, "TOPRIGHT", 0, 0)
	l.check = b:CreateTexture(nil, "ARTWORK")
	l.check:SetSize(16, 16)
	l.check:SetPoint("TOPLEFT", l.dash, "TOPLEFT", -10, 2)
	if not atlas(l.check, "ui-questtracker-tracker-check", false) then l.check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check") end
	b.lines[k] = l
	return l
end
local function lineColor(l, hover)
	local c = l.done and C_DONE or (hover and C_HIGH or C_NORMAL)
	l.text:SetTextColor(c[1], c[2], c[3]); l.dash:SetTextColor(c[1], c[2], c[3])
end

local function newRow(i)
	local b = CreateFrame("Button", nil, frame.content)
	b:SetWidth(W - 4)
	b.lines = {}
	-- the POI circle of the tracker (UI-QuestPoi-QuestNumber with "…" / "?" on it), left of the title
	b.poi = CreateFrame("Frame", nil, b)
	b.poi:SetSize(20, 20)
	b.poi:SetPoint("CENTER", b, "TOPLEFT", TX - 17, -5)
	b.poi.bg = b.poi:CreateTexture(nil, "BACKGROUND")
	b.poi.bg:SetPoint("CENTER")
	b.poi.icon = b.poi:CreateTexture(nil, "ARTWORK")
	b.poi.icon:SetPoint("CENTER")
	-- a later turn-in: the map's clock on the circle (lower right)
	b.clock = b.poi:CreateTexture(nil, "OVERLAY")
	b.clock:SetSize(10, 10)
	b.clock:SetPoint("CENTER", b.poi, "BOTTOMRIGHT", -1, 2)
	b.clock:SetTexture(ICONS .. "clock")
	b.title = b:CreateFontString(nil, "ARTWORK", font("ObjectiveTrackerLineFont", "GameFontNormal"))
	b.title:SetPoint("TOPLEFT", TX, 0)
	b.title:SetJustifyH("LEFT"); b.title:SetJustifyV("TOP")
	b.title:SetWordWrap(true)
	if b.title.SetMaxLines then b.title:SetMaxLines(2) end
	b:SetScript("OnEnter", function(self)
		titleColor(self, true)
		for _, l in ipairs(self.lines) do lineColor(l, true) end
		showTip(self)
	end)
	b:SetScript("OnLeave", function(self)
		titleColor(self, false)
		for _, l in ipairs(self.lines) do lineColor(l, false) end
		GameTooltip:Hide()
	end)
	-- left: the quest log at the quest; the POI circle or a right click: the quest in focus (super-tracked, the
	-- game's own focus - its yellow circle here and the arrow on the map; again: focus off)
	b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	b:SetScript("OnClick", function(self, button)
		local q = self.e and self.e.q
		if not q then return end
		local poiHit = self.poi and self.poi:IsMouseOver()
		-- right: the tracker's menu (03.12.2026: "genau wie im Original-Tracker mit Rechtsklick teilen und die anderen
		-- Optionen")
		if button == "RightButton" and not poiHit and ns.QuestMenu then ns.QuestMenu(self, q); return end
		if (button == "RightButton" or poiHit) and C_SuperTrack and C_SuperTrack.SetSuperTrackedQuestID then
			local cur = C_SuperTrack.GetSuperTrackedQuestID and C_SuperTrack.GetSuperTrackedQuestID()
			pcall(C_SuperTrack.SetSuperTrackedQuestID, cur == q and 0 or q)
			refresh()
			return
		end
		openQuest(q)
	end)
	-- the quest's item to use (30.11.2026: "I can't press the quest items any more" - Blizzard's tracker, which had
	-- them, is hidden): a secure button at the row's right edge like the tracker's item button; set up, shown and
	-- hidden only out of combat
	local it = CreateFrame("Button", nil, b, "SecureActionButtonTemplate")
	it:SetSize(26, 26)
	-- anchored to the row itself (a secure button anchored to a texture made the game refuse the SetPoint, 30.11.2026)
	it:SetPoint("TOPRIGHT", b, "TOPRIGHT", 0, 2)
	it:SetAttribute("type", "item")
	it:RegisterForClicks("AnyUp", "AnyDown")
	it.icon = it:CreateTexture(nil, "BORDER")
	it.icon:SetAllPoints()
	it.cd = CreateFrame("Cooldown", nil, it, "CooldownFrameTemplate")
	it.cd:SetAllPoints()
	it.frameTex = it:CreateTexture(nil, "ARTWORK")
	it.frameTex:SetSize(42, 42)
	it.frameTex:SetPoint("CENTER")
	if not atlas(it.frameTex, "UI-QuestTrackerButton-QuestItem-Frame", false) then
		it.frameTex:SetTexture("Interface\\Buttons\\UI-Quickslot2"); it.frameTex:SetSize(44, 44)
	end
	it:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	it:SetPushedTexture("Interface\\Buttons\\UI-Quickslot-Depress")
	it.count = it:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	it.count:SetPoint("BOTTOMRIGHT", -3, 2)
	it:SetScript("OnEnter", function(self)
		if not self.itemId then return end
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:SetItemByID(self.itemId)
		GameTooltip:AddLine("Klick: benutzen", 0.2, 1, 0.2)
		GameTooltip:Show()
	end)
	it:SetScript("OnLeave", function() GameTooltip:Hide() end)
	it:Hide()
	b.item = it
	b:EnableMouseWheel(true); b:SetScript("OnMouseWheel", function(_, d) if frame.wheel then frame.wheel(d) end end)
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
	else
		it.itemId = nil
		it:Hide()
	end
end

-- the POI circle: "?" ready to turn in, "…" in progress; the quest of the current step in the super-tracked look
local function setPoi(b, e, g)
	local p = b.poi
	-- the quest in focus (03.12.2026: "wenn ich ein Quest im Tracker in den Fokus setze, wird das Icon nicht gelb"):
	-- the game's super-tracked quest; else the quest of the current step
	local st = C_SuperTrack and C_SuperTrack.GetSuperTrackedQuestID and C_SuperTrack.GetSuperTrackedQuestID()
	local sel = (st and st > 0) and (st == e.q) or g.key == "now"
	local okBg = atlas(p.bg, sel and "UI-QuestPoi-QuestNumber-SuperTracked" or "UI-QuestPoi-QuestNumber", true)
	local okIc = atlas(p.icon, e.done and "UI-QuestIcon-TurnIn-Normal" or (sel and "Quest-In-Progress-Icon-Brown" or "Quest-In-Progress-Icon-yellow"), true)
	if not (okBg and okIc) then
		p.bg:SetTexture(nil)
		p.icon:SetTexture(e.done and ICON.done or ICON.open); p.icon:SetSize(16, 16)
	end
	local dim = g.key == "free" or g.key == "group"
	p.bg:SetDesaturated(dim); p.icon:SetDesaturated(dim)
end

-- the lines under the title: the objectives (done ones grey with the check), or where a finished quest goes
local function rowLines(e)
	local out = {}
	if e.done then
		local fmt = ns.GuideAPI and ns.GuideAPI.fmtTime
		if e.later then
			out[1] = { text = ("Später abgeben%s%s"):format(e.npc and (" bei " .. e.npc) or "",
				"") }   -- (03.12.2026: no "in ca. 1 h 31 min" in the line; the tooltip has it)
		else
			out[1] = { text = e.npc and ("Abgabe bei " .. e.npc) or (rawget(_G, "QUEST_WATCH_QUEST_READY") or "Bereit zur Abgabe") }
		end
		return out
	end
	for _, o in ipairs(e.objs) do
		local t = type(o.text) == "string" and o.text or ""
		if t ~= "" then out[#out + 1] = { text = t, done = o.finished and true or false } end
	end
	return out
end

-- textOnly (in combat): the texts only - no height, no item button, no new lines (the rows hold secure buttons then)
local function fillRow(b, e, g, textOnly)
	b.e, b.g = e, g
	if not textOnly then local ok = pcall(setItem, b, e); if not ok then b.item:Hide() end end
	setPoi(b, e, g)
	b.clock:SetShown(e.later and true or false)
	local tw = W - 4 - TX - (b.item:IsShown() and 32 or 4)
	if not textOnly then b.title:SetWidth(tw) end
	-- a class quest of the plan: the class symbol after the name (04.12.2026)
	local cq = e.q and ns.IsClassQuest and ns.IsClassQuest(e.q)
	b.title:SetText(trackerTitle(e.q, e.title, e.level) .. (cq and ns.ClassIcon and ("  " .. ns.ClassIcon(14)) or ""))
	titleColor(b, b:IsMouseOver())
	local list = rowLines(e)
	if textOnly then
		-- (only the lines laid out: their texts and colours follow)
		for k, l in ipairs(b.lines) do
			if l.text:IsShown() and list[k] then
				l.text:SetText(list[k].text); l.done = list[k].done
				l.check:SetShown(l.done and true or false); l.dash:SetAlpha(l.done and 0 or 1)
				lineColor(l, false)
			end
		end
		return b.height or 0
	end
	local y = math.max(b.title:GetStringHeight() or 12, 12)
	for k, item in ipairs(list) do
		local l = lineOf(b, k)
		y = y + LINE_GAP
		l.dash:ClearAllPoints()
		l.dash:SetPoint("TOPLEFT", b, "TOPLEFT", TX, -y)
		l.text:SetWidth(W - 4 - TX - (l.dash:GetStringWidth() or 8) - 4)
		l.text:SetText(item.text)
		l.done = item.done
		-- (a done objective: the dash hidden, its room kept - OBJECTIVE_DASH_STYLE_HIDE - and the check left of it)
		l.dash:SetAlpha(item.done and 0 or 1)
		l.check:SetShown(item.done and true or false)
		lineColor(l, false)
		l.dash:Show(); l.text:Show()
		y = y + math.max(l.text:GetStringHeight() or 12, 12)
	end
	for k = #list + 1, #b.lines do
		local l = b.lines[k]
		l.dash:Hide(); l.text:Hide(); l.check:Hide()
	end
	if b.item:IsShown() then y = math.max(y, 26) end
	b.height = math.floor(y + 0.5)
	b:SetHeight(b.height)
	return b.height
end

-- the step block ----------------------------------------------------------------------------------------------------
-- each line of text cut with "..." to fit width, so no line wraps (03.12.2026: "Knochen von Tyaeha Dunkelschwur: 0/1"
-- took two lines; a non-wrapping font string showed only the first objective)
local measure
local function fitLines(el, text, width)
	if not text or text == "" or not width or width <= 0 then return text end
	if not measure then
		measure = UIParent:CreateFontString(nil, "BACKGROUND")
		measure:SetPoint("TOPLEFT", UIParent, "BOTTOMRIGHT", 100, -100); measure:SetAlpha(0); measure:SetWordWrap(false)
	end
	local f, sz, fl = el:GetFont()
	if f then measure:SetFont(f, sz, fl or "") else measure:SetFontObject(el:GetFontObject()) end
	local function w(t)
		measure:SetText(t)
		return (measure.GetUnboundedStringWidth and measure:GetUnboundedStringWidth()) or measure:GetStringWidth() or 0
	end
	local out = {}
	for line in (text .. "\n"):gmatch("(.-)\n") do
		if w(line) > width then
			local body, tail = line:match("^(.-)(|r)$")
			body, tail = body or line, tail or ""
			local chars = {}
			for ch in body:gmatch("[%z\1-\127\194-\244][\128-\191]*") do chars[#chars + 1] = ch end
			local lo, hi = 0, #chars
			while lo < hi do
				local mid = math.floor((lo + hi + 1) / 2)
				if w(table.concat(chars, "", 1, mid) .. "..." .. tail) <= width then lo = mid else hi = mid - 1 end
			end
			line = table.concat(chars, "", 1, lo) .. "..." .. tail
		end
		out[#out + 1] = line
	end
	return table.concat(out, "\n")
end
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
	n.dist = n:CreateFontString(nil, "OVERLAY", font("ObjectiveTrackerLineFont", "GameFontHighlightSmall"))
	n.dist:SetPoint("TOPRIGHT", 0, 0); n.dist:SetJustifyH("RIGHT")
	n.head = fs(font("ObjectiveTrackerLineFont", "GameFontNormalSmall"), 0, false)
	n.head:SetTextColor(1, 0.82, 0)
	n.head:SetPoint("RIGHT", n.dist, "LEFT", -6, 0)
	-- the quest: like the tracker's quest titles (gold), the rest as its objective lines (0.8 grey)
	n.name = fs(font("ObjectiveTrackerLineFont", "GameFontNormal"), 0)
	do local c = rawget(_G, "OBJECTIVE_TRACKER_BLOCK_HEADER_COLOR"); if c then n.name:SetTextColor(c.r, c.g, c.b) else n.name:SetTextColor(1, 0.82, 0) end end
	if n.name.SetMaxLines then n.name:SetMaxLines(2) end
	n.who = fs(font("ObjectiveTrackerLineFont", "GameFontHighlightSmall"), 0, false)
	n.who:SetTextColor(C_NORMAL[1], C_NORMAL[2], C_NORMAL[3])
	n.objs = fs(font("ObjectiveTrackerLineFont", "GameFontHighlightSmall"), 0)   -- (each line cut to fit: fitLines)
	n.objs:SetTextColor(C_NORMAL[1], C_NORMAL[2], C_NORMAL[3])
	if n.objs.SetSpacing then n.objs:SetSpacing(LINE_GAP) end
	n.npc = fs("GameFontDisableSmall", 0, false)
	n.npc:SetWidth(W - 16 - 96)
	n.hint = fs("GameFontRedSmall", 0)
	-- the NPC portrait: the model on the scene, no frame (the tracker has no ground either)
	local pf = CreateFrame("Frame", nil, n)
	pf:SetSize(PORT, PORT)
	pf:SetPoint("TOPLEFT", 0, 0)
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
	-- "Bug": report that the quest or the guide's step is broken (Report.lua; 03.12.2026)
	n.bugBtn = navButton(n, 22, 14)
	local bt = n.bugBtn:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	bt:SetPoint("RIGHT"); bt:SetText("Bug")
	n.bugBtn:SetFontString(bt)
	n.bugBtn:SetScript("OnEnter", function(self)
		bt:SetTextColor(1, 0.3, 0.3)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:AddLine("Fehler melden", 1, 1, 1)
		GameTooltip:AddLine("Quest oder Guide-Schritt spinnt? Geht an den Planer.", 0.8, 0.8, 0.8, true)
		GameTooltip:Show()
	end)
	n.bugBtn:SetScript("OnLeave", function() bt:SetTextColor(0.5, 0.5, 0.5); GameTooltip:Hide() end)
	n.bugBtn:SetScript("OnClick", function(self) if ns.ReportOpen then ns.ReportOpen(self:GetParent().q, "list") end end)
	n:SetScript("OnEnter", function(self)
		if not (self.q and C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(self.q)) then return end
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:AddLine(C_QuestLog.GetTitleForQuestID(self.q) or tostring(self.q), 1, 1, 1)
		GameTooltip:AddLine("Klick: im Questlog öffnen", 0.5, 0.5, 0.5)
		GameTooltip:Show()
	end)
	n:SetScript("OnLeave", function() GameTooltip:Hide() end)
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
	n.objs:SetText(fitLines(n.objs, v.objs or "", n.objs:GetWidth()))
	n.rateBtn:SetShown(v.rate)
	n.bugBtn:SetShown(v.stepping or v.q ~= nil)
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
		if e[1] == "objs" then el:SetText(fitLines(el, v.objs or "", el:GetWidth() - 2)) end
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
	n.bugBtn:ClearAllPoints(); n.bugBtn:SetPoint("RIGHT", n.rateBtn:IsShown() and n.rateBtn or n.prevBtn, "LEFT", -6, 0)
	n.height = math.floor(h + 2.5)
	n:SetHeight(n.height)
	return n.height
end

local function countText(total)
	return ("Quests  %d/%d"):format(total, (C_QuestLog.GetMaxNumQuestsCanAccept and C_QuestLog.GetMaxNumQuestsCanAccept()) or 25)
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
				-- (a folded group says how many quests it holds)
				h.text:SetText(step and g.title:upper() or ("%s  |cff6a6a6a%d|r"):format(g.title:upper(), #list))
				setFoldSign(h.sign, folded(g))
				h:ClearAllPoints()
				if hi > 1 then y = y - BLOCK_GAP end   -- (the tracker's moduleSpacing)
				h:SetPoint("TOPLEFT", 0, y)
				h:Show()
				y = y - HEAD_H
				if step and not folded(g) then
					local nh = fillNav(view)
					nav:ClearAllPoints()
					nav:SetPoint("TOPLEFT", 8, y - FROM_HEAD)
					nav:Show()
					y = y - FROM_HEAD - nh
				end
				if not folded(g) then
					for _, e in ipairs(list) do
						ri = ri + 1
						local r = rows[ri] or newRow(ri)
						local rh = fillRow(r, e, g)
						r:ClearAllPoints()
						-- (10 under the header to the first quest, 10 between quests - the tracker's two offsets are the same)
						y = y - BLOCK_GAP
						r:SetPoint("TOPLEFT", 0, y)
						r:Show()
						y = y - rh
					end
				end
			end
		end
	end
	local full = -y + 4
	local view = math.min(full, MAX_H)
	frame.content:SetHeight(math.max(full, 1))
	frame.scroll:SetShown(not frame.collapsed)
	frame.scroll:SetHeight(math.max(view, 1))
	frame.maxScroll = math.max(0, full - view)
	frame.scroll:SetVerticalScroll(math.min(frame.scroll:GetVerticalScroll(), frame.maxScroll))
	frame.updateThumb()
	frame:SetHeight(frame.collapsed and TOP_H or (view + MOD_TOP))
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
	-- no ground (as the tracker): the frame itself takes no mouse - the header bar moves it, the rows take their clicks
	frame = CreateFrame("Frame", "M4LGQuestList", UIParent)
	frame:SetSize(W, 60)
	frame.ground = fadeGround(frame)
	frame:HookScript("OnHide", function() frame.ground:Hide() end)
	-- (the navi window comes and goes on its own: the stack again when it did, the ground follows)
	C_Timer.NewTicker(0.25, function()
		local nav = _G.M4LGGuideFrame
		-- (03.12.2026: after a /reload the navi window docked before the list was shown, stayed free - in the middle
		-- of the screen): a shown, undocked window docks once the list is there
		if nav and nav:IsShown() and not nav.docked and frame:IsShown() and ns.GuideDock then ns.GuideDock() end
		local docked = (nav and nav:IsShown() and nav.docked) and true or false
		if docked ~= lastDocked then stack()
		elseif docked and not InCombatLockdown() and frame.stackNavH ~= math.floor((nav:GetHeight() or 0) + 0.5) then stack() end
		placeGround()
	end)
	frame:SetFrameStrata("LOW")
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	stack()
	-- the header bar: the tracker's "All Objectives" bar with "Quests 18/40" and the red collapse-all button
	local top = CreateFrame("Frame", nil, frame)
	top:SetPoint("TOPLEFT"); top:SetPoint("TOPRIGHT")
	top:SetHeight(TOP_H)
	top:EnableMouse(true); top:RegisterForDrag("LeftButton")
	top:SetScript("OnDragStart", function() ns.StackDragStart() end)
	top:SetScript("OnDragStop", function() ns.StackDragStop() end)
	top.bg = top:CreateTexture(nil, "BACKGROUND")
	top.bg:SetPoint("LEFT"); top.bg:SetPoint("RIGHT")
	if false then   -- (03.12.2026: the stretched atlas bar looked odd - text and a thin gold line)
		top.bg:SetHeight(atlasHeight("ui-questtracker-primary-objective-header", TOP_H))
	else
		top.bg:SetColorTexture(1, 0.82, 0, 0.4); top.bg:ClearAllPoints()
		top.bg:SetPoint("BOTTOMLEFT", 0, 2); top.bg:SetPoint("BOTTOMRIGHT", 0, 2); top.bg:SetHeight(1)
	end
	frame.top = top
	frame.count = top:CreateFontString(nil, "ARTWORK", font("ObjectiveTrackerHeaderFont", "GameFontNormalMed1"))
	frame.count:SetPoint("LEFT", TEXT_X, 0)
	frame.count:SetTextColor(1, 0.82, 0)
	-- fold all: the tracker's red button (minus / plus)
	local fold = CreateFrame("Button", nil, top)
	fold:SetSize(18, 19)
	fold:SetPoint("RIGHT", -1, 0)
	fold:SetNormalTexture("Interface\\Buttons\\UI-MinusButton-Up")
	fold:SetPushedTexture("Interface\\Buttons\\UI-MinusButton-Down")
	local hl = fold:CreateTexture(nil, "HIGHLIGHT")
	if atlas(hl, "ui-questtrackerbutton-red-highlight", true) then hl:SetBlendMode("ADD"); hl:SetPoint("CENTER")
	else hl:SetTexture("Interface\\Buttons\\UI-PlusButton-Hilight"); hl:SetBlendMode("ADD"); hl:SetAllPoints() end
	local function sign()
		local key = frame.collapsed and "expand" or "collapse"
		local n, pt = fold:GetNormalTexture(), fold:GetPushedTexture()
		if n and atlas(n, "ui-questtrackerbutton-" .. key .. "-all", true) then
			if pt then atlas(pt, "ui-questtrackerbutton-" .. key .. "-all-pressed", true) end
		else
			fold:SetNormalTexture(frame.collapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
		end
	end
	frame.collapsed = db().collapsed and true or false
	sign()
	fold:SetScript("OnClick", function()
		frame.collapsed = not frame.collapsed
		db().collapsed = frame.collapsed
		if PlaySound and SOUNDKIT and SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON then PlaySound(SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON) end
		sign()
		refresh()
	end)
	-- the scroll area: the rows live in frame.content; mouse wheel scrolls, a thin gold bar right shows where
	local sf = CreateFrame("ScrollFrame", nil, frame)
	sf:SetPoint("TOPLEFT", 0, -MOD_TOP)
	sf:SetPoint("TOPRIGHT", 0, -MOD_TOP)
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
	-- rows and headers scrolled out of the view take no mouse (they lay invisibly over the navi window and the rest)
	local function mouseInView()
		if InCombatLockdown() then return end
		local top, bottom = sf:GetTop(), sf:GetBottom()
		if not (top and bottom) then return end
		local function set(f)
			if not f:IsShown() then return end
			local ft, fb = f:GetTop(), f:GetBottom()
			local inside = ft and fb and fb < top - 2 and ft > bottom + 2
			f:EnableMouse(inside and true or false)
			if f.item and f.item:IsShown() then f.item:EnableMouse(inside and true or false) end
		end
		for _, r in ipairs(rows) do set(r) end
		for _, h in ipairs(heads) do set(h) end
	end
	frame.wheel = function(delta)
		if InCombatLockdown() then return end   -- (scrolling moves the secure item buttons)
		local v = math.max(0, math.min(frame.maxScroll or 0, sf:GetVerticalScroll() - delta * 40))
		sf:SetVerticalScroll(v)
		frame.updateThumb()
	end
	sf:EnableMouseWheel(true)
	sf:SetScript("OnMouseWheel", function(_, delta) frame.wheel(delta) end)
	local upd = frame.updateThumb
	frame.updateThumb = function() upd(); mouseInView() end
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
-- the legacy trackers too (03.12.2026: "schalten wir den Legacy-Questtracker nicht ab?" - the old QuestWatchFrame
-- still showed the watched quests): parked the same way, back on their own parent when the list is off
local LEGACY, legacyParent = { "QuestWatchFrame", "WatchFrame" }, {}
local blizzard   -- (below; the hooks call it)
local function legacy()
	for _, name in ipairs(LEGACY) do
		local w = rawget(_G, name)
		if type(w) == "table" and w.GetParent then
			if enabled() then
				if w:GetParent() ~= parking then legacyParent[name] = legacyParent[name] or w:GetParent(); w:SetParent(parking) end
			elseif w:GetParent() == parking then
				w:SetParent(legacyParent[name] or UIParent)
				w:Show()
			end
		end
	end
end
-- like Questie (03.12.2026: "er blendet sich ab und an buggy immer noch ein"): Blizzard shows / re-parents the tracker
-- now and then (combat updates, edit mode) - alpha 0 at once (allowed in combat too), parked again right after (or
-- after the fight); watched through OnShow, Show and SetParent
local hooked = {}
local function watch(w)
	if hooked[w] then return end
	hooked[w] = true
	local function again()
		if not enabled() then return end
		w:SetAlpha(0)
		C_Timer.After(0, function() safe(blizzard) end)   -- (not inside Blizzard's own call)
	end
	w:HookScript("OnShow", again)
	hooksecurefunc(w, "Show", again)
	hooksecurefunc(w, "SetParent", function(_, p) if p ~= parking then again() end end)
end
function blizzard()
	local t = rawget(_G, "ObjectiveTrackerFrame")
	local on = enabled()
	-- the alpha first: it is never protected
	for _, w in ipairs({ t, rawget(_G, "QuestWatchFrame"), rawget(_G, "WatchFrame") }) do
		if type(w) == "table" and w.SetAlpha then
			if on then watch(w); w:SetAlpha(0) else w:SetAlpha(1) end
		end
	end
	if InCombatLockdown() then parking:RegisterEvent("PLAYER_REGEN_ENABLED"); return end
	legacy()
	if not t then return end
	if on then
		if t:GetParent() ~= parking then
			-- where the tracker stands (its top right, in UIParent's units): the list's first place
			if not blizzPos and t:GetRight() and t:GetTop() then
				local k = (t:GetEffectiveScale() or 1) / (UIParent:GetEffectiveScale() or 1)
				blizzPos = { t:GetRight() * k, t:GetTop() * k, "right" }
			end
			blizzParent = blizzParent or t:GetParent(); t:SetParent(parking)
			if frame and blizzPos and not getPoint() then stack() end
		end
	elseif t:GetParent() == parking then
		t:SetParent(blizzParent or UIParent)
		t:Show()
	end
end
parking:SetScript("OnEvent", function(self) self:UnregisterEvent("PLAYER_REGEN_ENABLED"); blizzard() end)

local ev = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_LOGIN", "QUEST_LOG_UPDATE", "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_TURNED_IN",
	"UNIT_QUEST_LOG_CHANGED", "PLAYER_LEVEL_UP", "PLAYER_REGEN_ENABLED", "BAG_UPDATE_DELAYED", "BAG_UPDATE_COOLDOWN",
	"GET_ITEM_INFO_RECEIVED", "QUEST_WATCH_LIST_CHANGED", "SUPER_TRACKING_CHANGED" }) do pcall(ev.RegisterEvent, ev, e) end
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

-- the quest window's title says whether this is the guide's quest (03.12.2026: "können wir oben im Questtitel optisch
-- darstellen, dass es die richtige Quest ist? ich muss immer rüber schauen"): a sign right of the title - a green
-- check when it is the current step's quest (accept in the details, turn-in at progress / reward), a waiting sign
-- when the plan takes / turns it in later, a red cross when the plan does not have it here
do
	local KIND = { QUEST_DETAIL = "accept", QUEST_PROGRESS = "turnin", QUEST_COMPLETE = "turnin" }
	local TEX = { now = "Interface/RaidFrame/ReadyCheck-Ready", later = "Interface/Icons/INV_Misc_PocketWatch_01",   -- a clock (03.12.2026: "statt dem Fragezeichen eine Uhr")
		no = "Interface/RaidFrame/ReadyCheck-NotReady" }
	local TIP = { now = "Guide: genau diese Quest", later = "Guide: kommt später im Plan", no = "Guide: nicht im Plan" }
	local orig = {}
	local badge
	local function statusOf(q, kind)
		local steps, idx
		if ns.GuideState then steps, idx = ns.GuideState() end
		if not (steps and idx) then return nil end
		-- the current step, or the next steps up to the next quest step of another kind of work (walks in between)
		for j = idx, math.min(#steps, idx + 3) do
			local s = steps[j]
			if s and s.q == q and s.k == kind then return "now" end
			if s and s.q and s.k ~= "travel" and j > idx then break end
		end
		for j = idx + 1, #steps do
			local s = steps[j]
			if s.q == q and s.k == kind then return "later", j end
		end
		return "no"
	end
	local function titleOf(ev)
		if ev == "QUEST_PROGRESS" then return rawget(_G, "QuestProgressTitleText") end
		return rawget(_G, "QuestInfoTitleHeader")
	end
	local function mark(ev)
		local title = titleOf(ev)
		if not title then return end
		if not orig[title] then orig[title] = { title:GetTextColor() } end
		local q = GetQuestID and GetQuestID()
		local st = q and q ~= 0 and statusOf(q, KIND[ev])
		if not badge then
			badge = CreateFrame("Frame", nil, UIParent)
			badge:SetSize(20, 20)
			badge.tex = badge:CreateTexture(nil, "OVERLAY")
			badge.tex:SetAllPoints()
			badge:SetScript("OnEnter", function(self)
				if not self.tip then return end
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:AddLine(self.tip, 1, 1, 1)
				GameTooltip:Show()
			end)
			badge:SetScript("OnLeave", function() GameTooltip:Hide() end)
		end
		local c = orig[title]   -- (03.12.2026: "das Grün ist super hässlich" - the title keeps its colour, only the sign says it)
		title:SetTextColor(c[1], c[2], c[3])
		if not st then badge:Hide(); return end
		badge:SetParent(title:GetParent())
		badge:SetFrameStrata("HIGH")
		badge:ClearAllPoints()
		-- right of the title's text (its first line)
		local w = math.min(title:GetStringWidth() or 0, title:GetWidth() or 0)
		badge:SetPoint("LEFT", title, "TOPLEFT", w + 4, -8)
		badge.tex:SetTexture(TEX[st])
		if st == "later" then badge.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92) else badge.tex:SetTexCoord(0, 1, 0, 1) end   -- (the icon without its frame)
		badge.tip = TIP[st]
		badge:Show()
	end
	local f = CreateFrame("Frame")
	for ev in pairs(KIND) do f:RegisterEvent(ev) end
	f:RegisterEvent("QUEST_FINISHED")
	f:SetScript("OnEvent", function(_, ev)
		if ev == "QUEST_FINISHED" then
			-- (the title fontstring is shared with the quest log's details: its own colour back)
			if badge then badge:Hide() end
			for t, c in pairs(orig) do t:SetTextColor(c[1], c[2], c[3]) end
			return
		end
		-- after Blizzard filled the window
		C_Timer.After(0, function() ns.Safe(mark, ev) end)
	end)
end
