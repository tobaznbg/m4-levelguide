-- Settings window (30.11.2026): player choices kept in M4LevelGuideDB.settings.
--   ns.Setting(key) -> value (the default when never set); ns.SetSetting(key, value) saves it and fires "settings"
--   (ns.On("settings", fn(key, value))); ns.SettingsToggle() / M4LG_SettingsToggle() show / hide the window.
-- Opened with /m4lg einstellungen and Shift+click on the minimap button.
local ADDON, ns = ...

-- every option with its default; a section groups them under a gold heading
local SECTIONS = {
	{ title = "Immersions-Einstellungen", options = {
		{ key = "plateChance", default = false, label = "Dropchance an den Namensplaketten anzeigen",
		  tip = "Zeigt neben dem Beutel-Symbol über einem Mob, wie oft er das Quest-Item fallen lässt (in Prozent)." },
		{ key = "caveNoRoute", default = true, label = "In Quest-Höhlen keine Wegführung",
		  tip = "Liegt eine Quest in der Höhle oder kommst du gerade von einer, zeigt der Guide dort weder Linie noch Pfeil noch Entfernung - den Weg findest du selbst. Höhlen, durch die du nur durchläufst, werden normal geführt." },
		{ key = "miniGivers", default = true, label = "Plan-Questgeber auf der Minimap golden umranden",
		  tip = "Ein goldener Ring um das ! der Questgeber, deren Quest du laut Plan jetzt annehmen sollst (bis zum nächsten Flug / Ruhestein). Blizzards ! selbst lassen sich auf Forever nicht ändern." },
		{ key = "plateCombo", default = true, label = "Combopunkte über der Namensplakette des Ziels",
		  tip = "Schurken und Druiden in Katzengestalt: die Combopunkte groß über der Namensplakette des Gegners, den du im Ziel hast." },
	} },
	{ title = "Questliste", options = {
		{ key = "questList", default = true, label = "Eigene Questliste statt Blizzards Zielverfolgung",
		  tip = "Zeigt die Quests nach dem Plan geordnet (Jetzt, Abgabe bereit, Offen, Nicht im Plan, Gruppe & Dungeon) im Stil von Blizzards Zielverfolgung und blendet Blizzards Zielverfolgung aus. Aus: Blizzards Liste kommt zurück." },
		{ key = "navPortrait", default = true, label = "NPC-Bild in der Questliste",
		  tip = "Zeigt im Jetzt-Eintrag der Questliste links ein kleines Bild des NPCs (Questgeber, Abgabe-NPC oder der Mob des Ziels)." },
		{ key = "navWindow", default = true, label = "Navi-Fenster über der Questliste",
		  tip = "Zeigt den aktuellen Schritt im Navi-Fenster mit NPC-Porträt, angedockt über der Questliste (ist die eigene Questliste aus: frei verschiebbar). Aus: der Schritt steht als Jetzt-Eintrag in der Questliste." },
	} },
}
local DEFAULT = {}
for _, sec in ipairs(SECTIONS) do for _, o in ipairs(sec.options) do DEFAULT[o.key] = o.default end end

local function db()
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.settings = M4LevelGuideDB.settings or {}
	return M4LevelGuideDB.settings
end

function ns.Setting(key)
	local v = db()[key]
	if v == nil then return DEFAULT[key] end
	return v
end

function ns.SetSetting(key, value)
	db()[key] = value
	if ns.Fire then ns.Fire("settings", key, value) end
end

local win
local function build()
	local ok, f = pcall(CreateFrame, "Frame", "M4LevelGuideSettings", UIParent, "BasicFrameTemplateWithInset")
	if not ok or not f then f = CreateFrame("Frame", "M4LevelGuideSettings", UIParent, "BackdropTemplate") end
	if f.SetBackdrop and not f.TitleBg then
		f:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border", tile = true, tileSize = 32, edgeSize = 32,
			insets = { left = 11, right = 12, top = 12, bottom = 11 } })
		local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
		close:SetPoint("TOPRIGHT", -4, -4)
	end
	f:SetSize(420, 120)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	f:SetClampedToScreen(true)
	tinsert(UISpecialFrames, "M4LevelGuideSettings")   -- Escape closes it
	local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	title:SetPoint("TOP", 0, -6)
	title:SetText("m4 Levelguide – Einstellungen")

	local y = -36
	f.checks = {}
	for _, sec in ipairs(SECTIONS) do
		local h = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		h:SetPoint("TOPLEFT", 18, y)
		h:SetText(sec.title)
		y = y - 22
		for _, o in ipairs(sec.options) do
			local cb = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
			cb:SetSize(24, 24)
			cb:SetPoint("TOPLEFT", 22, y)
			local label = cb:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			label:SetPoint("LEFT", cb, "RIGHT", 4, 1)
			label:SetText(o.label)
			if cb.Text then cb.Text:SetText("") end
			if cb.text then cb.text:SetText("") end
			cb:SetScript("OnClick", function(self) ns.SetSetting(o.key, self:GetChecked() and true or false) end)
			cb:SetScript("OnEnter", function(self)
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:AddLine(o.label, 1, 1, 1)
				GameTooltip:AddLine(o.tip, nil, nil, nil, true)
				GameTooltip:Show()
			end)
			cb:SetScript("OnLeave", function() GameTooltip:Hide() end)
			f.checks[o.key] = cb
			y = y - 26
		end
		y = y - 8
	end
	f:SetHeight(-y + 16)
	f:SetScript("OnShow", function(self)
		for key, cb in pairs(self.checks) do cb:SetChecked(ns.Setting(key) and true or false) end
	end)
	f:Hide()
	return f
end

function ns.SettingsToggle()
	win = win or build()
	if win:IsShown() then win:Hide() else win:Show() end
end
M4LG_SettingsToggle = ns.SettingsToggle
