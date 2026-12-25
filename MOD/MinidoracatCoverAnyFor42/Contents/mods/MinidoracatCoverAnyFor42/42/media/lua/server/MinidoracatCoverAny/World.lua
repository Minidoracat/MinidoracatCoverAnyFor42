-- 誰說了算的那一端（單機、伺服器）：貼上、撕下、打壞退料、沒了支撐就掉
if isClient() then return end -- 多人客戶端也會載入 media/lua/server
require "MinidoracatCoverAny/Core"
require "TimedActions/ISRemoveSheetAction"
require "TimedActions/ISDestroyStuffAction"

local M = MinidoracatCoverAny
local SHEET = "Base.Sheet"

local function take(item)
    local inv = item:getContainer()
    inv:Remove(item)
    if isServer() then sendRemoveItemFromContainer(inv, item) end
end

local function give(chr, fullType, n)
    local inv = chr:getInventory()
    for _ = 1, n do
        local item = inv:AddItem(fullType)
        if isServer() then sendAddItemToContainer(inv, item) end
    end
end

local function scatter(sq, fullType, n)
    for _ = 1, n do sq:AddWorldInventoryItem(fullType, ZombRandFloat(0.2, 0.8), ZombRandFloat(0.2, 0.8), 0) end
end

-- 同畫面上看得到選單的條件：同一層、走得到旁邊、不是別人的安全屋
local function reaches(chr, o)
    local dx, dy = chr:getX() - o:getX() - 0.5, chr:getY() - o:getY() - 0.5
    return math.floor(chr:getZ()) == math.floor(o:getZ()) and dx * dx + dy * dy <= 9
        and SafeHouse.isSafehouseAllowInteract(o:getSquare(), chr)
end

-- 貼上 ----------------------------------------------------------------------------------------------

local hung, cursor = {}, 0 -- 掛在窗上的遮布，每個 tick 輪流檢查幾片
function M.watch(curtain) hung[#hung + 1] = { curtain = curtain, missing = 0 } end

local function hangWindow(chr, o, d)
    local sq, north = o:getAddSheetSquare(chr), o:isNorth()
    local side = north and 2 or 0 -- 同原版窗簾的圖塊順序：西、東、北、南
    if sq ~= o:getSquare() then side = side + 1 end
    d.s = M.shapeOf(o)
    local curtain = IsoCurtain.new(getCell(), sq, M.CURTAIN .. (M.INFO[d.m].base + side + 4), north)
    curtain:getModData()[M.KEY] = d
    -- 建出來一定是開著的。伺服器先關好再放到格子上：放上去才關會多送一個同步封包，那時客戶端還沒有這個物件
    if isServer() then curtain:ToggleDoorSilent() end
    local at = -1
    if sq == o:getSquare() then -- 排在開口和它的木板後面：畫出來才在前面，IsoCurtain 也才找得到開口（IsoCurtain.java:422-456）
        local list = sq:getObjects()
        for i = 0, list:size() - 1 do
            local other = list:get(i)
            if other == o or instanceof(other, "IsoBarricade") then at = i + 1 end
        end
    end
    sq:AddSpecialObject(curtain, at)
    if curtain:getObjectIndex() < 0 then return false end
    if isServer() then curtain:transmitCompleteItemToClients() else curtain:ToggleDoorSilent() end
    M.watch(curtain)
    if M.look then M.look(curtain) end -- 單機：換成我們的圖。多人客戶端收到物件時自己換
    return true
end

local function hangDoor(chr, door, d)
    door:getModData()[M.KEY] = d
    if isServer() then door:transmitModData() end
    -- addSheet 會吃掉主背包裡第一張床單（IsoDoor.java:2352-2357）：擺一張替身在最前面給它吃，玩家自己的不動
    local inv = chr:getInventory()
    local items, spare = inv:getItems(), inv:AddItem(SHEET)
    items:set(items:size() - 1, items:get(0))
    items:set(0, spare)
    door:addSheet(chr)
    if spare:getContainer() then inv:Remove(spare) end
    if door:HasCurtains() == nil then
        door:getModData()[M.KEY] = nil
        if isServer() then door:transmitModData() end
        return false
    end
    if door:isCurtainOpen() then door:toggleCurtain() end
    if M.look then M.look(door) end
    return true
end

-- 先掛上去、確定真的在，再扣材料：出了差錯頂多白貼一片，不會白扣東西
function M.hang(chr, o, mat)
    if not M.INFO[mat] or not reaches(chr, o) or not M.canHang(chr, o, mat) then return false end
    local n, tape = M.cost(mat, M.isLarge(o)), M.tape(mat)
    if not M.canPay(chr, mat, n, tape) then return false end
    local hang = instanceof(o, "IsoDoor") and hangDoor or hangWindow
    if not hang(chr, o, { m = mat, n = n }) then
        print("[MinidoracatCoverAnyFor42] could not hang " .. mat .. " at " .. o:getX() .. "," .. o:getY())
        return false
    end
    for _ = 1, n do take(M.nextItem(chr, mat)) end
    for _ = 1, tape do M.nextTape(chr):UseAndSync() end
    buildUtil.setHaveConstruction(o:getSquare(), true) -- 同原版掛床單（ISAddSheetAction.lua:43）
    return true
end

-- 撕下 ----------------------------------------------------------------------------------------------

function M.tear(chr, o)
    local d = M.coverOf(o)
    -- done：這片已經結清。兩個人同時撕、或撕到一半被打壞，第二次不能再退
    if d.done or not reaches(chr, o) then return false end
    local n = M.refund(o)
    if instanceof(o, "IsoDoor") then
        o:getModData()[M.KEY] = nil
        if isServer() then o:transmitModData() end
        o:removeSheet(chr) -- 引擎會塞一張床單到背包最後，收走
        local items = chr:getInventory():getItems()
        local last = items:get(items:size() - 1)
        if last:getFullType() == SHEET then take(last) end
    else
        d.done = true
        o:getSquare():transmitRemoveItemFromSquare(o)
    end
    give(chr, M.INFO[d.m].name, n)
    return true
end

local vanillaRemove = ISRemoveSheetAction.complete
function ISRemoveSheetAction:complete()
    if M.coverOf(self.item) then return M.tear(self.character, self.item) end
    return vanillaRemove(self)
end

-- 被打壞、拆掉 --------------------------------------------------------------------------------------
-- 原版會在地上掉一張床單（IsoDoor.java:1221-1223、ISDestroyStuffAction.lua:221-227、244-247），換成貼上去的材料

-- 那一格地上最後掉的床單，和一共有幾張
local function lastSheet(sq)
    local list, last, n = sq:getWorldObjects(), nil, 0
    for i = 0, list:size() - 1 do
        local item = list:get(i):getItem()
        if item and item:getFullType() == SHEET then last, n = list:get(i), n + 1 end
    end
    return last, n
end

local sledged = nil -- 大錘拆東西的當下是一張表；拆到我們的窗遮布就記一筆
local vanillaDestroy = ISDestroyStuffAction.complete
function ISDestroyStuffAction:complete()
    local sq = self.item and self.item:getSquare()
    if not sq then return vanillaDestroy(self) end
    local _, before = lastSheet(sq)
    sledged = {}
    local result = vanillaDestroy(self)
    local hit = sledged.hit
    sledged = nil
    local sheet, after = lastSheet(sq)
    if hit and after > before then sq:transmitRemoveItemFromSquare(sheet) end
    return result
end

-- 伺服器先送「拿掉物件」的封包才發這個事件（GameServer.java:2913-2919），這時再動同一格，客戶端的物件編號會差一格，
-- 所以記下來等下一個 tick 才掉東西
local fallen = {}
local function onRemoved(o)
    local d = M.coverOf(o)
    if not d or d.done then return end
    local sq, sheet = o:getSquare(), nil
    if instanceof(o, "IsoDoor") then
        -- 大錘拆門、車庫門被打壞都不掉床單
        if o:isDestroyed() and M.doorKind(o) ~= "garage" then sheet = lastSheet(sq) end
    elseif sledged then
        sledged.hit = true
    end
    local n = sq:haveFire() and 0 or M.refund(o) -- 燒掉的沒得退
    d.done = true -- 同一個物件會發好幾次：車庫門每片再發一次（RemoveItemFromSquarePacket.java:158-160）、大錘拆牆連拿兩次
    fallen[#fallen + 1] = { sq = sq, sheet = sheet, name = M.INFO[d.m].name, n = n }
end

local function dropFallen()
    if #fallen == 0 then return end
    local list = fallen
    fallen = {}
    for _, f in ipairs(list) do
        if f.sheet and f.sheet:getObjectIndex() >= 0 then f.sq:transmitRemoveItemFromSquare(f.sheet) end
        scatter(f.sq, f.name, f.n)
    end
end

-- 窗破了報紙就掉；整個窗框沒了，遮布跟著掉下來。破窗沒有 Lua 事件，只能輪流看 ------------------------

-- 還要不要繼續盯這一片
local function check(entry)
    local curtain = entry.curtain
    local d = M.coverOf(curtain)
    if not d or d.done or not M.alive(curtain) then return false end
    local o, loaded = M.openingOf(curtain)
    if not loaded then return true end
    if o and M.sticks(o, d.m) then
        entry.missing = 0
        return true
    end
    -- 換玻璃、搬窗會先拆後裝，中間有一瞬間找不到開口：連兩輪都沒有才算
    entry.missing = entry.missing + 1
    if not o and entry.missing < 2 then return true end
    local sq, n = curtain:getSquare(), M.refund(curtain)
    d.done = true
    sq:transmitRemoveItemFromSquare(curtain)
    scatter(sq, M.INFO[d.m].name, n)
    return false
end

local function inspect()
    for _ = 1, math.ceil(#hung / 30) do
        if #hung == 0 then return end
        cursor = cursor % #hung + 1
        if not check(hung[cursor]) then
            hung[cursor] = hung[#hung]
            hung[#hung] = nil
        end
    end
end

Events.OnTick.Add(inspect)
Events.OnTick.Add(dropFallen)
Events.OnObjectAboutToBeRemoved.Add(onRemoved)
Events.LoadGridsquare.Add(function(sq)
    local list = sq:getSpecialObjects()
    for i = 0, list:size() - 1 do
        local o = list:get(i)
        if instanceof(o, "IsoCurtain") and M.coverOf(o) then M.watch(o) end
    end
end)
