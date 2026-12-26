-- BananaGuild: Forever-Teil der Kompatibilitaetsschicht (Gilden-Funktionen, /who, Raid-Gruppe) und Diagnose /bgfe.
-- Steht in der .toc direkt hinter Compat_Forever.lua. Im 1.12er Client macht die Datei nur Durchreicher.
-- Regeln wie in Compat_Forever.lua: nur FEHLENDE Namen anlegen, nie vorhandene Blizzard-Funktionen ersetzen (Taint).

local G = _G or getfenv(0)

-- ---------------------------------------------------------------- 1.12er Client: Durchreicher
-- Forever-Client erkennen: moderne API UND Interface-Nummer > 12000 (ein 1.12er Client, der C_ChatInfo mitbringt, zaehlt nicht)
local function isForeverClient()
  if not G.C_ChatInfo then return false end
  if type(G.GetBuildInfo) ~= "function" then return true end
  local _, _, _, iface = G.GetBuildInfo()
  return (tonumber(iface) or 0) > 12000
end
if not isForeverClient() then
  G.BBGuildRosterInfo = G.GetGuildRosterInfo
  return
end

local function flog(s) if G.BBFLog then G.BBFLog(s) end end
local function shim(name, fn)
  if rawget(G, name) == nil then G[name] = fn end
end
-- eine Funktion unter einem Namen suchen: global, dann C_GuildInfo / C_FriendList
local function viaC(tbl, fname)
  local t = G[tbl]
  if type(t) == "table" and type(t[fname]) == "function" then return t[fname] end
  return nil
end

-- ---------------------------------------------------------------- Gildenliste
-- Forever liefert die Namen mit "-Realm"; BananaGuild rechnet mit dem blossen Namen
function G.BBGuildRosterInfo(i)
  local name, rank, rankIndex, level, class, zone, note, officernote, online, status, classFile = G.GetGuildRosterInfo(i)
  if name then name = string.gsub(name, "%-.*$", "") end
  return name, rank, rankIndex, level, class, zone, note, officernote, online, status, classFile
end

-- ---------------------------------------------------------------- Chat senden (falls es die alte Funktion nicht mehr gibt)
do
  local scm = viaC("C_ChatInfo", "SendChatMessage")
  if scm then shim("SendChatMessage", function(msg, chatType, lang, target) return scm(msg, chatType, lang, target) end) end
end

-- ---------------------------------------------------------------- Einladen / Befoerdern / Entfernen
do
  local inv = viaC("C_GuildInfo", "Invite")
  if inv then shim("GuildInviteByName", function(name) return inv(name) end) end
  local unin = viaC("C_GuildInfo", "Uninvite")
  if unin then shim("GuildUninviteByName", function(name) return unin(name) end) end
  -- Befoerdern/Degradieren: moderne Clients nehmen die GUID (17. Rueckgabewert der Gildenliste); sonst der Name
  local function guidOf(name)
    local n = G.GetNumGuildMembers and G.GetNumGuildMembers() or 0
    for i = 1, n do
      local nm, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, guid = G.GetGuildRosterInfo(i)
      if nm and string.gsub(nm, "%\-.*$", "") == name then return guid end
    end
    return nil
  end
  local function rankCall(label, f, name, forceName)
    local guid = (not forceName) and guidOf(name) or nil
    flog(label .. "(" .. name .. ") GUID=" .. tostring(guid) .. " " .. (forceName and "[Name erzwungen]" or ""))
    local ok, err = pcall(f, guid or name)
    flog(label .. " -> pcall ok=" .. tostring(ok) .. " " .. tostring(err))
    if not ok and guid then
      ok, err = pcall(f, name)
      flog(label .. " mit Name -> pcall ok=" .. tostring(ok) .. " " .. tostring(err))
    end
    if not ok then error(err, 0) end
    return err
  end
  G.BBRankCall = rankCall
  local prom = viaC("C_GuildInfo", "Promote")
  if prom then shim("GuildPromote", function(name) return rankCall("Promote", prom, name) end) end
  local dem = viaC("C_GuildInfo", "Demote")
  if dem then shim("GuildDemote", function(name) return rankCall("Demote", dem, name) end) end
  -- Rechte: erst das alte globale, sonst C_GuildInfo mit gleichem Namen
  local rights = { "CanGuildInvite", "CanGuildPromote", "CanGuildDemote", "CanGuildRemove", "CanEditPublicNote" }
  for i = 1, table.getn(rights) do
    local n = rights[i]
    local f = viaC("C_GuildInfo", n)
    if f then shim(n, function() return f() end) end
  end
end

-- Notiz eines Mitglieds: Forever kennt GuildRosterSetPublicNote(index, text) ggf. nicht mehr -> ueber die GUID
shim("GuildRosterSetPublicNote", function(index, text)
  local setNote = viaC("C_GuildInfo", "SetNote")
  if not setNote then return end
  local r = { G.GetGuildRosterInfo(index) }
  local guid = r[17]
  if guid then return setNote(guid, text, true) end
end)

-- ---------------------------------------------------------------- /who (Interessenten nachschlagen)
do
  local FL = G.C_FriendList
  if type(FL) == "table" then
    if FL.SendWho then shim("SendWho", function(q) return FL.SendWho(q) end) end
    if FL.SetWhoToUi then shim("SetWhoToUI", function(v) return FL.SetWhoToUi(v and v ~= 0 and true or false) end) end
    if FL.GetNumWhoResults then shim("GetNumWhoResults", function() local n = FL.GetNumWhoResults() return n end) end
    if FL.GetWhoInfo then
      -- 1.12: name, guild, level, race, class, zone; Forever: Tabelle
      shim("GetWhoInfo", function(i)
        local t = FL.GetWhoInfo(i)
        if type(t) ~= "table" then return nil end
        local name = t.fullName
        if name then name = string.gsub(name, "%-.*$", "") end
        return name, t.fullGuildName or "", t.level, t.raceStr, t.classStr, t.area
      end)
    end
  end
end

-- ---------------------------------------------------------------- Gruppe / Raid
shim("GetNumRaidMembers", function()
  if G.IsInRaid and G.IsInRaid() and G.GetNumGroupMembers then return G.GetNumGroupMembers() end
  return 0
end)
shim("GetNumPartyMembers", function()
  if G.IsInRaid and G.IsInRaid() then return 0 end
  if G.GetNumSubgroupMembers then return G.GetNumSubgroupMembers() end
  return 0
end)

-- ---------------------------------------------------------------- Addon-Liste (Ordnername finden, andere Banana-Addons erkennen)
do
  local A = G.C_AddOns
  if type(A) == "table" then
    if A.GetNumAddOns then shim("GetNumAddOns", function() return A.GetNumAddOns() end) end
    if A.GetAddOnInfo then shim("GetAddOnInfo", function(a) return A.GetAddOnInfo(a) end) end
  end
end


-- ---------------------------------------------------------------- Kanal-Beitraege pruefen (Gildensuche)
-- Der Forever-Client laesst Beitraege in oeffentliche Kanaele (/4, /5 ...) nur durch, wenn sie von einem Mausklick/Tastendruck
-- kommen; ein Zeitgeber darf sie nicht senden (das Senden "klappt", die Nachricht kommt aber nie an). Darum: nach jedem Beitrag
-- schauen, ob er im Kanal erscheint. Kommt ein AUTOMATISCHER Beitrag nicht an, merkt sich BananaGuild das (db.foreverClickPost)
-- und zeigt ab dann statt des Sendens ein Fenster mit dem Text: ein Klick auf "Jetzt posten" sendet ihn.
local watch = { pending = nil, last = "noch kein Beitrag geprueft" }
G.BBPostWatch = watch
local function shortName(n) return n and string.gsub(n, "%-.*$", "") or "" end

function watch.Start(msg, manual)
  watch.pending = { msg = msg, t = GetTime(), manual = manual }
  flog("Beitrag gesendet, warte auf Echo im Kanal (" .. (manual and "Klick" or "automatisch") .. "): " .. string.sub(msg, 1, 60))
end

local wf = G.BBCreateFrame("Frame", "BananaGuildForeverWatch")
local function reg(ev) pcall(wf.RegisterEvent, wf, ev) end
reg("CHAT_MSG_CHANNEL") reg("UI_ERROR_MESSAGE") reg("ADDON_ACTION_FORBIDDEN") reg("ADDON_ACTION_BLOCKED")
wf:SetScript("OnEvent", function(self, ev, a1, a2)
  if ev ~= "CHAT_MSG_CHANNEL" then
    flog("EVENT " .. ev .. ": " .. tostring(a1) .. " | " .. tostring(a2))
    return
  end
  local p = watch.pending
  if not p then return end
  if ev == "CHAT_MSG_CHANNEL" then
    if shortName(a2) == G.UnitName("player") and a1 and string.sub(a1, 1, 40) == string.sub(p.msg, 1, 40) then
      watch.pending = nil
      watch.last = "Beitrag ist im Kanal angekommen (" .. (p.manual and "Klick" or "automatisch") .. ")"
      flog(watch.last)
      local BGs = G.BananaGuild
      if BGs and BGs.Print then BGs.Print(BGs.T("fe_post_sent")) end
      if not p.manual and G.BananaGuild and G.BananaGuild.db then G.BananaGuild.db.foreverClickPost = nil end
    end
  else
    flog("EVENT " .. ev .. ": " .. tostring(a1) .. " | " .. tostring(a2))
  end
end)
wf:SetScript("OnUpdate", function(self, elapsed)
  local p = watch.pending
  if not p then return end
  if GetTime() - p.t < 5 then return end
  watch.pending = nil
  local BG = G.BananaGuild
  local R = BG and BG.Recruit
  if p.manual == "hook" then
    -- auch das Mitsenden beim naechsten Klick/Tastendruck kam nicht durch: nur noch Fenster mit Knopf
    watch.last = "Beitrag beim naechsten Klick nicht angekommen: ab jetzt Fenster mit Knopf"
    flog(watch.last)
    if BG and BG.db then
      BG.db.foreverClickPost = "popup"
      if BG.Print then BG.Print(BG.T("fe_hook_failed")) end
      if R and R.ClickPost then
        local id, n, inst = R.PickChannel()
        if id then R.ClickPost(p.msg, id, inst) end
      end
    end
  elseif p.manual then
    watch.last = "Beitrag per KLICK nicht im Kanal angekommen: Kanal beigetreten? Text zu lang?"
    flog(watch.last)
    if BG and BG.Print then BG.Print(BG.T("fe_post_missing")) end
  else
    -- automatischer Beitrag blockiert: ab jetzt beim naechsten Klick/Tastendruck mitsenden
    watch.last = "automatischer Beitrag nicht angekommen: ab jetzt Mitsenden beim naechsten Klick"
    flog(watch.last)
    if BG and BG.db then
      BG.db.foreverClickPost = "hook"
      if R and R.ClickPost then
        local id, n, inst = R.PickChannel()
        if id then R.ClickPost(p.msg, id, inst) end
      end
    end
  end
end)

-- ---------------------------------------------------------------- Beitrag beim naechsten Klick / Tastendruck mitsenden
-- Der Client sperrt Beitraege in oeffentliche Kanaele nur fuer Zeitgeber. Was in der Verarbeitung eines Klicks oder Tastendrucks
-- laeuft, zaehlt als Eingabe des Spielers. Darum wartet der faellige Beitrag und geht beim naechsten Klick in die Spielwelt, bei
-- einer Bewegungs-, Sprung- oder Fertigkeitstaste raus (Mitlesen per hooksecurefunc, es wird nichts ersetzt). Der Server-Betreiber
-- (OctoWoW) hat das ausdruecklich erlaubt. Kommt der Beitrag trotzdem nicht an, faellt BananaGuild auf das Fenster mit dem Knopf zurueck.
local hook = { want = nil, queuedAt = 0, installed = false, fired = 0 }
G.BBPostOnClick = hook

function hook.Queue(msg, id, inst)
  hook.want = { msg = msg, id = id, inst = inst }
  hook.queuedAt = GetTime()
  flog("Beitrag wartet auf den naechsten Klick/Tastendruck: " .. string.sub(msg, 1, 50))
end

local function fire()
  -- wartender Schritt von Befoerdern/Degradieren: darf nur mit einer Eingabe des Spielers laufen
  local BGp = G.BananaGuild
  local P = BGp and BGp.Promo
  if P and P.Tick and (P.cur or table.getn(P.queue) > 0) then pcall(P.Tick, true) end
  local w = hook.want
  if not w then return end
  local BG = G.BananaGuild
  if not BG or not BG.db or BG.db.foreverClickPost ~= "hook" then hook.want = nil return end
  -- nicht im Kampf, wenn die Einstellung "Im Kampf nicht posten" gilt (der Beitrag bleibt dann liegen)
  if BG.db.recruit and BG.db.recruit.skipCombat and G.UnitAffectingCombat and G.UnitAffectingCombat("player") then return end
  -- zu alt (kein Klick seit mehr als 15 Minuten): verwerfen, der naechste Beitrag kommt mit dem naechsten Intervall
  if GetTime() - hook.queuedAt > 900 then hook.want = nil return end
  hook.want = nil
  hook.fired = hook.fired + 1
  if BG.Recruit and BG.Recruit.SendPost then BG.Recruit.SendPost(w.msg, w.id, w.inst, "hook") end
end

function hook.Install()
  if hook.installed or not G.hooksecurefunc then return end
  hook.installed = true
  local names = { "MoveForwardStart", "MoveBackwardStart", "StrafeLeftStart", "StrafeRightStart", "TurnLeftStart", "TurnRightStart",
    "JumpOrAscendStart", "CameraOrSelectOrMoveStart", "TurnOrActionStart", "UseAction", "ToggleAutoRun" }
  local ok = {}
  for i = 1, table.getn(names) do
    local n = names[i]
    if type(G[n]) == "function" and pcall(G.hooksecurefunc, n, fire) then ok[table.getn(ok) + 1] = n end
  end
  if G.WorldFrame and G.WorldFrame.HookScript then
    if pcall(G.WorldFrame.HookScript, G.WorldFrame, "OnMouseDown", fire) then ok[table.getn(ok) + 1] = "WorldFrame:OnMouseDown" end
  end
  hook.names = ok
  flog("Klick-Mitsenden eingehaengt in: " .. table.concat(ok, ", "))
end

-- jeder Klick auf einen BananaGuild-Knopf zaehlt als Eingabe (Knopf-Klick = Hardware-Ereignis)
G.BBFrameHook = function(f, name)
  if name and string.sub(name, 1, 11) == "BananaGuild" and f.HookScript then pcall(f.HookScript, f, "OnClick", fire) end
end

-- erst einhaengen, wenn BananaGuild geladen ist
do
  local hf = G.BBCreateFrame("Frame", "BananaGuildForeverHookFrame")
  pcall(hf.RegisterEvent, hf, "PLAYER_LOGIN")
  hf:SetScript("OnEvent", function()
    -- aeltere Fassung speicherte "true" fuer den Fenster-Modus: neu anfangen (automatisch, dann Mitsenden, dann Fenster)
    local BG = G.BananaGuild
    if BG and BG.db and BG.db.foreverClickPost == true then BG.db.foreverClickPost = nil end
    -- Standard: Fenster zum Anklicken (der Spieler waehlt selbst per /bgfe mode auto|hook|popup)
    if BG and BG.db and BG.db.foreverClickPost == nil and not BG.db.foreverModeSet then BG.db.foreverClickPost = "popup" end
    hook.Install()
  end)
end


-- ---------------------------------------------------------------- Rang aendern ueber einen sicheren Makro-Knopf
-- C_GuildInfo.Promote/Demote sind im Forever-Client nur der Blizzard-Oberflaeche erlaubt (ADDON_ACTION_FORBIDDEN, auch bei echtem Klick).
-- Ein SecureActionButton mit Makrotext "/gpromote Name" (je Schritt eine Zeile) fuehrt den Gildenbefehl ueber Blizzards sicheren Weg aus.
-- Der Spieler klickt den Knopf selbst. Rueckmeldung: onClick (nach dem Klick) / onCancel.
local rw
local function rwBuild()
  rw = G.BBCreateFrame("Frame", "BananaGuildRankWin", G.UIParent)
  rw:SetWidth(380)
  rw:SetPoint("TOP", G.UIParent, "TOP", 0, -140)
  rw:SetFrameStrata("DIALOG")
  if rw.SetBackdrop then
    rw:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
      tile = true, tileSize = 32, edgeSize = 24, insets = { left = 6, right = 6, top = 6, bottom = 6 } })
  end
  rw.text = rw:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  rw.text:SetPoint("TOP", rw, "TOP", 0, -18)
  rw.text:SetWidth(340)
  rw.btns = {}
  rw.cancel = G.BBCreateFrame("Button", "BananaGuildRankCancel", rw, "UIPanelButtonTemplate")
  rw.cancel:SetWidth(120) rw.cancel:SetHeight(22)
  rw.cancel:SetText("Abbrechen")
  rw.cancel:SetScript("OnClick", function()
    local cb = rw.onCancel
    rw.onClick = nil rw.onCancel = nil
    rw:Hide()
    if cb then pcall(cb) end
  end)
end
local function rwBtn(k)
  local b = rw.btns[k]
  if b then return b end
  b = G.BBCreateFrame("Button", "BananaGuildRankBtn" .. k, rw, "SecureActionButtonTemplate,UIPanelButtonTemplate")
  b:SetWidth(300) b:SetHeight(24)
  pcall(b.RegisterForClicks, b, "LeftButtonUp", "LeftButtonDown")
  b:SetAttribute("type", "macro")
  local kk = k
  b:SetScript("PostClick", function(self)
    self:Disable()
    flog("Rang-Makro Schritt " .. kk .. " geklickt: " .. tostring(rw.macro))
    local cb = rw.onClick
    if cb then pcall(cb, kk) end
  end)
  rw.btns[k] = b
  return b
end

-- steps = Zahl der Raenge; ein Knopf je Schritt (nur der naechste ist anklickbar), das Fenster bleibt bis zum Ende offen
function G.BBRankMacro(name, up, steps, toName, onClick, onCancel)
  if G.InCombatLockdown and G.InCombatLockdown() then
    if onCancel then onCancel() end
    return false
  end
  if not rw then rwBuild() end
  steps = steps or 1
  if steps < 1 then steps = 1 end
  local cmd = up and "/gpromote " or "/gdemote "
  rw.macro = cmd .. name
  for k = 1, table.getn(rw.btns) do rw.btns[k]:Hide() end
  for k = 1, steps do
    local b = rwBtn(k)
    b:SetAttribute("macrotext", cmd .. name)
    b:SetText((up and "Schritt " or "Schritt ") .. k .. " von " .. steps .. ": " .. (up and "bef\195\182rdern" or "degradieren"))
    b:ClearAllPoints()
    b:SetPoint("TOP", rw, "TOP", 0, -48 - (k - 1) * 28)
    b:Show()
    if k == 1 then b:Enable() else b:Disable() end
  end
  rw.steps = steps
  rw.next = 1
  rw.cancel:ClearAllPoints()
  rw.cancel:SetPoint("BOTTOM", rw, "BOTTOM", 0, 14)
  rw:SetHeight(48 + steps * 28 + 46)
  rw.text:SetText((up and "Bef\195\182rdern: " or "Degradieren: ") .. name .. " > " .. tostring(toName))
  rw.onClick = onClick rw.onCancel = onCancel
  rw:Show()
  flog("Rang-Fenster: " .. rw.macro .. " x" .. steps)
  return true
end

-- der Rang hat sich geaendert: naechsten Knopf freigeben
function G.BBRankAdvance()
  if not rw or not rw:IsShown() then return end
  rw.next = (rw.next or 1) + 1
  local b = rw.btns[rw.next]
  if b and rw.next <= (rw.steps or 0) then b:Enable() end
end

function G.BBRankClose()
  if rw then rw.onClick = nil rw.onCancel = nil rw:Hide() end
end

-- ---------------------------------------------------------------- Diagnose: /bgfe
local win, edit
local function showText(text)
  if not win then
    local ok, f = pcall(CreateFrame, "Frame", "BananaGuildForeverWin", UIParent, "BackdropTemplate")
    win = ok and f or CreateFrame("Frame", "BananaGuildForeverWin", UIParent)
    win:SetWidth(660) win:SetHeight(470) win:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    win:SetFrameStrata("DIALOG") win:EnableMouse(true)
    if win.SetBackdrop then
      win:SetBackdrop({ bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background", edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32, insets = { left = 11, right = 12, top = 12, bottom = 11 } })
    end
    local okc, cb = pcall(CreateFrame, "Button", nil, win, "UIPanelCloseButton")
    if okc and cb then cb:SetPoint("TOPRIGHT", win, "TOPRIGHT", -4, -4) end
    local oks, sc = pcall(CreateFrame, "ScrollFrame", "BananaGuildForeverScroll", win, "UIPanelScrollFrameTemplate")
    local parent = (oks and sc) or win
    if oks and sc then sc:SetPoint("TOPLEFT", win, "TOPLEFT", 18, -34) sc:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -34, 18) end
    edit = CreateFrame("EditBox", "BananaGuildForeverEdit", parent)
    edit:SetMultiLine(true) edit:SetAutoFocus(false)
    if G.ChatFontNormal then edit:SetFontObject(G.ChatFontNormal) end
    edit:SetWidth(600) edit:SetHeight(420)
    if oks and sc then sc:SetScrollChild(edit) else edit:SetPoint("TOPLEFT", win, "TOPLEFT", 18, -34) end
    edit:SetScript("OnEscapePressed", function() win:Hide() end)
  end
  local _, nl = string.gsub(text, "\n", "\n")
  edit:SetHeight(math.max(420, (nl + 2) * 14))
  edit:SetText(text)
  win:Show()
end

-- Lua 5.0 kennt kein "..." im Ausdruck: die Werte kommen als Tabelle { f() }
local function packed(t)
  local parts = {}
  local n = table.getn(t)
  for i = 1, math.min(n, 17) do
    local v = t[i]
    if type(v) == "string" then v = '"' .. string.sub(v, 1, 40) .. '"' end
    parts[i] = tostring(v)
  end
  return table.concat(parts, " | ")
end

local function exists(name)
  local f = G[name]
  if f == nil then return "FEHLT" end
  return "da (" .. type(f) .. ")"
end

local function report()
  local o = {}
  local function add(x) o[table.getn(o) + 1] = x end
  add("== BananaGuild Forever Diagnose " .. (date and date("%H:%M:%S") or "") .. " ==")
  if G.GetBuildInfo then add("Client: " .. packed({ G.GetBuildInfo() })) end
  add("BananaGuild geladen: " .. tostring(G.BananaGuild and G.BananaGuild.loaded) .. "  Version " .. tostring(G.BananaGuild and G.BananaGuild.version))
  add("Fehler in BananaGuild: " .. tostring(G.BananaGuild and G.BananaGuild.errors and table.getn(G.BananaGuild.errors) or "?"))
  if G.BananaGuild and G.BananaGuild.errors then
    for i = 1, math.min(table.getn(G.BananaGuild.errors), 8) do add("   " .. tostring(G.BananaGuild.errors[i])) end
  end
  add("")
  add("-- Gilde --")
  add("IsInGuild: " .. packed({ G.IsInGuild and G.IsInGuild() }))
  add("GetGuildInfo(player): " .. packed({ G.GetGuildInfo and G.GetGuildInfo("player") }))
  add("GetNumGuildMembers: " .. packed({ G.GetNumGuildMembers and G.GetNumGuildMembers() }))
  add("GuildControlGetNumRanks: " .. packed({ G.GuildControlGetNumRanks and G.GuildControlGetNumRanks() }))
  for i = 1, 3 do
    if G.GetGuildRosterInfo then
      local r = { G.GetGuildRosterInfo(i) }
      add("Roster " .. i .. " (roh): " .. packed(r))
      add("Roster " .. i .. " (BBGuildRosterInfo): " .. packed({ G.BBGuildRosterInfo(i) }))
    end
  end
  if G.GetGuildRosterLastOnline then add("GetGuildRosterLastOnline(1): " .. packed({ pcall(G.GetGuildRosterLastOnline, 1) })) end
  add("")
  add("-- Rechte (nur Ergebnis, keine Aktion) --")
  local rights = { "CanGuildInvite", "CanGuildPromote", "CanGuildDemote", "CanGuildRemove", "CanEditPublicNote" }
  for i = 1, table.getn(rights) do
    local f = G[rights[i]]
    add(rights[i] .. ": " .. (f and packed({ pcall(f) }) or "FEHLT"))
  end
  add("")
  add("-- Funktionen, die BananaGuild braucht --")
  local names = { "GuildInviteByName", "GuildUninviteByName", "GuildUninvite", "GuildPromote", "GuildDemote", "GuildPromoteByName",
    "GuildDemoteByName", "GuildRosterSetPublicNote", "GuildRoster", "SendAddonMessage", "SendChatMessage", "GetChannelName",
    "SendWho", "GetWhoInfo", "GetNumWhoResults", "SetWhoToUI", "GetNumRaidMembers", "GetRaidRosterInfo", "IsInInstance",
    "GetRealZoneText", "GetNumAddOns", "GetAddOnInfo", "GetAddOnMetadata", "IsAddOnLoaded", "hooksecurefunc", "PlaySoundFile",
    "issecretvalue", "BBCreateFrame", "BBGetGlobal", "BBgfind", "BBGuildRosterInfo" }
  for i = 1, table.getn(names) do add(names[i] .. ": " .. exists(names[i])) end
  add("C_GuildInfo: " .. exists("C_GuildInfo") .. "  C_FriendList: " .. exists("C_FriendList") .. "  C_ChatInfo: " .. exists("C_ChatInfo") .. "  Menu: " .. exists("Menu"))
  if type(G.C_GuildInfo) == "table" then
    local keys, n = {}, 0
    for k in pairs(G.C_GuildInfo) do n = n + 1 keys[n] = k end
    table.sort(keys)
    add("C_GuildInfo: " .. table.concat(keys, ", "))
  end
  add("")
  add("-- Gildensuche (Kanal-Beitraege) --")
  add("Modus (nil = automatisch, hook = beim naechsten Klick/Taste, popup = Fenster): " .. tostring(G.BananaGuild and G.BananaGuild.db and G.BananaGuild.db.foreverClickPost))
  add("eingehaengt in: " .. tostring(G.BBPostOnClick and G.BBPostOnClick.names and table.concat(G.BBPostOnClick.names, ", ")) .. "   mitgesendet: " .. tostring(G.BBPostOnClick and G.BBPostOnClick.fired) .. "   wartet: " .. tostring(G.BBPostOnClick and G.BBPostOnClick.want ~= nil))
  add("letzte Pruefung: " .. tostring(watch.last))
  add("")
  add("-- Addon-Nachrichten --")
  if G.C_ChatInfo and G.C_ChatInfo.IsAddonMessagePrefixRegistered then
    add("Prefix BGLD registriert: " .. packed({ pcall(G.C_ChatInfo.IsAddonMessagePrefixRegistered, "BGLD") }))
  end
  add("")
  add(G.BananaForever and G.BananaForever.Report and G.BananaForever.Report() or "(kein BananaForever-Fehlerbericht)")
  return table.concat(o, "\n")
end

G.SLASH_BGFE1 = "/bgfe"
G.SlashCmdList["BGFE"] = function(msg)
  local _, _, rk, rn, rd, rf = string.find(msg or "", "^(rank)%s+(%S+)%s+(%S+)%s*(%S*)")
  if rk then
    -- Test direkt aus dem Befehl (Eingabe des Spielers): /bgfe rank Name up|down [name]
    local f = (rd == "up") and G.C_GuildInfo.Promote or G.C_GuildInfo.Demote
    local ok, err = pcall(G.BBRankCall, rd, f, rn, rf == "name")
    DEFAULT_CHAT_FRAME:AddMessage("BananaGuild rank-Test: " .. tostring(ok) .. " " .. tostring(err) .. " (Details: /bgfe, Protokoll)")
    return
  end
  local _, _, md = string.find(msg or "", "^mode%s+(%S+)")
  if md == "auto" or md == "hook" or md == "popup" then
    if G.BananaGuild and G.BananaGuild.db then
      G.BananaGuild.db.foreverClickPost = (md ~= "auto") and md or nil
      G.BananaGuild.db.foreverModeSet = true
    end
    DEFAULT_CHAT_FRAME:AddMessage("BananaGuild: Gildensuche-Modus = " .. md .. " (popup = Fenster zum Anklicken, hook = beim naechsten Klick/Taste, auto = automatisch senden)")
    return
  end
  if msg == "auto" then
    -- automatische Beitraege wieder versuchen (Klick-Modus aus)
    if G.BananaGuild and G.BananaGuild.db then G.BananaGuild.db.foreverClickPost = nil G.BananaGuild.db.foreverModeSet = true end
    DEFAULT_CHAT_FRAME:AddMessage("BananaGuild: Modus zurueckgesetzt, der naechste Beitrag wird wieder automatisch gesendet und geprueft")
    return
  end
  showText(report())
end
flog("Guild_Forever.lua geladen")
