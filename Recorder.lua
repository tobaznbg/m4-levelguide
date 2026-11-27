-- m4-levelguide recorder (read-only, no game actions): what the character really does, as flat events in
-- M4LevelGuideDB.rec (format: addon/CONTRACT.md section 1). The companion uploads them; events up to
-- M4LevelGuideData.ack (data addon m4-levelguide_Data) are already on the server and are dropped at login.
-- Sparse: no OnUpdate, positions only every 5 s while moving, combat only the kill itself.
-- Other addon files subscribe to "landed", "hearth", "taximap" through ns.On(name, fn).

local ADDON, ns = ...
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

local function push(ev)
	if not rec then return end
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
	if ack and (not planChar or nameOf(planChar) == nameOf(key)) then
		local keep = {}
		for _, ev in ipairs(rec.events) do if (ev.s or 0) > ack then keep[#keep + 1] = ev end end
		rec.events = keep
	end
end

-- position ------------------------------------------------------------------------------------------------
local lastM, lastX, lastY, lastZoneM = nil, 0, 0, nil
local function playerPos()
	local m = C_Map.GetBestMapForUnit("player")
	if not m then return end
	local p = C_Map.GetPlayerMapPosition(m, "player")
	if not p then return end
	local x, y = p:GetXY()
	return m, x, y
end

local onTaxi, taxiFrom, taxiTo, taxiStart = false, nil, nil, nil
local function checkTaxi()
	local t = UnitOnTaxi("player") and true or false
	if t == onTaxi then return end
	onTaxi = t
	if t then
		taxiStart = now()
	else
		local d = taxiStart and round(now() - taxiStart, 0) or nil
		local to = taxiTo or GetSubZoneText() or GetZoneText()
		push({ e = "fly", from = taxiFrom, to = to, d = d })
		fire("landed", taxiFrom, to)
		taxiFrom, taxiTo, taxiStart = nil, nil, nil
	end
end
ns.TaxiTo = function() return taxiTo end

local function posTick()
	if not rec then return end
	checkTaxi()
	local m, x, y = playerPos()
	if not m then return end
	if m == lastM and math.abs(x - lastX) < 0.0004 and math.abs(y - lastY) < 0.0004 then return end
	lastM, lastX, lastY = m, x, y
	push({ e = "pos", m = m, x = round(x, 4), y = round(y, 4), z = GetZoneText() })
end

-- kills -----------------------------------------------------------------------------------------------------
-- fights[guid] = time of the first own damage (number) or false once the kill is recorded
local fights, levels = {}, {}
local playerGUID, lastKillAt, lastQuestAt = nil, -100, -100

local function npcID(guid)
	local kind, _, _, _, _, id = strsplit("-", guid)
	if kind == "Creature" or kind == "Vehicle" then return tonumber(id) end
end

local function noteLevel(unit)
	local g = UnitGUID(unit)
	if g and fights[g] ~= nil then
		local l = UnitLevel(unit)
		if l and l > 0 then levels[g] = l end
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

local function killed(guid)
	local t0 = fights[guid]
	if not t0 then return end
	fights[guid] = false
	lastKillAt = now()
	push({ e = "kill", id = npcID(guid), l = levels[guid], d = round(now() - t0, 1), pl = UnitLevel("player") })
	levels[guid] = nil
end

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
-- that lose health while we are fighting them, and die untapped by others
local function onUnitHealth(unit)
	if not (unit == "target" or unit == "mouseover" or unit:sub(1, 9) == "nameplate") then return end
	local g = UnitGUID(unit)
	if not g then return end
	local f = fights[g]
	if f == false then return end
	if UnitIsDead(unit) then
		if f and not UnitIsTapDenied(unit) then noteLevel(unit); killed(g) end
	elseif f == nil and UnitAffectingCombat("player") and UnitCanAttack("player", unit)
		and UnitHealth(unit) < UnitHealthMax(unit) and UnitThreatSituation("player", unit) ~= nil then
		startFight(g)
		noteLevel(unit)
	elseif f then
		noteLevel(unit)
	end
end

local function clearFights()
	for g, v in pairs(fights) do
		if v == false or (now() - v) > 120 then fights[g] = nil; levels[g] = nil end
	end
end

-- xp ---------------------------------------------------------------------------------------------------------
local prevXP, prevMax, prevLevel
local pendingXP = 0
local function flushXP()
	if pendingXP <= 0 then return end
	local src = "other"
	if now() - lastQuestAt < 2.5 then src = "quest" elseif now() - lastKillAt < 2.5 then src = "kill" end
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
					push({ e = "qp", q = q, o = k, h = n, n = o.numRequired })
				end
				h[k] = n
			end
		end
	end
end
local scanPending = false
local function scanLater()
	scanPending = false
	scanLog(false)
end

-- eating / drinking ----------------------------------------------------------------------------------------------
local FOOD = { Food = true, Drink = true, Essen = true, Trinken = true, ["Essen & Trinken"] = true }
local function spellName(id)
	if C_Spell and C_Spell.GetSpellName then return C_Spell.GetSpellName(id) end
	if GetSpellInfo then return (GetSpellInfo(id)) end
end
local eatStart
local function isEating()
	for i = 1, 40 do
		local name
		if C_UnitAuras and C_UnitAuras.GetBuffDataByIndex then
			local a = C_UnitAuras.GetBuffDataByIndex("player", i)
			name = a and a.name
		elseif UnitBuff then
			name = UnitBuff("player", i)
		end
		if not name then return false end
		if FOOD[name] then return true end
	end
	return false
end
local function endEat()
	if eatStart then
		push({ e = "eat", d = round(now() - eatStart, 0) })
		eatStart = nil
	end
end

-- events ---------------------------------------------------------------------------------------------------------
local f = CreateFrame("Frame")
-- the combat log may be closed to addons on Forever: registering is tried once (M4LevelGuideDB.noCombatLog = true
-- switches it off, e.g. if the client complains); if reading it fails it is dropped and the fallback
-- (onUnitHealth) alone counts the kills
local function tryCombatLog()
	-- closed to addons on Forever: even a pcall'd RegisterEvent raises the "addon blocked" popup, so never try
	return false
end
local function safeCombatLog()
	if not pcall(onCombatLog) then
		f:UnregisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
		ns.combatLog = false
	end
end
local deadState = false

local handlers = {}
handlers.PLAYER_LOGIN = function()
	playerGUID = UnitGUID("player")
	for _, id in ipairs({ 433, 430 }) do local n = spellName(id); if n then FOOD[n] = true end end
	init()
	ns.combatLog = tryCombatLog()
	prevXP, prevMax, prevLevel = UnitXP("player"), UnitXPMax("player"), UnitLevel("player")
	deadState = UnitIsDeadOrGhost("player") and true or false
	onTaxi = UnitOnTaxi("player") and true or false
	C_Timer.After(5, function() scanLog(true) end)
	C_Timer.NewTicker(5, posTick)
end
handlers.COMBAT_LOG_EVENT_UNFILTERED = safeCombatLog
handlers.UNIT_HEALTH = onUnitHealth
handlers.PLAYER_TARGET_CHANGED = function() noteLevel("target") end
handlers.UPDATE_MOUSEOVER_UNIT = function() noteLevel("mouseover") end
handlers.PLAYER_REGEN_DISABLED = function() endEat() end
handlers.PLAYER_REGEN_ENABLED = function() C_Timer.After(5, clearFights) end
handlers.PLAYER_XP_UPDATE = onXP
handlers.PLAYER_LEVEL_UP = function(level)
	push({ e = "lvl", l = level })
end
handlers.QUEST_ACCEPTED = function(a, b)
	local q = (b and b > 0) and b or a
	if not q or q <= 0 then return end
	push({ e = "qa", q = q })
	have[q] = nil
	C_Timer.After(1, function() scanLog(true) end)
end
handlers.QUEST_LOG_UPDATE = function()
	if not rec or scanPending then return end
	scanPending = true
	C_Timer.After(0.5, scanLater)
end
handlers.QUEST_TURNED_IN = function(q, xp)
	lastQuestAt = now()
	push({ e = "qt", q = q, xp = xp })
	have[q] = nil
end
handlers.TAXIMAP_OPENED = function()
	taxiFrom = nil
	if C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID then
		for _, node in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
			if Enum and Enum.FlightPathState and node.state == Enum.FlightPathState.Current then taxiFrom = node.name end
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
handlers.UNIT_SPELLCAST_SUCCEEDED = function(unit, _, spellID)
	if unit == "player" and spellID == 8690 then
		push({ e = "hearth", to = GetBindLocation() })
		fire("hearth")
	end
end
handlers.PLAYER_DEAD = function()
	if not deadState then deadState = true; push({ e = "death" }) end
end
local function alive()
	if deadState and not UnitIsDeadOrGhost("player") then deadState = false; push({ e = "rez" }) end
end
handlers.PLAYER_ALIVE = alive
handlers.PLAYER_UNGHOST = alive
handlers.UNIT_AURA = function(unit)
	if unit ~= "player" or InCombatLockdown() then return end
	local e = isEating()
	if e and not eatStart then eatStart = now() elseif not e and eatStart then endEat() end
end
handlers.ZONE_CHANGED_NEW_AREA = function()
	local m = C_Map.GetBestMapForUnit("player")
	if m and m ~= lastZoneM then
		lastZoneM = m
		push({ e = "zone", m = m, z = GetZoneText() })
	end
end

for ev in pairs(handlers) do
	if ev ~= "COMBAT_LOG_EVENT_UNFILTERED" then f:RegisterEvent(ev) end
end
f:SetScript("OnEvent", function(_, ev, ...)
	local h = handlers[ev]
	if h then h(...) end
end)

-- the destination the player clicked on the flight map
if TakeTaxiNode then
	hooksecurefunc("TakeTaxiNode", function(slot)
		taxiTo = TaxiNodeName and TaxiNodeName(slot) or nil
		if not taxiTo and C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID then
			for _, node in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
				if node.slotIndex == slot then taxiTo = node.name end
			end
		end
		C_Timer.After(2, checkTaxi)
	end)
end
