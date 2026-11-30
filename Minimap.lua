-- Minimap: round button at the minimap edge, draggable around it (as in m4-companion's Minimap.lua).
-- Left click: the plan window (PlanView.lua); right click: the step window on / off. Position in
-- M4LevelGuideDB.minimap.angle. The icon: the m4 emblem in blue (media/emblem.tga) until a better one exists.
local ADDON, ns = ...

local RADIUS_PAD = 5
local button, db

local function place()
	local angle = math.rad(db.angle or 225)
	local r = (Minimap:GetWidth() / 2) + RADIUS_PAD
	button:ClearAllPoints()
	button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * r, math.sin(angle) * r)
end

local function create()
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.minimap = M4LevelGuideDB.minimap or {}
	db = M4LevelGuideDB.minimap
	if db.hide or button then return end
	button = CreateFrame("Button", "M4LGMinimapButton", Minimap)
	button:SetSize(31, 31)
	button:SetFrameStrata("MEDIUM")
	button:SetFrameLevel(8)
	button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
	button:RegisterForDrag("LeftButton")
	button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
	local bg = button:CreateTexture(nil, "BACKGROUND")
	bg:SetSize(20, 20)
	bg:SetPoint("CENTER")
	bg:SetColorTexture(0.08, 0.08, 0.09, 1)
	local icon = button:CreateTexture(nil, "ARTWORK")
	icon:SetSize(22, 22)
	icon:SetPoint("CENTER")
	icon:SetTexture("Interface\\AddOns\\m4-levelguide\\media\\emblem")
	local border = button:CreateTexture(nil, "OVERLAY")
	border:SetSize(53, 53)
	border:SetPoint("TOPLEFT")
	border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

	button:SetScript("OnClick", function(_, mouse)
		if IsShiftKeyDown() and ns.SettingsToggle then
			ns.SettingsToggle()
		elseif mouse == "RightButton" then
			if ns.GuideAPI then ns.GuideAPI.toggle() end
		elseif ns.PlanView then
			ns.PlanView.Toggle()
		end
	end)
	button:SetScript("OnDragStart", function(self)
		self:SetScript("OnUpdate", function()
			local mx, my = Minimap:GetCenter()
			local scale = Minimap:GetEffectiveScale()
			local cx, cy = GetCursorPosition()
			db.angle = math.deg(math.atan2(cy / scale - my, cx / scale - mx))
			place()
		end)
	end)
	button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
	button:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		GameTooltip:AddLine("m4 Levelguide")
		local steps, idx = nil, nil
		if ns.GuideState then steps, idx = ns.GuideState() end
		if steps then
			local rest = 0
			for j = idx or 1, #steps do rest = rest + (tonumber(steps[j].s) or 0) end
			GameTooltip:AddLine(("Schritt %d / %d · Rest %s"):format(idx or 1, #steps,
				ns.GuideAPI and ns.GuideAPI.fmtTime(rest) or ""), 0.8, 0.8, 0.8)
		else
			GameTooltip:AddLine("Kein Plan geladen", 0.8, 0.8, 0.8)
		end
		GameTooltip:AddLine("Linksklick: Plan  ·  Rechtsklick: Schritt-Fenster", 0.6, 0.6, 0.6)
		GameTooltip:AddLine("Shift+Klick: Einstellungen", 0.6, 0.6, 0.6)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function() GameTooltip:Hide() end)
	place()
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function() pcall(create) end)
