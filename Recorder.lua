-- m4-levelguide recorder (read-only, no game actions): what the character really does, as flat events in
-- M4LevelGuideDB.rec (format: addon/CONTRACT.md section 1). The companion uploads them; events up to
-- M4LevelGuideData.ack (data addon m4-levelguide_Data) are already on the server and are dropped at login.
-- Sparse: no OnUpdate. Positions every 5 s while moving; a 1 s ticker only while in combat, a 2 s ticker only while
-- regenerating after a fight; NPC sightings at most once per NPC, place and 10 minutes.
-- Nothing outside the game and no chat text is recorded. M4LevelGuideDB.recLevel = "basic" leaves out the world
-- survey (NPC sightings, respawns, offered quests) and gold / talents. A new installation chooses in the consent
-- window (Consent.lua), older ones are "full".
-- Other addon files subscribe to "landed", "hearth", "taximap" through ns.On(name, fn).

local ADDON, ns = ...

-- AFK, safe: in fights and instances the client hands out a secret value - testing it errors and taints the
-- execution (28.11.2026: an error every frame from the step clock, Blizzard's nameplates broke in a dungeon);
-- a secret value counts as not AFK
local function isAFK()
	local v = UnitIsAFK("player")
	if issecretvalue and issecretvalue(v) then return false end
	return v and true or false
end
local MAX, TRIM = 20000, 19000

-- tiny event bus shared with Guide.lua
local listeners = {}
function ns.On(name, fn)
	listeners[name] = listeners[name] or {}
	table.insert(listeners[name], fn)
end
local function fire(name, ...)
	local l = listeners[name]
	if not l then return end
	for i = 1, #l do pcall(l[i], ...) end
end
ns.Fire = fire

local rec            -- M4LevelGuideDB.rec once initialised
local now = GetTime

local function round(v, n)
	local m = 10 ^ n
	return math.floor(v * m + 0.5) / m
end

-- "full" or "basic": the answer of the consent window (Consent.lua; installations from before it: full).
-- basic: no world survey, no texts / catalog
local BASIC_DROP = { npc = true, resp = true, qo = true, qd = true, qtx = true, item = true, npcd = true, gos = true,
	role = true, vend = true, train = true, fp = true, objd = true, gold = true, rep = true }
local LOC = GetLocale and GetLocale() or "?"   -- the client's language: on "in" and on every event with names / texts
ns.Loc = LOC
local function recLevel()
	local db = M4LevelGuideDB
	local l = db and db.recLevel
	-- a new installation that has not answered the question yet (Consent.lua): basic until it does
	if l == nil and db and db.recAsk then return "basic" end
	return l == "basic" and "basic" or "full"
end
ns.RecLevel = recLevel

local function push(ev)
	if not rec then return end
	if BASIC_DROP[ev.e] and recLevel() == "basic" then return end
	rec.seq = rec.seq + 1
	ev.s = rec.seq
	ev.t = GetServerTime()
	local evs = rec.events
	evs[#evs + 1] = ev
	if #evs > MAX then
		-- drop the oldest in one go instead of shifting the whole buffer for every event
		local keep, cut = {}, #evs - TRIM
		for i = cut + 1, #evs do keep[#keep + 1] = evs[i] end
		rec.events = keep
	end
end
ns.Record = push

local function charKey()
	if M4LG_CharKey then return M4LG_CharKey() end
	local name, realm = UnitFullName("player")
	return ((realm and realm ~= "") and realm or "?") .. "-" .. (name or "?")
end

local function nameOf(key) return key and key:match("([^-]+)$") end

local function init()
	M4LevelGuideDB = M4LevelGuideDB or {}
	local db = M4LevelGuideDB
	local key = charKey()
	-- SavedVariables are account-wide but the contract has one recorder: another character's buffer is parked
	-- in recOther (nothing is lost) and comes back when that character logs in again
	if db.rec and db.rec.char and db.rec.char ~= key then
		db.recOther = db.recOther or {}
		db.recOther[db.rec.char] = db.rec
		db.rec = nil
	end
	if not db.rec then
		db.rec = (db.recOther and db.recOther[key]) or { v = 1, char = key, seq = 0, events = {} }
		if db.recOther then db.recOther[key] = nil end
	end
	rec = db.rec
	rec.v, rec.char, rec.seq, rec.events = 1, key, rec.seq or 0, rec.events or {}
	-- drop what the server already has (only an ack meant for this character)
	local data = M4LevelGuideData
	local ack = data and tonumber(data.ack)
	local planChar = data and data.plan and data.plan.char
	if not (ack and (not planChar or nameOf(planChar) == nameOf(key))) then ack = nil end
	-- every character's ack (companion from 30.11.2026): this character's own
	if data and type(data.acks) == "table" then ack = tonumber(data.acks[key]) or ack end
	if ack then
		local keep = {}
		for _, ev in ipairs(rec.events) do if (ev.s or 0) > ack then keep[#keep + 1] = ev end end
		rec.events = keep
	end
end

-- The client hands out "secret" values for other units in combat (health, sometimes more): comparing or
-- doing math with one raises an error and taints the call - Blizzard's own nameplates broke from it. Every
-- unit value is checked with issecretvalue before it is used; a secret one is simply not used.
local function secret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end
-- a unit value that is safe to use (nil when secret)
local function open(v) if v ~= nil and not secret(v) then return v end end

-- position ------------------------------------------------------------------------------------------------
local lastM, lastX, lastY, lastZoneM = nil, 0, 0, nil
local function playerPos()
	local m = C_Map.GetBestMapForUnit("player")
	if not m then return end
	local p = C_Map.GetPlayerMapPosition(m, "player")
	if not p then return end
	local x, y = p:GetXY()
	if not x then return end
	return m, x, y
end
-- the same, at most once per second (nameplates come in bursts)
local posAt, posM, posX, posY = -100
local function pos1s()
	if now() - posAt >= 1 then
		posAt = now()
		posM, posX, posY = playerPos()
	end
	return posM, posX, posY
end
-- m, x, y of the player rounded for an event (nil, nil, nil without a map position)
local function where()
	local m, x, y = playerPos()
	if not m then return end
	return m, round(x, 4), round(y, 4)
end

local function pct(cur, mx)
	cur, mx = open(cur), open(mx)
	if not cur or not mx or mx <= 0 then return nil end
	return math.floor(cur * 100 / mx + 0.5)
end
local function hpPct() return pct(UnitHealth("player"), UnitHealthMax("player")) end
-- Which unit values does the client keep secret where? Forever (Midnight addon rules) hid the player's health in
-- fights and regeneration (regen events without h0 / h1, 0.8-0.9.2) and every NPC's max health (npcd without hx).
-- Once per session and context: { e = "sec", w = "cbt" | "ooc", h, hm, p, th, thm }  1 = secret, 0 = readable,
-- nil = no such unit. Only reports - a secret value is never worked around.
local secSeen = {}
local function probeSecret(w)
	if secSeen[w] or issecretvalue == nil then return end
	secSeen[w] = true
	local function s(v) if v == nil then return nil end return issecretvalue(v) and 1 or 0 end
	local hasT = UnitExists("target")
	push({ e = "sec", w = w, h = s(UnitHealth("player")), hm = s(UnitHealthMax("player")),
		p = s(UnitPower("player")), th = hasT and s(UnitHealth("target")) or nil,
		thm = hasT and s(UnitHealthMax("target")) or nil })
end
-- the primary power in percent and its type (0 mana, 1 rage, 3 energy)
local function powPct()
	local pt = open(UnitPowerType("player")) or 0
	return pct(UnitPower("player", pt), UnitPowerMax("player", pt)), pt
end

local onTaxi, taxiFrom, taxiTo, taxiStart = false, nil, nil, nil
local taxiFromID, taxiToID, taxiCost
local function checkTaxi()
	local t = UnitOnTaxi("player") and true or false
	if t == onTaxi then return end
	onTaxi = t
	if t then
		taxiStart = now()
	else
		local d = taxiStart and round(now() - taxiStart, 0) or nil
		local to = taxiTo or GetSubZoneText() or GetZoneText()
		push({ e = "fly", from = taxiFrom, to = to, d = d, fn = taxiFromID, tn = taxiToID, c = taxiCost, loc = LOC })
		-- the duration of this flight, for the next one on the same route (the guide shows the time left)
		if taxiFrom and to and d and d > 5 then
			M4LevelGuideDB.flightTimes = M4LevelGuideDB.flightTimes or {}
			M4LevelGuideDB.flightTimes[taxiFrom .. " > " .. to] = d
		end
		fire("landed", taxiFrom, to)
		taxiFrom, taxiTo, taxiStart, taxiFromID, taxiToID, taxiCost = nil, nil, nil, nil, nil, nil
	end
end
ns.TaxiTo = function() return taxiTo end
-- the flight under way: seconds since take-off and the known duration of this route (nil if never flown)
ns.Flight = function()
	if not (onTaxi and taxiStart) then return nil end
	local known = taxiFrom and taxiTo and M4LevelGuideDB.flightTimes and M4LevelGuideDB.flightTimes[taxiFrom .. " > " .. taxiTo]
	return now() - taxiStart, known, taxiTo
end

-- respawn watch: kill spots the player has not left yet (see "npc sightings")
local killSpots, nKillSpots = {}, 0
local CELLS = 40           -- sighting / respawn grid per zone map (a zone of 3000 yd: 75 yd cells)

local function posTick()
	if not rec then return end
	checkTaxi()
	local m, x, y = playerPos()
	if not m then return end
	-- left a kill spot (more than one cell away): no respawn can be seen there any more
	if nKillSpots > 0 then
		for k, ks in pairs(killSpots) do
			if ks.m ~= m or math.abs(ks.x - x) * CELLS > 1.5 or math.abs(ks.y - y) * CELLS > 1.5 or now() - ks.t > 900 then
				killSpots[k] = nil; nKillSpots = nKillSpots - 1
			end
		end
	end
	if m == lastM and math.abs(x - lastX) < 0.0004 and math.abs(y - lastY) < 0.0004 then return end
	lastM, lastX, lastY = m, x, y
	-- how fast and how: speed now (yd/s; run 7, mount ~9.8 / ~11.2), mounted, swimming
	local sp = open(GetUnitSpeed and GetUnitSpeed("player"))
	push({ e = "pos", m = m, x = round(x, 4), y = round(y, 4), z = GetZoneText(),
		sp = sp and round(sp, 1) or nil, mt = (IsMounted and IsMounted()) and true or nil,
		sw = (IsSwimming and IsSwimming()) and true or nil })
end

-- units ---------------------------------------------------------------------------------------------------------
local function npcID(guid)
	local kind, _, _, _, _, id = strsplit("-", guid)
	if kind == "Creature" or kind == "Vehicle" then return tonumber(id) end
end
local function guidKind(guid)
	local kind, _, _, _, _, id = strsplit("-", guid)
	if kind == "Creature" or kind == "Vehicle" then return "npc", tonumber(id) end
	if kind == "GameObject" then return "obj", tonumber(id) end
end
-- elite / rare in short (normal = nil)
local CLS = { elite = "e", rare = "r", rareelite = "re", worldboss = "b", trivial = "t", minus = "m" }
local function unitCls(unit)
	local c = open(UnitClassification and UnitClassification(unit))
	return c and CLS[c]
end

-- kills -----------------------------------------------------------------------------------------------------
-- fights[guid] = time of the first own damage (number) or false once the kill is recorded
local fights, levels, classes = {}, {}, {}
local playerGUID, lastKillAt, lastQuestAt = nil, -100, -100
local fight          -- the fight under way (PLAYER_REGEN_DISABLED .. ENABLED), see "fights"

local function noteLevel(unit)
	local g = UnitGUID(unit)
	if g and not secret(g) and fights[g] ~= nil then
		local l = UnitLevel(unit)
		if l and not secret(l) and l > 0 then levels[g] = l end
		classes[g] = classes[g] or unitCls(unit)
		local n = UnitName(unit)   -- (the kill counter's name)
		if n and not secret(n) then ns.mobName = ns.mobName or {}; ns.mobName[g] = n end
	end
end

local function startFight(guid)
	if fights[guid] == nil and npcID(guid) then
		fights[guid] = now()
		-- the mob's level, if it is the target or under the mouse right now
		if UnitGUID("target") == guid then noteLevel("target")
		elseif UnitGUID("mouseover") == guid then noteLevel("mouseover") end
	end
end

local function noteKillSpot(id, guid, m, x, y)
	if not (id and m) or recLevel() == "basic" then return end
	local key = id .. ":" .. m .. ":" .. math.floor(x * CELLS) .. ":" .. math.floor(y * CELLS)
	if not killSpots[key] then nKillSpots = nKillSpots + 1 end
	killSpots[key] = { t = now(), guid = guid, m = m, x = x, y = y }
	if nKillSpots > 200 then wipe(killSpots); nKillSpots = 0 end
end

local function recordKill(guid, d, name)
	local id = guid and npcID(guid)
	local m, x, y = where()
	lastKillAt = now()
	if fight then fight.n = fight.n + 1; fight.lastMob, fight.lastL = id or fight.lastMob, guid and levels[guid] or fight.lastL end
	push({ e = "kill", id = id, l = guid and levels[guid], d = d, pl = UnitLevel("player"),
		c = guid and classes[guid], m = m, x = x, y = y })
	noteKillSpot(id, guid, m, x, y)
	if guid then levels[guid], classes[guid] = nil, nil end
	if ns.onKill then pcall(ns.onKill, id) end
	-- the kill counter (plan window, tab "Kills")
	local mn = ns.mobName
	if ns.CountKill then pcall(ns.CountKill, id, name or (guid and mn and mn[guid])) end
	if guid and mn then mn[guid] = nil end   -- the guide: a place of a collect objective is done
end

local function killed(guid)
	local t0 = fights[guid]
	if not t0 then return end
	fights[guid] = false
	recordKill(guid, round(now() - t0, 1))
end

-- (combat log closed to addons on Forever - kept for a client that opens it again, never registered)
local DAMAGE = { SWING_DAMAGE = true, RANGE_DAMAGE = true, SPELL_DAMAGE = true, SPELL_PERIODIC_DAMAGE = true,
	DAMAGE_SHIELD = true }
local function onCombatLog()
	local _, sub, _, src, _, _, _, dst = CombatLogGetCurrentEventInfo()
	if sub == "UNIT_DIED" then
		if dst and fights[dst] then killed(dst) end
	elseif src == playerGUID or (src and src == UnitGUID("pet")) then
		if DAMAGE[sub] and dst then startFight(dst)
		elseif sub == "PARTY_KILL" and dst then killed(dst) end
	end
end

-- fallback when the combat log is closed to addons: hostile units we see (target, mouseover, nameplates)
-- that we are fighting (on their threat list), and die untapped by others. Health is not looked at (a secret
-- value in combat on this client); being on the unit's threat list while in combat says the fight is on.
local function onUnitHealth(unit)
	if unit == "player" then
		-- the lowest own health in this fight (own values are not secret; checked anyway)
		if fight then
			local h = hpPct()
			if h and (not fight.hm or h < fight.hm) then fight.hm = h end
		end
		return
	end
	if not (unit == "target" or unit == "mouseover" or unit:sub(1, 9) == "nameplate") then return end
	local g = UnitGUID(unit)
	if not g or secret(g) then return end
	local f = fights[g]
	if f == false then return end
	local dead = UnitIsDead(unit)
	if secret(dead) then return end
	if dead then
		local tapped = UnitIsTapDenied(unit)
		if f and not secret(tapped) and not tapped then noteLevel(unit); killed(g) end
	elseif f == nil then
		local inCombat, hostile = UnitAffectingCombat("player"), UnitCanAttack("player", unit)
		local threat = UnitThreatSituation("player", unit)
		if inCombat and hostile and not secret(hostile) and threat ~= nil and not secret(threat) then
			startFight(g)
			noteLevel(unit)
		end
	else
		noteLevel(unit)
	end
end

-- The kill as the game reports it in chat: "%s stirbt, Ihr bekommt %d Erfahrung." (COMBATLOG_XPGAIN_FIRSTPERSON
-- and its variants with rest bonus / group). 27.11.2026: no kill had ever been recorded - the combat log is closed
-- and health / threat of a mob are secret in combat, so the fallback above never saw a fight start. The XP line
-- comes for every kill that gives XP; the mob is the target when its name matches (then with NPC id, level and
-- fight time when the fight was seen starting). Only the system XP line is parsed, never chat.
local XP_KILL_PAT
do
	local g = COMBATLOG_XPGAIN_FIRSTPERSON
	local after = g and g:match("^%%s([^,%%]+)")   -- " stirbt"
	if after then XP_KILL_PAT = "^(.-)" .. after:gsub("%p", "%%%0") end
end
local function onXPMessage(msg)
	if not (XP_KILL_PAT and msg) or secret(msg) then return end
	local name = msg:match(XP_KILL_PAT)
	if not name or now() - lastKillAt < 1 then return end   -- counted already (UNIT_HEALTH saw it die)
	local guid
	local g, n = UnitGUID("target"), UnitName("target")
	if g and n and not secret(g) and not secret(n) and n == name and fights[g] ~= false then guid = g end
	if guid then
		noteLevel("target")
		local t0 = fights[guid]
		fights[guid] = false
		recordKill(guid, t0 and round(now() - t0, 1) or nil, name)
	else
		recordKill(nil, nil, name)
	end
end

local function clearFights()
	for g, v in pairs(fights) do
		if v == false or (now() - v) > 120 then fights[g] = nil; levels[g] = nil; classes[g] = nil; if ns.mobName then ns.mobName[g] = nil end end
	end
end

-- xp ---------------------------------------------------------------------------------------------------------
local prevXP, prevMax, prevLevel
local pendingXP = 0
local function flushXP()
	if pendingXP <= 0 then return end
	local src = "other"
	if now() - lastQuestAt < 2.5 then src = "quest" elseif now() - lastKillAt < 2.5 then src = "kill" end
	-- XP from a fight that neither a turn-in nor a recognised kill explains (the chat line not matched): a kill
	if src == "other" and (InCombatLockdown() or now() - (ns.combatEndAt or -100) < 3) then
		src = "kill"
		recordKill(nil, nil)
	end
	push({ e = "xp", v = pendingXP, src = src })
	pendingXP = 0
end
local function onXP()
	local xp, mx, lvl = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
	if mx == 0 then return end
	if prevXP then
		local d
		if lvl > prevLevel then d = (prevMax - prevXP) + xp else d = xp - prevXP end
		if d > 0 then
			-- the kill / turn-in event can come a moment after the XP: classify a little later
			if pendingXP == 0 then C_Timer.After(0.4, flushXP) end
			pendingXP = pendingXP + d
		end
	end
	prevXP, prevMax, prevLevel = xp, mx, lvl
end

-- fights ---------------------------------------------------------------------------------------------------------
-- One event per fight (out of combat -> in combat -> out): length, own health / power before, after and lowest,
-- kills in it, the most mobs fighting the player at once (nameplates in combat with us on their threat list,
-- counted every second while in combat), the first mob (target at the start), died in it, and where.
--   { e = "fight", d, h0, h1, hm, p0, p1, pt, n, mx, id, l, c, dd, m, x, y }   n = 0 and not dd: fled / evaded
local combatTicker
local function mobsInCombat()
	local n = 0
	if C_NamePlate and C_NamePlate.GetNamePlates then
		for _, plate in ipairs(C_NamePlate.GetNamePlates() or {}) do
			local u = plate.namePlateUnitToken or (plate.UnitFrame and plate.UnitFrame.unit)
			if u then
				local inC = UnitAffectingCombat(u)
				local th = UnitThreatSituation("player", u)
				if inC ~= nil and not secret(inC) and inC and th ~= nil and not secret(th) then n = n + 1 end
			end
		end
	end
	if n == 0 and UnitExists("target") then
		local can = UnitCanAttack("player", "target")
		if can and not secret(can) then n = 1 end
	end
	return n
end
local function combatTick()
	if not fight then return end
	local h = hpPct()
	if h and (not fight.hm or h < fight.hm) then fight.hm = h end
	local n = mobsInCombat()
	if n > fight.mx then fight.mx = n end
	if isAFK() then fight.afk = true end
end

-- regeneration ---------------------------------------------------------------------------------------------------
-- After a fight: how long until health (and mana) are full again, from where, eating / drinking in between.
--   { e = "regen", d, h0, p0, h1, p1, pt, eat, ok, afk, hs }   ok = false: a new fight / death / 10 min came first;
--   hs = the player's health was secret (0.9.3+): "full" cannot be seen, d runs to the next fight / 10 min
local regen, regenTicker
local eatStart, eatH0, eatP0, eatKind
local function isFull(h, p, pt)
	return (h or 0) >= 99 and (pt ~= 0 or (p or 0) >= 99)
end
local function endRegen(ok)
	if regenTicker then regenTicker:Cancel(); regenTicker = nil end
	if not regen then return end
	local p, pt = powPct()
	push({ e = "regen", d = round(now() - regen.t0, 0), h0 = regen.h0, p0 = regen.p0, h1 = hpPct(), p1 = p, pt = pt,
		eat = regen.eat or nil, ok = ok and true or false, afk = regen.afk or nil, hs = regen.hs or nil })
	regen = nil
end
local function regenTick()
	if not regen then return end
	if UnitIsDeadOrGhost("player") then endRegen(false); return end
	if isAFK() then regen.afk = true end
	if eatStart then regen.eat = true end
	probeSecret("ooc")
	local p, pt = powPct()
	local h = hpPct()
	if h == nil then regen.hs = true end   -- health secret: "full" cannot be seen, the event ends as ok = false
	if isFull(h, p, pt) then endRegen(true)
	elseif now() - regen.t0 > 600 then endRegen(false) end
end
local function startRegen()
	endRegen(false)
	if UnitIsDeadOrGhost("player") then return end
	local h = hpPct()
	local p, pt = powPct()
	if isFull(h, p, pt) then return end
	regen = { t0 = now(), h0 = h, p0 = p }
	regenTicker = C_Timer.NewTicker(2, regenTick)
end

local function startCombat()
	local h = hpPct()
	local p, pt = powPct()
	local m, x, y = where()
	local id, l, c
	local g = UnitGUID("target")
	if g and not secret(g) then
		id = npcID(g)
		local lv = open(UnitLevel("target"))
		l = (lv and lv > 0) and lv or nil
		c = unitCls("target")
	end
	fight = { t0 = now(), h0 = h, p0 = p, pt = pt, hm = h, n = 0, mx = 0, id = id, l = l, c = c, m = m, x = x, y = y }
	probeSecret("cbt")
	if combatTicker then combatTicker:Cancel() end
	combatTicker = C_Timer.NewTicker(1, combatTick)
	C_Timer.After(0.2, combatTick)
end
local function endCombat()
	if combatTicker then combatTicker:Cancel(); combatTicker = nil end
	if not fight then return end
	local p, h = powPct(), hpPct()
	if h and fight.hm and h < fight.hm then fight.hm = h end
	push({ e = "fight", d = round(now() - fight.t0, 1), h0 = fight.h0, h1 = h, hm = fight.hm, p0 = fight.p0,
		p1 = p, pt = fight.pt, n = fight.n, mx = fight.mx, id = fight.id, l = fight.l, c = fight.c,
		dd = fight.died or nil, afk = fight.afk or nil, m = fight.m, x = fight.x, y = fight.y })
	fight = nil
end

-- npc sightings and respawns --------------------------------------------------------------------------------------
-- NPCs seen on nameplates, as target or under the mouse: id, level, elite/rare, reaction, at the player's position
-- (the client gives no positions of other units; nameplates reach ~40 yd). Once per NPC id, map cell (CELLS x CELLS
-- per zone map) and NPC_EVERY seconds - spawn places and density instead of QuestieDB.
--   { e = "npc", id, l, c, r, m, x, y, src }   r = UnitReaction (1 hostile .. 4 neutral .. 8), src t / m / np
-- Respawn: a mob of the same id appearing (GUID never seen before) in the cell of a kill of that id, while the
-- player stayed near the spot (posTick drops spots the player left):  { e = "resp", id, d, m, x, y }
local NPC_EVERY = 600
local seenAt, nSeen = {}, 0          -- "id:m:cx:cy" -> last sighting event
local firstSeen, nFirst = {}, 0      -- guid -> time first seen (for respawns)
local function sight(unit, src)
	if recLevel() == "basic" then return end
	local g = UnitGUID(unit)
	if not g or secret(g) then return end
	local id = npcID(g)
	if not id then return end
	local dead = UnitIsDead(unit)
	if dead == nil or secret(dead) or dead then return end
	local m, x, y = pos1s()
	if not m then return end
	local cx, cy = math.floor(x * CELLS), math.floor(y * CELLS)
	local key = id .. ":" .. m .. ":" .. cx .. ":" .. cy
	local t = now()
	local first = firstSeen[g]
	if not first then
		first = t
		firstSeen[g] = t
		nFirst = nFirst + 1
		if nFirst > 3000 then wipe(firstSeen); nFirst = 0 end
	end
	local ks = killSpots[key]
	if ks and g ~= ks.guid and first > ks.t and t - ks.t > 15 then
		push({ e = "resp", id = id, d = round(t - ks.t, 0), m = m, x = round(x, 4), y = round(y, 4) })
		killSpots[key] = nil; nKillSpots = nKillSpots - 1
	end
	local last = seenAt[key]
	if last and t - last < NPC_EVERY then return end
	if not last then
		nSeen = nSeen + 1
		if nSeen > 5000 then wipe(seenAt); nSeen = 0 end
	end
	seenAt[key] = t
	local l = open(UnitLevel(unit))
	push({ e = "npc", id = id, l = (l and l > 0) and l or nil, c = unitCls(unit), r = open(UnitReaction(unit, "player")),
		m = m, x = round(x, 4), y = round(y, 4), src = src })
end

-- loot ---------------------------------------------------------------------------------------------------------
-- Every corpse / object looted, with what it had: the drop chances of quest items (looted with the item / looted
-- at all, per mob) come from these across all players - QuestieDB has none.
--   { e = "loot", id = <npc or object id>, src = "npc" | "obj", items = "*11478:1,4306:2", sp, ct, m, x, y }
-- once per corpse (GUID) and way of looting; an empty corpse too (items = "") - it counts as a loot without the
-- item. sp / ct: the spell cast right before (skinning, herb gathering, mining, opening) and its real cast time.
local lootedGUIDs, lootedCount = {}, 0
local lastCast        -- { sp, ct, at } the last own cast that succeeded
local castStart = {}  -- castGUID -> { sp, t0 }
local function onLootOpened()
	if not GetNumLootItems then return end
	M4LevelGuideDB.lootDiag = M4LevelGuideDB.lootDiag or {}
	local diag = M4LevelGuideDB.lootDiag
	diag.opened = (diag.opened or 0) + 1
	diag.sourceAPI = GetLootSourceInfo ~= nil
	local bySource = {}   -- guid -> { "item:n", ... }
	local loose = {}      -- items without a known source (no GetLootSourceInfo on this client)
	for slot = 1, GetNumLootItems() do
		local link = GetLootSlotLink and GetLootSlotLink(slot)
		local itemID = link and not secret(link) and tonumber(link:match("item:(%d+)"))
		local _, _, qty, _, _, _, isQuest = GetLootSlotInfo(slot)
		if itemID then
			local e = itemID .. ":" .. ((qty and not secret(qty)) and qty or 1)
			if isQuest and not secret(isQuest) then table.insert(loose, 1, "*" .. e) else loose[#loose + 1] = e end
		end
		local src = GetLootSourceInfo and { GetLootSourceInfo(slot) } or {}
		for i = 1, #src - 1, 2 do
			local g = src[i]
			if g and not secret(g) then
				local t = bySource[g]
				if not t then t = {}; bySource[g] = t end
				if itemID then
					local n = src[i + 1] or qty or 1
					if secret(n) then n = 1 end
					local e = itemID .. ":" .. n
					if isQuest and not secret(isQuest) then table.insert(t, 1, "*" .. e) else t[#t + 1] = e end
				end
			end
		end
	end
	-- no source known (the client has no GetLootSourceInfo, or only money / nothing in it): the target, when
	-- dead, is the corpse - with all items of the window
	local tg = UnitGUID("target")
	if tg and not secret(tg) and not bySource[tg] and not next(bySource) then
		local dead = UnitIsDead("target")
		if not secret(dead) and dead then bySource[tg] = loose end
	end
	diag.lastItems = table.concat(loose, ",")
	diag.lastSources = 0
	for _ in pairs(bySource) do diag.lastSources = diag.lastSources + 1 end
	-- skinning / gathering / opening: the cast that ended right before the window opened
	local sp, ct
	if lastCast and now() - lastCast.at < 1.5 then sp, ct = lastCast.sp, lastCast.ct end
	local m, x, y = where()
	for g, items in pairs(bySource) do
		local key = sp and (g .. ":" .. sp) or g
		if not lootedGUIDs[key] then
			lootedGUIDs[key] = true
			lootedCount = lootedCount + 1
			local src, id = guidKind(g)
			if src and id then
				local s = table.concat(items, ",")
				if #s > 120 then s = s:sub(1, 120):gsub(",[^,]*$", "") end
				push({ e = "loot", id = id, src = src, items = s, sp = sp, ct = ct, m = m, x = x, y = y })
				-- kept locally too (like objLog)
				M4LevelGuideDB.lootLog = M4LevelGuideDB.lootLog or {}
				local ll = M4LevelGuideDB.lootLog
				ll[#ll + 1] = { id = id, src = src, items = s, sp = sp, at = date("%Y-%m-%d %H:%M:%S") }
				if #ll > 5000 then table.remove(ll, 1) end
			end
		end
	end
	if lootedCount > 500 then wipe(lootedGUIDs); lootedCount = 0 end
end

-- casts ------------------------------------------------------------------------------------------------------------
-- Own casts with a cast time that succeeded out of combat (gathering, opening, healing up, mount):
--   { e = "cast", sp = spell id, ct = real cast time s, m, x, y }   (Casts.lua keeps more detail locally)
local function onCastStart(unit, castGUID, spellID)
	if unit ~= "player" or not castGUID then return end
	castStart[castGUID] = { sp = spellID, t0 = now() }
end
local function onCastEnd(unit, castGUID)
	if unit ~= "player" or not castGUID then return end
	castStart[castGUID] = nil
end
local function onCastSucceeded(spellID, castGUID)
	local cs = castGUID and castStart[castGUID]
	castStart[castGUID or 0] = nil
	local ct = cs and round(now() - cs.t0, 1) or 0
	lastCast = { sp = spellID, ct = ct, at = now() }
	if cs and ct >= 0.4 and not InCombatLockdown() then
		local m, x, y = where()
		push({ e = "cast", sp = spellID, ct = ct, m = m, x = x, y = y })
	end
	if next(castStart) then
		for k, v in pairs(castStart) do if now() - v.t0 > 60 then castStart[k] = nil end end
	end
end

-- quest times ----------------------------------------------------------------------------------------------------
-- How long a quest takes, accept -> objectives done -> turned in, for the planner and the guide window:
-- M4LevelGuideDB.questTimes["Realm-Name"][questID] = { a = accepted (server time), c = objectives done, t = turned
-- in, on = seconds online while it was open and not done (not AFK; quests done side by side each count fully),
-- con = on at "done" }. a is nil for quests taken before this was recorded.
local QT_TICK = 5
local function questTimes()
	M4LevelGuideDB.questTimes = M4LevelGuideDB.questTimes or {}
	local key = charKey()
	local t = M4LevelGuideDB.questTimes[key]
	if not t then t = {}; M4LevelGuideDB.questTimes[key] = t end
	return t
end
local function qtEntry(q, create)
	local t = questTimes()
	local e = t[q]
	if not e and create then e = { on = 0 }; t[q] = e end
	return e
end
local function qtDone(q)
	local e = qtEntry(q, true)
	if not e.c then e.c, e.con = GetServerTime(), e.on end
end
local function qtTick()
	if isAFK() then return end
	for q, e in pairs(questTimes()) do
		if not e.c and not e.t then
			if C_QuestLog.GetLogIndexForQuestID(q) then e.on = (e.on or 0) + QT_TICK
			elseif not e.gone then e.gone = GetServerTime() end   -- abandoned
		end
	end
end
-- for the guide window: seconds online so far (or until done), done?, accept time known?
ns.QuestTime = function(q)
	local e = q and qtEntry(q)
	if not e then return end
	return e.c and e.con or e.on, e.c ~= nil, e.a ~= nil
end

-- quests -------------------------------------------------------------------------------------------------------
local have = {}   -- have[questID][objectiveIndex] = numFulfilled
local function scanLog(silent)
	for i = 1, C_QuestLog.GetNumQuestLogEntries() do
		local info = C_QuestLog.GetInfo(i)
		if info and not info.isHeader and info.questID and info.questID > 0 then
			local q = info.questID
			local h = have[q]
			if not h then h = {}; have[q] = h end
			for k, o in ipairs(C_QuestLog.GetQuestObjectives(q) or {}) do
				local n = o.numFulfilled or (o.finished and 1 or 0)
				if h[k] and n > h[k] and not silent then
					-- where it happened (our own data instead of Questie's): the player's place, the objective's
					-- type and text, the target / the object under the mouse (a looted chest, a read tablet)
					local m, x, y = playerPos()
					-- (never another player's name)
					local what = (not UnitIsPlayer("target")) and UnitName("target") or nil
					if not what and not UnitExists("target") then
						what = (GameTooltipTextLeft1 and GameTooltip:IsShown() and GameTooltipTextLeft1:GetText()) or nil
					end
					if what and issecretvalue and issecretvalue(what) then what = nil end
					push({ e = "qp", q = q, o = k, h = n, n = o.numRequired,
						m = m, x = x and round(x, 4), y = y and round(y, 4), ot = o.type, what = what, loc = what and LOC or nil })
					M4LevelGuideDB.objLog = M4LevelGuideDB.objLog or {}
					local log = M4LevelGuideDB.objLog
					log[#log + 1] = { q = q, o = k, h = n, n = o.numRequired, type = o.type, text = o.text,
						m = m, x = x and round(x, 4), y = y and round(y, 4), what = what, at = date("%Y-%m-%d %H:%M:%S") }
					if #log > 5000 then table.remove(log, 1) end
				end
				h[k] = n
			end
			if C_QuestLog.IsComplete(q) then qtDone(q) else qtEntry(q, true) end
		end
	end
end
local scanPending = false
local function scanLater()
	scanPending = false
	scanLog(false)
end

-- quest givers / offered quests / rewards ------------------------------------------------------------------------
-- The NPC (or object) whose quest window is open: id, "npc" / "obj", where the player stands.
local function questGiver()
	local g = UnitGUID("questnpc") or UnitGUID("npc")
	if not g or secret(g) then return end
	return guidKind(g)
end
local pendingGiver     -- { q, id, gs, m, x, y, at } from QUEST_DETAIL, for the next QUEST_ACCEPTED
local pendingTurnin    -- { id, gs, m, x, y, mo, at } from QUEST_COMPLETE, for QUEST_TURNED_IN
local rewardChoice     -- item id of the chosen reward (GetQuestReward hook)
local turnedIn = {}    -- questID -> time, so QUEST_REMOVED after a turn-in is no abandon
-- Which quests an NPC offers (the "!" of the game, what really exists on Forever): once per NPC and list a session.
--   { e = "qo", npc, gs, q = "123,456", n, m, x, y, src = "gossip" | "greet" | "detail" }
local offeredSeen = {}
local function recordOffered(ids, src)
	if #ids == 0 then return end
	local gs, id = questGiver()
	local list = table.concat(ids, ",")
	if #list > 200 then list = list:sub(1, 200):gsub(",[^,]*$", "") end
	local key = tostring(id) .. ":" .. list
	if offeredSeen[key] then return end
	offeredSeen[key] = true
	local m, x, y = where()
	push({ e = "qo", npc = id, gs = gs, q = list, n = #ids, m = m, x = x, y = y, src = src })
end
local function onGossipShow()
	if not (C_GossipInfo and C_GossipInfo.GetAvailableQuests) then return end
	local ids = {}
	for _, qi in ipairs(C_GossipInfo.GetAvailableQuests() or {}) do
		local q = qi and open(qi.questID)
		if type(q) == "number" and q > 0 then ids[#ids + 1] = q end
	end
	recordOffered(ids, "gossip")
end
local function onQuestGreeting()
	if not (GetNumAvailableQuests and GetAvailableQuestInfo) then return end
	local ids = {}
	for i = 1, GetNumAvailableQuests() do
		local r = { GetAvailableQuestInfo(i) }
		local q = r[5]
		if type(q) == "number" and not secret(q) and q > 0 then ids[#ids + 1] = q end
	end
	recordOffered(ids, "greet")
end
local function onQuestDetail()
	local q = GetQuestID and open(GetQuestID())
	if type(q) ~= "number" or q <= 0 then return end
	local gs, id = questGiver()
	local m, x, y = where()
	pendingGiver = { q = q, id = id, gs = gs, m = m, x = x, y = y, at = now() }
	recordOffered({ q }, "detail")
end
local function onQuestComplete()
	local gs, id = questGiver()
	local m, x, y = where()
	local mo = GetRewardMoney and open(GetRewardMoney())
	pendingTurnin = { id = id, gs = gs, m = m, x = x, y = y, mo = (mo and mo > 0) and mo or nil, at = now() }
	rewardChoice = nil
end
local function onQuestRemoved(q)
	if type(q) ~= "number" or q <= 0 then return end
	C_Timer.After(1, function()
		if turnedIn[q] and now() - turnedIn[q] < 10 then return end
		if C_QuestLog.IsQuestFlaggedCompleted and C_QuestLog.IsQuestFlaggedCompleted(q) then return end
		push({ e = "qx", q = q })
		local e = qtEntry(q)
		if e and not e.gone then e.gone = GetServerTime() end
	end)
end

-- eating / drinking ----------------------------------------------------------------------------------------------
-- { e = "eat", d, k = "f" | "d" | "fd", h0, h1, p0, p1 }  food / drink / both, own health and power before / after
local FOOD = { Food = "f", Drink = "d", Essen = "f", Trinken = "d", ["Essen & Trinken"] = "fd" }
local function spellName(id)
	if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
	if GetSpellInfo then return (GetSpellInfo(id)) end
end
local function eatingKind()
	local f, d = false, false
	for i = 1, 40 do
		local name
		if C_UnitAuras and C_UnitAuras.GetBuffDataByIndex then
			local a = C_UnitAuras.GetBuffDataByIndex("player", i)
			name = a and a.name
		elseif UnitBuff then
			name = UnitBuff("player", i)
		end
		if not name or secret(name) then break end
		local k = FOOD[name]
		if k == "f" then f = true elseif k == "d" then d = true elseif k == "fd" then f, d = true, true end
	end
	if f and d then return "fd" end
	return f and "f" or (d and "d") or nil
end
local function endEat()
	if eatStart then
		local p = powPct()
		push({ e = "eat", d = round(now() - eatStart, 0), k = eatKind, h0 = eatH0, h1 = hpPct(), p0 = eatP0, p1 = p })
		eatStart = nil
	end
end

-- player state ---------------------------------------------------------------------------------------------------
-- { e = "ps", l, xp, xm, rx, g, hx, px, pt, dps, ap, ar, tal }  level, XP / XP to level, rested XP, gold (copper),
-- max health / power, weapon DPS (main hand, from UnitDamage / UnitAttackSpeed), attack power, armor, talent points
-- per tree "31/20/0". At login, level up, gear change and every 15 min when something changed. basic: no g / tal.
local lastPS
local function talents()
	if not (GetNumTalentTabs and GetTalentTabInfo) then return nil end
	local out = {}
	for i = 1, GetNumTalentTabs() do
		local r = { pcall(GetTalentTabInfo, i) }
		if not r[1] then return nil end
		-- Classic: name, icon, pointsSpent, ...; newer clients: id, name, description, icon, pointsSpent, ...
		local p = (type(r[2]) == "string") and r[4] or r[6]
		out[#out + 1] = type(p) == "number" and p or 0
	end
	return #out > 0 and table.concat(out, "/") or nil
end
local function playerState(force)
	if not rec then return end
	local ev = { e = "ps", l = UnitLevel("player"), xp = UnitXP("player"), xm = UnitXPMax("player"),
		rx = (GetXPExhaustion and GetXPExhaustion()) or 0, hx = open(UnitHealthMax("player")) }
	local _, pt = powPct()
	ev.pt, ev.px = pt, open(UnitPowerMax("player", pt))
	local ok, lo, hi = pcall(UnitDamage, "player")
	local okS, speed = pcall(UnitAttackSpeed, "player")
	if ok and okS and type(lo) == "number" and type(hi) == "number" and type(speed) == "number" and speed > 0 then
		ev.dps = round((lo + hi) / 2 / speed, 1)
	end
	local okA, base, posB, negB = pcall(UnitAttackPower, "player")
	if okA and type(base) == "number" then ev.ap = base + (posB or 0) + (negB or 0) end
	local okR, _, eff = pcall(UnitArmor, "player")
	if okR and type(eff) == "number" then ev.ar = eff end
	if recLevel() == "full" then
		ev.g = GetMoney and GetMoney() or nil
		local okT, tal = pcall(talents)
		if okT then ev.tal = tal end
	end
	-- signature without xp / gold drift: only level, rested state, gear and talents
	local sig = table.concat({ ev.l or 0, ev.hx or 0, ev.dps or 0, ev.ap or 0, ev.ar or 0, ev.tal or "" }, "|")
	if not force and sig == lastPS then return end
	lastPS = sig
	push(ev)
end
local psPending = false
local function playerStateSoon()
	if psPending then return end
	psPending = true
	C_Timer.After(10, function() psPending = false; playerState(false) end)
end

-- session / afk ----------------------------------------------------------------------------------------------------
-- { e = "in", v = addon version, rl = recLevel, r = true after /reload } / { e = "out" } / { e = "afk", a = start
-- (server time), d = seconds } - the flag (also the automatic one, 5 min after the last input: subtract those too)
local afkSince, afkSinceServer
local function afkEnd()
	if afkSince then
		push({ e = "afk", a = afkSinceServer, d = round(now() - afkSince, 0) })
		afkSince, afkSinceServer = nil, nil
	end
end
local function onFlags(unit)
	if unit and unit ~= "player" then return end
	local afk = isAFK()
	if afk and not afkSince then afkSince, afkSinceServer = now(), GetServerTime()
	elseif not afk then afkEnd() end
end

-- death / resurrection ---------------------------------------------------------------------------------------------
-- { e = "death", m, x, y, id, l, mx }  where, the mob of the fight (last kill target or first target), mobs at once
-- { e = "rez", d = seconds dead, m, x, y, gm, gx, gy (where the ghost started: graveyard), sick (spirit healer) }
local deadAt, ghostM, ghostX, ghostY

-- events ---------------------------------------------------------------------------------------------------------
local f = CreateFrame("Frame")
local function safeCombatLog()
	if not pcall(onCombatLog) then
		f:UnregisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
		ns.combatLog = false
	end
end
local deadState = false
local VERSION = (C_AddOns and C_AddOns.GetAddOnMetadata and C_AddOns.GetAddOnMetadata(ADDON, "Version"))
	or (GetAddOnMetadata and GetAddOnMetadata(ADDON, "Version")) or "?"

local handlers = {}
handlers.PLAYER_LOGIN = function()
	playerGUID = UnitGUID("player")
	for _, id in ipairs({ 433 }) do local n = spellName(id); if n then FOOD[n] = "f" end end
	for _, id in ipairs({ 430 }) do local n = spellName(id); if n then FOOD[n] = "d" end end
	init()
	-- closed to addons on Forever: even a pcall'd RegisterEvent raises the "addon blocked" popup, so never try
	ns.combatLog = false
	prevXP, prevMax, prevLevel = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
	deadState = UnitIsDeadOrGhost("player") and true or false
	onTaxi = UnitOnTaxi("player") and true or false
	C_Timer.After(5, function() scanLog(true) end)
	C_Timer.After(6, function() playerState(true) end)
	C_Timer.NewTicker(5, posTick)
	C_Timer.NewTicker(QT_TICK, function() pcall(qtTick) end)
	C_Timer.NewTicker(900, function() playerState(false) end)
end
handlers.PLAYER_ENTERING_WORLD = function(initial, reload)
	if initial or reload then
		push({ e = "in", v = VERSION, rl = recLevel(), r = reload and true or nil, loc = LOC })
		onFlags("player")
	end
end
handlers.PLAYER_LOGOUT = function()
	afkEnd()
	endEat()
	push({ e = "out" })
end
handlers.PLAYER_FLAGS_CHANGED = onFlags
handlers.COMBAT_LOG_EVENT_UNFILTERED = safeCombatLog
handlers.UNIT_HEALTH = onUnitHealth
handlers.PLAYER_TARGET_CHANGED = function() noteLevel("target"); sight("target", "t") end
handlers.UPDATE_MOUSEOVER_UNIT = function() noteLevel("mouseover"); sight("mouseover", "m") end
handlers.NAME_PLATE_UNIT_ADDED = function(unit) if unit then sight(unit, "np") end end
handlers.PLAYER_REGEN_DISABLED = function()
	endEat()
	endRegen(false)
	-- the fight starts: the target is the mob (for the fight time; its GUID is not secret out of combat a moment ago)
	local g = UnitGUID("target")
	local can = g and UnitCanAttack("player", "target")
	if g and not secret(g) and not secret(can) and can then startFight(g) end
	startCombat()
end
handlers.CHAT_MSG_COMBAT_XP_GAIN = onXPMessage
handlers.LOOT_OPENED = function()
	local ok, err = pcall(onLootOpened)
	if not ok then M4LevelGuideDB.lootDiag = M4LevelGuideDB.lootDiag or {}; M4LevelGuideDB.lootDiag.err = tostring(err) end
end
handlers.PLAYER_REGEN_ENABLED = function()
	ns.combatEndAt = now()
	C_Timer.After(5, clearFights)
	endCombat()
	startRegen()
end
handlers.PLAYER_XP_UPDATE = onXP
handlers.PLAYER_LEVEL_UP = function(level)
	push({ e = "lvl", l = level })
	C_Timer.After(2, function() playerState(true) end)
end
handlers.PLAYER_EQUIPMENT_CHANGED = playerStateSoon
handlers.CHARACTER_POINTS_CHANGED = playerStateSoon
handlers.QUEST_DETAIL = onQuestDetail
handlers.QUEST_COMPLETE = onQuestComplete
handlers.GOSSIP_SHOW = onGossipShow
handlers.QUEST_GREETING = onQuestGreeting
handlers.QUEST_REMOVED = onQuestRemoved
handlers.QUEST_ACCEPTED = function(a, b)
	local q = (b and b > 0) and b or a
	if not q or q <= 0 then return end
	local ev = { e = "qa", q = q }
	local pg = pendingGiver
	if pg and pg.q == q and now() - pg.at < 120 then
		ev.npc, ev.gs, ev.m, ev.x, ev.y = pg.id, pg.gs, pg.m, pg.x, pg.y
	else
		ev.m, ev.x, ev.y = where()   -- started by an item or without the window: at least where
	end
	pendingGiver = nil
	push(ev)
	local e = qtEntry(q, true)
	e.a, e.on, e.c, e.con, e.t, e.gone = GetServerTime(), 0, nil, nil, nil, nil
	have[q] = nil
	C_Timer.After(1, function() scanLog(true) end)
end
handlers.QUEST_LOG_UPDATE = function()
	if not rec or scanPending then return end
	scanPending = true
	C_Timer.After(0.5, scanLater)
end
handlers.QUEST_TURNED_IN = function(q, xp, money)
	lastQuestAt = now()
	turnedIn[q] = now()
	qtDone(q)
	local qe = qtEntry(q, true)
	qe.t = GetServerTime()
	-- with the quest's time: online seconds until its objectives were done, and until now (only when the accept
	-- was recorded - else they are partial); the turn-in NPC, where, the chosen reward and the money
	local ev = { e = "qt", q = q, xp = xp, con = qe.a and qe.con or nil, on = qe.a and qe.on or nil, rw = rewardChoice }
	local pt = pendingTurnin
	if pt and now() - pt.at < 120 then
		ev.npc, ev.gs, ev.m, ev.x, ev.y, ev.mo = pt.id, pt.gs, pt.m, pt.x, pt.y, pt.mo
	else
		ev.m, ev.x, ev.y = where()
	end
	if type(money) == "number" and not secret(money) and money > 0 then ev.mo = money end
	pendingTurnin, rewardChoice = nil, nil
	push(ev)
	have[q] = nil
end
handlers.TAXIMAP_OPENED = function()
	taxiFrom, taxiFromID = nil, nil
	if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID then
		for _, node in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
			if Enum and Enum.FlightPathState and node.state == Enum.FlightPathState.Current then
				taxiFrom, taxiFromID = node.name, node.nodeID
			end
		end
	end
	if not taxiFrom and NumTaxiNodes and TaxiNodeGetType then
		for i = 1, NumTaxiNodes() do
			if TaxiNodeGetType(i) == "CURRENT" then taxiFrom = TaxiNodeName(i) end
		end
	end
	fire("taximap")
end
handlers.PLAYER_CONTROL_LOST = function() C_Timer.After(1, checkTaxi) end
handlers.PLAYER_CONTROL_GAINED = function() C_Timer.After(0.5, checkTaxi) end
-- ways back to the inn: the hearthstone and the shaman's Astral Recall (same bind, own cooldown)
local HEARTH_SPELLS = { [8690] = true, [556] = true }
handlers.UNIT_SPELLCAST_START = onCastStart
handlers.UNIT_SPELLCAST_INTERRUPTED = onCastEnd
handlers.UNIT_SPELLCAST_FAILED = onCastEnd
handlers.UNIT_SPELLCAST_SUCCEEDED = function(unit, castGUID, spellID)
	if unit ~= "player" then return end
	onCastSucceeded(spellID, castGUID)
	if HEARTH_SPELLS[spellID] then
		push({ e = "hearth", to = GetBindLocation(), loc = LOC })
		fire("hearth")
	end
end
handlers.PLAYER_DEAD = function()
	if deadState then return end
	deadState = true
	deadAt = now()
	if fight then fight.died = true end
	local m, x, y = where()
	push({ e = "death", m = m, x = x, y = y, id = fight and (fight.lastMob or fight.id) or nil,
		l = fight and (fight.lastL or fight.l) or nil, mx = fight and fight.mx or nil })
end
local function alive()
	if deadState and UnitIsGhost and UnitIsGhost("player") and not ghostM then
		-- released: the ghost starts at the graveyard (position after the loading screen)
		C_Timer.After(2, function() ghostM, ghostX, ghostY = where() end)
		return
	end
	if deadState and not UnitIsDeadOrGhost("player") then
		deadState = false
		local gm, gx, gy = ghostM, ghostX, ghostY
		local d = deadAt and round(now() - deadAt, 0) or nil
		ghostM, ghostX, ghostY, deadAt = nil, nil, nil, nil
		-- resurrection sickness = the spirit healer (aura 15007), checked a moment later
		C_Timer.After(1, function()
			local sick
			if C_UnitAuras and C_UnitAuras.GetPlayerAuraBySpellID then
				sick = C_UnitAuras.GetPlayerAuraBySpellID(15007) and true or nil
			end
			local m, x, y = where()
			push({ e = "rez", d = d, m = m, x = x, y = y, gm = gm, gx = gx, gy = gy, sick = sick })
		end)
	end
end
handlers.PLAYER_ALIVE = alive
handlers.PLAYER_UNGHOST = alive
handlers.UNIT_AURA = function(unit)
	if unit ~= "player" or InCombatLockdown() then return end
	local k = eatingKind()
	if k and not eatStart then
		eatStart, eatKind, eatH0 = now(), k, hpPct()
		eatP0 = powPct()
		if regen then regen.eat = true end
	elseif k and eatStart and k ~= eatKind and #k > #eatKind then
		eatKind = k
	elseif not k and eatStart then
		endEat()
	end
end
-- zone and subzone entered (place names: "Klingenhügel" inside Durotar), with where
local lastSub
local function onZone()
	local m, x, y = where()
	local sz = GetSubZoneText and GetSubZoneText() or nil
	if sz == "" then sz = nil end
	if not m or (m == lastZoneM and sz == lastSub) then return end
	lastZoneM, lastSub = m, sz
	push({ e = "zone", m = m, z = GetZoneText(), sz = sz, loc = LOC, x = x, y = y })
end
handlers.ZONE_CHANGED_NEW_AREA = onZone
handlers.ZONE_CHANGED = onZone
handlers.ZONE_CHANGED_INDOORS = onZone

-- events a client may not know are registered one by one under pcall (an unknown event name raises an error;
-- the combat log is never registered, see above)
for ev in pairs(handlers) do
	if ev ~= "COMBAT_LOG_EVENT_UNFILTERED" then pcall(f.RegisterEvent, f, ev) end
end
f:SetScript("OnEvent", function(_, ev, ...)
	local h = handlers[ev]
	if h then ns.Time("rec:" .. ev, h, ...) end
end)

-- the destination the player clicked on the flight map, its node id and the cost
if TakeTaxiNode then
	hooksecurefunc("TakeTaxiNode", function(slot)
		taxiTo = TaxiNodeName and TaxiNodeName(slot) or nil
		taxiToID = nil
		taxiCost = TaxiNodeCost and tonumber(TaxiNodeCost(slot)) or nil
		if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID then
			for _, node in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
				if node.slotIndex == slot then taxiTo, taxiToID = taxiTo or node.name, node.nodeID end
			end
		end
		C_Timer.After(2, checkTaxi)
	end)
end
-- the reward the player picked at a turn-in (item id), for qt.rw
if GetQuestReward then
	hooksecurefunc("GetQuestReward", function(choice)
		rewardChoice = nil
		if choice and choice > 0 and GetQuestItemLink then
			local link = GetQuestItemLink("choice", choice)
			rewardChoice = link and not secret(link) and tonumber(link:match("item:(%d+)")) or nil
		end
	end)
end

-- shared with Catalog.lua
ns.Where, ns.Secret, ns.Open, ns.GuidKind, ns.UnitCls, ns.Round = where, secret, open, guidKind, unitCls, round

-- /m4lg rec [full|basic] (dispatcher in Names.lua)
M4LG_RecCmd = function(arg)
	M4LevelGuideDB = M4LevelGuideDB or {}
	if arg == "basic" or arg == "full" then M4LevelGuideDB.recLevel = arg; M4LevelGuideDB.recAsk = nil end
	if arg == "ask" and M4LG_ConsentAsk then M4LG_ConsentAsk(); return end
	if arg == "resend" then M4LevelGuideDB.recSent = nil; print("|cff34c759m4lg|r: Texte/Katalog werden neu gesendet.") end
	print("|cff34c759m4lg|r: Aufzeichnung " .. recLevel() .. " (/m4lg rec full | basic)")
end
