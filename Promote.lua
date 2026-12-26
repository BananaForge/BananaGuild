--[[
  BananaGuild - Promote
  Reminder + step by step promotion of new members:
    * after 'weeks' on the start rank (db.promo.from) the leaders/officers who may promote get a window
    * a click promotes one rank at a time (GuildPromote) until the target rank (db.promo.to) is reached
  The addon only ever touches members who are on the start rank right now; every other rank is protected.
  WoW 1.12 has no "set rank" call, only GuildPromote / GuildDemote (one rank per call), so the roster is checked after each step.
]]

local BG = BananaGuild
local Promo = {}
BG.Promo = Promo

Promo.queue = {}   -- names waiting
Promo.busy = {}    -- name -> true while queued or running
Promo.cur = nil    -- { name, wait, lastRank, t0 }
Promo.lastMsg = ""

local GOLD, WHITE, GRAY, GREEN, RED = "|cffffd100", "|cffffffff", "|cff999999", "|cff40ff40", "|cffff5555"

--------------------------------------------------------------------- ranks (read from the game)

-- index (0 = top) -> name; the game defines the order, the addon only reads it
function Promo.Ranks()
	local out, n = {}, 0
	local num = GuildControlGetNumRanks and GuildControlGetNumRanks() or 0
	if num and num > 0 then
		for i = 1, num do out[i - 1] = GuildControlGetRankName(i) end
		n = num
	end
	-- ranks of members as a fallback / addition (the guild control data may not be loaded yet)
	for _, info in pairs(BG.roster) do
		if info.rank and out[info.rankIndex] == nil then
			out[info.rankIndex] = info.rank
			if info.rankIndex + 1 > n then n = info.rankIndex + 1 end
		end
	end
	return out, n
end

function Promo.RankIndex(name)
	local ranks, n = Promo.Ranks()
	for i = 0, n - 1 do
		if ranks[i] == name then return i end
	end
	return nil
end

-- steps from start to target rank (nil when the settings do not make sense)
function Promo.Steps()
	local pr = BG.db.promo
	local a, b = Promo.RankIndex(pr.from), Promo.RankIndex(pr.to)
	if not a or not b or a <= b then return nil end
	return a - b, a, b
end

function Promo.Path()
	local steps, a, b = Promo.Steps()
	if not steps then return "" end
	local ranks = Promo.Ranks()
	local t = {}
	for i = a, b, -1 do table.insert(t, ranks[i] or "?") end
	return table.concat(t, " > ")
end

function Promo.CanPromote()
	return CanGuildPromote and CanGuildPromote() and true or false
end

--------------------------------------------------------------------- who is due

local function ParseDate(s)
	if not s or s == "" then return nil end
	local _, _, y, m, d = string.find(s, "^(%d%d%d%d)%-(%d%d?)%-(%d%d?)$")
	if not y then
		local _, _, d2, m2, y2 = string.find(s, "^(%d%d?)%.(%d%d?)%.(%d%d%d%d)$")
		if y2 then y, m, d = y2, m2, d2 end
	end
	if not y then return nil end
	local t = time({ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 })
	if not t then return nil end
	return t, tonumber(d), tonumber(m)
end

-- everybody on the start rank with the data the window shows: level, days in the guild, offline time, note state
local function StartRankList()
	local pr = BG.db.promo
	local out = {}
	local today = BG.Today()
	for name, info in pairs(BG.roster) do
		if info.rank == pr.from and name ~= BG.me and not Promo.busy[name] then
			local c = BG.db.chars[name]
			if not c then c = {} BG.db.chars[name] = c end
			-- no real join date known: the day the addon first saw the member counts
			if not c.joined or c.joined == "" then c.joined = today c.approx = true end
			local t, d, m = ParseDate(c.joined)
			if t then
				table.insert(out, { name = name, days = math.floor((time() - t) / 86400), joined = string.format("%02d.%02d.", d, m),
					approx = c.approx, level = info.level, off = info.offlineDays, online = info.online,
					noteOk = BG.Roster.IsAssigned(name) })
			end
		end
	end
	return out
end

-- members on the start rank for at least 'weeks' weeks. includeSnoozed = also those postponed for today
function Promo.Due(includeSnoozed)
	local pr = BG.db.promo
	local today = BG.Today()
	local need = (tonumber(pr.weeks) or 2) * 7
	local out = {}
	local all = StartRankList()
	for i = 1, table.getn(all) do
		local it = all[i]
		if it.days >= need and (includeSnoozed or pr.snooze[it.name] ~= today) then table.insert(out, it) end
	end
	-- online members first, then by "last online" (most recently seen first), unknown offline time last
	table.sort(out, function(a, b)
		if (a.online and true or false) ~= (b.online and true or false) then return a.online and true or false end
		if not a.online then
			local oa, ob = a.off or 99999, b.off or 99999
			if oa ~= ob then return oa < ob end
		end
		if a.days ~= b.days then return a.days > b.days end
		return a.name < b.name
	end)
	return out
end

Promo.SOON_DAYS = 7

-- members that become due within the next 'soonDays' days (with .left = days to go)
function Promo.Soon(soonDays)
	local need = (tonumber(BG.db.promo.weeks) or 2) * 7
	soonDays = soonDays or Promo.SOON_DAYS
	local out = {}
	local all = StartRankList()
	for i = 1, table.getn(all) do
		local it = all[i]
		local left = need - it.days
		if left > 0 and left <= soonDays then
			it.left = left
			table.insert(out, it)
		end
	end
	table.sort(out, function(a, b)
		if a.left ~= b.left then return a.left < b.left end
		return a.name < b.name
	end)
	return out
end

-- who is due, split in two: members that can be promoted and members that were offline for more than
-- promo.inactiveDays days (suggested for the inactive rank). inactiveDays = 0 switches the second list off.
function Promo.Split(includeSnoozed)
	local due = Promo.Due(includeSnoozed)
	local lim = tonumber(BG.db.promo.inactiveDays) or 0
	local promo, inact = {}, {}
	for i = 1, table.getn(due) do
		local it = due[i]
		if lim > 0 and not it.online and it.off and it.off > lim then
			table.insert(inact, it)
		else
			table.insert(promo, it)
		end
	end
	return promo, inact
end

function Promo.Snooze(name)
	BG.db.promo.snooze[name] = BG.Today()
	Promo.Refresh()
end

--------------------------------------------------------------------- the promotion itself

function Promo.IsBusy(name) return Promo.busy[name] and true or false end

local function Note(msg)
	Promo.lastMsg = msg
	BG.Print(msg)
end

-- The promote / demote calls differ between clients: 1.12 FrameXML uses GuildPromoteByName / GuildDemoteByName,
-- some clients GuildPromote(name) / GuildDemote(name). Last resort: the slash command handlers of the chat frame.
local function FindFn(byName, plain, slash)
	if type(BBGetGlobal(byName)) == "function" then return BBGetGlobal(byName), byName end
	if type(BBGetGlobal(plain)) == "function" then return BBGetGlobal(plain), plain end
	if SlashCmdList and type(SlashCmdList[slash]) == "function" then return SlashCmdList[slash], "/g" .. string.lower(string.sub(slash, 7)) end
	return nil
end

function Promo.PromoteFn() return FindFn("GuildPromoteByName", "GuildPromote", "GUILD_PROMOTE") end
function Promo.DemoteFn() return FindFn("GuildDemoteByName", "GuildDemote", "GUILD_DEMOTE") end

function Promo.CanDemote()
	return CanGuildDemote and CanGuildDemote() and true or false
end

-- counts a batch of changes so that a summary can be shown at the end
local function BatchAdd()
	if not Promo.batch or (not Promo.cur and table.getn(Promo.queue) == 0) then Promo.batch = { ok = 0, fail = 0, total = 0 } end
	Promo.batch.total = Promo.batch.total + 1
end

-- set members of the list to the inactive rank (rank name from the inactive window settings), one rank per step like a promotion
function Promo.EnqueueInactive(names)
	local pr = BG.db.promo
	local target = BG.db.inactive.rank
	if not Promo.RankIndex(target) then BG.Print(BG.T("promo_bad_inactive", tostring(target))) return 0 end
	local added = 0
	for i = 1, table.getn(names) do
		local info = BG.roster[names[i]]
		if info and info.rank == pr.from and Promo.EnqueueTo(names[i], target) then added = added + 1 end
	end
	return added
end

-- the members of the list that are online right now
function Promo.EnqueueOnline()
	local names = {}
	local due = Promo.Due(false)
	for i = 1, table.getn(due) do
		if due[i].online then table.insert(names, due[i].name) end
	end
	return Promo.Enqueue(names)
end

-- queue entries: { name, to = target rank name, toIdx, dir = -1 promote (index gets smaller) / 1 demote,
--                  auto = true for the reminder promotion (start rank -> target rank) }
function Promo.Enqueue(names)
	local pr = BG.db.promo
	if not Promo.CanPromote() then BG.Print(BG.T("promo_no_right")) return 0 end
	if not Promo.PromoteFn() then BG.Print(BG.T("promo_noapi")) return 0 end
	local steps, a, b = Promo.Steps()
	if not steps then BG.Print(BG.T("promo_bad_ranks")) return 0 end
	local added = 0
	for i = 1, table.getn(names) do
		local name = names[i]
		local info = BG.roster[name]
		if info and info.rank == pr.from and not Promo.busy[name] then
			BatchAdd()
			Promo.busy[name] = true
			table.insert(Promo.queue, { name = name, to = pr.to, toIdx = b, dir = -1, auto = true })
			added = added + 1
		end
	end
	Promo.Refresh()
	return added
end

-- rank of the player himself (0 = guild leader); nil while the roster is not known
function Promo.MyIndex()
	local me = BG.roster[BG.me]
	return me and me.rankIndex or nil
end

-- what happens to a member when he is set to rank index 'toIdx': "up", "down", or nil + reason key
function Promo.Plan(name, toIdx)
	local info = BG.roster[name]
	local my = Promo.MyIndex()
	if not info or not my then return nil, "chg_skip_unknown" end
	if info.rankIndex <= my or toIdx <= my then return nil, "chg_skip_above" end
	if toIdx == info.rankIndex then return nil, "chg_skip_same" end
	if toIdx < info.rankIndex then return "up" end
	return "down"
end

-- set a member to any rank below the player's own rank, up or down (one rank per step)
function Promo.EnqueueTo(name, toName)
	local toIdx = Promo.RankIndex(toName)
	local info = BG.roster[name]
	if not toIdx or not info or Promo.busy[name] then return false end
	local plan, why = Promo.Plan(name, toIdx)
	if not plan then return false end
	if plan == "up" then
		if not Promo.CanPromote() then BG.Print(BG.T("promo_no_right")) return false end
		if not Promo.PromoteFn() then BG.Print(BG.T("promo_noapi")) return false end
	else
		if not Promo.CanDemote() then BG.Print(BG.T("demote_no_right")) return false end
		if not Promo.DemoteFn() then BG.Print(BG.T("demote_noapi")) return false end
	end
	BatchAdd()
	Promo.busy[name] = true
	table.insert(Promo.queue, { name = name, to = toName, toIdx = toIdx, dir = (plan == "up") and -1 or 1, auto = false })
	Promo.Refresh()
	return true
end

function Promo.Cancel()
	for i = 1, table.getn(Promo.queue) do Promo.busy[Promo.queue[i].name] = nil end
	Promo.queue = {}
	if Promo.cur then Promo.busy[Promo.cur.name] = nil Promo.cur = nil end
	Promo.batch = nil
	Promo.Refresh()
end

-- after the new rank is set: tell the member about the guild bank (editable text "promoBank"); only when he is online
function Promo.BankWhisper(name)
	if not BG.db.promo.bankWhisper then return end
	local line = BG.PickVariant("promoBank")
	if not line then BG.Print(BG.T("promo_bank_notext")) return end
	-- the roster's online flag can be a few seconds old, so the whisper is always tried (offline: the game just says so)
	BG.SendChat(BG.Fill(line, { name = name }), "WHISPER", name)
	BG.Print(BG.T("promo_bank_sent", name))
end

local function Done(cur, ok, rankNow)
	if BBRankClose then BBRankClose() end
	Promo.busy[cur.name] = nil
	Promo.cur = nil
	local up = cur.dir < 0
	if ok then
		BG.AddLog(up and "promote" or "demote", BG.me, cur.name, cur.to)
		BG.db.promo.snooze[cur.name] = nil
		Note(BG.T(up and "promo_done" or "promo_done_demote", cur.name, cur.to))
		if up and cur.auto then Promo.BankWhisper(cur.name) end
	else
		Note(BG.T(up and "promo_fail" or "promo_fail_demote", cur.name, rankNow or "?"))
	end
	local b = Promo.batch
	if b then
		if ok then b.ok = b.ok + 1 else b.fail = b.fail + 1 end
		if table.getn(Promo.queue) == 0 then
			if b.total > 1 then Note(BG.T("chg_batch_done", b.ok, b.fail)) end
			Promo.batch = nil
		end
	end
	Promo.Refresh()
end

-- one tick per second
local function Tick(input)
	if not Promo.cur then
		local q = table.remove(Promo.queue, 1)
		if not q then return end
		local info0 = BG.roster[q.name]
		Promo.cur = { name = q.name, to = q.to, toIdx = q.toIdx, dir = q.dir or -1, auto = q.auto, wait = false,
			startIdx = info0 and info0.rankIndex or 99 }
		Promo.Refresh()
	end
	local cur = Promo.cur
	local info = BG.roster[cur.name]
	local up = cur.dir < 0
	if not info or not (up and Promo.CanPromote() or (not up and Promo.CanDemote())) then
		Done(cur, false, info and info.rank)
		return
	end
	local idx = info.rankIndex
	if info.rank == cur.to or idx == cur.toIdx then Done(cur, true) return end
	-- somebody else already moved him past the target
	if (up and idx < cur.toIdx) or (not up and idx > cur.toIdx) then Done(cur, false, info.rank) return end
	if not cur.wait then
		-- moved the other way in the meantime: stop
		if (up and idx > cur.startIdx) or (not up and idx < cur.startIdx) then Done(cur, false, info.rank) return end
		local fn
		if up then fn = Promo.PromoteFn() else fn = Promo.DemoteFn() end
		if not fn then
			Note(BG.T(up and "promo_noapi" or "demote_noapi"))
			Done(cur, false, info.rank)
			return
		end
		if BB_FOREVER and BBRankMacro then
			-- C_GuildInfo.Promote/Demote sind fuer Addons gesperrt (ADDON_ACTION_FORBIDDEN): ein sicherer Knopf fuehrt /gpromote bzw. /gdemote als Makro aus
			if not cur.macroAsked then
				cur.macroAsked = true
				-- ein Fenster fuer alle Schritte; je Rang ein Knopf, ein Klick = ein Rang (mehrere Zeilen in einem Makro fuehrt der Client nicht aus)
				BBRankMacro(cur.name, up, math.abs(cur.toIdx - idx), cur.to,
					function() cur.wait = true cur.macro = true cur.lastIdx = (BG.roster[cur.name] and BG.roster[cur.name].rankIndex or idx) cur.t0 = GetTime() cur.poll = GetTime() if GuildRoster then GuildRoster() end end,
					function() Done(cur, false, info.rank) end)
			end
			return
		end
		cur.wait = true
		cur.lastIdx = idx
		cur.t0 = GetTime()
		cur.poll = GetTime()
		local ok, err = pcall(fn, cur.name)
		if not ok then
			BG.Fail(up and "promote" or "demote", err)
			Done(cur, false, info.rank)
			return
		end
		if GuildRoster then GuildRoster() end
	else
		if cur.macro then
			if idx ~= cur.lastIdx then cur.wait = false cur.macro = nil if BBRankAdvance then BBRankAdvance() end Promo.Refresh()
			elseif GetTime() - cur.t0 > 10 then Done(cur, false, info.rank)
			elseif GetTime() - cur.poll >= 2 then cur.poll = GetTime() if GuildRoster then GuildRoster() end end
		elseif idx ~= cur.lastIdx then
			cur.wait = false -- the rank changed: next step (or done) on the next tick
			Promo.Refresh()
		elseif GetTime() - cur.t0 > 15 then
			Done(cur, false, info.rank)
		elseif GetTime() - cur.poll >= 2 then
			cur.poll = GetTime()
			if GuildRoster then GuildRoster() end
		end
	end
end

BG.OnLogin(function()
	Promo.Tick = Tick
	BG.Ticker("promorun", 1, function() Tick() end)
	-- reminder: once per day, only for people who may promote
	BG.After(40, function() Promo.Remind() end)
	BG.Ticker("promoremind", 300, function() Promo.Remind() end)
end)

function Promo.Remind()
	local pr = BG.db.promo
	if not pr.enabled or not Promo.CanPromote() then return end
	if (BG.Roster and BG.Roster.scans or 0) == 0 then return end
	if pr.day == BG.Today() then return end
	if not Promo.Steps() then return end
	local due = Promo.Due(false)
	if table.getn(due) == 0 then return end
	pr.day = BG.Today()
	BG.Popup.Push({ type = "promo", defer = true, key = "promo", open = function() Promo.Open() end })
end


--------------------------------------------------------------------- popup when a listed newcomer is online

-- A member of the newcomer check list who is online right now gets a popup of his own: big title "Neuling Check" and one
-- button to promote him. Triggered by every roster scan; a member pops up when he comes online (or at login), at most
-- once every 2 hours per person. Members that were postponed ("Later") today stay quiet.
Promo.wasOnline = {}
Promo.popped = {}
Promo.ready = false
local POP_GAP = 2 * 3600

local function PromoPopup(it)
	local pr = BG.db.promo
	local info = BG.roster[it.name]
	local cls = (info and info.class) or "?"
	local key = info and info.ckey
	local col = "|cffffffff"
	if key then
		local r, g, b = BG.Notes.ClassColor(key)
		col = string.format("|cff%02x%02x%02x", math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5))
	end
	local name = it.name
	BG.Popup.Push({
		type = "promo", defer = false, big = true,
		key = "promoon-" .. name,
		title = BG.T("promo_pop_title"),
		body = col .. name .. "|r " .. BG.T("promo_pop_body", it.level or "?", cls, it.days),
		buttons = {
			{ text = BG.T("btn_promote_member", pr.to), tip = BG.T("tip_promo_member", name, pr.to),
			  fn = function() Promo.Enqueue({ name }) end },
			{ text = BG.T("btn_open_check"), fn = function() Promo.Open() end },
			{ text = BG.T("btn_later"), fn = function() Promo.Snooze(name) end },
		},
	})
end

local function PromoPopupMany(list)
	BG.Popup.Push({
		type = "promo", defer = false, big = true,
		key = "promoon-many",
		title = BG.T("promo_pop_title"),
		body = BG.T("promo_pop_many", table.getn(list)),
		buttons = {
			{ text = BG.T("btn_open_check"), fn = function() Promo.Open() end },
			{ text = BG.T("btn_later"), fn = function() end },
		},
	})
end

function Promo.OnRoster()
	local pr = BG.db.promo
	if not Promo.ready or not pr.enabled or not pr.onlinePopup then return end
	if not Promo.CanPromote() or not Promo.Steps() then return end
	local due = Promo.Due(false)
	local fresh, now = {}, time()
	local online = {}
	for i = 1, table.getn(due) do
		local it = due[i]
		if it.online then
			online[it.name] = true
			if not Promo.wasOnline[it.name] and (not Promo.popped[it.name] or now - Promo.popped[it.name] > POP_GAP) then
				table.insert(fresh, it)
			end
		end
	end
	Promo.wasOnline = online
	if table.getn(fresh) == 0 then return end
	for i = 1, table.getn(fresh) do Promo.popped[fresh[i].name] = now end
	if table.getn(fresh) <= 3 then
		for i = 1, table.getn(fresh) do PromoPopup(fresh[i]) end
	else
		PromoPopupMany(fresh)
	end
end

-- a little after login (the roster must be known first) everybody who is online and listed gets his popup
BG.OnLogin(function()
	BG.After(35, function()
		Promo.ready = true
		Promo.wasOnline = {}
		Promo.OnRoster()
	end)
end)

--------------------------------------------------------------------- window

local W, ROWS = 640, 6
local ROWH = 46            -- height of one list row (name line + info line)
local LISTY = -78          -- top of the list
local SOONY = LISTY - ROWS * ROWH - 8
local win
local counter = 0

local function Name(prefix)
	counter = counter + 1
	return "BananaGuildPromo" .. prefix .. counter
end

local function Build()
	win = BBCreateFrame("Frame", "BananaGuildPromoWin", UIParent)
	win:SetWidth(W)
	win:SetHeight(-SOONY + 76 + 56)
	win:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
	win:SetFrameStrata("DIALOG")
	win:EnableMouse(true)
	win:SetMovable(true)
	win:RegisterForDrag("LeftButton")
	win:SetScript("OnDragStart", function() this:StartMoving() end)
	win:SetScript("OnDragStop", function() this:StopMovingOrSizing() end)
	BG.Backdrop(win, false, true)
	win:SetToplevel(true)
	win:Hide()
	local close = BBCreateFrame("Button", Name("Close"), win, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", win, "TOPRIGHT", -2, -2)
	close:SetScript("OnClick", function() win:Hide() end)

	win.title = win:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	win.title:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -14)
	win.view = "promote"
	win.tabPromote = BG.MakeButton(win, Name("Tab"), 190, 22, "")
	win.tabPromote:SetPoint("TOPLEFT", win, "TOPLEFT", 190, -12)
	win.tabPromote:SetScript("OnClick", function() Promo.SetView("promote") end)
	win.tabInactive = BG.MakeButton(win, Name("Tab"), 210, 22, "")
	win.tabInactive:SetPoint("LEFT", win.tabPromote, "RIGHT", 4, 0)
	win.tabInactive:SetScript("OnClick", function() Promo.SetView("inactive") end)
	win.body = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	win.body:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -40)
	win.body:SetWidth(W - 32)
	win.body:SetJustifyH("LEFT")
	win.hint = win:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	win.hint:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -58)
	win.hint:SetWidth(W - 32)
	win.hint:SetJustifyH("LEFT")

	win.rows = {}
	win.offset = 0
	local ROWW = W - 32 - 20   -- room for the scroll bar
	for i = 1, ROWS do
		local row = BBCreateFrame("Frame", Name("Row"), win)
		row:SetWidth(ROWW)
		row:SetHeight(ROWH - 4)
		row:SetPoint("TOPLEFT", win, "TOPLEFT", 16, LISTY - (i - 1) * ROWH)
		BG.Backdrop(row, false)
		row:EnableMouseWheel(true)
		row:SetScript("OnMouseWheel", function() Promo.Scroll(-arg1) end)
		row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 10, -6)
		row.name:SetWidth(150)
		row.name:SetJustifyH("LEFT")
		row.note = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		row.note:SetPoint("TOPLEFT", row, "TOPLEFT", 170, -8)
		row.note:SetWidth(120)
		row.note:SetJustifyH("LEFT")
		row.info = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		row.info:SetPoint("TOPLEFT", row, "TOPLEFT", 10, -24)
		row.info:SetWidth(ROWW - 200)
		row.info:SetJustifyH("LEFT")
		row.later = BG.MakeButton(row, Name("Btn"), 70, 22, "")
		row.later:SetPoint("RIGHT", row, "RIGHT", -6, 0)
		row.later:SetScript("OnClick", function()
			local item = this:GetParent().item
			if item then Promo.Snooze(item.name) end
		end)
		row.go = BG.MakeButton(row, Name("Btn"), 110, 22, "")
		row.go:SetPoint("RIGHT", row.later, "LEFT", -4, 0)
		row.go:SetScript("OnClick", function()
			local item = this:GetParent().item
			if not item then return end
			if win.view == "inactive" then Promo.EnqueueInactive({ item.name }) else Promo.Enqueue({ item.name }) end
		end)
		row:Hide()
		win.rows[i] = row
	end
	-- scroll bar (more members than rows)
	win.slider = BBCreateFrame("Slider", Name("Slider"), win)
	win.slider:SetWidth(14)
	win.slider:SetHeight(ROWS * ROWH - 4)
	win.slider:SetPoint("TOPRIGHT", win, "TOPRIGHT", -16, LISTY)
	win.slider:EnableMouse(true)
	win.slider:SetOrientation("VERTICAL")
	win.slider:SetMinMaxValues(0, 0)
	win.slider:SetValueStep(1)
	win.slider:SetValue(0)
	win.slider:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
	local thumb = win.slider:GetThumbTexture()
	if thumb then thumb:SetWidth(14) thumb:SetHeight(24) end
	win.slider:SetScript("OnValueChanged", function()
		win.offset = math.floor((this:GetValue() or 0) + 0.5)
		Promo.Refresh()
	end)
	win.slider:Hide()
	win:EnableMouseWheel(true)
	win:SetScript("OnMouseWheel", function() Promo.Scroll(-arg1) end)

	win.soon = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	win.soon:SetPoint("TOPLEFT", win, "TOPLEFT", 18, SOONY)
	win.soon:SetWidth(W - 36)
	win.soon:SetHeight(76)
	win.soon:SetJustifyH("LEFT")
	win.soon:SetJustifyV("TOP")
	win.none = win:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	win.none:SetPoint("TOPLEFT", win, "TOPLEFT", 18, LISTY - 8)
	win.none:SetWidth(W - 36)
	win.none:SetJustifyH("LEFT")
	win.status = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	win.status:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 18, 46)
	win.status:SetWidth(W - 36)
	win.status:SetJustifyH("LEFT")
	win.allOnline = BG.MakeButton(win, Name("Btn"), 190, 24, "")
	win.allOnline:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -252, 14)
	win.allOnline:SetScript("OnClick", function() Promo.Arm("online") end)
	win.allOnline:SetScript("OnEnter", function()
		GameTooltip:SetOwner(this, "ANCHOR_TOP")
		GameTooltip:SetText(BG.T("tip_promo_online"), 1, 1, 1, 1, 1)
		GameTooltip:AddLine(BG.T("tip_promo_twice"), 1, 0.82, 0, 1)
		GameTooltip:Show()
	end)
	win.allOnline:SetScript("OnLeave", function() GameTooltip:Hide() end)
	win.all = BG.MakeButton(win, Name("Btn"), 140, 24, "")
	win.all:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -108, 14)
	win.all:SetScript("OnClick", function() Promo.Arm((win.view == "inactive") and "inactive" or "all") end)
	win.all:SetScript("OnEnter", function()
		GameTooltip:SetOwner(this, "ANCHOR_TOP")
		GameTooltip:SetText(BG.T("btn_promote_all"), 1, 1, 1)
		GameTooltip:AddLine(BG.T("tip_promo_twice"), 1, 0.82, 0, 1)
		GameTooltip:Show()
	end)
	win.all:SetScript("OnLeave", function() GameTooltip:Hide() end)
	win.twiceHint = win:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	win.twiceHint:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 18, 14)
	win.twiceHint:SetWidth(170)
	win.twiceHint:SetHeight(26)
	win.twiceHint:SetJustifyH("LEFT")
	win.closeBtn = BG.MakeButton(win, Name("Btn"), 90, 24, "")
	win.closeBtn:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -16, 14)
	win.closeBtn:SetScript("OnClick", function() win:Hide() end)

	win.elapsed = 0
	win:SetScript("OnUpdate", function()
		this.elapsed = this.elapsed + arg1
		if this.elapsed < 1 then return end
		this.elapsed = 0
		Promo.Refresh()
	end)
end

-- the two bulk buttons need a second click within 10 seconds ("Sure? N will be promoted"), so nobody is promoted by accident
function Promo.Arm(which)
	if not win then return end
	if win.armed == which and GetTime() - (win.armedAt or 0) < 10 then
		win.armed = nil
		if which == "online" then
			Promo.EnqueueOnline()
		elseif which == "inactive" then
			local names = {}
			for i = 1, table.getn(win.shown or {}) do table.insert(names, win.shown[i].name) end
			Promo.EnqueueInactive(names)
		else
			local names = {}
			for i = 1, table.getn(win.shown or {}) do table.insert(names, win.shown[i].name) end
			Promo.Enqueue(names)
		end
	else
		win.armed = which
		win.armedAt = GetTime()
	end
	Promo.Refresh()
end

function Promo.SetView(v)
	if not win then return end
	win.view = v
	win.armed = nil
	win.offset = 0
	Promo.Refresh()
end

function Promo.Scroll(d)
	if not win or not win.slider then return end
	local v = win.slider:GetValue() + d * 2
	win.slider:SetValue(v)
end

function Promo.Refresh()
	if BG.UI and BG.UI.UpdatePromoButton then BG.UI.UpdatePromoButton() end
	if not win or not win:IsShown() then return end
	local pr = BG.db.promo
	local steps = Promo.Steps()
	win.title:SetText(GOLD .. BG.T("promo_title") .. "|r")
	local promoList, inactList = Promo.Split(false)
	local inactMode = (win.view == "inactive")
	local inactLimit = tonumber(pr.inactiveDays) or 0
	if inactLimit <= 0 then inactMode = false win.view = "promote" end
	win.tabPromote:SetText(BG.T("promo_tab_promote", table.getn(promoList)))
	if inactLimit > 0 then
		win.tabInactive:SetText(BG.T("promo_tab_inactive", table.getn(inactList)))
		win.tabInactive:Show()
	else
		win.tabInactive:Hide()
	end
	do
		local f1, f2 = win.tabPromote:GetFontString(), win.tabInactive:GetFontString()
		if f1 then if inactMode then f1:SetTextColor(1, 1, 1) else f1:SetTextColor(1, 0.82, 0) end end
		if f2 then if inactMode then f2:SetTextColor(1, 0.82, 0) else f2:SetTextColor(1, 1, 1) end end
	end
	if inactMode then
		win.body:SetText(BG.T("promo_body_inactive", pr.from, inactLimit))
		win.hint:SetText(BG.T("promo_inactive_hint", BG.db.inactive.rank))
	else
		win.body:SetText(BG.T("promo_body", pr.weeks, pr.from))
		win.hint:SetText(steps and BG.T("promo_steps_hint", steps, Promo.Path()) or (RED .. BG.T("promo_bad_ranks") .. "|r"))
	end
	local list = inactMode and inactList or promoList
	-- members that are being promoted stay visible until they are done
	local shown = {}
	for i = 1, table.getn(list) do shown[i] = list[i] end
	win.shown = shown
	-- scroll bar: only when there are more members than rows
	local maxOff = math.max(0, table.getn(shown) - ROWS)
	if win.offset > maxOff then win.offset = maxOff end
	win.slider:SetMinMaxValues(0, maxOff)
	if maxOff > 0 then win.slider:Show() else win.slider:Hide() end
	for i = 1, ROWS do
		local row = win.rows[i]
		local item = shown[i + win.offset]
		row.item = item
		if item then
			row.name:SetText(item.name)
			local c = BG.Inactive and BG.Inactive.Ago
			local last = item.online and BG.T("promo_online_now") or (c and BG.Inactive.Ago(item.off) or "?")
			row.note:SetText(item.noteOk and (GREEN .. BG.T("promo_note_ok") .. "|r") or (RED .. BG.T("promo_note_missing") .. "|r"))
			row.info:SetText(BG.T(item.approx and "promo_row2_approx" or "promo_row2", item.level or "?", item.joined, item.days, last))
			row.go:SetText(inactMode and BG.T("btn_to_inactive") or BG.T("btn_promote_to", pr.to))
			row.later:SetText(BG.T("btn_later"))
			if steps and Promo.CanPromote() then row.go:Enable() else row.go:Disable() end
			row:Show()
		else
			row:Hide()
		end
	end
	-- "soon due": who reaches the time in the next days (only in the promote view)
	local soon = inactMode and {} or Promo.Soon()
	if inactMode then
		win.soon:SetText("")
	elseif table.getn(soon) > 0 then
		-- only the next day: everybody who is due on the earliest day, one wrapped line of names
		local first = soon[1].left
		local names = {}
		for i = 1, table.getn(soon) do
			if soon[i].left == first then table.insert(names, WHITE .. soon[i].name .. "|r " .. GRAY .. "(" .. (soon[i].level or "?") .. ")|r") end
		end
		local head = (first == 1) and BG.T("promo_soon_day1", table.getn(names)) or BG.T("promo_soon_dayn", first, table.getn(names))
		win.soon:SetText(GOLD .. head .. "|r\n" .. table.concat(names, ", "))
	else
		win.soon:SetText(GOLD .. BG.T("promo_soon", Promo.SOON_DAYS) .. "|r\n" .. GRAY .. BG.T("promo_soon_none") .. "|r")
	end
	-- "nobody due" sits in the empty list area at the top, not at the bottom over the "due soon" block
	win.none:SetText(table.getn(shown) == 0 and (GRAY .. BG.T(inactMode and "promo_inactive_none" or "promo_none") .. "|r") or "")
	local nOnline = 0
	for i = 1, table.getn(shown) do if shown[i].online then nOnline = nOnline + 1 end end
	local cur = Promo.cur
	if win.armed then
		-- first click of a bulk button: say clearly what the second click does
		local n = (win.armed == "online") and nOnline or table.getn(shown)
		win.status:SetText(RED .. BG.T("promo_confirm_hint", n) .. "|r")
	elseif cur then
		local info = BG.roster[cur.name]
		local done = info and (cur.startIdx - info.rankIndex) or 0
		win.status:SetText(GREEN .. BG.T("promo_status", cur.name, math.abs(done), math.abs(cur.startIdx - cur.toIdx)) .. "|r")
	elseif table.getn(Promo.queue) > 0 then
		win.status:SetText(GREEN .. BG.T("promo_running") .. "|r")
	else
		win.status:SetText(Promo.lastMsg ~= "" and (GRAY .. Promo.lastMsg .. "|r") or "")
	end
	if win.armed and GetTime() - (win.armedAt or 0) >= 10 then win.armed = nil end
	local bulkKey = inactMode and "inactive" or "all"
	if win.armed == bulkKey then
		win.all:SetText(RED .. BG.T(inactMode and "btn_inactive_sure" or "btn_promote_sure", table.getn(shown)) .. "|r")
	else
		win.all:SetText(BG.T(inactMode and "btn_inactive_all" or "btn_promote_all"))
	end
	if inactMode then
		win.allOnline:Hide()
	else
		win.allOnline:Show()
		if win.armed == "online" then
			win.allOnline:SetText(RED .. BG.T("btn_promote_sure", nOnline) .. "|r")
		else
			win.allOnline:SetText(BG.T("btn_promote_online", nOnline))
		end
		if nOnline > 0 and steps and Promo.CanPromote() then win.allOnline:Enable() else win.allOnline:Disable() end
	end
	win.closeBtn:SetText(BG.T("btn_close"))
	win.twiceHint:SetText(BG.T("promo_twice_hint"))
	if table.getn(shown) > 0 and steps and Promo.CanPromote() then win.all:Enable() else win.all:Disable() end
end

function Promo.Open()
	if not win then Build() end
	-- open on the list that has something in it
	if not win:IsShown() then
		local promoList, inactList = Promo.Split(false)
		if table.getn(promoList) == 0 and table.getn(inactList) > 0 then win.view = "inactive" else win.view = "promote" end
	end
	win:Show()
	win:Raise()
	Promo.Refresh()
end

--------------------------------------------------------------------- dropdown (opens a list of choices)

local dropCounter = 0

-- b.SetItems({ { label, value }, ... }); b.SetValue(value, fallbackLabel) (no callback); onPick(value) when the user picks one.
-- More than maxRows entries: the list scrolls (mouse wheel or slider).
function BG.Dropdown(parent, x, y, w, onPick, maxRows)
	maxRows = maxRows or 12
	dropCounter = dropCounter + 1
	local id = dropCounter
	local b = BG.MakeButton(parent, "BananaGuildDrop" .. id, w, 22, "")
	b:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
	local lf = BBCreateFrame("Frame", "BananaGuildDropList" .. id, parent)
	lf:SetFrameStrata("FULLSCREEN_DIALOG")
	lf:SetWidth(w + 8)
	BG.Backdrop(lf, false, true)
	lf:SetPoint("TOPLEFT", b, "BOTTOMLEFT", -4, 2)
	lf:EnableMouseWheel(true)
	lf:Hide()
	b.list = lf
	b.items = {}
	b.offset = 0
	lf.rows = {}

	local slider = BBCreateFrame("Slider", "BananaGuildDropSlider" .. id, lf)
	slider:SetWidth(14)
	slider:SetPoint("TOPRIGHT", lf, "TOPRIGHT", -4, -4)
	slider:EnableMouse(true)
	slider:SetOrientation("VERTICAL")
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetValue(0)
	slider:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
	local thumb = slider:GetThumbTexture()
	if thumb then thumb:SetWidth(14) thumb:SetHeight(22) end
	slider:Hide()
	b.slider = slider

	local function Fill()
		local n = table.getn(b.items)
		local vis = n
		if vis > maxRows then vis = maxRows end
		local scroll = n > maxRows
		for i = 1, vis do
			local r = lf.rows[i]
			if not r then
				r = BBCreateFrame("Button", "BananaGuildDropRow" .. id .. "_" .. i, lf)
				r:SetHeight(20)
				r.bg = r:CreateTexture(nil, "BACKGROUND")
				r.bg:SetAllPoints(r)
				r.bg:SetTexture(1, 1, 1, 0)
				r.fs = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
				r.fs:SetPoint("LEFT", r, "LEFT", 8, 0)
				r:EnableMouseWheel(true)
				r:SetScript("OnMouseWheel", function() slider:SetValue(slider:GetValue() - arg1 * 3) end)
				r:SetScript("OnEnter", function() this.bg:SetTexture(1, 1, 1, 0.18) end)
				r:SetScript("OnLeave", function() this.bg:SetTexture(1, 1, 1, 0) end)
				r:SetScript("OnClick", function()
					local it = this.item
					lf:Hide()
					if it then
						b.value = it.value
						b:SetText(it.label)
						if onPick then onPick(it.value) end
					end
				end)
				lf.rows[i] = r
			end
			r.item = b.items[b.offset + i]
			r.fs:SetText(r.item and r.item.label or "")
			r:SetWidth(scroll and (w - 14) or w)
			r:ClearAllPoints()
			r:SetPoint("TOPLEFT", lf, "TOPLEFT", 4, -4 - (i - 1) * 20)
			r:Show()
		end
		for i = vis + 1, table.getn(lf.rows) do lf.rows[i]:Hide() end
		lf:SetHeight(8 + vis * 20)
		slider:SetHeight(vis * 20)
	end

	slider:SetScript("OnValueChanged", function()
		b.offset = math.floor((this:GetValue() or 0) + 0.5)
		Fill()
	end)
	lf:SetScript("OnMouseWheel", function() slider:SetValue(slider:GetValue() - arg1 * 3) end)

	function b.SetItems(items)
		b.items = items or {}
		local n = table.getn(b.items)
		b.offset = 0
		slider:SetMinMaxValues(0, math.max(0, n - maxRows))
		slider:SetValue(0)
		if n > maxRows then slider:Show() else slider:Hide() end
		Fill()
	end

	function b.SetValue(v, fallback)
		b.value = v
		b:SetText(fallback or "-")
		for i = 1, table.getn(b.items) do
			if b.items[i].value == v then b:SetText(b.items[i].label) end
		end
	end

	b:SetScript("OnClick", function()
		if lf:IsShown() then lf:Hide() return end
		local n = table.getn(b.items)
		if n == 0 then return end
		-- open with the chosen entry in view
		if n > maxRows and b.value ~= nil then
			for i = 1, n do
				if b.items[i].value == b.value then
					local off = i - 1 - math.floor(maxRows / 2)
					if off < 0 then off = 0 end
					if off > n - maxRows then off = n - maxRows end
					slider:SetValue(off)
				end
			end
		end
		lf:Show()
		lf:Raise()
	end)
	return b
end

--------------------------------------------------------------------- change rank window (one or many members, up or down)

local cw
local CROWS, CW = 8, 540

local function Ranks2()
	local ranks, n = Promo.Ranks()
	return ranks, n
end

local function BuildChange()
	cw = BBCreateFrame("Frame", "BananaGuildChangeWin", UIParent)
	cw:SetWidth(CW)
	cw:SetHeight(386)
	cw:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
	cw:SetFrameStrata("DIALOG")
	cw:EnableMouse(true)
	cw:SetMovable(true)
	cw:RegisterForDrag("LeftButton")
	cw:SetScript("OnDragStart", function() this:StartMoving() end)
	cw:SetScript("OnDragStop", function() this:StopMovingOrSizing() end)
	BG.Backdrop(cw, false, true)
	cw:SetToplevel(true)
	cw:Hide()
	local close = BBCreateFrame("Button", Name("CClose"), cw, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", cw, "TOPRIGHT", -2, -2)
	close:SetScript("OnClick", function() cw:Hide() end)
	cw.title = cw:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	cw.title:SetPoint("TOPLEFT", cw, "TOPLEFT", 16, -14)
	cw.lbl = cw:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
	cw.lbl:SetPoint("TOPLEFT", cw, "TOPLEFT", 16, -52)
	cw.drop = BG.Dropdown(cw, 90, -47, 250, function(v)
		cw.target = v
		Promo.RefreshChange()
	end)
	cw.hint = cw:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	cw.hint:SetPoint("TOPLEFT", cw, "TOPLEFT", 350, -44)
	cw.hint:SetWidth(CW - 366)
	cw.hint:SetHeight(28)
	cw.hint:SetJustifyH("LEFT")
	cw.hint:SetJustifyV("TOP")

	cw.rows = {}
	for i = 1, CROWS do
		local row = BBCreateFrame("Frame", Name("CRow"), cw)
		row:SetWidth(CW - 32)
		row:SetHeight(24)
		row:SetPoint("TOPLEFT", cw, "TOPLEFT", 16, -84 - (i - 1) * 24)
		row.chk = BBCreateFrame("CheckButton", Name("CChk"), row, "UICheckButtonTemplate")
		row.chk:SetWidth(22)
		row.chk:SetHeight(22)
		row.chk:SetPoint("LEFT", row, "LEFT", 0, 0)
		row.chk:SetScript("OnClick", function()
			local r = this:GetParent()
			if r.member then
				cw.checked[r.member] = this:GetChecked() and true or false
				Promo.RefreshChange()
			end
		end)
		row.fs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		row.fs:SetPoint("LEFT", row, "LEFT", 28, 0)
		row.fs:SetWidth(CW - 70)
		row.fs:SetJustifyH("LEFT")
		row:Hide()
		cw.rows[i] = row
	end

	cw.prev = BG.MakeButton(cw, Name("CBtn"), 28, 20, "<")
	cw.prev:SetPoint("TOPLEFT", cw, "TOPLEFT", 16, -282)
	cw.prev:SetScript("OnClick", function() cw.page = (cw.page or 1) - 1 Promo.RefreshChange() end)
	cw.next = BG.MakeButton(cw, Name("CBtn"), 28, 20, ">")
	cw.next:SetPoint("LEFT", cw.prev, "RIGHT", 4, 0)
	cw.next:SetScript("OnClick", function() cw.page = (cw.page or 1) + 1 Promo.RefreshChange() end)
	cw.pageFs = cw:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	cw.pageFs:SetPoint("LEFT", cw.next, "RIGHT", 8, 0)

	cw.confirm = BBCreateFrame("CheckButton", Name("CConfirm"), cw, "UICheckButtonTemplate")
	cw.confirm:SetWidth(24)
	cw.confirm:SetHeight(24)
	cw.confirm:SetPoint("TOPLEFT", cw, "TOPLEFT", 12, -312)
	cw.confirm:SetScript("OnClick", function() Promo.RefreshChange() end)
	cw.confirmText = BBGetGlobal(cw.confirm:GetName() .. "Text")
	cw.confirmText:SetJustifyH("LEFT")
	cw.confirmText:SetWidth(CW - 60)

	cw.go = BG.MakeButton(cw, Name("CBtn"), 190, 24, "")
	cw.go:SetPoint("BOTTOMLEFT", cw, "BOTTOMLEFT", 16, 14)
	cw.go:SetScript("OnClick", function() Promo.ApplyChange() end)
	cw.cancel = BG.MakeButton(cw, Name("CBtn"), 110, 24, "")
	cw.cancel:SetPoint("BOTTOMRIGHT", cw, "BOTTOMRIGHT", -16, 14)
	cw.cancel:SetScript("OnClick", function() cw:Hide() end)
end

-- plan of every marked member for the chosen target rank
local function Plans()
	local out = {}
	local ranks = Ranks2()
	for i = 1, table.getn(cw.names) do
		local name = cw.names[i]
		local info = BG.roster[name]
		local plan, why = nil, "chg_skip_unknown"
		if cw.target then plan, why = Promo.Plan(name, cw.target) end
		table.insert(out, { name = name, info = info, plan = plan, why = why,
			steps = (info and cw.target) and math.abs(info.rankIndex - cw.target) or 0 })
	end
	return out, ranks
end

function Promo.RefreshChange()
	if not cw or not cw:IsShown() then return end
	local plans, ranks = Plans()
	local toName = cw.target and ranks[cw.target] or "?"
	if table.getn(cw.names) == 1 then
		cw.title:SetText(GOLD .. BG.T("chg_title_one", cw.names[1]) .. "|r")
	else
		cw.title:SetText(GOLD .. BG.T("chg_title_n", table.getn(cw.names)) .. "|r")
	end
	cw.lbl:SetText(BG.T("chg_target"))
	cw.drop.SetValue(cw.target)
	local pages = math.max(1, math.ceil(table.getn(plans) / CROWS))
	if cw.page > pages then cw.page = pages end
	if cw.page < 1 then cw.page = 1 end
	local nChecked, nDown = 0, 0
	for i = 1, table.getn(plans) do
		local pl = plans[i]
		if pl.plan and cw.checked[pl.name] then
			nChecked = nChecked + 1
			if pl.plan == "down" then nDown = nDown + 1 end
		end
	end
	for i = 1, CROWS do
		local row = cw.rows[i]
		local pl = plans[(cw.page - 1) * CROWS + i]
		if pl then
			row.member = pl.name
			if pl.plan then
				local up = pl.plan == "up"
				local col = up and "|cff40ff40" or "|cffff9a40"
				row.fs:SetText(col .. BG.T(up and "chg_row_up" or "chg_row_down", pl.name, pl.info.rank, toName, pl.steps) .. "|r")
				row.chk:Enable()
				row.chk:SetChecked(cw.checked[pl.name] and 1 or nil)
			else
				row.fs:SetText(GRAY .. BG.T(pl.why, pl.name, pl.info and pl.info.rank or "?") .. "|r")
				row.chk:SetChecked(nil)
				row.chk:Disable()
			end
			row:Show()
		else
			row.member = nil
			row:Hide()
		end
	end
	if pages > 1 then
		cw.pageFs:SetText(BG.T("chg_page", cw.page, pages))
		cw.prev:Show() cw.next:Show()
	else
		cw.pageFs:SetText("")
		cw.prev:Hide() cw.next:Hide()
	end
	if nDown > 0 then
		cw.confirm:Show()
		cw.confirmText:SetText(RED .. BG.T("chg_confirm_demote", nDown) .. "|r")
		cw.hint:SetText(RED .. BG.T("chg_hint_demote") .. "|r")
	else
		cw.confirm:Hide()
		cw.confirm:SetChecked(nil)
		cw.hint:SetText("")
	end
	cw.go:SetText(BG.T("chg_apply", nChecked))
	cw.cancel:SetText(BG.T("btn_close"))
	if nChecked > 0 and (nDown == 0 or cw.confirm:GetChecked()) then cw.go:Enable() else cw.go:Disable() end
end

function Promo.ApplyChange()
	if not cw or not cw.target then return end
	local plans, ranks = Plans()
	local toName = ranks[cw.target]
	local list = {}
	local down = 0
	for i = 1, table.getn(plans) do
		local pl = plans[i]
		if pl.plan and cw.checked[pl.name] then
			table.insert(list, pl.name)
			if pl.plan == "down" then down = down + 1 end
		end
	end
	if table.getn(list) == 0 then return end
	if down > 0 and not cw.confirm:GetChecked() then return end
	if table.getn(list) > 1 then BG.Print(BG.T("chg_start", table.getn(list), toName)) end
	for i = 1, table.getn(list) do Promo.EnqueueTo(list[i], toName) end
	cw:Hide()
end

-- names: members of the roster to set to another rank
function Promo.OpenChange(names)
	local list = {}
	for i = 1, table.getn(names) do
		if BG.roster[names[i]] then table.insert(list, names[i]) end
	end
	if table.getn(list) == 0 then BG.Print(BG.T("chg_none")) return end
	local my = Promo.MyIndex()
	if not my then BG.Print(BG.T("promo_bad_ranks")) return end
	if not cw then BuildChange() end
	cw.names = list
	cw.checked = {}
	for i = 1, table.getn(list) do cw.checked[list[i]] = true end
	cw.page = 1
	cw.confirm:SetChecked(nil)
	-- the choices: every rank below my own
	local ranks, n = Ranks2()
	local items = {}
	for i = my + 1, n - 1 do
		if ranks[i] then
			local label = ranks[i]
			if table.getn(list) == 1 and BG.roster[list[1]].rankIndex == i then label = label .. " " .. BG.T("chg_current") end
			table.insert(items, { label = label, value = i })
		end
	end
	cw.drop.SetItems(items)
	-- default target: the automatic target rank, for one member never his own rank
	local want = Promo.RankIndex(BG.db.promo.to)
	if table.getn(list) == 1 then
		local cur = BG.roster[list[1]].rankIndex
		if not want or want == cur or want <= my then want = cur - 1 end
	end
	if not want or want <= my then want = (items[1] and items[1].value) or nil end
	cw.target = want
	cw:Show()
	cw:Raise()
	Promo.RefreshChange()
end

function Promo.OpenManual(name) Promo.OpenChange({ name }) end

BananaGuild.files = BananaGuild.files or {}
BananaGuild.files.Promote = true
