-- ============================================================
--  🟣  DEATH BALL HUB  –  Loadstring Loader  (Rayfield Gen 2 UI)
--
--  Paste this ONE LINE into Delta / Codex / Wave / Fluxus / Xeno /
--  Solara / Synapse / KRNL / any executor:
--
--    loadstring(game:HttpGet("https://raw.githubusercontent.com/robloxscripter6245366542/roblox-lua-obscator/main/DeathBall_Loader.lua"))()
--
--  It fetches and runs the latest DeathBall_Hub.lua, so the link
--  never changes even when the hub is updated.
--
--  Auto-parry drives the game's OWN input path (simulated M1), so it
--  never fires a protected / honeypot remote. Kill switch: End key,
--  the floating DESTROY button, or getgenv().DeathBallHub_Unload().
-- ============================================================

local URL = "https://raw.githubusercontent.com/robloxscripter6245366542/roblox-lua-obscator/main/DeathBall_Hub.lua"

local function fetch(url)
    -- primary: HttpGet
    local ok, body = pcall(function() return game:HttpGet(url, true) end)
    if ok and type(body) == "string" and #body > 0 then return body end
    -- fallback: executor-specific request function
    local req = (syn and syn.request) or (http and http.request) or http_request or request
        or (fluxus and fluxus.request)
    if req then
        local r = select(2, pcall(req, { Url = url, Method = "GET" }))
        if type(r) == "table" and r.Body and #r.Body > 0 then return r.Body end
    end
    return nil
end

-- retry with backoff so a network blip doesn't silently do nothing
local body
for attempt = 1, 5 do
    body = fetch(URL)
    if body then break end
    warn(("[Death Ball Hub] fetch attempt %d/5 failed, retrying..."):format(attempt))
    task.wait(math.min(2 ^ attempt, 10))
end

if not body then
    warn("[Death Ball Hub] Could not fetch the hub (HTTP blocked). Paste DeathBall_Hub.lua directly instead.")
    return
end

local fn, err = loadstring(body)
if not fn then
    warn("[Death Ball Hub] Compile error: " .. tostring(err))
    return
end

local ok, runErr = pcall(fn)
if not ok then
    warn("[Death Ball Hub] Runtime error: " .. tostring(runErr))
end
