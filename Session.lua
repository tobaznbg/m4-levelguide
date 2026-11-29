-- /m4lg session: the character's state as one text string for the planner website (copy with Ctrl+C there,
-- paste on the site). Read-only, no game actions. The site plans the route and gives back a plan string
-- (imported later with /m4lg plan).

local _, ns = ...
--
-- Format "M4LG1:" .. base64(lines), every line "key=value":
--   v  format version (1)
--   c  name|realm|race|class|faction|level|xp|xpMax
--   p  uiMapID|x|y            the player's map position (0..1 on that map)
--   h  hearthstone bind       GetBindLocation() (the inn's area name)
--   d  completed quests       ascending ids as differences, base 36, comma separated
--   l  quest log              id:complete(0/1):have/need,have/need..;id:...
--   t  known flight points    TaxiNodes ids, base 36 (empty: never seen a flight master since this version)
--   tc continents whose flight map was seen   uiMap ids 1414 / 1415, comma separated (0.9.2+)
--   r  reputation             factionID:value,...  (value = the reputation number, e.g. -3500 Unfriendly,
--                             0 Neutral; every faction the client knows - the planner leaves out quests whose
--                             giver is hostile at the character's standing)
--   m  money (copper), s  date

-- every faction the client knows: id:reputation value (the bar value, -42000..42999), ascending ids
local function reputations()
	local out = {}
	for id = 1, 2600 do
		local name, value
		if C_Reputation and C_Reputation.GetFactionDataByID then
			local d = C_Reputation.GetFactionDataByID(id)
			if d and d.name and d.currentStanding then name, value = d.name, d.currentStanding end
		end
		if not name and GetFactionInfoByID then
			local n, _, _, _, _, barValue = GetFactionInfoByID(id)
			if n and barValue then name, value = n, barValue end
		end
		if name and value then out[#out + 1] = id .. ":" .. math.floor(value) end
	end
	return table.concat(out, ",")
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function base64(s)
	local out, n = {}, #s
	for i = 1, n, 3 do
		local a, b, c = s:byte(i, i + 2)
		local v = a * 65536 + (b or 0) * 256 + (c or 0)
		local q = { math.floor(v / 262144) % 64, math.floor(v / 4096) % 64, math.floor(v / 64) % 64, v % 64 }
		out[#out + 1] = B64:sub(q[1] + 1, q[1] + 1) .. B64:sub(q[2] + 1, q[2] + 1)
			.. (b and B64:sub(q[3] + 1, q[3] + 1) or "=") .. (c and B64:sub(q[4] + 1, q[4] + 1) or "=")
	end
	return table.concat(out)
end

local function b36(n)
	local d, s = "0123456789abcdefghijklmnopqrstuvwxyz", ""
	if n == 0 then return "0" end
	while n > 0 do local r = n % 36; s = d:sub(r + 1, r + 1) .. s; n = math.floor(n / 36) end
	return s
end

local function completed()
	local ids = {}
	if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
		for _, id in ipairs(C_QuestLog.GetAllCompletedQuestIDs() or {}) do ids[#ids + 1] = id end
	end
	table.sort(ids)
	local out, prev = {}, 0
	for _, id in ipairs(ids) do out[#out + 1] = b36(id - prev); prev = id end
	return table.concat(out, ","), #ids
end

local function questLog()
	local out = {}
	for i = 1, C_QuestLog.GetNumQuestLogEntries() do
		local info = C_QuestLog.GetInfo(i)
		if info and not info.isHeader and info.questID and info.questID > 0 then
			local objs = {}
			for _, o in ipairs(C_QuestLog.GetQuestObjectives(info.questID) or {}) do
				objs[#objs + 1] = (o.numFulfilled or (o.finished and 1 or 0)) .. "/" .. (o.numRequired or 1)
			end
			out[#out + 1] = info.questID .. ":" .. ((C_QuestLog.IsComplete(info.questID) and 1) or 0) .. ":" .. table.concat(objs, ",")
		end
	end
	return table.concat(out, ";"), #out
end

-- flight points, kept per character in M4LevelGuideDB.taxi[charKey] = { [nodeID] = true }:
--   * every flight map that opens: all known nodes of it (the game shows only the continent the player is on)
--   * every "new flight path discovered" message (UI_INFO_MESSAGE / CHAT_MSG_SYSTEM with ERR_NEWTAXIPATH): the flight
--     point nearest to the player (TaxiNodes.lua: generated table node -> continent map x / y), at once - before
--     0.9.2 a point learned without opening the map afterwards (Everlook, Hyjal, the Eastern Kingdoms) was missing
-- M4LevelGuideDB.taxiMaps[charKey] = { [1414] = true, [1415] = true }: continents whose flight map was seen (a
-- reminder at login for the others; the session line tc)
local function charKey()
	local name, realm = UnitFullName("player")
	return ((realm and realm ~= "") and realm or (GetRealmName() or "?")) .. "-" .. (name or "?")
end
local CONTINENTS = { 1414, 1415 }
local CONT_NAME = { [1414] = "Kalimdor", [1415] = "den Östlichen Königreichen" }
local function taxiDB(field)
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB[field] = M4LevelGuideDB[field] or {}
	local k = charKey()
	M4LevelGuideDB[field][k] = M4LevelGuideDB[field][k] or {}
	return M4LevelGuideDB[field][k]
end
-- the continent the player is on and the position on its map (nil off both: instance, unknown map)
local function continentPos()
	if not (C_Map and C_Map.GetPlayerMapPosition) then return nil end
	for _, c in ipairs(CONTINENTS) do
		local ok, p = pcall(C_Map.GetPlayerMapPosition, c, "player")
		if ok and p then
			local x, y = p:GetXY()
			if x and y and (x > 0 or y > 0) then return c, x, y end
		end
	end
	return nil
end
local NEAR_UNITS = 6.0 -- world map units (~270 yd): a flight master stands at its node
local function nearestNode(c, x, y)
	local nodes, size = ns.TaxiNodes, ns.TaxiContinentSize and ns.TaxiContinentSize[c]
	if not (nodes and size) then return nil end
	local best, bd
	for id, n in pairs(nodes) do
		if n[1] == c then
			local du, dv = (n[2] - x) * size[1], (n[3] - y) * size[2]
			local d = math.sqrt(du * du + dv * dv)
			if not bd or d < bd then best, bd = id, d end
		end
	end
	if best and bd <= NEAR_UNITS then return best, nodes[best][4] end
	return nil
end
local lastLearn = 0
local function learnHere()
	if GetTime() - lastLearn < 2 then return end -- the message comes on two channels
	lastLearn = GetTime()
	local c, x, y = continentPos()
	if not c then return end
	local id, name = nearestNode(c, x, y)
	if not id then
		print("|cffff9f0am4lg|r: Neuer Flugpunkt entdeckt, aber nicht zugeordnet – bitte einmal die Flugkarte öffnen.")
		return
	end
	local t = taxiDB("taxi")
	if not t[id] then
		t[id] = true
		print(("|cff34c759m4lg|r: Neuer Flugpunkt gemerkt: %s."):format(name or tostring(id)))
	end
end
ns.TaxiLearnHere, ns.TaxiNearest = learnHere, nearestNode -- (tests)

local tf = CreateFrame("Frame")
tf:RegisterEvent("TAXIMAP_OPENED")
tf:RegisterEvent("UI_INFO_MESSAGE")
tf:RegisterEvent("CHAT_MSG_SYSTEM")
tf:SetScript("OnEvent", function(_, event, a1, a2)
	if event == "UI_INFO_MESSAGE" or event == "CHAT_MSG_SYSTEM" then
		local msg = (event == "UI_INFO_MESSAGE") and (type(a2) == "string" and a2 or a1) or a1
		if type(msg) == "string" and ERR_NEWTAXIPATH and msg == ERR_NEWTAXIPATH then pcall(learnHere) end
		return
	end
	if not (C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID) then return end
	local t = taxiDB("taxi")
	local n = 0
	for _, node in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
		local unreachable = Enum and Enum.FlightPathState and node.state == Enum.FlightPathState.Unreachable
		if node.nodeID and not unreachable then t[node.nodeID] = true; n = n + 1 end
	end
	local c = continentPos()
	if c then taxiDB("taxiMaps")[c] = true end
	print(("|cff34c759m4lg|r: %d bekannte Flugpunkte gemerkt%s."):format(n, c and (" (" .. (c == 1414 and "Kalimdor" or "Östliche Königreiche") .. ")") or ""))
end)

-- reminders at login: no flight points known at all (the planner then assumes all of them, which is wrong), or a
-- continent whose flight map the addon has never seen (new points there are only known from the discovery message)
local function knownTaxiCount()
	local n = 0
	for _ in pairs((M4LevelGuideDB and M4LevelGuideDB.taxi and M4LevelGuideDB.taxi[charKey()]) or {}) do n = n + 1 end
	return n
end
local function mapsSeen()
	M4LevelGuideDB = M4LevelGuideDB or {}
	local first = not (M4LevelGuideDB.taxiMaps and M4LevelGuideDB.taxiMaps[charKey()])
	local seen = taxiDB("taxiMaps")
	if first then
		-- (before 0.9.2 every known point came from a flight map: its continent counts as seen)
		for id in pairs((M4LevelGuideDB.taxi and M4LevelGuideDB.taxi[charKey()]) or {}) do
			local n = ns.TaxiNodes and ns.TaxiNodes[id]
			if n then seen[n[1]] = true end
		end
	end
	return seen
end
local rf = CreateFrame("Frame")
rf:RegisterEvent("PLAYER_ENTERING_WORLD")
rf:SetScript("OnEvent", function(_, _, isLogin, isReload)
	if isLogin == false and isReload == false then return end -- (zoning: no reminder)
	C_Timer.After(6, function()
		local seen = mapsSeen()
		if knownTaxiCount() == 0 then
			print("|cffff9f0am4lg|r: Ich kenne deine Flugpunkte noch nicht. Bitte einmal einen |cffffd100Flugmeister|r ansprechen und die Flugkarte öffnen – dann plant die Website nur mit deinen echten Flugpunkten.")
			if RaidNotice_AddMessage and RaidWarningFrame then
				RaidNotice_AddMessage(RaidWarningFrame, "m4lg: Bitte einmal zum Flugmeister (Flugkarte öffnen)", ChatTypeInfo["RAID_WARNING"])
			end
			return
		end
		local miss = {}
		for _, c in ipairs(CONTINENTS) do
			if not seen[c] then miss[#miss + 1] = CONT_NAME[c] end
		end
		if #miss > 0 then
			print(("|cffff9f0am4lg|r: Öffne einmal die Flugkarte in %s, damit ich alle deine Flugpunkte dort kenne (neu entdeckte merke ich mir auch so)."):format(table.concat(miss, " und ")))
		end
	end)
end)

local function sessionString()
	local name, realm = UnitFullName("player")
	realm = (realm and realm ~= "") and realm or (GetRealmName() or "")
	local _, race = UnitRace("player")
	local _, class = UnitClass("player")
	local lines = { "v=1" }
	lines[#lines + 1] = "c=" .. table.concat({ name or "?", realm, race or "", class or "", UnitFactionGroup("player") or "",
		UnitLevel("player"), UnitXP("player"), UnitXPMax("player") }, "|")
	local mapID = C_Map.GetBestMapForUnit("player")
	local p = mapID and C_Map.GetPlayerMapPosition(mapID, "player")
	if p then
		local x, y = p:GetXY()
		lines[#lines + 1] = ("p=%d|%.5f|%.5f"):format(mapID, x, y)
	end
	lines[#lines + 1] = "h=" .. (GetBindLocation() or "")
	local d, nd = completed()
	lines[#lines + 1] = "d=" .. d
	local l, nl = questLog()
	lines[#lines + 1] = "l=" .. l
	local known = {}
	for id in pairs((M4LevelGuideDB and M4LevelGuideDB.taxi and M4LevelGuideDB.taxi[charKey()]) or {}) do known[#known + 1] = id end
	table.sort(known)
	for i, id in ipairs(known) do known[i] = b36(id) end
	lines[#lines + 1] = "t=" .. table.concat(known, ",")
	local maps = {}
	for _, c in ipairs(CONTINENTS) do if mapsSeen()[c] then maps[#maps + 1] = tostring(c) end end
	lines[#lines + 1] = "tc=" .. table.concat(maps, ",")
	lines[#lines + 1] = "r=" .. reputations()
	lines[#lines + 1] = "m=" .. (GetMoney() or 0)
	lines[#lines + 1] = "s=" .. date("%Y-%m-%d %H:%M:%S")
	return "M4LG1:" .. base64(table.concat(lines, "\n")), nd, nl, #known
end

-- the window: one text field, selected, so Ctrl+C copies it
local win
local function show(text, info)
	if not win then
		win = CreateFrame("Frame", "M4LGSessionFrame", UIParent, "BackdropTemplate")
		win:SetSize(520, 120); win:SetPoint("CENTER"); win:SetFrameStrata("DIALOG")
		win:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
			edgeSize = 14, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
		win:SetBackdropColor(0, 0, 0, 0.92)
		win:EnableMouse(true); win:SetMovable(true); win:RegisterForDrag("LeftButton")
		win:SetScript("OnDragStart", win.StartMoving); win:SetScript("OnDragStop", win.StopMovingOrSizing)
		win.title = win:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		win.title:SetPoint("TOPLEFT", 12, -10)
		win.info = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		win.info:SetPoint("TOPLEFT", 12, -30); win.info:SetJustifyH("LEFT")
		local eb = CreateFrame("EditBox", nil, win, "InputBoxTemplate")
		eb:SetSize(490, 24); eb:SetPoint("BOTTOMLEFT", 16, 16); eb:SetAutoFocus(false); eb:SetMaxLetters(0)
		eb:SetScript("OnEscapePressed", function() win:Hide() end)
		eb:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
		eb:SetScript("OnMouseUp", function(self) self:HighlightText() end)
		eb:SetScript("OnTextChanged", function(self, user) if user then self:SetText(win.text); self:HighlightText() end end)
		win.eb = eb
		local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT", -2, -2)
	end
	win.text = text
	win.title:SetText("m4-levelguide: Session-String")
	win.info:SetText(info .. "\nStrg+C kopiert – oder /reload, dann holt die Website ihn selbst. Esc schließt.")
	win.eb:SetText(text); win:Show(); win.eb:SetFocus(); win.eb:HighlightText()
end

M4LG_CharKey = charKey

-- Automatic session: M4LevelGuideDB.session is kept current so the companion gets it on every /reload and
-- logout without /m4lg session. At logout (and sometimes while leaving the world) the client hands out empty
-- values (no completed quests, XP max 0, no position, see State.lua): such a snapshot never replaces the last
-- good one. Good snapshots are taken after login, on quest/level/zone changes, every 2 minutes and when leaving
-- the world.
local lastGood = 0   -- completed-quest count of the last stored snapshot (completed quests never shrink)
local function storeSession(force)
	local ok, s, nd, nl, nt = pcall(sessionString)
	if not ok then return false, s end
	local good = (UnitXPMax("player") or 0) > 0 and (UnitLevel("player") or 0) > 0
		and (nd > 0 or (lastGood == 0 and UnitLevel("player") <= 2)) and nd >= lastGood
		and C_Map.GetBestMapForUnit("player") ~= nil
	if not good and not force then return false end
	lastGood = math.max(lastGood, nd)
	-- also kept in the saved variables (written on /reload): the website can fetch it without the clipboard
	-- (streaming clients like Moonlight don't pass the clipboard through)
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.session = { text = s, at = date("%Y-%m-%d %H:%M:%S"), char = charKey() }
	return true, s, nd, nl, nt
end

local af = CreateFrame("Frame")
af:RegisterEvent("PLAYER_ENTERING_WORLD")
af:RegisterEvent("PLAYER_LEAVING_WORLD")
af:RegisterEvent("PLAYER_LOGOUT")
af:RegisterEvent("QUEST_TURNED_IN")
af:RegisterEvent("QUEST_ACCEPTED")
af:RegisterEvent("PLAYER_LEVEL_UP")
af:RegisterEvent("ZONE_CHANGED_NEW_AREA")
-- timed for the lag recorder (Core.lua)
local function timedStore() ns.Time("session:store", storeSession, false) end
af:SetScript("OnEvent", function(_, event)
	if event == "PLAYER_LEAVING_WORLD" or event == "PLAYER_LOGOUT" then
		storeSession(false)   -- only if the client still hands out real values
	elseif event == "PLAYER_ENTERING_WORLD" then
		C_Timer.After(4, timedStore)
	else
		-- the completed list lags a moment behind a turn-in
		C_Timer.After(3, timedStore)
	end
end)
C_Timer.NewTicker(120, timedStore)

M4LG_Session = function()
	local ok, s, nd, nl, nt = storeSession(true)
	if not ok then print("|cffe6b85cm4lg|r: Session fehlgeschlagen: " .. tostring(s)); return end
	print("|cff34c759m4lg|r: Session gespeichert – nach /reload kann die Website sie holen.")
	show(s, ("%d Zeichen · %d erledigte Quests · %d im Questlog · %s"):format(#s, nd, nl,
		nt > 0 and (nt .. " bekannte Flugpunkte") or "|cffff9f0aFlugpunkte unbekannt – erst zum Flugmeister (Flugkarte öffnen)!|r"))
end
