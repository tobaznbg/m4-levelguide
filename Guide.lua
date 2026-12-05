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
local USED_YD = 40   -- an objective finished within this of a collecting place: that place is used up for the step
local SHOW_ARROW = false   -- the direction arrow in the window (the minimap route replaces it)
local visitedPts, visitedFor = {}, nil
local spotDoneN   -- collecting: objectives of the step's quest finished when last looked (nil: not looked yet)
local KIND = { grind = "Mobs töten", accept = "Annehmen", objective = "Ziele erledigen", turnin = "Abgeben", travel = "Laufen",
	fly = "Fliegen", hearth = "Ruhestein", learn = "Flugpunkt lernen", abandon = "Quest abbrechen" }
local MOVE = { travel = true, fly = true, hearth = true }

local plan, steps, G
-- what belongs to the character logged in (G.chars[charKey]): quests seen in its log / dropped, the guide picked by
-- hand - G itself is shared by the account's characters (30.11.2026: each character has its own plan)
local CS
local guides = {}       -- the guides of this character from the data addon (plan, then plan.guides)
local wp = 1            -- index of the next path waypoint (1-based pair index) of the current step
local hold = false      -- stepped back by hand: the current step is not skipped automatically
local offSince          -- since when the plan does not fit (GetTime), nil when it fits
local dRun              -- the dungeon run going on (dungeonCheck), nil outside instances
local doneQ = {}        -- quests turned in this session (IsQuestFlaggedCompleted can lag behind)
local win, refresh, relayout, goalText, selectGuide, toggleMenu, wayBack, levelHint, rateMenu, stepIcon, travelText, showPortrait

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
-- a collecting step (plan: ni = { itemID, count, ... }) is done once those items are in the bags: they are what the
-- step gathers, not the quest's own objectives (source items turned into the objective elsewhere, e.g. slime samples
-- tested in Undercity, or the items of a quest that is only turned in)
-- (C_Item.GetItemCount: the old global GetItemCount is gone in this client, 30.11.2026 - without it no collecting
-- step was ever done)
local function itemsInBags(ni)
	local count = (C_Item and C_Item.GetItemCount) or rawget(_G, "GetItemCount")
	if not ni or #ni < 2 or not count then return false end
	for i = 1, #ni - 1, 2 do
		if (count(ni[i]) or 0) < (ni[i + 1] or 1) then return false end
	end
	return true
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
	-- a quest the player rated not soloable (rateMenu): its steps are passed over
	if s.q and G and G.rated and (G.rated[s.q] == "gruppe" or G.rated[s.q] == "bug")
		and (s.k == "accept" or s.k == "objective" or s.k == "turnin") then return true end
	-- a quest the player dropped (abandoned, or its items destroyed) after having it in the log: its objective and
	-- turn-in steps can no longer be done - passed over until it is accepted again (watchDropped)
	if s.q and CS and CS.dropped and CS.dropped[s.q] and (s.k == "objective" or s.k == "turnin") then return true end
	if s.k == "accept" then return s.q and (flagged(s.q) or inLog(s.q))
	elseif s.k == "objective" then return s.q and (flagged(s.q) or objectivesDone(s.q) or (s.ni ~= nil and itemsInBags(s.ni)))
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

-- a walk in a cave of a quest (Immersion, Settings.lua "caveNoRoute", default on): finding the way in a quest's
-- cave is part of it, so no line, arrow or distance there. "in": the walk leads to a quest place in this cave;
-- "out": the player comes from one (the last quest step was here) - the window says "Höhle verlassen".
-- nil: not in a cave, the setting off, or only passing through a cave - guided as anywhere else.
local CAVE_QUEST_YD = 300   -- a quest place this near the player counts as in the same cave
local function caveMode()
	if not (steps and G and ns.InCave and ns.InCave()) then return end
	if ns.Setting and not ns.Setting("caveNoRoute") then return end
	local s = steps[G.idx]
	if not s or s.k ~= "travel" then return end
	local function near(t)
		if not (t and t.m and t.x) then return false end
		local px, py = playerOn(t.m)
		local d = px and vec(t.m, px, py, t.x, t.y)
		return d ~= nil and d <= CAVE_QUEST_YD
	end
	for j = G.idx + 1, math.min(#steps, G.idx + 4) do
		local t = steps[j]
		if not MOVE[t.k] then
			if near(t) then return "in" end
			break
		end
	end
	for j = G.idx - 1, math.max(1, G.idx - 6), -1 do
		local t = steps[j]
		if not MOVE[t.k] then
			if near(t) then return "out" end
			break
		end
	end
end
ns.CaveMode = caveMode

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
		local ev = { e = "step", l = UnitLevel("player") }   -- l: the planner compares with its model at this level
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

-- AFK, safe: in fights and instances the client hands out a secret value - testing it errors and taints the
-- execution (28.11.2026: an error every frame from the step clock, Blizzard's nameplates broke in a dungeon);
-- a secret value counts as not AFK
local function isAFK()
	local v = UnitIsAFK("player")
	if issecretvalue and issecretvalue(v) then return false end
	return v and true or false
end

local clock = CreateFrame("Frame")
clock:SetScript("OnUpdate", function(_, el)
	if not (steps and G and steps[G.idx]) or isAFK() then return end
	G.stepSpent = (G.stepSpent or 0) + el
end)

-- moving through the plan ------------------------------------------------------------------------------------
-- a step done by itself (not ">" / "<" by hand) gets a sound, so it is noticed without looking at the window;
-- once per STEP_SOUND_GAP (several steps ticked off at once ring once), not in the first seconds after login
-- (steps already done are passed over then)
-- Two sounds (29.11.2026): the important moments - arrived in the quest area (a walk ends at an objective) and a
-- quest's objectives done - get the ready-check bell (short, clear, not used by anything else while questing); every
-- other step (a walk leg, accept, turn-in, a flight) only the alarm clock beep. Several steps at once: the important one.
local SOUND_CLEAR = (SOUNDKIT and SOUNDKIT.READY_CHECK) or 8960
-- (04.12.2026: "der Map-Ping-Sound ist doof", the click "VIEL zu dezent", the invite "zu bekannt" - the alarm clock)
local SOUND_SOFT = (SOUNDKIT and SOUNDKIT.ALARM_CLOCK_WARNING_2) or 12867
local STEP_SOUND_GAP, quietUntil, lastSound, lastClear = 1, GetTime() + 10, 0, 0
local function stepSound(from, to)
	local t = GetTime()
	if t < quietUntil then return end
	local clear = false
	for j = from, to - 1 do
		if steps[j] and steps[j].k == "objective" then clear = true end   -- objectives done
	end
	local prev, now = steps[to - 1], steps[to]
	if now and now.k == "objective" and prev and MOVE[prev.k] then clear = true end   -- arrived in the quest area
	if clear then
		if t - lastClear < STEP_SOUND_GAP then return end
		lastClear, lastSound = t, t
		PlaySound(SOUND_CLEAR, "Master")
	else
		if t - lastSound < STEP_SOUND_GAP then return end
		lastSound = t
		PlaySound(SOUND_SOFT, "Master")
	end
end

local function setIndex(i, byHand)
	local to = math.max(1, math.min(i, #steps + 1))
	if G.idx ~= to then closeStep(byHand) end
	if byHand == nil and to > (G.idx or 1) then stepSound(G.idx or 1, to) end
	G.idx = to
	hold = byHand == "back"
	offSince = nil
	if steps[G.idx] then nearestWaypoint(steps[G.idx]) end
	if refresh then refresh() end
	if ns.Fire then ns.Fire("step", G.idx) end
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

-- quests of the plan seen in the log (CS.held) that left it without being turned in are dropped (CS.dropped): the
-- turn-in clears the log too, so a quest only counts as dropped when it is still not flagged done a few seconds later
-- (QUEST_TURNED_IN and the completed flag can come after the log update)
local pendingDrop = {}
local function watchDropped()
	if not steps or not CS then return end
	CS.held, CS.dropped = CS.held or {}, CS.dropped or {}
	-- held before this was kept: the recorder's quest times have an entry for every quest it saw in the log (not
	-- an accept step behind the current one: a quest only turned in is never in the log)
	local function held(q) return CS.held[q] or (ns.QuestTime and ns.QuestTime(q) ~= nil) end
	local seen = {}
	for _, t in ipairs(steps) do
		local q = t.q
		if q and not seen[q] then
			seen[q] = true
			if inLog(q) then
				CS.held[q], CS.dropped[q] = true, nil
			elseif held(q) and not CS.dropped[q] and not flagged(q) and not pendingDrop[q] then
				pendingDrop[q] = true
				C_Timer.After(3, function()
					pendingDrop[q] = nil
					if held(q) and not inLog(q) and not flagged(q) and not CS.dropped[q] then
						CS.dropped[q] = true
						print(("|cffff8800m4-levelguide:|r Quest %s ist nicht mehr im Log (abgebrochen) - ihre Schritte werden übersprungen. Nimmst du sie neu an, kommen sie zurück."):format(t.n or tostring(q)))
						advance()
						if refresh then refresh() end
					end
				end)
			elseif flagged(q) then
				CS.held[q] = nil
			end
		end
	end
end

local function onLog()
	watchDropped()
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
	-- only a run one of whose hops goes where the player landed (02.12.2026: the landing at Blutgiftposten came
	-- late, after the turn-in there - the next flight, to Everlook, was taken as flown); a name that matches
	-- nothing leaves the guide where it is (followAhead still moves on when the player is elsewhere)
	local hit
	for k = j, last do
		if sameName(steps[k].to, to) then hit = k; break end
	end
	if to and not hit then return end
	setIndex((hit or last) + 1)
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
-- the NPC talked to by id (from his GUID); nil where the client hides it
local function talkId()
	local g = UnitGUID("npc")
	if not g or (issecretvalue and issecretvalue(g)) then return nil end
	return tonumber(g:match("^%a+%-%d+%-%d+%-%d+%-%d+%-(%d+)"))
end
-- is the NPC talked to the step's? By id where the plan has one (30.11.2026: Faranell, 23 m beside Fuely, counted as
-- Fuely by place and reported "Fuely does not offer ..."), else by name or place
local function isStepNpc(s)
	local id, nid = talkId(), tonumber(s.nid)
	if id and nid then return id == nid end
	return sameName(UnitName("npc"), s.npc) or atStep(s)
end
-- Pulled forward (30.11.2026: walked past Salfa, her accept came three steps later): a later accept / turn-in
-- whose NPC stands within PULL_YD is shown as the current step while the player is there - also when the plan has
-- it later. Done by the game's own events; reached in the plan later it is passed over (stateDone). Accepts only
-- from the next PULL_AHEAD steps (the quest log), turn-ins from the whole plan once their objectives are done.
-- a turn-in pulls from as far as a walk counts as arrived (ARRIVE_YD): a finished quest is always handed in once
-- there (30.11.2026: "Sind wir endlich da, Yeti?" switched only a few yards before Umi - the plan's NPC point is
-- some yards off the NPC and 22 yd was measured from it); an accept only from close by (not every NPC passed)
local PULL_YD, PULL_TURNIN_YD, PULL_AHEAD = 22, ARRIVE_YD, 30
local pulled, noPull = nil, {}
-- An accept is pulled only once its pre-quests are done (30.11.2026: Sarna Braunhorn, "Das Los der Matriarchinnen"
-- 97404 showed as "Gleich hier annehmen" while its pre-quest "Den Splitterzahn ziehen" 97264 was still open in the
-- log - she offers 97404 only after 97264 is turned in). The planner puts them on accept steps: pre = every one must
-- be completed, preAny = at least one must be. Steps without them (no pre-quest, older plans) pull as before.
local function preDone(t)
	if type(t.pre) == "table" then
		for _, q in ipairs(t.pre) do
			if not flagged(q) then return false end
		end
	end
	if type(t.preAny) == "table" and #t.preAny > 0 then
		for _, q in ipairs(t.preAny) do
			if flagged(q) then return true end
		end
		return false
	end
	return true
end
-- Without pre / preAny (01.12.2026: the plans carry none yet; Noggle Ficklespragg's "Noggles verlorener Ranzen" 8282
-- showed as "Gleich hier annehmen" while "Noggles letzte Hoffnung" 8278 for Beetix next to him was still open): an
-- accept is not pulled past an accept or turn-in the plan has before it, of another quest not yet turned in, at an
-- NPC within CHAIN_YD of the accept's - that order is most likely the quest chain (01.12.2026: Chromie, "Tempus
-- fugit" pulled while "Eine Frage der Zeit" before it was not done).
local function chainFree(j, t)
	local CHAIN_YD = 40
	if type(t.pre) == "table" or type(t.preAny) == "table" then return true end
	for u = G.idx, j - 1 do
		local v = steps[u]
		if (v.k == "turnin" or v.k == "accept") and v.q and v.q ~= t.q and not flagged(v.q)
			and v.m == t.m and v.x and t.x then
			local d = vec(t.m, v.x, v.y, t.x, t.y)
			if d and d <= CHAIN_YD then return false end
		end
	end
	return true
end
local function findPull()
	-- gone back by hand (< or "Zu diesem Schritt"): that step is shown, nothing pulled over it (01.12.2026: set back
	-- again and again, the guide kept showing "Tempus fugit" at Chromie)
	if not (steps and G and steps[G.idx]) or dRun or hold then return nil end
	local pos = {}
	local function near(t, r)
		if not (t.m and t.x) then return false end
		local p = pos[t.m]
		if p == nil then
			local px, py = playerOn(t.m)
			p = px and { px, py } or false
			pos[t.m] = p
		end
		if not p then return false end
		local d = vec(t.m, p[1], p[2], t.x, t.y)
		return d ~= nil and d <= (r or PULL_YD)
	end
	-- a later objective whose area the player stands in, while the plan only walks (04.12.2026: "obwohl ich direkt
	-- daneben stehe, will er erstmal die Quest abgeben??"): shown now; kept until the area is left (QuestArea away)
	local walking = MOVE[steps[G.idx].k] and ns.QuestArea
	for j = G.idx + 1, #steps do
		local t = steps[j]
		if walking and j <= G.idx + PULL_AHEAD and t.k == "objective" and t.q and not noPull[j] and inLog(t.q)
			and not objectivesDone(t.q) and not stateDone(t) and ns.QuestArea.Of(t) then
			local QA = ns.QuestArea
			if (j == pulled and (QA.Near(t, 40) or QA.MobSeen(t.q) < 20)) or QA.Inside(t) or QA.MobNear(t.q) then return j end
		end
		if t.q and t.npc and not noPull[j] and not stateDone(t) then
			if t.k == "accept" and j <= G.idx + PULL_AHEAD and not t.useItem and not inLog(t.q) and not flagged(t.q)
				and preDone(t) and chainFree(j, t) then
				if near(t) then return j end
			elseif t.k == "turnin" and inLog(t.q) and objectivesDone(t.q) then
				if near(t, PULL_TURNIN_YD) then return j end
			end
		end
	end
	return nil
end
-- Away from the quest area (30.11.2026: went to the village in the middle of it): an objective step whose area
-- the player left by more than AWAY_YD shows the walk there again (the travel step before it: its line, arrow and
-- distance, "Zurück ins Questgebiet") until he is within BACK_YD of it again. The objective stays the current step
-- (its time, the stats); the walk is only shown.
local AWAY_YD, BACK_YD = 250, 120
local away = nil
-- the area is every place of the step: its mobs' / objects' spawns (pts) and its farm walk (path) - the walk can
-- lead on into the next zone where pts had no points (30.11.2026, Aktivität der Winterfelle: the mobs of Winterfall
-- Village in Winterspring were cut from pts of the Felwood step, the player there was told to go back)
local function nearestOf(list, best)
	if not (list and list[1]) then return best, true end
	local pm = list[1]
	local px, py = playerOn(pm)
	if not px then return best, false end
	for i = 2, #list - 1, 2 do
		local d = vec(pm, px, py, list[i], list[i + 1])
		if d and (not best or d < best) then best = d end
	end
	return best, true
end
local function areaDist(t)
	local best, ok1 = nearestOf(t.pts, nil)
	local ok2
	best, ok2 = nearestOf(t.path, best)
	if not best and not (ok1 and ok2) then return nil end
	if not best and t.m and t.x then
		local px, py = playerOn(t.m)
		if not px then return nil end
		best = vec(t.m, px, py, t.x, t.y)
	end
	return best
end
-- "Hier auch" (30.11.2026: objectives overlap - the dirt of "Etwas Dreck in die Wunde" could be gathered alongside
-- "Von Blättern zu Verbänden", the guide did not say): other open quests whose objectives can be done here, one dim
-- line each under the step's objectives, at most ALSO_MAX. From the plan's also = { q, ... } on the objective step
-- (the planner knows the areas), else live: an open quest whose objective step in the plan has its spawn points /
-- walk within ALSO_YD of the player. The step stays the same - only said.
local ALSO_YD, ALSO_MAX = 165, 2
local objSteps, objStepsFor   -- q -> the plan's objective steps of quest q (rebuilt with a new plan)
local function alsoLines(s)
	local out = {}
	ns.alsoSteps = nil
	if not (s and steps and s.k == "objective") or dRun then return out end
	if objStepsFor ~= steps then
		objStepsFor, objSteps = steps, {}
		for _, t in ipairs(steps) do
			if t.k == "objective" and t.q then
				objSteps[t.q] = objSteps[t.q] or {}
				table.insert(objSteps[t.q], t)
			end
		end
	end
	local seen = { [s.q or 0] = true }
	local picked = {}
	local function add(q)
		if #out >= ALSO_MAX or seen[q] or not inLog(q) or C_QuestLog.IsComplete(q) then return end
		seen[q] = true
		for _, o in ipairs(C_QuestLog.GetQuestObjectives(q) or {}) do
			if not o.finished and o.text then
				-- (03.12.2026: "Hier auch" once as a heading, under it only the objectives - no quest names)
				out[#out + 1] = ("|cff9a9a9a- %s|r"):format(o.text)
				picked[#picked + 1] = q
				return
			end
		end
	end
	if type(s.also) == "table" then for _, q in ipairs(s.also) do add(q) end end
	if #out < ALSO_MAX then
		for i = 1, C_QuestLog.GetNumQuestLogEntries() do
			local info = C_QuestLog.GetInfo(i)
			local q = info and not info.isHeader and info.questID
			if q and not seen[q] and objSteps[q] then
				for _, t in ipairs(objSteps[q]) do
					local d = areaDist(t)
					if d and d <= ALSO_YD then add(q); break end
				end
			end
			if #out >= ALSO_MAX then break end
		end
	end
	if #out > 0 then table.insert(out, 1, "|cff9a9a9aHier auch:|r") end
	-- their areas for the maps (MapRoute.lua, light orange - 04.12.2026: "das Hier auch kann er mit leichterem Orange
	-- einzeichnen"): per quest its objective step nearest to the player
	local also = {}
	for _, q in ipairs(picked) do
		local best, bd
		for _, t in ipairs(objSteps[q] or {}) do
			local d = areaDist(t)
			if d and (not bd or d < bd) then best, bd = t, d end
		end
		if best then also[#also + 1] = best end
	end
	ns.alsoSteps = #also > 0 and also or nil
	return out
end
local function findAway()
	if not (steps and G) or dRun then return nil end
	local s, w = steps[G.idx], steps[G.idx - 1]
	-- a pulled objective (findPull): its area state, never "away" here (leaving it ends the pull)
	local o = pulled and steps[pulled]
	if o and o.k == "objective" and ns.QuestArea and ns.QuestArea.Of(o) then
		local st = ns.QuestArea.Update(o)
		-- pulled by its mobs here: no way back to the plan's area
		if st and st.away then st.away, st.target, st.td = false, nil, nil end
		return nil
	end
	-- the area around all spawn points (QuestArea.lua, 04.12.2026): away while outside it - the step stays shown
	if s and s.k == "objective" and not stateDone(s) and ns.QuestArea and ns.QuestArea.Of(s) then
		local st = ns.QuestArea.Update(s)
		return st and st.away and G.idx or nil
	end
	if ns.QuestArea then ns.QuestArea.cur = nil end
	if not (s and s.k == "objective" and w and w.k == "travel" and w.path and w.path[1]) or stateDone(s) then return nil end
	local d = areaDist(s)
	if not d then return away end
	if away then return d > BACK_YD and G.idx - 1 or nil end
	return d > AWAY_YD and G.idx - 1 or nil
end
-- The plan's own accept / turn-in comes first (03.12.2026: at an NPC for the planned accept, another quest of an NPC
-- right beside him was pulled - "Gleich hier annehmen" for that one, it looked as if the planned accept was not needed):
-- while the current step is an accept or turn-in not done yet it stays shown; a nearby one is only said below it
-- ("Dazu auch: ..."). Once the planned one is done the guide moves on and the nearby one is pulled as before.
local along = nil   -- the step said as "Dazu auch" under the current accept / turn-in, nil when none
local function holdsCurrent()
	local c = steps and G and steps[G.idx]
	return c ~= nil and (c.k == "accept" or c.k == "turnin") and not stateDone(c)
end
local function alongLine()
	local t = along and steps and steps[along]
	if not t or along <= G.idx or not holdsCurrent() or stateDone(t) then return nil end
	return ("|cff9a9a9aDazu auch: %s %s%s|r"):format(t.n or tostring(t.q), t.k == "accept" and "annehmen" or "abgeben",
		t.npc and ("  (" .. t.npc .. ")") or "")
end
local function shownIdx() return pulled or away or (G and G.idx) end
-- for the maps (MapRoute.lua): the objective step whose area the player left (drawn red), nil when not away
ns.GuideAway = function() return away and not pulled and G and G.idx or nil end
local function updatePull()
	if UnitIsDeadOrGhost("player") then return end   -- dead: pulled / away stay as they were
	local j, a_ = findPull(), findAway()
	local al = nil
	if j and holdsCurrent() then j, al = nil, j end
	if al ~= along then
		along = al
		if refresh then refresh() end
	end
	if j ~= pulled or a_ ~= away then
		pulled, away = j, a_
		local sh = steps and steps[shownIdx()]
		if sh then nearestWaypoint(sh) end
		if refresh then refresh() end
		if ns.Fire then ns.Fire("step", G.idx) end
	end
end

local function onNpc(ev)
	-- a pulled accept the NPC does not offer (a pre-quest still open): not pulled again here
	local ps = pulled and steps and steps[pulled]
	if ps and ps.k == "accept" and isStepNpc(ps) then
		local ids, titles = offeredHere(ev)
		if ids and not (ids[ps.q] or (ps.n and titles[ps.n:lower()])) then
			noPull[pulled] = true
			pulled = nil
			if refresh then refresh() end
		end
	end
	local s = steps and steps[G.idx]
	if not (s and s.k == "accept" and isStepNpc(s)) then return end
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
-- A quest giver that is hostile to the character (28.11.2026: Korsa, Timbermaw Hold, red while the reputation is
-- below Neutral - the plan sent the player to her): targeted or under the mouse, the NPC of the next accept / turn-in
-- step is checked; hostile (reaction 1..3) -> the window says so and an "na" event "Feindlich:<npc id>:<name>" goes to
-- the server: the planner leaves that NPC's quests out while the character's reputation (session line r) is below
-- Neutral with the factions they reward.
local HOSTILE_REPORTED = {}
local function onUnitSeen(unit)
	if IsInInstance and IsInInstance() then return end -- no quest givers there; unit values can be secret (28.11.2026)
	if not (steps and G) then return end
	local ex, pl = UnitExists(unit), UnitIsPlayer(unit)
	if issecretvalue and (issecretvalue(ex) or issecretvalue(pl)) then return end
	if not ex or pl then return end
	local j, s = nil, nil
	for k = G.idx, math.min(#steps, G.idx + 4) do
		local n_ = steps[k]
		if n_.k == "accept" or n_.k == "turnin" then j, s = k, n_ break end
		if n_.k ~= "travel" and n_.k ~= "fly" and n_.k ~= "hearth" and n_.k ~= "learn" then break end
	end
	if not (s and s.q) then return end
	local guid, name, reaction = UnitGUID(unit), UnitName(unit), UnitReaction(unit, "player")
	if issecretvalue and (issecretvalue(guid) or issecretvalue(name) or issecretvalue(reaction)) then return end
	local id = guid and tonumber(select(6, strsplit("-", guid)))
	if not ((s.nid and id == s.nid) or sameName(name, s.npc)) then return end
	if not reaction or reaction > 3 then return end
	naHint = ("%s ist feindlich – dein Ruf bei der Fraktion reicht nicht (mit > weiter)"):format(name or s.npc or "Der NPC")
	naStep = G.idx
	if not HOSTILE_REPORTED[s.q] then
		HOSTILE_REPORTED[s.q] = true
		if ns.Record then ns.Record({ e = "na", q = s.q, npc = ("Feindlich:%s:%s"):format(tostring(id or 0), name or s.npc or "?") }) end
	end
	if refresh then refresh() end
end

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
local markTaxiDest   -- below: the flight's destination marked on the flight map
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
		local px, py
		if s.m then px, py = playerOn(s.m) end   -- (not "s.m and playerOn()": that keeps only px)
		local d = px and vec(s.m, px, py, s.x, s.y)
		return not d or d < LEARN_YD
	end, 6)
	-- for reading from the SavedVariables when it does not work: what the flight map showed and what matched
	local cur = steps[G.idx]
	G.lastTaxiMap = { at = date("%H:%M:%S"), nodes = n, step = G.idx, kind = cur and cur.k, name = cur and cur.n, matched = j }
	if j then completed(j) end
	advance()
	C_Timer.After(0.2, function() pcall(markTaxiDest) end)
end

-- the flight's destination on the flight map (28.11.2026): the plan's fly step (the current one or the next fly
-- step after only walking) names it ("Valormok, Azshara"); its node gets a pulsing gold frame - on the new flight
-- map (FlightMapFrame pins) or the old taxi window (TaxiButton<slot>). What matched: G.lastTaxiMap.dest / .ui.
local taxiMark
markTaxiDest = function()
	if taxiMark then taxiMark:Hide() end
	if not (steps and G and C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID) then return end
	local fly
	for j = G.idx, math.min(#steps, G.idx + 3) do
		local s = steps[j]
		if s.k == "fly" then fly = s break end
		if s.k ~= "travel" and s.k ~= "learn" then break end
	end
	if not (fly and fly.to) then return end
	local want = fly.to:lower()
	local short = want:match("^([^,]+)") or want
	local node
	for _, n in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
		local nm = (n.name or ""):lower()
		if nm == want then node = n break end
		if not node and (nm:match("^([^,]+)") or nm) == short then node = n end
	end
	if G.lastTaxiMap then G.lastTaxiMap.dest = fly.to; G.lastTaxiMap.destFound = node and node.name or false end
	if not node then return end
	local host
	local fm = rawget(_G, "FlightMapFrame")
	if fm and fm:IsShown() and fm.EnumerateAllPins then
		for pin in fm:EnumerateAllPins() do
			local d = pin.taxiNodeData
			if d and (d.nodeID == node.nodeID or d.slotIndex == node.slotIndex) then host = pin break end
		end
		if G.lastTaxiMap then G.lastTaxiMap.ui = "FlightMapFrame" end
	end
	if not host and node.slotIndex then
		host = rawget(_G, "TaxiButton" .. node.slotIndex)
		if G.lastTaxiMap then G.lastTaxiMap.ui = host and "TaxiFrame" or "none" end
	end
	if not host then return end
	if not taxiMark then
		taxiMark = CreateFrame("Frame", nil, UIParent)
		taxiMark:SetFrameStrata("DIALOG")
		local t = taxiMark:CreateTexture(nil, "OVERLAY")
		t:SetAllPoints()
		t:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
		t:SetBlendMode("ADD")
		t:SetVertexColor(1, 0.82, 0.1)
		local ag = taxiMark:CreateAnimationGroup()
		local a = ag:CreateAnimation("Alpha")
		a:SetFromAlpha(1); a:SetToAlpha(0.3); a:SetDuration(0.6); a:SetSmoothing("IN_OUT")
		ag:SetLooping("BOUNCE")
		taxiMark.anim = ag
		local closer = CreateFrame("Frame")
		closer:RegisterEvent("TAXIMAP_CLOSED")
		closer:SetScript("OnEvent", function() taxiMark:Hide(); taxiMark.anim:Stop() end)
	end
	local size = math.max(host:GetWidth() or 16, 16) * 2.6
	taxiMark:SetParent(host)
	taxiMark:SetFrameStrata("DIALOG")
	taxiMark:ClearAllPoints()
	taxiMark:SetPoint("CENTER", host, "CENTER", 0, 0)
	taxiMark:SetSize(size, size)
	taxiMark:Show(); taxiMark.anim:Play()
end

-- does the plan still fit? level 2+ off the plan's level here, or far away from the step
local function plannedLevel(i)
	for j = math.min(i, #steps), 1, -1 do if steps[j].lvl then return steps[j].lvl end end
	for j = i, #steps do if steps[j].lvl then return steps[j].lvl end end
end
-- is the player at / on the way of step i (nil: the step has no place)
local function nearStep(i)
	local s = steps[i]
	local m = s and ((s.path and s.path[1]) or s.m)
	if not m then return nil end
	local px, py = playerOn(m)
	if not px then return false end   -- another continent
	local best = (s.x and vec(m, px, py, s.x, s.y)) or math.huge
	for k = 1, pathLen(s) do
		local x, y = pathPoint(s, k)
		local d = vec(m, px, py, x, y)
		if d and d < best then best = d end
	end
	return best < FAR_YD
end

-- the player is already further on the route: a later travel step (within the next few travel / fly steps) is
-- where they are. 28.11.2026: a plan made from the last upload began at Brackenwall with the flight to Orgrimmar,
-- the player stood on the Undercity zeppelin (step 3) and saw "Plan passt nicht mehr". Steps are not skipped by
-- themselves: the window says how many > to press.
local function aheadAt()
	for j = G.idx + 1, math.min(#steps, G.idx + 6) do
		local k = steps[j].k
		if k ~= "travel" and k ~= "fly" and k ~= "hearth" then
			if nearStep(j) then return j end
			return nil
		end
		if k == "travel" and nearStep(j) then return j end
	end
end

-- adaptive: on a way step (travel / fly / hearth) that the player has left behind - not near its way, or a flight /
-- hearth not taken while they moved on - the guide follows to the later step they are at (checked every 2 s and on
-- each zone change; never after a step back by hand, never on a taxi)
local function followAhead()
	-- dead / a ghost (04.12.2026: "der Guide darf nicht springen, wenn man tot ist"): the graveyard is no progress
	if hold or UnitOnTaxi("player") or UnitIsDeadOrGhost("player") then return end
	local s = steps[G.idx]
	if not (s and (s.k == "travel" or s.k == "fly" or s.k == "hearth")) then return end
	if s.k == "travel" and nearStep(G.idx) ~= false then return end
	local j = aheadAt()
	if j then setIndex(j, "ahead"); advance() end
end

local function fits()
	-- the place only (29.11.2026): the level is no reason any more - levelHint() says it calmly
	local s = steps[G.idx]
	if not s then return true end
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
		if d > 0 and dRun then dRun.xp = dRun.xp + d end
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
-- a distance: in a German client meters (1 yd = 0.9144 m; from 1000 m "1,2 km"), else yards (29.11.2026)
local METRIC = GetLocale and GetLocale() == "deDE"
local function fmtDist(yd)
	if not METRIC then return ("%.0f yd"):format(yd) end
	local m = yd * 0.9144
	if m >= 1000 then return (("%.1f km"):format(m / 1000):gsub("%.", ",")) end
	return ("%.0f m"):format(m)
end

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
	local stepText = planned > 0 and ("%s%s|r |cff8e8e93/ %s|r"):format(col, clockTime(spent), clockTime(planned))
		or clockTime(spent)
	local delta = (G.delta or 0) + math.max(0, spent - planned)
	local total
	if math.abs(delta) < 60 then
		total = "im Takt"
	elseif delta > 0 then
		total = ("|cffff453a%s hinter dem Plan|r"):format(fmtTime(delta))
	else
		total = ("|cff34c759%s vor dem Plan|r"):format(fmtTime(-delta))
	end
	return stepText .. " · " .. total
end

-- the time the step's quest still takes: this step's rest (an objective: the plan's time x the share of the log's
-- objectives still open; else planned minus spent) plus the quest's later steps up to its turn-in and the ways to
-- them (steps of other quests done in between are not counted). Ways / flights belong to the quest they lead to.
local WAYS = { travel = true, fly = true, hearth = true, learn = true }
local function questLeft()
	local s = steps and steps[G.idx]
	if not s then return end
	local q = s.q
	if not q and WAYS[s.k] then
		for j = G.idx + 1, math.min(#steps, G.idx + 6) do
			if steps[j].q then q = steps[j].q break end
			if not WAYS[steps[j].k] then break end
		end
	end
	if not q then return end
	local planned, spent = tonumber(s.s) or 0, G.stepSpent or 0
	local left = math.max(0, planned - spent)
	if s.k == "objective" and inLog(q) then
		local need, have = 0, 0
		for _, o in ipairs(C_QuestLog.GetQuestObjectives(q) or {}) do
			local n = o.numRequired or 1
			need = need + n; have = have + math.min(o.numFulfilled or (o.finished and n or 0), n)
		end
		if need > 0 then left = planned * (1 - have / need) end
	end
	local way = 0   -- ways waiting to be counted: only when the step after them is this quest's
	for j = G.idx + 1, #steps do
		local n_ = steps[j]
		if WAYS[n_.k] then
			way = way + (tonumber(n_.s) or 0)
		else
			if n_.q == q then left = left + way + (tonumber(n_.s) or 0) end
			way = 0
			if n_.q == q and n_.k == "turnin" then break end
		end
	end
	return left
end

-- debug (05.12.2026: "eine gut sichtbare Zeile: Delta zum geplanten Aufwand der Quest"): the quest's online time
-- since accept (Recorder ns.QuestTime) against the plan's time for the same progress - its accept, the ways to its
-- objective steps and those steps x the share of objectives done. Text and seconds (+ = slower than planned).
ns.QuestDelta = function()
	local s = steps and G and steps[G.idx]
	if not (s and ns.QuestTime) then return end
	local q = s.q
	if not q and WAYS[s.k] then
		for j = G.idx + 1, math.min(#steps, G.idx + 6) do
			if steps[j].q then q = steps[j].q break end
			if not WAYS[steps[j].k] then break end
		end
	end
	local spent, done = ns.QuestTime(q)
	if not (q and spent) then return end
	local fixed, obj, way = 0, 0, 0
	for _, t in ipairs(steps) do
		if WAYS[t.k] then
			way = way + (tonumber(t.s) or 0)
		else
			if t.q == q and t.k == "accept" then fixed = fixed + (tonumber(t.s) or 0) end
			if t.q == q and t.k == "objective" then fixed, obj = fixed + way, obj + (tonumber(t.s) or 0) end
			way = 0
			if t.q == q and t.k == "turnin" then break end
		end
	end
	local frac = done and 1 or 0
	if not done and inLog(q) then
		local need, have = 0, 0
		for _, o in ipairs(C_QuestLog.GetQuestObjectives(q) or {}) do
			local n = o.numRequired or 1
			need = need + n; have = have + math.min(o.numFulfilled or (o.finished and n or 0), n)
		end
		frac = need > 0 and have / need or 0
	end
	local planned = fixed + obj * frac
	local d = spent - planned
	local col = d > 60 and "|cffff5a4a" or (d < -60 and "|cff34c759" or "|cffffd100")
	return ("%sQuest %s%s|r  |cffb0b0b0(%s gebraucht, Plan %s bei %d%%)|r"):format(col, d >= 0 and "+" or "-",
		fmtTime(math.abs(d)), fmtTime(spent), fmtTime(planned), math.floor(frac * 100 + 0.5)), d
end

local function stepLine(s)
	local t = KIND[s.k] or s.k
	if s.k == "fly" and s.to then return t .. ": " .. s.to end
	return t .. (s.n and (": " .. s.n:gsub("%s*%(startet mit einem Gegenstand%)", "")) or "")
end

-- the debug window: everything the plan brings for this step (02.12.2026), and the plan's mobs / drops of its quest
do
local RAW_ORDER = { "k", "q", "n", "npc", "nid", "m", "x", "y", "s", "lvl", "xp", "kills", "gathers", "t", "ni",
	"pre", "preAny", "also", "to", "from", "useItem", "hint", "farm" }
local MOB_KIND = { [1] = "töten", [2] = "Beute", [3] = "benutzen" }
local function rawValue(v)
	if type(v) == "number" then return (v % 1 == 0) and tostring(v) or ("%.4f"):format(v) end
	if type(v) == "table" then
		local out = {}
		for i = 1, math.min(#v, 8) do out[#out + 1] = rawValue(v[i]) end
		return "{ " .. table.concat(out, ", ") .. (#v > 8 and (", … (" .. #v .. ")") or "") .. " }"
	end
	return tostring(v)
end
local function rawLines(s)
	local out, seen = {}, {}
	local function add(k)
		local v = s[k]
		seen[k] = true
		if v == nil then return end
		if (k == "path" or k == "pts") and type(v) == "table" then
			out[#out + 1] = ("%s: %d Punkte (Karte %s)"):format(k, math.floor((#v - 1) / 2), tostring(v[1]))
		else
			out[#out + 1] = k .. " = " .. rawValue(v)
		end
	end
	for _, k in ipairs(RAW_ORDER) do add(k) end
	add("path"); add("pts")
	local rest = {}
	for k in pairs(s) do if type(k) == "string" and not seen[k] then rest[#rest + 1] = k end end
	table.sort(rest)
	for _, k in ipairs(rest) do add(k) end
	local q = s.q
	local m2, d = plan and plan.mobs2, plan and plan.drops
	if q and type(m2) == "table" then
		for i = 1, #m2 - 3, 4 do
			if m2[i + 1] == q then
				local nm = ns.NpcName and ns.NpcName(m2[i])
				out[#out + 1] = ("mobs2: %d %s · %s%s"):format(m2[i], nm or "?", MOB_KIND[m2[i + 2]] or tostring(m2[i + 2]),
					(m2[i + 3] and m2[i + 3] ~= 0) and (" · item " .. m2[i + 3]) or "")
			end
		end
	end
	if q and type(d) == "table" then
		for i = 1, #d - 3, 4 do
			if d[i + 1] == q then out[#out + 1] = ("drops: %d · %s %% · %s Leichen"):format(d[i], tostring(d[i + 2]), tostring(d[i + 3])) end
		end
	end
	return out
end
	ns.GuideRawLines = rawLines
end

do
	-- the item an accept step starts with: the plan's startItem, else - an accept without an NPC - the item of the
	-- quest's mobs2 drop entries (npc, quest, 2, item; 02.12.2026 the plan sends those, not startItem)
	ns.StartItemOf = function(s)
		if not (s and s.k == "accept" and s.q) then return nil end
		if s.startItem then return tonumber(s.startItem) end
		if s.npc or s.nid then return nil end
		local m2 = plan and plan.mobs2
		if type(m2) ~= "table" then return nil end
		for i = 1, #m2 - 3, 4 do
			if m2[i + 1] == s.q and m2[i + 2] == 2 and (m2[i + 3] or 0) > 0 then return m2[i + 3] end
		end
	end
end

local function objectiveLines(s)
	local out = {}
	-- a turn-in: the objectives are done; a quest with nothing to do but go back gives its log text as the only
	-- objective ("Bringt die gefüllte Flasche ... zur Schattenpriesterin Vandis ..." under her name, 02.12.2026)
	if not s.q or s.k == "turnin" then return out end
	-- an accept that starts with an item: which one, looted (the who line says from whom)
	local startId = ns.StartItemOf(s)
	if startId and not inLog(s.q) then
		local id = startId
		local nm = C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)
		if not nm and C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end   -- next refresh has it
		nm = nm or s.startItemName or ("Gegenstand " .. id)
		local icon = C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)
		out[#out + 1] = ("%s|cffffd100%s|r looten – startet die Quest"):format(icon and ("|T" .. icon .. ":16|t ") or "", nm)
		return out
	end
	-- an item to be used on the mobs (QuestItem.lua): said first, the button sits right of the window
	-- (not "a and b and f()": that keeps only f's first value, name and icon were lost)
	local itemId, itemName, itemIcon
	if ns.QuestItem and inLog(s.q) then itemId, itemName, itemIcon = ns.QuestItem(s.q) end
	-- (05.12.2026: "Item wird 3 mal dargestellt, es reicht 1x" - the button beside the window shows it; no line)
	if false and itemId and (s.k == "objective" or s.k == "grind") and not C_QuestLog.IsComplete(s.q) then
		out[#out + 1] = ("|T%s:16|t |cffffd100%s benutzen|r |cff8e8e93(Button %s)|r")
			:format(tostring(itemIcon or 134400), itemName or "Quest-Gegenstand", ns.questItemSide or "rechts")
	end
	if inLog(s.q) then
		for _, o in ipairs(C_QuestLog.GetQuestObjectives(s.q) or {}) do
			-- the count first like the tracker ("0/1 Knochen von ..."): one line, a long name is cut at its end
			-- (03.12.2026: "Knochen von Tyaeha Dunkelschwur: 0/1" took two lines)
			local t = o.text or "?"
			local what, cnt = t:match("^(.-):%s*(%d+%s*/%s*%d+)$")
			if what then t = cnt .. " " .. what end
			out[#out + 1] = (o.finished and "|cff8e8e93- " or "|cffffffff- ") .. t .. "|r"
		end
	elseif s.obj then
		for _, o in ipairs(s.obj) do out[#out + 1] = "- " .. (o.need and ("0/" .. o.need .. " ") or "") .. (o.n or "?") end
	end
	return out
end

-- The window looks like Blizzard's objective tracker (28.11.2026: "typographically bad, minimally invasive"): no
-- frame, a soft dark ground (stronger under the mouse); small gold step kind and the distance big on top, the quest
-- big and white, its objectives like the tracker's (done ones grey), the rest small and dim; the height follows the
-- content (empty lines take no room). The field names (win.head, name, objs, npc, next, timing, rest, xp, hint,
-- dist, guideBtn) stay what the rest of the file writes to.
local WIN_W = 258   -- with the portrait (PORTRAIT) as wide as the quest list it docks on (QuestList.lua W 330)
local PORTRAIT = 72   -- the NPC portrait left of the window (px)
local function fontOr(name, fallback) return (rawget(_G, name) and name) or fallback end
-- the next step right under the NPC (an arrow in front, no rule any more)
local LAYOUT = { { "name", 4 }, { "who", 3 }, { "next", 4 }, { "objs", 6 }, { "npc", 4 }, { "hint", 6 } }
-- the debug window under it (/m4lg debug): planned vs real time, the rest, XP/h, plan and guide
local DLAYOUT = { { "qdelta", 0 }, { "timing", 4 }, { "rest", 2 }, { "xp", 2 }, { "stamp", 2 }, { "raw", 6 } }
relayout = function()
	if not win then return end
	if G and G.navCollapsed then   -- folded: only the bar (what to do, how far), as wide as the list under it
		for _, e in ipairs(LAYOUT) do win[e[1]]:Hide() end
		if win.portrait then win.portrait:Hide() end
		if win.foot then win.foot:Hide() end   -- (03.12.2026: "Plan: 13 min länger gebraucht" lay over the list's line)
		win:SetWidth(win.docked and WIN_W + PORTRAIT or WIN_W)
		win:SetHeight(win.topH + 4)
		if win.close and win.close.sign then win.close.sign() end
		return
	end
	local h, prev = win.topH + 6, win.top
	if win.foot then win.foot:Show() end
	for _, e in ipairs(LAYOUT) do
		local key, gap = e[1], e[2]
		local el = win[key]
		local shown
		if key == "rule" then
			shown = (win.next:GetText() or "") ~= ""
		else
			shown = (el:GetText() or "") ~= ""
		end
		el:SetShown(shown)
		if shown then
			el:ClearAllPoints()
			el:SetPoint("TOPLEFT", prev, "BOTTOMLEFT", 0, -gap)
			h = h + gap + (key == "rule" and 1 or (el:GetStringHeight() or 0))
			prev = el
		end
	end
	-- (the footer row only when it says something: the arrows and "Bewerten" are gone)
	local foot = (win.foot and (win.foot:GetText() or "") ~= "" and win.foot:IsShown()) or (win.guideBtn and win.guideBtn:IsShown() and (win.guideBtn:GetText() or "") ~= "")
	local wh = math.floor(h + 8 + (foot and 24 or 6) + 0.5)
	-- with the NPC's portrait the window is at least tall enough for a portrait as tall as it is wide (03.12.2026:
	-- without the footer the portrait under the bar had shrunk to a strip)
	if win.portrait and win.portrait:IsShown() then wh = math.max(wh, (win.topH or 32) + 2 + PORTRAIT + 18) end   -- (taller than wide: head and shoulders, 03.12.2026)
	win:SetHeight(wh)
	-- the debug window
	local dbg = win.dbg
	if not dbg then return end
	dbg:SetShown((G.debug and G.shown) and true or false)
	if not G.debug then return end
	local dh, dprev = 8, nil
	for _, e in ipairs(DLAYOUT) do
		local el = win[e[1]]
		local shown = (el:GetText() or "") ~= ""
		el:SetShown(shown)
		if shown then
			el:ClearAllPoints()
			if dprev then el:SetPoint("TOPLEFT", dprev, "BOTTOMLEFT", 0, -e[2]) else el:SetPoint("TOPLEFT", dbg, "TOPLEFT", 12, -8) end
			dh = dh + (dprev and e[2] or 0) + (el:GetStringHeight() or 0)
			dprev = el
		end
	end
	dbg:SetHeight(math.floor(dh + 8 + 0.5))
end

local function build()
	-- no ground (03.12.2026: like Forever's objective tracker under it - "total nativ"): the tracker's header bar on
	-- top with what to do and the way to go, the quest like a tracker entry under it
	win = CreateFrame("Frame", "M4LGGuideFrame", UIParent)
	win:SetSize(WIN_W, 140)
	win:SetFrameStrata("MEDIUM")
	win.topH = 32   -- (the tracker's header bar, QuestList.lua TOP_H)
	-- a click on the window opens the quest log at the step's quest (03.12.2026: "wenn ich auf die Headline drücke,
	-- kommt nicht der Questlog"); its buttons keep their own clicks
	win:SetScript("OnMouseUp", function(self, button)
		if button ~= "LeftButton" or self.isMoving then return end
		local s = steps and G and steps[G.idx or 0]
		if s and s.q and ns.OpenQuest then ns.OpenQuest(s.q) end
	end)
	win:SetClampedToScreen(true)
	win:EnableMouse(true); win:SetMovable(true); win:RegisterForDrag("LeftButton")
	win:SetScript("OnDragStart", win.StartMoving)
	-- the window hangs at its top left corner (28.11.2026: anchored at its middle it grew up and down when its height
	-- changed - the text jumped); an old position (another anchor) is turned into the top left one once
	local function pinTopLeft(self)
		local l, t = self:GetLeft(), self:GetTop()
		if not (l and t) then return end
		self:ClearAllPoints()
		self:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
		G.point = { "TOPLEFT", "BOTTOMLEFT", l, t }
	end
	win:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		pinTopLeft(self)
	end)
	local pt = G.point
	if pt then win:SetPoint(pt[1], UIParent, pt[2], pt[3], pt[4]) else win:SetPoint("RIGHT", UIParent, "RIGHT", -80, -200) end
	if not (pt and pt[1] == "TOPLEFT" and pt[2] == "BOTTOMLEFT") then C_Timer.After(0, function() pinTopLeft(win) end) end

	local function fs(font, wrap)
		local t = win:CreateFontString(nil, "OVERLAY", font)
		t:SetJustifyH("LEFT"); t:SetWidth(WIN_W - 24); t:SetWordWrap(wrap ~= false)
		return t
	end
	-- top: the tracker's header bar (ui-questtracker-primary-objective-header; over the portrait's column too) with
	-- what to do left and the way still to go right, both in the tracker's header font
	local bar = win:CreateTexture(nil, "BACKGROUND")
	bar:SetPoint("TOPRIGHT", win, "TOPRIGHT", 0, 0)
	bar:SetPoint("TOPLEFT", win, "TOPLEFT", 0, 0)
	bar:SetHeight(win.topH)
	do   -- (03.12.2026: the stretched atlas bar looked odd - an empty bar with a thin gold line under it)
		-- (no atlas: an empty bar with a thin gold line under it)
		bar:SetColorTexture(0, 0, 0, 0)
		local line = win:CreateTexture(nil, "BACKGROUND")
		line:SetColorTexture(1, 0.82, 0, 0.4); line:SetHeight(1)
		line:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 3); line:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 3)
	end
	win.bar = bar
	-- (the texts on the bar's middle line: LEFT / RIGHT points only)
	win.head = fs(fontOr("ObjectiveTrackerHeaderFont", "GameFontNormal"), false)
	win.head:SetTextColor(1, 0.82, 0)
	win.head:SetPoint("LEFT", bar, "LEFT", 14, 0)
	win.head:SetPoint("RIGHT", bar, "RIGHT", -110, 0)
	win.dist = win:CreateFontString(nil, "OVERLAY", fontOr("ObjectiveTrackerHeaderFont", "GameFontHighlight"))
	win.dist:SetPoint("RIGHT", bar, "RIGHT", -24, 0); win.dist:SetJustifyH("RIGHT")
	win.dist:SetTextColor(1, 1, 1)
	-- (the first line under the bar hangs here)
	win.top = win:CreateTexture(nil, "ARTWORK")
	win.top:SetSize(1, 1); win.top:SetPoint("TOPLEFT", 12, -win.topH - 5)
	-- the quest like a tracker entry (gold title, up to two lines), its objectives as the tracker's lines (0.8 grey),
	-- then small and dim what else helps
	win.name = fs(fontOr("ObjectiveTrackerLineFont", "GameFontNormal"))
	do local c = rawget(_G, "OBJECTIVE_TRACKER_BLOCK_HEADER_COLOR"); if c then win.name:SetTextColor(c.r, c.g, c.b) else win.name:SetTextColor(1, 0.82, 0) end end
	if win.name.SetMaxLines then win.name:SetMaxLines(2) end
	-- a bit bigger than the tracker's lines (03.12.2026: "den Questtitel ... etwas größer, aber nur oben im Live-Tracker")
	do local f, sz, fl = win.name:GetFont(); if f and sz then win.name:SetFont(f, sz + 2, fl or "") end end
	-- the NPC the step is about: a tracker line right under the quest
	win.who = fs(fontOr("ObjectiveTrackerLineFont", "GameFontHighlight"), false)
	win.who:SetTextColor(0.8, 0.8, 0.8)
	win.objs = fs(fontOr("ObjectiveTrackerLineFont", "GameFontHighlight"))
	win.objs:SetTextColor(0.8, 0.8, 0.8)
	if win.objs.SetSpacing then win.objs:SetSpacing(4) end
	win.npc = fs("GameFontDisableSmall")
	win.rule = win:CreateTexture(nil, "ARTWORK")
	win.rule:SetColorTexture(1, 0.82, 0, 0.2); win.rule:SetSize(WIN_W - 24, 1); win.rule:Hide()   -- (not laid out any more)
	win.next = fs("GameFontDisable")   -- the next step: normal size, grey (small was too small)
	if win.next.SetSpacing then win.next:SetSpacing(1) end
	win.hint = fs("GameFontRedSmall")
	-- the debug window (off unless /m4lg debug): a window of its own, same ground, moved on its own (position kept in
	-- G.dbgPoint; first time under the guide window); shown only while the guide window is
	local dbg = CreateFrame("Frame", "M4LGDebugFrame", UIParent, "BackdropTemplate")
	dbg:SetSize(WIN_W, 60)
	dbg:SetFrameStrata("MEDIUM")
	dbg:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" }); dbg:SetBackdropColor(0, 0, 0, 0.35)
	dbg:SetClampedToScreen(true)
	dbg:EnableMouse(true); dbg:SetMovable(true); dbg:RegisterForDrag("LeftButton")
	dbg:SetScript("OnDragStart", dbg.StartMoving)
	dbg:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		-- top left as well: its height changes with its lines
		local l, t = self:GetLeft(), self:GetTop()
		if l and t then
			self:ClearAllPoints(); self:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
			G.dbgPoint = { "TOPLEFT", "BOTTOMLEFT", l, t }
		end
	end)
	local dp = G.dbgPoint
	if dp then dbg:SetPoint(dp[1], UIParent, dp[2], dp[3], dp[4])
	else dbg:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", win:GetLeft() or 400, (win:GetBottom() or 300) - 3) end
	dbg:Hide()
	win:HookScript("OnHide", function() if relayout then relayout() end end)
	win:HookScript("OnShow", function() if relayout then relayout() end end)
	win.dbg = dbg
	local function dfs(font)
		local t_ = dbg:CreateFontString(nil, "OVERLAY", font)
		t_:SetJustifyH("LEFT"); t_:SetWidth(WIN_W - 24)
		return t_
	end
	win.qdelta = dfs("GameFontNormalLarge")   -- (ns.QuestDelta)
	win.timing = dfs("GameFontHighlightSmall")
	win.rest = dfs("GameFontDisableSmall")
	win.xp = dfs("GameFontDisableSmall")
	win.stamp = dfs("GameFontDisableSmall")
	win.raw = dfs("GameFontDisableSmall")

	win.arrow = win:CreateTexture(nil, "OVERLAY")
	win.arrow:SetSize(42, 42)
	win.arrow:SetPoint("TOPRIGHT", -14, -14)
	win.arrow:SetTexture("Interface\\Minimap\\MinimapArrow")
	-- the arrow is not shown (27.11.2026: the route on the minimap leads better); its logic still runs - waypoints,
	-- arrival and the distance to go. SHOW_ARROW = true brings it back.
	if not SHOW_ARROW then win.arrow.Show = win.arrow.Hide end

	-- close: the tracker's red minus at the bar's right end, as on the quest list (03.12.2026: "beim Live auch das
	-- rote Minus statt dem X")
	local close = CreateFrame("Button", nil, win)
	close:SetSize(16, 16); close:SetPoint("RIGHT", bar, "RIGHT", -4, 0)
	close:SetNormalTexture("Interface\\Buttons\\UI-MinusButton-Up")
	close:SetPushedTexture("Interface\\Buttons\\UI-MinusButton-Down")
	-- minus: fold the window to its bar (03.12.2026: "das Minimieren und Maximieren ... funktioniert nicht richtig" -
	-- the minus hid the navi altogether); plus: open again. Kept over a /reload (G.navCollapsed).
	close.sign = function()
		local key = (G and G.navCollapsed) and "expand" or "collapse"
		local n, pt = close:GetNormalTexture(), close:GetPushedTexture()
		if not (ns.TrackerAtlas and n and ns.TrackerAtlas(n, "ui-questtrackerbutton-" .. key .. "-all", true)) then
			close:SetNormalTexture((G and G.navCollapsed) and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
		elseif pt then ns.TrackerAtlas(pt, "ui-questtrackerbutton-" .. key .. "-all-pressed", true) end
	end
	close.sign()
	if ns.TrackerAtlas then
		local hl = close:CreateTexture(nil, "HIGHLIGHT")
		if ns.TrackerAtlas(hl, "ui-questtrackerbutton-red-highlight", true) then hl:SetBlendMode("ADD"); hl:SetPoint("CENTER") else hl:Hide() end
	end
	close:SetAlpha(0.7)
	close:SetScript("OnEnter", function(self)
		self:SetAlpha(1)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:AddLine((G and G.navCollapsed) and "Navi aufklappen" or "Navi einklappen", 1, 1, 1)
		GameTooltip:Show()
	end)
	close:SetScript("OnLeave", function(self) self:SetAlpha(0.7); GameTooltip:Hide() end)
	close:SetScript("OnClick", function()
		G.navCollapsed = not G.navCollapsed
		close.sign()
		refresh()
		if relayout then relayout() end
	end)
	win.close = close
	-- back / on: the spellbook's page arrows, small, bottom right
	local function arrowBtn(dir, x, fn)
		local b = CreateFrame("Button", nil, win)
		b:SetSize(22, 22); b:SetPoint("BOTTOMRIGHT", x, 5)
		b:SetNormalTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. dir .. "Page-Up")
		b:SetPushedTexture("Interface\\Buttons\\UI-SpellbookIcon-" .. dir .. "Page-Down")
		b:SetHighlightTexture("Interface\\Buttons\\UI-Common-MouseHilight", "ADD")
		b:SetScript("OnClick", fn)
		return b
	end
	-- (03.12.2026: the arrows and "Bewerten" left the navi window - "das lösen wir anders"; built hidden)
	arrowBtn("Next", -6, function() if steps then setIndex(G.idx + 1, "skip") end end):Hide()
	arrowBtn("Prev", -28, function() if steps then setIndex(G.idx - 1, "back") end end):Hide()
	-- the guide shown, as plain small text; a click lists the character's guides to pick another one
	local gb = CreateFrame("Button", nil, win)
	gb:SetSize(WIN_W - 70, 18); gb:SetPoint("BOTTOMLEFT", 10, 7)
	local gt = gb:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	gt:SetPoint("LEFT"); gt:SetPoint("RIGHT"); gt:SetJustifyH("LEFT"); gt:SetWordWrap(false)
	gb:SetFontString(gt)
	gb:SetScript("OnEnter", function() gt:SetTextColor(1, 1, 1) end)
	gb:SetScript("OnLeave", function() gt:SetTextColor(1, 0.82, 0) end)
	gb:SetScript("OnClick", function() toggleMenu() end)
	win.guideBtn = gb
	-- the footer: the step's time against the plan ("5:19 / 8:02 · 1 min vor dem Plan"), small, left of the arrows
	win.foot = win:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	win.foot:SetPoint("BOTTOMLEFT", 12, 10); win.foot:SetPoint("RIGHT", win, "RIGHT", -110, 0)
	win.foot:SetJustifyH("LEFT"); win.foot:SetWordWrap(false)
	-- "Bewerten": rate the quest of this step (rateMenu), small text left of the arrows
	local rb = CreateFrame("Button", nil, win)
	rb:SetSize(54, 16); rb:SetPoint("BOTTOMRIGHT", -54, 8)
	local rt = rb:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	rt:SetPoint("RIGHT"); rt:SetText("Bewerten")
	rb:SetFontString(rt)
	rb:SetScript("OnEnter", function() rt:SetTextColor(1, 0.82, 0) end)
	rb:SetScript("OnLeave", function() rt:SetTextColor(0.5, 0.5, 0.5) end)
	rb:SetScript("OnClick", function() rateMenu(rb) end)
	win.rateBtn = rb
	-- the NPC of the step as an animated portrait left of the window (like ElvUI's unit portraits, 29.11.2026):
	-- head and shoulders; joined to the window without a gap or border, as tall as the window, on the window's own ground
	-- (29.11.2026); shown only with an NPC id (accept / turn-in, or on the way to one)
	-- (03.12.2026: under the header bar, on the scene - no ground)
	local pf = CreateFrame("Frame", nil, win)
	pf:SetWidth(PORTRAIT)
	pf:SetPoint("TOPRIGHT", win, "TOPLEFT", 0, -win.topH - 2)
	pf:SetPoint("BOTTOMRIGHT", win, "BOTTOMLEFT", 0, 0)
	local pm = CreateFrame("PlayerModel", nil, pf)
	pm:SetAllPoints()
	pf.model = pm
	pf:Hide()
	win.portrait = pf

	local acc, accText, accPull = 0, 0, 0
	local function tick(_, el)
		acc, accText, accPull = acc + el, accText + el, accPull + el
		if acc < 0.1 then return end
		acc = 0
		if accPull >= 0.5 then accPull = 0; updatePull() end
		if accText >= 2 then
			accText = 0
			if steps and steps[G.idx] then
				-- also here, not only on QUEST_LOG_UPDATE: the one at login comes before the plan is loaded, and a
				-- quest dropped while the addon was older never fires one again
				watchDropped()
				followAhead()
				if fits() then offSince = nil else offSince = offSince or GetTime() end
				-- a collecting step: done when its items are in the bags (itemsInBags), whether the quest is in the
				-- log or not - looting fires no quest event when the item is not the quest's own objective
				local s = steps[G.idx]
				if s.k == "objective" and s.ni and s.q and itemsInBags(s.ni) then
					setIndex(G.idx + 1); advance(); return
				end
			end
			refresh()
		end
		local s = steps and steps[shownIdx()]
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
			if ((dh and dh < 150) or inZone) and not UnitIsDeadOrGhost("player") then setIndex(G.idx + 1); advance(); return end
		end
		if s and UnitOnTaxi("player") then
			-- in the air: time since take-off, and the time left when this route was flown before (else the plan's)
			win.arrow:Hide()
			local flown, known, to = nil, nil, nil
			if ns.Flight then flown, known, to = ns.Flight() end
			local total = known or (s.k == "fly" and tonumber(s.s)) or nil
			-- no take-off time from the recorder yet: the step's own clock
			flown = flown or (s.k == "fly" and G.stepSpent) or nil
			-- top right "5:19 / 8:02": flown / the whole flight (measured on this route before, else the plan's)
			if flown then
				win.dist:SetText(total and (clockTime(flown) .. " / " .. clockTime(total)) or clockTime(flown))
				-- (03.12.2026: the line "noch ca. … (laut Plan)" went - the clock top right says it; its changing text
				-- made the window jump in the air)
				win.npc:SetText("")
			else
				win.dist:SetText("")
			end
			if relayout then C_Timer.After(0, relayout) end
			return
		end
		if not s then win.arrow:Hide(); win.dist:SetText(""); return end
		-- in the quest area nothing, away from it the distance to where something is still missing (QuestArea.lua)
		local qa = ns.QuestArea and ns.QuestArea.cur
		if qa and qa.s == s then
			win.arrow:Hide()
			win.dist:SetText(qa.away and qa.td and fmtDist(qa.td) or "")
		else
			qa = nil
		end
		-- collecting (the website sends t and the places pts): the arrow leads to the nearest place not visited in
		-- the last SPAWN_AGAIN seconds (a place passed within SPAWN_YD counts as visited - looted or empty)
		if s.k == "objective" and s.t ~= "kill" and s.pts and s.pts[1] then
			if visitedFor ~= G.idx then visitedFor, visitedPts, spotDoneN = G.idx, {}, nil end
			local pm = s.pts[1]
			local qx, qy = playerOn(pm)
			if qx then
				local best, bd, bk
				local now = GetTime()
				-- a place where an objective of the quest just got finished is used up for this step - it is not
				-- offered again after SPAWN_AGAIN (30.11.2026, Verbreitete Verderbnis: four ponds, each fills its own
				-- vial Nr. 1-4; the first pond would have come back after 5 minutes). Respawning things finish
				-- their objective only with the last one, so for them nothing changes.
				local nd = 0
				for _, o in ipairs(s.q and C_QuestLog.GetQuestObjectives(s.q) or {}) do if o.finished then nd = nd + 1 end end
				if spotDoneN and nd > spotDoneN then
					local ud, uk
					for i = 2, #s.pts - 1, 2 do
						local dd = vec(pm, qx, qy, s.pts[i], s.pts[i + 1])
						if dd and dd <= USED_YD and (not ud or dd < ud) then ud, uk = dd, i / 2 end
					end
					if uk then visitedPts[uk] = math.huge end
				end
				spotDoneN = nd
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
					if qa then return end
					if facing and bb then win.arrow:SetRotation(bb - facing); win.arrow:Show() else win.arrow:Hide() end
					win.dist:SetText(fmtDist(bd))
					return
				end
			end
		end
		if qa then return end
		local m, x, y = aim(s)
		local px, py
		if m and x then px, py = playerOn(m) end
		if not px then win.arrow:Hide(); win.dist:SetText(""); return end
		if caveMode() then win.arrow:Hide(); win.dist:SetText(""); return end
		-- a later waypoint already reached (a corner cut, a point passed wider than WAYPOINT_YD): the ones before it
		-- count as done - the farthest one ahead within WAYPOINT_YD wins, the arrow never points back
		local n = pathLen(s)
		-- the minimap took a shortcut onto the way (MapRoute.lua): the waypoints before it count as passed
		local rj = ns.RouteJump
		if rj and rj.path == s.path and rj.j and math.floor(rj.j / 2) > wp and math.floor(rj.j / 2) <= n then
			wp = math.floor(rj.j / 2)
			m, x, y = aim(s)
		end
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
			if dt and dt < ARRIVE_YD and not away and not UnitIsDeadOrGhost("player") then setIndex(G.idx + 1); advance(); return end
		end
		-- a walk to a quest area: done once the player stands in it (04.12.2026: "dass er schon im Gebiet ist")
		if s.k == "travel" and not away and ns.QuestArea and not UnitIsDeadOrGhost("player") then
			local j = findAhead(function(t) return not MOVE[t.k] end, 4)
			if j and steps[j].k == "objective" and ns.QuestArea.Inside(steps[j]) then setIndex(j); advance(); return end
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
		win.dist:SetText(togo and fmtDist(togo) or "")
	end
	-- the step logic runs on a frame of its own (03.12.2026: the step is shown in the quest list, QuestList.lua -
	-- the floating window is hidden then, and a hidden frame gets no OnUpdate)
	win.driver = CreateFrame("Frame")
	win.driver:SetScript("OnUpdate", function(self, el) ns.Time("guide:update", tick, self, el) end)
	win.driver:Hide()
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

-- detours -------------------------------------------------------------------------------------------------------
-- Off the plan's way (29.11.2026: "he should see by himself how I deviate - on the way to the prison in the marsh he
-- should just say: fly to OG afterwards and take the zeppelin"): the way back to the current step - walk when it is
-- near, else from the flight point nearest to the player to the one nearest to the step (ns.TaxiNodes, Horde), or
-- first back to the step's continent.
local CONT = { [1414] = "Kalimdor", [1415] = "die Östlichen Königreiche" }
local BACK_WALK_YD = 1500

-- point (x, y) of map m on continent map cm (nil when it lies elsewhere)
local function onCont(m, x, y, cm)
	if m == cm then return x, y end
	if not (C_Map.GetWorldPosFromMapPos and C_Map.GetMapPosFromWorldPos and CreateVector2D) then return end
	local ok, cont, wp = pcall(C_Map.GetWorldPosFromMapPos, m, CreateVector2D(x, y))
	if not (ok and cont and wp) then return end
	local ok2, _, mp = pcall(C_Map.GetMapPosFromWorldPos, cont, wp, cm)
	if not (ok2 and mp) then return end
	local cx, cy = mp:GetXY()
	if cx and cx >= 0 and cx <= 1 and cy >= 0 and cy <= 1 then return cx, cy end
end

local function nearestFP(cm, x, y)
	local best, bd
	for _, n in pairs(ns.TaxiNodes or {}) do
		if n[1] == cm and not n[4]:find("^Generic") then
			local d = vec(cm, x, y, n[2], n[3])
			if d and (not bd or d < bd) then best, bd = n, d end
		end
	end
	return best
end

local function fpName(n) return (n[4]:match("^([^,]+)")) end

wayBack = function(s)
	local m = s and ((s.path and s.path[1]) or s.m)
	if not m then return nil end
	local x, y = s.x, s.y
	if s.path and s.path[2] then x, y = s.path[2], s.path[3] end
	if not x then return nil end
	for cm, contName in pairs(CONT) do
		local tx, ty = onCont(m, x, y, cm)
		if tx then
			local px, py = playerOn(cm)
			if not px then return ("Danach zurück nach %s, dann: %s"):format(contName, stepLine(s)) end
			local d = vec(cm, px, py, tx, ty)
			-- in walking range nothing to say: distance and arrow show the way (30.11.2026: "Danach zurück: <the step
			-- itself>" while walking to it was nonsense)
			if d and d < BACK_WALK_YD then return nil end
			local a, b = nearestFP(cm, px, py), nearestFP(cm, tx, ty)
			if a and b and a ~= b then
				return ("Danach: Flug %s > %s, dann: %s"):format(fpName(a), fpName(b), stepLine(s))
			end
			return nil
		end
	end
end

-- the level against the plan: only from 3 levels off, and only said, nothing else
levelHint = function()
	local pl = plannedLevel(G.idx)
	if not pl then return nil end
	local d = UnitLevel("player") - pl
	if math.abs(d) < 3 then return nil end
	return ("Du bist %d Stufen %s dem Plan – neu planen lohnt sich"):format(math.abs(d), d > 0 and "über" or "unter")
end

-- portrait -------------------------------------------------------------------------------------------------------
-- the NPC by id (plan step field nid); the client knows a creature's model only once it has its data (seen it this
-- session or cached): until then the model stays empty and is asked again on each refresh (every 2 s at most)
showPortrait = function(id)
	local pf = win and win.portrait
	if not pf then return end
	id = tonumber(id)
	if not id or dRun or (G and G.navCollapsed) then
		pf.id = nil
		-- docked without an NPC: the window takes the portrait's column - its text starts at the list's left edge
		pf:Hide()
		win:SetWidth(win.docked and WIN_W + PORTRAIT or WIN_W)
		if win.bar then win.bar:SetPoint("TOPLEFT", win, "TOPLEFT", 0, 0) end
		return
	end
	win:SetWidth(WIN_W)
	-- (the header bar over the portrait's column too)
	if win.bar then win.bar:SetPoint("TOPLEFT", win, "TOPLEFT", -PORTRAIT, 0) end
	local m = pf.model
	local empty = not (m.GetModelFileID and m:GetModelFileID())
	if pf.id ~= id or (empty and GetTime() - (pf.at or 0) > 2) then
		pf.id, pf.at = id, GetTime()
		if m.ClearModel then m:ClearModel() end
		pcall(m.SetCreature, m, id)
		if m.SetPortraitZoom then m:SetPortraitZoom(0.65) end   -- a bit further out: head and chest
		if m.SetCamDistanceScale then m:SetCamDistanceScale(1) end
	end
	pf:Show()
end

-- step icon ------------------------------------------------------------------------------------------------------
-- In front of the step's name what to do there (29.11.2026): accept / turn in the game's own gold ! / ?, the rest
-- our own icons in the same gold style (media/icons, 64x64 TGA, drawn as SVG and rendered with Edge):
-- kill a sword, loot / collect a bag, use an item its own icon (else a flask), click an object a cog, fly wings,
-- hearth the hearthstone, learn a flight point wings with a green plus, walk footprints, abandon a red X, grind
-- crossed swords.
local ICONS = "Interface\\AddOns\\m4-levelguide\\media\\icons\\"
local STEP_ICON = {
	accept = "Interface\\GossipFrame\\AvailableQuestIcon", turnin = "Interface\\GossipFrame\\ActiveQuestIcon",
	fly = ICONS .. "fly", hearth = ICONS .. "hearth", learn = ICONS .. "learn", abandon = ICONS .. "abandon",
	grind = ICONS .. "grind", travel = ICONS .. "walk",
}
local KILL_ICON, LOOT_ICON, OBJECT_ICON, USE_ICON = ICONS .. "kill", ICONS .. "loot", ICONS .. "object", ICONS .. "use"
-- (MapRoute.lua puts kill / loot / use on the mobs' nameplates too)
-- what the objective of quest q asks for: "use" (item icon), "loot", "kill", "object" - from the quest log, else from
-- the plan's mobs2 (kind 1 kill, 2 loot, 3 use) and the step's own counts
local function objectiveKind(s)
	if ns.QuestItem and inLog(s.q) then
		local id, _, icon = ns.QuestItem(s.q)
		if id and not C_QuestLog.IsComplete(s.q) then return "use", icon end
	end
	local kill, loot, obj = false, false, false
	if inLog(s.q) then
		for _, o in ipairs(C_QuestLog.GetQuestObjectives(s.q) or {}) do
			if not o.finished then
				if o.type == "monster" then kill = true elseif o.type == "item" then loot = true elseif o.type == "object" then obj = true end
			end
		end
	end
	if not (kill or loot or obj) then
		local m2 = plan and plan.mobs2
		if type(m2) == "table" then
			for i = 1, #m2 - 3, 4 do
				if m2[i + 1] == s.q then
					if m2[i + 2] == 3 then return "use" elseif m2[i + 2] == 2 then loot = true elseif m2[i + 2] == 1 then kill = true end
				end
			end
		end
	end
	if loot then return "loot" end
	if kill or (tonumber(s.kills) or 0) > 0 then return "kill" end
	if obj then return "object" end
	if (tonumber(s.gathers) or 0) > 0 then return "loot" end
	return nil
end
-- the mob a quest item drops from (30.11.2026: "for drops from a certain NPC, show the NPC too"): on a loot
-- objective, from the plan's mobs2 (kind 2) for the quest. Several drop mobs (30.11.2026: "Sind wir endlich da,
-- Yeti?" 977, the Pristine Yeti Horn drops from 7459 Ice Thistle Matriarch and 7460 Ice Thistle Patriarch) still get
-- a face: the targeted one when it is one of them, else the one with the best drop chance in plan.drops (npc, quest,
-- percent, corpses, ... - as MapRoute.lua dropChance), else the first. More than DROP_FACE_MAX mobs is an area drop
-- (e.g. 44 kinds): no face. Returns id, several (true: "Beute von X u. a."). dropMany: the current step's drop has
-- several mobs - a target change refreshes the window then (onEvent).
local DROP_FACE_MAX = 3
local dropMany = false
local function npcIdOf(unit)
	local g = UnitGUID(unit)
	if not g or (issecretvalue and issecretvalue(g)) then return nil end
	return tonumber(g:match("^%a+%-%d+%-%d+%-%d+%-%d+%-(%d+)"))
end
local function dropNpc(s)
	-- also an accept that starts with an item (plan field startItem, 02.12.2026: "Geheimnisse bewachen (startet mit
	-- einem Gegenstand)" - with which one, from whom?): the mobs that drop it (mobs2 kind 2 of the quest)
	local starts = ns.StartItemOf(s)
	if not starts and (not (s and s.k == "objective" and s.q) or objectiveKind(s) ~= "loot") then return nil end
	local m2 = plan and plan.mobs2
	if type(m2) ~= "table" then return nil end
	local ids, isDrop = {}, {}
	for i = 1, #m2 - 3, 4 do
		if m2[i + 1] == s.q and m2[i + 2] == 2 and not isDrop[m2[i]] then
			isDrop[m2[i]] = true
			ids[#ids + 1] = m2[i]
		end
	end
	if #ids == 0 or #ids > DROP_FACE_MAX then return nil end
	if #ids == 1 then return ids[1], false end
	local t = npcIdOf("target")
	if t and isDrop[t] then return t, true end
	local best, bestPct
	local d = plan.drops
	if type(d) == "table" then
		for i = 1, #d - 3, 4 do
			if d[i + 1] == s.q and isDrop[d[i]] and (tonumber(d[i + 2]) or 0) > (bestPct or 0) then
				best, bestPct = d[i], tonumber(d[i + 2])
			end
		end
	end
	return best or ids[1], true
end
-- the mob of the first open kill objective (30.11.2026: "Offene Rechnungen": first Radley, then Durgen): the plan's
-- mobs2 kill mobs (kind 1) of the quest, matched by name against the open objectives' texts; one kill mob alone
-- counts while the quest is open. Returns id, name (the name nil until the client knows it).
local function killNpc(s)
	if not (s and s.k == "objective" and s.q) or not inLog(s.q) then return nil end
	local m2 = plan and plan.mobs2
	if type(m2) ~= "table" then return nil end
	local ids = {}
	for i = 1, #m2 - 3, 4 do
		if m2[i + 1] == s.q and m2[i + 2] == 1 then ids[#ids + 1] = m2[i] end
	end
	if #ids == 0 then return nil end
	local open = false
	for _, o in ipairs(C_QuestLog.GetQuestObjectives(s.q) or {}) do
		if not o.finished and o.type == "monster" then
			open = true
			local text = type(o.text) == "string" and o.text:lower() or ""
			for _, id in ipairs(ids) do
				local nm = ns.NpcName and ns.NpcName(id)
				if nm and text:find(nm:lower(), 1, true) then return id, nm end
			end
		end
	end
	if open and #ids == 1 then return ids[1], ns.NpcName and ns.NpcName(ids[1]) end
end
stepIcon = function(s)
	if not s then return nil end
	if s.k ~= "objective" then return STEP_ICON[s.k] end
	if s.startItem or s.farm then return LOOT_ICON end
	local kind, icon = objectiveKind(s)
	if kind == "use" then return USE_ICON end   -- (the item itself only on its button, 05.12.2026)
	if kind == "loot" then return LOOT_ICON end
	if kind == "kill" then return KILL_ICON end
	if kind == "object" then return OBJECT_ICON end
	return nil
end

-- way steps: where to, in the small gold line; the big line the quest or place (29.11.2026: "zum Zielgebiet von
-- „X“" sounded odd). The planner writes "zur Abgabe von „X“", "zum Zielgebiet von „X“", "zu Flugmeister P",
-- "zu Zeppelin P (Z)", "zu <NPC> (<Quest>)" - the NPC stands in the line under it anyway.
travelText = function(n)
	local q = n:match("^zur Abgabe von „(.-)“$")
	if q then return "Laufen zur Abgabe", q end
	q = n:match("^zum Zielgebiet von „(.-)“$")
	if q then return "Laufen zum Questziel", q end
	q = n:match("^zu Flugmeister (.+)$")
	if q then return "Laufen zum Flugmeister", q end
	q = n:match("^zu Zeppelin (.+)$")
	if q then return "Laufen zum Zeppelin", q end
	local who, quest = n:match("^zu (.-) %((.+)%)$")
	if quest then return "Laufen zu " .. who, quest end
	return "Laufen", (n:gsub("^zu[mr]? ", ""))
end

-- rating ---------------------------------------------------------------------------------------------------------
-- The player rates the quest of the current step (or of the next quest step on the way): a recorder event "na"
-- npc "Bewertung:<v>:<level>" goes to the planner (planner2.load_rec -> planner2_core hard_state: gruppe / bug are
-- not planned solo any more, schwer only without mobs above the player). gruppe / bug: the quest's steps are passed
-- over at once (stateDone); kept in G.rated.
local RATINGS = {
	{ "solo", "Allein gut machbar" },
	{ "schwer", "Schwer, aber allein machbar" },
	{ "gruppe", "Allein unmachbar – Gruppe nötig" },
	{ "bug", "Verbuggt / geht nicht" },
}
local function rateQuest()
	if not steps then return nil end
	for j = G.idx, math.min(#steps, G.idx + 4) do
		local s = steps[j]
		if s and s.q and (s.k == "accept" or s.k == "objective" or s.k == "turnin") then return s.q, s.n end
		if s and not MOVE[s.k] then break end
	end
end
local rmenu
rateMenu = function(anchor)
	if rmenu and rmenu:IsShown() then rmenu:Hide(); return end
	local q, qn = rateQuest()
	if not q then return end
	if not rmenu then
		rmenu = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
		rmenu:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
			edgeSize = 14, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
		rmenu:SetBackdropColor(0, 0, 0, 0.95)
		rmenu:SetFrameStrata("DIALOG")
		rmenu:EnableMouse(true)
		rmenu.title = rmenu:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		rmenu.title:SetPoint("TOPLEFT", 12, -10); rmenu.title:SetWidth(236); rmenu.title:SetJustifyH("LEFT")
		rmenu.rows = {}
		for i, r in ipairs(RATINGS) do
			local b = CreateFrame("Button", nil, rmenu)
			b:SetSize(236, 20)
			b:SetPoint("TOPLEFT", 12, -32 - (i - 1) * 22)
			b:SetHighlightTexture("Interface/QuestFrame/UI-QuestTitleHighlight", "ADD")
			local t = b:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
			t:SetPoint("LEFT", 4, 0); t:SetText(r[2])
			b.v = r[1]
			rmenu.rows[i] = b
		end
		rmenu:SetSize(260, 40 + #RATINGS * 22)
	end
	rmenu.title:SetText(qn or ("Quest " .. q))
	for _, b in ipairs(rmenu.rows) do
		b:SetScript("OnClick", function()
			rmenu:Hide()
			ns.RateQuest(q, b.v, qn)
		end)
	end
	rmenu:ClearAllPoints()
	rmenu:SetPoint("BOTTOMRIGHT", anchor, "TOPRIGHT", 6, 4)
	rmenu:Show()
end
-- rate quest q (v: a RATINGS key) - from the rating menu and the report dialog (Report.lua, 03.12.2026: "Solo nicht
-- machbar" was missing there); "gruppe" / "bug" pass the quest over, the guide moves on when it is the step's quest
ns.RateQuest = function(q, v, qn)
	if not (q and G) then return end
	G.rated = G.rated or {}
	G.rated[q] = v
	if ns.Record then ns.Record({ e = "na", q = q, npc = ("Bewertung:%s:%d"):format(v, UnitLevel("player")) }) end
	qn = qn or C_QuestLog.GetTitleForQuestID(q) or ("Quest " .. q)
	print(("|cff34c759m4lg|r: %s bewertet – geht beim nächsten Hochladen an den Planer."):format(qn))
	if v == "gruppe" or v == "bug" then
		if C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(q) then
			print("|cff34c759m4lg|r: Der Guide überspringt sie. Brich sie im Questlog ab, dann ist der Platz frei.")
		end
		if rateQuest() == q then advance() end
	end
	if refresh then refresh() end
end

-- dungeons ------------------------------------------------------------------------------------------------------
-- In a dungeon / raid the window shows the run instead of the step (28.11.2026: "how much XP and gold it gives, as a
-- preparation for later"): XP since entering (and the share of the level), gold (looted and sold, repairs off),
-- time, XP/h. Each run is kept in M4LevelGuideDB.dungeonRuns (newest 100: name, instance id, level, start, seconds,
-- xp, money) for the planner later. Leaving for a moment (dead, out to the vendor) and coming back within 15 min
-- goes on with the same run. The step window stays when the current step itself lies in the instance.
local RUN_KEEP, RUN_GAP = 100, 900
local lastRun
local function dungeonCheck()
	local inside, kind = IsInInstance()
	if inside and (kind == "party" or kind == "raid") then
		if dRun then
			local g = GetMoney()
			if g and g > 0 then
				if (dRun.money0 or 0) == 0 then dRun.money0 = g end   -- read during the loading screen: 0
				dRun.money = g - dRun.money0
			end
			return
		end
		local name, _, _, _, _, _, _, instanceID = GetInstanceInfo()
		if lastRun and lastRun.id == instanceID and time() - (lastRun.exitAt or 0) < RUN_GAP then
			dRun, lastRun = lastRun, nil
			dRun.t0 = GetTime() - (dRun.sec or 0)
			dRun.exitAt = nil
		else
			dRun = { name = name, id = instanceID, kind = kind, lvl = UnitLevel("player"), at = date("%Y-%m-%d %H:%M:%S"),
				xp = 0, money = 0, money0 = GetMoney(), sec = 0, t0 = GetTime() }
		end
	elseif dRun then
		-- the gold is not read here: on the way out (loading screen) GetMoney() gave 0 and the run showed -49 g
		-- (29.11.2026); the last value read inside counts
		dRun.sec = GetTime() - dRun.t0
		dRun.exitAt = time()
		M4LevelGuideDB.dungeonRuns = M4LevelGuideDB.dungeonRuns or {}
		local runs = M4LevelGuideDB.dungeonRuns
		if not dRun.saved then
			dRun.saved = true
			runs[#runs + 1] = dRun
			while #runs > RUN_KEEP do table.remove(runs, 1) end
		end
		lastRun, dRun = dRun, nil
	end
end

local function coins(c)
	if not GetCoinTextureString then return tostring(c) end
	return (c < 0 and "-" or "") .. GetCoinTextureString(math.abs(c))
end

-- loot rolls (Loot.lua): for LOOT_SHOW seconds after the last roll event the dungeon view shows the newest item
-- with every player's choice and number (highest first, the winner green, passed grey) and the older items' winners
local LOOT_SHOW = 45
local ROLLKIND = { need = "Bedarf", greed = "Gier", de = "Entzaubern", pass = "Passt" }
local function fillLoot()
	if not ns.LootRolls then return false end
	local items, at = ns.LootRolls()
	if not (items and items[1]) or GetTime() - (at or 0) > LOOT_SHOW then return false end
	local e = items[1]
	local rows = {}
	for name, p in pairs(e.players) do rows[#rows + 1] = { key = name, name = p.display or name, kind = p.kind, roll = p.roll } end
	local order = { need = 1, greed = 2, de = 3, pass = 4 }
	table.sort(rows, function(a, b)
		if (a.roll ~= nil) ~= (b.roll ~= nil) then return a.roll ~= nil end
		if a.roll and b.roll and a.roll ~= b.roll then return a.roll > b.roll end
		if (order[a.kind] or 9) ~= (order[b.kind] or 9) then return (order[a.kind] or 9) < (order[b.kind] or 9) end
		return a.name < b.name
	end)
	local lines = {}
	for _, r in ipairs(rows) do
		local won = e.winner and r.key == e.winner
		local col = won and "|cff34c759" or (r.kind == "pass" and "|cff8e8e93" or "|cffffffff")
		lines[#lines + 1] = ("%s%s|r  %s%s"):format(col, r.name, ROLLKIND[r.kind] or r.kind or "",
			r.roll and ("  |cffffd100" .. r.roll .. "|r") or "")
	end
	if #lines == 0 then lines[1] = "|cff8e8e93wird gewürfelt …|r" end
	local older = {}
	for k = 2, #items do
		local o = items[k]
		older[#older + 1] = ("%s: %s"):format(o.item or "?", o.winner or (o.done and "alle passen" or "läuft"))
	end
	win.head:SetText("Loot")
	win.name:SetText(e.item or "?")
	win.who:SetText(e.done and (e.winner and ((e.winnerShown or e.winner) .. " gewinnt") or "Alle passen") or "Würfeln läuft …")
	win.objs:SetText(table.concat(lines, "\n"))
	win.next:SetText(table.concat(older, "\n"))
	win.npc:SetText(""); win.hint:SetText(""); win.timing:SetText(""); win.rest:SetText(""); win.stamp:SetText(""); win.raw:SetText(""); win.qdelta:SetText("")
	win.xp:SetText(xpLine())
	win.foot:SetText(dRun and ("%s · %s XP"):format(dRun.name or "Dungeon", groupDigits(dRun.xp)) or "")
	win.arrow:Hide(); win.dist:SetText("")
	return true
end

-- true when the window shows the dungeon run (and filled it)
local function fillDungeon()
	if not dRun then return false end
	local s = steps and steps[G.idx]
	local m = s and ((s.path and s.path[1]) or s.m)
	if m and C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player") == m then return false end
	dRun.sec = GetTime() - dRun.t0
	if fillLoot() then return true end
	local mx = UnitXPMax("player") or 0
	win.head:SetText("Dungeon")
	win.name:SetText(dRun.name or "Dungeon")
	win.who:SetText(("Stufe %d · seit %s"):format(dRun.lvl or UnitLevel("player"), fmtTime(dRun.sec)))
	local lines = {
		("|cffffffffXP|r  %s%s"):format(groupDigits(dRun.xp), mx > 0 and (" (%d%% einer Stufe)"):format(math.floor(dRun.xp / mx * 100 + 0.5)) or ""),
		("|cffffffffGold|r  %s"):format(coins(dRun.money)),
	}
	if dRun.sec >= 120 then
		lines[#lines + 1] = ("|cffffffffpro Stunde|r  %s XP · %s"):format(groupDigits(dRun.xp / dRun.sec * 3600),
			coins(math.floor(dRun.money / dRun.sec * 3600 / 100) * 100))
	end
	win.objs:SetText(table.concat(lines, "\n"))
	win.next:SetText("")
	win.npc:SetText(""); win.hint:SetText(""); win.timing:SetText(""); win.rest:SetText(""); win.stamp:SetText(""); win.raw:SetText(""); win.qdelta:SetText("")
	win.xp:SetText(xpLine())
	win.foot:SetText("")
	win.arrow:Hide(); win.dist:SetText("")
	return true
end

local fill
refresh = function()
	if not win then return end
	fill()
	relayout()
end
fill = function()
	if win.guideBtn then
		win.guideBtn:SetText(plan and ("Guide: " .. tostring(plan.name or (plan.targetLevel and ("Stufe " .. plan.targetLevel)) or "Plan")) or "Guide: –")
		win.guideBtn:Hide()   -- the guide picker is not shown (/m4lg guides lists and picks them)
	end
	if win.rateBtn then win.rateBtn:Hide() end   -- (03.12.2026: out of the navi window for now)
	if dRun or not (steps and steps[G.idx]) then showPortrait(nil) end   -- (else set with the NPC line below)
	if fillDungeon() then return end
	if not steps then
		win.head:SetText("m4-levelguide")
		win.name:SetText("Kein Plan geladen")
		win.npc:SetText('Auf der Website planen, Guide "Im Spiel aktivieren", dann /reload.')
		win.objs:SetText(""); win.next:SetText(""); win.rest:SetText(""); win.hint:SetText(""); win.timing:SetText("")
		win.who:SetText(""); win.stamp:SetText(""); win.raw:SetText(""); win.qdelta:SetText(""); win.foot:SetText("")
		win.xp:SetText(xpLine())
		win.arrow:Hide(); win.dist:SetText("")
		return
	end
	local s = steps[shownIdx()]
	if not s then
		win.head:SetText("Plan abgeschlossen")   -- (03.12.2026: was "Schritt 13/13")
		win.name:SetText(plan.kind == "dungeon" and ("Guide fertig – " .. tostring(plan.dungeon or "Dungeon") .. " kann kommen") or "Zeit für einen neuen Plan")
		win.npc:SetText(goalText() .. "Plan vom " .. planStamp())
		win.objs:SetText(""); win.next:SetText(""); win.rest:SetText(""); win.hint:SetText("")
		win.who:SetText(""); win.stamp:SetText(""); win.raw:SetText(""); win.qdelta:SetText("")
		win.xp:SetText(xpLine())
		local d = G.delta or 0
		win.foot:SetText(math.abs(d) < 60 and "Plan: im Takt geschafft"
			or (d > 0 and ("Plan: %s länger gebraucht"):format(fmtTime(d)) or ("Plan: %s schneller"):format(fmtTime(-d))))
		win.arrow:Hide(); win.dist:SetText("")
		return
	end
	-- no arrow character: the game font has none (it showed as a box)
	local qicon = stepIcon(s)
	qicon = qicon and ("|T" .. qicon .. ":16:16:0:-1|t ") or ""
	local head, name = KIND[s.k] or s.k, s.n or "?"   -- (the step number is in the debug window)
	if s.k == "travel" then
		head, name = travelText(name)
		-- walking straight to an accept / turn-in: the gold ! / ? in the small line (29.11.2026); a walk to a flight
		-- master / zeppelin keeps saying so (the NPC after the flight was named "Laufen zur Annahme")
		local n_ = steps[G.idx + 1]
		if n_ and n_.k == "accept" then head = "|TInterface\\GossipFrame\\AvailableQuestIcon:13:13:0:-1|t Laufen zur Annahme"
		elseif n_ and n_.k == "turnin" then head = "|TInterface\\GossipFrame\\ActiveQuestIcon:13:13:0:-1|t Laufen zur Abgabe" end
	end
	-- leaving a quest's cave (caveMode "out"): only "Höhle verlassen" with its own symbol - no quest, NPC or
	-- portrait (that mixed the next NPC into it); no arrow and distance either (tick)
	local cave = not pulled and not away and caveMode() == "out"
	if away and s == steps[away] and not pulled then
		head = "Zurück ins Questgebiet"
		name = (steps[G.idx] and steps[G.idx].n) or name
	end
	if pulled and s == steps[pulled] and s.k ~= "objective" then
		head = s.k == "accept" and "|TInterface\\GossipFrame\\AvailableQuestIcon:13:13:0:-1|t Gleich hier annehmen"
			or "|TInterface\\GossipFrame\\ActiveQuestIcon:13:13:0:-1|t Gleich hier abgeben"
	end
	if (s.cls or ns.IsClassQuest(s.q)) and ns.ClassTag then head = head .. "  ·  " .. ns.ClassTag() end
	win.head:SetText(head)
	-- the item line below says it (02.12.2026: "(startet mit einem Gegenstand) kann weg")
	name = name:gsub("%s*%(startet mit einem Gegenstand%)", "")
	win.name:SetText(s.k == "fly" and (qicon .. (s.from and (s.from .. " > ") or "nach ") .. (s.to or s.n or "?")) or (qicon .. ((s.q and ns.TrackerQuestTitle and ns.TrackerQuestTitle(s.q, name)) or name)))
	-- the quest's own time (Recorder.lua: online while open, accept -> objectives done) where no NPC is shown
	local qline = ""
	if false and s.q and ns.QuestTime then   -- (03.12.2026: "Quest offen seit … bitte weg")
		local sec, done, sinceAccept = ns.QuestTime(s.q)
		if sec then
			qline = done and ("Quest erledigt in %s"):format(fmtTime(sec))
				or ("Quest offen seit %s%s"):format(fmtTime(sec), sinceAccept and "" or " (Annahme vor der Messung)")
		end
	end
	-- the NPC: this step's, or - on a walk that leads straight to an accept / turn-in - that one. Not on the way to a
	-- flight master or a flight: the NPC after the flight (with portrait) looked like the one walked to (29.11.2026)
	local who, whoId = s.npc, s.nid
	if not who and s.k == "travel" then
		local n_ = steps[G.idx + 1]
		if n_ and (n_.k == "accept" or n_.k == "turnin") then who, whoId = n_.npc, n_.nid end
	end
	-- a drop: that mob, with portrait ("Beute von X"; "X u. a." when more mobs drop it; the name once the client knows it)
	dropMany = false
	if not who then
		local d, many = dropNpc(s)
		if d then
			local nm = ns.NpcName and ns.NpcName(d)
			who, whoId = "Beute von " .. (nm or "…") .. (many and " u. a." or ""), d
			dropMany = many and true or false
		end
	end
	-- a kill objective of named mobs: the one of the first open objective ("Töten: X")
	if not who then
		local k, nm = killNpc(s)
		if k then who, whoId = nm and ("Töten: " .. nm) or "Töten: …", k end
	end
	if cave then
		head, who, whoId, qline = "", nil, nil, ""
		win.name:SetText("|TInterface\\AddOns\\m4-levelguide\\media\\icons\\cave:16:16:0:-1|t Gebäude/Höhle verlassen")
	end
	win.head:SetText(head)
	win.who:SetText(who or "")
	showPortrait(who and whoId)
	win.npc:SetText(qline)
	win.stamp:SetText(("Schritt %d / %d · Plan vom %s%s"):format(G.idx, #steps, planStamp(), plan.name and (" · " .. tostring(plan.name)) or ""))
	win.raw:SetText(G.debug and ("|cffffd100Aus dem Plan (Schritt %d):|r" .. string.char(10)):format(shownIdx()) .. table.concat(ns.GuideRawLines(s), string.char(10)) or "")
	local objLines = objectiveLines(s)
	for _, l in ipairs(alsoLines(s)) do objLines[#objLines + 1] = l end
	local al = not pulled and s == steps[G.idx] and alongLine()
	if al then objLines[#objLines + 1] = al end
	win.objs:SetText(table.concat(objLines, "\n"))
	-- no next step any more (29.11.2026: "the next step confuses completely") - only the current one is shown
	win.next:SetText("")
	-- the quest's time left in the debug window (02.12.2026: not in the step window)
	local ql = not cave and questLeft()
	win.foot:SetText("")
	win.timing:SetText(ql and ("Quest noch ca. %s"):format(ql < 60 and "1 min" or fmtTime(ql)) or "")
	win.qdelta:SetText(G.debug and not cave and ns.QuestDelta() or "")
	local rest = 0
	for j = G.idx, #steps do rest = rest + (tonumber(steps[j].s) or 0) end
	local pl = plannedLevel(G.idx)
	if plan.targetLevel then
		win.rest:SetText(("Rest %s bis Stufe %s%s"):format(fmtTime(rest), tostring(plan.targetLevel),
			pl and (" · laut Plan jetzt Stufe " .. pl) or ""))
	else
		win.rest:SetText(("Rest ca. %s · %s"):format(fmtTime(rest), plan.dungeon and ("Ziel: Eingang " .. plan.dungeon) or (plan.name or "Ziel")))
	end
	win.xp:SetText(xpLine())
	-- a detour: no warning, just the way back into the plan (29.11.2026) - only when it needs a flight or another
	-- continent; in walking range the window's distance says enough
	local back = offSince and GetTime() - offSince > 20 and wayBack(s)
	if naHint and naStep == G.idx then
		win.hint:SetText(naHint)
	elseif back then
		win.hint:SetText("|cffd8c9a3" .. back .. "|r")
	elseif levelHint() then
		win.hint:SetText("|cff8e8e93" .. levelHint() .. "|r")
	elseif hold then
		win.hint:SetText("|cffaaaaaa(von Hand zurück – > geht weiter)|r")
	else
		win.hint:SetText("")
	end
end

-- Where the step is shown (03.12.2026: "das Navi sauber nativ mit dem Questlog einbauen"): in the quest list under
-- the minimap (QuestList.lua, as its "Jetzt" entry, from ns.GuideView); the floating window only with the setting
-- navWindow (default on, docked over the list), or when the quest list is off. G.shown is the guide being on; the window's texts are filled either way
-- (the quest list reads them).
-- 03.12.2026 (Tobias: "mach es so wie vorher, aber halt über dem Questlog"): the window again by default (setting
-- navWindow), docked on top of the quest list - its bottom right on the list's top right, not movable then; free
-- (its saved place) when the quest list is off
local function floating()
	if not ns.Setting then return true end
	return ns.Setting("navWindow") ~= false or ns.Setting("questList") == false
end
ns.GuideNavShown = function() return win and win:IsShown() and true or false end   -- (the list then leaves out its "Jetzt")
ns.GuideDock = function()
	if not win then return end
	local ql = _G.M4LGQuestList
	local docked = ql and ql:IsShown() and ns.Setting and ns.Setting("questList") ~= false
	win:ClearAllPoints()
	win.docked = docked and true or false
	if docked then
		-- (the quest list places the stack: the window at its top, the list under it - QuestList.lua stack)
		-- (dragging it moves the whole stack: QuestList.lua StackDragStart / Stop)
		win.ownDrag = win.ownDrag or { win:GetScript("OnDragStart"), win:GetScript("OnDragStop") }
		win:SetMovable(true); win:RegisterForDrag("LeftButton")
		if ns.StackDragStart then
			win:SetScript("OnDragStart", function() ns.StackDragStart() end)
			win:SetScript("OnDragStop", function() ns.StackDragStop() end)
		end
		if ns.QuestListStack then ns.QuestListStack() else win:SetPoint("BOTTOMRIGHT", ql, "TOPRIGHT", 0, 4) end
	else
		local pt = G.point
		if pt then win:SetPoint(pt[1], UIParent, pt[2], pt[3], pt[4]) else win:SetPoint("RIGHT", UIParent, "RIGHT", -80, -200) end
		win:SetMovable(true); win:RegisterForDrag("LeftButton")
		if win.ownDrag then win:SetScript("OnDragStart", win.ownDrag[1]); win:SetScript("OnDragStop", win.ownDrag[2]) end
		if ns.QuestListStack then ns.QuestListStack() end
	end
end
local function show(on)
	G.shown = on
	if on then
		if not win then build() end
		win.driver:Show()
		win:SetShown(floating())
		if floating() then ns.GuideDock(); C_Timer.After(0.5, ns.GuideDock) end   -- (the quest list may be built a moment later)
		refresh()
	elseif win then
		win.driver:Hide()
		win:Hide()
	end
	if ns.Fire then ns.Fire("guideview") end
end
if ns.On then
	ns.On("settings", function(key)
		if (key == "navWindow" or key == "questList") and G and G.shown then show(true) end
	end)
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
	if type(data) ~= "table" then return out end
	local me = UnitName("player")
	local function add(g)
		if type(g) ~= "table" or type(g.steps) ~= "table" or #g.steps == 0 or not g.id then return end
		-- the data addon holds the plans of every character played lately: only the logged-in one's count
		local pc = type(g.char) == "string" and g.char:match("([^-]+)$")
		if pc and me and pc ~= me then return end
		out[#out + 1] = g
	end
	local function addPlan(p)
		if type(p) ~= "table" then return end
		add(p)
		if type(p.guides) == "table" then for _, g in ipairs(p.guides) do add(g) end end
	end
	-- plan: the character the app saw last; plans: the others (companion from 30.11.2026)
	addPlan(data.plan)
	if type(data.plans) == "table" then
		for _, p in pairs(data.plans) do addPlan(p) end
	end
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
	if byHand then
		CS.sel, CS.selNewest = g.id, nil
		for _, o in ipairs(guides or {}) do
			if not CS.selNewest or tostring(o.createdAt or o.id) > tostring(CS.selNewestAt or "") then
				CS.selNewest, CS.selNewestAt = o.id, tostring(o.createdAt or o.id)
			end
		end
		CS.selNewestAt = nil
	end
	plan, steps = g, g.steps
	G.idx = math.max(1, math.min(tonumber(G.idx) or 1, #steps + 1))
	hold, offSince, naHint, naStep, visitedFor, spotDoneN = false, nil, nil, nil, nil, nil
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
		menu = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
		menu:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
			edgeSize = 14, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
		menu:SetBackdropColor(0, 0, 0, 0.95)
		menu:SetFrameStrata("DIALOG")
		menu:EnableMouse(true)
		menu.rows = {}
	end
	menu:ClearAllPoints()
	local ql = _G.M4LGQuestList
	if not win:IsShown() and ql and ql:IsShown() then
		menu:SetPoint("TOPRIGHT", ql, "TOPLEFT", -4, 0)
	else
		menu:SetPoint("BOTTOMLEFT", win.guideBtn, "TOPLEFT", -4, 2)
	end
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

-- the game's fonts (Friz Quadrata) have no glyphs for arrows and some symbols and draw a box instead
-- (28.11.2026: guide name "Stufe 54 → 60"); the texts from the companion are cleaned once when loading
local GLYPH = { ["→"] = "-", ["⇒"] = "-", ["➜"] = "-", ["➔"] = "-", ["←"] = "<-", ["↔"] = "<->",
	["≈"] = "ca. ", ["≤"] = "<=", ["≥"] = ">=", ["✓"] = "ok", ["✔"] = "ok", ["✗"] = "x", ["…"] = "..." }
local function cleanText(t, seen)
	seen = seen or {}
	if seen[t] then return end
	seen[t] = true
	for k, v in pairs(t) do
		if type(v) == "string" and v:find("[\226-\244]") then
			for from, to in pairs(GLYPH) do v = v:gsub(from, to) end
			t[k] = v
		elseif type(v) == "table" then
			cleanText(v, seen)
		end
	end
end

-- start --------------------------------------------------------------------------------------------------------
local dungeonTicker
local function load()
	quietUntil = GetTime() + 5   -- steps already done are passed over now: no sound for them
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.guide = M4LevelGuideDB.guide or {}
	G = M4LevelGuideDB.guide
	local key = (M4LG_CharKey and M4LG_CharKey()) or UnitName("player") or "?"
	G.chars = G.chars or {}
	if not G.chars[key] then
		G.chars[key] = {}
		-- kept for the whole account before: they belong to the character of the plan shown then
		if G.planId and tostring(G.planId):sub(-#key - 1) == "-" .. key then
			G.chars[key].held, G.chars[key].dropped = G.held, G.dropped
			G.chars[key].sel, G.chars[key].selNewest, G.chars[key].selNewestAt = G.sel, G.selNewest, G.selNewestAt
			G.held, G.dropped, G.sel, G.selNewest, G.selNewestAt = nil, nil, nil, nil, nil
		end
	end
	CS = G.chars[key]
	guides = collect(M4LevelGuideData)
	-- of each kind only the newest: every plan made on the website stays active there, so four "Stufe 54 - 60" piled
	-- up in the list and the window kept the oldest (28.11.2026); dungeon / goal guides keep their own newest
	local newestOf, keep = {}, {}
	local function at(g) return tostring(g.createdAt or g.id) end
	for _, g in ipairs(guides) do
		local k = g.kind or "level"
		if not newestOf[k] or at(g) > at(newestOf[k]) then newestOf[k] = g end
	end
	for _, g in ipairs(guides) do if newestOf[g.kind or "level"] == g then keep[#keep + 1] = g end end
	-- deleted by the player (04.12.2026: "man hat keine Möglichkeit, den Plan zu löschen" - PlanView "Plan löschen"):
	-- this character's list leaves it out; a newer plan from the website shows as usual
	guides = {}
	for _, g in ipairs(keep) do if not (CS.removed and CS.removed[g.id]) then guides[#guides + 1] = g end end
	cleanText(guides)
	-- the planner's "(unterwegs: ca. 1 Mobs um Stufe 55 mitnehmen (+250 XP, ca. 0 min))" on way steps is cut off and
	-- confuses (29.11.2026): left out of the step names
	for _, g in ipairs(guides) do
		for _, s in ipairs(g.steps) do
			if type(s.n) == "string" then s.n = s.n:gsub("%s*%(unterwegs:.*$", "") end
		end
	end
	plan, steps = nil, nil
	-- the newest guide (the plan just made on the website); a guide picked by hand (/m4lg guides <n>) holds only
	-- until a newer one comes (28.11.2026: with the guide button gone the pick of 19:49 stuck and three newer plans
	-- never showed)
	local newest
	for _, g in ipairs(guides) do
		if not newest or tostring(g.createdAt or g.id) > tostring(newest.createdAt or newest.id) then newest = g end
	end
	local pick
	if CS.sel and newest and CS.selNewest == newest.id then
		for _, g in ipairs(guides) do if g.id == CS.sel then pick = g end end
	end
	if not pick then CS.sel, CS.selNewest = nil, nil end
	pick = pick or newest
	if pick then
		if G.shown == nil then G.shown = true end
		selectGuide(pick)
	end
	-- the dungeon run: checked every 2 s (and the window with it while one goes on)
	if not dungeonTicker then
		dungeonTicker = C_Timer.NewTicker(2, function()
			pcall(dungeonCheck)
			if dRun and win and G.shown and refresh then pcall(refresh) end
		end)
		pcall(dungeonCheck)
	end
	-- shown also without a plan: "no plan loaded" with what to do (28.11.2026: a /reload while the companion was
	-- writing the new plan found none and the window just vanished)
	if G.shown ~= false then show(true) end
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("ZONE_CHANGED_NEW_AREA")
f:RegisterEvent("QUEST_ACCEPTED")
f:RegisterEvent("QUEST_TURNED_IN")
f:RegisterEvent("QUEST_LOG_UPDATE")
f:RegisterEvent("GOSSIP_SHOW")
f:RegisterEvent("QUEST_GREETING")
f:RegisterEvent("QUEST_PROGRESS")
f:RegisterEvent("PLAYER_TARGET_CHANGED")
f:RegisterEvent("UPDATE_MOUSEOVER_UNIT")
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
	elseif ev == "PLAYER_TARGET_CHANGED" then
		pcall(onUnitSeen, "target")
		-- a drop of several mobs: the targeted one becomes the face (dropNpc)
		if dropMany and refresh and win and G.shown then refresh() end
	elseif ev == "ZONE_CHANGED_NEW_AREA" then
		if steps and G then C_Timer.After(1, function() pcall(followAhead) end) end
	elseif ev == "UPDATE_MOUSEOVER_UNIT" then
		pcall(onUnitSeen, "mouseover")
	elseif ev == "QUEST_PROGRESS" then
		onProgress()
	end
end
f:SetScript("OnEvent", function(...) ns.Time("guide:event", onEvent, ...) end)
if ns.On then
	ns.On("landed", function(from, to) if steps then onLanded(from, to) end end)
	ns.On("hearth", function() if steps then onHearth() end end)
	ns.On("taximap", function() if steps then onTaxiMap() end end)
	ns.On("lootroll", function() if dRun and win and G and G.shown and refresh then refresh() end end)
end

-- for the quest list (QuestList.lua): the step as the window shows it - its texts (with the game's colour codes and
-- icons), the quest, whether it can be rated; nil while the guide is off or shows its floating window. ns.GuideNav: the window's buttons.
ns.GuideView = function()
	-- (the floating window shown: the step is there, the list keeps its quest row)
	if not (win and G and G.shown) or win:IsShown() then return nil end
	local s = steps and steps[shownIdx()]
	return {
		head = win.head:GetText() or "", name = win.name:GetText() or "", who = win.who:GetText() or "",
		objs = win.objs:GetText() or "", npc = win.npc:GetText() or "", hint = win.hint:GetText() or "",
		dist = win.dist:GetText() or "", rate = (win.rateBtn and win.rateBtn:IsShown()) and true or false,
		q = s and s.q, stepping = steps ~= nil and not dRun,
		-- the NPC whose portrait the window would show (giver / turn-in NPC / the mob of the objective), nil for none
		pid = (win.portrait and win.portrait:IsShown() and win.portrait.id) or nil,
	}
end
-- just the distance (read every few frames by the quest list)
ns.GuideDist = function() return win and win.dist:GetText() or "" end
ns.GuideNav = {
	next = function() if steps then setIndex(G.idx + 1, "skip") end end,
	prev = function() if steps then setIndex(G.idx - 1, "back") end end,
	rate = function(anchor) rateMenu(anchor) end,
}

-- for the map route (MapRoute.lua): the plan's steps and the current step
ns.GuideState = function() return steps, G and shownIdx(), plan and plan.id end
-- class quests (04.12.2026: the plan marks them with cls = true, CONTRACT section 2): the planner plans them as a must
-- (totems, poisons, abilities), so they are marked - the class symbol and "Klassenquest" in the class colour
do
	-- (no locals here: Guide.lua is at Lua's 200 locals - 04.12.2026 two more stopped the whole file from loading)
	ns.classSet = { set = {} }
	ns.IsClassQuest = function(q)
		if not (q and steps) then return false end
		local cs = ns.classSet
		if cs.of ~= steps then
			cs.of, cs.set = steps, {}
			for _, s in ipairs(steps) do if s.cls and s.q then cs.set[s.q] = true end end
		end
		return cs.set[q] or false
	end
	-- the class symbol as a text icon (size in px)
	ns.ClassIcon = function(size)
		local _, cls = UnitClass("player")
		local tc = cls and rawget(_G, "CLASS_ICON_TCOORDS") and CLASS_ICON_TCOORDS[cls]
		if not tc then return "" end
		size = size or 14
		return ("|TInterface/WorldStateFrame/Icons-Classes:%d:%d:0:0:256:256:%d:%d:%d:%d|t"):format(size, size,
			tc[1] * 256, tc[2] * 256, tc[3] * 256, tc[4] * 256)
	end
	ns.ClassTag = function()
		local _, cls = UnitClass("player")
		local c = cls and RAID_CLASS_COLORS and RAID_CLASS_COLORS[cls]
		local hex = c and ("%02x%02x%02x"):format(c.r * 255, c.g * 255, c.b * 255) or "ffd100"
		return ns.ClassIcon(13) .. " |cff" .. hex .. "Klassenquest|r"
	end
end
-- the guide shown (MapRoute.lua: its mobs and drop chances for the nameplates)
ns.CurrentPlan = function() return plan end
-- for the plan window (PlanView.lua) and the minimap button (Minimap.lua)
ns.GuideAPI = {
	stepLine = function(s) return stepLine(s) end,
	fmtTime = function(sec) return fmtTime(sec) end,
	objectiveLines = function(s) return objectiveLines(s) end,
	plannedLevel = function(i) return plannedLevel(i) end,
	-- go to step i by hand (from the plan window): like > / <, a step back holds the guide there
	jump = function(i)
		if not (steps and G) then return end
		setIndex(i, i < G.idx and "back" or "skip")
		show(true)
	end,
	toggle = function() if G then show(not G.shown) end end,
	-- delete the plan shown (for this character): the window says "Kein Plan geladen" until a new one comes
	removePlan = function()
		if not (plan and CS) then return end
		CS.removed = CS.removed or {}
		CS.removed[plan.id] = true
		if ns.QuestArea then ns.QuestArea.cur = nil end
		load()
		if refresh then refresh() end
		if ns.Fire then ns.Fire("guide") end
	end,
}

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
	elseif cmd == "debug" then
		G.debug = not G.debug or nil
		show(true)
		print("|cff34c759m4lg|r: Debug-Fenster (Zeiten, Rest, XP/h) " .. (G.debug and "an" or "aus"))
	end
end
