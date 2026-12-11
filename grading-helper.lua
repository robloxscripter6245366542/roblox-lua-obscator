--[[
    Grading Card Highlighter v9.2 —  full rewrite, honest edition
    ================================================================

    HOW THE GRADING MINIGAME ACTUALLY WORKS (from deobfuscating the game):

      1. In the Grade prompt you pick a sword and see a "% chance of failing".
         Confirming calls AttemptGrade -> SWORD_MERGE:Invoke() — a RemoteFunction
         to the SERVER. The server decides success/fail (and what you lose).
      2. The server then fires CARD_GRADING_PLAY to the client with the layout.
      3. GradePlayer builds `AllCards`. Each entry = { IsReal, CardPart,
         ButtonClass (a BounceButton whose .Object is the clickable GuiButton),
         FrontDisplayClass, ... }. Cards start FACE-DOWN (card-back image).
         The front (sword model vs JokerCardFrame) is only built on reveal.

    WHAT THAT MEANS FOR ESP:
      * The ONLY reliable pre-click signal is AllCards[i].IsReal from the
        module's live data. While a card is face-down there is nothing visual
        to read — so if we cannot read AllCards, we CANNOT know which card is
        the sword, and we say so instead of guessing (a wrong "safe" guess is
        how you lose a sword).
      * Reading AllCards needs executor functions (getgc / getupvalue(s) /
        getsenv / debug.*). With a capable executor this is rock-solid and
        supports any number of swords/jokers, live swaps, and tricks.
      * Because the OUTCOME is rolled on the server before the animation, no
        client script can *guarantee* a save. What this does is the maximum
        possible client-side: read the true card identities, highlight them,
        and BLOCK clicks on your real swords so you never burn one by hand.

    LEGEND:
      GREEN  ⚔ = your REAL SWORD  (do NOT burn — guard blocks clicks on it)
      RED    🤡 = JOKER            (safe to burn)
      YELLOW ❓ = unknown / can't read data (be careful — see panel warning)

    CONFIG:
      _G.GradeGuard   = true/false  toggle the click guard (default true)
      _G.GradeRescan()              force a rescan
]]

local Players            = game:GetService("Players")
local RunService         = game:GetService("RunService")
local TweenService       = game:GetService("TweenService")
local UserInputService   = game:GetService("UserInputService")

local player    = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

----------------------------------------------------------------------
-- Config / palette
----------------------------------------------------------------------
local SWORD_COLOR   = Color3.fromRGB(30, 220, 80)    -- green  = your sword
local JOKER_COLOR   = Color3.fromRGB(220, 40, 40)    -- red    = joker
local UNKNOWN_COLOR = Color3.fromRGB(255, 200, 0)    -- yellow = unknown
local RIGGED_COLOR  = Color3.fromRGB(255, 80, 0)     -- orange = swap/blocked
local PANEL_BG      = Color3.fromRGB(18, 18, 24)
local PANEL_ACCENT  = Color3.fromRGB(30, 30, 42)
local WARN_COLOR    = Color3.fromRGB(255, 170, 40)

local CARD_BACK_ASSET  = "rbxassetid://15282838809"
local FRAME_SKIP       = 2        -- poll module every N frames (~30Hz)
local SCAN_RETRIES     = 25
local SCAN_RETRY_DELAY = 0.35

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------
local activeHighlights = {}
local activeConnections = {}
local gradeObj          = nil      -- the LIVE module table holding AllCards
local cardStates        = {}       -- [cardKey] = isReal  (swap detection)
local guardedButtons    = {}       -- [button]  = true
local swapCount         = 0
local guardBlockCount   = 0
local isGradingActive   = false
local renderConn        = nil
local frameCounter      = 0
local canReadTruth      = false    -- did we find AllCards this round?

_G.GradeGuard = (_G.GradeGuard ~= false)   -- default on, preserve if re-run

-- Panel label handles
local panelGui
local swordLbl, jokerLbl, unknownLbl, statusLbl, statusDot, guardLbl, warnLbl

----------------------------------------------------------------------
-- Forward declarations (avoids ordering bugs)
----------------------------------------------------------------------
local scanAndHighlight
local findGUIFolder
local clearGuards

----------------------------------------------------------------------
-- Small helpers
----------------------------------------------------------------------
local function track(conn) table.insert(activeConnections, conn); return conn end

local function disconnectAll()
    for _, c in ipairs(activeConnections) do pcall(function() c:Disconnect() end) end
    activeConnections = {}
end

local function clearHighlights()
    for _, obj in ipairs(activeHighlights) do
        pcall(function() if obj and obj.Parent then obj:Destroy() end end)
    end
    activeHighlights = {}
end

local function safeType(v)
    local ok, t = pcall(typeof, v)
    return ok and t or type(v)
end

----------------------------------------------------------------------
-- Panel GUI
----------------------------------------------------------------------
local function destroyPanel()
    if panelGui and panelGui.Parent then panelGui:Destroy() end
    panelGui = nil
end

local function createPanel()
    destroyPanel()

    local gui = Instance.new("ScreenGui")
    gui.Name = "_GradePanel"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.DisplayOrder = 10000

    local frame = Instance.new("Frame")
    frame.Name = "Panel"
    frame.Size = UDim2.new(0, 168, 0, 248)
    frame.Position = UDim2.new(1, 20, 0.5, -124)
    frame.BackgroundColor3 = PANEL_BG
    frame.BackgroundTransparency = 0.05
    frame.BorderSizePixel = 0
    frame.Parent = gui
    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 10)
    local fs = Instance.new("UIStroke", frame)
    fs.Color = Color3.fromRGB(60, 60, 80); fs.Thickness = 1; fs.Transparency = 0.3

    -- Title bar (drag handle)
    local title = Instance.new("Frame", frame)
    title.Size = UDim2.new(1, 0, 0, 30)
    title.BackgroundColor3 = PANEL_ACCENT; title.BackgroundTransparency = 0.1
    title.BorderSizePixel = 0
    Instance.new("UICorner", title).CornerRadius = UDim.new(0, 10)
    local tt = Instance.new("TextLabel", title)
    tt.Size = UDim2.new(1, -12, 1, 0); tt.Position = UDim2.new(0, 10, 0, 0)
    tt.BackgroundTransparency = 1; tt.Text = "Grade Helper v9.2"
    tt.TextColor3 = Color3.new(1, 1, 1); tt.TextSize = 13
    tt.Font = Enum.Font.GothamBold; tt.TextXAlignment = Enum.TextXAlignment.Left

    -- Status row
    local sr = Instance.new("Frame", frame)
    sr.Size = UDim2.new(1, -16, 0, 18); sr.Position = UDim2.new(0, 8, 0, 36)
    sr.BackgroundTransparency = 1
    statusDot = Instance.new("Frame", sr)
    statusDot.Size = UDim2.new(0, 8, 0, 8); statusDot.Position = UDim2.new(0, 0, 0.5, -4)
    statusDot.BackgroundColor3 = Color3.fromRGB(100, 100, 100); statusDot.BorderSizePixel = 0
    Instance.new("UICorner", statusDot).CornerRadius = UDim.new(1, 0)
    statusLbl = Instance.new("TextLabel", sr)
    statusLbl.Size = UDim2.new(1, -14, 1, 0); statusLbl.Position = UDim2.new(0, 14, 0, 0)
    statusLbl.BackgroundTransparency = 1; statusLbl.Text = "Waiting..."
    statusLbl.TextColor3 = Color3.fromRGB(170, 170, 180); statusLbl.TextSize = 11
    statusLbl.Font = Enum.Font.Gotham; statusLbl.TextXAlignment = Enum.TextXAlignment.Left

    local div = Instance.new("Frame", frame)
    div.Size = UDim2.new(1, -20, 0, 1); div.Position = UDim2.new(0, 10, 0, 60)
    div.BackgroundColor3 = Color3.fromRGB(60, 60, 80); div.BackgroundTransparency = 0.5
    div.BorderSizePixel = 0

    local function row(y, color, emoji, name)
        local r = Instance.new("Frame", frame)
        r.Size = UDim2.new(1, -16, 0, 26); r.Position = UDim2.new(0, 8, 0, y)
        r.BackgroundTransparency = 1
        local d = Instance.new("Frame", r)
        d.Size = UDim2.new(0, 10, 0, 10); d.Position = UDim2.new(0, 0, 0.5, -5)
        d.BackgroundColor3 = color; d.BorderSizePixel = 0
        Instance.new("UICorner", d).CornerRadius = UDim.new(0, 3)
        local e = Instance.new("TextLabel", r)
        e.Size = UDim2.new(0, 18, 1, 0); e.Position = UDim2.new(0, 15, 0, 0)
        e.BackgroundTransparency = 1; e.Text = emoji; e.TextSize = 13; e.Font = Enum.Font.Gotham
        local n2 = Instance.new("TextLabel", r)
        n2.Size = UDim2.new(0, 60, 1, 0); n2.Position = UDim2.new(0, 35, 0, 0)
        n2.BackgroundTransparency = 1; n2.Text = name
        n2.TextColor3 = Color3.fromRGB(200, 200, 210); n2.TextSize = 11
        n2.Font = Enum.Font.Gotham; n2.TextXAlignment = Enum.TextXAlignment.Left
        local c = Instance.new("TextLabel", r)
        c.Size = UDim2.new(0, 30, 0, 20); c.AnchorPoint = Vector2.new(1, 0.5)
        c.Position = UDim2.new(1, 0, 0.5, 0); c.BackgroundColor3 = color
        c.BackgroundTransparency = 0.8; c.TextColor3 = Color3.new(1, 1, 1)
        c.TextSize = 12; c.Font = Enum.Font.GothamBold; c.Text = "0"
        Instance.new("UICorner", c).CornerRadius = UDim.new(0, 6)
        return c
    end

    swordLbl   = row(68,  SWORD_COLOR,   "\xE2\x9A\x94",     "Swords")
    jokerLbl   = row(96,  JOKER_COLOR,   "\xF0\x9F\xA4\xA1", "Jokers")
    unknownLbl = row(124, UNKNOWN_COLOR, "\xE2\x9D\x93",     "Unknown")

    -- Guard status
    local gr = Instance.new("Frame", frame)
    gr.Size = UDim2.new(1, -16, 0, 18); gr.Position = UDim2.new(0, 8, 0, 154)
    gr.BackgroundTransparency = 1
    local gi = Instance.new("TextLabel", gr)
    gi.Size = UDim2.new(0, 16, 1, 0); gi.BackgroundTransparency = 1
    gi.Text = "\xF0\x9F\x9B\xA1"; gi.TextSize = 11; gi.Font = Enum.Font.Gotham
    guardLbl = Instance.new("TextLabel", gr)
    guardLbl.Size = UDim2.new(1, -18, 1, 0); guardLbl.Position = UDim2.new(0, 18, 0, 0)
    guardLbl.BackgroundTransparency = 1; guardLbl.Text = "Guard: ON"
    guardLbl.TextColor3 = SWORD_COLOR; guardLbl.TextSize = 10
    guardLbl.Font = Enum.Font.GothamBold; guardLbl.TextXAlignment = Enum.TextXAlignment.Left

    -- Warning / info box (wraps)
    warnLbl = Instance.new("TextLabel", frame)
    warnLbl.Size = UDim2.new(1, -16, 0, 56); warnLbl.Position = UDim2.new(0, 8, 0, 178)
    warnLbl.BackgroundTransparency = 1; warnLbl.Text = ""
    warnLbl.TextColor3 = WARN_COLOR; warnLbl.TextSize = 10
    warnLbl.Font = Enum.Font.Gotham; warnLbl.TextWrapped = true
    warnLbl.TextXAlignment = Enum.TextXAlignment.Left
    warnLbl.TextYAlignment = Enum.TextYAlignment.Top

    -- Dragging
    local dragging, dragStart, startPos = false, nil, nil
    title.InputBegan:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1
            or i.UserInputType == Enum.UserInputType.Touch then
            dragging = true; dragStart = i.Position; startPos = frame.Position
        end
    end)
    title.InputEnded:Connect(function(i)
        if i.UserInputType == Enum.UserInputType.MouseButton1
            or i.UserInputType == Enum.UserInputType.Touch then dragging = false end
    end)
    UserInputService.InputChanged:Connect(function(i)
        if dragging and (i.UserInputType == Enum.UserInputType.MouseMovement
            or i.UserInputType == Enum.UserInputType.Touch) then
            local delta = i.Position - dragStart
            frame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)

    gui.Parent = playerGui
    panelGui = gui
    TweenService:Create(frame, TweenInfo.new(0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
        { Position = UDim2.new(1, -178, 0.5, -124) }):Play()
end

local function setPanel(swords, jokers, unknowns, status, statusColor, warnText)
    if not panelGui or not panelGui.Parent then createPanel() end
    if swordLbl   then swordLbl.Text   = tostring(swords)   end
    if jokerLbl   then jokerLbl.Text   = tostring(jokers)   end
    if unknownLbl then unknownLbl.Text = tostring(unknowns) end
    if statusLbl  then statusLbl.Text  = status end
    if statusDot  then statusDot.BackgroundColor3 = statusColor or Color3.fromRGB(100,100,100) end
    if guardLbl then
        if _G.GradeGuard then
            guardLbl.Text = guardBlockCount > 0
                and ("Guard: ON (blocked " .. guardBlockCount .. ")") or "Guard: ON"
            guardLbl.TextColor3 = SWORD_COLOR
        else
            guardLbl.Text = "Guard: OFF"; guardLbl.TextColor3 = JOKER_COLOR
        end
    end
    if warnLbl then warnLbl.Text = warnText or "" end
end

----------------------------------------------------------------------
-- ESP: 3D card part
----------------------------------------------------------------------
local function espCard3D(part, color, label, swapped)
    if not part or safeType(part) ~= "Instance" or not part:IsA("BasePart") then return end
    local old = part:FindFirstChild("_GHL3D"); if old then old:Destroy() end
    local oldbb = part:FindFirstChild("_GHBB"); if oldbb then oldbb:Destroy() end

    local hl = Instance.new("Highlight")
    hl.Name = "_GHL3D"; hl.FillColor = color
    hl.FillTransparency = swapped and 0.25 or 0.5
    hl.OutlineColor = color; hl.OutlineTransparency = 0
    hl.Adornee = part; hl.Parent = part
    table.insert(activeHighlights, hl)

    local bb = Instance.new("BillboardGui")
    bb.Name = "_GHBB"; bb.Size = UDim2.new(0, 110, 0, swapped and 44 or 30)
    bb.StudsOffset = Vector3.new(0, 2.6, 0); bb.AlwaysOnTop = true
    bb.Adornee = part; bb.Parent = part
    table.insert(activeHighlights, bb)

    local lbl = Instance.new("TextLabel", bb)
    lbl.Size = UDim2.new(1, 0, 0, 30); lbl.BackgroundColor3 = color
    lbl.BackgroundTransparency = 0.1; lbl.TextColor3 = Color3.new(1, 1, 1)
    lbl.TextScaled = true; lbl.Font = Enum.Font.GothamBold; lbl.Text = label
    Instance.new("UICorner", lbl).CornerRadius = UDim.new(0, 6)
    local ls = Instance.new("UIStroke", lbl); ls.Color = Color3.new(0,0,0); ls.Transparency = 0.4

    if swapped then
        local w = Instance.new("TextLabel", bb)
        w.Size = UDim2.new(1, 0, 0, 14); w.Position = UDim2.new(0, 0, 0, 30)
        w.BackgroundColor3 = RIGGED_COLOR; w.BackgroundTransparency = 0.05
        w.TextColor3 = Color3.new(1,1,1); w.TextScaled = true
        w.Font = Enum.Font.GothamBold; w.Text = "\xE2\x9A\xA0 SWAPPED"
        Instance.new("UICorner", w).CornerRadius = UDim.new(0, 4)
    end
end

----------------------------------------------------------------------
-- ESP: GUI button
----------------------------------------------------------------------
local function espCardGui(obj, color, label, swapped)
    if not obj or safeType(obj) ~= "Instance" or not obj:IsA("GuiObject") then return end
    local old = obj:FindFirstChild("_GHL"); if old then old:Destroy() end
    local oldt = obj:FindFirstChild("_GHTag"); if oldt then oldt:Destroy() end

    local stroke = Instance.new("UIStroke")
    stroke.Name = "_GHL"; stroke.Color = color
    stroke.Thickness = swapped and 6 or 4
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = obj
    table.insert(activeHighlights, stroke)
    TweenService:Create(stroke, TweenInfo.new(0.6, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
        { Thickness = swapped and 3 or 2, Transparency = 0.25 }):Play()

    local tag = Instance.new("TextLabel")
    tag.Name = "_GHTag"; tag.Size = UDim2.new(1, 0, 0, 22)
    tag.AnchorPoint = Vector2.new(0.5, 1); tag.Position = UDim2.new(0.5, 0, 0, -2)
    tag.BackgroundColor3 = color; tag.BackgroundTransparency = 0.1
    tag.TextColor3 = Color3.new(1, 1, 1); tag.TextScaled = true
    tag.Font = Enum.Font.GothamBold; tag.Text = label
    tag.ZIndex = obj.ZIndex + 20; tag.Parent = obj
    table.insert(activeHighlights, tag)
    Instance.new("UICorner", tag).CornerRadius = UDim.new(0, 4)

    if swapped then
        local w = Instance.new("TextLabel")
        w.Name = "_GHSwap"; w.Size = UDim2.new(1, 0, 0, 13)
        w.AnchorPoint = Vector2.new(0.5, 1); w.Position = UDim2.new(0.5, 0, 0, -24)
        w.BackgroundColor3 = RIGGED_COLOR; w.BackgroundTransparency = 0.05
        w.TextColor3 = Color3.new(1,1,1); w.TextScaled = true
        w.Font = Enum.Font.GothamBold; w.Text = "\xE2\x9A\xA0 SWAPPED"
        w.ZIndex = obj.ZIndex + 21; w.Parent = obj
        table.insert(activeHighlights, w)
        Instance.new("UICorner", w).CornerRadius = UDim.new(0, 4)
    end
end

local function flashBlocked(part, obj)
    if part and safeType(part) == "Instance" and part:IsA("BasePart") then
        local bb = Instance.new("BillboardGui")
        bb.Size = UDim2.new(0, 150, 0, 38); bb.StudsOffset = Vector3.new(0, 3.6, 0)
        bb.AlwaysOnTop = true; bb.Adornee = part; bb.Parent = part
        local l = Instance.new("TextLabel", bb)
        l.Size = UDim2.new(1,0,1,0); l.BackgroundColor3 = RIGGED_COLOR
        l.TextColor3 = Color3.new(1,1,1); l.TextScaled = true
        l.Font = Enum.Font.GothamBold; l.Text = "\xE2\x9A\xA0 BLOCKED!"
        Instance.new("UICorner", l).CornerRadius = UDim.new(0, 8)
        task.delay(1.5, function() pcall(function() bb:Destroy() end) end)
    end
    if obj and safeType(obj) == "Instance" and obj:IsA("GuiObject") then
        local w = Instance.new("TextLabel")
        w.Size = UDim2.new(1, 12, 0, 26); w.AnchorPoint = Vector2.new(0.5, 1)
        w.Position = UDim2.new(0.5, 0, 0, -4); w.BackgroundColor3 = RIGGED_COLOR
        w.TextColor3 = Color3.new(1,1,1); w.TextScaled = true
        w.Font = Enum.Font.GothamBold; w.Text = "\xE2\x9A\xA0 BLOCKED!"
        w.ZIndex = obj.ZIndex + 40; w.Parent = obj
        Instance.new("UICorner", w).CornerRadius = UDim.new(0, 6)
        task.delay(1.5, function() pcall(function() w:Destroy() end) end)
    end
end

----------------------------------------------------------------------
-- Executor capability detection
----------------------------------------------------------------------
local EXEC = {
    getgc        = (type(getgc) == "function") and getgc or nil,
    getupvalues  = (type(getupvalues) == "function") and getupvalues
                    or (debug and type(debug.getupvalues) == "function" and debug.getupvalues) or nil,
    getupvalue   = (type(getupvalue) == "function") and getupvalue
                    or (debug and type(debug.getupvalue) == "function" and debug.getupvalue) or nil,
    getsenv      = (type(getsenv) == "function") and getsenv or nil,
    getconns     = (type(getconnections) == "function") and getconnections or nil,
}
local HAS_ANY_READ = EXEC.getgc or EXEC.getupvalues or EXEC.getupvalue or EXEC.getsenv

----------------------------------------------------------------------
-- Find the LIVE grade object (the table that owns AllCards)
----------------------------------------------------------------------
local function isCardEntry(e)
    if type(e) ~= "table" then return false end
    for _, f in ipairs({ "IsReal", "CardPart", "ButtonClass", "FrontDisplayClass" }) do
        local ok, v = pcall(function() return rawget(e, f) end)
        if ok and v ~= nil then return true end
    end
    return false
end

-- A table "owns the cards" if AllCards is a non-empty array of card-shaped
-- entries. We deliberately DO NOT require IsReal to be a boolean: the game may
-- set it lazily (nil until a card is revealed), and that over-strict check made
-- v9 reject the real table and highlight nothing.
local function allCardsLooksValid(t)
    if type(t) ~= "table" then return false end
    local ok, cards = pcall(function() return rawget(t, "AllCards") end)
    if not ok or type(cards) ~= "table" or #cards == 0 then return false end
    for _, e in ipairs(cards) do
        if isCardEntry(e) then return true end
    end
    return false
end

local function looksLikeGradeObject(t)
    return allCardsLooksValid(t)
end

local function findGradeObject()
    -- Re-use cached object while it's still valid
    if gradeObj and allCardsLooksValid(gradeObj) then return gradeObj end
    gradeObj = nil

    -- 1) getgc: scan all live tables
    if EXEC.getgc then
        local ok, gc = pcall(EXEC.getgc, true)
        if ok and type(gc) == "table" then
            for _, obj in ipairs(gc) do
                if looksLikeGradeObject(obj) and allCardsLooksValid(obj) then
                    gradeObj = obj; return gradeObj
                end
            end
        end
    end

    -- 2) getupvalues: scan upvalues of every live function
    if EXEC.getgc and EXEC.getupvalues then
        local ok, gc = pcall(EXEC.getgc, true)
        if ok and type(gc) == "table" then
            for _, f in ipairs(gc) do
                if type(f) == "function" then
                    local ok2, ups = pcall(EXEC.getupvalues, f)
                    if ok2 and type(ups) == "table" then
                        for _, v in pairs(ups) do
                            if looksLikeGradeObject(v) and allCardsLooksValid(v) then
                                gradeObj = v; return gradeObj
                            end
                        end
                    end
                end
            end
        end
    end

    -- 3) getsenv on the grade scripts, scan their environment
    if EXEC.getsenv then
        local gg = playerGui:FindFirstChild("GradeGui")
        local roots = {}
        if gg then
            table.insert(roots, gg)
        end
        for _, root in ipairs(roots) do
            for _, d in ipairs(root:GetDescendants()) do
                if d:IsA("LocalScript") or d:IsA("ModuleScript") then
                    local ok, env = pcall(EXEC.getsenv, d)
                    if ok and type(env) == "table" then
                        for _, v in pairs(env) do
                            if looksLikeGradeObject(v) and allCardsLooksValid(v) then
                                gradeObj = v; return gradeObj
                            end
                        end
                    end
                end
            end
        end
    end

    return nil
end

----------------------------------------------------------------------
-- Resolve a card entry to its 3D part and clickable button
----------------------------------------------------------------------
local function entryPart(info)
    local ok, p = pcall(function() return rawget(info, "CardPart") end)
    if ok and p and safeType(p) == "Instance" and p:IsA("BasePart") then return p end
    return nil
end

local function entryButton(info)
    local ok, bc = pcall(function() return rawget(info, "ButtonClass") end)
    if not ok or type(bc) ~= "table" then return nil end
    for _, f in ipairs({ "Object", "Button" }) do
        local ok2, o = pcall(function() return rawget(bc, f) end)
        if ok2 and o and safeType(o) == "Instance" and o:IsA("GuiObject") then return o end
    end
    return nil
end

local function cardKey(info, part, btn)
    if part then return part end
    if btn then return btn end
    return info
end

----------------------------------------------------------------------
-- Click guard: block clicks on real-sword cards (re-verify at click time)
----------------------------------------------------------------------
local function installGuard(btn)
    if not btn or guardedButtons[btn] then return end
    if not EXEC.getconns then return end          -- guard needs getconnections
    if not btn:IsA("GuiButton") then return end

    local ok, conns = pcall(EXEC.getconns, btn.MouseButton1Click)
    if not ok or type(conns) ~= "table" then return end

    local origFns, disabledConns = {}, {}
    for _, c in ipairs(conns) do
        if c.Function then
            table.insert(origFns, c.Function)
            table.insert(disabledConns, c)   -- keep the connection objects to re-enable later
            pcall(function() c:Disable() end)
        end
    end
    if #origFns == 0 then return end

    local function fireOriginals()
        for _, fn in ipairs(origFns) do pcall(fn) end
    end

    -- NOTE: do NOT track() this via activeConnections. We own its lifecycle in
    -- clearGuards so re-hooking mid-round can't orphan a disabled button.
    local guardConn = btn.MouseButton1Click:Connect(function()
        if not _G.GradeGuard then fireOriginals(); return end

        -- Re-read truth for THIS button at click time
        local isReal = nil
        if gradeObj and allCardsLooksValid(gradeObj) then
            local cards = rawget(gradeObj, "AllCards")
            for _, info in ipairs(cards) do
                if type(info) == "table" and entryButton(info) == btn then
                    local ok2, ir = pcall(function() return rawget(info, "IsReal") end)
                    if ok2 then isReal = ir end
                    break
                end
            end
        end

        if isReal == true then
            guardBlockCount = guardBlockCount + 1
            flashBlocked(nil, btn)
            task.defer(scanAndHighlight)
            return                      -- BLOCK: this is your sword
        end
        fireOriginals()                 -- safe (joker or unknown) -> allow
    end)

    guardedButtons[btn] = { conn = guardConn, disabled = disabledConns }
end

clearGuards = function()
    for _, data in pairs(guardedButtons) do
        -- remove our guard
        if data.conn then pcall(function() data.conn:Disconnect() end) end
        -- restore the game's original click handlers
        if data.disabled then
            for _, c in ipairs(data.disabled) do
                pcall(function() c:Enable() end)
            end
        end
    end
    guardedButtons = {}
end

----------------------------------------------------------------------
-- Visual fallback classifier (ONLY meaningful after a card is revealed)
----------------------------------------------------------------------
local function isJokerName(n)
    n = n:lower()
    return n:find("joker") ~= nil or n:find("clown") ~= nil or n:find("jester") ~= nil
end

findGUIFolder = function()
    for _, where in ipairs({ playerGui, workspace, workspace.CurrentCamera }) do
        if where then
            local f = where:FindFirstChild("GUIFolder")
            if f then return f end
        end
    end
    return nil
end

-- returns true=sword, false=joker, nil=can't tell (face-down / no model yet)
local function visualClassify(container)
    if not container then return nil end
    local sawJoker, sawSwordModel, sawFront = false, false, false
    for _, d in ipairs(container:GetDescendants()) do
        local nm = d.Name
        if isJokerName(nm) or nm == "JokerCardFrame" then sawJoker = true end
        if nm == "SwordGridButton" or nm == "FrontDisplayClass" then sawSwordModel = true end
        if nm == "FrontGui" or nm == "FrontDisplayClass" then sawFront = true end
        if d:IsA("ViewportFrame") then
            sawFront = true
            for _, c in ipairs(d:GetDescendants()) do
                if c:IsA("MeshPart") or c:IsA("Model") or c:IsA("UnionOperation")
                    or c:IsA("SpecialMesh") then sawSwordModel = true end
            end
        end
    end
    if sawJoker then return false end
    if sawSwordModel then return true end
    if not sawFront then return nil end   -- face-down, unknown
    return nil
end

----------------------------------------------------------------------
-- MAIN SCAN
----------------------------------------------------------------------
scanAndHighlight = function()
    clearHighlights()

    local gg = playerGui:FindFirstChild("GradeGui")
    local visible = gg ~= nil and (not gg:IsA("ScreenGui") or gg.Enabled)
    if not visible then
        canReadTruth = false
        setPanel(0, 0, 0, "Waiting for grade...", Color3.fromRGB(100,100,100), "")
        return 0
    end

    local swords, jokers, unknowns = 0, 0, 0

    -- ===== PRIMARY: read the true AllCards table =====
    local obj = findGradeObject()
    if obj and allCardsLooksValid(obj) then
        canReadTruth = true
        local cards = rawget(obj, "AllCards")
        for _, info in ipairs(cards) do
            if type(info) == "table" then
                local okIR, rawReal = pcall(function() return rawget(info, "IsReal") end)
                -- state: true = sword, false = joker, nil = not revealed/known yet
                local state
                if okIR and rawReal ~= nil then state = (rawReal and true) or false end
                local part = entryPart(info)
                local btn  = entryButton(info)
                local key  = cardKey(info, part, btn)

                -- swap detection (only when we actually know the state)
                local swapped = false
                local prev = cardStates[key]
                if state ~= nil and prev ~= nil and prev ~= state then
                    swapped = true; swapCount = swapCount + 1
                end
                if state ~= nil then cardStates[key] = state end

                local color, label
                if state == true then
                    color, label = SWORD_COLOR, "\xE2\x9A\x94 KEEP"
                    swords = swords + 1
                elseif state == false then
                    color, label = JOKER_COLOR, "\xF0\x9F\xA4\xA1 BURN"
                    jokers = jokers + 1
                else
                    color, label = UNKNOWN_COLOR, "\xE2\x9D\x93 ?"
                    unknowns = unknowns + 1
                end

                if part then espCard3D(part, color, label, swapped) end
                if btn then
                    espCardGui(btn, color, label, swapped)
                    if state == true then installGuard(btn) end   -- only guard known swords
                end
            end
        end

        local extra = {}
        if swapCount > 0 then table.insert(extra, "swaps:" .. swapCount) end
        if guardBlockCount > 0 then table.insert(extra, "blocked:" .. guardBlockCount) end
        local status = "Reading card data \xE2\x9C\x93"
        if #extra > 0 then status = status .. " (" .. table.concat(extra, " ") .. ")" end
        setPanel(swords, jokers, unknowns, status, SWORD_COLOR,
            "GREEN=KEEP (your sword) \xC2\xB7 RED=BURN (joker) \xC2\xB7 YELLOW=not revealed yet. Guard blocks clicks on swords.")
        return swords + jokers + unknowns
    end

    -- ===== FALLBACK: can't read the card table -> locate the cards visually =====
    -- (This is what makes it highlight SOMETHING even on weak executors. We mark
    --  a sword green / joker red only when the card is revealed enough to tell;
    --  face-down cards show yellow because they genuinely can't be known here.)
    canReadTruth = false
    local guiFolder = findGUIFolder()
    local tagged = {}

    local function tag3D(part, container)
        if not part or tagged[part] or not part:IsA("BasePart") or not part.Parent then return end
        tagged[part] = true
        local cls = visualClassify(container or part)
        if cls == true then
            espCard3D(part, SWORD_COLOR, "\xE2\x9A\x94 KEEP"); swords = swords + 1
        elseif cls == false then
            espCard3D(part, JOKER_COLOR, "\xF0\x9F\xA4\xA1 BURN"); jokers = jokers + 1
        else
            espCard3D(part, UNKNOWN_COLOR, "\xE2\x9D\x93 ?"); unknowns = unknowns + 1
        end
    end
    local function tagGui(obj, container)
        if not obj or tagged[obj] or not obj:IsA("GuiObject") or not obj.Parent then return end
        tagged[obj] = true
        local cls = visualClassify(container or obj)
        if cls == true then
            espCardGui(obj, SWORD_COLOR, "\xE2\x9A\x94 KEEP"); swords = swords + 1
        elseif cls == false then
            espCardGui(obj, JOKER_COLOR, "\xF0\x9F\xA4\xA1 BURN"); jokers = jokers + 1
        else
            espCardGui(obj, UNKNOWN_COLOR, "\xE2\x9D\x93 ?"); unknowns = unknowns + 1
        end
    end

    -- A) The real cards: 3D parts that GUIFolder SurfaceGuis are adorned to.
    local adornedFront = {}
    if guiFolder then
        for _, g in ipairs(guiFolder:GetDescendants()) do
            if g:IsA("SurfaceGui") and g.Name == "FrontGui"
                and g.Adornee and g.Adornee:IsA("BasePart") then
                adornedFront[g.Adornee] = g
            end
        end
        for _, g in ipairs(guiFolder:GetDescendants()) do
            if g:IsA("SurfaceGui") and g.Adornee and g.Adornee:IsA("BasePart") then
                tag3D(g.Adornee, adornedFront[g.Adornee] or g.Adornee)
            end
        end
    end

    -- B) 3D card parts under the camera that carry Back/Front guis directly.
    local cam = workspace.CurrentCamera
    if cam then
        for _, d in ipairs(cam:GetDescendants()) do
            if d:IsA("BasePart") and (d:FindFirstChild("BackGui") or d:FindFirstChild("FrontGui")) then
                tag3D(d, d:FindFirstChild("FrontGui") or d)
            end
        end
    end

    -- C) Same, anywhere in the workspace (older layouts).
    for _, d in ipairs(workspace:GetDescendants()) do
        if d:IsA("BasePart") and (d:FindFirstChild("BackGui") or d:FindFirstChild("FrontGui")) then
            tag3D(d, d:FindFirstChild("FrontGui") or d)
        end
    end

    -- D) 2D card buttons inside GradeGui: the card-back image, or a Holder's children.
    do
        local root = gg:FindFirstChild("GradePlayer") or gg
        for _, d in ipairs(root:GetDescendants()) do
            if (d:IsA("ImageButton") or d:IsA("ImageLabel")) and d.Image == CARD_BACK_ASSET then
                local card = d.Parent
                if card and card:IsA("GuiObject") then tagGui(card, card) end
            elseif d.Name == "Holder" and d:IsA("GuiObject") then
                for _, card in ipairs(d:GetChildren()) do
                    if card:IsA("GuiObject") and not card:IsA("UIListLayout")
                        and not card:IsA("UIGridLayout") and not card:IsA("UIPadding") then
                        local target = card:FindFirstChildWhichIsA("ImageButton", true)
                            or card:FindFirstChildWhichIsA("TextButton", true) or card
                        tagGui(target, card)
                    end
                end
            end
        end
    end

    local total = swords + jokers + unknowns
    local warn
    if total == 0 then
        warn = HAS_ANY_READ
            and "No cards found yet. Start the grade / wait for the cards to deal - it will mark them."
            or  "\xE2\x9A\xA0 No cards found and your executor can't read game memory. Try a stronger executor."
    elseif unknowns > 0 and swords == 0 and jokers == 0 then
        warn = "\xE2\x9A\xA0 Cards are face-down. Without memory access they can't be read - YELLOW = unknown, "
            .. "don't trust it. A getgc/getupvalue executor shows the real sword."
    else
        warn = "Visual guess (memory unreadable): GREEN=KEEP, RED=BURN. Not 100% reliable; "
            .. "a getgc/getupvalue executor is."
    end
    setPanel(swords, jokers, unknowns,
        total > 0 and "Visual only" or "No cards found",
        UNKNOWN_COLOR, warn)
    return total
end

local function scanWithRetry()
    for _ = 1, SCAN_RETRIES do
        local c = scanAndHighlight()
        if c > 0 and canReadTruth then return c end
        if c > 0 then
            -- got visual-only; keep trying a bit longer for the real data
            for _ = 1, 6 do
                task.wait(SCAN_RETRY_DELAY)
                scanAndHighlight()
                if canReadTruth then return c end
            end
            return c
        end
        task.wait(SCAN_RETRY_DELAY)
    end
    return 0
end

----------------------------------------------------------------------
-- Frame-level polling (catch swaps / tricks before you can click)
----------------------------------------------------------------------
local function startRenderPolling()
    if renderConn then return end
    renderConn = RunService.RenderStepped:Connect(function()
        if not isGradingActive then return end
        frameCounter = frameCounter + 1
        if frameCounter < FRAME_SKIP then return end
        frameCounter = 0

        if not (gradeObj and allCardsLooksValid(gradeObj)) then return end
        local cards = rawget(gradeObj, "AllCards")
        -- Only DETECT a difference here; let scanAndHighlight own the counting
        -- and the "SWAPPED" rendering (don't mutate cardStates in this loop,
        -- or the rescan would see no change and skip the warning).
        local changed = false
        for _, info in ipairs(cards) do
            if type(info) == "table" then
                local okIR, isReal = pcall(function() return rawget(info, "IsReal") end)
                if okIR then
                    local key = cardKey(info, entryPart(info), entryButton(info))
                    local prev = cardStates[key]
                    if prev ~= nil and prev ~= isReal then
                        changed = true
                    end
                end
            end
        end
        if changed then scanAndHighlight() end
    end)
    track(renderConn)
end

----------------------------------------------------------------------
-- Round lifecycle
----------------------------------------------------------------------
local function resetRound()
    clearHighlights(); clearGuards()
    gradeObj = nil; cardStates = {}; swapCount = 0; guardBlockCount = 0
    canReadTruth = false
end

local function hookGradeGui()
    disconnectAll()
    clearGuards()          -- re-enable any buttons we had guarded before re-hooking
    renderConn = nil

    local gg = playerGui:FindFirstChild("GradeGui")
    if not gg then return end

    if gg:IsA("ScreenGui") then
        track(gg:GetPropertyChangedSignal("Enabled"):Connect(function()
            if gg.Enabled then
                isGradingActive = true; startRenderPolling(); task.spawn(scanWithRetry)
            else
                isGradingActive = false; resetRound()
                setPanel(0,0,0,"Waiting for grade...", Color3.fromRGB(100,100,100), "")
            end
        end))
    end

    local gp = gg:FindFirstChild("GradePlayer")
    if gp and gp:IsA("GuiObject") then
        track(gp:GetPropertyChangedSignal("Visible"):Connect(function()
            if gp.Visible then
                isGradingActive = true; startRenderPolling(); task.spawn(scanWithRetry)
            else
                isGradingActive = false; resetRound()
            end
        end))
    end

    -- cards spawn under CurrentCamera
    local cam = workspace.CurrentCamera
    if cam then
        track(cam.DescendantAdded:Connect(function(d)
            if d:IsA("BasePart") then task.delay(0.25, scanAndHighlight) end
        end))
    end
    -- reveal / UI changes
    local root = gp or gg
    track(root.DescendantAdded:Connect(function(d)
        if d:IsA("GuiObject") or d:IsA("ViewportFrame") then task.delay(0.15, scanAndHighlight) end
    end))

    local vis = (not gg:IsA("ScreenGui")) or gg.Enabled
    if gp and gp:IsA("GuiObject") then vis = vis and gp.Visible end
    if vis then isGradingActive = true; startRenderPolling(); task.spawn(scanWithRetry) end
end

local function start()
    createPanel()
    hookGradeGui()
    startRenderPolling()

    track(playerGui.ChildAdded:Connect(function(c)
        if c.Name == "GradeGui" or c.Name == "GUIFolder" then task.delay(0.3, hookGradeGui) end
    end))
    track(playerGui.ChildRemoved:Connect(function(c)
        if c.Name == "GradeGui" then
            isGradingActive = false; resetRound()
            setPanel(0,0,0,"Waiting for grade...", Color3.fromRGB(100,100,100), "")
        end
    end))

    -- slow safety heartbeat for executors without RenderStepped reliability
    task.spawn(function()
        while task.wait(1.0) do
            local gg = playerGui:FindFirstChild("GradeGui")
            if gg and ((not gg:IsA("ScreenGui")) or gg.Enabled) then
                scanAndHighlight()
            end
        end
    end)
end

----------------------------------------------------------------------
-- Init
----------------------------------------------------------------------
start()

_G.GradeRescan = function() resetRound(); return scanWithRetry() end

print("========================================")
print("[GradeHelper v9.2] loaded")
print("  GREEN \xE2\x9A\x94 = your sword (DON'T burn)")
print("  RED   \xF0\x9F\xA4\xA1 = joker (safe to burn)")
print("  YELLOW \xE2\x9D\x93 = unknown (data not readable)")
if HAS_ANY_READ then
    print("  Executor read APIs: available \xE2\x9C\x93  (reliable detection)")
else
    print("  Executor read APIs: MISSING \xE2\x9A\xA0  (face-down cards can't be known)")
end
if EXEC.getconns then
    print("  Click guard: ON (blocks clicks on your swords)")
else
    print("  Click guard: unavailable (no getconnections) \xE2\x9A\xA0")
end
print("  NOTE: the grade win/lose is rolled on the SERVER before the")
print("  card animation. This reads the true cards, highlights them, and")
print("  blocks burning your swords -- the most a client script can do.")
print("  _G.GradeGuard = false  to disable the click guard")
print("  _G.GradeRescan()       to force a rescan")
print("========================================")
