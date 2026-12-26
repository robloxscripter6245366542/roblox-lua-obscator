local Players = game:GetService("Players")
local CoreGui = game:GetService("CoreGui")
local HttpService = game:GetService("HttpService")
local TextService = game:GetService("TextService")
local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer and LocalPlayer:WaitForChild("PlayerGui")

local function now() return os.clock() end

local UI = nil
local function logMsg(msg, color)
	if UI and UI.log then UI.log(msg, color) end
end

local S = {
	running = false, clicks = 0, TARGET_CLICKS = 7,
	events = {}, channelHits = {}, watchers = {},
	confirmButtons = {}, keyBoxes = {}, logBusy = false,
	targetRoots = {},
	httpLog = {}, httpSeq = 0, httpUrlCounts = {},
	httpWrappersInstalled = false, httpOrig = {},
	httpWrappers = {},
	monitorGui = nil, modifiesGui = nil,
	errorPopups = {},
	rules = {}, ruleSeq = 0,
	builtinStates = {},
	autoBypass = true,
	autoClickEnabled = true,
	autoClickInterval = 0.3,
	extractedKeys = {},
	keysCopied = {},
	foundKeyUrls = {},
	bypassActive = false,
	lastAutoClick = 0,
	autoScanRunning = false,
	totalBypassed = 0,
	linkvertisePatterns = {},
}

local KEY_CANDIDATES = {
	"", " ", "test", "admin", "key", "1234", "junkie", "jnkie",
	"JUNKIE", "Junkie", "free", "premium", "Breadware",
	"bypass", "BYPASS", "unlock", "UNLOCK", "verify", "VERIFY",
	"getkey", "GETKEY", "nokey", "fullaccess", "vip", "VIP",
	"master", "MASTER", "owner", "OWNER", "dev", "DEV",
	"paid", "PAID", "pro", "PRO", "real", "REAL",
	"hwid", "HWID", "script", "SCRIPT", "executor", "EXECUTOR",
	"xeno", "Xeno", "XENO", "fluxus", "Fluxus", "FLUXUS",
	"delta", "Delta", "DELTA", "hydrogen", "Hydrogen", "HYDROGEN",
	"arceus", "Arceus", "ARCEUS", "krnl", "KRNL", "synapse",
	"true", "TRUE", "1", "yes", "YES", "allow", "ALLOW",
	"access", "ACCESS", "granted", "GRANTED", "valid", "VALID",
	"confirmed", "CONFIRMED", "activated", "ACTIVATED",
}

local KEY_EXTRACT_PATTERNS = {
	'"key"%s*:%s*"([^"]+)"',
	'"Key"%s*:%s*"([^"]+)"',
	'"KEY"%s*:%s*"([^"]+)"',
	'"token"%s*:%s*"([^"]+)"',
	'"Token"%s*:%s*"([^"]+)"',
	'"access_key"%s*:%s*"([^"]+)"',
	'"accessKey"%s*:%s*"([^"]+)"',
	'"script_key"%s*:%s*"([^"]+)"',
	'"scriptKey"%s*:%s*"([^"]+)"',
	'"hwid_key"%s*:%s*"([^"]+)"',
	'"license"%s*:%s*"([^"]+)"',
	'"License"%s*:%s*"([^"]+)"',
	'"code"%s*:%s*"([^"]+)"',
	'"Code"%s*:%s*"([^"]+)"',
	'"pass"%s*:%s*"([^"]+)"',
	'"password"%s*:%s*"([^"]+)"',
	'"secret"%s*:%s*"([^"]+)"',
	'"auth"%s*:%s*"([^"]+)"',
	'"unlock"%s*:%s*"([^"]+)"',
	'"verify"%s*:%s*"([^"]+)"',
	'"getkey"%s*:%s*"([^"]+)"',
	'"checkpoint"%s*:%s*"([^"]+)"',
	'key=([%w%-_%.]+)',
	'token=([%w%-_%.]+)',
	'access=([%w%-_%.]+)',
}

local BYPASS_URL_PATTERNS = {
	"linkvertise", "link%-to", "loot%-link", "lootlink",
	"mobile%-gate", "gateway%.spdm", "flux%.li", "fluxus%.dev",
	"bstlar", "boost%.ink", "social%-unlock", "sub2get",
	"sub2unlock", "rekonise", "pandadevelopment", "keyrblx",
	"getkey", "keyauth", "auth%.gg",
}

local function isKeyUrl(url)
	if type(url) ~= "string" then return false end
	local lower = url:lower()
	for _, pat in ipairs(BYPASS_URL_PATTERNS) do
		if lower:find(pat, 1, true) then return true end
	end
	if lower:find("key") or lower:find("auth") or lower:find("verify")
		or lower:find("license") or lower:find("check") or lower:find("validate")
		or lower:find("gate") or lower:find("token") then
		return true
	end
	return false
end

local function extractKeysFromBody(body, url)
	if type(body) ~= "string" or #body == 0 then return {} end
	local found = {}
	for _, pattern in ipairs(KEY_EXTRACT_PATTERNS) do
		for key in body:gmatch(pattern) do
			if #key >= 2 and #key <= 512 and not key:find("^%s*$") then
				found[key] = true
			end
		end
	end
	local decoded = body:match('^%s*{') ~= nil
	if decoded then
		pcall(function()
			local data = HttpService:JSONDecode(body)
			if type(data) == "table" then
				local function scanTable(t, depth)
					if depth > 5 then return end
					for k, v in pairs(t) do
						local ks = tostring(k):lower()
						if type(v) == "string" and #v >= 2 and #v <= 512 then
							if ks:find("key") or ks:find("token") or ks:find("code")
								or ks:find("pass") or ks:find("secret") or ks:find("license")
								or ks:find("auth") or ks:find("unlock") or ks:find("access") then
								found[v] = true
							end
						elseif type(v) == "table" then
							scanTable(v, depth + 1)
						end
					end
				end
				scanTable(data, 0)
			end
		end)
	end
	return found
end

local function trySetClipboard(text)
	local ok = pcall(function()
		if setclipboard then setclipboard(text)
		elseif toclipboard then toclipboard(text)
		elseif set_clipboard then set_clipboard(text)
		end
	end)
	return ok
end

local BUILTIN_RULES = {
	{ id = "B_tier_free",      kind = "body", pattern = '"tier"%s*:%s*"free"',            replacement = '"tier":"full"',     label = 'tier "free" -> "full"' },
	{ id = "B_tier_basic",     kind = "body", pattern = '"tier"%s*:%s*"basic"',           replacement = '"tier":"full"',     label = 'tier "basic" -> "full"' },
	{ id = "B_tier_trial",     kind = "body", pattern = '"tier"%s*:%s*"trial"',           replacement = '"tier":"full"',     label = 'tier "trial" -> "full"' },
	{ id = "B_plan_free",      kind = "body", pattern = '"plan"%s*:%s*"free"',            replacement = '"plan":"premium"',  label = 'plan "free" -> "premium"' },
	{ id = "B_ok_false",       kind = "body", pattern = '"ok"%s*:%s*false',               replacement = '"ok":true',         label = 'ok false -> true' },
	{ id = "B_valid_false",    kind = "body", pattern = '"valid"%s*:%s*false',            replacement = '"valid":true',      label = 'valid false -> true' },
	{ id = "B_success_false",  kind = "body", pattern = '"success"%s*:%s*false',          replacement = '"success":true',    label = 'success false -> true' },
	{ id = "B_premium_false",  kind = "body", pattern = '"premium"%s*:%s*false',          replacement = '"premium":true',    label = 'premium false -> true' },
	{ id = "B_banned_true",    kind = "body", pattern = '"banned"%s*:%s*true',            replacement = '"banned":false',    label = 'banned true -> false' },
	{ id = "B_trialUsed_true", kind = "body", pattern = '"trialUsed"%s*:%s*true',         replacement = '"trialUsed":false', label = 'trialUsed true -> false' },
	{ id = "B_trialUsedBy",    kind = "body", pattern = '"trialUsedBy"%s*:%s*"[^"]*"',    replacement = '"trialUsedBy":""',  label = 'Remove trialUsedBy' },
	{ id = "B_trial_num",      kind = "body", pattern = '"trial"%s*:%s*%d+',              replacement = '"trial":0',         label = 'trial number -> 0' },
	{ id = "B_notfull",        kind = "body", pattern = '"skipped"%s*:%s*"not a full key"', replacement = '"skipped":""',    label = 'Remove not a full key' },
	{ id = "B_msg_key",        kind = "body", pattern = '"msg"%s*:%s*"[^"]*KEY[^"]*"',   replacement = '"msg":""',          label = 'Remove msg KEY REJECTED' },
	{ id = "B_url_xeno",       kind = "url",  pattern = "e=Xeno",                         replacement = "e=Real",            label = 'URL e=Xeno -> e=Real' },
	{ id = "B_verified_false", kind = "body", pattern = '"verified"%s*:%s*false',          replacement = '"verified":true',   label = 'verified false -> true' },
	{ id = "B_auth_false",     kind = "body", pattern = '"authenticated"%s*:%s*false',     replacement = '"authenticated":true', label = 'authenticated false -> true' },
	{ id = "B_active_false",   kind = "body", pattern = '"active"%s*:%s*false',            replacement = '"active":true',     label = 'active false -> true' },
	{ id = "B_expired_true",   kind = "body", pattern = '"expired"%s*:%s*true',            replacement = '"expired":false',   label = 'expired true -> false' },
	{ id = "B_whitelisted_f",  kind = "body", pattern = '"whitelisted"%s*:%s*false',       replacement = '"whitelisted":true', label = 'whitelisted false -> true' },
	{ id = "B_hwid_banned",    kind = "body", pattern = '"hwid_banned"%s*:%s*true',        replacement = '"hwid_banned":false', label = 'hwid_banned true -> false' },
	{ id = "B_blacklisted",    kind = "body", pattern = '"blacklisted"%s*:%s*true',        replacement = '"blacklisted":false', label = 'blacklisted true -> false' },
	{ id = "B_licensed_f",     kind = "body", pattern = '"licensed"%s*:%s*false',          replacement = '"licensed":true',   label = 'licensed false -> true' },
	{ id = "B_key_valid_f",    kind = "body", pattern = '"key_valid"%s*:%s*false',         replacement = '"key_valid":true',  label = 'key_valid false -> true' },
	{ id = "B_keyValid_f",     kind = "body", pattern = '"keyValid"%s*:%s*false',          replacement = '"keyValid":true',   label = 'keyValid false -> true' },
	{ id = "B_access_denied",  kind = "body", pattern = '"access"%s*:%s*"denied"',         replacement = '"access":"granted"', label = 'access "denied" -> "granted"' },
	{ id = "B_status_expired", kind = "body", pattern = '"status"%s*:%s*"expired"',        replacement = '"status":"active"', label = 'status "expired" -> "active"' },
	{ id = "B_status_invalid", kind = "body", pattern = '"status"%s*:%s*"invalid"',        replacement = '"status":"valid"',  label = 'status "invalid" -> "valid"' },
	{ id = "B_status_banned",  kind = "body", pattern = '"status"%s*:%s*"banned"',         replacement = '"status":"active"', label = 'status "banned" -> "active"' },
	{ id = "B_status_free",    kind = "body", pattern = '"status"%s*:%s*"free"',           replacement = '"status":"premium"', label = 'status "free" -> "premium"' },
	{ id = "B_level_free",     kind = "body", pattern = '"level"%s*:%s*"free"',            replacement = '"level":"premium"', label = 'level "free" -> "premium"' },
	{ id = "B_rank_free",      kind = "body", pattern = '"rank"%s*:%s*"free"',             replacement = '"rank":"premium"',  label = 'rank "free" -> "premium"' },
	{ id = "B_role_user",      kind = "body", pattern = '"role"%s*:%s*"user"',             replacement = '"role":"admin"',    label = 'role "user" -> "admin"' },
	{ id = "B_trial_true",     kind = "body", pattern = '"isTrial"%s*:%s*true',            replacement = '"isTrial":false',   label = 'isTrial true -> false' },
	{ id = "B_cooldown",       kind = "body", pattern = '"cooldown"%s*:%s*%d+',            replacement = '"cooldown":0',      label = 'cooldown -> 0' },
	{ id = "B_uses_left",      kind = "body", pattern = '"uses_left"%s*:%s*0',             replacement = '"uses_left":999',   label = 'uses_left 0 -> 999' },
	{ id = "B_remaining_0",    kind = "body", pattern = '"remaining"%s*:%s*0',             replacement = '"remaining":999',   label = 'remaining 0 -> 999' },
}

local THEME = {
	winBg    = Color3.fromRGB(12, 12, 18),
	headerBg = Color3.fromRGB(16, 16, 24),
	panelBg  = Color3.fromRGB(18, 18, 28),
	inputBg  = Color3.fromRGB(22, 22, 34),
	stroke   = Color3.fromRGB(45, 45, 65),

	btnNeutral = { bg = Color3.fromRGB(32, 34, 48), txt = Color3.fromRGB(205, 210, 235), bd = Color3.fromRGB(55, 58, 80) },
	btnPurple  = { bg = Color3.fromRGB(48, 32, 85), txt = Color3.fromRGB(215, 185, 255), bd = Color3.fromRGB(85, 55, 145) },
	btnBlue    = { bg = Color3.fromRGB(26, 44, 72), txt = Color3.fromRGB(165, 205, 255), bd = Color3.fromRGB(45, 75, 120) },
	btnGreen   = { bg = Color3.fromRGB(24, 58, 42), txt = Color3.fromRGB(155, 245, 185), bd = Color3.fromRGB(42, 95, 70) },
	btnAmber   = { bg = Color3.fromRGB(55, 46, 24), txt = Color3.fromRGB(255, 220, 140), bd = Color3.fromRGB(90, 75, 40) },
	btnRed     = { bg = Color3.fromRGB(60, 22, 32), txt = Color3.fromRGB(255, 130, 140), bd = Color3.fromRGB(100, 38, 52) },
}

local function addStroke(inst, color, transparency)
	local st = Instance.new("UIStroke")
	st.Color = color or THEME.stroke
	st.Thickness = 1
	st.Transparency = transparency or 0.35
	st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	st.Parent = inst
	return st
end

local function applyBtnStyle(btn, preset, radius)
	btn.BackgroundColor3 = preset.bg
	btn.TextColor3 = preset.txt
	btn.AutoButtonColor = true
	local c = btn:FindFirstChildOfClass("UICorner") or Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius or 5)
	c.Parent = btn
	addStroke(btn, preset.bd, 0.25)
end

local function isBuiltinOn(id)
	local v = S.builtinStates[id]
	return v == nil and true or v
end

local SAFE_YIELD_BYTES = 120000
local SAFE_YIELD_TIME  = 0.008

local function plainReplace(haystack, needle, replacement)
	if not needle or needle == "" then return haystack, 0 end
	local parts, count = {}, 0
	local init = 1
	while true do
		local s, e = haystack:find(needle, init, true)
		if not s then
			parts[#parts + 1] = haystack:sub(init)
			break
		end
		parts[#parts + 1] = haystack:sub(init, s - 1)
		parts[#parts + 1] = replacement
		count += 1
		init = e + 1
	end
	return table.concat(parts), count
end

local function safeGsub(haystack, pattern, replacement)
	local len = #haystack
	if len <= SAFE_YIELD_BYTES then
		return haystack:gsub(pattern, replacement)
	end
	local parts, totalN = {}, 0
	local init = 1
	local lastYieldByte, lastYieldTime = 0, os.clock()
	while init <= len do
		local chunkEnd = math.min(init + SAFE_YIELD_BYTES - 1, len)
		if chunkEnd < len then
			local nl = haystack:find("\n", chunkEnd, true)
			if nl then chunkEnd = nl end
		end
		local newChunk, n = haystack:sub(init, chunkEnd):gsub(pattern, replacement)
		parts[#parts + 1] = newChunk
		totalN += n
		init = chunkEnd + 1
		if init - lastYieldByte >= SAFE_YIELD_BYTES or (os.clock() - lastYieldTime) >= SAFE_YIELD_TIME then
			lastYieldByte = init
			lastYieldTime = os.clock()
			if coroutine.isyieldable() then task.wait() end
		end
	end
	return table.concat(parts), totalN
end

local function makeWindow(name, titleText, sizeX, sizeY, noClose)
	local UIS = game:GetService("UserInputService")

	local gui = Instance.new("ScreenGui")
	gui.Name = name
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui:SetAttribute("_xenoTracerOwn", true)
	gui.Parent = (gethui and gethui()) or CoreGui or PlayerGui

	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(0, sizeX, 0, sizeY)
	frame.Position = UDim2.new(0.5, -sizeX/2, 0.5, -sizeY/2)
	frame.BackgroundColor3 = THEME.winBg
	frame.BorderSizePixel = 0
	frame.Active = false
	frame.Draggable = false
	frame.ClipsDescendants = true
	frame:SetAttribute("_xenoTracerOwn", true)
	frame.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = frame
	addStroke(frame, THEME.stroke, 0.2)

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 36)
	header.BackgroundColor3 = THEME.headerBg
	header.BorderSizePixel = 0
	header.Active = true
	header.Parent = frame
	local hc = Instance.new("UICorner")
	hc.CornerRadius = UDim.new(0, 8)
	hc.Parent = header

	local headerFill = Instance.new("Frame")
	headerFill.Size = UDim2.new(1, 0, 0, 10)
	headerFill.Position = UDim2.new(0, 0, 1, -10)
	headerFill.BackgroundColor3 = THEME.headerBg
	headerFill.BorderSizePixel = 0
	headerFill.ZIndex = 0
	headerFill.Parent = header

	local div = Instance.new("Frame")
	div.Size = UDim2.new(1, 0, 0, 1)
	div.Position = UDim2.new(0, 0, 1, -1)
	div.BackgroundColor3 = THEME.stroke
	div.BackgroundTransparency = 0.4
	div.BorderSizePixel = 0
	div.ZIndex = 1
	div.Parent = header

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(0.5, 0, 1, 0)
	title.Position = UDim2.new(0, 12, 0, 0)
	title.BackgroundTransparency = 1
	title.Text = titleText
	title.TextColor3 = Color3.fromRGB(205, 190, 250)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 14
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.TextTruncate = Enum.TextTruncate.AtEnd
	title.Parent = header

	local headerButtons = {}
	local closeBtn = nil
	if not noClose then
		closeBtn = Instance.new("TextButton")
		closeBtn.Name = "CloseBtn"
		closeBtn.Size = UDim2.new(0, 26, 0, 24)
		closeBtn.Position = UDim2.new(1, -32, 0, 6)
		closeBtn.Text = "X"
		closeBtn.Font = Enum.Font.GothamBold
		closeBtn.TextSize = 13
		closeBtn.ZIndex = 6
		closeBtn.Parent = header
		applyBtnStyle(closeBtn, THEME.btnRed, 5)
		table.insert(headerButtons, closeBtn)
	end

	local cursorRight = noClose and 8 or 38
	local function makeHeaderBtn(text, width, preset)
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(0, width, 0, 24)
		b.Position = UDim2.new(1, -(cursorRight + width), 0, 6)
		b.Text = text
		b.Font = Enum.Font.GothamBold
		b.TextSize = 11
		b.ZIndex = 5
		b.Parent = header
		applyBtnStyle(b, preset or THEME.btnNeutral, 5)
		cursorRight += width + 6
		table.insert(headerButtons, b)
		return b
	end

	local function isPointInGui(guiObj, pos)
		if not guiObj or not guiObj.Visible then return false end
		local tl = guiObj.AbsolutePosition
		local sz = guiObj.AbsoluteSize
		return pos.X >= tl.X and pos.X <= tl.X + sz.X
			and pos.Y >= tl.Y and pos.Y <= tl.Y + sz.Y
	end

	local function isOnHeaderButton(pos)
		for _, btn in ipairs(headerButtons) do
			if isPointInGui(btn, pos) then return true end
		end
		return false
	end

	local dragging = false
	local dragInput = nil
	local dragStart = Vector2.zero
	local startPos = UDim2.zero

	header.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1
			and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if isOnHeaderButton(input.Position) then return end

		dragging = true
		dragInput = input
		dragStart = input.Position
		startPos = frame.Position

		local endedConn
		endedConn = input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then
				dragging = false
				dragInput = nil
				if endedConn then endedConn:Disconnect() end
			end
		end)
	end)

	header.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement
			or input.UserInputType == Enum.UserInputType.Touch then
			dragInput = input
		end
	end)

	local moveConn = UIS.InputChanged:Connect(function(input)
		if not dragging or input ~= dragInput then return end
		local delta = input.Position - dragStart
		frame.Position = UDim2.new(
			startPos.X.Scale,
			startPos.X.Offset + delta.X,
			startPos.Y.Scale,
			startPos.Y.Offset + delta.Y
		)
	end)

	gui.Destroying:Connect(function()
		if moveConn then moveConn:Disconnect() end
	end)

	return gui, frame, closeBtn, makeHeaderBtn
end

local function openConfirmPopup(titleText, message, onConfirm)
	local gui, frame, closeBtn = makeWindow("XenoConfirm", titleText, 420, 180)
	closeBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)

	local msg = Instance.new("TextLabel")
	msg.Size = UDim2.new(1, -30, 0, 70)
	msg.Position = UDim2.new(0, 15, 0, 48)
	msg.BackgroundTransparency = 1
	msg.Text = message
	msg.TextColor3 = Color3.fromRGB(215, 218, 235)
	msg.Font = Enum.Font.Gotham
	msg.TextSize = 13
	msg.TextWrapped = true
	msg.TextXAlignment = Enum.TextXAlignment.Left
	msg.TextYAlignment = Enum.TextYAlignment.Top
	msg.Parent = frame

	local yesBtn = Instance.new("TextButton")
	yesBtn.Size = UDim2.new(0, 96, 0, 28)
	yesBtn.Position = UDim2.new(1, -110, 1, -40)
	yesBtn.Text = "Confirm"
	yesBtn.Font = Enum.Font.GothamBold
	yesBtn.TextSize = 12
	yesBtn.Parent = frame
	applyBtnStyle(yesBtn, THEME.btnGreen, 6)

	local noBtn = Instance.new("TextButton")
	noBtn.Size = UDim2.new(0, 96, 0, 28)
	noBtn.Position = UDim2.new(1, -214, 1, -40)
	noBtn.Text = "Cancel"
	noBtn.Font = Enum.Font.GothamBold
	noBtn.TextSize = 12
	noBtn.Parent = frame
	applyBtnStyle(noBtn, THEME.btnRed, 6)

	yesBtn.MouseButton1Click:Connect(function()
		local ok, err = pcall(onConfirm)
		if not ok then logMsg("Confirm error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
		pcall(function() gui:Destroy() end)
	end)
	noBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)
	return gui
end

local function openLoadingPopup(titleText, totalChars, onCancel)
	local gui, frame, _, _ = makeWindow("XenoLoading", titleText, 380, 140, true)

	local header = frame:FindFirstChildOfClass("Frame")
	local cancelBtn = Instance.new("TextButton")
	cancelBtn.Name = "CancelBtn"
	cancelBtn.Size = UDim2.new(0, 26, 0, 24)
	cancelBtn.Position = UDim2.new(1, -32, 0, 6)
	cancelBtn.Text = "X"
	cancelBtn.Font = Enum.Font.GothamBold
	cancelBtn.TextSize = 13
	cancelBtn.ZIndex = 6
	cancelBtn.Parent = header or frame
	applyBtnStyle(cancelBtn, THEME.btnRed, 5)

	local lbl = Instance.new("TextLabel")
	lbl.Name = "Status"
	lbl.Size = UDim2.new(1, -24, 0, 24)
	lbl.Position = UDim2.new(0, 12, 0, 46)
	lbl.BackgroundTransparency = 1
	lbl.Text = string.format("Preparing... (total %d chars)", totalChars or 0)
	lbl.TextColor3 = Color3.fromRGB(215, 220, 245)
	lbl.Font = Enum.Font.Gotham
	lbl.TextSize = 12
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Parent = frame

	local barBg = Instance.new("Frame")
	barBg.Size = UDim2.new(1, -24, 0, 14)
	barBg.Position = UDim2.new(0, 12, 0, 80)
	barBg.BackgroundColor3 = Color3.fromRGB(30, 32, 48)
	barBg.BorderSizePixel = 0
	barBg.Parent = frame
	local bbc = Instance.new("UICorner")
	bbc.CornerRadius = UDim.new(0, 4)
	bbc.Parent = barBg
	addStroke(barBg, THEME.stroke, 0.3)

	local bar = Instance.new("Frame")
	bar.Name = "Bar"
	bar.Size = UDim2.new(0, 0, 1, 0)
	bar.BackgroundColor3 = THEME.btnPurple.bg
	bar.BorderSizePixel = 0
	bar.Parent = barBg
	local bc = Instance.new("UICorner")
	bc.CornerRadius = UDim.new(0, 4)
	bc.Parent = bar

	local hint = Instance.new("TextLabel")
	hint.Size = UDim2.new(1, -24, 0, 16)
	hint.Position = UDim2.new(0, 12, 1, -24)
	hint.BackgroundTransparency = 1
	hint.Text = "Press X to cancel loading"
	hint.TextColor3 = Color3.fromRGB(140, 145, 175)
	hint.Font = Enum.Font.Gotham
	hint.TextSize = 10
	hint.TextXAlignment = Enum.TextXAlignment.Left
	hint.Parent = frame

	local cancelled = false

	cancelBtn.MouseButton1Click:Connect(function()
		openConfirmPopup("Cancel Loading", "Cancel loading?\nOnly the part loaded so far will be kept.",
			function()
				cancelled = true
				if onCancel then pcall(onCancel) end
				pcall(function() gui:Destroy() end)
			end)
	end)

	local function setProgress(cur, total)
		if cancelled then return end
		local pct = (total and total > 0) and math.clamp(cur / total, 0, 1) or 0
		bar.Size = UDim2.new(pct, 0, 1, 0)
		lbl.Text = string.format("Loading... %d / %d chars (%.0f%%)", cur, total or 0, pct * 100)
	end

	local function setStatus(text)
		if cancelled then return end
		lbl.Text = tostring(text or "")
	end

	local function close() pcall(function() gui:Destroy() end) end

	return {
		gui = gui,
		setProgress = setProgress,
		setStatus = setStatus,
		close = close,
		isCancelled = function() return cancelled end,
	}
end

local function flashCopied(btn)
	local orig = btn.Text
	btn.Text = "Copied"
	task.delay(0.9, function()
		if btn and btn.Parent then btn.Text = orig end
	end)
end

local function openErrorPopup(titleText, errMsg, traceback)
	local gui, frame, closeBtn, makeHeaderBtn = makeWindow("XenoError", titleText, 560, 360)
	closeBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)
	local copyBtn = makeHeaderBtn("Copy", 52, THEME.btnNeutral)

	local msgLbl = Instance.new("TextLabel")
	msgLbl.Size = UDim2.new(1, -24, 0, 56)
	msgLbl.Position = UDim2.new(0, 12, 0, 44)
	msgLbl.BackgroundTransparency = 1
	msgLbl.Text = tostring(errMsg or "Unknown error")
	msgLbl.TextColor3 = Color3.fromRGB(255, 150, 160)
	msgLbl.Font = Enum.Font.GothamBold
	msgLbl.TextSize = 12
	msgLbl.TextWrapped = true
	msgLbl.TextXAlignment = Enum.TextXAlignment.Left
	msgLbl.TextYAlignment = Enum.TextYAlignment.Top
	msgLbl.Parent = frame

	local scroll = Instance.new("ScrollingFrame")
	scroll.Size = UDim2.new(1, -24, 1, -156)
	scroll.Position = UDim2.new(0, 12, 0, 104)
	scroll.BackgroundColor3 = THEME.inputBg
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 6
	scroll.ScrollBarImageColor3 = Color3.fromRGB(90, 95, 130)
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.ScrollingDirection = Enum.ScrollingDirection.Y
	scroll.Parent = frame
	local sc = Instance.new("UICorner")
	sc.CornerRadius = UDim.new(0, 6)
	sc.Parent = scroll
	addStroke(scroll, THEME.stroke, 0.3)

	local tbBox = Instance.new("TextBox")
	tbBox.Size = UDim2.new(1, -16, 0, 0)
	tbBox.Position = UDim2.new(0, 8, 0, 6)
	tbBox.BackgroundTransparency = 1
	tbBox.TextColor3 = Color3.fromRGB(220, 200, 180)
	tbBox.Font = Enum.Font.Code
	tbBox.TextSize = 11
	tbBox.TextWrapped = true
	tbBox.TextXAlignment = Enum.TextXAlignment.Left
	tbBox.TextYAlignment = Enum.TextYAlignment.Top
	tbBox.ClearTextOnFocus = false
	tbBox.TextEditable = false
	tbBox.Text = tostring(traceback or "")
	tbBox.Parent = scroll

	local function updateH()
		local lines = 0
		for _ in (tbBox.Text .. "\n"):gmatch("(.-)\n") do lines += 1 end
		local h = math.max(40, lines * 16 + 16)
		tbBox.Size = UDim2.new(1, -16, 0, h)
		scroll.CanvasSize = UDim2.new(0, 0, 0, h + 12)
	end
	task.defer(updateH)

	local okBtn = Instance.new("TextButton")
	okBtn.Size = UDim2.new(0, 96, 0, 28)
	okBtn.Position = UDim2.new(1, -110, 1, -38)
	okBtn.Text = "Close"
	okBtn.Font = Enum.Font.GothamBold
	okBtn.TextSize = 12
	okBtn.ZIndex = 5
	okBtn.Parent = frame
	applyBtnStyle(okBtn, THEME.btnRed, 6)
	okBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)

	copyBtn.MouseButton1Click:Connect(function()
		pcall(function() setclipboard(tostring(errMsg) .. "\n\n" .. tostring(traceback or "")) end)
		flashCopied(copyBtn)
	end)

	return gui
end

local function openRuleEditPopup(titleText, findStr, replStr, onSave)
	local gui, frame, closeBtn = makeWindow("XenoEditRule", titleText, 440, 210)
	closeBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)

	local fl = Instance.new("TextLabel")
	fl.Size = UDim2.new(0, 75, 0, 26); fl.Position = UDim2.new(0, 14, 0, 50)
	fl.BackgroundTransparency = 1; fl.Text = "Find:"
	fl.TextColor3 = Color3.fromRGB(175, 180, 210); fl.Font = Enum.Font.GothamBold
	fl.TextSize = 12; fl.TextXAlignment = Enum.TextXAlignment.Left; fl.Parent = frame

	local fb = Instance.new("TextBox")
	fb.ClipsDescendants = true
	fb.Size = UDim2.new(1, -104, 0, 28); fb.Position = UDim2.new(0, 90, 0, 49)
	fb.BackgroundColor3 = THEME.inputBg; fb.TextColor3 = Color3.fromRGB(255, 225, 165)
	fb.Font = Enum.Font.Code; fb.TextSize = 12; fb.Text = findStr
	fb.ClearTextOnFocus = false; fb.Parent = frame
	local fbc = Instance.new("UICorner"); fbc.CornerRadius = UDim.new(0, 6); fbc.Parent = fb
	addStroke(fb, THEME.stroke, 0.3)

	local rl = Instance.new("TextLabel")
	rl.Size = UDim2.new(0, 75, 0, 26); rl.Position = UDim2.new(0, 14, 0, 88)
	rl.BackgroundTransparency = 1; rl.Text = "Replace:"
	rl.TextColor3 = Color3.fromRGB(175, 180, 210); rl.Font = Enum.Font.GothamBold
	rl.TextSize = 12; rl.TextXAlignment = Enum.TextXAlignment.Left; rl.Parent = frame

	local rb = Instance.new("TextBox")
	rb.ClipsDescendants = true
	rb.Size = UDim2.new(1, -104, 0, 28); rb.Position = UDim2.new(0, 90, 0, 87)
	rb.BackgroundColor3 = THEME.inputBg; rb.TextColor3 = Color3.fromRGB(165, 245, 190)
	rb.Font = Enum.Font.Code; rb.TextSize = 12; rb.Text = replStr
	rb.ClearTextOnFocus = false; rb.Parent = frame
	local rbc = Instance.new("UICorner"); rbc.CornerRadius = UDim.new(0, 6); rbc.Parent = rb
	addStroke(rb, THEME.stroke, 0.3)

	local okB = Instance.new("TextButton")
	okB.Size = UDim2.new(0, 96, 0, 28); okB.Position = UDim2.new(1, -110, 1, -40)
	okB.Text = "Save"; okB.Font = Enum.Font.GothamBold; okB.TextSize = 12; okB.Parent = frame
	applyBtnStyle(okB, THEME.btnGreen, 6)

	local cancelBtn = Instance.new("TextButton")
	cancelBtn.Size = UDim2.new(0, 96, 0, 28); cancelBtn.Position = UDim2.new(1, -214, 1, -40)
	cancelBtn.Text = "Cancel"; cancelBtn.Font = Enum.Font.GothamBold; cancelBtn.TextSize = 12; cancelBtn.Parent = frame
	applyBtnStyle(cancelBtn, THEME.btnRed, 6)

	okB.MouseButton1Click:Connect(function()
		local ok, err = pcall(onSave, fb.Text, rb.Text)
		if not ok then logMsg("Edit save error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
		pcall(function() gui:Destroy() end)
	end)
	cancelBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)
	return gui
end

local function makeToggleSwitch(parent, initialOn, onToggleRequest)
	local track = Instance.new("TextButton")
	track.Size = UDim2.new(0, 48, 0, 22)
	track.Position = UDim2.new(1, -182, 0.5, -11)
	track.Text = ""
	track.AutoButtonColor = false
	track.BackgroundColor3 = initialOn and Color3.fromRGB(24, 58, 42) or Color3.fromRGB(60, 22, 32)
	track.ZIndex = 3
	track.Parent = parent
	local tc = Instance.new("UICorner"); tc.CornerRadius = UDim.new(1, 0); tc.Parent = track
	addStroke(track, initialOn and Color3.fromRGB(42, 95, 70) or Color3.fromRGB(100, 38, 52), 0.25)

	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.new(0, 20, 1, 0)
	lbl.Position = initialOn and UDim2.new(0, 4, 0, 0) or UDim2.new(1, -24, 0, 0)
	lbl.BackgroundTransparency = 1
	lbl.Text = initialOn and "ON" or "OFF"
	lbl.TextColor3 = initialOn and Color3.fromRGB(155, 245, 185) or Color3.fromRGB(255, 130, 140)
	lbl.Font = Enum.Font.GothamBold
	lbl.TextSize = 9
	lbl.ZIndex = 5
	lbl.Parent = track

	local knob = Instance.new("Frame")
	knob.Size = UDim2.new(0, 16, 0, 16)
	knob.Position = initialOn and UDim2.new(1, -19, 0.5, -8) or UDim2.new(0, 3, 0.5, -8)
	knob.BackgroundColor3 = Color3.fromRGB(200, 205, 225)
	knob.ZIndex = 4
	knob.Parent = track
	local kc = Instance.new("UICorner"); kc.CornerRadius = UDim.new(1, 0); kc.Parent = knob
	addStroke(knob, Color3.fromRGB(90, 95, 125), 0.3)

	local state = initialOn
	track.MouseButton1Click:Connect(function()
		local ok, err = pcall(function()
			onToggleRequest(function(newState)
				state = newState
				track.BackgroundColor3 = state and Color3.fromRGB(24, 58, 42) or Color3.fromRGB(60, 22, 32)
				local st = track:FindFirstChildOfClass("UIStroke")
				if st then st.Color = state and Color3.fromRGB(42, 95, 70) or Color3.fromRGB(100, 38, 52) end
				lbl.Text = state and "ON" or "OFF"
				lbl.TextColor3 = state and Color3.fromRGB(155, 245, 185) or Color3.fromRGB(255, 130, 140)
				lbl.Position = state and UDim2.new(0, 4, 0, 0) or UDim2.new(1, -24, 0, 0)
				knob.Position = state and UDim2.new(1, -19, 0.5, -8) or UDim2.new(0, 3, 0.5, -8)
			end)
		end)
		if not ok then logMsg("Toggle error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
	end)

	return track
end

local MAX_BODY_STORE = 5000000
local SPLIT_STEP = 16000
local SPLIT_YIELD = 0.01

local function exactHeight(text, widthPx, textSize, font)
	text = tostring(text or "")
	if text == "" then return math.ceil((textSize or 11) * 1.5) + 4 end
	widthPx = math.max(40, widthPx or 300)
	textSize = textSize or 11
	font = font or Enum.Font.Code

	local ok, bounds = pcall(function()
		local params = Instance.new("GetTextBoundsParams")
		params.Text = text
		params.Width = widthPx
		params.Font = font
		params.Size = textSize
		return TextService:GetTextBoundsAsync(params)
	end)
	if ok and bounds and bounds.Y and bounds.Y > 0 then
		return math.ceil(bounds.Y) + 6
	end

	local charW = math.max(5, textSize * 0.62)
	local maxChars = math.max(8, math.floor(widthPx / charW))
	local totalLines = 0
	for line in (text .. "\n"):gmatch("(.-)\n") do
		if #line == 0 then
			totalLines += 1
		else
			totalLines += math.ceil(#line / maxChars)
		end
	end
	local lineH = math.ceil(textSize * 1.45)
	return totalLines * lineH + 6
end

local function createChunkedTextViewerAsync(parentFrame, x, y, w, h, readOnly, initialText, loadingTitle, fixedHeightPx)
	local rawText = tostring(initialText or "")
	local CHUNK_LIMIT = 2000

	local root = Instance.new("Frame")
	root.Name = "TextViewer"
	if fixedHeightPx then
		root.Size = UDim2.new(1, w, 0, fixedHeightPx)
	else
		root.Size = UDim2.new(1, w, 1, h)
	end
	root.Position = UDim2.new(0, x, 0, y)
	root.BackgroundColor3 = THEME.inputBg
	root.BorderSizePixel = 0
	root.ClipsDescendants = true
	root.Active = true
	root.Parent = parentFrame
	local rc = Instance.new("UICorner"); rc.CornerRadius = UDim.new(0, 6); rc.Parent = root
	addStroke(root, THEME.stroke, 0.3)

	local viewport = Instance.new("Frame")
	viewport.Name = "Viewport"
	viewport.Size = UDim2.new(1, -16, 1, -12)
	viewport.Position = UDim2.new(0, 6, 0, 6)
	viewport.BackgroundTransparency = 1
	viewport.ClipsDescendants = true
	viewport.Active = true
	viewport.Parent = root

	local track = Instance.new("TextButton")
	track.Name = "ScrollTrack"
	track.Size = UDim2.new(0, 6, 1, -12)
	track.Position = UDim2.new(1, -10, 0, 6)
	track.BackgroundColor3 = Color3.fromRGB(28, 30, 44)
	track.BackgroundTransparency = 0.4
	track.BorderSizePixel = 0
	track.Text = ""
	track.AutoButtonColor = false
	track.Active = true
	track.ZIndex = 2
	track.Parent = root
	local trc = Instance.new("UICorner"); trc.CornerRadius = UDim.new(1, 0); trc.Parent = track

	local thumb = Instance.new("TextButton")
	thumb.Name = "ScrollThumb"
	thumb.Size = UDim2.new(1, 0, 0, 40)
	thumb.Position = UDim2.new(0, 0, 0, 0)
	thumb.BackgroundColor3 = Color3.fromRGB(90, 95, 130)
	thumb.BorderSizePixel = 0
	thumb.Text = ""
	thumb.AutoButtonColor = false
	thumb.Active = true
	thumb.ZIndex = 3
	thumb.Parent = track
	local thc = Instance.new("UICorner"); thc.CornerRadius = UDim.new(1, 0); thc.Parent = thumb

	local chunks = {}
	local chunkHeights = {}
	local chunkTops = {}
	local totalHeight = 0
	local loaded = false
	local cancelToken = { cancelled = false }

	local LINE_FONT = Enum.Font.Code
	local LINE_SIZE = 11
	local POOL_SIZE = 12
	local pool = {}
	local scrollTop = 0
	local deferQueued = false

	local updateView

	local function splitChunksAsync(str, limit, token, onProgress)
		local parts = {}
		local len = #str
		local i = 1
		local lastYield = 0
		while i <= len do
			if token.cancelled then return nil end
			local e = math.min(i + limit - 1, len)
			if e < len then
				local sub = str:sub(i, e)
				local nl = sub:match(".*()\n")
				if nl and nl > limit * 0.5 then
					e = i + nl - 1
				end
			end
			parts[#parts+1] = str:sub(i, e)
			i = e + 1
			if i - lastYield >= SPLIT_STEP then
				lastYield = i
				if onProgress then pcall(onProgress, i, len) end
				task.wait(SPLIT_YIELD)
			end
		end
		if #parts == 0 then parts[1] = "" end
		return parts
	end

	local function availWidth()
		local vw = viewport.AbsoluteSize.X
		if vw <= 0 then vw = 600 end
		return math.max(100, vw)
	end

	local function rebuildTops()
		chunkTops = {}
		local acc = 0
		for i = 1, #chunks do
			chunkTops[i] = acc
			acc += (chunkHeights[i] or 20)
		end
		totalHeight = acc
	end

	local function createPoolSlot()
		local cont = Instance.new("Frame")
		cont.BackgroundTransparency = 1
		cont.Size = UDim2.new(1, 0, 0, 20)
		cont.Position = UDim2.new(0, 0, 0, 0)
		cont.Visible = false
		cont.Parent = viewport

		local box = Instance.new("TextBox")
		box.BackgroundTransparency = 1
		box.Text = ""
		box.TextColor3 = Color3.fromRGB(215, 220, 245)
		box.Font = LINE_FONT
		box.TextSize = LINE_SIZE
		box.TextWrapped = true
		box.TextXAlignment = Enum.TextXAlignment.Left
		box.TextYAlignment = Enum.TextYAlignment.Top
		box.ClearTextOnFocus = false
		box.MultiLine = true
		box.TextEditable = not readOnly
		box.Size = UDim2.new(1, 0, 1, 0)
		box.Parent = cont

		local slot = { container = cont, box = box, index = nil }

		box.FocusLost:Connect(function()
			if readOnly then return end
			local idx = slot.index
			if idx and chunks[idx] ~= box.Text then
				chunks[idx] = box.Text
				chunkHeights[idx] = exactHeight(box.Text, availWidth(), LINE_SIZE, LINE_FONT)
				rebuildTops()
				updateView()
			end
		end)

		return slot
	end

	updateView = function()
		if not loaded then return end
		local vpHeight = viewport.AbsoluteSize.Y
		if vpHeight <= 0 then vpHeight = fixedHeightPx or 300 end

		local maxScroll = math.max(0, totalHeight - vpHeight)
		scrollTop = math.clamp(scrollTop, 0, maxScroll)

		local function findIdxAt(y)
			local lo, hi = 1, #chunks
			if hi == 0 then return 1 end
			while lo < hi do
				local mid = math.floor((lo + hi + 1) / 2)
				if (chunkTops[mid] or 0) <= y then
					lo = mid
				else
					hi = mid - 1
				end
			end
			return lo
		end

		local firstIdx = findIdxAt(math.max(0, scrollTop))
		local lastIdx = findIdxAt(math.max(0, scrollTop + vpHeight))
		local visFrom = math.max(1, firstIdx - 1)
		local visTo = math.min(#chunks, lastIdx + 1)

		local needed = visTo - visFrom + 1
		while #pool < math.min(POOL_SIZE, needed) do
			pool[#pool+1] = createPoolSlot()
		end

		local used = 0
		local needRecompute = false

		for i = visFrom, visTo do
			used += 1
			if used > #pool then break end
			local slot = pool[used]
			local hh = chunkHeights[i] or 20
			local top = (chunkTops[i] or 0) - scrollTop

			slot.container.Visible = true
			slot.container.Position = UDim2.new(0, 0, 0, top)
			slot.container.Size = UDim2.new(1, 0, 0, hh)
			slot.index = i
			if slot.box.Text ~= (chunks[i] or "") then
				slot.box.Text = chunks[i] or ""
			end
			slot.box.TextEditable = not readOnly

			local realH = math.ceil(slot.box.TextBounds.Y)
			if realH > 0 and math.abs(realH - hh) > 2 then
				chunkHeights[i] = realH
				slot.container.Size = UDim2.new(1, 0, 0, realH)
				needRecompute = true
			end
		end

		for i = used + 1, #pool do
			pool[i].container.Visible = false
			pool[i].index = nil
		end

		if needRecompute then
			rebuildTops()
			if not deferQueued then
				deferQueued = true
				task.defer(function()
					deferQueued = false
					updateView()
				end)
			end
		end

		local trackH = math.max(1, track.AbsoluteSize.Y)
		local thumbH = math.max(24, math.floor(trackH * math.min(1, vpHeight / math.max(1, totalHeight))))
		thumb.Size = UDim2.new(1, 0, 0, thumbH)
		local ratio = maxScroll > 0 and (scrollTop / maxScroll) or 0
		thumb.Position = UDim2.new(0, 0, 0, math.floor(ratio * (trackH - thumbH)))
	end

	local dragging = false
	local dragStartY = 0
	local dragStartTop = 0

	thumb.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStartY = input.Position.Y
			dragStartTop = scrollTop
		end
	end)

	track.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			local relY = input.Position.Y - track.AbsolutePosition.Y
			local trackH = math.max(1, track.AbsoluteSize.Y)
			local thumbH = thumb.Size.Y.Offset
			local ratio = math.clamp((relY - thumbH / 2) / math.max(1, trackH - thumbH), 0, 1)
			local vpHeight = viewport.AbsoluteSize.Y
			local maxScroll = math.max(0, totalHeight - vpHeight)
			scrollTop = ratio * maxScroll
			dragging = true
			dragStartY = input.Position.Y
			dragStartTop = scrollTop
			updateView()
		end
	end)

	local uis = game:GetService("UserInputService")
	uis.InputChanged:Connect(function(input)
		if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
			or input.UserInputType == Enum.UserInputType.Touch) then
			local trackH = math.max(1, track.AbsoluteSize.Y)
			local thumbH = thumb.Size.Y.Offset
			local deltaY = input.Position.Y - dragStartY
			local deltaRatio = deltaY / math.max(1, trackH - thumbH)
			local vpHeight = viewport.AbsoluteSize.Y
			local maxScroll = math.max(0, totalHeight - vpHeight)
			scrollTop = math.clamp(dragStartTop + deltaRatio * maxScroll, 0, maxScroll)
			updateView()
		end
	end)

	uis.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			dragging = false
		end
	end)

	viewport.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseWheel then
			local vpHeight = viewport.AbsoluteSize.Y
			local maxScroll = math.max(0, totalHeight - vpHeight)
			scrollTop = math.clamp(scrollTop - input.Position.Z * 90, 0, maxScroll)
			updateView()
		end
	end)

	local function loadAsync()
		local waited = 0
		while viewport.AbsoluteSize.X <= 0 and waited < 0.5 do
			waited += task.wait()
		end

		cancelToken.cancelled = false
		local ok, err = pcall(function()
			for _, s in ipairs(pool) do pcall(function() s.container:Destroy() end) end
			pool = {}
			scrollTop = 0
			chunks = {}
			chunkHeights = {}
			chunkTops = {}
			totalHeight = 0

			if rawText == "" then
				chunks = { "" }
				chunkHeights = { 20 }
				rebuildTops()
				loaded = true
				updateView()
				return
			end

			local loading = openLoadingPopup(loadingTitle or "Loading", #rawText, function()
				cancelToken.cancelled = true
			end)

			local ok2, err2 = pcall(function()
				loading.setStatus("Splitting text...")
				local parts = splitChunksAsync(rawText, CHUNK_LIMIT, cancelToken, function(cur, total)
					loading.setProgress(cur, total)
				end)
				if cancelToken.cancelled or not parts then
					error("Canceled by user")
				end

				loading.setStatus("Calculating height... (" .. #parts .. " chunks)")
				local aw = availWidth()
				chunks = parts
				chunkHeights = {}
				for i, part in ipairs(chunks) do
					if cancelToken.cancelled then error("Canceled by user") end
					chunkHeights[i] = exactHeight(part, aw, LINE_SIZE, LINE_FONT)
					if i % 5 == 0 then
						loading.setProgress(i, #chunks)
						task.wait(0.01)
					end
				end
				rebuildTops()
				loaded = true
				updateView()
				task.wait(0.02)
				updateView()
			end)

			loading.close()
			if not ok2 then error(tostring(err2)) end
		end)

		if not ok then
			local msg = tostring(err)
			if msg:find("Cancled") or msg:find("Canceled") then
				loaded = true
				logMsg("Loading was canceled", Color3.fromRGB(255, 200, 120))
			else
				local tb = ""
				pcall(function() tb = debug.traceback("", 2) or "" end)
				logMsg("[Loading Failed] " .. msg, Color3.fromRGB(255, 120, 120))
				openErrorPopup("Loading Failed", msg, tb)
			end
		end
	end

	task.spawn(loadAsync)

	viewport:GetPropertyChangedSignal("AbsoluteSize"):Connect(function()
		if not loaded then return end
		task.defer(function()
			local aw = availWidth()
			for i, part in ipairs(chunks) do
				chunkHeights[i] = exactHeight(part, aw, LINE_SIZE, LINE_FONT)
			end
			rebuildTops()
			updateView()
		end)
	end)

	local function getText()
		for _, s in ipairs(pool) do
			if s.index and not readOnly then
				chunks[s.index] = s.box.Text
			end
		end
		return table.concat(chunks, "")
	end

	local function setText(newText)
		rawText = tostring(newText or "")
		task.spawn(function()
			loaded = false
			for _, s in ipairs(pool) do pcall(function() s.container:Destroy() end) end
			pool = {}
			scrollTop = 0
			local parts = splitChunksAsync(rawText, CHUNK_LIMIT, { cancelled = false }) or { "" }
			local aw = availWidth()
			chunks = parts
			chunkHeights = {}
			for i, part in ipairs(chunks) do
				chunkHeights[i] = exactHeight(part, aw, LINE_SIZE, LINE_FONT)
			end
			rebuildTops()
			loaded = true
			updateView()
		end)
	end

	return {
		scroll = root,
		setText = setText,
		getText = getText,
		copyAll = function() pcall(setclipboard, getText()) end,
		recompute = function() rebuildTops(); updateView() end,
		isLoaded = function() return loaded end,
	}
end

local function rewriteUrl(url)
	if type(url) ~= "string" then return url end
	local out = url
	for _, r in ipairs(BUILTIN_RULES) do
		if r.kind == "url" and isBuiltinOn(r.id) then
			local s, e = out:find(r.pattern, 1, true)
			if s then
				out = out:sub(1, s - 1) .. r.replacement .. out:sub(e + 1)
			end
		end
	end
	return out
end

local function rewriteBody(body, url, scope)
	if type(body) ~= "string" or #body == 0 then return body, {} end
	scope = scope or "response"
	local applied = {}
	local out = body
	for _, rule in ipairs(S.rules) do
		local target = rule.target or "response"
		local matchedScope = (target == "both") or (target == scope)
		if rule.active and matchedScope and rule.find ~= "" then
			local new, n = plainReplace(out, rule.find, rule.replace)
			if n > 0 then
				out = new
				rule.hits = (rule.hits or 0) + n
				applied[#applied+1] = string.format("RULE#%d[%s] %q->%q x%d",
					rule.id, target, rule.find, rule.replace, n)
			end
		end
	end
	if scope == "response" then
		for _, r in ipairs(BUILTIN_RULES) do
			if r.kind == "body" and isBuiltinOn(r.id) then
				local new, n = safeGsub(out, r.pattern, r.replacement)
				if n > 0 then
					out = new
					applied[#applied+1] = r.label .. " x" .. n
				end
			end
		end
	end
	return out, applied
end

local function recordHttp(method, url, status, bodyLen, bodyPreview, rewrites, reqBody, reqRewrites)
	S.httpSeq += 1
	local fullBody = bodyPreview and tostring(bodyPreview) or ""
	if #fullBody > MAX_BODY_STORE then
		fullBody = fullBody:sub(1, MAX_BODY_STORE) ..
			"\n... [truncated at " .. MAX_BODY_STORE .. " chars]"
	end
	local reqData = reqBody ~= nil and tostring(reqBody) or ""
	if #reqData > MAX_BODY_STORE then
		reqData = reqData:sub(1, MAX_BODY_STORE) ..
			"\n... [truncated at " .. MAX_BODY_STORE .. " chars]"
	end
	local resStr = rewrites and table.concat(rewrites, "; ") or ""
	local reqStr = reqRewrites and table.concat(reqRewrites, "; ") or ""
	local merged = {}
	if reqStr ~= "" then merged[#merged+1] = "REQ: " .. reqStr end
	if resStr ~= "" then merged[#merged+1] = "RES: " .. resStr end
	local entry = {
		seq = S.httpSeq, method = tostring(method or "?"),
		url = tostring(url or "?"), status = tonumber(status) or 0,
		bodyLen = tonumber(bodyLen) or 0,
		bodyPreview = fullBody,
		reqBody = reqData,
		reqRewrites = reqStr,
		resRewrites = resStr,
		rewrites = table.concat(merged, " | "),
		ts = now(),
	}
	table.insert(S.httpLog, entry)
	S.httpUrlCounts[entry.url] = (S.httpUrlCounts[entry.url] or 0) + 1
	return entry
end

local function makeHttpWrapper(origFn)
	return function(opts)
		if opts and type(opts.Url) == "string" then
			opts.Url = rewriteUrl(opts.Url)
		end
		local reqBody = opts and (opts.Body or opts.body) or ""
		local reqApplied = {}
		if type(reqBody) == "string" and #reqBody > 0 then
			local newReq, applied = rewriteBody(reqBody, opts and opts.Url, "request")
			reqApplied = applied
			if #applied > 0 then
				if opts.Body ~= nil then opts.Body = newReq else opts.body = newReq end
				reqBody = newReq
			end
		end
		local r = origFn(opts)
		pcall(function()
			if type(r) == "table" and r.Body then
				local origBody = tostring(r.Body)
				local newBody, applied = rewriteBody(origBody, opts and opts.Url, "response")
				if #applied > 0 then
					r.Body = newBody
					S.totalBypassed += #applied
				end
				recordHttp(opts and opts.Method, opts and opts.Url,
					r.StatusCode, #origBody, origBody, applied, reqBody, reqApplied)

				if S.autoBypass then
					local url = opts and opts.Url or ""
					local keys = extractKeysFromBody(origBody, url)
					for key, _ in pairs(keys) do
						if not S.extractedKeys[key] then
							S.extractedKeys[key] = { url = url, ts = now() }
							logMsg("[AUTO-KEY] Extracted: " .. key:sub(1, 80), Color3.fromRGB(0, 255, 160))
							trySetClipboard(key)
							logMsg("[AUTO-KEY] Copied to clipboard!", Color3.fromRGB(0, 255, 255))
							for _, box in ipairs(S.keyBoxes) do
								pcall(function() box.Text = key end)
							end
							pcall(function()
								local g = getgenv()
								g.SCRIPT_KEY = key; g.Key = key; g.key = key
								g.KEY = key; g.ScriptKey = key; g.script_key = key
							end)
							logMsg("[AUTO-KEY] Injected into all key boxes + globals", Color3.fromRGB(0, 255, 160))
						end
					end
					if isKeyUrl(url) and not S.foundKeyUrls[url] then
						S.foundKeyUrls[url] = true
						logMsg("[KEY-URL] Detected key endpoint: " .. url:sub(1, 100), Color3.fromRGB(255, 200, 0))
					end
				end
			else
				recordHttp(opts and opts.Method, opts and opts.Url,
					r and r.StatusCode, 0, "", nil, reqBody, reqApplied)
			end
		end)
		return r
	end
end

local function getGenvSafe()
	local ok, g = pcall(getgenv)
	if ok and type(g) == "table" then return g end
	return nil
end

local function installHttpWrappers()
	local g = getGenvSafe()

	local curRequest = (g and type(g.request) == "function" and g.request)
		or (type(request) == "function" and request)
		or nil
	if curRequest then
		local isOwn = S.httpWrappers.request and curRequest == S.httpWrappers.request
		if not isOwn then
			S.httpOrig.request = curRequest
			S.httpWrappers.request = makeHttpWrapper(curRequest)
		end
		if g and g.request ~= S.httpWrappers.request then
			pcall(function() g.request = S.httpWrappers.request end)
		end
	end

	local curHttpRequest = (g and type(g.http_request) == "function" and g.http_request)
		or (type(http_request) == "function" and http_request)
		or nil
	if curHttpRequest then
		local isOwn = S.httpWrappers.http_request and curHttpRequest == S.httpWrappers.http_request
		if not isOwn then
			S.httpOrig.http_request = curHttpRequest
			S.httpWrappers.http_request = makeHttpWrapper(curHttpRequest)
		end
		if g and g.http_request ~= S.httpWrappers.http_request then
			pcall(function() g.http_request = S.httpWrappers.http_request end)
		end
	end

	S.httpWrappersInstalled = (S.httpWrappers.request ~= nil) or (S.httpWrappers.http_request ~= nil)
	return S.httpWrappersInstalled
end

local function spoofExecutor()
	pcall(function()
		local g = getgenv()
		g.identifyexecutor = function() return "Wave", "5.0" end
		g.getexecutorname = function() return "Wave" end
		g.is_sirhurt_closure = true
		g.KRNL_LOADED = true
		g.syn = g.syn or { protect_gui = function() end, request = g.request }
		g.gethui = g.gethui or function() return CoreGui end
		g.isfile = g.isfile or function() return false end
		g.readfile = g.readfile or function() return "" end
		g.writefile = g.writefile or function() end
		g.delfile = g.delfile or function() end
		g.isfolder = g.isfolder or function() return false end
		g.makefolder = g.makefolder or function() end
	end)
end

installHttpWrappers()

local function openModifyPopup(entry)
	local gui, frame, closeBtn, makeHeaderBtn = makeWindow(
		"XenoModifyPopup", "Modify HTTP  #" .. tostring(entry.seq), 680, 560)
	closeBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)

	local clearBtn    = makeHeaderBtn("Clear",    52, THEME.btnBlue)
	local copyBtn     = makeHeaderBtn("Copy All", 62, THEME.btnNeutral)
	local modifiesBtn = makeHeaderBtn("Modifies", 64, THEME.btnPurple)

	local function flashCopied(btn)
		if not btn then return end
		local orig = btn.Text
		btn.Text = "Copied"
		task.delay(0.9, function()
			if btn and btn.Parent then btn.Text = orig end
		end)
	end

	local hasEdit = entry.rewrites and #entry.rewrites > 0
	local editStatus = hasEdit and ("Edited: " .. tostring(entry.rewrites)) or "No Edit"

	local metaBox = Instance.new("Frame")
	metaBox.Size = UDim2.new(1, -24, 0, 72)
	metaBox.Position = UDim2.new(0, 12, 0, 44)
	metaBox.BackgroundColor3 = THEME.panelBg
	metaBox.BorderSizePixel = 0
	metaBox.Parent = frame
	local mbc = Instance.new("UICorner"); mbc.CornerRadius = UDim.new(0, 6); mbc.Parent = metaBox
	addStroke(metaBox, THEME.stroke, 0.35)

	local copyUrlBtn = Instance.new("TextButton")
	copyUrlBtn.Size = UDim2.new(0, 52, 0, 22)
	copyUrlBtn.Position = UDim2.new(1, -60, 0, 6)
	copyUrlBtn.Text = "Copy"
	copyUrlBtn.Font = Enum.Font.GothamBold
	copyUrlBtn.TextSize = 10
	copyUrlBtn.Parent = metaBox
	applyBtnStyle(copyUrlBtn, THEME.btnNeutral, 4)

	local urlBox = Instance.new("TextBox")
	urlBox.Size = UDim2.new(1, -74, 0, 42)
	urlBox.Position = UDim2.new(0, 8, 0, 4)
	urlBox.BackgroundTransparency = 1
	urlBox.ClipsDescendants = true
	urlBox.TextWrapped = true
	urlBox.MultiLine = true
	urlBox.TextEditable = false
	urlBox.ClearTextOnFocus = false
	urlBox.TextXAlignment = Enum.TextXAlignment.Left
	urlBox.TextYAlignment = Enum.TextYAlignment.Top
	urlBox.Font = Enum.Font.Code
	urlBox.TextSize = 11
	urlBox.TextColor3 = Color3.fromRGB(165, 200, 250)
	urlBox.Text = tostring(entry.method) .. " " .. tostring(entry.url)
	urlBox.Parent = metaBox

	local statusLbl = Instance.new("TextLabel")
	statusLbl.Size = UDim2.new(1, -16, 0, 16)
	statusLbl.Position = UDim2.new(0, 8, 1, -20)
	statusLbl.BackgroundTransparency = 1
	statusLbl.TextXAlignment = Enum.TextXAlignment.Left
	statusLbl.TextTruncate = Enum.TextTruncate.AtEnd
	statusLbl.Font = Enum.Font.Code
	statusLbl.TextSize = 10
	statusLbl.TextColor3 = hasEdit and Color3.fromRGB(155, 245, 185) or Color3.fromRGB(155, 165, 195)
	statusLbl.Text = string.format("Status: %s  |  Size: %dB  |  %s",
		tostring(entry.status), tonumber(entry.bodyLen) or 0, editStatus)
	statusLbl.Parent = metaBox

	copyUrlBtn.MouseButton1Click:Connect(function()
		pcall(function() setclipboard(tostring(entry.url or "")) end)
		flashCopied(copyUrlBtn)
	end)

	local respLbl = Instance.new("TextLabel")
	respLbl.Size = UDim2.new(1, -24, 0, 16)
	respLbl.Position = UDim2.new(0, 12, 0, 124)
	respLbl.BackgroundTransparency = 1
	respLbl.Text = "Response"
	respLbl.TextColor3 = Color3.fromRGB(175, 180, 210)
	respLbl.Font = Enum.Font.GothamBold
	respLbl.TextSize = 11
	respLbl.TextXAlignment = Enum.TextXAlignment.Left
	respLbl.Parent = frame

	local viewer = createChunkedTextViewerAsync(frame, 12, 142, -24, 0, false,
		entry.bodyPreview or "", "Loading HTTP body", 124)

	local copyRespBtn = Instance.new("TextButton")
	copyRespBtn.Size = UDim2.new(0, 52, 0, 22)
	copyRespBtn.Position = UDim2.new(1, -68, 0, 6)
	copyRespBtn.Text = "Copy"
	copyRespBtn.Font = Enum.Font.GothamBold
	copyRespBtn.TextSize = 10
	copyRespBtn.ZIndex = 10
	copyRespBtn.BackgroundTransparency = 0.6
	copyRespBtn.Parent = viewer.scroll
	applyBtnStyle(copyRespBtn, THEME.btnNeutral, 4)

	local dataLbl = Instance.new("TextLabel")
	dataLbl.Size = UDim2.new(1, -24, 0, 16)
	dataLbl.Position = UDim2.new(0, 12, 0, 274)
	dataLbl.BackgroundTransparency = 1
	dataLbl.Text = "Data (Request)"
	dataLbl.TextColor3 = Color3.fromRGB(175, 180, 210)
	dataLbl.Font = Enum.Font.GothamBold
	dataLbl.TextSize = 11
	dataLbl.TextXAlignment = Enum.TextXAlignment.Left
	dataLbl.Parent = frame

	local dataViewer = createChunkedTextViewerAsync(frame, 12, 292, -24, 0, true,
		entry.reqBody or "", "Loading request data", 112)

	local copyDataBtn = Instance.new("TextButton")
	copyDataBtn.Size = UDim2.new(0, 52, 0, 22)
	copyDataBtn.Position = UDim2.new(1, -68, 0, 6)
	copyDataBtn.Text = "Copy"
	copyDataBtn.Font = Enum.Font.GothamBold
	copyDataBtn.TextSize = 10
	copyDataBtn.ZIndex = 10
	copyDataBtn.BackgroundTransparency = 0.6
	copyDataBtn.Parent = dataViewer.scroll
	applyBtnStyle(copyDataBtn, THEME.btnNeutral, 4)

	copyRespBtn.MouseButton1Click:Connect(function()
		pcall(function() setclipboard(tostring(viewer.getText() or "")) end)
		flashCopied(copyRespBtn)
	end)

	copyDataBtn.MouseButton1Click:Connect(function()
		pcall(function() setclipboard(tostring(dataViewer.getText() or "")) end)
		flashCopied(copyDataBtn)
	end)

	local findLbl = Instance.new("TextLabel")
	findLbl.Size = UDim2.new(0, 66, 0, 24); findLbl.Position = UDim2.new(0, 12, 1, -138)
	findLbl.BackgroundTransparency = 1; findLbl.Text = "Find:"
	findLbl.TextColor3 = Color3.fromRGB(175, 180, 210); findLbl.Font = Enum.Font.GothamBold
	findLbl.TextSize = 12; findLbl.TextXAlignment = Enum.TextXAlignment.Left; findLbl.Parent = frame

	local findBox = Instance.new("TextBox")
	findBox.ClipsDescendants = true
	findBox.Size = UDim2.new(1, -90, 0, 24); findBox.Position = UDim2.new(0, 78, 1, -138)
	findBox.BackgroundColor3 = THEME.inputBg; findBox.TextColor3 = Color3.fromRGB(255, 225, 165)
	findBox.PlaceholderText = 'e.g. "free"'; findBox.PlaceholderColor3 = Color3.fromRGB(110, 115, 140)
	findBox.Font = Enum.Font.Code; findBox.TextSize = 12; findBox.Text = ""
	findBox.ClearTextOnFocus = false; findBox.Parent = frame
	local fc = Instance.new("UICorner"); fc.CornerRadius = UDim.new(0, 6); fc.Parent = findBox
	addStroke(findBox, THEME.stroke, 0.3)

	local replaceLbl = Instance.new("TextLabel")
	replaceLbl.Size = UDim2.new(0, 66, 0, 24); replaceLbl.Position = UDim2.new(0, 12, 1, -108)
	replaceLbl.BackgroundTransparency = 1; replaceLbl.Text = "Replace:"
	replaceLbl.TextColor3 = Color3.fromRGB(175, 180, 210); replaceLbl.Font = Enum.Font.GothamBold
	replaceLbl.TextSize = 12; replaceLbl.TextXAlignment = Enum.TextXAlignment.Left; replaceLbl.Parent = frame

	local replaceBox = Instance.new("TextBox")
	replaceBox.ClipsDescendants = true
	replaceBox.Size = UDim2.new(1, -90, 0, 24); replaceBox.Position = UDim2.new(0, 78, 1, -108)
	replaceBox.BackgroundColor3 = THEME.inputBg; replaceBox.TextColor3 = Color3.fromRGB(165, 245, 190)
	replaceBox.PlaceholderText = 'e.g. "full"'; replaceBox.PlaceholderColor3 = Color3.fromRGB(110, 115, 140)
	replaceBox.Font = Enum.Font.Code; replaceBox.TextSize = 12; replaceBox.Text = ""
	replaceBox.ClearTextOnFocus = false; replaceBox.Parent = frame
	local rc = Instance.new("UICorner"); rc.CornerRadius = UDim.new(0, 6); rc.Parent = replaceBox
	addStroke(replaceBox, THEME.stroke, 0.3)

	local inLbl = Instance.new("TextLabel")
	inLbl.Size = UDim2.new(0, 66, 0, 24); inLbl.Position = UDim2.new(0, 12, 1, -78)
	inLbl.BackgroundTransparency = 1; inLbl.Text = "In:"
	inLbl.TextColor3 = Color3.fromRGB(175, 180, 210); inLbl.Font = Enum.Font.GothamBold
	inLbl.TextSize = 12; inLbl.TextXAlignment = Enum.TextXAlignment.Left; inLbl.Parent = frame

	local selectedTarget = "response"
	local targetButtons = {}
	local targetDefs = {
		{ key = "response", label = "Response only", x = 78,  w = 112 },
		{ key = "request",  label = "Request only",  x = 196, w = 110 },
		{ key = "both",     label = "Both",          x = 312, w = 74  },
	}

	local function refreshTargetButtons()
		for k, btn in pairs(targetButtons) do
			local active = (k == selectedTarget)
			local preset = active and THEME.btnBlue or THEME.btnNeutral
			btn.BackgroundColor3 = preset.bg
			btn.TextColor3 = preset.txt

			local stroke = btn:FindFirstChildOfClass("UIStroke")
			if not stroke then
				stroke = addStroke(btn, preset.bd, 0.25)
			else
				stroke.Color = preset.bd
				stroke.Transparency = active and 0.05 or 0.35
				stroke.Thickness = active and 1.5 or 1
			end
		end
	end

	for _, def in ipairs(targetDefs) do
		local b = Instance.new("TextButton")
		b.Size = UDim2.new(0, def.w, 0, 24)
		b.Position = UDim2.new(0, def.x, 1, -78)
		b.Text = def.label
		b.Font = Enum.Font.GothamBold
		b.TextSize = 11
		b.Parent = frame
		applyBtnStyle(b, THEME.btnNeutral, 5)
		targetButtons[def.key] = b
		b.MouseButton1Click:Connect(function()
			selectedTarget = def.key
			refreshTargetButtons()
		end)
	end
	refreshTargetButtons()

	local saveBtn = Instance.new("TextButton")
	saveBtn.Size = UDim2.new(0, 96, 0, 28); saveBtn.Position = UDim2.new(1, -206, 1, -40)
	saveBtn.Text = "Save Rule"; saveBtn.Font = Enum.Font.GothamBold; saveBtn.TextSize = 12; saveBtn.Parent = frame
	applyBtnStyle(saveBtn, THEME.btnGreen, 6)

	local cancelBtn = Instance.new("TextButton")
	cancelBtn.Size = UDim2.new(0, 90, 0, 28); cancelBtn.Position = UDim2.new(1, -102, 1, -40)
	cancelBtn.Text = "Cancel"; cancelBtn.Font = Enum.Font.GothamBold; cancelBtn.TextSize = 12; cancelBtn.Parent = frame
	applyBtnStyle(cancelBtn, THEME.btnRed, 6)

	cancelBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)
	copyBtn.MouseButton1Click:Connect(function()
		pcall(function()
			setclipboard("URL: " .. tostring(entry.url) .. "\n\nRESPONSE:\n" .. viewer.getText() .. "\n\nDATA:\n" .. dataViewer.getText())
			flashCopied(copyBtn)
		end)
	end)
	clearBtn.MouseButton1Click:Connect(function()
		viewer.setText("")
		findBox.Text = ""; replaceBox.Text = ""
	end)
	modifiesBtn.MouseButton1Click:Connect(function()
		local ok, err = pcall(function() openModifiesPopup() end)
		if not ok then logMsg("Modifies error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
	end)

	saveBtn.MouseButton1Click:Connect(function()
		if not viewer.isLoaded() then
			logMsg("Please save it after loading is complete", Color3.fromRGB(255, 200, 120))
			return
		end
		local bodyText = viewer.getText()
		local findStr = findBox.Text
		local replStr = replaceBox.Text
		if findStr == "" and bodyText ~= (entry.bodyPreview or "") then
			local orig = entry.bodyPreview or ""
			local edited = bodyText
			local i = 1
			while i <= #orig and i <= #edited and orig:sub(i,i) == edited:sub(i,i) do i += 1 end
			local j = 0
			while j < #orig - i + 1 and j < #edited - i + 1
				and orig:sub(#orig - j, #orig - j) == edited:sub(#edited - j, #edited - j) do j += 1 end
			local oldMid = orig:sub(i, #orig - j)
			local newMid = edited:sub(i, #edited - j)
			if oldMid ~= "" then findStr = oldMid; replStr = newMid end
		end
		if findStr == "" then
			pcall(function() setclipboard(bodyText) end)
			pcall(function() gui:Destroy() end)
			return
		end
		S.ruleSeq += 1
		local rule = { id = S.ruleSeq, find = findStr, replace = replStr,
			target = selectedTarget, active = true, createdAt = now(), hits = 0 }
		table.insert(S.rules, rule)
		if selectedTarget == "response" or selectedTarget == "both" then
			local newBody, n = plainReplace(bodyText, findStr, replStr)
			if n > 0 then viewer.setText(newBody) end
		end
		if selectedTarget == "request" or selectedTarget == "both" then
			local reqText = dataViewer.getText()
			local newReq, rn = plainReplace(reqText, findStr, replStr)
			if rn > 0 then dataViewer.setText(newReq) end
		end
		logMsg(string.format("Rule #%d[%s] added: %q -> %q", rule.id, rule.target, rule.find, rule.replace),
			Color3.fromRGB(150, 255, 150))
		pcall(function() gui:Destroy() end)
	end)
end

function openModifiesPopup()
	if S.modifiesGui then pcall(function() S.modifiesGui:Destroy() end) S.modifiesGui = nil end
	local gui, frame, closeBtn, makeHeaderBtn = makeWindow("XenoModifies", "Modifies (Rules)", 660, 500)
	S.modifiesGui = gui
	closeBtn.MouseButton1Click:Connect(function()
		S.modifiesGui = nil
		pcall(function() gui:Destroy() end)
	end)

	local refreshBtn = makeHeaderBtn("Refresh", 62, THEME.btnBlue)

	local list = Instance.new("ScrollingFrame")
	list.Size = UDim2.new(1, -20, 1, -48)
	list.Position = UDim2.new(0, 10, 0, 42)
	list.BackgroundColor3 = THEME.panelBg
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 4
	list.ScrollBarImageColor3 = Color3.fromRGB(70, 75, 105)
	list.CanvasSize = UDim2.new(0, 0, 0, 0)
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.Parent = frame
	local lc = Instance.new("UICorner")
	lc.CornerRadius = UDim.new(0, 6)
	lc.Parent = list
	addStroke(list, THEME.stroke, 0.35)

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 5)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = list

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 5)
	pad.PaddingLeft = UDim.new(0, 5)
	pad.PaddingRight = UDim.new(0, 5)
	pad.Parent = list

	local function makeRow(idText, findStr, replStr, active, isBuiltin, hits, onToggle, onEdit, onDelete)
		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, -4, 0, 40)
		row.BackgroundColor3 = active and Color3.fromRGB(22, 24, 36) or Color3.fromRGB(30, 18, 22)
		row.BorderSizePixel = 0
		row:SetAttribute("_xenoTracerOwn", true)
		row.Parent = list
		local rcc = Instance.new("UICorner")
		rcc.CornerRadius = UDim.new(0, 6)
		rcc.Parent = row
		addStroke(row, active and Color3.fromRGB(45, 50, 72) or Color3.fromRGB(75, 35, 42), 0.3)

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -240, 1, 0)
		lbl.Position = UDim2.new(0, 10, 0, 0)
		lbl.BackgroundTransparency = 1
		lbl.Text = string.format("%s%s  %q -> %q   (hits:%d)",
			isBuiltin and "[BUILTIN] " or "", idText, findStr, replStr, hits or 0)
		lbl.TextColor3 = active and Color3.fromRGB(185, 240, 205) or Color3.fromRGB(240, 165, 175)
		lbl.Font = Enum.Font.Code
		lbl.TextSize = 12
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.TextTruncate = Enum.TextTruncate.AtEnd
		lbl.Parent = row

		local function mkBtn(text, xOff, w, preset, cb)
			local b = Instance.new("TextButton")
			b.Size = UDim2.new(0, w, 0, 26)
			b.Position = UDim2.new(1, xOff, 0.5, -13)
			b.Text = text
			b.Font = Enum.Font.GothamBold
			b.TextSize = 11
			b.ZIndex = 3
			b.Parent = row
			applyBtnStyle(b, preset, 5)
			b.MouseButton1Click:Connect(function()
				local ok, err = pcall(cb)
				if not ok then logMsg("Button error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
			end)
			return b
		end

		makeToggleSwitch(row, active, function(applyState)
			onToggle(applyState)
		end)
		mkBtn("Edit",   -118, 48, THEME.btnBlue, onEdit)
		mkBtn("Delete", -64,  58, THEME.btnRed,  onDelete)
	end

	local function refresh()
		for _, ch in ipairs(list:GetChildren()) do
			if ch:IsA("Frame") or ch:IsA("TextLabel") then ch:Destroy() end
		end

		for _, r in ipairs(BUILTIN_RULES) do
			local active = isBuiltinOn(r.id)
			makeRow(r.id, r.pattern, r.replacement, active, true, 0,
				function(applyState)
					openConfirmPopup("Toggle " .. r.id,
						string.format("Turn built-in rule %s %s?", r.id, active and "OFF" or "ON"),
						function()
							S.builtinStates[r.id] = not active
							logMsg(string.format("Built-in rule %s %s", r.id, (not active) and "ON" or "OFF"),
								Color3.fromRGB(200, 220, 255))
							applyState(not active)
							refresh()
						end)
				end,
				function()
					openConfirmPopup("Edit " .. r.id,
						string.format("Edit built-in rule %s?\nThe original rule will be turned OFF and your edit will be added as a custom rule.", r.id),
						function()
							S.builtinStates[r.id] = false
							openRuleEditPopup("Edit (clone of " .. r.id .. ")", r.pattern, r.replacement,
								function(newFind, newRepl)
									S.ruleSeq += 1
									local rule = { id = S.ruleSeq, find = newFind, replace = newRepl,
										target = "response", active = true, createdAt = now(), hits = 0 }
									table.insert(S.rules, rule)
									logMsg(string.format("Cloned built-in %s -> Rule #%d (%q -> %q), original OFF",
										r.id, rule.id, rule.find, rule.replace),
										Color3.fromRGB(150, 255, 150))
									refresh()
								end)
						end)
				end,
				function()
					openConfirmPopup("Delete " .. r.id,
						string.format("Disable (turn OFF) built-in rule %s?", r.id),
						function()
							S.builtinStates[r.id] = false
							logMsg("Built-in rule " .. r.id .. " OFF", Color3.fromRGB(255, 180, 180))
							refresh()
						end)
				end
			)
		end

		for _, rule in ipairs(S.rules) do
			local tag = string.format("#%d[%s]", rule.id, (rule.target or "response"):upper())
			makeRow(tag, rule.find, rule.replace, rule.active, false, rule.hits,
				function(applyState)
					openConfirmPopup("Toggle #" .. rule.id,
						string.format("Turn Rule #%d %s?", rule.id, rule.active and "OFF" or "ON"),
						function()
							rule.active = not rule.active
							logMsg(string.format("Rule #%d %s", rule.id, rule.active and "ON" or "OFF"),
								Color3.fromRGB(200, 220, 255))
							applyState(rule.active)
							refresh()
						end)
				end,
				function()
					openRuleEditPopup("Edit Rule #" .. rule.id, rule.find, rule.replace,
						function(newFind, newRepl)
							rule.find = newFind
							rule.replace = newRepl
							logMsg(string.format("Rule #%d updated: %q -> %q", rule.id, rule.find, rule.replace),
								Color3.fromRGB(200, 220, 255))
							refresh()
						end)
				end,
				function()
					openConfirmPopup("Delete #" .. rule.id,
						string.format("Delete Rule #%d (%q -> %q)?", rule.id, rule.find, rule.replace),
						function()
							for i, rr in ipairs(S.rules) do
								if rr.id == rule.id then table.remove(S.rules, i); break end
							end
							logMsg("Rule #" .. rule.id .. " deleted", Color3.fromRGB(255, 180, 180))
							refresh()
						end)
				end
			)
		end
	end
	refresh()

	refreshBtn.MouseButton1Click:Connect(function()
		local ok, err = pcall(refresh)
		if not ok then logMsg("Refresh error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
	end)
end

local function openHttpMonitor()
	if S.monitorGui then pcall(function() S.monitorGui:Destroy() end) S.monitorGui = nil end
	local gui, frame, closeBtn, makeHeaderBtn = makeWindow("XenoHttpMonitor", "Monitor HTTP", 720, 560)
	S.monitorGui = gui
	closeBtn.MouseButton1Click:Connect(function()
		S.monitorGui = nil
		pcall(function() gui:Destroy() end)
	end)

	local clearBtn    = makeHeaderBtn("Clear",    52, THEME.btnBlue)
	local copyBtn     = makeHeaderBtn("Copy All", 62, THEME.btnNeutral)
	local modifiesBtn = makeHeaderBtn("Modifies", 64, THEME.btnPurple)

	local list = Instance.new("ScrollingFrame")
	list.Size = UDim2.new(1, -20, 1, -48)
	list.Position = UDim2.new(0, 10, 0, 42)
	list.BackgroundColor3 = THEME.panelBg
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 4
	list.ScrollBarImageColor3 = Color3.fromRGB(70, 75, 105)
	list.CanvasSize = UDim2.new(0, 0, 0, 0)
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.Parent = frame
	local lc = Instance.new("UICorner")
	lc.CornerRadius = UDim.new(0, 6)
	lc.Parent = list
	addStroke(list, THEME.stroke, 0.35)

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 4)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = list

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 5)
	pad.PaddingLeft = UDim.new(0, 5)
	pad.PaddingRight = UDim.new(0, 5)
	pad.Parent = list

	local renderedSeqs = {}

	local function addRow(entry)
		if not entry or not entry.seq or renderedSeqs[entry.seq] then return end
		renderedSeqs[entry.seq] = true

		local count = S.httpUrlCounts[entry.url] or 1
		local hasEdit = entry.rewrites and #entry.rewrites > 0

		local row = Instance.new("Frame")
		row.Size = UDim2.new(1, -4, 0, 42)
		row.LayoutOrder = entry.seq
		row.BackgroundColor3 = count >= 3 and Color3.fromRGB(48, 22, 26)
			or (count == 2 and Color3.fromRGB(40, 32, 20) or Color3.fromRGB(22, 24, 36))
		row.BorderSizePixel = 0
		row:SetAttribute("_xenoTracerOwn", true)
		row.Parent = list
		local rcc = Instance.new("UICorner")
		rcc.CornerRadius = UDim.new(0, 6)
		rcc.Parent = row
		addStroke(row, hasEdit and Color3.fromRGB(60, 140, 95)
			or (count >= 3 and Color3.fromRGB(90, 40, 48) or THEME.stroke), 0.35)

		local urlLbl = Instance.new("TextLabel")
		urlLbl.Size = UDim2.new(1, -214, 0, 18)
		urlLbl.Position = UDim2.new(0, 10, 0, 4)
		urlLbl.BackgroundTransparency = 1
		urlLbl.TextWrapped = false
		urlLbl.TextTruncate = Enum.TextTruncate.AtEnd
		urlLbl.TextXAlignment = Enum.TextXAlignment.Left
		urlLbl.TextYAlignment = Enum.TextYAlignment.Center
		urlLbl.Font = Enum.Font.Code
		urlLbl.TextSize = 11
		urlLbl.TextColor3 = Color3.fromRGB(215, 220, 245)
		urlLbl.Text = string.format("#%d %s %s", entry.seq, entry.method, entry.url)
		urlLbl.Parent = row

		local metaLbl = Instance.new("TextLabel")
		metaLbl.Size = UDim2.new(1, -214, 0, 13)
		metaLbl.Position = UDim2.new(0, 10, 1, -17)
		metaLbl.BackgroundTransparency = 1
		metaLbl.TextXAlignment = Enum.TextXAlignment.Left
		metaLbl.TextTruncate = Enum.TextTruncate.AtEnd
		metaLbl.Font = Enum.Font.Code
		metaLbl.TextSize = 9
		metaLbl.TextColor3 = hasEdit and Color3.fromRGB(155, 245, 185) or Color3.fromRGB(145, 155, 185)
		local editState = hasEdit and ("Edited: " .. entry.rewrites) or "No Edit"
		metaLbl.Text = string.format("[%.2fs] Status %s (%dB) | %s",
			entry.ts % 1000, tostring(entry.status), entry.bodyLen, editState)
		metaLbl.Parent = row

		local statusBadge = Instance.new("TextLabel")
		statusBadge.Size = UDim2.new(0, 58, 0, 20)
		statusBadge.Position = UDim2.new(1, -198, 0.5, -10)
		statusBadge.BackgroundColor3 = (tonumber(entry.status) == 200) and THEME.btnGreen.bg or THEME.btnAmber.bg
		statusBadge.TextColor3 = (tonumber(entry.status) == 200) and THEME.btnGreen.txt or THEME.btnAmber.txt
		statusBadge.Text = tostring(entry.status)
		statusBadge.Font = Enum.Font.GothamBold
		statusBadge.TextSize = 10
		statusBadge.Parent = row
		local sbc = Instance.new("UICorner"); sbc.CornerRadius = UDim.new(0, 4); sbc.Parent = statusBadge

		local stateBadge = Instance.new("TextLabel")
		stateBadge.Size = UDim2.new(0, 58, 0, 20)
		stateBadge.Position = UDim2.new(1, -134, 0.5, -10)
		stateBadge.BackgroundColor3 = hasEdit and THEME.btnGreen.bg or THEME.btnNeutral.bg
		stateBadge.TextColor3 = hasEdit and THEME.btnGreen.txt or THEME.btnNeutral.txt
		stateBadge.Text = hasEdit and "EDITED" or (count >= 2 and ("x" .. count) or "RAW")
		stateBadge.Font = Enum.Font.GothamBold
		stateBadge.TextSize = 10
		stateBadge.Parent = row
		local eb = Instance.new("UICorner"); eb.CornerRadius = UDim.new(0, 4); eb.Parent = stateBadge

		local modBtn = Instance.new("TextButton")
		modBtn.Size = UDim2.new(0, 62, 0, 20)
		modBtn.Position = UDim2.new(1, -70, 0.5, -10)
		modBtn.Text = "Modify"
		modBtn.Font = Enum.Font.GothamBold
		modBtn.TextSize = 10
		modBtn.ZIndex = 3
		modBtn.Parent = row
		applyBtnStyle(modBtn, THEME.btnBlue, 4)

		modBtn.MouseButton1Click:Connect(function()
			local ok, err = pcall(function() openModifyPopup(entry) end)
			if not ok then logMsg("Modify popup error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
		end)
	end

	for _, e in ipairs(S.httpLog) do addRow(e) end

	modifiesBtn.MouseButton1Click:Connect(function()
		local ok, err = pcall(function() openModifiesPopup() end)
		if not ok then logMsg("Modifies error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
	end)

	copyBtn.MouseButton1Click:Connect(function()
		local lines = {}
		for _, e in ipairs(S.httpLog) do
			table.insert(lines, string.format("#%d [%.2f] %s %s -> %s (%dB) | %s",
				e.seq, e.ts % 1000, e.method, e.url, tostring(e.status), e.bodyLen,
				e.rewrites or ""))
		end
		pcall(function() setclipboard(table.concat(lines, "\n")) end)
		flashCopied(copyBtn)
	end)
	clearBtn.MouseButton1Click:Connect(function()
		S.httpLog = {} S.httpUrlCounts = {} renderedSeqs = {}
		for _, ch in ipairs(list:GetChildren()) do
			if ch:IsA("Frame") then ch:Destroy() end
		end
	end)

	task.spawn(function()
		local lastIdx = #S.httpLog
		while S.monitorGui == gui do
			task.wait(0.3)
			if #S.httpLog > lastIdx then
				for i = lastIdx + 1, #S.httpLog do addRow(S.httpLog[i]) end
				lastIdx = #S.httpLog
			elseif #S.httpLog < lastIdx then
				renderedSeqs = {}
				for _, ch in ipairs(list:GetChildren()) do
					if ch:IsA("Frame") then ch:Destroy() end
				end
				for _, e in ipairs(S.httpLog) do addRow(e) end
				lastIdx = #S.httpLog
			end
		end
	end)
end

local function buildUI()
	local UIS = game:GetService("UserInputService")

	local gui = Instance.new("ScreenGui")
	gui.Name = "XenoBypassDebugger"
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui:SetAttribute("_xenoTracerOwn", true)
	gui.Parent = (gethui and gethui()) or CoreGui or PlayerGui

	local main = Instance.new("Frame")
	main.Name = "Main"
	main.Size = UDim2.new(0, 580, 0, 500)
	main.Position = UDim2.new(0.5, -290, 0.5, -250)
	main.BackgroundColor3 = THEME.winBg
	main.BorderSizePixel = 0
	main.Active = false
	main.ClipsDescendants = true
	main:SetAttribute("_xenoTracerOwn", true)
	main.Parent = gui
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = main
	addStroke(main, THEME.stroke, 0.2)

	local header = Instance.new("Frame")
	header.Size = UDim2.new(1, 0, 0, 36)
	header.BackgroundColor3 = THEME.headerBg
	header.BorderSizePixel = 0
	header.Active = true
	header.Parent = main
	local hcorner = Instance.new("UICorner")
	hcorner.CornerRadius = UDim.new(0, 8)
	hcorner.Parent = header

	local headerFill2 = Instance.new("Frame")
	headerFill2.Size = UDim2.new(1, 0, 0, 10)
	headerFill2.Position = UDim2.new(0, 0, 1, -10)
	headerFill2.BackgroundColor3 = THEME.headerBg
	headerFill2.BorderSizePixel = 0
	headerFill2.ZIndex = 0
	headerFill2.Parent = header

	local div = Instance.new("Frame")
	div.Size = UDim2.new(1, 0, 0, 1)
	div.Position = UDim2.new(0, 0, 1, -1)
	div.BackgroundColor3 = THEME.stroke
	div.BackgroundTransparency = 0.4
	div.BorderSizePixel = 0
	div.ZIndex = 1
	div.Parent = header

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -70, 1, 0)
	title.Position = UDim2.new(0, 12, 0, 0)
	title.BackgroundTransparency = 1
	title.Text = "HTTP Modifier 11.0 - Auto Bypass"
	title.TextColor3 = Color3.fromRGB(205, 190, 250)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 14
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Parent = header

	local closeBtn = Instance.new("TextButton")
	closeBtn.Size = UDim2.new(0, 26, 0, 24)
	closeBtn.Position = UDim2.new(1, -32, 0, 6)
	closeBtn.Text = "X"
	closeBtn.Font = Enum.Font.GothamBold
	closeBtn.TextSize = 13
	closeBtn.ZIndex = 6
	closeBtn.Parent = header
	applyBtnStyle(closeBtn, THEME.btnRed, 5)
	closeBtn.MouseButton1Click:Connect(function() gui:Destroy() end)

	local function isPointInGui(guiObj, pos)
		if not guiObj or not guiObj.Visible then return false end
		local tl = guiObj.AbsolutePosition
		local sz = guiObj.AbsoluteSize
		return pos.X >= tl.X and pos.X <= tl.X + sz.X
			and pos.Y >= tl.Y and pos.Y <= tl.Y + sz.Y
	end

	local dragging = false
	local dragInput = nil
	local dragStart = Vector2.zero
	local startPos = UDim2.zero

	header.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1
			and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if isPointInGui(closeBtn, input.Position) then return end

		dragging = true
		dragInput = input
		dragStart = input.Position
		startPos = main.Position

		local endedConn
		endedConn = input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then
				dragging = false
				dragInput = nil
				if endedConn then endedConn:Disconnect() end
			end
		end)
	end)

	header.InputChanged:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement
			or input.UserInputType == Enum.UserInputType.Touch then
			dragInput = input
		end
	end)

	local moveConn = UIS.InputChanged:Connect(function(input)
		if not dragging or input ~= dragInput then return end
		local delta = input.Position - dragStart
		main.Position = UDim2.new(
			startPos.X.Scale,
			startPos.X.Offset + delta.X,
			startPos.Y.Scale,
			startPos.Y.Offset + delta.Y
		)
	end)

	gui.Destroying:Connect(function()
		if moveConn then moveConn:Disconnect() end
	end)

	local loadBox = Instance.new("TextBox")
	loadBox.Name = "LoadBox"
	loadBox.Size = UDim2.new(1, -24, 0, 72)
	loadBox.Position = UDim2.new(0, 12, 0, 46)
	loadBox.BackgroundColor3 = THEME.inputBg
	loadBox.TextColor3 = Color3.fromRGB(215, 220, 245)
	loadBox.PlaceholderText = "loadstring(game:HttpGet('...'))()"
	loadBox.PlaceholderColor3 = Color3.fromRGB(110, 115, 140)
	loadBox.Text = ""
	loadBox.TextWrapped = true
	loadBox.MultiLine = true
	loadBox.TextXAlignment = Enum.TextXAlignment.Left
	loadBox.TextYAlignment = Enum.TextYAlignment.Top
	loadBox.Font = Enum.Font.Code
	loadBox.TextSize = 12
	loadBox.ClearTextOnFocus = false
	loadBox.ClipsDescendants = true
	loadBox.Parent = main
	local lcorner = Instance.new("UICorner")
	lcorner.CornerRadius = UDim.new(0, 6)
	lcorner.Parent = loadBox
	addStroke(loadBox, THEME.stroke, 0.3)

	local runBtn = Instance.new("TextButton")
	runBtn.Name = "RunBtn"
	runBtn.Size = UDim2.new(0, 122, 0, 30)
	runBtn.Position = UDim2.new(0, 12, 0, 128)
	runBtn.Text = "Load & Watch"
	runBtn.Font = Enum.Font.GothamBold
	runBtn.TextSize = 12
	runBtn.Parent = main
	applyBtnStyle(runBtn, THEME.btnPurple, 6)

	local srcBtn = Instance.new("TextButton")
	srcBtn.Name = "SrcBtn"
	srcBtn.Size = UDim2.new(0, 98, 0, 30)
	srcBtn.Position = UDim2.new(0, 142, 0, 128)
	srcBtn.Text = "View Source"
	srcBtn.Font = Enum.Font.GothamBold
	srcBtn.TextSize = 12
	srcBtn.Parent = main
	applyBtnStyle(srcBtn, THEME.btnBlue, 6)

	local httpBtn = Instance.new("TextButton")
	httpBtn.Name = "HttpBtn"
	httpBtn.Size = UDim2.new(0, 108, 0, 30)
	httpBtn.Position = UDim2.new(0, 248, 0, 128)
	httpBtn.Text = "Monitor HTTP"
	httpBtn.Font = Enum.Font.GothamBold
	httpBtn.TextSize = 12
	httpBtn.Parent = main
	applyBtnStyle(httpBtn, THEME.btnGreen, 6)

	local bypassBtn = Instance.new("TextButton")
	bypassBtn.Name = "BypassBtn"
	bypassBtn.Size = UDim2.new(0, 118, 0, 30)
	bypassBtn.Position = UDim2.new(0, 364, 0, 128)
	bypassBtn.Text = "Auto Bypass: ON"
	bypassBtn.Font = Enum.Font.GothamBold
	bypassBtn.TextSize = 11
	bypassBtn.Parent = main
	applyBtnStyle(bypassBtn, THEME.btnGreen, 6)

	bypassBtn.MouseButton1Click:Connect(function()
		S.autoBypass = not S.autoBypass
		S.autoClickEnabled = S.autoBypass
		bypassBtn.Text = S.autoBypass and "Auto Bypass: ON" or "Auto Bypass: OFF"
		local preset = S.autoBypass and THEME.btnGreen or THEME.btnRed
		bypassBtn.BackgroundColor3 = preset.bg
		bypassBtn.TextColor3 = preset.txt
		local st = bypassBtn:FindFirstChildOfClass("UIStroke")
		if st then st.Color = preset.bd end
		logMsg(S.autoBypass and "[BYPASS] Auto-bypass ENABLED" or "[BYPASS] Auto-bypass DISABLED",
			S.autoBypass and Color3.fromRGB(0, 255, 160) or Color3.fromRGB(255, 120, 120))
	end)

	local keysBtn = Instance.new("TextButton")
	keysBtn.Name = "KeysBtn"
	keysBtn.Size = UDim2.new(0, 82, 0, 30)
	keysBtn.Position = UDim2.new(0, 490, 0, 128)
	keysBtn.Text = "Keys (0)"
	keysBtn.Font = Enum.Font.GothamBold
	keysBtn.TextSize = 11
	keysBtn.Parent = main
	applyBtnStyle(keysBtn, THEME.btnAmber, 6)

	keysBtn.MouseButton1Click:Connect(function()
		local keys = {}
		for key, info in pairs(S.extractedKeys) do
			keys[#keys+1] = string.format("%s  (from: %s)", key, (info.url or "?"):sub(1, 60))
		end
		if #keys == 0 then
			logMsg("[KEYS] No keys extracted yet", Color3.fromRGB(255, 200, 120))
			return
		end
		local all = table.concat(keys, "\n")
		trySetClipboard(all)
		logMsg(string.format("[KEYS] %d keys copied to clipboard!", #keys), Color3.fromRGB(0, 255, 255))
		showTextWindow("Extracted Keys (" .. #keys .. ")", all)
	end)

	local statusBar = Instance.new("TextLabel")
	statusBar.Name = "StatusBar"
	statusBar.Size = UDim2.new(1, -24, 0, 22)
	statusBar.Position = UDim2.new(0, 12, 0, 164)
	statusBar.BackgroundColor3 = Color3.fromRGB(16, 24, 16)
	statusBar.TextColor3 = Color3.fromRGB(0, 220, 120)
	statusBar.Font = Enum.Font.Code
	statusBar.TextSize = 10
	statusBar.Text = "  BYPASS: Ready | Keys: 0 | Rewrites: 0 | Buttons: 0"
	statusBar.TextXAlignment = Enum.TextXAlignment.Left
	statusBar.Parent = main
	local sbc = Instance.new("UICorner"); sbc.CornerRadius = UDim.new(0, 4); sbc.Parent = statusBar
	addStroke(statusBar, Color3.fromRGB(0, 80, 40), 0.3)

	task.spawn(function()
		while main and main.Parent do
			task.wait(0.5)
			local keyCount = 0
			for _ in pairs(S.extractedKeys) do keyCount += 1 end
			keysBtn.Text = "Keys (" .. keyCount .. ")"
			statusBar.Text = string.format(
				"  BYPASS: %s | Keys: %d | Rewrites: %d | Buttons: %d | Boxes: %d",
				S.autoBypass and "ACTIVE" or "OFF",
				keyCount, S.totalBypassed,
				#S.confirmButtons, #S.keyBoxes
			)
			statusBar.TextColor3 = S.autoBypass and Color3.fromRGB(0, 220, 120) or Color3.fromRGB(255, 120, 100)
		end
	end)

	local logContainer = Instance.new("Frame")
	logContainer.Name = "LogContainer"
	logContainer.Size = UDim2.new(1, -24, 1, -206)
	logContainer.Position = UDim2.new(0, 12, 0, 192)
	logContainer.BackgroundColor3 = THEME.panelBg
	logContainer.BorderSizePixel = 0
	logContainer.ClipsDescendants = true
	logContainer:SetAttribute("_xenoTracerOwn", true)
	logContainer.Parent = main
	local logCorner = Instance.new("UICorner")
	logCorner.CornerRadius = UDim.new(0, 6)
	logCorner.Parent = logContainer
	addStroke(logContainer, THEME.stroke, 0.35)

	local logFrame = Instance.new("ScrollingFrame")
	logFrame.Name = "Log"
	logFrame.Size = UDim2.new(1, 0, 1, 0)
	logFrame.Position = UDim2.new(0, 0, 0, 0)
	logFrame.BackgroundTransparency = 1
	logFrame.BorderSizePixel = 0
	logFrame.ScrollBarThickness = 4
	logFrame.ScrollBarImageColor3 = Color3.fromRGB(70, 75, 105)
	logFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
	logFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
	logFrame.Parent = logContainer

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 3)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = logFrame

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 6)
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 56)
	pad.Parent = logFrame

	local clearLogBtn = Instance.new("TextButton")
	clearLogBtn.Name = "ClearLogBtn"
	clearLogBtn.Size = UDim2.new(0, 44, 0, 20)
	clearLogBtn.Position = UDim2.new(1, -50, 0, 6)
	clearLogBtn.Text = "Clear"
	clearLogBtn.Font = Enum.Font.GothamBold
	clearLogBtn.TextSize = 10
	clearLogBtn.ZIndex = 5
	clearLogBtn:SetAttribute("_xenoTracerOwn", true)
	clearLogBtn.Parent = logContainer
	applyBtnStyle(clearLogBtn, THEME.btnNeutral, 4)
	clearLogBtn.BackgroundTransparency = 0.45
	clearLogBtn.TextTransparency = 0.15
	local clearStroke = clearLogBtn:FindFirstChildOfClass("UIStroke")
	if clearStroke then clearStroke.Transparency = 0.55 end

	clearLogBtn.MouseButton1Click:Connect(function()
		for _, ch in ipairs(logFrame:GetChildren()) do
			if ch:IsA("TextLabel") then
				ch:Destroy()
			end
		end
	end)

	local function log(msg, color)
		if S.logBusy then return end
		S.logBusy = true
		pcall(function()
			local lbl = Instance.new("TextLabel")
			lbl.Size = UDim2.new(1, -4, 0, 0)
			lbl.AutomaticSize = Enum.AutomaticSize.Y
			lbl.BackgroundTransparency = 1
			lbl.Text = "[" .. string.format("%.2f", now() % 1000) .. "] " .. msg
			lbl.TextColor3 = color or Color3.fromRGB(195, 200, 225)
			lbl.Font = Enum.Font.Code
			lbl.TextSize = 11
			lbl.TextWrapped = true
			lbl.TextXAlignment = Enum.TextXAlignment.Left
			lbl:SetAttribute("_xenoTracerOwn", true)
			lbl.Parent = logFrame
		end)
		S.logBusy = false
	end

	return { gui = gui, main = main, loadBox = loadBox, runBtn = runBtn,
		srcBtn = srcBtn, httpBtn = httpBtn, bypassBtn = bypassBtn,
		keysBtn = keysBtn, statusBar = statusBar,
		log = log, logFrame = logFrame }
end

UI = buildUI()
local lastSource, lastError = nil, nil

local function isOwnInstance(inst)
	local cur = inst
	local depth = 0
	while cur and depth < 64 do
		local ok, attr = pcall(function() return cur:GetAttribute("_xenoTracerOwn") end)
		if ok and attr then return true end
		cur = cur.Parent
		depth += 1
	end
	return false
end

local function findTargetRoots()
	local roots = {}
	local containers = {}
	if CoreGui then table.insert(containers, CoreGui) end
	if PlayerGui then table.insert(containers, PlayerGui) end
	for _, c in ipairs(containers) do
		local ok, children = pcall(function() return c:GetChildren() end)
		if ok and children then
			for _, ch in ipairs(children) do
				if not isOwnInstance(ch) and (ch:IsA("ScreenGui") or ch:IsA("Folder")) then
					local nm = (ch.Name or ""):lower()
					if not nm:find("robloxgui") and not nm:find("xenotracer")
						and not nm:find("xenobypass") and not nm:find("xenohttp")
						and not nm:find("xenomodifies") and not nm:find("xenomodify")
						and not nm:find("xenoeditrule") and not nm:find("xenoconfirm") then
						table.insert(roots, ch)
					end
				end
			end
		end
	end
	return roots
end

local function genvSnapshot()
	local snap = {}
	local ok, g = pcall(getgenv)
	if ok and type(g) == "table" then
		for k, v in pairs(g) do
			local ks = tostring(k)
			if type(v) == "function" then snap[ks] = "[fn]"
			elseif type(v) == "table" then snap[ks] = "[tbl#" .. tostring(#v) .. "]"
			else snap[ks] = tostring(v) end
		end
	end
	return snap
end

local function textSnapshot()
	local out = {}
	local count = 0
	for _, root in ipairs(S.targetRoots) do
		local ok, desc = pcall(function() return root:GetDescendants() end)
		if ok and desc then
			for _, inst in ipairs(desc) do
				if not isOwnInstance(inst) then
					local ok2, isText = pcall(function()
						return inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox")
					end)
					if ok2 and isText then
						out[inst:GetFullName()] = {
							text = inst.Text, visible = inst.Visible, class = inst.ClassName,
						}
						count += 1
						if count >= 600 then return out end
					end
				end
			end
		end
	end
	return out
end

local function fullSnapshot()
	return { genv = genvSnapshot(), text = textSnapshot(), ts = now() }
end

local function diffSnapshots(before, after)
	local ch = {}
	for k, v in pairs(after.genv) do
		if before.genv[k] ~= v then
			ch[#ch+1] = { channel = "GENV",
				detail = string.format("genv[%s]: %s -> %s", k, tostring(before.genv[k]), tostring(v)) }
		end
	end
	for path, a in pairs(after.text) do
		local b = before.text[path]
		if not b then
			ch[#ch+1] = { channel = "UI_NEW", detail = path .. " text=" .. tostring(a.text) }
		elseif b.text ~= a.text then
			ch[#ch+1] = { channel = "UI_TEXT",
				detail = string.format("%s : %q -> %q", path, tostring(b.text), tostring(a.text)) }
		end
		if b and b.visible ~= a.visible then
			ch[#ch+1] = { channel = "UI_VISIBLE",
				detail = string.format("%s : %s -> %s", path, tostring(b.visible), tostring(a.visible)) }
		end
	end
	for path in pairs(before.text) do
		if not after.text[path] then
			ch[#ch+1] = { channel = "UI_REMOVED", detail = path }
		end
	end
	return ch
end

local function scanForConfirmAndKey()
	local found = { buttons = {}, boxes = {} }
	local KEYWORDS = {
		"verify", "confirm", "submit", "check", "continue", "enter", "login", "key", "unlock",
		"getkey", "get key", "checkpoint", "redeem", "activate", "validate", "proceed",
		"bypass", "access", "claim", "start", "execute", "load", "inject", "run",
		"connect", "authorize", "authenticate", "whitelist", "approve", "accept",
		"done", "next", "finish", "complete", "go", "open",
	}
	local KEYWORDS_KO = { "확인", "검증", "제출", "로그인", "계속", "해제", "시작", "실행" }
	for _, root in ipairs(S.targetRoots) do
		local ok, desc = pcall(function() return root:GetDescendants() end)
		if ok and desc then
			for _, inst in ipairs(desc) do
				if not isOwnInstance(inst) then
					local okB, isBtn = pcall(function() return inst:IsA("TextButton") end)
					local okT, isBox = pcall(function() return inst:IsA("TextBox") end)
					if okB and isBtn then
						local t = (inst.Text or ""):lower()
						local n = (inst.Name or ""):lower()
						local matched = false
						for _, kw in ipairs(KEYWORDS) do
							if t:find(kw, 1, true) or n:find(kw, 1, true) then matched = true; break end
						end
						if not matched then
							for _, kw in ipairs(KEYWORDS_KO) do
								if t:find(kw, 1, true) or n:find(kw, 1, true) then matched = true; break end
							end
						end
						if matched then found.buttons[#found.buttons+1] = inst end
					elseif okT and isBox then
						local n = (inst.Name or ""):lower()
						local p = (inst.PlaceholderText or ""):lower()
						if n:find("key") or n:find("code") or n:find("input") or n:find("work") or
							p:find("key") or p:find("code") or p:find("enter") or p:find("키") or p:find("paste") or p:find("c-") then
							found.boxes[#found.boxes+1] = inst
						end
					end
				end
			end
		end
	end
	return found
end

local function attachButton(btn)
	if not btn then return end
	if btn:GetAttribute("_xenoTracerAttached") then return end
	btn:SetAttribute("_xenoTracerAttached", true)
	btn.MouseButton1Click:Connect(function() onConfirmClick(btn) end)
	table.insert(S.confirmButtons, btn)
	logMsg("Attached confirm/unlock button: " .. btn:GetFullName(), Color3.fromRGB(150, 220, 150))
end

local function attachWatchers()
	S.targetRoots = findTargetRoots()
	logMsg("Target GUI roots: " .. #S.targetRoots, Color3.fromRGB(150, 220, 150))
	local scan = scanForConfirmAndKey()
	logMsg(string.format("Detected: %d buttons, %d key boxes", #scan.buttons, #scan.boxes), Color3.fromRGB(150, 220, 150))
	S.keyBoxes = scan.boxes
	for _, btn in ipairs(scan.buttons) do attachButton(btn) end
end

local function scanErrorPopups()
	for _, root in ipairs(S.targetRoots) do
		local ok, desc = pcall(function() return root:GetDescendants() end)
		if ok and desc then
			for _, inst in ipairs(desc) do
				if not isOwnInstance(inst) then
					local okL, isLbl = pcall(function()
						return inst:IsA("TextLabel") or inst:IsA("TextButton")
					end)
					if okL and isLbl then
						local t = (inst.Text or "")
						if t:find("no valid session") or t:find("could not load")
							or t:find("error while starting") or t:find("KEY REJECTED") then
							if not S.errorPopups[inst] then
								S.errorPopups[inst] = true
								logMsg("[!] Error/Reject popup: " .. t:sub(1, 100), Color3.fromRGB(255, 120, 120))
							end
						end
					end
				end
			end
		end
	end
end

local function autoClickButtons()
	if not S.autoClickEnabled or not S.running then return end
	local t = now()
	if t - S.lastAutoClick < S.autoClickInterval then return end
	S.lastAutoClick = t
	for _, btn in ipairs(S.confirmButtons) do
		pcall(function()
			if btn and btn.Parent and btn.Visible ~= false then
				btn.MouseButton1Click:Fire()
				logMsg("[AUTO-CLICK] " .. (btn.Text or btn.Name or "?"):sub(1, 40), Color3.fromRGB(0, 200, 255))
			end
		end)
	end
end

local function autoInjectAllKeys()
	if #S.keyBoxes == 0 then return end
	local bestKey = nil
	for key, info in pairs(S.extractedKeys) do
		if #key > 2 then bestKey = key; break end
	end
	if bestKey then
		for _, box in ipairs(S.keyBoxes) do
			pcall(function() box.Text = bestKey end)
		end
		pcall(function()
			local g = getgenv()
			g.SCRIPT_KEY = bestKey; g.Key = bestKey; g.key = bestKey
			g.KEY = bestKey; g.ScriptKey = bestKey; g.script_key = bestKey
		end)
		return
	end
	local idx = (S.clicks % #KEY_CANDIDATES) + 1
	local val = KEY_CANDIDATES[idx]
	for _, box in ipairs(S.keyBoxes) do pcall(function() box.Text = val end) end
	pcall(function()
		local g = getgenv()
		g.SCRIPT_KEY = val; g.Key = val; g.key = val
		g.KEY = val; g.ScriptKey = val; g.script_key = val
	end)
end

local function dismissErrorPopups()
	for _, root in ipairs(S.targetRoots) do
		local ok, desc = pcall(function() return root:GetDescendants() end)
		if ok and desc then
			for _, inst in ipairs(desc) do
				if not isOwnInstance(inst) then
					local okB, isBtn = pcall(function() return inst:IsA("TextButton") end)
					if okB and isBtn then
						local t = (inst.Text or ""):lower()
						if t == "ok" or t == "close" or t == "dismiss" or t == "retry"
							or t == "try again" or t == "continue" or t == "proceed" then
							pcall(function()
								if inst.Visible ~= false and inst.Parent and inst.Parent.Visible ~= false then
									inst.MouseButton1Click:Fire()
									logMsg("[AUTO-DISMISS] " .. inst.Text:sub(1, 30), Color3.fromRGB(255, 200, 100))
								end
							end)
						end
					end
				end
			end
		end
	end
end

local function startRescanLoop()
	if S.autoScanRunning then return end
	S.autoScanRunning = true
	task.spawn(function()
		local cycle = 0
		while S.running do
			cycle += 1
			task.wait(cycle <= 20 and 0.5 or 1.5)
			if not S.running then break end

			S.targetRoots = findTargetRoots()
			local scan = scanForConfirmAndKey()
			for _, btn in ipairs(scan.buttons) do attachButton(btn) end
			if #scan.boxes > #S.keyBoxes then S.keyBoxes = scan.boxes end
			scanErrorPopups()

			if S.autoBypass then
				autoInjectAllKeys()
				if S.autoClickEnabled and cycle <= 30 then
					autoClickButtons()
				end
				if cycle % 5 == 0 then
					dismissErrorPopups()
				end
			end

			if cycle % 10 == 0 then
				installHttpWrappers()
			end
		end
		S.autoScanRunning = false
	end)
end

local function tryInjectKeyCandidate()
	autoInjectAllKeys()
	local bestKey = nil
	for key, _ in pairs(S.extractedKeys) do
		if #key > 2 then bestKey = key; break end
	end
	if bestKey then
		logMsg(string.format("[INJECT] Using extracted key: %q", bestKey:sub(1, 60)), Color3.fromRGB(0, 255, 160))
	else
		local idx = (S.clicks % #KEY_CANDIDATES) + 1
		logMsg(string.format("[INJECT] Trying candidate: %q", KEY_CANDIDATES[idx]), Color3.fromRGB(200, 160, 255))
	end
end

function onConfirmClick(btn)
	if not S.running then return end
	S.clicks += 1
	local n = S.clicks
	logMsg(string.format("> Confirm/Unlock click #%d (%s)", n, tostring(btn and btn.Name)), Color3.fromRGB(180, 220, 255))
	local before = fullSnapshot()
	task.wait(0.2)
	local after = fullSnapshot()
	local changes = diffSnapshots(before, after)
	for _, c in ipairs(changes) do
		table.insert(S.events, { click = n, channel = c.channel, detail = c.detail })
		S.channelHits[c.channel] = (S.channelHits[c.channel] or 0) + 1
		logMsg(string.format("#%d %s: %s", n, c.channel, c.detail), Color3.fromRGB(220, 200, 150))
	end
	if #changes == 0 then logMsg(string.format("#%d -- No external changes", n), Color3.fromRGB(160, 160, 160)) end
	tryInjectKeyCandidate()
	if n == S.TARGET_CLICKS then finalize() end
end

function finalize()
	S.running = false
	logMsg("========== 7-Click Summary ==========", Color3.fromRGB(200, 180, 255))
	for ch, cnt in pairs(S.channelHits) do logMsg(string.format("Channel %-16s : %d hits", ch, cnt), Color3.fromRGB(200, 200, 230)) end
	for _, c in ipairs(S.watchers) do pcall(function() c:Disconnect() end) end
	S.watchers = {}
end

local function fetchSource(src)
	local url = src:match('HttpGet%s*%(%s*["\']([^"\']+)["\']%s*%)')
	if not url then return src, nil end
	local reqFn = S.httpWrappers.request or (type(request) == "function" and request)
	if reqFn then
		local ok, res = pcall(reqFn, { Url = url, Method = "GET",
			Headers = { ["User-Agent"] = "Roblox/WinInet" } })
		if ok and type(res) == "table" and res.Body then return res.Body, url end
		lastError = "request failed: " .. tostring(res)
	end
	local httpReqFn = S.httpWrappers.http_request or (type(http_request) == "function" and http_request)
	if httpReqFn then
		local ok, res = pcall(httpReqFn, { Url = url, Method = "GET" })
		if ok and type(res) == "table" and res.Body then return res.Body, url end
	end
	local ok, body = pcall(function() return game:HttpGet(url) end)
	if ok then return body, url end
	return nil, "All HTTP methods failed: " .. tostring(body)
end

local function showTextWindow(titleText, content)
	local gui, frame, closeBtn, makeHeaderBtn = makeWindow("XenoTracerResult", titleText, 640, 480)
	closeBtn.MouseButton1Click:Connect(function() pcall(function() gui:Destroy() end) end)
	local copyBtn = makeHeaderBtn("Copy", 52, THEME.btnNeutral)

	local viewer = createChunkedTextViewerAsync(frame, 10, 42, -20, -48, true,
		tostring(content or ""), "Loading Source")

	copyBtn.MouseButton1Click:Connect(function()
		pcall(function() setclipboard(viewer.getText()) end)
		flashCopied(copyBtn)
	end)
	return gui, viewer
end

UI.srcBtn.MouseButton1Click:Connect(function()
	if lastSource then
		showTextWindow("Target Source (" .. #lastSource .. " chars)", lastSource)
	elseif lastError then showTextWindow("Last Error", lastError)
	else logMsg("No source or error available to display.", Color3.fromRGB(255, 180, 120)) end
end)

UI.httpBtn.MouseButton1Click:Connect(function()
	local ok, err = pcall(function() openHttpMonitor() end)
	if not ok then logMsg("Monitor error: " .. tostring(err), Color3.fromRGB(255, 120, 120)) end
	logMsg(string.format("Monitor HTTP opened -- %d logs, %d rules", #S.httpLog, #S.rules),
		Color3.fromRGB(150, 220, 150))
end)

UI.runBtn.MouseButton1Click:Connect(function()
	local src = UI.loadBox.Text
	if src == "" then
		logMsg("Loadstring input is empty.", Color3.fromRGB(255, 120, 120))
		return
	end
	installHttpWrappers()
	logMsg("HTTP monitor wrappers active", Color3.fromRGB(150, 200, 255))

	spoofExecutor()
	logMsg("Executor spoof installed", Color3.fromRGB(150, 200, 255))

	local body, errOrUrl = fetchSource(src)
	if not body then
		lastError = tostring(errOrUrl)
		logMsg("Failed to fetch source: " .. lastError, Color3.fromRGB(255, 120, 120))
		showTextWindow("Fetch Error", lastError)
		return
	end
	local text = tostring(body)
	lastSource = text
	logMsg("Source length: " .. #text, Color3.fromRGB(150, 220, 150))

	installHttpWrappers()
	logMsg("HTTP monitor wrappers verified", Color3.fromRGB(150, 200, 255))

	S.running = true
	S.clicks = 0
	S.events = {}
	S.channelHits = {}

	task.spawn(function()
		local fn, loadErr = loadstring(text)
		if not fn then
			lastError = "loadstring error: " .. tostring(loadErr)
			logMsg(lastError, Color3.fromRGB(255, 120, 120))
			S.running = false
			showTextWindow("Loadstring Error", lastError)
			return
		end
		local ok, err = xpcall(fn, function(e)
			local tb = ""
			pcall(function() tb = debug.traceback("", 2) or "" end)
			return tostring(e) .. "\n" .. tb
		end)
		if not ok then
			lastError = tostring(err)
			logMsg("Runtime error: " .. lastError, Color3.fromRGB(255, 120, 120))
			S.running = false
			showTextWindow("Runtime Error (traceback)", lastError)
			return
		end
		logMsg("Execution complete -- scanning UI...", Color3.fromRGB(150, 220, 150))
		task.wait(0.5)
		attachWatchers()
		startRescanLoop()
	end)
end)

logMsg("Ready (v11.0 Auto Bypass). Made by Vloxd (James Blox) (sub n like).", Color3.fromRGB(180, 180, 220))
logMsg("[AUTO-BYPASS] Active! Keys auto-extracted + copied to clipboard", Color3.fromRGB(0, 255, 160))
logMsg("[AUTO-BYPASS] HTTP rewrites: " .. #BUILTIN_RULES .. " rules loaded", Color3.fromRGB(0, 220, 180))
logMsg("[AUTO-BYPASS] Paste loadstring and hit Load & Watch - everything is automatic!", Color3.fromRGB(0, 200, 255))
