-- The quest area of an objective step (04.12.2026: "wir brauchen die Navigation zum Gebiet und das Gebiet selbst,
-- beides grafisch - dann sieht man, dass es zusammenhängt. KEIN PFEIL. Solange man im Gebiet ist (umspannt alle
-- Spawnpunkte), zeigt er nichts. Verlässt man es, führt er einen dahin, wo die Kills oder die Beute noch fehlen").
--
--   the area: the convex hull around all spawn points of the step (pts), PAD yards wider; one or two points: a circle
--   inside: nothing to lead - no line, no distance (the maps only draw the area)
--   left by more than LEAVE yards: "away" until the player is inside again; the way leads to the nearest spawn point
--   of an objective still open (the plan's obj[i].pts per objective when it has them, else all points; places
--   visited lately while collecting are left out)
-- All in world coordinates (yards). Guide.lua asks Update(step) every half second; MapRoute.lua draws ns.QuestArea.cur.
--   ns.QuestArea.Of(step) -> area { cont, poly = { {x, y}… }, pts = { {x, y, k}… } } or nil
--   ns.QuestArea.cur -> { s, area, away, inside, target = {x, y, k}, td = yards to it } for the current step, or nil

local _, ns = ...
local PAD, LEAVE, CIRCLE_MIN = 25, 40, 45   -- yards: hull margin, leaving margin, smallest circle radius
local A = { cur = nil }
ns.QuestArea = A
local cache = setmetatable({}, { __mode = "k" })

local function worldOf(m, x, y)
	if not (C_Map.GetWorldPosFromMapPos and CreateVector2D) then return end
	local ok, cont, wpos = pcall(C_Map.GetWorldPosFromMapPos, m, CreateVector2D(x, y))
	if ok and cont and wpos then return cont, wpos:GetXY() end
end
A.WorldOf = worldOf

-- world point -> map position on map m (nil when not on it)
function A.ToMap(cont, wx, wy, m)
	if not (C_Map.GetMapPosFromWorldPos and CreateVector2D) then return end
	local ok, _, mp = pcall(C_Map.GetMapPosFromWorldPos, cont, CreateVector2D(wx, wy), m)
	if ok and mp then return mp:GetXY() end
end

-- the convex hull (monotone chain), counter-clockwise
local function cross(o, a, b) return (a[1] - o[1]) * (b[2] - o[2]) - (a[2] - o[2]) * (b[1] - o[1]) end
local function hull(P)
	local p = {}
	for i, v in ipairs(P) do p[i] = v end
	table.sort(p, function(a, b) if a[1] ~= b[1] then return a[1] < b[1] end return a[2] < b[2] end)
	if #p < 3 then return p end
	local lower, upper = {}, {}
	for _, v in ipairs(p) do
		while #lower >= 2 and cross(lower[#lower - 1], lower[#lower], v) <= 0 do lower[#lower] = nil end
		lower[#lower + 1] = v
	end
	for i = #p, 1, -1 do
		local v = p[i]
		while #upper >= 2 and cross(upper[#upper - 1], upper[#upper], v) <= 0 do upper[#upper] = nil end
		upper[#upper + 1] = v
	end
	lower[#lower] = nil; upper[#upper] = nil
	for _, v in ipairs(upper) do lower[#lower + 1] = v end
	return lower
end

local function circle(cx, cy, r)
	local out = {}
	for i = 0, 15 do
		local a = i / 16 * 2 * math.pi
		out[#out + 1] = { cx + math.cos(a) * r, cy + math.sin(a) * r }
	end
	return out
end

function A.Of(s)
	if not (s and s.k == "objective" and type(s.pts) == "table" and s.pts[1] and #s.pts >= 3) then return nil end
	local a = cache[s]
	if a ~= nil then return a or nil end
	local m, P, cont = s.pts[1], {}, nil
	for i = 2, #s.pts - 1, 2 do
		local c, wx, wy = worldOf(m, s.pts[i], s.pts[i + 1])
		if c then
			cont = cont or c
			if c == cont then P[#P + 1] = { wx, wy, k = i / 2 } end
		end
	end
	if #P == 0 then cache[s] = false return nil end
	-- rounded like the game's own areas (04.12.2026: "geglättet, nicht so pixelig"): a ring of RING points PAD yards
	-- around every spawn point, the hull around all of them - straight sides, round corners (one or two points: a
	-- circle CIRCLE_MIN wide)
	local h0 = hull(P)
	local rad = #h0 < 3 and CIRCLE_MIN or PAD
	local ring = {}
	for _, v in ipairs(h0) do
		for i = 0, 23 do
			local an = i / 24 * 2 * math.pi
			ring[#ring + 1] = { v[1] + math.cos(an) * rad, v[2] + math.sin(an) * rad }
		end
	end
	local poly = hull(ring)
	if #poly < 3 then poly = circle(h0[1][1], h0[1][2], rad) end
	local cx, cy = 0, 0
	for _, v in ipairs(poly) do cx, cy = cx + v[1], cy + v[2] end
	cx, cy = cx / #poly, cy / #poly
	a = { cont = cont, poly = poly, pts = P, cx = cx, cy = cy }
	cache[s] = a
	return a
end

function A.Player()
	local m = C_Map.GetBestMapForUnit("player")
	local p = m and C_Map.GetPlayerMapPosition(m, "player")
	if not p then return end
	return worldOf(m, p:GetXY())
end

local function inside(poly, x, y)
	local pos, neg = false, false
	for i = 1, #poly do
		local a, b = poly[i], poly[i % #poly + 1]
		local c = (b[1] - a[1]) * (y - a[2]) - (b[2] - a[2]) * (x - a[1])
		if c > 0 then pos = true elseif c < 0 then neg = true end
		if pos and neg then return false end
	end
	return true
end

local function edgeDist(poly, x, y)
	local best = math.huge
	for i = 1, #poly do
		local a, b = poly[i], poly[i % #poly + 1]
		local dx, dy = b[1] - a[1], b[2] - a[2]
		local l2 = dx * dx + dy * dy
		local t = l2 > 0 and math.max(0, math.min(1, ((x - a[1]) * dx + (y - a[2]) * dy) / l2)) or 0
		local d = (a[1] + t * dx - x) ^ 2 + (a[2] + t * dy - y) ^ 2
		if d < best then best = d end
	end
	return math.sqrt(best)
end

-- the points where something is still missing: per objective (plan obj[i].pts = { m, x, y, … }) the open ones,
-- else all of the step's points; places visited lately while collecting left out (when any are left)
local function targets(s, a)
	local objs = s.q and C_QuestLog.GetQuestObjectives and C_QuestLog.GetQuestObjectives(s.q)
	local list
	if type(s.obj) == "table" and objs and #objs > 0 then
		for i, o in ipairs(s.obj) do
			local qo = objs[i]
			if type(o) == "table" and type(o.pts) == "table" and o.pts[1] and not (qo and qo.finished) then
				o.wpts = o.wpts or {}
				if #o.wpts == 0 then
					for j = 2, #o.pts - 1, 2 do
						local c, wx, wy = worldOf(o.pts[1], o.pts[j], o.pts[j + 1])
						if c == a.cont then o.wpts[#o.wpts + 1] = { wx, wy } end
					end
				end
				list = list or {}
				for _, v in ipairs(o.wpts) do list[#list + 1] = v end
			end
		end
	end
	if not list then
		list = a.pts
		local sp = ns.spots
		if sp and sp.visited and s.t ~= "kill" then
			local now, fresh = GetTime(), {}
			for _, v in ipairs(a.pts) do
				local seen = sp.visited[v.k]
				if not seen or now - seen > (sp.again or 300) then fresh[#fresh + 1] = v end
			end
			if #fresh > 0 then list = fresh end
		end
	end
	return list
end

-- the player stands in the step's area (Guide.lua: the walk to it is done - 04.12.2026)
function A.Inside(s)
	local a = A.Of(s)
	if not a then return false end
	local pc, px, py = A.Player()
	return pc == a.cont and inside(a.poly, px, py)
end

-- within yd of the step's area (inside counts)
function A.Near(s, yd)
	local a = A.Of(s)
	if not a then return false end
	local pc, px, py = A.Player()
	if pc ~= a.cont then return false end
	return inside(a.poly, px, py) or edgeDist(a.poly, px, py) <= yd
end

-- a living mob of quest q on a nameplate (MapRoute.lua ns.plateQ) - also outside the plan's spawn points
-- (04.12.2026: "es bleibt bei Laufen zur Abgabe, dabei steht so'n Vieh 10 m von mir weg - hier sind 10 Stück");
-- MobSeen: seconds since one was last seen
A.seen = {}
function A.MobNear(q)
	for unit, uq in pairs(ns.plateQ or {}) do
		if uq == q and UnitExists(unit) and not UnitIsDead(unit) then A.seen[q] = GetTime() return true end
	end
	return false
end
function A.MobSeen(q)
	if A.MobNear(q) then return 0 end
	return A.seen[q] and GetTime() - A.seen[q] or math.huge
end

-- the state for the current step (Guide.lua, every half second); nil when the step has no area
function A.Update(s)
	local a = A.Of(s)
	if not a then A.cur = nil return nil end
	local st = A.cur
	if not st or st.s ~= s then st = { s = s, area = a, away = false, inside = true }; A.cur = st end
	local pc, px, py = A.Player()
	if not pc or pc ~= a.cont then
		-- another continent / an instance: away, nothing to draw a way to
		st.away, st.inside, st.target, st.td = true, false, nil, nil
		return st
	end
	st.px, st.py = px, py
	st.inside = inside(a.poly, px, py)
	if st.away then
		if st.inside then st.away = false end
	elseif not st.inside and edgeDist(a.poly, px, py) > LEAVE then
		st.away = true
	end
	st.target, st.td = nil, nil
	if st.away then
		local best, bd = nil, math.huge
		for _, v in ipairs(targets(s, a)) do
			local d = (v[1] - px) ^ 2 + (v[2] - py) ^ 2
			if d < bd then best, bd = v, d end
		end
		if best then st.target, st.td = best, math.sqrt(bd) end
	end
	return st
end

-- for the maps: a short key of what is drawn (redraw when it changes)
function A.Key()
	local st = A.cur
	if not st then return "-" end
	if not st.away then return "in" end
	local t = st.target
	return ("away:%s:%d:%d"):format(t and tostring(t.k or t[1]) or "-", math.floor((st.px or 0) / 10), math.floor((st.py or 0) / 10))
end
