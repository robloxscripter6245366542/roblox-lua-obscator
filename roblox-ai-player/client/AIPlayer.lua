-- AIPlayer.lua — the loadstring you run in your executor. NO in-game UI.
--
--   loadstring(game:HttpGet("<raw url of this file>"))()
--
-- It connects to your connector (server.js). Run it on TWO accounts in the
-- same Roblox server, with the same ROOM:
--   * ROLE = "human" on your main account  — it just shares who/where you are
--   * ROLE = "ai"    on a second account    — the connector's brain drives it
--
-- You then just TALK in Roblox chat. The AI account hears you, the brain
-- (Claude / ChatGPT in the connector app) decides what to say and do, and this
-- script makes the AI chat back, walk, jump, touch pads, click buttons, race…
--
-- ToS note: automating a second account with an executor breaks Roblox's rules
-- and can get both accounts banned. Use at your own risk.

--========================== CONFIG ==========================--
local CONNECTOR_URL = "ws://127.0.0.1:8080/ws" -- ws://host:port/ws  OR  http://host:port  (auto HTTP-poll fallback)
local ROOM          = "myroom"                  -- same code on both accounts to pair them
local ROLE          = "ai"                      -- "ai" on the bot account, "human" on yours
local AI_NAME       = "Buddy"                    -- what the AI calls itself
--============================================================--

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local Pathfinding = game:GetService("PathfindingService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextChatService = game:GetService("TextChatService")
local VIM = game:FindService("VirtualInputManager") or (function() local ok,v=pcall(function() return game:GetService("VirtualInputManager") end) return ok and v or nil end)()

local LP = Players.LocalPlayer
local function log(...) print("[AIPlayer]", ...) end
local sendRaw = function(_) end -- set by the transport once connected

-- executor helpers (all optional; guarded)
local _firetouch = rawget(getfenv(), "firetouchinterest") or (fireclickdetector and nil)
local _firesignal = rawget(getfenv(), "firesignal")
local _getconns = rawget(getfenv(), "getconnections")

--========================== CHARACTER ==========================--
local function parts()
  local c = LP.Character
  if not c then return nil end
  return c, c:FindFirstChildOfClass("Humanoid"), c:FindFirstChild("HumanoidRootPart")
end

--========================== MOVEMENT ==========================--
local target = nil         -- Vector3 we are walking toward (or nil)
local targetPlayer = nil   -- player name to follow (updates target each tick)
local followDist = 5
local lastPos, lastMoveCheck, stuck = nil, 0, false

local function walkStep()
  local _, hum, hrp = parts()
  if not hum or not hrp then return end
  -- following: keep retargeting the player's position
  if targetPlayer then
    local p = Players:FindFirstChild(targetPlayer)
    local ohrp = p and p.Character and p.Character:FindFirstChild("HumanoidRootPart")
    if ohrp then target = ohrp.Position end
  end
  if not target then return end
  local flat = Vector3.new(target.X, hrp.Position.Y, target.Z)
  local dist = (Vector3.new(hrp.Position.X, 0, hrp.Position.Z) - Vector3.new(target.X, 0, target.Z)).Magnitude
  if targetPlayer and dist <= followDist then
    -- close enough to a followed player: idle
    return
  end
  if dist < 3 and not targetPlayer then target = nil return end
  hum:MoveTo(flat)
end

-- stuck detection -> report upward so the brain can tell us to jump
local function updateStuck()
  local _, _, hrp = parts()
  if not hrp then stuck = false return end
  if target and lastPos then
    if (hrp.Position - lastPos).Magnitude < 1 then stuck = true else stuck = false end
  else
    stuck = false
  end
  lastPos = hrp.Position
end

-- pathfind for one-shot moveTo over obstacles (best-effort; falls back to direct)
local function pathTo(dest)
  local _, hum, hrp = parts()
  if not hum or not hrp then return end
  local ok, path = pcall(function()
    local p = Pathfinding:CreatePath({ AgentCanJump = true, AgentRadius = 2, AgentHeight = 5 })
    p:ComputeAsync(hrp.Position, dest)
    return p
  end)
  if ok and path and path.Status == Enum.PathStatus.Success then
    for _, wp in ipairs(path:GetWaypoints()) do
      if wp.Action == Enum.PathWaypointAction.Jump then hum.Jump = true end
      hum:MoveTo(wp.Position)
      local reached = hum.MoveToFinished:Wait()
      if reached == false then break end
    end
  else
    target = dest
  end
end

--========================== ACTIONS ==========================--
local function say(text)
  if not text or text == "" then return end
  pcall(function()
    if TextChatService.ChatVersion == Enum.ChatVersion.TextChatService then
      local ch = TextChatService:FindFirstChild("TextChannels")
      ch = ch and ch:FindFirstChild("RBXGeneral")
      if ch then ch:SendAsync(text) end
    else
      local ev = ReplicatedStorage:FindFirstChild("DefaultChatSystemChatEvents")
      ev = ev and ev:FindFirstChild("SayMessageRequest")
      if ev then ev:FireServer(text, "All") end
    end
  end)
end

local function findPartByName(matchStr)
  matchStr = string.lower(matchStr or "")
  local _, _, hrp = parts()
  local best, bestD = nil, math.huge
  for _, d in ipairs(workspace:GetDescendants()) do
    if d:IsA("BasePart") and string.find(string.lower(d.Name), matchStr, 1, true) then
      local dd = hrp and (d.Position - hrp.Position).Magnitude or 0
      if dd < bestD then best, bestD = d, dd end
    end
  end
  return best
end

local function touchPart(matchStr)
  local part = findPartByName(matchStr)
  local _, _, hrp = parts()
  if not part or not hrp then return end
  if _firetouch then
    pcall(function() _firetouch(hrp, part, 0); task.wait(0.05); _firetouch(hrp, part, 1) end)
  else
    pathTo(part.Position) -- no executor touch fn: just walk onto it
  end
end

local function findButton(matchStr)
  matchStr = string.lower(matchStr or "")
  local pg = LP:FindFirstChild("PlayerGui")
  if not pg then return nil end
  for _, d in ipairs(pg:GetDescendants()) do
    if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
      local name = string.lower(d.Name)
      local txt = d:IsA("TextButton") and string.lower(d.Text) or ""
      if string.find(name, matchStr, 1, true) or (txt ~= "" and string.find(txt, matchStr, 1, true)) then
        return d
      end
    end
  end
  return nil
end

local function clickButton(matchStr)
  local btn = findButton(matchStr)
  if not btn then return end
  -- 1) fire the signal directly (best on executors)
  if _firesignal then
    pcall(function() _firesignal(btn.MouseButton1Click) end)
    pcall(function() _firesignal(btn.Activated) end)
    return
  end
  -- 2) fire existing connections
  if _getconns then
    local ok = pcall(function()
      for _, c in ipairs(_getconns(btn.MouseButton1Click)) do c:Fire() end
    end)
    if ok then return end
  end
  -- 3) synthesize a real mouse click at the button's centre
  if VIM then
    local pos = btn.AbsolutePosition
    local size = btn.AbsoluteSize
    local x = pos.X + size.X / 2
    local y = pos.Y + size.Y / 2 + 36 -- approx GUI inset
    pcall(function()
      VIM:SendMouseButtonEvent(x, y, 0, true, game, 0)
      task.wait(0.05)
      VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
    end)
  end
end

local function fireRemote(matchStr, args)
  matchStr = string.lower(matchStr or "")
  for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
    if (d:IsA("RemoteEvent") or d:IsA("RemoteFunction")) and string.find(string.lower(d.Name), matchStr, 1, true) then
      pcall(function()
        if d:IsA("RemoteEvent") then d:FireServer(table.unpack(args or {}))
        else d:InvokeServer(table.unpack(args or {})) end
      end)
      return
    end
  end
end

-- run a script the brain wrote, in the executor, and report the result back so
-- the brain can fix it. This is how the AI "makes scripts for the game + tests".
local function runGenScript(code, id)
  if type(code) ~= "string" or code == "" then return end
  if type(loadstring) ~= "function" then
    sendRaw({ type = "scriptResult", id = id, ok = false, err = "no loadstring in this executor" })
    return
  end
  local chunk, compileErr = loadstring(code)
  if not chunk then
    sendRaw({ type = "scriptResult", id = id, ok = false, err = "compile: " .. tostring(compileErr) })
    return
  end
  task.spawn(function()
    local ok, err = pcall(chunk)
    sendRaw({ type = "scriptResult", id = id, ok = ok, err = ok and nil or tostring(err) })
    log(ok and ("script #" .. tostring(id) .. " ran ok") or ("script #" .. tostring(id) .. " errored: " .. tostring(err)))
  end)
end

local function execute(a)
  if type(a) ~= "table" or not a.type then return end
  if a.type == "chat" then say(a.text)
  elseif a.type == "runScript" then runGenScript(a.code, a.id)
  elseif a.type == "jump" then local _, hum = parts() if hum then hum.Jump = true end
  elseif a.type == "stop" then target = nil targetPlayer = nil
  elseif a.type == "moveTo" then targetPlayer = nil task.spawn(pathTo, Vector3.new(a.x, a.y, a.z))
  elseif a.type == "follow" then targetPlayer = a.target or targetPlayer followDist = a.distance or followDist
  elseif a.type == "touch" then touchPart(a.match)
  elseif a.type == "clickGui" then clickButton(a.match)
  elseif a.type == "fireRemote" then fireRemote(a.match, a.args)
  end
end

--========================== STATE SNAPSHOT ==========================--
local lastHeavy, cachedParts, cachedButtons = 0, {}, {}
local function gatherState()
  local _, hum, hrp = parts()
  local st = { pos = hrp and { x = hrp.Position.X, y = hrp.Position.Y, z = hrp.Position.Z } or nil, stuck = stuck }
  -- nearby players
  local pl = {}
  for _, p in ipairs(Players:GetPlayers()) do
    if p ~= LP and p.Character and p.Character:FindFirstChild("HumanoidRootPart") and hrp then
      pl[#pl + 1] = { name = p.Name, dist = math.floor((p.Character.HumanoidRootPart.Position - hrp.Position).Magnitude) }
    end
  end
  st.players = pl
  -- heavy scan (parts + buttons) at most every 2s
  if tick() - lastHeavy > 2 then
    lastHeavy = tick()
    local seen, names = {}, {}
    if hrp then
      for _, d in ipairs(workspace:GetDescendants()) do
        if d:IsA("BasePart") and d.Name ~= "" and not seen[d.Name] then
          if (d.Position - hrp.Position).Magnitude < 80 then
            seen[d.Name] = true; names[#names + 1] = d.Name
            if #names >= 25 then break end
          end
        end
      end
    end
    cachedParts = names
    local btns, pg = {}, LP:FindFirstChild("PlayerGui")
    if pg then
      for _, d in ipairs(pg:GetDescendants()) do
        if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
          btns[#btns + 1] = (d:IsA("TextButton") and d.Text ~= "" and d.Text) or d.Name
          if #btns >= 25 then break end
        end
      end
    end
    cachedButtons = btns
  end
  st.parts = cachedParts
  st.buttons = cachedButtons
  return st
end

--========================== TRANSPORT ==========================--
local isWS = string.sub(CONNECTOR_URL, 1, 3) == "ws:" or string.sub(CONNECTOR_URL, 1, 4) == "wss:"
local sessionId = nil

local function onServerMessage(obj)
  if type(obj) ~= "table" then return end
  if obj.type == "welcome" then
    sessionId = obj.sessionId
    log("connected as", ROLE, "room", ROOM, obj.paired and ("· paired with " .. obj.paired) or "· waiting for partner")
  elseif obj.type == "act" then
    for _, a in ipairs(obj.actions or {}) do execute(a) end
  end
end

-- chat relay (AI hears the room and forwards it to the brain)
local function hookChat()
  if ROLE ~= "ai" then return end
  local function relay(from, text)
    if not text or text == "" then return end
    if from == LP.Name then return end
    sendRaw({ type = "chat", from = from, text = text })
  end
  pcall(function()
    if TextChatService.ChatVersion == Enum.ChatVersion.TextChatService then
      TextChatService.MessageReceived:Connect(function(m)
        local from = "someone"
        if m.TextSource then
          local p = Players:GetPlayerByUserId(m.TextSource.UserId)
          if p then from = p.Name end
        end
        relay(from, m.Text)
      end)
    end
  end)
  -- legacy chat + always-on fallback
  local function hookPlayer(p) p.Chatted:Connect(function(msg) relay(p.Name, msg) end) end
  for _, p in ipairs(Players:GetPlayers()) do if p ~= LP then pcall(hookPlayer, p) end end
  Players.PlayerAdded:Connect(function(p) pcall(hookPlayer, p) end)
end

-- WebSocket transport
local function startWS()
  local connect = (rawget(getfenv(), "WebSocket") and WebSocket.connect)
    or (syn and syn.websocket and syn.websocket.connect)
    or (rawget(getfenv(), "websocket") and websocket.connect)
  if not connect then return false end
  local ok, ws = pcall(connect, CONNECTOR_URL)
  if not ok or not ws then log("WebSocket connect failed:", tostring(ws)); return false end
  sendRaw = function(obj) pcall(function() ws:Send(HttpService:JSONEncode(obj)) end) end
  ws.OnMessage:Connect(function(data)
    local ok2, obj = pcall(function() return HttpService:JSONDecode(data) end)
    if ok2 then onServerMessage(obj) end
  end)
  ws.OnClose:Connect(function() log("socket closed") end)
  sendRaw({ type = "hello", role = ROLE, room = ROOM, username = LP.Name, placeId = game.PlaceId })
  return true
end

-- HTTP-poll transport (for executors without WebSocket)
local function httpReq(method, path, bodyTable)
  local reqfn = (syn and syn.request) or (http and http.request) or rawget(getfenv(), "http_request") or rawget(getfenv(), "request")
  local base = CONNECTOR_URL
  if isWS then base = (string.sub(base,1,4)=="wss:" and "https" or "http") .. string.sub(base, (string.find(base, ":") )) end
  base = base:gsub("/ws$", ""):gsub("/$", "")
  local url = base .. path
  if reqfn then
    local res = reqfn({ Url = url, Method = method, Headers = { ["Content-Type"] = "application/json" }, Body = bodyTable and HttpService:JSONEncode(bodyTable) or nil })
    if res and res.Body then local ok, j = pcall(function() return HttpService:JSONDecode(res.Body) end) if ok then return j end end
    return nil
  end
  -- last resort: GET-only HttpGet can't POST; bail
  return nil
end

local chatQueue, outEvents = {}, {}
local function startHTTP()
  local join = httpReq("POST", "/join", { role = ROLE, room = ROOM, username = LP.Name, placeId = game.PlaceId })
  if not join or not join.sessionId then log("HTTP join failed — check CONNECTOR_URL / executor http support"); return false end
  sessionId = join.sessionId
  log("connected (http) as", ROLE, "room", ROOM, join.paired and ("· paired with " .. join.paired) or "")
  sendRaw = function(obj)
    if obj.type == "chat" then chatQueue[#chatQueue + 1] = { from = obj.from, text = obj.text }
    else outEvents[#outEvents + 1] = obj end
  end
  task.spawn(function()
    while sessionId do
      local body = { sessionId = sessionId, username = LP.Name, state = gatherState() }
      if #chatQueue > 0 then body.chat = chatQueue chatQueue = {} end
      if #outEvents > 0 then body.events = outEvents outEvents = {} end
      local res = httpReq("POST", "/poll", body)
      if res and res.messages then for _, m in ipairs(res.messages) do onServerMessage(m) end end
      task.wait(0.4)
    end
  end)
  return true
end

--========================== MAIN LOOPS ==========================--
local connected = false
if isWS then connected = startWS() end
if not connected then
  if isWS then log("falling back to HTTP poll…") end
  connected = startHTTP()
end
if not connected then log("could not connect to connector at " .. CONNECTOR_URL); return end

hookChat()

-- movement + stuck detection
RunService.Heartbeat:Connect(function()
  pcall(walkStep)
end)
task.spawn(function()
  while true do pcall(updateStuck) task.wait(0.4) end
end)

-- state uplink (WS mode; HTTP mode sends state in its poll loop)
if isWS then
  task.spawn(function()
    while sessionId do
      if sendRaw then sendRaw({ type = "state", username = LP.Name, state = gatherState() }) end
      task.wait(0.4)
    end
  end)
end

log("running. Role=" .. ROLE .. "  Room=" .. ROOM .. "  — just chat in game to talk to the AI.")
