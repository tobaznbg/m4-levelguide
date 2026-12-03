-- Combo points over the target's nameplate (03.12.2026: "unbedingt bei Combo-Klassen die Combopunkte schön sichtbar
-- über der Enemy-Nameplate"): a row of five round points right above the plate of the unit in the target - lit ones
-- gold to red (the fifth red), unlit ones dark. Only for classes with combo points (rogue, druid); hidden at 0 points
-- for a druid out of cat form. Setting "plateCombo" (Settings.lua, default on). Needs enemy nameplates switched on.

local _, ns = ...

local _, class = UnitClass("player")
if class ~= "ROGUE" and class ~= "DRUID" then return end

local MAX, SIZE, GAP = 5, 14, 3
local MASK = "Interface/CharacterFrame/TempPortraitAlphaMask"
local LIT = { { 1, 0.85, 0.1 }, { 1, 0.75, 0.1 }, { 1, 0.6, 0.1 }, { 1, 0.4, 0.1 }, { 1, 0.15, 0.1 } }

local function on() return not ns.Setting or ns.Setting("plateCombo") ~= false end
local function secret(v) return issecretvalue ~= nil and v ~= nil and issecretvalue(v) end

local row = CreateFrame("Frame", nil, UIParent)
row:SetSize(MAX * SIZE + (MAX - 1) * GAP, SIZE)
row:SetFrameStrata("HIGH")
row:Hide()
row.pips = {}
for i = 1, MAX do
	local p = CreateFrame("Frame", nil, row)
	p:SetSize(SIZE, SIZE)
	p:SetPoint("LEFT", (i - 1) * (SIZE + GAP), 0)
	-- a dark rim, the point inside it
	local rim = p:CreateTexture(nil, "BACKGROUND")
	rim:SetAllPoints(); rim:SetColorTexture(0, 0, 0, 0.85)
	local fill = p:CreateTexture(nil, "ARTWORK")
	fill:SetPoint("TOPLEFT", 2, -2); fill:SetPoint("BOTTOMRIGHT", -2, 2)
	fill:SetColorTexture(0.25, 0.25, 0.25, 0.9)
	if p.CreateMaskTexture then
		local m1 = p:CreateMaskTexture(); m1:SetAllPoints(rim); m1:SetTexture(MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
		rim:AddMaskTexture(m1)
		local m2 = p:CreateMaskTexture(); m2:SetAllPoints(fill); m2:SetTexture(MASK, "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
		fill:AddMaskTexture(m2)
	end
	p.fill = fill
	row.pips[i] = p
end

local function points()
	local n
	if UnitPower and Enum and Enum.PowerType and Enum.PowerType.ComboPoints then n = UnitPower("player", Enum.PowerType.ComboPoints) end
	if (not n or n == 0) and GetComboPoints then n = GetComboPoints("player", "target") end
	if secret(n) then return nil end
	return tonumber(n) or 0
end

local function update()
	if not on() or not UnitExists("target") or not UnitCanAttack("player", "target") then row:Hide(); return end
	local plate = C_NamePlate and C_NamePlate.GetNamePlateForUnit and C_NamePlate.GetNamePlateForUnit("target")
	local n = points()
	if not plate or not n or (n == 0 and class == "DRUID" and GetShapeshiftFormID and GetShapeshiftFormID() ~= 1) then row:Hide(); return end
	row:SetParent(plate)
	row:SetFrameStrata("HIGH")
	row:ClearAllPoints()
	row:SetPoint("BOTTOM", plate, "TOP", 0, 2)
	row:SetScale(1)
	for i, p in ipairs(row.pips) do
		local c = i <= n and LIT[n >= MAX and MAX or i] or nil
		if c then p.fill:SetColorTexture(c[1], c[2], c[3], 1) else p.fill:SetColorTexture(0.25, 0.25, 0.25, 0.9) end
	end
	row:Show()
end

local f = CreateFrame("Frame")
for _, e in ipairs({ "PLAYER_TARGET_CHANGED", "NAME_PLATE_UNIT_ADDED", "NAME_PLATE_UNIT_REMOVED", "PLAYER_ENTERING_WORLD",
	"UNIT_POWER_FREQUENT", "UNIT_POWER_UPDATE", "PLAYER_COMBO_POINTS", "UNIT_COMBO_POINTS", "UPDATE_SHAPESHIFT_FORM" }) do
	pcall(f.RegisterEvent, f, e)
end
f:SetScript("OnEvent", function(_, ev, unit)
	if (ev == "UNIT_POWER_FREQUENT" or ev == "UNIT_POWER_UPDATE") and unit ~= "player" then return end
	ns.Safe(update)
end)
if ns.On then ns.On("settings", function(key) if key == "plateCombo" then ns.Safe(update) end end) end
