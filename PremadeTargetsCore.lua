local ADDON, ns = ...

local Core = {}
ns.PremadeTargetsCore = Core

-- People of one mercenary crew (catalog `merc_crews`) on one side before the
-- side counts as that crew: fewer is a coincidence, not a group.
Core.CREW_MIN = 4

local function validName(name)
    return type(name) == "string" and name ~= "" and not name:find("[\r\n]")
end

function Core.NormalizeName(name, realm)
    if not validName(name) then return nil end
    if name:find("-", 1, true) then return name end
    if type(realm) == "string" and realm ~= "" then
        return name .. "-" .. realm
    end
    return name
end

-- ── Personal watchlist ───────────────────────────────────────────────────
-- Players the OWNER of this client chose to keep an eye on. Purely local: it
-- lives in its own SavedVariable, never reaches the server, and never touches
-- the premade verdict, the counters or the catalog. Modelled on PremadeAlert's
-- ``lookupRaidLead`` — a separate, independent table rather than something
-- mixed into the catalog index, because the catalog index is CACHED on the
-- catalog's generated_at (PremadeTargets:RebuildCatalog) and would not notice an
-- edit to this list at all — never, for a client running the neutral stub
-- catalog whose generated_at is 0.
Core.WATCH_MAX = 200

-- Turn whatever the player pasted into the key the scoreboard will produce.
--
-- Deliberately NOT Core.NormalizeName: that one takes a scoreboard string, which
-- is already clean. Pasted text is not. Measured failure modes, all silent:
--   "Bob "                -> key "Bob -Realm", macro "/targetexact Bob -Realm"
--   "bob"                 -> key "bob-Realm", never equal to the board's "Bob-…"
--   "Bob-Twisting Nether" -> kept verbatim, board says "Bob-TwistingNether"
--   "|Hplayer:Bob|h[Bob]|h" (a chat link) -> escapes into the macro and the UI
--
-- Returns (key, nil) or (nil, reason).
function Core.NormalizeWatchInput(raw, realm)
    if type(raw) ~= "string" then return nil, "empty" end
    local s = raw:gsub("[\r\n\t]", " ")
    -- Chat hyperlink: |Hplayer:Name-Realm:…|h[Name]|h — take the payload, which
    -- carries the realm; the bracketed display half usually does not.
    local linked = s:match("|Hplayer:([^:|]+)")
    if linked then s = linked end
    s = s:gsub("|%a", ""):gsub("|", "")   -- strip any remaining escape sequences
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    s = s:gsub("^%[", ""):gsub("%]$", "")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil, "empty" end

    local name, rlm = s:match("^(.-)%-(.*)$")
    if name then
        name = name:gsub("%s+$", "")
        -- WoW writes cross-realm names with the realm's spaces removed, and the
        -- collector mirrors that (Collector.lua). Match it or nothing lines up.
        rlm = rlm:gsub("%s", "")
    else
        name, rlm = s, (type(realm) == "string" and realm:gsub("%s", "")) or ""
    end
    if name == "" or name:find("%s") or rlm == "" then return nil, "malformed" end

    -- Capitalise the first letter ONLY when it is ASCII. strupper in WoW's Lua
    -- is byte-wise, so it mangles UTF-8: a Cyrillic name must be pasted in its
    -- exact spelling, and the tooltip says so.
    local first = name:sub(1, 1)
    if first:match("%a") then name = first:upper() .. name:sub(2) end
    return name .. "-" .. rlm, nil
end

-- ── Personal lists (PremadeIQ_Watch version 2) ───────────────────────────
-- docs/plans/plan-2026-12-11-watchlist-sync.md. Named lists of players, each
-- player on ONE list, with a note. Every field two devices can edit on their
-- own (the note, the list, being on it at all) carries the server-clock second
-- it was written (noteAt / listAt / presentAt): the account copy merges them
-- field by field, the newer write winning. With "Keep in my account" on, a
-- removal is a tombstone (`deleted = true`) until the account confirms it —
-- otherwise the next sync would hand the player straight back.
--
--   players[key] = { name, note, noteAt, list, listAt, presentAt, deleted }
--   lists[id]    = { name, color, order, metaAt, presentAt, deleted }
--
-- "default" always exists and cannot be removed; its name is the translated
-- "General" unless the player renamed it.
Core.WATCH_VERSION = 2
Core.DEFAULT_LIST = "default"
Core.LIST_MAX = 12
Core.NOTE_MAX = 200        -- bytes; cut on a UTF-8 boundary
Core.LIST_NAME_MAX = 40
Core.LIST_COLORS = { "e05252", "e0a030", "d8d040", "5cc05c", "40b0c8", "5080e0", "a070e0", "c0c0c0" }

function Core.Now()
    if GetServerTime then
        local ok, t = pcall(GetServerTime)
        if ok and type(t) == "number" then return t end
    end
    if time then return time() end
    return os and os.time and os.time() or 0
end

-- Longest prefix of `s` of at most `n` bytes that does not split a character.
function Core.Utf8Cut(s, n)
    if #s <= n then return s end
    local i = n
    while i > 0 do
        local b = s:byte(i + 1)
        if not b or b < 0x80 or b >= 0xC0 then break end
        i = i - 1
    end
    return s:sub(1, i)
end

-- One line of plain text: no control characters, no `|` (a WoW escape would
-- recolour or hyperlink the tooltip — the server drops it the same way).
function Core.CleanText(s, n)
    if type(s) ~= "string" then return "" end
    s = s:gsub("[%c|]", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return Core.Utf8Cut(s, n)
end

local function live(rec)
    return type(rec) == "table" and not rec.deleted
end
Core.WatchLive = live

local function num(v) return tonumber(v) or 0 end

-- Bring any shape of the table to version 2 in place. v1 entries land on the
-- default list; their presence is stamped `now`, so turning "Keep in my
-- account" on uploads them instead of letting an older account copy win.
function Core.WatchEnsure(watch, now)
    if type(watch) ~= "table" then watch = {} end
    now = now or Core.Now()
    if type(watch.players) ~= "table" then watch.players = {} end
    if type(watch.guilds) ~= "table" then watch.guilds = {} end
    if type(watch.lists) ~= "table" then watch.lists = {} end
    local d = watch.lists[Core.DEFAULT_LIST]
    if type(d) ~= "table" then
        d = { order = 0, metaAt = 0, presentAt = 0 }
        watch.lists[Core.DEFAULT_LIST] = d
    end
    d.deleted = nil
    local upgrade = (tonumber(watch.version) or 1) < Core.WATCH_VERSION
    for key, rec in pairs(watch.players) do
        if type(rec) ~= "table" then
            rec = { name = key }
            watch.players[key] = rec
        end
        if type(rec.name) ~= "string" then rec.name = key end
        if type(rec.note) ~= "string" then rec.note = "" end
        if type(rec.list) ~= "string" then rec.list = Core.DEFAULT_LIST end
        rec.noteAt, rec.listAt = num(rec.noteAt), num(rec.listAt)
        if upgrade or rec.presentAt == nil then rec.presentAt = now end
    end
    watch.version = Core.WATCH_VERSION
    return watch
end

-- ``{ [key] = true }`` for the roster filter. Defensive about the shape: the
-- SavedVariable may be absent (first run) or hand-edited.
function Core.WatchIndex(watch, realm)
    local index = {}
    local players = type(watch) == "table" and watch.players or nil
    if type(players) ~= "table" then return index end
    for key, rec in pairs(players) do
        if rec == true or live(rec) then
            local name = (type(rec) == "table" and rec.name) or key
            local k = Core.NormalizeName(name, realm)
            if k then index[k] = true end
        end
    end
    return index
end

local function liveCount(players)
    local n = 0
    for _, rec in pairs(players) do
        if live(rec) then n = n + 1 end
    end
    return n
end

-- A live list id, or the default one: an entry pointing at a removed or
-- unknown list is SHOWN on the default list, never rewritten for it.
function Core.ResolveList(watch, id)
    local lists = type(watch) == "table" and watch.lists or nil
    if type(id) == "string" and type(lists) == "table" and live(lists[id]) then return id end
    return Core.DEFAULT_LIST
end

-- Mutation lives here, not in the UI, so it is testable: the Lua test harness
-- loads this file alone, with no WoW API at all.
-- Returns (true, key) or (false, reason) where reason is
-- "empty" | "malformed" | "duplicate" | "full".
function Core.AddWatch(watch, raw, realm, listId, note, now)
    if type(watch) ~= "table" then return false, "empty" end
    watch.players = type(watch.players) == "table" and watch.players or {}
    local key, reason = Core.NormalizeWatchInput(raw, realm)
    if not key then return false, reason end
    now = now or Core.Now()
    local rec = watch.players[key]
    if live(rec) then return false, "duplicate" end
    if liveCount(watch.players) >= Core.WATCH_MAX then return false, "full" end
    local list = Core.ResolveList(watch, listId)
    watch.players[key] = {
        name = key, note = Core.CleanText(note, Core.NOTE_MAX), noteAt = now,
        list = list, listAt = now, presentAt = now,
    }
    return true, key
end

-- change = { note = "…" } and/or { list = "id" }.
function Core.EditWatch(watch, key, change, now)
    local rec = type(watch) == "table" and type(watch.players) == "table" and watch.players[key]
    if not live(rec) or type(change) ~= "table" then return false end
    now = now or Core.Now()
    if change.note ~= nil then
        rec.note, rec.noteAt = Core.CleanText(change.note, Core.NOTE_MAX), now
    end
    if change.list ~= nil then
        rec.list, rec.listAt = Core.ResolveList(watch, change.list), now
    end
    return true
end

function Core.RemoveWatch(watch, key, now)
    local players = type(watch) == "table" and watch.players or nil
    if type(players) ~= "table" or key == nil or not live(players[key]) then
        return false
    end
    if watch.sync == true then
        -- Kept as a removal until the account has it too; the note goes now.
        local rec = players[key]
        rec.deleted, rec.presentAt, rec.note = true, now or Core.Now(), ""
    else
        players[key] = nil
    end
    return true
end

function Core.WatchCount(watch)
    local players = type(watch) == "table" and watch.players or nil
    if type(players) ~= "table" then return 0 end
    return liveCount(players)
end

-- Sorted keys, so the lists do not reshuffle between openings.
function Core.WatchList(watch, listId)
    local players = type(watch) == "table" and watch.players or nil
    local out = {}
    if type(players) ~= "table" then return out end
    for key, rec in pairs(players) do
        if live(rec) and (listId == nil or Core.ResolveList(watch, rec.list) == listId) then
            out[#out + 1] = key
        end
    end
    table.sort(out)
    return out
end

-- ── Lists ──
local function asciiFold(s) return (s or ""):lower() end

-- Live lists in display order: { {id, name, color, order}, ... }, default first.
function Core.ListsInOrder(watch)
    local out = {}
    local lists = type(watch) == "table" and watch.lists or nil
    if type(lists) ~= "table" then
        return { { id = Core.DEFAULT_LIST, order = 0 } }
    end
    local hasDefault = false
    for id, l in pairs(lists) do
        if type(id) == "string" and live(l) then
            if id == Core.DEFAULT_LIST then hasDefault = true end
            out[#out + 1] = { id = id, name = l.name, color = l.color,
                              order = (id == Core.DEFAULT_LIST) and -1 or num(l.order) }
        end
    end
    if not hasDefault then out[#out + 1] = { id = Core.DEFAULT_LIST, order = -1 } end
    table.sort(out, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.id < b.id
    end)
    return out
end

function Core.ListColor(watch, id)
    local lists = type(watch) == "table" and watch.lists or nil
    local l = type(lists) == "table" and lists[Core.ResolveList(watch, id)] or nil
    local c = type(l) == "table" and l.color
    if type(c) == "string" and c:match("^%x%x%x%x%x%x$") then return c end
    if Core.ResolveList(watch, id) == Core.DEFAULT_LIST then return "c0c0c0" end
    return Core.LIST_COLORS[(num(l and l.order) % #Core.LIST_COLORS) + 1]
end

-- Returns (true, id) or (false, "empty" | "duplicate" | "full").
function Core.AddList(watch, name, now, suffix)
    if type(watch) ~= "table" then return false, "empty" end
    Core.WatchEnsure(watch, now)
    name = Core.CleanText(name, Core.LIST_NAME_MAX)
    if name == "" then return false, "empty" end
    local liveN, maxOrder = 0, 0
    for _, l in pairs(watch.lists) do
        if live(l) then
            liveN = liveN + 1
            if asciiFold(l.name) == asciiFold(name) then return false, "duplicate" end
            if num(l.order) > maxOrder then maxOrder = num(l.order) end
        end
    end
    if liveN >= Core.LIST_MAX then return false, "full" end
    now = now or Core.Now()
    local id = ("c%d%s"):format(now, suffix or "")
    local n = 0
    while watch.lists[id] do n = n + 1; id = ("c%d%s%d"):format(now, suffix or "", n) end
    local order = maxOrder + 1
    watch.lists[id] = {
        name = name, color = Core.LIST_COLORS[(order - 1) % #Core.LIST_COLORS + 1],
        order = order, metaAt = now, presentAt = now,
    }
    return true, id
end

function Core.RenameList(watch, id, name, now)
    local l = type(watch) == "table" and type(watch.lists) == "table" and watch.lists[id]
    name = Core.CleanText(name, Core.LIST_NAME_MAX)
    if not live(l) or name == "" then return false end
    for other, o in pairs(watch.lists) do
        if other ~= id and live(o) and asciiFold(o.name) == asciiFold(name) then
            return false, "duplicate"
        end
    end
    l.name, l.metaAt = name, now or Core.Now()
    return true
end

function Core.SetListColor(watch, id, color, now)
    local l = type(watch) == "table" and type(watch.lists) == "table" and watch.lists[id]
    if not live(l) or type(color) ~= "string" or not color:match("^%x%x%x%x%x%x$") then
        return false
    end
    l.color, l.metaAt = color, now or Core.Now()
    return true
end

-- Its players move to the default list (never silently dropped); the default
-- list itself cannot go. A removed list is final: its id is never reused.
function Core.RemoveList(watch, id, now)
    local l = type(watch) == "table" and type(watch.lists) == "table" and watch.lists[id]
    if id == Core.DEFAULT_LIST or not live(l) then return false end
    now = now or Core.Now()
    for _, rec in pairs(watch.players or {}) do
        if live(rec) and rec.list == id then rec.list, rec.listAt = Core.DEFAULT_LIST, now end
    end
    if watch.sync == true then
        l.deleted, l.presentAt = true, now
    else
        watch.lists[id] = nil
    end
    return true
end

-- ── Merge with the account copy (WatchSync.lua) ──
-- `ws` is what the Uploader wrote: { generated_at, server_time, account,
-- epoch, lists = {[id]=…}, entries = {[name]=…}, list_aliases, rejected,
-- alts }. Field by field, the newer write wins and a tie goes to the account.
--
-- Missing from the answer never means removed: only an explicit removal
-- (present = false) removes. And only while the answer comes from the SAME
-- account copy as last time (account + epoch): a different account, or a copy
-- the site deleted and started over, is merged as a union — nothing removed
-- on its say-so — and the next upload fills it.
--
-- Returns true when merged, or false, reason ("off" | "none").
function Core.MergeWatchFromServer(watch, ws)
    if type(watch) ~= "table" or watch.sync ~= true then return false, "off" end
    if type(ws) ~= "table" or num(ws.generated_at) == 0
            or type(ws.epoch) ~= "string" or type(ws.account) ~= "string" then
        return false, "none"
    end
    Core.WatchEnsure(watch)
    local same = watch.syncAccount == ws.account and watch.syncEpoch == ws.epoch

    for id, s in pairs(type(ws.lists) == "table" and ws.lists or {}) do
        if type(id) == "string" and type(s) == "table" then
            local l = watch.lists[id]
            if s.present == false then
                if same and id ~= Core.DEFAULT_LIST and live(l) then
                    l.deleted, l.presentAt = true, num(s.presentAt)
                elseif same and l and l.deleted then
                    watch.lists[id] = nil          -- removal confirmed
                end
            elseif l == nil then
                watch.lists[id] = { name = s.name, color = s.color, order = num(s.order),
                                    metaAt = num(s.metaAt), presentAt = num(s.presentAt) }
            elseif live(l) and num(s.metaAt) >= num(l.metaAt) then
                l.name, l.color, l.order, l.metaAt = s.name, s.color, num(s.order), num(s.metaAt)
            end
        end
    end

    -- Two devices made a list of the same name: the account kept one.
    for src, dst in pairs(type(ws.list_aliases) == "table" and ws.list_aliases or {}) do
        if type(src) == "string" and type(dst) == "string" and src ~= Core.DEFAULT_LIST then
            for _, rec in pairs(watch.players) do
                if type(rec) == "table" and rec.list == src then rec.list = dst end
            end
            watch.lists[src] = nil
        end
    end

    local byFold = {}
    for key in pairs(watch.players) do byFold[asciiFold(key)] = key end
    for name, s in pairs(type(ws.entries) == "table" and ws.entries or {}) do
        if type(name) == "string" and type(s) == "table" then
            local key = watch.players[name] and name or byFold[asciiFold(name)]
            local rec = key and watch.players[key]
            local present = s.present ~= false
            if type(rec) ~= "table" then
                if present then
                    watch.players[name] = {
                        name = name, note = Core.CleanText(s.note, Core.NOTE_MAX),
                        noteAt = num(s.noteAt), list = type(s.list) == "string" and s.list
                        or Core.DEFAULT_LIST, listAt = num(s.listAt), presentAt = num(s.presentAt),
                    }
                end
            else
                if type(s.note) == "string" and num(s.noteAt) >= num(rec.noteAt) then
                    rec.note, rec.noteAt = Core.CleanText(s.note, Core.NOTE_MAX), num(s.noteAt)
                end
                if type(s.list) == "string" and num(s.listAt) >= num(rec.listAt) then
                    rec.list, rec.listAt = s.list, num(s.listAt)
                end
                if num(s.presentAt) >= num(rec.presentAt) then
                    if present then
                        rec.deleted, rec.presentAt = nil, num(s.presentAt)
                    elseif same then
                        watch.players[key] = nil   -- removed, and the account agrees
                    end
                end
            end
        end
    end

    watch.syncAccount, watch.syncEpoch = ws.account, ws.epoch
    watch.syncedAt = num(ws.server_time)
    local rej = type(ws.rejected) == "table" and ws.rejected or {}
    watch.rejected = {
        lists = type(rej.lists) == "table" and #rej.lists or 0,
        entries = type(rej.entries) == "table" and #rej.entries or 0,
    }
    return true
end

-- Alts of listed players, from the account copy: { [altKey] = listedKey }.
-- Only for the copy this table was merged with — another account's alts are
-- not ours to show — and never for a name that is itself on a list.
function Core.AltsIndex(watch, ws, realm)
    local out = {}
    if type(watch) ~= "table" or watch.sync ~= true or type(ws) ~= "table"
            or type(ws.alts) ~= "table" or ws.account ~= watch.syncAccount then
        return out
    end
    local byFold = {}
    for key, rec in pairs(watch.players or {}) do
        if live(rec) then byFold[asciiFold(key)] = key end
    end
    for listed, alts in pairs(ws.alts) do
        local key = type(listed) == "string" and byFold[asciiFold(listed)]
        if key and type(alts) == "table" then
            for _, alt in ipairs(alts) do
                local k = Core.NormalizeName(alt, realm)
                if k and not byFold[asciiFold(k)] and not out[k] then out[k] = key end
            end
        end
    end
    return out
end

-- The scoreboard rows that are on the player's lists, directly or as an alt
-- of a listed player. Sorted by list (display order), then enemies first,
-- then name. `alts` from Core.AltsIndex.
function Core.FilterLists(rows, watch, alts, mySide, realm, myCanonicalName)
    local players = {}
    if type(rows) ~= "table" or type(watch) ~= "table" or type(watch.players) ~= "table" then
        return players
    end
    local byFold = {}
    for key, rec in pairs(watch.players) do
        if live(rec) then byFold[asciiFold(key)] = key end
    end
    if next(byFold) == nil then return players end
    local orderOf = {}
    for i, l in ipairs(Core.ListsInOrder(watch)) do orderOf[l.id] = i end
    local seen = {}
    for _, row in ipairs(rows) do
        if type(row) == "table" and validName(row.name) then
            local key = Core.NormalizeName(row.name, realm)
            if key and not seen[key] and key ~= myCanonicalName then
                local listed = byFold[asciiFold(key)]
                local altOf = nil
                if not listed and type(alts) == "table" and alts[key] then
                    listed, altOf = alts[key], alts[key]
                end
                local rec = listed and watch.players[listed]
                if live(rec) then
                    seen[key] = true
                    local listId = Core.ResolveList(watch, rec.list)
                    players[#players + 1] = {
                        name = row.name, canonicalName = key, classToken = row.classToken,
                        faction = row.faction,
                        side = (mySide ~= nil and row.faction ~= nil and row.faction == mySide)
                               and "ally" or "enemy",
                        sideKnown = mySide ~= nil and row.faction ~= nil,
                        list = listId, listOrder = orderOf[listId] or 0,
                        listed = listed, altOf = altOf, note = rec.note or "",
                    }
                end
            end
        end
    end
    table.sort(players, function(a, b)
        if a.listOrder ~= b.listOrder then return a.listOrder < b.listOrder end
        if a.side ~= b.side then return a.side == "enemy" end
        return a.canonicalName < b.canonicalName
    end)
    return players
end

function Core.ListSignature(players)
    local parts = {}
    for i, p in ipairs(players or {}) do
        parts[i] = tostring(p.name or "") .. "\30" .. tostring(p.side or "")
                   .. "\30" .. tostring(p.list or "") .. "\30" .. tostring(p.altOf or "")
    end
    return table.concat(parts, "\31")
end

-- ── Watched guilds ───────────────────────────────────────────────────────
-- The scoreboard carries no guild, so a guild is matched through
-- PremadeIQ_GuildMap: a character -> guild table the Uploader writes into the
-- addon folder (GuildMap.lua). The list of WATCHED guilds lives next to the
-- watched players, in PremadeIQ_Watch.guilds, and never leaves this computer.
--
-- Guild names repeat across realms, so an entry may carry the guild's realm
-- ("Top Gun-Ravencrest"). Guild names cannot contain a hyphen, realms can
-- (Azjol-Nerub), hence the split on the FIRST one. Matching ignores ASCII case
-- only: string.lower is byte-wise, which leaves UTF-8 alone.
Core.GUILD_WATCH_MAX = 50
Core.GUILD_MAP_VERSION = 1

local function fold(s) return (s or ""):lower() end

-- Returns (key, name, realm) or (nil, reason). `realm` is nil when not given.
function Core.NormalizeGuildInput(raw)
    if type(raw) ~= "string" then return nil, "empty" end
    local s = raw:gsub("[\r\n\t]", " "):gsub("|%a", ""):gsub("|", "")
    -- The game shows a guild as <Name>; take it with or without the brackets.
    s = s:gsub("[<>]", "")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return nil, "empty" end
    local name, realm = s:match("^(.-)%-(.*)$")
    if not name then name = s end
    name = name:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    if realm then
        realm = realm:gsub("%s", "")
        if realm == "" then return nil, "malformed" end
    end
    if name == "" then return nil, "malformed" end
    local key = realm and (name .. "-" .. realm) or name
    return key, name, realm
end

function Core.AddWatchGuild(watch, raw)
    if type(watch) ~= "table" then return false, "empty" end
    watch.guilds = type(watch.guilds) == "table" and watch.guilds or {}
    local key, name, realm = Core.NormalizeGuildInput(raw)
    if not key then return false, name end
    local n = 0
    for k in pairs(watch.guilds) do
        if fold(k) == fold(key) then return false, "duplicate" end
        n = n + 1
    end
    if n >= Core.GUILD_WATCH_MAX then return false, "full" end
    watch.guilds[key] = { name = name, realm = realm }
    return true, key
end

function Core.RemoveWatchGuild(watch, key)
    local guilds = type(watch) == "table" and watch.guilds or nil
    if type(guilds) ~= "table" or key == nil or guilds[key] == nil then return false end
    guilds[key] = nil
    return true
end

function Core.WatchGuildList(watch)
    local guilds = type(watch) == "table" and watch.guilds or nil
    local out = {}
    if type(guilds) ~= "table" then return out end
    for key in pairs(guilds) do out[#out + 1] = key end
    table.sort(out, function(a, b) return fold(a) < fold(b) end)
    return out
end

local function usableMap(map)
    return type(map) == "table" and map.version == Core.GUILD_MAP_VERSION
        and type(map.guilds) == "table" and type(map.players) == "table"
end

-- The guild record ({ name, realm? }) of one scoreboard key, or nil.
function Core.GuildOf(map, key)
    if not usableMap(map) or type(key) ~= "string" then return nil end
    local short, realm = key:match("^([^%-]+)%-(.+)$")
    if not short then return nil end
    local byRealm = map.players[realm]
    local idx = type(byRealm) == "table" and byRealm[short] or nil
    local g = idx and map.guilds[idx]
    return type(g) == "table" and type(g.name) == "string" and g or nil
end

-- Does a watch entry ({ name, realm? }) cover this guild record? An entry
-- without a realm takes the name on any realm. A guild whose realm the server
-- does not know yet (it fills in over a few days) is matched on the name too —
-- better a same-named stranger in the panel than a watched guild missing.
local function entryCovers(entry, g)
    if fold(entry.name) ~= fold(g.name) then return false end
    if not entry.realm or not g.realm then return true end
    return fold(entry.realm) == fold(g.realm)
end

-- Function(key) -> guild name, or nil when nothing is watched or there is no
-- map. Built per scan: the watch list is at most GUILD_WATCH_MAX entries, and
-- each lookup is one table walk from the scoreboard key, never a pass over the
-- ~23k-entry map.
function Core.GuildMatcher(watch, map)
    local guilds = type(watch) == "table" and watch.guilds or nil
    if type(guilds) ~= "table" or not next(guilds) or not usableMap(map) then return nil end
    local entries = {}
    for _, e in pairs(guilds) do
        if type(e) == "table" and type(e.name) == "string" then entries[#entries + 1] = e end
    end
    if #entries == 0 then return nil end
    return function(key)
        local g = Core.GuildOf(map, key)
        if not g then return nil end
        for _, e in ipairs(entries) do
            if entryCovers(e, g) then return g.name end
        end
        return nil
    end
end

-- Characters per guild index. One pass over the whole map: compute it once per
-- options refresh, never per scan.
function Core.GuildIndexCounts(map)
    if not usableMap(map) then return nil end
    local counts = {}
    for _, byRealm in pairs(map.players) do
        if type(byRealm) == "table" then
            for _, idx in pairs(byRealm) do
                counts[idx] = (counts[idx] or 0) + 1
            end
        end
    end
    return counts
end

-- How many characters the map knows for one watch entry — the options list
-- shows it, so a typo or an unknown guild is visible right away. nil = no map.
function Core.GuildKnownCount(map, entry, counts)
    if not usableMap(map) or type(entry) ~= "table" then return nil end
    counts = counts or Core.GuildIndexCounts(map)
    local n = 0
    for i, g in pairs(map.guilds) do
        if type(g) == "table" and type(g.name) == "string" and entryCovers(entry, g) then
            n = n + (counts[i] or 0)
        end
    end
    return n
end

local function addGroup(entry, groupId, label)
    if groupId == nil or not validName(label) or entry._groupSet[groupId] then return end
    entry._groupSet[groupId] = true
    entry.groups[#entry.groups + 1] = label
end

-- The "likely" tier (catalog rev 7): real shared history that has not reached
-- the server's confirmation bar. Kept in its OWN list on purpose — the UI reads
-- `#groups > 0` as "this is a premade member", and a maybe must never answer
-- that question yes.
local function addLikelyGroup(entry, groupId, label)
    if groupId == nil or not validName(label) or entry._likelySet[groupId] then return end
    entry._likelySet[groupId] = true
    entry.likelyGroups[#entry.likelyGroups + 1] = label
end

function Core.BuildCatalogIndex(catalog, realm)
    local index = {}
    -- Only the catalog itself is required. `leaders` used to be mandatory here,
    -- which would have thrown the whole index away for an owner who has marked
    -- only solo raid leaders and no premades yet — the two arrays are separate.
    if type(catalog) ~= "table" then
        return index
    end

    local function getEntry(name)
        local key = Core.NormalizeName(name, realm)
        if not key then return nil end
        local entry = index[key]
        if not entry then
            entry = {
                catalogName = name,
                isLeader = false,
                isLikely = false,
                groups = {},
                likelyGroups = {},
                _groupSet = {},
                _likelySet = {},
            }
            index[key] = entry
        end
        return entry
    end

    local groupNames = {}
    if type(catalog.leaders) == "table" then
    for _, leader in ipairs(catalog.leaders) do
        if type(leader) == "table" then
            local groupId = leader.leader_id or leader.guid or leader.name
            if groupId ~= nil and validName(leader.name) then
                if leader.guid == groupId or not groupNames[groupId] then
                    groupNames[groupId] = leader.name
                end
            end
        end
    end

    local function addMembers(members, groupId, groupLabel, likely)
        if type(members) ~= "table" then return end
        for _, member in ipairs(members) do
            if type(member) == "table" then
                local entry = getEntry(member.name)
                if entry then
                    if likely then
                        -- A confirmed pair is never also likely (the server
                        -- resolves that), but an alt seen under two leaders can
                        -- be: confirmed wins and the maybe stays silent.
                        if #entry.groups == 0 then entry.isLikely = true end
                        addLikelyGroup(entry, groupId, groupLabel)
                    else
                        entry.isLikely = false
                        addGroup(entry, groupId, groupLabel)
                    end
                end
            end
        end
    end

    for _, leader in ipairs(catalog.leaders) do
        if type(leader) == "table" then
            local groupId = leader.leader_id or leader.guid or leader.name
            local groupLabel = groupNames[groupId] or leader.name
            local entry = getEntry(leader.name)
            if entry then
                entry.isLeader = true
                addGroup(entry, groupId, groupLabel)
            end
            addMembers(leader.confirmed_members, groupId, groupLabel)
            addMembers(leader.likely_members, groupId, groupLabel, true)
        end
    end
    end

    -- Solo raid leaders ride in their OWN array. The server split them out so an
    -- already-installed addon could not read one as a premade leader and
    -- announce a premade (catalog rev 5) — so here they must never pick up
    -- `isLeader`, and never a group.
    --
    -- They are NOT mutually exclusive with premade membership: the server only
    -- bars kind="raid_lead" from being a roster's LEADER, so the same person is
    -- freely a confirmed member of somebody else's premade. Measured on live
    -- data, 21 of 47 raid-lead characters are. getEntry hands back that very
    -- same entry, which is exactly why it must be the only way an entry is ever
    -- created: a hand-rolled table without `groups`/`_groupSet` would blow up
    -- addGroup and the sort below — and that error escapes the pcall in
    -- RefreshFromScoreboard and wedges every later scan.
    if type(catalog.raid_leads) == "table" then
        for _, rl in ipairs(catalog.raid_leads) do
            if type(rl) == "table" then
                local entry = getEntry(rl.name)
                if entry then entry.isRaidLead = true end
            end
        end
    end

    -- Mercenary crews with no known leader (catalog rev 8): people who keep
    -- entering battles as mercenaries together. A crew is a key, never a
    -- group label — nobody in it is anybody's "leader". Through getEntry for
    -- the same reason as raid leads; the first crew to claim a name keeps it.
    if type(catalog.merc_crews) == "table" then
        for _, crew in ipairs(catalog.merc_crews) do
            if type(crew) == "table" and crew.id ~= nil and type(crew.members) == "table" then
                for _, member in ipairs(crew.members) do
                    if type(member) == "table" then
                        local entry = getEntry(member.name)
                        if entry and entry.crewId == nil then entry.crewId = crew.id end
                    end
                end
            end
        end
    end

    for _, entry in pairs(index) do
        table.sort(entry.groups)
        entry._groupSet = nil
    end
    return index
end

-- Both teams, tagged with which side of the scoreboard they sit on.
--
-- `mySide` is the viewer's own team in the scoreboard's 0=Horde/1=Alliance
-- space (GetBattlefieldArenaFaction — see PremadeTargets.lua). A row whose
-- `faction` is missing is dropped rather than guessed: PremadeAlert can afford
-- the permissive "unreadable → treat as enemy" fallback because over-warning is
-- harmless there, but here the same guess would file a teammate under the enemy
-- heading, which is worse than not listing them at all.
--
-- `myCanonicalName`, when known, drops the viewer's own row: a button that
-- targets yourself is useless, and owners do appear in the catalog.
--
-- `watchIndex` is the owner's PERSONAL list (Core.WatchIndex): a second,
-- independent reason for a row to appear, carrying no claim about premades.
-- `guildMatch` (Core.GuildMatcher) is a third: key -> watched guild name.
function Core.FilterRoster(rows, catalogIndex, mySide, realm, myCanonicalName,
                           watchIndex, guildMatch)
    local players, seen = {}, {}
    if type(rows) ~= "table" or type(catalogIndex) ~= "table" then return players end
    if mySide == nil then return players end

    for _, row in ipairs(rows) do
        if type(row) == "table" and validName(row.name) then
            local key = Core.NormalizeName(row.name, realm)
            local catalogEntry = key and catalogIndex[key]
            -- The personal list is a SECOND, independent reason to list someone.
            -- It never merges into the catalog entry: a watched player we know
            -- nothing else about must not inherit "premade member" from anyone.
            local watched = (key ~= nil and type(watchIndex) == "table"
                             and watchIndex[key]) and true or false
            local watchGuild = (key ~= nil and type(guildMatch) == "function")
                               and guildMatch(key) or nil
            local sideKnown = row.faction ~= nil
            if (catalogEntry or watched or watchGuild) and sideKnown and key
                    and not seen[key] and key ~= myCanonicalName then
                seen[key] = true
                players[#players + 1] = {
                    name = row.name,
                    canonicalName = key,
                    classToken = row.classToken,
                    faction = row.faction,
                    side = (row.faction == mySide) and "ally" or "enemy",
                    isLeader = (catalogEntry and catalogEntry.isLeader) and true or false,
                    groups = catalogEntry and catalogEntry.groups or nil,
                    -- One tier below a confirmed member: shared history that
                    -- has not cleared the bar. Separate field AND separate
                    -- group list, so no existing "is this a premade member"
                    -- check answers yes for a maybe.
                    isLikely = (catalogEntry and catalogEntry.isLikely) and true or false,
                    likelyGroups = catalogEntry and catalogEntry.likelyGroups or nil,
                    isWatched = watched,
                    -- In a guild on the owner's list: the guild's name.
                    watchGuild = watchGuild,
                    -- Marked "takes raid lead, runs no premade". Independent of
                    -- the premade fields above and never a substitute for them:
                    -- the same person is often both.
                    isRaidLead = (catalogEntry and catalogEntry.isRaidLead) and true or false,
                    -- Known to the catalog at all? Drives the row's label: a
                    -- watch-only row must not be captioned "premade member".
                    inCatalog = catalogEntry and true or false,
                    -- In a mercenary crew (catalog `merc_crews`); kept only
                    -- where enough of the crew stand on one side.
                    crewId = catalogEntry and catalogEntry.crewId or nil,
                }
            end
        end
    end

    players = Core.ApplyCrewThreshold(players)
    Core.AssignBlocks(players)

    -- Enemies first (the side you act on), then your own team. Inside a side,
    -- each premade sits together as a block, biggest first, then the mercenary
    -- crews, then the watched guilds; everyone outside a block comes last.
    -- Leaders head their block, maybes close it, the rest stay alphabetical so
    -- the grid does not reshuffle between scans.
    local KIND_RANK = { premade = 1, crew = 2, guild = 3 }
    table.sort(players, function(a, b)
        if a.side ~= b.side then return a.side == "enemy" end
        local ra, rb = KIND_RANK[a.blockKind] or 4, KIND_RANK[b.blockKind] or 4
        if ra ~= rb then return ra < rb end
        if a.block ~= b.block then
            if a.blockSize ~= b.blockSize then return a.blockSize > b.blockSize end
            return a.block < b.block
        end
        if a.isLeader ~= b.isLeader then return a.isLeader end
        -- Confirmed members before the maybes sharing their block.
        if a.isLikely ~= b.isLikely then return b.isLikely end
        return a.canonicalName < b.canonicalName
    end)
    return players
end

-- ── Premade blocks ───────────────────────────────────────────────────────
-- The panel splits each side into one block per premade, so "how many of them
-- are here" reads off the screen instead of out of thirty tooltips. That holds
-- for one person too: members of different premades often queue without their
-- leader, and which premade each of them belongs to is the point.
--
-- A confirmed member is placed by their confirmed `groups`; a "likely" member
-- (no confirmed group) by their `likelyGroups`, keeping the "?" mark on the
-- button — the heading says whose premade, the mark says the link is unproven.
-- Everyone with neither (raid leads, watchlist-only rows) lands in the rest.
--
-- Someone tied to TWO premades goes to the one with more people on their side
-- right now: that is almost always the group they actually queued with. Ties go
-- to the alphabetically first label, so the choice is stable between scans.
--
-- Someone outside every premade but in a WATCHED guild gets that guild's block
-- (`blockKind = "guild"`). Premade first: who queued with whom is the panel's
-- main signal, and a guild says less about this match than a premade does.
--
-- Sets `block` (label or nil), `blockKind` ("premade" | "guild" | nil) and
-- `blockSize` on every player.
-- A crew counts on a side only with CREW_MIN of its people there. Below that,
-- their crew mark goes, and a row that was listed for the crew alone (no
-- premade tie, no raid-lead mark, not on the owner's lists) goes with it.
function Core.ApplyCrewThreshold(players, minimum)
    if type(players) ~= "table" then return players end
    minimum = minimum or Core.CREW_MIN
    local counts = { enemy = {}, ally = {} }
    for _, p in ipairs(players) do
        if p.crewId ~= nil then
            local c = counts[p.side == "ally" and "ally" or "enemy"]
            c[p.crewId] = (c[p.crewId] or 0) + 1
        end
    end
    local kept = {}
    for _, p in ipairs(players) do
        if p.crewId ~= nil
                and (counts[p.side == "ally" and "ally" or "enemy"][p.crewId] or 0) < minimum then
            p.crewId = nil
            local other = (p.groups and #p.groups > 0)
                       or (p.likelyGroups and #p.likelyGroups > 0)
                       or p.isLeader or p.isRaidLead or p.isWatched or p.watchGuild
            if other then kept[#kept + 1] = p end
        else
            kept[#kept + 1] = p
        end
    end
    return kept
end

-- Crews on the ENEMY side with at least CREW_MIN people, by crewId and not by
-- block: a crew member who is also a "likely" member of a premade sits in the
-- premade's block but still counts here. { {id = ..., n = ...}, ... }
function Core.CrewHits(players, minimum)
    minimum = minimum or Core.CREW_MIN
    local n, order = {}, {}
    for _, p in ipairs(players or {}) do
        if p.side == "enemy" and p.crewId ~= nil then
            if not n[p.crewId] then order[#order + 1] = p.crewId end
            n[p.crewId] = (n[p.crewId] or 0) + 1
        end
    end
    local hits = {}
    for _, id in ipairs(order) do
        if n[id] >= minimum then hits[#hits + 1] = { id = id, n = n[id] } end
    end
    table.sort(hits, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        return tostring(a.id) < tostring(b.id)
    end)
    return hits
end

local function blockLabels(p)
    if p.groups and #p.groups > 0 then return p.groups end
    return p.likelyGroups or {}
end

function Core.AssignBlocks(players)
    if type(players) ~= "table" then return players end

    -- How many players on each side are tied to each label, either way.
    local counts = { enemy = {}, ally = {} }
    for _, p in ipairs(players) do
        local c = counts[p.side == "ally" and "ally" or "enemy"]
        for _, label in ipairs(blockLabels(p)) do
            c[label] = (c[label] or 0) + 1
        end
    end

    local sizes = { enemy = {}, ally = {} }
    for _, p in ipairs(players) do
        local side = p.side == "ally" and "ally" or "enemy"
        local best, bestCount = nil, 0
        for _, label in ipairs(blockLabels(p)) do
            local n = counts[side][label] or 0
            if n > bestCount or (n == bestCount and label < best) then
                best, bestCount = label, n
            end
        end
        p.block, p.blockKind = best, best and "premade" or nil
        -- A crew after the premades: a premade tie says more about this match.
        if not best and p.crewId ~= nil then
            p.block, p.blockKind = p.crewId, "crew"
        end
        if not p.block and p.watchGuild then
            p.block, p.blockKind = p.watchGuild, "guild"
        end
        if p.block then
            local k = p.blockKind .. "\30" .. p.block
            sizes[side][k] = (sizes[side][k] or 0) + 1
        end
    end
    for _, p in ipairs(players) do
        local side = p.side == "ally" and "ally" or "enemy"
        p.blockSize = p.block and sizes[side][p.blockKind .. "\30" .. p.block] or 0
    end
    return players
end


function Core.TargetMacro(targetName)
    if not validName(targetName) then return nil end
    return "/cleartarget\n/targetexact " .. targetName
end

-- Right-click: set focus without losing the current target. /targetlasttarget
-- restores whatever we had selected before the macro ran.
function Core.FocusMacro(targetName)
    if not validName(targetName) then return nil end
    return "/targetexact " .. targetName .. "\n/focus\n/targetlasttarget"
end

function Core.ComputeLayout(count, maxColumns)
    count = math.max(0, math.floor(tonumber(count) or 0))
    maxColumns = math.max(1, math.floor(tonumber(maxColumns) or 1))
    if count == 0 then return {}, 0, 0 end

    local columns = math.min(count, maxColumns)
    local rows = math.ceil(count / columns)
    local layout = {}
    for i = 1, count do
        layout[i] = {
            column = ((i - 1) % columns) + 1,
            row = math.floor((i - 1) / columns) + 1,
        }
    end
    return layout, columns, rows
end

-- Side is part of the signature: the same player moving between the enemy and
-- ally sections has to count as a changed secure state, otherwise the deferred
-- combat update would decide nothing happened and leave them under the wrong
-- heading.
function Core.PlayerSignature(players)
    local parts = {}
    for i, player in ipairs(players or {}) do
        -- isWatched belongs here for the same reason `side` does: toggling it
        -- changes what the row renders, and a signature that misses the change
        -- sends ApplyPlayers down the "nothing to do" branch — which actively
        -- discards the update it had queued for after combat.
        parts[i] = tostring(player.name or "") .. "\30" .. tostring(player.side or "")
                   .. "\30" .. (player.isWatched and "w" or "")
                   .. "\30" .. (player.isRaidLead and "r" or "")
                   .. "\30" .. (player.isLikely and "l" or "")
                   -- The block decides where the button sits, so a player
                   -- moving between blocks is a changed layout too.
                   .. "\30" .. tostring(player.block or "")
                   .. "\30" .. tostring(player.blockKind or "")
    end
    return table.concat(parts, "\31")
end

function Core.ShouldDeferSecureUpdate(inCombat, currentSignature, players)
    return inCombat and currentSignature ~= Core.PlayerSignature(players)
end

-- ── When to recompute the odds, and when to stop ─────────────────────────
-- The forecast is fitted on STARTING rosters, so it has to be computed while
-- the scoreboard is still filling and then left alone. Recomputing all match
-- turns a forecast into a description: the losing side empties out first, so
-- the number would creep toward an outcome already visible on the objectives
-- and look prescient for it.
--
-- Pure so it can be tested — the UI file it is called from needs the whole WoW
-- frame API to load.
--
--   peak, stable   what the caller remembers between scans
--   seen           how full the board is NOW; the CALLER decides what to
--                  measure — see UpdateForecast, which passes the smaller of
--                  the two sides rather than the row count, because one half
--                  filling while the other empties leaves a total unmoved
--   haveForecast   whether a number already exists
--   gatesOpen      false while the battle has not started; nil = unknown,
--                  treated as open (the pre-0.9.57 behaviour)
--
-- Returns: recompute, lockIfForecast, peak, stable.
--
-- `lockIfForecast` rather than `lock` on purpose: whether there is anything to
-- freeze is only known AFTER the recompute, and freezing an empty forecast
-- would end the match with no number at all.
Core.FORECAST_STABLE_SCANS = 8
-- Scans right after the gates during which a smaller board is the start
-- reshuffling (deserters leave at the gates), not the roster draining away:
-- recompute on it instead of freezing the last pre-gate number. Carried as a
-- NEGATIVE `stable` so the caller keeps remembering just two numbers.
Core.FORECAST_GATE_WARMUP = 3

function Core.ForecastScanGate(peak, stable, seen, haveForecast, gatesOpen)
    peak, stable = peak or 0, stable or 0

    if gatesOpen == false then
        -- Before the gates the board is still being assembled: people load in,
        -- drop out of the queue and are replaced. A number frozen there was
        -- right 63% of the time against 69% for one frozen in the first two
        -- minutes (live records, 570 battles, 10.10.2026). Keep it live and
        -- track the board as it stands; after the gates a short warm-up
        -- (FORECAST_GATE_WARMUP) comes before the quiet count.
        return true, false, seen, -Core.FORECAST_GATE_WARMUP
    end

    if seen > peak then
        -- Still filling: nothing is settled, so keep recomputing.
        return true, false, seen, 0
    end

    if seen < peak and stable < 0 then
        -- Shrinking inside the warm-up: the gates just opened and the start is
        -- still settling. Follow the board down and recompute; never freeze
        -- the pre-gate number here.
        return true, false, seen, stable + 1
    end

    if seen < peak then
        -- The board is SHRINKING — people are leaving and the starting roster
        -- is already gone. Freeze what we have; recompute only if we have
        -- nothing, because a late number beats no number and there will be no
        -- fuller board to wait for.
        return not haveForecast, true, peak, stable
    end

    -- Unchanged: it may simply have stopped filling. Count the quiet scans and
    -- freeze once there have been enough of them.
    stable = stable + 1
    return true, stable >= Core.FORECAST_STABLE_SCANS, peak, stable
end
