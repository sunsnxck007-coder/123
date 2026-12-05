--[[
    Auto Trade - RECEIVER (สำหรับคนรับของ)
    Game: Steal a Pack Card (ขโมยแพ็คอนิเมะ)
    Usage: รันไฟล์นี้บนไอดี "คนรับ"
]]

if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
    task.wait(0.1)
    LocalPlayer = Players.LocalPlayer
end

local cloneref = cloneref or clonereference or function(inst) return inst end
ReplicatedStorage = cloneref(ReplicatedStorage)

-- Cleanup previous instance if re-executed
if getgenv()._AutoTradeReceiverCleanup then
    pcall(getgenv()._AutoTradeReceiverCleanup)
    getgenv()._AutoTradeReceiverCleanup = nil
end

ReplicatedStorage:WaitForChild("Shared", 30)

local Remotes = require(ReplicatedStorage.Shared.Modules.Remotes)
local TradeConfig = require(ReplicatedStorage.Shared.Configs.TradeConfig)

-- ============================================================================
-- ตั้งค่า — แก้ตรงนี้ที่เดียว (หรือแก้สด ๆ จาก console ก็ได้)
-- ตัวอย่าง: getgenv().AutoTradeConfig.TargetSender = "ชื่อคนส่ง"
-- ============================================================================
local Config = {
    -- true = รับเทรดอัตโนมัติทันทีที่รัน | false = กดสวิตช์ใน UI เอง
    Enabled = false,

    -- รับจากใคร: "" = ทุกคน | ใส่ Username = รับเฉพาะคนนั้น
    TargetSender = "",

    -- ---------- ตัวเลือกเสริม (ปล่อยไว้ได้) ----------
    WaitForSenderReady = true,      -- รอคนส่งกด Ready ก่อน แล้วค่อยกดตาม
    RequireItemsFromSender = false, -- ต้องมีของอย่างน้อย 1 ชิ้นถึงจะกด Ready
    AutoAcceptConfirm = true,       -- กด Accept ในหน้า Confirm อัตโนมัติ
    RejectOtherSenders = false,     -- ปฏิเสธคำขอจากคนที่ไม่ใช่ TargetSender
    NotifyConsole = true,           -- โชว์สถานะในคอนโซลด้วย
}

Config.TargetSender = tostring(Config.TargetSender or "")

getgenv().AutoTradeConfig = Config

local State = {
    InTrade = false,
    Phase = "Idle",
    PartnerName = "-",
    PartnerUserId = nil,
    CompletedTrades = 0,
    TotalReceivedItems = 0,
    LastStatus = "ปิดใช้งาน (Idle)",
    LastActionAt = 0,
    LastTheirItemCount = 0,
}

local Connections = {}

-- ============================================================================
-- UI BOOTSTRAP
-- Fixes: "The current thread cannot access 'Instance' (lacking capability Plugin)"
-- WindUI builds Font objects with Instance.new; on a low thread identity that
-- call is refused. Raise identity -> if the executor refuses, use the built-in
-- fallback UI -> if even that fails, run headless (trade logic keeps working).
-- ============================================================================
local function RaiseThreadIdentity(target)
    target = target or 8
    local current
    pcall(function()
        if type(getthreadidentity) == "function" then
            current = getthreadidentity()
        end
    end)
    if type(current) == "number" and current >= target then
        return true, current
    end

    local attempts = {
        function() setthreadidentity(target) end,
        function() syn.set_thread_identity(target) end,
        function() set_thread_identity(target) end,
        function() setidentity(target) end,
        function() fluxus.setthreadidentity(target) end,
    }
    for _, attempt in ipairs(attempts) do
        if pcall(attempt) then
            pcall(function()
                if type(getthreadidentity) == "function" then
                    current = getthreadidentity()
                end
            end)
            if type(current) ~= "number" or current >= target then
                return true, current
            end
        end
    end
    return false, current
end

-- Identity is per-coroutine on most executors: a task.spawn child starts back
-- at the low identity and its Instance.new calls get refused. Every background
-- task goes through this so the capability list is granted on that coroutine.
local function RunElevated(fn, ...)
    if type(fn) ~= "function" then
        return
    end
    local args = table.pack(...)
    task.spawn(function()
        RaiseThreadIdentity(8)
        local ok, err = pcall(fn, table.unpack(args, 1, args.n))
        if not ok then
            warn("[AutoTrade] task error: " .. tostring(err))
        end
    end)
end

-- ---------------------------------------------------------------------------
-- Fallback UI: same surface the scripts call (Window:Tab, :Paragraph,
-- :Toggle, :Input, :Slider, :Dropdown, :Button), zero external dependencies.
-- ---------------------------------------------------------------------------
local FallbackUI = {}
do
    local BG = Color3.fromRGB(22, 22, 27)
    local CARD = Color3.fromRGB(33, 33, 40)
    local FIELD = Color3.fromRGB(16, 16, 20)
    local TEXT = Color3.fromRGB(238, 238, 244)
    local DIM = Color3.fromRGB(155, 155, 168)
    local ON = Color3.fromRGB(58, 168, 104)
    local OFF = Color3.fromRGB(62, 62, 72)

    local function make(class, props)
        local inst = Instance.new(class)
        local parent
        if props then
            parent = props.Parent
            for key, value in pairs(props) do
                if key ~= "Parent" then
                    inst[key] = value
                end
            end
        end
        if parent then
            inst.Parent = parent
        end
        return inst
    end

    function FallbackUI.CreateWindow(cfg)
        cfg = cfg or {}
        local playerGui = game:GetService("Players").LocalPlayer:WaitForChild("PlayerGui")

        local gui = make("ScreenGui", {
            Name = "AutoTradeUI",
            ResetOnSpawn = false,
            IgnoreGuiInset = true,
            DisplayOrder = 250,
            ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
            Parent = playerGui,
        })

        local root = make("Frame", {
            Name = "Root",
            Size = cfg.Size or UDim2.fromOffset(480, 440),
            Position = UDim2.new(0.5, 0, 0.5, 0),
            AnchorPoint = Vector2.new(0.5, 0.5),
            BackgroundColor3 = BG,
            BorderSizePixel = 0,
            Active = true,
            Parent = gui,
        })
        make("UICorner", { CornerRadius = UDim.new(0, 8), Parent = root })
        make("UIStroke", { Color = Color3.fromRGB(64, 64, 76), Parent = root })

        local title = make("TextLabel", {
            Size = UDim2.new(1, -110, 0, 34),
            Position = UDim2.fromOffset(12, 0),
            BackgroundTransparency = 1,
            Font = Enum.Font.GothamBold,
            TextSize = 15,
            Text = cfg.Title or "Auto Trade",
            TextColor3 = TEXT,
            TextXAlignment = Enum.TextXAlignment.Left,
            TextTruncate = Enum.TextTruncate.AtEnd,
            Parent = root,
        })

        local closeBtn = make("TextButton", {
            Size = UDim2.fromOffset(26, 26),
            Position = UDim2.new(1, -36, 0, 4),
            BackgroundColor3 = Color3.fromRGB(52, 52, 62),
            Font = Enum.Font.GothamBold,
            Text = "X",
            TextSize = 13,
            TextColor3 = TEXT,
            AutoButtonColor = true,
            Parent = root,
        })
        make("UICorner", { CornerRadius = UDim.new(0, 6), Parent = closeBtn })
        closeBtn.MouseButton1Click:Connect(function()
            gui:Destroy()
        end)

        local scroll = make("ScrollingFrame", {
            Size = UDim2.new(1, -16, 1, -46),
            Position = UDim2.fromOffset(8, 38),
            BackgroundTransparency = 1,
            BorderSizePixel = 0,
            ScrollBarThickness = 4,
            CanvasSize = UDim2.new(0, 0, 0, 0),
            Parent = root,
        })
        local list = make("UIListLayout", {
            Padding = UDim.new(0, 6),
            SortOrder = Enum.SortOrder.LayoutOrder,
            Parent = scroll,
        })
        list:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(function()
            scroll.CanvasSize = UDim2.new(0, 0, 0, list.AbsoluteContentSize.Y + 10)
        end)

        do -- drag by title bar
            local dragging, dragStart, startPos = false, nil, nil
            title.InputBegan:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1
                    or input.UserInputType == Enum.UserInputType.Touch then
                    dragging = true
                    dragStart = input.Position
                    startPos = root.Position
                end
            end)
            title.InputEnded:Connect(function(input)
                if input.UserInputType == Enum.UserInputType.MouseButton1
                    or input.UserInputType == Enum.UserInputType.Touch then
                    dragging = false
                end
            end)
            title.InputChanged:Connect(function(input)
                if not dragging then return end
                if input.UserInputType ~= Enum.UserInputType.MouseMovement
                    and input.UserInputType ~= Enum.UserInputType.Touch then return end
                local delta = input.Position - dragStart
                root.Position = UDim2.new(
                    startPos.X.Scale, startPos.X.Offset + delta.X,
                    startPos.Y.Scale, startPos.Y.Offset + delta.Y
                )
            end)
        end

        local window = {}
        function window:Destroy() gui:Destroy() end
        window.Close = window.Destroy

        local function card(height, order)
            local frame = make("Frame", {
                Size = UDim2.new(1, 0, 0, height),
                BackgroundColor3 = CARD,
                BorderSizePixel = 0,
                LayoutOrder = order,
                Parent = scroll,
            })
            make("UICorner", { CornerRadius = UDim.new(0, 6), Parent = frame })
            return frame
        end

        local function label(parent, text, y, w, bold, color)
            return make("TextLabel", {
                Size = UDim2.new(1, w or -16, 0, 16),
                Position = UDim2.fromOffset(8, y),
                BackgroundTransparency = 1,
                Font = bold and Enum.Font.GothamBold or Enum.Font.Gotham,
                TextSize = 12,
                Text = text or "",
                TextColor3 = color or (bold and TEXT or DIM),
                TextXAlignment = Enum.TextXAlignment.Left,
                TextTruncate = Enum.TextTruncate.AtEnd,
                Parent = parent,
            })
        end

        function window:Tab()
            local tab = {}
            local order = 0
            local function nextOrder()
                order = order + 1
                return order
            end

            function tab:Paragraph(opt)
                opt = opt or {}
                local frame = card(58, nextOrder())
                local head = label(frame, opt.Title or "", 4, -16, true)
                local body = make("TextLabel", {
                    Size = UDim2.new(1, -16, 0, 32),
                    Position = UDim2.fromOffset(8, 21),
                    BackgroundTransparency = 1,
                    Font = Enum.Font.Gotham,
                    TextSize = 11,
                    Text = opt.Desc or "",
                    TextColor3 = DIM,
                    TextXAlignment = Enum.TextXAlignment.Left,
                    TextYAlignment = Enum.TextYAlignment.Top,
                    TextWrapped = true,
                    Parent = frame,
                })
                local obj = {}
                function obj:SetTitle(value) head.Text = tostring(value) end
                function obj:SetDesc(value) body.Text = tostring(value) end
                return obj
            end

            function tab:Input(opt)
                opt = opt or {}
                local frame = card(54, nextOrder())
                label(frame, opt.Title or "", 4, -16, true)
                local box = make("TextBox", {
                    Size = UDim2.new(1, -16, 0, 24),
                    Position = UDim2.fromOffset(8, 24),
                    BackgroundColor3 = FIELD,
                    Font = Enum.Font.Gotham,
                    TextSize = 12,
                    Text = tostring(opt.Value or ""),
                    PlaceholderText = opt.Placeholder or "",
                    PlaceholderColor3 = Color3.fromRGB(118, 118, 130),
                    TextColor3 = TEXT,
                    TextXAlignment = Enum.TextXAlignment.Left,
                    ClearTextOnFocus = false,
                    Parent = frame,
                })
                make("UICorner", { CornerRadius = UDim.new(0, 4), Parent = box })
                make("UIPadding", { PaddingLeft = UDim.new(0, 6), Parent = box })
                box.FocusLost:Connect(function()
                    if opt.Callback then
                        RunElevated(opt.Callback, box.Text)
                    end
                end)
                return {
                    Set = function(_, value) box.Text = tostring(value or "") end,
                }
            end

            function tab:Toggle(opt)
                opt = opt or {}
                local enabled = opt.Value == true
                local frame = card(44, nextOrder())
                label(frame, opt.Title or "", 6, -76, true)
                if opt.Desc then
                    label(frame, opt.Desc, 22, -76, false)
                end
                local btn = make("TextButton", {
                    Size = UDim2.fromOffset(52, 22),
                    Position = UDim2.new(1, -60, 0, 11),
                    BackgroundColor3 = enabled and ON or OFF,
                    Font = Enum.Font.GothamBold,
                    Text = enabled and "ON" or "OFF",
                    TextSize = 12,
                    TextColor3 = TEXT,
                    AutoButtonColor = true,
                    Parent = frame,
                })
                make("UICorner", { CornerRadius = UDim.new(0, 4), Parent = btn })
                btn.MouseButton1Click:Connect(function()
                    enabled = not enabled
                    btn.Text = enabled and "ON" or "OFF"
                    btn.BackgroundColor3 = enabled and ON or OFF
                    if opt.Callback then
                        RunElevated(opt.Callback, enabled)
                    end
                end)
                return {
                    Set = function(_, value)
                        enabled = value == true
                        btn.Text = enabled and "ON" or "OFF"
                        btn.BackgroundColor3 = enabled and ON or OFF
                    end,
                }
            end

            function tab:Slider(opt)
                opt = opt or {}
                local spec = opt.Value or {}
                local minValue = tonumber(spec.Min) or 0
                local maxValue = tonumber(spec.Max) or 100
                local step = tonumber(opt.Step) or 1
                local current = math.clamp(tonumber(spec.Default) or minValue, minValue, maxValue)

                local frame = card(54, nextOrder())
                label(frame, opt.Title or "", 4, -16, true)

                local function emit()
                    if opt.Callback then
                        RunElevated(opt.Callback, current)
                    end
                end

                local valueLabel = make("TextLabel", {
                    Size = UDim2.fromOffset(56, 24),
                    Position = UDim2.new(1, -64, 0, 22),
                    BackgroundColor3 = FIELD,
                    Font = Enum.Font.GothamBold,
                    TextSize = 12,
                    Text = tostring(current),
                    TextColor3 = TEXT,
                    Parent = frame,
                })
                make("UICorner", { CornerRadius = UDim.new(0, 4), Parent = valueLabel })

                local function nudge(dir)
                    current = math.clamp(current + step * dir, minValue, maxValue)
                    valueLabel.Text = tostring(current)
                    emit()
                end

                local minus = make("TextButton", {
                    Size = UDim2.fromOffset(30, 24),
                    Position = UDim2.fromOffset(8, 22),
                    BackgroundColor3 = OFF,
                    Font = Enum.Font.GothamBold,
                    Text = "-",
                    TextSize = 14,
                    TextColor3 = TEXT,
                    Parent = frame,
                })
                make("UICorner", { CornerRadius = UDim.new(0, 4), Parent = minus })
                minus.MouseButton1Click:Connect(function()
                    nudge(-1)
                end)

                local plus = make("TextButton", {
                    Size = UDim2.fromOffset(30, 24),
                    Position = UDim2.fromOffset(42, 22),
                    BackgroundColor3 = OFF,
                    Font = Enum.Font.GothamBold,
                    Text = "+",
                    TextSize = 14,
                    TextColor3 = TEXT,
                    Parent = frame,
                })
                make("UICorner", { CornerRadius = UDim.new(0, 4), Parent = plus })
                plus.MouseButton1Click:Connect(function()
                    nudge(1)
                end)

                return {
                    Get = function() return current end,
                }
            end

            function tab:Dropdown(opt)
                opt = opt or {}
                local values = type(opt.Values) == "table" and opt.Values or {}
                local index = 1
                if opt.Value ~= nil then
                    for i, value in ipairs(values) do
                        if value == opt.Value then
                            index = i
                            break
                        end
                    end
                end

                local frame = card(54, nextOrder())
                local head = label(frame, opt.Title or "", 4, -16, true)
                if opt.Desc then
                    head.Size = UDim2.new(1, -16, 0, 14)
                    label(frame, opt.Desc, 32, -16, false)
                end

                local btn = make("TextButton", {
                    Size = UDim2.new(1, -16, 0, 24),
                    Position = UDim2.fromOffset(8, 22),
                    BackgroundColor3 = FIELD,
                    Font = Enum.Font.Gotham,
                    Text = values[index] ~= nil and tostring(values[index]) or "-",
                    TextSize = 12,
                    TextColor3 = TEXT,
                    TextTruncate = Enum.TextTruncate.AtEnd,
                    TextXAlignment = Enum.TextXAlignment.Left,
                    AutoButtonColor = true,
                    Parent = frame,
                })
                make("UICorner", { CornerRadius = UDim.new(0, 4), Parent = btn })
                make("UIPadding", { PaddingLeft = UDim.new(0, 6), Parent = btn })

                btn.MouseButton1Click:Connect(function()
                    if #values == 0 then return end
                    index = (index % #values) + 1
                    btn.Text = tostring(values[index])
                    if opt.Callback then
                        RunElevated(opt.Callback, values[index])
                    end
                end)

                local obj = {}
                function obj:Refresh(newValues)
                    if type(newValues) == "table" and #newValues > 0 then
                        values = newValues
                        index = math.clamp(index, 1, #values)
                        btn.Text = tostring(values[index])
                    end
                end
                return obj
            end

            function tab:Button(opt)
                opt = opt or {}
                local frame = card(40, nextOrder())
                local btn = make("TextButton", {
                    Size = UDim2.new(1, -16, 0, 28),
                    Position = UDim2.fromOffset(8, 6),
                    BackgroundColor3 = OFF,
                    Font = Enum.Font.GothamBold,
                    Text = opt.Title or "Button",
                    TextSize = 12,
                    TextColor3 = TEXT,
                    AutoButtonColor = true,
                    Parent = frame,
                })
                make("UICorner", { CornerRadius = UDim.new(0, 4), Parent = btn })
                btn.MouseButton1Click:Connect(function()
                    if opt.Callback then
                        RunElevated(opt.Callback)
                    end
                end)
                return {}
            end

            return tab
        end

        return window
    end
end

local function LoadWindUI()
    local rs = game:GetService("ReplicatedStorage")
    local gameCopy = rs:FindFirstChild("WindUI")
    if gameCopy then
        local init = gameCopy:FindFirstChild("Init") or gameCopy
        local okCopy, modCopy = pcall(require, init)
        if okCopy and type(modCopy) == "table" and type(modCopy.CreateWindow) == "function" then
            return modCopy, "game"
        end
    end

    local okDev, modDev = pcall(function()
        return require("./src/Init")
    end)
    if okDev and type(modDev) == "table" and type(modDev.CreateWindow) == "function" then
        return modDev, "dev"
    end

    local chunk = loadstring(game:HttpGet("https://raw.githubusercontent.com/Footagesus/WindUI/main/dist/main.lua"))
    if not chunk then
        error("loadstring returned nil")
    end
    local modRemote = chunk()
    if type(modRemote) ~= "table" or type(modRemote.CreateWindow) ~= "function" then
        error("WindUI module did not expose CreateWindow")
    end
    return modRemote, "remote"
end

local function MakeNullUI()
    local noop = function() end
    local element = setmetatable({}, { __index = function() return noop end })
    local tab = {}
    for _, name in ipairs({ "Paragraph", "Input", "Toggle", "Slider", "Dropdown", "Button" }) do
        tab[name] = function() return element end
    end
    local window = {}
    window.Tab = function() return tab end
    window.Destroy = noop
    window.Close = noop
    return window
end

-- ============================================================================
-- BUILD UI
-- WindUI is opt-in only: getgenv().AUTOTRADE_USE_WINDUI = true
-- Its renderer builds Font/TextLabel objects from its own coroutines, which
-- start at the executor's low identity -> "cannot access 'Instance'". The
-- built-in UI is constructed once, here, after the identity raise.
-- ============================================================================
local Window, MainTab, StatusParagraph, UIBackend
do
    RaiseThreadIdentity(8)

    local built = false

    if getgenv().AUTOTRADE_USE_WINDUI == true then
        local okWind, windErr = pcall(function()
            local WindUI, sourceName = LoadWindUI()
            RaiseThreadIdentity(8)
            Window = WindUI:CreateWindow({
                Title = "Auto Trade [RECEIVER]",
                Icon = "package-check",
                Author = "คนรับของ • Steal a Pack Card",
                Size = UDim2.fromOffset(480, 400),
                Theme = "Dark",
            })
            MainTab = Window:Tab({
                Title = "Receiver",
                Icon = "inbox",
            })
            StatusParagraph = MainTab:Paragraph({
                Title = "สถานะ: ปิดใช้งาน (Idle)",
                Desc = "เทรดสำเร็จ: 0 ครั้ง | รับของทั้งหมด: 0 ชิ้น",
            })
            UIBackend = "WindUI(" .. tostring(sourceName) .. ")"
            built = true
        end)
        if not built then
            warn("[AutoTrade] WindUI failed: " .. tostring(windErr) .. " - switching to built-in UI")
        end
    end

    if not built then
        local okFallback, fbErr = pcall(function()
            Window = FallbackUI.CreateWindow({
                Title = "Auto Trade [RECEIVER]",
                Size = UDim2.fromOffset(480, 400),
            })
            MainTab = Window:Tab()
            StatusParagraph = MainTab:Paragraph({
                Title = "สถานะ: ปิดใช้งาน (Idle)",
                Desc = "เทรดสำเร็จ: 0 ครั้ง | รับของทั้งหมด: 0 ชิ้น",
            })
            UIBackend = "builtin"
            built = Window ~= nil
        end)
        if not built then
            warn("[AutoTrade] built-in UI failed: " .. tostring(fbErr) .. " - running headless")
        end
    end

    if not built then
        Window = MakeNullUI()
        MainTab = Window:Tab()
        StatusParagraph = MainTab:Paragraph()
        UIBackend = "headless"
    end
end

print("[AutoTrade][RECEIVER] UI backend: " .. tostring(UIBackend))

local lastPrintedStatus
local function UpdateStatusUI(text)
    if text then
        State.LastStatus = text
    end
    RaiseThreadIdentity(8) -- UI objects are only touched from elevated threads
    if UIBackend == "headless" or Config.NotifyConsole == true then
        if lastPrintedStatus ~= State.LastStatus then
            lastPrintedStatus = State.LastStatus
            print("[AutoTrade] " .. tostring(State.LastStatus))
        end
    end
    pcall(function()
        StatusParagraph:SetTitle("สถานะ: " .. tostring(State.LastStatus))
        StatusParagraph:SetDesc(string.format(
            "คู่เทรด: %s | Phase: %s\nเทรดสำเร็จ: %d ครั้ง | รับของทั้งหมด: %d ชิ้น",
            tostring(State.PartnerName or "-"),
            tostring(State.Phase or "Idle"),
            State.CompletedTrades,
            State.TotalReceivedItems
        ))
    end)
end

-- ============================================================================
-- HELPER FUNCTIONS
-- ============================================================================
local function IsAllowedSender(userId, name)
    local filter = tostring(Config.TargetSender or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if filter == "" then
        return true
    end
    local lowerFilter = string.lower(filter)
    if string.lower(tostring(name or "")) == lowerFilter then
        return true
    end
    local plr = Players:GetPlayerByUserId(userId)
    if plr and (string.lower(plr.Name) == lowerFilter or string.lower(plr.DisplayName) == lowerFilter) then
        return true
    end
    if tonumber(filter) and tonumber(filter) == userId then
        return true
    end
    return false
end

local function SafeTradeInvoke(action, arg)
    local ok, res = pcall(function()
        if arg ~= nil then
            return Remotes.Get(TradeConfig.Remote, action):Invoke(arg)
        else
            return Remotes.Get(TradeConfig.Remote, action):Invoke()
        end
    end)
    return ok, res
end

local function HandleTradeState(tradeState)
    if type(tradeState) ~= "table" then return end

    State.InTrade = true
    State.Phase = tostring(tradeState.Phase or "Unknown")
    if type(tradeState.Them) == "table" then
        State.PartnerName = tostring(tradeState.Them.Name or "-")
        State.PartnerUserId = tradeState.Them.UserId
        if type(tradeState.Them.Items) == "table" then
            State.LastTheirItemCount = #tradeState.Them.Items
        end
    end

    if not Config.Enabled then
        UpdateStatusUI("อยู่ในเทรด (Auto ปิดอยู่)")
        return
    end

    local you = tradeState.You or {}
    local them = tradeState.Them or {}
    local theirItems = type(them.Items) == "table" and them.Items or {}

    if State.Phase == "Offer" then
        UpdateStatusUI(string.format("กำลังรอคนส่ง (%d ชิ้น)...", #theirItems))

        if not you.Ready then
            if Config.RequireItemsFromSender and #theirItems == 0 then
                UpdateStatusUI("รอคนส่งใส่ของ...")
                return
            end
            if Config.WaitForSenderReady and not them.Ready then
                UpdateStatusUI(string.format("รอ %s กด Ready (%d ชิ้น)...", State.PartnerName, #theirItems))
                return
            end

            if os.clock() - State.LastActionAt >= 0.35 then
                State.LastActionAt = os.clock()
                RunElevated(function()
                    task.wait(0.15)
                    local ok, res = SafeTradeInvoke("Ready", true)
                    if ok and type(res) == "table" and res.Success then
                        UpdateStatusUI("กด Ready แล้ว รอ Confirm...")
                    end
                end)
            end
        else
            UpdateStatusUI("กด Ready แล้ว รออีกฝั่ง...")
        end

    elseif State.Phase == "Confirm" then
        if Config.AutoAcceptConfirm and not you.Accepted then
            if os.clock() - State.LastActionAt >= 0.35 then
                State.LastActionAt = os.clock()
                RunElevated(function()
                    task.wait(0.15)
                    local ok, res = SafeTradeInvoke("Accept")
                    if ok and type(res) == "table" and res.Success then
                        UpdateStatusUI("กด Accept แล้ว รอนับถอยหลัง...")
                    end
                end)
            end
        else
            UpdateStatusUI("รออีกฝั่งกด Accept...")
        end

    elseif State.Phase == "Countdown" or State.Phase == "Swapping" then
        UpdateStatusUI("กำลังแลกเปลี่ยนของ (" .. State.Phase .. ")...")
    end
end

-- ============================================================================
-- REMOTE LISTENERS
-- ============================================================================
table.insert(Connections, Remotes.Get(TradeConfig.Remote, "Incoming"):Connect(function(payload)
    if not Config.Enabled then return end
    if type(payload) ~= "table" or type(payload.UserId) ~= "number" or payload.Gone then return end

    if not IsAllowedSender(payload.UserId, payload.Name) then
        if Config.RejectOtherSenders then
            UpdateStatusUI("ปฏิเสธคำขอจาก " .. tostring(payload.Name) .. " (ไม่ตรงกับ Target)")
            RunElevated(function()
                SafeTradeInvoke("Respond", {
                    From = payload.UserId,
                    Accept = false,
                })
            end)
        else
            UpdateStatusUI("ข้ามคำขอจาก " .. tostring(payload.Name) .. " (ไม่ตรงกับ Target)")
        end
        return
    end

    UpdateStatusUI("กำลังรับคำขอเทรดจาก " .. tostring(payload.Name) .. "...")
    RunElevated(function()
        task.wait(0.15)
        local ok, res = SafeTradeInvoke("Respond", {
            From = payload.UserId,
            Accept = true,
        })
        if ok and type(res) == "table" and res.Success then
            UpdateStatusUI("เปิดหน้าเทรดกับ " .. tostring(payload.Name) .. " แล้ว")
        else
            local msg = (type(res) == "table" and res.Message) or "Failed"
            UpdateStatusUI("รับคำขอไม่สำเร็จ: " .. tostring(msg))
        end
    end)
end))

table.insert(Connections, Remotes.Get(TradeConfig.Remote, "State"):Connect(function(tradeState)
    HandleTradeState(tradeState)
end))

table.insert(Connections, Remotes.Get(TradeConfig.Remote, "Closed"):Connect(function(info)
    local reason = type(info) == "table" and tostring(info.Reason or "") or ""
    if reason == "Completed" then
        State.CompletedTrades = State.CompletedTrades + 1
        State.TotalReceivedItems = State.TotalReceivedItems + (State.LastTheirItemCount or 0)
        UpdateStatusUI("เทรดสำเร็จ! รอรับรอบถัดไป...")
    else
        UpdateStatusUI("เทรดถูกปิด (" .. (reason ~= "" and reason or "Cancelled") .. ") รอคำขอใหม่...")
    end
    State.InTrade = false
    State.Phase = "Idle"
    State.PartnerName = "-"
    State.PartnerUserId = nil
    State.LastTheirItemCount = 0
end))

-- ============================================================================
-- UI CONTROLS
-- ============================================================================
MainTab:Toggle({
    Title = "Auto Receive Trade (เปิดรับเทรดอัตโนมัติ)",
    Desc = "รับคำขอเทรด กด Ready และกด Accept ให้อัตโนมัติ",
    Value = Config.Enabled,
    Callback = function(val)
        Config.Enabled = val
        UpdateStatusUI(val and "กำลังรอคำขอเทรด..." or "ปิดใช้งาน (Idle)")
    end,
})

MainTab:Input({
    Title = "ชื่อคนส่ง (Target Sender)",
    Desc = "ใส่ Username ของคนที่จะส่งของให้ (เว้นว่างไว้ = รับจากทุกคน)",
    Placeholder = "เว้นว่าง = รับทุกคน",
    Value = Config.TargetSender,
    Callback = function(val)
        Config.TargetSender = tostring(val or "")
    end,
})

MainTab:Toggle({
    Title = "รอคนส่งกด Ready ก่อน (Wait For Sender Ready)",
    Desc = "รอให้ฝั่งคนส่งใส่ของและกด Ready ก่อน แล้วค่อยกด Ready ตาม",
    Value = Config.WaitForSenderReady,
    Callback = function(val)
        Config.WaitForSenderReady = val
    end,
})

MainTab:Toggle({
    Title = "ต้องมีของอย่างน้อย 1 ชิ้น (Require Sender Items)",
    Desc = "จะกด Ready ต่อเมื่อฝั่งคนส่งใส่ของมาอย่างน้อย 1 ชิ้น",
    Value = Config.RequireItemsFromSender,
    Callback = function(val)
        Config.RequireItemsFromSender = val
    end,
})

MainTab:Toggle({
    Title = "กด Accept อัตโนมัติ (Auto Confirm Accept)",
    Desc = "กดปุ่ม Accept ในขั้นตอน Confirm ให้อัตโนมัติ",
    Value = Config.AutoAcceptConfirm,
    Callback = function(val)
        Config.AutoAcceptConfirm = val
    end,
})

MainTab:Button({
    Title = "ยกเลิกเทรดปัจจุบัน (Cancel Current Trade)",
    Desc = "กดยกเลิกเทรดที่กำลังเปิดอยู่ทันที",
    Callback = function()
        RunElevated(function()
            SafeTradeInvoke("Cancel")
        end)
    end,
})

getgenv()._AutoTradeReceiverCleanup = function()
    Config.Enabled = false
    for _, conn in ipairs(Connections) do
        pcall(function() conn:Disconnect() end)
    end
    table.clear(Connections)
    pcall(function()
        if Window and Window.Destroy then
            Window:Destroy()
        elseif Window and Window.Close then
            Window:Close()
        end
    end)
end

UpdateStatusUI("พร้อมใช้งาน (รอเปิดสวิตช์)")
