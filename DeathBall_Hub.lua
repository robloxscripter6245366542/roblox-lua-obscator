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
local CollectionService  = game:GetService("CollectionService")
local Lighting           = game:GetService("Lighting")
local StarterGui         = game:GetService("StarterGui")
local GuiService         = game:GetService("GuiService")
local Stats              = game:FindService("Stats")

local LocalPlayer        = Players.LocalPlayer
local Camera             = Workspace.CurrentCamera

--// ─────────────────────  EXECUTOR COMPAT LAYER  ─────────────────────
-- Different executors (Delta, Volt, Xeno, Potassium, Synapse, Fluxus, AWP,
-- Codex, Krnl, Wave, Solara, Swift, Electron, Hydrogen, Macsploit/Hydrogen-M,
-- Celery, Arceus, …) expose different globals. We never assume a specific one:
-- every capability is feature-detected with graceful fallbacks, so the hub runs
-- anywhere that supports the baseline (loadstring + a mouse-click or
-- VirtualInputManager). Missing capabilities just disable the feature that needs
-- them instead of erroring the whole script.
local Compat = {}
do
    -- Resolve the global environment safely. getgenv() is the executor's shared
    -- global table (where mouse1click, gethui, writefile, … live); fall back to
    -- getfenv(0), then _G. Each step is pcall-guarded so an executor that
    -- sandboxes one of them can never crash the hub at load.
    local ENV = _G or {}
    do
        local ok, e = pcall(function() return getgenv and getgenv() end)
        if ok and type(e) == "table" then ENV = e
        else
            local ok2, e2 = pcall(function() return getfenv and getfenv(0) end)
            if ok2 and type(e2) == "table" then ENV = e2 end
        end
    end
    -- Read a named global by name, tolerating any access error.
    local function G(name)
        local ok, v = pcall(function() return ENV[name] end)
        if ok and v ~= nil then return v end
        local ok2, v2 = pcall(function() return _G and _G[name] end)
        if ok2 then return v2 end
        return nil
    end
    local function firstFn(...)                 -- first callable from a list of values
        for _, f in ipairs({ ... }) do if type(f) == "function" then return f end end
        return nil
    end
    local synTbl = G("syn")

    -- Executor name (best-effort, for the UI + tuning).
    Compat.name = (function()
        local f = firstFn(G("identifyexecutor"), G("getexecutorname"))
        if f then local ok, a = pcall(f); if ok and a then return tostring(a) end end
        if G("Delta") ~= nil then return "Delta" end
        if G("Xeno") ~= nil then return "Xeno" end
        if G("fluxus") ~= nil then return "Fluxus" end
        if synTbl ~= nil then return "Synapse" end
        if G("KRNL_LOADED") ~= nil then return "KRNL" end
        return "Unknown"
    end)()

    -- HTTP GET across the common request APIs.
    local httpG = G("http")
    local synReq  = (synTbl and synTbl.request) or (httpG and httpG.request)
    local fluxTbl = G("fluxus")
    local httpReq = firstFn(G("http_request"), G("request"),
                            (fluxTbl and fluxTbl.request), synReq)
    function Compat.httpGet(url)
        -- 1) game:HttpGet (most executors hook this)
        local ok, res = pcall(function() return game:HttpGet(url) end)
        if ok and type(res) == "string" and #res > 0 then return res end
        -- 2) a request() style API returning {Body=...}
        if httpReq then
            local ok2, resp = pcall(httpReq, { Url = url, Method = "GET" })
            if ok2 and type(resp) == "table" and resp.Body then return resp.Body end
        end
        -- 3) HttpGetAsync
        local ok3, res3 = pcall(function() return game:HttpGetAsync(url) end)
        if ok3 and type(res3) == "string" then return res3 end
        return nil
    end

    -- Hidden-GUI container + protection (so the game's GUI scanners don't see us).
    local gethuiFn = firstFn(G("gethui"), G("get_hidden_gui"))
    function Compat.hiddenParent()
        if gethuiFn then local ok, h = pcall(gethuiFn); if ok and h then return h end end
        return nil
    end
    local protectFn = firstFn((synTbl and synTbl.protect_gui), G("protect_gui"))
    function Compat.protect(gui)
        if protectFn then pcall(protectFn, gui) end
    end

    -- Mouse click helpers (for the deflect). Collected once; doDeflect walks them.
    Compat.mouse1click   = firstFn(G("mouse1click"))
    Compat.mouse1press   = firstFn(G("mouse1press"))
    Compat.mouse1release = firstFn(G("mouse1release"))

    -- Folder creation + filesystem (multi-client sync shares a JobId via a file).
    Compat.makefolder = firstFn(G("makefolder"), G("make_folder"))
    Compat.writefile = firstFn(G("writefile"))
    Compat.readfile  = firstFn(G("readfile"))
    Compat.isfile    = firstFn(G("isfile"))
    Compat.setclipboard = firstFn(G("setclipboard"), G("toclipboard"),
                                  (synTbl and synTbl.write_clipboard))

    -- Drawing API availability (ESP overlay).
    local drawTbl = G("Drawing")
    Compat.hasDrawing = type(drawTbl) == "table" and type(drawTbl.new) == "function"

    -- VirtualInputManager reachable? (click fallback for the deflect)
    local vimOk = pcall(function() return game:GetService("VirtualInputManager") end)

    -- ── Capability flags: the UI only builds a feature if its capability is
    --    present, so an executor that lacks something simply won't show it.
    --    Re-running the hub on a different executor re-detects and rebuilds.
    Compat.caps = {
        Click   = (Compat.mouse1click ~= nil)
                  or (Compat.mouse1press ~= nil and Compat.mouse1release ~= nil)
                  or vimOk,                         -- deflect / parry / farm / curve
        Drawing = Compat.hasDrawing,                -- Drawing-based ESP (boxes/names/tracers)
        Http    = (synReq ~= nil) or (httpReq ~= nil) or true, -- http (Rayfield UI, targeted hop)
        Teleport= pcall(function() return game:GetService("TeleportService") end), -- server hop
        HiddenUI= (gethuiFn ~= nil),                -- stealth GUI container
        FileSystem = (Compat.writefile ~= nil and Compat.readfile ~= nil), -- multi-client sync
    }
end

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

    -- Movement (NOTE: raw WalkSpeed/JumpPower overrides were removed — the game's
    -- MovementHandler owns speed, so a client override is detected as Exploiting
    -- and reverted anyway. Evade Dash below is a legit-speed replacement.)
    InfiniteJump       = false,
    Spinbot            = false,
    SpinbotSpeed       = 40,          -- rad/s
    EvadeDash          = false,       -- enable the manual dash keybind
    EvadeDashKey       = Enum.KeyCode.Q,
    EvadeDashStuds     = 14,          -- how far the dash step goes (at legit walk speed)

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

    -- Rapid Parry (fire at the server's live deflect cooldown — the true ceiling).
    -- Always threat-gated (never machine-guns an empty round) and jittered so the
    -- timing isn't perfectly periodic — that constant-period pattern is exactly
    -- what the "Cheating:Auto Parry" detector keys on.
    MaxSpam            = false,        -- (kept key name) = Rapid Parry toggle
    MaxSpamMarginMs    = 6,            -- small base slack over the live cooldown so we never undershoot
    MaxSpamJitterMs    = 25,           -- random extra added each shot to break the periodicity

    -- Auto Farm (AFK autoplay: parry through the round, then walk to the pad to re-enter)
    AutoFarm           = false,
    FarmHumanize       = true,         -- add tiny human-like pauses/wander so it isn't robotic
    FarmWalkToPad      = true,         -- when in lobby, path to the entry pad to queue
    FarmRejoinOnDeath  = false,        -- hop to a fresh server if we die (fresh round faster)
    PadPosition        = nil,          -- Vector3 of the entry pad ("blue thing"); auto-found or set

    -- Auto Curve (aim the camera at a target when deflecting so the ball curves
    -- toward them — the game derives the deflect direction from the camera look
    -- vector / GetCameraLookVector, so this needs no remote)
    AutoCurve          = false,
    CurveMode          = "At Target",  -- "At Target" | "Direction" — aim at a player, or a fixed/random way
    CurveTarget        = "Nearest",    -- (At Target) "Nearest" | "Lowest HP" | "Most Threatened" | "Random"
    CurveDirection     = "Random",     -- (Direction) "Random" | "Left" | "Right" | "Up" | "Down" | "Forward" | "Back"
    CurveSmooth        = true,         -- tween the camera (looks human) vs hard snap
    CurveStrength      = 1.0,          -- 0..1 blend toward the aim

    -- Multi-Client Sync (multi-boxing: get several of YOUR clients into the same
    -- server to farm together). Uses the executor filesystem to share this game's
    -- JobId between clients on the same PC; others teleport to it. You still open
    -- each client/account yourself — a script can't launch Roblox windows.
    MultiAutoJoin      = false,        -- periodically join the shared server if not already in it

    -- Boss Farm (enter the event/boss portal and farm the boss with auto-parry)
    BossFarm           = false,
    BossAutoEnter      = true,         -- walk into the portal when it's open

    -- Auto Dodge (sidestep incoming hazards/projectiles while still parrying —
    -- movement and parry are independent channels, so it dodges AND blocks at once)
    AutoDodge          = false,
    DodgeRadius        = 26,           -- studs; react to hazards closing within this
    DodgeBossOnly      = false,        -- only auto-dodge while in a boss fight

    -- Server Hop (generic: continue the farm on AFK-kick / dead/empty server / to find a boss)
    ServerHop          = false,
    HopWhenEmptyBelow  = 2,            -- hop if player count drops below this (dead server)
    HopFindBoss        = false,        -- keep hopping until a boss portal is available

    -- Misc
    AntiAFK            = true,
    ToggleUIKey        = Enum.KeyCode.RightShift,
    PanicButton        = false,       -- off: no on-screen kill pill (use Combat→Unload, End key, or Settings)
    Debug              = false,       -- live diagnostic HUD: what the hub sees (ball/vel/target)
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
    ballTargetsMe= nil,   -- game's authoritative targeting (bool), nil if unknown
    ballFromGame = false, -- true when ball came from CURRENT_ACTIVE_BALL (not heuristic)
}

--// ──────────────────────────  GAME API BRIDGE  ──────────────────────
-- Death Ball's own ball-cam and HUD markers read the active ball from
-- ReplicatedStorage.Actions.CURRENT_ACTIVE_BALL (an Action = a replicated state
-- object with :Get()/.Value/.Changed). The resolved ball object exposes .Object
-- (its physical Model/Part), .Position/.CFrame/.LookVector, and the method
-- :isTargettingLocalPlayer(). We READ that state — no remote is fired, so this is
-- passive and safe (identical to what the game UI does) — to get the game's
-- authoritative ball + targeting, and fall back to a workspace heuristic if the
-- obfuscated module can't be resolved on this client/executor.
local GameAPI = {}
do
    local RS = game:GetService("ReplicatedStorage")
    local _actions, _tried = nil, false

    -- Resolve (once, cached) the Actions module table.
    local function actions()
        if _actions ~= nil or _tried then return _actions end
        _tried = true
        local mod = RS:FindFirstChild("Actions")
        if mod and mod:IsA("ModuleScript") then
            _actions = safe(function() return require(mod) end) or nil
        end
        return _actions
    end

    -- Get the Action object registered under `name`, trying the common shapes.
    local function actionObj(name)
        local A = actions()
        if not A then return nil end
        local obj = safe(function() return A[name] end)
        if obj ~= nil then return obj end
        obj = safe(function() return A:Get(name) end)
        if obj ~= nil then return obj end
        -- some frameworks split into Client/Server tables
        local client = safe(function() return A.Client end)
        if type(client) == "table" or type(client) == "userdata" then
            obj = safe(function() return client[name] end)
            if obj ~= nil then return obj end
        end
        return nil
    end

    -- Read an Action object's current value across the common shapes.
    local function actionValue(obj)
        if obj == nil then return nil end
        local tv = type(obj)
        if tv ~= "table" and tv ~= "userdata" then return obj end  -- already a value
        local v = safe(function() return obj:Get() end)
        if v ~= nil then return v end
        v = safe(function() return obj.Value end)
        if v ~= nil then return v end
        v = safe(function() return obj.Raw end)
        if v ~= nil then return v end
        return obj   -- maybe the object itself IS the ball wrapper
    end

    -- Resolve any ball-ish value (BasePart / Model / wrapped class / id) to a BasePart.
    local function toPart(v, depth)
        depth = depth or 0
        if v == nil or depth > 4 then return nil end
        local tv = typeof and typeof(v) or type(v)
        if tv == "Instance" then
            if v:IsA("BasePart") then return v end
            if v:IsA("Model") then
                return v.PrimaryPart
                    or safe(function() return v:FindFirstChildWhichIsA("BasePart") end)
            end
            return safe(function() return v:FindFirstChildWhichIsA("BasePart", true) end)
        end
        if type(v) == "table" then
            for _, key in ipairs({ "Object", "Instance", "Model", "Root", "Part", "Ball", "_model", "_object" }) do
                local sub = safe(function() return v[key] end)
                if sub ~= nil and sub ~= v then
                    local p = toPart(sub, depth + 1)
                    if p then return p end
                end
            end
        end
        return nil
    end

    -- Is this ball wrapper/value targeting the local player? Returns true/false, or
    -- nil when the game gives us no target info (caller falls back to geometry).
    local function targetsMe(v)
        if type(v) == "table" then
            local m = safe(function() return v.isTargettingLocalPlayer end)
            if type(m) == "function" then
                local ok1, r1 = pcall(m, v)      -- method form
                if ok1 and type(r1) == "boolean" then return r1 end
                local ok2, r2 = pcall(m)         -- plain-fn form
                if ok2 and type(r2) == "boolean" then return r2 end
            end
            -- field named Target / CurrentTarget on the wrapper
            for _, key in ipairs({ "Target", "CurrentTarget", "_target" }) do
                local t = safe(function() return v[key] end)
                if t ~= nil then
                    local who = GameAPI.resolvePlayer(t)
                    if who == LocalPlayer then return true end
                    if who ~= nil then return false end
                end
            end
        end
        return nil
    end

    -- Resolve a player from a number(UserId)/string(name)/Instance.
    function GameAPI.resolvePlayer(t)
        if t == nil then return nil end
        local tv = typeof and typeof(t) or type(t)
        if tv == "number" then return Players:GetPlayerByUserId(t) end
        if tv == "string" then
            local p = Players:FindFirstChild(t)
            return (p and p:IsA("Player")) and p or nil
        end
        if tv == "Instance" then
            if t:IsA("Player") then return t end
            return Players:GetPlayerFromCharacter(t)
                or Players:GetPlayerFromCharacter(t.Parent)
        end
        return nil
    end

    -- Public: the game's authoritative active ball.
    -- Returns part (BasePart or nil), targetsMe (bool or nil), raw (wrapper/value).
    function GameAPI.activeBall()
        local obj = actionObj("CURRENT_ACTIVE_BALL")
        if obj == nil then return nil end
        local val = actionValue(obj)
        if val == nil then return nil end
        local part = toPart(val)
        if not part then return nil end
        return part, targetsMe(val), val
    end

    function GameAPI.available()
        return actions() ~= nil
    end
end

-- Does any attribute name on this part look ball-ish (target/speed/ball/deflect)?
local function hasBallAttr(inst)
    local ok, attrs = pcall(function() return inst:GetAttributes() end)
    if not ok or type(attrs) ~= "table" then return false end
    for k in pairs(attrs) do
        local lk = string.lower(tostring(k))
        if string.find(lk, "target", 1, true) or string.find(lk, "speed", 1, true)
           or string.find(lk, "ball", 1, true) or string.find(lk, "deflect", 1, true) then
            return true
        end
    end
    return false
end

-- Is this instance plausibly the game ball? HEURISTIC (no reliance on a fixed
-- name/attribute, since those vary): we accept a free-floating, reasonably small
-- BasePart that is either named/attributed like a ball, a sphere, or simply the
-- fast unanchored part that isn't a character/terrain/map piece.
local function looksLikeBall(inst)
    if not inst or not inst:IsA("BasePart") then return false end
    if inst:IsDescendantOf(Workspace.Terrain) then return false end
    -- exclude anything that belongs to a player's character
    if Players:GetPlayerFromCharacter(inst.Parent) then return false end
    local n = string.lower(inst.Name)
    local named = string.find(n, "ball", 1, true) ~= nil
    local attr  = hasBallAttr(inst)
    if named or attr then return true end
    -- geometry/motion fallback: small, unanchored, moving = probably the ball
    local okSize, sz = pcall(function() return inst.Size end)
    if not okSize then return false end
    local maxAxis = math.max(sz.X, sz.Y, sz.Z)
    if maxAxis > 12 then return false end                 -- too big to be the ball
    if inst.Anchored then return false end
    local v = safe(function() return inst.AssemblyLinearVelocity.Magnitude end) or 0
    local isSphere = (inst:IsA("Part") and inst.Shape == Enum.PartType.Ball)
                     or inst:FindFirstChildWhichIsA("SpecialMesh") ~= nil
    if isSphere and v > 8 then return true end
    if v > 40 then return true end                        -- a fast free part: treat as ball
    return false
end

-- Score a candidate ball so, if several exist, we pick the live/targeted one.
local function ballScore(inst)
    local s = 0
    if hasBallAttr(inst) then s = s + 4 end
    local n = string.lower(inst.Name)
    if string.find(n, "ball", 1, true) then s = s + 3 end
    if inst:IsA("Part") and inst.Shape == Enum.PartType.Ball then s = s + 1 end
    local v = safe(function() return inst.AssemblyLinearVelocity.Magnitude end) or 0
    if v > 5  then s = s + 1 end
    if v > 40 then s = s + 2 end                          -- the live ball flies fast
    return s
end

-- Find (and cache) the active ball. Re-scans only when needed — cheap in loop.
local function getBall()
    -- 1) PREFERRED: the game's own authoritative active ball (passive read).
    --    This is exact (no guessing) and also tells us if it targets us.
    local gPart, gMine = GameAPI.activeBall()
    if gPart and gPart.Parent then
        ParryState.ball         = gPart
        ParryState.ballTargetsMe = gMine          -- bool, or nil if game gave no info
        ParryState.ballFromGame = true
        ParryState.ballOk       = now()
        return gPart
    end

    -- 2) FALLBACK: cached heuristic ball still valid?
    local cached = ParryState.ball
    if cached and cached.Parent and looksLikeBall(cached) then
        ParryState.ballFromGame = false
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
    ParryState.ball          = best
    ParryState.ballTargetsMe = nil
    ParryState.ballFromGame  = false
    return best
end

-- Resolve many shapes of "target" value into a Player.
local function resolveToPlayer(v)
    if v == nil then return nil end
    local tv = typeof(v)
    if tv == "number" then
        return Players:GetPlayerByUserId(v)
    elseif tv == "string" then
        local p = Players:FindFirstChild(v)
        return (p and p:IsA("Player")) and p or nil
    elseif tv == "Instance" then
        if v:IsA("Player") then return v end
        return Players:GetPlayerFromCharacter(v) or Players:GetPlayerFromCharacter(v.Parent)
    end
    return nil
end

-- Returns the player the ball is currently targeting (or nil). Reads the real
-- names from this game (CurrentTarget) plus common variants, then any attribute
-- whose name contains "target", then a Target/CurrentTarget ObjectValue child.
local function getBallTarget(ball)
    if not ball then return nil end
    for _, key in ipairs({ "CurrentTarget", "TargetUserId", "Target", "TargetPlayer", "TargetId" }) do
        local p = resolveToPlayer(ball:GetAttribute(key))
        if p then return p end
    end
    -- fuzzy: any attribute whose name mentions "target"
    local ok, attrs = pcall(function() return ball:GetAttributes() end)
    if ok and type(attrs) == "table" then
        for k, val in pairs(attrs) do
            if string.find(string.lower(tostring(k)), "target", 1, true) then
                local p = resolveToPlayer(val)
                if p then return p end
            end
        end
    end
    -- ObjectValue child named Target/CurrentTarget
    for _, nm in ipairs({ "CurrentTarget", "Target" }) do
        local ov = ball:FindFirstChild(nm)
        if ov and ov:IsA("ObjectValue") and ov.Value then
            local p = Players:GetPlayerFromCharacter(ov.Value)
                   or Players:GetPlayerFromCharacter(ov.Value.Parent)
                   or (ov.Value:IsA("Player") and ov.Value)
            if p then return p end
        end
    end
    return nil
end

-- Three-way target read so we can tell "aimed at someone else" (never parry a
-- wall-bounce passing near me) apart from "no target info" (fall back to geometry).
local function getBallTargetState(ball)
    -- Trust the game's own targeting when the ball came from CURRENT_ACTIVE_BALL
    -- (exact :isTargettingLocalPlayer() / .Target result).
    if ParryState.ballFromGame and ball == ParryState.ball
       and ParryState.ballTargetsMe ~= nil then
        return ParryState.ballTargetsMe and "me" or "other"
    end
    local t = getBallTarget(ball)
    if t == LocalPlayer then return "me" end
    if t ~= nil then return "other" end
    return "unknown"
end

-- Perform the deflect by simulating the real Deflect input.
-- Confirmed from the dump: Core.Inputs.Deflect binds Mouse = MouseButton1 (PC),
-- ButtonR1 (gamepad), and a TOUCH button (mobile) — the on-screen "Deflect_Button"
-- under PlayerGui.INPUT_BUTTONS.TouchFrame. On mobile there is NO mouse, so a
-- simulated M1 does nothing; we must TAP the real Deflect button. We fire every
-- channel so whichever one the device/executor actually honours lands; the server
-- cooldown-gates deflects, so extra same-frame inputs are harmless.
local VIM = safe(function() return game:GetService("VirtualInputManager") end)
local UIS = safe(function() return game:GetService("UserInputService") end)
-- Platform detection: mobile (touch, no mouse) vs PC vs console (gamepad, no
-- touch/mouse). Mobile = the device has touch and no active mouse. This drives
-- whether we tap the on-screen Deflect button (mobile) or click the mouse (PC).
local function detectPlatform()
    local touch  = UIS and UIS.TouchEnabled or false
    local mouse  = UIS and UIS.MouseEnabled or false
    local kbd    = UIS and UIS.KeyboardEnabled or false
    local gamepad= UIS and UIS.GamepadEnabled or false
    if touch and not mouse and not kbd then return "Mobile" end
    if gamepad and not touch and not mouse then return "Console" end
    if mouse or kbd then return "PC" end
    return touch and "Mobile" or "PC"
end
local PLATFORM = detectPlatform()
local IS_TOUCH = (PLATFORM == "Mobile")
Compat.platform = PLATFORM

-- Find (and cache) the on-screen Deflect button GuiObject. The game names the
-- prefab "Deflect_Button"; we also accept any visible button whose name contains
-- "deflect" under the INPUT_BUTTONS GUI, then fall back to a PlayerGui-wide scan.
local _deflectBtn
local function findDeflectButton()
    if _deflectBtn and _deflectBtn.Parent then return _deflectBtn end
    local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
    if not pg then return nil end
    local roots = {}
    local ib = pg:FindFirstChild("INPUT_BUTTONS")
    if ib then roots[#roots + 1] = ib end
    roots[#roots + 1] = pg
    for _, root in ipairs(roots) do
        for _, d in ipairs(root:GetDescendants()) do
            if d:IsA("GuiButton") or d:IsA("ImageLabel") or d:IsA("ImageButton") then
                local n = string.lower(d.Name)
                if (n == "deflect_button" or string.find(n, "deflect", 1, true))
                   and d.Visible and d.AbsoluteSize.X > 4 then
                    _deflectBtn = d
                    return d
                end
            end
        end
    end
    return nil
end

-- Tap a GuiObject at its on-screen centre (touch + mouse, whichever the executor
-- honours). Returns true if any tap method was invoked without error.
local function tapGui(gui)
    if not (gui and VIM) then return false end
    local pos  = gui.AbsolutePosition
    local size = gui.AbsoluteSize
    local x = pos.X + size.X / 2
    local y = pos.Y + size.Y / 2
    local hit = false
    -- touch tap (mobile) — try the common VIM touch signatures
    if pcall(function() VIM:SendTouchEvent(1, 0, x, y); VIM:SendTouchEvent(1, 2, x, y) end) then
        hit = true
    end
    -- mouse-at-pixel also lands on the GUI button in most environments
    if pcall(function()
        VIM:SendMouseButtonEvent(x, y, 0, true,  game, 1)
        VIM:SendMouseButtonEvent(x, y, 0, false, game, 1)
    end) then hit = true end
    return hit
end

-- Returns (ok, methodsCSV) where methodsCSV lists the channels that were invoked.
local function doDeflect()
    local used = {}
    -- 0) MOBILE / primary: tap the real on-screen Deflect button at its position.
    --    This is the correct path on touch devices and also works on PC.
    local btn = findDeflectButton()
    if btn and tapGui(btn) then used[#used + 1] = "deflect-button-tap" end
    -- 1) executor one-shot click (PC; widest support, triggers UIS)
    if Compat.mouse1click then
        if pcall(Compat.mouse1click) then used[#used + 1] = "mouse1click" end
    end
    -- 2) press/release pair (PC)
    if Compat.mouse1press and Compat.mouse1release then
        if pcall(function() Compat.mouse1press(); Compat.mouse1release() end) then
            used[#used + 1] = "mouse1press/release"
        end
    end
    -- 3) VirtualInputManager mouse at screen centre (PC fallback)
    if VIM and not IS_TOUCH then
        local vp = (Camera and Camera.ViewportSize) or Vector2.new(800, 600)
        local cx, cy = vp.X / 2, vp.Y * 0.5
        if pcall(function()
            VIM:SendMouseButtonEvent(cx, cy, 0, true,  game, 1)
            VIM:SendMouseButtonEvent(cx, cy, 0, false, game, 1)
        end) then used[#used + 1] = "VIM-centre" end
    end
    if #used == 0 then return false, "none" end
    return true, table.concat(used, "+")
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

-- ── AUTO CURVE ──────────────────────────────────────────────────────
-- Death Ball derives a deflect's direction from the player's CAMERA look vector
-- (GetCameraLookVector / CalculateNewLookVector / ServerGetLookDirection), and the
-- ball then seeks that heading (TargetSeekLock / CurveSeekDelay). So to "curve"
-- the ball at an enemy we just point the camera at them at the instant we deflect
-- — no remote, pure client aim. CurveStrength blends the aim (1 = dead-on, lower
-- = a gentler curve).
local function myRoot()
    local c = LocalPlayer.Character
    return c and c:FindFirstChild("HumanoidRootPart")
end
local function enemyHRP(plr)
    local c = plr.Character
    local hrp = c and c:FindFirstChild("HumanoidRootPart")
    local hum = c and c:FindFirstChildOfClass("Humanoid")
    if hrp and hum and hum.Health > 0 then return hrp, hum end
    return nil
end
-- Pick who to curve the ball toward.
local function pickCurveTarget()
    local origin = myRoot()
    if not origin then return nil end
    local mode = Config.CurveTarget
    local best, bestScore
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            local hrp, hum = enemyHRP(plr)
            if hrp then
                local d = (hrp.Position - origin.Position).Magnitude
                local score
                if mode == "Lowest HP" then
                    score = -(hum.Health)                    -- lowest health first
                elseif mode == "Random" then
                    score = math.random()
                elseif mode == "Most Threatened" then
                    -- the player the ball is currently aimed at (finish them), else nearest
                    local ball = ParryState.ball
                    local tgt  = ball and getBallTarget(ball)
                    score = (tgt == plr) and 1e6 or -d
                else -- "Nearest"
                    score = -d
                end
                if not bestScore or score > bestScore then best, bestScore = hrp, score end
            end
        end
    end
    return best
end
-- Work out the world point to aim at for a chosen fixed/random direction.
local function curveDirectionPoint(cam, origin)
    local dir = Config.CurveDirection
    if dir == "Random" then
        local opts = { "Left", "Right", "Up", "Down", "Forward", "Back" }
        dir = opts[math.random(1, #opts)]
    end
    local cf = cam.CFrame
    local vec
    if     dir == "Left"    then vec = -cf.RightVector
    elseif dir == "Right"   then vec =  cf.RightVector
    elseif dir == "Up"      then vec =  cf.UpVector
    elseif dir == "Down"    then vec = -cf.UpVector
    elseif dir == "Back"    then vec = -cf.LookVector
    else                          vec =  cf.LookVector  end       -- Forward
    return origin.Position + vec * 60
end
-- Aim the camera (blended by strength) so the deflect curves. Called at deflect time.
local function applyCurveAim()
    if not Config.AutoCurve then return end
    local cam = Workspace.CurrentCamera
    local origin = myRoot()
    if not cam or not origin then return end
    local aimPoint
    if Config.CurveMode == "Direction" then
        aimPoint = curveDirectionPoint(cam, origin)
    else
        local targetHRP = pickCurveTarget()
        if not targetHRP then return end
        aimPoint = targetHRP.Position
    end
    local want = CFrame.lookAt(cam.CFrame.Position, aimPoint)
    local strength = math.clamp(Config.CurveStrength or 1, 0, 1)
    pcall(function() cam.CFrame = cam.CFrame:Lerp(want, strength) end)
end

-- Auto-parry loop (Heartbeat). Human-like: one parry per approach, fired at a
-- randomized moment before impact (never frame-perfect, never 100% consistent),
-- with an optional deliberate miss — the behaviour Death Ball's statistical
-- "Cheating:Auto Parry" detector looks for is exactly consistency, so we avoid it.
local function fireDeflect()
    applyCurveAim()               -- aim the curve the instant before we deflect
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

        -- Rapid Parry: fire at the server's live deflect cooldown — the real
        -- ceiling (faster is rejected). ALWAYS threat-gated: it only fires while a
        -- ball is genuinely closing on you, never on an empty round. Each shot's
        -- gap gets random jitter so the cadence isn't a perfectly flat period,
        -- which is the shape the "Cheating:Auto Parry" detector looks for.
        if Config.MaxSpam then
            local jitter = (math.random() * (Config.MaxSpamJitterMs or 0)) / 1000
            local gap = serverDeflectCooldown() + (Config.MaxSpamMarginMs / 1000) + jitter
            if t - S.lastParry >= gap then
                local ball = getBall()
                if ball and threatInfo(ball) ~= nil then fireDeflect() end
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

-- (Removed) The old Infinite Block loop wrote BallDeflectCooldown /
-- BallDeflectBlockTime onto workspace. Those are server-owned round settings, so
-- overwriting them client-side is flagged as "Glitch Abuse" AND does nothing (the
-- server re-validates every deflect). Rapid Parry replaces it: it just removes our
-- own throttle and fires at the server's real cadence on genuine threats — no
-- attribute tampering, nothing for the integrity check to see.

-- ── DIAGNOSTIC HUD ──────────────────────────────────────────────────
-- "Why won't it block?" is almost always (a) the ball isn't being detected or
-- (b) threatInfo is gating it out. This loop surfaces exactly what the hub sees
-- so the real values can be read off-screen and the detection tuned. Off by
-- default; toggled from Settings → Debug.
local function describePart(p)
    local v  = safe(function() return p.AssemblyLinearVelocity.Magnitude end) or 0
    local sz = safe(function() return p.Size end) or Vector3.zero
    local shape = (p:IsA("Part") and p.Shape == Enum.PartType.Ball) and "sphere" or p.ClassName
    local par = (p.Parent and p.Parent.Name) or "?"
    return string.format("%s [%s/%s] v=%d max=%.1f", p.Name, par, shape, math.floor(v), math.max(sz.X, sz.Y, sz.Z))
end
local function startDebugLoop()
    local L = Maid:loop()
    local last = 0
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive or not Config.Debug then return end
        local t = now()
        if t - last < 0.4 then return end
        last = t
        local notify = _G.__DBHub_Notify
        if not notify then return end
        local ball = getBall()
        if ball then
            local hrp = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
            local dist = hrp and (ball.Position - hrp.Position).Magnitude or -1
            local tti  = threatInfo(ball)
            local src = ParryState.ballFromGame and "GAME-API" or "heuristic"
            local msg = string.format("[%s] %s | target=%s | dist=%d | threat=%s",
                src, describePart(ball), getBallTargetState(ball), math.floor(dist),
                tti and string.format("%.2fs", tti) or "NO")
            notify("DBG: ball found", msg, 0.5)
        else
            -- No ball detected: list the fastest unanchored parts so the user can
            -- tell me which one is actually the ball (name/parent), then I tune.
            local cands = {}
            for _, d in ipairs(Workspace:GetDescendants()) do
                if d:IsA("BasePart") and not d.Anchored
                   and not d:IsDescendantOf(Workspace.Terrain)
                   and not Players:GetPlayerFromCharacter(d.Parent) then
                    local v = safe(function() return d.AssemblyLinearVelocity.Magnitude end) or 0
                    if v > 3 then cands[#cands + 1] = { p = d, v = v } end
                end
            end
            table.sort(cands, function(a, b) return a.v > b.v end)
            local api = GameAPI.available() and "Actions=OK" or "Actions=MISSING"
            if #cands == 0 then
                notify("DBG: no ball", "No moving parts found (round not started?). " .. api, 0.5)
            else
                local lines = {}
                for i = 1, math.min(3, #cands) do lines[i] = describePart(cands[i].p) end
                notify("DBG: no ball — top moving parts", api .. "  //  " .. table.concat(lines, "  //  "), 0.6)
            end
        end
    end))
end

--// ═══════════════════════════════  ESP  ═════════════════════════════
-- Drawing-based overlay (boxes/names/health/distance/tracers) + Highlight chams.
-- Everything is pooled per player and fully cleaned on Unload / player leave.

local hasDrawing = Compat.hasDrawing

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

-- Evade Dash: a tactical sidestep that moves at the game's OWN walk speed (never
-- faster), so the server sees ordinary movement — no speed-hack signature. It just
-- issues a MoveTo in the direction you're holding (or, if you're still, away from
-- the ball), covering EvadeDashStuds. This is the low-detection replacement for
-- the old WalkSpeed/JumpPower overrides, which the game's MovementHandler both
-- detected and reverted.
local function evadeDash()
    if not Config.EvadeDash then return end
    local hum, hrp = getHum()
    if not hum or not hrp then return end
    -- direction: current movement input, else camera-forward, else away from ball
    local dir = hum.MoveDirection
    if dir.Magnitude < 0.1 then
        local cam = Workspace.CurrentCamera
        if cam then dir = cam.CFrame.LookVector end
    end
    dir = Vector3.new(dir.X, 0, dir.Z)
    if dir.Magnitude < 0.1 then
        local ball = ParryState.ball
        if ball then
            local away = hrp.Position - ball.Position
            dir = Vector3.new(away.X, 0, away.Z)
        end
    end
    if dir.Magnitude < 0.1 then return end
    pcall(function() hum:MoveTo(hrp.Position + dir.Unit * (Config.EvadeDashStuds or 14)) end)
end

local function startMovementLoops()
    local L = Maid:loop()
    Maid:conn(RunService.Heartbeat:Connect(function(dt)
        if not L.alive then return end
        -- Spinbot: pure rotation (no position change), used to juke aim. Low-risk.
        if Config.Spinbot then
            local _, hrp = getHum()
            if hrp then
                safe(function()
                    hrp.CFrame = hrp.CFrame * CFrame.Angles(0, Config.SpinbotSpeed * (dt or 0.016), 0)
                end)
            end
        end
    end))
    -- infinite jump (client-initiated jump input — ordinary, not a speed override)
    Maid:conn(UserInputService.JumpRequest:Connect(function()
        if not L.alive or not Config.InfiniteJump then return end
        local hum = getHum()
        if hum then safe(function() hum:ChangeState(Enum.HumanoidStateType.Jumping) end) end
    end))
end

--// ════════════════════════════  VISUALS  ════════════════════════════
local savedFOV = Camera.FieldOfView
-- Snapshot the Lighting we touch, so FullBright is fully reversible (restored on
-- toggle-off and on Unload — no lingering world changes after the hub closes).
local savedLighting = {
    Brightness    = safe(function() return Lighting.Brightness end),
    ClockTime     = safe(function() return Lighting.ClockTime end),
    FogEnd        = safe(function() return Lighting.FogEnd end),
    GlobalShadows = safe(function() return Lighting.GlobalShadows end),
    Ambient       = safe(function() return Lighting.Ambient end),
}
-- Emitters we disabled for the FPS sweep (weak keys so destroyed ones GC freely).
local ParticleStore = setmetatable({}, { __mode = "k" })
local function restoreParticles()
    for emitter in pairs(ParticleStore) do
        if typeof(emitter) == "Instance" and emitter.Parent then
            pcall(function() emitter.Enabled = true end)
        end
    end
    ParticleStore = setmetatable({}, { __mode = "k" })
end
local fullBrightApplied = false
local function restoreLighting()
    if not fullBrightApplied then return end
    fullBrightApplied = false
    pcall(function()
        if savedLighting.Brightness    ~= nil then Lighting.Brightness    = savedLighting.Brightness end
        if savedLighting.ClockTime     ~= nil then Lighting.ClockTime     = savedLighting.ClockTime end
        if savedLighting.FogEnd        ~= nil then Lighting.FogEnd        = savedLighting.FogEnd end
        if savedLighting.GlobalShadows ~= nil then Lighting.GlobalShadows = savedLighting.GlobalShadows end
        if savedLighting.Ambient       ~= nil then Lighting.Ambient       = savedLighting.Ambient end
    end)
end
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
            fullBrightApplied = true
            pcall(function()
                Lighting.Brightness   = 2
                Lighting.ClockTime    = 14
                Lighting.FogEnd       = 1e9
                Lighting.GlobalShadows= false
                Lighting.Ambient      = Color3.fromRGB(180,180,180)
            end)
        elseif fullBrightApplied then
            restoreLighting()
        end
    end))
    -- Remove others' particle spam for FPS (never touches our own character).
    -- Throttled to ~3x/sec so we don't walk every workspace descendant per frame.
    -- We remember every emitter we disabled so Unload / toggle-off re-enables them
    -- (no permanent change to the game world).
    local lastSweep = 0
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive then return end
        if not Config.RemoveParticles then
            if next(ParticleStore) then restoreParticles() end
            return
        end
        if now() - lastSweep < 0.33 then return end
        lastSweep = now()
        local myChar = LocalPlayer.Character
        for _, d in ipairs(Workspace:GetDescendants()) do
            if (d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Smoke") or d:IsA("Fire")) then
                if not (myChar and d:IsDescendantOf(myChar)) then
                    if d.Enabled and ParticleStore[d] == nil then ParticleStore[d] = true end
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
    padCache     = nil,     -- cached ReadyZone instance
    padCacheAt   = 0,
    padSource    = nil,     -- how the zone was resolved (tag / lobby / name / heuristic / manual)
    lastPadNote  = 0,       -- throttle the debug "walking to pad" notification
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
-- Resolve the centre world position of any instance: a BasePart, a Model (pivot
-- or first part), or a container that holds parts. Returns Vector3 or nil.
local function instancePos(inst)
    if not inst then return nil end
    if inst:IsA("BasePart") then return inst.Position end
    local okp, piv = pcall(function() return inst:GetPivot().Position end)
    if inst:IsA("Model") then
        local bp = inst:FindFirstChildWhichIsA("BasePart", true)
        if bp then
            if okp and typeof(piv) == "Vector3" then return piv end
            return bp.Position
        end
    end
    local bp = inst:FindFirstChildWhichIsA("BasePart", true)
    if bp then return bp.Position end
    if okp and typeof(piv) == "Vector3" then return piv end
    return nil
end

-- The queue / entry "blue area" in Death Ball is a ZonePlus zone the game tags
-- "ReadyZone" (confirmed from the dump: workspace["New Lobby"].ReadyArea, with a
-- BeamPart and the "EnterZoneToplay" label). You QUEUE simply by standing your
-- character inside it — there is no button to press. We resolve it the way the
-- game's own lobby code does: CollectionService tag first, then the named
-- ReadyArea under the lobby folder, then a last-ditch name/colour heuristic.
local READY_TAGS  = { "ReadyZone", "ReadyArea", "QueueZone", "PlayZone" }
local LOBBY_NAMES = { "New Lobby", "Lobby", "MainLobby" }
local READY_NAMES = { readyarea = true, readyzone = true, playarea = true, queuezone = true }

local function findReadyZone()
    local _, _, hrp = amAlive()
    local myPos = hrp and hrp.Position
    -- 1) CollectionService tag — exactly how the game finds it.
    if CollectionService then
        for _, tag in ipairs(READY_TAGS) do
            local ok, tagged = pcall(function() return CollectionService:GetTagged(tag) end)
            if ok and type(tagged) == "table" then
                local best, bestD
                for _, inst in ipairs(tagged) do
                    local okd, inWs = pcall(function() return inst:IsDescendantOf(Workspace) end)
                    if okd and inWs then
                        local p = instancePos(inst)
                        if p then
                            local d = myPos and (p - myPos).Magnitude or 0
                            if not bestD or d < bestD then best, bestD = inst, d end
                        end
                    end
                end
                if best then return best, "tag:" .. tag end
            end
        end
    end
    -- 2) A ReadyArea (etc.) under a known lobby folder.
    for _, lob in ipairs(LOBBY_NAMES) do
        local folder = Workspace:FindFirstChild(lob)
        if folder then
            for _, d in ipairs(folder:GetDescendants()) do
                if READY_NAMES[string.lower(d.Name)] and instancePos(d) then
                    return d, "lobby:" .. lob
                end
            end
        end
    end
    -- 3) Anywhere in workspace, a part/model named exactly like a ready area.
    for _, d in ipairs(Workspace:GetDescendants()) do
        if READY_NAMES[string.lower(d.Name)] and instancePos(d) then
            return d, "name"
        end
    end
    return nil, nil
end

local function findPad()
    if typeof(Config.PadPosition) == "Vector3" then
        Farm.padSource = "manual"
        return nil, Config.PadPosition
    end
    -- Serve a fresh cache for 3s (tag lookups are cheap but descendant scans aren't).
    if Farm.padCache and Farm.padCache.Parent and (now() - Farm.padCacheAt) < 3 then
        return Farm.padCache, instancePos(Farm.padCache)
    end
    Farm.padCacheAt = now()
    local inst, src = findReadyZone()
    if not inst then
        inst, src = scanFor(PAD_WORDS, true), "heuristic"
    end
    if inst then
        Farm.padCache, Farm.padSource = inst, src
        return inst, instancePos(inst)
    end
    -- Keep the last known-good zone if we lost it transiently (e.g. mid-rebuild).
    if Farm.padCache and Farm.padCache.Parent then
        return Farm.padCache, instancePos(Farm.padCache)
    end
    Farm.padSource = nil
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
        local raw = Compat.httpGet(url)
        local HttpService = game:GetService("HttpService")
        local data = raw and HttpService:JSONDecode(raw)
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

-- ── MULTI-CLIENT SYNC (multi-boxing) ────────────────────────────────
-- Gets several of YOUR OWN clients onto the same server. One client "shares" the
-- server it's in by writing this game's JobId to a file in the executor's
-- workspace folder; the other clients read it and TeleportToPlaceInstance in.
-- Cross-instance coordination is file-based because that's all a client script
-- has — it cannot launch Roblox windows, so you still open each account yourself.
-- Flat filename (no subfolder) so it works even on executors without makefolder.
local MULTI_FILE = ("DeathBallHub_share_%d.txt"):format(game.PlaceId)
local Multi = { lastJoin = 0, lastSeen = nil }

-- Host: publish the server I'm in so other clients can follow me here.
local function shareServer()
    if not Compat.writefile then return false, "This executor has no writefile." end
    local ok = pcall(function() Compat.writefile(MULTI_FILE, game.JobId) end)
    if ok and Compat.setclipboard then pcall(Compat.setclipboard, game.JobId) end
    if ok and _G.__DBHub_Notify then _G.__DBHub_Notify("Multi-Client", "Shared this server. Other clients can Join.", 4) end
    return ok
end

-- Follower: read the shared JobId and teleport into that exact server instance.
local function joinSharedServer()
    if not TeleportService then return false end
    if not (Compat.readfile and Compat.isfile) then
        if _G.__DBHub_Notify then _G.__DBHub_Notify("Multi-Client", "This executor can't read the share file.", 4) end
        return false
    end
    if os.time() - Multi.lastJoin < 12 then return false end     -- don't spam teleports
    local jobId
    pcall(function() if Compat.isfile(MULTI_FILE) then jobId = Compat.readfile(MULTI_FILE) end end)
    if type(jobId) ~= "string" or #jobId < 10 then return false end
    jobId = jobId:gsub("%s+", "")
    if jobId == game.JobId then return false end                 -- already here
    Multi.lastJoin = os.time()
    if _G.__DBHub_Notify then _G.__DBHub_Notify("Multi-Client", "Joining shared server…", 3) end
    pcall(function() TeleportService:TeleportToPlaceInstance(game.PlaceId, jobId, LocalPlayer) end)
    return true
end

-- Auto-join watchdog: if enabled and a different shared server is published, hop
-- the follower clients onto it. Checked slowly.
local function startMultiJoinLoop()
    local L = Maid:loop()
    local lastCheck = 0
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive or not Config.MultiAutoJoin then return end
        if not (Compat.readfile and Compat.isfile) then return end
        if now() - lastCheck < 6 then return end
        lastCheck = now()
        local jobId
        pcall(function() if Compat.isfile(MULTI_FILE) then jobId = Compat.readfile(MULTI_FILE) end end)
        if type(jobId) == "string" then
            jobId = jobId:gsub("%s+", "")
            if #jobId >= 10 and jobId ~= game.JobId and jobId ~= Multi.lastSeen then
                Multi.lastSeen = jobId
                joinSharedServer()
            end
        end
    end))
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

        -- 4) Between rounds (no active ball): walk INTO the ReadyZone to re-queue.
        --    We aim for the exact centre (no jitter) so we reliably end up inside
        --    the zone — standing in it is what actually queues you for the match.
        if Config.AutoFarm and Config.FarmWalkToPad and not inRound() then
            local padInst, padPos = findPad()
            if padPos then
                -- If we're already inside the zone, hold position (keep queued).
                local inside = false
                if hrp then
                    local flat = (Vector3.new(padPos.X, hrp.Position.Y, padPos.Z) - hrp.Position).Magnitude
                    local radius = 6
                    if padInst and padInst:IsA("BasePart") then
                        radius = math.max(padInst.Size.X, padInst.Size.Z) * 0.5 + 1
                    end
                    inside = flat <= radius
                end
                if not inside then beginWalk(padPos, false) end
                if Config.Debug and _G.__DBHub_Notify and now() - (Farm.lastPadNote or 0) > 3 then
                    Farm.lastPadNote = now()
                    _G.__DBHub_Notify("Auto Farm",
                        ("ReadyZone [%s] %s"):format(tostring(Farm.padSource or "?"),
                            inside and "— standing inside (queued)" or "— walking in…"), 3)
                end
            elseif Config.Debug and _G.__DBHub_Notify and now() - (Farm.lastPadNote or 0) > 3 then
                Farm.lastPadNote = now()
                _G.__DBHub_Notify("Auto Farm", "No ReadyZone found (lobby not loaded?)", 3)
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

-- ── AUTO DODGE ──────────────────────────────────────────────────────
-- Sidesteps incoming hazards (boss projectiles / sweeping parts) while the parry
-- loop keeps blocking — movement and the deflect click are independent channels,
-- so it dodges AND blocks at the same time. Heuristic + cheap: it only reacts to
-- FAST parts closing on you within DodgeRadius, never the ball or a player.
local function isHazard(part, myPos, ballPart)
    if part == ballPart then return false end
    if Players:GetPlayerFromCharacter(part.Parent) then return false end           -- a player's part
    if LocalPlayer.Character and part:IsDescendantOf(LocalPlayer.Character) then return false end
    local vel = safe(function() return part.AssemblyLinearVelocity end) or Vector3.zero
    if vel.Magnitude < 30 then return false end                                     -- must be fast
    local to = myPos - part.Position
    local d  = to.Magnitude
    if d > Config.DodgeRadius then return false end
    if vel.Unit:Dot(to.Unit) <= 0.35 then return false end                          -- must be closing on me
    return true, d, vel
end

local function startDodgeLoop()
    local L = Maid:loop()
    local lastScan = 0
    Maid:conn(RunService.Heartbeat:Connect(function()
        if not L.alive or not Config.AutoDodge then return end
        if Config.DodgeBossOnly and not (Config.BossFarm and inRound()) then return end
        if now() - lastScan < 0.08 then return end          -- ~12 Hz
        lastScan = now()
        local hum, hrp = getHum()
        if not hrp or not hum or hum.Health <= 0 then return end
        local myPos = hrp.Position
        local ballPart = ParryState.ball
        -- find the most imminent hazard (closest closing part)
        local worst, worstD, worstVel
        for _, d in ipairs(Workspace:GetDescendants()) do
            if d:IsA("BasePart") then
                local haz, dist, vel = isHazard(d, myPos, ballPart)
                if haz and (not worstD or dist < worstD) then
                    worst, worstD, worstVel = d, dist, vel
                end
            end
        end
        if worst then
            -- step perpendicular to the hazard's travel (horizontal), away from it
            local flatVel = Vector3.new(worstVel.X, 0, worstVel.Z)
            if flatVel.Magnitude < 0.1 then return end
            local perp = Vector3.new(-flatVel.Z, 0, flatVel.X).Unit
            -- choose the side that moves us further from the hazard's path
            local side = ((myPos - worst.Position):Dot(perp) >= 0) and 1 or -1
            local goal = myPos + perp * side * 10
            pcall(function() hum:MoveTo(goal) end)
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
    restoreLighting()
    restoreParticles()
    local ball = ParryState.ball
    if ball and ballOrigColor then pcall(function() ball.Color = ballOrigColor end) end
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

--// ═══════════════════════  PANIC / KILL PILL  ═══════════════════════
-- A small, draggable, semi-transparent pill that unloads the hub (a panic
-- button). It is NOT a bug — it's the kill switch. It can be hidden from the
-- Settings tab, and the End key always unloads regardless.
local function makeKillButton()
    if not Config.PanicButton then return end
    local gui = Instance.new("ScreenGui")
    gui.Name = "DBHub_Kill"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.DisplayOrder = 9999
    pcall(function()
        gui.Parent = Compat.hiddenParent() or game:GetService("CoreGui")
    end)
    if not gui.Parent then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end
    Compat.protect(gui)
    _G.__DBHub_KillGui = gui

    local btn = Instance.new("TextButton")
    btn.Size = UDim2.fromOffset(78, 24)
    btn.Position = UDim2.new(0, 10, 0, 10)       -- top-left corner, out of the way
    btn.BackgroundColor3 = Color3.fromRGB(150, 45, 45)
    btn.BackgroundTransparency = 0.35
    btn.Text = "⏻ Hub"
    btn.TextColor3 = Color3.new(1, 1, 1)
    btn.Font = Enum.Font.GothamMedium
    btn.TextSize = 12
    btn.AutoButtonColor = true
    btn.BorderSizePixel = 0
    btn.Active = true
    btn.Draggable = true                          -- legacy drag (works on all executors)
    btn.Parent = gui
    Instance.new("UICorner", btn).CornerRadius = UDim.new(1, 0)

    -- Click = unload. Manual drag via input (in case Draggable is ignored).
    -- Both connections go through the Maid so Unload tears them down; the
    -- InputChanged handler also self-noops if the pill was destroyed on toggle-off.
    local dragging, dragStart, startPos
    Maid:conn(btn.InputBegan:Connect(function(io)
        if io.UserInputType == Enum.UserInputType.MouseButton1
           or io.UserInputType == Enum.UserInputType.Touch then
            dragging = true; dragStart = io.Position; startPos = btn.Position
            io.Changed:Connect(function()
                if io.UserInputState == Enum.UserInputState.End then dragging = false end
            end)
        end
    end))
    Maid:conn(UserInputService.InputChanged:Connect(function(io)
        if not btn.Parent then return end           -- pill destroyed → ignore
        if dragging and (io.UserInputType == Enum.UserInputType.MouseMovement
           or io.UserInputType == Enum.UserInputType.Touch) then
            local d = io.Position - dragStart
            btn.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X,
                                     startPos.Y.Scale, startPos.Y.Offset + d.Y)
        end
    end))
    Maid:conn(btn.MouseButton1Click:Connect(function() pcall(Unload) end))
end

--// ═══════════════════════════  RAYFIELD GEN 2  ══════════════════════
-- Secure mode (set BEFORE the library loads): Rayfield then loads no branded
-- asset ids and serves icons through getcustomasset, which strips the Rayfield
-- logo/branding shown on load, and it also makes no warn/print calls — a stealth
-- win as well. Guarded so it can't break loading on an executor without getgenv.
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
    warn("[Death Ball Hub] " .. reason .. " — running headless. Tweak via getgenv().DeathBallHub_Config.")
    if getgenv then getgenv().DeathBallHub_Config = Config end
    makeKillButton()
    startParryLoop(); startESPLoop(); startMovementLoops(); startVisualLoops(); startAntiAFK()
    startCosmeticsLoop(); startFarmLoop(); startServerHopLoop(); startDodgeLoop(); startMultiJoinLoop()
    startDebugLoop()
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
Section(Combat, "Hub")
Button(Combat, { name = "🔻 Unload Hub", description = "Close the hub and undo all changes",
    callback = function() pcall(Unload) end })
Button(Combat, { name = "🧪 Test Parry (fire 1 deflect now)",
    description = "Fires one deflect this instant. If your character deflects, input works and the issue is detection/timing. If nothing happens, the input method doesn't reach the game on this executor.",
    callback = function()
        local btn = findDeflectButton()
        local ok, method = doDeflect()
        if _G.__DBHub_Notify then
            local btnInfo = btn and ("Deflect button FOUND (" .. btn.Name .. ")") or "Deflect button NOT found"
            _G.__DBHub_Notify("Test Parry [" .. (Compat.platform or "?") .. "]",
                (ok and ("Fired via: " .. method) or "No input method available") .. " | " .. btnInfo, 6)
        end
    end })
Section(Combat, "Auto Parry")
Toggle(Combat, { name = "Auto Parry", description = "Auto-deflect the ball (taps the real Deflect button on mobile / M1 on PC)",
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

Section(Combat, "Rapid Parry")
Text(Combat, { name = "Rapid Parry",
    title = "Rapid Parry",
    body  = "Blocks at the server's live deflect cooldown — the true ceiling (faster is rejected). It ALWAYS waits for a genuine incoming ball and jitters each shot's timing, so it never machine-guns an empty round and never shows the flat, perfectly-periodic pattern the 'Auto Parry' detector keys on. This replaces the old Infinite Block, which wrote server-owned cooldown attributes (flagged as Glitch Abuse) and didn't actually work.",
    content = "Blocks at the server's real cadence, only on genuine threats, with jitter. Replaces the removed Infinite Block / attribute writes." })
Toggle(Combat, { name = "Rapid Parry",
    description = "Block at the server's real cadence on genuine threats (no attribute tampering)",
    value = false, callback = function(v) Config.MaxSpam = v end })
Slider(Combat, { name = "Rapid Jitter", description = "Random timing spread so it isn't perfectly periodic",
    range = { 0, 80 }, increment = 5, value = 25, suffix = "ms",
    callback = function(v) Config.MaxSpamJitterMs = v end })

Section(Combat, "Auto Curve")
Text(Combat, { name = "Auto Curve",
    title = "Auto Curve",
    body  = "Death Ball reads your CAMERA look direction to decide where a deflect sends the ball, then the ball seeks that heading. Auto Curve points your camera at a chosen enemy the instant you deflect, so the ball curves at them — no remote, pure aim. Strength 1 = dead-on; lower = a softer curve so it looks less robotic.",
    content = "Aims your camera at a target when you deflect so the ball curves at them (the game uses camera look direction)." })
Toggle(Combat, { name = "Auto Curve", description = "Curve/aim your deflect",
    value = false, callback = function(v) Config.AutoCurve = v end })
Dropdown(Combat, { name = "Curve Mode",
    description = "At Target = aim at a player · Direction = curve a fixed/random way",
    options = { "At Target", "Direction" }, value = "At Target",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.CurveMode = v end
    end })
Dropdown(Combat, { name = "Curve Target", description = "(At Target mode) who to send the ball to",
    options = { "Nearest", "Lowest HP", "Most Threatened", "Random" }, value = "Nearest",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.CurveTarget = v end
    end })
Dropdown(Combat, { name = "Curve Direction", description = "(Direction mode) which way to curve — Random varies each hit",
    options = { "Random", "Left", "Right", "Up", "Down", "Forward", "Back" }, value = "Random",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        if v then Config.CurveDirection = v end
    end })
Slider(Combat, { name = "Curve Strength", range = { 10, 100 }, increment = 5, value = 100, suffix = "%",
    callback = function(v) Config.CurveStrength = v / 100 end })
Toggle(Combat, { name = "Smooth Curve", description = "Blend the aim instead of a hard snap",
    value = true, callback = function(v) Config.CurveSmooth = v end })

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
Toggle(EspTab, { name = "Player ESP", value = false, callback = function(v) Config.PlayerESP = v end })
-- All controls are always shown. Boxes/Names/Health/Distance/Tracers use the
-- Drawing API; on an executor without it they simply do nothing (the draw calls
-- are pcall-guarded), but the toggles are no longer hidden.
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
Section(Move, "Evade Dash")
Text(Move, { name = "Why no WalkSpeed",
    title = "Why no WalkSpeed / JumpPower",
    body  = "Raw WalkSpeed/JumpPower were REMOVED: the game's MovementHandler owns your speed, so overriding Humanoid.WalkSpeed is detected as Exploiting and reverted next frame anyway. Evade Dash is the safe replacement — it moves you a short distance at the game's OWN walk speed (never faster), so the server just sees normal movement. Tap the key to dash in the direction you're holding (or away from the ball if you're still).",
    content = "WalkSpeed/JumpPower removed (MovementHandler detects + reverts them). Evade Dash moves at legit speed, so no speed-hack signature." })
Toggle(Move, { name = "Evade Dash", description = "Enable the dash keybind (legit-speed sidestep)",
    value = false, callback = function(v) Config.EvadeDash = v end })
Dropdown(Move, { name = "Dash Key", options = KEY_CHOICES, value = "Q",
    callback = function(sel)
        local v = type(sel) == "table" and sel[1] or sel
        local kc = v and Enum.KeyCode[v]
        if kc then Config.EvadeDashKey = kc end
    end })
Slider(Move, { name = "Dash Distance", range = { 6, 30 }, increment = 1, value = 14, suffix = " studs",
    callback = function(v) Config.EvadeDashStuds = v end })
Toggle(Move, { name = "Infinite Jump", value = false, callback = function(v) Config.InfiniteJump = v end })
Section(Move, "Juke")
Toggle(Move, { name = "Spinbot", description = "Spin your character in place to throw off aim (rotation only)",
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
    body  = "AFK autoplay. It parries incoming balls through the real input path (same as auto-parry), and between rounds it walks INTO the blue ReadyZone to re-queue (in Death Ball you queue just by standing in that zone — there's no button). The zone is found the way the game finds it: the 'ReadyZone' CollectionService tag, then workspace['New Lobby'].ReadyArea. Movement uses Humanoid:MoveTo / pathfinding — no teleport-to-win, no protected remotes. Use '🔎 Find ReadyZone (test)' to confirm detection. If it still can't find it, stand in the blue area and press 'Set Pad = My Position'.",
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
        Farm.padCache, Farm.padCacheAt = nil, 0
        if _G.__DBHub_Notify then _G.__DBHub_Notify("Farm", "Pad cleared — auto-detecting.", 3) end
    end })
Button(FarmTab, { name = "🔎 Find ReadyZone (test)",
    description = "Locate the blue queue area now and report how it was found + distance",
    callback = function()
        Farm.padCache, Farm.padCacheAt = nil, 0     -- force a fresh resolve
        local inst, pos = findPad()
        if not pos then
            if _G.__DBHub_Notify then _G.__DBHub_Notify("ReadyZone",
                "NOT found. Are you in the lobby (not mid-match)? If you can see the blue area, stand on it and press 'Set Pad = My Position'.", 7) end
            return
        end
        local _, hrp = getHum()
        local dist = hrp and math.floor((pos - hrp.Position).Magnitude) or -1
        local nm = (inst and inst.Name) or "manual point"
        if _G.__DBHub_Notify then _G.__DBHub_Notify("ReadyZone",
            ("FOUND [%s]  name=%s  dist=%dst. Enable Auto Farm to walk in."):format(
                tostring(Farm.padSource or "?"), nm, dist), 7) end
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

Section(FarmTab, "Auto Dodge")
Text(FarmTab, { name = "Auto Dodge",
    title = "Auto Dodge",
    body  = "Sidesteps incoming hazards — boss projectiles and sweeping parts — by moving your character out of their path. It runs on the movement channel while the parry runs on the input channel, so you DODGE and BLOCK at the same time. It only reacts to fast parts actually closing on you (never the ball or another player).",
    content = "Sidesteps fast incoming hazards while the parry keeps blocking — dodge + block at once." })
Toggle(FarmTab, { name = "Auto Dodge", description = "Dodge incoming boss hazards automatically",
    value = false, callback = function(v) Config.AutoDodge = v end })
Toggle(FarmTab, { name = "Dodge In Boss Only", description = "Only auto-dodge during a boss fight",
    value = false, callback = function(v) Config.DodgeBossOnly = v end })
Slider(FarmTab, { name = "Dodge Radius", range = { 10, 60 }, increment = 2, value = 26, suffix = " studs",
    callback = function(v) Config.DodgeRadius = v end })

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

Section(FarmTab, "Multi-Client (Multi-Box)")
Text(FarmTab, { name = "Multi-client",
    title = "Multi-client",
    body  = "Farm with several of YOUR clients in one server. On the client that's already in a good server, press \"Share This Server\". On each other client (open the other accounts yourself — a script can't launch Roblox), press \"Join Shared Server\", or turn on Auto-Join so they follow automatically. Clients coordinate through a shared file, so they must be on the same PC / same executor folder (needs an executor with writefile/readfile).",
    content = "Share one client's server, then Join (or Auto-Join) from your other clients so they all farm together. Needs filesystem support." })
Button(FarmTab, { name = "Share This Server", callback = function() pcall(shareServer) end })
Button(FarmTab, { name = "Join Shared Server", callback = function() pcall(joinSharedServer) end })
Toggle(FarmTab, { name = "Auto-Join Shared", description = "Follow the shared server automatically when it changes",
    value = false, callback = function(v) Config.MultiAutoJoin = v end })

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
Toggle(Set, { name = "Show Panic Pill", value = Config.PanicButton,
    callback = function(v)
        Config.PanicButton = v
        if v then
            if not (_G.__DBHub_KillGui and _G.__DBHub_KillGui.Parent) then
                safe(makeKillButton)
            end
        else
            safe(function()
                if _G.__DBHub_KillGui then _G.__DBHub_KillGui:Destroy() end
                _G.__DBHub_KillGui = nil
            end)
        end
    end })
Button(Set, { name = "Rejoin Server", callback = function()
    safe(function() game:GetService("TeleportService"):Teleport(game.PlaceId, LocalPlayer) end)
end })
Button(Set, { name = "Unload Hub", callback = function() pcall(Unload) end })
Toggle(Set, { name = "Debug (why no block?)", value = false,
    callback = function(v) Config.Debug = v end })
Section(Set, "Compatibility")
do
    local c = Compat.caps
    local function yn(b) return b and "yes" or "no" end
    local summary = ("Platform: %s   (deflect = %s)\nExecutor: %s\nClick/parry: %s · Drawing ESP: %s · HTTP: %s · Teleport/hop: %s · Hidden GUI: %s · Multi-client FS: %s\nGame ball API (CURRENT_ACTIVE_BALL): %s\nAll features are always shown; any your executor can't support just won't do anything (no crash).")
        :format(Compat.platform or "?",
                (Compat.platform == "Mobile") and "tap on-screen DEFLECT button" or "MouseButton1 click",
                Compat.name, yn(c.Click), yn(c.Drawing), yn(c.Http), yn(c.Teleport), yn(c.HiddenUI), yn(c.FileSystem),
                GameAPI.available() and "resolved" or "not found (using heuristic)")
    Text(Set, { name = "Detected capabilities", title = "Detected capabilities",
        body = summary, content = summary })
end

Section(Set, "About")
Text(Set, { name = "Death Ball Hub",
    title = "Death Ball Hub",
    body = "Deflect = simulated real input (no honeypot remotes). Kill switch: End key, the small ⏻ Hub pill, Settings → Unload Hub, or getgenv().DeathBallHub_Unload().",
    content = "Deflect uses simulated real input. Kill switch: End key / ⏻ Hub pill / Settings → Unload / getgenv().DeathBallHub_Unload()." })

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
    -- Evade Dash
    if Config.EvadeDash and input.KeyCode == Config.EvadeDashKey then
        evadeDash()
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
startCosmeticsLoop()
startFarmLoop()
startServerHopLoop()
startDodgeLoop()
startMultiJoinLoop()
startDebugLoop()

if getgenv then
    local g = getgenv()
    g.DeathBallHub_Loaded = true
    g.DeathBallHub_Unload = Unload
    g.DeathBallHub_Config = Config
end

pcall(function()
    Window:Notify({ title = "Death Ball Hub", content = "Loaded. Auto Parry is in the Combat tab.", duration = 5 })
end)
