-- PlanView: the whole plan in the game, in the companion's ledger look (NativeWindow.lua, copied from m4-companion).
--   tab "Schritte":  left all steps, grouped by zone (a header where the zone changes), done ones grey, the current
--                    one green; right the step's card (kind, NPC, quest, objectives, planned time and level, how
--                    long until there) with "Zu diesem Schritt" (go there by hand, like > / <)
--   tab "Übersicht": the plan's figures (made when, target, steps, rest, quests)
-- Opened with the minimap button (Minimap.lua) or /m4lg plan. Refreshed on each step change (ns.On "step"/"guide").
local ADDON, ns = ...

local PV = {}
ns.PlanView = PV
local win, split, figures, overview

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

-- the list: a header where the zone changes (steps without a place stay under the last one)
local function entries()
	local steps, idx = state()
	local out = {}
	if not steps then return out end
	local zone, n = nil, 0
	for i, s in ipairs(steps) do
		local z = zoneOf(s) or zone or "Unterwegs"
		if z ~= zone then
			n = n + 1
			zone = z
			out[#out + 1] = { header = z, key = "h" .. n }
		end
		out[#out + 1] = {
			key = i, i = i, s = s,
			name = ("%d. %s"):format(i, api() and api().stepLine(s) or (s.n or s.k)),
			value = (tonumber(s.s) or 0) >= 60 and fmt(tonumber(s.s)) or "",
			color = (i < idx and GREY) or (i == idx and GREEN) or nil,
		}
	end
	return out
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
	card.objHead:SetText("Ziele:")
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

local function showStep(data, layer)
	if not card then buildCard(layer) end
	local show = data and data.s
	for _, r in ipairs({ card.Icon, card.Ring, card.Name, card.Sub, card.Head, card.objHead, card.obj, card.go }) do r:SetShown(show and true or false) end
	for i = 1, #card.fig.values do card.fig.labels[i]:SetShown(show and true or false); card.fig.values[i]:SetShown(show and true or false) end
	if card.fig.line then card.fig.line:SetShown(show and true or false) end
	if not show then
		split.empty:SetText(data and data.header and data.header or "Kein Plan geladen")
		split.empty:Show()
		return
	end
	split.empty:Hide()
	local s, i = data.s, data.i
	local steps, idx = state()
	card.Icon:SetTexture(ICON[s.k] or "Interface\\Icons\\INV_Misc_QuestionMark")
	card.Name:SetText(api() and api().stepLine(s) or (s.n or ""))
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
	v[5]:SetText(fmt(tonumber(s.s) or 0))
	v[6]:SetText(pl and tostring(pl) or "–")
	v[7]:SetText((i > idx and ("ca. " .. fmt(until_))) or (i == idx and "jetzt") or "erledigt")
	local lines = api() and api().objectiveLines(s) or {}
	card.objHead:SetShown(#lines > 0)
	card.obj:SetText(table.concat(lines, "\n"))
	card.go:SetEnabled(i ~= idx)
	card.go:SetScript("OnClick", function() if api() then api().jump(i) end end)
end

local function fillOverview()
	if not overview then return end
	local steps, idx, plan = state()
	local v = overview.values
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

local function build()
	win = ns.NativeWindow.New({ name = "M4LGPlanFrame", title = "m4 Levelplan", icon = "Interface\\Icons\\INV_Misc_Map_01",
		width = 760, height = 560 })
	win:AddTab({ key = "steps", title = "Schritte", icon = "Interface\\Icons\\INV_Misc_Map_01", build = function(page)
		split = ns.NativeWindow.Split(page, { listWidth = 340, onSelect = showStep,
			cardAtlas = "Profession-background-card-leatherworking" })
	end, onShow = function() PV.Refresh(true) end })
	win:AddTab({ key = "overview", title = "Übersicht", icon = "Interface\\Icons\\INV_Misc_Note_01", build = function(page)
		local p = ns.NativeWindow.Panel(page, "Plan")
		p:SetPoint("TOPLEFT", 0, -4)
		p:SetPoint("BOTTOMRIGHT", 0, 0)
		overview = ns.NativeWindow.Figures(p, p.Title, { "Plan vom", "Ziel", "Schritt", "Quests", "Gesamt", "Rest" })
		overview.SetWidth(320)
	end, onShow = fillOverview })
end

-- jump: select the current step in the list (opening, or the step changed)
function PV.Refresh(toCurrent)
	if not (win and win.frame:IsShown()) then return end
	if split then
		split.SetEntries(entries())
		if toCurrent then
			local _, idx = state()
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
