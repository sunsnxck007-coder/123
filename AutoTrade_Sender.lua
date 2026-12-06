--[[
    Auto Trade - SENDER (สำหรับคนเทรดของให้ / คนส่ง)
    Game: Steal a Pack Card (ขโมยแพ็คอนิเมะ)
    Usage: รันไฟล์นี้บนไอดี "คนส่งของ"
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
if getgenv()._AutoTradeSenderCleanup then
    pcall(getgenv()._AutoTradeSenderCleanup)
    getgenv()._AutoTradeSenderCleanup = nil
end

ReplicatedStorage:WaitForChild("Shared", 30)

local Remotes = require(ReplicatedStorage.Shared.Modules.Remotes)
local TradeConfig = require(ReplicatedStorage.Shared.Configs.TradeConfig)
local PlayerData = require(ReplicatedStorage.Shared.Modules.DataReceiver.PlayerData)
local PacksConfig = require(ReplicatedStorage.Shared.Configs.PacksConfig)

local SellUtil = nil
pcall(function()
    SellUtil = require(ReplicatedStorage.Shared.Utilities.SellUtil)
end)

-- ============================================================================
-- ตั้งค่า — แก้ตรงนี้ที่เดียว (หรือแก้สด ๆ จาก console ก็ได้)
-- ตัวอย่าง: getgenv().AutoTradeConfig.TargetReceiver = "ชื่อคนรับ"
-- ============================================================================
local Config = {
    -- ต้องตั้ง: Username ของคนรับ
    TargetReceiver = "",

    -- true = เริ่มส่งของทันทีที่รัน | false = กดสวิตช์ใน UI เอง
    Enabled = false,

    -- ส่งอะไร: ใส่ได้ทั้งหมวดเดียว และหลายหมวดพร้อมกัน
    -- ตัวอย่าง: Category = "All"   |   Category = { "Items", "Gears", "Mounts", "Pets" }
    -- หมวดที่มี: Units | Packs | Items | Gears | Coaches | Mounts | Pets
    Category = { "Items", "Gears", "Mounts", "Pets" },

    -- จำนวนสูงสุดต่อรอบเทรด (1-25)
    MaxPerTrade = 25,

    -- ---------- ตัวเลือกเสริม (ปล่อยไว้ได้) ----------
    NameFilter = "",           -- กรองชื่อ เช่น "luffy" ("" = ไม่กรอง)
    RarityFilter = "All",      -- All | Secret | Mythic | Legendary ...
    SkipLocked = true,         -- ข้ามของที่ล็อกไว้
    StopWhenEmpty = true,      -- ส่งหมดแล้วหยุดเอง
    RequestInterval = 1.5,     -- วินาที: เว้นจังหวะก่อนยิงคำขอใหม่
    RetryInterval = 2.5,       -- วินาที: รอก่อนลองใหม่เมื่อพลาด
    NotifyConsole = true,      -- โชว์สถานะในคอนโซลด้วย
}

-- ปรับค่าให้ปลอดภัย ไม่ต้องกลัวใส่ผิด
Config.MaxPerTrade = math.clamp(math.floor(tonumber(Config.MaxPerTrade) or 25), 1, math.min(25, TradeConfig.MaxItems or 25))
Config.Category = (type(Config.Category) == "table" or type(Config.Category) == "string") and Config.Category or "All"
Config.NameFilter = tostring(Config.NameFilter or "")
Config.RarityFilter = tostring(Config.RarityFilter or "All")
Config.RequestInterval = math.max(tonumber(Config.RequestInterval) or 1.5, 0.5)
Config.RetryInterval = math.max(tonumber(Config.RetryInterval) or 2.5, 0.5)

getgenv().AutoTradeConfig = Config

local State = {
    Running = true,
    InTrade = false,
    Phase = "Idle",
    SentTrades = 0,
    SentItems = 0,
    LastRequestAt = 0,
    LastActionAt = 0,
    NextRetryAt = 0,
    PendingOfferCount = 0,
    OfferSentThisTrade = false,
    LastStatus = "ปิดใช้งาน (Idle)",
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
                Title = "Auto Trade [SENDER]",
                Icon = "send",
                Author = "คนเทรดของให้ • Steal a Pack Card",
                Size = UDim2.fromOffset(500, 470),
                Theme = "Dark",
            })
            MainTab = Window:Tab({
                Title = "Sender",
                Icon = "package",
            })
            StatusParagraph = MainTab:Paragraph({
                Title = "สถานะ: ปิดใช้งาน (Idle)",
                Desc = "กำลังตรวจสอบกระเป๋า...",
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
                Title = "Auto Trade [SENDER]",
                Size = UDim2.fromOffset(500, 470),
            })
            MainTab = Window:Tab()
            StatusParagraph = MainTab:Paragraph({
                Title = "สถานะ: ปิดใช้งาน (Idle)",
                Desc = "กำลังตรวจสอบกระเป๋า...",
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

print("[AutoTrade][SENDER] UI backend: " .. tostring(UIBackend))

-- ============================================================================
-- INVENTORY & TARGET HELPERS
-- ============================================================================
local function GetItemCategory(item)
    if SellUtil and SellUtil.GetCategory then
        local ok, cat = pcall(SellUtil.GetCategory, item)
        if ok and type(cat) == "string" and cat ~= "" then
            return cat
        end
    end
    if type(item.Kind) == "string" and item.Kind ~= "" then
        return item.Kind
    end
    if PacksConfig and PacksConfig.IsCharacter and PacksConfig.IsCharacter(item) then
        return "Units"
    end
    return "Packs"
end

local function GetItemDisplayName(item)
    return tostring(item.CharacterName or item.PackName or item.Name or item.CosmeticId or item.Id or "")
end

-- หมวดหมู่: รองรับทั้ง string เดียว และ list หลายหมวดพร้อมกัน
local function BuildCategorySet(filter)
    local set = {}

    local function add(value)
        local key = string.lower(tostring(value or "")):gsub("^%s+", ""):gsub("%s+$", "")
        if key ~= "" then
            set[key] = true
        end
    end

    if type(filter) == "table" then
        for _, value in ipairs(filter) do
            add(value)
        end
    else
        add(filter)
    end

    if next(set) == nil then
        set.all = true
    end
    return set
end

-- เทียบชื่อหมวดแบบใจดี: "Mount" ตรงกับ "Mounts", "Item" ตรงกับ "Items"
local function CategoryMatches(category, set)
    if set.all then
        return true
    end

    local name = string.lower(tostring(category or ""))
    if name == "" then
        return false
    end
    if set[name] then
        return true
    end

    for key in pairs(set) do
        local singular = key:gsub("s$", "")
        if name == key or name:sub(1, #key) == key then
            return true
        end
        if singular ~= "" and (name == singular or name:sub(1, #singular) == singular) then
            return true
        end
    end
    return false
end

local function GetMatchingBackpackIds(limit)
    local inv = PlayerData and PlayerData.Get and PlayerData.Get("Inventory")
    local backpack = inv and inv.Packs and inv.Packs.Backpack
    if type(backpack) ~= "table" then
        return {}, 0
    end

    local categorySet = BuildCategorySet(Config.Category)
    local nameFilter = string.lower(tostring(Config.NameFilter or ""):gsub("^%s+", ""):gsub("%s+$", ""))
    local rarityFilter = string.lower(tostring(Config.RarityFilter or "All"):gsub("^%s+", ""):gsub("%s+$", ""))

    local allMatched = {}
    for _, item in pairs(backpack) do
        if type(item) == "table" and type(item.Id) == "string" then
            local locked = item.Locked == true
            if not (Config.SkipLocked and locked) then
                local cat = GetItemCategory(item)
                local catOk = CategoryMatches(cat, categorySet)
                local rarityOk = (rarityFilter == "all") or (string.lower(tostring(item.Rarity or "")) == rarityFilter)
                local nameOk = true
                if nameFilter ~= "" then
                    local disp = string.lower(GetItemDisplayName(item))
                    nameOk = string.find(disp, nameFilter, 1, true) ~= nil
                end

                if catOk and rarityOk and nameOk then
                    table.insert(allMatched, item.Id)
                end
            end
        end
    end

    table.sort(allMatched)

    local maxTake = math.min(limit or Config.MaxPerTrade or 25, TradeConfig.MaxItems or 25)
    local batch = {}
    for i = 1, math.min(#allMatched, maxTake) do
        table.insert(batch, allMatched[i])
    end

    return batch, #allMatched
end

local function FindTargetPlayer()
    local target = tostring(Config.TargetReceiver or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if target == "" then return nil end

    local lowerTarget = string.lower(target)
    local numId = tonumber(target)

    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            if string.lower(plr.Name) == lowerTarget or string.lower(plr.DisplayName) == lowerTarget then
                return plr
            end
            if numId and plr.UserId == numId then
                return plr
            end
        end
    end
    return nil
end

local lastPrintedStatus
local function UpdateStatusUI(text)
    if text then
        State.LastStatus = text
    end
    RaiseThreadIdentity(8) -- UI objects are only touched from elevated threads
    local _, totalLeft = GetMatchingBackpackIds(Config.MaxPerTrade)
    if UIBackend == "headless" or Config.NotifyConsole == true then
        if lastPrintedStatus ~= State.LastStatus then
            lastPrintedStatus = State.LastStatus
            print("[AutoTrade] " .. tostring(State.LastStatus))
        end
    end
    pcall(function()
        StatusParagraph:SetTitle("สถานะ: " .. tostring(State.LastStatus))
        StatusParagraph:SetDesc(string.format(
            "ผู้รับ: %s | Phase: %s\nของที่ตรงเงื่อนไขในกระเป๋า: %d ชิ้น | เทรดสำเร็จ: %d ครั้ง (ส่งแล้ว %d ชิ้น)",
            Config.TargetReceiver ~= "" and Config.TargetReceiver or "-",
            tostring(State.Phase or "Idle"),
            totalLeft,
            State.SentTrades,
            State.SentItems
        ))
    end)
end

-- ---------------------------------------------------------------------------
-- DEBUG: เรียกในคอนโซลเพื่อดูว่ากระเป๋ามีหมวดอะไรบ้าง และกรองแล้วเหลือกี่ชิ้น
--   getgenv().AutoTradeDebug()
-- ---------------------------------------------------------------------------
getgenv().AutoTradeDebug = function()
    local inv = PlayerData and PlayerData.Get and PlayerData.Get("Inventory")
    local backpack = inv and inv.Packs and inv.Packs.Backpack
    if type(backpack) ~= "table" then
        print("[AutoTrade] ยังอ่านกระเป๋าไม่ได้ (รอโหลดสักครู่แล้วลองใหม่)")
        return
    end

    local counts, total = {}, 0
    for _, item in pairs(backpack) do
        if type(item) == "table" and type(item.Id) == "string" then
            total = total + 1
            local cat = GetItemCategory(item)
            counts[cat] = (counts[cat] or 0) + 1
        end
    end

    print(string.format("[AutoTrade] ในกระเป๋าทั้งหมด %d ชิ้น", total))
    local names = {}
    for cat in pairs(counts) do
        names[#names + 1] = cat
    end
    table.sort(names)
    for _, cat in ipairs(names) do
        print(string.format("  %-14s %d ชิ้น", tostring(cat), counts[cat]))
    end

    local batch, matched = GetMatchingBackpackIds(Config.MaxPerTrade)
    local shown = type(Config.Category) == "table" and table.concat(Config.Category, ", ") or tostring(Config.Category)
    print(string.format("[AutoTrade] ตัวกรองปัจจุบัน: %s", shown))
    print(string.format("[AutoTrade] ตรงเงื่อนไข: %d ชิ้น (รอบนี้จะส่ง %d)", matched, #batch))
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

-- ============================================================================
-- TRADE STATE HANDLER
-- ============================================================================
local function HandleTradeState(tradeState)
    if type(tradeState) ~= "table" then return end

    State.InTrade = true
    State.Phase = tostring(tradeState.Phase or "Unknown")

    if not Config.Enabled then
        UpdateStatusUI("อยู่ในเทรด (Auto ปิดอยู่)")
        return
    end

    local you = tradeState.You or {}
    local yourItems = type(you.Items) == "table" and you.Items or {}

    if State.Phase == "Offer" then
        if not State.OfferSentThisTrade and #yourItems == 0 then
            if os.clock() - State.LastActionAt < 0.3 then return end
            State.LastActionAt = os.clock()
            State.OfferSentThisTrade = true

            local batch, totalLeft = GetMatchingBackpackIds(Config.MaxPerTrade)
            if #batch == 0 then
                UpdateStatusUI("ไม่มีของที่จะส่งแล้ว กำลังยกเลิก...")
                RunElevated(function()
                    SafeTradeInvoke("Cancel")
                end)
                if Config.StopWhenEmpty then
                    Config.Enabled = false
                end
                return
            end

            State.PendingOfferCount = #batch
            UpdateStatusUI(string.format("กำลังใส่ของ %d ชิ้น (เหลือทั้งหมด %d)...", #batch, totalLeft))

            RunElevated(function()
                local okOffer, resOffer = SafeTradeInvoke("Offer", batch)
                if not (okOffer and type(resOffer) == "table" and resOffer.Success) then
                    State.OfferSentThisTrade = false
                    local msg = (type(resOffer) == "table" and resOffer.Message) or "Offer Failed"
                    UpdateStatusUI("ใส่ของไม่สำเร็จ: " .. tostring(msg))
                    return
                end

                task.wait(0.25)
                if State.InTrade and State.Phase == "Offer" then
                    local okReady, resReady = SafeTradeInvoke("Ready", true)
                    if okReady and type(resReady) == "table" and resReady.Success then
                        UpdateStatusUI("ใส่ของ " .. #batch .. " ชิ้น + กด Ready แล้ว รอผู้รับ...")
                    end
                end
            end)
        elseif #yourItems > 0 and not you.Ready then
            if os.clock() - State.LastActionAt >= 0.4 then
                State.LastActionAt = os.clock()
                RunElevated(function()
                    SafeTradeInvoke("Ready", true)
                end)
            end
        else
            UpdateStatusUI(string.format("ใส่ของแล้ว %d ชิ้น รอผู้รับกด Ready...", #yourItems))
        end

    elseif State.Phase == "Confirm" then
        if not you.Accepted then
            if os.clock() - State.LastActionAt >= 0.35 then
                State.LastActionAt = os.clock()
                RunElevated(function()
                    task.wait(0.15)
                    local okAcc, resAcc = SafeTradeInvoke("Accept")
                    if okAcc and type(resAcc) == "table" and resAcc.Success then
                        UpdateStatusUI("กด Accept แล้ว รอนับถอยหลัง...")
                    end
                end)
            end
        else
            UpdateStatusUI("กด Accept แล้ว รอผู้รับกด Accept...")
        end

    elseif State.Phase == "Countdown" or State.Phase == "Swapping" then
        UpdateStatusUI("กำลังแลกเปลี่ยนของ (" .. State.Phase .. ")...")
    end
end

-- ============================================================================
-- REMOTE LISTENERS
-- ============================================================================
table.insert(Connections, Remotes.Get(TradeConfig.Remote, "State"):Connect(function(tradeState)
    HandleTradeState(tradeState)
end))

table.insert(Connections, Remotes.Get(TradeConfig.Remote, "Closed"):Connect(function(info)
    local reason = type(info) == "table" and tostring(info.Reason or "") or ""
    if reason == "Completed" then
        State.SentTrades = State.SentTrades + 1
        State.SentItems = State.SentItems + (State.PendingOfferCount or 0)
        State.NextRetryAt = os.clock() + (Config.RetryInterval or 2.5)
        UpdateStatusUI("ส่งของสำเร็จ! เตรียมส่งรอบถัดไป...")
    else
        State.NextRetryAt = os.clock() + (Config.RetryInterval or 2.5) + 1
        UpdateStatusUI("เทรดถูกปิด (" .. (reason ~= "" and reason or "Cancelled") .. ") รอส่งใหม่...")
    end

    State.InTrade = false
    State.Phase = "Idle"
    State.PendingOfferCount = 0
    State.OfferSentThisTrade = false
end))

-- ============================================================================
-- BACKGROUND REQUEST LOOP
-- ============================================================================
RunElevated(function()
    while State.Running do
        task.wait(0.6)
        if Config.Enabled and not State.InTrade and os.clock() >= State.NextRetryAt then
            local batch, totalLeft = GetMatchingBackpackIds(Config.MaxPerTrade)
            if #batch == 0 then
                UpdateStatusUI("ส่งของครบหมดแล้ว (ไม่พบของในกระเป๋า)")
                if Config.StopWhenEmpty then
                    Config.Enabled = false
                end
            else
                local targetPlayer = FindTargetPlayer()
                if not targetPlayer then
                    UpdateStatusUI("ไม่พบผู้รับในเซิร์ฟเวอร์ (" .. tostring(Config.TargetReceiver) .. ")")
                else
                    -- เคารพทั้งค่าที่ตั้งเอง และ cooldown ของเซิร์ฟเวอร์ (เอาที่มากกว่า)
                    local cooldown = math.max(Config.RequestInterval or 1.5, TradeConfig.RequestCooldownSeconds or 0)
                    if os.clock() - State.LastRequestAt >= cooldown then
                        State.LastRequestAt = os.clock()
                        UpdateStatusUI(string.format("ส่งคำขอเทรดไปยัง %s (มี %d ชิ้น)...", targetPlayer.Name, totalLeft))
                        local okReq, resReq = SafeTradeInvoke("Request", targetPlayer.UserId)
                        if okReq and type(resReq) == "table" and resReq.Success then
                            -- รอคนรับกดรับ (เลย cooldown ไปหน่อย กันสแปมคำขอ)
                            State.NextRetryAt = os.clock() + (Config.RetryInterval or 2.5) + 2.5
                            UpdateStatusUI("ส่งคำขอแล้ว รอ " .. targetPlayer.Name .. " กดรับ...")
                        else
                            local msg = (type(resReq) == "table" and resReq.Message) or "Failed"
                            State.NextRetryAt = os.clock() + (Config.RetryInterval or 2.5)
                            UpdateStatusUI("ส่งคำขอไม่สำเร็จ: " .. tostring(msg))
                        end
                    end
                end
            end
        end
    end
end)

-- ============================================================================
-- UI CONTROLS
-- ============================================================================
local function GetOtherPlayerNames()
    local list = {}
    for _, plr in ipairs(Players:GetPlayers()) do
        if plr ~= LocalPlayer then
            table.insert(list, plr.Name)
        end
    end
    if #list == 0 then
        table.insert(list, "(ไม่มีผู้เล่นอื่น)")
    end
    return list
end

local PlayerDropdown = MainTab:Dropdown({
    Title = "เลือกผู้รับในเซิร์ฟเวอร์ (Pick Receiver)",
    Values = GetOtherPlayerNames(),
    Value = nil,
    Callback = function(selected)
        if selected and selected ~= "(ไม่มีผู้เล่นอื่น)" then
            Config.TargetReceiver = selected
            UpdateStatusUI()
        end
    end,
})

local function RefreshPlayerDropdown()
    pcall(function()
        if PlayerDropdown and PlayerDropdown.Refresh then
            PlayerDropdown:Refresh(GetOtherPlayerNames())
        end
    end)
end

table.insert(Connections, Players.PlayerAdded:Connect(RefreshPlayerDropdown))
table.insert(Connections, Players.PlayerRemoving:Connect(RefreshPlayerDropdown))

MainTab:Input({
    Title = "หรือพิมพ์ชื่อผู้รับ (Receiver Username)",
    Desc = "ใส่ Username ของไอดีคนรับ",
    Placeholder = "Username คนรับ",
    Value = Config.TargetReceiver,
    Callback = function(val)
        Config.TargetReceiver = tostring(val or "")
        UpdateStatusUI()
    end,
})

MainTab:Toggle({
    Title = "Auto Send Trade (เริ่มส่งของอัตโนมัติ)",
    Desc = "ส่งคำขอเทรด ใส่ของสูงสุด 25 ชิ้น/รอบ กด Ready และ Accept อัตโนมัติ",
    Value = Config.Enabled,
    Callback = function(val)
        Config.Enabled = val
        State.NextRetryAt = 0
        UpdateStatusUI(val and "กำลังเริ่มระบบส่งของ..." or "ปิดใช้งาน (Idle)")
    end,
})

-- preset หมวดหมู่สำหรับ dropdown
local CategoryPresets = {
    { Label = "All", Value = "All" },
    { Label = "Units", Value = { "Units" } },
    { Label = "Packs", Value = { "Packs" } },
    { Label = "Items", Value = { "Items" } },
    { Label = "Gears", Value = { "Gears" } },
    { Label = "Pet/Mount", Value = { "Mounts", "Pets" } },
    { Label = "Items + Gears + Pet", Value = { "Items", "Gears", "Mounts", "Pets" } },
    { Label = "Coaches", Value = { "Coaches" } },
    { Label = "Custom", Value = nil },
}

local function JoinCategories(list)
    local parts = {}
    for _, value in ipairs(list) do
        parts[#parts + 1] = string.lower(tostring(value))
    end
    table.sort(parts)
    return table.concat(parts, ",")
end

local function CurrentCategoryLabel()
    local current = Config.Category
    if type(current) == "string" then
        for _, preset in ipairs(CategoryPresets) do
            if preset.Value == current then
                return preset.Label
            end
        end
        return "Custom"
    end
    if type(current) == "table" then
        local key = JoinCategories(current)
        for _, preset in ipairs(CategoryPresets) do
            if type(preset.Value) == "table" and JoinCategories(preset.Value) == key then
                return preset.Label
            end
        end
    end
    return "Custom"
end

local CategoryPresetLabels = {}
for _, preset in ipairs(CategoryPresets) do
    CategoryPresetLabels[#CategoryPresetLabels + 1] = preset.Label
end

MainTab:Dropdown({
    Title = "หมวดหมู่ของที่จะส่ง (Category)",
    Desc = "เลือกชุดสำเร็จรูป หรือแก้เองที่ Config.Category",
    Values = CategoryPresetLabels,
    Value = CurrentCategoryLabel(),
    Callback = function(label)
        for _, preset in ipairs(CategoryPresets) do
            if preset.Label == label and preset.Value ~= nil then
                Config.Category = preset.Value
                UpdateStatusUI()
                return
            end
        end
    end,
})

MainTab:Input({
    Title = "กรองชื่อของ (Name Filter)",
    Desc = "พิมพ์บางส่วนของชื่อตัวละคร/แพ็ค (เว้นว่าง = ส่งทั้งหมด)",
    Placeholder = "เว้นว่าง = ส่งทั้งหมด",
    Value = Config.NameFilter,
    Callback = function(val)
        Config.NameFilter = tostring(val or "")
        UpdateStatusUI()
    end,
})

MainTab:Input({
    Title = "กรองระดับ (Rarity Filter)",
    Desc = "ใส่ชื่อระดับ เช่น Secret, Mythic (ใส่ All = ทุกระดับ)",
    Placeholder = "All",
    Value = Config.RarityFilter,
    Callback = function(val)
        local v = tostring(val or ""):gsub("^%s+", ""):gsub("%s+$", "")
        Config.RarityFilter = (v ~= "") and v or "All"
        UpdateStatusUI()
    end,
})

MainTab:Slider({
    Title = "จำนวนต่อรอบ (Max Items Per Trade)",
    Value = {
        Min = 1,
        Max = 25,
        Default = Config.MaxPerTrade,
    },
    Step = 1,
    Callback = function(val)
        Config.MaxPerTrade = math.clamp(math.floor(tonumber(val) or 25), 1, 25)
        UpdateStatusUI()
    end,
})

MainTab:Toggle({
    Title = "ข้ามของที่ล็อกไว้ (Skip Locked Items)",
    Value = Config.SkipLocked,
    Callback = function(val)
        Config.SkipLocked = val
        UpdateStatusUI()
    end,
})

MainTab:Toggle({
    Title = "หยุดอัตโนมัติเมื่อส่งหมด (Stop When Empty)",
    Value = Config.StopWhenEmpty,
    Callback = function(val)
        Config.StopWhenEmpty = val
    end,
})

MainTab:Button({
    Title = "ยกเลิกเทรดปัจจุบัน (Cancel Current Trade)",
    Callback = function()
        RunElevated(function()
            SafeTradeInvoke("Cancel")
        end)
    end,
})

getgenv()._AutoTradeSenderCleanup = function()
    State.Running = false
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

UpdateStatusUI("พร้อมใช้งาน (เลือกผู้รับแล้วเปิดสวิตช์)")

-- สรุปค่าที่โหลดมา: เห็นทันทีว่าทำไมไม่ยิงเทรด
do
    local shownCategory = type(Config.Category) == "table" and table.concat(Config.Category, ", ") or tostring(Config.Category)
    print(string.format("[AutoTrade][SENDER] หมวด: %s | ผู้รับ: %s | เริ่มอัตโนมัติ: %s",
        shownCategory,
        Config.TargetReceiver ~= "" and Config.TargetReceiver or "-",
        tostring(Config.Enabled)))

    if Config.Enabled and tostring(Config.TargetReceiver or "") == "" then
        warn("[AutoTrade] Enabled = true แต่ยังไม่ได้ใส่ TargetReceiver")
    end
    if type(Config.Category) ~= "table" and type(Config.Category) ~= "string" then
        warn("[AutoTrade] Config.Category ผิดชนิด ใช้ \"All\" แทน")
    end
end
