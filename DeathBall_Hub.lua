--[[
================================================================================
  DEATH BALL HUB  —  built from the full game dump (PlaceId 75566430380254)
================================================================================
  A clean, from-scratch client hub for the "Death Ball" / ball-deflect game.

  Everything here drives the game's OWN legit input/attribute paths:
    • Deflect (auto-parry) is performed by simulating the real Deflect input
      (MouseButton1 / R1) exactly as a human would, so it goes through the
      game's normal UserInputService -> Actions pipeline. No protected /
      honeypot remotes are ever fired.
    • Targeting is read from the ball part's server-replicated attributes
      (TargetUserId / Target) with a velocity-heading fallback, so it keeps
      working even if an attribute is renamed.

  Design notes (from the dump):
    • Ball        : a BasePart in Workspace, usually named "Ball"/"TheDeathBall",
                    carrying attributes TargetUserId / Target / Speed. Tracked by
                    the game via the CURRENT_ACTIVE_BALL Actions value.
    • Deflect     : ReplicatedFirst.Core.Inputs.Deflect -> binds MouseButton1 and
                    gamepad ButtonR1, read via UserInputService.
    • RoundSettings attributes: BallDeflectCooldown, BallDeflectBlockTime,
                    BallMaxSpeed, BallStartSpeed, Hit1/2/3Speed.

  Safe to re-run: re-executing unloads the previous instance first.
  Kill switch   : floating DESTROY button, the End key, or
                  getgenv().DeathBallHub_Unload().
================================================================================
]]

--// ─────────────────────────────  GUARD  ─────────────────────────────
if getgenv then
    local genv = getgenv()
    if genv.DeathBallHub_Loaded and type(genv.DeathBallHub_Unload) == "function" then
        pcall(genv.DeathBallHub_Unload)
    end
end

--// ───────────────────────────  SERVICES  ────────────────────────────
local Players            = game:GetService("Players")
local RunService         = game:GetService("RunService")
local UserInputService   = game:GetService("UserInputService")
local Workspace          = game:GetService("Workspace")
local Lighting           = game:GetService("Lighting")
local StarterGui         = game:GetService("StarterGui")
local GuiService         = game:GetService("GuiService")
local Stats              = game:FindService("Stats")

local LocalPlayer        = Players.LocalPlayer
local Camera             = Workspace.CurrentCamera

--// ────────────────────────  SMALL UTILITIES  ────────────────────────
local function safe(fn, ...)            -- pcall wrapper that returns nil on error
    local ok, a, b, c = pcall(fn, ...)
    if ok then return a, b, c end
    return nil
end

local function now() return os.clock() end

-- Ping in seconds (used for prediction). Falls back to 0.05s if Stats is blocked.
local function getPing()
    if not Stats then return 0.05 end
    local v = safe(function()
        return Stats.Network.ServerStatsItem["Data Ping"]:GetValue() / 1000
    end)
    if type(v) == "number" and v == v and v > 0 and v < 2 then return v end
    return 0.05
end

--// ──────────────────────  CONNECTION / OBJECT MAID  ─────────────────
-- Central registry so Unload() can tear everything down with zero leaks.
local Maid = {
    conns   = {},   -- RBXScriptConnections
    objs    = {},   -- Instances to :Destroy()
    loops   = {},   -- cancellable task flags {alive=true}
    threads = {},   -- task threads to cancel
}
function Maid:conn(c)   if c then table.insert(self.conns, c) end return c end
function Maid:obj(o)    if o then table.insert(self.objs, o)  end return o end
function Maid:loop()    local t = { alive = true } table.insert(self.loops, t) return t end
function Maid:thread(t) if t then table.insert(self.threads, t) end return t end
function Maid:clean()
    for _, l in ipairs(self.loops)   do l.alive = false end
    for _, c in ipairs(self.conns)   do safe(function() c:Disconnect() end) end
    for _, th in ipairs(self.threads)do safe(function() task.cancel(th) end) end
    for _, o in ipairs(self.objs)    do safe(function() o:Destroy() end) end
    self.conns, self.objs, self.loops, self.threads = {}, {}, {}, {}
end

--// ───────────────────────────  CONFIG  ──────────────────────────────
-- All runtime-tweakable state lives here so the UI just flips values.
local Config = {
    -- Auto Parry
    AutoParry          = false,
    ParryMode          = "Smart",     -- "Smart" | "Attribute" | "Velocity" | "Distance"
    OnlyWhenTargeted   = true,        -- only parry when the ball targets ME
    PingPrediction     = true,        -- add live ping to the deflect window
    ExtraBufferMs      = 30,          -- base lead time (ms) before impact to fire
    HitDistance        = 18,          -- studs, used by Distance mode / as a safety net
    MaxParryHz         = 18,          -- max deflect attempts per second (cooldown)
    NotifyOnParry      = false,
    VelocityAngle      = 16,          -- deg; "directness" cone — lower = more patient, only dead-on shots

    -- Infinite Block / No Cooldown (removes OUR throttle + zeroes the client-side
    -- deflect-cooldown gate; the server still caps how often it accepts a deflect)
    InfBlock           = false,

    -- Stealth / anti-cheat (Death Ball detects "Cheating:Auto Parry" server-side
    -- by timing statistics, so we make the behaviour look human instead)
    HumanMode          = true,        -- randomize reaction timing (defeats "too consistent")
    ReactionSpreadMs   = 70,          -- fire anywhere in this spread before the lead point
    MissChancePct      = 0,           -- % of approaches to deliberately skip (3-8 = stealthier)

    -- Manual
    ManualParryKey     = Enum.KeyCode.E,
    SpamOnHold         = false,

    -- ESP
    BallESP            = false,
    BallChams          = false,
    PlayerESP          = false,
    ESP_Boxes          = true,
    ESP_Names          = true,
    ESP_Health         = true,
    ESP_Distance       = true,
    ESP_Tracers        = false,
    ESP_Highlight      = false,
    ESP_TargetGlow     = false,       -- glow whoever the ball currently targets
    ESP_TeamColor      = false,
    ESP_MaxDistance    = 1200,

    -- Movement
    WalkSpeed          = 16,
    WalkSpeedOn        = false,
    JumpPower          = 50,
    JumpPowerOn        = false,
    InfiniteJump       = false,
    Spinbot            = false,
    SpinbotSpeed       = 40,          -- rad/s

    -- Visuals / Camera
    FOV                = 70,
    FOVOn              = false,
    FullBright         = false,
    RemoveParticles    = false,       -- others' hit particles, for FPS
    BallTrail          = false,

    -- Cosmetics (local, client-only "skins" — safe, no remotes)
    SwordTrail         = false,
    SwordTrailColor    = "Cyan",
    SelfChams          = false,
    SelfChamsColor     = "Cyan",
    BallSkin           = false,       -- recolor the ball locally
    BallSkinColor      = "Red",

    -- Max Parry Spam (fire at exactly the server's live deflect cooldown — the
    -- true hard limit the server will accept; reads workspace BallDeflectCooldown)
    MaxSpam            = false,
    MaxSpamOnlyThreat  = true,         -- only spam while a ball is a live threat (cleaner, stealthier)
    MaxSpamMarginMs    = 4,            -- tiny slack added to the live cooldown so we never undershoot

    -- Auto Farm (AFK autoplay: parry through the round, then walk to the pad to re-enter)
    AutoFarm           = false,
    FarmHumanize       = true,         -- add tiny human-like pauses/wander so it isn't robotic
    FarmWalkToPad      = true,         -- when in lobby, path to the entry pad to queue
    FarmRejoinOnDeath  = false,        -- hop to a fresh server if we die (fresh round faster)
    PadPosition        = nil,          -- Vector3 of the entry pad ("blue thing"); auto-found or set

    -- Boss Farm (enter the event/boss portal and farm the boss with auto-parry)
    BossFarm           = false,
    BossAutoEnter      = true,         -- walk into the portal when it's open

    -- Server Hop (generic: continue the farm on AFK-kick / dead/empty server / to find a boss)
    ServerHop          = false,
    HopWhenEmptyBelow  = 2,            -- hop if player count drops below this (dead server)
    HopFindBoss        = false,        -- keep hopping until a boss portal is available

    -- Misc
    AntiAFK            = true,
    ToggleUIKey        = Enum.KeyCode.RightShift,
}

--// ────────────────  PING-AWARE PARRY STATE/HELPERS  ─────────────────
local ParryState = {
    lastParry    = 0,
    ball         = nil,   -- cached BasePart
    ballOk       = 0,     -- last time cached ball was validated
    -- per-approach humanized plan
    committed    = false, -- we have scheduled a parry for the current approach
    fireAt       = 0,     -- os.clock time to actually press
    willMiss     = false, -- this approach is a deliberate (human-like) miss
    firedApproach= false, -- already handled this approach; wait for ball to leave
    approachBall = nil,   -- the ball instance of the current approach
    spamHolding  = false, -- manual parry key currently held (spam-on-hold)
}

-- Is this instance plausibly the game ball?
local function looksLikeBall(inst)
    if not inst or not inst:IsA("BasePart") then return false end
    local n = inst.Name
    if n == "Ball" or n == "TheDeathBall" or n == "GameBall" then return true end
    -- attribute-based detection is the most robust (survives renames)
    if inst:GetAttribute("TargetUserId") ~= nil
       or inst:GetAttribute("Target") ~= nil
       or inst:GetAttribute("Speed") ~= nil then
        return true
    end
    return false
end

-- Score a candidate ball so, if several exist, we pick the live/targeted one.
local function ballScore(inst)
    local s = 0
    if inst:GetAttribute("TargetUserId") ~= nil then s = s + 4 end
    if inst:GetAttribute("Target") ~= nil then s = s + 2 end
    if inst:GetAttribute("Speed") ~= nil then s = s + 1 end
    local v = safe(function() return inst.AssemblyLinearVelocity.Magnitude end) or 0
    if v > 5 then s = s + 1 end
    if inst.Name == "Ball" or inst.Name == "TheDeathBall" then s = s + 2 end
    return s
end

-- Find (and cache) the active ball. Re-scans only when needed — cheap in loop.
local function getBall()
    local cached = ParryState.ball
    if cached and cached.Parent and looksLikeBall(cached) then
        return cached
    end
    -- No valid cache: throttle the full workspace scan to ~4x/sec so we don't
    -- walk every descendant each frame during intermission (big maps = costly).
    if now() - ParryState.ballOk < 0.25 then
        return nil
    end
    ParryState.ballOk = now()
    local best, bestScore = nil, -1
    for _, d in ipairs(Workspace:GetDescendants()) do
        if looksLikeBall(d) then
            local sc = ballScore(d)
            if sc > bestScore then best, bestScore = d, sc end
        end
    end
    ParryState.ball = best
    return best
end

-- Returns the player the ball is currently targeting (or nil).
local function getBallTarget(ball)
    if not ball then return nil end
    -- 1) TargetUserId attribute — the cleanest signal.
    local uid = ball:GetAttribute("TargetUserId")
    if type(uid) == "number" then
        local p = Players:GetPlayerByUserId(uid)
        if p then return p end
    end
    -- 2) Target attribute (name or instance).
    local t = ball:GetAttribute("Target")
    if type(t) == "string" then
        local p = Players:FindFirstChild(t)
        if p and p:IsA("Player") then return p end
    elseif typeof(t) == "Instance" then
        local p = Players:GetPlayerFromCharacter(t) or (t:IsA("Player") and t)
        if p then return p end
    end
    -- 3) A "Target" ObjectValue child, if the game exposes one.
    local ov = ball:FindFirstChild("Target")
    if ov and ov:IsA("ObjectValue") and ov.Value then
        local p = Players:GetPlayerFromCharacter(ov.Value) or Players:GetPlayerFromCharacter(ov.Value.Parent)
        if p then return p end
    end
    return nil
end

-- Three-way target read so we can tell "aimed at someone else" (never parry a
-- wall-bounce passing near me) apart from "no target info" (fall back to geometry).
local function getBallTargetState(ball)
    local t = getBallTarget(ball)
    if t == LocalPlayer then return "me" end
    if t ~= nil then return "other" end
    return "unknown"
end

-- Perform the deflect by simulating the real Deflect input (M1).
-- Tries executor mouse helpers first, then VirtualInputManager.
local VIM = safe(function() return game:GetService("VirtualInputManager") end)
local function doDeflect()
    -- 1) executor one-shot click (widest support, no coords, triggers UIS)
    if type(mouse1click) == "function" then
        if pcall(mouse1click) then return true end
    end
    -- 2) press/release pair
    if type(mouse1press) == "function" and type(mouse1release) == "function" then
        local ok = pcall(function() mouse1press(); mouse1release() end)
        if ok then return true end
    end
    -- 3) VirtualInputManager at screen centre (ignores GUI-over-mouse issues)
    if VIM then
        local vp = (Camera and Camera.ViewportSize) or Vector2.new(800, 600)
        local cx, cy = vp.X / 2, vp.Y / 2
        local ok = pcall(function()
            VIM:SendMouseButtonEvent(cx, cy, 0, true,  game, 1)
            VIM:SendMouseButtonEvent(cx, cy, 0, false, game, 1)
        end)
        if ok then return true end
    end
    return false
end

-- Core decision: should we deflect this frame?
--
-- PATIENT + DIRECT philosophy (not proximity-based):
--   We never block just because the ball is physically close. A ball that
--   bounces off a wall and drifts past you is NOT coming at you, so we hold.
--   A ball is a "threat" only when it is genuinely CLOSING straight at you
--   (its velocity points at your root within a tight cone). When it is actively
--   targeting you (homing) the cone is relaxed, because a homing ball curves in.
--
-- threatInfo() returns the time-to-impact (seconds) if the ball is a real,
-- direct, closing threat, else nil. It does NOT decide WHEN to press — the
-- loop does that, so it can schedule a human-like reaction time.
local function threatInfo(ball)
    local char = LocalPlayer.Character
    local hrp  = char and char:FindFirstChild("HumanoidRootPart")
    local hum  = char and char:FindFirstChildOfClass("Humanoid")
    if not (hrp and hum) or hum.Health <= 0 then return nil end
    if not ball then return nil end

    local mode   = Config.ParryMode
    local tState = getBallTargetState(ball)          -- "me" | "other" | "unknown"

    -- Aimed at someone else? Never waste the parry on their ball/bounce.
    if Config.OnlyWhenTargeted and tState == "other" then return nil end

    local ballPos = ball.Position
    local myPos   = hrp.Position
    local toMe    = myPos - ballPos
    local dist    = toMe.Magnitude
    if dist < 0.1 then return 0 end
    local dir     = toMe.Unit

    -- Legacy opt-in: pure distance (NOT recommended — causes random blocks).
    if mode == "Distance" then
        if dist <= Config.HitDistance then return 0 end
        return nil
    end

    -- Need real motion. A still/near ball is not "coming to you" — be patient.
    local vel   = safe(function() return ball.AssemblyLinearVelocity end) or Vector3.zero
    local speed = vel.Magnitude
    if speed < 1 then return nil end

    -- Closing speed = how fast the ball is actually approaching YOU.
    -- <= 0 means it's moving away or sideways (e.g. a wall-bounce passing by).
    local closing = vel:Dot(dir)
    if closing <= 0 then return nil end

    -- Directness: 1.0 = dead-on at your root. Lower cone = more patient.
    local align   = vel.Unit:Dot(dir)
    local coneDeg = Config.VelocityAngle
    if tState == "me" then
        coneDeg = math.max(coneDeg, 42)   -- homing: allow for curve
    end
    if mode == "Attribute" then
        if tState ~= "me" then return nil end   -- trust the game's targeting
        coneDeg = math.max(coneDeg, 55)
    elseif mode == "Velocity" then
        coneDeg = Config.VelocityAngle            -- geometry only
    end
    if align < math.cos(math.rad(coneDeg)) then return nil end

    return dist / closing     -- time to impact (s)
end

-- Auto-parry loop (Heartbeat). Human-like: one parry per approach, fired at a
-- randomized moment before impact (never frame-perfect, never 100% consistent),
-- with an optional deliberate miss — the behaviour Death Ball's statistical
-- "Cheating:Auto Parry" detector looks for is exactly consistency, so we avoid it.
local function fireDeflect()
    if doDeflect() then
        ParryState.lastParry = now()
        if Config.NotifyOnParry and _G.__DBHub_Notify then
            _G.__DBHub_Notify("Parry", "Deflected", 0.6)
        end
        return true
    end
    return false
end

-- The server's live deflect cooldown (seconds). RoundSettings replicates it onto
-- workspace as "BallDeflectCooldown"; this IS the hard limit on how often a
-- deflect is accepted, so spamming faster than this just wastes inputs. We read
-- it live so a round that changes the cooldown is always respected.
local function serverDeflectCooldown()
    local v = Workspace:GetAttribute("BallDeflectCooldown")
    if type(v) == "number" and v > 0 and v < 5 then return v end
    -- Some rounds expose it as a child value or via RoundSettings; fall back
    -- to a safe small value so Max Spam still behaves (won't exceed server rate).
    return 0.1
end

local function startParryLoop()
    local L = Maid:loop()
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive then return end

        local S = ParryState
        local minGap = 1 / math.max(1, Config.MaxParryHz)
        local t = now()

        -- Max Parry Spam: fire at EXACTLY the server's live deflect cooldown — the
        -- real ceiling. Faster than this is rejected, so this is the mathematical
        -- best a legit input path can do. Keep Human Mode-style jitter off here on
        -- purpose: this mode is about raw throughput, not stealth (pair with a
        -- fresh account / private server if you care about the pattern).
        if Config.MaxSpam then
            local gap = serverDeflectCooldown() + (Config.MaxSpamMarginMs / 1000)
            if t - S.lastParry >= gap then
                if Config.MaxSpamOnlyThreat then
                    local ball = getBall()
                    if ball and threatInfo(ball) ~= nil then fireDeflect() end
                else
                    fireDeflect()
                end
            end
            return
        end

        -- Spam-on-hold: while the manual key is held, tap at the capped rate.
        if Config.SpamOnHold and S.spamHolding then
            if t - S.lastParry >= minGap then fireDeflect() end
            return
        end
        if not Config.AutoParry then
            S.committed, S.firedApproach, S.approachBall = false, false, nil
            return
        end

        -- Infinite Block: as long as a ball is a live threat, deflect as fast as
        -- the client lets us (bypass our throttle + the humanized wait). The
        -- server still enforces its own deflect cooldown, so this is "block as
        -- often as the game will accept", not literally every frame of free hits.
        if Config.InfBlock then
            local ball = getBall()
            if ball then
                local onlyT = Config.OnlyWhenTargeted
                local threat = threatInfo(ball) ~= nil
                local fireIt = threat or (not onlyT)   -- spam when any threat, or always if not target-gated
                if fireIt and (t - S.lastParry) >= 0.03 then  -- ~33Hz sanity cap
                    fireDeflect()
                end
            end
            return
        end

        local ball = getBall()
        -- New ball instance => this is a fresh approach.
        if ball ~= S.approachBall then
            S.approachBall  = ball
            S.committed     = false
            S.firedApproach = false
        end
        if not ball then return end

        local tti = threatInfo(ball)          -- nil if not a genuine threat

        if not tti then
            -- Threat cleared (ball left / not aimed at us): re-arm for next time.
            S.committed     = false
            S.firedApproach = false
            return
        end

        -- Lead = base buffer (+ ping). We aim to press this long before impact.
        local lead = Config.ExtraBufferMs / 1000
        if Config.PingPrediction then lead = lead + getPing() end

        -- How human do we make it? spread = random slice we can fire within.
        local spread = (Config.HumanMode and Config.ReactionSpreadMs or 0) / 1000

        -- Only start planning once the ball is close enough that a human could
        -- plausibly be reacting (lead + the reaction spread + a little slack).
        local armWindow = lead + spread + 0.03

        if not S.committed and not S.firedApproach and tti <= armWindow
           and (t - S.lastParry) >= minGap then
            S.committed = true
            -- impact time, then back off by the lead and a random slice of spread
            local impactAt = t + tti
            S.fireAt   = impactAt - lead - (math.random() * spread)
            if S.fireAt < t then S.fireAt = t end        -- never later than now
            -- deliberate human-like miss?
            S.willMiss = Config.HumanMode
                and Config.MissChancePct > 0
                and (math.random(1, 100) <= Config.MissChancePct)
        end

        if S.committed and t >= S.fireAt then
            S.committed     = false
            S.firedApproach = true           -- one decision per approach
            if not S.willMiss then fireDeflect() end
        end
    end))
end

-- Infinite Block helper: zero the CLIENT-side deflect-cooldown gate so the
-- client stops self-blocking our rapid deflects. RoundSettings reads these as
-- attributes off `workspace`. The server keeps its own authoritative value, so
-- this only removes the local prediction gate (honest: not a free server bypass).
local function startNoCooldownLoop()
    local L = Maid:loop()
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive or not Config.InfBlock then return end
        if now() - (ParryState.lastCd or 0) < 0.5 then return end
        ParryState.lastCd = now()
        pcall(function()
            Workspace:SetAttribute("BallDeflectCooldown", 0)
            Workspace:SetAttribute("BallDeflectBlockTime", 1)   -- wide local block window
        end)
    end))
end

--// ═══════════════════════════════  ESP  ═════════════════════════════
-- Drawing-based overlay (boxes/names/health/distance/tracers) + Highlight chams.
-- Everything is pooled per player and fully cleaned on Unload / player leave.

local hasDrawing = type(Drawing) == "table" and type(Drawing.new) == "function"

local function newDraw(class, props)
    if not hasDrawing then return nil end
    local d = safe(function() return Drawing.new(class) end)
    if not d then return nil end
    for k, v in pairs(props or {}) do pcall(function() d[k] = v end) end
    return d
end

local ESP = { players = {} }   -- [player] = { box, name, health, hbar, dist, tracer, highlight }

local function esp_remove(plr)
    local e = ESP.players[plr]; if not e then return end
    for k, v in pairs(e) do
        if k == "highlight" then safe(function() v:Destroy() end)
        elseif v and v.Remove then safe(function() v:Remove() end) end
    end
    ESP.players[plr] = nil
end

local function esp_get(plr)
    local e = ESP.players[plr]; if e then return e end
    e = {
        box    = newDraw("Square", { Thickness = 1, Filled = false, Visible = false, Color = Color3.new(1,1,1) }),
        name   = newDraw("Text",   { Size = 14, Center = true, Outline = true, Visible = false, Color = Color3.new(1,1,1) }),
        dist   = newDraw("Text",   { Size = 13, Center = true, Outline = true, Visible = false, Color = Color3.fromRGB(200,200,200) }),
        hbar   = newDraw("Square", { Thickness = 1, Filled = true, Visible = false, Color = Color3.fromRGB(0,255,0) }),
        hbg    = newDraw("Square", { Thickness = 1, Filled = true, Visible = false, Color = Color3.fromRGB(0,0,0) }),
        tracer = newDraw("Line",   { Thickness = 1, Visible = false, Color = Color3.fromRGB(255,255,255) }),
        highlight = nil,
    }
    ESP.players[plr] = e
    return e
end

local function esp_hideAll(e)
    for k, v in pairs(e) do
        if k ~= "highlight" and v then pcall(function() v.Visible = false end) end
    end
    if e.highlight then pcall(function() e.highlight.Enabled = false end) end
end

local function teamColorOf(plr)
    if plr.Team and Config.ESP_TeamColor then
        return plr.TeamColor and plr.TeamColor.Color or Color3.new(1,1,1)
    end
    return nil
end

local function updatePlayerESP()
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local e = esp_get(plr)
            local char = plr.Character
            local hrp  = char and char:FindFirstChild("HumanoidRootPart")
            local head = char and char:FindFirstChild("Head")
            local hum  = char and char:FindFirstChildOfClass("Humanoid")
            local show = Config.PlayerESP and hrp and head and hum and hum.Health > 0

            if show then
                local dist = (Camera.CFrame.Position - hrp.Position).Magnitude
                if dist > Config.ESP_MaxDistance then show = false end
            end

            if not show then
                if e then esp_hideAll(e) end
            else
                local col = teamColorOf(plr) or Color3.fromRGB(255,80,80)
                -- project top/bottom of character for a tight box
                local topPos  = (head.Position + Vector3.new(0, 1.5, 0))
                local botPos  = (hrp.Position  - Vector3.new(0, 3.0, 0))
                local topV, onT = Camera:WorldToViewportPoint(topPos)
                local botV, onB = Camera:WorldToViewportPoint(botPos)
                local onScreen = (topV.Z > 0 and botV.Z > 0)

                if not onScreen then
                    esp_hideAll(e)
                else
                    local h = math.abs(botV.Y - topV.Y)
                    local w = h * 0.6
                    local x = topV.X - w/2
                    local y = topV.Y
                    local dist = (Camera.CFrame.Position - hrp.Position).Magnitude

                    -- Box
                    if e.box then
                        e.box.Visible = Config.ESP_Boxes
                        if Config.ESP_Boxes then
                            e.box.Size = Vector2.new(w, h); e.box.Position = Vector2.new(x, y); e.box.Color = col
                        end
                    end
                    -- Name
                    if e.name then
                        e.name.Visible = Config.ESP_Names
                        if Config.ESP_Names then
                            e.name.Text = plr.DisplayName ~= "" and plr.DisplayName or plr.Name
                            e.name.Position = Vector2.new(topV.X, y - 16); e.name.Color = col
                        end
                    end
                    -- Distance
                    if e.dist then
                        e.dist.Visible = Config.ESP_Distance
                        if Config.ESP_Distance then
                            e.dist.Text = string.format("%dm", math.floor(dist))
                            e.dist.Position = Vector2.new(topV.X, y + h + 2)
                        end
                    end
                    -- Health bar (left side)
                    if e.hbar and e.hbg then
                        local showHp = Config.ESP_Health
                        e.hbg.Visible = showHp; e.hbar.Visible = showHp
                        if showHp then
                            local pct = math.clamp(hum.Health / math.max(1, hum.MaxHealth), 0, 1)
                            e.hbg.Size = Vector2.new(3, h); e.hbg.Position = Vector2.new(x - 6, y)
                            e.hbar.Size = Vector2.new(3, h * pct)
                            e.hbar.Position = Vector2.new(x - 6, y + h * (1 - pct))
                            e.hbar.Color = Color3.fromRGB(math.floor(255*(1-pct)), math.floor(255*pct), 0)
                        end
                    end
                    -- Tracer
                    if e.tracer then
                        e.tracer.Visible = Config.ESP_Tracers
                        if Config.ESP_Tracers then
                            local vp = Camera.ViewportSize
                            e.tracer.From = Vector2.new(vp.X/2, vp.Y)
                            e.tracer.To   = Vector2.new(botV.X, botV.Y)
                            e.tracer.Color = col
                        end
                    end
                    -- Highlight chams
                    local glow   = (Config.ESP_TargetGlow and getBallTarget(getBall()) == plr)
                    local wantHL = Config.ESP_Highlight or glow
                    -- Drop a stale highlight (its character respawned, so the old
                    -- Highlight was destroyed with it — a stale ref would error).
                    if e.highlight and e.highlight.Parent ~= char then
                        safe(function() e.highlight:Destroy() end)
                        e.highlight = nil
                    end
                    if wantHL and char then
                        if not e.highlight then
                            local hl = Instance.new("Highlight")
                            hl.FillTransparency = 0.5
                            hl.OutlineTransparency = 0
                            hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
                            hl.Parent = char
                            e.highlight = hl
                        end
                        pcall(function()
                            e.highlight.Adornee = char
                            e.highlight.Enabled = true
                            e.highlight.FillColor    = glow and Color3.fromRGB(255,0,0) or col
                            e.highlight.OutlineColor = glow and Color3.fromRGB(255,255,0) or col
                        end)
                    elseif e.highlight then
                        pcall(function() e.highlight.Enabled = false end)
                    end
                end
            end
        end
    end
end

-- Ball ESP: highlight + distance billboard on the live ball.
local ballHL, ballBillboard, ballLabel
local function cleanBallESP()
    if ballHL then safe(function() ballHL:Destroy() end); ballHL = nil end
    if ballBillboard then safe(function() ballBillboard:Destroy() end); ballBillboard = nil end
    ballLabel = nil
end
local function updateBallESP()
    local ball = getBall()
    if not (Config.BallESP or Config.BallChams) or not ball then
        if ballHL then pcall(function() ballHL.Enabled = false end) end
        if ballBillboard then pcall(function() ballBillboard.Enabled = false end) end
        return
    end
    -- Drop a stale highlight (previous ball despawned → old Highlight destroyed).
    if ballHL and ballHL.Parent ~= ball then
        safe(function() ballHL:Destroy() end); ballHL = nil
    end
    if not ballHL then
        ballHL = Instance.new("Highlight")
        ballHL.OutlineTransparency = 0
        ballHL.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
        ballHL.Parent = ball
    end
    local tgt  = getBallTarget(ball)
    local mine = (tgt == LocalPlayer)
    pcall(function()
        ballHL.Adornee = ball
        ballHL.Enabled = true
        ballHL.FillColor    = mine and Color3.fromRGB(255,0,0) or Color3.fromRGB(80,160,255)
        ballHL.OutlineColor = mine and Color3.fromRGB(255,255,0) or Color3.fromRGB(255,255,255)
        ballHL.FillTransparency = Config.BallChams and 0.25 or 0.6
    end)

    if Config.BallESP then
        -- Drop a stale billboard (its ball despawned).
        if ballBillboard and ballBillboard.Parent ~= ball then
            safe(function() ballBillboard:Destroy() end); ballBillboard = nil; ballLabel = nil
        end
        if not ballBillboard then
            ballBillboard = Instance.new("BillboardGui")
            ballBillboard.Size = UDim2.fromOffset(170, 20)
            ballBillboard.AlwaysOnTop = true
            ballBillboard.StudsOffset = Vector3.new(0, 2.2, 0)
            ballLabel = Instance.new("TextLabel")
            ballLabel.Size = UDim2.fromScale(1,1)
            ballLabel.BackgroundTransparency = 1
            ballLabel.Font = Enum.Font.GothamBold
            ballLabel.TextSize = 13
            ballLabel.TextStrokeTransparency = 0
            ballLabel.TextColor3 = Color3.new(1,1,1)
            ballLabel.Parent = ballBillboard
            ballBillboard.Parent = ball
        end
        pcall(function()
            ballBillboard.Adornee = ball
            ballBillboard.Enabled = true
            local char = LocalPlayer.Character
            local hrp  = char and char:FindFirstChild("HumanoidRootPart")
            local d = hrp and math.floor((ball.Position - hrp.Position).Magnitude) or 0
            local spd = math.floor((safe(function() return ball.AssemblyLinearVelocity.Magnitude end) or 0))
            local who = tgt and (tgt.DisplayName ~= "" and tgt.DisplayName or tgt.Name) or "—"
            ballLabel.Text = string.format("BALL  %dm  |  %d spd\n→ %s", d, spd, who)
            ballLabel.TextColor3 = mine and Color3.fromRGB(255,90,90) or Color3.fromRGB(120,200,255)
        end)
    elseif ballBillboard then
        pcall(function() ballBillboard.Enabled = false end)
    end
end

local function startESPLoop()
    local L = Maid:loop()
    Maid:conn(RunService.RenderStepped:Connect(function()
        if not L.alive then return end
        safe(updateBallESP)
        -- Always run: Drawing overlays self-guard (nil when no Drawing API),
        -- and the Highlight-based player/target chams need no Drawing at all.
        safe(updatePlayerESP)
    end))
    Maid:conn(Players.PlayerRemoving:Connect(function(p) esp_remove(p) end))
end

--// ═════════════════════════════  MOVEMENT  ══════════════════════════
local function getHum()
    local c = LocalPlayer.Character
    return c and c:FindFirstChildOfClass("Humanoid"), c and c:FindFirstChild("HumanoidRootPart")
end

local function applyWalkJump()
    local hum = getHum()
    if not hum then return end
    if Config.WalkSpeedOn then pcall(function() hum.WalkSpeed  = Config.WalkSpeed end) end
    if Config.JumpPowerOn then
        pcall(function() hum.UseJumpPower = true; hum.JumpPower = Config.JumpPower end)
    end
end

local function startMovementLoops()
    -- re-apply speed/jump each frame (cheap, beats re-apply-on-change races)
    local L = Maid:loop()
    Maid:conn(RunService.Heartbeat:Connect(function(dt)
        if not L.alive then return end
        if Config.WalkSpeedOn or Config.JumpPowerOn then safe(applyWalkJump) end
        if Config.Spinbot then
            local _, hrp = getHum()
            if hrp then
                safe(function()
                    hrp.CFrame = hrp.CFrame * CFrame.Angles(0, Config.SpinbotSpeed * (dt or 0.016), 0)
                end)
            end
        end
    end))
    -- infinite jump
    Maid:conn(UserInputService.JumpRequest:Connect(function()
        if not L.alive or not Config.InfiniteJump then return end
        local hum = getHum()
        if hum then safe(function() hum:ChangeState(Enum.HumanoidStateType.Jumping) end) end
    end))
    -- re-apply on respawn
    Maid:conn(LocalPlayer.CharacterAdded:Connect(function()
        task.wait(0.6); safe(applyWalkJump)
    end))
end

--// ════════════════════════════  VISUALS  ════════════════════════════
local savedFOV = Camera.FieldOfView
local function startVisualLoops()
    local L = Maid:loop()
    Maid:conn(RunService.RenderStepped:Connect(function()
        if not L.alive then return end
        if Config.FOVOn then pcall(function() Camera.FieldOfView = Config.FOV end) end
    end))
    -- FullBright
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive then return end
        if Config.FullBright then
            pcall(function()
                Lighting.Brightness   = 2
                Lighting.ClockTime    = 14
                Lighting.FogEnd       = 1e9
                Lighting.GlobalShadows= false
                Lighting.Ambient      = Color3.fromRGB(180,180,180)
            end)
        end
    end))
    -- Remove others' particle spam for FPS (never touches our own character).
    -- Throttled to ~3x/sec so we don't walk every workspace descendant per frame.
    local lastSweep = 0
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive or not Config.RemoveParticles then return end
        if now() - lastSweep < 0.33 then return end
        lastSweep = now()
        local myChar = LocalPlayer.Character
        for _, d in ipairs(Workspace:GetDescendants()) do
            if (d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Smoke") or d:IsA("Fire")) then
                if not (myChar and d:IsDescendantOf(myChar)) then
                    pcall(function() d.Enabled = false end)
                end
            end
        end
    end))
end

--// ═════════════════════════════  ANTI-AFK  ══════════════════════════
local function startAntiAFK()
    local vu = safe(function() return game:GetService("VirtualUser") end)
    if not vu then return end
    Maid:conn(LocalPlayer.Idled:Connect(function()
        if not Config.AntiAFK then return end
        safe(function()
            vu:CaptureController()
            vu:ClickButton2(Vector2.new())
        end)
    end))
end

--// ═══════════════════════  COSMETICS (LOCAL SKINS)  ═════════════════
-- Real in-game skin EQUIPPING is server-authoritative (models are streamed by
-- DeferredContent and ownership is validated), and firing an equip remote would
-- trip Death Ball's "Cheating:Exploiting" flag — so instead these are safe,
-- client-only visual "skins": a sword trail, a character cham, and a local ball
-- recolour. Only you see them, but they never touch a remote.
local COLORS = {
    White  = Color3.fromRGB(255,255,255), Red    = Color3.fromRGB(255,40,40),
    Cyan   = Color3.fromRGB(0,230,255),   Green  = Color3.fromRGB(40,255,120),
    Purple = Color3.fromRGB(170,70,255),  Yellow = Color3.fromRGB(255,230,40),
    Pink   = Color3.fromRGB(255,90,200),  Orange = Color3.fromRGB(255,150,40),
    Blue   = Color3.fromRGB(60,120,255),  Black  = Color3.fromRGB(20,20,20),
}
local function colorOf(name) return COLORS[name] or COLORS.White end
local COLOR_CHOICES = { "White","Red","Cyan","Green","Purple","Yellow","Pink","Orange","Blue","Black" }

local selfHL                                   -- own-character Highlight
local swordTrail, swordA0, swordA1             -- sword trail + its attachments
local ballOrigColor                            -- to restore the ball's colour

-- Find the most sword-like part on the local character (best-effort, safe).
local function getSwordPart(char)
    if not char then return nil end
    for _, c in ipairs(char:GetChildren()) do
        if c:IsA("Tool") then
            local h = c:FindFirstChild("Handle") or c:FindFirstChildWhichIsA("BasePart", true)
            if h then return h end
        end
    end
    for _, c in ipairs(char:GetChildren()) do
        if c:IsA("Model") then
            local p = c.PrimaryPart or c:FindFirstChildWhichIsA("BasePart", true)
            if p then return p end
        end
    end
    return char:FindFirstChild("RightHand") or char:FindFirstChild("Right Arm")
end

local function cleanSwordTrail()
    for _, o in ipairs({ swordTrail, swordA0, swordA1 }) do
        if o then safe(function() o:Destroy() end) end
    end
    swordTrail, swordA0, swordA1 = nil, nil, nil
end

local function cleanCosmetics()
    cleanSwordTrail()
    if selfHL then safe(function() selfHL:Destroy() end); selfHL = nil end
end

local function startCosmeticsLoop()
    local L = Maid:loop()
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive then return end
        local char = LocalPlayer.Character

        -- Self chams (a coloured highlight on your own body)
        if Config.SelfChams and char then
            if selfHL and selfHL.Parent ~= char then safe(function() selfHL:Destroy() end); selfHL = nil end
            if not selfHL then
                selfHL = Instance.new("Highlight")
                selfHL.FillTransparency = 0.4
                selfHL.OutlineTransparency = 0
                selfHL.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
                safe(function() selfHL.Parent = char end)
            end
            pcall(function()
                selfHL.Adornee = char
                selfHL.Enabled = true
                selfHL.FillColor = colorOf(Config.SelfChamsColor)
                selfHL.OutlineColor = colorOf(Config.SelfChamsColor)
            end)
        elseif selfHL then
            pcall(function() selfHL.Enabled = false end)
        end

        -- Sword trail
        if Config.SwordTrail and char then
            local part = getSwordPart(char)
            if swordTrail and swordTrail.Parent ~= part then cleanSwordTrail() end
            if part and not swordTrail then
                local a0 = Instance.new("Attachment"); a0.Name = "DBH_T0"; a0.Position = Vector3.new(0, 0.6, 0); a0.Parent = part
                local a1 = Instance.new("Attachment"); a1.Name = "DBH_T1"; a1.Position = Vector3.new(0,-0.6, 0); a1.Parent = part
                local tr = Instance.new("Trail")
                tr.Attachment0 = a0; tr.Attachment1 = a1
                tr.Lifetime = 0.35; tr.FaceCamera = true; tr.Parent = part
                swordTrail, swordA0, swordA1 = tr, a0, a1
            end
            if swordTrail then
                pcall(function() swordTrail.Color = ColorSequence.new(colorOf(Config.SwordTrailColor)) end)
            end
        elseif swordTrail then
            cleanSwordTrail()
        end

        -- Ball skin (recolour the live ball locally)
        local ball = getBall()
        if Config.BallSkin and ball then
            if ballOrigColor == nil then ballOrigColor = ball.Color end
            pcall(function() ball.Color = colorOf(Config.BallSkinColor) end)
        end
    end))
end

--// ════════════════════════  AUTO FARM / BOSS / HOP  ═════════════════
-- AFK autoplay. The farm never fires a protected remote: it moves the character
-- (Humanoid:MoveTo / PathfindingService) and parries through the real input path,
-- exactly like the manual auto-parry. "Play like a human" = small randomised
-- pauses + a little wander so movement isn't a dead-straight robot line.
local TeleportService   = safe(function() return game:GetService("TeleportService") end)
local PathfindingService= safe(function() return game:GetService("PathfindingService") end)

local Farm = {
    lastHop      = 0,       -- os.time() of the last teleport attempt (rate-limit)
    lastStep     = 0,       -- throttle the farm tick
    lastWander   = 0,
    walking      = false,
    padCache     = nil,     -- cached pad part
    padCacheAt   = 0,
}

-- Are we alive and controllable?
local function amAlive()
    local hum, hrp = getHum()
    return hum and hrp and hum.Health > 0, hum, hrp
end

-- "In a round" is observable without hooking the game: a live ball exists and we
-- can act. During intermission/lobby there is no active ball to deflect.
local function inRound()
    return getBall() ~= nil and (amAlive())
end

-- Find the entry pad (the "blue thing") or the boss portal. We match by name and
-- prefer a bluish part, and cache the result for a few seconds (workspace scans
-- are not free). A user-set PadPosition always wins.
local PAD_WORDS    = { "pad","play","join","queue","enter","start","lobby","spawn","teleport","portal" }
local PORTAL_WORDS = { "portal","event","boss","beam" }
local function partMatches(part, words)
    local n = string.lower(part.Name)
    for _, w in ipairs(words) do if string.find(n, w, 1, true) then return true end end
    return false
end
local function isBluish(part)
    local ok, c = pcall(function() return part.Color end)
    if not ok or not c then return false end
    return c.B > 0.45 and c.B >= c.R and c.B >= c.G - 0.1
end
-- Cached workspace scan (TTL ~1.5s) so calling it every farm tick is cheap.
local scanCache = {}
local function scanFor(words, preferBlue)
    local key = tostring(words)
    local c = scanCache[key]
    if c and c.part and c.part.Parent and (now() - c.at) < 1.5 then return c.part end
    local _, _, hrp = false, nil, select(3, amAlive())
    local myPos = hrp and hrp.Position
    local best, bestScore
    for _, d in ipairs(Workspace:GetDescendants()) do
        if d:IsA("BasePart") and partMatches(d, words) then
            local score = 0
            if preferBlue and isBluish(d) then score = score + 100 end
            if myPos then score = score - (d.Position - myPos).Magnitude / 100 end
            if not bestScore or score > bestScore then best, bestScore = d, score end
        end
    end
    scanCache[key] = { part = best, at = now() }
    return best
end
local function findPad()
    if typeof(Config.PadPosition) == "Vector3" then return nil, Config.PadPosition end
    if Farm.padCache and Farm.padCache.Parent then return Farm.padCache, Farm.padCache.Position end
    if now() - Farm.padCacheAt > 3 then
        Farm.padCacheAt = now()
        Farm.padCache = scanFor(PAD_WORDS, true)
    end
    if Farm.padCache then return Farm.padCache, Farm.padCache.Position end
    return nil, nil
end

-- Walk toward a world position. Tries real pathfinding; falls back to a straight
-- MoveTo. Humanised with a small random target offset so it isn't a perfect line.
local function walkTo(pos, humanize)
    local alive, hum, hrp = amAlive()
    if not alive or not pos then return false end
    if humanize then
        pos = pos + Vector3.new((math.random()-0.5)*3, 0, (math.random()-0.5)*3)
    end
    local waypoints
    if PathfindingService then
        local path = safe(function() return PathfindingService:CreatePath({
            AgentRadius = 2, AgentHeight = 5, AgentCanJump = true }) end)
        if path then
            local ok = pcall(function() path:ComputeAsync(hrp.Position, pos) end)
            if ok and path.Status == Enum.PathStatus.Success then
                waypoints = path:GetWaypoints()
            end
        end
    end
    if waypoints and #waypoints > 1 then
        for i = 2, math.min(#waypoints, 6) do           -- a few steps per walk; loop re-paths
            local wp = waypoints[i]
            if wp.Action == Enum.PathWaypointAction.Jump then
                pcall(function() hum:ChangeState(Enum.HumanoidStateType.Jumping) end)
            end
            pcall(function() hum:MoveTo(wp.Position) end)
            local reached = hum.MoveToFinished:Wait()
            if not reached then break end
            if not (Config.AutoFarm or Config.BossFarm) then break end
        end
    else
        pcall(function() hum:MoveTo(pos) end)
    end
    return true
end

-- Non-yielding wrapper: the farm loop runs inside Heartbeat, which must never
-- block, so the actual walking (which yields on ComputeAsync / MoveToFinished)
-- happens in a guarded background thread. One walk at a time.
local function beginWalk(pos, humanize)
    if Farm.walking then return end
    Farm.walking = true
    local th
    th = task.spawn(function()
        safe(function() walkTo(pos, humanize) end)
        Farm.walking = false
    end)
    Maid:thread(th)
end

-- Generic server hop: move to a DIFFERENT public server of this same game so the
-- farm keeps going (dead/empty server, or hunting a boss). Best-effort — tries a
-- specific instance from the public list, then a plain re-teleport. Not a staff
-- evader: it never inspects who is in the server.
local function hopServer()
    if not TeleportService then return end
    if os.time() - Farm.lastHop < 12 then return end     -- never spam teleports
    Farm.lastHop = os.time()
    if _G.__DBHub_Notify then _G.__DBHub_Notify("Server Hop", "Finding a fresh server…", 2) end
    local placeId = game.PlaceId
    local hopped = false
    -- 1) pick a specific instance from the public server list
    pcall(function()
        local url = ("https://games.roblox.com/v1/games/%d/servers/Public?sortOrder=Asc&limit=100"):format(placeId)
        local raw = game:HttpGet(url)
        local HttpService = game:GetService("HttpService")
        local data = HttpService:JSONDecode(raw)
        if data and data.data then
            for _, s in ipairs(data.data) do
                if s.playing and s.maxPlayers and s.playing < s.maxPlayers and s.id ~= game.JobId then
                    TeleportService:TeleportToPlaceInstance(placeId, s.id, LocalPlayer)
                    hopped = true
                    break
                end
            end
        end
    end)
    -- 2) fallback: plain teleport (Roblox matchmakes us into some server)
    if not hopped then
        pcall(function() TeleportService:Teleport(placeId, LocalPlayer) end)
    end
end

-- The farm itself: self-contained parrying + state machine. Runs at ~6 Hz.
local function startFarmLoop()
    local L = Maid:loop()
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive then return end
        if not (Config.AutoFarm or Config.BossFarm) then Farm.walking = false return end
        if now() - Farm.lastStep < 0.16 then return end
        Farm.lastStep = now()

        -- 1) Always parry incoming threats through the real input path, at the
        --    server's live cooldown — this is what actually "plays" the match.
        local ball = getBall()
        if ball and threatInfo(ball) ~= nil then
            local gap = serverDeflectCooldown() + 0.004
            if now() - ParryState.lastParry >= gap then fireDeflect() end
        end

        local alive, hum, hrp = amAlive()

        -- 2) Dead? Optionally hop to a fresh server to get into a new round fast.
        if not alive then
            if Config.FarmRejoinOnDeath and Config.ServerHop then hopServer() end
            return
        end

        -- 3) Boss farm takes priority: if a portal is open, walk into it.
        if Config.BossFarm and Config.BossAutoEnter then
            local portal = scanFor(PORTAL_WORDS, false)
            if portal and not inRound() then
                beginWalk(portal.Position, Config.FarmHumanize)
                return
            end
        end

        -- 4) Between rounds (no active ball): walk to the entry pad to re-queue.
        if Config.AutoFarm and Config.FarmWalkToPad and not inRound() then
            local _, padPos = findPad()
            if padPos then
                beginWalk(padPos, Config.FarmHumanize)
            end
            return
        end

        -- 5) In a round: small human-like wander between parries so we aren't a
        --    statue. Light and infrequent — never interferes with a parry.
        if Config.AutoFarm and Config.FarmHumanize and inRound() and hrp then
            if now() - Farm.lastWander > 2.5 + math.random() * 2 then
                Farm.lastWander = now()
                local off = Vector3.new((math.random()-0.5)*14, 0, (math.random()-0.5)*14)
                pcall(function() hum:MoveTo(hrp.Position + off) end)
            end
        end
    end))
end

-- Server-hop watchdog (generic): hop when the server is effectively dead, or when
-- hunting a boss and none is available here. Checked slowly (every ~8s).
local function startServerHopLoop()
    local L = Maid:loop()
    local lastCheck = 0
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive or not Config.ServerHop then return end
        if now() - lastCheck < 8 then return end
        lastCheck = now()
        local count = #Players:GetPlayers()
        if count < math.max(1, Config.HopWhenEmptyBelow) then hopServer() return end
        if Config.HopFindBoss then
            local portal = scanFor(PORTAL_WORDS, false)
            if not portal and not inRound() then hopServer() end
        end
    end))
end

--// ══════════════════════════════  UNLOAD  ═══════════════════════════
local WindowRef           -- forward decl so Unload can close it
local function Unload()
    Maid:clean()
    cleanBallESP()
    cleanCosmetics()
    for plr in pairs(ESP.players) do esp_remove(plr) end
    ESP.players = {}
    -- restore the world we touched
    pcall(function() Camera.FieldOfView = savedFOV end)
    local ball = ParryState.ball
    if ball and ballOrigColor then pcall(function() ball.Color = ballOrigColor end) end
    local hum = getHum()
    if hum then pcall(function() hum.WalkSpeed = 16; hum.JumpPower = 50 end) end
    if ballHL then safe(function() ballHL:Destroy() end) end
    if WindowRef then
        safe(function() WindowRef:Unload() end)
        safe(function() WindowRef:Destroy() end)   -- harmless if Unload already did it
    end
    if _G.__DBHub_KillGui then safe(function() _G.__DBHub_KillGui:Destroy() end); _G.__DBHub_KillGui = nil end
    if getgenv then
        local g = getgenv(); g.DeathBallHub_Loaded = nil; g.DeathBallHub_Unload = nil
    end
    _G.__DBHub_Notify = nil
end

--// ═══════════════════════  FLOATING KILL BUTTON  ════════════════════
local function makeKillButton()
    local gui = Instance.new("ScreenGui")
    gui.Name = "DBHub_Kill"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.DisplayOrder = 9999
    -- Hide from the game's GUI scanners: prefer the executor hidden container,
    -- and protect it from CoreGui enumeration where the executor supports it.
    pcall(function()
        gui.Parent = (gethui and gethui()) or game:GetService("CoreGui")
    end)
    if not gui.Parent then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end
    pcall(function()
        local protect = (syn and syn.protect_gui) or protect_gui
        if protect then protect(gui) end
    end)
    _G.__DBHub_KillGui = gui

    local btn = Instance.new("TextButton")
    btn.Size = UDim2.fromOffset(104, 30)
    btn.Position = UDim2.new(0.5, -52, 0, 6)
    btn.BackgroundColor3 = Color3.fromRGB(190, 40, 40)
    btn.Text = "DESTROY HUB"
    btn.TextColor3 = Color3.new(1,1,1)
    btn.Font = Enum.Font.GothamBold
    btn.TextSize = 12
    btn.BorderSizePixel = 0
    btn.Parent = gui
    Instance.new("UICorner", btn).CornerRadius = UDim.new(0, 6)
    btn.MouseButton1Click:Connect(function() pcall(Unload) end)
end

--// ═══════════════════════════  RAYFIELD GEN 2  ══════════════════════
local okUI, Rayfield = pcall(function()
    return loadstring(game:HttpGet("https://sirius.menu/gen2"))()
end)

local function runHeadless(reason)
    warn("[Death Ball Hub] " .. reason .. " — running headless. Tweak via getgenv().DeathBallHub_Config.")
    if getgenv then getgenv().DeathBallHub_Config = Config end
    makeKillButton()
    startParryLoop(); startESPLoop(); startMovementLoops(); startVisualLoops(); startAntiAFK()
    startNoCooldownLoop(); startCosmeticsLoop(); startFarmLoop(); startServerHopLoop()
    if getgenv then
        local g = getgenv(); g.DeathBallHub_Loaded = true; g.DeathBallHub_Unload = Unload
    end
end

if not okUI or not Rayfield then
    runHeadless("Rayfield Gen 2 failed to load")
    return
end

-- Build the window; if even this fails, fall back to headless.
local Window = select(2, pcall(function()
    return Rayfield:CreateWindow({
        name          = "Death Ball Hub",
        subtitle      = "built from game dump",
        theme         = "cobalt",
        sidebarLayout = true,
        showName      = "Death Ball",
    })
end))
if not Window then
    runHeadless("Rayfield window creation failed")
    return
end
WindowRef = Window

_G.__DBHub_Notify = function(t, c, d)
    pcall(function() Window:Notify({ title = t, content = c, duration = d or 2 }) end)
end

-- ── Safe element builders ───────────────────────────────────────────
-- Every Rayfield call is pcall-guarded so one odd signature on a given
-- build can never abort the whole hub. Returns the handle or nil.
local function Tab(name, icon)
    local ok, t = pcall(function() return Window:CreateTab({ name = name, icon = icon }) end)
    if ok and t then return t end
    -- fall back to no-icon
    local ok2, t2 = pcall(function() return Window:CreateTab({ name = name }) end)
    return ok2 and t2 or nil
end
local function Section(tab, name)
    if not tab then return end
    pcall(function() tab:CreateSection({ name = name }) end)
end
local function Button(tab, props)
    if not tab then return end
    pcall(function() return tab:CreateButton(props) end)
end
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
local function Dropdown(tab, props)
    if not tab then return nil end
    local ok, h = pcall(function() return tab:CreateDropdown(props) end)
    return ok and h or nil
end
local function Text(tab, props)
    if not tab then return end
    -- "Text" element signature isn't in the docs; try a few shapes.
    if pcall(function() return tab:CreateText(props) end) then return end
    if pcall(function() return tab:CreateParagraph(props) end) then return end
    pcall(function() return tab:CreateText({ name = props.name or props.title }) end)
end

-- Common keycodes offered where a key must be chosen (documented Dropdown).
local KEY_CHOICES = { "E","Q","F","R","T","G","V","C","X","Z","LeftShift","RightShift","LeftControl","B","H" }

-- ── COMBAT TAB ──────────────────────────────────────────────────────
local Combat = Tab("Combat", 93364949241311)
Section(Combat, "Auto Parry")
Toggle(Combat, { name = "Auto Parry", description = "Auto-deflect the ball (simulates real M1 input)",
    value = false, callback = function(v) Config.AutoParry = v end })
Dropdown(Combat, { name = "Parry Mode", options = { "Smart", "Attribute", "Velocity", "Distance" },
    value = "Smart", callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.ParryMode = v end
    end })
Toggle(Combat, { name = "Only When Targeted", description = "Only parry when the ball is aimed at you",
    value = true, callback = function(v) Config.OnlyWhenTargeted = v end })
Toggle(Combat, { name = "Ping Prediction", description = "Add live ping to the deflect window",
    value = true, callback = function(v) Config.PingPrediction = v end })
Slider(Combat, { name = "Extra Lead", range = { 0, 200 }, increment = 1, value = 30, suffix = "ms",
    callback = function(v) Config.ExtraBufferMs = v end })
Slider(Combat, { name = "Hit Distance", description = "Distance mode / safety net", range = { 4, 60 },
    increment = 1, value = 18, suffix = " studs", callback = function(v) Config.HitDistance = v end })
Slider(Combat, { name = "Max Parry Rate", range = { 4, 40 }, increment = 1, value = 18, suffix = " Hz",
    callback = function(v) Config.MaxParryHz = v end })
Slider(Combat, { name = "Directness Cone",
    description = "How dead-on the ball must be before parrying. Lower = more patient / ignores wall-bounces passing near you.",
    range = { 4, 60 }, increment = 1, value = 16, suffix = "°",
    callback = function(v) Config.VelocityAngle = v end })

Section(Combat, "Infinite Block / No Cooldown")
Text(Combat, { name = "Heads up",
    title = "Heads up",
    body  = "Removes OUR rate limit and zeroes the client-side deflect-cooldown attributes so you can block back-to-back. The SERVER still decides whether each deflect counts, so spamming won't make you invincible — it just means we never sit out a cooldown. Leave Human Mode ON with this; a perfectly-timed block every single time is the #1 auto-parry tell.",
    content = "Removes our rate limit + zeroes the client-side deflect cooldown. Server still validates each deflect. Keep Human Mode on." })
Toggle(Combat, { name = "Infinite Block (No Cooldown)",
    description = "Block as fast as the game allows (removes our throttle + client cooldown gate)",
    value = false, callback = function(v) Config.InfBlock = v end })

Section(Combat, "Max Parry Spam")
Text(Combat, { name = "The real max",
    title = "The real max",
    body  = "The ceiling is the SERVER's deflect cooldown (workspace BallDeflectCooldown), read live each round. Max Spam fires at exactly that cadence — faster is physically rejected, so this is the mathematical best a legit input path can reach. It's raw throughput, not stealth: a perfect machine-gun block is the biggest auto-parry tell, so use it on a private server / throwaway if detection matters.",
    content = "Fires at exactly the server's live deflect cooldown — the true max. Raw speed, not stealth." })
Toggle(Combat, { name = "Max Parry Spam",
    description = "Deflect at exactly the server's live cooldown (the hard ceiling)",
    value = false, callback = function(v) Config.MaxSpam = v end })
Toggle(Combat, { name = "Spam Only When Threatened",
    description = "Only machine-gun while a ball is actually closing on you (cleaner)",
    value = true, callback = function(v) Config.MaxSpamOnlyThreat = v end })

Section(Combat, "Stealth (Anti-Cheat)")
Text(Combat, { name = "How detection works",
    title = "How detection works",
    body  = "Death Ball flags auto-parry server-side by TIMING STATISTICS (reaction too fast, timing too consistent, 100% success). Human Mode randomizes timing and can skip a few parries so it blends in. It can't disable the anti-cheat — nothing client-side can — it only keeps you under the threshold.",
    content = "Death Ball detects auto-parry by timing statistics. Human Mode randomizes timing to stay under the threshold (it can't disable the anti-cheat)." })
Toggle(Combat, { name = "Human Mode", description = "Randomize reaction timing so parries aren't robotically consistent",
    value = true, callback = function(v) Config.HumanMode = v end })
Slider(Combat, { name = "Reaction Spread",
    description = "Randomness in when the parry fires. Higher = more human / more varied.",
    range = { 0, 160 }, increment = 5, value = 70, suffix = "ms",
    callback = function(v) Config.ReactionSpreadMs = v end })
Slider(Combat, { name = "Miss Chance",
    description = "Deliberately skip this %% of parries. 3-8%% looks human; 0 = never miss.",
    range = { 0, 25 }, increment = 1, value = 0, suffix = "%",
    callback = function(v) Config.MissChancePct = v end })
Toggle(Combat, { name = "Notify On Parry", value = false,
    callback = function(v) Config.NotifyOnParry = v end })

Section(Combat, "Manual")
Toggle(Combat, { name = "Spam On Hold", description = "Hold the manual key to spam deflect",
    value = false, callback = function(v) Config.SpamOnHold = v end })
Dropdown(Combat, { name = "Manual Parry Key", options = KEY_CHOICES, value = "E",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        local kc = v and Enum.KeyCode[v]
        if kc then Config.ManualParryKey = kc end
    end })

-- ── ESP TAB ─────────────────────────────────────────────────────────
local EspTab = Tab("ESP", 10709769488)
Section(EspTab, "Ball")
Toggle(EspTab, { name = "Ball ESP", description = "Highlight + distance/speed/target label",
    value = false, callback = function(v) Config.BallESP = v if not v then cleanBallESP() end end })
Toggle(EspTab, { name = "Ball Chams", description = "Solid see-through fill on the ball",
    value = false, callback = function(v) Config.BallChams = v end })

Section(EspTab, "Players")
if not hasDrawing then
    Text(EspTab, { name = "Note", title = "Note",
        body = "No Drawing API on this executor — only Highlight-based ESP works (Boxes/Names/Tracers off).",
        content = "No Drawing API on this executor — only Highlight-based ESP works." })
end
Toggle(EspTab, { name = "Player ESP", value = false, callback = function(v) Config.PlayerESP = v end })
Toggle(EspTab, { name = "Boxes",    value = true,  callback = function(v) Config.ESP_Boxes = v end })
Toggle(EspTab, { name = "Names",    value = true,  callback = function(v) Config.ESP_Names = v end })
Toggle(EspTab, { name = "Health",   value = true,  callback = function(v) Config.ESP_Health = v end })
Toggle(EspTab, { name = "Distance", value = true,  callback = function(v) Config.ESP_Distance = v end })
Toggle(EspTab, { name = "Tracers",  value = false, callback = function(v) Config.ESP_Tracers = v end })
Toggle(EspTab, { name = "Highlight (Chams)", value = false, callback = function(v) Config.ESP_Highlight = v end })
Toggle(EspTab, { name = "Glow Ball Target", description = "Red-glow whoever the ball is chasing",
    value = false, callback = function(v) Config.ESP_TargetGlow = v end })
Toggle(EspTab, { name = "Use Team Color", value = false, callback = function(v) Config.ESP_TeamColor = v end })
Slider(EspTab, { name = "Max Distance", range = { 100, 3000 }, increment = 50, value = 1200, suffix = " studs",
    callback = function(v) Config.ESP_MaxDistance = v end })

-- ── MOVEMENT TAB ────────────────────────────────────────────────────
local Move = Tab("Movement", 11419719842)
Section(Move, "Speed / Jump")
Toggle(Move, { name = "WalkSpeed", value = false, callback = function(v)
    Config.WalkSpeedOn = v
    if not v then local h = getHum() if h then pcall(function() h.WalkSpeed = 16 end) end end
end })
Slider(Move, { name = "WalkSpeed Value", range = { 16, 120 }, increment = 1, value = 16,
    callback = function(v) Config.WalkSpeed = v end })
Toggle(Move, { name = "JumpPower", value = false, callback = function(v)
    Config.JumpPowerOn = v
    if not v then local h = getHum() if h then pcall(function() h.JumpPower = 50 end) end end
end })
Slider(Move, { name = "JumpPower Value", range = { 50, 300 }, increment = 1, value = 50,
    callback = function(v) Config.JumpPower = v end })
Toggle(Move, { name = "Infinite Jump", value = false, callback = function(v) Config.InfiniteJump = v end })
Section(Move, "Dodge")
Toggle(Move, { name = "Spinbot", description = "Spin your character to dodge/juke",
    value = false, callback = function(v) Config.Spinbot = v end })
Slider(Move, { name = "Spin Speed", range = { 5, 120 }, increment = 1, value = 40,
    callback = function(v) Config.SpinbotSpeed = v end })

-- ── VISUALS TAB ─────────────────────────────────────────────────────
local Vis = Tab("Visuals", 10734896206)
Section(Vis, "Camera")
Toggle(Vis, { name = "Custom FOV", value = false, callback = function(v)
    Config.FOVOn = v
    if not v then pcall(function() Camera.FieldOfView = savedFOV end) end
end })
Slider(Vis, { name = "FOV", range = { 40, 120 }, increment = 1, value = 70,
    callback = function(v) Config.FOV = v end })
Section(Vis, "World")
Toggle(Vis, { name = "Full Bright", value = false, callback = function(v) Config.FullBright = v end })
Toggle(Vis, { name = "Remove Particles (FPS)", description = "Disable others' hit particles",
    value = false, callback = function(v) Config.RemoveParticles = v end })

-- ── FARM TAB ────────────────────────────────────────────────────────
local FarmTab = Tab("Farm", 7733955511)
Text(FarmTab, { name = "How the farm works",
    title = "How the farm works",
    body  = "AFK autoplay. It parries incoming balls through the real input path (same as auto-parry), and between rounds it walks to the entry pad to re-queue. Movement uses Humanoid:MoveTo / pathfinding — no teleport-to-win, no protected remotes. Humanize adds small pauses and wander so it doesn't look like a frozen bot. If the pad isn't auto-found, stand on it and press \"Set Pad = My Position\".",
    content = "AFK autoplay: parries the round, then walks to the pad to re-queue. Real movement + real input only." })

Section(FarmTab, "Auto Farm")
Toggle(FarmTab, { name = "Auto Farm", description = "Play matches automatically while AFK",
    value = false, callback = function(v) Config.AutoFarm = v end })
Toggle(FarmTab, { name = "Walk To Pad Between Rounds",
    description = "Path to the entry pad (the blue thing) to re-queue",
    value = true, callback = function(v) Config.FarmWalkToPad = v end })
Toggle(FarmTab, { name = "Humanize", description = "Small pauses + wander so it isn't a robotic statue",
    value = true, callback = function(v) Config.FarmHumanize = v end })
Button(FarmTab, { name = "Set Pad = My Position",
    description = "Stand on the entry pad, then press this to lock it in",
    callback = function()
        local _, hrp = getHum()
        if hrp then
            Config.PadPosition = hrp.Position
            if _G.__DBHub_Notify then _G.__DBHub_Notify("Farm", "Pad set to your position.", 3) end
        end
    end })
Button(FarmTab, { name = "Clear Pad (auto-detect)",
    callback = function()
        Config.PadPosition = nil
        if _G.__DBHub_Notify then _G.__DBHub_Notify("Farm", "Pad cleared — auto-detecting.", 3) end
    end })

Section(FarmTab, "Boss Farm")
Text(FarmTab, { name = "Boss info",
    title = "Boss info",
    body  = "Death Ball has a boss/event mode (CursedSpirit, Ryuk, TheStatue, VillainMech, WitchSisters…) entered through a portal — \"follow the red beam to the portal\". With Boss Farm on, when a portal is open the farm walks into it and parries the boss. Bosses only appear during events / when the portal is open; use Server Hop → Find Boss to search servers for an open one.",
    content = "Enters the boss portal when open and parries the boss. Bosses need an open portal (events)." })
Toggle(FarmTab, { name = "Boss Farm", description = "Enter the boss portal and farm the boss",
    value = false, callback = function(v) Config.BossFarm = v end })
Toggle(FarmTab, { name = "Auto-Enter Portal", value = true,
    callback = function(v) Config.BossAutoEnter = v end })

Section(FarmTab, "Server Hop")
Text(FarmTab, { name = "Server hop note",
    title = "Server hop note",
    body  = "Hops you to a fresh server of the same game so the farm keeps going — when the server is dead/empty, when you die (if enabled), or to hunt an open boss portal. It never checks WHO is in a server; it only looks at player count and whether a boss is available.",
    content = "Hops to a fresh server to keep farming (dead server / on death / to find a boss). Doesn't inspect who's present." })
Toggle(FarmTab, { name = "Server Hop", description = "Allow the farm to change servers",
    value = false, callback = function(v) Config.ServerHop = v end })
Toggle(FarmTab, { name = "Hop On Death", description = "Jump to a fresh server when you die (needs Server Hop)",
    value = false, callback = function(v) Config.FarmRejoinOnDeath = v end })
Toggle(FarmTab, { name = "Hop To Find Boss", description = "Keep hopping until a boss portal is open (needs Server Hop)",
    value = false, callback = function(v) Config.HopFindBoss = v end })
Slider(FarmTab, { name = "Hop If Players Below", range = { 1, 12 }, increment = 1, value = 2, suffix = " players",
    callback = function(v) Config.HopWhenEmptyBelow = v end })
Button(FarmTab, { name = "Hop Now", callback = function() pcall(hopServer) end })

-- ── SKINS TAB ───────────────────────────────────────────────────────
local Skins = Tab("Skins", 10723379683)
Text(Skins, { name = "About skins",
    title = "About skins",
    body  = "In Death Ball, which sword/skin you actually equip (Excalibur, Avalon, Galatine, Void Wing, Solar Crusader…) is decided and streamed by the SERVER and tied to what you own, so a client can't just \"equip\" one it doesn't have without getting flagged. These are safe LOCAL skins: they recolor your sword, add a trail, chams your own body and repaint the ball on YOUR screen only. Nobody else sees them, and nothing is sent to the server.",
    content = "Real equipping is server-side/ownership-gated. These are safe LOCAL cosmetics (your screen only): sword recolor/trail, self chams, ball repaint." })

Section(Skins, "Sword")
Toggle(Skins, { name = "Sword Trail", description = "Add a colored trail to your sword",
    value = false, callback = function(v) Config.SwordTrail = v if not v then cleanSwordTrail() end end })
Dropdown(Skins, { name = "Trail Color", options = COLOR_CHOICES, value = "Cyan",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.SwordTrailColor = v end
    end })

Section(Skins, "Self")
Toggle(Skins, { name = "Self Chams", description = "Glow your own character a solid color",
    value = false, callback = function(v) Config.SelfChams = v end })
Dropdown(Skins, { name = "Chams Color", options = COLOR_CHOICES, value = "Cyan",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.SelfChamsColor = v end
    end })

Section(Skins, "Ball")
Toggle(Skins, { name = "Ball Skin (recolor)", description = "Repaint the death ball on your screen",
    value = false, callback = function(v) Config.BallSkin = v end })
Dropdown(Skins, { name = "Ball Color", options = COLOR_CHOICES, value = "Red",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.BallSkinColor = v end
    end })

-- ── SETTINGS TAB ────────────────────────────────────────────────────
local Set = Tab("Settings", 10734950309)
Section(Set, "Misc")
Toggle(Set, { name = "Anti-AFK", value = true, callback = function(v) Config.AntiAFK = v end })
Dropdown(Set, { name = "Toggle UI Key", options = KEY_CHOICES, value = "RightShift",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        local kc = v and Enum.KeyCode[v]
        if kc then Config.ToggleUIKey = kc end
    end })
Button(Set, { name = "Rejoin Server", callback = function()
    safe(function() game:GetService("TeleportService"):Teleport(game.PlaceId, LocalPlayer) end)
end })
Button(Set, { name = "Unload Hub", callback = function() pcall(Unload) end })
Section(Set, "About")
Text(Set, { name = "Death Ball Hub",
    title = "Death Ball Hub",
    body = "Deflect = simulated real input (no honeypot remotes). Kill switch: End key, DESTROY button, or getgenv().DeathBallHub_Unload().",
    content = "Deflect uses simulated real input. Kill switch: End key / DESTROY button / getgenv().DeathBallHub_Unload()." })

--// ══════════════════════════  GLOBAL KEYS  ══════════════════════════
-- The parry loop reads ParryState.spamHolding to know when to spam-on-hold.
Maid:conn(UserInputService.InputBegan:Connect(function(input, gp)
    if input.KeyCode == Config.ManualParryKey then ParryState.spamHolding = true end
    if gp then return end
    if input.KeyCode == Enum.KeyCode.End then
        pcall(Unload); return
    end
    if input.KeyCode == Config.ToggleUIKey then
        pcall(function()
            if Window.ToggleHide then Window:ToggleHide()
            elseif Window.Hide and Window.Show then
                if Window.__dbHidden then Window:Show() else Window:Hide() end
                Window.__dbHidden = not Window.__dbHidden
            end
        end)
    end
    -- single-press manual parry (when not in spam-on-hold mode)
    if input.KeyCode == Config.ManualParryKey and not Config.SpamOnHold then
        doDeflect()
    end
end))
Maid:conn(UserInputService.InputEnded:Connect(function(input)
    if input.KeyCode == Config.ManualParryKey then ParryState.spamHolding = false end
end))

--// ════════════════════════════  START  ══════════════════════════════
makeKillButton()
startParryLoop()
startESPLoop()
startMovementLoops()
startVisualLoops()
startAntiAFK()
startNoCooldownLoop()
startCosmeticsLoop()
startFarmLoop()
startServerHopLoop()

if getgenv then
    local g = getgenv()
    g.DeathBallHub_Loaded = true
    g.DeathBallHub_Unload = Unload
    g.DeathBallHub_Config = Config
end

pcall(function()
    Window:Notify({ title = "Death Ball Hub", content = "Loaded. Auto Parry is in the Combat tab.", duration = 5 })
end)
