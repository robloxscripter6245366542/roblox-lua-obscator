-- Universal Loader  (Anime Ball Hub / Deathball)
-- One loadstring to run in ANY supported game. It reads the current place and
-- loads the matching script automatically, so you keep a single loadstring
-- everywhere instead of a different one per game.
--
--   loadstring(game:HttpGet("https://raw.githubusercontent.com/robloxscripter6245366542/roblox-lua-obscator/main/user_scripts/universal_loader.lua"))()
--
-- Each game is its OWN separate script (Anime Ball stays untouched); this file
-- only picks which one to fetch. Add a game by giving its PlaceId(s) a row in
-- GAMES below pointing at that game's script in this repo.

local RAW_BASE = "https://raw.githubusercontent.com/robloxscripter6245366542/roblox-lua-obscator/main/user_scripts/"

-- PlaceId -> { name, file }. A game can have several places (main, VIP, etc.);
-- list each PlaceId that should load the same script. GameId (universe) routing
-- is added below as a fallback so every place of a listed game is covered.
local GAMES = {
    -- Anime Ball (PlaceId confirmed from the game dump)
    [14861721759] = { name = "Anime Ball", file = "anime_ball_autoparry.lua" },
    -- Deathball: fill in once its dump + script are ready
    -- [<DEATHBALL_PLACEID>] = { name = "Deathball", file = "deathball_autoparry.lua" },
}

-- GameId (universe) -> same entry, as a fallback when a place isn't listed by
-- PlaceId above (covers VIP / alternate places of the same game). Optional.
local GAMES_BY_UNIVERSE = {
    -- [<ANIME_BALL_GAMEID>] = GAMES[14861721759],
    -- [<DEATHBALL_GAMEID>]  = { name = "Deathball", file = "deathball_autoparry.lua" },
}

-- ---- helpers --------------------------------------------------------------

local function notify(title, text, duration)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", {
            Title = tostring(title),
            Text = tostring(text),
            Duration = duration or 6,
        })
    end)
    -- Also print, so it's visible even where SendNotification is unavailable.
    print(string.format("[Universal Loader] %s: %s", tostring(title), tostring(text)))
end

-- Executor-agnostic HTTP GET. Prefers game:HttpGet; falls back to HttpGetAsync.
local function httpGet(url)
    local ok, body = pcall(function() return game:HttpGet(url, true) end)
    if ok and type(body) == "string" and #body > 0 then return body end
    local ok2, body2 = pcall(function() return game:HttpGetAsync(url) end)
    if ok2 and type(body2) == "string" and #body2 > 0 then return body2 end
    return nil
end

-- ---- route ----------------------------------------------------------------

local placeId = game.PlaceId
local universeId = game.GameId

local entry = GAMES[placeId] or GAMES_BY_UNIVERSE[universeId]

if not entry then
    notify("Universal Loader",
        string.format("This game isn't supported yet (PlaceId %s). Nothing loaded.", tostring(placeId)), 8)
    return
end

notify("Universal Loader", "Loading " .. entry.name .. "...", 4)

local src = httpGet(RAW_BASE .. entry.file)
if not src then
    notify("Universal Loader",
        "Couldn't download the " .. entry.name .. " script (HTTP failed). Check your executor's HttpGet.", 10)
    return
end

local fn, compileErr = loadstring(src)
if not fn then
    notify("Universal Loader", entry.name .. " failed to compile: " .. tostring(compileErr), 10)
    return
end

local okRun, runErr = pcall(fn)
if not okRun then
    notify("Universal Loader", entry.name .. " errored while starting: " .. tostring(runErr), 10)
    return
end
