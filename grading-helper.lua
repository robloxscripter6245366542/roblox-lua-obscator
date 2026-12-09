--[[
    Grading Card Highlighter v3

    RED    = Joker card    (burn these)
    GREEN  = Your sword    (keep safe, don't pick!)
    YELLOW = Unknown card  (be careful)

    Side panel shows live card counts + legend.
    _G.GradeAutoSelect = true  to auto-pick jokers
    _G.GradeRescan()           to force rescan
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local JOKER_COLOR = Color3.fromRGB(220, 40, 40)
local SWORD_COLOR = Color3.fromRGB(30, 220, 80)
local UNKNOWN_COLOR = Color3.fromRGB(255, 200, 0)
local PANEL_BG = Color3.fromRGB(18, 18, 24)
local PANEL_ACCENT = Color3.fromRGB(30, 30, 42)
local SCAN_RETRIES = 8
local SCAN_RETRY_DELAY = 0.4
local DEBOUNCE_TIME = 0.5

local activeHighlights = {}
local activeConnections = {}
local lastScanTime = 0
local gradeModuleData = nil

local panelGui = nil
local swordCountLabel = nil
local jokerCountLabel = nil
local unknownCountLabel = nil
local statusLabel = nil
local statusDot = nil

----------------------------------------------------------------------
-- Side Panel GUI
----------------------------------------------------------------------
local function destroyPanel()
    if panelGui and panelGui.Parent then
        panelGui:Destroy()
    end
    panelGui = nil
end

local function createPanel()
    destroyPanel()

    local gui = Instance.new("ScreenGui")
    gui.Name = "_GradeHelperPanel"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.DisplayOrder = 999
    gui.IgnoreGuiInset = false

    -- Main frame
    local frame = Instance.new("Frame")
    frame.Name = "Panel"
    frame.Size = UDim2.new(0, 160, 0, 200)
    frame.Position = UDim2.new(1, -170, 0.5, -100)
    frame.AnchorPoint = Vector2.new(0, 0)
    frame.BackgroundColor3 = PANEL_BG
    frame.BackgroundTransparency = 0.08
    frame.BorderSizePixel = 0
    frame.Parent = gui

    local frameCorner = Instance.new("UICorner")
    frameCorner.CornerRadius = UDim.new(0, 10)
    frameCorner.Parent = frame

    local frameStroke = Instance.new("UIStroke")
    frameStroke.Color = Color3.fromRGB(60, 60, 80)
    frameStroke.Thickness = 1
    frameStroke.Transparency = 0.3
    frameStroke.Parent = frame

    -- Title bar
    local titleBar = Instance.new("Frame")
    titleBar.Name = "TitleBar"
    titleBar.Size = UDim2.new(1, 0, 0, 32)
    titleBar.BackgroundColor3 = PANEL_ACCENT
    titleBar.BackgroundTransparency = 0.1
    titleBar.BorderSizePixel = 0
    titleBar.Parent = frame

    local titleCorner = Instance.new("UICorner")
    titleCorner.CornerRadius = UDim.new(0, 10)
    titleCorner.Parent = titleBar

    local titleCover = Instance.new("Frame")
    titleCover.Size = UDim2.new(1, 0, 0, 12)
    titleCover.Position = UDim2.new(0, 0, 1, -12)
    titleCover.BackgroundColor3 = PANEL_ACCENT
    titleCover.BackgroundTransparency = 0.1
    titleCover.BorderSizePixel = 0
    titleCover.Parent = titleBar

    local titleText = Instance.new("TextLabel")
    titleText.Size = UDim2.new(1, -10, 1, 0)
    titleText.Position = UDim2.new(0, 10, 0, 0)
    titleText.BackgroundTransparency = 1
    titleText.Text = "Grade Helper"
    titleText.TextColor3 = Color3.new(1, 1, 1)
    titleText.TextSize = 13
    titleText.Font = Enum.Font.GothamBold
    titleText.TextXAlignment = Enum.TextXAlignment.Left
    titleText.Parent = titleBar

    -- Status row
    local statusRow = Instance.new("Frame")
    statusRow.Size = UDim2.new(1, -16, 0, 20)
    statusRow.Position = UDim2.new(0, 8, 0, 38)
    statusRow.BackgroundTransparency = 1
    statusRow.Parent = frame

    statusDot = Instance.new("Frame")
    statusDot.Size = UDim2.new(0, 8, 0, 8)
    statusDot.Position = UDim2.new(0, 0, 0.5, -4)
    statusDot.BackgroundColor3 = Color3.fromRGB(100, 100, 100)
    statusDot.BorderSizePixel = 0
    statusDot.Parent = statusRow

    local dotCorner = Instance.new("UICorner")
    dotCorner.CornerRadius = UDim.new(1, 0)
    dotCorner.Parent = statusDot

    statusLabel = Instance.new("TextLabel")
    statusLabel.Size = UDim2.new(1, -14, 1, 0)
    statusLabel.Position = UDim2.new(0, 14, 0, 0)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = "Waiting..."
    statusLabel.TextColor3 = Color3.fromRGB(160, 160, 170)
    statusLabel.TextSize = 11
    statusLabel.Font = Enum.Font.Gotham
    statusLabel.TextXAlignment = Enum.TextXAlignment.Left
    statusLabel.Parent = statusRow

    -- Divider
    local divider = Instance.new("Frame")
    divider.Size = UDim2.new(1, -20, 0, 1)
    divider.Position = UDim2.new(0, 10, 0, 64)
    divider.BackgroundColor3 = Color3.fromRGB(60, 60, 80)
    divider.BackgroundTransparency = 0.5
    divider.BorderSizePixel = 0
    divider.Parent = frame

    -- Legend + counts
    local function createRow(parent, yPos, dotColor, emoji, labelText)
        local row = Instance.new("Frame")
        row.Size = UDim2.new(1, -16, 0, 28)
        row.Position = UDim2.new(0, 8, 0, yPos)
        row.BackgroundTransparency = 1
        row.Parent = parent

        local dot = Instance.new("Frame")
        dot.Size = UDim2.new(0, 10, 0, 10)
        dot.Position = UDim2.new(0, 0, 0.5, -5)
        dot.BackgroundColor3 = dotColor
        dot.BorderSizePixel = 0
        dot.Parent = row

        local dc = Instance.new("UICorner")
        dc.CornerRadius = UDim.new(0, 3)
        dc.Parent = dot

        local emojiLabel = Instance.new("TextLabel")
        emojiLabel.Size = UDim2.new(0, 20, 1, 0)
        emojiLabel.Position = UDim2.new(0, 16, 0, 0)
        emojiLabel.BackgroundTransparency = 1
        emojiLabel.Text = emoji
        emojiLabel.TextSize = 14
        emojiLabel.Font = Enum.Font.Gotham
        emojiLabel.Parent = row

        local nameLabel = Instance.new("TextLabel")
        nameLabel.Size = UDim2.new(0, 60, 1, 0)
        nameLabel.Position = UDim2.new(0, 38, 0, 0)
        nameLabel.BackgroundTransparency = 1
        nameLabel.Text = labelText
        nameLabel.TextColor3 = Color3.fromRGB(200, 200, 210)
        nameLabel.TextSize = 11
        nameLabel.Font = Enum.Font.Gotham
        nameLabel.TextXAlignment = Enum.TextXAlignment.Left
        nameLabel.Parent = row

        local countLabel = Instance.new("TextLabel")
        countLabel.Size = UDim2.new(0, 30, 0, 22)
        countLabel.AnchorPoint = Vector2.new(1, 0.5)
        countLabel.Position = UDim2.new(1, 0, 0.5, 0)
        countLabel.BackgroundColor3 = dotColor
        countLabel.BackgroundTransparency = 0.8
        countLabel.TextColor3 = Color3.new(1, 1, 1)
        countLabel.TextSize = 12
        countLabel.Font = Enum.Font.GothamBold
        countLabel.Text = "0"
        countLabel.Parent = row

        local cc = Instance.new("UICorner")
        cc.CornerRadius = UDim.new(0, 6)
        cc.Parent = countLabel

        return countLabel
    end

    swordCountLabel = createRow(frame, 72, SWORD_COLOR, "\xE2\x9A\x94", "Swords")
    jokerCountLabel = createRow(frame, 104, JOKER_COLOR, "\xF0\x9F\x83\x8F", "Jokers")
    unknownCountLabel = createRow(frame, 136, UNKNOWN_COLOR, "\xE2\x9D\x93", "Unknown")

    -- Tip at bottom
    local tip = Instance.new("TextLabel")
    tip.Size = UDim2.new(1, -16, 0, 24)
    tip.Position = UDim2.new(0, 8, 1, -28)
    tip.BackgroundTransparency = 1
    tip.Text = "Pick RED cards only!"
    tip.TextColor3 = JOKER_COLOR
    tip.TextSize = 10
    tip.Font = Enum.Font.GothamBold
    tip.TextXAlignment = Enum.TextXAlignment.Center
    tip.Parent = frame

    -- Dragging
    local dragging = false
    local dragStart, startPos

    titleBar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = true
            dragStart = input.Position
            startPos = frame.Position
        end
    end)

    titleBar.InputEnded:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1
            or input.UserInputType == Enum.UserInputType.Touch then
            dragging = false
        end
    end)

    game:GetService("UserInputService").InputChanged:Connect(function(input)
        if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
            or input.UserInputType == Enum.UserInputType.Touch) then
            local delta = input.Position - dragStart
            frame.Position = UDim2.new(
                startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y
            )
        end
    end)

    -- Slide-in animation
    frame.Position = UDim2.new(1, 20, 0.5, -100)
    gui.Parent = playerGui
    panelGui = gui

    TweenService:Create(frame, TweenInfo.new(0.4, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
        Position = UDim2.new(1, -170, 0.5, -100)
    }):Play()

    return gui
end

local function updatePanel(swords, jokers, unknowns, status)
    if not panelGui or not panelGui.Parent then
        createPanel()
    end
    if swordCountLabel then swordCountLabel.Text = tostring(swords) end
    if jokerCountLabel then jokerCountLabel.Text = tostring(jokers) end
    if unknownCountLabel then unknownCountLabel.Text = tostring(unknowns) end
    if statusLabel then
        statusLabel.Text = status
    end
    if statusDot then
        if swords + jokers > 0 then
            statusDot.BackgroundColor3 = SWORD_COLOR
        else
            statusDot.BackgroundColor3 = Color3.fromRGB(100, 100, 100)
        end
    end
end

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------
local function disconnectAll()
    for _, conn in ipairs(activeConnections) do
        pcall(function() conn:Disconnect() end)
    end
    activeConnections = {}
end

local function clearHighlights()
    for _, obj in ipairs(activeHighlights) do
        pcall(function()
            if obj and obj.Parent then obj:Destroy() end
        end)
    end
    activeHighlights = {}
end

local function trackConnection(conn)
    table.insert(activeConnections, conn)
    return conn
end

----------------------------------------------------------------------
-- Card highlighting
----------------------------------------------------------------------
local function addHighlightToGui(guiObject, color, label)
    if not guiObject or not guiObject:IsA("GuiObject") then return end
    if guiObject:FindFirstChild("_GHL") then return end

    local stroke = Instance.new("UIStroke")
    stroke.Name = "_GHL"
    stroke.Color = color
    stroke.Thickness = 4
    stroke.Transparency = 0
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = guiObject
    table.insert(activeHighlights, stroke)

    local pulseInfo = TweenInfo.new(0.6, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true)
    TweenService:Create(stroke, pulseInfo, {Thickness = 2, Transparency = 0.3}):Play()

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

    local tagCorner = Instance.new("UICorner")
    tagCorner.CornerRadius = UDim.new(0, 4)
    tagCorner.Parent = tag

    local tagStroke = Instance.new("UIStroke")
    tagStroke.Color = color
    tagStroke.Thickness = 1
    tagStroke.Parent = tag
end

local function addHighlightTo3D(part, color, label)
    if not part or not part:IsA("BasePart") then return end
    if part:FindFirstChild("_GHL3D") then return end

    local highlight = Instance.new("Highlight")
    highlight.Name = "_GHL3D"
    highlight.FillColor = color
    highlight.FillTransparency = 0.7
    highlight.OutlineColor = color
    highlight.OutlineTransparency = 0
    highlight.Adornee = part
    highlight.Parent = part
    table.insert(activeHighlights, highlight)

    local bb = Instance.new("BillboardGui")
    bb.Name = "_GHBillboard"
    bb.Size = UDim2.new(0, 70, 0, 22)
    bb.StudsOffset = Vector3.new(0, 2, 0)
    bb.AlwaysOnTop = true
    bb.Adornee = part
    bb.Parent = part
    table.insert(activeHighlights, bb)

    local tagLabel = Instance.new("TextLabel")
    tagLabel.Size = UDim2.new(1, 0, 1, 0)
    tagLabel.BackgroundColor3 = color
    tagLabel.BackgroundTransparency = 0.1
    tagLabel.TextColor3 = Color3.new(1, 1, 1)
    tagLabel.TextScaled = true
    tagLabel.Font = Enum.Font.GothamBold
    tagLabel.Text = label
    tagLabel.Parent = bb

    local lc = Instance.new("UICorner")
    lc.CornerRadius = UDim.new(0, 4)
    lc.Parent = tagLabel
end

----------------------------------------------------------------------
-- Card detection (executor APIs)
----------------------------------------------------------------------
local function tryGetAllCardsFromModule()
    local allCards = nil

    pcall(function()
        if not getsenv then return end
        local gradeGui = playerGui:FindFirstChild("GradeGui")
        if not gradeGui then return end
        local gradePlayer = gradeGui:FindFirstChild("GradePlayer")
        if not gradePlayer then return end
        local localScript = gradePlayer:FindFirstChild("LocalGradingPlayer")
        if not localScript then return end
        local env = getsenv(localScript)
        if env then
            for _, v in pairs(env) do
                if type(v) == "table" and v.AllCards then
                    allCards = v.AllCards
                    gradeModuleData = v
                    return
                end
            end
        end
    end)
    if allCards then return allCards end

    pcall(function()
        if not getconnections then return end
        local gradeGui = playerGui:FindFirstChild("GradeGui")
        if not gradeGui then return end
        for _, desc in ipairs(gradeGui:GetDescendants()) do
            if desc:IsA("ImageButton") or desc:IsA("TextButton") then
                local conns = getconnections(desc.MouseButton1Click)
                    or getconnections(desc.Activated)
                if conns then
                    for _, conn in ipairs(conns) do
                        if conn.Function then
                            for i = 1, 20 do
                                local ok, val = pcall(getupvalue, conn.Function, i)
                                if ok and type(val) == "table" then
                                    if val.IsReal ~= nil then
                                        if not allCards then allCards = {} end
                                        table.insert(allCards, {
                                            IsReal = val.IsReal,
                                            SwordId = val.SwordId,
                                            Button = desc,
                                            CardPart = val.CardPart,
                                        })
                                    end
                                    if val.AllCards then
                                        allCards = val.AllCards
                                        gradeModuleData = val
                                        return
                                    end
                                end
                            end
                        end
                    end
                end
            end
            if allCards and #allCards > 0 then return end
        end
    end)
    if allCards and #allCards > 0 then return allCards end

    pcall(function()
        if not getgc then return end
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

    return allCards
end

----------------------------------------------------------------------
-- Visual card detection (fallback)
----------------------------------------------------------------------
local function detectCardTypeVisual(card)
    local name = card.Name:lower()
    if name:find("joker") then return false end

    for _, desc in ipairs(card:GetDescendants()) do
        if desc.Name:lower():find("joker") then return false end
    end

    local frontDisplay = card:FindFirstChild("FrontDisplayClass")
    if frontDisplay then
        for _, desc in ipairs(frontDisplay:GetDescendants()) do
            if desc:IsA("ViewportFrame") then
                for _, child in ipairs(desc:GetChildren()) do
                    if child:IsA("WorldModel") or child:IsA("Model") then
                        return true
                    end
                end
            end
        end
    end

    local hasItemName = card:FindFirstChild("ItemName") or card:FindFirstChild("DisplayNameLabel")
    local hasFrontImage = card:FindFirstChild("FrontImage") or card:FindFirstChild("frontImage")
    local hasViewport = card:FindFirstChild("Viewport") or card:FindFirstChildWhichIsA("ViewportFrame")
    if hasItemName or (hasFrontImage and hasViewport) then return true end

    local hasSwordModel = false
    for _, desc in ipairs(card:GetDescendants()) do
        if desc:IsA("ViewportFrame") then
            for _, child in ipairs(desc:GetDescendants()) do
                if child:IsA("MeshPart") or child:IsA("UnionOperation")
                    or (child:IsA("Model") and child:FindFirstChildWhichIsA("MeshPart", true)) then
                    hasSwordModel = true
                    break
                end
            end
        end
        if hasSwordModel then break end
    end
    if hasSwordModel then return true end

    local hasBackOnly = false
    for _, desc in ipairs(card:GetDescendants()) do
        if (desc:IsA("ImageLabel") or desc:IsA("ImageButton"))
            and desc.Image == "rbxassetid://15282838809" then
            hasBackOnly = true
            break
        end
    end
    if hasBackOnly and not hasSwordModel then return false end

    return nil
end

local function findCardHolder(gradeGui)
    local gradePlayer = gradeGui:FindFirstChild("GradePlayer")
    local searchRoot = gradePlayer or gradeGui

    for _, desc in ipairs(searchRoot:GetDescendants()) do
        if desc.Name == "Holder" and desc:IsA("GuiObject") then
            local count = 0
            for _, child in ipairs(desc:GetChildren()) do
                if child:IsA("GuiObject") and not child:IsA("UILayout")
                    and not child:IsA("UIPadding") and not child:IsA("UIConstraint") then
                    count = count + 1
                end
            end
            if count >= 2 then return desc end
        end
    end

    if gradePlayer then return gradePlayer:FindFirstChild("Holder") end
    return nil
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

    local cardCount = 0
    local realCount = 0
    local jokerCount = 0
    local unknownCount = 0

    local allCards = tryGetAllCardsFromModule()
    if allCards and #allCards > 0 then
        for _, cardInfo in ipairs(allCards) do
            local isReal = cardInfo.IsReal
            local guiTarget = nil

            if cardInfo.Button and cardInfo.Button.Parent then
                guiTarget = cardInfo.Button
            elseif cardInfo.CardPart then
                local part = cardInfo.CardPart
                if part and part.Parent then
                    if isReal then
                        addHighlightTo3D(part, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                        realCount = realCount + 1
                    else
                        addHighlightTo3D(part, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                        jokerCount = jokerCount + 1
                    end
                    cardCount = cardCount + 1
                end
                local frontGui = part and part:FindFirstChild("FrontGui")
                local backGui = part and part:FindFirstChild("BackGui")
                guiTarget = frontGui or backGui
            end

            if guiTarget and guiTarget:IsA("GuiObject") then
                if isReal then
                    addHighlightToGui(guiTarget, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                    realCount = realCount + 1
                else
                    addHighlightToGui(guiTarget, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                    jokerCount = jokerCount + 1
                end
                cardCount = cardCount + 1
            end
        end
    end

    if cardCount == 0 then
        local holder = findCardHolder(gradeGui)
        if holder then
            for _, card in ipairs(holder:GetChildren()) do
                if card:IsA("GuiObject") and not card:IsA("UILayout")
                    and not card:IsA("UIPadding") and not card:IsA("UIConstraint") then

                    local isReal = detectCardTypeVisual(card)
                    local clickable = card:FindFirstChildWhichIsA("ImageButton", true)
                        or card:FindFirstChildWhichIsA("TextButton", true)
                    local target = clickable or card

                    if isReal == true then
                        addHighlightToGui(target, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                        realCount = realCount + 1
                    elseif isReal == false then
                        addHighlightToGui(target, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                        jokerCount = jokerCount + 1
                    else
                        addHighlightToGui(target, UNKNOWN_COLOR, "\xE2\x9D\x93")
                        unknownCount = unknownCount + 1
                    end
                    cardCount = cardCount + 1
                end
            end
        end
    end

    if cardCount == 0 then
        local gradingPlayer = workspace:FindFirstChild("GradingPlayer")
        if gradingPlayer then
            for _, part in ipairs(gradingPlayer:GetDescendants()) do
                if part.Name == "CardPart" and part:IsA("BasePart") then
                    local hasSwordModel = false
                    local frontGui = part:FindFirstChild("FrontGui")
                    if frontGui then
                        for _, desc in ipairs(frontGui:GetDescendants()) do
                            if desc:IsA("ViewportFrame") then
                                for _, child in ipairs(desc:GetDescendants()) do
                                    if child:IsA("MeshPart") or child:IsA("Model") then
                                        hasSwordModel = true
                                        break
                                    end
                                end
                            end
                            if hasSwordModel then break end
                        end
                    end

                    if hasSwordModel then
                        addHighlightTo3D(part, SWORD_COLOR, "\xE2\x9A\x94 KEEP")
                        realCount = realCount + 1
                    else
                        addHighlightTo3D(part, JOKER_COLOR, "\xF0\x9F\x83\x8F BURN")
                        jokerCount = jokerCount + 1
                    end
                    cardCount = cardCount + 1
                end
            end
        end
    end

    if cardCount > 0 then
        updatePanel(realCount, jokerCount, unknownCount, "Active")
    else
        updatePanel(0, 0, 0, "No cards found")
    end

    return cardCount
end

local function scanWithRetry()
    for _ = 1, SCAN_RETRIES do
        local count = scanAndHighlight()
        if count > 0 then return count end
        task.wait(SCAN_RETRY_DELAY)
    end
    return 0
end

----------------------------------------------------------------------
-- Auto-select jokers
----------------------------------------------------------------------
local function tryAutoSelect()
    if not _G.GradeAutoSelect then return end
    if not gradeModuleData then return end

    local allCards = gradeModuleData.AllCards
    if not allCards then return end

    for _, cardInfo in ipairs(allCards) do
        if not cardInfo.IsReal then
            local btn = cardInfo.Button
            if btn and btn.Parent then
                pcall(function()
                    if firesignal then
                        firesignal(btn.MouseButton1Click)
                    end
                end)
                task.wait(0.15)
            end
        end
    end
end

----------------------------------------------------------------------
-- Hooks + monitoring
----------------------------------------------------------------------
local function hookGradeGui()
    disconnectAll()

    local gradeGui = playerGui:FindFirstChild("GradeGui")
    if not gradeGui then return end

    local gradePlayer = gradeGui:FindFirstChild("GradePlayer")

    if gradeGui:IsA("ScreenGui") then
        trackConnection(gradeGui:GetPropertyChangedSignal("Enabled"):Connect(function()
            if gradeGui.Enabled then
                task.spawn(scanWithRetry)
            else
                clearHighlights()
                gradeModuleData = nil
                updatePanel(0, 0, 0, "Waiting...")
            end
        end))
    end

    local searchRoot = gradePlayer or gradeGui
    trackConnection(searchRoot.DescendantAdded:Connect(function(desc)
        if not desc:IsA("GuiObject") then return end
        if desc.Parent and desc.Parent.Name == "Holder" then
            task.delay(0.6, scanAndHighlight)
        end
    end))

    if gradePlayer and gradePlayer:IsA("GuiObject") then
        trackConnection(gradePlayer:GetPropertyChangedSignal("Visible"):Connect(function()
            if gradePlayer.Visible then
                task.spawn(scanWithRetry)
            else
                clearHighlights()
                gradeModuleData = nil
                updatePanel(0, 0, 0, "Waiting...")
            end
        end))
    end

    local visible = true
    if gradeGui:IsA("ScreenGui") then visible = gradeGui.Enabled end
    if gradePlayer and gradePlayer:IsA("GuiObject") then
        visible = visible and gradePlayer.Visible
    end
    if visible then task.spawn(scanWithRetry) end
end

local function startMonitoring()
    createPanel()
    hookGradeGui()

    trackConnection(playerGui.ChildAdded:Connect(function(child)
        if child.Name == "GradeGui" then
            task.delay(0.3, hookGradeGui)
        end
    end))

    trackConnection(playerGui.ChildRemoved:Connect(function(child)
        if child.Name == "GradeGui" then
            clearHighlights()
            gradeModuleData = nil
            updatePanel(0, 0, 0, "Waiting...")
        end
    end))

    task.spawn(function()
        while task.wait(3) do
            local gradeGui = playerGui:FindFirstChild("GradeGui")
            if gradeGui then
                local enabled = true
                if gradeGui:IsA("ScreenGui") then enabled = gradeGui.Enabled end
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

_G.GradeAutoSelect = _G.GradeAutoSelect or false
_G.GradeRescan = function()
    clearHighlights()
    gradeModuleData = nil
    return scanWithRetry()
end

print("[GradeHelper v3] Loaded!")
print("  RED  = Joker (burn these)")
print("  GREEN = Your sword (keep safe!)")
print("  _G.GradeAutoSelect = true  to auto-pick jokers")
print("  _G.GradeRescan()  to force rescan")
