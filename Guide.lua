-- m4-levelguide step client (read-only, no game actions): shows the plan from the data addon
-- m4-levelguide_Data (M4LevelGuideData.plan, written by the companion, format addon/CONTRACT.md section 2) one
-- step at a time, with an arrow to the next waypoint. Steps tick off by themselves (quest accepted / objectives
-- done / turned in, arrived, landed, hearthed, flight map opened); steps already done are skipped.
-- Works without the data addon (then it only says that there is no plan).
-- Several guides (CONTRACT section 2: plan + plan.guides, the guides active on the website): one is shown, chosen
-- in the window ("Guide: ..." button) or with /m4lg guides; progress is kept per guide.
-- Window position, the chosen guide (sel) and the progress live in M4LevelGuideDB.guide (idx / delta / stepSpent
-- of the guide shown, prog[id] of the others).

local ADDON, ns = ...

local ARRIVE_YD, WAYPOINT_YD, LEARN_YD, FAR_YD, LEVEL_OFF = 40, 15, 80, 1000, 2
local SPAWN_YD, SPAWN_AGAIN = 10, 300          -- collecting: a place counts as visited within, for (s)
local JOIN_YD = 25   -- farther off the route than this, the arrow leads straight onto it
local KILL_SPOT_YD = 45   -- a kill while collecting marks the nearest place within this as visited (ranged kills)
local SHOW_ARROW = false   -- the direction arrow in the window (the minimap route replaces it)
local visitedPts, visitedFor = {}, nil
local KIND = { grind = "Mobs töten", accept = "Annehmen", objective = "Ziele erledigen", turnin = "Abgeben", travel = "Laufen",
	fly = "Fliegen", hearth = "Ruhestein", learn = "Flugpunkt lernen", abandon = "Quest abbrechen" }
local MOVE = { travel = true, fly = true, hearth = true }

local plan, steps, G
local guides = {}       -- the guides of this character from the data addon (plan, then plan.guides)
local wp = 1            -- index of the next path waypoint (1-based pair index) of the current step
local hold = false      -- stepped back by hand: the current step is not skipped automatically
local offSince          -- since when the plan does not fit (GetTime), nil when it fits
local doneQ = {}        -- quests turned in this session (IsQuestFlaggedCompleted can lag behind)
local win, refresh, goalText, selectGuide, toggleMenu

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

-- flight points the character knows, by name as the flight map shows them ("valormok, azshara"), filled whenever
-- a flight map opens (M4LevelGuideDB.guide.taxiNames, kept across sessions)
local function knowsTaxi(s)
	local names = G and G.taxiNames
	if not names then return false end
	local n = (s.to or (s.n or ""):match(":%s*(.+)$") or ""):lower()
	if n == "" then return false end
	if names[n] then return true end
	local short = n:match("^([^,]+)")
	for known in pairs(names) do
		if known:match("^([^,]+)") == short then return true end
	end
	return false
end

local function stateDone(s)
	if not s then return false end
	if s.k == "accept" then return s.q and (flagged(s.q) or inLog(s.q))
	elseif s.k == "objective" then return s.q and (flagged(s.q) or objectivesDone(s.q))
	elseif s.k == "turnin" then return s.q and flagged(s.q)
	elseif s.k == "learn" then return knowsTaxi(s)
	elseif s.k == "abandon" then return s.q and not inLog(s.q) end   -- the planner frees the quest log: done once it is gone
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

-- yards from path point i to the path's end, for every i (once per step)
local function pathRest(s, i)
	local suf = s._rest
	if not suf then
		suf = {}
		local n = pathLen(s)
		local m = s.path and s.path[1]
		local size = m and worldSize(m)
		suf[n] = 0
		for k = n - 1, 1, -1 do
			local x1, y1 = pathPoint(s, k)
			local x2, y2 = pathPoint(s, k + 1)
			local d = size and math.sqrt(((x2 - x1) * size[1]) ^ 2 + ((y2 - y1) * size[2]) ^ 2) or 0
			suf[k] = suf[k + 1] + d
		end
		s._rest = suf
	end
	return suf[i] or 0
end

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

-- a mob killed while collecting (Recorder.lua): the place nearest to the player within KILL_SPOT_YD counts as
-- visited at once - shot from range, the player never came within SPAWN_YD of it, only when looting
ns.onKill = function()
	local s = steps and G and steps[G.idx]
	if not (s and s.k == "objective" and s.t ~= "kill" and s.pts and s.pts[1]) then return end
	if visitedFor ~= G.idx then visitedFor, visitedPts = G.idx, {} end
	local pm = s.pts[1]
	local qx, qy = playerOn(pm)
	if not qx then return end
	local now, bd, bk = GetTime(), nil, nil
	for i = 2, #s.pts - 1, 2 do
		local k = i / 2
		local seen = visitedPts[k]
		if not seen or now - seen > SPAWN_AGAIN then
			local dd = vec(pm, qx, qy, s.pts[i], s.pts[i + 1])
			if dd and dd <= KILL_SPOT_YD and (not bd or dd < bd) then bd, bk = dd, k end
		end
	end
	if bk then visitedPts[bk] = now end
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

-- planned vs actual --------------------------------------------------------------------------------------------
-- G.stepSpent: seconds spent on the current step, counted only while in game and not AFK (survives /reload,
-- offline time does not count). G.delta: for the steps left so far, time spent minus time planned (s) - above
-- zero is behind the plan. Steps passed over in one go (already done, skipped by hand) do not count; going back
-- by hand resets the step's clock without counting it.
-- Every step left is logged with its planned and its real time, for the planner to learn from:
--   recorder event { e = "step", i, k, q, plan, spent, how }  (how: done / skip / back) - goes up with the
--     other events once the app and m4d know the kind (their allow-list drops unknown kinds until then)
--   M4LevelGuideDB.stepLog: the same rows kept locally (the recorder drops events the server acknowledged),
--     newest STEPLOG_KEEP, each with the plan id and the time
local STEPLOG_KEEP = 5000
local function logStep(s, spent, how)
	local row = { i = G.idx, k = s.k, q = s.q, plan = tonumber(s.s) or 0, spent = math.floor(spent + 0.5), how = how }
	if ns.Record then
		local ev = { e = "step" }
		for k, v in pairs(row) do ev[k] = v end
		ns.Record(ev)
	end
	M4LevelGuideDB.stepLog = M4LevelGuideDB.stepLog or {}
	local log = M4LevelGuideDB.stepLog
	row.pid, row.at, row.lvl, row.n = G.planId, date("%Y-%m-%d %H:%M:%S"), UnitLevel("player"), s.n
	log[#log + 1] = row
	if #log > STEPLOG_KEEP then table.remove(log, 1) end
end

local function closeStep(byHand)
	local s = steps and steps[G.idx]
	if s and G.stepSpent then
		if byHand ~= "back" and byHand ~= "skip" then
			G.delta = (G.delta or 0) + G.stepSpent - (tonumber(s.s) or 0)
		end
		-- a step only glanced at (back and forth by hand) is not worth a row
		if G.stepSpent >= 1 or byHand == nil then logStep(s, G.stepSpent, byHand or "done") end
	end
	G.stepSpent = 0
end

local clock = CreateFrame("Frame")
clock:SetScript("OnUpdate", function(_, el)
	if not (steps and G and steps[G.idx]) or UnitIsAFK("player") then return end
	G.stepSpent = (G.stepSpent or 0) + el
end)

-- moving through the plan ------------------------------------------------------------------------------------
-- a step done by itself (not ">" / "<" by hand) gets a sound, so it is noticed without looking at the window;
-- once per STEP_SOUND_GAP (several steps ticked off at once ring once), not in the first seconds after login
-- (steps already done are passed over then)
-- the ready-check bell: short, clear, not used by anything else while questing (the map ping was too soft)
local STEP_SOUND = (SOUNDKIT and SOUNDKIT.READY_CHECK) or 8960
local STEP_SOUND_GAP, quietUntil, lastSound = 1, GetTime() + 10, 0
local function stepSound()
	local t = GetTime()
	if t < quietUntil or t - lastSound < STEP_SOUND_GAP then return end
	lastSound = t
	PlaySound(STEP_SOUND, "Master")
end

local function setIndex(i, byHand)
	local to = math.max(1, math.min(i, #steps + 1))
	if G.idx ~= to then closeStep(byHand) end
	if byHand == nil and to > (G.idx or 1) then stepSound() end
	G.idx = to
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
-- progress of a quest's objectives (sum of what is fulfilled), to see when it moves
local progress = {}
local function progressOf(q)
	local sum = 0
	for _, o in ipairs(C_QuestLog.GetQuestObjectives(q) or {}) do sum = sum + (o.numFulfilled or (o.finished and 1 or 0)) end
	return sum
end

local function onLog()
	local s = steps and steps[G.idx]
	if s and s.k == "objective" and s.q and objectivesDone(s.q) then setIndex(G.idx + 1) end
	-- still walking to an objective area, but the quest already moved (first item looted, first mob killed): the
	-- player is in the area - the walk there is done, the objective step is current
	s = steps and steps[G.idx]
	if s and s.k == "travel" then
		local j = findAhead(function(t) return not MOVE[t.k] end, 4)
		local t = j and steps[j]
		if t and t.k == "objective" and t.q and inLog(t.q) then
			local p = progressOf(t.q)
			if progress[t.q] and p > progress[t.q] then setIndex(j) end
			progress[t.q] = p
		end
	end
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

-- talking to the NPC of the current "accept" step: a quest he does not offer (level too low, pre-quest
-- missing, already done elsewhere) cannot be accepted - the guide would wait forever. The NPC's list of
-- offered quests (gossip or quest greeting) decides; the run of accept steps at this NPC that are not
-- offered is passed over and recorded ("na" event: the planner learns it), the first offered one stops it.
local function offeredHere(ev)
	local ids, titles = {}, {}
	if ev == "GOSSIP_SHOW" and C_GossipInfo and C_GossipInfo.GetAvailableQuests then
		for _, q in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
			if q.questID then ids[q.questID] = true end
			if q.title then titles[q.title:lower()] = true end
		end
	elseif ev == "QUEST_GREETING" and GetNumAvailableQuests and GetAvailableTitle then
		for i = 1, GetNumAvailableQuests() do
			local t = GetAvailableTitle(i)
			if t then titles[t:lower()] = true end
		end
	else
		return nil
	end
	return ids, titles
end
local naHint, naStep   -- "NPC does not offer ..." for the step naStep (shown in the window, not skipped)
-- The plan names NPCs in English, the game in its own language ("Belgrom Rockmaul" / "Belgrom Felsmaul"): the
-- NPC talked to counts as the step's when the name matches or he stands at the step's place (NPC_YD).
local NPC_YD = 30
local function atStep(t)
	if not (t.m and t.x) then return false end
	local px, py = playerOn(t.m)
	local d = px and vec(t.m, px, py, t.x, t.y)
	return d ~= nil and d < NPC_YD
end
local function samePlace(a, b)
	return a.m and a.m == b.m and a.x and b.x and math.abs(a.x - b.x) < 0.003 and math.abs(a.y - b.y) < 0.003
end
local function onNpc(ev)
	local s = steps and steps[G.idx]
	if not (s and s.k == "accept" and (sameName(UnitName("npc"), s.npc) or atStep(s))) then return end
	local ids, titles = offeredHere(ev)
	if not ids then return end
	local j, passed = G.idx, {}
	while steps[j] and steps[j].k == "accept" and (sameName(steps[j].npc, s.npc) or samePlace(steps[j], s)) do
		local t = steps[j]
		if stateDone(t) or (t.q and ids[t.q]) or (t.n and titles[t.n:lower()]) then break end
		passed[#passed + 1] = t
		j = j + 1
	end
	if #passed == 0 then return end
	-- nothing is skipped: the player decides (">"); the guide says what is not offered and records it
	local names = {}
	for _, t in ipairs(passed) do
		if ns.Record then ns.Record({ e = "na", q = t.q, npc = s.npc }) end
		names[#names + 1] = '"' .. (t.n or tostring(t.q)) .. '"'
	end
	naHint = ("%s bietet %s nicht an – mit > weiter"):format(s.npc, table.concat(names, ", "))
	naStep = G.idx
	if refresh then refresh() end
end
-- A quest that is only turned in (28.11.2026: 4148 Bloodpetal Zapper at Larion): the NPC shows "items needed" with
-- the button greyed instead of offering it. Not skipped: the window says so, the planner learns it ("na" event
-- with npc "Abgabe-Quest: <NPC>", M4LevelGuideDB.turninOnly).
local function onProgress()
	local s = steps and steps[G.idx]
	if not (s and s.k == "accept" and s.n) then return end
	local title = GetTitleText and GetTitleText()
	if not title or title:lower() ~= s.n:lower() then return end
	if IsQuestCompletable and IsQuestCompletable() then return end   -- items there: it is turned in right now
	if ns.Record then ns.Record({ e = "na", q = s.q, npc = "Abgabe-Quest: " .. (s.npc or "?") }) end
	M4LevelGuideDB.turninOnly = M4LevelGuideDB.turninOnly or {}
	if s.q then M4LevelGuideDB.turninOnly[s.q] = true end
	naHint = ('"%s" wird nicht angenommen, nur abgegeben: erst die Gegenstände holen, dann bei %s abgeben – mit > weiter')
		:format(s.n, s.npc or "dem NPC")
	naStep = G.idx
	if refresh then refresh() end
end

-- the flight map opened (talking to a flight master learns his point): the learn step there is done - also when
-- it is a few steps ahead with only ways before it (the walk to the master not yet ticked off: the master was
-- reached a bit off the path's end)
local function onTaxiMap()
	if not steps then return end
	-- every flight point the map shows as reachable is known to the character
	G.taxiNames = G.taxiNames or {}
	local n = 0
	if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID then
		for _, node in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
			local unreachable = Enum and Enum.FlightPathState and node.state == Enum.FlightPathState.Unreachable
			if node.name and not unreachable then G.taxiNames[node.name:lower()] = true; n = n + 1 end
		end
	end
	local j = findAhead(function(s)
		if s.k ~= "learn" then return false end
		if knowsTaxi(s) then return true end
		local px, py = s.m and playerOn(s.m)
		local d = px and vec(s.m, px, py, s.x, s.y)
		return not d or d < LEARN_YD
	end, 6)
	-- for reading from the SavedVariables when it does not work: what the flight map showed and what matched
	local cur = steps[G.idx]
	G.lastTaxiMap = { at = date("%H:%M:%S"), nodes = n, step = G.idx, kind = cur and cur.k, name = cur and cur.n, matched = j }
	if j then completed(j) end
	advance()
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

-- XP per hour --------------------------------------------------------------------------------------------------
-- XP gained (kills, quests, all) over the last XP_WINDOW seconds of this login; the rate counts from the first
-- gain seen, so it is not diluted by the minutes before. ETA = XP to the next level / rate.
local XP_WINDOW = 1800
local xpGains, xpPrev, xpPrevMax, xpPrevLvl, xpSince = {}, nil, nil, nil, nil
local function onXPUpdate()
	local xp, mx, lvl = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
	if not mx or mx == 0 then return end
	if xpPrev then
		local d = (lvl > xpPrevLvl) and ((xpPrevMax - xpPrev) + xp) or (xp - xpPrev)
		if d > 0 then
			local now = GetTime()
			xpSince = xpSince or now
			xpGains[#xpGains + 1] = { now, d }
		end
	end
	xpPrev, xpPrevMax, xpPrevLvl = xp, mx, lvl
end
local function xpRate()
	local now = GetTime()
	while xpGains[1] and now - xpGains[1][1] > XP_WINDOW do table.remove(xpGains, 1) end
	if not xpSince then return end
	local span = math.min(XP_WINDOW, now - xpSince)
	if span < 120 then return end   -- too soon for a number
	local sum = 0
	for _, g in ipairs(xpGains) do sum = sum + g[2] end
	return sum / span * 3600
end
local function groupDigits(n)
	local s = tostring(math.floor(n + 0.5))
	return (s:reverse():gsub("(%d%d%d)", "%1."):reverse():gsub("^%.", ""))
end

-- window ---------------------------------------------------------------------------------------------------
local function fmtTime(sec)
	sec = math.floor(sec + 0.5)
	local h, m = math.floor(sec / 3600), math.floor(sec % 3600 / 60)
	if h > 0 then return ("%d h %02d min"):format(h, m) end
	return ("%d min"):format(m)
end

-- "XP/h 41.200 · Stufe 55 in 38 min" (the last half hour of this login)
local function xpLine()
	local lvl = UnitLevel("player")
	if lvl >= 60 then return "" end
	local rate = xpRate()
	if not rate then return "|cff8e8e93XP/h: sammle noch …|r" end
	if rate <= 0 then return "XP/h 0" end
	local left = (UnitXPMax("player") or 0) - (UnitXP("player") or 0)
	return ("XP/h %s · Stufe %d in %s"):format(groupDigits(rate), lvl + 1, fmtTime(left / rate * 3600))
end

-- "4:12" / "1:02:05"
local function clockTime(sec)
	sec = math.max(0, math.floor(sec + 0.5))
	local h, m, s = math.floor(sec / 3600), math.floor(sec % 3600 / 60), sec % 60
	if h > 0 then return ("%d:%02d:%02d"):format(h, m, s) end
	return ("%d:%02d"):format(m, s)
end

-- "Schritt 4:12 / geplant 10:12 · Plan: 3 min hinter" - green while within the plan, orange up to 1.5 times,
-- red beyond; the total in green when ahead, red when behind
local function timingLine(s)
	local spent, planned = G.stepSpent or 0, tonumber(s.s) or 0
	local col = "|cff34c759"
	if planned > 0 and spent > planned * 1.5 then col = "|cffff453a" elseif planned > 0 and spent > planned then col = "|cffff9f0a" end
	local stepText = planned > 0 and ("Schritt %s%s|r / geplant %s"):format(col, clockTime(spent), clockTime(planned))
		or ("Schritt %s"):format(clockTime(spent))
	local delta = (G.delta or 0) + math.max(0, spent - planned)
	local total
	if math.abs(delta) < 60 then
		total = "Plan: im Takt"
	elseif delta > 0 then
		total = ("Plan: |cffff453a%s hinter|r"):format(fmtTime(delta))
	else
		total = ("Plan: |cff34c759%s voraus|r"):format(fmtTime(-delta))
	end
	return stepText .. " · " .. total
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
	win:SetSize(320, 284)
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
	win.head = fs("GameFontNormalSmall", 12, -10, 250)
	win.head:SetWordWrap(false)   -- a long head wrapped into the step name below
	win.name = fs("GameFontHighlight", 12, -26)
	win.name:SetWordWrap(false)
	win.npc = fs("GameFontHighlightSmall", 12, -44)
	win.npc:SetWordWrap(false)
	win.objs = fs("GameFontHighlightSmall", 12, -60)
	win.next = fs("GameFontDisableSmall", 12, -130, 296)
	win.timing = fs("GameFontHighlightSmall", 12, -182, 296)
	win.rest = fs("GameFontNormalSmall", 12, -198, 296)
	win.xp = fs("GameFontHighlightSmall", 12, -214, 296)
	win.hint = fs("GameFontRedSmall", 12, -230, 296)

	win.arrow = win:CreateTexture(nil, "OVERLAY")
	win.arrow:SetSize(42, 42)
	win.arrow:SetPoint("TOPRIGHT", -14, -14)
	win.arrow:SetTexture("Interface\\Minimap\\MinimapArrow")
	-- the arrow is not shown (27.11.2026: the route on the minimap leads better); its logic still runs - waypoints,
	-- arrival and the distance to go below. SHOW_ARROW = true brings it back.
	if not SHOW_ARROW then win.arrow.Show = win.arrow.Hide end
	win.dist = win:CreateFontString(nil, "OVERLAY", SHOW_ARROW and "GameFontHighlightSmall" or "GameFontHighlight")
	win.dist:SetPoint("TOP", win.arrow, SHOW_ARROW and "BOTTOM" or "TOP", 0, SHOW_ARROW and -2 or -6)

	local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", 2, 2); close:SetScale(0.8)
	close:SetScript("OnClick", function() G.shown = false; win:Hide() end)
	local function btn(label, x, fn)
		local b = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
		b:SetSize(26, 20); b:SetPoint("BOTTOMRIGHT", x, 8); b:SetText(label); b:SetScript("OnClick", fn)
	end
	btn(">", -10, function() if steps then setIndex(G.idx + 1, "skip") end end)
	btn("<", -38, function() if steps then setIndex(G.idx - 1, "back") end end)
	-- the guide shown; a click lists the character's guides to pick another one
	local gb = CreateFrame("Button", nil, win, "UIPanelButtonTemplate")
	gb:SetSize(220, 20); gb:SetPoint("BOTTOMLEFT", 10, 8)
	gb:SetScript("OnClick", function() toggleMenu() end)
	local gt = gb:GetFontString()
	if gt then gt:SetPoint("LEFT", 8, 0); gt:SetPoint("RIGHT", -8, 0); gt:SetJustifyH("LEFT"); gt:SetWordWrap(false) end
	win.guideBtn = gb

	local acc, accText = 0, 0
	local function tick(_, el)
		acc, accText = acc + el, accText + el
		if acc < 0.1 then return end
		acc = 0
		if accText >= 2 then
			accText = 0
			if steps and steps[G.idx] then
				if fits() then offSince = nil else offSince = offSince or GetTime() end
				-- collecting for a quest that is only turned in (not in the log, so no progress to read): done when
				-- the items are in the bags (plan: ni = { itemID, count, ... })
				local s = steps[G.idx]
				if s.k == "objective" and s.ni and s.q and not inLog(s.q) and GetItemCount then
					local all = #s.ni > 0
					for i = 1, #s.ni - 1, 2 do
						if (GetItemCount(s.ni[i]) or 0) < (s.ni[i + 1] or 1) then all = false break end
					end
					if all then setIndex(G.idx + 1); advance(); return end
				end
			end
			refresh()
		end
		local s = steps and steps[G.idx]
		-- a hearth step is done once the player stands at its inn, however he got there (hearthstone, Astral
		-- Recall, a mage portal, on foot)
		if s and s.k == "hearth" and s.m and s.x then
			local hx, hy = playerOn(s.m)
			local dh = hx and vec(s.m, hx, hy, s.x, s.y)
			-- fallback: the player is in the inn's zone (the map he stands on is the inn's map or lies inside it,
			-- e.g. a building of the city) - only for the step being the current one, as here
			local inZone = false
			local mm, guard = C_Map.GetBestMapForUnit("player"), 0
			while mm and mm > 0 and guard < 6 do
				if mm == s.m then inZone = true break end
				local info = C_Map.GetMapInfo(mm)
				mm, guard = info and info.parentMapID, guard + 1
				if info and info.mapType and info.mapType <= 2 then break end   -- continent reached
			end
			if (dh and dh < 150) or inZone then setIndex(G.idx + 1); advance(); return end
		end
		if s and UnitOnTaxi("player") then
			-- in the air: time since take-off, and the time left when this route was flown before (else the plan's)
			win.arrow:Hide()
			local flown, known, to = nil, nil, nil
			if ns.Flight then flown, known, to = ns.Flight() end
			local total = known or (s.k == "fly" and tonumber(s.s)) or nil
			if flown then
				-- under the arrow: the time left when known (the line below has the time flown)
				win.dist:SetText(total and ("-" .. clockTime(math.max(0, total - flown))) or "")
				win.npc:SetText(total and ("Flug %s · noch ca. %s%s"):format(clockTime(flown), clockTime(math.max(0, total - flown)),
					known and "" or " (laut Plan)") or ("Flug %s%s"):format(clockTime(flown), to and (" nach " .. to) or ""))
			else
				win.dist:SetText("Flug ...")
			end
			return
		end
		if not s then win.arrow:Hide(); win.dist:SetText(""); return end
		-- collecting (the website sends t and the places pts): the arrow leads to the nearest place not visited in
		-- the last SPAWN_AGAIN seconds (a place passed within SPAWN_YD counts as visited - looted or empty)
		if s.k == "objective" and s.t ~= "kill" and s.pts and s.pts[1] then
			if visitedFor ~= G.idx then visitedFor, visitedPts = G.idx, {} end
			local pm = s.pts[1]
			local qx, qy = playerOn(pm)
			if qx then
				local best, bd, bk
				local now = GetTime()
				for i = 2, #s.pts - 1, 2 do
					local k = i / 2
					local seen = visitedPts[k]
					if not seen or now - seen > SPAWN_AGAIN then
						local dd = vec(pm, qx, qy, s.pts[i], s.pts[i + 1])
						if dd and (not bd or dd < bd) then best, bd, bk = i, dd, k end
					end
				end
				-- for the minimap (MapRoute.lua): the place to go next and the ones visited lately
				ns.spots = { idx = G.idx, target = bk, visited = visitedPts, again = SPAWN_AGAIN }
				if best then
					if bd < SPAWN_YD then visitedPts[bk] = now end
					local _, bb = vec(pm, qx, qy, s.pts[best], s.pts[best + 1])
					local facing = GetPlayerFacing and GetPlayerFacing()
					if facing and bb then win.arrow:SetRotation(bb - facing); win.arrow:Show() else win.arrow:Hide() end
					win.dist:SetText(("%.0f yd"):format(bd))
					return
				end
			end
		end
		local m, x, y = aim(s)
		local px, py
		if m and x then px, py = playerOn(m) end
		if not px then win.arrow:Hide(); win.dist:SetText(""); return end
		-- a later waypoint already reached (a corner cut, a point passed wider than WAYPOINT_YD): the ones before it
		-- count as done - the farthest one ahead within WAYPOINT_YD wins, the arrow never points back
		local n = pathLen(s)
		-- walking beside the route (parallel, more than WAYPOINT_YD off it) never reaches its points: the arrow kept
		-- pointing back at a point passed long ago. The route's segment nearest to the player (from the current one
		-- on, a window ahead) decides: its end point is aimed at - only ever forward. Farther than JOIN_YD off the
		-- route the arrow leads the shortest way onto it (the nearest point of that segment) instead.
		local joinX, joinY, joinRest
		if n > 1 and s.path[1] == m and s.k ~= "objective" then
			local size = worldSize(m)
			if size then
				local qx, qy = px * size[1], py * size[2]
				local best, bestK, bestT, bestL = math.huge, nil, 0, 0
				for k = math.max(1, wp - 1), math.min(n - 1, wp + 60) do
					local ax, ay = pathPoint(s, k)
					local bx, by = pathPoint(s, k + 1)
					ax, ay, bx, by = ax * size[1], ay * size[2], bx * size[1], by * size[2]
					local dx, dy = bx - ax, by - ay
					local l2 = dx * dx + dy * dy
					local t = l2 > 0 and math.max(0, math.min(1, ((qx - ax) * dx + (qy - ay) * dy) / l2)) or 0
					local ex, ey = ax + t * dx - qx, ay + t * dy - qy
					local dd = ex * ex + ey * ey
					if dd < best then best, bestK, bestT, bestL = dd, k, t, math.sqrt(l2) end
				end
				if bestK and bestK + 1 > wp then
					wp = bestK + 1
					m, x, y = aim(s)
				end
				if bestK and best > JOIN_YD * JOIN_YD then
					local ax, ay = pathPoint(s, bestK)
					local bx, by = pathPoint(s, bestK + 1)
					joinX, joinY = ax + bestT * (bx - ax), ay + bestT * (by - ay)
					joinRest = (1 - bestT) * bestL + pathRest(s, bestK + 1)
				end
			end
		end
		if n > 0 and s.path[1] == m then
			for j = n, wp + 1, -1 do
				local jx, jy = pathPoint(s, j)
				local dj = vec(m, px, py, jx, jy)
				if dj and dj < WAYPOINT_YD then
					wp = j
					m, x, y = aim(s)
					break
				end
			end
		end
		local d, b = vec(m, px, py, x, y)
		-- waypoint reached: aim at the next one (skip ahead while the following ones are near too)
		local guard = pathLen(s)
		while d and d < WAYPOINT_YD and guard > 0 and wp <= pathLen(s) do
			guard = guard - 1
			wp = wp + 1
			m, x, y = aim(s)
			d, b = vec(m, px, py, x, y)
		end
		if joinX then d, b = vec(m, px, py, joinX, joinY) end   -- off the route: straight onto it first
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
		-- the distance shown is the way still to go to the step's goal (to the waypoint ahead, then along the
		-- path), not to the next waypoint the arrow aims at
		local togo = d
		if joinX and d then togo = d + joinRest
		elseif d and pathLen(s) > 0 and wp <= pathLen(s) and s.k ~= "objective" then togo = d + pathRest(s, wp) end
		win.dist:SetText(togo and ("%.0f yd"):format(togo) or "")
	end
	win:SetScript("OnUpdate", function(self, el) ns.Time("guide:update", tick, self, el) end)
end

-- "27.11. 17:52" from plan.createdAt ("YYYY-MM-DD HH:MM:SS", local time of the planner website)
local function planStamp()
	local y, mo, d, h, mi = tostring(plan and plan.createdAt or ""):match("^(%d+)-(%d+)-(%d+)[ T](%d+):(%d+)")
	return y and ("%s.%s. %s:%s"):format(d, mo, h, mi) or "ohne Datum"
end

-- "Ziel: Stufe 60 · " / "Ziel: Vorquests Zul'Farrak · "
goalText = function()
	if plan.targetLevel then return "Ziel: Stufe " .. plan.targetLevel .. " · " end
	if plan.dungeon then return "Ziel: Vorquests " .. plan.dungeon .. " · " end
	return ""
end

refresh = function()
	if not win then return end
	if win.guideBtn then
		win.guideBtn:SetText(plan and ("Guide: " .. tostring(plan.name or (plan.targetLevel and ("Stufe " .. plan.targetLevel)) or "Plan")) or "Guide: –")
		win.guideBtn:SetShown(#guides > 0)
	end
	if not steps then
		win.head:SetText("m4-levelguide")
		win.name:SetText("Kein Plan geladen")
		win.npc:SetText('Auf der Website planen, Guide "Im Spiel aktivieren", dann /reload.')
		win.objs:SetText(""); win.next:SetText(""); win.rest:SetText(""); win.hint:SetText(""); win.timing:SetText("")
		win.xp:SetText(xpLine())
		win.arrow:Hide(); win.dist:SetText("")
		return
	end
	local s = steps[G.idx]
	if not s then
		win.head:SetText(("Schritt %d/%d"):format(#steps, #steps))
		win.name:SetText(plan.kind == "dungeon" and ("Guide fertig – " .. tostring(plan.dungeon or "Dungeon") .. " kann kommen") or "Plan fertig")
		win.npc:SetText(goalText() .. "Plan vom " .. planStamp())
		win.objs:SetText(""); win.next:SetText(""); win.rest:SetText(""); win.hint:SetText("")
		win.xp:SetText(xpLine())
		local d = G.delta or 0
		win.timing:SetText(math.abs(d) < 60 and "Plan: im Takt geschafft"
			or (d > 0 and ("Plan: %s länger gebraucht"):format(fmtTime(d)) or ("Plan: %s schneller"):format(fmtTime(-d))))
		win.arrow:Hide(); win.dist:SetText("")
		return
	end
	win.head:SetText(("Schritt %d/%d · %s  |cff8e8e93%s|r"):format(G.idx, #steps, KIND[s.k] or s.k, planStamp()))
	-- no arrow character: the game font has none (it showed as a box)
	win.name:SetText(s.k == "fly" and ((s.from and (s.from .. " > ") or "nach ") .. (s.to or s.n or "?")) or (s.n or "?"))
	-- the quest's own time (Recorder.lua: online while open, accept -> objectives done) where no NPC is shown
	local qline = ""
	if s.q and ns.QuestTime then
		local sec, done, sinceAccept = ns.QuestTime(s.q)
		if sec then
			qline = done and ("Quest erledigt in %s"):format(fmtTime(sec))
				or ("Quest offen seit %s%s"):format(fmtTime(sec), sinceAccept and "" or " (Annahme vor der Messung)")
		end
	end
	if s.npc then
		win.npc:SetText("NPC: " .. s.npc .. (qline ~= "" and ("  |cff8e8e93" .. qline .. "|r") or ""))
	else
		win.npc:SetText(qline)
	end
	win.objs:SetText(table.concat(objectiveLines(s), "\n"))
	local nx = {}
	for j = G.idx + 1, math.min(#steps, G.idx + 3) do nx[#nx + 1] = stepLine(steps[j]) end
	win.next:SetText(table.concat(nx, "\n"))
	win.timing:SetText(timingLine(s))
	local rest = 0
	for j = G.idx, #steps do rest = rest + (tonumber(steps[j].s) or 0) end
	local pl = plannedLevel(G.idx)
	if plan.targetLevel then
		win.rest:SetText(("Rest ca. %s bis Stufe %s%s"):format(fmtTime(rest), tostring(plan.targetLevel),
			pl and (" · Plan hier: Stufe " .. pl) or ""))
	else
		win.rest:SetText(("Rest ca. %s · %s"):format(fmtTime(rest), plan.dungeon and ("Ziel: Eingang " .. plan.dungeon) or (plan.name or "Ziel")))
	end
	win.xp:SetText(xpLine())
	if naHint and naStep == G.idx then
		win.hint:SetText(naHint)
	elseif offSince and GetTime() - offSince > 20 then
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

-- guides -------------------------------------------------------------------------------------------------------
-- "Stufe bis 60" / "Dungeon-Vorquests"
local function kindText(g)
	if g.kind == "dungeon" then return "Dungeon-Vorquests" end
	if g.kind == "goal" then return "Quest-Ziel" end
	return "Stufe bis " .. tostring(g.targetLevel or 60)
end

-- progress of a guide: the one shown lives in G.idx / G.delta / G.stepSpent, the others in G.prog[id]
local function guideStep(g)
	if G.planId == g.id then return G.idx or 1 end
	local p = G.prog and G.prog[g.id]
	return p and p.idx or 1
end

-- the guides of this character in the data addon: plan, then plan.guides (each a plan of its own)
local function collect(data)
	local out = {}
	local p = data and data.plan
	if type(p) ~= "table" then return out end
	local me = UnitName("player")
	local function add(g)
		if type(g) ~= "table" or type(g.steps) ~= "table" or #g.steps == 0 or not g.id then return end
		-- the data addon holds the plans of one character: another one logged in gets no guide
		local pc = type(g.char) == "string" and g.char:match("([^-]+)$")
		if pc and me and pc ~= me then return end
		out[#out + 1] = g
	end
	add(p)
	if type(p.guides) == "table" then for _, g in ipairs(p.guides) do add(g) end end
	return out
end

local PROG_KEEP = 30
-- show guide g: the progress of the one shown so far is put away, g's own comes back (a guide never shown starts
-- at step 1; steps already done are passed over by advance())
selectGuide = function(g, byHand)
	if not g then return end
	G.prog = G.prog or {}
	if G.planId and G.planId ~= g.id then
		G.prog[G.planId] = { idx = G.idx, delta = G.delta, spent = G.stepSpent, at = time() }
	end
	if G.planId ~= g.id then
		local p = G.prog[g.id]
		G.planId, G.idx, G.delta, G.stepSpent = g.id, p and p.idx or 1, p and p.delta or 0, p and p.spent or 0
		G.prog[g.id] = nil
		if not p then G.shown = true end
	end
	-- the progress of at most PROG_KEEP other guides is kept (oldest first out)
	local n, oldest = 0, nil
	for id, p in pairs(G.prog) do
		n = n + 1
		if not oldest or (p.at or 0) < (G.prog[oldest].at or 0) then oldest = id end
	end
	if n > PROG_KEEP and oldest then G.prog[oldest] = nil end
	if byHand then G.sel = g.id end
	plan, steps = g, g.steps
	G.idx = math.max(1, math.min(tonumber(G.idx) or 1, #steps + 1))
	hold, offSince, naHint, naStep, visitedFor = false, nil, nil, nil, nil
	advance()
	if steps[G.idx] then nearestWaypoint(steps[G.idx]) end
	if ns.Fire then ns.Fire("guide", g.id) end
	if refresh then refresh() end
end

-- the list of guides above the window's guide button
local menu
toggleMenu = function()
	if menu and menu:IsShown() then menu:Hide(); return end
	if not win or #guides == 0 then return end
	if not menu then
		menu = CreateFrame("Frame", nil, win, "BackdropTemplate")
		menu:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
			edgeSize = 14, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
		menu:SetBackdropColor(0, 0, 0, 0.95)
		menu:SetFrameStrata("DIALOG")
		menu:EnableMouse(true)
		menu.rows = {}
	end
	menu:ClearAllPoints()
	menu:SetPoint("BOTTOMLEFT", win.guideBtn, "TOPLEFT", -4, 2)
	for i, g in ipairs(guides) do
		local r = menu.rows[i]
		if not r then
			r = CreateFrame("Button", nil, menu)
			r:SetSize(292, 30)
			r:SetPoint("TOPLEFT", 8, -8 - (i - 1) * 32)
			r:SetHighlightTexture("Interface/QuestFrame/UI-QuestTitleHighlight", "ADD")
			r.t = r:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
			r.t:SetPoint("TOPLEFT", 4, -2); r.t:SetWidth(284); r.t:SetJustifyH("LEFT"); r.t:SetWordWrap(false)
			r.s = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
			r.s:SetPoint("TOPLEFT", 4, -17); r.s:SetWidth(284); r.s:SetJustifyH("LEFT"); r.s:SetWordWrap(false)
			menu.rows[i] = r
		end
		local cur = plan and plan.id == g.id
		r.t:SetText((cur and "|cff34c759" or "") .. tostring(g.name or g.id) .. (cur and "|r" or ""))
		r.s:SetText(("%s · Schritt %d/%d"):format(kindText(g), math.min(guideStep(g), #g.steps), #g.steps))
		r:SetScript("OnClick", function() menu:Hide(); selectGuide(g, true) end)
		r:Show()
	end
	for i = #guides + 1, #menu.rows do menu.rows[i]:Hide() end
	menu:SetSize(308, 16 + #guides * 32)
	menu:Show()
end

-- start --------------------------------------------------------------------------------------------------------
local function load()
	quietUntil = GetTime() + 5   -- steps already done are passed over now: no sound for them
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.guide = M4LevelGuideDB.guide or {}
	G = M4LevelGuideDB.guide
	guides = collect(M4LevelGuideData)
	plan, steps = nil, nil
	-- the guide picked last (G.sel), else the one shown before (G.planId), else the first
	local pick
	for _, g in ipairs(guides) do if g.id == G.sel then pick = g end end
	if not pick then for _, g in ipairs(guides) do if g.id == G.planId then pick = g end end end
	pick = pick or guides[1]
	if pick then
		if G.shown == nil then G.shown = true end
		selectGuide(pick)
	end
	if G.shown and steps then show(true) end
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("QUEST_ACCEPTED")
f:RegisterEvent("QUEST_TURNED_IN")
f:RegisterEvent("QUEST_LOG_UPDATE")
f:RegisterEvent("GOSSIP_SHOW")
f:RegisterEvent("QUEST_GREETING")
f:RegisterEvent("QUEST_PROGRESS")
f:RegisterEvent("PLAYER_XP_UPDATE")
local loaded, logPending = false, false
local function logLater() logPending = false; ns.Time("guide:questlog", onLog) end
local function onEvent(_, ev, a, b)
	if ev == "PLAYER_ENTERING_WORLD" then
		onXPUpdate()   -- the starting point
		if not loaded then loaded = true; C_Timer.After(3, load) end
		return
	end
	if ev == "PLAYER_XP_UPDATE" then onXPUpdate(); return end
	if not steps then return end
	if ev == "QUEST_ACCEPTED" then
		local q = (b and b > 0) and b or a
		C_Timer.After(0.5, function() onAccepted(q) end)
	elseif ev == "QUEST_TURNED_IN" then
		onTurnedIn(a)
	elseif ev == "QUEST_LOG_UPDATE" and not logPending then
		logPending = true
		C_Timer.After(0.5, logLater)
	elseif ev == "GOSSIP_SHOW" or ev == "QUEST_GREETING" then
		onNpc(ev)
	elseif ev == "QUEST_PROGRESS" then
		onProgress()
	end
end
f:SetScript("OnEvent", function(...) ns.Time("guide:event", onEvent, ...) end)
if ns.On then
	ns.On("landed", function(from, to) if steps then onLanded(from, to) end end)
	ns.On("hearth", function() if steps then onHearth() end end)
	ns.On("taximap", function() if steps then onTaxiMap() end end)
end

-- for the map route (MapRoute.lua): the plan's steps and the current step
ns.GuideState = function() return steps, G and G.idx, plan and plan.id end
-- the guide shown (MapRoute.lua: its mobs and drop chances for the nameplates)
ns.CurrentPlan = function() return plan end

-- /m4lg guide | skip | back | guides [n] (dispatcher in Names.lua)
M4LG_GuideCmd = function(cmd, arg)
	if not G then load() end
	if cmd == "guides" then
		if #guides == 0 then
			print("|cff34c759m4lg|r: keine Guides geladen – auf der Website einen Guide aktivieren, dann /reload.")
			return
		end
		local n = tonumber(arg)
		if n and guides[n] then
			selectGuide(guides[n], true)
			show(true)
			print(("|cff34c759m4lg|r: Guide %d: %s"):format(n, tostring(guides[n].name or guides[n].id)))
			return
		end
		print("|cff34c759m4lg|r: Guides (wählen mit /m4lg guides <Nummer> oder im Schritt-Fenster):")
		for i, g in ipairs(guides) do
			print(("  %s%d. %s|r – %s, Schritt %d/%d"):format(plan and plan.id == g.id and "|cff34c759" or "|cffffffff", i,
				tostring(g.name or g.id), kindText(g), math.min(guideStep(g), #g.steps), #g.steps))
		end
		show(true)
		toggleMenu()
		return
	end
	if cmd == "guide" then
		show(not G.shown)
		if not steps then print("|cff34c759m4lg|r: kein Plan geladen (Daten-Addon m4-levelguide_Data fehlt oder leer).") end
	elseif cmd == "skip" then
		if steps then setIndex(G.idx + 1, "skip") end
	elseif cmd == "back" then
		if steps then setIndex(G.idx - 1, "back") end
	end
end
