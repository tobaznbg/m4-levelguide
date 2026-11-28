-- m4-levelguide: records the player's own casts (read-only), to measure how long gathering a quest
-- object or opening something really takes on WoW Forever: spell ID and name, the cast time the
-- client reports (UnitCastingInfo), how it ended, and the object under the mouse when it started.
-- Saved in M4LevelGuideDB.casts (written on /reload or logout). Recorded quietly; the chat line per
-- cast only with "/m4lg casts" (M4LevelGuideDB.castChat), otherwise every spell would print one.

local f = CreateFrame("Frame")
local current

local function now() return GetTimePreciseSec and GetTimePreciseSec() or GetTime() end

f:RegisterUnitEvent("UNIT_SPELLCAST_START", "player")
f:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
f:RegisterUnitEvent("UNIT_SPELLCAST_INTERRUPTED", "player")
f:RegisterUnitEvent("UNIT_SPELLCAST_FAILED", "player")
f:RegisterUnitEvent("UNIT_SPELLCAST_STOP", "player")
f:SetScript("OnEvent", function(_, event, unit, castGUID, spellID)
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.casts = M4LevelGuideDB.casts or {}
	if event == "UNIT_SPELLCAST_START" then
		local name, _, _, startMs, endMs = UnitCastingInfo("player")
		local tip = GameTooltipTextLeft1 and GameTooltipTextLeft1:GetText()
		current = {
			guid = castGUID, spell = spellID, name = name or (GetSpellInfo and GetSpellInfo(spellID)),
			castMs = (startMs and endMs) and (endMs - startMs) or nil,
			object = tip, target = UnitName("target"), at = date("%H:%M:%S"), t0 = now(),
			map = C_Map.GetBestMapForUnit("player"),
		}
	elseif current and castGUID == current.guid then
		if event == "UNIT_SPELLCAST_SUCCEEDED" or event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_FAILED" then
			current.result = event:gsub("UNIT_SPELLCAST_", ""):lower()
			current.realMs = math.floor((now() - current.t0) * 1000 + 0.5)
			current.t0 = nil
			table.insert(M4LevelGuideDB.casts, current)
			if #M4LevelGuideDB.casts > 500 then table.remove(M4LevelGuideDB.casts, 1) end
			if M4LevelGuideDB.castChat then
				print(("|cffe6b85cm4-levelguide|r cast: %s (%s) %s ms, %s"):format(tostring(current.name), tostring(current.spell),
					tostring(current.castMs), current.result))
			end
			current = nil
		end
	end
end)
