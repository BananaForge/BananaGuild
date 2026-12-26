--[[
  BananaGuild - Raider Check
  Counts the raids every guild member took part in and helps with two steps:
    * from the 2nd raid on (setting): a short whisper asks the member to enter the raid character in Discord
    * from the 4th raid on (setting): the member on the start rank (Member) can be promoted to Raider
  Source of the raids: the raid history of BananaLoot (BananaLoot_DB.raidHistory, written when the loot master ends a raid).
  BananaLoot itself is not touched, BananaGuild only reads the history of the player who runs both addons.
  The raids are shared between the officers (message RD), so everybody sees the same numbers.
  A raid counts only when it lasted at least 'minMinutes' (default 60). Two records that start less than one hour apart
  are the same raid (two loot masters may have recorded it) and are merged.
  Lua 5.0 / WoW 1.12: no '#', no '%', no string.match.
]]

local BG = BananaGuild
local Rdr = {}
BG.Raider = Rdr

local GOLD, WHITE, GRAY, GREEN, RED = "|cffffd100", "|cffffffff", "|cff999999", "|cff40ff40", "|cffff5555"

Rdr.outq = {}        -- messages waiting to be sent (one every 0.7 s)
Rdr.answered = {}    -- asker -> GetTime() of the last answer of anybody (so only one officer answers a pull)
Rdr.popped = {}      -- name -> time of the last whisper popup that listed him
Rdr.pendingUp = {}   -- name -> time: promoted by this addon, congratulation whisper still to send
Rdr.lastSig = nil

local SAME_RAID = 3600        -- seconds: records that start closer together are one raid
local MAX_RAIDS = 400
local POP_GAP = 7200

local function R() return BG.db.raider end

local function IsOfficer()
	return BG.Recruit and BG.Recruit.OfficerRank and BG.Recruit.OfficerRank(BG.me) and true or false
end

local function SenderOk(sender)
	return BG.db.sync.accept and BG.Recruit and BG.Recruit.OfficerRank and BG.Recruit.OfficerRank(sender)
end

--------------------------------------------------------------------- ranks

function Rdr.TargetIdx() return BG.Promo and BG.Promo.RankIndex(R().rank) end
function Rdr.FromIdx() return BG.Promo and BG.Promo.RankIndex(R().from) end

-- the settings make sense: both ranks exist and the start rank is below the target rank
function Rdr.Valid()
	local a, b = Rdr.FromIdx(), Rdr.TargetIdx()
	return a ~= nil and b ~= nil and a > b
end

--------------------------------------------------------------------- raid records

-- text that travels in the sync messages: none of the separators ; ^ ~ | may be in it
local function Clean(s)
	s = tostring(s or "")
	s = string.gsub(s, "[;^~|]", " ")
	return s
end

-- optional extra data of a raid: place (name of the raid), raised (SR+ raised), rr (raid rolls per player).
-- Existing values are only filled in or increased, never replaced. Returns true when something changed
local function MergeExtra(rec, extra)
	if not extra then return false end
	local changed = false
	if extra.place and extra.place ~= "" and (rec.place == nil or rec.place == "") then rec.place = extra.place changed = true end
	if extra.raised and extra.raised > (rec.raised or 0) then rec.raised = extra.raised changed = true end
	if extra.rr then
		rec.rr = rec.rr or {}
		for nm, v in pairs(extra.rr) do
			if (rec.rr[nm] or 0) < v then rec.rr[nm] = v changed = true end
		end
	end
	return changed
end

-- adds one loot line { ts, item, winner, pool } to a raid; false when it is there already
function Rdr.AddLoot(rec, e)
	rec.loot = rec.loot or {}
	for i = 1, table.getn(rec.loot) do
		local l = rec.loot[i]
		if l.ts == e.ts and l.winner == e.winner and l.item == e.item then return false end
	end
	table.insert(rec.loot, e)
	table.sort(rec.loot, function(a, b) return a.ts < b.ts end)
	return true
end

-- adds one raid (or merges it into the record that starts less than an hour away). Returns changed, record
function Rdr.AddRaid(t, mins, names, extra)
	local list = R().raids
	t = math.floor(t)
	mins = math.floor(mins or 0)
	for i = 1, table.getn(list) do
		local r = list[i]
		if math.abs(r.t - t) < SAME_RAID then
			local changed = false
			for nm in pairs(names) do
				if not r.n[nm] then r.n[nm] = true changed = true end
			end
			if mins > (r.d or 0) then r.d = mins changed = true end
			if t < r.t then r.t = t changed = true end
			if MergeExtra(r, extra) then changed = true end
			return changed, r
		end
	end
	local rec = { t = t, d = mins, n = {} }
	for nm in pairs(names) do rec.n[nm] = true end
	MergeExtra(rec, extra)
	table.insert(list, rec)
	table.sort(list, function(a, b) return a.t < b.t end)
	while table.getn(list) > MAX_RAIDS do table.remove(list, 1) end
	return true, rec
end

-- name -> { n = counted raids, last = time of the last one, manual = by hand }
function Rdr.Counts()
	local r = R()
	local minMin = tonumber(r.minMinutes) or 60
	local c = {}
	for i = 1, table.getn(r.raids) do
		local rec = r.raids[i]
		if (rec.d or 0) >= minMin then
			for nm in pairs(rec.n) do
				local e = c[nm]
				if not e then e = { n = 0, last = 0, manual = 0 } c[nm] = e end
				e.n = e.n + 1
				if rec.t > e.last then e.last = rec.t end
			end
		end
	end
	for nm, v in pairs(r.manual) do
		local e = c[nm]
		if not e then e = { n = 0, last = 0, manual = 0 } c[nm] = e end
		e.n = e.n + v
		e.manual = v
	end
	return c
end

function Rdr.Count(name)
	local e = Rdr.Counts()[name]
	return e and e.n or 0
end

-- does the raid count (long enough)?
function Rdr.Counts1(rec)
	return (rec.d or 0) >= (tonumber(R().minMinutes) or 60)
end

-- all raid records, newest first (the tab "Raids")
function Rdr.RaidsNewestFirst()
	local out = {}
	local list = R().raids
	for i = table.getn(list), 1, -1 do table.insert(out, list[i]) end
	return out
end

-- everybody who was ever in a recorded raid: name -> { n = counted raids, short = raids that were too short, last, first, manual }
function Rdr.PlayerStats()
	local out = {}
	local counts = Rdr.Counts()
	local list = R().raids
	for i = 1, table.getn(list) do
		local rec = list[i]
		for nm in pairs(rec.n) do
			local e = out[nm]
			if not e then e = { n = 0, short = 0, last = 0, first = 0, manual = 0 } out[nm] = e end
			if not Rdr.Counts1(rec) then e.short = e.short + 1 end
			if rec.t > e.last then e.last = rec.t end
			if e.first == 0 or rec.t < e.first then e.first = rec.t end
		end
	end
	for nm, e in pairs(out) do
		local c = counts[nm]
		e.n = c and c.n or 0
		e.manual = c and c.manual or 0
	end
	return out
end

-- time of a BananaLoot log line (ts, or the text "dd.mm.yyyy hh:mm")
local function LogTime(e)
	if e.ts then return e.ts end
	if not e.time then return nil end
	local _, _, d, m, y, h, mi = string.find(e.time, "^(%d+)%.(%d+)%.(%d+) (%d+):(%d+)$")
	if not d then return nil end
	local ok, t = pcall(time, { year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = tonumber(h), min = tonumber(mi) })
	if ok and type(t) == "number" then return t end
	return nil
end

-- name of the raid: stored with the raid since BananaLoot 3.76, else the setup name of the raid key
local function PlaceOf(rec)
	if type(rec.raidName) == "string" and rec.raidName ~= "" then return Clean(rec.raidName) end
	if rec.raidKey and BananaLoot and BananaLoot.GetSetupRaidName then
		local ok, nm = pcall(BananaLoot.GetSetupRaidName, BananaLoot, rec.raidKey)
		if ok and type(nm) == "string" and nm ~= "" then return Clean(nm) end
	end
	return nil
end

-- raids of BananaLoot (BananaLoot_DB.raidHistory + the loot log) -> our records. Returns the number of new / changed raids
function Rdr.ImportLoot()
	local h = BananaLoot_DB and BananaLoot_DB.raidHistory
	if type(h) ~= "table" then return 0 end
	local log = BananaLoot_DB.log
	if type(log) ~= "table" then log = {} end
	local added = 0
	local isOff = IsOfficer()
	for i = 1, table.getn(h) do
		local rec = h[i]
		if type(rec) == "table" and rec.startTime and type(rec.attendees) == "table" then
			local secs = tonumber(rec.duration)
			if not secs or secs <= 0 then secs = (tonumber(rec.endTime) or rec.startTime) - rec.startTime end
			local set = {}
			for j = 1, table.getn(rec.attendees) do
				local nm = BG.NormName(rec.attendees[j])
				if nm ~= "" then set[nm] = true end
			end
			local extra = { place = PlaceOf(rec), raised = tonumber(rec.raisedCount) or 0 }
			if type(rec.rr) == "table" then
				extra.rr = {}
				for nm, v in pairs(rec.rr) do
					if tonumber(v) and tonumber(v) > 0 then extra.rr[BG.NormName(nm)] = tonumber(v) end
				end
			end
			local changed, r = Rdr.AddRaid(rec.startTime, secs / 60, set, extra)
			-- the awards of the loot log that fall into the raid
			local endT = tonumber(rec.endTime) or (rec.startTime + secs)
			for k = 1, table.getn(log) do
				local e = log[k]
				local ts = type(e) == "table" and e.winner and LogTime(e)
				if ts and ts >= rec.startTime - 60 and ts <= endT + 60 then
					if Rdr.AddLoot(r, { ts = ts, item = Clean(e.item), winner = BG.NormName(e.winner), pool = Clean(e.pool or "SR") }) then
						changed = true
					end
				end
			end
			if changed then
				added = added + 1
				if isOff then Rdr.Queue(r) end
			end
		end
	end
	return added
end

--------------------------------------------------------------------- raids without a BananaLoot raid session ("Raid nachtragen")
-- Loot that was awarded while no raid was running in BananaLoot ("Raid starten" / "Raid beenden" were not used) is in the loot
-- log but in no raid record. The awards are grouped into evenings (up to 90 minutes between two awards); an evening that is
-- not covered by a recorded raid can be added by an officer: the place comes from the prepared raid of BananaLoot, the
-- participants are the winners and the players with a reservation, the officer adds and removes names before it is saved.

local EVENING_GAP = 5400
local EVENING_MIN_LOOT = 3

local function PreparedFor(first)
	local list = BananaLoot_DB and BananaLoot_DB.preparedRaids
	if type(list) ~= "table" then return nil end
	local best
	for _, pr in pairs(list) do
		if type(pr) == "table" and tonumber(pr.created) and pr.created <= first + 3600 and first - pr.created < 86400 then
			if not best or pr.created > best.created then best = pr end
		end
	end
	return best
end

-- "Zul'Gurub 17.12.26" -> "Zul'Gurub"
local function PlaceName(pr)
	if not pr or type(pr.name) ~= "string" then return nil end
	local n = string.gsub(pr.name, "%s+%d+%.%d+%.%d+$", "")
	n = Clean(n)
	if n == "" then return nil end
	return n
end

local function Covered(first, last)
	local list = R().raids
	for i = 1, table.getn(list) do
		local r = list[i]
		local rs, re = r.t, r.t + (r.d or 0) * 60
		if first <= re + 3600 and last >= rs - 3600 then return true end
	end
	return false
end

-- evenings of the loot log that belong to no raid, newest first: { first, last, loot = { {ts,item,winner,pool} }, place, n }
function Rdr.LootEvenings()
	local log = BananaLoot_DB and BananaLoot_DB.log
	if type(log) ~= "table" then return {} end
	local items = {}
	for k = 1, table.getn(log) do
		local e = log[k]
		local ts = type(e) == "table" and e.winner and LogTime(e)
		if ts then table.insert(items, { ts = ts, item = Clean(e.item), winner = BG.NormName(e.winner), pool = Clean(e.pool or "SR") }) end
	end
	table.sort(items, function(a, b) return a.ts < b.ts end)
	local groups, cur = {}, nil
	for i = 1, table.getn(items) do
		local it = items[i]
		if not cur or it.ts - cur.last > EVENING_GAP then
			cur = { first = it.ts, last = it.ts, loot = {} }
			table.insert(groups, cur)
		end
		table.insert(cur.loot, it)
		cur.last = it.ts
	end
	local out = {}
	local ignored = R().ignored or {}
	for i = table.getn(groups), 1, -1 do
		local g = groups[i]
		if table.getn(g.loot) >= EVENING_MIN_LOOT and not ignored[g.first] and not Covered(g.first, g.last) then
			g.place = PlaceName(PreparedFor(g.first))
			g.n = table.getn(g.loot)
			table.insert(out, g)
		end
	end
	return out
end

-- names that probably took part: { { name, why, on } }. why: win | reserved | me | raid
function Rdr.EveningCandidates(g)
	local out, seen = {}, {}
	local function Add(nm, why, on)
		nm = BG.NormName(nm or "")
		if nm == "" or seen[nm] then return end
		seen[nm] = true
		table.insert(out, { name = nm, why = why, on = on })
	end
	for i = 1, table.getn(g.loot) do Add(g.loot[i].winner, "win", true) end
	if BG.me and BG.me ~= "" then Add(BG.me, "me", true) end
	-- everybody who reserved an item (SR) for the prepared raid of this evening took part: the live data of the selected raid
	-- (session), the saved state of a raid that is not selected (snap) and the SR list that came in with the raid code (sr)
	local pr = PreparedFor(g.first)
	local function FromState(st)
		if type(st) ~= "table" then return end
		if type(st.playerReservedItems) == "table" then
			for nm in pairs(st.playerReservedItems) do Add(nm, "reserved", true) end
		end
		if type(st.reservations) == "table" then
			for _, res in pairs(st.reservations) do
				if type(res) == "table" and type(res.players) == "table" then
					for nm in pairs(res.players) do Add(nm, "reserved", true) end
				end
			end
		end
	end
	if pr then
		if type(pr.sr) == "table" then
			for nm in pairs(pr.sr) do Add(nm, "reserved", true) end
		end
		FromState(pr.snap)
		if BananaLoot_DB and BananaLoot_DB.selectedPreparedRaid == pr.id then FromState(BananaLoot_DB.session) end
	end
	-- the group the officer stands in right now (evening that just happened)
	if GetNumRaidMembers and GetRaidRosterInfo and time() - g.last < 6 * 3600 then
		for i = 1, GetNumRaidMembers() or 0 do
			local nm = GetRaidRosterInfo(i)
			if nm then Add(nm, "raid", true) end
		end
	end
	table.sort(out, function(a, b) return a.name < b.name end)
	return out
end

-- writes the evening as a raid record (and the loot of the evening); names = set of participants. Returns the record
function Rdr.AddEvening(g, names, place)
	local start = g.first - 900
	local mins = (g.last + 300 - start) / 60
	local _, rec = Rdr.AddRaid(start, mins, names, { place = Clean(place or "") })
	for i = 1, table.getn(g.loot) do Rdr.AddLoot(rec, g.loot[i]) end
	rec.fromLog = true
	if IsOfficer() then Rdr.Queue(rec) end
	Rdr.Refresh()
	return rec
end

function Rdr.IsOfficer() return IsOfficer() end

function Rdr.IgnoreEvening(g)
	local r = R()
	r.ignored = r.ignored or {}
	r.ignored[g.first] = true
end

local function LootSig()
	local h = BananaLoot_DB and BananaLoot_DB.raidHistory
	if type(h) ~= "table" then return "none" end
	local n = table.getn(h)
	local last = h[n]
	local log = BananaLoot_DB.log
	return n .. ":" .. tostring(last and last.startTime or 0) .. ":" .. tostring(last and last.endTime or 0) .. ":" .. (type(log) == "table" and table.getn(log) or 0)
end

function Rdr.CheckLoot(force)
	local sig = LootSig()
	if not force and sig == Rdr.lastSig then return 0 end
	Rdr.lastSig = sig
	local n = Rdr.ImportLoot()
	if n > 0 then Rdr.Refresh() end
	return n
end

--------------------------------------------------------------------- sync between the officers

local function Chunks(rec)
	local out, cur = {}, ""
	for nm in pairs(rec.n) do
		if cur ~= "" and string.len(cur) + string.len(nm) + 1 > 190 then
			table.insert(out, cur)
			cur = ""
		end
		if cur == "" then cur = nm else cur = cur .. "," .. nm end
	end
	if cur ~= "" then table.insert(out, cur) end
	return out
end

-- a whole raid in messages: RD;start;minutes;name,name,...   (names)
--                            RM;start;minutes;raised;place   (SR+ raised, name of the raid)
--                            RL;start;ts~winner~pool~item^ts~...   (loot, several per message)
--                            RR;start;name:count,name:count   (raid rolls)
function Rdr.Queue(rec)
	local ch = Chunks(rec)
	for i = 1, table.getn(ch) do
		table.insert(Rdr.outq, { "RD", rec.t, rec.d or 0, ch[i] })
	end
	table.insert(Rdr.outq, { "RM", rec.t, rec.d or 0, tonumber(rec.raised) or 0, Clean(rec.place or "") })
	local cur = ""
	for i = 1, table.getn(rec.loot or {}) do
		local l = rec.loot[i]
		local part = l.ts .. "~" .. Clean(l.winner) .. "~" .. Clean(l.pool) .. "~" .. Clean(l.item)
		if cur ~= "" and string.len(cur) + string.len(part) + 1 > 190 then
			table.insert(Rdr.outq, { "RL", rec.t, cur })
			cur = ""
		end
		if cur == "" then cur = part else cur = cur .. "^" .. part end
	end
	if cur ~= "" then table.insert(Rdr.outq, { "RL", rec.t, cur }) end
	cur = ""
	for nm, v in pairs(rec.rr or {}) do
		local part = nm .. ":" .. v
		if cur ~= "" and string.len(cur) + string.len(part) + 1 > 190 then
			table.insert(Rdr.outq, { "RR", rec.t, cur })
			cur = ""
		end
		if cur == "" then cur = part else cur = cur .. "," .. part end
	end
	if cur ~= "" then table.insert(Rdr.outq, { "RR", rec.t, cur }) end
end

local function QueueHinted(names)
	local cur = ""
	for _, nm in ipairs(names) do
		if cur ~= "" and string.len(cur) + string.len(nm) + 1 > 190 then
			table.insert(Rdr.outq, { "RH", cur })
			cur = ""
		end
		if cur == "" then cur = nm else cur = cur .. "," .. nm end
	end
	if cur ~= "" then table.insert(Rdr.outq, { "RH", cur }) end
end

BG.OnLogin(function()
	BG.Ticker("raiderq", 0.6, function()
		local m = table.remove(Rdr.outq, 1)
		if m then BG.Send(m[1], m[2], m[3], m[4], m[5]) end
	end)
end)

BG.OnComm("RD", function(sender, p)
	if not SenderOk(sender) then return end
	local t, d, names = tonumber(p[1]), tonumber(p[2]), p[3]
	if not t or not names or names == "" then return end
	local set = {}
	for _, nm in ipairs(BG.SplitBy(names, ",")) do
		nm = BG.NormName(nm)
		if nm ~= "" then set[nm] = true end
	end
	local changed = Rdr.AddRaid(t, d or 0, set)
	if changed then Rdr.Refresh() end
end)

BG.OnComm("RM", function(sender, p)
	if not SenderOk(sender) then return end
	local t = tonumber(p[1])
	if not t then return end
	local changed = Rdr.AddRaid(t, tonumber(p[2]) or 0, {}, { place = p[4], raised = tonumber(p[3]) or 0 })
	if changed then Rdr.Refresh() end
end)

BG.OnComm("RL", function(sender, p)
	if not SenderOk(sender) or not p[2] or p[2] == "" then return end
	local t = tonumber(p[1])
	if not t then return end
	local _, rec = Rdr.AddRaid(t, 0, {})
	local changed = false
	for _, part in ipairs(BG.SplitBy(p[2], "^")) do
		local f = BG.SplitBy(part, "~")
		local ts = tonumber(f[1])
		if ts and f[2] and f[2] ~= "" and f[4] then
			if Rdr.AddLoot(rec, { ts = ts, winner = BG.NormName(f[2]), pool = f[3] or "", item = f[4] }) then changed = true end
		end
	end
	if changed then Rdr.Refresh() end
end)

BG.OnComm("RR", function(sender, p)
	if not SenderOk(sender) or not p[2] or p[2] == "" then return end
	local t = tonumber(p[1])
	if not t then return end
	local rr = {}
	for _, part in ipairs(BG.SplitBy(p[2], ",")) do
		local _, _, nm, v = string.find(part, "^(.-):(%d+)$")
		if nm and nm ~= "" then rr[BG.NormName(nm)] = tonumber(v) end
	end
	local changed = Rdr.AddRaid(t, 0, {}, { rr = rr })
	if changed then Rdr.Refresh() end
end)

BG.OnComm("RH", function(sender, p)
	if not SenderOk(sender) or not p[1] then return end
	local h = R().hinted
	for _, nm in ipairs(BG.SplitBy(p[1], ",")) do
		nm = BG.NormName(nm)
		if nm ~= "" and not h[nm] then h[nm] = time() end
	end
	Rdr.Refresh()
end)

BG.OnComm("RA", function(sender, p)
	Rdr.answered[p[1] or ""] = GetTime()
end)

-- pull: "RQ;<newest raid I know>" (0 = send everything). One officer answers, the others stay quiet.
BG.OnComm("RQ", function(sender, p)
	if not IsOfficer() or not SenderOk(sender) then return end
	local since = tonumber(p[1]) or 0
	BG.After(2 + math.random() * 8, function()
		local a = Rdr.answered[sender]
		if a and GetTime() - a < 40 then return end
		Rdr.answered[sender] = GetTime()
		BG.Send("RA", sender)
		local list = R().raids
		for i = 1, table.getn(list) do
			if list[i].t > since then Rdr.Queue(list[i]) end
		end
		local names = {}
		for nm in pairs(R().hinted) do table.insert(names, nm) end
		QueueHinted(names)
	end)
end)

function Rdr.Pull()
	if not IsOfficer() then return end
	local list = R().raids
	local n = table.getn(list)
	local since = (n > 0) and list[n].t or 0
	BG.Send("RQ", since)
end

--------------------------------------------------------------------- who is due

local function RosterRows(minRaids, onlyRank, belowRank, onlineOnly, skipHinted)
	local out = {}
	local counts = Rdr.Counts()
	local r = R()
	local inactive = BG.db.inactive and BG.db.inactive.rank
	local tIdx = Rdr.TargetIdx()
	for name, info in pairs(BG.roster) do
		local e = counts[name]
		local n = e and e.n or 0
		local ok = n >= minRaids and name ~= BG.me
		if ok and onlyRank and info.rank ~= onlyRank then ok = false end
		if ok and belowRank and not (tIdx and info.rankIndex > tIdx) then ok = false end
		if ok and belowRank and inactive and info.rank == inactive then ok = false end
		if ok and onlineOnly and not info.online then ok = false end
		if ok and skipHinted and r.hinted[name] then ok = false end
		if ok and BG.Promo and BG.Promo.IsBusy(name) then ok = false end
		if ok then
			table.insert(out, { name = name, n = n, last = e and e.last or 0, manual = e and e.manual or 0,
				rank = info.rank, level = info.level, online = info.online, class = info.class, ckey = info.ckey,
				off = info.offlineDays })
		end
	end
	table.sort(out, function(a, b)
		if (a.online and true or false) ~= (b.online and true or false) then return a.online and true or false end
		if a.n ~= b.n then return a.n > b.n end
		return a.name < b.name
	end)
	return out
end

-- members on the start rank with enough raids: can be promoted to the target rank
function Rdr.PromoteList()
	if not Rdr.Valid() then return {} end
	return RosterRows(tonumber(R().minRaids) or 4, R().from, false, false, false)
end

-- members below the target rank with enough raids that were not told yet (onlineOnly: only those who can be whispered now)
function Rdr.HintList(onlineOnly)
	if not Rdr.Valid() then return {} end
	return RosterRows(tonumber(R().hintRaids) or 2, nil, true, onlineOnly, true)
end

--------------------------------------------------------------------- whispers

local function Vars(name, n)
	return { name = name, raids = n }
end

-- whisper to one member (text "raiderHint"); marks him as told and tells the other officers
function Rdr.WhisperOne(name)
	local r = R()
	if r.hinted[name] then return false end
	local line = BG.PickVariant("raiderHint")
	if not line then BG.Print(BG.T("rdr_no_text")) return false end
	BG.SendChat(BG.Fill(line, Vars(name, Rdr.Count(name))), "WHISPER", name)
	r.hinted[name] = time()
	BG.Send("RH", name)
	return true
end

-- everybody on the list who is online right now, one whisper every 1.5 seconds
function Rdr.WhisperAll()
	local list = Rdr.HintList(true)
	if table.getn(list) == 0 then BG.Print(BG.T("rdr_nobody")) return 0 end
	for i = 1, table.getn(list) do
		local nm = list[i].name
		BG.After((i - 1) * 1.5, function()
			local info = BG.roster[nm]
			if info and info.online then
				Rdr.WhisperOne(nm)
				Rdr.Refresh()
			end
		end)
	end
	BG.Print(BG.T("rdr_whispering", table.getn(list)))
	return table.getn(list)
end

function Rdr.Promote(name)
	local r = R()
	if not Rdr.Valid() then BG.Print(BG.T("rdr_bad_ranks")) return end
	if BG.Promo.EnqueueTo(name, r.rank) then
		if r.upWhisper then Rdr.pendingUp[name] = time() end
		Rdr.Refresh()
	end
end

function Rdr.PromoteAll(names)
	for i = 1, table.getn(names) do Rdr.Promote(names[i]) end
end

-- after the promotion has gone through: the short congratulation (only when switched on)
function Rdr.OnRoster()
	for name, t in pairs(Rdr.pendingUp) do
		local info = BG.roster[name]
		if time() - t > 600 then
			Rdr.pendingUp[name] = nil
		elseif info and info.rank == R().rank then
			Rdr.pendingUp[name] = nil
			local line = BG.PickVariant("raiderUp")
			if line then BG.SendChat(BG.Fill(line, Vars(name, Rdr.Count(name))), "WHISPER", name) end
		end
	end
	Rdr.Refresh()
end

--------------------------------------------------------------------- popups

local function NameList(list, max)
	local t = {}
	for i = 1, table.getn(list) do
		if i > max then table.insert(t, GRAY .. "+" .. (table.getn(list) - max) .. "|r") break end
		table.insert(t, WHITE .. list[i].name .. "|r " .. GRAY .. "(" .. list[i].n .. ")|r")
	end
	return table.concat(t, ", ")
end

function Rdr.Check()
	local r = R()
	if not r.enabled or not IsInGuild or not IsInGuild() then return end
	if (BG.Roster and BG.Roster.scans or 0) == 0 or not Rdr.Valid() then return end
	local now = time()
	-- 1. whisper: everybody who is online, has enough raids and was not told yet. Nobody to whisper -> no popup at all
	if r.hintWhisper and IsOfficer() then
		local list = Rdr.HintList(true)
		local fresh = {}
		for i = 1, table.getn(list) do
			local nm = list[i].name
			if not Rdr.popped[nm] or now - Rdr.popped[nm] > POP_GAP then table.insert(fresh, list[i]) end
		end
		if table.getn(fresh) > 0 then
			for i = 1, table.getn(fresh) do Rdr.popped[fresh[i].name] = now end
			BG.Popup.Push({
				type = "promo", defer = true, big = true, key = "raiderhint",
				title = BG.T("rdr_pop_hint_title"),
				body = BG.T("rdr_pop_hint_body", table.getn(fresh), NameList(fresh, 6), r.hintRaids),
				buttons = {
					{ text = BG.T("rdr_btn_whisper_all"), tip = BG.T("rdr_tip_whisper_all"), fn = function() Rdr.WhisperAll() end },
					{ text = BG.T("rdr_btn_open"), fn = function() Rdr.Open("hint") end },
					{ text = BG.T("btn_later"), fn = function() end },
				},
			})
		end
	end
	-- 2. promotion: once per day, only for those who may promote
	if BG.Promo and BG.Promo.CanPromote() and r.day ~= BG.Today() then
		local list = Rdr.PromoteList()
		if table.getn(list) > 0 then
			r.day = BG.Today()
			BG.Popup.Push({
				type = "promo", defer = true, big = true, key = "raiderpromo",
				title = BG.T("rdr_pop_up_title"),
				body = BG.T("rdr_pop_up_body", table.getn(list), NameList(list, 6), r.minRaids, r.rank),
				buttons = {
					{ text = BG.T("rdr_btn_open"), fn = function() Rdr.Open("promote") end },
					{ text = BG.T("btn_later"), fn = function() end },
				},
			})
		end
	end
end

BG.OnLogin(function()
	-- the raid history of BananaLoot is read once after the login and again whenever it changes
	BG.After(25, function() Rdr.CheckLoot(true) end)
	BG.Ticker("raiderloot", 60, function() Rdr.CheckLoot(false) end)
	BG.After(55 + math.random() * 10, function() Rdr.Pull() end)
	BG.After(70, function() Rdr.Check() end)
	BG.Ticker("raidercheck", 120, function() Rdr.Check() end)
end)

--------------------------------------------------------------------- test character

-- sets the raids of a member to n (by hand, only on this computer). 0 = delete (and allow the whisper again)
function Rdr.SetTest(name, n)
	name = BG.NormName(name)
	if name == "" then return end
	local r = R()
	if n <= 0 then
		r.manual[name] = nil
		r.hinted[name] = nil
		Rdr.popped[name] = nil
		BG.Print(BG.T("rdr_test_reset", name))
	else
		r.manual[name] = nil
		local auto = Rdr.Count(name)
		r.manual[name] = math.max(0, n - auto)
		Rdr.popped[name] = nil
		BG.Print(BG.T("rdr_test_set", name, Rdr.Count(name)))
	end
	Rdr.Refresh()
end

function Rdr.TestStatus()
	local name = R().testChar
	local info = BG.roster[name]
	if not info then return RED .. BG.T("rdr_test_missing", name) .. "|r" end
	local e = Rdr.Counts()[name]
	return BG.T("rdr_test_status", name, info.rank or "?", e and e.n or 0, e and e.manual or 0,
		info.online and (GREEN .. BG.T("promo_online_now") .. "|r") or (GRAY .. "offline|r"),
		R().hinted[name] and BG.T("rdr_told_yes") or BG.T("rdr_told_no"))
end

--------------------------------------------------------------------- window

local W, ROWS, ROWH, LISTY = 640, 7, 44, -78
local win
local counter = 0

local function Name(prefix)
	counter = counter + 1
	return "BananaGuildRaider" .. prefix .. counter
end

local function Check(parent, x, y, textKey, get, set)
	local name = Name("Chk")
	local c = BBCreateFrame("CheckButton", name, parent, "UICheckButtonTemplate")
	c:SetWidth(24)
	c:SetHeight(24)
	c:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
	local fs = BBGetGlobal(name .. "Text")
	fs:SetJustifyH("LEFT")
	fs:SetWidth(520)
	fs:SetText(BG.T(textKey))
	c.get = get
	c:SetScript("OnClick", function() set(this:GetChecked() and true or false) Rdr.Refresh() end)
	table.insert(win.set.checks, c)
	return c
end

local function Edit(parent, x, y, w, get, set, maxl)
	local e = BBCreateFrame("EditBox", Name("Edit"), parent, "InputBoxTemplate")
	e:SetWidth(w)
	e:SetHeight(20)
	e:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
	e:SetAutoFocus(false)
	if maxl then e:SetMaxLetters(maxl) end
	e.get = get
	e:SetScript("OnTextChanged", function()
		if this.loading then return end
		set(this:GetText())
	end)
	e:SetScript("OnEscapePressed", function() this:ClearFocus() end)
	e:SetScript("OnEnterPressed", function() this:ClearFocus() end)
	table.insert(win.set.edits, e)
	return e
end

local function Text(parent, x, y, w, font)
	local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
	fs:SetWidth(w)
	fs:SetJustifyH("LEFT")
	return fs
end

local function CycleRank(field)
	local ranks, n = BG.Promo.Ranks()
	if n == 0 then return end
	local cur = BG.Promo.RankIndex(R()[field]) or -1
	local nxt = cur + 1
	if nxt >= n then nxt = 0 end
	R()[field] = ranks[nxt] or R()[field]
	Rdr.Refresh()
end

local function Num(key, minv)
	return function(txt)
		local n = tonumber(txt)
		if n then
			if n < minv then n = minv end
			R()[key] = n
		end
	end
end

local function Build()
	win = BBCreateFrame("Frame", "BananaGuildRaiderWin", UIParent)
	win:SetWidth(W)
	win:SetHeight(LISTY * -1 + ROWS * ROWH + 110)
	win:SetPoint("CENTER", UIParent, "CENTER", 0, 70)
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
	win.tabs = {}
	local tabX = 170
	local defs = { { "promote", 170 }, { "hint", 170 }, { "settings", 120 } }
	for i = 1, table.getn(defs) do
		local v = defs[i][1] -- local per iteration (Lua 5.0 closures share the loop variable)
		local b = BG.MakeButton(win, Name("Tab"), defs[i][2], 22, "")
		b:SetPoint("TOPLEFT", win, "TOPLEFT", tabX, -12)
		b:SetScript("OnClick", function() Rdr.SetView(v) end)
		tabX = tabX + defs[i][2] + 4
		win.tabs[v] = b
	end
	win.body = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	win.body:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -42)
	win.body:SetWidth(W - 32)
	win.body:SetHeight(30)
	win.body:SetJustifyH("LEFT")
	win.body:SetJustifyV("TOP")

	-- list view
	win.list = BBCreateFrame("Frame", Name("List"), win)
	win.list:SetAllPoints(win)
	win.rows = {}
	local ROWW = W - 32 - 20
	for i = 1, ROWS do
		local row = BBCreateFrame("Frame", Name("Row"), win.list)
		row:SetWidth(ROWW)
		row:SetHeight(ROWH - 4)
		row:SetPoint("TOPLEFT", win, "TOPLEFT", 16, LISTY - (i - 1) * ROWH)
		BG.Backdrop(row, false)
		row:EnableMouseWheel(true)
		row:SetScript("OnMouseWheel", function() Rdr.Scroll(-arg1) end)
		row.name = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		row.name:SetPoint("TOPLEFT", row, "TOPLEFT", 10, -6)
		row.name:SetWidth(170)
		row.name:SetJustifyH("LEFT")
		row.count = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		row.count:SetPoint("TOPLEFT", row, "TOPLEFT", 186, -8)
		row.count:SetWidth(150)
		row.count:SetJustifyH("LEFT")
		row.info = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
		row.info:SetPoint("TOPLEFT", row, "TOPLEFT", 10, -24)
		row.info:SetWidth(ROWW - 170)
		row.info:SetJustifyH("LEFT")
		row.go = BG.MakeButton(row, Name("Btn"), 150, 22, "")
		row.go:SetPoint("RIGHT", row, "RIGHT", -6, 0)
		row.go:SetScript("OnClick", function()
			local item = this:GetParent().item
			if not item then return end
			if win.view == "hint" then
				if BG.roster[item.name] and BG.roster[item.name].online then Rdr.WhisperOne(item.name) end
			else
				Rdr.Promote(item.name)
			end
			Rdr.Refresh()
		end)
		row:Hide()
		win.rows[i] = row
	end
	win.offset = 0
	win.slider = BBCreateFrame("Slider", Name("Slider"), win.list)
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
		Rdr.Refresh()
	end)
	win.slider:Hide()
	win:EnableMouseWheel(true)
	win:SetScript("OnMouseWheel", function() Rdr.Scroll(-arg1) end)
	win.none = win.list:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	win.none:SetPoint("TOPLEFT", win, "TOPLEFT", 18, LISTY - 8)
	win.none:SetWidth(W - 36)
	win.none:SetJustifyH("LEFT")

	win.status = win:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	win.status:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 18, 46)
	win.status:SetWidth(W - 36)
	win.status:SetJustifyH("LEFT")
	win.bulk = BG.MakeButton(win, Name("Btn"), 220, 24, "")
	win.bulk:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -112, 14)
	win.bulk:SetScript("OnClick", function() Rdr.Bulk() end)
	win.closeBtn = BG.MakeButton(win, Name("Btn"), 90, 24, "")
	win.closeBtn:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -16, 14)
	win.closeBtn:SetScript("OnClick", function() win:Hide() end)

	-- settings view
	local s = BBCreateFrame("Frame", Name("Set"), win)
	s:SetAllPoints(win)
	s.checks, s.edits = {}, {}
	win.set = s
	Check(s, 12, -78, "rdr_set_enabled", function() return R().enabled end, function(v) R().enabled = v end)
	Check(s, 12, -102, "rdr_set_hint", function() return R().hintWhisper end, function(v) R().hintWhisper = v end)
	Check(s, 12, -126, "rdr_set_up", function() return R().upWhisper end, function(v) R().upWhisper = v end)
	s.l1 = Text(s, 18, -160, 260, "GameFontHighlight")
	s.e1 = Edit(s, 290, -156, 40, function() return R().hintRaids end, Num("hintRaids", 1), 3)
	s.l2 = Text(s, 18, -186, 260, "GameFontHighlight")
	s.e2 = Edit(s, 290, -182, 40, function() return R().minRaids end, Num("minRaids", 1), 3)
	s.l3 = Text(s, 18, -212, 260, "GameFontHighlight")
	s.e3 = Edit(s, 290, -208, 40, function() return R().minMinutes end, Num("minMinutes", 0), 4)
	s.l4 = Text(s, 18, -238, 120, "GameFontHighlight")
	s.fromBtn = BG.MakeButton(s, Name("Btn"), 150, 22, "")
	s.fromBtn:SetPoint("TOPLEFT", s, "TOPLEFT", 140, -234)
	s.fromBtn:SetScript("OnClick", function() CycleRank("from") end)
	s.l5 = Text(s, 320, -238, 110, "GameFontHighlight")
	s.toBtn = BG.MakeButton(s, Name("Btn"), 150, 22, "")
	s.toBtn:SetPoint("TOPLEFT", s, "TOPLEFT", 440, -234)
	s.toBtn:SetScript("OnClick", function() CycleRank("rank") end)
	s.hint = Text(s, 18, -266, W - 36, "GameFontNormalSmall")
	-- test character
	s.tHead = Text(s, 18, -296, W - 36, "GameFontNormal")
	s.tDesc = Text(s, 18, -314, W - 36, "GameFontDisableSmall")
	s.tDesc:SetHeight(26)
	s.tName = Edit(s, 22, -346, 150, function() return R().testChar end, function(t)
		local n = BG.NormName(t)
		if n ~= "" then R().testChar = n end
	end, 24)
	s.t2 = BG.MakeButton(s, Name("Btn"), 130, 22, "")
	s.t2:SetPoint("TOPLEFT", s, "TOPLEFT", 190, -345)
	s.t2:SetScript("OnClick", function() Rdr.SetTest(R().testChar, tonumber(R().hintRaids) or 2) end)
	s.t4 = BG.MakeButton(s, Name("Btn"), 130, 22, "")
	s.t4:SetPoint("LEFT", s.t2, "RIGHT", 4, 0)
	s.t4:SetScript("OnClick", function() Rdr.SetTest(R().testChar, tonumber(R().minRaids) or 4) end)
	s.t0 = BG.MakeButton(s, Name("Btn"), 130, 22, "")
	s.t0:SetPoint("LEFT", s.t4, "RIGHT", 4, 0)
	s.t0:SetScript("OnClick", function() Rdr.SetTest(R().testChar, 0) end)
	s.tStatus = Text(s, 18, -376, W - 36, "GameFontHighlightSmall")

	win.elapsed = 0
	win:SetScript("OnUpdate", function()
		this.elapsed = this.elapsed + arg1
		if this.elapsed < 1 then return end
		this.elapsed = 0
		Rdr.Refresh()
	end)
end

function Rdr.SetView(v)
	if not win then return end
	win.view = v
	win.offset = 0
	Rdr.Refresh()
end

function Rdr.Scroll(d)
	if not win or not win.slider or win.view == "settings" then return end
	win.slider:SetValue(win.slider:GetValue() + d * 2)
end

-- the button at the bottom: "whisper everybody who is online" / "promote everybody" (needs a second click)
function Rdr.Bulk()
	if not win then return end
	if win.view == "hint" then
		Rdr.WhisperAll()
	elseif win.view == "promote" then
		local names = {}
		for i = 1, table.getn(win.shown or {}) do table.insert(names, win.shown[i].name) end
		if win.armed and GetTime() - (win.armedAt or 0) < 10 then
			win.armed = nil
			Rdr.PromoteAll(names)
		else
			win.armed = true
			win.armedAt = GetTime()
		end
	end
	Rdr.Refresh()
end

local function LastText(t)
	if not t or t <= 0 then return "-" end
	return date("%d.%m.", t)
end

function Rdr.Refresh()
	if BG.UI and BG.UI.UpdateRaiderButton then BG.UI.UpdateRaiderButton() end
	if BG.UI and BG.UI.Refresh then BG.UI.Refresh("raids") end
	if not win or not win:IsShown() then return end
	local r = R()
	win.title:SetText(GOLD .. BG.T("rdr_title") .. "|r")
	local promoList, hintList = Rdr.PromoteList(), Rdr.HintList(false)
	win.tabs.promote:SetText(BG.T("rdr_tab_promote", table.getn(promoList)))
	win.tabs.hint:SetText(BG.T("rdr_tab_hint", table.getn(hintList)))
	win.tabs.settings:SetText(BG.T("rdr_tab_settings"))
	for v, b in pairs(win.tabs) do
		local f = b:GetFontString()
		if f then if v == win.view then f:SetTextColor(1, 0.82, 0) else f:SetTextColor(1, 1, 1) end end
	end
	win.closeBtn:SetText(BG.T("btn_close"))
	if win.view == "settings" then
		win.list:Hide()
		win.set:Show()
		win.bulk:Hide()
		win.status:SetText("")
		win.body:SetText(BG.T("rdr_set_desc"))
		local s = win.set
		for i = 1, table.getn(s.checks) do s.checks[i]:SetChecked(s.checks[i].get() and 1 or nil) end
		for i = 1, table.getn(s.edits) do
			local e = s.edits[i]
			if not e:HasFocus() then
				local v = tostring(e.get() or "")
				if e:GetText() ~= v then e.loading = true e:SetText(v) e.loading = false end
			end
		end
		s.l1:SetText(BG.T("rdr_set_hintraids"))
		s.l2:SetText(BG.T("rdr_set_minraids"))
		s.l3:SetText(BG.T("rdr_set_minmin"))
		s.l4:SetText(BG.T("rdr_set_from"))
		s.l5:SetText(BG.T("rdr_set_to"))
		s.fromBtn:SetText(r.from)
		s.toBtn:SetText(r.rank)
		if Rdr.Valid() then
			s.hint:SetText(GREEN .. BG.T("rdr_ranks_ok", r.from, r.rank) .. "|r")
		else
			s.hint:SetText(RED .. BG.T("rdr_bad_ranks") .. "|r")
		end
		s.tHead:SetText(GOLD .. BG.T("rdr_test_head") .. "|r")
		s.tDesc:SetText(BG.T("rdr_test_desc"))
		s.t2:SetText(BG.T("rdr_test_n", tonumber(r.hintRaids) or 2))
		s.t4:SetText(BG.T("rdr_test_n", tonumber(r.minRaids) or 4))
		s.t0:SetText(BG.T("rdr_test_zero"))
		s.tStatus:SetText(Rdr.TestStatus())
		return
	end
	win.list:Show()
	win.set:Hide()
	local list = (win.view == "hint") and hintList or promoList
	win.shown = list
	win.body:SetText(win.view == "hint" and BG.T("rdr_body_hint", r.hintRaids, r.rank) or BG.T("rdr_body_promote", r.minRaids, r.from, r.rank))
	local maxOff = math.max(0, table.getn(list) - ROWS)
	if win.offset > maxOff then win.offset = maxOff end
	win.slider:SetMinMaxValues(0, maxOff)
	if maxOff > 0 then win.slider:Show() else win.slider:Hide() end
	local nOnline = 0
	for i = 1, table.getn(list) do if list[i].online then nOnline = nOnline + 1 end end
	local canPromote = BG.Promo and BG.Promo.CanPromote()
	for i = 1, ROWS do
		local row = win.rows[i]
		local item = list[i + win.offset]
		row.item = item
		if item then
			local col = WHITE
			if item.ckey then
				local cr, cg, cb = BG.Notes.ClassColor(item.ckey)
				col = string.format("|cff%02x%02x%02x", math.floor(cr * 255 + 0.5), math.floor(cg * 255 + 0.5), math.floor(cb * 255 + 0.5))
			end
			row.name:SetText(col .. item.name .. "|r")
			row.count:SetText(BG.T("rdr_row_count", item.n) .. (item.manual > 0 and (GRAY .. " " .. BG.T("rdr_row_manual", item.manual) .. "|r") or ""))
			row.info:SetText(BG.T("rdr_row_info", item.rank or "?", item.level or "?", LastText(item.last),
				item.online and (GREEN .. BG.T("promo_online_now") .. "|r") or (GRAY .. (BG.Inactive and BG.Inactive.Ago and BG.Inactive.Ago(item.off) or "offline") .. "|r")))
			if win.view == "hint" then
				row.go:SetText(BG.T("rdr_btn_whisper"))
				if item.online then row.go:Enable() else row.go:Disable() end
			else
				row.go:SetText(BG.T("rdr_btn_promote", r.rank))
				if canPromote and Rdr.Valid() then row.go:Enable() else row.go:Disable() end
			end
			row:Show()
		else
			row:Hide()
		end
	end
	win.none:SetText(table.getn(list) == 0 and (GRAY .. BG.T(win.view == "hint" and "rdr_none_hint" or "rdr_none_promote") .. "|r") or "")
	-- bottom: status + bulk button
	win.bulk:Show()
	if win.armed and GetTime() - (win.armedAt or 0) >= 10 then win.armed = nil end
	if win.view == "hint" then
		win.armed = nil
		win.bulk:SetText(BG.T("rdr_btn_whisper_all_n", nOnline))
		if nOnline > 0 and IsOfficer() then win.bulk:Enable() else win.bulk:Disable() end
		win.status:SetText(IsOfficer() and "" or (RED .. BG.T("rdr_not_officer") .. "|r"))
	else
		if win.armed then
			win.bulk:SetText(RED .. BG.T("rdr_btn_promote_sure", table.getn(list)) .. "|r")
			win.status:SetText(RED .. BG.T("promo_confirm_hint", table.getn(list)) .. "|r")
		else
			win.bulk:SetText(BG.T("rdr_btn_promote_all", table.getn(list)))
			local cur = BG.Promo and BG.Promo.cur
			if cur then
				win.status:SetText(GREEN .. BG.T("promo_running") .. "|r")
			else
				win.status:SetText((BG.Promo and BG.Promo.lastMsg ~= "") and (GRAY .. BG.Promo.lastMsg .. "|r") or (canPromote and "" or (RED .. BG.T("promo_no_right") .. "|r")))
			end
		end
		if table.getn(list) > 0 and canPromote and Rdr.Valid() then win.bulk:Enable() else win.bulk:Disable() end
	end
end

function Rdr.Open(view)
	if not win then Build() end
	if view then win.view = view end
	win.armed = nil
	win:Show()
	win:Raise()
	Rdr.Refresh()
end

--------------------------------------------------------------------- slash: /bgd raider [test <name> <n>]

function Rdr.Slash(rest)
	rest = BG.Trim(rest or "")
	local _, _, sub, arg = string.find(rest, "^(%S*)%s*(.-)$")
	sub = string.lower(sub or "")
	if sub == "test" then
		local _, _, nm, n = string.find(arg or "", "^(%S+)%s*(%d*)$")
		if not nm then nm = R().testChar n = "" end
		if n == "" then n = tostring(R().minRaids or 4) end
		R().testChar = BG.NormName(nm)
		Rdr.SetTest(nm, tonumber(n) or 4)
	elseif sub == "import" then
		BG.Print(BG.T("rdr_imported", Rdr.CheckLoot(true)))
	elseif sub == "sync" then
		Rdr.Pull()
	else
		Rdr.Open("promote")
	end
end

BananaGuild.files = BananaGuild.files or {}
BananaGuild.files.Raider = true
