-- ============================================================
--  MobileDumper.lua  –  Light, no-lag dumper for phones/tablets
--
--  Built for weak devices (Delta on an iPad, etc.) where the big
--  dumpers OOM-crash. It stays tiny by design:
--
--    - Scans ONLY the important folders (shared + client code); skips
--      the 20k+ character / animation / asset scripts that cause lag.
--    - Streams every script straight to its OWN file - it never builds
--      a giant in-memory report, so memory stays flat.
--    - Skips reading the huge VM modules (over MaxScriptBytes) that
--      spike memory; it just lists them instead.
--    - Dumps ALL remotes (cheap) to one file.
--    - Yields constantly so the game never freezes.
--
--  Output goes to /MobileDump in your executor's workspace folder:
--    MobileDump/_remotes.txt   – every remote + a call snippet
--    MobileDump/_index.txt     – list of every script + its status
--    MobileDump/<path>.txt     – one file per script (source/bytecode)
--
--  IMPORTANT FOLDERS it extracts (edit CONFIG.Folders to change):
--    ReplicatedStorage, ReplicatedFirst, StarterPlayer, StarterGui,
--    StarterPack, and your LocalPlayer's PlayerScripts + PlayerGui.
--  These hold the shared modules, client logic and remotes - the parts
--  that actually matter. Workspace/characters/animations are skipped.
-- ============================================================

local Players    = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")

-- ── Config ────────────────────────────────────────────────
local CONFIG = {
    OutputFolder   = "MobileDump",
    Folders        = { "ReplicatedStorage", "ReplicatedFirst",
                       "StarterPlayer", "StarterGui", "StarterPack" },
    IncludeLocalPlayer = true,   -- also scan LocalPlayer PlayerScripts+PlayerGui
    IncludeBindables   = true,   -- list bindables too (they're cheap)

    -- WholeGame = true walks the ENTIRE game instead of just the folders
    -- above. Heavier - only sane because the light protections below
    -- (size-skip, streaming, yielding) still apply, but on a weak device a
    -- huge game can still lag/crash. IncludeNil adds nil-parented scripts.
    WholeGame      = false,
    IncludeNil     = false,

    -- SkipDefaults leaves OUT Roblox's own built-in scripts (the ones every
    -- game has - character Animate/Health/Sound, the PlayerModule / camera /
    -- control modules, CoreGui, chat internals) and dumps only the GAME's
    -- own code. Matched case-insensitively against each script's full path.
    SkipDefaults   = true,
    DefaultPatterns = {
        "coregui", "corepackages", "robloxgui", "corescripts",
        "robloxreplicatedstorage", "playscriptsloader",
        "%.playermodule", "controlmodule", "cameramodule", "basecamera",
        "poppercam", "vehiclecamera", "clickToMove", "touchjump",
        "%.animate$", "%.health$", "%.sound$", "rbxcharactersounds",
        "animatecontroller", "chatscript", "%.chat%.", "bubblechat",
        "emotebar", "playeremulator", "respawn",
    },

    -- Decompile is OFF by default. Decompiling tens of thousands of scripts
    -- (Phantom Ball ~27k, TSB, etc.) crashes phones/tablets. With it off we
    -- read source/bytecode instead - far cheaper, no decompiler crash. Turn
    -- it on only on a strong PC executor with a small game.
    Decompile      = false,

    MaxScriptBytes = 2000000,    -- skip reading scripts whose bytecode is
                                 -- bigger than this (set huge to read ALL)
    BytecodeAsHex  = true,
    YieldEvery     = 2,          -- task.wait() after this many script reads
    CopyRemotes    = true,       -- copy the remote list to clipboard

    -- CombinedFile streams EVERY script's code into one file (_ALL.txt) as
    -- it goes, using appendfile so memory stays flat - this is the single
    -- "whole game code" file. CopyCode then copies that whole file to the
    -- clipboard IF it fits under ClipboardCap (clipboards can't hold tens of
    -- MB; over the cap, use the file).
    CombinedFile   = true,
    CopyCode       = true,
    ClipboardCap   = 6000000,

    -- PerScriptFiles = false: don't write one file per script (writing tens
    -- of thousands of files in nested folders is what makes huge games look
    -- frozen on a phone). Everything goes into the single _ALL.txt instead.
    -- Auto-forced ON only if the executor has no appendfile.
    PerScriptFiles = false,

    -- CopyChunks: copy the CODE ITSELF to the clipboard in clipboard-sized
    -- pieces (no links to open). Paste a chunk, press ] for the next (or [
    -- for the previous, or getgenv().MobileDumper_Next()), repeat. ON by
    -- default; when on, it is used instead of the upload/link flow.
    CopyChunks     = true,
    ClipChunkSize  = 800000,     -- bytes per clipboard chunk (safe paste size)

    -- Upload (fallback when CopyChunks is off): POST the code to a paste host
    -- and write a RAW LINK to _LINK.txt. Big dumps are split into 9 MB parts.
    Upload         = true,
    UploadUrl      = "https://0x0.st",
    UploadCap      = 250000000,  -- ~250 MB max; chunked at 9 MB/part, so 25+ links

    -- Batch = N processes only N NEW scripts per run, then stops and tells
    -- you to run again for the next batch. With Resume, progress is saved to
    -- disk so each rerun continues where the last stopped and skips any
    -- single script that hard-crashed. This is how you decompile a 27k-script
    -- game on a phone: run it, run it again, again... a few times.
    -- 0 = no batching (do everything in one run).
    Batch          = 0,
    Resume         = true,
}
-- ──────────────────────────────────────────────────────────

local getgenv_fn      = getgenv or function() return _G end
local ENV             = getgenv_fn()
-- Override any CONFIG value at runtime without editing the file, e.g.:
--   getgenv().MobileDumper_Config = { WholeGame = true }
do
    local ov = rawget(getgenv_fn(), "MobileDumper_Config")
    if type(ov) == "table" then for k, v in pairs(ov) do CONFIG[k] = v end end
end
local decompile_fn    = rawget(ENV, "decompile")         or decompile
local getsource_fn    = rawget(ENV, "getscriptsource")   or getscriptsource
local getbytecode_fn  = rawget(ENV, "getscriptbytecode") or getscriptbytecode or dumpstring
local setclipboard_fn = rawget(ENV, "setclipboard")      or setclipboard or toclipboard
local writefile_fn    = rawget(ENV, "writefile")         or writefile
local appendfile_fn   = rawget(ENV, "appendfile")        or appendfile
local readfile_fn     = rawget(ENV, "readfile")          or readfile
local isfile_fn       = rawget(ENV, "isfile")            or isfile
local makefolder_fn   = rawget(ENV, "makefolder")        or makefolder
local isfolder_fn     = rawget(ENV, "isfolder")          or isfolder
local http_request_fn = (syn and syn.request) or (http and http.request)
                        or rawget(ENV, "http_request") or http_request
                        or (fluxus and fluxus.request) or request

-- Upload text and return raw link(s). Uses api.pastes.dev (verified:
-- raw-body POST, no multipart, resolves on Delta). pastes.dev caps a single
-- paste at 10 MB, so bigger dumps are SPLIT into <=9 MB parts and each is
-- uploaded, returning one link per part. pcall-guarded; errors carry the
-- HTTP status so failures stay diagnosable.
local PASTE_MAX = 9000000  -- per-paste byte cap (pastes.dev rejects >10 MB)

local function uploadPaste(text)
    if not http_request_fn then return nil, "no http request function on this executor" end
    local UA = "Mozilla/5.0 (MobileDumper)"

    -- POST one piece of raw text once; returns a raw URL or (nil, errorString).
    local function postOnce(chunk)
        local ok, res = pcall(http_request_fn, {
            Url = "https://api.pastes.dev/post", Method = "POST",
            Headers = { ["Content-Type"] = "text/plain", ["User-Agent"] = UA },
            Body = chunk,
        })
        if not ok then return nil, "request error: " .. tostring(res) end
        local code = res and (res.StatusCode or res.status_code or res.Status)
        local b = res and (res.Body or res.body)
        if type(b) == "string" then
            local key = b:match('"key"%s*:%s*"([%w%._%-]+)"')
            if key and (not code or code < 300) then return "https://api.pastes.dev/" .. key end
            return nil, ("pastes.dev [%s]: %s"):format(tostring(code), b:sub(1, 80))
        end
        return nil, "pastes.dev: " .. tostring(code or b)
    end
    -- ...with up to 3 tries, since a single request can flake on mobile.
    local function postPaste(chunk)
        local url, err
        for attempt = 1, 3 do
            url, err = postOnce(chunk)
            if url then return url end
            task.wait(2)
        end
        return nil, err
    end

    -- Fits in one paste.
    if #text <= PASTE_MAX then
        return postPaste(text)
    end

    -- Too big: split into <=PASTE_MAX parts and upload each. Collect EVERY
    -- part's result (success or failure) so a single bad part never discards
    -- the links that did work - the caller gets all usable links regardless.
    local links = {}
    local total = math.ceil(#text / PASTE_MAX)
    local n, anyOk = 0, false
    for i = 1, #text, PASTE_MAX do
        n = n + 1
        local url, err = postPaste(text:sub(i, i + PASTE_MAX - 1))
        if url then
            links[#links + 1] = ("part %d/%d: %s"):format(n, total, url)
            anyOk = true
        else
            links[#links + 1] = ("part %d/%d: FAILED - %s"):format(n, total, tostring(err))
        end
        -- Write progress to _LINK.txt after EACH part so links appear as they
        -- land and nothing is lost if a later part stalls. (writefile_fn and
        -- CONFIG are in scope here; notify is defined later, so not used.)
        pcall(writefile_fn, CONFIG.OutputFolder .. "/_LINK.txt",
            ("CODE SPLIT INTO %d PARTS (open each, copy its text, join in order):\n\n%s%s")
            :format(total, table.concat(links, "\n"),
                    n < total and ("\n... uploading part " .. (n + 1) .. "/" .. total) or ""))
        task.wait(1)  -- breathe between uploads
    end
    if not anyOk then
        return nil, "all parts failed: " .. (links[1] or "unknown")
    end
    -- Multi-line result: caller detects the newline and labels it as split.
    return table.concat(links, "\n")
end

if not writefile_fn then
    pcall(function() StarterGui:SetCore("SendNotification",
        { Title = "MobileDumper", Text = "This executor has no writefile - can't save.", Duration = 6 }) end)
    return
end

local REMOTE_CLASSES = {
    RemoteEvent = "FireServer", UnreliableRemoteEvent = "FireServer",
    RemoteFunction = "InvokeServer", BindableEvent = "Fire", BindableFunction = "Invoke",
}
local SERVER_REMOTE = { RemoteEvent = true, UnreliableRemoteEvent = true, RemoteFunction = true }

local function notify(text)
    print("[MobileDumper] " .. text)
    pcall(function()
        StarterGui:SetCore("SendNotification", { Title = "MobileDumper", Text = text, Duration = 5 })
    end)
end

local function fullPath(inst)
    if typeof(inst) ~= "Instance" then return tostring(inst) end
    local ok, p = pcall(function() return inst:GetFullName() end)
    return (ok and p) or inst.Name
end
local function toHex(s) return (s:gsub(".", function(c) return string.format("%02x", string.byte(c)) end)) end

-- Is this script one of Roblox's built-in defaults (not the game's code)?
local function isDefault(path)
    if not CONFIG.SkipDefaults then return false end
    local p = path:lower()
    for _, pat in ipairs(CONFIG.DefaultPatterns) do
        if p:find(pat) then return true end
    end
    return false
end

local function pathExpr(inst)
    local parts, cur = {}, inst
    while cur and cur ~= game do
        parts[#parts + 1] = cur.Name
        local okp, p = pcall(function() return cur.Parent end); if not okp then break end
        cur = p
    end
    if #parts == 0 then return "nil" end
    local out = ('game:GetService("%s")'):format(parts[#parts])
    for i = #parts - 1, 1, -1 do
        local n = parts[i]
        out = out .. (n:match("^[%a_][%w_]*$") and ("." .. n) or ('["%s"]'):format(n))
    end
    return out
end

-- Read a script cheaply: source if the executor has it, else bytecode,
-- but NEVER read anything bigger than MaxScriptBytes (that's what lags).
-- Decompiling is OFF by default: decompiling tens of thousands of scripts
-- on a phone crashes the client. Bytecode/source reads are ~100x cheaper.
local function readScript(scr)
    if CONFIG.Decompile and decompile_fn then
        local ok, src = pcall(decompile_fn, scr)
        if ok and type(src) == "string" and #src > 0 and #src <= CONFIG.MaxScriptBytes * 4 then
            return src, "decompile"
        end
    end
    if getsource_fn then
        local ok, src = pcall(getsource_fn, scr)
        if ok and type(src) == "string" and #src > 0 then return src, "source" end
    end
    if getbytecode_fn then
        local ok, bc = pcall(getbytecode_fn, scr)
        if ok and type(bc) == "string" and #bc > 0 then
            if #bc > CONFIG.MaxScriptBytes then
                return nil, ("skipped (too big: " .. #bc .. "b)")
            end
            return (CONFIG.BytecodeAsHex and toHex(bc) or bc), "bytecode"
        end
    end
    return nil, "unavailable"
end

-- Safe on-disk path under the output folder.
local function safePath(path)
    local segs = {}
    for seg in tostring(path):gmatch("[^%.]+") do
        seg = seg:gsub('[<>:"/\\|%?%*]', "_"):gsub("%s+$", "")
        segs[#segs + 1] = seg ~= "" and seg or "_"
    end
    local dir = CONFIG.OutputFolder
    pcall(function() if isfolder_fn and not isfolder_fn(dir) then makefolder_fn(dir) end end)
    for i = 1, #segs - 1 do
        dir = dir .. "/" .. segs[i]
        pcall(function() if isfolder_fn and not isfolder_fn(dir) then makefolder_fn(dir) end end)
    end
    return dir .. "/" .. (segs[#segs] or "s") .. ".txt"
end

-- ── Gather the roots to scan ──────────────────────────────
local function roots()
    -- Whole-game mode: just walk the entire game tree.
    if CONFIG.WholeGame then return { game } end

    local out = {}
    for _, name in ipairs(CONFIG.Folders) do
        local ok, svc = pcall(function() return game:GetService(name) end)
        if ok and svc then out[#out + 1] = svc end
    end
    if CONFIG.IncludeLocalPlayer then
        local lp = Players.LocalPlayer
        if lp then
            for _, child in ipairs({ "PlayerScripts", "PlayerGui" }) do
                local c = lp:FindFirstChild(child)
                if c then out[#out + 1] = c end
            end
        end
    end
    return out
end

-- ── Run ───────────────────────────────────────────────────
local function run()
    pcall(function() if isfolder_fn and not isfolder_fn(CONFIG.OutputFolder) then makefolder_fn(CONFIG.OutputFolder) end end)
    notify(CONFIG.WholeGame and "Scanning the WHOLE game..." or "Scanning important folders...")

    local scripts, remotes = {}, {}
    local seen, n = {}, 0
    local function consider(o)
        if not o or seen[o] then return end
        seen[o] = true
        n = n + 1
        if n % 1500 == 0 then task.wait() end   -- yield while collecting big trees
        local okc, cn = pcall(function() return o.ClassName end)
        if not okc then return end
        if REMOTE_CLASSES[cn] and (CONFIG.IncludeBindables or SERVER_REMOTE[cn]) then
            remotes[#remotes + 1] = { obj = o, cn = cn }
        end
        local oks, isSrc = pcall(function() return o:IsA("LuaSourceContainer") end)
        if oks and isSrc and not isDefault(fullPath(o)) then scripts[#scripts + 1] = o end
    end

    for _, root in ipairs(roots()) do
        local ok, desc = pcall(function() return root:GetDescendants() end)
        if ok then for _, o in ipairs(desc) do consider(o) end end
        task.wait()
    end

    if CONFIG.IncludeNil then
        local getnil_fn = rawget(ENV, "getnilinstances") or getnilinstances
        if getnil_fn then
            local okn, nils = pcall(getnil_fn)
            if okn and type(nils) == "table" then
                for _, o in ipairs(nils) do
                    consider(o)
                    pcall(function() for _, d in ipairs(o:GetDescendants()) do consider(d) end end)
                end
            end
        end
    end

    -- ── Remotes (cheap) ──
    table.sort(remotes, function(a, b) return fullPath(a.obj) < fullPath(b.obj) end)
    local rlines = { ("##### REMOTES (%d) #####"):format(#remotes) }
    for i, r in ipairs(remotes) do
        rlines[#rlines + 1] = ("[%d] (%s)  %s"):format(i, r.cn, fullPath(r.obj))
        rlines[#rlines + 1] = ("    %s:%s()"):format(pathExpr(r.obj), REMOTE_CLASSES[r.cn])
    end
    local rtext = table.concat(rlines, "\n")
    pcall(writefile_fn, CONFIG.OutputFolder .. "/_remotes.txt", rtext)
    -- Remotes go to clipboard only if we're not going to copy the code instead.
    if CONFIG.CopyRemotes and setclipboard_fn and not (CONFIG.CopyCode and CONFIG.CombinedFile) then
        pcall(setclipboard_fn, rtext)
    end

    table.sort(scripts, function(a, b) return fullPath(a) < fullPath(b) end)

    -- ── Batching / resume state ──
    -- Only track cross-run progress when it actually helps: when batching, or
    -- when decompiling (the crash-prone path). A plain single-run bytecode dump
    -- skips the per-script marker writes entirely — that's ~80k fewer file
    -- writes on a 27k-script game, and file I/O is what stalls/crashes phones.
    local batch = tonumber(CONFIG.Batch) or 0
    local trackResume = CONFIG.Resume and (batch > 0 or CONFIG.Decompile)

    local progressPath = CONFIG.OutputFolder .. "/_progress.txt"
    local currentPath  = CONFIG.OutputFolder .. "/_current.txt"
    local combinedPath = CONFIG.OutputFolder .. "/_ALL.txt"
    local doneSet, doneCount, resuming = {}, 0, false
    if trackResume and readfile_fn then
        pcall(function()
            if isfile_fn and isfile_fn(progressPath) then
                for line in (readfile_fn(progressPath) .. "\n"):gmatch("(.-)\n") do
                    if line ~= "" and not doneSet[line] then doneSet[line] = true; doneCount = doneCount + 1 end
                end
            end
        end)
        pcall(function()
            if isfile_fn and isfile_fn(currentPath) then
                local c = readfile_fn(currentPath)
                if c and c ~= "" and not doneSet[c] then
                    doneSet[c] = true; doneCount = doneCount + 1
                    warn("[MobileDumper] Skipping script that crashed last run: " .. c)
                end
            end
        end)
        resuming = doneCount > 0
    end

    -- Combined file: on a FRESH run write the header; on a resume keep the
    -- existing _ALL.txt and append to it.
    local combinedOK = false
    if CONFIG.CombinedFile and appendfile_fn then
        if resuming and isfile_fn and isfile_fn(combinedPath) then
            combinedOK = true
        else
            combinedOK = pcall(writefile_fn, combinedPath,
                ("-- Whole game code dump  |  %s (PlaceId %s)  |  %s\n\n")
                :format(game.Name ~= "" and game.Name or "Game", tostring(game.PlaceId),
                        os.date("!%Y-%m-%d %H:%M:%S UTC")))
        end
    end
    local perFile = CONFIG.PerScriptFiles or not combinedOK

    local function markCurrent(p) if trackResume and writefile_fn then pcall(writefile_fn, currentPath, p) end end
    local function clearCurrent() if trackResume and writefile_fn then pcall(writefile_fn, currentPath, "") end end
    local function markDone(p) if trackResume and appendfile_fn then pcall(appendfile_fn, progressPath, p .. "\n") end end

    -- ── Scripts (streamed, resumable, batched) ──
    notify(("Dumping %d scripts%s%s..."):format(#scripts,
        resuming and (" (resuming, %d done)"):format(doneCount) or "",
        batch > 0 and (" [batch %d]"):format(batch) or ""))
    local got, skipped, thisRun, batchHit = 0, 0, 0, false
    for i, scr in ipairs(scripts) do
        local path = fullPath(scr)
        if doneSet[path] then
            -- already dumped in a previous run
        elseif batch > 0 and thisRun >= batch then
            batchHit = true
            break                      -- stop; leave the rest for the next run
        else
            local cn = "Script"; pcall(function() cn = scr.ClassName end)
            markCurrent(path)          -- record BEFORE the risky read/decompile
            local body, how = readScript(scr)
            clearCurrent()             -- survived it
            if body then got = got + 1 else skipped = skipped + 1 end
            local block = ("-- %s  (%s)  [%s]\n\n%s"):format(path, cn, how, body or ("-- " .. how))
            if perFile then pcall(writefile_fn, safePath(path), block) end
            if combinedOK then
                pcall(appendfile_fn, combinedPath,
                      "\n------------------------------------------------------------\n" .. block .. "\n")
            end
            markDone(path)
            thisRun = thisRun + 1
            body, block = nil, nil
            if thisRun % CONFIG.YieldEvery == 0 then task.wait() end
            if thisRun % 2000 == 0 then notify(("Dumping... %d this run (%d/%d total)"):format(thisRun, doneCount + thisRun, #scripts)) end
        end
    end

    local totalDone = doneCount + thisRun
    pcall(writefile_fn, CONFIG.OutputFolder .. "/_index.txt",
        ("Remotes: %d | Scripts total: %d | done: %d | this run: %d (read %d, skipped %d)%s")
        :format(#remotes, #scripts, totalDone, thisRun, got, skipped,
                batchHit and " | BATCH LIMIT HIT - run again for the next batch" or ""))

    -- ── Produce a shareable result, ONLY once the whole game is done ──
    -- Clipboard and on-screen notifications are unreliable on some mobile
    -- executors ("it said nothing"), so the result ALWAYS goes to a file you
    -- can open: MobileDump/_LINK.txt. It holds the raw link, or the exact
    -- failure reason, or a pointer to the local _ALL.txt.
    local linkPath = CONFIG.OutputFolder .. "/_LINK.txt"
    if batchHit then
        local msg = ("Batch done: %d/%d dumped. RUN IT AGAIN for the next %d."):format(totalDone, #scripts, batch)
        pcall(writefile_fn, linkPath, msg)
        notify(msg)
    elseif combinedOK and readfile_fn then
        local okR, all = pcall(readfile_fn, combinedPath)
        if okR and type(all) == "string" then
            if CONFIG.CopyChunks and setclipboard_fn then
                -- Copy the CODE ITSELF to the clipboard, in clipboard-sized
                -- chunks. Paste chunk 1, press ] (or run getgenv().MobileDumper_Next())
                -- for the next, paste, repeat - grab as many chunks as you need.
                local chunks = {}
                for i = 1, #all, CONFIG.ClipChunkSize do
                    chunks[#chunks + 1] = all:sub(i, i + CONFIG.ClipChunkSize - 1)
                end
                local total = #chunks
                local cur = 0
                local G = getgenv_fn()
                local function copyChunk(idx)
                    if idx < 1 or idx > total then return end
                    cur = idx
                    pcall(setclipboard_fn, chunks[idx])
                    pcall(writefile_fn, linkPath,
                        ("CLIPBOARD CHUNK %d/%d copied. Paste it, then press ] for next (or [ for previous).\n"
                         .. "Or run getgenv().MobileDumper_Next() / MobileDumper_Prev().\n"
                         .. "Join all %d chunks in order for the full code."):format(idx, total, total))
                    notify(("Copied chunk %d/%d - paste it, then ] for next"):format(idx, total))
                end
                G.MobileDumper_Next = function() copyChunk(math.min(cur + 1, total)) end
                G.MobileDumper_Prev = function() copyChunk(math.max(cur - 1, 1)) end
                G.MobileDumper_Chunk = copyChunk          -- jump to any chunk number
                G.MobileDumper_ChunkCount = total
                local okU, UIS = pcall(function() return game:GetService("UserInputService") end)
                if okU and UIS then
                    UIS.InputBegan:Connect(function(i, gpe)
                        if gpe then return end
                        if i.KeyCode == Enum.KeyCode.RightBracket then G.MobileDumper_Next()
                        elseif i.KeyCode == Enum.KeyCode.LeftBracket then G.MobileDumper_Prev() end
                    end)
                end
                copyChunk(1)
            elseif CONFIG.Upload and #all <= CONFIG.UploadCap then
                -- Write a pending marker FIRST so _LINK.txt is never empty,
                -- then upload in the BACKGROUND: a slow or hung request must
                -- not block the run from finishing. The link/error replaces
                -- the pending marker when the upload returns.
                pcall(writefile_fn, linkPath,
                    ("Uploading %d bytes... reopen this file in a few seconds for the link.\n"
                     .. "(If this message stays, the upload is stuck - the full code is at %s)")
                    :format(#all, combinedPath))
                notify(("Uploading %d bytes in the background - link lands in _LINK.txt"):format(#all))
                task.spawn(function()
                    local url, uerr = uploadPaste(all)
                    local result
                    if url then
                        if url:find("\n") then
                            result = "CODE TOO BIG FOR ONE PASTE - split into parts.\n"
                                .. "Open each link, copy its text, and join them in order:\n\n" .. url
                        else
                            result = "RAW CODE LINK:\n" .. url
                        end
                        if setclipboard_fn then pcall(setclipboard_fn, url) end
                        print("[MobileDumper] Raw code link(s):\n" .. url)
                    else
                        result = "UPLOAD FAILED: " .. tostring(uerr)
                            .. "\n\nThe full code is saved locally at " .. combinedPath
                    end
                    pcall(writefile_fn, linkPath, result)
                    notify(result:gsub("\n", " "):sub(1, 180))
                end)
            else
                local result = ("Dump is %d bytes - too big to upload. Full code is at %s"):format(#all, combinedPath)
                pcall(writefile_fn, linkPath, result)
                notify(result:gsub("\n", " "):sub(1, 180))
            end
        end
    elseif CONFIG.CombinedFile and not appendfile_fn then
        pcall(writefile_fn, linkPath, "No appendfile on this executor - per-script files hold the code under " .. CONFIG.OutputFolder)
        notify("No appendfile on this executor - per-script files hold the code.")
    end

    -- On full completion, clear the resume log so a later run starts fresh
    -- (otherwise re-running would skip everything and appear to do nothing).
    if not batchHit and trackResume and writefile_fn then
        pcall(writefile_fn, progressPath, "")
        pcall(writefile_fn, currentPath, "")
    end

    notify(("Done. %d remotes, %d/%d scripts -> /%s (link in _LINK.txt)"):format(#remotes, totalDone, #scripts, CONFIG.OutputFolder))
    print(("[MobileDumper] Done. Remotes: %d | this run: %d | total: %d/%d. See /%s/_LINK.txt and _index.txt")
        :format(#remotes, thisRun, totalDone, #scripts, CONFIG.OutputFolder))
end

local ok, err = pcall(run)
if not ok then warn("[MobileDumper] Error: " .. tostring(err)); notify("Error: " .. tostring(err)) end
