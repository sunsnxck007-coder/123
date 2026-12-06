--[[
    Auto Trade - SENDER (คนส่งของ) — เวอร์ชันไม่มี UI
    Game: Steal a Pack Card

    วิธีใช้:
      1. แก้ Config ด้านล่าง (อย่างน้อย TargetReceiver)
      2. รันบนไอดีคนส่ง — เริ่มส่งทันทีถ้า Enabled = true
      3. ดูสถานะได้ที่คอนโซล (F9) คำนำหน้า [Sender]

    แก้สดจากคอนโซลก็ได้: getgenv().AutoTradeConfig.TargetReceiver = "ชื่อ"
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
-- ตั้งค่า — แก้ตรงนี้ที่เดียว
-- ============================================================================
local Config = {
    -- Username ของคนรับ (ต้องอยู่ในเซิร์ฟเวอร์เดียวกัน)
    TargetReceiver = "Sahebtweet27589",

    -- true = เริ่มส่งทันทีที่รัน | false = รอเปิดจากคอนโซล
    Enabled = true,

    -- ส่งอะไร: ใส่หลายหมวดพร้อมกันได้
    -- ตัวอย่าง: "All" | "Items" | { "Items", "Gears", "Mounts", "Pets" }
    Category = { "Items", "Gears", "Mounts", "Pets" },

    -- จำนวนสูงสุดต่อรอบเทรด (1-25)
    MaxPerTrade = 25,

    -- ---------- ตัวเลือกเสริม ----------
    NameFilter = "",       -- กรองชื่อ เช่น "luffy" ("" = ไม่กรอง)
    RarityFilter = "All",  -- All | Secret | Mythic | Legendary ...
    SkipLocked = true,     -- true = ไม่ส่งของที่ล็อกไว้
    StopWhenEmpty = true,  -- true = ส่งหมดแล้วหยุดเอง
    RequestInterval = 1.5, -- วินาที: เว้นจังหวะก่อนยิงคำขอใหม่
    RetryInterval = 2.5,   -- วินาที: รอก่อนลองใหม่เมื่อพลาด
}

-- ============================================================================
-- รวมค่าที่ "ผู้ใช้ตั้ง" ทับค่าเริ่มต้นในไฟล์ (ของที่ตั้งไว้ชนะ default เสมอ)
-- ลำดับความสำคัญ: ไฟล์ที่บันทึกไว้ > ค่าที่ตั้งก่อนรัน > overrides > default ในไฟล์
-- ============================================================================
local CONFIG_FILE = "AutoTrade_Sender_Config.json"
local configSource = "ค่าเริ่มต้นในไฟล์"

local function MergeConfig(target, source)
    if type(source) ~= "table" then
        return false
    end
    local changed = false
    for key, value in pairs(source) do
        if key ~= "__fromScript" and (target[key] ~= nil or key == "Category") then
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

-- overrides ใช้ครั้งเดียวแล้วล้าง
local overrides = getgenv().AutoTradeConfigOverrides
if type(overrides) == "table" then
    if MergeConfig(Config, overrides) then
        configSource = "AutoTradeConfigOverrides"
    end
    getgenv().AutoTradeConfigOverrides = nil
end

-- ปรับค่าให้ปลอดภัย
local serverMaxItems = 25
pcall(function()
    if TradeConfig and tonumber(TradeConfig.MaxItems) then
        serverMaxItems = math.min(25, math.floor(tonumber(TradeConfig.MaxItems)))
    end
end)

Config.MaxPerTrade = math.clamp(math.floor(tonumber(Config.MaxPerTrade) or 25), 1, serverMaxItems)
Config.Category = (type(Config.Category) == "table" or type(Config.Category) == "string") and Config.Category or "All"
Config.NameFilter = tostring(Config.NameFilter or "")
Config.RarityFilter = tostring(Config.RarityFilter or "All")
Config.RequestInterval = math.max(tonumber(Config.RequestInterval) or 1.5, 0.5)
Config.RetryInterval = math.max(tonumber(Config.RetryInterval) or 2.5, 0.5)
Config.TargetReceiver = tostring(Config.TargetReceiver or ""):gsub("^%s+", ""):gsub("%s+$", "")
Config.Enabled = Config.Enabled == true
Config.__fromScript = true -- กันการอ่านค่าจากรอบเก่ามาทับ

getgenv().AutoTradeConfig = Config

-- บันทึกค่าปัจจุบันลงไฟล์ (รอบหน้าจะใช้ค่านี้ ไม่ใช่ default ในสคริปต์)
getgenv().AutoTradeSaveConfig = function()
    if type(writefile) ~= "function" then
        warn("[Sender] executor นี้ไม่มี writefile — บันทึกไม่ได้")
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
        warn("[Sender] แปลงค่าเป็น JSON ไม่ได้: " .. tostring(encoded))
        return false
    end
    local writeOk, writeErr = pcall(writefile, CONFIG_FILE, encoded)
    if not writeOk then
        warn("[Sender] เขียนไฟล์ไม่สำเร็จ: " .. tostring(writeErr))
        return false
    end
    print("[Sender] บันทึกคอนฟิกแล้ว: " .. CONFIG_FILE)
    return true
end

-- เปลี่ยนชื่อเป้าหมายสด ๆ (ไม่บันทึกอัตโนมัติ — เรียก AutoTradeSaveConfig ถ้าอยากเก็บ)
getgenv().AutoTradeSetTarget = function(name)
    Config.TargetReceiver = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    print("[Sender] เปลี่ยนผู้รับเป็น: " .. (Config.TargetReceiver ~= "" and Config.TargetReceiver or "(ว่าง)"))
    print("[Sender] เก็บถาวรด้วย: getgenv().AutoTradeSaveConfig()")
end

-- ล้างค่าที่บันทึกไว้ กลับไปใช้ค่าจากไฟล์
getgenv().AutoTradeResetConfig = function()
    if type(delfile) == "function" then
        pcall(delfile, CONFIG_FILE)
    end
    getgenv().AutoTradeConfig = nil
    getgenv().AutoTradeConfigOverrides = nil
    print("[Sender] ล้างคอนฟิกที่บันทึกไว้แล้ว — รันสคริปต์ใหม่เพื่อใช้ค่าจากไฟล์")
end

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
    LastStatus = "เริ่มทำงาน",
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
    print("[Sender] " .. text)
end

-- ============================================================================
-- กระเป๋า / หมวดหมู่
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
            if not (Config.SkipLocked and item.Locked == true) then
                local cat = GetItemCategory(item)
                local catOk = CategoryMatches(cat, categorySet)
                local rarityOk = (rarityFilter == "all") or (string.lower(tostring(item.Rarity or "")) == rarityFilter)
                local nameOk = true
                if nameFilter ~= "" then
                    nameOk = string.find(string.lower(GetItemDisplayName(item)), nameFilter, 1, true) ~= nil
                end
                if catOk and rarityOk and nameOk then
                    table.insert(allMatched, item.Id)
                end
            end
        end
    end

    table.sort(allMatched)

    local maxTake = math.min(limit or Config.MaxPerTrade or 25, serverMaxItems)
    local batch = {}
    for i = 1, math.min(#allMatched, maxTake) do
        batch[i] = allMatched[i]
    end

    return batch, #allMatched
end

local function FindTargetPlayer()
    local target = tostring(Config.TargetReceiver or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if target == "" then
        return nil
    end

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
-- DEBUG
--   getgenv().AutoTradeDebug()
-- ============================================================================
getgenv().AutoTradeDebug = function()
    local inv = PlayerData and PlayerData.Get and PlayerData.Get("Inventory")
    local backpack = inv and inv.Packs and inv.Packs.Backpack
    if type(backpack) ~= "table" then
        print("[Sender] ยังอ่านกระเป๋าไม่ได้ (รอโหลดสักครู่แล้วลองใหม่)")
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

    print(string.format("[Sender] ในกระเป๋าทั้งหมด %d ชิ้น", total))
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
    print(string.format("[Sender] ตัวกรอง: %s", shown))
    print(string.format("[Sender] ตรงเงื่อนไข: %d ชิ้น (รอบนี้จะส่ง %d)", matched, #batch))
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

    if not Config.Enabled then
        Log("อยู่ในเทรด (Auto ปิดอยู่)")
        return
    end

    local you = tradeState.You or {}
    local yourItems = type(you.Items) == "table" and you.Items or {}

    if State.Phase == "Offer" then
        if not State.OfferSentThisTrade and #yourItems == 0 then
            if os.clock() - State.LastActionAt < 0.3 then
                return
            end
            State.LastActionAt = os.clock()
            State.OfferSentThisTrade = true

            local batch, totalLeft = GetMatchingBackpackIds(Config.MaxPerTrade)
            if #batch == 0 then
                Log("ไม่มีของที่จะส่งแล้ว กำลังยกเลิก...")
                task.spawn(function()
                    SafeTradeInvoke("Cancel")
                end)
                if Config.StopWhenEmpty then
                    Config.Enabled = false
                end
                return
            end

            State.PendingOfferCount = #batch
            Log(string.format("กำลังใส่ของ %d ชิ้น (เหลือทั้งหมด %d)...", #batch, totalLeft))

            task.spawn(function()
                local okOffer, resOffer = SafeTradeInvoke("Offer", batch)
                if not (okOffer and type(resOffer) == "table" and resOffer.Success) then
                    State.OfferSentThisTrade = false
                    local msg = (type(resOffer) == "table" and resOffer.Message) or "Offer Failed"
                    Log("ใส่ของไม่สำเร็จ: " .. tostring(msg))
                    return
                end

                task.wait(0.25)
                if State.InTrade and State.Phase == "Offer" then
                    local okReady, resReady = SafeTradeInvoke("Ready", true)
                    if okReady and type(resReady) == "table" and resReady.Success then
                        Log("ใส่ของ " .. #batch .. " ชิ้น + กด Ready แล้ว รอผู้รับ...")
                    end
                end
            end)
        elseif #yourItems > 0 and not you.Ready then
            if os.clock() - State.LastActionAt >= 0.4 then
                State.LastActionAt = os.clock()
                task.spawn(function()
                    SafeTradeInvoke("Ready", true)
                end)
            end
        else
            Log(string.format("ใส่ของแล้ว %d ชิ้น รอผู้รับกด Ready...", #yourItems))
        end

    elseif State.Phase == "Confirm" then
        if not you.Accepted then
            if os.clock() - State.LastActionAt >= 0.35 then
                State.LastActionAt = os.clock()
                task.spawn(function()
                    task.wait(0.15)
                    local okAcc, resAcc = SafeTradeInvoke("Accept")
                    if okAcc and type(resAcc) == "table" and resAcc.Success then
                        Log("กด Accept แล้ว รอนับถอยหลัง...")
                    end
                end)
            end
        else
            Log("กด Accept แล้ว รอผู้รับกด Accept...")
        end

    elseif State.Phase == "Countdown" or State.Phase == "Swapping" then
        Log("กำลังแลกเปลี่ยนของ (" .. State.Phase .. ")...")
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
        Log("ส่งของสำเร็จ! เตรียมส่งรอบถัดไป...")
    else
        State.NextRetryAt = os.clock() + (Config.RetryInterval or 2.5) + 1
        Log("เทรดถูกปิด (" .. (reason ~= "" and reason or "Cancelled") .. ") รอส่งใหม่...")
    end

    State.InTrade = false
    State.Phase = "Idle"
    State.PendingOfferCount = 0
    State.OfferSentThisTrade = false
end))

-- ============================================================================
-- ลูปส่งของ
-- ============================================================================
task.spawn(function()
    while State.Running do
        task.wait(0.6)
        if Config.Enabled and not State.InTrade and os.clock() >= State.NextRetryAt then
            local batch, totalLeft = GetMatchingBackpackIds(Config.MaxPerTrade)
            if #batch == 0 then
                Log("ส่งของครบหมดแล้ว (ไม่พบของในกระเป๋า)")
                if Config.StopWhenEmpty then
                    Config.Enabled = false
                end
            else
                local targetPlayer = FindTargetPlayer()
                if not targetPlayer then
                    local names = {}
                    for _, plr in ipairs(Players:GetPlayers()) do
                        if plr ~= LocalPlayer then
                            names[#names + 1] = plr.Name
                        end
                    end
                    Log(string.format("ไม่พบผู้รับ '%s' — ในเซิร์ฟเวอร์มี: %s",
                        tostring(Config.TargetReceiver),
                        #names > 0 and table.concat(names, ", ") or "ไม่มีคนอื่นเลย"))
                else
                    local cooldown = math.max(Config.RequestInterval or 1.5, TradeConfig.RequestCooldownSeconds or 0)
                    if os.clock() - State.LastRequestAt >= cooldown then
                        State.LastRequestAt = os.clock()
                        Log(string.format("ส่งคำขอเทรดไปยัง %s (มี %d ชิ้น)...", targetPlayer.Name, totalLeft))
                        local okReq, resReq = SafeTradeInvoke("Request", targetPlayer.UserId)
                        if okReq and type(resReq) == "table" and resReq.Success then
                            State.NextRetryAt = os.clock() + (Config.RetryInterval or 2.5) + 2.5
                            Log("ส่งคำขอแล้ว รอ " .. targetPlayer.Name .. " กดรับ...")
                        else
                            local msg = (type(resReq) == "table" and resReq.Message) or "Failed"
                            State.NextRetryAt = os.clock() + (Config.RetryInterval or 2.5)
                            Log("ส่งคำขอไม่สำเร็จ: " .. tostring(msg))
                        end
                    end
                end
            end
        end
    end
end)

-- ============================================================================
-- CLEANUP
-- ============================================================================
getgenv()._AutoTradeSenderCleanup = function()
    State.Running = false
    Config.Enabled = false
    for _, conn in ipairs(Connections) do
        pcall(function() conn:Disconnect() end)
    end
    table.clear(Connections)
    print("[Sender] หยุดทำงานแล้ว")
end

-- ============================================================================
-- สรุปตอนเริ่ม
-- ============================================================================
do
    local shownCategory = type(Config.Category) == "table" and table.concat(Config.Category, ", ") or tostring(Config.Category)
    print("========================================")
    print("[Sender] Auto Trade SENDER พร้อมทำงาน — build: no-ui v3")
    print("[Sender] ผู้รับ      : " .. (Config.TargetReceiver ~= "" and Config.TargetReceiver or "(ยังไม่ได้ใส่)"))
    print("[Sender] ที่มาค่า    : " .. configSource)
    print("[Sender] หมวดที่ส่ง  : " .. shownCategory)
    print("[Sender] ต่อรอบ     : " .. tostring(Config.MaxPerTrade) .. " ชิ้น")
    print("[Sender] เริ่มอัตโนมัติ: " .. tostring(Config.Enabled))
    print("[Sender] เช็คของในกระเป๋า: getgenv().AutoTradeDebug()")
    print("========================================")

    if Config.TargetReceiver == "" then
        warn("[Sender] ยังไม่ได้ใส่ TargetReceiver — จะไม่ส่งอะไรเลย")
    end
end

Log("พร้อมส่งของ", true)
