--[[
    Grading Card Highlighter v5

    RED    = Joker card  (BURN these - pick red!)
    GREEN  = Your sword  (KEEP safe - don't touch!)
    YELLOW = Unknown     (be careful)

    How the game's card system works (from bytecode analysis):
    - AnimationPlayer.GetCameraModel() returns a Model under workspace.CurrentCamera
    - SetupCards creates CardPart (BasePart) inside the CameraModel
    - BackGui/FrontGui are SurfaceGuis parented to a "GUIFolder" Folder
      (created by ReplicatedFirst.ui), NOT to the CardPart directly
    - SurfaceGuis have .Adornee = CardPart to render on the 3D part
    - Real swords get CreateFrontDisplayClass (ViewportFrame with sword model)
    - Jokers use JokerCardFrame prefab (no ViewportFrame)
    - AllCards table has {IsReal, CardPart, ButtonClass, FrontDisplayClass, ...}

    _G.GradeRescan()   force rescan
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
local PANEL_BG = Color3.fromRGB(18, 18, 24)
local PANEL_ACCENT = Color3.fromRGB(30, 30, 42)
local CARD_BACK_ASSET = "rbxassetid://15282838809"
local SCAN_RETRIES = 15
local SCAN_RETRY_DELAY = 0.5
local DEBOUNCE_TIME = 0.3

local activeHighlights = {}
local activeConnections = {}
local lastScanTime = 0
local gradeModuleData = nil
local panelGui = nil
local swordCountLabel, jokerCountLabel, unknownCountLabel, statusLabel, statusDot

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
    frame.Size = UDim2.new(0, 155, 0, 195)
    frame.Position = UDim2.new(1, 20, 0.5, -98)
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
    jokerCountLabel = row(frame, 96, JOKER_COLOR, "\xF0\x9F\x83\x8F", "Jokers")
    unknownCountLabel = row(frame, 124, UNKNOWN_COLOR, "\xE2\x9D\x93", "Unknown")

    local tip = Instance.new("TextLabel", frame)
    tip.Size = UDim2.new(1, -16, 0, 22)
    tip.Position = UDim2.new(0, 8, 1, -26)
    tip.BackgroundTransparency = 1
    tip.Text = "Pick RED cards only!"
    tip.TextColor3 = JOKER_COLOR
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
        Position = UDim2.new(1, -165, 0.5, -98)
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
-- ESP on 3D card parts
----------------------------------------------------------------------
local function espCard3D(part, color, label)
    if not part or not part:IsA("BasePart") then return end
    if part:FindFirstChild("_GHL3D") then return end

    local hl = Instance.new("Highlight")
    hl.Name = "_GHL3D"
    hl.FillColor = color
    hl.FillTransparency = 0.55
    hl.OutlineColor = color
    hl.OutlineTransparency = 0
    hl.Adornee = part
    hl.Parent = part
    table.insert(activeHighlights, hl)

    local bb = Instance.new("BillboardGui")
    bb.Name = "_GHBB"
    bb.Size = UDim2.new(0, 80, 0, 26)
    bb.StudsOffset = Vector3.new(0, 2.5, 0)
    bb.AlwaysOnTop = true
    bb.Adornee = part
    bb.Parent = part
    table.insert(activeHighlights, bb)

    local lbl = Instance.new("TextLabel", bb)
    lbl.Size = UDim2.new(1, 0, 1, 0)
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
end

local function espCardGui(guiObject, color, label)
    if not guiObject or not guiObject:IsA("GuiObject") then return end
    if guiObject:FindFirstChild("_GHL") then return end

    local stroke = Instance.new("UIStroke")
    stroke.Name = "_GHL"
    stroke.Color = color
    stroke.Thickness = 4
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = guiObject
    table.insert(activeHighlights, stroke)

    TweenService:Create(stroke,
        TweenInfo.new(0.6, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
        {Thickness = 2, Transparency = 0.3}):Play()

    local tag = Instance.new("TextLabel")
    tag.Name = "_GHTag"
    tag.Size = UDim2.new(0.9, 0, 0, 20)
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
end

----------------------------------------------------------------------
-- Card detection: check if a SurfaceGui's content indicates sword
----------------------------------------------------------------------
local function surfaceGuiHasSwordContent(gui)
    for _, desc in ipairs(gui:GetDescendants()) do
        if desc:IsA("ViewportFrame") then
            for _, child in ipairs(desc:GetDescendants()) do
                if child:IsA("MeshPart") or child:IsA("UnionOperation")
                    or child:IsA("Model") or child:IsA("SpecialMesh") then
                    return true
                end
            end
        end
        if desc.Name == "SwordGridButton" or desc.Name == "FrontDisplayClass" then
            return true
        end
    end
    return false
end

----------------------------------------------------------------------
-- Find card parts: scan Camera, workspace, GUIFolder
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
    -- GUIFolder is a Folder created by ReplicatedFirst.ui, parented to PlayerGui
    local folder = playerGui:FindFirstChild("GUIFolder")
    if folder then return folder end

    -- Also check workspace and Camera
    folder = workspace:FindFirstChild("GUIFolder")
    if folder then return folder end

    local cam = workspace.CurrentCamera
    if cam then
        folder = cam:FindFirstChild("GUIFolder")
        if folder then return folder end
    end

    -- Search PlayerGui descendants
    for _, child in ipairs(playerGui:GetChildren()) do
        if child:IsA("Folder") and child.Name == "GUIFolder" then
            return child
        end
    end

    return nil
end

local function classifyCardPart(part, guiFolder)
    -- Check if any SurfaceGui in GUIFolder has Adornee == this part
    if guiFolder then
        for _, gui in ipairs(guiFolder:GetChildren()) do
            if gui:IsA("SurfaceGui") and gui.Adornee == part then
                if gui.Name == "FrontGui" then
                    if surfaceGuiHasSwordContent(gui) then
                        return true -- sword
                    end
                end
                if gui.Name == "BackGui" then
                    -- Found BackGui but keep checking for FrontGui
                end
            end
        end

        -- Check if this part has ANY FrontGui with sword content adorned to it
        local hasFront = false
        local hasSwordContent = false
        for _, gui in ipairs(guiFolder:GetDescendants()) do
            if gui:IsA("SurfaceGui") and gui.Adornee == part then
                if gui.Name == "FrontGui" then
                    hasFront = true
                    if surfaceGuiHasSwordContent(gui) then
                        hasSwordContent = true
                    end
                end
            end
        end
        if hasFront then return hasSwordContent end
    end

    -- Fallback: check direct children of the part
    local frontGui = part:FindFirstChild("FrontGui")
    if frontGui then
        if surfaceGuiHasSwordContent(frontGui) then return true end
        return false
    end

    local backGui = part:FindFirstChild("BackGui")
    if backGui and not frontGui then return false end

    return nil -- unknown
end

----------------------------------------------------------------------
-- Executor: get AllCards from module internals
----------------------------------------------------------------------
local function tryGetModuleCards()
    local allCards = nil

    -- Method 1: getsenv on scripts inside GradePlayer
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

    -- Method 2: getgc scan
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

    -- Method 3: getconnections + getupvalue on buttons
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
-- Main scan
----------------------------------------------------------------------
local function scanAndHighlight()
    local now = os.clock()
    if now - lastScanTime < DEBOUNCE_TIME then return 0 end
    lastScanTime = now
    clearHighlights()

    local gradeGui = playerGui:FindFirstChild("GradeGui")
    if not gradeGui then
        updatePanel(0, 0, 0, "Waiting...")
        return 0
    end
    if gradeGui:IsA("ScreenGui") and not gradeGui.Enabled then
        updatePanel(0, 0, 0, "Waiting...")
        return 0
    end

    updatePanel(0, 0, 0, "Scanning...")

    local cardCount, realCount, jokerCount, unknownCount = 0, 0, 0, 0
    local guiFolder = findGUIFolder()

    -- ===== Method 1: Executor APIs (most reliable) =====
    local allCards = tryGetModuleCards()
    if allCards and #allCards > 0 then
        for _, info in ipairs(allCards) do
            if type(info) ~= "table" then continue end
            local isReal = info.IsReal
            local part = info.CardPart

            -- ESP on the 3D CardPart
            if part and typeof(part) == "Instance" and part:IsA("BasePart") and part.Parent then
                if isReal then
                    espCard3D(part, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                    realCount = realCount + 1
                else
                    espCard3D(part, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                    jokerCount = jokerCount + 1
                end
                cardCount = cardCount + 1
            end

            -- Also ESP on the GUI button (ButtonClass.Object is the ImageButton)
            local btnClass = info.ButtonClass
            if btnClass and type(btnClass) == "table" then
                local guiBtn = btnClass.Object or btnClass.Button or btnClass.Frame
                if guiBtn and typeof(guiBtn) == "Instance" and guiBtn:IsA("GuiObject") and guiBtn.Parent then
                    if isReal then
                        espCardGui(guiBtn, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                    else
                        espCardGui(guiBtn, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                    end
                end
            end
        end
    end

    -- ===== Method 2: Scan Camera for 3D CardParts =====
    if cardCount == 0 then
        local cameraParts = findCardPartsFromCamera()
        for _, part in ipairs(cameraParts) do
            local isSword = classifyCardPart(part, guiFolder)
            if isSword == true then
                espCard3D(part, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                realCount = realCount + 1
            elseif isSword == false then
                espCard3D(part, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                jokerCount = jokerCount + 1
            else
                espCard3D(part, UNKNOWN_COLOR, "\xE2\x9D\x93")
                unknownCount = unknownCount + 1
            end
            cardCount = cardCount + 1
        end
    end

    -- ===== Method 3: Scan workspace root for CardParts =====
    if cardCount == 0 then
        for _, obj in ipairs(workspace:GetDescendants()) do
            if obj:IsA("BasePart") then
                local hasBack = obj:FindFirstChild("BackGui")
                local hasFront = obj:FindFirstChild("FrontGui")
                if hasBack or hasFront then
                    local isSword = classifyCardPart(obj, guiFolder)
                    if isSword == true then
                        espCard3D(obj, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                        realCount = realCount + 1
                    elseif isSword == false then
                        espCard3D(obj, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                        jokerCount = jokerCount + 1
                    else
                        espCard3D(obj, UNKNOWN_COLOR, "\xE2\x9D\x93")
                        unknownCount = unknownCount + 1
                    end
                    cardCount = cardCount + 1
                end
            end
        end
    end

    -- ===== Method 4: Use GUIFolder SurfaceGuis to find cards =====
    if cardCount == 0 and guiFolder then
        local adornees = {}
        for _, gui in ipairs(guiFolder:GetDescendants()) do
            if gui:IsA("SurfaceGui") and gui.Adornee and gui.Adornee:IsA("BasePart") then
                local part = gui.Adornee
                if not adornees[part] then
                    adornees[part] = {}
                end
                table.insert(adornees[part], gui)
            end
        end

        for part, guis in pairs(adornees) do
            if not part.Parent then continue end
            local isSword = false
            for _, gui in ipairs(guis) do
                if gui.Name == "FrontGui" and surfaceGuiHasSwordContent(gui) then
                    isSword = true
                    break
                end
            end
            espCard3D(part, isSword and SWORD_COLOR or JOKER_COLOR,
                isSword and "\xE2\x9A\x94 KEEP" or "\xF0\x9F\x83\x8F BURN")
            if isSword then realCount = realCount + 1 else jokerCount = jokerCount + 1 end
            cardCount = cardCount + 1
        end
    end

    -- ===== Method 5: Scan GradeGui Holder for 2D card buttons =====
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
                            for _, d in ipairs(card:GetDescendants()) do
                                if d:IsA("ViewportFrame") then
                                    for _, c in ipairs(d:GetDescendants()) do
                                        if c:IsA("MeshPart") or c:IsA("Model")
                                            or c:IsA("UnionOperation") or c:IsA("SpecialMesh") then
                                            hasModel = true
                                            break
                                        end
                                    end
                                end
                                if d.Name == "SwordGridButton" or d.Name == "FrontDisplayClass" then
                                    hasModel = true; break
                                end
                                if d.Name:lower():find("joker") then hasModel = false; break end
                                if hasModel then break end
                            end

                            local target = card:FindFirstChildWhichIsA("ImageButton", true)
                                or card:FindFirstChildWhichIsA("TextButton", true) or card
                            if hasModel then
                                espCardGui(target, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                                realCount = realCount + 1
                            else
                                espCardGui(target, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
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

    -- ===== Method 6: Brute force - find card back asset anywhere in GradeGui =====
    if cardCount == 0 then
        local gp = gradeGui:FindFirstChild("GradePlayer")
        local root = gp or gradeGui
        for _, desc in ipairs(root:GetDescendants()) do
            if (desc:IsA("ImageButton") or desc:IsA("ImageLabel")) and desc.Image == CARD_BACK_ASSET then
                local card = desc.Parent
                if card and card:IsA("GuiObject") then
                    local hasModel = false
                    for _, d in ipairs(card:GetDescendants()) do
                        if d:IsA("ViewportFrame") then
                            for _, c in ipairs(d:GetChildren()) do
                                if c:IsA("MeshPart") or c:IsA("Model") or c:IsA("Camera") then
                                    hasModel = true
                                    break
                                end
                            end
                        end
                        if d.Name == "SwordGridButton" or d.Name == "FrontDisplayClass" then
                            hasModel = true; break
                        end
                        if d.Name:lower():find("joker") then hasModel = false; break end
                        if hasModel then break end
                    end

                    if hasModel then
                        espCardGui(card, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                        realCount = realCount + 1
                    else
                        espCardGui(card, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                        jokerCount = jokerCount + 1
                    end
                    cardCount = cardCount + 1
                end
            end
        end
    end

    if cardCount > 0 then
        updatePanel(realCount, jokerCount, unknownCount, "Active")
        print(("[GradeHelper] Found %d cards: %d swords, %d jokers, %d unknown"):format(
            cardCount, realCount, jokerCount, unknownCount))
    else
        updatePanel(0, 0, 0, "No cards yet")
    end
    return cardCount
end

local function scanWithRetry()
    for _ = 1, SCAN_RETRIES do
        local c = scanAndHighlight()
        if c > 0 then return c end
        task.wait(SCAN_RETRY_DELAY)
    end
    return 0
end

----------------------------------------------------------------------
-- Hooks
----------------------------------------------------------------------
local function hookGradeGui()
    disconnectAll()
    local gradeGui = playerGui:FindFirstChild("GradeGui")
    if not gradeGui then return end
    local gp = gradeGui:FindFirstChild("GradePlayer")

    if gradeGui:IsA("ScreenGui") then
        track(gradeGui:GetPropertyChangedSignal("Enabled"):Connect(function()
            if gradeGui.Enabled then
                task.spawn(scanWithRetry)
            else
                clearHighlights()
                gradeModuleData = nil
                updatePanel(0, 0, 0, "Waiting...")
            end
        end))
    end

    if gp and gp:IsA("GuiObject") then
        track(gp:GetPropertyChangedSignal("Visible"):Connect(function()
            if gp.Visible then
                task.spawn(scanWithRetry)
            else
                clearHighlights()
                gradeModuleData = nil
                updatePanel(0, 0, 0, "Waiting...")
            end
        end))
    end

    -- Cards live under CameraModel in workspace.CurrentCamera
    local cam = workspace.CurrentCamera
    if cam then
        track(cam.DescendantAdded:Connect(function(desc)
            if desc:IsA("BasePart") then
                task.delay(0.5, scanAndHighlight)
            end
        end))
        track(cam.ChildAdded:Connect(function(child)
            if child:IsA("Model") then
                task.delay(0.5, scanAndHighlight)
                track(child.DescendantAdded:Connect(function(desc)
                    if desc:IsA("BasePart") then
                        task.delay(0.3, scanAndHighlight)
                    end
                end))
            end
        end))
    end

    -- Also watch workspace for any BaseParts with GUI children
    track(workspace.DescendantAdded:Connect(function(desc)
        if desc:IsA("BasePart") then
            task.delay(0.5, function()
                if desc:FindFirstChild("BackGui") or desc:FindFirstChild("FrontGui") then
                    scanAndHighlight()
                end
            end)
        end
    end))

    -- Watch GUIFolder for new SurfaceGuis being added
    local guiFolder = findGUIFolder()
    if guiFolder then
        track(guiFolder.ChildAdded:Connect(function(child)
            if child:IsA("SurfaceGui") then
                task.delay(0.5, scanAndHighlight)
            end
        end))
    end

    -- Watch GradeGui for new children
    local searchRoot = gp or gradeGui
    track(searchRoot.DescendantAdded:Connect(function(desc)
        if desc:IsA("GuiObject") then
            task.delay(0.6, scanAndHighlight)
        end
    end))

    local visible = true
    if gradeGui:IsA("ScreenGui") then visible = gradeGui.Enabled end
    if gp and gp:IsA("GuiObject") then visible = visible and gp.Visible end
    if visible then task.spawn(scanWithRetry) end
end

local function startMonitoring()
    createPanel()
    hookGradeGui()

    track(playerGui.ChildAdded:Connect(function(child)
        if child.Name == "GradeGui" then task.delay(0.3, hookGradeGui) end
        if child.Name == "GUIFolder" then task.delay(0.3, hookGradeGui) end
    end))
    track(playerGui.ChildRemoved:Connect(function(child)
        if child.Name == "GradeGui" then
            clearHighlights()
            gradeModuleData = nil
            updatePanel(0, 0, 0, "Waiting...")
        end
    end))

    -- Heartbeat: re-scan when grading is active but no highlights found
    task.spawn(function()
        while task.wait(2) do
            local gradeGui = playerGui:FindFirstChild("GradeGui")
            if gradeGui then
                local enabled = not gradeGui:IsA("ScreenGui") or gradeGui.Enabled
                if enabled and #activeHighlights == 0 then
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
    gradeModuleData = nil
    return scanWithRetry()
end

print("[GradeHelper v5] Loaded! (full bytecode analysis)")
print("  RED  = Joker (burn these!)")
print("  GREEN = Your sword (keep safe!)")
print("  Scans: Camera > Workspace > GUIFolder > GradeGui > Brute force")
print("  _G.GradeRescan() to force rescan")
