-- Roblox Luau, executor-runnable AC dashboard v4
-- Click handling via InputBegan (layout-safe). Manual CanvasSize on all ScrollingFrames.
-- Live feed ring buffer, suspect detail slide-in, third-person spectate, G toggle.

local Players            = game:GetService("Players")
local RunService         = game:GetService("RunService")
local TweenService       = game:GetService("TweenService")
local UserInputService   = game:GetService("UserInputService")
local Workspace          = game:GetService("Workspace")
local CoreGui            = game:GetService("CoreGui")
local MarketplaceService = game:GetService("MarketplaceService")

local player = Players.LocalPlayer

local CFG = {
    maxSpeed          = 20,
    speedGrace        = 1.35,
    maxTeleportDelta  = 25,
    flyMaxAirTime     = 3.0,
    suspiciousNames   = {"aimbot","esp","fly","speed","noclip","hack","exploit","silent","killaura","autofarm"},
    scanInterval      = 2.0,
    scanBudget        = 1500,
    instanceCooldown  = 5.0,
    playerTrackHz     = 20,
    reportCooldown    = 0.5,
    maxFeedRows       = 200,
    maxSuspectRows    = 30,
    scoreDecayPerSec  = 0.5,
}

-- ============ RISK ============
local risk = { score = 0, level = "LOW", events = {} }
local function recomputeRisk()
    risk.score = math.min(100, #risk.events * 10)
    if risk.score >= 75 then risk.level = "CRITICAL"
    elseif risk.score >= 45 then risk.level = "HIGH"
    elseif risk.score >= 20 then risk.level = "MEDIUM"
    else risk.level = "LOW" end
end

local detected = {}
local function addEvent(reason, detail)
    local now = tick()
    if detected[reason] and (now - detected[reason]) < CFG.reportCooldown then return end
    detected[reason] = now
    table.insert(risk.events, {reason = reason, detail = detail or "", t = now})
    if #risk.events > 100 then table.remove(risk.events, 1) end
    recomputeRisk()
    if _G.AC_onEvent then _G.AC_onEvent(reason, detail) end
end

-- ============ PER-PLAYER ============
local pScores = {}
local function getRec(p)
    local r = pScores[p]
    if not r then
        r = {score = 0, flags = {}, lastPos = nil, lastTime = tick(), airTime = 0,
             totalFlags = 0, firstSeen = tick(), lastEvent = nil}
        pScores[p] = r
    end
    return r
end

local function bumpPlayer(p, reason, pts)
    local r = getRec(p)
    r.score += pts
    r.totalFlags += 1
    r.flags[reason] = (r.flags[reason] or 0) + 1
    r.lastEvent = reason
    if _G.AC_onPlayerUpdate then _G.AC_onPlayerUpdate(p) end
end

local function samplePlayers()
    local now = tick()
    for _, p in ipairs(Players:GetPlayers()) do
        if p == player then continue end
        local char = p.Character
        if not char then continue end
        local root = char:FindFirstChild("HumanoidRootPart")
        local hum  = char:FindFirstChildOfClass("Humanoid")
        if not root or not hum or hum.Health <= 0 then continue end

        local r = getRec(p)
        local pos = root.Position
        if r.lastPos then
            local dt = math.max(now - r.lastTime, 1e-3)
            local delta = (pos - r.lastPos).Magnitude
            local speed = delta / dt
            local allowed = hum.WalkSpeed * CFG.speedGrace
            if speed > allowed and speed > CFG.maxSpeed * CFG.speedGrace then bumpPlayer(p, "SPEED", 4) end
            if delta > CFG.maxTeleportDelta then bumpPlayer(p, "TELEPORT", 6) end
            local grounded = hum.FloorMaterial ~= Enum.Material.Air
            if grounded then r.airTime = 0 else
                r.airTime += dt
                if r.airTime > CFG.flyMaxAirTime then bumpPlayer(p, "FLY", 5); r.airTime = 0 end
            end
        end
        r.lastPos = pos
        r.lastTime = now
    end
end

task.spawn(function()
    while true do
        local dt = task.wait(1 / CFG.playerTrackHz)
        pcall(samplePlayers)
        for _, r in pairs(pScores) do r.score = math.max(0, r.score - CFG.scoreDecayPerSec * dt) end
    end
end)

-- ============ LOCAL DETECTOR ============
local character = player.Character or player.CharacterAdded:Wait()
local lastPos, lastTime, airTime = nil, tick(), 0

RunService.Heartbeat:Connect(function(dt)
    if not character or not character.Parent then return end
    local root = character:FindFirstChild("HumanoidRootPart")
    local hum  = character:FindFirstChildOfClass("Humanoid")
    if not root or not hum then return end
    local now = tick()
    local pos = root.Position
    if lastPos then
        local delta = (pos - lastPos).Magnitude
        local dtReal = math.max(now - lastTime, 1e-3)
        local speed = delta / dtReal
        local allowed = hum.WalkSpeed * CFG.speedGrace
        if speed > allowed and speed > CFG.maxSpeed * CFG.speedGrace then
            addEvent("SPEED", string.format("%.1f > %.1f", speed, allowed))
        end
        if delta > CFG.maxTeleportDelta then addEvent("TELEPORT", string.format("delta %.1f", delta)) end
    end
    local grounded = hum.FloorMaterial ~= Enum.Material.Air
    if grounded then airTime = 0 else
        airTime += dt
        if airTime > CFG.flyMaxAirTime then addEvent("FLY", string.format("air %.1fs", airTime)) end
    end
    if grounded then
        local params = RaycastParams.new()
        params.FilterDescendantsInstances = {character}
        params.FilterType = Enum.RaycastFilterType.Exclude
        if not Workspace:Raycast(pos, Vector3.new(0, -3, 0), params) then addEvent("NOCLIP", "no floor") end
    end
    if hum.WalkSpeed > 200 then addEvent("WALKSPEED", tostring(hum.WalkSpeed)) end
    lastPos, lastTime = pos, now
end)
player.CharacterAdded:Connect(function(c) character = c; lastPos = nil; airTime = 0 end)

-- ============ SCAN ============
local lastSeen = {}
local scanning = false
local function enqueueScan()
    if scanning then return end
    scanning = true
    task.spawn(function()
        local descendants = game:GetDescendants()
        local count = 0
        for _, d in ipairs(descendants) do
            count += 1
            if count > CFG.scanBudget then break end
            if d.Name then
                local lower = d.Name:lower()
                for _, key in ipairs(CFG.suspiciousNames) do
                    if string.find(lower, key, 1, true) then
                        local now = tick()
                        if not lastSeen[d] or (now - lastSeen[d]) > CFG.instanceCooldown then
                            lastSeen[d] = now
                            addEvent("SUSPICIOUS", d:GetFullName())
                        end
                        break
                    end
                end
            end
            if d:IsA("ScreenGui") then
                local pg = player:FindFirstChild("PlayerGui")
                if d.Parent ~= pg and not d:IsDescendantOf(CoreGui) then
                    local now = tick()
                    if not lastSeen[d] or (now - lastSeen[d]) > CFG.instanceCooldown then
                        lastSeen[d] = now
                        addEvent("INJECTED_GUI", d:GetFullName())
                    end
                end
            end
        end
        scanning = false
    end)
end

task.spawn(function()
    while true do
        task.wait(CFG.scanInterval)
        pcall(enqueueScan)
    end
end)

-- ============ GAME INFO ============
local gameInfo = {
    name = game.Name, placeId = game.PlaceId,
    jobId = game.JobId ~= "" and game.JobId or "studio",
    maxPlayers = Players.MaxPlayers, creator = "unknown",
}
task.spawn(function()
    pcall(function()
        local ok, info = pcall(function() return MarketplaceService:GetProductInfo(game.PlaceId) end)
        if ok and info then
            gameInfo.name = info.Name or gameInfo.name
            gameInfo.creator = (info.Creator and info.Creator.Name) or gameInfo.creator
        end
    end)
end)

-- ============ GUI ============
local function safeParent()
    if typeof(gethui) == "function" then
        local ok, h = pcall(gethui)
        if ok and h then return h end
    end
    return CoreGui
end
local parent = safeParent()

local screen = Instance.new("ScreenGui")
screen.Name = "AC_Dashboard_v4"
screen.ResetOnSpawn = false
screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
screen.DisplayOrder = 100
screen.Parent = parent

-- Root
local main = Instance.new("Frame")
main.Size = UDim2.new(0, 760, 0, 720)
main.Position = UDim2.new(0.5, -380, 0.5, -360)
main.BackgroundColor3 = Color3.fromRGB(16, 18, 24)
main.BorderSizePixel = 0
main.ClipsDescendants = true
main.Active = true
main.Parent = screen
local mc = Instance.new("UICorner"); mc.CornerRadius = UDim.new(0, 18); mc.Parent = main
local mstroke = Instance.new("UIStroke"); mstroke.Color = Color3.fromRGB(60, 200, 130); mstroke.Thickness = 2; mstroke.Transparency = 0.15; mstroke.Parent = main

-- Header
local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 64)
header.BackgroundTransparency = 1
header.Parent = main

local title = Instance.new("TextLabel")
title.Size = UDim2.new(0, 400, 0, 32)
title.Position = UDim2.new(0, 24, 0, 18)
title.BackgroundTransparency = 1
title.Font = Enum.Font.GothamBold
title.TextSize = 26
title.TextColor3 = Color3.fromRGB(240, 245, 250)
title.TextXAlignment = Enum.TextXAlignment.Left
title.Text = "AC DASHBOARD"
title.Parent = header

local closeBtn = Instance.new("TextButton")
closeBtn.Size = UDim2.new(0, 36, 0, 36)
closeBtn.Position = UDim2.new(1, -52, 0, 14)
closeBtn.BackgroundColor3 = Color3.fromRGB(40, 44, 54)
closeBtn.BorderSizePixel = 0
closeBtn.Text = "×"
closeBtn.Font = Enum.Font.GothamBold
closeBtn.TextSize = 22
closeBtn.TextColor3 = Color3.fromRGB(200, 210, 220)
closeBtn.Parent = header
local cb = Instance.new("UICorner"); cb.CornerRadius = UDim.new(0, 10); cb.Parent = closeBtn
closeBtn.MouseButton1Click:Connect(function() screen:Destroy() end)

local keyHint = Instance.new("TextLabel")
keyHint.Size = UDim2.new(0, 200, 0, 16)
keyHint.Position = UDim2.new(1, -260, 0, 22)
keyHint.BackgroundTransparency = 1
keyHint.Font = Enum.Font.Gotham
keyHint.TextSize = 12
keyHint.TextColor3 = Color3.fromRGB(120, 130, 145)
keyHint.TextXAlignment = Enum.TextXAlignment.Right
keyHint.Text = "G — toggle panel"
keyHint.Parent = header

-- Greeting
local greet = Instance.new("TextLabel")
greet.Size = UDim2.new(1, -48, 0, 32)
greet.Position = UDim2.new(0, 24, 0, 72)
greet.BackgroundTransparency = 1
greet.Font = Enum.Font.GothamMedium
greet.TextSize = 20
greet.TextColor3 = Color3.fromRGB(120, 220, 170)
greet.TextXAlignment = Enum.TextXAlignment.Left
greet.Text = "hello, " .. player.Name
greet.TextTransparency = 1
greet.Parent = main
TweenService:Create(greet, TweenInfo.new(0.8), {TextTransparency = 0}):Play()

-- Left column
local leftCol = Instance.new("Frame")
leftCol.Size = UDim2.new(0, 340, 0, 560)
leftCol.Position = UDim2.new(0, 24, 0, 112)
leftCol.BackgroundTransparency = 1
leftCol.Parent = main

local card = Instance.new("Frame")
card.Size = UDim2.new(1, 0, 0, 120)
card.BackgroundColor3 = Color3.fromRGB(28, 32, 40)
card.BorderSizePixel = 0
card.Parent = leftCol
local cc2 = Instance.new("UICorner"); cc2.CornerRadius = UDim.new(0, 12); cc2.Parent = card

local gameNameLbl = Instance.new("TextLabel")
gameNameLbl.Size = UDim2.new(1, -24, 0, 28)
gameNameLbl.Position = UDim2.new(0, 12, 0, 10)
gameNameLbl.BackgroundTransparency = 1
gameNameLbl.Font = Enum.Font.GothamBold
gameNameLbl.TextSize = 16
gameNameLbl.TextColor3 = Color3.fromRGB(240, 245, 250)
gameNameLbl.TextXAlignment = Enum.TextXAlignment.Left
gameNameLbl.TextTruncate = Enum.TextTruncate.AtEnd
gameNameLbl.Text = "Loading game info..."
gameNameLbl.Parent = card

local gameStatsLbl = Instance.new("TextLabel")
gameStatsLbl.Size = UDim2.new(1, -24, 0, 70)
gameStatsLbl.Position = UDim2.new(0, 12, 0, 42)
gameStatsLbl.BackgroundTransparency = 1
gameStatsLbl.Font = Enum.Font.Gotham
gameStatsLbl.TextSize = 13
gameStatsLbl.TextColor3 = Color3.fromRGB(160, 175, 190)
gameStatsLbl.TextXAlignment = Enum.TextXAlignment.Left
gameStatsLbl.TextYAlignment = Enum.TextYAlignment.Top
gameStatsLbl.TextWrapped = true
gameStatsLbl.Text = string.format("Place ID: %s\nPlayers: %d / %d", tostring(gameInfo.placeId), #Players:GetPlayers(), Players.MaxPlayers)
gameStatsLbl.Parent = card

task.spawn(function()
    task.wait(1.0)
    gameNameLbl.Text = gameInfo.name
    gameStatsLbl.Text = string.format("Creator: %s\nPlace ID: %s\nPlayers: %d / %d\nJob ID: %s",
        gameInfo.creator, tostring(gameInfo.placeId),
        #Players:GetPlayers(), Players.MaxPlayers,
        tostring(gameInfo.jobId):sub(1, 18) .. "…")
end)

-- Risk
local riskPanel = Instance.new("Frame")
riskPanel.Size = UDim2.new(1, 0, 0, 130)
riskPanel.Position = UDim2.new(0, 0, 0, 132)
riskPanel.BackgroundColor3 = Color3.fromRGB(28, 32, 40)
riskPanel.BorderSizePixel = 0
riskPanel.Parent = leftCol
local cc3 = Instance.new("UICorner"); cc3.CornerRadius = UDim.new(0, 12); cc3.Parent = riskPanel

local riskLabel = Instance.new("TextLabel")
riskLabel.Size = UDim2.new(0, 140, 0, 18)
riskLabel.Position = UDim2.new(0, 12, 0, 10)
riskLabel.BackgroundTransparency = 1
riskLabel.Font = Enum.Font.GothamMedium
riskLabel.TextSize = 12
riskLabel.TextColor3 = Color3.fromRGB(140, 150, 165)
riskLabel.TextXAlignment = Enum.TextXAlignment.Left
riskLabel.Text = "RISK LEVEL"
riskLabel.Parent = riskPanel

local riskValue = Instance.new("TextLabel")
riskValue.Size = UDim2.new(1, -24, 0, 40)
riskValue.Position = UDim2.new(0, 12, 0, 30)
riskValue.BackgroundTransparency = 1
riskValue.Font = Enum.Font.GothamBold
riskValue.TextSize = 34
riskValue.TextColor3 = Color3.fromRGB(80, 220, 130)
riskValue.TextXAlignment = Enum.TextXAlignment.Left
riskValue.Text = "LOW   (0)"
riskValue.Parent = riskPanel

local barBg = Instance.new("Frame")
barBg.Size = UDim2.new(1, -24, 0, 12)
barBg.Position = UDim2.new(0, 12, 0, 78)
barBg.BackgroundColor3 = Color3.fromRGB(40, 44, 54)
barBg.BorderSizePixel = 0
barBg.Parent = riskPanel
local cc4 = Instance.new("UICorner"); cc4.CornerRadius = UDim.new(0, 6); cc4.Parent = barBg

local barFill = Instance.new("Frame")
barFill.Size = UDim2.new(0, 0, 1, 0)
barFill.BackgroundColor3 = Color3.fromRGB(80, 220, 130)
barFill.BorderSizePixel = 0
barFill.Parent = barBg
local cc5 = Instance.new("UICorner"); cc5.CornerRadius = UDim.new(0, 6); cc5.Parent = barFill

local function riskColor(level)
    if level == "CRITICAL" then return Color3.fromRGB(240, 80, 80)
    elseif level == "HIGH" then return Color3.fromRGB(240, 150, 60)
    elseif level == "MEDIUM" then return Color3.fromRGB(240, 220, 80)
    else return Color3.fromRGB(80, 220, 130) end
end

local function updateRiskUI()
    local c = riskColor(risk.level)
    riskValue.Text = string.format("%s   (%d)", risk.level, risk.score)
    riskValue.TextColor3 = c
    TweenService:Create(barFill, TweenInfo.new(0.4), {
        Size = UDim2.new(risk.score / 100, 0, 1, 0),
        BackgroundColor3 = c,
    }):Play()
    TweenService:Create(mstroke, TweenInfo.new(0.4), {Color = c}):Play()
end

-- ============ FEED (manual canvas) ============
local feedLabel = Instance.new("TextLabel")
feedLabel.Size = UDim2.new(1, 0, 0, 18)
feedLabel.Position = UDim2.new(0, 0, 0, 274)
feedLabel.BackgroundTransparency = 1
feedLabel.Font = Enum.Font.GothamMedium
feedLabel.TextSize = 12
feedLabel.TextColor3 = Color3.fromRGB(140, 150, 165)
feedLabel.TextXAlignment = Enum.TextXAlignment.Left
feedLabel.Text = "DETECTION FEED"
feedLabel.Parent = leftCol

local feed = Instance.new("ScrollingFrame")
feed.Size = UDim2.new(1, 0, 0, 270)
feed.Position = UDim2.new(0, 0, 0, 296)
feed.BackgroundColor3 = Color3.fromRGB(22, 25, 32)
feed.BorderSizePixel = 0
feed.ScrollBarThickness = 6
feed.ScrollBarImageColor3 = Color3.fromRGB(90, 100, 115)
feed.CanvasSize = UDim2.new(0, 0, 0, 0)
feed.AutomaticCanvasSize = Enum.AutomaticSize.None
feed.ScrollingEnabled = true
feed.ElasticBehavior = Enum.ElasticBehavior.WhenScrollable
feed.Active = true
feed.Parent = leftCol
local cc6 = Instance.new("UICorner"); cc6.CornerRadius = UDim.new(0, 12); cc6.Parent = feed

local feedLayout = Instance.new("UIListLayout")
feedLayout.Padding = UDim.new(0, 4)
feedLayout.SortOrder = Enum.SortOrder.LayoutOrder
feedLayout.Parent = feed

-- recompute canvas from layout content size (fires every time a row is added)
local function syncFeedCanvas()
    feed.CanvasSize = UDim2.new(0, 0, 0, feedLayout.AbsoluteContentSize.Y + 8)
end
feedLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(syncFeedCanvas)

local feedRows = {}
local function pushFeed(reason, detail)
    local row = Instance.new("TextLabel")
    row.Size = UDim2.new(1, -20, 0, 20)
    row.BackgroundTransparency = 1
    row.Font = Enum.Font.Code
    row.TextSize = 12
    row.TextColor3 = Color3.fromRGB(190, 200, 210)
    row.TextXAlignment = Enum.TextXAlignment.Left
    row.Text = string.format("[%s] %s  %s", os.date("%H:%M:%S"), reason, detail or "")
    row.LayoutOrder = #feedRows + 1
    row.Parent = feed
    row.TextTransparency = 1
    TweenService:Create(row, TweenInfo.new(0.3), {TextTransparency = 0}):Play()

    table.insert(feedRows, row)
    if #feedRows > CFG.maxFeedRows then
        local old = table.remove(feedRows, 1)
        if old and old.Parent then old:Destroy() end
    end
    -- auto-scroll only if user is already at bottom
    local atBottom = (feed.CanvasPosition.Y + feed.AbsoluteSize.Y) >= (feed.CanvasSize.Y.Offset - 24)
    task.defer(function()
        syncFeedCanvas()
        if atBottom then
            feed.CanvasPosition = Vector2.new(0, math.max(0, feed.CanvasSize.Y.Offset - feed.AbsoluteSize.Y))
        end
    end)
end

-- ============ RIGHT COLUMN — SUSPECTS ============
local rightCol = Instance.new("Frame")
rightCol.Size = UDim2.new(0, 348, 0, 560)
rightCol.Position = UDim2.new(1, -372, 0, 112)
rightCol.BackgroundTransparency = 1
rightCol.Parent = main

local suspectsLbl = Instance.new("TextLabel")
suspectsLbl.Size = UDim2.new(1, 0, 0, 22)
suspectsLbl.Position = UDim2.new(0, 0, 0, 0)
suspectsLbl.BackgroundTransparency = 1
suspectsLbl.Font = Enum.Font.GothamBold
suspectsLbl.TextSize = 16
suspectsLbl.TextColor3 = Color3.fromRGB(240, 245, 250)
suspectsLbl.TextXAlignment = Enum.TextXAlignment.Left
suspectsLbl.Text = "TOP SUSPECTS IN SERVER"
suspectsLbl.Parent = rightCol

local suspectsSub = Instance.new("TextLabel")
suspectsSub.Size = UDim2.new(1, 0, 0, 16)
suspectsSub.Position = UDim2.new(0, 0, 0, 24)
suspectsSub.BackgroundTransparency = 1
suspectsSub.Font = Enum.Font.Gotham
suspectsSub.TextSize = 11
suspectsSub.TextColor3 = Color3.fromRGB(130, 140, 155)
suspectsSub.TextXAlignment = Enum.TextXAlignment.Left
suspectsSub.Text = "click a player for stats + spectate"
suspectsSub.Parent = rightCol

local suspectsFrame = Instance.new("ScrollingFrame")
suspectsFrame.Size = UDim2.new(1, 0, 0, 520)
suspectsFrame.Position = UDim2.new(0, 0, 0, 48)
suspectsFrame.BackgroundColor3 = Color3.fromRGB(22, 25, 32)
suspectsFrame.BorderSizePixel = 0
suspectsFrame.ScrollBarThickness = 6
suspectsFrame.ScrollBarImageColor3 = Color3.fromRGB(90, 100, 115)
suspectsFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
suspectsFrame.AutomaticCanvasSize = Enum.AutomaticSize.None
suspectsFrame.ScrollingEnabled = true
suspectsFrame.ElasticBehavior = Enum.ElasticBehavior.WhenScrollable
suspectsFrame.Active = true
suspectsFrame.Parent = rightCol
local cc7 = Instance.new("UICorner"); cc7.CornerRadius = UDim.new(0, 12); cc7.Parent = suspectsFrame

local sLayout = Instance.new("UIListLayout")
sLayout.Padding = UDim.new(0, 6)
sLayout.SortOrder = Enum.SortOrder.LayoutOrder
sLayout.Parent = suspectsFrame

local function syncSuspectsCanvas()
    suspectsFrame.CanvasSize = UDim2.new(0, 0, 0, sLayout.AbsoluteContentSize.Y + 8)
end
sLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(syncSuspectsCanvas)

local suspectRows = {}
local openDetail -- forward declaration

local function getSuspectRow(p)
    local r = suspectRows[p]
    if r then return r end

    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, -16, 0, 68)
    row.BackgroundColor3 = Color3.fromRGB(28, 32, 40)
    row.BorderSizePixel = 0
    row.Active = true
    row.Parent = suspectsFrame
    local rc = Instance.new("UICorner"); rc.CornerRadius = UDim.new(0, 10); rc.Parent = row

    local rank = Instance.new("TextLabel")
    rank.Size = UDim2.new(0, 28, 0, 28)
    rank.Position = UDim2.new(0, 8, 0, 8)
    rank.BackgroundColor3 = Color3.fromRGB(40, 44, 54)
    rank.BorderSizePixel = 0
    rank.Font = Enum.Font.GothamBold
    rank.TextSize = 14
    rank.TextColor3 = Color3.fromRGB(220, 230, 240)
    rank.Text = "–"
    rank.Parent = row
    local rc2 = Instance.new("UICorner"); rc2.CornerRadius = UDim.new(0, 6); rc2.Parent = rank

    local nameLbl = Instance.new("TextLabel")
    nameLbl.Size = UDim2.new(1, -140, 0, 22)
    nameLbl.Position = UDim2.new(0, 44, 0, 6)
    nameLbl.BackgroundTransparency = 1
    nameLbl.Font = Enum.Font.GothamBold
    nameLbl.TextSize = 15
    nameLbl.TextColor3 = Color3.fromRGB(240, 245, 250)
    nameLbl.TextXAlignment = Enum.TextXAlignment.Left
    nameLbl.TextTruncate = Enum.TextTruncate.AtEnd
    nameLbl.Text = p.Name
    nameLbl.Parent = row

    local scoreLbl = Instance.new("TextLabel")
    scoreLbl.Size = UDim2.new(0, 80, 0, 22)
    scoreLbl.Position = UDim2.new(1, -92, 0, 6)
    scoreLbl.BackgroundTransparency = 1
    scoreLbl.Font = Enum.Font.GothamBold
    scoreLbl.TextSize = 15
    scoreLbl.TextColor3 = Color3.fromRGB(240, 180, 80)
    scoreLbl.TextXAlignment = Enum.TextXAlignment.Right
    scoreLbl.Text = "0"
    scoreLbl.Parent = row

    local reasonsLbl = Instance.new("TextLabel")
    reasonsLbl.Size = UDim2.new(1, -52, 0, 26)
    reasonsLbl.Position = UDim2.new(0, 44, 0, 32)
    reasonsLbl.BackgroundTransparency = 1
    reasonsLbl.Font = Enum.Font.Code
    reasonsLbl.TextSize = 12
    reasonsLbl.TextColor3 = Color3.fromRGB(150, 165, 180)
    reasonsLbl.TextXAlignment = Enum.TextXAlignment.Left
    reasonsLbl.TextTruncate = Enum.TextTruncate.AtEnd
    reasonsLbl.Text = "—"
    reasonsLbl.Parent = row

    r = {frame = row, rank = rank, nameLbl = nameLbl, scoreLbl = scoreLbl, reasonsLbl = reasonsLbl, player = p}
    suspectRows[p] = r

    -- CLICK FIX: InputBegan on the row itself, layout-safe
    row.InputBegan:Connect(function(input, processed)
        if processed then return end
        if input.UserInputType == Enum.UserInputType.MouseButton1
        or input.UserInputType == Enum.UserInputType.Touch then
            if openDetail then openDetail(p) end
        end
    end)
    -- hover feedback
    row.MouseEnter:Connect(function()
        TweenService:Create(row, TweenInfo.new(0.15), {BackgroundColor3 = Color3.fromRGB(36, 42, 52)}):Play()
    end)
    row.MouseLeave:Connect(function()
        TweenService:Create(row, TweenInfo.new(0.15), {BackgroundColor3 = Color3.fromRGB(28, 32, 40)}):Play()
    end)

    return r
end

local function refreshSuspects()
    local list = {}
    for p, r in pairs(pScores) do
        if p.Parent and r.score > 0.5 then
            table.insert(list, {player = p, score = r.score, reasons = r.flags})
        end
    end
    table.sort(list, function(a, b) return a.score > b.score end)

    for _, row in pairs(suspectRows) do row.frame.Visible = false end

    local cap = math.min(CFG.maxSuspectRows, #list)
    for i = 1, cap do
        local entry = list[i]
        local row = getSuspectRow(entry.player)
        row.frame.Visible = true
        row.frame.LayoutOrder = i
        row.rank.Text = tostring(i)
        row.nameLbl.Text = entry.player.Name
        row.scoreLbl.Text = string.format("%.0f", entry.score)
        local parts = {}
        for reason, count in pairs(entry.reasons) do
            table.insert(parts, reason .. "x" .. count)
        end
        table.sort(parts)
        row.reasonsLbl.Text = #parts > 0 and table.concat(parts, "  ") or "—"
        local c = entry.score >= 40 and Color3.fromRGB(240, 80, 80)
            or entry.score >= 20 and Color3.fromRGB(240, 180, 80)
            or Color3.fromRGB(120, 200, 240)
        row.scoreLbl.TextColor3 = c
    end
end

task.spawn(function()
    while true do
        task.wait(1.0)
        pcall(refreshSuspects)
    end
end)

-- ============ DETAIL PANEL (slide-in, scrim) ============
local scrim = Instance.new("Frame")
scrim.Size = UDim2.new(1, 0, 1, 0)
scrim.BackgroundColor3 = Color3.fromRGB(0, 0, 0)
scrim.BackgroundTransparency = 0.55
scrim.BorderSizePixel = 0
scrim.Visible = false
scrim.Active = true
scrim.ZIndex = 10
scrim.Parent = screen
scrim.InputBegan:Connect(function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        scrim.Visible = false
        detail.Visible = false
    end
end)

local detail = Instance.new("Frame")
detail.Size = UDim2.new(0, 380, 0, 320)
detail.Position = UDim2.new(0.5, -190, 0.5, -160)
detail.BackgroundColor3 = Color3.fromRGB(24, 27, 34)
detail.BorderSizePixel = 0
detail.Visible = false
detail.Active = true
detail.ZIndex = 11
detail.Parent = screen
local dc = Instance.new("UICorner"); dc.CornerRadius = UDim.new(0, 14); dc.Parent = detail
local dstroke = Instance.new("UIStroke"); dstroke.Color = Color3.fromRGB(90, 100, 115); dstroke.Thickness = 1.5; dstroke.Parent = detail

local detailTitle = Instance.new("TextLabel")
detailTitle.Size = UDim2.new(1, -60, 0, 28)
detailTitle.Position = UDim2.new(0, 16, 0, 14)
detailTitle.BackgroundTransparency = 1
detailTitle.Font = Enum.Font.GothamBold
detailTitle.TextSize = 20
detailTitle.TextColor3 = Color3.fromRGB(240, 245, 250)
detailTitle.TextXAlignment = Enum.TextXAlignment.Left
detailTitle.TextTruncate = Enum.TextTruncate.AtEnd
detailTitle.Text = "player"
detailTitle.ZIndex = 12
detailTitle.Parent = detail

local detailClose = Instance.new("TextButton")
detailClose.Size = UDim2.new(0, 28, 0, 28)
detailClose.Position = UDim2.new(1, -44, 0, 14)
detailClose.BackgroundColor3 = Color3.fromRGB(40, 44, 54)
detailClose.BorderSizePixel = 0
detailClose.Text = "×"
detailClose.Font = Enum.Font.GothamBold
detailClose.TextSize = 18
detailClose.TextColor3 = Color3.fromRGB(200, 210, 220)
detailClose.ZIndex = 12
detailClose.Parent = detail
local dcc = Instance.new("UICorner"); dcc.CornerRadius = UDim.new(0, 8); dcc.Parent = detailClose
detailClose.MouseButton1Click:Connect(function()
    detail.Visible = false
    scrim.Visible = false
end)

local detailStats = Instance.new("TextLabel")
detailStats.Size = UDim2.new(1, -32, 0, 190)
detailStats.Position = UDim2.new(0, 16, 0, 48)
detailStats.BackgroundTransparency = 1
detailStats.Font = Enum.Font.Code
detailStats.TextSize = 13
detailStats.TextColor3 = Color3.fromRGB(200, 210, 220)
detailStats.TextXAlignment = Enum.TextXAlignment.Left
detailStats.TextYAlignment = Enum.TextYAlignment.Top
detailStats.TextWrapped = true
detailStats.Text = "—"
detailStats.ZIndex = 12
detailStats.Parent = detail

local spectateBtn = Instance.new("TextButton")
spectateBtn.Size = UDim2.new(0, 170, 0, 36)
spectateBtn.Position = UDim2.new(0, 16, 1, -52)
spectateBtn.BackgroundColor3 = Color3.fromRGB(50, 120, 180)
spectateBtn.BorderSizePixel = 0
spectateBtn.Font = Enum.Font.GothamBold
spectateBtn.TextSize = 14
spectateBtn.TextColor3 = Color3.fromRGB(240, 245, 250)
spectateBtn.Text = "SPECTATE"
spectateBtn.ZIndex = 12
spectateBtn.Parent = detail
local sbc = Instance.new("UICorner"); sbc.CornerRadius = UDim.new(0, 10); sbc.Parent = spectateBtn

local stopSpecBtn = Instance.new("TextButton")
stopSpecBtn.Size = UDim2.new(0, 170, 0, 36)
stopSpecBtn.Position = UDim2.new(1, -186, 1, -52)
stopSpecBtn.BackgroundColor3 = Color3.fromRGB(90, 60, 60)
stopSpecBtn.BorderSizePixel = 0
stopSpecBtn.Font = Enum.Font.GothamBold
stopSpecBtn.TextSize = 14
stopSpecBtn.TextColor3 = Color3.fromRGB(240, 200, 200)
stopSpecBtn.Text = "STOP"
stopSpecBtn.ZIndex = 12
stopSpecBtn.Parent = detail
local sbc2 = Instance.new("UICorner"); sbc2.CornerRadius = UDim.new(0, 10); sbc2.Parent = stopSpecBtn

local currentDetailPlayer = nil
local specConnection = nil
local specTarget = nil

local function formatFlags(flags)
    local parts = {}
    for reason, count in pairs(flags) do table.insert(parts, string.format("%s x%d", reason, count)) end
    table.sort(parts)
    return #parts > 0 and table.concat(parts, ", ") or "none"
end

local function refreshDetail()
    if not currentDetailPlayer then return end
    local p = currentDetailPlayer
    local r = pScores[p]
    local char = p.Character
    local hum = char and char:FindFirstChildOfClass("Humanoid")
    local root = char and char:FindFirstChild("HumanoidRootPart")

    local lines = {
        "Name: " .. p.Name,
        "Display: " .. (p.DisplayName ~= p.Name and p.DisplayName or "—"),
        "UserID: " .. tostring(p.UserId),
        "Alive: " .. (hum and hum.Health > 0 and string.format("yes (%d hp)", hum.Health) or "no"),
        "WalkSpeed: " .. (hum and string.format("%.1f", hum.WalkSpeed) or "—"),
        "Position: " .. (root and string.format("%.0f, %.0f, %.0f", root.Position.X, root.Position.Y, root.Position.Z) or "—"),
        "",
        "Suspicion: " .. (r and string.format("%.1f", r.score) or "0"),
        "Total flags: " .. (r and tostring(r.totalFlags) or "0"),
        "Breakdown: " .. (r and formatFlags(r.flags) or "none"),
        "First seen: " .. (r and string.format("%.0fs ago", tick() - r.firstSeen) or "—"),
        "Last event: " .. (r and (r.lastEvent or "—") or "—"),
    }
    detailStats.Text = table.concat(lines, "\n")
end

openDetail = function(p)
    currentDetailPlayer = p
    detailTitle.Text = p.Name
    scrim.Visible = true
    detail.Visible = true
    detail.Position = UDim2.new(0.5, -190, 0.5, -140)
    TweenService:Create(detail, TweenInfo.new(0.25, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
        Position = UDim2.new(0.5, -190, 0.5, -160)
    }):Play()
    refreshDetail()
end

task.spawn(function()
    while true do
        task.wait(0.5)
        if detail.Visible then pcall(refreshDetail) end
    end
end)

-- ============ SPECTATE ============
local function stopSpectate()
    if specConnection then specConnection:Disconnect(); specConnection = nil end
    specTarget = nil
    local cam = Workspace.CurrentCamera
    if cam then
        cam.CameraType = Enum.CameraType.Custom
        if player.Character then
            local hum = player.Character:FindFirstChildOfClass("Humanoid")
            if hum then cam.CameraSubject = hum end
        end
    end
end

local function startSpectate(p)
    stopSpectate()
    specTarget = p
    local cam = Workspace.CurrentCamera
    if not cam then return end
    cam.CameraType = Enum.CameraType.Scriptable
    specConnection = RunService.RenderStepped:Connect(function()
        local target = specTarget
        if not target or not target.Parent then return end
        local char = target.Character
        if not char then return end
        local root = char:FindFirstChild("HumanoidRootPart")
        if not root then return end
        local pos = root.Position
        local look = root.CFrame.LookVector
        local camPos = pos + Vector3.new(0, 8, 0) - look * 14
        cam.CFrame = CFrame.new(camPos, pos + Vector3.new(0, 2, 0))
    end)
end

spectateBtn.MouseButton1Click:Connect(function()
    if currentDetailPlayer then startSpectate(currentDetailPlayer) end
end)
stopSpecBtn.MouseButton1Click:Connect(function() stopSpectate() end)

Players.PlayerRemoving:Connect(function(p)
    if specTarget == p then stopSpectate() end
    pScores[p] = nil
    local row = suspectRows[p]
    if row and row.frame then row.frame:Destroy() end
    suspectRows[p] = nil
end)

-- ============ DRAG ============
local dragging, dragStart, startPos
header.InputBegan:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseButton1 then
        dragging = true; dragStart = i.Position; startPos = main.Position
    end
end)
UserInputService.InputChanged:Connect(function(i)
    if dragging and i.UserInputType == Enum.UserInputType.MouseMovement then
        local d = i.Position - dragStart
        main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
    end
end)
UserInputService.InputEnded:Connect(function(i)
    if i.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
end)

-- ============ G TOGGLE ============
local open = true
local function setOpen(v)
    open = v
    if v then
        main.Visible = true
        main.Position = UDim2.new(0.5, -380, 0.5, -420)
        TweenService:Create(main, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
            Position = UDim2.new(0.5, -380, 0.5, -360)
        }):Play()
    else
        TweenService:Create(main, TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
            Position = UDim2.new(0.5, -380, 0.5, -420)
        }):Play()
        task.wait(0.25)
        main.Visible = false
    end
end

UserInputService.InputBegan:Connect(function(input, processed)
    if processed then return end
    if input.KeyCode == Enum.KeyCode.G then setOpen(not open) end
end)

-- intro
main.Position = UDim2.new(0.5, -380, 0.5, -480)
main.BackgroundTransparency = 1
TweenService:Create(main, TweenInfo.new(0.6, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
    Position = UDim2.new(0.5, -380, 0.5, -360),
    BackgroundTransparency = 0,
}):Play()

updateRiskUI()
pushFeed("READY", "v4 online — clicks + feed fixed")

-- expose events
_G.AC_onEvent = function(reason, detailStr)
    pushFeed(reason, detailStr)
    updateRiskUI()
end
_G.AC_onPlayerUpdate = function(_) end