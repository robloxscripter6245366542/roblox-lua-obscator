--[[
    Grading Card Highlighter
    Highlights cards during the grade minigame so you don't lose your sword.

    GREEN border + "SAFE" = Joker card (pick these to burn)
    RED border + "SWORD" = Your real sword (DO NOT pick)
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local SAFE_COLOR = Color3.fromRGB(0, 255, 100)
local DANGER_COLOR = Color3.fromRGB(255, 50, 50)
local activeHighlights = {}
local scanning = false

local function clearHighlights()
    for _, obj in pairs(activeHighlights) do
        pcall(function()
            if obj and obj.Parent then
                obj:Destroy()
            end
        end)
    end
    table.clear(activeHighlights)
end

local function addBorder(guiObject, color, label)
    if not guiObject or not guiObject:IsA("GuiObject") then return end
    if guiObject:FindFirstChild("_GradeHL") then return end

    local stroke = Instance.new("UIStroke")
    stroke.Name = "_GradeHL"
    stroke.Color = color
    stroke.Thickness = 4
    stroke.Transparency = 0
    stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    stroke.Parent = guiObject
    table.insert(activeHighlights, stroke)

    if label then
        local tag = Instance.new("TextLabel")
        tag.Name = "_GradeTag"
        tag.Size = UDim2.new(1, 0, 0, 20)
        tag.Position = UDim2.new(0, 0, 0, -22)
        tag.BackgroundColor3 = color
        tag.BackgroundTransparency = 0.2
        tag.TextColor3 = Color3.new(1, 1, 1)
        tag.TextScaled = true
        tag.Font = Enum.Font.GothamBold
        tag.Text = label
        tag.ZIndex = 999
        tag.Parent = guiObject
        table.insert(activeHighlights, tag)

        local corner = Instance.new("UICorner")
        corner.CornerRadius = UDim.new(0, 4)
        corner.Parent = tag
    end
end

local function isJokerCard(card)
    if card.Name:lower():find("joker") then return true end

    for _, desc in pairs(card:GetDescendants()) do
        if desc.Name:lower():find("joker") then return true end
    end

    if card:FindFirstChild("JokerCardFrame") then return true end

    local hasModel = false
    for _, desc in pairs(card:GetDescendants()) do
        if desc:IsA("ViewportFrame") then
            for _, child in pairs(desc:GetDescendants()) do
                if child:IsA("Model") or child:IsA("MeshPart") then
                    hasModel = true
                    break
                end
            end
        end
    end
    if not hasModel then return true end

    return false
end

local function detectCardType(card)
    -- Method 1: check IsReal attribute
    local isRealAttr = card:GetAttribute("IsReal")
    if isRealAttr ~= nil then
        return isRealAttr
    end

    -- Method 2: check for IsReal BoolValue
    local isRealVal = card:FindFirstChild("IsReal")
    if isRealVal and isRealVal:IsA("BoolValue") then
        return isRealVal.Value
    end

    -- Method 3: check for SwordId (real cards have sword data)
    if card:FindFirstChild("SwordId") then return true end
    if card:GetAttribute("SwordId") then return true end

    -- Method 4: check for Type attribute
    local typeAttr = card:GetAttribute("Type")
    if typeAttr then
        if typeAttr == "Joker" or typeAttr == "Empty" then return false end
        return true
    end

    -- Method 5: check child names and visual content
    if isJokerCard(card) then return false end

    -- Method 6: check front display for sword imagery
    local frontDisplay = card:FindFirstChild("FrontDisplayClass")
        or card:FindFirstChild("FrontImage")
        or card:FindFirstChild("FrontGui")
    if frontDisplay then
        for _, desc in pairs(frontDisplay:GetDescendants()) do
            if desc:IsA("ViewportFrame") then
                local hasContent = false
                for _, child in pairs(desc:GetChildren()) do
                    if child:IsA("Model") or child:IsA("WorldModel") then
                        hasContent = true
                        break
                    end
                end
                if hasContent then return true end
            end
        end
    end

    return nil -- unknown
end

local function scanGradeCards()
    if scanning then return end
    scanning = true
    clearHighlights()

    local gradeGui = playerGui:FindFirstChild("GradeGui")
    if not gradeGui then
        scanning = false
        return
    end

    local function findHolder(parent)
        for _, child in pairs(parent:GetDescendants()) do
            if child.Name == "Holder" and child:IsA("GuiObject") then
                return child
            end
        end
        return nil
    end

    local holder = findHolder(gradeGui)
    if not holder then
        scanning = false
        return
    end

    local cardCount = 0
    local realCount = 0
    local jokerCount = 0

    for _, card in pairs(holder:GetChildren()) do
        if card:IsA("GuiObject") and card.Name ~= "UIGridLayout" and card.Name ~= "UIListLayout" and card.Name ~= "UIPadding" then
            local isReal = detectCardType(card)

            local clickable = card:FindFirstChildWhichIsA("ImageButton", true)
                or card:FindFirstChildWhichIsA("TextButton", true)
            local target = clickable or card

            if isReal == true then
                addBorder(target, DANGER_COLOR, "SWORD!")
                realCount = realCount + 1
            elseif isReal == false then
                addBorder(target, SAFE_COLOR, "SAFE")
                jokerCount = jokerCount + 1
            else
                addBorder(target, Color3.fromRGB(255, 255, 0), "???")
            end
            cardCount = cardCount + 1
        end
    end

    if cardCount > 0 then
        print(("[GradeHelper] Scanned %d cards: %d real swords (RED), %d jokers (GREEN)"):format(
            cardCount, realCount, jokerCount))
    end

    scanning = false
end

-- Method using getupvalues if available (executor feature)
local function tryModuleHook()
    if not getupvalue then return false end

    pcall(function()
        local gradeGui = playerGui:FindFirstChild("GradeGui")
        if not gradeGui then return end

        local gradeModule = gradeGui:FindFirstChild("GradePlayer")
        if not gradeModule or not gradeModule:IsA("ModuleScript") then return end

        local moduleData = require(gradeModule)
        if type(moduleData) == "table" then
            local allCards = moduleData.AllCards or moduleData._allCards
            if allCards then
                clearHighlights()
                for _, cardInfo in pairs(allCards) do
                    local isReal = cardInfo.IsReal
                    local cardGui = cardInfo.CardPart or cardInfo.Button or cardInfo.Frame
                    if cardGui and cardGui:IsA("GuiObject") then
                        if isReal then
                            addBorder(cardGui, DANGER_COLOR, "SWORD!")
                        else
                            addBorder(cardGui, SAFE_COLOR, "SAFE")
                        end
                    end
                end
                return true
            end
        end
    end)

    return false
end

-- Watch for the GradeGui to appear/become visible
local function startWatching()
    local lastGradeGui = nil
    local connections = {}

    local function onGradeGuiAdded(gui)
        if gui.Name ~= "GradeGui" then return end
        lastGradeGui = gui

        local function checkAndScan()
            task.delay(0.8, function()
                if not tryModuleHook() then
                    scanGradeCards()
                end
            end)
        end

        if gui:IsA("ScreenGui") then
            table.insert(connections, gui:GetPropertyChangedSignal("Enabled"):Connect(function()
                if gui.Enabled then
                    checkAndScan()
                else
                    clearHighlights()
                end
            end))
        end

        gui.DescendantAdded:Connect(function(desc)
            if desc:IsA("GuiObject") then
                local parent = desc.Parent
                while parent and parent ~= gui do
                    if parent.Name == "Holder" then
                        checkAndScan()
                        return
                    end
                    parent = parent.Parent
                end
            end
        end)

        checkAndScan()
    end

    for _, child in pairs(playerGui:GetChildren()) do
        if child.Name == "GradeGui" then
            onGradeGuiAdded(child)
        end
    end

    playerGui.ChildAdded:Connect(onGradeGuiAdded)

    -- Periodic rescan while grading is active
    task.spawn(function()
        while true do
            task.wait(2)
            local gradeGui = playerGui:FindFirstChild("GradeGui")
            if gradeGui then
                local enabled = true
                if gradeGui:IsA("ScreenGui") then
                    enabled = gradeGui.Enabled
                end
                if enabled and #activeHighlights == 0 then
                    if not tryModuleHook() then
                        scanGradeCards()
                    end
                end
            end
        end
    end)
end

startWatching()
print("[GradeHelper] Active! GREEN = safe to burn | RED = your real sword, don't pick it!")
