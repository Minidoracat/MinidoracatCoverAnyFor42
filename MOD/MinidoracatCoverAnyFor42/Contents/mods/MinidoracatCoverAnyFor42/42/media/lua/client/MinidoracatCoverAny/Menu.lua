-- 右鍵選單：遮起來、整排貼上、窺視，並把原版窗簾的選項改成遮布的說法
require "ISUI/ISWorldObjectContextMenu"
require "ISUI/ISInventoryPaneContextMenu"
require "TimedActions/ISMinidoracatCoverAnyAction"
require "MinidoracatCoverAny/Peek"

local M = MinidoracatCoverAny
local RED = "<RGB:1,0,0> "
-- 只差一步的提示：遮不了（M.canHang 的第二個值），或門開著掀不了
local ALMOST = { open = "Tooltip_MinidoracatCoverAny_ShutFirst", curtain = "Tooltip_MinidoracatCoverAny_CurtainFirst" }

-- 材料直接用遊戲裡的名字，和背包裡看到的一樣
local function nameOf(mat)
    local info = M.INFO[mat]
    local name = info.label and Translator.getMoveableDisplayName(info.label) or getItemName(info.name)
    -- 烏克蘭文把大小兩種美國旗翻成同一個名字，背包裡大面的後面有這串（Moveable.java:168）
    if mat == "flaguslarge" and name == nameOf("flagus") then return name .. " (1/1)" end
    -- 阿根廷西班牙文把大小兩種紙箱翻成同一個名字
    if mat == "cardlarge" and name == nameOf("card") then return name .. " (" .. getText("UI_optionscreen_Large") .. ")" end
    return name
end

-- 多人：走進門、把門關上了，隊友電腦上的你還差半格沒進來，他的遊戲就替它把門再打開，大家的門都跟著開
-- （PathFindBehavior2.java:1078-1103；原版的走法也一樣）。門開著不能窺視，推拉門、車庫門不能貼，後面排的會全部取消。
-- 所以剛走過那扇門就先轉過去站好，看它真的關著才往下做；又開了就等他那邊走完再關，關了三次還是開就算了
local Shut = ISBaseTimedAction:derive("ISMinidoracatCoverAnyShutAction")
local QUIET, PASS = 300, 600 -- 毫秒：關著這麼久才算關好；又開了隔這麼久再關，他那邊走完半格約 0.4 秒

function Shut:new(chr, door)
    local o = ISBaseTimedAction.new(self, chr)
    o.door, o.tries = door, 0
    return o
end

function Shut:isValid() return true end

function Shut:waitToStart()
    local now, open = getTimestampMs(), self.door:IsOpen()
    self.character:faceThisObjectAlt(self.door)
    -- 走路那個動作先開始下一個動作、才把門關回去（WalkToTimedAction.lua:53-64）：剛走過這扇門的話，第一次問時它還開著
    if open ~= (self.open == true) then self.open, self.at = open, now end
    if open and now - self.at > PASS then
        self.tries, self.at = self.tries + 1, now
        ISWorldObjectContextMenu.restoreDoor(self.character, self.door, false)
    end
    if self.tries > 2 or not open and (not self.at or now - self.at > QUIET and not self.character:shouldBeTurning()) then self:forceComplete() end
    return true
end

-- 照原版 onAddSheet 的走法，走到 sq；那格被佔住就走到旁邊。不清掉已經排著的動作，才能連著貼好幾片
local function walkTo(chr, o, sq)
    if not sq or not sq:isFree(false) then return luautils.walkAdjWindowOrDoor(chr, o:getSquare(), o, true) end
    local walk, door = ISWalkToTimedAction:new(chr, sq), instanceof(o, "IsoDoor")
    if door then walk:setOnComplete(ISWorldObjectContextMenu.restoreDoor, chr, o, o:IsOpen()) end
    ISTimedActionQueue.add(walk)
    if door and isClient() and not o:IsOpen() then ISTimedActionQueue.add(Shut:new(chr, o)) end
    return true
end

local function onCover(chr, pieces, mat)
    for _, o in ipairs(pieces) do
        if walkTo(chr, o, o:getAddSheetSquare(chr)) then ISTimedActionQueue.add(ISMinidoracatCoverAnyAction:new(chr, o, mat, o:isNorth())) end
    end
end

local function onPeek(chr, o)
    if not M.alive(o) or not M.coverOf(o) then return end -- 站起來的時候被人撕掉了
    local door, sq = instanceof(o, "IsoDoor"), nil
    if door then sq = o:getSheetSquare() else sq = o:getSquare() end
    if door and not (sq and sq:isFree(false)) then return end -- 門前還沒載入或被家具佔住：原版也不能掀、不能撕
    if walkTo(chr, o, sq) then ISTimedActionQueue.add(ISMinidoracatCoverAnyPeekAction:new(chr, o)) end
end

local function getBack(mat, n)
    if not M.INFO[mat].back then return getText("Tooltip_MinidoracatCoverAny_Lost") end
    return getText("Tooltip_MinidoracatCoverAny_Back", nameOf(mat), n)
end

local function needs(enough, name, have, need)
    return " <LINE> " .. (enough and ISInventoryPaneContextMenu.ghs or ISInventoryPaneContextMenu.bhs) .. name .. " " .. have .. "/" .. need
end

-- 每種材料一項。list＝要遮的那幾片，只有一片也是表；stock＝身上各有多少
local function addMaterials(context, title, chr, list, stock)
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(context:addOption(title), sub)
    for _, mat in ipairs(M.MATS) do
        local pieces, n = {}, 0
        for _, o in ipairs(list) do
            if M.canHang(chr, o, mat) then
                pieces[#pieces + 1] = o
                n = n + M.cost(mat, M.isLarge(o))
            end
        end
        local water = M.water(mat, n)
        local label = M.INFO[mat].water and getText("ContextMenu_MinidoracatCoverAny_Wet", nameOf(mat)) or nameOf(mat)
        local option = sub:addGetUpOption(label, chr, onCover, pieces, mat)
        local icon = getTexture("MinidoracatCoverAny_" .. M.INFO[mat].art .. "_2") -- 圖包沒載入時是 nil
        option.iconTexture = icon and icon:splitIcon()
        option.toolTip = ISWorldObjectContextMenu.addToolTip()
        if n == 0 then
            option.notAvailable = true
            option.toolTip.description = RED .. getText("Tooltip_MinidoracatCoverAny_NoGlass")
        else
            option.name = option.name .. " x" .. n
            local tape, wet = #pieces * M.tape(mat), stock.water + M.DROP / 10 >= water
            local lines = getText("Tooltip_craft_Needs") .. ":" .. needs(stock[mat] >= n, nameOf(mat), stock[mat], n)
            if tape > 0 then lines = lines .. needs(stock.tape >= tape, getText("Tooltip_MinidoracatCoverAny_Tape"), stock.tape, tape) end
            if water > 0 then
                local litres = stock.water
                if not wet then -- 不夠時捨去尾數，不然差一點點會寫成 1.6L/1.6L（FluidUtil.java:63-70）
                    local step = litres < 1 and 1000 or litres < 10 and 100 or 10
                    litres = math.floor(litres * step) / step
                end
                lines = lines .. needs(wet, getText("Fluid_Name_Water"), FluidUtil.getAmountFormatted(litres), FluidUtil.getAmountFormatted(water))
            end
            option.notAvailable = stock[mat] < n or stock.tape < tape or not wet
            option.toolTip.description = lines .. " <LINE> <LINE> <RGB:1,1,1> " .. getBack(mat, n)
        end
    end
end

-- 點中門窗本身優先；點在它那一格的牆上或地上，就用原版選單自己找到的，和「加床單」一樣點得到。
-- 沒有能遮的就看第二個值：點到的是不是只差一步
local function openingUnder(chr, worldobjects)
    local why = nil
    local function fits(o)
        local ok, reason = M.canHang(chr, o, nil)
        why = why or reason
        return ok
    end
    for _, o in ipairs(worldobjects) do
        if fits(o) then return o end
    end
    for _, key in ipairs({ "window", "door", "windowFrame", "thumpableWindow" }) do
        local o = ISWorldObjectContextMenu.fetchVars[key]
        if o and fits(o) then return o end
    end
    return nil, why
end

-- 「蓋回去」：輪到時已經蓋著就不用做。原版那支是「切換」，再切一次會變成掀開
local function unfold(worldobjects, o, player)
    if o:isCurtainOpen() then ISWorldObjectContextMenu.onOpenCloseCurtain(worldobjects, o, player) end
end

-- 正在窺視的那片：手扶著放下就好，不排隊。一排別的事，窺視就當場結束，手也放掉了
local function onUnfold(menu, _, worldobjects, o, player)
    if not M.endPeek(o, false) then menu:onGetUpAndThen(unfold, worldobjects, o, player) end
end

-- 原版的「打開／關上／移除窗簾」：掛的是我們的遮布就改寫
local function rename(menu)
    local changed = false
    for i = #menu.options, 1, -1 do -- 從後面改起：途中會插新選項，插的位置是照名字從前面找的
        local option = menu.options[i]
        local sub = option.subOption and menu:getSubMenu(option.subOption)
        if sub then rename(sub) end
        -- 原版包一層「先站起來」：param1＝真正的函式、param3＝窗簾或門（ISContextMenu.lua:1038-1044）
        local fn, o = option.param1, option.param3
        local d = option.onSelect == menu.onGetUpAndThen and (instanceof(o, "IsoCurtain") or instanceof(o, "IsoDoor")) and M.coverOf(o)
        if d and fn == ISWorldObjectContextMenu.onOpenCloseCurtain then
            option.name = getText(o:isCurtainOpen() and "ContextMenu_MinidoracatCoverAny_Unfold" or "ContextMenu_MinidoracatCoverAny_Fold")
            if o:isCurtainOpen() then
                option.onSelect = onUnfold
            else -- 和窺視差在哪（殭屍也看得到你），只寫在這裡
                option.notAvailable = M.mustShut(o) -- 布這時看不見，掀了要到關上門才發現少擋一角
                option.toolTip = ISWorldObjectContextMenu.addToolTip()
                option.toolTip.description = option.notAvailable and RED .. getText(ALMOST.open) or getText("Tooltip_MinidoracatCoverAny_Fold")
            end
            if not o:isCurtainOpen() and M.canPeek(o) then
                local peek = menu:insertOptionAfter(option.name, getText("ContextMenu_MinidoracatCoverAny_Peek"), menu, menu.onGetUpAndThen, onPeek, getSpecificPlayer(menu.player), o)
                peek.toolTip = ISWorldObjectContextMenu.addToolTip()
                peek.toolTip.description = getText("Tooltip_MinidoracatCoverAny_Peek")
            end
            changed = true
        elseif d and fn == ISWorldObjectContextMenu.onRemoveCurtain then
            option.name = getText("ContextMenu_MinidoracatCoverAny_Remove", nameOf(d.m))
            option.notAvailable = not M.canCarry(getSpecificPlayer(menu.player), o)
            option.toolTip = ISWorldObjectContextMenu.addToolTip()
            option.toolTip.description = option.notAvailable and RED .. getText("IGUI_ToHeavy") or getBack(d.m, M.refund(o))
            changed = true
        end
    end
    if changed then menu:setWidth(menu:calcWidth()) end
end

Events.OnFillWorldObjectContextMenu.Add(function(player, context, worldobjects, test)
    local chr = getSpecificPlayer(player)
    if chr:getVehicle() then return end
    local target, why = openingUnder(chr, worldobjects)
    if test then
        if target then ISWorldObjectContextMenu.setTest() end
        return
    end
    rename(context)
    if why then -- 房子生成時會隨機打開一些門、掛一些窗簾（RBBasic.java:180-189），不講會以為不支援
        local option = context:addOption(getText("ContextMenu_MinidoracatCoverAny_Cover"))
        option.notAvailable = true
        option.toolTip = ISWorldObjectContextMenu.addToolTip()
        option.toolTip.description = RED .. getText(ALMOST[why])
    end
    if not target then return end
    local stock = { tape = M.haveTape(chr), water = M.haveWater(chr) } -- 膠帶、水和每種材料各數一次，單片和整排共用
    for _, mat in ipairs(M.MATS) do stock[mat] = M.have(chr, mat) end
    addMaterials(context, getText("ContextMenu_MinidoracatCoverAny_Cover"), chr, { target }, stock)
    local row = M.row(chr, target)
    if #row > 1 then addMaterials(context, getText("ContextMenu_MinidoracatCoverAny_Row", #row), chr, row, stock) end
end)
