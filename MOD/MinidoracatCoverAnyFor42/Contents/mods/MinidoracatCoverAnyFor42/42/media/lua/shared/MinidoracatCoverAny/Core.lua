-- 規則與查詢：材料、開口大小、能不能遮、要多少東西。單機、伺服器、客戶端都會載入；這裡不改世界
require "MinidoracatCoverAny/Openings"

local M = MinidoracatCoverAny

-- 遮布在物件 modData 的鍵：{ m = 材料, n = 付了幾份, t = 什麼時候貼的（認是不是同一片）, s = 貼上時窗的尺寸（畫圖用，門沒有）,
-- done = 已經結清 }
M.KEY = "MinidoracatCoverAny"
M.CURTAIN = "fixtures_windows_curtains_01_" -- 原版窗簾圖塊

-- name＝物品；back＝撕下或被打壞時退得回來；one＝不管開口多大，一份就夠；tape＝要膠帶；water＝每份要幾公升水；
-- as＝貼好之後存成哪一種（不寫就是自己）：同一種東西的另一種貼法，存檔裡分不出來；
-- base＝存檔裡寫的原版窗簾（每種 8 張的第一張），拿掉 MOD 之後看到的就是它。避開 16～23：別的遮布 MOD 只認那 8 張；
-- art＝畫成哪一套圖（不寫就是自己），同一套圖的 base 要一樣；sets＝有幾套圖（不寫就是一套），每套兩款花樣，第二、三套的名字尾巴加 b、c；tiles＝可搬家具在背包裡的圖塊名：組名，再來兩個一組的起訖，不管從哪個方向拿下來的都要列；
-- label＝可搬家具的顯示名（圖塊的 GroupName＋CustomName），物品名和背包裡看到的不一樣才要寫。
-- 順序就是選單的順序；名字會寫進存檔，不能改。Moveables.*＝沒有自己的物品腳本，拿圖塊名造（InventoryItemFactory.java:144-147）
M.MATS = { "news", "newswet", "card", "cardlarge", "cardtorn", "bag", "sheet", "tarp", "flagus", "flaguslarge", "flagky", "tarpbio" }
M.INFO = {
    news = { name = "Base.Newspaper", base = 48, tape = true, sets = 3 },
    newswet = { name = "Base.Newspaper", base = 48, water = 0.2, as = "news", art = "news" },
    card = { name = "Base.Mov_CardboardBox", base = 40, back = true, tape = true, sets = 3, tiles = { "trashcontainers_01_", 24, 25 }, label = "Cartboard Box" },
    -- 20～23 是衣櫃
    cardlarge = { name = "Moveables.furniture_storage_02_16", base = 40, back = true, one = true, tape = true, tiles = { "furniture_storage_02_", 16, 19, 24, 27 }, label = "Cartbox" },
    cardtorn = { name = "Moveables.trashcontainers_01_26", base = 40, back = true, tape = true, sets = 2, tiles = { "trashcontainers_01_", 26, 27 }, label = "Battered Cartboard Box" },
    bag = { name = "Base.Garbagebag", base = 72, back = true, tape = true },
    sheet = { name = "Base.Sheet", base = 8, back = true, one = true },
    tarp = { name = "Base.Tarp", base = 0, back = true, one = true },
    flagus = { name = "Base.Mov_FlagUSA", base = 24, back = true, one = true, tiles = { "walls_decoration_01_", 16, 17 }, label = "Stars n Stripes Flag" },
    flaguslarge = { name = "Base.Mov_FlagUSALarge", base = 24, back = true, one = true, tiles = { "location_military_knox_01_", 8, 13 }, label = "USA Flag", art = "flagus" },
    flagky = { name = "Base.Mov_FlagAdmin", base = 24, back = true, one = true, tiles = { "walls_decoration_01_", 18, 19 }, label = "Administrative Flag" },
    tarpbio = { name = "Base.MinidoracatCoverAny_BioTarp", base = 0, back = true, one = true }, -- 自己做的（scripts/MinidoracatCoverAny_items.txt）
}
for mat, info in pairs(M.INFO) do info.art = info.art or mat end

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

-- 網路送來的這幾欄都是整數。n * 0：擋掉無限大和 NaN
function M.whole(args, ...)
    for _, name in ipairs({ ... }) do
        local n = args[name]
        if type(n) ~= "number" or n * 0 ~= 0 or math.floor(n) ~= n then return false end
    end
    return true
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
    -- 地圖常用的圖塊包：Unofficial Mappers Community Tile Pack、Pert's Party Tiles。
    -- Long 只收有 3D 模型的：沒有模型的整片玻璃門畫不出大張的布，維持 Half
    d_doors_01 = { 8, 11, "Long", 16, 19, "Long", 40, 43, "slide", 48, 51, "slide" },
    d_doors_02 = { 0, 7, "Long", 24, 27, "slide" },
    edit_ddd_RUS_Doors_house_01 = { 4, 7, "Long", 12, 15, "Long", 20, 23, "Long", 28, 31, "Long", 36, 39, "Long",
        44, 47, "Long", 52, 55, "Long", 60, 63, "Long", 68, 71, "Long" },
    industry_railroad_ddd_01 = { 44, 47, "slide", 52, 55, "slide" }, -- 火車車門
    pert_doors_01 = { 4, 7, "Long", 20, 23, "Long" },
    pert_more_dbl_doors_01 = { 88, 111, "Long" },
    pert_more_dbl_doors_02 = { 104, 127, "Long" },
    ["pert_re-phoenix_1"] = { 8, 15, "Long" },
}

local function listed(door)
    local group, n = M.tileOf(door)
    local list = DOORS[group]
    for i = 1, list and #list or 0, 3 do
        if n >= list[i] and n <= list[i + 1] then return list[i + 2] end
    end
    return nil
end
local function isFence(door) return string.find(M.tileOf(door), "fenc", 1, true) ~= nil end

-- 門的種類；其他看得穿的旋轉門（含別的 MOD 的）是 Half。圍籬門、四片一組的大柵門不收，回 nil
function M.doorKind(door)
    local kind = listed(door)
    if kind then return kind end
    if not door:canAddCurtain() or door:getProperties():has("DoubleDoor") or isFence(door) then return nil end
    return "Half"
end

-- 推拉門、車庫門開著：布畫不出來，引擎還把布的內外側算反（IsoDoor.java:586-605、2337-2349、2426-2454），要貼、要掀都得先關上
function M.mustShut(o)
    if not instanceof(o, "IsoDoor") or not o:IsOpen() then return false end
    local kind = M.doorKind(o)
    return kind == "slide" or kind == "garage"
end

local function isFrame(o)
    return instanceof(o, "IsoWindowFrame") or (instanceof(o, "IsoThumpable") and o:isWindow())
end
local function isDoor(o)
    return instanceof(o, "IsoDoor") or (instanceof(o, "IsoThumpable") and o:isDoor())
end

-- 釘得了木板的：窗、空窗框、門。玩家蓋的牆和木箱也有那幾支木板的函式，不能用有沒有函式來認
function M.isOpening(o)
    return instanceof(o, "IsoWindow") or isFrame(o) or isDoor(o)
end

-- 那一格、那個方向上的開口：有窗算窗，沒有才算空窗框；doors＝門也算
function M.openingAt(sq, north, doors)
    local list, frame = sq:getObjects(), nil
    for i = 0, list:size() - 1 do
        local o = list:get(i)
        if instanceof(o, "IsoWindow") or (doors and isDoor(o)) then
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
    return M.openingAt(sq, o:isNorth(), false), sq
end

-- 木板釘在哪個開口上；開口那格還沒載入就回 nil。不用引擎的 getBarricadedObject：釘在外面時，它拿開口那格最後一件方向一樣的，
-- 屋裡窗邊擺的木箱也算（IsoBarricade.java:673-687）
function M.boarded(b)
    local dir, sq = tostring(b:getDir()), b:getSquare()
    if dir == "E" then sq = getCell():getGridSquare(sq:getX() + 1, sq:getY(), sq:getZ()) end
    if dir == "S" then sq = getCell():getGridSquare(sq:getX(), sq:getY() + 1, sq:getZ()) end
    return sq and M.openingAt(sq, dir == "N" or dir == "S", true)
end

-- 窗或空窗框的尺寸名；表裡沒有的當小窗
function M.shapeOf(o)
    local group, n = M.tileOf(o)
    local digit = string.sub(M.OPENINGS[group] or "", n + 1, n + 1)
    return M.SHAPES[(digit ~= "" and tonumber(digit) or 0) + 1]
end

-- 釘在這個開口上的木板、鐵板、鐵條畫多大；圍籬門回 nil，維持原版的圖
function M.boardShape(o)
    if not isDoor(o) then return M.shapeOf(o) end
    if isFence(o) then return nil end
    return listed(o) == "slide" and "slide" or "door"
end

function M.isLarge(o)
    if instanceof(o, "IsoDoor") then return M.doorKind(o) ~= "Half" end
    return M.LARGE[M.shapeOf(o)] == true
end

-- 有完好的玻璃可以貼報紙；空窗框、破窗、牢房鐵柵門、Community Tile Pack 的鐵絲網門沒有
function M.hasGlass(o)
    if instanceof(o, "IsoDoor") then
        local group, n = M.tileOf(o)
        return group ~= "location_community_police_01" and not (group == "d_doors_02" and n >= 72 and n <= 79)
    end
    return instanceof(o, "IsoWindow") and not o:isSmashed()
end

function M.sticks(o, mat)
    local info = M.INFO[mat]
    if not info then return false end
    if info.water then return M.hasGlass(o) end -- 靠水黏的不看設定
    return mat ~= "news" or not option("NewspaperNeedsGlass") or M.hasGlass(o)
end

-- mat 給 nil：只問這裡能不能遮。第二個值＝只差什麼："open" 沒把門關上、"curtain" 原本的窗簾沒拆
function M.canHang(chr, o, mat)
    local door = instanceof(o, "IsoDoor")
    if not (door or instanceof(o, "IsoWindow") or isFrame(o)) or o:getObjectIndex() < 0 then return false end
    if door then
        if not M.doorKind(o) then return false end
    elseif instanceof(o, "IsoWindow") then
        if o:isInvincible() then return false end -- 原版不給打不破的窗任何窗簾選項，掛了就拆不下來
    elseif M.openingAt(o:getSquare(), o:isNorth(), false) ~= o then
        return false -- 窗框上已經有窗：由那扇窗來遮
    end
    local stand, curtain = o:getAddSheetSquare(chr), o:HasCurtains()
    if curtain ~= nil then return false, not M.coverOf(curtain) and "curtain" or nil end
    if not stand then return false end
    if door then
        if M.mustShut(o) then return false, "open" end
        -- 門布只能站在它那一格掀或撕，那格被家具佔住就不讓貼，不然貼了拿不下來（ISWorldObjectContextMenu.lua:2117-2125）
        if not stand:isFree(false) then return false end
    end
    return mat == nil or M.sticks(o, mat)
end

-- 原版床單要不要畫成這個開口的大小（只有客戶端問；o 給 nil＝問窗）。裝了 Fitted Sheets，窗上的由它換成自己的物件，我們只管門
function M.fitsSheet(o)
    return option("FitSheets") and (instanceof(o, "IsoDoor") or not FittedSheets)
end

-- 這片遮布能不能拿來窺視（只有客戶端問）。分割畫面不給：引擎把殭屍的「不理人」記在殭屍身上，會連另一個玩家也不理。
-- 設定直接問引擎：單人玩到一半改沙盒，SandboxVars 停在舊值（ISServerSandboxOptionsUI.lua:738-740）
function M.canPeek(o)
    return getSandboxOptions():getOptionByName("MinidoracatCoverAny.AllowPeek"):getValue() and getNumActivePlayers() == 1
        and not (instanceof(o, "IsoDoor") and o:IsOpen())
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
    return M.INFO[mat].tape and option("TapeUses") or 0
end

-- n 份要幾公升水
function M.water(mat, n)
    return (M.INFO[mat].water or 0) * n
end

-- 撕下或被打壞時退幾份：付幾份退幾份。不看開口現在多大：大窗框貼好之後可能又裝了小窗。
-- 物件的 modData 任何客戶端都改得動，所以不超過現在的設定裡最貴的份數
function M.refund(o)
    local d = M.coverOf(o)
    if not M.INFO[d.m].back or type(d.n) ~= "number" or not (d.n >= 1) then return 0 end -- not (>=)：NaN 也擋得掉
    return math.floor(math.min(d.n, math.max(M.cost(d.m, true), M.cost(d.m, false))))
end

-- 退回來的背不背得動。紙箱的重量寫在圖塊上，不是物品腳本：要用真的物品問（Moveable.java）
function M.canCarry(chr, o)
    local n = M.refund(o)
    return n == 0 or chr:getInventory():hasRoomFor(chr, instanceItem(M.INFO[M.coverOf(o).m].name):getActualWeight() * n)
end

-- 紙箱和旗子是可搬家具：收過網路或讀過存檔之後，型別會從 Base.Mov_CardboardBox 變成 Base.trashcontainers_01_24
-- （Moveable.java:380-393），只有圖塊名不變
local MATCH = {}
for _, mat in ipairs(M.MATS) do
    local tiles, known = M.INFO[mat].tiles, {}
    for i = 2, tiles and #tiles or 0, 2 do
        for n = tiles[i], tiles[i + 1] do known[tiles[1] .. n] = true end
    end
    MATCH[mat] = MATCH[M.INFO[mat].as or mat] or function(item)
        if item:isFavorite() then return false end
        if tiles then return instanceof(item, "Moveable") and known[item:getWorldSprite()] == true end
        if mat == "news" then return luautils.stringStarts(item:getFullType(), M.INFO.news.name) end
        -- 垃圾桶裡翻到的是另一種物品（Bag_TrashBag），名字和圖示都一樣：跟原版的集雨桶一樣照標籤認
        if mat == "bag" then return instanceof(item, "InventoryContainer") and item:hasTag(ItemTag.GARBAGE_BAG) and item:getInventory():isEmpty() end
        return item:getFullType() == M.INFO[mat].name
    end
end
local function isTape(item)
    return not item:isFavorite() and item:hasTag(ItemTag.TAPE) and item:getCurrentUses() > 0
end
local function isSmallTape(item)
    return isTape(item) and item:getMaxUses() == 1
end
-- 水、髒水、氣泡水；混了別的（漂白水）就不算。倒不出來、加不進去的（整台搬走的飲水機）也不算：
-- 客戶端收到新的水量時先清空再加回去，這種加不回去，會看到整桶不見（FluidContainer.java:179-194、898-906）
local function isWater(item)
    local can = not item:isFavorite() and item:getFluidContainer()
    return can and can:canPlayerEmpty() and not can:isInputLocked() and can:isWaterOnlySource()
end

function M.have(chr, mat)
    return chr:getInventory():getCountEvalRecurse(MATCH[mat])
end

function M.haveTape(chr)
    local list, n = chr:getInventory():getAllEvalRecurse(isTape), 0
    for i = 0, list:size() - 1 do n = n + list:get(i):getCurrentUses() end
    return n
end

-- 身上一共幾公升水，和裝著水的東西
function M.haveWater(chr)
    local list, litres = chr:getInventory():getAllEvalRecurse(isWater), 0
    for i = 0, list:size() - 1 do litres = litres + list:get(i):getFluidContainer():getAmount() end
    return litres, list
end

-- 引擎用單精度算水，2 公升扣九次 0.2 之後剩 0.19999988；髒水混乾淨水，每瓶剩不到 0.1 毫升的還會各自清掉（FluidContainer.java:697-706），
-- 整排貼會一瓶一瓶累積。所以貼每一片時差 5 毫升以內當成夠；選單只讓十分之一，剩下的留給途中清掉的
M.DROP = 0.005

function M.canPay(chr, mat, n)
    local tape, water = M.tape(mat), M.water(mat, n)
    return M.have(chr, mat) >= n and (tape == 0 or M.haveTape(chr) >= tape)
        and (water == 0 or M.haveWater(chr) + M.DROP >= water)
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

-- 木板 ----------------------------------------------------------------------------------------------

-- 最外面那片還剩幾點，超過 1,000 的只說 1,000；鐵板、鐵條就是整塊。木板引擎只給幾成，乘回來會多一點點小數，要四捨五入：
-- 剩 3 點不能算成 3.00000003，多捶一下
function M.boardLeft(b)
    return b:getNumPlanks() == 0 and b:getHealth() or math.floor(b:getThumpCondition() * 1000 + 0.5)
end

-- 連線時，殭屍打木板的傷由伺服器統一扣（BoardDamage.lua、BoardGuard.lua）。原版每台電腦各扣各的，伺服器那份沒人扣（ThumpState.java:110）：
-- 大家看到的不一樣，走遠再回來又像新的。只在核對過的遊戲版本做：原版哪天自己修好了，兩邊一起扣會快一倍。遊戲更新後照知識庫 api-sources.md
-- 「木板」重新核對，再改這個數字
M.GAME = "42.23.0"
