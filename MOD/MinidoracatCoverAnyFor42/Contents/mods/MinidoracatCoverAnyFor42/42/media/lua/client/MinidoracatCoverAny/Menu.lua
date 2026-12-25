-- 右鍵選單：遮起來、整排貼上，並把原版窗簾的選項改成遮布的說法
require "ISUI/ISWorldObjectContextMenu"
require "ISUI/ISInventoryPaneContextMenu"
require "TimedActions/ISMinidoracatCoverAnyAction"

local M = MinidoracatCoverAny
local RED = "<RGB:1,0,0> "

-- 材料直接用遊戲裡的物品名，和背包裡看到的一樣
local function nameOf(mat) return getItemName(M.INFO[mat].name) end

-- 照原版 onAddSheet 的走法；不清掉已經排著的動作，才能連著貼好幾片
local function walkAndCover(chr, o, mat)
    local sq = o:getAddSheetSquare(chr)
    if sq and sq:isFree(false) then
        local walk = ISWalkToTimedAction:new(chr, sq)
        if instanceof(o, "IsoDoor") then walk:setOnComplete(ISWorldObjectContextMenu.restoreDoor, chr, o, o:IsOpen()) end
        ISTimedActionQueue.add(walk)
    elseif not luautils.walkAdjWindowOrDoor(chr, o:getSquare(), o, true) then
        return
    end
    ISTimedActionQueue.add(ISMinidoracatCoverAnyAction:new(chr, o, mat, o:isNorth()))
end

local function onCover(chr, pieces, mat)
    for _, o in ipairs(pieces) do walkAndCover(chr, o, mat) end
end

local function getBack(mat, n)
    if not M.INFO[mat].back then return getText("Tooltip_MinidoracatCoverAny_Lost") end
    return getText("Tooltip_MinidoracatCoverAny_Back", nameOf(mat), n)
end

local function needs(name, have, need)
    return " <LINE> " .. (have >= need and ISInventoryPaneContextMenu.ghs or ISInventoryPaneContextMenu.bhs) .. name .. " " .. have .. "/" .. need
end

-- 五種材料各一項。list＝要遮的那幾片，只有一片也是表；stock＝身上各有多少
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
        local option = sub:addGetUpOption(nameOf(mat), chr, onCover, pieces, mat)
        local icon = getTexture("MinidoracatCoverAny_" .. mat .. "_2") -- 圖包沒載入時是 nil
        option.iconTexture = icon and icon:splitIcon()
        option.toolTip = ISWorldObjectContextMenu.addToolTip()
        if n == 0 then
            option.notAvailable = true
            option.toolTip.description = RED .. getText("Tooltip_MinidoracatCoverAny_NoGlass")
        else
            option.name = option.name .. " x" .. n
            local tape = #pieces * M.tape(mat)
            local lines = getText("Tooltip_craft_Needs") .. ":" .. needs(nameOf(mat), stock[mat], n)
            if tape > 0 then lines = lines .. needs(getText("Tooltip_MinidoracatCoverAny_Tape"), stock.tape, tape) end
            option.notAvailable = stock[mat] < n or stock.tape < tape
            option.toolTip.description = lines .. " <LINE> <LINE> <RGB:1,1,1> " .. getBack(mat, n)
        end
    end
end

-- 點中門窗本身優先；點在它那一格的牆上或地上，就用原版選單自己找到的，和「加床單」一樣點得到。
-- 沒有能遮的就看第二個值：有沒有推拉門、車庫門只差沒關上
local function openingUnder(chr, worldobjects)
    local open = false
    local function fits(o)
        local ok, why = M.canHang(chr, o, nil)
        open = open or why == "open"
        return ok
    end
    for _, o in ipairs(worldobjects) do
        if fits(o) then return o end
    end
    for _, key in ipairs({ "window", "door", "windowFrame", "thumpableWindow" }) do
        local o = ISWorldObjectContextMenu.fetchVars[key]
        if o and fits(o) then return o end
    end
    return nil, open
end

-- 原版的「打開／關上／移除窗簾」：掛的是我們的遮布就改寫
local function rename(menu)
    local changed = false
    for _, option in ipairs(menu.options) do
        local sub = option.subOption and menu:getSubMenu(option.subOption)
        if sub then rename(sub) end
        -- 原版包一層「先站起來」：param1＝真正的函式、param3＝窗簾或門（ISContextMenu.lua:1038-1044）
        local fn, o = option.param1, option.param3
        local d = option.onSelect == menu.onGetUpAndThen and (instanceof(o, "IsoCurtain") or instanceof(o, "IsoDoor")) and M.coverOf(o)
        if d and fn == ISWorldObjectContextMenu.onOpenCloseCurtain then
            option.name = getText(o:isCurtainOpen() and "ContextMenu_MinidoracatCoverAny_Unfold" or "ContextMenu_MinidoracatCoverAny_Fold")
            changed = true
        elseif d and fn == ISWorldObjectContextMenu.onRemoveCurtain then
            local n = M.refund(o)
            local tip = getBack(d.m, n)
            option.name = getText("ContextMenu_MinidoracatCoverAny_Remove", nameOf(d.m))
            option.notAvailable = false
            if n > 0 then
                local chr = getSpecificPlayer(menu.player)
                -- 紙箱的重量寫在圖塊上，不是物品腳本：要用真的物品問（Moveable.java）
                option.notAvailable = not chr:getInventory():hasRoomFor(chr, instanceItem(M.INFO[d.m].name):getActualWeight() * n)
                if option.notAvailable then tip = RED .. getText("IGUI_ToHeavy") end
            end
            option.toolTip = ISWorldObjectContextMenu.addToolTip()
            option.toolTip.description = tip
            changed = true
        end
    end
    if changed then menu:setWidth(menu:calcWidth()) end
end

Events.OnFillWorldObjectContextMenu.Add(function(player, context, worldobjects, test)
    local chr = getSpecificPlayer(player)
    if chr:getVehicle() then return end
    local target, open = openingUnder(chr, worldobjects)
    if test then
        if target then ISWorldObjectContextMenu.setTest() end
        return
    end
    rename(context)
    if open then -- 房子生成時會隨機打開一些門（RBBasic.java:180-189），不講會以為不支援
        local option = context:addOption(getText("ContextMenu_MinidoracatCoverAny_Cover"))
        option.notAvailable = true
        option.toolTip = ISWorldObjectContextMenu.addToolTip()
        option.toolTip.description = RED .. getText("Tooltip_MinidoracatCoverAny_ShutFirst")
    end
    if not target then return end
    local stock = { tape = M.haveTape(chr) } -- 膠帶和每種材料各數一次，單片和整排共用
    for _, mat in ipairs(M.MATS) do stock[mat] = M.have(chr, mat) end
    addMaterials(context, getText("ContextMenu_MinidoracatCoverAny_Cover"), chr, { target }, stock)
    local row = M.row(chr, target)
    if #row > 1 then addMaterials(context, getText("ContextMenu_MinidoracatCoverAny_Row", #row), chr, row, stock) end
end)
