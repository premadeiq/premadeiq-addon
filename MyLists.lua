-- MyLists.lua — the player's own named lists of players, in battle and out.
--
-- Two windows:
--   * the BATTLE window: everyone on the scoreboard who is on one of the lists
--     (or an alt of someone who is), grouped by list, as target buttons — the
--     same plates as the premade panel, its own frame, its own position;
--   * the MANAGER: lists, players and notes, and "Keep in my account".
--
-- The battle window is fed by the premade panel's scan (PremadeTargets
-- RefreshFromScoreboard calls OnScan with the rows it already read), so there
-- is no second pass over the scoreboard. Its buttons are secure, created out
-- of combat, re-laid out only out of combat; a change during a fight waits for
-- PLAYER_REGEN_ENABLED like the premade panel's. The manager is a plain frame
-- and works in combat.
--
-- Data and every rule about it live in PremadeTargetsCore (Core.AddWatch,
-- Core.MergeWatchFromServer, Core.FilterLists...), tested without a client.
-- docs/plans/plan-2026-12-11-watchlist-sync.md

local ADDON, ns = ...
local L = ns.L
local Core = ns.PremadeTargetsCore

local Lists = {
    MAX_BUTTONS = 40,
    COLUMNS = 2,
    MIN_BUTTON_WIDTH = 140,
    LABEL_PADDING = 18,
    MIN_PANEL_WIDTH = 220,
    BUTTON_HEIGHT = 22,
    BUTTON_GAP = 3,
    PANEL_PADDING = 7,
    HEADER_HEIGHT = 24,
    BLOCK_HEADER_HEIGHT = 15,
    BLOCK_GAP = 4,
    _buttons = {},
    _blockHeaders = {},
    _signature = "",
    _players = {},
}
ns.MyLists = Lists

local function inCombat() return InCombatLockdown and InCombatLockdown() end

local function hexColor(hex)
    local r, g, b = (hex or "c0c0c0"):match("^(%x%x)(%x%x)(%x%x)$")
    if not r then return 0.75, 0.75, 0.75 end
    return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
end

-- The SavedVariable, always in version 2 shape. Only ever called after
-- ADDON_LOADED: before it the game has not filled the global yet, and making
-- a table here would replace the player's lists with an empty one.
function Lists:Watch()
    PremadeIQ_Watch = Core.WatchEnsure(PremadeIQ_Watch)
    return PremadeIQ_Watch
end

function Lists:ListName(id)
    local watch = self:Watch()
    local l = watch.lists[Core.ResolveList(watch, id)]
    if type(l) == "table" and type(l.name) == "string" and l.name ~= "" then return l.name end
    return L["ListsDefault"]
end

-- ── Account copy ─────────────────────────────────────────────────────────
-- Called once from Main.lua's ADDON_LOADED, after DataSource picked the newer
-- WatchSync.lua. The file is read at load only, so a change made on the site
-- arrives with the next /reload or login.
function Lists:OnAddonLoaded()
    local watch = self:Watch()
    local ws = PremadeIQ_WatchSync
    self._ws = type(ws) == "table" and ws or nil
    local ok = pcall(Core.MergeWatchFromServer, watch, self._ws)
    self._merged = ok
    self._altsRealm = nil
end

function Lists:Alts(realm)
    if self._altsRealm ~= realm or not self._alts then
        local ok, alts = pcall(Core.AltsIndex, self:Watch(), self._ws, realm)
        self._alts = ok and alts or {}
        self._altsRealm = realm
    end
    return self._alts
end

-- Something changed in the lists: redraw the manager, rescan the board.
function Lists:Changed()
    self._altsRealm = nil
    if self._manager and self._manager:IsShown() then self:RefreshManager() end
    local targets = ns.PremadeTargets
    if targets and targets.RefreshFromScoreboard then targets:RefreshFromScoreboard(true, false) end
end

-- ── Battle window ────────────────────────────────────────────────────────
local function savePos(frame, key)
    if inCombat() then return end
    local point, _, relativePoint, x, y = frame:GetPoint()
    PremadeIQ_DB = PremadeIQ_DB or {}
    PremadeIQ_DB[key] = { point = point, relativePoint = relativePoint, x = x, y = y }
end

local function restorePos(frame, key, dx, dy)
    local pos = PremadeIQ_DB and PremadeIQ_DB[key]
    frame:ClearAllPoints()
    if type(pos) == "table" and type(pos.point) == "string" then
        frame:SetPoint(pos.point, UIParent, pos.relativePoint or pos.point, pos.x or 0, pos.y or 0)
    else
        frame:SetPoint("RIGHT", UIParent, "RIGHT", dx, dy)
    end
end

local function styleFrame(frame)
    frame:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
        edgeSize = 12,
        insets = { left = 3, right = 3, top = 3, bottom = 3 },
    })
    frame:SetBackdropColor(0.05, 0.05, 0.07, 0.86)
    frame:SetBackdropBorderColor(0.52, 0.45, 0.32, 0.90)
end

local function applyIdleStyle(button)
    local p = button.playerInfo
    local r, g, b = hexColor(p and p.color)
    if p and p.side == "ally" then
        button:SetBackdropColor(0.08, 0.10, 0.15, 0.82)
    else
        button:SetBackdropColor(0.11, 0.11, 0.14, 0.82)
    end
    button:SetBackdropBorderColor(r, g, b, 0.85)
end

local function showTooltip(button)
    local p = button.playerInfo
    if not p then return end
    GameTooltip:SetOwner(button, "ANCHOR_RIGHT")
    GameTooltip:SetText(p.canonicalName or p.name)
    local r, g, b = hexColor(p.color)
    GameTooltip:AddLine(L["ListsTipList"]:format(Lists:ListName(p.list)), r, g, b)
    if p.altOf then
        GameTooltip:AddLine(L["ListsTipAltOf"]:format(p.altOf), 0.75, 0.9, 0.75)
    end
    if p.note and p.note ~= "" then
        GameTooltip:AddLine(p.note, 1, 1, 1, true)
    end
    if p.sideKnown then
        if p.side == "ally" then
            GameTooltip:AddLine(L["PremadeTargetSideAlly"], 0.55, 0.75, 1)
        else
            GameTooltip:AddLine(L["PremadeTargetSideEnemy"], 1, 0.62, 0.52)
        end
    end
    GameTooltip:AddLine(L["ListsTipClick"], 0.5, 1, 0.5, true)
    GameTooltip:Show()
end

local function makeButton(index, parent)
    local button = CreateFrame("Button", "PremadeIQListButton" .. index, parent,
        "SecureActionButtonTemplate,BackdropTemplate")
    button:SetSize(Lists.MIN_BUTTON_WIDTH, Lists.BUTTON_HEIGHT)
    -- Same reason as PremadeTargets' makeButton: pin the click edge.
    button:RegisterForClicks("AnyUp")
    button:SetAttribute("useOnKeyDown", false)
    -- Shift+click edits the entry instead of targeting: an empty "shift-type1"
    -- is ATTRIBUTE_NOOP to the secure handler, and PostClick (insecure, legal
    -- in combat) opens the plain editor.
    button:SetAttribute("shift-type1", "")
    button:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    applyIdleStyle(button)
    button:Hide()
    local label = button:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    label:SetPoint("LEFT", button, "LEFT", 7, 0)
    label:SetPoint("RIGHT", button, "RIGHT", -5, 0)
    label:SetJustifyH("LEFT")
    if label.SetWordWrap then label:SetWordWrap(false) end
    button.label = label
    button:SetScript("OnEnter", function(self)
        self:SetBackdropColor(0.22, 0.22, 0.28, 0.94)
        showTooltip(self)
    end)
    button:SetScript("OnLeave", function(self)
        applyIdleStyle(self)
        GameTooltip:Hide()
    end)
    button:SetScript("PostClick", function(self, mouse)
        if mouse == "LeftButton" and IsShiftKeyDown and IsShiftKeyDown() and self.playerInfo then
            Lists:OpenManager(self.playerInfo.listed)
        end
    end)
    return button
end

local function shortName(name)
    return (type(name) == "string" and name:match("^([^%-]+)%-")) or name
end

local function labelText(p)
    local name = shortName(p.name)
    if p.altOf then name = name .. " (" .. shortName(p.altOf) .. ")" end
    return name
end

function Lists:Initialize()
    if self._panel then return true end
    if inCombat() then
        self._needsInitialize = true
        return false
    end
    local panel = CreateFrame("Frame", "PremadeIQListsPanel", UIParent, "BackdropTemplate")
    panel:SetFrameStrata("HIGH")
    panel:SetClampedToScreen(true)
    panel:SetMovable(true)
    panel:EnableMouse(true)
    panel:RegisterForDrag("LeftButton")
    styleFrame(panel)
    restorePos(panel, "listsPos", -260, -220)
    panel:SetScript("OnDragStart", function(f) if not inCombat() then f:StartMoving() end end)
    panel:SetScript("OnDragStop", function(f)
        if inCombat() then return end
        f:StopMovingOrSizing()
        savePos(f, "listsPos")
    end)
    local header = panel:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    header:SetPoint("TOPLEFT", panel, "TOPLEFT", self.PANEL_PADDING, -6)
    header:SetTextColor(1, 0.82, 0.15)
    panel.header = header
    self._panel = panel

    -- Secure body under a plain panel, collapsed by a secure snippet: the
    -- premade panel's arrangement, for the same reasons (PremadeTargets.lua).
    local body = CreateFrame("Frame", "PremadeIQListsBody", panel, "SecureHandlerBaseTemplate")
    body:SetAllPoints(panel)
    self._body = body

    local toggle = CreateFrame("Button", "PremadeIQListsToggle", panel, "SecureHandlerClickTemplate")
    toggle:SetSize(18, 18)
    toggle:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -6, -4)
    toggle:RegisterForClicks("AnyUp")
    toggle:SetFrameRef("body", body)
    toggle:SetAttribute("_onclick", [[ self:GetFrameRef("body"):Hide() ]])
    toggle:SetScript("PostClick", function() Lists:SetMinimized(true) end)
    local caret = toggle:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    caret:SetPoint("CENTER")
    caret:SetTextColor(1, 0.82, 0.15)
    caret:SetText("X")
    toggle:SetScript("OnEnter", function(f)
        GameTooltip:SetOwner(f, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["PremadeTargetsMinimize"])
        GameTooltip:Show()
    end)
    toggle:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- "+" opens the manager. A plain button on the plain panel: fine in combat.
    local add = CreateFrame("Button", nil, panel)
    add:SetSize(18, 18)
    add:SetPoint("RIGHT", toggle, "LEFT", -2, 0)
    local plus = add:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    plus:SetPoint("CENTER")
    plus:SetTextColor(1, 0.82, 0.15)
    plus:SetText("+")
    add:SetScript("OnClick", function() Lists:OpenManager() end)
    add:SetScript("OnEnter", function(f)
        GameTooltip:SetOwner(f, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["ListsOpenManager"])
        GameTooltip:Show()
    end)
    add:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local tray = CreateFrame("Frame", "PremadeIQListsTray", UIParent, "BackdropTemplate")
    tray:SetSize(72, 22)
    tray:SetFrameStrata("HIGH")
    tray:SetClampedToScreen(true)
    tray:SetMovable(true)
    tray:EnableMouse(true)
    styleFrame(tray)
    restorePos(tray, "listsTrayPos", -260, -220)
    tray.label = tray:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    tray.label:SetPoint("CENTER")
    tray.label:SetTextColor(1, 0.82, 0.15)
    tray:Hide()
    self._tray = tray
    local trayClick = CreateFrame("Button", "PremadeIQListsTrayButton", tray, "SecureHandlerClickTemplate")
    trayClick:SetAllPoints(tray)
    trayClick:RegisterForClicks("AnyUp")
    trayClick:RegisterForDrag("LeftButton")
    trayClick:SetFrameRef("body", body)
    trayClick:SetAttribute("_onclick", [[ self:GetFrameRef("body"):Show() ]])
    trayClick:SetScript("PostClick", function() Lists:SetMinimized(false) end)
    trayClick:SetScript("OnDragStart", function() if not inCombat() then tray:StartMoving() end end)
    trayClick:SetScript("OnDragStop", function()
        if inCombat() then return end
        tray:StopMovingOrSizing()
        savePos(tray, "listsTrayPos")
    end)

    local measure = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    measure:SetPoint("TOPLEFT")
    measure:Hide()
    self._measure = measure

    for i = 1, self.MAX_BUTTONS do self._buttons[i] = makeButton(i, body) end
    if self:IsMinimized() then body:Hide() end
    if panel.SetScale and ns.PremadeTargets and ns.PremadeTargets.ScaleSetting then
        local scale = ns.PremadeTargets:ScaleSetting()
        panel:SetScale(scale)
        tray:SetScale(scale)
    end
    panel:Hide()
    self._needsInitialize = nil
    return true
end

function Lists:IsMinimized()
    local s = PremadeIQ_DB and PremadeIQ_DB.settings
    return s and s.listsMinimized == true
end

function Lists:SetMinimized(on)
    PremadeIQ_DB = PremadeIQ_DB or {}
    PremadeIQ_DB.settings = PremadeIQ_DB.settings or {}
    PremadeIQ_DB.settings.listsMinimized = on and true or false
    self:UpdateVisibility()
end

function Lists:UpdateVisibility()
    local panel, tray = self._panel, self._tray
    if not panel then return end
    local n = #self._players
    tray.label:SetText(L["ListsTray"]:format(n))
    if n == 0 then
        panel:Hide(); tray:Hide()
    elseif self:IsMinimized() then
        panel:Hide(); tray:Show()
    else
        panel:Show(); tray:Hide()
    end
end

function Lists:BlockHeader(i)
    local h = self._blockHeaders[i]
    if not h then
        h = self._body:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        h:SetJustifyH("LEFT")
        if h.SetWordWrap then h:SetWordWrap(false) end
        self._blockHeaders[i] = h
    end
    return h
end

function Lists:Apply(players)
    local signature = Core.ListSignature(players)
    if not self:Initialize() then
        self._pending = players
        return false
    end
    if inCombat() then
        if signature ~= self._signature then
            self._pending = players
            if self._panel.header then
                self._panel.header:SetText(L["ListsHeader"]:format(#self._players) .. " •")
            end
        else
            self._pending = nil
        end
        return false
    end
    self._pending = nil
    if signature == self._signature then return true end

    local width = self.MIN_BUTTON_WIDTH
    for _, p in ipairs(players) do
        self._measure:SetText(labelText(p))
        local w = self._measure:GetStringWidth()
        if type(w) == "number" and w + self.LABEL_PADDING > width then
            width = math.ceil(w + self.LABEL_PADDING)
        end
    end
    local runs = {}
    for _, p in ipairs(players) do
        local last = runs[#runs]
        if last and last.list == p.list then
            last.players[#last.players + 1] = p
        else
            runs[#runs + 1] = { list = p.list, players = { p } }
        end
    end
    local y, index, used = self.HEADER_HEIGHT + 2, 0, 0
    for r, run in ipairs(runs) do
        if r > 1 then y = y + self.BLOCK_GAP end
        local h = self:BlockHeader(r)
        h:ClearAllPoints()
        h:SetPoint("TOPLEFT", self._body, "TOPLEFT", self.PANEL_PADDING, -y)
        local color = run.players[1].color
        h:SetText(("%s (%d)"):format(self:ListName(run.list), #run.players))
        h:SetTextColor(hexColor(color))
        h:Show()
        y = y + self.BLOCK_HEADER_HEIGHT
        local layout, cols, rows = Core.ComputeLayout(#run.players, self.COLUMNS)
        if cols > used then used = cols end
        for i, p in ipairs(run.players) do
            index = index + 1
            local button = self._buttons[index]
            if button then
                local pos = layout[i]
                local target = p.name
                if Ambiguate then
                    local ok, v = pcall(Ambiguate, p.name, "none")
                    if ok and type(v) == "string" and v ~= "" then target = v end
                end
                local macro, focus = Core.TargetMacro(target), Core.FocusMacro(target)
                button:SetSize(width, self.BUTTON_HEIGHT)
                button:ClearAllPoints()
                button:SetPoint("TOPLEFT", self._body, "TOPLEFT",
                    self.PANEL_PADDING + (pos.column - 1) * (width + self.BUTTON_GAP),
                    -(y + (pos.row - 1) * (self.BUTTON_HEIGHT + self.BUTTON_GAP)))
                button:SetAttribute("type1", macro and "macro" or nil)
                button:SetAttribute("macrotext1", macro)
                button:SetAttribute("type2", focus and "macro" or nil)
                button:SetAttribute("macrotext2", focus)
                button.playerInfo = p
                applyIdleStyle(button)
                button.label:SetText(labelText(p))
                local cc = p.classToken and RAID_CLASS_COLORS and RAID_CLASS_COLORS[p.classToken]
                if cc then button.label:SetTextColor(cc.r, cc.g, cc.b)
                else button.label:SetTextColor(0.92, 0.92, 0.92) end
                button:Show()
            end
        end
        y = y + rows * self.BUTTON_HEIGHT + math.max(0, rows - 1) * self.BUTTON_GAP
    end
    for i = #runs + 1, #self._blockHeaders do self._blockHeaders[i]:Hide() end
    for i = index + 1, #self._buttons do
        local button = self._buttons[i]
        if button.playerInfo then
            button:SetAttribute("type1", nil)
            button:SetAttribute("macrotext1", nil)
            button:SetAttribute("type2", nil)
            button:SetAttribute("macrotext2", nil)
            button.playerInfo = nil
            button:Hide()
        end
    end
    self._players = players
    self._signature = signature
    self._panel.header:SetText(L["ListsHeader"]:format(#players))
    self._panel:SetSize(
        math.max(self.MIN_PANEL_WIDTH,
                 self.PANEL_PADDING * 2 + used * width + math.max(0, used - 1) * self.BUTTON_GAP),
        y + self.PANEL_PADDING)
    self:UpdateVisibility()
    return true
end

-- From PremadeTargets:RefreshFromScoreboard, with the rows it read. `rows`
-- nil = not in a battleground: empty the window.
function Lists:OnScan(rows, mySide, realm, myName)
    if not self._loaded then return end
    if not rows then return self:Apply({}) end
    local watch = self:Watch()
    local players = Core.FilterLists(rows, watch, self:Alts(realm), mySide, realm, myName)
    for _, p in ipairs(players) do p.color = Core.ListColor(watch, p.list) end
    return self:Apply(players)
end

function Lists:OnRegenEnabled()
    if self._needsInitialize then self:Initialize() end
    if self._pending then
        local players = self._pending
        self._pending = nil
        self._signature = nil
        self:Apply(players)
    end
end

-- ── Manager ──────────────────────────────────────────────────────────────
local function button(parent, text, w)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w or 80, 22)
    b:SetText(text)
    return b
end

local function editBox(parent, w, maxBytes)
    local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
    e:SetSize(w, 20)
    e:SetAutoFocus(false)
    e:SetMaxBytes(maxBytes)
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    return e
end

local function label(parent, text, template)
    local fs = parent:CreateFontString(nil, "ARTWORK", template or "GameFontNormalSmall")
    fs:SetJustifyH("LEFT")
    fs:SetText(text)
    return fs
end

-- Selected view (0 = all lists) and the list a new or edited player goes to.
function Lists:ViewLists()
    return Core.ListsInOrder(self:Watch())
end

function Lists:BuildManager()
    local f = CreateFrame("Frame", "PremadeIQListsManager", UIParent, "BackdropTemplate")
    f:SetSize(420, 500)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(s) s:StopMovingOrSizing(); savePos(s, "listsManagerPos") end)
    styleFrame(f)
    f:SetBackdropColor(0.05, 0.05, 0.07, 0.96)
    local pos = PremadeIQ_DB and PremadeIQ_DB.listsManagerPos
    if type(pos) == "table" and pos.point then
        f:SetPoint(pos.point, UIParent, pos.relativePoint or pos.point, pos.x or 0, pos.y or 0)
    else
        f:SetPoint("CENTER")
    end
    tinsert(UISpecialFrames, "PremadeIQListsManager")

    local title = label(f, L["ListsTitle"], "GameFontNormal")
    title:SetPoint("TOPLEFT", 12, -10)
    title:SetTextColor(1, 0.82, 0.15)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -2, -2)

    -- Which list is on view.
    local prev = button(f, "<", 24)
    prev:SetPoint("TOPLEFT", 12, -34)
    local viewName = label(f, "", "GameFontHighlight")
    viewName:SetPoint("LEFT", prev, "RIGHT", 8, 0)
    viewName:SetWidth(200)
    local nextB = button(f, ">", 24)
    nextB:SetPoint("LEFT", prev, "RIGHT", 216, 0)
    f.viewName = viewName
    prev:SetScript("OnClick", function() Lists:StepView(-1) end)
    nextB:SetScript("OnClick", function() Lists:StepView(1) end)

    -- List tools: name box + create / rename / colour / delete.
    local listBox = editBox(f, 150, 80)
    listBox:SetPoint("TOPLEFT", 18, -64)
    f.listBox = listBox
    local create = button(f, L["ListsCreate"], 74)
    create:SetPoint("LEFT", listBox, "RIGHT", 6, 0)
    local rename = button(f, L["ListsRename"], 74)
    rename:SetPoint("LEFT", create, "RIGHT", 2, 0)
    local color = button(f, L["ListsColor"], 50)
    color:SetPoint("LEFT", rename, "RIGHT", 2, 0)
    local del = button(f, "X", 24)
    del:SetPoint("LEFT", color, "RIGHT", 2, 0)
    f.listTools = { rename = rename, color = color, del = del }
    create:SetScript("OnClick", function() Lists:CreateList() end)
    listBox:SetScript("OnEnterPressed", function() Lists:CreateList() end)
    rename:SetScript("OnClick", function() Lists:RenameList() end)
    color:SetScript("OnClick", function() Lists:CycleColor() end)
    del:SetScript("OnClick", function() Lists:DeleteList() end)
    del:SetScript("OnEnter", function(s)
        GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["ListsDeleteList"])
        GameTooltip:Show()
    end)
    del:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- Player editor.
    local nameLabel = label(f, L["ListsPlayer"])
    nameLabel:SetPoint("TOPLEFT", 14, -96)
    local nameBox = editBox(f, 170, 80)
    nameBox:SetPoint("TOPLEFT", 18, -110)
    f.nameBox = nameBox
    local tPrev = button(f, "<", 22)
    tPrev:SetPoint("LEFT", nameBox, "RIGHT", 8, 0)
    local targetName = label(f, "", "GameFontHighlightSmall")
    targetName:SetPoint("LEFT", tPrev, "RIGHT", 4, 0)
    targetName:SetWidth(130)
    local tNext = button(f, ">", 22)
    tNext:SetPoint("LEFT", tPrev, "RIGHT", 136, 0)
    f.targetName = targetName
    tPrev:SetScript("OnClick", function() Lists:StepTarget(-1) end)
    tNext:SetScript("OnClick", function() Lists:StepTarget(1) end)

    local noteLabel = label(f, L["ListsNote"])
    noteLabel:SetPoint("TOPLEFT", 14, -134)
    local noteBox = editBox(f, 380, Core.NOTE_MAX)
    noteBox:SetPoint("TOPLEFT", 18, -148)
    f.noteBox = noteBox

    local save = button(f, L["ListsAdd"], 100)
    save:SetPoint("TOPLEFT", 14, -174)
    local remove = button(f, L["ListsRemove"], 90)
    remove:SetPoint("LEFT", save, "RIGHT", 4, 0)
    local new = button(f, L["ListsNew"], 90)
    new:SetPoint("LEFT", remove, "RIGHT", 4, 0)
    f.save, f.remove = save, remove
    save:SetScript("OnClick", function() Lists:SaveEntry() end)
    nameBox:SetScript("OnEnterPressed", function() Lists:SaveEntry() end)
    noteBox:SetScript("OnEnterPressed", function() Lists:SaveEntry() end)
    remove:SetScript("OnClick", function() Lists:RemoveEntry() end)
    new:SetScript("OnClick", function() Lists:SelectEntry(nil) end)

    local status = label(f, "", "GameFontHighlightSmall")
    status:SetPoint("TOPLEFT", 14, -202)
    status:SetWidth(390)
    f.status = status

    -- Entries.
    local scroll = CreateFrame("ScrollFrame", "PremadeIQListsScroll", f, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", 12, -220)
    scroll:SetSize(370, 190)
    local content = CreateFrame("Frame", nil, scroll)
    content:SetSize(370, 190)
    scroll:SetScrollChild(content)
    f.content, f.rows = content, {}

    -- Account.
    local sync = CreateFrame("CheckButton", "PremadeIQListsSyncCB", f, "InterfaceOptionsCheckButtonTemplate")
    sync:SetPoint("BOTTOMLEFT", 10, 52)
    sync.Text:SetText(L["ListsSync"])
    sync:SetScript("OnClick", function(s) Lists:SetSync(s:GetChecked() and true or false) end)
    sync:SetScript("OnEnter", function(s)
        GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
        GameTooltip:SetText(L["ListsSync"])
        GameTooltip:AddLine(L["ListsSyncTip"], 1, 1, 1, true)
        GameTooltip:Show()
    end)
    sync:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.sync = sync
    local info = label(f, "", "GameFontDisableSmall")
    info:SetPoint("BOTTOMLEFT", 14, 12)
    info:SetWidth(390)
    info:SetSpacing(2)
    f.info = info

    f:Hide()
    self._manager = f
    self._view = 0
    return f
end

function Lists:OpenManager(key)
    local f = self._manager or self:BuildManager()
    f:Show()
    if key then
        local watch = self:Watch()
        local rec = watch.players[key]
        if Core.WatchLive(rec) then
            self._view = 0
            self:SelectEntry(key)
            return
        end
    end
    self:SelectEntry(nil)
end

function Lists:Toggle()
    if self._manager and self._manager:IsShown() then self._manager:Hide() else self:OpenManager() end
end

function Lists:Status(text, bad)
    if not self._manager then return end
    self._manager.status:SetText(bad and ("|cffff8080" .. text .. "|r") or text)
end

function Lists:ViewId()
    local lists = self:ViewLists()
    if self._view and self._view > 0 and lists[self._view] then return lists[self._view].id end
    return nil
end

function Lists:StepView(d)
    local n = #self:ViewLists()
    self._view = ((self._view or 0) + d) % (n + 1)
    self._target = self:ViewId() or self._target
    self:RefreshManager()
end

function Lists:StepTarget(d)
    local lists = self:ViewLists()
    local i = 1
    for k, l in ipairs(lists) do if l.id == self._target then i = k end end
    i = ((i - 1 + d) % #lists) + 1
    self._target = lists[i].id
    self:RefreshManager()
end

function Lists:SelectEntry(key)
    local f = self._manager
    if not f then return end
    local watch = self:Watch()
    local rec = key and watch.players[key]
    if Core.WatchLive(rec) then
        self._editing = key
        f.nameBox:SetText(key)
        f.noteBox:SetText(rec.note or "")
        self._target = Core.ResolveList(watch, rec.list)
    else
        self._editing = nil
        f.nameBox:SetText("")
        f.noteBox:SetText("")
        self._target = self:ViewId() or Core.DEFAULT_LIST
    end
    self:Status("")
    self:RefreshManager()
end

local REASONS = {
    duplicate = "ListsErrDuplicate", full = "ListsErrFull",
    empty = "ListsErrName", malformed = "ListsErrName",
}

function Lists:SaveEntry()
    local f = self._manager
    local watch = self:Watch()
    local now = Core.Now()
    local note = f.noteBox:GetText()
    if self._editing and Core.WatchLive(watch.players[self._editing]) then
        local rec = watch.players[self._editing]
        local change = {}
        if Core.CleanText(note, Core.NOTE_MAX) ~= rec.note then change.note = note end
        if self._target ~= Core.ResolveList(watch, rec.list) then change.list = self._target end
        if next(change) then Core.EditWatch(watch, self._editing, change, now) end
        self:Status(L["ListsSaved"])
    else
        local realm = GetNormalizedRealmName and GetNormalizedRealmName() or nil
        local ok, info = Core.AddWatch(watch, f.nameBox:GetText(), realm, self._target, note, now)
        if not ok then
            if info == "duplicate" then
                -- Already listed: open it for editing instead of refusing.
                local key = Core.NormalizeWatchInput(f.nameBox:GetText(), realm)
                if key then self:SelectEntry(key) end
            end
            self:Status(L[REASONS[info] or "ListsErrName"], true)
            return
        end
        self._editing = info
        self:Status(L["ListsAdded"])
    end
    f.nameBox:ClearFocus()
    f.noteBox:ClearFocus()
    self:Changed()
end

function Lists:RemoveEntry()
    if not self._editing then return end
    Core.RemoveWatch(self:Watch(), self._editing, Core.Now())
    self:SelectEntry(nil)
    self:Changed()
end

function Lists:CreateList()
    local f = self._manager
    local ok, info = Core.AddList(self:Watch(), f.listBox:GetText(), Core.Now(),
        ("%04x"):format(math.random(0, 65535)))
    if not ok then
        self:Status(L[info == "full" and "ListsErrListFull"
                      or info == "duplicate" and "ListsErrDuplicate" or "ListsErrName"], true)
        return
    end
    f.listBox:SetText("")
    f.listBox:ClearFocus()
    for i, l in ipairs(self:ViewLists()) do if l.id == info then self._view = i end end
    self._target = info
    self:Changed()
end

function Lists:RenameList()
    local id = self:ViewId()
    if not id then return end
    local f = self._manager
    if Core.RenameList(self:Watch(), id, f.listBox:GetText(), Core.Now()) then
        f.listBox:SetText("")
        f.listBox:ClearFocus()
        self:Changed()
    else
        self:Status(L["ListsErrName"], true)
    end
end

function Lists:CycleColor()
    local id = self:ViewId()
    if not id then return end
    local watch = self:Watch()
    local cur, i = Core.ListColor(watch, id), 0
    for k, c in ipairs(Core.LIST_COLORS) do if c == cur then i = k end end
    Core.SetListColor(watch, id, Core.LIST_COLORS[i % #Core.LIST_COLORS + 1], Core.Now())
    self:Changed()
end

-- Two clicks: the first one asks, the second within five seconds deletes.
function Lists:DeleteList()
    local id = self:ViewId()
    if not id or id == Core.DEFAULT_LIST then return end
    local now = GetTime and GetTime() or 0
    if self._confirmDelete ~= id or now - (self._confirmAt or 0) > 5 then
        self._confirmDelete, self._confirmAt = id, now
        self:Status(L["ListsDeleteConfirm"]:format(self:ListName(id)), true)
        return
    end
    self._confirmDelete = nil
    Core.RemoveList(self:Watch(), id, Core.Now())
    self._view = 0
    self._target = Core.DEFAULT_LIST
    self:Status("")
    self:Changed()
end

function Lists:SetSync(on)
    local watch = self:Watch()
    watch.sync = on and true or false
    self:RefreshManager()
end

local function row(f, i)
    local r = f.rows[i]
    if r then return r end
    r = CreateFrame("Button", nil, f.content)
    r:SetSize(360, 18)
    r.dot = r:CreateTexture(nil, "ARTWORK")
    r.dot:SetSize(8, 8)
    r.dot:SetPoint("LEFT", 2, 0)
    r.dot:SetTexture("Interface\\Buttons\\WHITE8X8")
    r.name = r:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", 14, 0)
    r.name:SetWidth(140)
    r.name:SetJustifyH("LEFT")
    if r.name.SetWordWrap then r.name:SetWordWrap(false) end
    r.note = r:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
    r.note:SetPoint("LEFT", 160, 0)
    r.note:SetWidth(196)
    r.note:SetJustifyH("LEFT")
    if r.note.SetWordWrap then r.note:SetWordWrap(false) end
    r.hl = r:CreateTexture(nil, "BACKGROUND")
    r.hl:SetAllPoints()
    r.hl:SetColorTexture(1, 0.82, 0.15, 0.12)
    r:SetScript("OnClick", function(self) Lists:SelectEntry(self.key) end)
    r:SetScript("OnEnter", function(self)
        if self.fullNote and self.fullNote ~= "" then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(self.key)
            GameTooltip:AddLine(self.fullNote, 1, 1, 1, true)
            GameTooltip:Show()
        end
    end)
    r:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.rows[i] = r
    return r
end

local function ago(seconds)
    if seconds < 3600 then return L["ListsAgoMin"]:format(math.max(1, math.floor(seconds / 60))) end
    if seconds < 86400 then return L["ListsAgoHour"]:format(math.floor(seconds / 3600)) end
    return L["ListsAgoDay"]:format(math.floor(seconds / 86400))
end

function Lists:RefreshManager()
    local f = self._manager
    if not f then return end
    local watch = self:Watch()
    local lists = self:ViewLists()
    if (self._view or 0) > #lists then self._view = 0 end
    local viewId = self:ViewId()
    if viewId then
        f.viewName:SetText(self:ListName(viewId))
        f.viewName:SetTextColor(hexColor(Core.ListColor(watch, viewId)))
    else
        f.viewName:SetText(L["ListsAll"])
        f.viewName:SetTextColor(1, 1, 1)
    end
    f.listTools.rename:SetEnabled(viewId ~= nil)
    f.listTools.color:SetEnabled(viewId ~= nil)
    f.listTools.del:SetEnabled(viewId ~= nil and viewId ~= Core.DEFAULT_LIST)

    self._target = Core.ResolveList(watch, self._target)
    f.targetName:SetText(L["ListsTo"]:format(self:ListName(self._target)))
    f.targetName:SetTextColor(hexColor(Core.ListColor(watch, self._target)))
    f.save:SetText(self._editing and L["ListsSave"] or L["ListsAdd"])
    f.remove:SetEnabled(self._editing ~= nil)
    f.nameBox:SetEnabled(self._editing == nil)

    local keys = Core.WatchList(watch, viewId)
    local y = 0
    for i, key in ipairs(keys) do
        local rec = watch.players[key]
        local r = row(f, i)
        r.key, r.fullNote = key, rec.note
        r.dot:SetVertexColor(hexColor(Core.ListColor(watch, rec.list)))
        r.name:SetText(key)
        r.note:SetText(rec.note or "")
        if key == self._editing then r.hl:Show() else r.hl:Hide() end
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", f.content, "TOPLEFT", 0, -y)
        r:Show()
        y = y + 18
    end
    for i = #keys + 1, #f.rows do f.rows[i]:Hide() end
    f.content:SetHeight(math.max(y, 1))

    f.sync:SetChecked(watch.sync == true)
    local lines = { L["ListsCount"]:format(Core.WatchCount(watch), Core.WATCH_MAX,
                                           #lists, Core.LIST_MAX) }
    if watch.sync == true then
        if (tonumber(watch.syncedAt) or 0) > 0 then
            lines[#lines + 1] = L["ListsSynced"]:format(ago(math.max(0, Core.Now() - watch.syncedAt)))
        else
            lines[#lines + 1] = L["ListsNotSynced"]
        end
        local rej = watch.rejected
        if type(rej) == "table" and ((rej.entries or 0) + (rej.lists or 0)) > 0 then
            lines[#lines + 1] = "|cffff8080" .. L["ListsRejected"] .. "|r"
        end
        if self._ws and self._ws.alts_available == false then
            lines[#lines + 1] = L["ListsNoAlts"]
        end
    else
        lines[#lines + 1] = L["ListsLocalOnly"]
    end
    f.info:SetText(table.concat(lines, "\n"))
end

-- ── Events ──
local events = CreateFrame("Frame")
events:RegisterEvent("PLAYER_LOGIN")
events:RegisterEvent("PLAYER_REGEN_ENABLED")
events:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        Lists:Initialize()
    elseif event == "PLAYER_REGEN_ENABLED" then
        Lists:OnRegenEnabled()
    end
end)
