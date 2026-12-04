-- PlanView: the whole plan in the game, in the companion's ledger look (NativeWindow.lua, copied from m4-companion).
--   tab "Schritte":  left all steps, grouped by zone (a header where the zone changes), done ones grey, the current
--                    one green; right the step's card (kind, NPC, quest, objectives, planned time and level, how
--                    long until there) with "Zu diesem Schritt" (go there by hand, like > / <)
--   tab "Übersicht": the plan's figures (made when, target, steps, rest, quests)
--   tab "Rekorder":  the recorder's events for debugging (see below)
-- Opened with the minimap button (Minimap.lua) or /m4lg plan. Refreshed on each step change (ns.On "step"/"guide").
local ADDON, ns = ...

local PV = {}
ns.PlanView = PV
local win, split, figures, overview
local openKey -- the list's section held open (the current step's)

local ICON = {
	accept = "Interface\\GossipFrame\\AvailableQuestIcon", turnin = "Interface\\GossipFrame\\ActiveQuestIcon",
	travel = "Interface\\Icons\\INV_Misc_Map_01", fly = "Interface\\Icons\\Ability_Mount_Wyvern_01",
	hearth = "Interface\\Icons\\INV_Misc_Rune_01", objective = "Interface\\Icons\\INV_Misc_Bag_10",
	grind = "Interface\\Icons\\Ability_DualWield", learn = "Interface\\Icons\\INV_Misc_Book_09",
	abandon = "Interface\\Icons\\Ability_Rogue_FeignDeath",
}
local GREY, GREEN = { 0.55, 0.55, 0.57 }, { 0.20, 0.80, 0.35 }

local function api() return ns.GuideAPI end
local function state()
	local steps, idx = nil, nil
	if ns.GuideState then steps, idx = ns.GuideState() end
	return steps, idx or 1, ns.CurrentPlan and ns.CurrentPlan()
end

local zoneCache = {}
local function zoneOf(s)
	local m = (s.path and s.path[1]) or s.m
	if not m then return nil end
	if zoneCache[m] == nil then
		local info = C_Map and C_Map.GetMapInfo and C_Map.GetMapInfo(m)
		zoneCache[m] = info and info.name or false
	end
	return zoneCache[m] or nil
end

local function fmt(sec) return api() and api().fmtTime(sec or 0) or tostring(math.floor((sec or 0) / 60)) .. " min" end

-- the list: a header where the zone changes (steps without a place stay under the last one), with the section's
-- planned levels and time right in it ("Hyjal        St. 57–58 · 1 h 20 min")
local function entries()
	local steps, idx = state()
	local out = {}
	if not steps then return out end
	local zone, n, head, secs, active = nil, 0, nil, 0, nil
	local lvlOf = function(i) local l = api() and api().plannedLevel(i); return l and math.floor(tonumber(l) or 0) or nil end
	local fromLvl, last
	local function close()
		if not head then return end
		local from = fromLvl
		local lv = (from and last and from ~= last and (from .. "–" .. last)) or (from and tostring(from)) or nil
		local bits = {}
		if lv then bits[#bits + 1] = "St. " .. lv end
		if secs >= 60 then bits[#bits + 1] = fmt(secs) end
		head.meta = table.concat(bits, "  ·  ")
	end
	-- a walk ("Laufen: zu ...") is one row with the step it leads to (03.12.2026: "lässt sich das nicht zusammenfassen?
	-- laufen, erledigen bla"): the row says what is done there, its time includes the way; keyOf[step] = the row
	local keyOf, row = {}, 0
	local i = 1
	while i <= #steps do
		local from, t = i, i
		while steps[t].k == "travel" and steps[t + 1] and steps[t + 1].k ~= "fly" and steps[t + 1].k ~= "hearth" do t = t + 1 end
		local s = steps[t]
		local z = zoneOf(s) or zone or "Unterwegs"
		if z ~= zone then
			close()
			n = n + 1
			zone = z
			head, secs = { header = z, key = "h" .. n }, 0
			fromLvl = lvlOf(from)
			out[#out + 1] = head
		end
		local sec, walk = 0, 0
		for j = from, t do
			sec = sec + (tonumber(steps[j].s) or 0)
			if j < t then walk = walk + (tonumber(steps[j].s) or 0) end
			keyOf[j] = from
		end
		secs = secs + sec
		if idx >= from and idx <= t then active = head.key end
		last = lvlOf(t)
		row = row + 1
		out[#out + 1] = {
			key = from, i = t, from = from, walk = walk, s = s,
			name = ("%d. %s"):format(row, api() and api().stepLine(s) or (s.n or s.k))
				.. ((s.cls and ns.ClassIcon) and ("  " .. ns.ClassIcon(13)) or ""),   -- a class quest (04.12.2026)
			value = sec >= 60 and fmt(sec) or "",
			color = (t < idx and GREY) or ((idx >= from and idx <= t) and GREEN) or nil,
		}
		i = t + 1
	end
	close()
	return out, active, keyOf
end

-- the card of one step
local card
local function buildCard(layer)
	card = ns.NativeWindow.CardHead(layer)
	card.Head:SetText("Schritt:")
	card.fig = ns.NativeWindow.Figures(layer, card.Head, { "Art", "NPC", "Quest", "Zone", "Geplante Zeit",
		"Stufe laut Plan", "Bis hierher" })
	card.fig.SetWidth(300)
	card.objHead = layer:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	card.objHead:SetPoint("TOPLEFT", card.fig.labels[#card.fig.labels], "BOTTOMLEFT", 0, -18)
	card.objHead:SetText("Ziele & Details:")
	card.obj = layer:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	card.obj:SetPoint("TOPLEFT", card.objHead, "BOTTOMLEFT", 0, -6)
	card.obj:SetWidth(300)
	card.obj:SetJustifyH("LEFT")
	card.go = CreateFrame("Button", nil, layer, "UIPanelButtonTemplate")
	card.go:SetSize(150, 24)
	card.go:SetPoint("BOTTOMRIGHT", -20, 18)
	card.go:SetText("Zu diesem Schritt")
end

local KINDNAME = { grind = "Mobs töten", accept = "Annehmen", objective = "Ziele erledigen", turnin = "Abgeben",
	travel = "Laufen", fly = "Fliegen", hearth = "Ruhestein", learn = "Flugpunkt lernen", abandon = "Quest abbrechen" }

-- the plan's extra in a step name: "Geheime Nachrichten (ca. 30 Kills: 10× Text (34 %))" -> name, "ca. 30 Kills: …"
local function splitName(n)
	if type(n) ~= "string" then return n, nil end
	local a = n:find(" %(ca%. ") or n:find(" %(unterwegs")
	if not a then return n, nil end
	local rest = n:sub(a + 2)
	if rest:sub(-1) == ")" then rest = rest:sub(1, -2) end
	return n:sub(1, a - 1), rest
end

-- the quest's mobs from the plan (mobs2 = { npc, quest, kind, item, ... }; drops = { npc, quest, percent, corpses })
local MOBKIND = { [1] = "töten", [2] = "Beute", [3] = "benutzen" }
local MOB_MAX, TILE = 5, 64
local function mobList(q)
	local plan = ns.CurrentPlan and ns.CurrentPlan()
	local m2, d = plan and plan.mobs2, plan and plan.drops
	if not (q and type(m2) == "table") then return {} end
	local pct = {}
	if type(d) == "table" then
		for i = 1, #d - 3, 4 do if d[i + 1] == q then pct[d[i]] = d[i + 2] end end
	end
	local list, seen = {}, {}
	for i = 1, #m2 - 3, 4 do
		local npc, kind = m2[i], m2[i + 2]
		if m2[i + 1] == q and not seen[npc .. ":" .. kind] then
			seen[npc .. ":" .. kind] = true
			list[#list + 1] = { npc = npc, kind = kind, pct = kind == 2 and pct[npc] or nil }
		end
	end
	-- best drop chance first, then kill mobs, then the rest
	table.sort(list, function(a, b)
		if (a.pct or -1) ~= (b.pct or -1) then return (a.pct or -1) > (b.pct or -1) end
		if a.kind ~= b.kind then return a.kind < b.kind end
		return a.npc < b.npc
	end)
	return list
end

-- a mob tile: the creature's model (like the guide's portrait, Guide.lua showPortrait), its name and what to do
local function mobTile(layer, k)
	card.tiles = card.tiles or {}
	local t = card.tiles[k]
	if t then return t end
	t = CreateFrame("Frame", nil, layer)
	t:SetSize(TILE + 8, TILE + 34)
	local bg = t:CreateTexture(nil, "BACKGROUND")
	bg:SetPoint("TOPLEFT", 4, 0)
	bg:SetSize(TILE, TILE)
	bg:SetColorTexture(0, 0, 0, 0.45)
	t.model = CreateFrame("PlayerModel", nil, t)
	t.model:SetAllPoints(bg)
	t.name = t:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	t.name:SetPoint("TOP", bg, "BOTTOM", 0, -3)
	t.name:SetWidth(TILE + 8)
	t.name:SetHeight(22)
	t.name:SetJustifyV("TOP")
	t.name:SetMaxLines(2)
	t.sub = t:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	t.sub:SetPoint("TOP", t.name, "BOTTOM", 0, -1)
	t.sub:SetWidth(TILE + 8)
	if k == 1 then
		t:SetPoint("TOPLEFT", card.obj, "BOTTOMLEFT", -4, -8)
	else
		t:SetPoint("TOPLEFT", card.tiles[k - 1], "TOPRIGHT", 4, 0)
	end
	card.tiles[k] = t
	return t
end

-- fills the tiles; true when a name or model is still missing (the server has not answered yet)
local function showMobs(layer, list)
	local missing = false
	for k = 1, MOB_MAX do
		local e = list[k]
		local t = (e or (card.tiles and card.tiles[k])) and mobTile(layer, k)
		if t then
			t:SetShown(e and true or false)
			if e then
				local name = ns.NpcName and ns.NpcName(e.npc)
				if not name then missing = true end
				t.name:SetText(name or ("NPC " .. e.npc))
				local more = (k == MOB_MAX and #list > MOB_MAX) and (" +" .. (#list - MOB_MAX)) or ""
				t.sub:SetText((MOBKIND[e.kind] or "?") .. (e.pct and (" " .. e.pct .. " %") or "") .. more)
				local m = t.model
				local empty = not (m.GetModelFileID and m:GetModelFileID())
				if t.npc ~= e.npc or empty then
					t.npc = e.npc
					if m.ClearModel then m:ClearModel() end
					pcall(m.SetCreature, m, e.npc)
					if m.SetPortraitZoom then m:SetPortraitZoom(0.4) end
					if m.SetCamDistanceScale then m:SetCamDistanceScale(1.1) end
					if not (m.GetModelFileID and m:GetModelFileID()) then missing = true end
				end
			end
		end
	end
	return missing
end

local showStep
showStep = function(data, layer)
	if not card then buildCard(layer) end
	local show = data and data.s
	for _, r in ipairs({ card.Icon, card.Ring, card.Name, card.Sub, card.Head, card.objHead, card.obj, card.go }) do r:SetShown(show and true or false) end
	for i = 1, #card.fig.values do card.fig.labels[i]:SetShown(show and true or false); card.fig.values[i]:SetShown(show and true or false) end
	if card.fig.line then card.fig.line:SetShown(show and true or false) end
	if not show then
		if card.tiles then for _, t in ipairs(card.tiles) do t:Hide() end end
		split.empty:SetText(data and data.header and data.header or "Kein Plan geladen")
		split.empty:Show()
		return
	end
	split.empty:Hide()
	local s, i = data.s, data.i
	local steps, idx = state()
	card.Icon:SetTexture(ICON[s.k] or "Interface\\Icons\\INV_Misc_QuestionMark")
	local short, extra = splitName(s.n)
	card.Name:SetText(api() and api().stepLine({ k = s.k, n = short, to = s.to }) or (short or ""))
	card.Sub:SetText(("Schritt %d / %d%s"):format(i, steps and #steps or 0,
		(i < idx and " · erledigt") or (i == idx and " · aktuell") or ""))
	local until_ = 0
	if steps and i > idx then for j = idx, i - 1 do until_ = until_ + (tonumber(steps[j].s) or 0) end end
	local pl = api() and api().plannedLevel(i)
	local v = card.fig.values
	v[1]:SetText(KINDNAME[s.k] or s.k or "")
	v[2]:SetText(s.npc or "–")
	v[3]:SetText(s.q and (((C_QuestLog and C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(s.q)) or s.qn or "") .. " (" .. s.q .. ")") or "–")
	v[4]:SetText(zoneOf(s) or "–")
	v[5]:SetText(fmt(tonumber(s.s) or 0) .. (((data.walk or 0) >= 30) and (" (+ " .. fmt(data.walk) .. " Weg)") or ""))
	v[6]:SetText(pl and tostring(pl) or "–")
	v[7]:SetText((i > idx and ("ca. " .. fmt(until_))) or (i == idx and "jetzt") or "erledigt")
	local lines = api() and api().objectiveLines(s) or {}
	if extra then
		if #lines > 0 then lines[#lines + 1] = " " end
		lines[#lines + 1] = "|cffffd100Plan:|r " .. extra
	end
	if s.cls and ns.ClassTag then lines[#lines + 1] = ns.ClassTag() .. " |cff8a8a8a– Pflicht im Plan (Fähigkeit / Totem / Gift), nicht überspringen|r" end
	if s.kills and not (extra and extra:find("Kills")) then lines[#lines + 1] = ("|cffffd100Kills laut Plan:|r ca. %d"):format(s.kills) end
	if s.xp then lines[#lines + 1] = ("|cffffd100XP:|r %d"):format(s.xp) end
	local mobs = (s.k == "objective" or s.k == "grind") and mobList(s.q) or {}
	if #mobs > 0 then
		lines[#lines + 1] = " "
		lines[#lines + 1] = "|cffffd100Mobs:|r"
	end
	-- names and models the client does not know yet: shown again a few times while the step stays selected
	if showMobs(layer, mobs) then
		data.tries = (data.tries or 0) + 1
		if data.tries <= 5 then
			C_Timer.After(1, function() if split.selected == data then ns.Safe(showStep, data, layer) end end)
		end
	end
	card.objHead:SetShown(#lines > 0)
	card.obj:SetText(table.concat(lines, "\n"))
	local from = data.from or i
	card.go:SetEnabled(not (idx >= from and idx <= i))
	card.go:SetScript("OnClick", function() if api() then api().jump(from) end end)
end

local function fillOverview()
	if not overview then return end
	local steps, idx, plan = state()
	local v = overview.values
	if overview.del then overview.del:SetEnabled(plan ~= nil) end
	if not (steps and plan) then for _, x in ipairs(v) do x:SetText("–") end return end
	local rest, total, quests = 0, 0, 0
	for j, s in ipairs(steps) do
		total = total + (tonumber(s.s) or 0)
		if j >= idx then rest = rest + (tonumber(s.s) or 0) end
		if s.k == "accept" then quests = quests + 1 end
	end
	v[1]:SetText(tostring(plan.createdAt or plan.id or "–"))
	v[2]:SetText(plan.targetLevel and ("Stufe " .. plan.targetLevel) or (plan.dungeon and ("Eingang " .. plan.dungeon)) or (plan.name or "–"))
	v[3]:SetText(("%d / %d"):format(math.min(idx, #steps), #steps))
	v[4]:SetText(tostring(quests))
	v[5]:SetText(fmt(total))
	v[6]:SetText(fmt(rest))
end

-- tab "Rekorder" (30.11.2026: "something in the main menu to debug the recorder data better"): the recorder's
-- buffer (M4LevelGuideDB.rec, Recorder.lua) newest first, grouped by hour; the filter button picks one event kind
-- (with counts), the search box finds text in the rows (quest name, "q=4291"). The card: all fields of the event,
-- or (first row "Übersicht") the buffer's figures. Below a box to copy from: the event, or the last 50 of the filter.
-- Refreshed every 2 s while the tab is open and new events came in.
local rsplit, rcard
local rfilter = "all"
local REC_SHOW, REC_COPY = 500, 50
local recFilterOpts = { { key = "all", label = "Alle Ereignisse" } }

local function recDB() return M4LevelGuideDB and M4LevelGuideDB.rec end
local function fieldsOf(ev)
	local keys = {}
	for k in pairs(ev) do if k ~= "e" and k ~= "s" and k ~= "t" then keys[#keys + 1] = k end end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	return keys
end
local function questName(q)
	q = tonumber(q)
	if not q then return nil end
	local t = C_QuestLog and C_QuestLog.GetTitleForQuestID and C_QuestLog.GetTitleForQuestID(q)
	if (not t or t == "") and M4LevelGuideDB and M4LevelGuideDB.questNames then t = M4LevelGuideDB.questNames[q] end
	if t and t ~= "" then return t end
end
local function serialize(v)
	if type(v) == "string" then return ("%q"):format(v) end
	if type(v) ~= "table" then return tostring(v) end
	local keys = {}
	for k in pairs(v) do keys[#keys + 1] = k end
	table.sort(keys, function(a, b)
		if type(a) == "number" and type(b) == "number" then return a < b end
		return tostring(a) < tostring(b)
	end)
	local arr, out = #keys == #v, {}
	for _, k in ipairs(keys) do
		local s = serialize(v[k])
		if arr then out[#out + 1] = s
		elseif type(k) == "string" and k:match("^[%a_][%w_]*$") then out[#out + 1] = k .. " = " .. s
		else out[#out + 1] = "[" .. serialize(k) .. "] = " .. s end
	end
	return "{ " .. table.concat(out, ", ") .. " }"
end
local function summary(ev)
	local parts = {}
	local qn = questName(ev.q)
	if qn then parts[1] = qn end
	for _, k in ipairs(fieldsOf(ev)) do
		if #parts >= 5 then break end
		local v = ev[k]
		if type(v) ~= "table" then parts[#parts + 1] = tostring(k) .. "=" .. tostring(v) end
	end
	return table.concat(parts, " ")
end

local function recEntries()
	local out = { { key = "stats", name = "Übersicht", color = GREEN } }
	local rec = recDB()
	if not rec or type(rec.events) ~= "table" then return out end
	local evs, counts, n, hour = rec.events, {}, 0, nil
	for _, ev in ipairs(evs) do
		local e = tostring(ev.e)
		counts[e] = (counts[e] or 0) + 1
	end
	for i = #evs, 1, -1 do
		local ev = evs[i]
		if rfilter == "all" or tostring(ev.e) == rfilter then
			n = n + 1
			if n > REC_SHOW then break end
			local h = ev.t and date("%d.%m. %H Uhr", ev.t) or "?"
			if h ~= hour then
				hour = h
				out[#out + 1] = { header = h, key = "rh" .. h }
			end
			out[#out + 1] = { key = ev.s or ("i" .. i), ev = ev, value = tostring(ev.s or ""),
				name = (ev.t and date("%H:%M:%S", ev.t) or "--:--:--") .. "  " .. tostring(ev.e) .. "  " .. summary(ev) }
		end
	end
	-- the filter's choices: every kind in the buffer with its count (the menu reads this table when opened)
	for i = #recFilterOpts, 2, -1 do recFilterOpts[i] = nil end
	local kinds = {}
	for e in pairs(counts) do kinds[#kinds + 1] = e end
	table.sort(kinds)
	for _, e in ipairs(kinds) do recFilterOpts[#recFilterOpts + 1] = { key = e, label = ("%s (%d)"):format(e, counts[e]) } end
	return out
end

local function statsText()
	local rec = recDB()
	if not rec or type(rec.events) ~= "table" then return "Noch keine Rekorder-Daten." end
	local evs = rec.events
	local data = M4LevelGuideData
	local ack = data and tonumber(data.ack)
	if data and type(data.acks) == "table" and M4LG_CharKey then ack = tonumber(data.acks[M4LG_CharKey()]) or ack end
	local counts, open_, recent = {}, 0, 0
	local now = GetServerTime()
	for _, ev in ipairs(evs) do
		local e = tostring(ev.e)
		counts[e] = (counts[e] or 0) + 1
		if not ack or (ev.s or 0) > ack then open_ = open_ + 1 end
		if ev.t and now - ev.t <= 600 then recent = recent + 1 end
	end
	local other = 0
	for _ in pairs(M4LevelGuideDB.recOther or {}) do other = other + 1 end
	local G_, W = "|cffffd100", "|r  "
	local lines = {
		G_ .. "Charakter" .. W .. tostring(rec.char),
		G_ .. "Aufzeichnung" .. W .. (ns.RecLevel and ns.RecLevel() or "?"),
		G_ .. "Ereignisse im Puffer" .. W .. ("%d (max. 20000)"):format(#evs),
		G_ .. "Laufnummer" .. W .. tostring(rec.seq),
		G_ .. "Beim Server bis" .. W .. (ack and tostring(ack) or "–"),
		G_ .. "Noch hochzuladen" .. W .. tostring(open_),
		G_ .. "Letzte 10 min" .. W .. tostring(recent),
		G_ .. "Ältestes" .. W .. (evs[1] and evs[1].t and date("%d.%m. %H:%M", evs[1].t) or "–"),
		G_ .. "Neuestes" .. W .. (evs[#evs] and evs[#evs].t and date("%d.%m. %H:%M:%S", evs[#evs].t) or "–"),
		G_ .. "Andere Charaktere geparkt" .. W .. tostring(other),
		"", G_ .. "Nach Art:|r",
	}
	local kinds = {}
	for e, c in pairs(counts) do kinds[#kinds + 1] = { e, c } end
	table.sort(kinds, function(a, b) return a[2] > b[2] end)
	local row = {}
	for i, k in ipairs(kinds) do
		row[#row + 1] = ("%s %d"):format(k[1], k[2])
		if #row == 4 or i == #kinds then lines[#lines + 1] = table.concat(row, "   "); row = {} end
	end
	return table.concat(lines, "\n")
end

local function setBox(t)
	local b = rcard.box
	b.m4Text = t or ""
	b:SetText(b.m4Text)
	b:SetCursorPosition(0)
end

local function buildRecCard(card)
	local c = {}
	rcard = c
	c.title = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	c.title:SetPoint("TOPLEFT", 20, -18)
	c.title:SetPoint("RIGHT", card, "RIGHT", -20, 0)
	c.title:SetJustifyH("LEFT")
	c.sub = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	c.sub:SetPoint("TOPLEFT", c.title, "BOTTOMLEFT", 0, -4)
	c.body = card:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	c.body:SetPoint("TOPLEFT", c.sub, "BOTTOMLEFT", 0, -12)
	c.body:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -20, 200)
	c.body:SetJustifyH("LEFT")
	c.body:SetJustifyV("TOP")
	-- the copy box (read only: typing puts the text back; clicking marks all, Ctrl+C copies)
	local sf = CreateFrame("ScrollFrame", nil, card, "UIPanelScrollFrameTemplate")
	sf:SetPoint("BOTTOMLEFT", 22, 52)
	sf:SetPoint("BOTTOMRIGHT", -42, 52)
	sf:SetHeight(130)
	local bg = sf:CreateTexture(nil, "BACKGROUND")
	bg:SetPoint("TOPLEFT", -4, 4)
	bg:SetPoint("BOTTOMRIGHT", 26, -4)
	bg:SetColorTexture(0, 0, 0, 0.55)
	local eb = CreateFrame("EditBox", nil, sf)
	eb:SetMultiLine(true)
	eb:SetAutoFocus(false)
	eb:SetMaxLetters(0)
	eb:SetFontObject(GameFontHighlightSmall)
	eb:SetWidth(320)
	sf:SetScript("OnSizeChanged", function(_, w) eb:SetWidth(math.max(50, w or 320)) end)
	eb:SetScript("OnEscapePressed", eb.ClearFocus)
	eb:SetScript("OnEditFocusGained", function(e) e:HighlightText() end)
	eb:SetScript("OnTextChanged", function(e, user)
		if user then e:SetText(e.m4Text or ""); e:HighlightText() end
	end)
	sf:SetScrollChild(eb)
	c.box = eb
	c.mark = CreateFrame("Button", nil, card, "UIPanelButtonTemplate")
	c.mark:SetSize(110, 24)
	c.mark:SetPoint("BOTTOMLEFT", 20, 16)
	c.mark:SetText("Markieren")
	c.mark:SetScript("OnClick", function() eb:SetFocus(); eb:HighlightText() end)
	c.last = CreateFrame("Button", nil, card, "UIPanelButtonTemplate")
	c.last:SetSize(130, 24)
	c.last:SetPoint("LEFT", c.mark, "RIGHT", 6, 0)
	c.last:SetText(("Letzte %d"):format(REC_COPY))
	c.last:SetScript("OnClick", function()
		local rec = recDB()
		local evs, picked = rec and rec.events or {}, {}
		for i = #evs, 1, -1 do
			local ev = evs[i]
			if rfilter == "all" or tostring(ev.e) == rfilter then
				table.insert(picked, 1, serialize(ev))
				if #picked >= REC_COPY then break end
			end
		end
		setBox(table.concat(picked, ",\n"))
		eb:SetFocus()
		eb:HighlightText()
	end)
	c.hint = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	c.hint:SetPoint("LEFT", c.last, "RIGHT", 10, 0)
	c.hint:SetText("Strg+C kopiert")
end

local function showRec(data, card)
	if not rcard then buildRecCard(card) end
	if rsplit and rsplit.empty then rsplit.empty:Hide() end
	local c = rcard
	local ev = data and data.ev
	-- the same event again (the 2 s refresh): leave the box alone while it is being copied from
	if c.shown == (ev or "stats") and c.box:HasFocus() then return end
	c.shown = ev or "stats"
	if ev then
		c.title:SetText(tostring(ev.e) .. "  |cff8a8a8a#" .. tostring(ev.s or "?") .. "|r")
		c.sub:SetText(ev.t and date("%d.%m.%Y  %H:%M:%S", ev.t) or "")
		local lines = {}
		for _, k in ipairs(fieldsOf(ev)) do
			local v = ev[k]
			local s = type(v) == "table" and serialize(v) or tostring(v)
			if #s > 160 then s = s:sub(1, 157) .. "..." end
			local qn = k == "q" and questName(v)
			lines[#lines + 1] = "|cffffd100" .. tostring(k) .. "|r  " .. s .. (qn and ("  |cff8a8a8a" .. qn .. "|r") or "")
		end
		c.body:SetText(table.concat(lines, "\n"))
		setBox(serialize(ev))
	else
		c.title:SetText("Rekorder")
		c.sub:SetText(rfilter == "all" and "alle Ereignisse" or ("Filter: " .. rfilter))
		c.body:SetText(statsText())
		setBox("")
	end
end

local function refreshRec()
	if rsplit then rsplit.SetEntries(recEntries()) end
end

local recSeq
C_Timer.NewTicker(2, function()
	if not (rsplit and rsplit.list and rsplit.list:IsVisible()) then return end
	local rec = recDB()
	local seq = rec and rec.seq
	if seq ~= recSeq then recSeq = seq; refreshRec() end
end)

-- the kill counter (03.12.2026: "einen Reiter, welche NPCs man wie oft getötet hat"): per character in
-- M4LevelGuideDB.kills[charKey] = { total, mobs = { [id or name] = { id, n = name, c = count, t = last, z = zone } } };
-- counted by Recorder.lua (ns.CountKill) for every kill it sees; the tab lists them by zone, the most killed first
local K = {}
do
	local function store()
		M4LevelGuideDB = M4LevelGuideDB or {}
		M4LevelGuideDB.kills = M4LevelGuideDB.kills or {}
		local key = (M4LG_CharKey and M4LG_CharKey()) or ((UnitName("player") or "?") .. "-" .. (GetRealmName() or "?"))
		local k = M4LevelGuideDB.kills[key]
		if not k then k = { total = 0, mobs = {} }; M4LevelGuideDB.kills[key] = k end
		return k
	end
	function ns.CountKill(id, name)
		if not id and not name then return end
		local k = store()
		local mk = id and ("i" .. id) or ("n" .. name)
		local m = k.mobs[mk]
		if not m then m = { id = id, c = 0 }; k.mobs[mk] = m end
		if name then m.n = name end
		m.c = m.c + 1
		m.t = GetServerTime()
		local z = GetRealZoneText and GetRealZoneText()
		if z and z ~= "" then m.z = z end
		k.total = (k.total or 0) + 1
		if K.split and K.split.list and K.split.list:IsVisible() then K.refresh() end
	end

	function K.entries()
		local k = store()
		local out = { { key = "stats", name = "Übersicht", color = GREEN, value = tostring(k.total or 0) } }
		local zones, zsum = {}, {}
		for mk, m in pairs(k.mobs) do
			local z = m.z or "Unbekanntes Gebiet"
			zones[z] = zones[z] or {}
			table.insert(zones[z], { key = mk, m = m, name = m.n or ("NPC " .. tostring(m.id)), value = tostring(m.c) })
			zsum[z] = (zsum[z] or 0) + m.c
		end
		local order = {}
		for z in pairs(zones) do order[#order + 1] = z end
		table.sort(order, function(a, b) return zsum[a] > zsum[b] end)
		for _, z in ipairs(order) do
			out[#out + 1] = { header = z, key = "z" .. z, meta = tostring(zsum[z]) }
			table.sort(zones[z], function(a, b) if a.m.c ~= b.m.c then return a.m.c > b.m.c end return a.name < b.name end)
			for _, e in ipairs(zones[z]) do out[#out + 1] = e end
		end
		return out
	end

	function K.show(data, card)
		local c = K.card
		if not c then
			c = {}
			K.card = c
			c.title = card:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
			c.title:SetPoint("TOPLEFT", 20, -18)
			c.title:SetPoint("RIGHT", card, "RIGHT", -20, 0)
			c.title:SetJustifyH("LEFT")
			c.sub = card:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
			c.sub:SetPoint("TOPLEFT", c.title, "BOTTOMLEFT", 0, -4)
			c.body = card:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
			c.body:SetPoint("TOPLEFT", c.sub, "BOTTOMLEFT", 0, -14)
			c.body:SetPoint("RIGHT", card, "RIGHT", -20, 0)
			c.body:SetJustifyH("LEFT")
			c.body:SetJustifyV("TOP")
			c.body:SetSpacing(4)
		end
		if K.split and K.split.empty then K.split.empty:Hide() end
		local k = store()
		local m = data and data.m
		local G_ = "|cffffd100"
		if m then
			c.title:SetText(m.n or ("NPC " .. tostring(m.id)))
			c.sub:SetText(m.id and ("NPC-ID " .. m.id) or "")
			local share = (k.total or 0) > 0 and (m.c * 100 / k.total) or 0
			c.body:SetText(table.concat({
				G_ .. "Getötet:|r " .. m.c .. "×",
				G_ .. "Anteil an allen Kills:|r " .. ("%.1f %%"):format(share),
				G_ .. "Gebiet:|r " .. (m.z or "?"),
				G_ .. "Zuletzt:|r " .. (m.t and date("%d.%m.%Y %H:%M", m.t) or "?"),
			}, "\n"))
		else
			c.title:SetText("Kills")
			c.sub:SetText(UnitName("player") or "")
			local n, top = 0, nil
			for _, x in pairs(k.mobs) do n = n + 1; if not top or x.c > top.c then top = x end end
			c.body:SetText(table.concat({
				G_ .. "Kills gesamt:|r " .. (k.total or 0),
				G_ .. "Verschiedene NPCs:|r " .. n,
				G_ .. "Meistgetötet:|r " .. (top and ((top.n or ("NPC " .. tostring(top.id))) .. " (" .. top.c .. "×)") or "–"),
				"",
				"|cff8a8a8aGezählt ab Version 0.28.0, pro Charakter.|r",
			}, "\n"))
		end
	end

	function K.refresh()
		if K.split then K.split.SetEntries(K.entries()) end
	end
end

local function build()
	win = ns.NativeWindow.New({ name = "M4LGPlanFrame", title = "m4 Levelplan", icon = "Interface\\Icons\\INV_Misc_Map_01",
		width = 760, height = 560 })
	win:AddTab({ key = "steps", title = "Schritte", icon = "Interface\\Icons\\INV_Misc_Map_01", build = function(page)
		split = ns.NativeWindow.Split(page, { listWidth = 340, onSelect = showStep, folded = true,
			cardAtlas = "Profession-background-card-leatherworking" })
	end, onShow = function() PV.Refresh(true) end })
	win:AddTab({ key = "overview", title = "Übersicht", icon = "Interface\\Icons\\INV_Misc_Note_01", build = function(page)
		local p = ns.NativeWindow.Panel(page, "Plan")
		p:SetPoint("TOPLEFT", 0, -4)
		p:SetPoint("BOTTOMRIGHT", 0, 0)
		overview = ns.NativeWindow.Figures(p, p.Title, { "Plan vom", "Ziel", "Schritt", "Quests", "Gesamt", "Rest" })
		overview.SetWidth(320)
		-- delete the plan (04.12.2026: "man hat keine Möglichkeit, den Plan zu löschen"), after a question
		StaticPopupDialogs["M4LG_REMOVE_PLAN"] = {
			text = "Diesen Plan löschen?\n\nDer Guide zeigt dann keinen Plan mehr, bis du auf der Website einen neuen erstellst.",
			button1 = "Löschen", button2 = "Abbrechen",
			OnAccept = function()
				if api() and api().removePlan then api().removePlan() end
				fillOverview()
				PV.Refresh(true)
			end,
			timeout = 0, whileDead = true, hideOnEscape = true, preferredIndex = 3,
		}
		local del = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
		del:SetSize(140, 24)
		del:SetPoint("BOTTOMLEFT", 20, 16)
		del:SetText("Plan löschen")
		del:SetScript("OnClick", function()
			local _, _, plan = state()
			if plan then StaticPopup_Show("M4LG_REMOVE_PLAN") end
		end)
		overview.del = del
	end, onShow = fillOverview })
	win:AddTab({ key = "rec", title = "Rekorder", icon = "Interface\\Icons\\INV_Misc_PocketWatch_01", build = function(page)
		rsplit = ns.NativeWindow.Split(page, { listWidth = 360, onSelect = showRec,
			cardAtlas = "Profession-background-card-leatherworking",
			filter = { options = recFilterOpts, get = function() return rfilter end,
				set = function(k) rfilter = k; refreshRec() end } })
	end, onShow = refreshRec })
	win:AddTab({ key = "kills", title = "Kills", icon = "Interface\\Icons\\Ability_DualWield", build = function(page)
		K.split = ns.NativeWindow.Split(page, { listWidth = 340, onSelect = K.show,
			cardAtlas = "Profession-background-card-leatherworking" })
	end, onShow = K.refresh })
end

-- jump: select the current step in the list (opening, or the step changed)
function PV.Refresh(toCurrent)
	if not (win and win.frame:IsShown()) then return end
	if split then
		local list, active, keyOf = entries()
		-- all sections start folded, the current step's section open (again on opening and each step change);
		-- when it moves on, the old one folds back
		if active ~= openKey and openKey then split.collapsed[openKey] = nil end
		if active and (toCurrent or active ~= openKey) then split.collapsed[active] = false end
		openKey = active
		split.SetEntries(list)
		if toCurrent then
			local _, idx = state()
			idx = (keyOf and keyOf[idx]) or idx
			split.Select(idx)
			-- and scrolled to it (in the middle)
			local box = rawget(split.list, "ScrollBox")
			if type(box) == "table" and box.ScrollToElementDataByPredicate then
				pcall(box.ScrollToElementDataByPredicate, box, function(d) return d.key == idx end,
					ScrollBoxConstants and ScrollBoxConstants.AlignCenter)
			end
		end
	end
	fillOverview()
end

function PV.Toggle()
	if not win then build() end
	win:Toggle()
	if win.frame:IsShown() then PV.Refresh(true) end
end
M4LG_PlanToggle = PV.Toggle   -- /m4lg plan (Names.lua)

if ns.On then
	ns.On("step", function() PV.Refresh(true) end)
	ns.On("guide", function() PV.Refresh(true) end)
end
