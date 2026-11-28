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
		-- the duration of this flight, for the next one on the same route (the guide shows the time left)
		if taxiFrom and to and d and d > 5 then
			M4LevelGuideDB.flightTimes = M4LevelGuideDB.flightTimes or {}
			M4LevelGuideDB.flightTimes[taxiFrom .. " > " .. to] = d
		end
		fire("landed", taxiFrom, to)
		taxiFrom, taxiTo, taxiStart = nil, nil, nil
	end
end
ns.TaxiTo = function() return taxiTo end
-- the flight under way: seconds since take-off and the known duration of this route (nil if never flown)
ns.Flight = function()
	if not (onTaxi and taxiStart) then return nil end
	local known = taxiFrom and taxiTo and M4LevelGuideDB.flightTimes and M4LevelGuideDB.flightTimes[taxiFrom .. " > " .. taxiTo]
	return now() - taxiStart, known, taxiTo
end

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

-- The client hands out "secret" values for other units in combat (health, sometimes more): comparing or
-- doing math with one raises an error and taints the call - Blizzard's own nameplates broke from it. Every
-- unit value is checked with issecretvalue before it is used; a secret one is simply not used.
local function secret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end

local function noteLevel(unit)
	local g = UnitGUID(unit)
	if g and not secret(g) and fights[g] ~= nil then
		local l = UnitLevel(unit)
		if l and not secret(l) and l > 0 then levels[g] = l end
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
	if ns.onKill then pcall(ns.onKill, npcID(guid)) end   -- the guide: a place of a collect objective is done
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
-- that we are fighting (on their threat list), and die untapped by others. Health is not looked at (a secret
-- value in combat on this client); being on the unit's threat list while in combat says the fight is on.
local function onUnitHealth(unit)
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
-- fight time when the fight was seen starting).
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
	local t0 = guid and fights[guid]
	if guid then fights[guid] = false end
	lastKillAt = now()
	push({ e = "kill", id = guid and npcID(guid), l = guid and levels[guid], d = t0 and round(now() - t0, 1) or nil,
		pl = UnitLevel("player") })
	if guid then levels[guid] = nil end
	if ns.onKill then pcall(ns.onKill, guid and npcID(guid)) end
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
	-- XP from a fight that neither a turn-in nor a recognised kill explains (the chat line not matched): a kill
	if src == "other" and (InCombatLockdown() or now() - (ns.combatEndAt or -100) < 3) then
		src, lastKillAt = "kill", now()
		push({ e = "kill", pl = UnitLevel("player") })
		if ns.onKill then pcall(ns.onKill) end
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

-- loot ---------------------------------------------------------------------------------------------------------
-- Every corpse / object looted, with what it had: the drop chances of quest items (looted with the item / looted
-- at all, per mob) come from these across all players - QuestieDB has none.
--   { e = "loot", id = <npc or object id>, src = "npc" | "obj", items = "*11478:1,4306:2" }   (* quest item)
-- once per corpse (GUID); an empty corpse too (items = "") - it counts as a loot without the item.
local lootedGUIDs, lootedCount = {}, 0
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
	for g, items in pairs(bySource) do
		if not lootedGUIDs[g] then
			lootedGUIDs[g] = true
			lootedCount = lootedCount + 1
			local kind, _, _, _, _, id = strsplit("-", g)
			local src = (kind == "Creature" or kind == "Vehicle") and "npc" or (kind == "GameObject" and "obj") or nil
			if src and id then
				local s = table.concat(items, ",")
				if #s > 120 then s = s:sub(1, 120):gsub(",[^,]*$", "") end
				push({ e = "loot", id = tonumber(id), src = src, items = s })
				-- kept locally too (like objLog): the app drops event kinds it does not know yet
				M4LevelGuideDB.lootLog = M4LevelGuideDB.lootLog or {}
				local ll = M4LevelGuideDB.lootLog
				ll[#ll + 1] = { id = tonumber(id), src = src, items = s, at = date("%Y-%m-%d %H:%M:%S") }
				if #ll > 5000 then table.remove(ll, 1) end
			end
		end
	end
	if lootedCount > 500 then wipe(lootedGUIDs); lootedCount = 0 end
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
	if UnitIsAFK("player") then return end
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
					local what = UnitName("target") or (GameTooltipTextLeft1 and GameTooltip:IsShown() and GameTooltipTextLeft1:GetText()) or nil
					if what and issecretvalue and issecretvalue(what) then what = nil end
					push({ e = "qp", q = q, o = k, h = n, n = o.numRequired,
						m = m, x = x and round(x, 4), y = y and round(y, 4), ot = o.type, what = what })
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
	C_Timer.NewTicker(QT_TICK, function() pcall(qtTick) end)
end
handlers.COMBAT_LOG_EVENT_UNFILTERED = safeCombatLog
handlers.UNIT_HEALTH = onUnitHealth
handlers.PLAYER_TARGET_CHANGED = function() noteLevel("target") end
handlers.UPDATE_MOUSEOVER_UNIT = function() noteLevel("mouseover") end
handlers.PLAYER_REGEN_DISABLED = function()
	endEat()
	-- the fight starts: the target is the mob (for the fight time; its GUID is not secret out of combat a moment ago)
	local g = UnitGUID("target")
	local can = g and UnitCanAttack("player", "target")
	if g and not secret(g) and not secret(can) and can then startFight(g) end
end
handlers.CHAT_MSG_COMBAT_XP_GAIN = onXPMessage
handlers.LOOT_OPENED = function()
	local ok, err = pcall(onLootOpened)
	if not ok then M4LevelGuideDB.lootDiag = M4LevelGuideDB.lootDiag or {}; M4LevelGuideDB.lootDiag.err = tostring(err) end
end
handlers.PLAYER_REGEN_ENABLED = function() ns.combatEndAt = now(); C_Timer.After(5, clearFights) end
handlers.PLAYER_XP_UPDATE = onXP
handlers.PLAYER_LEVEL_UP = function(level)
	push({ e = "lvl", l = level })
end
handlers.QUEST_ACCEPTED = function(a, b)
	local q = (b and b > 0) and b or a
	if not q or q <= 0 then return end
	push({ e = "qa", q = q })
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
handlers.QUEST_TURNED_IN = function(q, xp)
	lastQuestAt = now()
	qtDone(q)
	local qe = qtEntry(q, true)
	qe.t = GetServerTime()
	-- with the quest's time: online seconds until its objectives were done, and until now (only when the accept
	-- was recorded - else they are partial)
	push({ e = "qt", q = q, xp = xp, con = qe.a and qe.con or nil, on = qe.a and qe.on or nil })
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
-- ways back to the inn: the hearthstone and the shaman's Astral Recall (same bind, own cooldown)
local HEARTH_SPELLS = { [8690] = true, [556] = true }
handlers.UNIT_SPELLCAST_SUCCEEDED = function(unit, _, spellID)
	if unit == "player" and HEARTH_SPELLS[spellID] then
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
	if h then ns.Time("rec:" .. ev, h, ...) end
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
