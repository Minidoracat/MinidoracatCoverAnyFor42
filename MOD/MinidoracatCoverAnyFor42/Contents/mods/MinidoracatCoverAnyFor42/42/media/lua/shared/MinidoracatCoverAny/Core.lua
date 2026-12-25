-- 規則與查詢：材料、開口大小、能不能遮、要多少東西。單機、伺服器、客戶端都會載入；這裡不改世界
require "MinidoracatCoverAny/Openings"
require "TimedActions/ISRemoveSheetAction"

local M = MinidoracatCoverAny

-- 遮布在物件 modData 的鍵：{ m = 材料, n = 付了幾份, t = 什麼時候貼的（認是不是同一片）；
-- 門沒有的：s = 窗的尺寸, b = 貼的時候那兩格已經有幾格燒焦 }
M.KEY = "MinidoracatCoverAny"
M.CURTAIN = "fixtures_windows_curtains_01_" -- 原版窗簾圖塊

-- name＝原版物品；back＝撕下或被打壞時退得回來；one＝一張就夠、不用膠帶；
-- base＝存檔裡寫的原版窗簾（每種 8 張的第一張），拿掉 MOD 之後看到的就是它。避開 16～23：別的遮布 MOD 只認那 8 張
M.MATS = { "news", "card", "bag", "sheet", "tarp" }
M.INFO = {
    news = { name = "Base.Newspaper", base = 48 },
    card = { name = "Base.Mov_CardboardBox", base = 40, back = true },
    bag = { name = "Base.Garbagebag", base = 72, back = true },
    sheet = { name = "Base.Sheet", base = 8, back = true, one = true },
    tarp = { name = "Base.Tarp", base = 0, back = true, one = true },
}

local function option(name) return SandboxVars.MinidoracatCoverAny[name] end

-- 圖塊名拆成組名與編號；沒有名字回 "", -1
function M.tileOf(o)
    local sprite = o:getSprite()
    local group, n = string.match(sprite and sprite:getName() or "", "^(.*)_(%d+)$")
    if not group then return "", -1 end
    return group, tonumber(n)
end

-- 還在世界上。區塊卸載後物件會先留在舊格子裡，要連 chunk 一起看（IsoChunk.java:3297-3298）
function M.alive(o)
    return o:getObjectIndex() >= 0 and o:getSquare():getChunk() ~= nil
end

-- 這個窗簾或門上我們的遮布；沒有就回 nil。o 可以是 nil 或別種物件：多人送來的物件可能剛被拆掉，
-- modData 任何客戶端都改得動，寫在別種物件上的不算
function M.coverOf(o)
    if not (instanceof(o, "IsoCurtain") or (instanceof(o, "IsoDoor") and o:HasCurtains() ~= nil)) then return nil end
    local d = o:hasModData() and o:getModData()[M.KEY]
    if type(d) ~= "table" or not d.m or not M.INFO[d.m] then return nil end
    return d
end

-- 開口 ----------------------------------------------------------------------------------------------

-- 能遮的門：起、訖、種類。Long＝上下都看得穿的旋轉門；slide、garage＝沒有 3D 模型的推拉門、車庫門
local DOORS = {
    fixtures_doors_01 = { 32, 43, "Long", 48, 51, "Long", 108, 111, "slide", 116, 119, "slide" },
    fixtures_doors_02 = { 40, 47, "Long" },
    location_community_police_01 = { 4, 7, "Long" },
    location_restaurant_pileocrepe_01 = { 48, 51, "Long" },
    location_restaurant_pizzawhirled_01 = { 56, 59, "Long" },
    location_restaurant_seahorse_01 = { 48, 51, "Long" },
    location_restaurant_spiffos_01 = { 48, 51, "Long" },
    location_shop_fossoil_01 = { 60, 63, "Long" },
    location_shop_gas2go_01 = { 60, 63, "Long" },
    walls_garage_02 = { 32, 37, "garage", 40, 45, "garage", 48, 53, "garage", 56, 61, "garage" },
}

-- 門的種類；其他看得穿的旋轉門（含別的 MOD 的）是 Half。圍籬門、四片一組的大柵門不收，回 nil
function M.doorKind(door)
    local group, n = M.tileOf(door)
    local list = DOORS[group]
    for i = 1, list and #list or 0, 3 do
        if n >= list[i] and n <= list[i + 1] then return list[i + 2] end
    end
    if not door:canAddCurtain() or door:getProperties():has("DoubleDoor") or string.find(group, "fenc", 1, true) then return nil end
    return "Half"
end

local function isFrame(o)
    return instanceof(o, "IsoWindowFrame") or (instanceof(o, "IsoThumpable") and o:isWindow())
end

-- 那一格、那個方向上的開口：有窗算窗，沒有才算空窗框
function M.openingAt(sq, north)
    local list, frame = sq:getObjects(), nil
    for i = 0, list:size() - 1 do
        local o = list:get(i)
        if instanceof(o, "IsoWindow") then
            if o:isNorth() == north then return o end
        elseif isFrame(o) and o:isNorth() == north then
            frame = o
        end
    end
    return frame
end

-- 遮的是哪個開口、開口在哪一格；門、窗、空窗框就是自己。窗簾的圖塊順序西、東、北、南：東、南兩側的開口在隔壁那格。
-- 第二個值 nil＝隔壁還沒載入，不能當成沒有開口
function M.openingOf(o)
    local sq = o:getSquare()
    if not instanceof(o, "IsoCurtain") then return o, sq end
    local _, n = M.tileOf(o)
    if n % 4 == 1 then sq = getCell():getGridSquare(sq:getX() + 1, sq:getY(), sq:getZ()) end
    if n % 4 == 3 then sq = getCell():getGridSquare(sq:getX(), sq:getY() + 1, sq:getZ()) end
    if not sq then return nil, nil end
    return M.openingAt(sq, o:isNorth()), sq
end

-- 窗或空窗框的尺寸名；別的 MOD 的窗當小窗
function M.shapeOf(o)
    local group, n = M.tileOf(o)
    local digit = string.sub(M.OPENINGS[group] or "", n + 1, n + 1)
    return M.SHAPES[(digit ~= "" and tonumber(digit) or 0) + 1]
end

-- 門、窗、空窗框照自己的大小；掛著的遮布照它遮的開口，開口已經沒了才照它記下來的
function M.isLarge(o)
    if instanceof(o, "IsoDoor") then return M.doorKind(o) ~= "Half" end
    local opening, d = M.openingOf(o), M.coverOf(o)
    return M.LARGE[opening and M.shapeOf(opening) or d and d.s or ""] == true
end

-- 有完好的玻璃可以貼報紙；空窗框、破窗、牢房鐵柵門沒有
function M.hasGlass(o)
    if instanceof(o, "IsoDoor") then return M.tileOf(o) ~= "location_community_police_01" end
    return instanceof(o, "IsoWindow") and not o:isSmashed()
end

function M.sticks(o, mat)
    return mat ~= "news" or not option("NewspaperNeedsGlass") or M.hasGlass(o)
end

-- mat 給 nil：只問這裡能不能遮。第二個值 "open"＝只差沒把門關上
function M.canHang(chr, o, mat)
    local door, window = instanceof(o, "IsoDoor"), instanceof(o, "IsoWindow")
    if not (door or window or isFrame(o)) or o:getObjectIndex() < 0 then return false end
    local stand = o:getAddSheetSquare(chr)
    if o:HasCurtains() ~= nil or not stand then return false end
    if door then
        local kind = M.doorKind(o)
        if not kind then return false end
        -- 推拉門、車庫門開著時，引擎把布的內外側算反（IsoDoor.java:586-605、2337-2349、2426-2454）：要先關上
        if (kind == "slide" or kind == "garage") and o:IsOpen() then return false, "open" end
        -- 門布只能站在它那一格掀或撕，那格被家具佔住就不讓貼，不然貼了拿不下來（ISWorldObjectContextMenu.lua:2117-2125）
        if not stand:isFree(false) then return false end
    elseif window then
        if o:isInvincible() then return false end -- 原版不給打不破的窗任何窗簾選項，掛了就拆不下來
    elseif M.openingAt(o:getSquare(), o:isNorth()) ~= o then
        return false -- 窗框上已經有窗：由那扇窗來遮
    end
    return mat == nil or M.sticks(o, mat)
end

local function slidePiece(x, y, z, north)
    local sq = getCell():getGridSquare(x, y, z)
    local list = sq and sq:getSpecialObjects()
    for i = 0, list and list:size() - 1 or -1 do
        local o = list:get(i)
        if (instanceof(o, "IsoDoor") or instanceof(o, "IsoWindow")) and o:isNorth() == north then
            local group, n = M.tileOf(o)
            if group == "fixtures_doors_01" and n >= 104 and n <= 119 then return o end -- 推拉門與兩旁的固定玻璃
        end
    end
    return nil
end

-- 一起貼的那一排：整扇車庫門，或同一面牆上相連的推拉門與固定玻璃。只回還能遮的，從離 chr 近的那頭排起
function M.row(chr, o)
    local all = {}
    if instanceof(o, "IsoDoor") and M.doorKind(o) == "garage" then
        local door = IsoDoor.getGarageDoorFirst(o)
        while door do
            all[#all + 1] = door
            door = IsoDoor.getGarageDoorNext(door)
        end
    else
        local x, y, z, north = o:getSquare():getX(), o:getSquare():getY(), o:getSquare():getZ(), o:isNorth()
        local dx, dy = north and 1 or 0, north and 0 or 1
        if not slidePiece(x, y, z, north) then return all end
        while slidePiece(x - dx, y - dy, z, north) do x, y = x - dx, y - dy end
        local piece = slidePiece(x, y, z, north)
        while piece do
            all[#all + 1] = piece
            x, y = x + dx, y + dy
            piece = slidePiece(x, y, z, north)
        end
    end
    local out = {}
    for _, piece in ipairs(all) do
        if M.canHang(chr, piece, nil) then out[#out + 1] = piece end
    end
    local function far(piece) return math.abs(piece:getX() + 0.5 - chr:getX()) + math.abs(piece:getY() + 0.5 - chr:getY()) end
    if #out > 1 and far(out[#out]) < far(out[1]) then
        for i = 1, math.floor(#out / 2) do out[i], out[#out + 1 - i] = out[#out + 1 - i], out[i] end
    end
    return out
end

-- 材料 ----------------------------------------------------------------------------------------------

function M.cost(mat, large)
    if M.INFO[mat].one then return 1 end
    return large and option("LargeCost") or option("SmallCost")
end

function M.tape(mat)
    return M.INFO[mat].one and 0 or option("TapeUses")
end

-- 撕下或被打壞時退幾份。物件的 modData 任何客戶端都改得動，所以不超過現在貼一片要的份數
function M.refund(o)
    local d = M.coverOf(o)
    if not M.INFO[d.m].back or type(d.n) ~= "number" or not (d.n >= 1) then return 0 end -- not (>=)：NaN 也擋得掉
    return math.floor(math.min(d.n, M.cost(d.m, M.isLarge(o))))
end

-- 紙箱是可搬家具：收過網路或讀過存檔之後，型別會從 Base.Mov_CardboardBox 變成 Base.trashcontainers_01_24
-- （Moveable.java:380-393），只有圖塊名不變；兩個編號是同一種箱子的兩個朝向
local BOX = { trashcontainers_01_24 = true, trashcontainers_01_25 = true }
local MATCH = {}
for _, mat in ipairs(M.MATS) do
    MATCH[mat] = function(item)
        if item:isFavorite() then return false end
        if mat == "card" then return instanceof(item, "Moveable") and BOX[item:getWorldSprite()] == true end
        if mat == "news" then return luautils.stringStarts(item:getFullType(), M.INFO.news.name) end
        return item:getFullType() == M.INFO[mat].name and (mat ~= "bag" or item:getInventory():isEmpty())
    end
end
local function isTape(item)
    return not item:isFavorite() and item:hasTag(ItemTag.TAPE) and item:getCurrentUses() > 0
end
local function isSmallTape(item)
    return isTape(item) and item:getMaxUses() == 1
end

function M.have(chr, mat)
    return chr:getInventory():getCountEvalRecurse(MATCH[mat])
end

function M.haveTape(chr)
    local list, n = chr:getInventory():getAllEvalRecurse(isTape), 0
    for i = 0, list:size() - 1 do n = n + list:get(i):getCurrentUses() end
    return n
end

function M.canPay(chr, mat, n, tape)
    return M.have(chr, mat) >= n and (tape == 0 or M.haveTape(chr) >= tape)
end

function M.nextItem(chr, mat)
    return chr:getInventory():getFirstEvalRecurse(MATCH[mat])
end

-- 透明膠帶一捲只能用一次，先用它，把能用好幾次的大力膠帶留著
function M.nextTape(chr)
    local inv = chr:getInventory()
    return inv:getFirstEvalRecurse(isSmallTape) or inv:getFirstEvalRecurse(isTape)
end

function M.time(ticks)
    return ticks * option("TimeMultiplier")
end

-- 撕下沿用原版的「拆窗簾」動作，兩端都要改：時間由伺服器再算一次（NetTimedAction.java:75）------------

local vanillaDuration = ISRemoveSheetAction.getDuration
function ISRemoveSheetAction:getDuration()
    local ticks = vanillaDuration(self)
    if ticks > 1 and M.coverOf(self.item) then return M.time(ticks) end
    return ticks
end

-- 認是哪一片；原版窗簾、床單回 false
function M.which(o)
    local d = M.coverOf(o)
    return d and (d.t or true) or false
end

-- 記住要撕的是哪一片：人走過去、或等伺服器動手的時候，門上可能已經換成別人剛貼的。
-- 伺服器收到動作時也會走這裡（NetTimedAction.java:145-174），完成時再比一次，見 World.lua
local vanillaNew = ISRemoveSheetAction.new
function ISRemoveSheetAction:new(character, item)
    local o = vanillaNew(self, character, item)
    o.coverAny = M.which(item)
    return o
end

local vanillaValid = ISRemoveSheetAction.isValid
function ISRemoveSheetAction:isValid()
    -- 多人開始之後交給伺服器決定：遮布一消失 isValid 就變 false，會把後面排的動作清光
    if self.coverAny and isClient() and self:isStarted() then return true end
    return M.which(self.item) == self.coverAny and vanillaValid(self)
end
