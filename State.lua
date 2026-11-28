-- m4-levelguide: character state for the navigator (read-only, no game actions).
-- Per character: level, XP, position, every completed quest ID and the quest log with objective
-- progress. Saved into M4LevelGuideDB.chars["Realm-Name"]; refreshed shortly after login, on quest
-- turn-in and level up, written to disk on /reload or logout. Not at logout itself: the client hands
-- out empty values then (no completed quests, XP 0, no position).

local _, ns = ...
local f = CreateFrame("Frame")

local function CompletedIDs()
	local ids = {}
	if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
		for _, id in ipairs(C_QuestLog.GetAllCompletedQuestIDs() or {}) do ids[#ids + 1] = id end
	elseif GetQuestsCompleted then
		for id in pairs(GetQuestsCompleted() or {}) do ids[#ids + 1] = id end
	end
	table.sort(ids)
	return ids
end

local function QuestLog()
	local out = {}
	-- the Forever client has the modern quest log API (C_QuestLog); the old globals are gone
	if C_QuestLog and C_QuestLog.GetNumQuestLogEntries and C_QuestLog.GetInfo then
		for i = 1, C_QuestLog.GetNumQuestLogEntries() do
			local info = C_QuestLog.GetInfo(i)
			if info and not info.isHeader and info.questID and info.questID > 0 then
				local q = { id = info.questID, title = info.title, level = info.level, objectives = {},
					complete = C_QuestLog.IsComplete and C_QuestLog.IsComplete(info.questID) or nil }
				for k, o in ipairs(C_QuestLog.GetQuestObjectives(info.questID) or {}) do
					q.objectives[k] = { text = o.text, type = o.type, done = o.finished,
						have = o.numFulfilled, need = o.numRequired }
				end
				out[#out + 1] = q
			end
		end
		return out
	end
	if not GetNumQuestLogEntries then return out end
	for i = 1, GetNumQuestLogEntries() do
		local title, level, _, isHeader, _, isComplete, _, questID = GetQuestLogTitle(i)
		if not isHeader and questID then
			local q = { id = questID, title = title, level = level, complete = isComplete, objectives = {} }
			for k = 1, GetNumQuestLeaderBoards(i) do
				local text, kind, done = GetQuestLogLeaderBoard(k, i)
				q.objectives[k] = { text = text, type = kind, done = done }
			end
			out[#out + 1] = q
		end
	end
	return out
end

local function Snapshot()
	local name, realm = UnitFullName("player")
	realm = realm or GetRealmName() or "?"
	local key = (realm ~= "" and realm or "?") .. "-" .. (name or "?")
	local pos
	local mapID = C_Map.GetBestMapForUnit("player")
	if mapID then
		local p = C_Map.GetPlayerMapPosition(mapID, "player")
		if p then
			local x, y = p:GetXY()
			pos = { map = mapID, x = x, y = y }
		end
	end
	local _, race = UnitRace("player")
	local _, class = UnitClass("player")
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.chars = M4LevelGuideDB.chars or {}
	M4LevelGuideDB.chars[key] = {
		name = name, realm = realm, race = race, class = class, faction = UnitFactionGroup("player"),
		level = UnitLevel("player"), xp = UnitXP("player"), xpMax = UnitXPMax("player"),
		position = pos, completed = CompletedIDs(), questLog = QuestLog(),
		savedAt = date("%Y-%m-%d %H:%M:%S"),
	}
	return key, #M4LevelGuideDB.chars[key].completed
end

f:RegisterEvent("PLAYER_ENTERING_WORLD")
f:RegisterEvent("QUEST_TURNED_IN")
f:RegisterEvent("PLAYER_LEVEL_UP")
f:SetScript("OnEvent", function(_, event)
	-- the completed list can lag right after a turn-in: take the snapshot a moment later
	local function run()
		local ok, key, n = pcall(Snapshot)
		if not ok then print("|cffe6b85cm4-levelguide|r state failed: " .. tostring(key))
		elseif event == "PLAYER_ENTERING_WORLD" then
			print(("|cffe6b85cm4-levelguide|r: state of %s saved (%d completed quests)."):format(key, n))
		end
	end
	C_Timer.After(3, function() ns.Time("state:snapshot", run) end)
end)
