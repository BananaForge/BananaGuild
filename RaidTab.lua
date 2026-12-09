--[[
  BananaGuild - tab "Raids"
  Everything the raid history of BananaLoot knows, for evaluation: who was in which raid, when, where (name of the raid),
  for how long, what dropped and who got it, raid rolls, SR+ raised. Two views:
    * Raids: every recorded raid (newest first) -> participants and loot on the right
    * Players: every player with the number of raids -> his raids and his loot on the right
  The data lives in db.raider.raids (see Raider.lua). Lua 5.0: no '#', no '%', no string.match.
]]

local BG = BananaGuild
local Tab = {}
BG.RaidTab = Tab

local GOLD, WHITE, GRAY, GREEN, RED = "|cffffd100", "|cffffffff", "|cff999999", "|cff40ff40", "|cffff5555"

Tab.view = "raids"        -- raids | players
Tab.guildOnly = true      -- players view: only members of the guild
Tab.sort = "raids"        -- players view: raids | name | last | rank
Tab.selRaid = nil         -- start time of the chosen raid
Tab.selPlayer = nil       -- name of the chosen player

local SORTS = { "raids", "name", "last", "rank" }
local counter = 0
local function Name(prefix)
	counter = counter + 1
	return "BananaGuildRT" .. prefix .. counter
end

--------------------------------------------------------------------- small helpers

local function Cut(s, n)
	s = tostring(s or "")
	if string.len(s) <= n then return s end
	local cut = n
	while cut > 1 do
		local b = string.byte(s, cut + 1)
		if b and b >= 128 and b < 192 then cut = cut - 1 else break end
	end
	return string.sub(s, 1, cut) .. "."
end

local function DayDate(t)
	local d = date("*t", t)
	local idx = math.mod(d.wday + 5, 7)   -- wday 1 = Sunday -> 6, 2 = Monday -> 0
	local day = BG.Activity and BG.Activity.DayName and BG.Activity.DayName(idx) or ""
	return day .. " " .. date("%d.%m.", t)
end

local function Clock(t) return date("%H:%M", t) end

local function Dur(mins)
	mins = math.floor(mins or 0)
	return string.format("%d:%02d", math.floor(mins / 60), math.mod(mins, 60))
end

-- class colour of a guild member, white for a member without class, grey for somebody who is not in the guild
local function ColorOf(name)
	local info = BG.roster[name]
	if not info then return GRAY end
	if info.ckey and BG.Notes and BG.Notes.ClassColor then
		local r, g, b = BG.Notes.ClassColor(info.ckey)
		if r then return string.format("|cff%02x%02x%02x", math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5)) end
	end
	return WHITE
end

local function PoolAbbr(pool)
	local p = string.lower(pool or "")
	if string.find(p, "haupt", 1, true) or string.find(p, "main", 1, true) then return "MS" end
	if string.find(p, "off", 1, true) then return "OS" end
	if string.find(p, "transmog", 1, true) or string.find(p, "tmog", 1, true) then return "TM" end
	if string.find(p, "raid roll", 1, true) then return "RR" end
	if string.find(p, "manu", 1, true) then return "man" end
	if string.find(p, "bank", 1, true) then return "Bank" end
	return Cut(pool or "", 5)
end

local function Line(a, b, c, extra)
	local t = { a = a or "", b = b or "", c = c or "" }
	if extra then for k, v in pairs(extra) do t[k] = v end end
	return t
end

local function Header(a, b, c)
	return Line(GOLD .. (a or "") .. "|r", GRAY .. (b or "") .. "|r", GRAY .. (c or "") .. "|r", { head = true })
end

--------------------------------------------------------------------- detail lines

function Tab.RaidLines(rec, stats)
	local lines = {}
	local mins = rec.d or 0
	table.insert(lines, Line(GOLD .. DayDate(rec.t) .. "  " .. Clock(rec.t) .. " - " .. Clock(rec.t + mins * 60) .. "|r"))
	local place = (rec.place and rec.place ~= "") and WHITE .. rec.place .. "|r" or (GRAY .. BG.T("rt_unknown") .. "|r")
	table.insert(lines, Line(BG.T("rt_place", place)))
	local counted = BG.Raider.Counts1(rec)
	table.insert(lines, Line(BG.T("rt_dur", Dur(mins)) .. (counted and "" or ("  " .. RED .. BG.T("rt_short", BG.db.raider.minMinutes) .. "|r"))))
	local names = {}
	local nGuild = 0
	for nm in pairs(rec.n) do
		table.insert(names, nm)
		if BG.roster[nm] then nGuild = nGuild + 1 end
	end
	table.sort(names)
	table.insert(lines, Line(BG.T("rt_att", table.getn(names), nGuild)))
	if (rec.raised or 0) > 0 then table.insert(lines, Line(BG.T("rt_raised", rec.raised))) end
	table.insert(lines, Line(""))
	table.insert(lines, Header(BG.T("rt_h_att"), BG.T("rt_col_rank"), BG.T("rt_col_raids")))
	for i = 1, table.getn(names) do
		local nm = names[i]
		local info = BG.roster[nm]
		local st = stats[nm]
		table.insert(lines, Line(ColorOf(nm) .. nm .. "|r", info and Cut(info.rank, 11) or (GRAY .. BG.T("rt_guest") .. "|r"),
			st and tostring(st.n) or "", { goPlayer = nm }))
	end
	local loot = rec.loot or {}
	if table.getn(loot) > 0 then
		table.insert(lines, Line(""))
		table.insert(lines, Header(BG.T("rt_h_loot", table.getn(loot)), BG.T("rt_col_winner"), BG.T("rt_col_pool")))
		for i = 1, table.getn(loot) do
			local l = loot[i]
			table.insert(lines, Line(Cut(l.item, 24), ColorOf(l.winner) .. Cut(l.winner, 11) .. "|r", PoolAbbr(l.pool), { goPlayer = l.winner }))
		end
	end
	local rr = {}
	for nm, v in pairs(rec.rr or {}) do table.insert(rr, nm) end
	if table.getn(rr) > 0 then
		table.sort(rr)
		table.insert(lines, Line(""))
		table.insert(lines, Header(BG.T("rt_h_rr"), "", BG.T("rt_col_count")))
		for i = 1, table.getn(rr) do
			table.insert(lines, Line(ColorOf(rr[i]) .. rr[i] .. "|r", "", tostring(rec.rr[rr[i]]), { goPlayer = rr[i] }))
		end
	end
	return lines
end

function Tab.PlayerLines(name, stats, raids)
	local lines = {}
	local st = stats[name]
	local info = BG.roster[name]
	table.insert(lines, Line(ColorOf(name) .. name .. "|r"))
	if info then
		table.insert(lines, Line(BG.T("rt_pl_info", info.rank or "?", info.level or "?", info.class or "?")))
	else
		table.insert(lines, Line(GRAY .. BG.T("rt_pl_guest") .. "|r"))
	end
	if st then
		table.insert(lines, Line(BG.T("rt_pl_counts", st.n, st.short)))
		if st.first > 0 then table.insert(lines, Line(BG.T("rt_pl_range", date("%d.%m.%Y", st.first), date("%d.%m.%Y", st.last)))) end
		if st.manual > 0 then table.insert(lines, Line(GRAY .. BG.T("rt_pl_manual", st.manual) .. "|r")) end
	end
	table.insert(lines, Line(""))
	table.insert(lines, Header(BG.T("rt_h_raids"), BG.T("rt_col_place"), BG.T("rt_col_dur")))
	local won = {}
	for i = 1, table.getn(raids) do
		local rec = raids[i]
		if rec.n[name] then
			local gray = not BG.Raider.Counts1(rec)
			local col = gray and GRAY or WHITE
			table.insert(lines, Line(col .. DayDate(rec.t) .. " " .. Clock(rec.t) .. "|r",
				col .. ((rec.place and rec.place ~= "") and Cut(rec.place, 12) or "-") .. "|r", col .. Dur(rec.d) .. "|r", { goRaid = rec.t }))
		end
		for k = 1, table.getn(rec.loot or {}) do
			if rec.loot[k].winner == name then table.insert(won, { rec = rec, l = rec.loot[k] }) end
		end
	end
	if table.getn(won) > 0 then
		table.insert(lines, Line(""))
		table.insert(lines, Header(BG.T("rt_h_won", table.getn(won)), BG.T("rt_col_date"), BG.T("rt_col_pool")))
		for i = 1, table.getn(won) do
			table.insert(lines, Line(Cut(won[i].l.item, 24), date("%d.%m.", won[i].l.ts), PoolAbbr(won[i].l.pool), { goRaid = won[i].rec.t }))
		end
	end
	return lines
end

--------------------------------------------------------------------- players list

local function SortPlayers(list)
	local key = Tab.sort
	table.sort(list, function(a, b)
		if key == "name" then return a.name < b.name end
		if key == "last" then
			if a.last ~= b.last then return a.last > b.last end
		elseif key == "rank" then
			if a.rankIndex ~= b.rankIndex then return a.rankIndex < b.rankIndex end
		else
			if a.n ~= b.n then return a.n > b.n end
			if a.short ~= b.short then return a.short > b.short end
		end
		return a.name < b.name
	end)
end

local function PlayerList(stats)
	local list = {}
	for nm, e in pairs(stats) do
		local info = BG.roster[nm]
		if info or not Tab.guildOnly then
			table.insert(list, { name = nm, n = e.n, short = e.short, last = e.last, rank = info and info.rank or nil,
				rankIndex = info and info.rankIndex or 99 })
		end
	end
	SortPlayers(list)
	return list
end

--------------------------------------------------------------------- refresh

function Tab.IsSelected(item)
	if Tab.view == "raids" then return item.t == Tab.selRaid end
	return item.name == Tab.selPlayer
end

function Tab.GoTop()
	local p = Tab.p
	if not p then return end
	p.right.offset = 0
	p.right.slider:SetValue(0)
end

function Tab.Refresh()
	local p = Tab.p
	if not p or not BG.db or not BG.db.raider or not BG.Raider then return end
	local raids = BG.Raider.RaidsNewestFirst()
	local stats = BG.Raider.PlayerStats()
	p.bRaids:SetText(BG.T("rt_view_raids"))
	p.bPlayers:SetText(BG.T("rt_view_players"))
	p.chkText:SetText(BG.T("rt_guild_only"))
	p.chk:SetChecked(Tab.guildOnly and 1 or nil)
	local f1, f2 = p.bRaids:GetFontString(), p.bPlayers:GetFontString()
	if f1 then if Tab.view == "raids" then f1:SetTextColor(1, 0.82, 0) else f1:SetTextColor(1, 1, 1) end end
	if f2 then if Tab.view == "players" then f2:SetTextColor(1, 0.82, 0) else f2:SetTextColor(1, 1, 1) end end
	if Tab.view == "players" then
		p.chk:Show() p.chkText:Show() p.sortBtn:Show()
		p.sortBtn:SetText(BG.T("rt_sort", BG.T("rt_sort_" .. Tab.sort)))
	else
		p.chk:Hide() p.chkText:Hide() p.sortBtn:Hide()
	end

	local left, right = {}, {}
	if Tab.view == "raids" then
		left = raids
		local found = false
		for i = 1, table.getn(raids) do if raids[i].t == Tab.selRaid then found = true end end
		if not found then Tab.selRaid = raids[1] and raids[1].t or nil end
		for i = 1, table.getn(raids) do
			if raids[i].t == Tab.selRaid then right = Tab.RaidLines(raids[i], stats) end
		end
	else
		left = PlayerList(stats)
		local found = false
		for i = 1, table.getn(left) do if left[i].name == Tab.selPlayer then found = true end end
		if not found then Tab.selPlayer = left[1] and left[1].name or nil end
		if Tab.selPlayer then right = Tab.PlayerLines(Tab.selPlayer, stats, raids) end
	end
	if table.getn(raids) == 0 then right = { Line(GRAY .. BG.T("rt_none") .. "|r") } end
	p.left.SetData(left)
	p.right.SetData(right)
	local nCounted, nPlayers = 0, 0
	for i = 1, table.getn(raids) do if BG.Raider.Counts1(raids[i]) then nCounted = nCounted + 1 end end
	for _ in pairs(stats) do nPlayers = nPlayers + 1 end
	p.summary:SetText(BG.T("rt_summary", table.getn(raids), nCounted, BG.db.raider.minMinutes, nPlayers))
end

--------------------------------------------------------------------- build

local function Cell(row, x, w, justify)
	local fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	fs:SetPoint("LEFT", row, "LEFT", x, 0)
	fs:SetWidth(w)
	fs:SetHeight(12)
	fs:SetJustifyH(justify or "LEFT")
	return fs
end

function Tab.Build(p)
	local UI = BG.UI
	Tab.p = p
	p.bRaids = BG.MakeButton(p, Name("Btn"), 100, 22, "")
	p.bRaids:SetPoint("TOPLEFT", p, "TOPLEFT", 0, -3)
	p.bRaids:SetScript("OnClick", function() Tab.view = "raids" Tab.GoTop() Tab.Refresh() end)
	p.bPlayers = BG.MakeButton(p, Name("Btn"), 100, 22, "")
	p.bPlayers:SetPoint("LEFT", p.bRaids, "RIGHT", 4, 0)
	p.bPlayers:SetScript("OnClick", function() Tab.view = "players" Tab.GoTop() Tab.Refresh() end)
	local cname = Name("Chk")
	p.chk = CreateFrame("CheckButton", cname, p, "UICheckButtonTemplate")
	p.chk:SetWidth(24)
	p.chk:SetHeight(24)
	p.chk:SetPoint("TOPLEFT", p, "TOPLEFT", 214, -2)
	p.chkText = getglobal(cname .. "Text")
	p.chkText:SetJustifyH("LEFT")
	p.chkText:SetWidth(170)
	p.chk:SetScript("OnClick", function()
		Tab.guildOnly = this:GetChecked() and true or false
		Tab.Refresh()
	end)
	p.sortBtn = BG.MakeButton(p, Name("Btn"), 170, 22, "")
	p.sortBtn:SetPoint("TOPLEFT", p, "TOPLEFT", 426, -3)
	p.sortBtn:SetScript("OnClick", function()
		local cur = 1
		for i = 1, table.getn(SORTS) do if SORTS[i] == Tab.sort then cur = i end end
		cur = cur + 1
		if cur > table.getn(SORTS) then cur = 1 end
		Tab.sort = SORTS[cur]
		Tab.Refresh()
	end)

	-- left: raids or players
	p.left = UI.MakeList(p, 0, -30, 300, 21, 18,
		function(r)
			r.c1 = Cell(r, 4, 104)
			r.c2 = Cell(r, 110, 92)
			r.c3 = Cell(r, 204, 38, "RIGHT")
			r.c4 = Cell(r, 244, 28, "RIGHT")
		end,
		function(r, item)
			if Tab.view == "raids" then
				local col = BG.Raider.Counts1(item) and WHITE or GRAY
				r.c1:SetText(col .. DayDate(item.t) .. " " .. Clock(item.t) .. "|r")
				r.c2:SetText(col .. ((item.place and item.place ~= "") and Cut(item.place, 13) or "-") .. "|r")
				r.c3:SetText(col .. Dur(item.d) .. "|r")
				local n = 0
				for _ in pairs(item.n) do n = n + 1 end
				r.c4:SetText(col .. n .. "|r")
			else
				r.c1:SetText(ColorOf(item.name) .. Cut(item.name, 13) .. "|r")
				r.c2:SetText(item.rank and Cut(item.rank, 13) or (GRAY .. BG.T("rt_guest") .. "|r"))
				r.c3:SetText(WHITE .. item.n .. "|r" .. (item.short > 0 and (GRAY .. "+" .. item.short .. "|r") or ""))
				r.c4:SetText(GRAY .. (item.last > 0 and date("%d.%m.", item.last) or "-") .. "|r")
			end
			r.selected = Tab.IsSelected(item)
			r.bg:SetTexture(1, 0.82, 0, r.selected and 0.18 or 0)
		end,
		function(row, item)
			if not item then return end
			if Tab.view == "raids" then Tab.selRaid = item.t else Tab.selPlayer = item.name end
			Tab.GoTop()
			Tab.Refresh()
		end)

	-- right: the details of the chosen raid / player
	p.right = UI.MakeList(p, 306, -30, 290, 21, 18,
		function(r)
			r.a = Cell(r, 4, 140)
			r.b = Cell(r, 148, 76)
			r.c = Cell(r, 224, 40, "RIGHT")
		end,
		function(r, item)
			if item.b == "" and item.c == "" then r.a:SetWidth(262) else r.a:SetWidth(140) end
			r.a:SetText(item.a)
			r.b:SetText(item.b)
			r.c:SetText(item.c)
			r.bg:SetTexture(1, 1, 1, 0)
		end,
		function(row, item)
			if not item then return end
			if item.goPlayer then
				Tab.view = "players"
				Tab.selPlayer = item.goPlayer
				if Tab.guildOnly and not BG.roster[item.goPlayer] then Tab.guildOnly = false end
			elseif item.goRaid then
				Tab.view = "raids"
				Tab.selRaid = item.goRaid
			else
				return
			end
			Tab.GoTop()
			Tab.Refresh()
		end)

	p.summary = p:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	p.summary:SetPoint("TOPLEFT", p, "TOPLEFT", 2, -418)
	p.summary:SetWidth(592)
	p.summary:SetJustifyH("LEFT")
	p.refresh = function() Tab.Refresh() end
end

BananaGuild.files = BananaGuild.files or {}
BananaGuild.files.RaidTab = true
