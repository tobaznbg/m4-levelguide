-- m4-levelguide consent: how much the recorder (Recorder.lua, Catalog.lua) keeps for the upload by the companion.
-- A NEW installation (no SavedVariables yet at ADDON_LOADED) is asked once, a few seconds after login:
--   "Ja (voll)"        -> M4LevelGuideDB.recLevel = "full"
--   "Nur das Nötigste" -> M4LevelGuideDB.recLevel = "basic"
-- Until the answer (M4LevelGuideDB.recAsk = true, kept across sessions) the recorder works at "basic" and the
-- question comes again at the next login. An installation that already has SavedVariables stays "full" and is never
-- asked. This file is the first of the toc: its ADDON_LOADED handler sees the SavedVariables before any other file
-- creates the table. Change later with /m4lg rec full | basic, ask again with /m4lg rec ask.

local ADDON = ...

local TEXT = "Der Recorder zeichnet auf, was dein Charakter im Spiel tut. Die m4-companion lädt das hoch; daraus "
	.. "werden die Routen für alle besser.\n\n"
	.. "|cffffffffImmer (nötig für deine Route):|r Position und Wege, Quests (angenommen, Fortschritt, abgegeben), "
	.. "Kämpfe gegen NPCs, Erfahrung und Stufe, Tode, Flüge, Ruhestein, gelernte Zauber und Fertigkeiten.\n\n"
	.. "|cffffffffZusätzlich bei „Ja (voll)“:|r gesehene NPCs und ihre Respawn-Zeiten, angebotene Quests, Texte von "
	.. "Quests, Gegenständen und NPCs, Händler- und Lehrerangebote, Flugpunkte, dein Gold, dein Ruf und deine Talente.\n\n"
	.. "|cffffffffNie:|r Chats, Namen oder Daten anderer Spieler, irgendetwas außerhalb des Spiels. Dein Charaktername "
	.. "und Realm ordnen die Daten deinem Charakter zu.\n\n"
	.. "Später ändern: /m4lg rec full  oder  /m4lg rec basic"

local win
local function answer(level)
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.recLevel = level
	M4LevelGuideDB.recAsk = nil
	if win then win:Hide() end
	print("|cff34c759m4lg|r: Aufzeichnung " .. level .. " (ändern: /m4lg rec full | basic)")
end

local function button(parent, label, width, onClick)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width, 24)
	b:SetText(label)
	b:SetScript("OnClick", onClick)
	return b
end

local function show()
	if not win then
		win = CreateFrame("Frame", "M4LGConsentFrame", UIParent, "BackdropTemplate")
		win:SetSize(460, 330); win:SetPoint("CENTER", 0, 80); win:SetFrameStrata("DIALOG")
		win:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background", edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
			edgeSize = 14, insets = { left = 4, right = 4, top = 4, bottom = 4 } })
		win:SetBackdropColor(0, 0, 0, 0.94)
		win:EnableMouse(true); win:SetMovable(true); win:RegisterForDrag("LeftButton")
		win:SetScript("OnDragStart", win.StartMoving); win:SetScript("OnDragStop", win.StopMovingOrSizing)
		local title = win:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		title:SetPoint("TOPLEFT", 14, -12)
		title:SetText("m4-levelguide: Spieldaten zur Verbesserung der Routen teilen?")
		local body = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		body:SetPoint("TOPLEFT", 14, -36); body:SetWidth(432)
		body:SetJustifyH("LEFT"); body:SetJustifyV("TOP"); body:SetSpacing(2)
		body:SetText(TEXT)
		local yes = button(win, "Ja (voll)", 150, function() answer("full") end)
		yes:SetPoint("BOTTOMLEFT", 14, 14)
		local basic = button(win, "Nur das Nötigste", 150, function() answer("basic") end)
		basic:SetPoint("BOTTOMRIGHT", -14, 14)
		-- as tall as the text needs
		win:SetHeight(math.max(200, (body:GetStringHeight() or 240) + 36 + 54))
	end
	win:Show()
end

-- /m4lg rec ask (Recorder.lua M4LG_RecCmd)
M4LG_ConsentAsk = show

local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function(_, event, name)
	if event == "ADDON_LOADED" then
		if name ~= ADDON then return end
		f:UnregisterEvent("ADDON_LOADED")
		if M4LevelGuideDB == nil then
			M4LevelGuideDB = { recAsk = true }   -- a new installation: ask
		elseif M4LevelGuideDB.recLevel == nil and not M4LevelGuideDB.recAsk then
			M4LevelGuideDB.recLevel = "full"     -- installed before the question existed: stays full, no question
		end
	elseif M4LevelGuideDB and M4LevelGuideDB.recAsk and M4LevelGuideDB.recLevel == nil then
		C_Timer.After(8, function()
			if M4LevelGuideDB.recAsk and M4LevelGuideDB.recLevel == nil then show() end
		end)
	end
end)
