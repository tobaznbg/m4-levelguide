-- m4-levelguide catalog recorder (read-only, no game actions): the game's own texts and data as Forever really has
-- them, for the quest catalog instead of QuestieDB / Classic: quest texts and rewards, items, NPCs (name, subtitle,
-- gossip, vendor goods, trainer services, flight masters), looted objects, reputation, skills, gold changes, learned
-- spells, hearthstone binds. Events go through ns.Record (Recorder.lua; format: addon/CONTRACT.md section 1).
-- Every event with names or texts carries loc = GetLocale().
-- Each text / catalog entry is sent once per language: M4LevelGuideDB.recSent[loc][key] = hash of what was sent
-- (a changed text goes again); vendors / trainers / flight masters once per NPC and day. "/m4lg rec resend" forgets.
-- Only at recLevel "full" (Recorder drops these kinds at "basic"; skill / learn / bind stay).
-- Never: chat, other players' names, anything outside the game. The player's own name in quest texts becomes "$N".

local ADDON, ns = ...
local LOC = ns.Loc or (GetLocale and GetLocale()) or "?"
local MAXTXT = 3900          -- bytes per long text (m4d keeps up to 4000 runes)
local SENT_VER = 1           -- raise to send every text again (e.g. after a schema change)

local function record(ev) if ns.Record then ns.Record(ev) end end
local function secret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end
local function open(v) if v ~= nil and not secret(v) then return v end end
local function where() if ns.Where then return ns.Where() end end
local function full() return not ns.RecLevel or ns.RecLevel() == "full" end
local function now() return GetTime() end

-- text helpers ------------------------------------------------------------------------------------------------------
-- cut to n bytes without splitting a UTF-8 character
local function clip(s, n)
	if type(s) ~= "string" or secret(s) then return nil end
	if #s <= n then return s end
	s = s:sub(1, n)
	local i = #s
	while i > 0 do
		local b = s:byte(i)
		if b < 0x80 then break end
		if b >= 0xC0 then
			local need = b >= 0xF0 and 4 or (b >= 0xE0 and 3 or 2)
			if #s - i + 1 < need then s = s:sub(1, i - 1) end
			break
		end
		i = i - 1
	end
	return s
end
local function hash(s)
	local h = 5381
	for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
	return h
end
local playerName
local function cleanText(s)
	s = open(s)
	if type(s) ~= "string" or s == "" then return nil end
	playerName = playerName or UnitName("player")
	if playerName and playerName ~= "" then s = s:gsub(playerName:gsub("%p", "%%%0"), "$N") end
	return clip(s, MAXTXT)
end
local function sentDB()
	M4LevelGuideDB = M4LevelGuideDB or {}
	local db = M4LevelGuideDB
	if not db.recSent or db.recSent.v ~= SENT_VER then db.recSent = { v = SENT_VER } end
	local t = db.recSent[LOC]
	if not t then t = {}; db.recSent[LOC] = t end
	return t
end
-- true (and remembered) when key has not been sent with this value yet
local function once(key, value)
	local t = sentDB()
	if t[key] == value then return false end
	t[key] = value
	return true
end
local function today() return date("%Y-%m-%d") end

-- the unit whose window is open (quest / gossip / vendor ...): "npc" | "obj", id
local function interactUnit()
	local g = UnitGUID("questnpc") or UnitGUID("npc")
	if not g or secret(g) or not ns.GuidKind then return end
	return ns.GuidKind(g)
end

-- items -------------------------------------------------------------------------------------------------------------
-- { e = "item", id, loc, n, q, il, rl, ty, st, eq, pr, sk, cl, sc } once per item and language
local pendingItems, nPending = {}, 0
local GetInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo
local function sendItem(id)
	local name, _, quality, ilvl, minLevel, typ, sub, stack, equip, _, price, classID, subclassID = GetInfo(id)
	if not name then return false end
	if once("i:" .. id, 1) then
		record({ e = "item", id = id, loc = LOC, n = name, q = quality, il = ilvl, rl = minLevel, ty = typ, st = sub,
			eq = (equip and equip ~= "") and equip or nil, pr = price, sk = stack, cl = classID, sc = subclassID })
	end
	return true
end
local function noteItem(id)
	id = tonumber(id)
	if not id or id <= 0 or not full() or sentDB()["i:" .. id] then return end
	if not GetInfo then return end
	local ok, done = pcall(sendItem, id)
	if ok and not done and not pendingItems[id] and nPending < 500 then
		pendingItems[id] = true   -- the client loads it: GET_ITEM_INFO_RECEIVED
		nPending = nPending + 1
	end
end
local function itemOfLink(link)
	if type(link) ~= "string" or secret(link) then return nil end
	return tonumber(link:match("item:(%d+)"))
end
ns.NoteItem = noteItem

-- bags and gear, once in a while (each item only once per language anyway)
local bagPending = false
local function scanBags()
	bagPending = false
	if not full() then return end
	local getID = C_Container and C_Container.GetContainerItemID or GetContainerItemID
	local getNum = C_Container and C_Container.GetContainerNumSlots or GetContainerNumSlots
	if getID and getNum then
		for bag = 0, 4 do
			for slot = 1, (getNum(bag) or 0) do noteItem(getID(bag, slot)) end
		end
	end
	if GetInventoryItemID then
		for slot = 1, 19 do noteItem(GetInventoryItemID("player", slot)) end
	end
end
local function scanBagsSoon()
	if bagPending then return end
	bagPending = true
	C_Timer.After(10, scanBags)
end

-- quests -------------------------------------------------------------------------------------------------------------
-- { e = "qd", q, loc, ti, npc, gs, mo, xp, rw = "id:n,...", ch = "id:n,...", h, src = "detail" | "complete" }
-- { e = "qtx", q, k = "d" | "o" | "p" | "c", loc, txt, h, npc, ri = "id:n,..." (k p: items to bring), mo (k p: money) }
local function rewardList(kind, num)
	local out = {}
	for i = 1, (num or 0) do
		local id = itemOfLink(GetQuestItemLink and GetQuestItemLink(kind, i))
		local _, _, count = GetQuestItemInfo(kind, i)
		count = open(count) or 1
		if id then out[#out + 1] = id .. ":" .. count; noteItem(id) end
	end
	return #out > 0 and table.concat(out, ",") or nil
end
local function questText(q, k, txt, extra)
	txt = cleanText(txt)
	if not txt then return end
	local h = hash(txt .. (extra and (extra.ri or "") or ""))
	if not once("qt:" .. q .. ":" .. k, h) then return end
	local _, id = interactUnit()
	local ev = { e = "qtx", q = q, k = k, loc = LOC, txt = txt, h = h, npc = id }
	if extra then for key, v in pairs(extra) do ev[key] = v end end
	record(ev)
end
local function questDetails(src)
	if not full() then return end
	local q = GetQuestID and open(GetQuestID())
	if type(q) ~= "number" or q <= 0 then return end
	local gs, id = interactUnit()
	local ti = cleanText(GetTitleText and GetTitleText())
	local mo = GetRewardMoney and open(GetRewardMoney())
	local xp = GetRewardXP and open(GetRewardXP())
	local rw = rewardList("reward", GetNumQuestRewards and GetNumQuestRewards())
	local ch = rewardList("choice", GetNumQuestChoices and GetNumQuestChoices())
	local h = hash(table.concat({ ti or "", mo or 0, xp or 0, rw or "", ch or "" }, "|"))
	if once("qd:" .. q .. ":" .. src, h) then
		record({ e = "qd", q = q, loc = LOC, ti = ti and clip(ti, 190), npc = id, gs = gs, mo = (mo and mo > 0) and mo or nil,
			xp = (xp and xp > 0) and xp or nil, rw = rw and clip(rw, MAXTXT), ch = ch and clip(ch, MAXTXT), h = h, src = src })
	end
	return q
end

local handlers = {}
handlers.QUEST_DETAIL = function()
	local q = questDetails("detail")
	if not q then return end
	questText(q, "d", GetQuestText and GetQuestText())
	questText(q, "o", GetObjectiveText and GetObjectiveText())
end
handlers.QUEST_PROGRESS = function()
	if not full() then return end
	local q = GetQuestID and open(GetQuestID())
	if type(q) ~= "number" or q <= 0 then return end
	local ri = rewardList("required", GetNumQuestItems and GetNumQuestItems())
	local mo = GetQuestMoneyToGet and open(GetQuestMoneyToGet())
	questText(q, "p", GetProgressText and GetProgressText(), { ri = ri, mo = (mo and mo > 0) and mo or nil })
end
handlers.QUEST_COMPLETE = function()
	local q = questDetails("complete")
	if not q then return end
	questText(q, "c", GetRewardText and GetRewardText())
end

-- npcs -------------------------------------------------------------------------------------------------------------
-- { e = "npcd", id, loc, n, sub, l, c, r, ty, fam, sex, hx } once per NPC and language (target / mouseover)
local LEVEL_WORD = LEVEL or "Level"
local function subtitle(unit)
	if not (C_TooltipInfo and C_TooltipInfo.GetUnit) then return nil end
	local ok, data = pcall(C_TooltipInfo.GetUnit, unit)
	if not ok or type(data) ~= "table" or type(data.lines) ~= "table" then return nil end
	local l2 = data.lines[2] and open(data.lines[2].leftText)
	if type(l2) ~= "string" or l2 == "" or l2:find(LEVEL_WORD, 1, true) then return nil end
	return l2
end
local function noteNPC(unit)
	if not full() then return end
	local g = UnitGUID(unit)
	if not g or secret(g) or not ns.GuidKind then return end
	local kind, id = ns.GuidKind(g)
	if kind ~= "npc" or not id or sentDB()["n:" .. id] then return end
	local name = open(UnitName(unit))
	if not name or name == "" or name == UNKNOWNOBJECT then return end
	once("n:" .. id, 1)
	local l = open(UnitLevel(unit))
	record({ e = "npcd", id = id, loc = LOC, n = name, sub = subtitle(unit), l = (l and l > 0) and l or nil,
		c = ns.UnitCls and ns.UnitCls(unit), r = open(UnitReaction(unit, "player")),
		ty = open(UnitCreatureType and UnitCreatureType(unit)), fam = open(UnitCreatureFamily and UnitCreatureFamily(unit)),
		sex = open(UnitSex and UnitSex(unit)), hx = open(UnitHealthMax(unit)) })
end
handlers.PLAYER_TARGET_CHANGED = function() noteNPC("target") end
handlers.UPDATE_MOUSEOVER_UNIT = function() noteNPC("mouseover") end

-- what an NPC does: { e = "role", id, k, m, x, y } once per NPC, service and language
local function role(k)
	if not full() then return nil end
	local gs, id = interactUnit()
	if not id then return nil end
	noteNPC("npc")
	if once("r:" .. id .. ":" .. k, 1) then
		local m, x, y = where()
		record({ e = "role", id = id, k = k, m = m, x = x, y = y })
	end
	return id, gs
end

-- gossip / quest greeting: { e = "gos", id, gs, loc, k = "g" | "q", txt, op = "option|option", h, m, x, y }
local function gossip(k, txt, options)
	local id, gs = role(k == "g" and "gossip" or "quest")
	if not id then return end
	txt = cleanText(txt)
	local op = (#options > 0) and clip(table.concat(options, "|"), MAXTXT) or nil
	if not txt and not op then return end
	local h = hash((txt or "") .. "#" .. (op or ""))
	if not once("g:" .. gs .. id .. ":" .. k, h) then return end
	local m, x, y = where()
	record({ e = "gos", id = id, gs = gs, loc = LOC, k = k, txt = txt, op = op, h = h, m = m, x = x, y = y })
end
handlers.GOSSIP_SHOW = function()
	if not (C_GossipInfo and C_GossipInfo.GetText) then return end
	local options = {}
	for _, o in ipairs((C_GossipInfo.GetOptions and C_GossipInfo.GetOptions()) or {}) do
		local n = o and open(o.name)
		if type(n) == "string" then options[#options + 1] = (cleanText(n) or n):gsub("|", "/") end
	end
	gossip("g", C_GossipInfo.GetText(), options)
end
handlers.QUEST_GREETING = function()
	gossip("q", GetGreetingText and GetGreetingText(), {})
end

-- vendor: { e = "vend", id, loc, it = "item:price:stack:available,...", n, m, x, y } once per NPC and day
-- (price for this character - reputation discounts included; available -1 = unlimited; "x" = other currency)
local function vendor()
	local id = role("vendor")
	if not id or not GetMerchantNumItems then return end
	local key = "v:" .. id
	if sentDB()[key] == today() then return end
	local out = {}
	for i = 1, GetMerchantNumItems() do
		local item = GetMerchantItemID and GetMerchantItemID(i) or itemOfLink(GetMerchantItemLink and GetMerchantItemLink(i))
		local price, stack, avail, ext
		if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
			local info = C_MerchantFrame.GetItemInfo(i)
			if info then price, stack, avail, ext = info.price, info.stackCount, info.numAvailable, info.hasExtendedCost end
		elseif GetMerchantItemInfo then
			local _
			_, _, price, stack, avail, _, _, ext = GetMerchantItemInfo(i)
		end
		if item then
			noteItem(item)
			out[#out + 1] = table.concat({ item, open(price) or 0, open(stack) or 1, open(avail) or -1 }, ":") .. (ext and "x" or "")
		end
	end
	if #out == 0 then return end
	once(key, today())
	local m, x, y = where()
	record({ e = "vend", id = id, loc = LOC, it = clip(table.concat(out, ","), MAXTXT), n = #out, m = m, x = x, y = y })
end
handlers.MERCHANT_SHOW = function() C_Timer.After(0.5, function() pcall(vendor) end) end

-- trainer: { e = "train", id, loc, sv = "name|rank|cost|level|state;...", n, m, x, y } once per NPC and day (the list
-- as the trainer window shows it: its filter decides whether unavailable / known ones are in it)
local function trainer()
	local id = role("trainer")
	if not id or not GetNumTrainerServices then return end
	local key = "t:" .. id
	if sentDB()[key] == today() then return end
	local out = {}
	for i = 1, GetNumTrainerServices() do
		local name, rank, cat = GetTrainerServiceInfo(i)
		if name and cat ~= "header" then
			local cost = GetTrainerServiceCost and GetTrainerServiceCost(i) or 0
			local lvl = GetTrainerServiceLevelReq and GetTrainerServiceLevelReq(i) or 0
			out[#out + 1] = table.concat({ (name:gsub("[|;]", "/")), (rank or ""):gsub("[|;]", "/"), cost or 0, lvl or 0, cat or "" }, "|")
		end
	end
	if #out == 0 then return end
	once(key, today())
	local m, x, y = where()
	record({ e = "train", id = id, loc = LOC, sv = clip(table.concat(out, ";"), MAXTXT), n = #out, m = m, x = x, y = y })
end
handlers.TRAINER_SHOW = function() C_Timer.After(0.5, function() pcall(trainer) end) end

-- flight master: { e = "fp", npc, node, loc, n, nodes = "id:state,...", m, x, y } once per node and day
-- (state as the client's Enum.FlightPathState: 0 current, 1 reachable, 2 unreachable)
local function flightMaster()
	local id = role("taxi")
	if not (C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID) then return end
	local node, name, list = nil, nil, {}
	for _, n in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
		if n.nodeID then list[#list + 1] = n.nodeID .. ":" .. tostring(n.state or "") end
		if Enum and Enum.FlightPathState and n.state == Enum.FlightPathState.Current then node, name = n.nodeID, n.name end
	end
	if not node or sentDB()["f:" .. node] == today() then return end
	once("f:" .. node, today())
	local m, x, y = where()
	record({ e = "fp", npc = id, node = node, loc = LOC, n = name, nodes = clip(table.concat(list, ","), MAXTXT), m = m, x = x, y = y })
end
handlers.TAXIMAP_OPENED = function() pcall(flightMaster) end
handlers.BANKFRAME_OPENED = function() role("bank") end
handlers.CONFIRM_BINDER = function() role("inn") end

-- loot: items into the catalog, objects with their name -------------------------------------------------------------
-- { e = "objd", id, loc, n, m, x, y } once per object and language. The name: the target of the cast that opened it
-- (UNIT_SPELLCAST_SENT), else the tooltip line under the mouse.
local sentTarget, sentAt = nil, -100
local lastLootNpc, lastLootAt = nil, -100
handlers.UNIT_SPELLCAST_SENT = function(unit, target)
	if unit ~= "player" then return end
	sentTarget, sentAt = open(target), now()
end
handlers.LOOT_OPENED = function()
	if not GetNumLootItems then return end
	lastLootAt = now()
	lastLootNpc = nil
	local objs = {}
	for slot = 1, GetNumLootItems() do
		noteItem(itemOfLink(GetLootSlotLink and GetLootSlotLink(slot)))
		local src = GetLootSourceInfo and { GetLootSourceInfo(slot) } or {}
		for i = 1, #src - 1, 2 do
			local g = src[i]
			if g and not secret(g) and ns.GuidKind then
				local kind, id = ns.GuidKind(g)
				if kind == "obj" and id then objs[id] = true elseif kind == "npc" then lastLootNpc = id end
			end
		end
	end
	if not full() then return end
	local name = (now() - sentAt < 10) and sentTarget or nil
	if not name and GameTooltip and GameTooltip:IsShown() and GameTooltipTextLeft1 then name = open(GameTooltipTextLeft1:GetText()) end
	if not name then return end
	for id in pairs(objs) do
		if once("o:" .. id, name) then
			local m, x, y = where()
			record({ e = "objd", id = id, loc = LOC, n = clip(name, 190), m = m, x = x, y = y })
		end
	end
end

-- gold: { e = "gold", d = copper (+/-), src = loot | vendor | quest | taxi | trainer | other, id = looted NPC } -------
local money, merchantOpen, trainerOpen, questAt, taxiAt = nil, false, false, -100, -100
handlers.MERCHANT_CLOSED = function() merchantOpen = false end
handlers.TRAINER_CLOSED = function() trainerOpen = false end
handlers.QUEST_TURNED_IN = function() questAt = now() end
handlers.PLAYER_MONEY = function()
	local m = GetMoney and GetMoney()
	if not m then return end
	local d = money and (m - money) or 0
	money = m
	if d == 0 or not full() then return end
	local src, id = "other", nil
	if now() - lastLootAt < 3 then src, id = "loot", lastLootNpc
	elseif merchantOpen then src = "vendor"
	elseif trainerOpen then src = "trainer"
	elseif now() - questAt < 3 then src = "quest"
	elseif now() - taxiAt < 5 then src = "taxi" end
	record({ e = "gold", d = d, src = src, id = id })
end
if TakeTaxiNode then hooksecurefunc("TakeTaxiNode", function() taxiAt = now() end) end

-- reputation / skills: when they changed ----------------------------------------------------------------------------
-- { e = "rep", r = "factionID:standing:value,..." }  { e = "skill", loc, sk = "name:rank/max,..." }
local function reputation()
	if not full() then return end
	local out = {}
	if C_Reputation and C_Reputation.GetNumFactions and C_Reputation.GetFactionDataByIndex then
		for i = 1, C_Reputation.GetNumFactions() do
			local f = C_Reputation.GetFactionDataByIndex(i)
			if f and not f.isHeader and f.factionID then out[#out + 1] = f.factionID .. ":" .. (f.reaction or 0) .. ":" .. (f.currentStanding or 0) end
		end
	elseif GetNumFactions and GetFactionInfo then
		for i = 1, GetNumFactions() do
			local r = { GetFactionInfo(i) }
			if not r[9] and r[14] then out[#out + 1] = r[14] .. ":" .. (r[3] or 0) .. ":" .. (r[6] or 0) end
		end
	end
	if #out == 0 then return end
	local s = clip(table.concat(out, ","), MAXTXT)
	local h = hash(s)
	if M4LevelGuideDB.recRepH == h then return end
	M4LevelGuideDB.recRepH = h
	record({ e = "rep", r = s })
end
local function skills()
	if not (GetNumSkillLines and GetSkillLineInfo) then return end
	local out = {}
	for i = 1, GetNumSkillLines() do
		local name, header, _, rank, _, _, max = GetSkillLineInfo(i)
		if name and not header and rank then out[#out + 1] = name:gsub("[:,]", " ") .. ":" .. rank .. "/" .. (max or 0) end
	end
	if #out == 0 then return end
	local s = clip(table.concat(out, ","), MAXTXT)
	local h = hash(s)
	if M4LevelGuideDB.recSkillH == h then return end
	M4LevelGuideDB.recSkillH = h
	record({ e = "skill", loc = LOC, sk = s })
end
local repPending, skillPending = false, false
handlers.UPDATE_FACTION = function()
	if repPending then return end
	repPending = true
	C_Timer.After(30, function() repPending = false; pcall(reputation) end)
end
handlers.SKILL_LINES_CHANGED = function()
	if skillPending then return end
	skillPending = true
	C_Timer.After(15, function() skillPending = false; pcall(skills) end)
end

-- spells learned, hearthstone bound ----------------------------------------------------------------------------------
handlers.LEARNED_SPELL_IN_TAB = function(spellID)
	if type(spellID) == "number" then record({ e = "learn", sp = spellID }) end
end
handlers.HEARTHSTONE_BOUND = function()
	local m, x, y = where()
	record({ e = "bind", to = GetBindLocation and GetBindLocation() or nil, loc = LOC, m = m, x = x, y = y })
end

handlers.GET_ITEM_INFO_RECEIVED = function(id, ok)
	if not pendingItems[id] then return end
	pendingItems[id] = nil
	nPending = nPending - 1
	if ok ~= false then pcall(sendItem, id) end
end
handlers.BAG_UPDATE_DELAYED = scanBagsSoon
handlers.PLAYER_ENTERING_WORLD = function(initial, reload)
	money = GetMoney and GetMoney()
	if initial or reload then
		C_Timer.After(20, function() pcall(scanBags); pcall(reputation); pcall(skills) end)
	end
end

local f = CreateFrame("Frame")
for ev in pairs(handlers) do pcall(f.RegisterEvent, f, ev) end
f:SetScript("OnEvent", function(_, ev, ...)
	local h = handlers[ev]
	if not h then return end
	if ev == "MERCHANT_SHOW" then merchantOpen = true elseif ev == "TRAINER_SHOW" then trainerOpen = true end
	if ns.Time then ns.Time("cat:" .. ev, function(...) local ok = pcall(h, ...) end, ...) else pcall(h, ...) end
end)
