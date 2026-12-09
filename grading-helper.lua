--[[
    Grading Card Highlighter v8 — Pre-Click Guard

    GREEN  = Your sword  (BURN/pick these to grade up!)
    RED    = Joker/Clown (KEEP away - don't touch!)
    YELLOW = Unknown     (be careful)

    Pick the GREEN cards. Leave the RED clowns alone.

    Anti-rig v2:
      - RenderStepped (every frame) watches AllCards.IsReal for swaps
      - Click guard intercepts card clicks and re-verifies before allowing
      - If the game swapped a card right before your click, it BLOCKS the click
        and flashes a "RIGGED!" warning so you don't lose your sword

    _G.GradeRescan()   force rescan
    _G.GradeGuard      true/false to toggle click guard (default on)
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local JOKER_COLOR = Color3.fromRGB(220, 40, 40)
local SWORD_COLOR = Color3.fromRGB(30, 220, 80)
local UNKNOWN_COLOR = Color3.fromRGB(255, 200, 0)
local RIGGED_COLOR = Color3.fromRGB(255, 80, 0)
local PANEL_BG = Color3.fromRGB(18, 18, 24)
local PANEL_ACCENT = Color3.fromRGB(30, 30, 42)
local CARD_BACK_ASSET = "rbxassetid://15282838809"
local SCAN_RETRIES = 20
local SCAN_RETRY_DELAY = 0.4
local DEBOUNCE_TIME = 0.15

local activeHighlights = {}
local activeConnections = {}
local lastScanTime = 0
local gradeModuleData = nil
local panelGui = nil
local swordCountLabel, jokerCountLabel, unknownCountLabel, statusLabel, statusDot
local lastCardCount = 0
local cardStates = {} -- {part -> isReal} to detect swaps
local swapCount = 0
local guardBlockCount = 0
local renderConn = nil -- RenderStepped connection for frame-by-frame polling
local guardedButtons = {} -- {button -> {origConnections, cardInfo}} for click guard
local isGradingActive = false

_G.GradeGuard = true -- toggle click guard on/off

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
    gui.DisplayOrder = 999
    gui.IgnoreGuiInset = false

    local frame = Instance.new("Frame")
    frame.Name = "Panel"
    frame.Size = UDim2.new(0, 155, 0, 220)
    frame.Position = UDim2.new(1, 20, 0.5, -110)
    frame.BackgroundColor3 = PANEL_BG
    frame.BackgroundTransparency = 0.06
    frame.BorderSizePixel = 0
    frame.Parent = gui

    Instance.new("UICorner", frame).CornerRadius = UDim.new(0, 10)
    local fs = Instance.new("UIStroke", frame)
    fs.Color = Color3.fromRGB(60, 60, 80)
    fs.Thickness = 1
    fs.Transparency = 0.3

    local title = Instance.new("Frame", frame)
    title.Size = UDim2.new(1, 0, 0, 30)
    title.BackgroundColor3 = PANEL_ACCENT
    title.BackgroundTransparency = 0.1
    title.BorderSizePixel = 0
    Instance.new("UICorner", title).CornerRadius = UDim.new(0, 10)
    local tc = Instance.new("Frame", title)
    tc.Size = UDim2.new(1, 0, 0, 10)
    tc.Position = UDim2.new(0, 0, 1, -10)
    tc.BackgroundColor3 = PANEL_ACCENT
    tc.BackgroundTransparency = 0.1
    tc.BorderSizePixel = 0

    local tt = Instance.new("TextLabel", title)
    tt.Size = UDim2.new(1, -10, 1, 0)
    tt.Position = UDim2.new(0, 10, 0, 0)
    tt.BackgroundTransparency = 1
    tt.Text = "Grade Helper"
    tt.TextColor3 = Color3.new(1, 1, 1)
    tt.TextSize = 13
    tt.Font = Enum.Font.GothamBold
    tt.TextXAlignment = Enum.TextXAlignment.Left

    local sr = Instance.new("Frame", frame)
    sr.Size = UDim2.new(1, -16, 0, 18)
    sr.Position = UDim2.new(0, 8, 0, 36)
    sr.BackgroundTransparency = 1

    statusDot = Instance.new("Frame", sr)
    statusDot.Size = UDim2.new(0, 8, 0, 8)
    statusDot.Position = UDim2.new(0, 0, 0.5, -4)
    statusDot.BackgroundColor3 = Color3.fromRGB(100, 100, 100)
    statusDot.BorderSizePixel = 0
    Instance.new("UICorner", statusDot).CornerRadius = UDim.new(1, 0)

    statusLabel = Instance.new("TextLabel", sr)
    statusLabel.Size = UDim2.new(1, -14, 1, 0)
    statusLabel.Position = UDim2.new(0, 14, 0, 0)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = "Waiting..."
    statusLabel.TextColor3 = Color3.fromRGB(160, 160, 170)
    statusLabel.TextSize = 11
    statusLabel.Font = Enum.Font.Gotham
    statusLabel.TextXAlignment = Enum.TextXAlignment.Left

    local div = Instance.new("Frame", frame)
    div.Size = UDim2.new(1, -20, 0, 1)
    div.Position = UDim2.new(0, 10, 0, 60)
    div.BackgroundColor3 = Color3.fromRGB(60, 60, 80)
    div.BackgroundTransparency = 0.5
    div.BorderSizePixel = 0

    local function row(parent, y, color, emoji, name)
        local r = Instance.new("Frame", parent)
        r.Size = UDim2.new(1, -16, 0, 26)
        r.Position = UDim2.new(0, 8, 0, y)
        r.BackgroundTransparency = 1

        local d = Instance.new("Frame", r)
        d.Size = UDim2.new(0, 10, 0, 10)
        d.Position = UDim2.new(0, 0, 0.5, -5)
        d.BackgroundColor3 = color
        d.BorderSizePixel = 0
        Instance.new("UICorner", d).CornerRadius = UDim.new(0, 3)

        local e = Instance.new("TextLabel", r)
        e.Size = UDim2.new(0, 18, 1, 0)
        e.Position = UDim2.new(0, 15, 0, 0)
        e.BackgroundTransparency = 1
        e.Text = emoji
        e.TextSize = 13
        e.Font = Enum.Font.Gotham

        local n2 = Instance.new("TextLabel", r)
        n2.Size = UDim2.new(0, 55, 1, 0)
        n2.Position = UDim2.new(0, 35, 0, 0)
        n2.BackgroundTransparency = 1
        n2.Text = name
        n2.TextColor3 = Color3.fromRGB(200, 200, 210)
        n2.TextSize = 11
        n2.Font = Enum.Font.Gotham
        n2.TextXAlignment = Enum.TextXAlignment.Left

        local c = Instance.new("TextLabel", r)
        c.Size = UDim2.new(0, 28, 0, 20)
        c.AnchorPoint = Vector2.new(1, 0.5)
        c.Position = UDim2.new(1, 0, 0.5, 0)
        c.BackgroundColor3 = color
        c.BackgroundTransparency = 0.8
        c.TextColor3 = Color3.new(1, 1, 1)
        c.TextSize = 12
        c.Font = Enum.Font.GothamBold
        c.Text = "0"
        Instance.new("UICorner", c).CornerRadius = UDim.new(0, 6)
        return c
    end

    swordCountLabel = row(frame, 68, SWORD_COLOR, "\xE2\x9A\x94", "Swords")
    jokerCountLabel = row(frame, 96, JOKER_COLOR, "\xF0\x9F\xA4\xA1", "Clowns")
    unknownCountLabel = row(frame, 124, UNKNOWN_COLOR, "\xE2\x9D\x93", "Unknown")

    local guardRow = Instance.new("Frame", frame)
    guardRow.Size = UDim2.new(1, -16, 0, 18)
    guardRow.Position = UDim2.new(0, 8, 0, 155)
    guardRow.BackgroundTransparency = 1

    local shieldIcon = Instance.new("TextLabel", guardRow)
    shieldIcon.Size = UDim2.new(0, 16, 1, 0)
    shieldIcon.BackgroundTransparency = 1
    shieldIcon.Text = "\xF0\x9F\x9B\xA1"
    shieldIcon.TextSize = 11
    shieldIcon.Font = Enum.Font.Gotham

    local guardLabel = Instance.new("TextLabel", guardRow)
    guardLabel.Name = "_GuardLabel"
    guardLabel.Size = UDim2.new(1, -18, 1, 0)
    guardLabel.Position = UDim2.new(0, 18, 0, 0)
    guardLabel.BackgroundTransparency = 1
    guardLabel.Text = "Guard: ON"
    guardLabel.TextColor3 = SWORD_COLOR
    guardLabel.TextSize = 10
    guardLabel.Font = Enum.Font.GothamBold
    guardLabel.TextXAlignment = Enum.TextXAlignment.Left

    local tip = Instance.new("TextLabel", frame)
    tip.Size = UDim2.new(1, -16, 0, 22)
    tip.Position = UDim2.new(0, 8, 1, -26)
    tip.BackgroundTransparency = 1
    tip.Text = "Pick GREEN swords!"
    tip.TextColor3 = SWORD_COLOR
    tip.TextSize = 10
    tip.Font = Enum.Font.GothamBold
    tip.TextXAlignment = Enum.TextXAlignment.Center

    local dragging, dragStart, startPos = false, nil, nil
    title.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = frame.Position
        end
    end)
    title.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            frame.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y)
        end
    end)

    gui.Parent = playerGui
    panelGui = gui
    TweenService:Create(frame, TweenInfo.new(0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
        Position = UDim2.new(1, -165, 0.5, -110)
    }):Play()
end

local function updatePanel(swords, jokers, unknowns, status)
    if not panelGui or not panelGui.Parent then createPanel() end
    if swordCountLabel then swordCountLabel.Text = tostring(swords) end
    if jokerCountLabel then jokerCountLabel.Text = tostring(jokers) end
    if unknownCountLabel then unknownCountLabel.Text = tostring(unknowns) end
    if statusLabel then statusLabel.Text = status end
    if statusDot then
        statusDot.BackgroundColor3 = (swords + jokers > 0) and SWORD_COLOR or Color3.fromRGB(100, 100, 100)
    end
    if panelGui then
        local guardLabel = panelGui:FindFirstChild("_GuardLabel", true)
        if guardLabel then
            if _G.GradeGuard then
                guardLabel.Text = guardBlockCount > 0
                    and ("Guard: ON (blocked " .. guardBlockCount .. ")")
                    or "Guard: ON"
                guardLabel.TextColor3 = SWORD_COLOR
            else
                guardLabel.Text = "Guard: OFF"
                guardLabel.TextColor3 = JOKER_COLOR
            end
        end
    end
end

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------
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

local function track(conn) table.insert(activeConnections, conn) return conn end

----------------------------------------------------------------------
-- Flash warning on a card when guard blocks a click
----------------------------------------------------------------------
local function flashRigWarning(part, guiBtn)
    local function flashOnPart(p)
        if not p or not p:IsA("BasePart") or not p.Parent then return end
        local hl = Instance.new("Highlight")
        hl.Name = "_GHRig"
        hl.FillColor = RIGGED_COLOR
        hl.FillTransparency = 0
        hl.OutlineColor = Color3.new(1, 1, 1)
        hl.OutlineTransparency = 0
        hl.Adornee = p
        hl.Parent = p

        local bb = Instance.new("BillboardGui")
        bb.Name = "_GHRigBB"
        bb.Size = UDim2.new(0, 140, 0, 36)
        bb.StudsOffset = Vector3.new(0, 3.5, 0)
        bb.AlwaysOnTop = true
        bb.Adornee = p
        bb.Parent = p

        local lbl = Instance.new("TextLabel", bb)
        lbl.Size = UDim2.new(1, 0, 1, 0)
        lbl.BackgroundColor3 = RIGGED_COLOR
        lbl.BackgroundTransparency = 0
        lbl.TextColor3 = Color3.new(1, 1, 1)
        lbl.TextScaled = true
        lbl.Font = Enum.Font.GothamBold
        lbl.Text = "\xE2\x9A\xA0 RIGGED! BLOCKED!"
        Instance.new("UICorner", lbl).CornerRadius = UDim.new(0, 8)

        task.delay(1.5, function()
            pcall(function() hl:Destroy() end)
            pcall(function() bb:Destroy() end)
        end)
    end

    local function flashOnGui(g)
        if not g or not g:IsA("GuiObject") or not g.Parent then return end
        local warn = Instance.new("TextLabel")
        warn.Name = "_GHRigWarn"
        warn.Size = UDim2.new(1, 10, 0, 28)
        warn.AnchorPoint = Vector2.new(0.5, 1)
        warn.Position = UDim2.new(0.5, 0, 0, -5)
        warn.BackgroundColor3 = RIGGED_COLOR
        warn.BackgroundTransparency = 0
        warn.TextColor3 = Color3.new(1, 1, 1)
        warn.TextScaled = true
        warn.Font = Enum.Font.GothamBold
        warn.Text = "\xE2\x9A\xA0 RIGGED! BLOCKED!"
        warn.ZIndex = g.ZIndex + 20
        warn.Parent = g
        Instance.new("UICorner", warn).CornerRadius = UDim.new(0, 6)

        task.delay(1.5, function()
            pcall(function() warn:Destroy() end)
        end)
    end

    if part then flashOnPart(part) end
    if guiBtn then flashOnGui(guiBtn) end
end

----------------------------------------------------------------------
-- Click guard: intercept card clicks and verify IsReal at click time
----------------------------------------------------------------------
local function findCardInfoForButton(btn)
    if not gradeModuleData or not gradeModuleData.AllCards then return nil end
    for _, info in ipairs(gradeModuleData.AllCards) do
        if type(info) ~= "table" then continue end
        -- Match by ButtonClass
        local bc = info.ButtonClass
        if bc and type(bc) == "table" then
            local obj = bc.Object or bc.Button or bc.Frame
            if obj == btn then return info end
        end
        -- Match by CardPart (for 3D cards, button might be in BackGui)
        local cp = info.CardPart
        if cp and typeof(cp) == "Instance" then
            if btn:IsDescendantOf(cp) then return info end
            -- Check GUIFolder SurfaceGuis
            local guiFolder = findGUIFolder()
            if guiFolder then
                for _, gui in ipairs(guiFolder:GetDescendants()) do
                    if gui:IsA("SurfaceGui") and gui.Adornee == cp then
                        if btn:IsDescendantOf(gui) then return info end
                    end
                end
            end
        end
    end
    return nil
end

local function installClickGuard(btn, cardInfo)
    if not btn or not typeof(btn) == "Instance" then return end
    if guardedButtons[btn] then return end

    -- Method 1: getconnections (best — intercept and gate clicks)
    local hasGetConnections = pcall(function() return type(getconnections) == "function" end)
    if hasGetConnections and type(getconnections) == "function" then
        local signal = nil
        if btn:IsA("GuiButton") then
            signal = btn.MouseButton1Click
        end
        if not signal then return end

        local ok, conns = pcall(getconnections, signal)
        if not ok or not conns then return end

        local origFunctions = {}
        for _, conn in ipairs(conns) do
            if conn.Function then
                table.insert(origFunctions, conn.Function)
                pcall(function() conn:Disable() end)
            end
        end

        if #origFunctions == 0 then return end

        guardedButtons[btn] = {origFunctions = origFunctions, cardInfo = cardInfo}

        local guardConn = signal:Connect(function()
            if not _G.GradeGuard then
                for _, fn in ipairs(origFunctions) do
                    pcall(fn)
                end
                return
            end

            -- Re-read IsReal RIGHT NOW at click time
            local info = cardInfo
            if gradeModuleData and gradeModuleData.AllCards then
                for _, ci in ipairs(gradeModuleData.AllCards) do
                    if type(ci) == "table" then
                        local bc = ci.ButtonClass
                        if bc and type(bc) == "table" then
                            local obj = bc.Object or bc.Button or bc.Frame
                            if obj == btn then info = ci; break end
                        end
                    end
                end
            end

            if info and info.IsReal == true then
                -- This is YOUR SWORD — block the click!
                guardBlockCount = guardBlockCount + 1
                print(("[GradeHelper] GUARD BLOCKED click on sword card! (block #%d)"):format(guardBlockCount))
                flashRigWarning(info.CardPart, btn)
                -- Re-scan to update highlights
                task.defer(function() scanAndHighlight() end)
                return
            end

            -- Safe to click — it's a joker
            for _, fn in ipairs(origFunctions) do
                pcall(fn)
            end
        end)
        track(guardConn)
        return
    end

    -- Method 2: overlay guard (works without getconnections)
    if btn:IsA("GuiButton") then
        local overlay = Instance.new("TextButton")
        overlay.Name = "_GHGuard"
        overlay.Size = UDim2.new(1, 0, 1, 0)
        overlay.BackgroundTransparency = 1
        overlay.Text = ""
        overlay.ZIndex = btn.ZIndex + 50
        overlay.Parent = btn
        table.insert(activeHighlights, overlay)

        guardedButtons[btn] = {overlay = overlay, cardInfo = cardInfo}

        local guardConn = overlay.MouseButton1Click:Connect(function()
            if not _G.GradeGuard then
                -- Let click through
                overlay.Active = false
                task.delay(0.1, function()
                    if overlay and overlay.Parent then overlay.Active = true end
                end)
                return
            end

            -- Re-read IsReal RIGHT NOW
            local info = cardInfo
            if gradeModuleData and gradeModuleData.AllCards then
                for _, ci in ipairs(gradeModuleData.AllCards) do
                    if type(ci) == "table" then
                        local bc = ci.ButtonClass
                        if bc and type(bc) == "table" then
                            local obj = bc.Object or bc.Button or bc.Frame
                            if obj == btn then info = ci; break end
                        end
                    end
                end
            end

            if info and info.IsReal == true then
                -- Block!
                guardBlockCount = guardBlockCount + 1
                print(("[GradeHelper] GUARD BLOCKED click on sword card! (block #%d)"):format(guardBlockCount))
                flashRigWarning(info.CardPart, btn)
                task.defer(function() scanAndHighlight() end)
                return
            end

            -- Safe — let click through to real button
            overlay.Active = false
            task.defer(function()
                pcall(function()
                    -- Fire the real button underneath
                    if btn:IsA("GuiButton") then
                        -- Brief disable to let the real button catch input
                        task.wait()
                        if overlay and overlay.Parent then overlay.Active = true end
                    end
                end)
            end)
        end)
        track(guardConn)
    end
end

local function clearGuards()
    for btn, data in pairs(guardedButtons) do
        -- Re-enable original connections if we disabled them
        if data.origFunctions and type(getconnections) == "function" then
            pcall(function()
                local conns = getconnections(btn.MouseButton1Click)
                for _, conn in ipairs(conns) do
                    pcall(function() conn:Enable() end)
                end
            end)
        end
        if data.overlay and data.overlay.Parent then
            pcall(function() data.overlay:Destroy() end)
        end
    end
    guardedButtons = {}
end

----------------------------------------------------------------------
-- ESP on 3D card parts
----------------------------------------------------------------------
local function removeEsp3D(part)
    if not part then return end
    local old = part:FindFirstChild("_GHL3D")
    if old then old:Destroy() end
    local oldBB = part:FindFirstChild("_GHBB")
    if oldBB then oldBB:Destroy() end
end

local function espCard3D(part, color, label, swapped)
    if not part or not part:IsA("BasePart") then return end
    removeEsp3D(part)

    local hl = Instance.new("Highlight")
    hl.Name = "_GHL3D"
    hl.FillColor = color
    hl.FillTransparency = swapped and 0.3 or 0.55
    hl.OutlineColor = color
    hl.OutlineTransparency = 0
    hl.Adornee = part
    hl.Parent = part
    table.insert(activeHighlights, hl)

    local bb = Instance.new("BillboardGui")
    bb.Name = "_GHBB"
    bb.Size = UDim2.new(0, 100, 0, swapped and 42 or 28)
    bb.StudsOffset = Vector3.new(0, 2.5, 0)
    bb.AlwaysOnTop = true
    bb.Adornee = part
    bb.Parent = part
    table.insert(activeHighlights, bb)

    local lbl = Instance.new("TextLabel", bb)
    lbl.Size = UDim2.new(1, 0, 0, 28)
    lbl.BackgroundColor3 = color
    lbl.BackgroundTransparency = 0.1
    lbl.TextColor3 = Color3.new(1, 1, 1)
    lbl.TextScaled = true
    lbl.Font = Enum.Font.GothamBold
    lbl.Text = label
    Instance.new("UICorner", lbl).CornerRadius = UDim.new(0, 6)
    local ls = Instance.new("UIStroke", lbl)
    ls.Color = Color3.new(0, 0, 0)
    ls.Thickness = 1
    ls.Transparency = 0.5

    if swapped then
        local warn = Instance.new("TextLabel", bb)
        warn.Size = UDim2.new(1, 0, 0, 14)
        warn.Position = UDim2.new(0, 0, 0, 28)
        warn.BackgroundColor3 = RIGGED_COLOR
        warn.BackgroundTransparency = 0.1
        warn.TextColor3 = Color3.new(1, 1, 1)
        warn.TextScaled = true
        warn.Font = Enum.Font.GothamBold
        warn.Text = "\xE2\x9A\xA0 SWAPPED!"
        Instance.new("UICorner", warn).CornerRadius = UDim.new(0, 4)
    end
end

local function removeEspGui(guiObject)
    if not guiObject then return end
    local old = guiObject:FindFirstChild("_GHL")
    if old then old:Destroy() end
    local oldTag = guiObject:FindFirstChild("_GHTag")
    if oldTag then oldTag:Destroy() end
    local oldWarn = guiObject:FindFirstChild("_GHSwap")
    if oldWarn then oldWarn:Destroy() end
end

local function espCardGui(guiObject, color, label, swapped)
    if not guiObject or not guiObject:IsA("GuiObject") then return end
    removeEspGui(guiObject)

    local stroke = Instance.new("UIStroke")
    stroke.Name = "_GHL"
    stroke.Color = color
    stroke.Thickness = swapped and 6 or 4
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = guiObject
    table.insert(activeHighlights, stroke)

    TweenService:Create(stroke,
        TweenInfo.new(0.6, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
        {Thickness = swapped and 3 or 2, Transparency = 0.3}):Play()

    local tag = Instance.new("TextLabel")
    tag.Name = "_GHTag"
    tag.Size = UDim2.new(0.9, 0, 0, 22)
    tag.AnchorPoint = Vector2.new(0.5, 1)
    tag.Position = UDim2.new(0.5, 0, 0, -3)
    tag.BackgroundColor3 = color
    tag.BackgroundTransparency = 0.1
    tag.TextColor3 = Color3.new(1, 1, 1)
    tag.TextScaled = true
    tag.Font = Enum.Font.GothamBold
    tag.Text = label
    tag.ZIndex = guiObject.ZIndex + 10
    tag.Parent = guiObject
    table.insert(activeHighlights, tag)
    Instance.new("UICorner", tag).CornerRadius = UDim.new(0, 4)

    if swapped then
        local warn = Instance.new("TextLabel")
        warn.Name = "_GHSwap"
        warn.Size = UDim2.new(0.9, 0, 0, 14)
        warn.AnchorPoint = Vector2.new(0.5, 1)
        warn.Position = UDim2.new(0.5, 0, 0, -25)
        warn.BackgroundColor3 = RIGGED_COLOR
        warn.BackgroundTransparency = 0.1
        warn.TextColor3 = Color3.new(1, 1, 1)
        warn.TextScaled = true
        warn.Font = Enum.Font.GothamBold
        warn.Text = "\xE2\x9A\xA0 SWAPPED!"
        warn.ZIndex = guiObject.ZIndex + 11
        warn.Parent = guiObject
        table.insert(activeHighlights, warn)
        Instance.new("UICorner", warn).CornerRadius = UDim.new(0, 4)
    end
end

----------------------------------------------------------------------
-- Card detection helpers
----------------------------------------------------------------------
local function isJokerName(name)
    local low = name:lower()
    return low:find("joker") ~= nil or low:find("clown") ~= nil or low:find("jester") ~= nil
end

local function surfaceGuiHasSwordContent(gui)
    local hasViewport = false
    local hasModel = false
    local isJoker = false

    for _, desc in ipairs(gui:GetDescendants()) do
        if isJokerName(desc.Name) then isJoker = true; break end
        if desc.Name == "JokerCardFrame" then isJoker = true; break end
        if desc:IsA("ViewportFrame") then
            hasViewport = true
            for _, child in ipairs(desc:GetDescendants()) do
                if child:IsA("MeshPart") or child:IsA("UnionOperation")
                    or child:IsA("Model") or child:IsA("SpecialMesh") then
                    hasModel = true
                end
            end
        end
        if desc.Name == "SwordGridButton" or desc.Name == "FrontDisplayClass" then
            return true
        end
    end

    if isJoker then return false end
    if hasViewport and hasModel then return true end
    return false
end

----------------------------------------------------------------------
-- Find card parts
----------------------------------------------------------------------
local function findCardPartsFromCamera()
    local parts = {}
    local cam = workspace.CurrentCamera
    if not cam then return parts end
    for _, desc in ipairs(cam:GetDescendants()) do
        if desc:IsA("BasePart") then
            table.insert(parts, desc)
        end
    end
    return parts
end

local function findGUIFolder()
    local folder = playerGui:FindFirstChild("GUIFolder")
    if folder then return folder end
    folder = workspace:FindFirstChild("GUIFolder")
    if folder then return folder end
    local cam = workspace.CurrentCamera
    if cam then
        folder = cam:FindFirstChild("GUIFolder")
        if folder then return folder end
    end
    for _, child in ipairs(playerGui:GetChildren()) do
        if child:IsA("Folder") and child.Name == "GUIFolder" then
            return child
        end
    end
    return nil
end

local function classifyCardPart(part, guiFolder)
    if guiFolder then
        local hasFront = false
        local isSword = false
        local isJoker = false
        for _, gui in ipairs(guiFolder:GetDescendants()) do
            if gui:IsA("SurfaceGui") and gui.Adornee == part then
                if gui.Name == "FrontGui" then
                    hasFront = true
                    if surfaceGuiHasSwordContent(gui) then isSword = true end
                    for _, desc in ipairs(gui:GetDescendants()) do
                        if isJokerName(desc.Name) or desc.Name == "JokerCardFrame" then
                            isJoker = true; break
                        end
                    end
                end
            end
        end
        if hasFront then
            if isJoker then return false end
            return isSword
        end
    end
    local frontGui = part:FindFirstChild("FrontGui")
    if frontGui then
        for _, desc in ipairs(frontGui:GetDescendants()) do
            if isJokerName(desc.Name) or desc.Name == "JokerCardFrame" then return false end
        end
        if surfaceGuiHasSwordContent(frontGui) then return true end
        return false
    end
    local backGui = part:FindFirstChild("BackGui")
    if backGui and not frontGui then return nil end
    return nil
end

----------------------------------------------------------------------
-- Executor: get AllCards from module internals
----------------------------------------------------------------------
local function tryGetModuleCards()
    local allCards = nil

    -- Method 1: getsenv
    pcall(function()
        if type(getsenv) ~= "function" then return end
        local gradeGui = playerGui:FindFirstChild("GradeGui")
        if not gradeGui then return end
        local gp = gradeGui:FindFirstChild("GradePlayer")
        if not gp then return end
        for _, desc in ipairs(gp:GetDescendants()) do
            if desc:IsA("LocalScript") or desc:IsA("ModuleScript") then
                local ok, env = pcall(getsenv, desc)
                if ok and type(env) == "table" then
                    for _, v in pairs(env) do
                        if type(v) == "table" and rawget(v, "AllCards") then
                            local cards = rawget(v, "AllCards")
                            if type(cards) == "table" and #cards > 0 then
                                allCards = cards
                                gradeModuleData = v
                                return
                            end
                        end
                    end
                end
            end
        end
    end)
    if allCards then return allCards end

    -- Method 2: getgc
    pcall(function()
        if type(getgc) ~= "function" then return end
        for _, obj in ipairs(getgc(true)) do
            if type(obj) == "table" and rawget(obj, "AllCards") and rawget(obj, "SelectedCards") then
                local cards = rawget(obj, "AllCards")
                if type(cards) == "table" and #cards > 0 then
                    allCards = cards
                    gradeModuleData = obj
                    return
                end
            end
        end
    end)
    if allCards then return allCards end

    -- Method 3: getconnections + getupvalue
    pcall(function()
        if type(getconnections) ~= "function" then return end
        if type(getupvalue) ~= "function" then return end
        local gradeGui = playerGui:FindFirstChild("GradeGui")
        if not gradeGui then return end
        for _, desc in ipairs(gradeGui:GetDescendants()) do
            if desc:IsA("ImageButton") or desc:IsA("TextButton") then
                local ok2, conns = pcall(getconnections, desc.MouseButton1Click)
                if ok2 and conns then
                    for _, conn in ipairs(conns) do
                        if conn.Function then
                            for i = 1, 25 do
                                local ok3, val = pcall(getupvalue, conn.Function, i)
                                if ok3 and type(val) == "table" then
                                    if rawget(val, "AllCards") then
                                        local cards = rawget(val, "AllCards")
                                        if type(cards) == "table" and #cards > 0 then
                                            allCards = cards
                                            gradeModuleData = val
                                            return
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
            if allCards then return end
        end
    end)
    if allCards then return allCards end

    -- Method 4: require GradePlayer ModuleScript
    pcall(function()
        local gradeGui = playerGui:FindFirstChild("GradeGui")
        if not gradeGui then return end
        local gp = gradeGui:FindFirstChild("GradePlayer")
        if not gp then return end
        if gp:IsA("ModuleScript") then
            local ok, mod = pcall(require, gp)
            if ok and type(mod) == "table" then
                if mod.AllCards and #mod.AllCards > 0 then
                    allCards = mod.AllCards
                    gradeModuleData = mod
                    return
                end
            end
        end
        for _, desc in ipairs(gp:GetDescendants()) do
            if desc:IsA("ModuleScript") then
                local ok, mod = pcall(require, desc)
                if ok and type(mod) == "table" then
                    if mod.AllCards and type(mod.AllCards) == "table" and #mod.AllCards > 0 then
                        allCards = mod.AllCards
                        gradeModuleData = mod
                        return
                    end
                end
            end
        end
    end)

    return allCards
end

----------------------------------------------------------------------
-- Apply ESP + install click guard per card entry
----------------------------------------------------------------------
local function espFromAllCardsEntry(info)
    if type(info) ~= "table" then return nil end
    local isReal = info.IsReal
    local part = info.CardPart
    local tagged = false

    local swapped = false
    if part and typeof(part) == "Instance" then
        local prevState = cardStates[part]
        if prevState ~= nil and prevState ~= isReal then
            swapped = true
            swapCount = swapCount + 1
            print(("[GradeHelper] SWAP DETECTED! Was %s, now %s"):format(
                prevState and "sword" or "clown", isReal and "sword" or "clown"))
        end
        cardStates[part] = isReal
    end

    if part and typeof(part) == "Instance" and part:IsA("BasePart") and part.Parent then
        if isReal then
            espCard3D(part, SWORD_COLOR, "\xE2\x9A\x94 BURN", swapped)
        else
            espCard3D(part, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP", swapped)
        end
        tagged = true
    end

    local btnClass = info.ButtonClass
    if btnClass and type(btnClass) == "table" then
        local guiBtn = btnClass.Object or btnClass.Button or btnClass.Frame
        if guiBtn and typeof(guiBtn) == "Instance" and guiBtn:IsA("GuiObject") and guiBtn.Parent then
            if isReal then
                espCardGui(guiBtn, SWORD_COLOR, "\xE2\x9A\x94 BURN", swapped)
            else
                espCardGui(guiBtn, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP", swapped)
            end
            tagged = true

            -- Install click guard on this button
            installClickGuard(guiBtn, info)
        end
    end

    if tagged then return isReal end
    return nil
end

----------------------------------------------------------------------
-- Main scan (forward declaration for click guard reference)
----------------------------------------------------------------------
local scanAndHighlight

scanAndHighlight = function()
    local now = os.clock()
    if now - lastScanTime < DEBOUNCE_TIME then return lastCardCount end
    lastScanTime = now
    clearHighlights()

    local gradeGui = playerGui:FindFirstChild("GradeGui")
    if not gradeGui then
        updatePanel(0, 0, 0, "Waiting...")
        lastCardCount = 0
        return 0
    end
    if gradeGui:IsA("ScreenGui") and not gradeGui.Enabled then
        updatePanel(0, 0, 0, "Waiting...")
        lastCardCount = 0
        return 0
    end

    updatePanel(0, 0, 0, "Scanning...")

    local cardCount, realCount, jokerCount, unknownCount = 0, 0, 0, 0
    local guiFolder = findGUIFolder()
    local taggedParts = {}

    -- ===== Method 1: Executor APIs (most reliable) =====
    local allCards = tryGetModuleCards()
    if allCards and #allCards > 0 then
        for _, info in ipairs(allCards) do
            local result = espFromAllCardsEntry(info)
            if result ~= nil then
                cardCount = cardCount + 1
                if result then
                    realCount = realCount + 1
                else
                    jokerCount = jokerCount + 1
                end
                if info.CardPart and typeof(info.CardPart) == "Instance" then
                    taggedParts[info.CardPart] = true
                end
            end
        end
    end

    -- ===== Method 2: Camera 3D CardParts =====
    if cardCount == 0 then
        local cameraParts = findCardPartsFromCamera()
        for _, part in ipairs(cameraParts) do
            if not taggedParts[part] then
                local isSword = classifyCardPart(part, guiFolder)
                if isSword == true then
                    espCard3D(part, SWORD_COLOR, "\xE2\x9A\x94 BURN")
                    realCount = realCount + 1
                    cardCount = cardCount + 1
                elseif isSword == false then
                    espCard3D(part, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP")
                    jokerCount = jokerCount + 1
                    cardCount = cardCount + 1
                else
                    espCard3D(part, UNKNOWN_COLOR, "\xE2\x9D\x93")
                    unknownCount = unknownCount + 1
                    cardCount = cardCount + 1
                end
                taggedParts[part] = true
            end
        end
    end

    -- ===== Method 3: Workspace root =====
    if cardCount == 0 then
        for _, obj in ipairs(workspace:GetDescendants()) do
            if obj:IsA("BasePart") and not taggedParts[obj] then
                local hasBack = obj:FindFirstChild("BackGui")
                local hasFront = obj:FindFirstChild("FrontGui")
                if hasBack or hasFront then
                    local isSword = classifyCardPart(obj, guiFolder)
                    if isSword == true then
                        espCard3D(obj, SWORD_COLOR, "\xE2\x9A\x94 BURN")
                        realCount = realCount + 1
                    elseif isSword == false then
                        espCard3D(obj, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP")
                        jokerCount = jokerCount + 1
                    else
                        espCard3D(obj, UNKNOWN_COLOR, "\xE2\x9D\x93")
                        unknownCount = unknownCount + 1
                    end
                    cardCount = cardCount + 1
                    taggedParts[obj] = true
                end
            end
        end
    end

    -- ===== Method 4: GUIFolder SurfaceGuis =====
    if cardCount == 0 and guiFolder then
        local adornees = {}
        for _, gui in ipairs(guiFolder:GetDescendants()) do
            if gui:IsA("SurfaceGui") and gui.Adornee and gui.Adornee:IsA("BasePart") then
                local part = gui.Adornee
                if not taggedParts[part] then
                    if not adornees[part] then adornees[part] = {} end
                    table.insert(adornees[part], gui)
                end
            end
        end
        for part, guis in pairs(adornees) do
            if not part.Parent then continue end
            local isSword = false
            local isJoker = false
            for _, gui in ipairs(guis) do
                if gui.Name == "FrontGui" then
                    for _, desc in ipairs(gui:GetDescendants()) do
                        if isJokerName(desc.Name) or desc.Name == "JokerCardFrame" then
                            isJoker = true; break
                        end
                    end
                    if not isJoker and surfaceGuiHasSwordContent(gui) then isSword = true end
                end
            end
            if isJoker then
                espCard3D(part, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP")
                jokerCount = jokerCount + 1
            elseif isSword then
                espCard3D(part, SWORD_COLOR, "\xE2\x9A\x94 BURN")
                realCount = realCount + 1
            else
                espCard3D(part, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP")
                jokerCount = jokerCount + 1
            end
            cardCount = cardCount + 1
            taggedParts[part] = true
        end
    end

    -- ===== Method 5: GradeGui Holder 2D buttons =====
    if cardCount == 0 then
        local gp = gradeGui:FindFirstChild("GradePlayer")
        local root = gp or gradeGui
        for _, desc in ipairs(root:GetDescendants()) do
            if desc.Name == "Holder" and desc:IsA("GuiObject") then
                local childCount = 0
                for _, ch in ipairs(desc:GetChildren()) do
                    if ch:IsA("GuiObject") and not ch:IsA("UIListLayout")
                        and not ch:IsA("UIGridLayout") and not ch:IsA("UIPadding") then
                        childCount = childCount + 1
                    end
                end
                if childCount >= 2 then
                    for _, card in ipairs(desc:GetChildren()) do
                        if card:IsA("GuiObject") and not card:IsA("UIListLayout")
                            and not card:IsA("UIGridLayout") and not card:IsA("UIPadding") then
                            local hasModel = false
                            local foundJoker = false
                            for _, d in ipairs(card:GetDescendants()) do
                                if isJokerName(d.Name) or d.Name == "JokerCardFrame" then
                                    foundJoker = true; break
                                end
                                if d:IsA("ViewportFrame") then
                                    for _, c in ipairs(d:GetDescendants()) do
                                        if c:IsA("MeshPart") or c:IsA("Model")
                                            or c:IsA("UnionOperation") or c:IsA("SpecialMesh") then
                                            hasModel = true; break
                                        end
                                    end
                                end
                                if d.Name == "SwordGridButton" or d.Name == "FrontDisplayClass" then
                                    hasModel = true; break
                                end
                                if hasModel then break end
                            end
                            local target = card:FindFirstChildWhichIsA("ImageButton", true)
                                or card:FindFirstChildWhichIsA("TextButton", true) or card
                            if foundJoker then
                                espCardGui(target, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP")
                                jokerCount = jokerCount + 1
                            elseif hasModel then
                                espCardGui(target, SWORD_COLOR, "\xE2\x9A\x94 BURN")
                                realCount = realCount + 1
                            else
                                espCardGui(target, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP")
                                jokerCount = jokerCount + 1
                            end
                            cardCount = cardCount + 1
                        end
                    end
                    break
                end
            end
        end
    end

    -- ===== Method 6: Brute force card back asset =====
    if cardCount == 0 then
        local gp = gradeGui:FindFirstChild("GradePlayer")
        local root = gp or gradeGui
        for _, desc in ipairs(root:GetDescendants()) do
            if (desc:IsA("ImageButton") or desc:IsA("ImageLabel")) and desc.Image == CARD_BACK_ASSET then
                local card = desc.Parent
                if card and card:IsA("GuiObject") then
                    local hasModel = false
                    local foundJoker = false
                    for _, d in ipairs(card:GetDescendants()) do
                        if isJokerName(d.Name) or d.Name == "JokerCardFrame" then
                            foundJoker = true; break
                        end
                        if d:IsA("ViewportFrame") then
                            for _, c in ipairs(d:GetChildren()) do
                                if c:IsA("MeshPart") or c:IsA("Model") or c:IsA("Camera") then
                                    hasModel = true; break
                                end
                            end
                        end
                        if d.Name == "SwordGridButton" or d.Name == "FrontDisplayClass" then
                            hasModel = true; break
                        end
                        if hasModel then break end
                    end
                    if foundJoker then
                        espCardGui(card, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP")
                        jokerCount = jokerCount + 1
                    elseif hasModel then
                        espCardGui(card, SWORD_COLOR, "\xE2\x9A\x94 BURN")
                        realCount = realCount + 1
                    else
                        espCardGui(card, JOKER_COLOR, "\xF0\x9F\xA4\xA1 KEEP")
                        jokerCount = jokerCount + 1
                    end
                    cardCount = cardCount + 1
                end
            end
        end
    end

    if cardCount > 0 then
        local parts = {}
        if swapCount > 0 then
            table.insert(parts, "swaps:" .. swapCount)
        end
        if guardBlockCount > 0 then
            table.insert(parts, "blocked:" .. guardBlockCount)
        end
        local statusText = "Active"
        if #parts > 0 then
            statusText = "Active (" .. table.concat(parts, " ") .. ")"
        end
        updatePanel(realCount, jokerCount, unknownCount, statusText)
    else
        updatePanel(0, 0, 0, "No cards yet")
    end
    lastCardCount = cardCount
    return cardCount
end

local function scanWithRetry()
    for attempt = 1, SCAN_RETRIES do
        local c = scanAndHighlight()
        if c > 0 then
            for _ = 1, 5 do
                task.wait(0.8)
                local newC = scanAndHighlight()
                if newC > c then c = newC end
            end
            return c
        end
        task.wait(SCAN_RETRY_DELAY)
    end
    return 0
end

----------------------------------------------------------------------
-- RenderStepped fast polling (every frame) for anti-rig
----------------------------------------------------------------------
local frameCounter = 0
local FRAMES_PER_CHECK = 3 -- check every 3 frames (~20Hz at 60fps)

local function startRenderPolling()
    if renderConn then return end
    renderConn = RunService.RenderStepped:Connect(function()
        if not isGradingActive then return end
        frameCounter = frameCounter + 1
        if frameCounter < FRAMES_PER_CHECK then return end
        frameCounter = 0

        -- Quick re-read of AllCards.IsReal without full rescan
        if not gradeModuleData or not gradeModuleData.AllCards then return end
        local allCards = gradeModuleData.AllCards
        if type(allCards) ~= "table" or #allCards == 0 then return end

        local anySwap = false
        for _, info in ipairs(allCards) do
            if type(info) ~= "table" then continue end
            local isReal = info.IsReal
            local part = info.CardPart
            if part and typeof(part) == "Instance" then
                local prevState = cardStates[part]
                if prevState ~= nil and prevState ~= isReal then
                    anySwap = true
                    swapCount = swapCount + 1
                    cardStates[part] = isReal
                    print(("[GradeHelper] FRAME SWAP! Was %s, now %s"):format(
                        prevState and "sword" or "clown", isReal and "sword" or "clown"))
                end
            end
        end

        if anySwap then
            -- Full rescan to update all highlights immediately
            lastScanTime = 0 -- reset debounce
            scanAndHighlight()
        end
    end)
    track(renderConn)
end

local function stopRenderPolling()
    if renderConn then
        pcall(function() renderConn:Disconnect() end)
        renderConn = nil
    end
end

----------------------------------------------------------------------
-- Hooks
----------------------------------------------------------------------
local function hookGradeGui()
    disconnectAll()
    clearGuards()
    renderConn = nil

    local gradeGui = playerGui:FindFirstChild("GradeGui")
    if not gradeGui then return end
    local gp = gradeGui:FindFirstChild("GradePlayer")

    if gradeGui:IsA("ScreenGui") then
        track(gradeGui:GetPropertyChangedSignal("Enabled"):Connect(function()
            if gradeGui.Enabled then
                isGradingActive = true
                startRenderPolling()
                task.spawn(scanWithRetry)
            else
                isGradingActive = false
                clearHighlights()
                clearGuards()
                gradeModuleData = nil
                lastCardCount = 0
                cardStates = {}
                swapCount = 0
                guardBlockCount = 0
                updatePanel(0, 0, 0, "Waiting...")
            end
        end))
    end

    if gp and gp:IsA("GuiObject") then
        track(gp:GetPropertyChangedSignal("Visible"):Connect(function()
            if gp.Visible then
                isGradingActive = true
                startRenderPolling()
                task.spawn(scanWithRetry)
            else
                isGradingActive = false
                clearHighlights()
                clearGuards()
                gradeModuleData = nil
                lastCardCount = 0
                cardStates = {}
                swapCount = 0
                guardBlockCount = 0
                updatePanel(0, 0, 0, "Waiting...")
            end
        end))
    end

    local cam = workspace.CurrentCamera
    if cam then
        track(cam.DescendantAdded:Connect(function(desc)
            if desc:IsA("BasePart") then task.delay(0.3, scanAndHighlight) end
        end))
        track(cam.ChildAdded:Connect(function(child)
            if child:IsA("Model") then
                task.delay(0.3, scanAndHighlight)
                track(child.DescendantAdded:Connect(function(desc)
                    if desc:IsA("BasePart") then task.delay(0.2, scanAndHighlight) end
                end))
            end
        end))
    end

    track(workspace.DescendantAdded:Connect(function(desc)
        if desc:IsA("BasePart") then
            task.delay(0.4, function()
                if desc:FindFirstChild("BackGui") or desc:FindFirstChild("FrontGui") then
                    scanAndHighlight()
                end
            end)
        end
    end))

    local guiFolder = findGUIFolder()
    if guiFolder then
        track(guiFolder.ChildAdded:Connect(function(child)
            if child:IsA("SurfaceGui") then task.delay(0.3, scanAndHighlight) end
        end))
    end

    local searchRoot = gp or gradeGui
    track(searchRoot.DescendantAdded:Connect(function(desc)
        if desc:IsA("GuiObject") then task.delay(0.4, scanAndHighlight) end
    end))

    local visible = true
    if gradeGui:IsA("ScreenGui") then visible = gradeGui.Enabled end
    if gp and gp:IsA("GuiObject") then visible = visible and gp.Visible end
    if visible then
        isGradingActive = true
        startRenderPolling()
        task.spawn(scanWithRetry)
    end
end

local function startMonitoring()
    createPanel()
    hookGradeGui()
    startRenderPolling()

    track(playerGui.ChildAdded:Connect(function(child)
        if child.Name == "GradeGui" then task.delay(0.3, hookGradeGui) end
        if child.Name == "GUIFolder" then task.delay(0.3, hookGradeGui) end
    end))
    track(playerGui.ChildRemoved:Connect(function(child)
        if child.Name == "GradeGui" then
            isGradingActive = false
            clearHighlights()
            clearGuards()
            gradeModuleData = nil
            lastCardCount = 0
            cardStates = {}
            swapCount = 0
            guardBlockCount = 0
            updatePanel(0, 0, 0, "Waiting...")
        end
    end))

    -- Backup slow heartbeat (1.5s) for executors without RenderStepped access
    task.spawn(function()
        while task.wait(1.5) do
            local gradeGui = playerGui:FindFirstChild("GradeGui")
            if gradeGui then
                local enabled = not gradeGui:IsA("ScreenGui") or gradeGui.Enabled
                if enabled then
                    scanAndHighlight()
                end
            end
        end
    end)
end

----------------------------------------------------------------------
-- Init
----------------------------------------------------------------------
startMonitoring()

_G.GradeRescan = function()
    clearHighlights()
    clearGuards()
    gradeModuleData = nil
    lastCardCount = 0
    cardStates = {}
    swapCount = 0
    guardBlockCount = 0
    return scanWithRetry()
end

print("[GradeHelper v8] Loaded! (pre-click guard)")
print("  GREEN = Your sword (pick these to grade!)")
print("  RED   = Clown (leave alone!)")
print("  Anti-rig v2: RenderStepped frame polling + click guard")
print("  Click guard BLOCKS clicks on sword cards at click time")
print("  _G.GradeGuard = true/false to toggle guard")
print("  _G.GradeRescan() to force rescan")
