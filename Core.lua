--[[
  BananaGuild - Core
  Lua 5.0 / WoW 1.12 API: no '#', no '%', no string.match/gmatch, no select, no varargs tricks.
]]

BananaGuild = BananaGuild or {}
local BG = BananaGuild

BG.name    = "BananaGuild"
BG.version = (GetAddOnMetadata and GetAddOnMetadata("BananaGuild", "Version")) or "1.0.0"
BG.PREFIX  = "BGLD"
BG.SEP     = ";"
BG.LOGO    = "Interface\\AddOns\\BananaGuild\\Media\\logo" -- replaced in Boot() with the real folder name
BG.MEDIA   = "Interface\\AddOns\\BananaGuild\\Media\\"
BG.errors  = {}

-- Character that receives thank-you mail (same as in all other Banana addons)
BG.AUTHOR_CHAR = "Lumihunt"

-- The Banana addons the dashboard looks for. 'aliases' are the folder names tried in order.
BG.TRACKED = {
	{ key = "craft",    label = "BananaCraft",     aliases = { "BananaCraft" } },
	{ key = "bank",     label = "BananaBank",      aliases = { "BananaBank" } },
	{ key = "lootline", label = "Banana Lootline", aliases = { "BananaLootline", "Banana_Lootline", "BananaLootLine", "Banana-Lootline" } },
	{ key = "loot",     label = "Bananaloot",      aliases = { "BananaLoot", "Bananaloot", "Banana_Loot" } },
	{ key = "guild",    label = "BananaGuild",     aliases = { "BananaGuild" } },
}

--------------------------------------------------------------------- small helpers

function BG.Print(msg)
	if DEFAULT_CHAT_FRAME then
		DEFAULT_CHAT_FRAME:AddMessage("|cffffd100[BananaGuild]|r " .. tostring(msg))
	end
end

function BG.Trim(s)
	if not s then return "" end
	s = string.gsub(s, "^%s+", "")
	s = string.gsub(s, "%s+$", "")
	return s
end

-- "tHRALL " -> "Thrall"
function BG.NormName(s)
	s = BG.Trim(s)
	if s == "" then return "" end
	s = string.gsub(s, "%-.*$", "") -- strip realm suffix if any
	return string.upper(string.sub(s, 1, 1)) .. string.lower(string.sub(s, 2))
end

function BG.SplitBy(s, sep)
	local out = {}
	if not s then return out end
	local pos = 1
	while true do
		local a, b = string.find(s, sep, pos, true)
		if not a then
			table.insert(out, string.sub(s, pos))
			break
		end
		table.insert(out, string.sub(s, pos, a - 1))
		pos = b + 1
	end
	return out
end

-- multi-line text -> array of non-empty trimmed lines
function BG.Lines(s)
	local out = {}
	if not s then return out end
	local parts = BG.SplitBy(string.gsub(s, "\r", ""), "\n")
	for i = 1, table.getn(parts) do
		local l = BG.Trim(parts[i])
		if l ~= "" then table.insert(out, l) end
	end
	return out
end

function BG.RandomLine(s)
	local l = BG.Lines(s)
	local n = table.getn(l)
	if n == 0 then return nil end
	return l[math.random(1, n)]
end

function BG.Today()
	return date("%Y-%m-%d")
end

function BG.Stamp(t)
	return date("%d.%m.%Y %H:%M", t or time())
end

function BG.Count(t)
	local n = 0
	if t then for _ in pairs(t) do n = n + 1 end end
	return n
end

--------------------------------------------------------------------- localisation

function BG.Lang()
	return (BG.db and BG.db.lang) or ((GetLocale and GetLocale() == "deDE") and "de" or "en")
end

function BG.T(key, a1, a2, a3, a4, a5, a6, a7, a8)
	local L = BG.L
	local lang = BG.Lang()
	local s = (L and L[lang] and L[lang][key]) or (L and L.en and L.en[key]) or key
	if a1 ~= nil then
		local ok, res = pcall(string.format, s, a1, a2, a3, a4, a5, a6, a7, a8)
		if ok then return res end
	end
	return s
end

-- Replace {name} {discord} {guild} {level} (and the old *Spielername* / *Discord Link* style)
function BG.Fill(tpl, vars)
	vars = vars or {}
	tpl = tpl or ""
	local db = BG.db or {}
	local function val(k)
		if vars[k] ~= nil then return tostring(vars[k]) end
		if k == "discord" then return db.discord or "" end
		if k == "guild" then return db.guildTag or "" end
		return "{" .. k .. "}"
	end
	tpl = string.gsub(tpl, "{([%w_]+)}", val)
	tpl = string.gsub(tpl, "%*[Ss]pielername%*", val("name"))
	tpl = string.gsub(tpl, "%*[Pp]layer[Nn]ame%*", val("name"))
	tpl = string.gsub(tpl, "%*[Dd]iscord[ %-]?[Ll]ink%*", val("discord"))
	return tpl
end

--------------------------------------------------------------------- defaults / DB

BG.KEYWORD_DEFAULTS = {
	-- the word "guild" itself
	kwGuildDE = "gilde\ngilden\ngildenlos\ngildensuche\ngildensuchende",
	kwGuildEN = "guild\nguildless\nguilds",
	-- something that says "I am LOOKING for one" (not "we recruit")
	kwSeekDE  = "suche\nsuchen\nsucht jemand\nauf der suche\njemand\nwer hat\nhat wer\nkennt wer\nwer kennt\ngibt es\ngibts\ngibt's\nnimmt\nnehmt\naufnahme\naufnehmen\naufgenommen\neinladen\ninv\nheimat\nanschluss\nbrauche\nsuch\nwer nimmt\n?",
	kwSeekEN  = "looking for\nlf\nlfg\nneed a\nneed guild\nany guild\nanyone know\nanybody\nknow of\nrecommend\njoin a\nwanna join\nwant to join\nsearching\nseeking\ninv\ninvite\n?",
	-- messages of OTHER guilds that recruit (must not trigger the popup)
	kwExclude = "recruit\nrekrut\nwir suchen\nwir sind\nwe are\nwe're\nsuchen wir\nlf members\nlf more\nlfm\nlooking for members\nlooking for more\ngilde sucht\nsucht mitglieder\nsucht member\nsucht spieler\njoin us\ntritt bei\nschliess dich\nschließ dich\nwerde teil\nbieten\nbiete\nunsere gilde\nour guild\ngildenbank\ngildenchat\ngildenkasse\ngildenmeister\nguildbank\nguild bank\ngbank\n<",
}

local DEFAULTS = {
	lang    = nil,
	discord = "https://discord.gg/KNPPqHh8H",
	guildTag = "<Bananenrepublik>",
	features = {
		recruit          = true,   -- recruiting module available
		whisperPopup     = true,   -- popup when somebody whispers after our ad
		scanner          = true,   -- /4 /5 scanner for "looking for a guild"
		rightClickInvite = true,   -- "Invite to guild" in the chat-name context menu
		welcomePopup     = true,   -- popup when somebody joins the guild
		joinWindow       = true,   -- window to enter the guild note (main/twink, professions, spec) for a new member
		autoWelcome      = false,  -- send the welcome whisper automatically
		guildBroadcast   = true,   -- invisible addon channel (presence, recruiter lock, sync)
		worldPing        = false,  -- hidden world-chat presence ping (see README)
		minimap          = true,
		sound            = true,
		englishTexts     = false,  -- English outgoing texts only when switched on explicitly
		writeNote        = true,   -- also write the data into the public guild note when an officer saves it
	},
	recruit = {
		interval  = 10,   -- minutes
		chMain    = 4,    -- /4
		chInstance = 5,   -- /5 used while inside an instance
		skipCombat = true,
		window    = 30,   -- minutes after the last ad in which whispers count as answers
	},
	scanner = {
		lang     = "both", -- de | en | both
		cooldown = 30,     -- minutes before the same player triggers again
		channels = "4,5",
	},
	-- mode: "all" (every level), "fives" (5, 10, 15 ...) or "tens" (10, 20 ...)
	-- greeting popup for new members: officers from this rank up (rank name); the inviter / recruiter gets the note window
	greet = { rank = "Offiziere" },
	-- instance / raid mode: while in an instance, battleground or raid group every popup, notice and sound is muted,
	-- except the kinds ticked in 'allow'. Missed prospects are shown again after leaving (catchup).
	quiet = { enabled = true, catchup = true, summary = true,
		allow = { whisper = false, scanner = false, welcome = false, conflict = false, promo = false } },
	-- promotion of new members: reminder after 'weeks' on rank 'from', promoted step by step up to rank 'to' (rank names)
	-- inactive members: offline for at least "days" -> set to rank "rank"; offline for "kickDays" -> may be removed
	inactive = { days = 30, kickDays = 90, rank = "Inaktiv" },
	promo = { enabled = true, inactiveDays = 20, onlinePopup = true, bankWhisper = true, weeks = 2, from = "Initiant", to = "Member", snooze = {}, day = "" },
	-- raider check (Raider.lua): raids per character (from the raid history of BananaLoot, shared between the officers),
	-- whisper from 'hintRaids' raids on, promotion from 'minRaids' raids on; a raid counts from 'minMinutes' minutes
	raider = { enabled = true, hintWhisper = true, upWhisper = false, hintRaids = 2, minRaids = 4, minMinutes = 60,
		from = "Member", rank = "Raider", testChar = "Lythraceae", day = "", raids = {}, hinted = {}, manual = {} },
	sync = { accept = true, trustRank = 2 },
	minimap = { angle = 200 },
	texts = {},
	statsHideInactive = false,   -- leave the members of the inactive rank out of the statistics
	statsRange = { min = 40, max = 60, days = 0, by = "role" },   -- level range of the roles statistics
	variantsOff = {},   -- kind -> { [i] = true } variants that are switched off (skipped by the random pick)
	-- wanted classes / roles of the guild search (synced between the officers): classes = { WARRIOR = true ... }, roles = { T, H, D }
	wanted = { classes = {}, roles = {}, ts = 0, by = "" },
	-- what the search texts tell: cleared raids, raid days (+ time), statements (see Stand.lua), synced between the officers
	stand = { raids = {}, trying = {}, days = {}, claims = {}, time = "", ts = 0, by = "" },
	variants = {},   -- 5 editable chat variants per kind (welcome, funny, repliesDE/EN, contactDE/EN)
	keywords = {},
	chars = {},
	log = {},
	presence = {},
	levels = {},
	prospects = {},
	stats = { posts = 0, scans = 0, invites = 0, welcomes = 0 },
}
BG.DEFAULTS = DEFAULTS

local function Merge(dst, src)
	for k, v in pairs(src) do
		if type(v) == "table" then
			if type(dst[k]) ~= "table" then dst[k] = {} end
			Merge(dst[k], v)
		elseif dst[k] == nil then
			dst[k] = v
		end
	end
end

BG.TEXT_NAMES = {}
-- every kind has exactly 5 variants; one chat message per variant
BG.VARIANT_KINDS = { "recruit", "welcome", "welcomeRec", "funny", "repliesDE", "repliesEN", "contactDE", "contactEN", "askProf", "askSpec", "askTwink", "askAll", "promoBank", "raiderHint", "raiderUp",
	"recruitOne", "recruitFew", "recruitMany", "recruitRole", "recruitMix",
	"standAll", "standHeal", "standTank", "standDps", "standClass", "standMix" }
BG.VARIANTS = 5
-- welcome (role play) has 20 variants, welcomeRec (recruiter, with Discord) 30
BG.VARIANT_COUNT = { welcome = 20, welcomeRec = 30, promoBank = 3, raiderHint = 3, raiderUp = 3,
	recruitOne = 10, recruitFew = 10, recruitMany = 10, recruitRole = 10, recruitMix = 10,
	standAll = 30, standHeal = 30, standTank = 30, standDps = 30, standClass = 30, standMix = 30 }
function BG.VariantCount(kind) return BG.VARIANT_COUNT[kind] or BG.VARIANTS end

-- "contactDE" / "repliesEN" ... are tied to one language, independent of the UI language
function BG.FixedLang(name)
	local suffix = string.sub(name, -2)
	if suffix == "DE" then return "de" end
	if suffix == "EN" then return "en" end
	return nil
end

-- Language of the texts the addon SENDS (recruiting, whispers, welcome ...). German unless English texts were switched on
-- explicitly (Settings > General), independent of the language of the window.
function BG.EnglishTexts()
	return BG.db and BG.db.features and BG.db.features.englishTexts and true or false
end

function BG.TextLang()
	if BG.EnglishTexts() and BG.Lang() == "en" then return "en" end
	return "de"
end

function BG.DefaultText(name, lang)
	lang = lang or BG.TextLang()
	local L = BG.L
	return (L and L[lang] and L[lang]["def_" .. name]) or (L and L.en and L.en["def_" .. name]) or ""
end

function BG.ResetTexts(lang)
	for i = 1, table.getn(BG.TEXT_NAMES) do
		local n = BG.TEXT_NAMES[i]
		BG.db.texts[n] = BG.DefaultText(n, lang)
	end
	BG.ResetAllVariants()
end

---------------------------------------------------------------- variants (5 per kind, 20 for welcome, 30 for welcomeRec)

-- default text of variant i; kinds ending in DE/EN keep their own language, the others follow the UI language
function BG.DefaultVariant(kind, i, lang)
	lang = lang or BG.FixedLang(kind) or BG.TextLang()
	local key = "def_" .. kind .. "_" .. i
	local L = BG.L
	return (L and L[lang] and L[lang][key]) or (L and L.en and L.en[key]) or (L and L.de and L.de[key]) or ""
end

function BG.ResetVariant(kind, i)
	BG.db.variants[kind] = BG.db.variants[kind] or {}
	BG.db.variants[kind][i] = BG.DefaultVariant(kind, i)
end

function BG.ResetVariants(kind)
	for i = 1, BG.VariantCount(kind) do BG.ResetVariant(kind, i) end
end

function BG.ResetAllVariants()
	for k = 1, table.getn(BG.VARIANT_KINDS) do BG.ResetVariants(BG.VARIANT_KINDS[k]) end
end

BG.lastVariant = {}

-- Random variant of a kind, never the same one twice in a row. Returns text, index (nil if all are empty).
-- filter(text) (optional): only texts for which it returns true are taken
function BG.PickVariant(kind, filter)
	local v = BG.db and BG.db.variants and BG.db.variants[kind]
	if not v then return nil end
	local idx = {}
	local off = BG.db.variantsOff and BG.db.variantsOff[kind]
	for i = 1, BG.VariantCount(kind) do
		if v[i] and BG.Trim(v[i]) ~= "" and not (off and off[i]) and (not filter or filter(v[i])) then table.insert(idx, i) end
	end
	local n = table.getn(idx)
	if n == 0 then
		-- everything switched off: better one of the texts than nothing
		for i = 1, BG.VariantCount(kind) do
			if v[i] and BG.Trim(v[i]) ~= "" and (not filter or filter(v[i])) then table.insert(idx, i) end
		end
		n = table.getn(idx)
	end
	if n == 0 then return nil end
	local last = BG.lastVariant[kind]
	local pool = idx
	if n > 1 and last then
		pool = {}
		for j = 1, n do
			if idx[j] ~= last then table.insert(pool, idx[j]) end
		end
	end
	local pick = pool[math.random(1, table.getn(pool))]
	BG.lastVariant[kind] = pick
	return (string.gsub(BG.Trim(v[pick]), "[\r\n]+", " ")), pick
end

-- Migration from the old single text fields (1.3.x): own texts are kept as variant 1, the rest are the new defaults
local OLD_KEY = { recruit = "recruitMsg", welcome = "welcomeGuild", funny = "funny", repliesDE = "repliesDE", repliesEN = "repliesEN",
	contactDE = "contactDE", contactEN = "contactEN" }
local OLD_DEFAULT_START = {
	recruit = {},
	welcome = { "Willkommen in der Bananenrepublik, {name}! Schau gern", "Welcome to the Bananenrepublik, {name}! Feel free", "Grüß dich und" },
	funny = { "Halt ein, edler {name}", "Hold, noble {name}" },
	repliesDE = { "Hey {name}, schön dass du Interesse hast" },
	repliesEN = { "Hey {name}, nice that you are interested" },
	contactDE = { "Hey {name}, wir sind die {guild} und freuen uns" },
	contactEN = { "Hey {name}, we are {guild} and would love to have you join us" },
}
local function IsOldDefault(kind, line)
	local list = OLD_DEFAULT_START[kind]
	for i = 1, table.getn(list) do
		if string.sub(line, 1, string.len(list[i])) == list[i] then return true end
	end
	return false
end

-- 1.13: welcome grows from 5 to 20 variants and the welcome kinds split in role play (welcome) and recruiting (welcomeRec).
-- Variants the user edited stay at the front, untouched old defaults are replaced by the new ones.
local function OldDefaultOf(kind, i)
	local L = BG.L
	local key = "old_" .. kind .. "_" .. i
	return (L and L.de and L.de[key]) or "", (L and L.en and L.en[key]) or ""
end

local function EditedOld(kind, cur)
	local out = {}
	for i = 1, 5 do
		local v = cur and cur[i]
		if type(v) == "string" and BG.Trim(v) ~= "" then
			local d, e = OldDefaultOf(kind, i)
			if v ~= d and v ~= e then table.insert(out, v) end
		end
	end
	return out
end

local function FillNew(kind, edited)
	local out = {}
	local n = BG.VariantCount(kind)
	for k = 1, n do out[k] = edited[k] or BG.DefaultVariant(kind, k) end
	return out
end

local function MigrateTo20()
	local db = BG.db
	if db.variantsV and db.variantsV >= 2 then return end
	local oldW = db.variants.welcome
	local rp, rec = {}, {}
	local w = EditedOld("welcome", oldW)
	for i = 1, table.getn(w) do
		if string.find(w[i], "{discord}", 1, true) then table.insert(rec, w[i]) else table.insert(rp, w[i]) end
	end
	db.variants.welcome = FillNew("welcome", rp)
	db.variants.welcomeRec = FillNew("welcomeRec", rec)
	db.variantsV = 5 -- just filled with the current defaults
end

-- 1.14: welcome / welcomeRec got casual new default texts. Edited variants stay in front, untouched old defaults
-- (1.13.0 and 1.13.1 versions, German or English) are replaced.
local function MigrateTexts()
	local db = BG.db
	local L = BG.L
	local kinds = { "welcome", "welcomeRec", "askProf", "askSpec", "askTwink", "askAll" }
	for k = 1, table.getn(kinds) do
		local kind = kinds[k]
		local cur = db.variants[kind]
		if type(cur) == "table" then
			local edited = {}
			for i = 1, table.getn(cur) do
				local v = cur[i]
				if type(v) == "string" and BG.Trim(v) ~= "" then
					local old = false
					for _, p in ipairs({ "old13_", "old131_", "oldask_" }) do
						local key = p .. kind .. "_" .. i
						if v == L.de[key] or v == L.en[key] then old = true end
					end
					if not old then table.insert(edited, v) end
				end
			end
			db.variants[kind] = FillNew(kind, edited)
		end
	end
end

-- texts that are still the unchanged default of one language are replaced by the default of the other one
-- (own edits stay as they are). Used when the English texts are switched on / off and for the 2.5.0 migration.
function BG.ConvertDefaultTexts(from, to)
	local db, L = BG.db, BG.L
	if not L or not L[from] or not L[to] then return end
	for i = 1, table.getn(BG.VARIANT_KINDS) do
		local kind = BG.VARIANT_KINDS[i]
		local cur = db.variants[kind]
		if type(cur) == "table" and not BG.FixedLang(kind) then
			for k = 1, BG.VariantCount(kind) do
				local a = L[from]["def_" .. kind .. "_" .. k]
				local b = L[to]["def_" .. kind .. "_" .. k]
				if a and b and cur[k] == a then cur[k] = b end
			end
		end
	end
	for i = 1, table.getn(BG.TEXT_NAMES) do
		local n = BG.TEXT_NAMES[i]
		local a, b = L[from]["def_" .. n], L[to]["def_" .. n]
		if a and b and not BG.FixedLang(n) and db.texts[n] == a then db.texts[n] = b end
	end
end

local function MigrateVariants()
	local db = BG.db
	if type(db.variants.welcome) == "table" then
		MigrateTo20()
	end
	if (db.variantsV or 0) < 5 then
		MigrateTexts()
		db.variantsV = 5 -- (fresh install: defaults are filled below)
	end
	if (db.variantsV or 0) < 6 then
		-- 2.5.0: texts that are still the unchanged English default (filled in on an English client) become German
		BG.ConvertDefaultTexts("en", "de")
		db.variantsV = 6
	end
	if (db.variantsV or 0) < 7 then
		-- 2.6.1: ten of the 30 stand texts per kind now mention the raids in progress; unchanged old ones are replaced
		local de = BG.L and BG.L.de
		if de then
			for _, kind in ipairs({ "standAll", "standHeal", "standTank", "standDps", "standClass", "standMix" }) do
				local cur = db.variants[kind]
				if type(cur) == "table" then
					for k = 1, 30 do
						local o = de["old260_" .. kind .. "_" .. k]
						if o and cur[k] == o then cur[k] = de["def_" .. kind .. "_" .. k] end
					end
				end
			end
		end
		db.variantsV = 7
	end
	for i = 1, table.getn(BG.VARIANT_KINDS) do
		local kind = BG.VARIANT_KINDS[i]
		local cur = db.variants[kind]
		if type(cur) ~= "table" then
			cur = {}
			for k = 1, BG.VariantCount(kind) do cur[k] = BG.DefaultVariant(kind, k) end
			local old = BG.Lines(db.texts[OLD_KEY[kind]] or "")
			if old[1] and not IsOldDefault(kind, old[1]) then cur[1] = old[1] end
			db.variants[kind] = cur
		end
		for k = 1, BG.VariantCount(kind) do
			if cur[k] == nil then cur[k] = BG.DefaultVariant(kind, k) end
		end
	end
	for _, n in ipairs({ "recruitMsg", "welcomeMsg", "welcomeGuild", "repliesDE", "repliesEN", "contactDE", "contactEN", "funny" }) do
		db.texts[n] = nil
	end
end

function BG.ResetKeywords()
	for k, v in pairs(BG.KEYWORD_DEFAULTS) do BG.db.keywords[k] = v end
end

local function InitDB()
	BananaGuildDB = BananaGuildDB or {}
	BG.db = BananaGuildDB
	Merge(BG.db, DEFAULTS)
	if not BG.db.lang then
		BG.db.lang = (GetLocale and GetLocale() == "deDE") and "de" or "en"
	end
	for i = 1, table.getn(BG.TEXT_NAMES) do
		local n = BG.TEXT_NAMES[i]
		if BG.db.texts[n] == nil then
			if BG.FixedLang(n) then
				BG.db.texts[n] = BG.DefaultText(n, BG.FixedLang(n))
			else
				BG.db.texts[n] = BG.DefaultText(n)
			end
		end
	end
	MigrateVariants()
	-- 1.17: the GZ / level-up function moved to BananaBank; its old data is dropped
	BG.db.gz, BG.db.gzV13 = nil, nil
	BG.db.variants.gz = nil
	for _, k in ipairs({ "levelup", "level60", "selfToast" }) do
		BG.db.features[k] = nil
		if BG.db.quiet and BG.db.quiet.allow then BG.db.quiet.allow[k] = nil end
	end
	-- the old placeholder link is replaced, an own link stays
	local dc = BG.Trim(BG.db.discord or "")
	if dc == "" or string.find(string.lower(dc), "dein-link", 1, true) then BG.db.discord = DEFAULTS.discord end
	for k, v in pairs(BG.KEYWORD_DEFAULTS) do
		if BG.db.keywords[k] == nil then BG.db.keywords[k] = v end
	end
	-- trim logs
	while table.getn(BG.db.log) > 600 do table.remove(BG.db.log, 1) end
end

--------------------------------------------------------------------- events / timers

BG.handlers = {}
BG.initHooks = {}
BG.loginHooks = {}
BG.timers = {}
BG.tickers = {}

local frame = BBCreateFrame("Frame", "BananaGuildCoreFrame")
BG.frame = frame

local function Fail(where, err)
	local msg = where .. ": " .. tostring(err)
	table.insert(BG.errors, msg)
	if table.getn(BG.errors) > 25 then table.remove(BG.errors, 1) end
	if DEFAULT_CHAT_FRAME then
		DEFAULT_CHAT_FRAME:AddMessage("|cffff5555[BananaGuild] error|r " .. msg)
	end
end
BG.Fail = Fail

function BG.On(ev, fn)
	if not BG.handlers[ev] then
		BG.handlers[ev] = {}
		frame:RegisterEvent(ev)
	end
	table.insert(BG.handlers[ev], fn)
end

function BG.OnInit(fn)  table.insert(BG.initHooks, fn)  end
function BG.OnLogin(fn) table.insert(BG.loginHooks, fn) end

function BG.After(delay, fn)
	table.insert(BG.timers, { at = GetTime() + delay, fn = fn })
end

-- fn is called every 'interval' seconds (first call after one interval)
function BG.Ticker(name, interval, fn)
	BG.tickers[name] = { interval = interval, nextAt = GetTime() + interval, fn = fn }
end

local function RunList(list, where)
	for i = 1, table.getn(list) do
		local ok, err = pcall(list[i])
		if not ok then Fail(where, err) end
	end
end

-- Find the real folder name (it may be "bananaguild", "BananaGuild-main", ...)
local function FindFolder()
	if GetNumAddOns and GetAddOnInfo then
		for i = 1, GetNumAddOns() do
			local n = GetAddOnInfo(i)
			if n and string.find(string.lower(n), "bananaguild", 1, true) then return n end
		end
	end
	return "BananaGuild"
end

local function Boot(name)
	if BG.booted then return end
	BG.booted = true
	BG.folder = name or FindFolder()
	BG.LOGO = "Interface\\AddOns\\" .. BG.folder .. "\\Media\\logo"
	BG.MEDIA = "Interface\\AddOns\\" .. BG.folder .. "\\Media\\"
	local ok, err = pcall(InitDB)
	if not ok then Fail("InitDB", err) return end
	BG.loaded = true
	RunList(BG.initHooks, "init")
end
BG.Boot = Boot

frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")

frame:SetScript("OnEvent", function()
	local ev = event
	local a1, a2, a3, a4, a5, a6, a7, a8, a9 = arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9
	if ev == "ADDON_LOADED" then
		if a1 and string.lower(a1) == "bananaguild" then Boot(a1) end
		return
	elseif ev == "PLAYER_LOGIN" then
		if not BG.loaded then Boot(nil) end
		if not BG.loaded then return end
		BG.me = UnitName("player")
		BG.loggedIn = true
		RunList(BG.loginHooks, "login")
	end
	local list = BG.handlers[ev]
	if list and BG.loaded then
		for i = 1, table.getn(list) do
			local ok, err = pcall(list[i], a1, a2, a3, a4, a5, a6, a7, a8, a9)
			if not ok then Fail(ev, err) end
		end
	end
end)

frame:SetScript("OnUpdate", function()
	local now = GetTime()
	local n = table.getn(BG.timers)
	for i = n, 1, -1 do
		local t = BG.timers[i]
		if t and now >= t.at then
			table.remove(BG.timers, i)
			local ok, err = pcall(t.fn)
			if not ok then Fail("timer", err) end
		end
	end
	for name, t in pairs(BG.tickers) do
		if now >= t.nextAt then
			t.nextAt = now + t.interval
			local ok, err = pcall(t.fn)
			if not ok then Fail("ticker " .. name, err) end
		end
	end
end)

--------------------------------------------------------------------- guild comms (addon channel)

BG.comm = {}

function BG.OnComm(kind, fn)
	BG.comm[kind] = fn
end

function BG.Send(a, b, c, d, e, f, g)
	-- BG.Send("R", x, y)  ->  "R;x;y"  (never use the pipe char: the server treats it as a chat escape)
	local parts = {}
	local list = { a, b, c, d, e, f, g }
	for i = 1, 7 do
		if list[i] == nil then break end
		parts[i] = tostring(list[i])
	end
	local msg = table.concat(parts, BG.SEP)
	if not SendAddonMessage or not IsInGuild or not IsInGuild() then return false end
	if BG.db and not BG.db.features.guildBroadcast then return false end
	if string.len(msg) > 250 then msg = string.sub(msg, 1, 250) end
	SendAddonMessage(BG.PREFIX, msg, "GUILD")
	return true
end

BG.On("CHAT_MSG_ADDON", function(prefix, msg, channel, sender)
	if prefix ~= BG.PREFIX or not msg then return end
	if BB_FOREVER and sender then sender = BG.NormName(sender) end   -- Forever: "Name-Realm" -> "Name"
	if sender == BG.me then return end
	local _, _, kind, rest = string.find(msg, "^(%a+);?(.*)$")
	local fn = kind and BG.comm[kind]
	if fn then fn(sender, BG.SplitBy(rest or "", BG.SEP), rest) end
end)

--------------------------------------------------------------------- chat helpers

function BG.SendChat(msg, chatType, target)
	if not msg or msg == "" then return false end
	if string.len(msg) > 255 then msg = string.sub(msg, 1, 255) end
	local ok, err
	if chatType == "WHISPER" then
		ok, err = pcall(SendChatMessage, msg, "WHISPER", nil, target)
	elseif chatType == "CHANNEL" then
		ok, err = pcall(SendChatMessage, msg, "CHANNEL", nil, target)
	else
		ok, err = pcall(SendChatMessage, msg, chatType)
	end
	if not ok then Fail("SendChat", err) end
	return ok
end

function BG.Invite(name)
	if not name or name == "" then return false end
	if not IsInGuild or not IsInGuild() then BG.Print(BG.T("not_in_guild")) return false end
	if CanGuildInvite and not CanGuildInvite() then BG.Print(BG.T("no_invite_right")) return false end
	BG.pendingInvites = BG.pendingInvites or {}
	BG.pendingInvites[BG.NormName(name)] = { by = BG.me, at = time() }
	BG.db.stats.invites = BG.db.stats.invites + 1
	local ok, err = pcall(GuildInviteByName, name)
	if not ok then Fail("GuildInviteByName", err) return false end
	BG.Send("I", name, BG.me)
	BG.AddLog("invite", BG.me, name)
	return true
end

BG.OnComm("I", function(sender, p)
	local who = BG.NormName(p[1] or "")
	if who == "" then return end
	BG.pendingInvites = BG.pendingInvites or {}
	if not BG.pendingInvites[who] then
		BG.pendingInvites[who] = { by = sender, at = time() }
		BG.AddLog("invite", sender, who)
	end
end)

--------------------------------------------------------------------- log

-- kinds: join leave kick promote demote invite (levelup / level60 only in old entries)
function BG.AddLog(kind, a, b, c)
	if not BG.db then return end
	table.insert(BG.db.log, { t = time(), k = kind, a = a, b = b, c = c })
	while table.getn(BG.db.log) > 600 do table.remove(BG.db.log, 1) end
	if BG.UI and BG.UI.Refresh then BG.UI.Refresh("log") end
end

function BG.LogText(e)
	local k = e.k
	local function V(x) if x == nil or x == "" then return "?" end return x end
	local a, b, c = V(e.a), V(e.b), V(e.c)
	local key = "log_" .. tostring(k)
	return BG.T(key, a, b, c)
end

--------------------------------------------------------------------- instance detection

local INSTANCE_FRAGMENTS = {
	"ragefire", "wailing caverns", "deadmines", "shadowfang", "blackfathom", "stockade", "gnomeregan",
	"razorfen", "scarlet monastery", "uldaman", "zul'farrak", "maraudon", "sunken temple", "atal'hakkar",
	"blackrock", "dire maul", "stratholme", "scholomance", "molten core", "onyxia", "blackwing",
	"zul'gurub", "ahn'qiraj", "naxxramas", "warsong gulch", "arathi basin", "alterac valley",
	-- deDE
	"flammenschlund", "wehklagens", "todesminen", "schattenfang", "verlies", "kral der klingen",
	"klingenhauer", "kloster", "atal'hakkar", "schwarzfels", "sterbruch", "geschmolzene", "geschmolzener",
	"pechschwingen", "ahn'qiraj", "kriegshymne", "arathibecken", "alteractal",
}

function BG.InInstance()
	if IsInInstance then
		local ok, a = pcall(IsInInstance)
		if ok and a then return true end
	end
	local zone = GetRealZoneText and GetRealZoneText() or ""
	if zone == "" then return false end
	zone = string.lower(zone)
	for i = 1, table.getn(INSTANCE_FRAGMENTS) do
		if string.find(zone, INSTANCE_FRAGMENTS[i], 1, true) then return true end
	end
	return false
end

--------------------------------------------------------------------- instance / raid mode

BG.quiet = { was = false, missed = { whisper = 0, scanner = 0, welcome = 0, conflict = 0, promo = 0 }, deferred = {} }

function BG.InRaid()
	return (GetNumRaidMembers and (GetNumRaidMembers() or 0) > 0) and true or false
end

-- true while the instance mode is on AND we are in an instance / battleground / raid group
function BG.QuietActive()
	local q = BG.db and BG.db.quiet
	if not q or not q.enabled then return false end
	return BG.InInstance() or BG.InRaid()
end

-- ask once per message: true = suppress it (and count it as missed)
function BG.QuietBlocks(kind)
	if not BG.QuietActive() then return false end
	if BG.db.quiet.allow[kind] then return false end
	BG.quiet.missed[kind] = (BG.quiet.missed[kind] or 0) + 1
	return true
end

function BG.QuietRelease()
	if BG.QuietActive() then return end
	local q = BG.quiet
	local m = q.missed
	local total = 0
	for _, n in pairs(m) do total = total + n end
	local list = q.deferred
	q.deferred = {}
	for i = 1, table.getn(list) do BG.Popup.Push(list[i]) end
	if total > 0 and BG.db.quiet.summary then
		BG.Print(BG.T("quiet_summary", m.whisper + m.scanner, m.welcome))
	end
	for k in pairs(m) do m[k] = 0 end
end

BG.OnLogin(function()
	BG.Ticker("quiet", 2, function()
		local now = BG.QuietActive()
		if now then
			BG.quiet.was = true
		elseif BG.quiet.was then
			BG.quiet.was = false
			BG.After(4, BG.QuietRelease) -- small delay: loading screens / zoning back and forth
		end
	end)
end)

--------------------------------------------------------------------- slash commands

SLASH_BANANAGUILD1 = "/bananaguild"
SLASH_BANANAGUILD2 = "/bguild"
SLASH_BANANAGUILD3 = "/bgd"

local function Slash(msg)
	if not BG.loaded then
		if not BG.booted then pcall(Boot, nil) end
		if not BG.loaded then
			local missing = {}
			for _, f in ipairs({ "BananaPresence", "Locale", "Core", "Notes", "Presence", "Roster", "Alerts", "NoteWin", "Promote", "Raider", "RaidTab", "Stats", "Inactive", "Activity", "Recruit", "Stand", "UI", "SelfTest" }) do
				if not (BG.files and BG.files[f]) then table.insert(missing, f) end
			end
			DEFAULT_CHAT_FRAME:AddMessage("|cffff5555[BananaGuild] not initialised.|r folder=" .. tostring(BG.folder)
				.. " files not loaded: " .. (table.getn(missing) > 0 and table.concat(missing, ",") or "none")
				.. " last error: " .. tostring(BG.errors[table.getn(BG.errors)]))
			return
		end
	end
	msg = BG.Trim(msg or "")
	local _, _, cmd, rest = string.find(msg, "^(%S*)%s*(.-)$")
	cmd = string.lower(cmd or "")
	if cmd == "" or cmd == "show" or cmd == "toggle" then
		BG.UI.Toggle()
	elseif cmd == "selftest" or cmd == "test" then
		BG.UI.Show("selftest")
		BG.SelfTest.Run()
	elseif cmd == "scale" then
		if not BB_FOREVER then BG.Print("scale: nur im Forever-Client")
		else
			local v = tonumber(rest)
			if string.lower(rest or "") == "reset" then BG.db.uiScale = nil BBApplyScale("BananaGuildDB")
			elseif v and v >= 0.8 and v <= 1.6 then BG.db.uiScale = v BBApplyScale("BananaGuildDB") end
			BG.Print("scale: " .. BBScaleValue("BananaGuildDB") .. " (0.8-1.6, reset)")
		end
	elseif cmd == "post" and BB_FOREVER then
		BG.Recruit.manualPost = true
		BG.Recruit.PostNow()
		BG.Recruit.manualPost = nil
	elseif cmd == "recruit" then
		local sub = string.lower(rest or "")
		if sub == "start" then BG.Recruit.Start() elseif sub == "stop" then BG.Recruit.Stop() else BG.UI.Show("recruit") end
	elseif cmd == "welcome" then
		if rest ~= "" then BG.Recruit.Welcome(BG.NormName(rest)) else BG.Print(BG.T("usage_welcome")) end
	elseif cmd == "join" then
		-- open the new member window by hand (note + greeting)
		local n = BG.NormName(rest)
		if n ~= "" and BG.roster[n] then BG.NoteWin.Open(n, "join", { greet = true }) else BG.Print(BG.T("usage_join")) end
	elseif cmd == "who" or cmd == "scan" then
		BG.Presence.Query()
	elseif cmd == "activity" then
		-- /bgd activity: raw measurements with their source; /bgd activity reset: delete all of them
		local st = BG.db.activity
		if string.lower(rest or "") == "reset" then
			BG.db.activity.a, BG.db.activity.b, BG.db.activity.src = {}, {}, {}
			if BananaActivity then BananaActivity.Init(BG.db.activity) end
			BG.Print("Activity data deleted.")
			if BG.UI and BG.UI.Refresh then BG.UI.Refresh("activity") end
		elseif string.lower(rest or "") == "top" and st and BananaActivity and BananaActivity.Top then
			local lines = BananaActivity.Top(st, 12)
			for i = 1, table.getn(lines) do BG.Print(lines[i]) end
		elseif st and BananaActivity and BananaActivity.Dump then
			local lines = BananaActivity.Dump(st)
			for i = 1, table.getn(lines) do BG.Print(lines[i]) end
		end
	elseif cmd == "raider" then
		-- /bgd raider (window) | /bgd raider test [Name] [Raids] | /bgd raider import | /bgd raider sync
		BG.Raider.Slash(rest)
	elseif cmd == "lang" then
		BG.SetLang(string.lower(rest) == "en" and "en" or "de")
	else
		BG.Print(BG.T("help1"))
		BG.Print(BG.T("help2"))
		BG.Print(BG.T("help3"))
	end
end

SlashCmdList["BANANAGUILD"] = function(msg)
	local ok, err = pcall(Slash, msg)
	if not ok then Fail("slash", err) end
end

function BG.SetLang(lang)
	BG.db.lang = (lang == "en") and "en" or "de"
	if BG.UI and BG.UI.ApplyLocale then BG.UI.ApplyLocale() end
end

BananaGuild = BananaGuild or {}
BananaGuild.files = BananaGuild.files or {}
BananaGuild.files.Core = true
