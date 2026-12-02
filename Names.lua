-- /m4lg names: asks the client for names in the game's language and keeps them in M4LevelGuideDB:
--   questNames[id]  quests (M4LG_QUEST_IDS)  C_QuestLog.GetTitleForQuestID / RequestLoadQuestByID
--   itemNames[id]   items  (M4LG_ITEM_IDS)   C_Item.GetItemNameByID / RequestLoadItemDataByID
--   npcNames[id]    NPCs   (M4LG_NPC_IDS)    the first line of the creature's tooltip (unit hyperlink)
-- Written on /reload or logout. The server answers only part of a burst: unanswered ids are asked again, in up to
-- PASSES passes per kind, until none is left or a pass brings nothing new. Known names are skipped.
local PER_TICK, TICK, WAIT, PASSES = 8, 0.1, 8, 6

local tip = CreateFrame("GameTooltip", "M4LGNameTip", nil, "GameTooltipTemplate")
tip:SetOwner(WorldFrame, "ANCHOR_NONE")
local function npcName(id)
	local link = ("unit:Creature-0-0-0-0-%d-0000000000"):format(id)
	-- the client's tooltip data without a frame, where it has it (02.12.2026: "Beute von …" stayed for a mob whose
	-- model was there - the hidden tooltip below can lose its owner and then stays empty)
	if C_TooltipInfo and C_TooltipInfo.GetHyperlink then
		local ok, data = pcall(C_TooltipInfo.GetHyperlink, link)
		local line = ok and type(data) == "table" and data.lines and data.lines[1]
		local t = line and line.leftText
		if issecretvalue and issecretvalue(t) then t = nil end
		if type(t) == "string" and t ~= "" and t ~= RETRIEVING_DATA then return t end
	end
	tip:SetOwner(WorldFrame, "ANCHOR_NONE")   -- each time: a hidden tooltip loses its owner
	tip:ClearLines()
	tip:SetHyperlink(link)
	local t = _G["M4LGNameTipTextLeft1"] and _G["M4LGNameTipTextLeft1"]:GetText()
	if t and t ~= "" and t ~= RETRIEVING_DATA then return t end
end

-- one NPC's name for the step window (the dropping mob, 30.11.2026): the stored name, else asked now and kept;
-- nil until the server answered (the window asks again on its next refresh)
local _, ns = ...
ns.NpcName = function(id)
	id = tonumber(id)
	if not id then return nil end
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.npcNames = M4LevelGuideDB.npcNames or {}
	local db = M4LevelGuideDB.npcNames
	if db[id] then return db[id] end
	local ok, t = pcall(npcName, id)
	if ok and t then db[id] = t; return t end
	-- not known to the client yet (a mob never seen: "Beute von …", 02.12.2026): the name the plan brings along
	-- (plan.npcNames = { id, "Name", id, "Name", ... } like mobs2, from the server) - not kept, the game's own name
	-- replaces it once known
	local plan = ns.CurrentPlan and ns.CurrentPlan()
	local names = plan and plan.npcNames
	if type(names) ~= "table" then return nil end
	if plan.npcNameMap == nil or plan.npcNameMap.src ~= names then
		local map = { src = names }
		for i = 1, #names - 1, 2 do
			if type(names[i]) == "number" and type(names[i + 1]) == "string" then map[names[i]] = names[i + 1] end
		end
		plan.npcNameMap = map
	end
	return plan.npcNameMap[id]
end

local KINDS = {
	{ key = "questNames", ids = function() return M4LG_QUEST_IDS end, label = "Quests",
	  get = function(id) local t = C_QuestLog.GetTitleForQuestID(id); if t and t ~= "" then return t end end,
	  ask = function(id) C_QuestLog.RequestLoadQuestByID(id) end },
	{ key = "itemNames", ids = function() return M4LG_ITEM_IDS end, label = "Gegenstände",
	  get = function(id) local t = C_Item.GetItemNameByID(id); if t and t ~= "" then return t end end,
	  ask = function(id) C_Item.RequestLoadItemDataByID(id) end },
	{ key = "npcNames", ids = function() return M4LG_NPC_IDS end, label = "NPCs",
	  get = npcName, ask = function(id) npcName(id) end },
}

local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

local function runKind(k, done)
	local db = M4LevelGuideDB[k.key]
	local pending, pass, before = {}, 0, count(db)
	local function store(id)
		local t = k.get(id)
		if t then db[id] = t; pending[id] = nil; return true end
		return false
	end
	local ids = {}
	for _, id in ipairs(k.ids() or {}) do if not db[id] then ids[#ids + 1] = id end end
	print(("|cff34c759m4lg|r: %s: %d schon da, frage %d ab ..."):format(k.label, before, #ids))
	local runPass
	local function afterPass()
		for pid in pairs(pending) do store(pid) end
		local have, miss = count(db), count(pending)
		print(("|cff34c759m4lg|r: %s Durchgang %d: %d Namen, %d offen"):format(k.label, pass, have, miss))
		if miss > 0 and pass < PASSES and have > before then
			before = have
			local rest = {}
			for pid in pairs(pending) do rest[#rest + 1] = pid end
			table.sort(rest)
			runPass(rest)
		else
			done(have, miss)
		end
	end
	runPass = function(list)
		pass = pass + 1
		local pos, ticker = 1, nil
		ticker = C_Timer.NewTicker(TICK, function()
			for _ = 1, PER_TICK do
				local id = list[pos]
				if not id then ticker:Cancel(); C_Timer.After(WAIT, afterPass); return end
				pos = pos + 1
				if not store(id) then pending[id] = true; k.ask(id) end
			end
		end)
	end
	if #ids == 0 then done(before, 0) else runPass(ids) end
end

local function start()
	M4LevelGuideDB = M4LevelGuideDB or {}
	for _, k in ipairs(KINDS) do M4LevelGuideDB[k.key] = M4LevelGuideDB[k.key] or {} end
	local i = 0
	local function nextKind()
		i = i + 1
		local k = KINDS[i]
		if not k then
			M4LevelGuideDB.questNamesAt = date("%Y-%m-%d %H:%M:%S")
			M4LevelGuideDB.questNamesLocale = GetLocale()
			print("|cff34c759m4lg|r: fertig. Jetzt /reload (schreibt die Namen auf die Platte).")
			return
		end
		runKind(k, function(have, miss)
			print(("|cff34c759m4lg|r: %s fertig: %d Namen, %d ohne Antwort"):format(k.label, have, miss))
			nextKind()
		end)
	end
	nextKind()
end

M4LG_ReloadAt = GetTime()

SLASH_M4LG1 = "/m4lg"
SlashCmdList.M4LG = function(msg)
	local cmd = (msg or ""):lower()
	if cmd:match("^names") then start()
	elseif cmd:match("^session") then M4LG_Session()
	elseif cmd:match("^einst") or cmd:match("^settings") or cmd:match("^optionen") then if M4LG_SettingsToggle then M4LG_SettingsToggle() end
	elseif cmd:match("^plan") then if M4LG_PlanToggle then M4LG_PlanToggle() end
	elseif cmd:match("^guides") then M4LG_GuideCmd("guides", cmd:match("^guides%s+(%d+)"))
	elseif cmd:match("^guide") then M4LG_GuideCmd("guide")
	elseif cmd:match("^skip") then M4LG_GuideCmd("skip")
	elseif cmd:match("^back") then M4LG_GuideCmd("back")
	elseif cmd:match("^debug") then M4LG_GuideCmd("debug")
	elseif cmd:match("^maps") then M4LG_DumpMaps()
	elseif cmd:match("^rec") then M4LG_RecCmd(cmd:match("^rec%s+(%a+)"))
	elseif cmd:match("^karte") or cmd:match("^map") then M4LG_MapRouteCmd()
	elseif cmd:match("^plak") then M4LG_PlateCmd()
	elseif cmd:match("^cpu") then
		-- which addons use the most CPU since the last /reload (needs "/console scriptProfile 1" + /reload;
		-- profiling itself costs frame time: switch it off again with "/console scriptProfile 0" + /reload)
		if not GetCVarBool("scriptProfile") then
			print("|cff34c759m4lg|r: erst |cffffd100/console scriptProfile 1|r und |cffffd100/reload|r, ein paar Minuten spielen, dann /m4lg cpu")
			return
		end
		UpdateAddOnCPUUsage()
		local num = (C_AddOns and C_AddOns.GetNumAddOns or GetNumAddOns)()
		local info = C_AddOns and C_AddOns.GetAddOnInfo or GetAddOnInfo
		local list, total = {}, 0
		for i = 1, num do
			local ms = GetAddOnCPUUsage(i) or 0
			if ms > 0 then list[#list + 1] = { (info(i)), ms }; total = total + ms end
		end
		table.sort(list, function(a, b) return a[2] > b[2] end)
		print(("|cff34c759m4lg|r: CPU seit /reload (%.0f s), gesamt %.0f ms:"):format(GetTime() - (M4LG_ReloadAt or 0), total))
		for i = 1, math.min(10, #list) do print(("  %d. %s  %.0f ms"):format(i, list[i][1], list[i][2])) end
	elseif cmd:match("^casts") then
		M4LevelGuideDB = M4LevelGuideDB or {}
		M4LevelGuideDB.castChat = not M4LevelGuideDB.castChat or nil
		print("|cff34c759m4lg|r: Zauber im Chat " .. (M4LevelGuideDB.castChat and "an" or "aus") .. " (aufgezeichnet wird immer).")
	else
		print("|cff34c759m4lg|r: /m4lg einstellungen  – Einstellungen (auch Shift+Klick auf den Minimap-Knopf)")
		print("|cff34c759m4lg|r: /m4lg guide  – Schritt-Fenster an/aus;  /m4lg skip / back  – Schritt vor / zurück")
		print("|cff34c759m4lg|r: /m4lg guides  – aktive Guides zeigen und wählen;  /m4lg guides 2  – Guide 2 zeigen")
		print("|cff34c759m4lg|r: /m4lg karte  – Route der nächsten Schritte auf der Weltkarte an/aus")
		print("|cff34c759m4lg|r: /m4lg plaketten  – Namensplaketten freundlicher NPCs an/aus (Symbol über dem nächsten NPC)")
		print("|cff34c759m4lg|r: /m4lg session  – Zustand als String für die Website (Planung)")
		print("|cff34c759m4lg|r: /m4lg names  – Quest-, Gegenstands- und NPC-Namen in der Spielsprache abfragen und speichern")
		print("|cff34c759m4lg|r: /m4lg rec full | basic  – wie viel der Recorder aufzeichnet (rec ask zeigt die Frage noch einmal)")
		print("|cff34c759m4lg|r: Entwicklung: /m4lg maps  – Kartendaten sichern;  /m4lg casts  – Zauber im Chat an/aus")
		print("|cff34c759m4lg|r: /m4lg debug  – Debug-Fenster unter dem Schritt-Fenster an/aus (Zeiten, Rest, XP/h)")
	end
end
