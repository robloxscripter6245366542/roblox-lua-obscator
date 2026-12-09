--[[
    Grading Card Highlighter v2
    Highlights cards during the grade minigame so you don't lose your sword.

    GREEN glow  = Joker card  (SAFE - pick these to burn)
    RED glow    = Real sword   (DANGER - do NOT pick)
    YELLOW glow = Unknown card (could not identify - be careful)

    Toggle auto-select with: _G.GradeAutoSelect = true/false
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local SAFE_COLOR = Color3.fromRGB(0, 255, 100)
local DANGER_COLOR = Color3.fromRGB(255, 40, 40)
local UNKNOWN_COLOR = Color3.fromRGB(255, 200, 0)
local SCAN_RETRIES = 8
local SCAN_RETRY_DELAY = 0.4
local DEBOUNCE_TIME = 0.5

local activeHighlights = {}
local activeConnections = {}
local lastScanTime = 0
local gradeModuleData = nil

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
    tag.Size = UDim2.new(0.8, 0, 0, 18)
    tag.AnchorPoint = Vector2.new(0.5, 1)
    tag.Position = UDim2.new(0.5, 0, 0, -4)
    tag.BackgroundColor3 = color
    tag.BackgroundTransparency = 0.15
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

    local existing = part:FindFirstChild("_GHL3D")
    if existing then return end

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
    bb.Size = UDim2.new(0, 60, 0, 20)
    bb.StudsOffset = Vector3.new(0, 2, 0)
    bb.AlwaysOnTop = true
    bb.Adornee = part
    bb.Parent = part
    table.insert(activeHighlights, bb)

    local tagLabel = Instance.new("TextLabel")
    tagLabel.Size = UDim2.new(1, 0, 1, 0)
    tagLabel.BackgroundColor3 = color
    tagLabel.BackgroundTransparency = 0.15
    tagLabel.TextColor3 = Color3.new(1, 1, 1)
    tagLabel.TextScaled = true
    tagLabel.Font = Enum.Font.GothamBold
    tagLabel.Text = label
    tagLabel.Parent = bb

    local lc = Instance.new("UICorner")
    lc.CornerRadius = UDim.new(0, 4)
    lc.Parent = tagLabel
end

-- Try to access the module's internal AllCards via executor debug APIs
local function tryGetAllCardsFromModule()
    local allCards = nil

    -- Method 1: getsenv on the LocalGradingPlayer LocalScript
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
            for k, v in pairs(env) do
                if type(v) == "table" and v.AllCards then
                    allCards = v.AllCards
                    gradeModuleData = v
                    return
                end
            end
        end
    end)
    if allCards then return allCards end

    -- Method 2: getupvalue on connections from card buttons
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

    -- Method 3: getgc scan for AllCards table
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

-- Check if a GUI card is a joker based on its visual structure
local function detectCardTypeVisual(card)
    -- Check name patterns
    local name = card.Name:lower()
    if name:find("joker") then return false end

    -- Check for JokerCardFrame ancestry (joker prefab clones)
    for _, desc in ipairs(card:GetDescendants()) do
        local dname = desc.Name:lower()
        if dname:find("joker") then return false end
    end

    -- Check for FrontDisplayClass (only real sword cards have this with content)
    local frontDisplay = card:FindFirstChild("FrontDisplayClass")
    if frontDisplay then
        local hasViewportContent = false
        for _, desc in ipairs(frontDisplay:GetDescendants()) do
            if desc:IsA("ViewportFrame") then
                for _, child in ipairs(desc:GetChildren()) do
                    if child:IsA("WorldModel") or child:IsA("Model") then
                        hasViewportContent = true
                        break
                    end
                end
            end
            if hasViewportContent then break end
        end
        if hasViewportContent then return true end
    end

    -- Check for SwordGridButton indicators
    local hasItemName = card:FindFirstChild("ItemName") or card:FindFirstChild("DisplayNameLabel")
    local hasFrontImage = card:FindFirstChild("FrontImage") or card:FindFirstChild("frontImage")
    local hasViewport = card:FindFirstChild("Viewport") or card:FindFirstChildWhichIsA("ViewportFrame")

    if hasItemName or (hasFrontImage and hasViewport) then
        return true
    end

    -- Check for card back only (joker/empty cards often show only the back)
    local hasBackOnly = false
    for _, desc in ipairs(card:GetDescendants()) do
        if desc:IsA("ImageLabel") or desc:IsA("ImageButton") then
            if desc.Image == "rbxassetid://15282838809" then
                hasBackOnly = true
            end
        end
    end

    -- Check for viewport with actual 3D sword model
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
    if hasBackOnly and not hasSwordModel then return false end

    return nil
end

local function findCardHolder(gradeGui)
    local gradePlayer = gradeGui:FindFirstChild("GradePlayer")
    local searchRoot = gradePlayer or gradeGui

    -- Look for Holder that directly contains card-like children
    for _, desc in ipairs(searchRoot:GetDescendants()) do
        if desc.Name == "Holder" and desc:IsA("GuiObject") then
            local cardLikeChildren = 0
            for _, child in ipairs(desc:GetChildren()) do
                if child:IsA("GuiObject") and not child:IsA("UILayout")
                    and not child:IsA("UIPadding") and not child:IsA("UIConstraint") then
                    cardLikeChildren = cardLikeChildren + 1
                end
            end
            if cardLikeChildren >= 2 then
                return desc
            end
        end
    end

    -- Fallback: any Holder under GradePlayer
    if gradePlayer then
        return gradePlayer:FindFirstChild("Holder")
    end
    return nil
end

local function scanAndHighlight()
    local now = os.clock()
    if now - lastScanTime < DEBOUNCE_TIME then return end
    lastScanTime = now

    clearHighlights()

    local gradeGui = playerGui:FindFirstChild("GradeGui")
    if not gradeGui then return 0 end

    -- Check if grading UI is actually visible
    if gradeGui:IsA("ScreenGui") and not gradeGui.Enabled then return 0 end

    local cardCount = 0
    local realCount = 0
    local jokerCount = 0
    local unknownCount = 0

    -- Try executor-based detection first (most reliable)
    local allCards = tryGetAllCardsFromModule()
    if allCards and #allCards > 0 then
        for _, cardInfo in ipairs(allCards) do
            local isReal = cardInfo.IsReal
            local guiTarget = nil

            -- Find the GUI element for this card
            if cardInfo.Button and cardInfo.Button.Parent then
                guiTarget = cardInfo.Button
            elseif cardInfo.CardPart then
                -- 3D card - add highlight to the part
                local part = cardInfo.CardPart
                if part and part.Parent then
                    if isReal then
                        addHighlightTo3D(part, DANGER_COLOR, "SWORD!")
                        realCount = realCount + 1
                    else
                        addHighlightTo3D(part, SAFE_COLOR, "SAFE")
                        jokerCount = jokerCount + 1
                    end
                    cardCount = cardCount + 1
                end

                -- Also try to find the SurfaceGui on the card part
                local frontGui = part and part:FindFirstChild("FrontGui")
                local backGui = part and part:FindFirstChild("BackGui")
                guiTarget = frontGui or backGui
            end

            if guiTarget and guiTarget:IsA("GuiObject") then
                if isReal then
                    addHighlightToGui(guiTarget, DANGER_COLOR, "SWORD!")
                    realCount = realCount + 1
                else
                    addHighlightToGui(guiTarget, SAFE_COLOR, "SAFE")
                    jokerCount = jokerCount + 1
                end
                cardCount = cardCount + 1
            end
        end
    end

    -- Fallback: scan GUI holder for cards visually
    if cardCount == 0 then
        local holder = findCardHolder(gradeGui)
        if not holder then return 0 end

        for _, card in ipairs(holder:GetChildren()) do
            if card:IsA("GuiObject") and not card:IsA("UILayout")
                and not card:IsA("UIPadding") and not card:IsA("UIConstraint") then

                local isReal = detectCardTypeVisual(card)

                local clickable = card:FindFirstChildWhichIsA("ImageButton", true)
                    or card:FindFirstChildWhichIsA("TextButton", true)
                local target = clickable or card

                if isReal == true then
                    addHighlightToGui(target, DANGER_COLOR, "SWORD!")
                    realCount = realCount + 1
                elseif isReal == false then
                    addHighlightToGui(target, SAFE_COLOR, "SAFE")
                    jokerCount = jokerCount + 1
                else
                    addHighlightToGui(target, UNKNOWN_COLOR, "???")
                    unknownCount = unknownCount + 1
                end
                cardCount = cardCount + 1
            end
        end
    end

    -- Fallback: scan workspace for 3D card parts
    if cardCount == 0 then
        local gradingPlayer = workspace:FindFirstChild("GradingPlayer")
        if gradingPlayer then
            for _, part in ipairs(gradingPlayer:GetDescendants()) do
                if part.Name == "CardPart" and part:IsA("BasePart") then
                    local frontGui = part:FindFirstChild("FrontGui")
                    local hasSwordModel = false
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
                        addHighlightTo3D(part, DANGER_COLOR, "SWORD!")
                        realCount = realCount + 1
                    else
                        addHighlightTo3D(part, SAFE_COLOR, "SAFE")
                        jokerCount = jokerCount + 1
                    end
                    cardCount = cardCount + 1
                end
            end
        end
    end

    if cardCount > 0 then
        local msg = ("[GradeHelper] %d cards: %d swords (RED), %d jokers (GREEN)"):format(
            cardCount, realCount, jokerCount)
        if unknownCount > 0 then
            msg = msg .. (", %d unknown (YELLOW)"):format(unknownCount)
        end
        print(msg)
    end

    return cardCount
end

local function scanWithRetry()
    for attempt = 1, SCAN_RETRIES do
        local count = scanAndHighlight()
        if count > 0 then return count end
        task.wait(SCAN_RETRY_DELAY)
    end
    return 0
end

-- Auto-select: click only joker (safe) cards if _G.GradeAutoSelect is on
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
                    local bounce = nil
                    for _, desc in ipairs(btn:GetDescendants()) do
                        if desc.Name == "BounceButton" then
                            bounce = desc
                            break
                        end
                    end
                    if bounce and bounce.OnClick then
                        bounce:OnClick()
                    else
                        firesignal(btn.MouseButton1Click)
                    end
                end)
                task.wait(0.15)
            end
        end
    end
end

local function hookGradeGui()
    disconnectAll()

    local gradeGui = playerGui:FindFirstChild("GradeGui")
    if not gradeGui then return end

    local gradePlayer = gradeGui:FindFirstChild("GradePlayer")

    -- Watch for visibility changes
    if gradeGui:IsA("ScreenGui") then
        trackConnection(gradeGui:GetPropertyChangedSignal("Enabled"):Connect(function()
            if gradeGui.Enabled then
                task.spawn(scanWithRetry)
            else
                clearHighlights()
                gradeModuleData = nil
            end
        end))
    end

    -- Watch for new card children being added to any Holder
    local searchRoot = gradePlayer or gradeGui
    trackConnection(searchRoot.DescendantAdded:Connect(function(desc)
        if not desc:IsA("GuiObject") then return end
        local parent = desc.Parent
        if parent and parent.Name == "Holder" then
            task.delay(0.6, function()
                scanAndHighlight()
            end)
        end
    end))

    -- Watch for GradePlayer visibility
    if gradePlayer and gradePlayer:IsA("GuiObject") then
        trackConnection(gradePlayer:GetPropertyChangedSignal("Visible"):Connect(function()
            if gradePlayer.Visible then
                task.spawn(scanWithRetry)
            else
                clearHighlights()
                gradeModuleData = nil
            end
        end))
    end

    -- Initial scan if already visible
    local visible = true
    if gradeGui:IsA("ScreenGui") then visible = gradeGui.Enabled end
    if gradePlayer and gradePlayer:IsA("GuiObject") then
        visible = visible and gradePlayer.Visible
    end
    if visible then
        task.spawn(scanWithRetry)
    end
end

-- Main monitoring loop
local function startMonitoring()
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
        end
    end))

    -- Periodic safety check: rescan if grading is active but highlights vanished
    task.spawn(function()
        while task.wait(3) do
            local gradeGui = playerGui:FindFirstChild("GradeGui")
            if gradeGui then
                local enabled = true
                if gradeGui:IsA("ScreenGui") then
                    enabled = gradeGui.Enabled
                end
                if enabled and #activeHighlights == 0 then
                    scanAndHighlight()
                end
            end
        end
    end)
end

startMonitoring()

_G.GradeAutoSelect = _G.GradeAutoSelect or false
_G.GradeRescan = function()
    clearHighlights()
    gradeModuleData = nil
    return scanWithRetry()
end

print("[GradeHelper v2] Loaded!")
print("  GREEN = Joker (safe to burn)  |  RED = Your sword (don't pick!)")
print("  _G.GradeAutoSelect = true  to auto-pick jokers")
print("  _G.GradeRescan()  to force rescan")
