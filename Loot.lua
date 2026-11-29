-- Loot rolls in a group (28.11.2026: "in the dungeon, switch to the loot and show how each player rolled"):
-- read from the loot chat lines (the client's own global strings, so any language): who chose need / greed /
-- disenchant / passed, the numbers rolled and who won. ns.LootRolls() -> the last items (newest first, at most
-- KEEP), each { item = link, at = GetTime(), done = bool, winner = name, players = { [name] = { kind, roll } } },
-- and the time of the last roll event. Guide.lua shows them in the dungeon view for SHOW seconds after a roll.
local ADDON, ns = ...

local KEEP = 3
local items = {}       -- newest first
local lastAt = 0

-- "%s won: %s" / "%1$s ... %2$s" -> a Lua pattern; every argument a capture ("(%d+)" for numbers)
local function toPattern(fmt)
	if type(fmt) ~= "string" or fmt == "" then return nil end
	local out, i = { "^" }, 1
	while i <= #fmt do
		local c = fmt:sub(i, i)
		if c == "%" then
			local spec = fmt:match("^%%%d*%$?([sd])", i)
			local whole = fmt:match("^(%%%d*%$?[sd])", i)
			if spec then
				out[#out + 1] = spec == "d" and "(%d+)" or "(.-)"
				i = i + #whole
			else
				out[#out + 1] = "%%"
				i = i + 1
			end
		elseif c:match("[%^%$%(%)%.%[%]%*%+%-%?]") then
			out[#out + 1] = "%" .. c
			i = i + 1
		else
			out[#out + 1] = c
			i = i + 1
		end
	end
	out[#out + 1] = "$"
	return table.concat(out)
end

-- global string name -> what it means; self: the player is the one
local RULES = {
	{ "LOOT_ROLL_ROLLED_NEED", "need", roll = true }, { "LOOT_ROLL_ROLLED_GREED", "greed", roll = true },
	{ "LOOT_ROLL_ROLLED_DE", "de", roll = true },
	{ "LOOT_ROLL_NEED_SELF", "need", self = true }, { "LOOT_ROLL_GREED_SELF", "greed", self = true },
	{ "LOOT_ROLL_DISENCHANT_SELF", "de", self = true }, { "LOOT_ROLL_PASSED_SELF_AUTO", "pass", self = true },
	{ "LOOT_ROLL_PASSED_SELF", "pass", self = true }, { "LOOT_ROLL_YOU_WON", "won", self = true },
	{ "LOOT_ROLL_NEED", "need" }, { "LOOT_ROLL_GREED", "greed" }, { "LOOT_ROLL_DISENCHANT", "de" },
	{ "LOOT_ROLL_PASSED_AUTO_FEMALE", "pass" }, { "LOOT_ROLL_PASSED_AUTO", "pass" }, { "LOOT_ROLL_PASSED", "pass" },
	{ "LOOT_ROLL_WON", "won" }, { "LOOT_ROLL_ALL_PASSED", "allpass" },
}
local compiled
local function compile()
	compiled = {}
	for _, r in ipairs(RULES) do
		local p = toPattern(rawget(_G, r[1]))
		if p then compiled[#compiled + 1] = { pat = p, kind = r[2], roll = r.roll, self = r.self } end
	end
end

local function entry(link)
	for _, e in ipairs(items) do
		if e.item == link and not e.done then return e end
	end
	local e = { item = link, at = GetTime(), players = {} }
	table.insert(items, 1, e)
	while #items > KEEP do table.remove(items) end
	return e
end

local function onLoot(msg)
	if not compiled then compile() end
	for _, r in ipairs(compiled) do
		local caps = { msg:match(r.pat) }
		if caps[1] then
			-- the lines start with a loot history link ("|HlootHistory:23905794|h[Loot]|h: ...", 29.11.2026: that id
			-- showed as the roll): numbers are only taken from 1 to 100, the last one
			local link, who, num
			for _, c in ipairs(caps) do
				if c:find("|Hitem:", 1, true) then link = c
				elseif tonumber(c) then
					local n = tonumber(c)
					if r.roll and n >= 1 and n <= 100 then num = n end
				elseif not c:find("|H", 1, true) then who = c end
			end
			if not link then return end
			-- the player: "Lok" in the own lines, "Lok Thrual" in the roll lines - one row, the longer name shown
			local me = UnitName("player")
			local full
			if r.self then who = me
			elseif who and me and (who == me or who:sub(1, #me + 1) == me .. " " or who:sub(1, #me + 1) == me .. "-") then
				full, who = who, me
			end
			local e = entry(link)
			e.at = GetTime()
			lastAt = GetTime()
			if r.kind == "won" then
				e.done, e.winner = true, who
				e.winnerShown = full or (e.players[who] and e.players[who].display) or who
			elseif r.kind == "allpass" then
				e.done = true
			elseif who then
				local p = e.players[who] or {}
				if full then p.display = full end
				p.kind = r.kind
				if num then p.roll = num end
				e.players[who] = p
			end
			if ns.Fire then ns.Fire("lootroll", e) end
			return
		end
	end
end

local f = CreateFrame("Frame")
f:RegisterEvent("CHAT_MSG_LOOT")
f:SetScript("OnEvent", function(_, _, msg)
	if type(msg) ~= "string" or (issecretvalue and issecretvalue(msg)) then return end
	pcall(onLoot, msg)
end)

ns.LootRolls = function() return items, lastAt end
