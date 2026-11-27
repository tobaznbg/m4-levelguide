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
	tip:ClearLines()
	tip:SetHyperlink(("unit:Creature-0-0-0-0-%d-0000000000"):format(id))
	local t = _G["M4LGNameTipTextLeft1"] and _G["M4LGNameTipTextLeft1"]:GetText()
	if t and t ~= "" and t ~= RETRIEVING_DATA then return t end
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

SLASH_M4LG1 = "/m4lg"
SlashCmdList.M4LG = function(msg)
	local cmd = (msg or ""):lower()
	if cmd:match("^names") then start()
	elseif cmd:match("^session") then M4LG_Session()
	elseif cmd:match("^guide") then M4LG_GuideCmd("guide")
	elseif cmd:match("^skip") then M4LG_GuideCmd("skip")
	elseif cmd:match("^back") then M4LG_GuideCmd("back")
	else
		print("|cff34c759m4lg|r: /m4lg guide  – Schritt-Fenster an/aus;  /m4lg skip / back  – Schritt vor / zurück")
		print("|cff34c759m4lg|r: /m4lg session  – Zustand als String für die Website (Planung)")
		print("|cff34c759m4lg|r: /m4lg names  – Quest-, Gegenstands- und NPC-Namen in der Spielsprache abfragen und speichern")
	end
end
