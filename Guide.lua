-- m4-levelguide step client (read-only, no game actions): shows the plan from the data addon
-- m4-levelguide_Data (M4LevelGuideData.plan, written by the companion, format addon/CONTRACT.md section 2) one
-- step at a time, with an arrow to the next waypoint. Steps tick off by themselves (quest accepted / objectives
-- done / turned in, arrived, landed, hearthed, flight map opened); steps already done are skipped.
-- Works without the data addon (then it only says that there is no plan).
-- Window position and the current step live in M4LevelGuideDB.guide.

local ADDON, ns = ...

local ARRIVE_YD, WAYPOINT_YD, LEARN_YD, FAR_YD, LEVEL_OFF = 25, 15, 80, 1000, 2
local KIND = { accept = "Annehmen", objective = "Ziele erledigen", turnin = "Abgeben", travel = "Laufen",
	fly = "Fliegen", hearth = "Ruhestein", learn = "Flugpunkt lernen" }
local MOVE = { travel = true, fly = true, hearth = true }

local plan, steps, G
local wp = 1            -- index of the next path waypoint (1-based pair index) of the current step
local hold = false      -- stepped back by hand: the current step is not skipped automatically
local offSince          -- since when the plan does not fit (GetTime), nil when it fits
local doneQ = {}        -- quests turned in this session (IsQuestFlaggedCompleted can lag behind)
local win, refresh

-- quest state ---------------------------------------------------------------------------------------------
local function flagged(q)
	return doneQ[q] or (C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(q)) or false
end
local function inLog(q)
	if C_QuestLog.GetLogIndexForQuestID then
		local i = C_QuestLog.GetLogIndexForQuestID(q)
		return i ~= nil and i > 0
	end
	return C_QuestLog.IsOnQuest and C_QuestLog.IsOnQuest(q) or false
end
local function objectivesDone(q)
	if not inLog(q) then return false end
	if C_QuestLog.IsComplete(q) then return true end
	local objs = C_QuestLog.GetQuestObjectives(q)
	if not objs or #objs == 0 then return false end
	for _, o in ipairs(objs) do if not o.finished then return false end end
	return true
end

local function stateDone(s)
	if not s then return false end
	if s.k == "accept" then return s.q and (flagged(s.q) or inLog(s.q))
	elseif s.k == "objective" then return s.q and (flagged(s.q) or objectivesDone(s.q))
	elseif s.k == "turnin" then return s.q and flagged(s.q) end
	return false
end

-- a step that can be passed over: done by quest state, or a way (walk / flight / hearth) to a quest step that is
-- already done
local function skippable(i)
	local s = steps[i]
	if stateDone(s) then return true end
	if s and MOVE[s.k] then
		for j = i + 1, #steps do
			local n = steps[j]
			if not MOVE[n.k] then return n.k ~= "learn" and stateDone(n) end
		end
	end
	return false
end

-- geometry -------------------------------------------------------------------------------------------------
local sizes = {}
local function worldSize(m)
	local s = sizes[m]
	if s == nil then
		local w, h
		if C_Map.GetMapWorldSize then w, h = C_Map.GetMapWorldSize(m) end
		if (not w or w == 0) and C_Map.GetWorldPosFromMapPos and CreateVector2D then
			local _, a = C_Map.GetWorldPosFromMapPos(m, CreateVector2D(0, 0))
			local _, b = C_Map.GetWorldPosFromMapPos(m, CreateVector2D(1, 1))
			if a and b then w, h = math.abs(a.y - b.y), math.abs(a.x - b.x) end
		end
		s = (w and w > 0) and { w, h } or false
		sizes[m] = s
	end
	return s
end

-- the player's position on map m (nil when on another continent / unknown)
-- the player's position in m's coordinates; when the player stands on another map (a neighbouring zone, overlapping
-- map rects) it is converted through world coordinates, so a step just across a zone border still has a distance
local function playerOn(m)
	local p = C_Map.GetPlayerMapPosition(m, "player")
	local x, y
	if p then x, y = p:GetXY() end
	if x and not (x == 0 and y == 0) then return x, y end
	if not (C_Map.GetWorldPosFromMapPos and C_Map.GetMapPosFromWorldPos) then return end
	local cur = C_Map.GetBestMapForUnit("player")
	local cp = cur and C_Map.GetPlayerMapPosition(cur, "player")
	if not cp then return end
	local ok, cont, wp = pcall(C_Map.GetWorldPosFromMapPos, cur, cp)
	if not (ok and cont and wp) then return end
	local ok2, _, mp = pcall(C_Map.GetMapPosFromWorldPos, cont, wp, m)
	if not (ok2 and mp) then return end
	x, y = mp:GetXY()
	if x and x > -1 and x < 2 and y > -1 and y < 2 then return x, y end
end

-- yards and bearing (radians, counter-clockwise from north, like GetPlayerFacing) from (px,py) to (x,y) on m
local function vec(m, px, py, x, y)
	local s = worldSize(m)
	if not s then return end
	local dx, dy = (x - px) * s[1], (y - py) * s[2]
	return math.sqrt(dx * dx + dy * dy), math.atan2(-dx, -dy)
end

local function pathLen(s) return s.path and math.floor((#s.path - 1) / 2) or 0 end
local function pathPoint(s, i) return s.path[2 * i], s.path[2 * i + 1] end

-- the point the arrow aims at: the waypoint ahead on the step's path, else the step's own place
local function aim(s)
	if s.k == "hearth" or s.k == "fly" then return end
	local n = pathLen(s)
	if n > 0 and s.path[1] then
		if wp > n then
			if s.k == "objective" then wp = 1 else return s.m or s.path[1], s.x, s.y end
		end
		local x, y = pathPoint(s, wp)
		return s.path[1], x, y
	end
	return s.m, s.x, s.y
end

-- start at the waypoint nearest to the player (from where he is now, not from the path's start)
local function nearestWaypoint(s)
	wp = 1
	local n = pathLen(s)
	if n == 0 then return end
	local m = s.path[1]
	local px, py = playerOn(m)
	if not px then return end
	local best = math.huge
	for i = 1, n do
		local x, y = pathPoint(s, i)
		local d = vec(m, px, py, x, y)
		if d and d < best then best, wp = d, i end
	end
end

-- moving through the plan ------------------------------------------------------------------------------------
local function setIndex(i, byHand)
	G.idx = math.max(1, math.min(i, #steps + 1))
	hold = byHand == "back"
	offSince = nil
	if steps[G.idx] then nearestWaypoint(steps[G.idx]) end
	if refresh then refresh() end
end

local function advance()
	if not steps then return end
	local i = G.idx
	if hold then return end
	while i <= #steps and skippable(i) do i = i + 1 end
	if i ~= G.idx then setIndex(i) end
end

-- a step j was just done by an event: go past it when it is the current step or only ways lie between
local function completed(j)
	if not j or j < G.idx then return end
	for k = G.idx, j - 1 do if not MOVE[steps[k].k] then return end end
	setIndex(j + 1)
	advance()
end
local function findAhead(match, span)
	if not steps then return end
	for j = G.idx, math.min(#steps, G.idx + (span or 6)) do
		if match(steps[j]) then return j end
	end
end

local function onAccepted(q)
	completed(findAhead(function(s) return s.k == "accept" and s.q == q end))
	advance()
end
local function onTurnedIn(q)
	doneQ[q] = true
	completed(findAhead(function(s) return s.k == "turnin" and s.q == q end))
	advance()
end
local function onLog()
	local s = steps and steps[G.idx]
	if s and s.k == "objective" and s.q and objectivesDone(s.q) then setIndex(G.idx + 1) end
	advance()
	if refresh then refresh() end
end

local function sameName(a, b)
	if not a or not b then return false end
	a, b = a:lower(), b:lower()
	return a == b or a:find(b, 1, true) == 1 or b:find(a, 1, true) == 1
end
-- landed: past the run of flight steps (one flight in game can be several hops in the plan); the hop whose
-- destination matches the one clicked on the flight map ends the run
local function onLanded(_, to)
	local j = findAhead(function(s) return s.k == "fly" end, 3)
	if not j then return end
	local last = j
	while steps[last + 1] and steps[last + 1].k == "fly" do last = last + 1 end
	for k = j, last do
		if sameName(steps[k].to, to) then last = k; break end
	end
	setIndex(last + 1)
	advance()
end
local function onHearth()
	completed(findAhead(function(s) return s.k == "hearth" end, 3))
end
local function onTaxiMap()
	local s = steps and steps[G.idx]
	if not (s and s.k == "learn") then return end
	local px, py = s.m and playerOn(s.m)
	local d = px and vec(s.m, px, py, s.x, s.y)
	if not d or d < LEARN_YD then setIndex(G.idx + 1); advance() end
end

-- does the plan still fit? level 2+ off the plan's level here, or far away from the step
local function plannedLevel(i)
	for j = math.min(i, #steps), 1, -1 do if steps[j].lvl then return steps[j].lvl end end
	for j = i, #steps do if steps[j].lvl then return steps[j].lvl end end
end
local function fits()
	local s = steps[G.idx]
	if not s then return true end
	local pl = plannedLevel(G.idx)
	if pl and math.abs(UnitLevel("player") - pl) >= LEVEL_OFF then return false end
	if UnitOnTaxi("player") or s.k == "fly" or s.k == "hearth" then return true end
	local m = (s.path and s.path[1]) or s.m
	if not m then return true end
	local px, py = playerOn(m)
	if not px then return false end   -- another continent
	local best = (s.x and vec(m, px, py, s.x, s.y)) or math.huge
	for i = 1, pathLen(s) do
		local x, y = pathPoint(s, i)
		local d = vec(m, px, py, x, y)
		if d and d < best then best = d end
	end
	return best < FAR_YD
end

-- window ---------------------------------------------------------------------------------------------------
local function fmtTime(sec)
	sec = math.floor(sec + 0.5)
	local h, m = math.floor(sec / 3600), math.floor(sec % 3600 / 60)
	if h > 0 then return ("%d h %02d min"):format(h, m) end
	return ("%d min"):format(m)
end

local function stepLine(s)
	local t = KIND[s.k] or s.k
	if s.k == "fly" and s.to then return t .. ": " .. s.to end
	return t .. (s.n and (": " .. s.n) or "")
end

local function objectiveLines(s)
	local out = {}
	if not s.q then return out end
	if inLog(s.q) then
		for _, o in ipairs(C_QuestLog.GetQuestObjectives(s.q) or {}) do
			out[#out + 1] = (o.finished and "|cff34c759" or "|cffffffff") .. (o.text or "?") .. "|r"
		end
	elseif s.obj then
		for _, o in ipairs(s.obj) do out[#out + 1] = (o.n or "?") .. (o.need and (": 0/" .. o.need) or "") end
	end
	return out
end

local function build()
	win = CreateFrame("Frame", "M4LGGuideFrame", UIParent, "BackdropTemplate")
	win:SetSize(320, 230)
	win:SetFrameStrata("MEDIUM")
	win:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
		edgeSize = 14, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
	win:SetBackdropColor(0, 0, 0, 0.8)
	win:SetClampedToScreen(true)
	win:EnableMouse(true); win:SetMovable(true); win:RegisterForDrag("LeftButton")
	win:SetScript("OnDragStart", win.StartMoving)
	win:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local p, _, rp, x, y = self:GetPoint()
		G.point = { p, rp, x, y }
	end)
	local pt = G.point
	if pt then win:SetPoint(pt[1], UIParent, pt[2], pt[3], pt[4]) else win:SetPoint("RIGHT", UIParent, "RIGHT", -80, -200) end

	local function fs(font, x, y, w)
		local t = win:CreateFontString(nil, "OVERLAY", font)
		t:SetPoint("TOPLEFT", x, y); t:SetJustifyH("LEFT"); t:SetWidth(w or 240)
		return t
	end
	win.head = fs("GameFontNormalSmall", 12, -10)
	win.name = fs("GameFontHighlight", 12, -26)
	win.npc = fs("GameFontHighlightSmall", 12, -44)
	win.objs = fs("GameFontHighlightSmall", 12, -60)
	win.next = fs("GameFontDisableSmall", 12, -130, 296)
	win.rest = fs("GameFontNormalSmall", 12, -182, 296)
	win.hint = fs("GameFontRedSmall", 12, -198, 296)

	win.arrow = win:CreateTexture(nil, "OVERLAY")
	win.arrow:SetSize(42, 42)
	win.arrow:SetPoint("TOPRIGHT", -14, -14)
	win.arrow:SetTexture("Interface\\Minimap\\MinimapArrow")
	win.dist = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	win.dist:SetPoint("TOP", win.arrow, "BOTTOM", 0, -2)

	local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 2, 2); close:SetScale(0.8)
	close:SetScript("OnClick", function() G.shown = false; win:Hide() end)
	local function btn(label, x, fn)
		local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
		b:SetSize(26, 20); b:SetPoint("BOTTOMRIGHT", x, 8); b:SetText(label); b:SetScript("OnClick", fn)
	end
	btn(">", -10, function() if steps then setIndex(G.idx + 1, "skip") end end)
	btn("<", -38, function() if steps then setIndex(G.idx - 1, "back") end end)

	local acc, accText = 0, 0
	win:SetScript("OnUpdate", function(_, el)
		acc, accText = acc + el, accText + el
		if acc < 0.1 then return end
		acc = 0
		if accText >= 2 then
			accText = 0
			if steps and steps[G.idx] then
				if fits() then offSince = nil else offSince = offSince or GetTime() end
			end
			refresh()
		end
		local s = steps and steps[G.idx]
		if not s or UnitOnTaxi("player") then win.arrow:Hide(); win.dist:SetText(s and UnitOnTaxi("player") and "Flug ..." or ""); return end
		local m, x, y = aim(s)
		local px, py
		if m and x then px, py = playerOn(m) end
		if not px then win.arrow:Hide(); win.dist:SetText(""); return end
		local d, b = vec(m, px, py, x, y)
		-- waypoint reached: aim at the next one (skip ahead while the following ones are near too)
		local guard = pathLen(s)
		while d and d < WAYPOINT_YD and guard > 0 and wp <= pathLen(s) do
			guard = guard - 1
			wp = wp + 1
			m, x, y = aim(s)
			d, b = vec(m, px, py, x, y)
		end
		if s.k == "travel" and s.x then
			local dt = vec(s.m, px, py, s.x, s.y)
			if dt and dt < ARRIVE_YD then setIndex(G.idx + 1); advance(); return end
		end
		local facing = GetPlayerFacing and GetPlayerFacing()
		if d and facing then
			win.arrow:SetRotation(b - facing); win.arrow:Show()
		else
			win.arrow:Hide()
		end
		win.dist:SetText(d and ("%.0f yd"):format(d) or "")
	end)
end

-- "27.11. 17:52" from plan.createdAt ("YYYY-MM-DD HH:MM:SS", local time of the planner website)
local function planStamp()
	local y, mo, d, h, mi = tostring(plan and plan.createdAt or ""):match("^(%d+)-(%d+)-(%d+)[ T](%d+):(%d+)")
	return y and ("Plan vom %s.%s. %s:%s"):format(d, mo, h, mi) or "Plan ohne Datum"
end

refresh = function()
	if not win then return end
	if not steps then
		win.head:SetText("m4-levelguide")
		win.name:SetText("Kein Plan geladen")
		win.npc:SetText("Auf der Website planen, „An Companion senden“, dann /reload.")
		win.objs:SetText(""); win.next:SetText(""); win.rest:SetText(""); win.hint:SetText("")
		win.arrow:Hide(); win.dist:SetText("")
		return
	end
	local s = steps[G.idx]
	if not s then
		win.head:SetText(("Schritt %d/%d"):format(#steps, #steps))
		win.name:SetText("Plan fertig")
		win.npc:SetText((plan.targetLevel and ("Ziel: Stufe " .. plan.targetLevel .. " · ") or "") .. planStamp())
		win.objs:SetText(""); win.next:SetText(""); win.rest:SetText(""); win.hint:SetText("")
		win.arrow:Hide(); win.dist:SetText("")
		return
	end
	win.head:SetText(("Schritt %d/%d · %s  |cff8e8e93%s|r"):format(G.idx, #steps, KIND[s.k] or s.k, planStamp()))
	win.name:SetText(s.k == "fly" and ((s.from and (s.from .. " → ") or "→ ") .. (s.to or s.n or "?")) or (s.n or "?"))
	win.npc:SetText(s.npc and ("NPC: " .. s.npc) or "")
	win.objs:SetText(table.concat(objectiveLines(s), "\n"))
	local nx = {}
	for j = G.idx + 1, math.min(#steps, G.idx + 3) do nx[#nx + 1] = stepLine(steps[j]) end
	win.next:SetText(table.concat(nx, "\n"))
	local rest = 0
	for j = G.idx, #steps do rest = rest + (tonumber(steps[j].s) or 0) end
	local pl = plannedLevel(G.idx)
	win.rest:SetText(("Rest ca. %s bis Stufe %s%s"):format(fmtTime(rest), tostring(plan.targetLevel or "?"),
		pl and (" · Plan hier: Stufe " .. pl) or ""))
	if offSince and GetTime() - offSince > 20 then
		win.hint:SetText("Plan passt nicht mehr – auf der Website neu planen, dann /reload")
	elseif hold then
		win.hint:SetText("|cffaaaaaa(von Hand zurück – > geht weiter)|r")
	else
		win.hint:SetText("")
	end
end

local function show(on)
	G.shown = on
	if on then
		if not win then build() end
		win:Show(); refresh()
	elseif win then
		win:Hide()
	end
end

-- start --------------------------------------------------------------------------------------------------------
local function load()
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.guide = M4LevelGuideDB.guide or {}
	G = M4LevelGuideDB.guide
	local data = M4LevelGuideData
	plan = data and data.plan
	-- the data addon holds the plan of one character: another one logged in gets no guide
	local pc, me = plan and type(plan.char) == "string" and plan.char:match("([^-]+)$"), UnitName("player")
	if pc and me and pc ~= me then plan = nil end
	steps = plan and type(plan.steps) == "table" and #plan.steps > 0 and plan.steps or nil
	if steps then
		if G.planId ~= plan.id then G.planId, G.idx, G.shown = plan.id, 1, true end
		G.idx = math.max(1, math.min(tonumber(G.idx) or 1, #steps + 1))
		if G.shown == nil then G.shown = true end
		advance()
		if steps[G.idx] then nearestWaypoint(steps[G.idx]) end
	end
	if G.shown and steps then show(true) end
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("QUEST_ACCEPTED")
f:RegisterEvent("QUEST_TURNED_IN")
f:RegisterEvent("QUEST_LOG_UPDATE")
local loaded, logPending = false, false
local function logLater() logPending = false; onLog() end
f:SetScript("OnEvent", function(_, ev, a, b)
	if ev == "PLAYER_ENTERING_WORLD" then
		if not loaded then loaded = true; C_Timer.After(3, load) end
		return
	end
	if not steps then return end
	if ev == "QUEST_ACCEPTED" then
		local q = (b and b > 0) and b or a
		C_Timer.After(0.5, function() onAccepted(q) end)
	elseif ev == "QUEST_TURNED_IN" then
		onTurnedIn(a)
	elseif ev == "QUEST_LOG_UPDATE" and not logPending then
		logPending = true
		C_Timer.After(0.5, logLater)
	end
end)
if ns.On then
	ns.On("landed", function(from, to) if steps then onLanded(from, to) end end)
	ns.On("hearth", function() if steps then onHearth() end end)
	ns.On("taximap", function() if steps then onTaxiMap() end end)
end

-- /m4lg guide | skip | back (dispatcher in Names.lua)
M4LG_GuideCmd = function(cmd)
	if not G then load() end
	if cmd == "guide" then
		show(not G.shown)
		if not steps then print("|cff34c759m4lg|r: kein Plan geladen (Daten-Addon m4-levelguide_Data fehlt oder leer).") end
	elseif cmd == "skip" then
		if steps then setIndex(G.idx + 1, "skip") end
	elseif cmd == "back" then
		if steps then setIndex(G.idx - 1, "back") end
	end
end
