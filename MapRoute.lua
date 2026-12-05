-- m4-levelguide map route (read-only, no game actions): the plan's next steps on the world map.
-- Walking paths of the plan (travel gold, objective loops blue) as lines, every place to go (accept yellow,
-- turn-in green, objective blue, flight point / hearth white) as a numbered dot; dots at the same spot share one
-- label ("12-15"). The current step is bright and larger, later steps fade. Flights and hearthstones break the
-- line (the next leg starts where they land). "/m4lg karte" switches it on and off (M4LevelGuideDB.noMapRoute).
--
-- Drawn like Questie's NPC paths: plain textures bent into quads with vertex offsets (this client has no Line
-- objects), on the map canvas at a fixed frame level just under Questie's icons. Redrawn only when the map, its
-- size, the zoom or the current step changed.

local ADDON, ns = ...

local AHEAD, MAX_QUADS = 40, 2500           -- steps drawn after the current one, line pieces at most
-- how far the player is along the shown way (03.12.2026, Tobias: the way is drawn from the player, not from where the
-- step before ended - loops one does not walk were drawn): the index into the way's path of the point the player
-- last came near; it only moves forward. Minimap and world map draw the way from the player to that point on.
local prog = { path = nil, j = 2, draw = 2 }
-- the straight line from the player to the way is no way, only a hint (03.12.2026: "die Linie sollte blau sein,
-- damit man erkennt, dass das nur eine Hilfe ist - Luftlinie, kennt kein Terrain"): drawn blue
local AIR = { 0.35, 0.75, 1 }
local AIR_THIN = 0.35   -- its width against the way's (much thinner)   -- draw: where the drawn way starts (j, or the nearest point when far)
local PROG_NEAR, PROG_AHEAD = 35, 80   -- yards to a path point that count as there; path points looked at ahead
local FRAME_LEVEL = 2014                     -- Questie: paths 2015, icons from 2016 on
local COLOR = {
	-- objectives white like the later walks (04.12.2026: "das Blau ist zu heftig, mach es weiß - sonst wirkt es aktiv")
	travel = { 1, 0.78, 0.2 }, objective = { 0.86, 0.88, 0.94 },
	accept = { 1, 0.85, 0 }, turnin = { 0.25, 1, 0.4 }, learn = { 1, 1, 1 }, hearth = { 1, 1, 1 },
}
-- the walks of later steps: silver, the current one gold (30.11.2026: "das sollten zwei farben sein" - thick and
-- thin gold alone did not tell them apart)
local LATER_WAY = { 0.86, 0.88, 0.94 }
-- the quest area the player left (Guide.lua: "Zurück ins Questgebiet") is drawn red instead of blue
local AWAY_COLOR = { 1, 0.25, 0.2 }
-- the areas of the "Hier auch" quests (Guide.lua ns.alsoSteps): light orange (04.12.2026)
local ALSO_COLOR = { 1, 0.66, 0.35 }
local function stepColor(s, i)
	if ns.GuideAway and i and ns.GuideAway() == i then return AWAY_COLOR end
	return COLOR[s.k]
end
local UL, LL = UPPER_LEFT_VERTEX or 1, LOWER_LEFT_VERTEX or 2
-- soft lines (04.12.2026: "wie original, geglättet und mit Glow, nicht so pixelig"): white across the line with soft
-- edges, and a wide faint glow under it (media/*.tga, white with alpha across the line)
local SOFT, GLOW = "Interface/AddOns/m4-levelguide/media/line_soft", "Interface/AddOns/m4-levelguide/media/line_glow"
local UR, LR = UPPER_RIGHT_VERTEX or 3, LOWER_RIGHT_VERTEX or 4

local overlay, W, H, scale, shownMap
local quads, dots, labels = {}, {}, {}
local nQuad, nDot = 0, 0
-- later turn-ins: a clock on the game's "?" (see laterTurnins); its own layer above Questie's icons
local CLOCK_LEVEL = 3000
local CLOCK_ICON = "Interface\\AddOns\\m4-levelguide\\media\\icons\\clock"
local CLOCK_COLOR = { 0.62, 0.75, 0.88 }
local clockLayer
local clocks, nClock = {}, 0

-- map to map ---------------------------------------------------------------------------------------------------
-- Maps are axis aligned: a step's map position goes onto the shown map by x' = ax*x + bx, y' = ay*y + by, found
-- once per map pair from two points through world coordinates. false: not on the shown map's continent.
local transforms = {}
local function transform(from, to)
	if from == to then return 1, 0, 1, 0 end
	local key = from * 100000 + to
	local t = transforms[key]
	if t == nil then
		t = false
		if C_Map.GetWorldPosFromMapPos and C_Map.GetMapPosFromWorldPos and CreateVector2D then
			local function onShown(u)
				local ok, cont, wpos = pcall(C_Map.GetWorldPosFromMapPos, from, CreateVector2D(u, u))
				if not (ok and cont and wpos) then return end
				local ok2, _, mp = pcall(C_Map.GetMapPosFromWorldPos, cont, wpos, to)
				if ok2 and mp then return mp:GetXY() end
			end
			local x0, y0 = onShown(0.25)
			local x1, y1 = onShown(0.75)
			if x0 and x1 and x1 ~= x0 and y1 ~= y0 then
				local ax, ay = (x1 - x0) / 0.5, (y1 - y0) / 0.5
				t = { ax, x0 - ax * 0.25, ay, y0 - ay * 0.25 }
			end
		end
		transforms[key] = t
	end
	if t then return t[1], t[2], t[3], t[4] end
end

-- canvas units, y down; nil when off the shown map
local function canvasXY(m, x, y)
	local ax, bx, ay, by = transform(m, shownMap)
	if not ax then return end
	local u, v = ax * x + bx, ay * y + by
	if u < -0.05 or u > 1.05 or v < -0.05 or v > 1.05 then return end
	return u * W, v * H
end

-- drawing ------------------------------------------------------------------------------------------------------
local function quad(x1, y1, x2, y2, half, c, a, tex)
	local dx, dy = x2 - x1, y2 - y1
	local len = math.sqrt(dx * dx + dy * dy)
	if len < 0.01 or nQuad >= MAX_QUADS then return end
	nQuad = nQuad + 1
	local t = quads[nQuad]
	if not t then
		t = overlay:CreateTexture(nil, "ARTWORK")
		t:SetTexture("Interface\\BUTTONS\\WHITE8X8")
		quads[nQuad] = t
	end
	local nx, ny = -dy / len * half, dx / len * half
	local slx, sly, srx, sry = x1 + nx, y1 + ny, x1 - nx, y1 - ny
	local elx, ely, erx, ery = x2 + nx, y2 + ny, x2 - nx, y2 - ny
	local minX, maxX = math.min(slx, srx, elx, erx), math.max(slx, srx, elx, erx)
	local minY, maxY = math.min(sly, sry, ely, ery), math.max(sly, sry, ely, ery)
	t:ClearAllPoints()
	t:SetPoint("TOPLEFT", overlay, "TOPLEFT", minX, -minY)
	t:SetPoint("BOTTOMRIGHT", overlay, "TOPLEFT", maxX, -maxY)
	t:SetVertexOffset(UL, slx - minX, minY - sly)
	t:SetVertexOffset(UR, elx - maxX, minY - ely)
	t:SetVertexOffset(LL, srx - minX, maxY - sry)
	t:SetVertexOffset(LR, erx - maxX, maxY - ery)
	t:SetTexture(tex or "Interface/BUTTONS/WHITE8X8")
	t:SetVertexColor(c[1], c[2], c[3], a)
	t:Show()
end

-- a filled triangle (a quad with two corners on one point), from the same pool as the lines
local function tri(ax, ay, bx, by, cx, cy, c, a)
	if nQuad >= MAX_QUADS then return end
	nQuad = nQuad + 1
	local t = quads[nQuad]
	if not t then
		t = overlay:CreateTexture(nil, "ARTWORK")
		t:SetTexture("Interface/BUTTONS/WHITE8X8")
		quads[nQuad] = t
	end
	local minX, maxX = math.min(ax, bx, cx), math.max(ax, bx, cx)
	local minY, maxY = math.min(ay, by, cy), math.max(ay, by, cy)
	if maxX - minX < 0.01 or maxY - minY < 0.01 then nQuad = nQuad - 1 return end
	t:ClearAllPoints()
	t:SetPoint("TOPLEFT", overlay, "TOPLEFT", minX, -minY)
	t:SetPoint("BOTTOMRIGHT", overlay, "TOPLEFT", maxX, -maxY)
	t:SetVertexOffset(UL, ax - minX, minY - ay)
	t:SetVertexOffset(UR, bx - maxX, minY - by)
	t:SetVertexOffset(LL, cx - minX, maxY - cy)
	t:SetVertexOffset(LR, cx - maxX, maxY - cy)
	t:SetTexture("Interface/BUTTONS/WHITE8X8")
	t:SetVertexColor(c[1], c[2], c[3], a)
	t:Show()
end

-- a step's path as a line; points closer than `gap` canvas units are merged (the plan's paths are dense)
-- The current walk (gold) and later walks (silver) must not lie on top of each other (02.12.2026: "weiß und gelb
-- dürfen nicht überlappen" - a later walk back along the same road covered the gold one). The gold pieces are kept
-- as sample points in a grid (cell = the distance that counts as on top); a silver piece whose ends and middle all
-- lie near gold is left out.
local Overlap = {}
Overlap.__index = Overlap
local function newOverlap(tol) return setmetatable({ tol = tol, cells = {} }, Overlap) end
function Overlap:add(x1, y1, x2, y2)
	local tol = self.tol
	local len = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
	local n = math.max(1, math.ceil(len / (tol * 0.5)))
	for k = 0, n do
		local x, y = x1 + (x2 - x1) * k / n, y1 + (y2 - y1) * k / n
		local key = math.floor(x / tol) .. ":" .. math.floor(y / tol)
		local c = self.cells[key]
		if not c then c = {}; self.cells[key] = c end
		c[#c + 1] = x; c[#c + 1] = y
	end
end
function Overlap:near(x, y)
	local tol = self.tol
	local cx, cy = math.floor(x / tol), math.floor(y / tol)
	for i = cx - 1, cx + 1 do
		for j = cy - 1, cy + 1 do
			local c = self.cells[i .. ":" .. j]
			if c then
				for k = 1, #c - 1, 2 do
					if (c[k] - x) ^ 2 + (c[k + 1] - y) ^ 2 <= tol * tol then return true end
				end
			end
		end
	end
	return false
end
function Overlap:covers(x1, y1, x2, y2)
	return self:near(x1, y1) and self:near(x2, y2) and self:near((x1 + x2) / 2, (y1 + y2) / 2)
end

-- record: an Overlap to put the drawn pieces into; avoid: one whose pieces are not drawn over
local function polyline(path, half, c, a, gap, record, avoid)
	local m = path[1]
	local px, py
	for i = 2, #path - 1, 2 do
		local x, y = canvasXY(m, path[i], path[i + 1])
		if x then
			if not px then
				px, py = x, y
			else
				local dx, dy = x - px, y - py
				if dx * dx + dy * dy >= gap * gap or i >= #path - 2 then
					if not (avoid and avoid:covers(px, py, x, y)) then quad(px, py, x, y, half, c, a) end
					if record then record:add(px, py, x, y) end
					px, py = x, y
				end
			end
		else
			px, py = nil, nil
		end
	end
end

-- places: the game's own symbols (yellow ! accept, yellow ? turn in, flight master, hearthstone), objectives a
-- blue dot. The mouse shows what happens there (step, quest, NPC); clicks go through to the map.
-- An objective step's planned loop is worth drawing for collecting (items, objects to use): the loop leads past
-- the places. For pure kill quests the game's own quest areas show it better. The plan does not say which kind it
-- is, so the quest log decides: a loop is drawn when the quest is in the log and one of its open objectives is
-- not "kill a monster". Not in the log yet: no loop.
local function showLoop(s)
	if s.k ~= "objective" then return true end
	-- the website says what kind of work it is (t: kill / gather / mixed); the quest log only as a fallback
	if s.t then return s.t ~= "kill" end
	if not (s.q and C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(s.q)) then return false end
	for _, o in ipairs(C_QuestLog.GetQuestObjectives(s.q) or {}) do
		if not o.finished and o.type and o.type ~= "monster" then return true end
	end
	return false
end

local CIRCLE = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
local ICON = {
	accept = "Interface\\GossipFrame\\AvailableQuestIcon", turnin = "Interface\\GossipFrame\\ActiveQuestIcon",
	learn = "Interface\\GossipFrame\\TaxiGossipIcon", hearth = "Interface\\Icons\\INV_Misc_Rune_01",
}
local KIND_TEXT = { accept = "Annehmen", turnin = "Abgeben", objective = "Questziel", learn = "Flugpunkt lernen",
	hearth = "Ruhestein", travel = "Laufen" }

-- "[12] " before a quest's name (04.12.2026: "beim Drüberfahren bitte auch das Level in eckigen Klammern"): the
-- quest's own level (quest log, else the game's quest data), else the level the plan expects the player at
local function questLevel(q, planned)
	local l
	if q and C_QuestLog then
		local idx = C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(q)
		local info = idx and C_QuestLog.GetInfo and C_QuestLog.GetInfo(idx)
		l = info and info.level
		if (not l or l <= 0) and C_QuestLog.GetQuestDifficultyLevel then l = C_QuestLog.GetQuestDifficultyLevel(q) end
	end
	if not l or l <= 0 then l = planned end
	return l and l > 0 and ("[" .. l .. "] ") or ""
end

local function markerTooltip(self)
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	for k, s in ipairs(self.entries or {}) do
		local c = COLOR[s.k] or { 1, 1, 1 }
		GameTooltip:AddLine(("Schritt %d: %s"):format(s.i, KIND_TEXT[s.k] or s.k), c[1], c[2], c[3])
		GameTooltip:AddLine((s.q and questLevel(s.q, s.lvl) or "") .. (s.n or "?") .. (s.npc and (" – " .. s.npc) or ""), 1, 1, 1, true)
		if s.cls and ns.ClassTag then GameTooltip:AddLine(ns.ClassTag()) end
		if k >= 8 then break end
	end
	GameTooltip:Show()
end

local function dot(i)
	local d = dots[i]
	if not d then
		d = CreateFrame("Frame", nil, overlay)
		d.glow = d:CreateTexture(nil, "BACKGROUND")
		d.glow:SetTexture(CIRCLE)
		d.glow:SetPoint("CENTER")
		d.icon = d:CreateTexture(nil, "ARTWORK")
		d.icon:SetAllPoints()
		if d.SetMouseMotionEnabled then
			d:SetMouseMotionEnabled(true)
			if d.SetMouseClickEnabled then d:SetMouseClickEnabled(false) end
		else
			d:EnableMouse(true)
		end
		d:SetScript("OnEnter", markerTooltip)
		d:SetScript("OnLeave", function() GameTooltip:Hide() end)
		dots[i] = d
	end
	return d
end

local function hideFrom(list, n)
	for i = n, #list do list[i]:Hide() end
end

-- later turn-ins ---------------------------------------------------------------------------------------------
-- A finished quest whose turn-in the plan does later (30.11.2026: walked past Donova Snowden with "Geheimnisvoller
-- Glibber" done, the plan turns it in some 240 steps later, when the player is back there for "Sonderbare Quellen"
-- anyway): the game shows its yellow "?" at the NPC all the same, and every player reads that as "hand it in now".
-- A clock on that spot says "the plan does this later"; the mouse tells at which step and in about how long.
-- Handing it in anyway is fine: the guide pulls a finished turn-in forward near the NPC and passes it over later.
-- Left out is only the next stop: the current step, or the first place after the walk, with the NPC's other
-- accepts / turn-ins right there. Everything later gets the clock, also within the drawn route (30.11.2026: "Ein
-- Cousin in der Ferne" 40 steps ahead had none - the route's own symbol lay hidden under the game's "?").
local function questReady(q)
	if not (C_QuestLog.GetLogIndexForQuestID and C_QuestLog.GetLogIndexForQuestID(q)) then return false end
	if C_QuestLog.IsComplete(q) then return true end
	local objs = C_QuestLog.GetQuestObjectives(q)
	if not objs or #objs == 0 then return false end
	for _, o in ipairs(objs) do if not o.finished then return false end end
	return true
end

local function clockTooltip(self)
	GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
	GameTooltip:AddLine("Später abgeben", CLOCK_COLOR[1], CLOCK_COLOR[2], CLOCK_COLOR[3])
	for k, e in ipairs(self.entries or {}) do
		GameTooltip:AddLine(("%s – Schritt %d%s"):format(e.title, e.i, e.inText and (", in ca. " .. e.inText) or ""),
			1, 1, 1, true)
		if k >= 6 then break end
	end
	local npc = self.entries and self.entries[1] and self.entries[1].npc
	GameTooltip:AddLine(("Der Plan gibt sie später ab, wenn du ohnehin %s bist. Jetzt abgeben geht auch – "
		.. "der Guide hakt den Schritt dann ab."):format(npc and ("bei " .. npc) or "hier"), 0.7, 0.7, 0.7, true)
	GameTooltip:Show()
end

local function clock(i)
	local c = clocks[i]
	if not c then
		c = CreateFrame("Frame", nil, clockLayer)
		c.icon = c:CreateTexture(nil, "ARTWORK")
		c.icon:SetAllPoints()
		c.icon:SetTexture(CLOCK_ICON)
		if c.SetMouseMotionEnabled then
			c:SetMouseMotionEnabled(true)
			if c.SetMouseClickEnabled then c:SetMouseClickEnabled(false) end
		else
			c:EnableMouse(true)
		end
		c:SetScript("OnEnter", clockTooltip)
		c:SetScript("OnLeave", function() GameTooltip:Hide() end)
		clocks[i] = c
	end
	return c
end

-- every finished quest in the log whose turn-in comes after the drawn route: one clock per NPC spot
local function laterTurnins(steps, idx)
	local fmt = ns.GuideAPI and ns.GuideAPI.fmtTime
	local size, off = 15 / scale, 9 / scale
	-- the next stop: walks up to the first place, then that NPC's accepts / turn-ins in a row
	local nextStop, k = {}, idx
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
	local groups, seen, secs = {}, {}, 0
	for j = idx, #steps do
		local s = steps[j]
		if not nextStop[j] and s.k == "turnin" and s.q and not seen[s.q] and s.m and s.x then
			seen[s.q] = true
			if questReady(s.q) then
				local x, y = canvasXY(s.m, s.x, s.y)
				if x then
					local g
					for _, o in ipairs(groups) do
						if (o.x - x) ^ 2 + (o.y - y) ^ 2 < (size * 1.2) ^ 2 then g = o break end
					end
					if not g then g = { x = x, y = y, entries = {} }; groups[#groups + 1] = g end
					local title = C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(s.q) or s.n or "?"
					g.entries[#g.entries + 1] = { i = j, title = questLevel(s.q, s.lvl) .. title, npc = s.npc,
						inText = (fmt and secs > 0) and fmt(secs) or nil }
				end
			end
		elseif s.k == "turnin" and s.q then
			seen[s.q] = true   -- turned in at the next stop (or by an earlier step)
		end
		secs = secs + (tonumber(s.s) or 0)
	end
	for _, g in ipairs(groups) do
		nClock = nClock + 1
		local c = clock(nClock)
		c:SetSize(size, size)
		c:ClearAllPoints()
		-- on the upper right of the game's "?" (it sits on the NPC), so both stay visible
		c:SetPoint("CENTER", clockLayer, "TOPLEFT", g.x + off, -(g.y - off))
		c.entries = g.entries
		c:Show()
	end
end

local function draw()
	nQuad, nDot, nClock = 0, 0, 0
	local steps, idx
	if ns.GuideState then steps, idx = ns.GuideState() end
	local on = not (M4LevelGuideDB and M4LevelGuideDB.noMapRoute)
	if on and steps and idx and steps[idx] then
		local half = 1 / scale   -- 2 px wide (was 4: too thick on the world map, 29.11.2026)
		local gap = 5 / scale
		local dotSize = 16 / scale
		local groups = {}
		local gold = newOverlap(6 / scale)
		local last = math.min(#steps, idx + AHEAD)
		for i = idx, last do
			local s = steps[i]
			local cur = i == idx
			local a = cur and 1 or math.max(0.35, 0.85 - (i - idx) * 0.02)
			local c = stepColor(s, i)
			if s.k == "travel" and not cur and c == COLOR.travel then c = LATER_WAY end
			-- objective loops are not drawn: for kill and collect quests the game's own quest areas show better
			-- where to go than one planned loop through them
			if s.path and c and showLoop(s) then
				local path = s.path
				-- the current way from the player on (the progress the minimap keeps), when he is on its map
				if cur and prog.path == s.path then
					local pp = C_Map.GetPlayerMapPosition(s.path[1], "player")
					-- gold: the rest of the way from where the player last was on it (all of it, never on it yet - 03.12.2026,
					-- Thunder Bluff: "warum nicht vom Flügelreiter aus?"); blue: straight to its nearest point
					local j0, jb = prog.j, prog.draw or prog.j
					if s.path[j0 + 1] then
						path = { s.path[1] }
						for j = j0, #s.path - 1, 2 do path[#path + 1] = s.path[j]; path[#path + 1] = s.path[j + 1] end
					end
					if pp and s.path[jb + 1] then
						local x1, y1 = canvasXY(s.path[1], pp:GetXY())
						local x2, y2 = canvasXY(s.path[1], s.path[jb], s.path[jb + 1])
						if x1 and x2 then quad(x1, y1, x2, y2, half * 1.6 * AIR_THIN, AIR, 1) end
					end
				end
				polyline(path, cur and half * 1.6 or half, c, a, gap, cur and gold or nil, (not cur) and gold or nil)
			end
			-- the quest area (QuestArea.lua, 04.12.2026): the hull around all spawn points, faint white; red when it
			-- was left, with the way from the player to where something is still missing
			-- (also the area the current walk leads to: it is the walk's destination - 04.12.2026, no dot for it)
			local qa = (cur or (i == idx + 1 and steps[idx].k == "travel")) and s.k == "objective" and ns.QuestArea
				and ns.QuestArea.Of(s) or nil
			local qst = qa and cur and ns.QuestArea.cur or nil
			if qst and qst.s ~= s then qst = nil end
			if qa then
				local away = qst and qst.away
				-- gold: the area of the current step (04.12.2026: "ich steh drin, es ist aktiv, warum weiß?"), white: the
				-- area the walk leads to, red: left
				local col = away and AWAY_COLOR or (cur and COLOR.travel) or COLOR.objective
				local P = {}
				for _, v in ipairs(qa.poly) do
					local mx, my = ns.QuestArea.ToMap(qa.cont, v[1], v[2], shownMap)
					if mx then P[#P + 1] = { mx * W, my * H } end
				end
				if #P == #qa.poly and #P >= 3 then
					local cx, cy = 0, 0
					for _, v in ipairs(P) do cx, cy = cx + v[1], cy + v[2] end
					cx, cy = cx / #P, cy / #P
					for k = 1, #P do
						local a1, b1 = P[k], P[k % #P + 1]
						-- only the outline (04.12.2026: "dünner und NICHT ausfüllen"), soft with a glow
						quad(a1[1], a1[2], b1[1], b1[2], half * 4, col, away and 0.35 or 0.25, GLOW)
						quad(a1[1], a1[2], b1[1], b1[2], half * 1.3, col, away and 1 or 0.85, SOFT)
					end
				end
				-- the "Hier auch" quests' areas, light orange and fainter
				if cur and ns.alsoSteps then
					for _, t in ipairs(ns.alsoSteps) do
						local oa = ns.QuestArea.Of(t)
						local O = {}
						for _, v in ipairs(oa and oa.poly or {}) do
							local mx, my = ns.QuestArea.ToMap(oa.cont, v[1], v[2], shownMap)
							if mx then O[#O + 1] = { mx * W, my * H } end
						end
						if oa and #O == #oa.poly and #O >= 3 then
							for k = 1, #O do
								local a1, b1 = O[k], O[k % #O + 1]
								quad(a1[1], a1[2], b1[1], b1[2], half * 4, ALSO_COLOR, 0.18, GLOW)
								quad(a1[1], a1[2], b1[1], b1[2], half * 1.1, ALSO_COLOR, 0.7, SOFT)
							end
						end
					end
				end
				if away and qst.target and qst.px then
					local x1, y1 = ns.QuestArea.ToMap(qa.cont, qst.px, qst.py, shownMap)
					local x2, y2 = ns.QuestArea.ToMap(qa.cont, qst.target[1], qst.target[2], shownMap)
					if x1 and x2 then
						quad(x1 * W, y1 * H, x2 * W, y2 * H, half * 4, AWAY_COLOR, 0.35, GLOW)
						quad(x1 * W, y1 * H, x2 * W, y2 * H, half * 1.6, AWAY_COLOR, 1, SOFT)
					end
				end
			end
			-- the current collecting step: each of its places, as on the minimap (30.11.2026: only the first of
			-- four ponds was on the world map) - the next one large and gold, lately visited / used up ones grey
			-- (04.12.2026: the spawn dots are out - "die weißen Punkte darin kommen raus"; the area shows the place)
			local spotsHere = false
			if spotsHere then
				local sp = ns.spots and ns.spots.idx == i and ns.spots or nil
				local now = GetTime()
				for j = 2, #s.pts - 1, 2 do
					local x, y = canvasXY(s.pts[1], s.pts[j], s.pts[j + 1])
					if x then
						local k = j / 2
						local seen = sp and sp.visited[k]
						local col = COLOR.objective
						local big = qa and (qst and qst.away and qst.target and qst.target.k == k) or (not qa and sp and sp.target == k)
						if big then col = { 1, 0.85, 0.1 } elseif seen and now - seen <= (sp.again or 300) then col = { 0.5, 0.5, 0.5 } end
						nDot = nDot + 1
						local d = dot(nDot)
						local size = big and dotSize * 1.2 or dotSize * 0.75
						d:SetSize(size, size)
						d:ClearAllPoints()
						d:SetPoint("CENTER", overlay, "TOPLEFT", x, -y)
						d.icon:SetTexture(CIRCLE); d.icon:SetDesaturated(false)
						d.icon:SetVertexColor(col[1], col[2], col[3], 1)
						d.glow:SetSize(size * 1.7, size * 1.7)
						d.glow:SetVertexColor(1, 1, 1, 0.45)
						d.glow:SetShown(big)
						d.entries = { { i = i, k = "objective", n = (s.n or "?") .. (big and " – nächster Ort" or "") } }
						d:Show()
					end
				end
			end
			if s.m and s.x and s.k ~= "travel" and c and not spotsHere and not qa then
				local x, y = canvasXY(s.m, s.x, s.y)
				if x then
					local g
					for _, o in ipairs(groups) do
						local dx, dy = o.x - x, o.y - y
						if dx * dx + dy * dy < (dotSize * 1.2) ^ 2 then g = o break end
					end
					if not g then
						g = { x = x, y = y, entries = {}, kind = s.k, c = c, a = a, cur = false }
						groups[#groups + 1] = g
					end
					g.entries[#g.entries + 1] = { i = i, k = s.k, n = s.n, npc = s.npc, q = s.q, lvl = s.lvl, cls = s.cls }
					-- the place the current walk leads to counts as current too: gold, not grey (04.12.2026: "das folgende Quest
					-- kann schon gold sein")
					if cur or (i == idx + 1 and steps[idx].k == "travel") then g.cur = true end
				end
			end
		end
		for _, g in ipairs(groups) do
			nDot = nDot + 1
			local d = dot(nDot)
			-- the symbol of the next thing to do there; only the current destination is large and glows
			local size = g.cur and dotSize * 1.5 or dotSize
			-- a plain dot (objective) much smaller than the game symbols (04.12.2026: "den Kreis kleiner!!")
			if not ICON[g.kind] then size = size * 0.45 end
			d:SetSize(size, size)
			d:ClearAllPoints()
			d:SetPoint("CENTER", overlay, "TOPLEFT", g.x, -g.y)
			local icon = ICON[g.kind]
			if icon then
				d.icon:SetTexture(icon)
				-- planned (not the current destination): ! and ? white, like the later walks (04.12.2026)
				d.icon:SetDesaturated(not g.cur)
				d.icon:SetVertexColor(1, 1, 1, g.cur and 1 or math.min(1, g.a + 0.15))
			else
				d.icon:SetDesaturated(false)
				d.icon:SetTexture(CIRCLE)
				d.icon:SetVertexColor(g.c[1], g.c[2], g.c[3], g.cur and 1 or math.min(1, g.a + 0.1))
			end
			d.glow:SetSize(size * 1.7, size * 1.7)
			d.glow:SetVertexColor(1, 1, 1, 0.45)
			d.glow:SetShown(g.cur)
			d.entries = g.entries
			d:Show()
		end
		laterTurnins(steps, idx)
	end
	hideFrom(quads, nQuad + 1)
	hideFrom(dots, nDot + 1)
	hideFrom(clocks, nClock + 1)
	local first = steps and idx and steps[idx]
	ns.mapRouteInfo = ("Karte %s, Schritt %s/%s (Karte des Schritts %s), %d Linienstücke, %d Punkte, %d Uhren")
		:format(tostring(shownMap), tostring(idx), tostring(steps and #steps),
		tostring(first and (first.m or (first.path and first.path[1]))), nQuad, nDot, nClock)
end

-- minimap ------------------------------------------------------------------------------------------------------
-- Like a navigation device: the current step's way as one line (walk gold, objective loop blue), cut to the round
-- minimap, and the destination as the quest symbol (yellow ! / ?, objective a blue dot) that stays on the
-- minimap's edge when it is out of range, so it shows the direction. Later steps are left out (the world map
-- shows them). Own code, no library (Questie's HereBeDragons is not loaded on this client): the points are turned
-- into world coordinates once per step, then placed against the player's world position, the minimap's zoom and,
-- with a rotating minimap, the player's facing. Redrawn only when the player moved, turned or zoomed.
local MINI_EVERY, MINI_TRAIL, MINI_GAP, MINI_HALF, MINI_ICON = 0.05, 0.002, 4, 1.5, 15
-- the minimap's diameter in yards by zoom level (0 = farthest), as Blizzard's minimap shows it
local MINI_YARDS = {
	indoor = { [0] = 300, 240, 180, 120, 80, 50 },
	outdoor = { [0] = 466 + 2 / 3, 400, 333 + 1 / 3, 266 + 2 / 3, 200, 133 + 1 / 3 },
}
local miniFrame, miniMask, miniIcon
local miniLines, miniUsed = {}, 0
local miniPath, miniDest = {}, nil   -- world points { cont, wx, wy } of the way; destination { cont, wx, wy, kind }
local miniColor = COLOR.travel
local miniArea = nil   -- the quest area the current walk leads to (QuestArea.lua): drawn instead of a destination dot
local miniPreview = false   -- the way shown is the next step's (this one has none): no blue line to it
local lastMiniKey, lastPlace
-- collecting: the places of the objects / mobs (step's pts) as dots - the next one (ns.spots.target, from
-- Guide.lua) big and bright, lately visited ones grey; world points { cont, wx, wy, k }
local miniSpots, miniSpotFor, spotTex = {}, nil, {}
local SPOT, SPOT_NEXT = 6, 11

-- the minimap's diameter in yards: the client's own view radius where it has one (C_Minimap.GetViewRadius - the
-- table above does not fit every client / minimap: 02.12.2026 the way slid along with the minimap when walking),
-- else the table by zoom
local function miniYards(zoom, indoor)
	local f = C_Minimap and C_Minimap.GetViewRadius
	if f then
		local ok, rad = pcall(f)
		if ok and type(rad) == "number" and rad > 0 then return rad * 2 end
	end
	return (indoor and MINI_YARDS.indoor or MINI_YARDS.outdoor)[zoom] or 300
end

local function worldOf(m, x, y)
	if not (C_Map.GetWorldPosFromMapPos and CreateVector2D) then return end
	local ok, cont, wpos = pcall(C_Map.GetWorldPosFromMapPos, m, CreateVector2D(x, y))
	if ok and cont and wpos then return cont, wpos:GetXY() end
end

local function miniSetup()
	if miniFrame then return end
	miniFrame = CreateFrame("Frame", nil, Minimap)
	miniFrame:SetAllPoints(Minimap)
	miniFrame:SetFrameStrata("HIGH")
	-- the round minimap: lines are cut to its circle
	miniMask = miniFrame:CreateMaskTexture()
	miniMask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
	miniMask:SetAllPoints(Minimap)
	miniIcon = miniFrame:CreateTexture(nil, "OVERLAY")
	miniIcon:SetSize(MINI_ICON, MINI_ICON)
end

local function miniLine(i)
	local t = miniLines[i]
	if not t then
		t = miniFrame:CreateTexture(nil, "ARTWORK")
		t:SetTexture("Interface\\BUTTONS\\WHITE8X8")
		t:AddMaskTexture(miniMask)
		miniLines[i] = t
	end
	return t
end

-- a line piece between two points in minimap pixels from the center (y up)
local function miniSegment(x1, y1, x2, y2, r, c, alpha, thin, tex)
	local dx, dy = x2 - x1, y2 - y1
	local len = math.sqrt(dx * dx + dy * dy)
	if len < 0.5 then return end
	miniUsed = miniUsed + 1
	local t = miniLine(miniUsed)
	-- to y-down coordinates from the top left corner, as the quad code wants them
	local ax, ay, bx, by = r + x1, r - y1, r + x2, r - y2
	local hw = MINI_HALF * (c == AIR and AIR_THIN or 1) * (thin or 1)
	local nx, ny = -(by - ay) / len * hw, (bx - ax) / len * hw
	local slx, sly, srx, sry = ax + nx, ay + ny, ax - nx, ay - ny
	local elx, ely, erx, ery = bx + nx, by + ny, bx - nx, by - ny
	local minX, maxX = math.min(slx, srx, elx, erx), math.max(slx, srx, elx, erx)
	local minY, maxY = math.min(sly, sry, ely, ery), math.max(sly, sry, ely, ery)
	t:ClearAllPoints()
	t:SetPoint("TOPLEFT", miniFrame, "TOPLEFT", minX, -minY)
	t:SetPoint("BOTTOMRIGHT", miniFrame, "TOPLEFT", maxX, -maxY)
	t:SetVertexOffset(UL, slx - minX, minY - sly)
	t:SetVertexOffset(UR, elx - maxX, minY - ely)
	t:SetVertexOffset(LL, srx - minX, maxY - sry)
	t:SetVertexOffset(LR, erx - maxX, maxY - ery)
	c = c or miniColor
	-- white / silver much fainter on the minimap (03.12.2026: "die weiße Linie verwirrt Spieler - Gold ist perfekt")
	local white = c == LATER_WAY or c == COLOR.learn or c == COLOR.hearth
	t:SetTexture(tex or "Interface/BUTTONS/WHITE8X8")
	t:SetVertexColor(c[1], c[2], c[3], alpha or (white and 0.15 or 0.95))
	t:Show()
end

-- a filled triangle in minimap pixels from the center (y up), cut to the round minimap
local function miniTri(ax, ay, bx, by, cx, cy, r, c, a)
	ax, ay, bx, by, cx, cy = r + ax, r - ay, r + bx, r - by, r + cx, r - cy
	local minX, maxX = math.min(ax, bx, cx), math.max(ax, bx, cx)
	local minY, maxY = math.min(ay, by, cy), math.max(ay, by, cy)
	if maxX - minX < 0.2 or maxY - minY < 0.2 then return end
	miniUsed = miniUsed + 1
	local t = miniLine(miniUsed)
	t:ClearAllPoints()
	t:SetPoint("TOPLEFT", miniFrame, "TOPLEFT", minX, -minY)
	t:SetPoint("BOTTOMRIGHT", miniFrame, "TOPLEFT", maxX, -maxY)
	t:SetVertexOffset(UL, ax - minX, minY - ay)
	t:SetVertexOffset(UR, bx - maxX, minY - by)
	t:SetVertexOffset(LL, cx - minX, maxY - cy)
	t:SetVertexOffset(LR, cx - maxX, maxY - cy)
	t:SetTexture("Interface/BUTTONS/WHITE8X8")
	t:SetVertexColor(c[1], c[2], c[3], a)
	t:Show()
end

-- the current step's way and destination in world coordinates (only when the step changes)
local function buildMinimap()
	local steps, idx, pid
	if ns.GuideState then steps, idx, pid = ns.GuideState() end
	local on = not (M4LevelGuideDB and M4LevelGuideDB.noMapRoute)
	local key = tostring(on) .. ":" .. tostring(pid) .. ":" .. tostring(idx) .. ":" .. tostring(steps and #steps)
	if key == lastMiniKey then return end
	lastMiniKey, lastPlace = key, nil
	wipe(miniPath)
	wipe(miniSpots)
	miniDest, miniSpotFor, miniArea = nil, nil, nil
	if not (on and steps and idx and steps[idx]) then return end
	local s = steps[idx]
	if s.k == "objective" and s.t ~= "kill" and s.pts and s.pts[1] then
		local pm = s.pts[1]
		for i = 2, #s.pts - 1, 2 do
			local cont, wx, wy = worldOf(pm, s.pts[i], s.pts[i + 1])
			if cont then miniSpots[#miniSpots + 1] = { cont, wx, wy, i / 2 } end
		end
		miniSpotFor = idx
	end
	-- collecting: the places are the way - the next one big and on the edge when out of range. No line, no other
	-- destination (30.11.2026, Verbreitete Verderbnis: the step has no walk of its own, so the next step's walk to
	-- the flight master and the objective after the flight were drawn and hid the next pond on the edge)
	if #miniSpots > 0 then miniColor = COLOR.objective return end
	-- the way: this step's; a step without one (accept / turn in right at the NPC) shows the next way already -
	-- otherwise there is nothing to see but the symbol under the player's own arrow. Not an objective: its area is
	-- where the player is to be, the next walk only starts when it is done
	local w = s
	if not (s.path and s.path[1]) and s.k ~= "objective" then
		for j = idx + 1, math.min(#steps, idx + 8) do
			local n = steps[j]
			if n.k == "fly" or n.k == "hearth" then break end
			if n.path and n.path[1] then w = n break end
		end
	end
	miniColor = COLOR[w.k] or COLOR.travel
	-- the next way while this step (an accept / turn-in at an NPC) is still to do: silver, a preview only - gold
	-- made it look like the way to go now (03.12.2026: "ich bin zum Flügelreiter gerannt, obwohl ich noch eine
	-- Quest annehmen sollte")
	miniPreview = w ~= s
	if miniPreview then miniColor = LATER_WAY end
	-- an objective loop is not drawn (the game's quest areas show kill / collect places better): no line, and
	-- no symbol in the middle of the area either
	if not showLoop(w) then return end
	if prog.path ~= w.path then prog.path, prog.j, prog.draw = w.path, 2, 2 end
	if w.path and w.path[1] then
		local m, lx, ly = w.path[1], nil, nil
		for j = 2, #w.path - 1, 2 do
			local x, y = w.path[j], w.path[j + 1]
			if not lx or (x - lx) ^ 2 + (y - ly) ^ 2 >= MINI_TRAIL * MINI_TRAIL or j >= #w.path - 2 then
				local cont, wx, wy = worldOf(m, x, y)
				if cont then miniPath[#miniPath + 1] = { cont, wx, wy, j } end
				lx, ly = x, y
			end
		end
		-- [5]: the yards still to walk from each point to the way's end (for the shortcut below)
		local rest = 0
		for k = #miniPath, 1, -1 do
			local a, b = miniPath[k], miniPath[k + 1]
			if b and a[1] == b[1] then rest = rest + math.sqrt((b[2] - a[2]) ^ 2 + (b[3] - a[3]) ^ 2) end
			a[5] = rest
		end
	end
	-- the destination: where the shown way leads - a walk ends where the next step with a place happens; with no
	-- way at all, this step's own place
	-- (a step with a place of its own keeps it as the destination: the next way is only a preview)
	local d = (w ~= s and not (s.m and s.x)) and w or s
	if d.k == "travel" then
		local from = 0
		for j = idx, #steps do if steps[j] == d then from = j break end end
		for j = from + 1, math.min(#steps, from + 3) do
			if steps[j].m and steps[j].x and steps[j].k ~= "travel" then d = steps[j] break end
		end
	end
	local darea = d.k == "objective" and ns.QuestArea and ns.QuestArea.Of(d)
	if darea then
		miniArea = darea   -- (04.12.2026: "was ist der fette weiße Kreis?" - the area is the destination, not a dot)
	elseif d.m and d.x then
		local cont, wx, wy = worldOf(d.m, d.x, d.y)
		local di
		for j = idx, math.min(#steps, idx + 8) do if steps[j] == d then di = j break end end
		-- [6]: the current step's own place (accept / turn-in at an NPC): the last metres get a gold line straight to it
		-- (04.12.2026: the walk ends ARRIVE_YD before the NPC - the gold line was gone before he stood there)
		if cont then miniDest = { cont, wx, wy, d.k, stepColor(d, di) == AWAY_COLOR, d == s and d.k ~= "objective" and d.k ~= "travel" } end
	end
end

-- place way and symbol against the player (only when he moved, turned or zoomed)
-- Quest givers on the minimap by the plan (04.12.2026: "Quests, die NICHT angenommen werden sollen, wenigstens in der
-- Minimap rot - das verwirrt mega"). Blizzard's ! can not be changed on Forever: the engine draws them (no frame, no
-- tracking switch, C_QuestLine gives nothing, Minimap:SetBlipTexture does not exist there). So the plan's accepts of
-- this part (up to the next flight / hearthstone) get a gold ring around their ! - the others stay plain.
-- Setting "miniGivers" (Settings.lua).
local givers = { list = {}, tex = {}, ver = 0, at = -10 }
local GIVER_RING = "Interface/AddOns/m4-levelguide/media/ring"
function givers.on()
	return not (M4LevelGuideDB and M4LevelGuideDB.noMapRoute) and not (ns.Setting and ns.Setting("miniGivers") == false)
		and ns.GuideState and ns.GuideState() ~= nil
end
local function flaggedQ(q)
	return C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(q) or false
end
-- the plan's accepts still to take, once a second
function givers.refresh()
	local now = GetTime()
	if now - givers.at < 1 then return end
	givers.at = now
	local on = givers.on()
	local list = {}
	local steps, idx = ns.GuideState()
	if on and steps and idx then
		local part, byPlace = true, {}
		for j = idx, #steps do
			local t = steps[j]
			if j > idx and (t.k == "fly" or t.k == "hearth") then break end
			if t.k == "accept" and t.q and t.m and t.x and not t.useItem and not C_QuestLog.GetLogIndexForQuestID(t.q)
				and not flaggedQ(t.q) then
				local ready = true
				for _, pq in ipairs(type(t.pre) == "table" and t.pre or {}) do
					if not flaggedQ(pq) then ready = false break end
				end
				-- the plan takes it at a level the player has not nearly reached (05.12.2026: the ring sat at the hunter
				-- trainer for "Die Bestie zähmen", planned at 12, offered from 10 - the player was 7): not offered yet
				if t.lvl and (UnitLevel("player") or 0) <= math.floor(tonumber(t.lvl) or 0) - 2 then ready = false end
				if type(t.preAny) == "table" and #t.preAny > 0 then
					local any = false
					for _, pq in ipairs(t.preAny) do if flaggedQ(pq) then any = true break end end
					ready = ready and any
				end
				-- no pre in the plan: an accept or turn-in of another quest at an NPC within 40 yd before it in the plan,
				-- not done yet, is most likely its chain - the NPC offers it only after that (04.12.2026: the ring sat
				-- beside the ? of a turn-in, the follow-up was not offered yet; as Guide.lua chainFree)
				if ready and not (t.pre or t.preAny) then
					for u = idx, j - 1 do
						local v = steps[u]
						if (v.k == "turnin" or v.k == "accept") and v.q and v.q ~= t.q and not flaggedQ(v.q)
							and v.m == t.m and v.x then
							local c1, x1, y1 = worldOf(v.m, v.x, v.y)
							local c2, x2, y2 = worldOf(t.m, t.x, t.y)
							if c1 and c2 and (x1 - x2) ^ 2 + (y1 - y2) ^ 2 <= 40 * 40 then ready = false break end
						end
					end
				end
				local cont, wx, wy
				if ready then cont, wx, wy = worldOf(t.m, t.x, t.y) end   -- (not "ready and worldOf()": that keeps only cont)
				if cont then
					-- one ! per NPC: gold when any of his is in this part
					local key = math.floor(wx / 3) .. ":" .. math.floor(wy / 3)
					if part and not byPlace[key] then
						byPlace[key] = true
						list[#list + 1] = { cont, wx, wy, "now" }
					end
				end
			end
		end
	end
	local sig = {}
	for _, g in ipairs(list) do sig[#sig + 1] = ("%d:%d:%s"):format(g[2], g[3], g[4]) end
	sig = table.concat(sig, ",")
	if sig ~= givers.sig then givers.sig, givers.list, givers.ver = sig, list, givers.ver + 1 end
end

local function placeMinimap()
	miniSetup()
	givers.refresh()
	local m = C_Map.GetBestMapForUnit("player")
	local p = m and C_Map.GetPlayerMapPosition(m, "player")
	local pc, px, py
	if p then pc, px, py = worldOf(m, p:GetXY()) end
	local rotate = GetCVar("rotateMinimap") == "1"
	local facing = rotate and (GetPlayerFacing() or 0) or 0
	local zoom, indoor = Minimap:GetZoom() or 0, IsIndoors()
	-- a walk in a quest's cave: no line and no symbol (Guide.lua caveMode, Immersion setting)
	local cave = miniColor == COLOR.travel and ns.CaveMode and ns.CaveMode() ~= nil or false
	local sp = ns.spots
	local spOn = sp and sp.idx == miniSpotFor and #miniSpots > 0
	local nVisited = 0
	if spOn then for _ in pairs(sp.visited) do nVisited = nVisited + 1 end end
	local placeKey = pc and ("%d:%.1f:%.1f:%.2f:%d:%s:%s:%d"):format(pc, px, py, facing, zoom, tostring(indoor),
		tostring(spOn and sp.target), nVisited) .. (cave and ":cave" or "") .. (ns.QuestArea and ns.QuestArea.Key() or "")
		.. ":g" .. givers.ver .. ":a" .. (ns.alsoSteps and #ns.alsoSteps .. tostring(ns.alsoSteps[1].q) or "") or "none"
	if placeKey == lastPlace then return end
	lastPlace = placeKey
	miniUsed = 0
	miniIcon:Hide()
	local spotsUsed = 0
	if false and pc and Minimap:IsVisible() and #miniSpots > 0 then   -- (04.12.2026: spawn dots out)
		local yards = miniYards(zoom, indoor)
		local r = Minimap:GetWidth() / 2
		local perYard = r / (yards / 2)
		local cs, sn = math.cos(facing), math.sin(facing)
		local now = GetTime()
		for _, pt in ipairs(miniSpots) do
			if pt[1] == pc then
				local ex, ny = -(pt[3] - py), pt[2] - px
				if rotate then ex, ny = ex * cs + ny * sn, -ex * sn + ny * cs end
				local x, y = ex * perYard, ny * perYard
				local qn = ns.QuestArea and ns.QuestArea.cur
				local isNext
				if qn then isNext = qn.away and qn.target and qn.target.k == pt[4] or false
				else isNext = spOn and pt[4] == sp.target end
				local d = math.sqrt(x * x + y * y)
				local limit = r - SPOT_NEXT / 2 - 2
				-- the next place stays on the edge when out of range; the others only inside
				if isNext and d > limit and d > 0 then x, y, d = x / d * limit, y / d * limit, limit end
				if d <= limit then
					spotsUsed = spotsUsed + 1
					local t = spotTex[spotsUsed]
					if not t then
						t = miniFrame:CreateTexture(nil, "OVERLAY")
						t:SetTexture(CIRCLE)
						spotTex[spotsUsed] = t
					end
					local seen = spOn and sp.visited[pt[4]]
					local c = COLOR.objective
					if isNext then
						t:SetSize(SPOT_NEXT, SPOT_NEXT); t:SetVertexColor(1, 0.85, 0.1, 1)
					elseif seen and now - seen <= (sp.again or 300) then
						t:SetSize(SPOT, SPOT); t:SetVertexColor(0.5, 0.5, 0.5, 0.6)
					else
						t:SetSize(SPOT, SPOT); t:SetVertexColor(c[1], c[2], c[3], 0.6)
					end
					t:ClearAllPoints()
					t:SetPoint("CENTER", Minimap, "CENTER", x, y)
					t:Show()
				end
			end
		end
	end
	for k = spotsUsed + 1, #spotTex do spotTex[k]:Hide() end
	-- the quest givers (see givers): only inside the round minimap, as Blizzard's ! are
	local gUsed = 0
	if pc and Minimap:IsVisible() and #givers.list > 0 then
		local yards = miniYards(zoom, indoor)
		local r = Minimap:GetWidth() / 2
		local perYard = r / (yards / 2)
		local cs, sn = math.cos(facing), math.sin(facing)
		for _, g in ipairs(givers.list) do
			if g[1] == pc then
				local ex, ny = -(g[3] - py), g[2] - px
				if rotate then ex, ny = ex * cs + ny * sn, -ex * sn + ny * cs end
				local x, y = ex * perYard, ny * perYard
				if x * x + y * y <= (r - 6) ^ 2 then
					gUsed = gUsed + 1
					local t = givers.tex[gUsed]
					if not t then
						t = miniFrame:CreateTexture(nil, "OVERLAY", nil, 2)
						t:SetTexture(GIVER_RING)
						t:SetSize(26, 26)
						givers.tex[gUsed] = t
					end
					t:SetVertexColor(1, 0.82, 0.2, 0.95)
					t:ClearAllPoints()
					t:SetPoint("CENTER", Minimap, "CENTER", x, y)
					t:Show()
				end
			end
		end
	end
	for k = gUsed + 1, #givers.tex do givers.tex[k]:Hide() end
	if pc and Minimap:IsVisible() and (#miniPath > 0 or miniDest) and not cave then
		local yards = miniYards(zoom, indoor)
		local r = Minimap:GetWidth() / 2
		local perYard = r / (yards / 2)
		local cs, sn = math.cos(facing), math.sin(facing)
		local function screen(pt)
			-- world x grows to the north, y to the west: east = -dy, north = dx
			local ex, ny = -(pt[3] - py), pt[2] - px
			if rotate then ex, ny = ex * cs + ny * sn, -ex * sn + ny * cs end
			return ex * perYard, ny * perYard
		end
		-- the player's progress along the way: the nearest way point ahead within PROG_NEAR yards
		local best, bestD, seen = nil, PROG_NEAR * PROG_NEAR, 0
		local any, anyD = nil, math.huge   -- the nearest point ahead anywhere (the player far from the way)
		for _, pt in ipairs(miniPath) do
			if pt[1] == pc and pt[4] >= prog.j then
				local d = (pt[2] - px) ^ 2 + (pt[3] - py) ^ 2
				if seen < PROG_AHEAD and d < bestD then best, bestD = pt[4], d end
				if d < anyD then any, anyD = pt[4], d end
				seen = seen + 1
			end
		end
		if best then prog.j = best end
		-- a shortcut onto the way (04.12.2026: "können wir das nicht lokal nachkalkulieren?" - the way went round a
		-- loop to a ? right beside the player): the point where straight line + rest of the way is shortest, when the
		-- straight line is at most SHORT_YD and it saves at least half. No line of sight in the game's API: never
		-- indoors (buildings, caves - too winding)
		local from = best or any
		if from and not indoor then
			local SHORT_YD = 60
			local follow, pick, pickCost
			for _, pt in ipairs(miniPath) do
				if pt[1] == pc and pt[4] >= prog.j and pt[5] then
					local air = math.sqrt((pt[2] - px) ^ 2 + (pt[3] - py) ^ 2)
					local cost = air + pt[5]
					if pt[4] == from then follow = cost end
					if air <= SHORT_YD and (not pickCost or cost < pickCost) then pick, pickCost = pt[4], cost end
				end
			end
			if pick and follow and pick > from and pickCost < follow * 0.5 then prog.j, best = pick, pick end
		end
		ns.RouteJump = { path = prog.path, j = prog.j }   -- (Guide.lua: the navi's distance from there on)
		-- far from the way (03.12.2026: dead at the graveyard, the line ran to the way's start and the whole loop):
		-- the line goes to the way's nearest point, the progress stays
		prog.draw = best or any or prog.j
		-- the way from the player on: pieces at least MINI_GAP pixels long, only near the visible circle (the mask
		-- cuts the rest)
		-- gold: the rest of the way from the player's progress on it; blue: straight from the player to its nearest point
		local lx, ly, lin, bx, by
		local near = (r * 1.3) ^ 2
		for _, pt in ipairs(miniPath) do
			if pt[1] == pc and pt[4] >= prog.j then
				local x, y = screen(pt)
				if not bx and pt[4] >= prog.draw then bx, by = x, y end
				local inside = x * x + y * y <= near
				if not lx then
					lx, ly, lin = x, y, inside
				elseif (x - lx) ^ 2 + (y - ly) ^ 2 >= MINI_GAP * MINI_GAP then
					if inside or lin then miniSegment(lx, ly, x, y, r) end
					lx, ly, lin = x, y, inside
				end
			end
		end
		if bx and not miniPreview and bx * bx + by * by >= MINI_GAP * MINI_GAP then miniSegment(0, 0, bx, by, r, AIR) end
		-- the destination's symbol, on the edge when out of range
		if miniDest and miniDest[1] == pc then
			local x, y = screen(miniDest)
			local d = math.sqrt(x * x + y * y)
			if miniDest[6] and d > MINI_ICON * 0.6 then miniSegment(0, 0, x, y, r, COLOR.travel) end
			local limit = r - MINI_ICON / 2 - 2
			if d > limit and d > 0 then x, y = x / d * limit, y / d * limit end
			local icon = ICON[miniDest[4]]
			miniIcon:SetTexture(icon or CIRCLE)
			if miniDest[5] then icon = nil end   -- the quest area left: a red dot
			miniIcon:SetTexture(icon or CIRCLE)
			if icon then miniIcon:SetVertexColor(1, 1, 1, 1) else
				local c = miniDest[5] and AWAY_COLOR or COLOR[miniDest[4]] or COLOR.objective
				miniIcon:SetVertexColor(c[1], c[2], c[3], 1)
			end
			miniIcon:ClearAllPoints()
			miniIcon:SetPoint("CENTER", Minimap, "CENTER", x, y)
			-- an NPC on the minimap already has Blizzard's ! / ? (04.12.2026: "das doppelte Questzeichen ist doof"):
			-- ours only on the edge, while he is out of range
			local npcHere = (miniDest[4] == "accept" or miniDest[4] == "turnin") and d <= limit and not miniDest[5]
			miniIcon:SetShown(not npcHere)
		end
	end
	-- the "Hier auch" quests' areas, light orange and fainter
	if pc and ns.alsoSteps and ns.QuestArea and Minimap:IsVisible() then
		local yards = miniYards(zoom, indoor)
		local r = Minimap:GetWidth() / 2
		local perYard = r / (yards / 2)
		local cs, sn = math.cos(facing), math.sin(facing)
		for _, t in ipairs(ns.alsoSteps) do
			local oa = ns.QuestArea.Of(t)
			if oa and oa.cont == pc then
				local O = {}
				for _, v in ipairs(oa.poly) do
					local ex, ny = -(v[2] - py), v[1] - px
					if rotate then ex, ny = ex * cs + ny * sn, -ex * sn + ny * cs end
					O[#O + 1] = { ex * perYard, ny * perYard }
				end
				for k = 1, #O do
					local a1, b1 = O[k], O[k % #O + 1]
					miniSegment(a1[1], a1[2], b1[1], b1[2], r, ALSO_COLOR, 0.18, 2.6, GLOW)
					miniSegment(a1[1], a1[2], b1[1], b1[2], r, ALSO_COLOR, 0.7, 0.8, SOFT)
				end
			end
		end
	end
	-- the quest area (QuestArea.lua): faint white; red when left, with the way to where something is still missing
	local qst = ns.QuestArea and ns.QuestArea.cur
	local qarea = qst and qst.area or miniArea
	local qaway = qst and qst.away
	if pc and qarea and qarea.cont == pc and Minimap:IsVisible() then
		local yards = miniYards(zoom, indoor)
		local r = Minimap:GetWidth() / 2
		local perYard = r / (yards / 2)
		local cs, sn = math.cos(facing), math.sin(facing)
		local function scr(wx, wy)
			local ex, ny = -(wy - py), wx - px
			if rotate then ex, ny = ex * cs + ny * sn, -ex * sn + ny * cs end
			return ex * perYard, ny * perYard
		end
		local col = qaway and AWAY_COLOR or (qst and COLOR.travel) or COLOR.objective   -- gold: the current step's area
		local P = {}
		for _, v in ipairs(qarea.poly) do local x, y = scr(v[1], v[2]); P[#P + 1] = { x, y } end
		local cx, cy = scr(qarea.cx, qarea.cy)
		for k = 1, #P do
			local a1, b1 = P[k], P[k % #P + 1]
			-- only the outline, soft with a glow
			miniSegment(a1[1], a1[2], b1[1], b1[2], r, col, qaway and 0.35 or 0.25, 2.6, GLOW)
			miniSegment(a1[1], a1[2], b1[1], b1[2], r, col, qaway and 1 or 0.85, 0.9, SOFT)
		end
		if qaway and qst.target then
			local x, y = scr(qst.target[1], qst.target[2])
			miniSegment(0, 0, x, y, r, AWAY_COLOR, 0.35, 2.6, GLOW)
			miniSegment(0, 0, x, y, r, AWAY_COLOR, 1, 1.1, SOFT)
		end
	end
	for k = miniUsed + 1, #miniLines do miniLines[k]:Hide() end
end

-- WoW's own quest areas (the blue blobs) hidden while the guide shows its plan (04.12.2026: "wenn wir das Gebiet
-- selbst anzeigen, können wir das von WoW ausblenden?"): on the minimap their alphas 0 (once - the game has no
-- getter to put them back, /reload does), on the world map the blob pins see-through
-- Only for the quest whose area is active right now (04.12.2026: "nur ausblenden, wenn es jetzt wirklich aktiv ist -
-- sonst fehlt sie für alle anderen Quests, auch die außerhalb des Plans"): the minimap shows the blob of the focused
-- (super-tracked) quest - hidden while that is the active quest; the world map's blob pin while it draws that quest.
local blobsOff, blobsAt = false, 0
local function blobs()
	local st = ns.QuestArea and ns.QuestArea.cur
	local q = st and st.s and st.s.q
	if M4LevelGuideDB and M4LevelGuideDB.noMapRoute then q = nil end
	local off = q ~= nil
	-- while off: set again every second (04.12.2026: after a /reload the game had put its own values back)
	local now = GetTime()
	if off ~= blobsOff or (off and now - blobsAt > 1) then
		blobsOff, blobsAt = off, now
		for _, f in ipairs({ "SetQuestBlobInsideAlpha", "SetQuestBlobOutsideAlpha", "SetQuestBlobRingAlpha" }) do
			if Minimap[f] then pcall(Minimap[f], Minimap, off and 0 or 1) end
		end
	end
	if WorldMapFrame and WorldMapFrame.EnumeratePinsByTemplate and WorldMapFrame:IsShown() then
		pcall(function()
			for pin in WorldMapFrame:EnumeratePinsByTemplate("QuestBlobPinTemplate") do
				local pq = rawget(pin, "questID") or rawget(pin, "highlightQuestID")
				pin:SetAlpha((q and pq == q) and 0 or 1)
			end
		end)
	end
end

local function minimapTick()
	blobs()
	buildMinimap()
	placeMinimap()
	-- for reading from the SavedVariables file: points of the way, pieces drawn, the last error
	M4LevelGuideDB = M4LevelGuideDB or {}
	local d = M4LevelGuideDB.miniDiag
	if not d then d = {}; M4LevelGuideDB.miniDiag = d end
	d.points, d.pieces, d.dest, d.zoom = #miniPath, miniUsed, miniDest and miniDest[4] or nil, Minimap:GetZoom()
	d.yards, d.width, d.scale = miniYards(Minimap:GetZoom() or 0, IsIndoors()), Minimap:GetWidth(), Minimap:GetEffectiveScale()
	d.err = ns.mapRouteError and tostring(ns.mapRouteError) or nil
end

-- driver -------------------------------------------------------------------------------------------------------
local lastKey
local function update()
	local canvas = WorldMapFrame:GetCanvas()
	W, H = canvas:GetWidth(), canvas:GetHeight()
	scale = WorldMapFrame.ScrollContainer.GetCanvasScale and WorldMapFrame.ScrollContainer:GetCanvasScale() or 1
	if not scale or scale <= 0 then scale = 1 end
	shownMap = WorldMapFrame:GetMapID()
	local _, idx, pid
	if ns.GuideState then _, idx, pid = ns.GuideState() end
	local sp, spKey = ns.spots, ""
	if sp and sp.idx == idx then
		local n, now = 0, GetTime()
		for _, seen in pairs(sp.visited) do if now - seen <= (sp.again or 300) then n = n + 1 end end
		spKey = tostring(sp.target) .. "/" .. n
	end
	local key = table.concat({ tostring(shownMap), tostring(pid), tostring(idx), math.floor(W), math.floor(H),
		math.floor(scale * 10), tostring(M4LevelGuideDB and M4LevelGuideDB.noMapRoute), spKey,
		ns.QuestArea and ns.QuestArea.Key() or "", ns.alsoSteps and #ns.alsoSteps or 0,
		ns.alsoSteps and tostring(ns.alsoSteps[1].q) or "" }, ":")
	if key == lastKey then return end
	lastKey = key
	local ok, err = pcall(draw)
	if not ok then ns.mapRouteError = err end
end

local function setup()
	if overlay or not (WorldMapFrame and WorldMapFrame.GetCanvas) then return overlay ~= nil end
	local canvas = WorldMapFrame:GetCanvas()
	if not canvas then return false end
	overlay = CreateFrame("Frame", nil, canvas)
	overlay:SetAllPoints(canvas)
	overlay:SetFrameLevel(FRAME_LEVEL)
	clockLayer = CreateFrame("Frame", nil, canvas)
	clockLayer:SetAllPoints(canvas)
	clockLayer:SetFrameLevel(CLOCK_LEVEL)
	local acc = 0
	overlay:SetScript("OnUpdate", function(_, el)
		acc = acc + el
		if acc < 0.25 then return end
		acc = 0
		ns.Time("map:world", update)
	end)
	overlay:SetScript("OnShow", function() lastKey = nil end)
	return true
end

-- the clocks follow the quest log: a quest finished or handed in draws the map anew (only while it is shown)
local questFrame = CreateFrame("Frame")
questFrame:RegisterEvent("QUEST_LOG_UPDATE")
questFrame:SetScript("OnEvent", function() lastKey = nil end)

-- the minimap pins follow the player every MINI_EVERY seconds (only while the minimap shows any)
local function safeMini()
	local ok, err = pcall(minimapTick)
	if not ok then ns.mapRouteError = err end
end
local miniFrame, miniAcc = CreateFrame("Frame"), 0
miniFrame:SetScript("OnUpdate", function(_, el)
	miniAcc = miniAcc + el
	if miniAcc < MINI_EVERY then return end
	miniAcc = 0
	ns.Time("map:minimap", safeMini)
end)
-- the world map can be loaded only when it is opened the first time: try until it is there
local tries = 0
local ticker
ticker = C_Timer.NewTicker(2, function()
	tries = tries + 1
	if setup() or tries > 60 then ticker:Cancel() end
end)

M4LG_MapRouteCmd = function()
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.noMapRoute = not M4LevelGuideDB.noMapRoute or nil
	lastKey, lastMiniKey = nil, nil
	print("|cff34c759m4lg|r: Route auf der Karte " .. (M4LevelGuideDB.noMapRoute and "aus" or "an")
		.. (ns.mapRouteError and (" (letzter Fehler: " .. tostring(ns.mapRouteError) .. ")") or ""))
	print(("|cff34c759m4lg|r: Weltkarte %s, Minimap %s (%d Punkte), zuletzt: %s"):format(overlay and "bereit" or "nicht bereit",
		"eigene Darstellung", miniUsed, tostring(ns.mapRouteInfo or "noch nicht gezeichnet")))
end

-- nameplate symbols ----------------------------------------------------------------------------------------------
-- A sword on the nameplate of a mob to be killed for a quest, a bag on one that drops a quest item - as long as
-- that objective is open in the quest log (to do without Questie). The plan carries the mobs of its quests
-- (plan.mobs = { npc, quest, kind, ... }, kind 1 kill / 2 drop / 3 use the quest item on him; planner from QuestieDB).
-- the addon's own step icons (media/icons, as in the step window, 29.11.2026): sword = kill, bag = loot; use = the icon
-- of the item to use (plan's item, else QuestItem.lua), the flask when neither is known yet
local MICONS = "Interface\\AddOns\\m4-levelguide\\media\\icons\\"
-- 4: the mob drops the item a quest of the plan starts with (02.12.2026: "Geheimnisse bewachen", the necklace from
-- the owlbeasts) - the game's yellow !, until the quest is in the log or done, or the item is in the bags
local PLATE_ICON = { [1] = MICONS .. "kill", [2] = MICONS .. "loot", [3] = MICONS .. "use",
	[4] = "Interface\\GossipFrame\\AvailableQuestIcon" }
local PLATE_COORD = { [1] = { 0, 1, 0, 1 }, [2] = { 0, 1, 0, 1 }, [3] = { 0, 1, 0, 1 }, [4] = { 0, 1, 0, 1 } }
local RANK = { [3] = 1, [1] = 2, [2] = 3, [4] = 4 }   -- one mob, several open quests: use before kill before loot
local PLATE_SIZE, PLATE_X, PLATE_Y = 16, -17, -7   -- as Questie (nameplateX / nameplateY defaults)
local plateMobs   -- npc id -> { { q, kind, item }, ... }
local function isSecret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end

-- plan.mobs2 = { npc, quest, kind, item, ... } (item: kind 2 the item dropped, kind 3 the item to use on the mob,
-- 0 for a kill or when not known); older plans: plan.mobs = { npc, quest, kind }
local function mobsOfPlan()
	if plateMobs then return plateMobs end
	plateMobs = {}
	-- the guide shown (several guides: each has its own mobs)
	local plan = ns.CurrentPlan and ns.CurrentPlan()   -- the logged-in character's (the data addon holds all)
	local list, step = plan and plan.mobs2, 4
	if type(list) ~= "table" then list, step = plan and plan.mobs, 3 end
	-- every mob that can drop a quest item gets the bag, also an area drop of 44 mob kinds (29.11.2026: wanted so)
	if type(list) == "table" then
		for i = 1, #list - step + 1, step do
			local npc = list[i]
			local t = plateMobs[npc]
			if not t then t = {}; plateMobs[npc] = t end
			local item = step == 4 and list[i + 3] or 0
			t[#t + 1] = { list[i + 1], list[i + 2], item ~= 0 and item or nil }
		end
	end
	-- the quests of the plan that start with an item (Guide.lua ns.StartItemOf): quest -> item
	local starts = {}
	local steps = ns.GuideState and ns.GuideState()
	if steps and ns.StartItemOf then
		for _, st in ipairs(steps) do
			local it = st.k == "accept" and ns.StartItemOf(st)
			if it then starts[st.q] = it end
		end
	end
	plateMobs.starts = starts
	return plateMobs
end

-- the item's name in the client's language (nil until the client has it cached; asking loads it)
local function itemName(id)
	if C_Item and C_Item.GetItemNameByID then return C_Item.GetItemNameByID(id) end
	return (GetItemInfo(id))
end

-- is this very objective of quest q open? item: the objective whose text holds the item's name; kill: the one
-- holding the mob's name. Name unknown (item not cached, secret name): any open objective of that type.
local function objectiveOpen(q, kind, item, mobName)
	if kind == 3 then return true end   -- use: which objective it fills is not known, the quest being open counts
	local objs = C_QuestLog.GetQuestObjectives(q) or {}
	if #objs == 0 then return true end
	local want = (kind == 1) and "monster" or "item"
	local name = (kind == 2 and item) and itemName(item) or (kind == 1 and mobName) or nil
	if name then
		local matched = false
		for _, o in ipairs(objs) do
			if o.text and o.text:find(name, 1, true) then
				matched = true
				if not o.finished then return true end
			end
		end
		if matched then return false end   -- that objective is done
	end
	for _, o in ipairs(objs) do
		if not o.finished and (o.type == want or o.type == nil) then return true end
	end
	return false
end

-- 1 / 2 / 3 when one of the mob's quests is in the log with its objective open (RANK decides); the quest and item
local function plateKind(npc, mobName)
	local all = mobsOfPlan()
	local list = all[npc]
	if not list then return end
	local best, bestQ, bestItem
	for _, e in ipairs(list) do
		local q, kind, item = e[1], e[2], e[3]
		if C_QuestLog.GetLogIndexForQuestID(q) and not C_QuestLog.IsComplete(q) and objectiveOpen(q, kind, item, mobName) then
			if not best or (RANK[kind] or 9) < (RANK[best] or 9) then best, bestQ, bestItem = kind, q, item end
		end
	end
	-- a quest of the plan that starts with an item this mob drops: not yet taken, the item not in the bags - alone
	-- the ! is the symbol, next to another one it is shown as well (4th value; 02.12.2026: "! und Beutel")
	local starts, start = all.starts or {}, nil
	for _, e in ipairs(list) do
		local q, kind, item = e[1], e[2], e[3]
		if kind == 2 and item and starts[q] == item and not C_QuestLog.GetLogIndexForQuestID(q)
			and not (C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(q)) then
			local count = (C_Item and C_Item.GetItemCount) and C_Item.GetItemCount(item) or 0
			if count == 0 then start = q break end
		end
	end
	if best then return best, bestQ, bestItem, start end
	-- the start item alone: the bag (loot it) with the ! above it (02.12.2026: "Beutel und drüber das !")
	if start then return 2, start, starts[start], start end
end

-- drop chance of a quest item from a mob: from the plan (all players' loot records, plan.drops = { npc, quest,
-- percent, corpses, ... }), else from this player's own (M4LevelGuideDB.lootLog: corpses of the mob, those with
-- that item - or with any quest item "*" when the item is not known). Percent and corpses, nil below DROP_MIN.
local DROP_MIN = 3
local planDrops, ownDrops, ownSeen
local function dropChance(npc, q, item)
	if not planDrops then
		planDrops = {}
		local plan = ns.CurrentPlan and ns.CurrentPlan()   -- the logged-in character's (the data addon holds all)
		local list = plan and plan.drops
		if type(list) == "table" then
			for i = 1, #list - 3, 4 do planDrops[list[i] .. ":" .. list[i + 1]] = { list[i + 2], list[i + 3] } end
		end
	end
	local d = q and planDrops[npc .. ":" .. q]
	if d then return d[1], d[2], true end
	local log = M4LevelGuideDB and M4LevelGuideDB.lootLog
	if not log then return end
	if ownSeen ~= #log then   -- recounted only when new corpses were looted
		ownSeen, ownDrops = #log, {}
		for _, e in ipairs(log) do
			if e.src == "npc" and e.id then
				local c = ownDrops[e.id]
				if not c then c = { n = 0, quest = 0, items = {} }; ownDrops[e.id] = c end
				c.n = c.n + 1
				local s = e.items or ""
				if s:find("*", 1, true) then c.quest = c.quest + 1 end
				for id in s:gmatch("(%d+):") do c.items[tonumber(id)] = (c.items[tonumber(id)] or 0) + 1 end
			end
		end
	end
	local c = ownDrops[npc]
	if not c or c.n < DROP_MIN then return end
	local got = item and (c.items[item] or 0) or c.quest
	return math.floor(100 * got / c.n + 0.5), c.n, false
end

-- for reading from the SavedVariables file: what the last plates gave (secret GUID, npc, symbol, error)
local function plateDiag(key, v)
	M4LevelGuideDB = M4LevelGuideDB or {}
	local d = M4LevelGuideDB.plateDiag
	if not d then d = { n = 0 }; M4LevelGuideDB.plateDiag = d end
	d[key] = v
end

local function updatePlate(unit)
	if not (unit and C_NamePlate and C_NamePlate.GetNamePlateForUnit) then return end
	-- not in instances (nameplates there are protected; touching them broke Blizzard's own, 28.11.2026), never a
	-- forbidden plate
	if IsInInstance and IsInInstance() then return end
	local plate = C_NamePlate.GetNamePlateForUnit(unit)
	if plate and plate.IsForbidden and plate:IsForbidden() then return end
	plateDiag("n", ((M4LevelGuideDB and M4LevelGuideDB.plateDiag and M4LevelGuideDB.plateDiag.n) or 0) + 1)
	plateDiag("mobs", (function() local c = 0 for _ in pairs(mobsOfPlan()) do c = c + 1 end return c end)())
	if not plate then plateDiag("last", "no plate for " .. tostring(unit)) return end
	plateDiag("forbidden", plate.IsForbidden and plate:IsForbidden() or false)
	local g = UnitGUID(unit)
	if isSecret(g) then plateDiag("last", "secret guid"); return end   -- in combat on this client: keep what is shown
	local kind, kindQ, kindItem, npc, start
	if g then
		local typ, _, _, _, _, id = strsplit("-", g)
		npc = tonumber(id)
		local nm = UnitName(unit)
		if isSecret(nm) then nm = nil end
		if typ == "Creature" and npc then kind, kindQ, kindItem, start = plateKind(npc, nm) end
		plateDiag("last", ("%s npc %s kind %s"):format(tostring(typ), tostring(id), tostring(kind)))
		if kind then plateDiag("lastHit", ("npc %s kind %s"):format(tostring(id), tostring(kind))) end
	else
		plateDiag("last", "no guid")
	end
	-- the quest this mob counts for (QuestArea.MobNear: a later objective's mob right here - 04.12.2026)
	ns.plateQ = ns.plateQ or {}
	ns.plateQ[unit] = kind and kindQ ~= start and kindQ or nil
	local holder = plate.m4lgQuestIcon
	if not kind then if holder then holder:Hide() end return end
	if not holder then
		-- exactly as Questie draws its symbol: a frame created without parent, strata HIGH, then hung on the plate
		-- and placed at its left edge (a texture on the plate, or a frame created on it, stayed invisible)
		holder = CreateFrame("Frame")
		holder:SetFrameStrata("HIGH")
		holder:SetFrameLevel(10)
		holder:SetWidth(PLATE_SIZE)
		holder:SetHeight(PLATE_SIZE)
		holder:EnableMouse(false)
		holder:SetParent(plate)
		holder:SetPoint("LEFT", PLATE_X, PLATE_Y)
		holder.tex = holder:CreateTexture(nil, "ARTWORK")
		holder.tex:ClearAllPoints()
		holder.tex:SetAllPoints(holder)
		-- the yellow ! of a quest starting item over the symbol, overlapping its upper half (02.12.2026)
		holder.tex2 = holder:CreateTexture(nil, "OVERLAY")
		holder.tex2:SetSize(PLATE_SIZE, PLATE_SIZE)
		holder.tex2:SetPoint("CENTER", holder, "CENTER", 0, PLATE_SIZE * 0.45)
		holder.tex2:SetTexture(PLATE_ICON[4])
		-- the drop chance left of the bag
		holder.txt = holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		holder.txt:SetPoint("RIGHT", holder, "LEFT", -1, 0)
		plate.m4lgQuestIcon = holder
	end
	-- use: the icon of the item to use - the plan's, else the one QuestItem.lua found for the quest
	local useIcon
	if kind == 3 then
		useIcon = kindItem and ((C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(kindItem))
			or select(10, GetItemInfo(kindItem)))
		if not useIcon and ns.QuestItem then useIcon = select(3, ns.QuestItem(kindQ)) end
	end
	if useIcon then
		holder.tex:SetTexture(useIcon)
		holder.tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	else
		holder.tex:SetTexture(PLATE_ICON[kind])
		holder.tex:SetTexCoord(unpack(PLATE_COORD[kind] or PLATE_COORD[1]))
	end
	-- the drop chance next to the bag only when the player wants it (Settings.lua, Immersion, default off)
	local pct, corpses, fromAll
	if kind == 2 and ns.Setting and ns.Setting("plateChance") then pct, corpses, fromAll = dropChance(npc, kindQ, kindItem) end
	-- white: from all players, grey: only from own loot so far
	holder.tex2:SetShown(start and kind ~= 4 and true or false)
	holder.txt:SetText(pct and ((fromAll and "|cffffffff" or "|cffb0b0b0") .. pct .. "%|r") or "")
	holder:Show()
	plateDiag("shown", ("visible %s at %s,%s tex %s"):format(tostring(holder:IsVisible()), tostring(holder:GetLeft()),
		tostring(holder:GetTop()), tostring(holder.tex:GetTexture())))
end

local function updateAllPlates()
	if not (C_NamePlate and C_NamePlate.GetNamePlates) then return end
	for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
		local unit = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
		if unit then updatePlate(unit) end
	end
end

-- another guide chosen: its mobs and drop chances, the route drawn anew
if ns.On then
	ns.On("guide", function()
		plateMobs, planDrops = nil, nil
		pcall(updateAllPlates)
	end)end

-- the drop chance switched on / off in the settings: all plates anew
if ns.On then
	ns.On("settings", function(key) if key == "plateChance" then pcall(updateAllPlates) end end)
end

local plateFrame = CreateFrame("Frame")
plateFrame:RegisterEvent("NAME_PLATE_UNIT_ADDED")
plateFrame:RegisterEvent("NAME_PLATE_UNIT_REMOVED")
plateFrame:RegisterEvent("QUEST_LOG_UPDATE")
plateFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
plateFrame:RegisterEvent("LOOT_CLOSED")   -- a corpse looted: the own drop chance changed
plateFrame:RegisterEvent("GET_ITEM_INFO_RECEIVED")   -- an item name arrived: the exact objective can be checked
local platePending = false
plateFrame:SetScript("OnEvent", function(_, ev, unit)
	if ev == "NAME_PLATE_UNIT_ADDED" then
		local ok, err = pcall(updatePlate, unit)
		if not ok then plateDiag("err", tostring(err)) end
	elseif ev == "NAME_PLATE_UNIT_REMOVED" then
		local plate = C_NamePlate.GetNamePlateForUnit(unit)
		if plate and plate.IsForbidden and plate:IsForbidden() then plate = nil end
		if plate and plate.m4lgQuestIcon then plate.m4lgQuestIcon:Hide() end
		if ns.plateQ then ns.plateQ[unit] = nil end
	elseif not platePending then
		-- the log changed (an objective done) or the fight ended (GUIDs readable again): all plates, once
		platePending = true
		C_Timer.After(0.5, function() platePending = false; pcall(updateAllPlates) end)
	end
end)
