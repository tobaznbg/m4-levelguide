-- m4-levelguide: dev tool. Dumps every map's art layers and tile file IDs (C_Map) into
-- SavedVariables, so the analysis web app can extract the same art from the game files.
-- Read-only: no game actions. Only on "/m4lg maps" (walking 3000 maps with their textures on every
-- login slowed the login and rewrote a large SavedVariables file every logout). Written on /reload.

local ADDON, ns = ...

-- Lag recorder (read-only): every frame that takes longer than HITCH seconds is kept with time, length, zone and
-- how much of it was this addon's own code (ns.Time wraps the handlers of the other files). Per handler: calls,
-- total and longest time. All in M4LevelGuideDB.perf for this session only (reset at login), written on
-- /reload or logout, so it can be read from the SavedVariables file without any command.
local HITCH, LOADING, KEEP = 0.08, 5, 300
local perf, frameMs, frameWho = nil, 0, {}

local function perfDB()
	if not perf then
		M4LevelGuideDB = M4LevelGuideDB or {}
		perf = { since = date("%Y-%m-%d %H:%M:%S"), frames = 0, hitches = {}, fn = {} }
		M4LevelGuideDB.perf = perf
	end
	return perf
end

function ns.Time(name, fn, ...)
	local t0 = debugprofilestop()
	fn(...)
	local ms = debugprofilestop() - t0
	local p = perfDB()
	local f = p.fn[name]
	if not f then f = { n = 0, total = 0, max = 0 }; p.fn[name] = f end
	f.n, f.total = f.n + 1, f.total + ms
	if ms > f.max then f.max = ms end
	frameMs = frameMs + ms
	if ms >= 1 then frameWho[name] = (frameWho[name] or 0) + ms end
end

local hf = CreateFrame("Frame")
hf:SetScript("OnUpdate", function(_, elapsed)
	local p = perfDB()
	p.frames = p.frames + 1
	if elapsed > HITCH and elapsed < LOADING then
		local who = {}
		for name, ms in pairs(frameWho) do who[#who + 1] = ("%s %.0f"):format(name, ms) end
		local h = p.hitches
		h[#h + 1] = { at = date("%H:%M:%S"), t = math.floor(GetTime() * 10) / 10, ms = math.floor(elapsed * 1000),
			ours = math.floor(frameMs * 10) / 10, who = #who > 0 and table.concat(who, ", ") or nil,
			zone = GetZoneText(), combat = InCombatLockdown() or nil, moving = (GetUnitSpeed("player") or 0) > 0 or nil }
		if #h > KEEP then table.remove(h, 1) end
	end
	frameMs = 0
	if next(frameWho) then wipe(frameWho) end
end)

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

-- /m4lg maps (dispatcher in Names.lua)
M4LG_DumpMaps = function()
	local ok, err = pcall(DumpMaps)
	if not ok then print("|cffe6b85cm4-levelguide|r dump failed: " .. tostring(err)) end
end

-- in a cave (30.11.2026): indoors, but not in a rest area (a city, an inn) or an instance. A walk's route is the
-- one outside - drawn on a cave's minimap it runs through the rock: the guide says "Höhle verlassen" instead,
-- without line, arrow and distance, until the player is outside.
function ns.InCave()
	return IsIndoors() and not IsResting() and not IsInInstance()
end
