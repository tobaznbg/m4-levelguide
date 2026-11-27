-- m4-levelguide: dev build. Dumps every map's art layers and tile file IDs (C_Map) into
-- SavedVariables, so the analysis web app can extract the same art from the game files.
-- Read-only: no game actions. Written on /reload or logout.

local ADDON = ...
local f = CreateFrame("Frame")

local function DumpMaps()
	local maps = {}
	local count = 0
	for id = 1, 3000 do
		local info = C_Map.GetMapInfo(id)
		if info then
			local entry = { name = info.name, mapType = info.mapType, parent = info.parentMapID }
			local layers = C_Map.GetMapArtLayers(id)
			if layers and layers[1] then
				entry.layers = {}
				for i, l in ipairs(layers) do
					entry.layers[i] = {
						layerWidth = l.layerWidth, layerHeight = l.layerHeight,
						tileWidth = l.tileWidth, tileHeight = l.tileHeight,
						minScale = l.minScale, maxScale = l.maxScale,
						textures = C_Map.GetMapArtLayerTextures(id, i),
					}
				end
			end
			local ok, r = pcall(function()
				local l, rr, t, b = C_Map.GetMapRectOnMap(id, 947)
				return l and { l, rr, t, b } or nil
			end)
			if ok and r then entry.rect947 = r end
			maps[id] = entry
			count = count + 1
		end
	end
	M4LevelGuideDB = M4LevelGuideDB or {}
	M4LevelGuideDB.maps = maps
	M4LevelGuideDB.mapsDumpedAt = date("%Y-%m-%d %H:%M:%S")
	print(("|cffe6b85cm4-levelguide|r: %d maps dumped (art file IDs). /reload writes them."):format(count))
end

f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function()
	local ok, err = pcall(DumpMaps)
	if not ok then print("|cffe6b85cm4-levelguide|r dump failed: " .. tostring(err)) end
end)
