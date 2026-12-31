-- 誰說了算的那一端（單機、伺服器）：貼上、撕下、打壞退料、沒了支撐就掉、窺視完重送布的狀態；拆下鐵條還幾點耐久
if isClient() then return end -- 多人客戶端也會載入 media/lua/server
require "MinidoracatCoverAny/Core"
require "TimedActions/ISAddSheetAction"
require "TimedActions/ISDestroyStuffAction"
require "Moveables/ISMoveableSpriteProps"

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
        local item = inv:AddItem(instanceItem(fullType)) -- 直接給名字的話，沒有物品腳本的（Moveables.*）會回 nil（ItemContainer.java:606-609）
        if isServer() then sendAddItemToContainer(inv, item) end
    end
end

-- 用掉這麼多水，髒的先用
local function pour(chr, litres)
    if litres == 0 then return end
    local _, list = M.haveWater(chr)
    for _, tainted in ipairs({ true, false }) do
        for i = 0, list:size() - 1 do
            local can = list:get(i):getFluidContainer()
            if litres > M.DROP and not can:isEmpty() and can:isTainted() == tainted then
                local used = math.min(can:getAmount(), litres)
                litres = litres - used
                can:adjustAmount(can:getAmount() - used)
                sendItemStats(list:get(i)) -- 只有伺服器會真的送
            end
        end
    end
end

local function scatter(sq, fullType, n)
    for _ = 1, n do sq:AddWorldInventoryItem(fullType, ZombRandFloat(0.2, 0.8), ZombRandFloat(0.2, 0.8), 0) end
end

-- 沒坐車、同一層、離不到三格、不是別人的安全屋。窗的遮布可能掛在隔壁格：開口那格與遮布那格（other）都要問，還沒載入就先不動
local function reaches(chr, o, other)
    local dx, dy = chr:getX() - o:getX() - 0.5, chr:getY() - o:getY() - 0.5
    return not chr:getVehicle() and math.floor(chr:getZ()) == math.floor(o:getZ()) and dx * dx + dy * dy <= 9
        and SafeHouse.isSafehouseAllowInteract(o:getSquare(), chr)
        and other ~= nil and SafeHouse.isSafehouseAllowInteract(other, chr)
end

local function scorched(sq) return sq ~= nil and sq:has(IsoFlagType.burntOut) end

-- 貼上 ----------------------------------------------------------------------------------------------

local hung, cursor = {}, 0 -- 掛在窗上的遮布，輪流檢查
function M.watch(curtain) hung[#hung + 1] = { curtain = curtain, missing = 0 } end

-- 掛上去，回掛著布的那個物件；引擎沒掛成就回 nil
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
    if curtain:getObjectIndex() < 0 then return nil end
    if isServer() then curtain:transmitCompleteItemToClients() else curtain:ToggleDoorSilent() end
    M.watch(curtain)
    return curtain
end

local function hangDoor(chr, door, d)
    door:getModData()[M.KEY] = d
    if isServer() then door:transmitModData() end
    -- addSheet 會吃掉主背包裡第一張床單（IsoDoor.java:2352-2357）：在最前面塞一張替身給它吃，玩家自己的和順序都不動
    local inv = chr:getInventory()
    local items, spare = inv:getItems(), inv:AddItem(SHEET)
    for i = items:size() - 1, 1, -1 do items:set(i, items:get(i - 1)) end
    items:set(0, spare)
    door:addSheet(chr)
    if spare:getContainer() then inv:Remove(spare) end
    if door:HasCurtains() == nil then
        door:getModData()[M.KEY] = nil
        if isServer() then door:transmitModData() end
        return nil
    end
    if door:isCurtainOpen() then door:toggleCurtain() end
    return door
end

local lastT = 0 -- 上一片的貼上時間

-- 先掛上去、確定真的在，再扣材料：出了差錯頂多白貼一片，不會白扣東西
function M.hang(chr, o, mat)
    if not M.INFO[mat] or not M.canHang(chr, o, mat) or not reaches(chr, o, o:getAddSheetSquare(chr)) then return false end
    local n = M.cost(mat, M.isLarge(o))
    if not M.canPay(chr, mat, n) then return false end
    local hang = instanceof(o, "IsoDoor") and hangDoor or hangWindow
    lastT = math.max(getTimestampMs(), lastT + 1) -- 撕的時候靠它認是不是同一片，同一毫秒貼的也要不一樣
    local cover = hang(chr, o, { m = M.INFO[mat].as or mat, n = n, t = lastT })
    if not cover then
        print("[MinidoracatCoverAnyFor42] could not hang " .. mat .. " at " .. o:getX() .. "," .. o:getY())
        return false
    end
    for _ = 1, n do take(M.nextItem(chr, mat)) end
    for _ = 1, M.tape(mat) do M.nextTape(chr):UseAndSync() end
    pour(chr, M.water(mat, n))
    buildUtil.setHaveConstruction(o:getSquare(), true) -- 同原版掛床單（ISAddSheetAction.lua:43）
    if M.look then M.look(cover) end -- 單機：換成我們的圖，放在扣完料之後。多人客戶端收到物件時自己換
    return true
end

-- 原版掛床單完成時只看自己要放的那一側（IsoWindow.java:698）：兩個人從兩邊同時掛會疊成兩片，有遮布就什麼都不做。
-- 回 true 同原版遇到已經有窗簾的時候：回 false 會讓慢一步的人連後面排的動作都被清掉（ISBaseTimedAction.lua:63-65）。
-- 門的記錄寫在門上，布不在了記錄可能還在（拿掉 MOD 的時候拆的）：掛真床單前清掉，不然會把床單認成以前那片遮布
local vanillaAdd = ISAddSheetAction.complete
function ISAddSheetAction:complete()
    local o = self.item
    if o and M.coverOf(o:HasCurtains()) then return true end
    if instanceof(o, "IsoDoor") and o:hasModData() and o:getModData()[M.KEY] then
        o:getModData()[M.KEY] = nil
        if isServer() then o:transmitModData() end
    end
    local result = vanillaAdd(self)
    if M.look and o then M.look(o:HasCurtains()) end -- 單機：床單換成這個開口的大小
    return result
end

-- 撕下 ----------------------------------------------------------------------------------------------

function M.tear(chr, o)
    local d = M.coverOf(o)
    local _, beside = M.openingOf(o)
    -- done：這片已經結清。兩個人同時撕、或撕到一半被打壞，第二次不能再退
    if d.done or not reaches(chr, o, beside) then return false end
    local n, fits = M.refund(o), M.canCarry(chr, o)
    if instanceof(o, "IsoDoor") then
        o:getModData()[M.KEY] = nil
        if isServer() then o:transmitModData() end
        local items = chr:getInventory():getItems()
        local before = items:size()
        o:removeSheet(chr) -- 引擎會塞一張床單到背包最後，收走
        if items:size() > before then take(items:get(before)) end
    else
        d.done = true
        o:getSquare():transmitRemoveItemFromSquare(o)
    end
    -- 選單只擋得住「現在就背不動」；一口氣排好幾片，撕到後面背不動的就放在腳邊
    if fits then give(chr, M.INFO[d.m].name, n) else scatter(chr:getCurrentSquare(), M.INFO[d.m].name, n) end
    return true
end

-- 伺服器上的遮布用的是原版窗簾的圖塊，原版能當家具搬走或拆解，會另外給一份東西。正常的客戶端看不到這兩個選項，
-- 改過的客戶端能靠它一直刷，所以在最後一步擋掉
local vanillaPickUp = ISMoveableSpriteProps.pickUpMoveableInternal
function ISMoveableSpriteProps:pickUpMoveableInternal(chr, sq, o, sprInstance, spriteName, createItem, rotating)
    if instanceof(o, "IsoCurtain") and M.coverOf(o) then return nil end
    return vanillaPickUp(self, chr, sq, o, sprInstance, spriteName, createItem, rotating)
end
local vanillaScrap = ISMoveableSpriteProps.scrapObjectInternal
function ISMoveableSpriteProps:scrapObjectInternal(chr, scrapDef, sq, o, scrapResult, chance, perkName)
    if instanceof(o, "IsoCurtain") and M.coverOf(o) then return 0 end
    return vanillaScrap(self, chr, scrapDef, sq, o, scrapResult, chance, perkName)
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
-- 所以記下來等下一個 tick 才掉東西。
-- 燒掉的不退，引擎拿掉的才算燒掉：窗起火會連隔壁格的窗簾一起拿掉，整格燒完才標焦黑（IsoGridSquare.java:6203-6208、6533）。
-- 所以遮布那格 sq、開口那格 beside 有一格這時還沒焦、下一個 tick 焦了，就是燒掉的。這時早就焦了的不算：火被撲滅也會留下焦黑，布還好好的（:8997-9002）
local fallen = {}
local function onRemoved(o)
    local d = M.coverOf(o)
    if not d or d.done then return end
    local sq, sheet = o:getSquare(), nil
    local _, beside = M.openingOf(o)
    if instanceof(o, "IsoDoor") then
        -- 大錘拆門、車庫門被打壞都不掉床單
        if o:isDestroyed() and M.doorKind(o) ~= "garage" then sheet = lastSheet(sq) end
    elseif sledged then
        sledged.hit = true
    end
    fallen[#fallen + 1] = {
        sq = sq, beside = beside, sqOld = scorched(sq), besideOld = scorched(beside),
        sheet = sheet, name = M.INFO[d.m].name, n = M.refund(o),
    }
    d.done = true -- 同一個物件會發好幾次：車庫門每片再發一次（RemoveItemFromSquarePacket.java:158-160）、大錘拆牆連拿兩次
end

local function dropFallen()
    if #fallen == 0 then return end
    local list = fallen
    fallen = {}
    for _, f in ipairs(list) do
        if f.sheet and f.sheet:getObjectIndex() >= 0 then f.sq:transmitRemoveItemFromSquare(f.sheet) end
        local burnt = not f.sqOld and scorched(f.sq) or not f.besideOld and scorched(f.beside)
        if not burnt then scatter(f.sq, f.name, f.n) end
    end
end

-- 窗破了報紙就掉；整個窗框沒了，遮布跟著掉下來。破窗沒有 Lua 事件，只能輪流看 --------------------------

-- 還要不要繼續盯這一片
local function check(entry)
    local curtain = entry.curtain
    local d = M.coverOf(curtain)
    if not d or d.done or not M.alive(curtain) then return false end
    local o, there = M.openingOf(curtain)
    if not there then return true end
    if o and M.sticks(o, d.m) then
        entry.missing = 0
        return true
    end
    -- 換玻璃會先拆舊的再裝新的：連兩輪都沒有才算。一輪最少 1 個 tick
    entry.missing = entry.missing + 1
    if not o and entry.missing < 2 then return true end
    local sq, n = curtain:getSquare(), M.refund(curtain)
    d.done = true
    sq:transmitRemoveItemFromSquare(curtain)
    scatter(sq, M.INFO[d.m].name, n)
    return false
end

-- 一秒最多看 30 次、每次三十分之一，約一秒看完一輪。照時間算，不然畫面越快的電腦看越多次；
-- 也不要攤成每格看一兩片，那樣比一次看一批更花時間（coverany-fpsdry4）
local looked = 0
local function inspect()
    local now = getTimestampMs()
    if math.abs(now - looked) < 33 then return end
    looked = now
    for _ = 1, math.ceil(#hung / 30) do
        if #hung == 0 then return end
        cursor = cursor % #hung + 1
        if not check(hung[cursor]) then
            hung[cursor] = hung[#hung]
            hung[#hung] = nil
        end
    end
end

-- 拆下鐵條 ------------------------------------------------------------------------------------------
-- 引擎把 max 寫成 min（IsoBarricade.java:180；木板 :114、鐵板 :222 是對的），拆回來三根都只剩 1 點耐久，傷重的還是 0 點。滿血也拿
-- 3,000 來除，釘上去算的是 5,000（:159）。照木板、鐵板的算法還；第二、三根是原版照第一根抄的（ISUnbarricadeAction.lua:120-131）。
-- 引擎給超過 1 點就不動：它自己修好了，或別的 MOD 改過了（修正模組用同一個算法）
local boards = __classmetatables[IsoBarricade.class].__index
local vanillaBars = boards.removeMetalBar
function boards.removeMetalBar(b, ...)
    local left = b:getHealth() -- 拆掉就問不到了
    local bar = vanillaBars(b, ...)
    if bar and bar:getCondition() <= 1 then
        bar:setCondition(math.floor(math.max(bar:getConditionMax() * math.min(left / 5000, 1), 1)))
    end
    return bar
end

-- 窺視 ----------------------------------------------------------------------------------------------
-- 窺視時布只在那個人自己的遊戲裡打開（client 的 Peek.lua），結束時他那邊一律蓋回去。途中有人真的把它掀開的話他看不出來，
-- 所以結束時問一次：真的掀開著就把狀態再送一遍。這裡不改布，所以窺視被關掉也照回：關掉的當下正在看的人，布會馬上蓋回去
local asked = {} -- 玩家 → 上次問的時間
Events.OnClientCommand.Add(function(module, command, player, args)
    if module ~= M.KEY or command ~= "peeked" or type(args) ~= "table" or not M.whole(args, "x", "y", "z", "t") then return end
    -- 重送是送給每個人的：只理就在旁邊的，也不讓人一直問（正常的兩次窺視至少隔 500 毫秒，網路會讓它們靠近一點）
    local name, now = player:getUsername(), getTimestampMs()
    if math.abs(player:getX() - args.x) > 5 or math.abs(player:getY() - args.y) > 5 or math.floor(player:getZ()) ~= args.z
        or now - (asked[name] or 0) < 100 then return end
    asked[name] = now
    local sq = getCell():getGridSquare(args.x, args.y, args.z)
    local list = sq and sq:getSpecialObjects()
    for i = 0, list and list:size() - 1 or -1 do
        local o = list:get(i)
        local d = M.coverOf(o)
        if d and d.t == args.t and o:isCurtainOpen() then -- 認是不是同一片，不認排第幾個：途中釘了木板，順序就變了
            if instanceof(o, "IsoDoor") then o:transmitSetCurtainOpen(true) else o:syncIsoObject(false, 1, nil) end
        end
    end
end)

Events.OnTick.Add(inspect)
Events.OnTick.Add(dropFallen)
Events.OnObjectAboutToBeRemoved.Add(onRemoved)
Events.LoadGridsquare.Add(function(sq)
    local list = sq:getSpecialObjects()
    for i = 0, list:size() - 1 do
        local o = list:get(i)
        local d = M.coverOf(o)
        if d and d.peek then -- 單機窺視到一半當掉的存檔：布其實是蓋著的
            d.peek = nil
            if instanceof(o, "IsoDoor") then o:setCurtainOpen(false) else o:syncIsoObject(true, 0, nil) end
        end
        if d and instanceof(o, "IsoCurtain") then M.watch(o) end
    end
end)
