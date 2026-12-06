--[[
    Auto Trade - RECEIVER (คนรับของ) — เวอร์ชันไม่มี UI
    Game: Steal a Pack Card

    วิธีใช้:
      1. แก้ Config ด้านล่าง (TargetSender เว้นว่าง = รับจากทุกคน)
      2. รันบนไอดีคนรับ — รับเทรดให้อัตโนมัติถ้า Enabled = true
      3. ดูสถานะได้ที่คอนโซล (F9) คำนำหน้า [Receiver]

    แก้สดจากคอนโซลก็ได้: getgenv().AutoTradeConfig.TargetSender = "ชื่อ"
]]

if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer
while not LocalPlayer do
    task.wait(0.1)
    LocalPlayer = Players.LocalPlayer
end

local cloneref = cloneref or clonereference or function(inst) return inst end
ReplicatedStorage = cloneref(ReplicatedStorage)

-- รันซ้ำได้ ไม่ทับซ้อน: ปิดตัวเก่าก่อน
if getgenv()._AutoTradeReceiverCleanup then
    pcall(getgenv()._AutoTradeReceiverCleanup)
    getgenv()._AutoTradeReceiverCleanup = nil
end

ReplicatedStorage:WaitForChild("Shared", 30)

local Remotes = require(ReplicatedStorage.Shared.Modules.Remotes)
local TradeConfig = require(ReplicatedStorage.Shared.Configs.TradeConfig)

-- ============================================================================
-- ตั้งค่า — แก้ตรงนี้ที่เดียว
-- ============================================================================
local Config = {
    -- true = รับเทรดอัตโนมัติทันทีที่รัน | false = รอเปิดจากคอนโซล
    Enabled = true,

    -- รับจากใคร: "" = ทุกคน | ใส่ Username = รับเฉพาะคนนั้น
    TargetSender = "",

    -- ---------- ตัวเลือกเสริม ----------
    WaitForSenderReady = true,      -- รอคนส่งกด Ready ก่อน แล้วค่อยกดตาม
    RequireItemsFromSender = false, -- ต้องมีของอย่างน้อย 1 ชิ้นถึงจะกด Ready
    AutoAcceptConfirm = true,       -- กด Accept ในหน้า Confirm อัตโนมัติ
    RejectOtherSenders = true,      -- ปฏิเสธคำขอจากคนที่ไม่ใช่ TargetSender
}

-- ============================================================================
-- รวมค่าที่ "ผู้ใช้ตั้ง" ทับค่าเริ่มต้นในไฟล์ (ของที่ตั้งไว้ชนะ default เสมอ)
-- ลำดับความสำคัญ: ไฟล์ที่บันทึกไว้ > ค่าที่ตั้งก่อนรัน > overrides > default ในไฟล์
-- ============================================================================
local CONFIG_FILE = "AutoTrade_Receiver_Config.json"
local configSource = "ค่าเริ่มต้นในไฟล์"

local function MergeConfig(target, source)
    if type(source) ~= "table" then
        return false
    end
    local changed = false
    for key, value in pairs(source) do
        if key ~= "__fromScript" and target[key] ~= nil then
            target[key] = value
            changed = true
        end
    end
    return changed
end

local function ReadSavedConfig()
    if type(readfile) ~= "function" or type(isfile) ~= "function" then
        return nil
    end
    local ok, raw = pcall(function()
        if not isfile(CONFIG_FILE) then
            return nil
        end
        return readfile(CONFIG_FILE)
    end)
    if not ok or type(raw) ~= "string" or raw == "" then
        return nil
    end
    local decodeOk, data = pcall(function()
        return game:GetService("HttpService"):JSONDecode(raw)
    end)
    if decodeOk and type(data) == "table" then
        return data
    end
    return nil
end

local savedConfig = ReadSavedConfig()
if savedConfig and MergeConfig(Config, savedConfig) then
    configSource = "ไฟล์ที่บันทึกไว้ (" .. CONFIG_FILE .. ")"
end

-- ค่าที่ผู้ใช้วางไว้ก่อนรัน (getgenv().AutoTradeConfig = {...}) ชนะ default
local liveConfig = getgenv().AutoTradeConfig
if type(liveConfig) == "table" and liveConfig ~= Config and not liveConfig.__fromScript then
    if MergeConfig(Config, liveConfig) then
        configSource = "AutoTradeConfig ที่ตั้งไว้ก่อนรัน"
    end
end

local overrides = getgenv().AutoTradeConfigOverrides
if type(overrides) == "table" then
    if MergeConfig(Config, overrides) then
        configSource = "AutoTradeConfigOverrides"
    end
    getgenv().AutoTradeConfigOverrides = nil
end

Config.TargetSender = tostring(Config.TargetSender or ""):gsub("^%s+", ""):gsub("%s+$", "")
Config.Enabled = Config.Enabled == true
Config.WaitForSenderReady = Config.WaitForSenderReady ~= false
Config.RequireItemsFromSender = Config.RequireItemsFromSender == true
Config.AutoAcceptConfirm = Config.AutoAcceptConfirm ~= false
Config.RejectOtherSenders = Config.RejectOtherSenders == true
Config.__fromScript = true

getgenv().AutoTradeConfig = Config

-- บันทึกค่าปัจจุบันลงไฟล์ (รอบหน้าจะใช้ค่านี้ ไม่ใช่ default ในสคริปต์)
getgenv().AutoTradeSaveConfig = function()
    if type(writefile) ~= "function" then
        warn("[Receiver] executor นี้ไม่มี writefile — บันทึกไม่ได้")
        return false
    end
    local payload = {}
    for key, value in pairs(Config) do
        if key ~= "__fromScript" then
            payload[key] = value
        end
    end
    local ok, encoded = pcall(function()
        return game:GetService("HttpService"):JSONEncode(payload)
    end)
    if not ok then
        warn("[Receiver] แปลงค่าเป็น JSON ไม่ได้: " .. tostring(encoded))
        return false
    end
    local writeOk, writeErr = pcall(writefile, CONFIG_FILE, encoded)
    if not writeOk then
        warn("[Receiver] เขียนไฟล์ไม่สำเร็จ: " .. tostring(writeErr))
        return false
    end
    print("[Receiver] บันทึกคอนฟิกแล้ว: " .. CONFIG_FILE)
    return true
end

-- จำกัดคนส่งสด ๆ (ไม่บันทึกอัตโนมัติ — เรียก AutoTradeSaveConfig ถ้าอยากเก็บ)
getgenv().AutoTradeSetSender = function(name)
    Config.TargetSender = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    print("[Receiver] รับจาก: " .. (Config.TargetSender ~= "" and Config.TargetSender or "ทุกคน"))
    print("[Receiver] เก็บถาวรด้วย: getgenv().AutoTradeSaveConfig()")
end

-- ล้างค่าที่บันทึกไว้ กลับไปใช้ค่าจากไฟล์
getgenv().AutoTradeResetConfig = function()
    if type(delfile) == "function" then
        pcall(delfile, CONFIG_FILE)
    end
    getgenv().AutoTradeConfig = nil
    getgenv().AutoTradeConfigOverrides = nil
    print("[Receiver] ล้างคอนฟิกที่บันทึกไว้แล้ว — รันสคริปต์ใหม่เพื่อใช้ค่าจากไฟล์")
end

local State = {
    InTrade = false,
    Phase = "Idle",
    PartnerName = "-",
    PartnerUserId = nil,
    CompletedTrades = 0,
    TotalReceivedItems = 0,
    LastStatus = "เริ่มทำงาน",
    LastActionAt = 0,
    LastTheirItemCount = 0,
}

local Connections = {}

-- ============================================================================
-- LOG (ไม่มี UI แล้ว — สถานะออกคอนโซล)
-- ============================================================================
local lastLog = nil
local function Log(text, force)
    text = tostring(text or "")
    State.LastStatus = text
    if not force and text == lastLog then
        return
    end
    lastLog = text
    print("[Receiver] " .. text)
end

-- ============================================================================
-- HELPERS
-- ============================================================================
local function IsAllowedSender(userId, name)
    if Config.TargetSender == "" then
        return true
    end

    local lowerFilter = string.lower(Config.TargetSender)
    if string.lower(tostring(name or "")) == lowerFilter then
        return true
    end

    local plr = Players:GetPlayerByUserId(userId)
    if plr and (string.lower(plr.Name) == lowerFilter or string.lower(plr.DisplayName) == lowerFilter) then
        return true
    end

    local numFilter = tonumber(Config.TargetSender)
    if numFilter and numFilter == userId then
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

-- ============================================================================
-- TRADE STATE HANDLER
-- ============================================================================
local function HandleTradeState(tradeState)
    if type(tradeState) ~= "table" then
        return
    end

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
        Log("อยู่ในเทรด (Auto ปิดอยู่)")
        return
    end

    local you = tradeState.You or {}
    local them = tradeState.Them or {}
    local theirItems = type(them.Items) == "table" and them.Items or {}

    if State.Phase == "Offer" then
        if not you.Ready then
            if Config.RequireItemsFromSender and #theirItems == 0 then
                Log("รอคนส่งใส่ของ...")
                return
            end
            if Config.WaitForSenderReady and not them.Ready then
                Log(string.format("รอ %s กด Ready (%d ชิ้น)...", State.PartnerName, #theirItems))
                return
            end

            if os.clock() - State.LastActionAt >= 0.35 then
                State.LastActionAt = os.clock()
                task.spawn(function()
                    task.wait(0.15)
                    local ok, res = SafeTradeInvoke("Ready", true)
                    if ok and type(res) == "table" and res.Success then
                        Log("กด Ready แล้ว รอ Confirm...")
                    end
                end)
            end
        else
            Log("กด Ready แล้ว รออีกฝั่ง...")
        end

    elseif State.Phase == "Confirm" then
        if Config.AutoAcceptConfirm and not you.Accepted then
            if os.clock() - State.LastActionAt >= 0.35 then
                State.LastActionAt = os.clock()
                task.spawn(function()
                    task.wait(0.15)
                    local ok, res = SafeTradeInvoke("Accept")
                    if ok and type(res) == "table" and res.Success then
                        Log("กด Accept แล้ว รอนับถอยหลัง...")
                    end
                end)
            end
        else
            Log("รออีกฝั่งกด Accept...")
        end

    elseif State.Phase == "Countdown" or State.Phase == "Swapping" then
        Log("กำลังแลกเปลี่ยนของ (" .. State.Phase .. ")...")
    end
end

-- ============================================================================
-- REMOTE LISTENERS
-- ============================================================================
table.insert(Connections, Remotes.Get(TradeConfig.Remote, "Incoming"):Connect(function(payload)
    if not Config.Enabled then
        return
    end
    if type(payload) ~= "table" or type(payload.UserId) ~= "number" or payload.Gone then
        return
    end

    if not IsAllowedSender(payload.UserId, payload.Name) then
        if Config.RejectOtherSenders then
            Log("ปฏิเสธคำขอจาก " .. tostring(payload.Name) .. " (ไม่ตรงกับ Target)")
            task.spawn(function()
                SafeTradeInvoke("Respond", {
                    From = payload.UserId,
                    Accept = false,
                })
            end)
        else
            Log("ข้ามคำขอจาก " .. tostring(payload.Name) .. " (ไม่ตรงกับ Target)")
        end
        return
    end

    Log("กำลังรับคำขอเทรดจาก " .. tostring(payload.Name) .. "...")
    task.spawn(function()
        task.wait(0.15)
        local ok, res = SafeTradeInvoke("Respond", {
            From = payload.UserId,
            Accept = true,
        })
        if ok and type(res) == "table" and res.Success then
            Log("เปิดหน้าเทรดกับ " .. tostring(payload.Name) .. " แล้ว")
        else
            local msg = (type(res) == "table" and res.Message) or "Failed"
            Log("รับคำขอไม่สำเร็จ: " .. tostring(msg))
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
        Log(string.format("เทรดสำเร็จ! รับมา %d ชิ้น (รวม %d ครั้ง / %d ชิ้น)",
            State.LastTheirItemCount or 0, State.CompletedTrades, State.TotalReceivedItems))
    else
        Log("เทรดถูกปิด (" .. (reason ~= "" and reason or "Cancelled") .. ") รอคำขอใหม่...")
    end

    State.InTrade = false
    State.Phase = "Idle"
    State.PartnerName = "-"
    State.PartnerUserId = nil
    State.LastTheirItemCount = 0
end))

-- ============================================================================
-- CLEANUP
-- ============================================================================
getgenv()._AutoTradeReceiverCleanup = function()
    Config.Enabled = false
    for _, conn in ipairs(Connections) do
        pcall(function() conn:Disconnect() end)
    end
    table.clear(Connections)
    print("[Receiver] หยุดทำงานแล้ว")
end

-- ============================================================================
-- สรุปตอนเริ่ม
-- ============================================================================
do
    print("========================================")
    print("[Receiver] Auto Trade RECEIVER พร้อมทำงาน — build: no-ui v3")
    print("[Receiver] รับจาก     : " .. (Config.TargetSender ~= "" and Config.TargetSender or "ทุกคน"))
    print("[Receiver] ที่มาค่า    : " .. configSource)
    print("[Receiver] รอ sender Ready: " .. tostring(Config.WaitForSenderReady))
    print("[Receiver] Auto Accept : " .. tostring(Config.AutoAcceptConfirm))
    print("[Receiver] เริ่มอัตโนมัติ: " .. tostring(Config.Enabled))
    print("========================================")

    if not Config.Enabled then
        warn("[Receiver] Enabled = false — จะไม่รับเทรด")
    end
end

Log("พร้อมรับเทรด", true)
