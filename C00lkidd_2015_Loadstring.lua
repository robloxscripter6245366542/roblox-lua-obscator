-- C00LKIDD 2015 GUI — single-file LOADSTRING build (executor / client)
--
-- Run it with a one-liner:
--   loadstring(game:HttpGet("<raw url of this file>"))()
--
-- This merges the GUI builder and all the client wiring into one script that
-- runs on the LOCAL player, so it works from an executor (no server Script and
-- no separate LocalScript needed). Every effect is local to you.
--
-- The "koopkid realm" is built in (the classic c00lkidd takeover: the face on
-- the skybox + every part, cycling fog, and the koopkid song). The World tab's
-- "Realm" button turns it on/off. Real asset ids are filled in below; swap them
-- for your own uploads if you like. Set REALM_URL to also loadstring an extra
-- realm script when Realm is turned on.

--========================= CONFIG (asset ids) =========================--
local FACE_ID    = 158118263 -- c00lkidd face logo (0 = plain glass ring)
local DECAL_ID   = 158118263 -- face used by Skybox / Decal Spam / Particles / Jumpscare
local MUSIC_ID   = 142930454 -- the koopkid song ("team c00lkidd" theme)
local SCREAM_ID  = 0         -- c00lkidd scream (Script tab)
local THUNDER_ID = 0         -- thunder clap (Script tab)

-- REALM ("koopkid realm")
local REALM_DECAL_ID   = 158118263 -- face the realm plasters everywhere
local REALM_SONG_ID    = 142930454 -- koopkid song the realm plays (0 = use MUSIC_ID)
local REALM_DECAL_LIMIT = 1000     -- max parts decaled (anti-freeze cap; 0 = no cap)
local REALM_URL        = ""        -- optional: raw URL of an extra realm to loadstring
--======================================================================--

local Players = game:GetService("Players")
local Lighting = game:GetService("Lighting")
local SoundService = game:GetService("SoundService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local player = Players.LocalPlayer
    or Players.PlayerAdded:Wait() -- in case it runs a hair early
local camera = workspace.CurrentCamera

local RED   = Color3.fromRGB(255, 0, 0)
local BLACK = Color3.new(0, 0, 0)
local WHITE = Color3.new(1, 1, 1)

-- glassy palette
local BG      = Color3.fromRGB(18, 18, 26)
local BG2     = Color3.fromRGB(46, 46, 64)
local SURFACE = Color3.fromRGB(38, 38, 52)
local EDGE    = Color3.fromRGB(255, 255, 255)
local ACCENT  = Color3.fromRGB(255, 62, 74)
local TEXT    = Color3.fromRGB(242, 242, 250)
local MUTED   = Color3.fromRGB(156, 156, 176)
local SURFACE_HI = Color3.fromRGB(56, 56, 74)
local SURFACE_ON = Color3.fromRGB(78, 30, 40)

local PW, PH = 344, 420

local PAGES = {
    {
        name = "World",
        items = {
            "Realm", "Skybox",
            "Decal Spam", "Music",
            "Disco", "Fog",
            "Night", "Red Sky",
            "Fullbright", "Gravity",
            "Rainbow", "Fov",
            "Clear All",
        },
    },
    {
        name = "Player",
        items = {
            "Speed", "High Jump",
            "Highlight", "Spin",
            "Big Head", "Invisible",
            "Fire", "Sparkles",
            "Smoke", "Particles",
            "Reset", "Clear All",
        },
    },
    {
        name = "Script",
        items = {
            "Scream", "Jumpscare",
            "Thunder", "Blood",
            "Trail", "Confetti",
            "Fireworks", "Sit",
            "Freeze", "Flames",
            "Teleport Spawn", "Unanchor All",
            "Clear All",
        },
    },
}

--============================ GUI BUILDER ============================--
local function corner(obj, r)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, r)
    c.Parent = obj
    return obj
end

local function stroke(obj, color, thickness, transparency)
    local s = Instance.new("UIStroke")
    s.Name = "Stroke"
    s.Color = color
    s.Thickness = thickness or 1
    s.Transparency = transparency or 0
    s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
    s.Parent = obj
    return s
end

local function makeButton(parent, name, text)
    local b = Instance.new("TextButton")
    b.Name = name
    b.AutoButtonColor = false
    b.BackgroundColor3 = SURFACE
    b.BackgroundTransparency = 0.25
    b.BorderSizePixel = 0
    b.Text = text
    b.Font = Enum.Font.GothamMedium
    b.TextSize = 14
    b.TextColor3 = TEXT
    b.TextTruncate = Enum.TextTruncate.AtEnd
    b.Parent = parent
    corner(b, 10)
    stroke(b, EDGE, 1, 0.72)
    local scale = Instance.new("UIScale")
    scale.Name = "Scale"
    scale.Parent = b
    return b
end

local function makeLogo(parent, px, z)
    local f = Instance.new("ImageLabel")
    f.Name = "Logo"
    f.BackgroundColor3 = Color3.fromRGB(30, 30, 42)
    f.BackgroundTransparency = 0.1
    f.BorderSizePixel = 0
    f.Size = UDim2.fromOffset(px, px)
    f.Image = "rbxassetid://" .. FACE_ID
    f.ScaleType = Enum.ScaleType.Crop
    f.ZIndex = z or 1
    f.Parent = parent
    corner(f, math.floor(px / 2))
    local ring = stroke(f, ACCENT, math.max(1.5, px * 0.06), 0)
    ring.Name = "Ring"
    return f
end

local function buildGui()
    local gui = Instance.new("ScreenGui")
    gui.Name = "CoolKidGUI"
    gui.ResetOnSpawn = false
    gui.DisplayOrder = 100
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

    local shadow = Instance.new("ImageLabel")
    shadow.Name = "Shadow"
    shadow.BackgroundTransparency = 1
    shadow.Image = "rbxassetid://5028857084"
    shadow.ImageColor3 = Color3.fromRGB(255, 40, 55)
    shadow.ImageTransparency = 0.62
    shadow.ScaleType = Enum.ScaleType.Slice
    shadow.SliceCenter = Rect.new(24, 24, 276, 276)
    shadow.Size = UDim2.fromOffset(PW + 56, PH + 56)
    shadow.Position = UDim2.new(0.5, -PW / 2 - 28, 0.5, -PH / 2 - 28)
    shadow.ZIndex = 0
    shadow.Parent = gui

    local panel = Instance.new("CanvasGroup")
    panel.Name = "MainPanel"
    panel.Size = UDim2.fromOffset(PW, PH)
    panel.Position = UDim2.new(0.5, -PW / 2, 0.5, -PH / 2)
    panel.BackgroundColor3 = WHITE
    panel.BackgroundTransparency = 0.08
    panel.BorderSizePixel = 0
    panel.Active = true
    panel.Parent = gui
    corner(panel, 18)
    stroke(panel, EDGE, 1.4, 0.55).Name = "PanelStroke"

    local grad = Instance.new("UIGradient")
    grad.Rotation = 90
    grad.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, BG2),
        ColorSequenceKeypoint.new(1, BG),
    })
    grad.Parent = panel

    local panelScale = Instance.new("UIScale")
    panelScale.Name = "Scale"
    panelScale.Parent = panel

    local titleBar = Instance.new("Frame")
    titleBar.Name = "TitleBar"
    titleBar.BackgroundTransparency = 1
    titleBar.Size = UDim2.new(1, 0, 0, 52)
    titleBar.Active = true
    titleBar.Parent = panel

    local logo = makeLogo(titleBar, 26, 1)
    logo.Position = UDim2.fromOffset(14, 13)

    local title = Instance.new("TextLabel")
    title.Name = "Title"
    title.BackgroundTransparency = 1
    title.Position = UDim2.fromOffset(46, 9)
    title.Size = UDim2.new(1, -100, 0, 22)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 18
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Text = "c00lkidd"
    title.TextColor3 = TEXT
    title.Parent = titleBar

    local subtitle = Instance.new("TextLabel")
    subtitle.Name = "Subtitle"
    subtitle.BackgroundTransparency = 1
    subtitle.Position = UDim2.fromOffset(46, 30)
    subtitle.Size = UDim2.new(1, -90, 0, 14)
    subtitle.Font = Enum.Font.Gotham
    subtitle.TextSize = 11
    subtitle.TextXAlignment = Enum.TextXAlignment.Left
    subtitle.Text = "Team C00lkidd join today!"
    subtitle.TextColor3 = MUTED
    subtitle.Parent = titleBar

    local close = Instance.new("TextButton")
    close.Name = "Close"
    close.BackgroundColor3 = SURFACE
    close.BackgroundTransparency = 0.25
    close.BorderSizePixel = 0
    close.AutoButtonColor = false
    close.Size = UDim2.fromOffset(28, 28)
    close.Position = UDim2.new(1, -40, 0, 12)
    close.Font = Enum.Font.GothamBold
    close.TextSize = 13
    close.Text = "✕"
    close.TextColor3 = MUTED
    close.Parent = titleBar
    corner(close, 9)
    stroke(close, EDGE, 1, 0.72)

    local help = Instance.new("TextButton")
    help.Name = "Help"
    help.BackgroundColor3 = SURFACE
    help.BackgroundTransparency = 0.25
    help.BorderSizePixel = 0
    help.AutoButtonColor = false
    help.Size = UDim2.fromOffset(28, 28)
    help.Position = UDim2.new(1, -74, 0, 12)
    help.Font = Enum.Font.GothamBold
    help.TextSize = 15
    help.Text = "?"
    help.TextColor3 = MUTED
    help.Parent = titleBar
    corner(help, 9)
    stroke(help, EDGE, 1, 0.72)

    local tabBar = Instance.new("Frame")
    tabBar.Name = "TabBar"
    tabBar.BackgroundTransparency = 1
    tabBar.Position = UDim2.fromOffset(16, 56)
    tabBar.Size = UDim2.new(1, -32, 0, 30)
    tabBar.Parent = panel

    local indicator = Instance.new("Frame")
    indicator.Name = "Indicator"
    indicator.BackgroundColor3 = ACCENT
    indicator.BackgroundTransparency = 0.76
    indicator.BorderSizePixel = 0
    indicator.Size = UDim2.new(0, 72, 1, 0)
    indicator.Position = UDim2.new(0, 0, 0, 0)
    indicator.ZIndex = 1
    indicator.Parent = tabBar
    corner(indicator, 9)
    stroke(indicator, ACCENT, 1, 0.35).Name = "Glow"

    local tabX = 0
    for i, entry in ipairs(PAGES) do
        local t = Instance.new("TextButton")
        t.Name = "Tab" .. i
        t.BackgroundTransparency = 1
        t.AutoButtonColor = false
        t.Position = UDim2.fromOffset(tabX, 0)
        t.Size = UDim2.fromOffset(72, 30)
        t.Font = Enum.Font.GothamBold
        t.TextSize = 13
        t.Text = entry.name
        t.TextColor3 = i == 1 and TEXT or MUTED
        t.ZIndex = 2
        t.Parent = tabBar
        tabX = tabX + 80
    end

    local pages = Instance.new("Folder")
    pages.Name = "Pages"
    pages.Parent = panel

    for i, entry in ipairs(PAGES) do
        local page = Instance.new("CanvasGroup")
        page.Name = "Page" .. i
        page.BackgroundTransparency = 1
        page.BorderSizePixel = 0
        page.Position = UDim2.fromOffset(16, 96)
        page.Size = UDim2.new(1, -32, 1, -108)
        page.Visible = i == 1
        page.Parent = pages

        local grid = Instance.new("UIGridLayout")
        grid.CellSize = UDim2.new(0.5, -5, 0, 34)
        grid.CellPadding = UDim2.fromOffset(10, 10)
        grid.SortOrder = Enum.SortOrder.LayoutOrder
        grid.Parent = page

        for n, name in ipairs(entry.items) do
            makeButton(page, name, name).LayoutOrder = n
        end
    end

    local tut = Instance.new("CanvasGroup")
    tut.Name = "Tutorial"
    tut.Position = UDim2.fromOffset(8, 50)
    tut.Size = UDim2.new(1, -16, 1, -58)
    tut.BackgroundColor3 = Color3.fromRGB(22, 22, 32)
    tut.BackgroundTransparency = 0.04
    tut.BorderSizePixel = 0
    tut.ZIndex = 20
    tut.Visible = true
    tut.Parent = panel
    corner(tut, 14)
    stroke(tut, EDGE, 1.2, 0.6)

    local tscroll = Instance.new("ScrollingFrame")
    tscroll.Name = "TScroll"
    tscroll.BackgroundTransparency = 1
    tscroll.BorderSizePixel = 0
    tscroll.Size = UDim2.new(1, 0, 1, 0)
    tscroll.ScrollBarThickness = 3
    tscroll.ScrollBarImageColor3 = ACCENT
    tscroll.CanvasSize = UDim2.new()
    tscroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
    tscroll.ZIndex = 21
    tscroll.Parent = tut

    local tpad = Instance.new("UIPadding")
    tpad.PaddingTop = UDim.new(0, 16)
    tpad.PaddingBottom = UDim.new(0, 16)
    tpad.PaddingLeft = UDim.new(0, 16)
    tpad.PaddingRight = UDim.new(0, 16)
    tpad.Parent = tscroll

    local tlist = Instance.new("UIListLayout")
    tlist.FillDirection = Enum.FillDirection.Vertical
    tlist.HorizontalAlignment = Enum.HorizontalAlignment.Center
    tlist.Padding = UDim.new(0, 12)
    tlist.SortOrder = Enum.SortOrder.LayoutOrder
    tlist.Parent = tscroll

    local face = makeLogo(tscroll, 80, 21)
    face.Name = "Face"
    face.LayoutOrder = 1

    local heading = Instance.new("TextLabel")
    heading.Name = "Heading"
    heading.LayoutOrder = 2
    heading.BackgroundTransparency = 1
    heading.Size = UDim2.new(1, 0, 0, 22)
    heading.Font = Enum.Font.GothamBold
    heading.TextSize = 18
    heading.Text = "Welcome to c00lgui"
    heading.TextColor3 = TEXT
    heading.ZIndex = 21
    heading.Parent = tscroll

    local body = Instance.new("TextLabel")
    body.Name = "Body"
    body.LayoutOrder = 3
    body.BackgroundTransparency = 1
    body.AutomaticSize = Enum.AutomaticSize.Y
    body.Size = UDim2.new(1, 0, 0, 0)
    body.Font = Enum.Font.Gotham
    body.TextSize = 13
    body.TextWrapped = true
    body.RichText = true
    body.TextYAlignment = Enum.TextYAlignment.Top
    body.TextXAlignment = Enum.TextXAlignment.Left
    body.Text = "• <b>Realm</b> loads the full koopkid takeover — face everywhere + the song."
        .. "\n• <b>Tabs</b> at the top switch between <b>World</b>, <b>Player</b> and <b>Script</b>."
        .. "\n• <b>Click any button</b> to toggle that effect — active ones glow red."
        .. "\n• <b>Drag the title bar</b> to move the panel around."
        .. "\n• <b>Clear All</b> turns every effect back off."
        .. "\n• Click the <b>?</b> button any time to open this again."
    body.TextColor3 = MUTED
    body.ZIndex = 21
    body.Parent = tscroll

    local gotIt = Instance.new("TextButton")
    gotIt.Name = "GotIt"
    gotIt.LayoutOrder = 4
    gotIt.AutoButtonColor = false
    gotIt.BackgroundColor3 = ACCENT
    gotIt.BorderSizePixel = 0
    gotIt.Size = UDim2.new(1, 0, 0, 34)
    gotIt.Font = Enum.Font.GothamBold
    gotIt.TextSize = 14
    gotIt.Text = "Got it"
    gotIt.TextColor3 = Color3.new(1, 1, 1)
    gotIt.ZIndex = 21
    gotIt.Parent = tscroll
    corner(gotIt, 8)

    return gui
end

-- parent the gui into PlayerGui (works from an executor or as a LocalScript)
local playerGui = player:WaitForChild("PlayerGui")
local existing = playerGui:FindFirstChild("CoolKidGUI")
if existing then existing:Destroy() end

local gui = buildGui()
gui.Parent = playerGui

local panel = gui:WaitForChild("MainPanel")
local shadow = gui:WaitForChild("Shadow")
local titleBar = panel:WaitForChild("TitleBar")
local tabBar = panel:WaitForChild("TabBar")
local indicator = tabBar:WaitForChild("Indicator")
local pages = panel:WaitForChild("Pages")
local panelScale = panel:WaitForChild("Scale")

local TEXTURE = "rbxassetid://" .. DECAL_ID
local FACES = Enum.NormalId:GetEnumItems()

--============================ CLIENT LOGIC ============================--
local function tween(obj, t, props, style, dir)
    local info = TweenInfo.new(t, style or Enum.EasingStyle.Quint, dir or Enum.EasingDirection.Out)
    local tw = TweenService:Create(obj, info, props)
    tw:Play()
    return tw
end

local saved = {
    Ambient = Lighting.Ambient,
    OutdoorAmbient = Lighting.OutdoorAmbient,
    ClockTime = Lighting.ClockTime,
    FogStart = Lighting.FogStart,
    FogEnd = Lighting.FogEnd,
    FogColor = Lighting.FogColor,
    Brightness = Lighting.Brightness,
    Gravity = workspace.Gravity,
    Fov = camera.FieldOfView,
}

local function character()
    local char = player.Character
    return char, char and char:FindFirstChildOfClass("Humanoid"),
        char and char:FindFirstChild("HumanoidRootPart")
end

local function attach(className, name, props)
    local _, _, root = character()
    if not root then return end
    local obj = Instance.new(className)
    obj.Name = name
    for k, v in pairs(props or {}) do obj[k] = v end
    obj.Parent = root
end

local function detach(name)
    local _, _, root = character()
    local obj = root and root:FindFirstChild(name)
    if obj then obj:Destroy() end
end

local function loop(fn, delay)
    local running = true
    task.spawn(function()
        while running do
            fn()
            task.wait(delay)
        end
    end)
    return function() running = false end
end

local stoppers = {}
local active = {}
local actions = {}

-- REALM ("koopkid realm"): classic takeover, built in and fully reversible.
actions["Realm"] = {
    on = function()
        local tex = "rbxassetid://" .. REALM_DECAL_ID

        local songId = REALM_SONG_ID ~= 0 and REALM_SONG_ID or MUSIC_ID
        local oldSong = SoundService:FindFirstChild("C00lRealmSong")
        if oldSong then oldSong:Destroy() end
        if songId ~= 0 then
            local s = Instance.new("Sound")
            s.Name = "C00lRealmSong"
            s.SoundId = "rbxassetid://" .. songId
            s.Looped = true
            s.Volume = 5
            s.Parent = SoundService
            s:Play()
        end

        local oldSky = Lighting:FindFirstChild("C00lRealmSky")
        if oldSky then oldSky:Destroy() end
        local sky = Instance.new("Sky")
        sky.Name = "C00lRealmSky"
        for _, f in ipairs({ "Bk", "Dn", "Ft", "Lf", "Rt", "Up" }) do
            sky["Skybox" .. f] = tex
        end
        sky.Parent = Lighting

        task.spawn(function()
            local count = 0
            for _, part in ipairs(workspace:GetDescendants()) do
                if REALM_DECAL_LIMIT > 0 and count >= REALM_DECAL_LIMIT then break end
                if part:IsA("BasePart") and not Players:GetPlayerFromCharacter(part.Parent) then
                    for _, face in ipairs(FACES) do
                        local d = Instance.new("Decal")
                        d.Name = "C00lRealmDecal"
                        d.Face = face
                        d.Texture = tex
                        d.Parent = part
                    end
                    count += 1
                    if count % 100 == 0 then task.wait() end
                end
            end
        end)

        Lighting.FogStart = 25
        Lighting.FogEnd = 300
        local stopFog = loop(function()
            Lighting.FogColor = Color3.fromRGB(math.random(0, 255), math.random(0, 255), math.random(0, 255))
        end, 0.5)

        if REALM_URL ~= "" and type(loadstring) == "function" then
            task.spawn(function()
                local okGet, src = pcall(function() return game:HttpGet(REALM_URL, true) end)
                if okGet and type(src) == "string" and src ~= "" then
                    local chunk = loadstring(src)
                    if chunk then pcall(chunk) end
                end
            end)
        end

        return function()
            stopFog()
            local snd = SoundService:FindFirstChild("C00lRealmSong")
            if snd then snd:Destroy() end
            local sk = Lighting:FindFirstChild("C00lRealmSky")
            if sk then sk:Destroy() end
            for _, d in ipairs(workspace:GetDescendants()) do
                if d.Name == "C00lRealmDecal" then d:Destroy() end
            end
        end
    end,
    off = function()
        Lighting.FogStart = saved.FogStart
        Lighting.FogEnd = saved.FogEnd
        Lighting.FogColor = saved.FogColor
    end,
}

actions["Skybox"] = {
    on = function()
        local sky = Instance.new("Sky")
        sky.Name = "C00lSky"
        for _, f in ipairs({ "Bk", "Dn", "Ft", "Lf", "Rt", "Up" }) do
            sky["Skybox" .. f] = TEXTURE
        end
        sky.Parent = Lighting
    end,
    off = function()
        local sky = Lighting:FindFirstChild("C00lSky")
        if sky then sky:Destroy() end
    end,
}

actions["Decal Spam"] = {
    on = function()
        for _, part in ipairs(workspace:GetDescendants()) do
            if part:IsA("BasePart") and not Players:GetPlayerFromCharacter(part.Parent) then
                for _, face in ipairs(FACES) do
                    local d = Instance.new("Decal")
                    d.Name = "C00lDecal"
                    d.Face = face
                    d.Texture = TEXTURE
                    d.Parent = part
                end
            end
        end
    end,
    off = function()
        for _, d in ipairs(workspace:GetDescendants()) do
            if d.Name == "C00lDecal" then d:Destroy() end
        end
    end,
}

actions["Music"] = {
    on = function()
        local s = Instance.new("Sound")
        s.Name = "C00lMusic"
        s.SoundId = "rbxassetid://" .. MUSIC_ID
        s.Looped = true
        s.Volume = 1
        s.Parent = SoundService
        s:Play()
    end,
    off = function()
        local s = SoundService:FindFirstChild("C00lMusic")
        if s then s:Destroy() end
    end,
}

actions["Disco"] = {
    on = function()
        return loop(function()
            local c = Color3.fromHSV(math.random(), 1, 1)
            Lighting.Ambient = c
            Lighting.OutdoorAmbient = c
        end, 0.25)
    end,
    off = function()
        Lighting.Ambient = saved.Ambient
        Lighting.OutdoorAmbient = saved.OutdoorAmbient
    end,
}

actions["Red Sky"] = {
    on = function()
        Lighting.Ambient = RED
        Lighting.OutdoorAmbient = RED
    end,
    off = function()
        Lighting.Ambient = saved.Ambient
        Lighting.OutdoorAmbient = saved.OutdoorAmbient
    end,
}

actions["Fog"] = {
    on = function()
        Lighting.FogColor = Color3.new(0, 0, 0)
        Lighting.FogEnd = 60
    end,
    off = function()
        Lighting.FogColor = saved.FogColor
        Lighting.FogEnd = saved.FogEnd
    end,
}

actions["Night"] = {
    on = function() Lighting.ClockTime = 0 end,
    off = function() Lighting.ClockTime = saved.ClockTime end,
}

actions["Fullbright"] = {
    on = function()
        Lighting.Brightness = 3
        Lighting.ClockTime = 14
        Lighting.OutdoorAmbient = Color3.new(1, 1, 1)
    end,
    off = function()
        Lighting.Brightness = saved.Brightness
        Lighting.ClockTime = saved.ClockTime
        Lighting.OutdoorAmbient = saved.OutdoorAmbient
    end,
}

for name, class in pairs({ Fire = "Fire", Sparkles = "Sparkles", Smoke = "Smoke" }) do
    actions[name] = {
        on = function() attach(class, "C00l" .. class) end,
        off = function() detach("C00l" .. class) end,
    }
end

actions["Particles"] = {
    on = function()
        attach("ParticleEmitter", "C00lParticles", {
            Texture = TEXTURE, Rate = 30, Speed = NumberRange.new(10),
            SpreadAngle = Vector2.new(180, 180), Lifetime = NumberRange.new(2),
        })
    end,
    off = function() detach("C00lParticles") end,
}

actions["Speed"] = {
    on = function() local _, h = character() if h then h.WalkSpeed = 60 end end,
    off = function() local _, h = character() if h then h.WalkSpeed = 16 end end,
}

actions["High Jump"] = {
    on = function()
        local _, h = character()
        if h then h.UseJumpPower = true h.JumpPower = 120 end
    end,
    off = function() local _, h = character() if h then h.JumpPower = 50 end end,
}

actions["Highlight"] = {
    on = function()
        local char = character()
        if not char then return end
        local hl = Instance.new("Highlight")
        hl.Name = "C00lLocalHighlight"
        hl.FillColor = RED
        hl.OutlineColor = Color3.new(0, 0, 0)
        hl.Parent = char
    end,
    off = function()
        local char = character()
        local hl = char and char:FindFirstChild("C00lLocalHighlight")
        if hl then hl:Destroy() end
    end,
}

actions["Spin"] = {
    on = function()
        attach("BodyAngularVelocity", "C00lSpin", {
            AngularVelocity = Vector3.new(0, 20, 0),
            MaxTorque = Vector3.new(0, math.huge, 0),
        })
    end,
    off = function() detach("C00lSpin") end,
}

actions["Big Head"] = {
    on = function()
        local char = character()
        local head = char and char:FindFirstChild("Head")
        if head then head.Size = head.Size * 3 end
    end,
    off = function()
        local char = character()
        local head = char and char:FindFirstChild("Head")
        if head then head.Size = head.Size / 3 end
    end,
}

local function setVisible(transparency)
    local char = character()
    if not char then return end
    for _, p in ipairs(char:GetDescendants()) do
        if (p:IsA("BasePart") and p.Name ~= "HumanoidRootPart") or p:IsA("Decal") then
            p.LocalTransparencyModifier = transparency
        end
    end
end

actions["Invisible"] = {
    on = function()
        return loop(function() setVisible(0.8) end, 0.1)
    end,
    off = function() setVisible(0) end,
}

actions["Rainbow"] = {
    on = function()
        return loop(function()
            local c = Color3.fromHSV(tick() % 5 / 5, 1, 1)
            for _, s in ipairs(panel:GetDescendants()) do
                if s:IsA("UIStroke") then s.Color = c end
            end
        end, 0.05)
    end,
    off = function()
        for _, page in ipairs(pages:GetChildren()) do
            for _, b in ipairs(page:GetChildren()) do
                local s = b:IsA("TextButton") and b:FindFirstChild("Stroke")
                if s then s.Color = active[b.Name] and ACCENT or EDGE end
            end
        end
        local panelStroke = panel:FindFirstChild("PanelStroke")
        if panelStroke then panelStroke.Color = EDGE end
    end,
}

actions["Gravity"] = {
    on = function() workspace.Gravity = 50 end,
    off = function() workspace.Gravity = saved.Gravity end,
}

actions["Fov"] = {
    on = function() camera.FieldOfView = 120 end,
    off = function() camera.FieldOfView = saved.Fov end,
}

actions["Blood"] = {
    on = function()
        local cc = Instance.new("ColorCorrectionEffect")
        cc.Name = "C00lBlood"
        cc.TintColor = Color3.fromRGB(255, 70, 70)
        cc.Saturation = 0.35
        cc.Brightness = -0.05
        cc.Parent = Lighting
    end,
    off = function()
        local cc = Lighting:FindFirstChild("C00lBlood")
        if cc then cc:Destroy() end
    end,
}

actions["Flames"] = {
    on = function()
        local count = 0
        for _, part in ipairs(workspace:GetDescendants()) do
            if count >= 60 then break end
            if part:IsA("BasePart") and not Players:GetPlayerFromCharacter(part.Parent)
                and not part:FindFirstChild("C00lFlame") then
                local f = Instance.new("Fire")
                f.Name = "C00lFlame"
                f.Heat = 0
                f.Size = 5
                f.Parent = part
                count += 1
            end
        end
    end,
    off = function()
        for _, f in ipairs(workspace:GetDescendants()) do
            if f.Name == "C00lFlame" then f:Destroy() end
        end
    end,
}

actions["Trail"] = {
    on = function()
        local _, _, root = character()
        if not root then return end
        local a0 = Instance.new("Attachment")
        a0.Name = "C00lTrailA0"
        a0.Position = Vector3.new(0, 1, 0)
        a0.Parent = root
        local a1 = Instance.new("Attachment")
        a1.Name = "C00lTrailA1"
        a1.Position = Vector3.new(0, -1, 0)
        a1.Parent = root
        local trail = Instance.new("Trail")
        trail.Name = "C00lTrail"
        trail.Attachment0 = a0
        trail.Attachment1 = a1
        trail.Lifetime = 1
        trail.Color = ColorSequence.new(RED, Color3.fromRGB(255, 160, 0))
        trail.Parent = root
    end,
    off = function()
        local _, _, root = character()
        for _, n in ipairs({ "C00lTrail", "C00lTrailA0", "C00lTrailA1" }) do
            local o = root and root:FindFirstChild(n)
            if o then o:Destroy() end
        end
    end,
}

actions["Freeze"] = {
    on = function()
        local _, _, root = character()
        if root then root.Anchored = true end
    end,
    off = function()
        local _, _, root = character()
        if root then root.Anchored = false end
    end,
}

local unanchored = {}
actions["Unanchor All"] = {
    on = function()
        for _, part in ipairs(workspace:GetDescendants()) do
            if #unanchored >= 150 then break end
            if part:IsA("BasePart") and part.Anchored
                and not Players:GetPlayerFromCharacter(part.Parent) then
                unanchored[#unanchored + 1] = { part = part, cframe = part.CFrame }
                part.Anchored = false
            end
        end
    end,
    off = function()
        for _, item in ipairs(unanchored) do
            local part = item.part
            if part and part.Parent then
                part.AssemblyLinearVelocity = Vector3.zero
                part.AssemblyAngularVelocity = Vector3.zero
                part.CFrame = item.cframe
                part.Anchored = true
            end
        end
        table.clear(unanchored)
    end,
}

-- one-shot buttons
local oneShots = {}

oneShots["Reset"] = function()
    local _, h = character()
    if h then h.Health = 0 end
end

oneShots["Scream"] = function()
    local s = Instance.new("Sound")
    s.Name = "C00lScream"
    s.SoundId = "rbxassetid://" .. SCREAM_ID
    s.Volume = 1
    s.Parent = SoundService
    s:Play()
    s.Ended:Connect(function() s:Destroy() end)
    task.delay(10, function() if s then s:Destroy() end end)
end

oneShots["Jumpscare"] = function()
    local js = Instance.new("ImageLabel")
    js.Name = "Jumpscare"
    js.BackgroundColor3 = Color3.new(0, 0, 0)
    js.BorderSizePixel = 0
    js.Size = UDim2.fromScale(1, 1)
    js.Image = TEXTURE
    js.ScaleType = Enum.ScaleType.Fit
    js.ZIndex = 999
    js.Parent = gui
    tween(js, 0.15, { ImageTransparency = 0 })
    task.delay(1.1, function()
        tween(js, 0.25, { ImageTransparency = 1, BackgroundTransparency = 1 })
        task.delay(0.3, function() if js then js:Destroy() end end)
    end)
end

oneShots["Thunder"] = function()
    local original = Lighting.Brightness
    task.spawn(function()
        for _ = 1, 2 do
            Lighting.Brightness = 5
            task.wait(0.07)
            Lighting.Brightness = original
            task.wait(0.12)
        end
    end)
    local s = Instance.new("Sound")
    s.Name = "C00lThunder"
    s.SoundId = "rbxassetid://" .. THUNDER_ID
    s.Volume = 1
    s.Parent = SoundService
    s:Play()
    s.Ended:Connect(function() s:Destroy() end)
    task.delay(8, function() if s then s:Destroy() end end)
end

oneShots["Confetti"] = function()
    local _, _, root = character()
    if not root then return end
    local e = Instance.new("ParticleEmitter")
    e.Name = "C00lConfetti"
    e.Texture = "rbxasset://textures/particles/sparkles_main.dds"
    e.Color = ColorSequence.new({
        ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 60, 60)),
        ColorSequenceKeypoint.new(0.5, Color3.fromRGB(60, 160, 255)),
        ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 220, 60)),
    })
    e.Lifetime = NumberRange.new(1.5, 2.5)
    e.Speed = NumberRange.new(16, 24)
    e.SpreadAngle = Vector2.new(180, 180)
    e.Rate = 0
    e.Parent = root
    e:Emit(90)
    task.delay(3, function() if e then e:Destroy() end end)
end

oneShots["Fireworks"] = function()
    local _, _, root = character()
    if not root then return end
    local color = Color3.fromHSV(math.random(), 1, 1)
    local p = Instance.new("Part")
    p.Name = "C00lFirework"
    p.Shape = Enum.PartType.Ball
    p.Size = Vector3.new(1, 1, 1)
    p.Color = color
    p.Material = Enum.Material.Neon
    p.CanCollide = false
    p.CFrame = root.CFrame + Vector3.new(0, 3, 0)
    p.Parent = workspace
    local bv = Instance.new("BodyVelocity")
    bv.MaxForce = Vector3.new(0, math.huge, 0)
    bv.Velocity = Vector3.new(0, 55, 0)
    bv.Parent = p
    task.delay(0.8, function()
        if not p or not p.Parent then return end
        bv:Destroy()
        local e = Instance.new("ParticleEmitter")
        e.Texture = "rbxasset://textures/particles/sparkles_main.dds"
        e.Color = ColorSequence.new(color)
        e.Lifetime = NumberRange.new(1, 1.6)
        e.Speed = NumberRange.new(26, 34)
        e.SpreadAngle = Vector2.new(180, 180)
        e.Rate = 0
        e.Parent = p
        e:Emit(140)
        p.Transparency = 1
        task.delay(2, function() if p then p:Destroy() end end)
    end)
end

oneShots["Sit"] = function()
    local _, h = character()
    if h then h.Sit = true end
end

oneShots["Teleport Spawn"] = function()
    local _, _, root = character()
    if not root then return end
    local dest
    for _, v in ipairs(workspace:GetDescendants()) do
        if v:IsA("SpawnLocation") then dest = v break end
    end
    if dest then root.CFrame = dest.CFrame + Vector3.new(0, 5, 0) end
end

local function styleButton(b, on)
    local s = b:FindFirstChild("Stroke")
    tween(b, 0.2, { BackgroundColor3 = on and SURFACE_ON or SURFACE,
        BackgroundTransparency = on and 0.1 or 0.25 })
    tween(b, 0.2, { TextColor3 = on and Color3.fromRGB(255, 255, 255) or TEXT })
    if s then
        tween(s, 0.2, { Color = on and ACCENT or EDGE,
            Thickness = on and 1.6 or 1, Transparency = on and 0 or 0.72 })
    end
end

local function setActive(button, on)
    active[button.Name] = on or nil
    for _, page in ipairs(pages:GetChildren()) do
        local b = page:FindFirstChild(button.Name)
        if b then styleButton(b, on) end
    end
end

local function toggle(button)
    local name = button.Name
    local action = actions[name]
    if not action then return end

    if active[name] then
        if stoppers[name] then stoppers[name]() stoppers[name] = nil end
        action.off()
        setActive(button, false)
    else
        stoppers[name] = action.on()
        setActive(button, true)
    end
end

oneShots["Clear All"] = function()
    for name in pairs(active) do
        for _, page in ipairs(pages:GetChildren()) do
            local b = page:FindFirstChild(name)
            if b then toggle(b) break end
        end
    end
    local song = SoundService:FindFirstChild("C00lRealmSong")
    if song then song:Destroy() end
end

local CHARACTER_BOUND = {
    Fire = true, Sparkles = true, Smoke = true, Particles = true, Speed = true,
    ["High Jump"] = true, Highlight = true, Spin = true, ["Big Head"] = true,
    Trail = true, Freeze = true,
}

player.CharacterAdded:Connect(function()
    for name in pairs(CHARACTER_BOUND) do
        if active[name] then
            for _, page in ipairs(pages:GetChildren()) do
                local b = page:FindFirstChild(name)
                if b then setActive(b, false) end
            end
        end
    end
    if active.Invisible then
        stoppers.Invisible()
        stoppers.Invisible = actions.Invisible.on()
    end
end)

for _, page in ipairs(pages:GetChildren()) do
    for _, b in ipairs(page:GetChildren()) do
        if b:IsA("TextButton") then
            local sc = b:FindFirstChild("Scale")
            b.MouseEnter:Connect(function()
                if not active[b.Name] then
                    tween(b, 0.15, { BackgroundColor3 = SURFACE_HI, BackgroundTransparency = 0.12 })
                end
            end)
            b.MouseLeave:Connect(function()
                styleButton(b, active[b.Name])
                if sc then tween(sc, 0.15, { Scale = 1 }) end
            end)
            b.MouseButton1Down:Connect(function()
                if sc then tween(sc, 0.08, { Scale = 0.95 }) end
            end)
            b.MouseButton1Up:Connect(function()
                if sc then tween(sc, 0.2, { Scale = 1 }, Enum.EasingStyle.Back) end
            end)
            b.MouseButton1Click:Connect(function()
                if oneShots[b.Name] then
                    oneShots[b.Name]()
                else
                    toggle(b)
                end
            end)
        end
    end
end

-- TABS
local pageList, base = {}, {}
for _, page in ipairs(pages:GetChildren()) do
    local idx = tonumber(page.Name:match("%d+"))
    pageList[idx] = page
    base[page] = page.Position
end

local tabButtons = {}
for _, t in ipairs(tabBar:GetChildren()) do
    if t:IsA("TextButton") then tabButtons[tonumber(t.Name:match("%d+"))] = t end
end

local current = 0
local function showTab(i, instant)
    i = (i - 1) % #pageList + 1
    if i == current then return end
    local previous = current
    current = i

    for n, t in ipairs(tabButtons) do
        tween(t, 0.2, { TextColor3 = n == i and TEXT or MUTED })
    end

    local target = tabButtons[i]
    tween(indicator, instant and 0 or 0.28, {
        Position = UDim2.new(0, target.Position.X.Offset, 0, 0),
        Size = UDim2.new(0, target.AbsoluteSize.X, 1, 0),
    })

    for n, page in ipairs(pageList) do
        if n == i then
            local dir = (previous ~= 0 and n < previous) and -1 or 1
            page.Visible = true
            page.Position = base[page] + UDim2.fromOffset(dir * 26, 0)
            page.GroupTransparency = 1
            tween(page, 0.3, { Position = base[page], GroupTransparency = 0 })
        elseif page.Visible then
            local dir = (n < i) and -1 or 1
            tween(page, 0.2, { Position = base[page] + UDim2.fromOffset(dir * 26, 0), GroupTransparency = 1 })
            task.delay(0.2, function() if current ~= n then page.Visible = false end end)
        end
    end
end

for n, t in ipairs(tabButtons) do
    t.MouseButton1Click:Connect(function() showTab(n) end)
end

task.defer(function()
    local first = tabButtons[1]
    indicator.Position = UDim2.new(0, first.Position.X.Offset, 0, 0)
    indicator.Size = UDim2.new(0, first.AbsoluteSize.X, 1, 0)
    showTab(1, true)
end)

-- CLOSE
titleBar:WaitForChild("Close").MouseButton1Click:Connect(function()
    tween(panel, 0.2, { GroupTransparency = 1 })
    tween(panelScale, 0.2, { Scale = 0.9 }, Enum.EasingStyle.Quad)
    tween(shadow, 0.2, { ImageTransparency = 1 })
    task.delay(0.22, function()
        oneShots["Clear All"]()
        gui:Destroy()
    end)
end)

-- ENTRANCE
panel.GroupTransparency = 1
panelScale.Scale = 0.9
shadow.ImageTransparency = 1
tween(panel, 0.32, { GroupTransparency = 0 })
tween(panelScale, 0.45, { Scale = 1 }, Enum.EasingStyle.Back)
tween(shadow, 0.4, { ImageTransparency = 0.5 })

-- DRAG
local dragging, dragStart, startPos, targetPos, moveConn

local function shadowTo(pos)
    shadow.Position = UDim2.new(pos.X.Scale, pos.X.Offset - 18, pos.Y.Scale, pos.Y.Offset - 18)
end

titleBar.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
        dragging = true
        dragStart = input.Position
        startPos = panel.Position
        targetPos = panel.Position
        tween(panelScale, 0.18, { Scale = 1.03 }, Enum.EasingStyle.Back)
        tween(shadow, 0.18, { ImageTransparency = 0.3 })
        if moveConn then moveConn:Disconnect() end
        moveConn = RunService.RenderStepped:Connect(function(dt)
            panel.Position = panel.Position:Lerp(targetPos, math.min(dt * 16, 1))
            shadowTo(panel.Position)
            if not dragging then
                local p = panel.Position
                if math.abs(p.X.Offset - targetPos.X.Offset) < 0.5
                    and math.abs(p.Y.Offset - targetPos.Y.Offset) < 0.5 then
                    panel.Position = targetPos
                    shadowTo(targetPos)
                    moveConn:Disconnect()
                    moveConn = nil
                end
            end
        end)
        input.Changed:Connect(function()
            if input.UserInputState == Enum.UserInputState.End then
                dragging = false
                tween(panelScale, 0.3, { Scale = 1 }, Enum.EasingStyle.Back)
                tween(shadow, 0.25, { ImageTransparency = 0.5 })
            end
        end)
    end
end)

UserInputService.InputChanged:Connect(function(input)
    if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
        or input.UserInputType == Enum.UserInputType.Touch) then
        local delta = input.Position - dragStart
        targetPos = UDim2.new(startPos.X.Scale, startPos.X.Offset + delta.X,
            startPos.Y.Scale, startPos.Y.Offset + delta.Y)
    end
end)

-- TUTORIAL
local tutorial = panel:WaitForChild("Tutorial")
local gotIt = tutorial:WaitForChild("TScroll"):WaitForChild("GotIt")
local help = titleBar:WaitForChild("Help")

local function showTutorial()
    tutorial.Visible = true
    tutorial.GroupTransparency = 1
    tween(tutorial, 0.25, { GroupTransparency = 0 })
end
local function hideTutorial()
    tween(tutorial, 0.22, { GroupTransparency = 1 })
    task.delay(0.24, function() tutorial.Visible = false end)
end
gotIt.MouseButton1Click:Connect(hideTutorial)
help.MouseButton1Click:Connect(showTutorial)
