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
--   m  money (copper), s  date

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

-- flight points: whenever a flight master's map is open, the ones you know are kept per character
local function charKey()
	local name, realm = UnitFullName("player")
	return ((realm and realm ~= "") and realm or (GetRealmName() or "?")) .. "-" .. (name or "?")
end
local tf = CreateFrame("Frame")
tf:RegisterEvent("TAXIMAP_OPENED")
tf:SetScript("OnEvent", function()
	if not (C_TaxiMap and C_TaxiMap.GetAllTaxiNodes and GetTaxiMapID) then return end
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.taxi = M4LevelGuideDB.taxi or {}
	local k = charKey()
	M4LevelGuideDB.taxi[k] = M4LevelGuideDB.taxi[k] or {}
	local n = 0
	for _, node in ipairs(C_TaxiMap.GetAllTaxiNodes(GetTaxiMapID()) or {}) do
		local unreachable = Enum and Enum.FlightPathState and node.state == Enum.FlightPathState.Unreachable
		if node.nodeID and not unreachable then M4LevelGuideDB.taxi[k][node.nodeID] = true; n = n + 1 end
	end
	print(("|cff34c759m4lg|r: %d bekannte Flugpunkte gemerkt."):format(n))
end)

-- no flight points known yet: remind at login (the planner then assumes all of them, which is wrong)
local function knownTaxiCount()
	local n = 0
	for _ in pairs((M4LevelGuideDB and M4LevelGuideDB.taxi and M4LevelGuideDB.taxi[charKey()]) or {}) do n = n + 1 end
	return n
end
local rf = CreateFrame("Frame")
rf:RegisterEvent("PLAYER_ENTERING_WORLD")
rf:SetScript("OnEvent", function()
	C_Timer.After(6, function()
		if knownTaxiCount() == 0 then
			print("|cffff9f0am4lg|r: Ich kenne deine Flugpunkte noch nicht. Bitte einmal einen |cffffd100Flugmeister|r ansprechen und die Flugkarte öffnen – dann plant die Website nur mit deinen echten Flugpunkten.")
			if RaidNotice_AddMessage and RaidWarningFrame then
				RaidNotice_AddMessage(RaidWarningFrame, "m4lg: Bitte einmal zum Flugmeister (Flugkarte öffnen)", ChatTypeInfo["RAID_WARNING"])
			end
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
