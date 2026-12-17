-- ============================================================================
--  PHANTOM BALL HUB  —  Rayfield Gen 2
--
--  Autoparry, visualizer and FX-clean for Phantom Ball (GameId 4538598064),
--  rendered in Rayfield Gen 2 (https://sirius.menu/gen2).
--
--  Parry path is the game's OWN live ability instance:
--      require(ReplicatedStorage.TS.ClientAbilities).Get(1):Deflect()
--  This fires the real, correctly-formed deflect buffer through the real
--  remote and respects the game's cooldown — it survives updates to the
--  buffer layout, unlike hand-built payloads. A buffer-remote fallback is
--  kept for the rare case the ability instance is unavailable.
--
--  Ball state is read from the server-authoritative replicator:
--      ReplicatedStorage.TS.BallReplicator.BallReplicator.syncData
--  (Speed, ForcedDirection, TargetPlayerID). The GameBall part is NOT
--  physics-driven, so AssemblyLinearVelocity is 0 — velocity is derived
--  from Speed * ForcedDirection, with a positional finite-difference fallback.
-- ============================================================================

--// ═════════════════════════════  COMPAT  ════════════════════════════
local function getService(name)
    local ok, svc = pcall(function() return game:GetService(name) end)
    if ok and svc then
        if type(cloneref) == "function" then
            local ok2, r = pcall(cloneref, svc)
            if ok2 and r then return r end
        end
        return svc
    end
    return nil
end

local Players           = getService("Players")
local ReplicatedStorage = getService("ReplicatedStorage")
local RunService        = getService("RunService")
local UserInputService  = getService("UserInputService")
local StarterGui        = getService("StarterGui")
local Stats             = getService("Stats")
local Workspace         = workspace

local LocalPlayer = Players and Players.LocalPlayer
if not LocalPlayer then return end

-- httpGet across executors (for Rayfield only)
local Compat = {}
function Compat.httpGet(url)
    local attempts = {
        function() return game:HttpGet(url) end,
        function() return (syn and syn.request and syn.request({ Url = url }).Body) end,
        function() return (request and request({ Url = url }).Body) end,
        function() return (http and http.request and http.request({ Url = url }).Body) end,
    }
    for _, fn in ipairs(attempts) do
        local ok, body = pcall(fn)
        if ok and type(body) == "string" and #body > 0 then return body end
    end
    return nil
end

--// ═════════════════════════════  GUARD  ═════════════════════════════
-- Single-instance: clean up a previous load before starting a new one.
local gEnv = (type(getgenv) == "function") and getgenv() or _G
if type(gEnv.__PhantomHub_Unload) == "function" then
    pcall(gEnv.__PhantomHub_Unload)
end

if game.GameId ~= 4538598064 then
    pcall(function()
        StarterGui:SetCore("SendNotification", {
            Title = "Phantom Ball Hub", Text = "Wrong game — this hub is for Phantom Ball.", Duration = 6 })
    end)
    return
end

--// ═════════════════════════════  CONFIG  ════════════════════════════
local Config = {
    AutoParry      = false,  -- master autoparry toggle
    LeadMs         = 45,     -- extra lead on top of ping before the ball reaches range (ms)
    PingComp       = true,   -- add measured ping to the lead (press travel time)
    MaxDistance    = 90,     -- outer safety cap; never press on a ball farther than this
    MinSpeed       = 5,      -- ignore a near-stationary ball (studs/s)
    MinGap         = 0.80,   -- min seconds between deflect presses (= the ~1s deflect cooldown)
    TargetOnly     = true,   -- only parry when the ball is targeting us
    Visualizer     = true,   -- render the range ring
    FXClean        = false,  -- strip ballhit / slash effects
    ToggleKey      = "X",    -- keyboard toggle for autoparry
    -- auto curve: aim your deflect at an enemy instead of straight ahead
    AutoCurve      = false,
    CurveTarget    = "Nearest",   -- Nearest | Lowest HP | Random
    -- local ball skin (client-side appearance; only you see it)
    BallSkinOn     = false,
    BallColorName  = "Pink",      -- preset name, see BALL_PRESETS
    BallRainbow    = false,
    BallNeon       = true,
    -- auto farm
    AntiAFK        = false,   -- block the idle kick so farming runs unattended
    AutoFarm       = false,   -- convenience: autoparry + anti-afk together
}

-- restore saved config if present
local SAVE_FILE = "PhantomBall/config.json"
do
    local HttpService = getService("HttpService")
    if HttpService and type(readfile) == "function" and type(isfile) == "function" then
        pcall(function()
            if isfile(SAVE_FILE) then
                local data = HttpService:JSONDecode(readfile(SAVE_FILE))
                if type(data) == "table" then
                    for k, v in pairs(data) do
                        if Config[k] ~= nil and type(v) == type(Config[k]) then Config[k] = v end
                    end
                end
            end
        end)
    end
end

-- expose for live tuning / headless control
pcall(function() gEnv.__PhantomHub_Config = Config end)

-- resolve the toggle keycode once, safely (bad config value falls back to X)
local ToggleKeyCode = Enum.KeyCode.X
pcall(function() ToggleKeyCode = Enum.KeyCode[Config.ToggleKey] or Enum.KeyCode.X end)

local function saveConfig()
    local HttpService = getService("HttpService")
    if not (HttpService and type(writefile) == "function") then return end
    pcall(function()
        if type(makefolder) == "function" and type(isfolder) == "function" and not isfolder("PhantomBall") then
            makefolder("PhantomBall")
        end
        writefile(SAVE_FILE, HttpService:JSONEncode(Config))
    end)
end

--// ══════════════════════════════  MAID  ═════════════════════════════
local Maid = { conns = {}, insts = {} }
function Maid:conn(c) if c then self.conns[#self.conns + 1] = c end return c end
function Maid:inst(o) if o then self.insts[#self.insts + 1] = o end return o end
function Maid:clean()
    for _, c in ipairs(self.conns) do pcall(function() c:Disconnect() end) end
    for _, o in ipairs(self.insts) do pcall(function() o:Destroy() end) end
    self.conns, self.insts = {}, {}
end

--// ═══════════════════════  GAME REFERENCES  ═════════════════════════
local function req(inst)
    if typeof(inst) == "Instance" and inst:IsA("ModuleScript") then
        local ok, r = pcall(require, inst)
        if ok then return r end
    end
    return nil
end

local refs = {}  -- cached game references, refreshed on demand

local function resolveRefs()
    local TS = ReplicatedStorage:FindFirstChild("TS")
    refs.TS = TS
    if not TS then return end

    if not (refs.GameInfo) then
        local m = req(TS:FindFirstChild("GameInfo"))
        refs.GameInfo = (type(m) == "table" and m.GameInfo) or nil
    end
    if not (refs.BallReplicator) then
        local bf = TS:FindFirstChild("BallReplicator")
        local m = req(bf and bf:FindFirstChild("BallReplicator"))
        refs.BallReplicator = (type(m) == "table" and m.BallReplicator) or nil
    end
    if not (refs.ClientAbilities) then
        refs.ClientAbilities = req(TS:FindFirstChild("ClientAbilities"))
    end
end
resolveRefs()

-- The live Deflect ability instance (ClientAbilities.Get(1)); cached and
-- re-fetched if it ever becomes stale.
local function getDeflectAbility()
    if refs.Deflect and type(refs.Deflect.Deflect) == "function" then
        -- validate it is still bound to us
        local okOwner = pcall(function() return refs.Deflect.Owner end)
        if okOwner and refs.Deflect.Owner == LocalPlayer then return refs.Deflect end
    end
    resolveRefs()
    local CA = refs.ClientAbilities
    if type(CA) == "table" and type(CA.Get) == "function" then
        local ok, inst = pcall(function() return CA.Get(1) end)
        if ok and type(inst) == "table" and type(inst.Deflect) == "function" then
            refs.Deflect = inst
            return inst
        end
    end
    return nil
end

-- The live deflect range (~8.5 studs). Passives/abilities can widen it, so read
-- it live rather than hard-coding; fall back to the observed 8.5.
local function getDeflectRange()
    local ab = refs.Deflect or getDeflectAbility()
    if ab then
        local r = rawget(ab, "DeflectDistance") or rawget(ab, "BaseDistance")
        if type(r) == "number" and r > 0 then return r end
    end
    return 8.5
end

-- Buffer-remote fallback deflect (used only if the ability instance is gone).
local function fallbackDeflect()
    local Remotes = ReplicatedStorage:FindFirstChild("Remotes")
    local did
    local g = (type(getgenv) == "function" and getgenv()) or _G
    if typeof(g.did) == "Instance" then did = g.did end
    if not did and Remotes then
        did = Remotes:FindFirstChild("pr_" .. tostring(LocalPlayer.UserId)) or Remotes:FindFirstChild("ReqDef")
    end
    if typeof(did) ~= "Instance" or type(did.FireServer) ~= "function" then return false end
    local payload
    if type(buffer) == "table" and type(buffer.fromstring) == "function" then
        payload = buffer.fromstring("\1")
    end
    if not payload then return false end
    return pcall(function() did:FireServer(payload) end)
end

-- ── AUTO CURVE ──────────────────────────────────────────────────────
-- The game builds the deflect direction from CurrentCamera.LookVector, so to
-- curve the ball at an enemy we briefly aim the camera at them around the press
-- and restore it. Returns the target's world position, or nil.
local function getCurveTargetPos()
    local ch = LocalPlayer.Character
    local myHrp = ch and ch:FindFirstChild("HumanoidRootPart")
    if not myHrp then return nil end
    local mode = Config.CurveTarget
    local living = {}
    for _, p in ipairs(Players:GetPlayers()) do
        if p ~= LocalPlayer then
            local c = p.Character
            local hrp = c and c:FindFirstChild("HumanoidRootPart")
            local hum = c and c:FindFirstChildOfClass("Humanoid")
            if hrp and hum and hum.Health > 0 then
                living[#living + 1] = { hrp = hrp, hum = hum, dist = (hrp.Position - myHrp.Position).Magnitude }
            end
        end
    end
    if #living == 0 then return nil end
    if mode == "Random" then return living[math.random(#living)].hrp.Position end
    local best
    for _, e in ipairs(living) do
        local score = (mode == "Lowest HP") and e.hum.Health or e.dist
        if not best or score < best.score then best = { pos = e.hrp.Position, score = score } end
    end
    return best and best.pos or nil
end

-- Aim the camera at the curve target; returns a restore function (or nil).
local function applyCurveAim()
    if not Config.AutoCurve then return nil end
    local cam = Workspace.CurrentCamera
    if not cam then return nil end
    local tgt = getCurveTargetPos()
    if not tgt then return nil end
    local old = cam.CFrame
    pcall(function() cam.CFrame = CFrame.lookAt(old.Position, tgt) end)
    -- restore shortly after so the game's own camera control resumes; the deflect
    -- packets (sent immediately + ~0.03s later) both read the aimed direction.
    return function()
        task.delay(0.06, function() pcall(function()
            if Workspace.CurrentCamera == cam then cam.CFrame = old end
        end) end)
    end
end

-- Fire one real deflect (with optional curve aim).
local function sendParry()
    local ab = getDeflectAbility()
    local restore = applyCurveAim()
    local ok = false
    if ab then ok = pcall(function() ab:Deflect() end) end
    if restore then restore() end
    if ok then return true end
    return fallbackDeflect()
end

--// ═══════════════════════  BALL / TARGET READ  ══════════════════════
local function getBall()
    local bm = refs.GameInfo and refs.GameInfo.BallModel
    if typeof(bm) == "Instance" and bm.Parent then
        if bm:IsA("BasePart") then return bm end
        if bm.PrimaryPart then return bm.PrimaryPart end
        local p = bm:FindFirstChildWhichIsA("BasePart", true)
        if p then return p end
    end
    local gb = Workspace:FindFirstChild("GameBall")
    if gb and gb:IsA("BasePart") then return gb end
    if not gb then gb = Workspace:FindFirstChild("GameBall", true) end
    if gb then return gb:IsA("BasePart") and gb or gb:FindFirstChildWhichIsA("BasePart", true) end
    return nil
end

local function getSyncData()
    local br = refs.BallReplicator
    if type(br) == "table" and type(br.syncData) == "table" then return br.syncData end
    resolveRefs()
    br = refs.BallReplicator
    return (type(br) == "table" and type(br.syncData) == "table") and br.syncData or nil
end

-- Authoritative velocity: Speed * ForcedDirection; fallback finite-difference.
local lastBallPos, lastBallT, smoothedVel = nil, nil, Vector3.zero
local function getBallVelocity(ball, sd, now)
    if sd and type(sd.Speed) == "number" and typeof(sd.ForcedDirection) == "Vector3" then
        local dir = sd.ForcedDirection
        if dir.Magnitude > 0.05 and sd.Speed > 0.1 then
            smoothedVel = dir.Unit * sd.Speed
            lastBallPos, lastBallT = ball.Position, now
            return smoothedVel
        end
    end
    -- finite difference fallback
    local pos = ball.Position
    if lastBallPos and lastBallT then
        local dt = now - lastBallT
        if dt > 0 then
            local raw = (pos - lastBallPos) / dt
            local a = dt / (0.05 + dt)
            smoothedVel = smoothedVel + (raw - smoothedVel) * a
        end
    end
    lastBallPos, lastBallT = pos, now
    return smoothedVel
end

-- Are we the ball's current target?
local function isTargetingUs()
    local uid = LocalPlayer.UserId
    local sd = getSyncData()
    if sd then
        if sd.TargetPlayerID == uid or sd.HighlightTargetPlayerID == uid then return true end
    end
    local attr = Workspace:GetAttribute("GameBallTarget")
    if attr == uid then return true end
    local br = refs.BallReplicator
    if type(br) == "table" and type(br.IsLocalTarget) == "function" then
        local ok, r = pcall(function() return br:IsLocalTarget() end)
        if ok and r == true then return true end
    end
    local ch = LocalPlayer.Character
    if ch and ch:FindFirstChildOfClass("Highlight") then return true end
    return false
end

local function getPingSeconds()
    if not Stats then return 0.1 end
    local ok, ms = pcall(function() return Stats.Network.ServerStatsItem["Data Ping"]:GetValue() end)
    if ok and type(ms) == "number" then return ms / 1000 end
    return 0.1
end

--// ══════════════════════════  VISUALIZER  ═══════════════════════════
local COLORS = {
    white  = Color3.fromRGB(235, 235, 235),
    red    = Color3.fromRGB(255, 60, 60),
    green  = Color3.fromRGB(70, 255, 130),
    yellow = Color3.fromRGB(255, 205, 70),
    flash  = Color3.fromRGB(0, 120, 255),
}
local ring
local function makeRing()
    if ring and ring.Parent then return ring end
    local p = Instance.new("Part")
    p.Name = "PhantomRing_" .. tostring(math.random(1e5, 1e6))
    p.Anchored, p.CanCollide, p.CanTouch, p.CanQuery, p.CastShadow = true, false, false, false, false
    p.Material = Enum.Material.ForceField
    p.Shape = Enum.PartType.Ball
    p.Color = COLORS.white
    p.Transparency = Config.Visualizer and 0.55 or 1
    p.Size = Vector3.new(10, 10, 10)
    p.Parent = Workspace
    ring = p
    Maid:inst(p)
    return p
end

--// ═══════════════════════════  FX CLEAN  ════════════════════════════
local fxConn
local function fxMatch(inst)
    if not inst or not inst.Parent then return false end
    local n = inst.Name
    if type(n) ~= "string" or n == "" then return false end
    local l = n:lower()
    return l:find("ballhit", 1, true) ~= nil or l:find("slasheffect", 1, true) ~= nil
end
local function startFxClean()
    if fxConn then return end
    for _, d in ipairs(Workspace:GetDescendants()) do
        if Config.FXClean and fxMatch(d) then pcall(function() d:Destroy() end) end
    end
    fxConn = Workspace.DescendantAdded:Connect(function(inst)
        if Config.FXClean and fxMatch(inst) then task.defer(function() pcall(function() inst:Destroy() end) end) end
    end)
    Maid:conn(fxConn)
end

--// ═══════════════════════  BALL SKIN (local) ════════════════════════
-- Client-side ball appearance. The ball's real skin is server-owned, so this
-- recolours/relights the ball only for you — it cannot grant an owned skin to
-- other players. Applied on a loop because GameBall is replaced each round.
local BALL_PRESETS = {
    Pink   = Color3.fromRGB(255, 0, 180),  Red  = Color3.fromRGB(255, 45, 45),
    Green  = Color3.fromRGB(45, 255, 130),  Blue = Color3.fromRGB(45, 140, 255),
    White  = Color3.fromRGB(255, 255, 255), Gold = Color3.fromRGB(255, 200, 45),
    Purple = Color3.fromRGB(170, 60, 255),  Cyan = Color3.fromRGB(0, 230, 255),
    Black  = Color3.fromRGB(10, 10, 10),
}
local BALL_PRESET_NAMES = { "Pink","Red","Green","Blue","White","Gold","Purple","Cyan","Black" }

local skinLoopStarted = false
local function startSkinLoop()
    if skinLoopStarted then return end
    skinLoopStarted = true
    task.spawn(function()
        local hue = 0
        while not dead do
            task.wait(0.08)
            if Config.BallSkinOn then
                local ball = getBall()
                if ball then
                    pcall(function()
                        if Config.BallRainbow then
                            hue = (hue + 0.015) % 1
                            ball.Color = Color3.fromHSV(hue, 1, 1)
                        else
                            ball.Color = BALL_PRESETS[Config.BallColorName] or BALL_PRESETS.Pink
                        end
                        ball.Material = Config.BallNeon and Enum.Material.Neon or Enum.Material.SmoothPlastic
                    end)
                end
            end
        end
    end)
end

--// ═══════════════════════════  ANTI-AFK  ════════════════════════════
local afkConn
local function startAntiAFK()
    if afkConn then return end
    local okV, VU = pcall(function() return game:GetService("VirtualUser") end)
    if not (okV and VU) then return end
    afkConn = LocalPlayer.Idled:Connect(function()
        if not Config.AntiAFK then return end
        pcall(function() VU:CaptureController() end)
        pcall(function() VU:ClickButton2(Vector2.new()) end)
    end)
    Maid:conn(afkConn)
end

--// ══════════════════════════  CORE LOOP  ════════════════════════════
local dead = false
local lastFire = 0
local status = { targeting = false, speed = 0, dist = math.huge, lastParry = 0, parries = 0 }

local function stepSignal()
    return RunService and (RunService.PreSimulation or RunService.Heartbeat)
end

local mainConn
local function startLoop()
    if mainConn then return end
    local sig = stepSignal()
    if not sig then return end
    mainConn = sig:Connect(function()
        if dead then return end
        local ch = LocalPlayer.Character
        local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
        local hum = ch and ch:FindFirstChildOfClass("Humanoid")
        if not (hrp and hum and hum.Health > 0) then
            if ring then ring.Transparency = 1 end
            status.dist = math.huge; status.targeting = false
            return
        end

        local ball = getBall()
        if not ball then
            if ring and ring.Parent then
                ring.Color = Config.AutoParry and COLORS.red or COLORS.white
                ring.CFrame = CFrame.new(hrp.Position)
            end
            status.dist = math.huge; status.speed = 0; status.targeting = false
            return
        end

        local now = os.clock()
        local sd = getSyncData()
        local vel = getBallVelocity(ball, sd, now)
        local speed = vel.Magnitude
        local off = hrp.Position - ball.Position
        local dist = off.Magnitude
        local targeting = isTargetingUs()

        status.speed = speed
        status.dist = dist
        status.targeting = targeting

        -- visual ring radius scales with speed
        local rad = math.clamp(speed * 0.30 + 7, 9, 95)
        if ring and ring.Parent then
            ring.Size = Vector3.new(rad * 2, rad * 2, rad * 2)
            ring.CFrame = CFrame.new(hrp.Position)
        end

        -- closing speed toward us (positive = approaching)
        local closing = 0
        if dist > 0 and speed > 0.01 then
            closing = vel:Dot(-off.Unit)  -- component of ball velocity toward us
        end

        -- Time until the ball enters the REAL deflect range (~8.5 studs), not the
        -- player centre. We press as the ball is about to be in range — pressing
        -- any earlier just burns the ~1s deflect cooldown on an out-of-range ball.
        local deflectRange = getDeflectRange()
        local reach = dist - deflectRange
        local tToRange = math.huge
        if closing > 1 then tToRange = math.max(reach, 0) / closing end

        -- Lead = press travel time (ping) + a small margin. That is how far ahead
        -- of the ball entering range we must send the press for it to arrive in time.
        local lead = (Config.PingComp and getPingSeconds() or 0) + (Config.LeadMs / 1000)

        local gateTarget = (not Config.TargetOnly) or targeting
        local canParry =
            Config.AutoParry
            and gateTarget
            and speed >= Config.MinSpeed
            and closing > 0
            and dist <= Config.MaxDistance
            and tToRange <= lead

        -- ring color feedback
        if ring and ring.Parent and Config.Visualizer then
            if now - status.lastParry <= 0.12 then
                ring.Color = COLORS.flash
            elseif not targeting then
                ring.Color = COLORS.white
            elseif dist <= rad then
                ring.Color = COLORS.green
            else
                ring.Color = COLORS.yellow
            end
        end

        if canParry and (now - lastFire) >= Config.MinGap then
            lastFire = now
            status.lastParry = now
            status.parries = status.parries + 1
            task.defer(sendParry)
        end
    end)
    Maid:conn(mainConn)
end

--// ══════════════════════════  UNLOAD  ═══════════════════════════════
local WindowRef
local function Unload()
    if dead then return end
    dead = true
    Config.AutoParry = false
    Maid:clean()
    ring = nil
    pcall(saveConfig)
    if WindowRef then pcall(function() WindowRef:Destroy() end) end
    if type(getgenv) == "function" then
        local g = getgenv(); g.__PhantomHub_Loaded = nil; g.__PhantomHub_Unload = nil
    end
    pcall(function()
        StarterGui:SetCore("SendNotification", { Title = "Phantom Ball Hub", Text = "Unloaded.", Duration = 3 })
    end)
end
gEnv.__PhantomHub_Unload = Unload
gEnv.__PhantomHub_Loaded = true

--// ═══════════════════════════  KEYBIND  ═════════════════════════════
if UserInputService then
    Maid:conn(UserInputService.InputBegan:Connect(function(inp, gpe)
        if gpe or dead then return end
        if inp.KeyCode == ToggleKeyCode then
            Config.AutoParry = not Config.AutoParry
            if _G.__Phantom_SyncUI then _G.__Phantom_SyncUI() end
            saveConfig()
        end
    end))
end

--// ═══════════════════════════  START CORE  ══════════════════════════
makeRing()
startLoop()
startSkinLoop()
startAntiAFK()
if Config.FXClean then startFxClean() end

--// ═══════════════════════════  RAYFIELD GEN 2  ═════════════════════
pcall(function()
    local g = getgenv and getgenv()
    if g then g.RAYFIELD_SECURE = true end
end)

local okUI, Rayfield = pcall(function()
    local src = Compat.httpGet("https://sirius.menu/gen2")
    if not src then error("no http") end
    return loadstring(src)()
end)

local function runHeadless(reason)
    pcall(function()
        StarterGui:SetCore("SendNotification", {
            Title = "Phantom Ball Hub",
            Text = reason .. " — running headless. Toggle autoparry with " .. Config.ToggleKey .. ".",
            Duration = 8 })
    end)
    Config.AutoParry = true
end

if not okUI or not Rayfield then
    runHeadless("Rayfield Gen 2 failed to load")
    return
end

local Window = select(2, pcall(function()
    return Rayfield:CreateWindow({
        name          = "Phantom Ball Hub",
        subtitle      = "Rayfield Gen 2",
        theme         = "cobalt",
        sidebarLayout = true,
        showName      = "Phantom Ball",
    })
end))
if not Window then
    runHeadless("Rayfield window creation failed")
    return
end
WindowRef = Window

local function Notify(t, c, d)
    pcall(function() Window:Notify({ title = t, content = c, duration = d or 3 }) end)
end

-- pcall-guarded element builders (one odd signature can't abort the hub)
local function Tab(name, icon)
    local ok, t = pcall(function() return Window:CreateTab({ name = name, icon = icon }) end)
    if ok and t then return t end
    local ok2, t2 = pcall(function() return Window:CreateTab({ name = name }) end)
    return ok2 and t2 or nil
end
local function Section(tab, name) if tab then pcall(function() tab:CreateSection({ name = name }) end) end end
local function Button(tab, props) if tab then pcall(function() return tab:CreateButton(props) end) end end
local function Toggle(tab, props)
    if not tab then return nil end
    local ok, h = pcall(function() return tab:CreateToggle(props) end)
    return ok and h or nil
end
local function Slider(tab, props)
    if not tab then return nil end
    local ok, h = pcall(function() return tab:CreateSlider(props) end)
    return ok and h or nil
end
local function Paragraph(tab, props)
    if not tab then return nil end
    local ok, h = pcall(function() return tab:CreateParagraph(props) end)
    if ok and h then return h end
    local ok2, h2 = pcall(function() return tab:CreateText(props) end)
    return ok2 and h2 or nil
end
local function Dropdown(tab, props)
    if not tab then return nil end
    local ok, h = pcall(function() return tab:CreateDropdown(props) end)
    return ok and h or nil
end

-- ── COMBAT TAB ──────────────────────────────────────────────────────
local Combat = Tab("Combat", "swords")
Section(Combat, "Autoparry")

local autoToggle = Toggle(Combat, {
    name = "Autoparry",
    description = "Deflect automatically when the ball is incoming and targeting you.",
    value = Config.AutoParry,
    flag = "PH_AutoParry",
    callback = function(v) Config.AutoParry = v and true or false; saveConfig() end,
})

Toggle(Combat, {
    name = "Target only",
    description = "Only parry when the ball is actually targeting you (recommended). Off = parry any nearby incoming ball.",
    value = Config.TargetOnly,
    flag = "PH_TargetOnly",
    callback = function(v) Config.TargetOnly = v and true or false; saveConfig() end,
})

Toggle(Combat, {
    name = "Ping compensation",
    description = "Add your live ping to the parry window so high latency still deflects in time.",
    value = Config.PingComp,
    flag = "PH_PingComp",
    callback = function(v) Config.PingComp = v and true or false; saveConfig() end,
})

Slider(Combat, {
    name = "Lead (ms)",
    description = "How early (on top of ping) to press before the ball reaches range. Raise if you still get clipped; lower if it fires too early and whiffs.",
    range = { 0, 150 },
    increment = 5,
    suffix = "ms",
    value = Config.LeadMs,
    flag = "PH_LeadMs",
    callback = function(v) Config.LeadMs = tonumber(v) or Config.LeadMs; saveConfig() end,
})

Slider(Combat, {
    name = "Min gap (ms)",
    description = "Minimum time between presses — one per clash. Keep near the deflect cooldown (~800ms) to avoid double-blocking.",
    range = { 300, 1500 },
    increment = 50,
    suffix = "ms",
    value = math.floor(Config.MinGap * 1000),
    flag = "PH_MinGap",
    callback = function(v) Config.MinGap = (tonumber(v) or 800) / 1000; saveConfig() end,
})

Slider(Combat, {
    name = "Max distance",
    range = { 20, 200 },
    increment = 5,
    suffix = "studs",
    value = Config.MaxDistance,
    flag = "PH_MaxDist",
    callback = function(v) Config.MaxDistance = tonumber(v) or Config.MaxDistance; saveConfig() end,
})

Button(Combat, {
    name = "Test parry (fire one deflect now)",
    description = "Fires one real deflect this instant to confirm input reaches the game.",
    callback = function()
        local ok = sendParry()
        Notify("Test parry", ok and "Deflect fired." or "Deflect failed — ability instance not found.", 3)
    end,
})

Section(Combat, "Auto Curve")
Toggle(Combat, {
    name = "Auto curve",
    description = "Aim your deflect at an enemy instead of straight ahead (briefly points the camera at the target as it fires).",
    value = Config.AutoCurve,
    flag = "PH_AutoCurve",
    callback = function(v) Config.AutoCurve = v and true or false; saveConfig() end,
})
Dropdown(Combat, {
    name = "Curve target",
    options = { "Nearest", "Lowest HP", "Random" },
    value = Config.CurveTarget,
    flag = "PH_CurveTarget",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.CurveTarget = v; saveConfig() end
    end,
})

Section(Combat, "Hub")
Button(Combat, {
    name = "Unload hub",
    description = "Close the hub and undo all changes.",
    callback = function() Unload() end,
})

-- ── VISUALS TAB ─────────────────────────────────────────────────────
local Visuals = Tab("Visuals", "eye")
Section(Visuals, "Visuals")

Toggle(Visuals, {
    name = "Visualizer ring",
    description = "Show the range ring around you (green = inside range, yellow = outside, blue flash = parry).",
    value = Config.Visualizer,
    flag = "PH_Visualizer",
    callback = function(v)
        Config.Visualizer = v and true or false
        if ring and ring.Parent then ring.Transparency = Config.Visualizer and 0.55 or 1 end
        saveConfig()
    end,
})

Toggle(Visuals, {
    name = "FX clean",
    description = "Strip ball-hit and slash effect objects for a cleaner view.",
    value = Config.FXClean,
    flag = "PH_FXClean",
    callback = function(v)
        Config.FXClean = v and true or false
        if Config.FXClean then startFxClean() end
        saveConfig()
    end,
})

-- ── BALL (SKIN) TAB ─────────────────────────────────────────────────
local Ball = Tab("Ball", "palette")
Section(Ball, "Ball skin (local — only you see it)")
Toggle(Ball, {
    name = "Custom ball appearance",
    description = "Recolour / relight the ball on your client. The real skin is server-owned, so this is visible only to you.",
    value = Config.BallSkinOn,
    flag = "PH_BallSkinOn",
    callback = function(v) Config.BallSkinOn = v and true or false; startSkinLoop(); saveConfig() end,
})
Dropdown(Ball, {
    name = "Colour",
    options = BALL_PRESET_NAMES,
    value = Config.BallColorName,
    flag = "PH_BallColor",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.BallColorName = v; saveConfig() end
    end,
})
Toggle(Ball, {
    name = "Rainbow",
    description = "Cycle the ball through the colour wheel (overrides the colour choice).",
    value = Config.BallRainbow,
    flag = "PH_BallRainbow",
    callback = function(v) Config.BallRainbow = v and true or false; saveConfig() end,
})
Toggle(Ball, {
    name = "Neon glow",
    description = "Give the ball a neon (glowing) material.",
    value = Config.BallNeon,
    flag = "PH_BallNeon",
    callback = function(v) Config.BallNeon = v and true or false; saveConfig() end,
})

-- ── FARM TAB ────────────────────────────────────────────────────────
local Farm = Tab("Farm", "trophy")
Section(Farm, "Auto farm")
Toggle(Farm, {
    name = "Auto farm (wins + kills)",
    description = "Turns on autoparry and anti-AFK together so you keep deflecting and farming rounds while away.",
    value = Config.AutoFarm,
    flag = "PH_AutoFarm",
    callback = function(v)
        Config.AutoFarm = v and true or false
        if Config.AutoFarm then
            Config.AutoParry = true
            Config.AntiAFK = true
            startAntiAFK()
            if _G.__Phantom_SyncUI then _G.__Phantom_SyncUI() end
        end
        saveConfig()
    end,
})
Toggle(Farm, {
    name = "Anti-AFK",
    description = "Block the 20-minute idle kick so farming runs unattended.",
    value = Config.AntiAFK,
    flag = "PH_AntiAFK",
    callback = function(v) Config.AntiAFK = v and true or false; startAntiAFK(); saveConfig() end,
})
Paragraph(Farm, { title = "How farming works",
    content = "Phantom Ball rewards Wins/Kills/Streak for surviving rounds. Auto farm keeps autoparry deflecting every clash and anti-AFK prevents the idle kick, so you accumulate wins and kills hands-free. Keep the game window open." })

-- ── STATUS TAB ──────────────────────────────────────────────────────
local Info = Tab("Status", "activity")
Section(Info, "Live")
local statusPara = Paragraph(Info, { title = "Status", content = "Waiting for ball..." })

-- keep the toggle UI in sync with keybind changes
_G.__Phantom_SyncUI = function()
    if autoToggle then
        pcall(function()
            if autoToggle.Set then autoToggle:Set(Config.AutoParry)
            elseif autoToggle.SetValue then autoToggle:SetValue(Config.AutoParry) end
        end)
    end
end

-- status refresh loop
task.spawn(function()
    while not dead do
        task.wait(0.25)
        if statusPara then
            local d = status.dist == math.huge and "—" or string.format("%.0f", status.dist)
            local content = string.format(
                "Autoparry: %s\nTargeting you: %s\nBall speed: %.0f\nBall distance: %s studs\nParries sent: %d\nPing: %.0f ms",
                Config.AutoParry and "ON" or "OFF",
                status.targeting and "YES" or "no",
                status.speed, d, status.parries, getPingSeconds() * 1000)
            pcall(function()
                if statusPara.Set then statusPara:Set({ title = "Status", content = content })
                elseif statusPara.SetValue then statusPara:SetValue(content) end
            end)
        end
    end
end)

Notify("Phantom Ball Hub", "Loaded on Rayfield Gen 2. Press " .. Config.ToggleKey .. " to toggle autoparry.", 5)
