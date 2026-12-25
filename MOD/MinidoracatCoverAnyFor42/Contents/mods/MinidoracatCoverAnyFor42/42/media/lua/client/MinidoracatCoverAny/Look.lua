-- 長相：單機與多人客戶端把遮布畫成對應的材料。規則在 shared/MinidoracatCoverAny/Core.lua
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local TILE = "MinidoracatCoverAny_"
local DIRTY = 256 -- FBORenderChunk 的「物件改變」旗標
local ready = false -- 圖塊都載入了才換圖；沒有就照原版窗簾顯示，功能不受影響

local ORDER = {}
for i, shape in ipairs(M.SHAPES) do ORDER[shape] = i - 1 end

-- 兩款花樣照位置輪流，隔壁一定不同
local function variant(o) return (math.floor(o:getX()) + math.floor(o:getY())) % 2 end

-- 存檔只寫圖塊編號（IsoObject.java:1105-1114、IsoCurtain.java:146-151）。讓我們的圖塊「對外報」原版窗簾的編號，
-- 單機存進去的就是原版窗簾，拿掉 MOD 也讀得回來；查編號時仍然對到原版那張
Events.OnLoadedTileDefinitions.Add(function(manager)
    local last = IsoSpriteManager.instance:getNamedMap():get(TILE .. "tarp_" .. (#M.SHAPES * 16 - 1))
    ready = last ~= nil and not last:hasNoTextures()
    if not ready then
        print("[MinidoracatCoverAnyFor42] tiles are missing; covers will look like vanilla curtains")
        return
    end
    for _, mat in ipairs(M.MATS) do
        for n = 0, #M.SHAPES * 16 - 1 do
            local vanilla = getSprite(M.CURTAIN .. (M.INFO[mat].base + n % 8))
            local id = vanilla:getID()
            IsoSprite.setSpriteID(manager, id, getSprite(TILE .. mat .. "_" .. n))
            IsoSprite.setSpriteID(manager, id, vanilla)
        end
    end
end)

-- 窗 ------------------------------------------------------------------------------------------------
-- 原位換成一個用我們圖塊的 IsoCurtain：物件順序不變、不送封包，開關與同步照原版

local pending = {}

local function dress(curtain)
    local d = M.coverOf(curtain)
    local group, side = M.tileOf(curtain)
    if not d or not M.alive(curtain) or luautils.stringStarts(group, "MinidoracatCoverAny") then return end
    local n = ((ORDER[d.s] or 0) * 2 + variant(curtain)) * 8 + side % 4 + 4
    local sq = curtain:getSquare()
    local new = IsoCurtain.new(getCell(), sq, TILE .. d.m .. "_" .. n, curtain:isNorth())
    for key, value in pairs(curtain:getModData()) do new:getModData()[key] = value end
    sq:getObjects():set(curtain:getObjectIndex(), new)
    local list = sq:getSpecialObjects()
    for i = 0, list:size() - 1 do
        if list:get(i) == curtain then list:set(i, new) end
    end
    new:syncIsoObject(true, curtain:IsOpen() and 1 or 0, nil) -- true＝當成收到別人的狀態：設開關、重算視線，不送封包
    if M.watch then M.watch(new) end -- 單機：換過的物件要重新登記
end

-- 門 ------------------------------------------------------------------------------------------------
-- 門第一次畫布時會把 8 張圖塊鎖死在門物件上（IsoDoor.java:2222-2240），之後拿掉再掛也不換。
-- 所以每扇掛了布的門先鎖到自己專用的 8 張「槽位」圖塊，換材料只改槽位的內容；原版床單也要先鎖，之後才換得了

-- shortcut: 附近每組最多 64 扇門同時有布（圖塊數固定，見 scripts/covers/build.py），再多的顯示成原版床單；不夠就加圖塊
local SLOTS = 64
local used = { swing = {}, north = {}, west = {} } -- 槽位 → 現在由哪一筆決定它長什麼樣
local covered, known = {}, {}                      -- 有布（或有過布）的門：清單、門 → true
local bare, cursor = {}, 0                         -- 還沒掛過布的門

local modId
local function model(n)
    local manager = SpriteModelManager.getInstance()
    if not modId then
        local ids = manager:getModIDs()
        for i = 0, ids:size() - 1 do
            -- 排在後面的 MOD 會把前面的設定全抄一份（SpriteModels.java:66-79），圖塊認的是第一份（SpriteModelsFile.java:267-278）
            if manager:findTileset(ids:get(i), TILE .. "swing") then modId = ids:get(i) break end
        end
    end
    return manager:getTileProperties(modId, TILE .. "swing", n % 8, math.floor(n / 8))
end

-- 把槽位的 8 張換成這扇門現在的材料
local function skin(s)
    if not s.at then return end
    local owner = used[s.group][s.at]
    if owner ~= s then -- 沒布的時候槽位借給別扇了：那扇的布還在，兩扇只能長得一樣；拆掉了就拿回來
        if owner and owner.door:HasCurtains() ~= nil then return end
        used[s.group][s.at], s.look = s, nil
    end
    local d = M.coverOf(s.door)
    local look = d and d.m or "vanilla"
    if look == s.look then return end
    s.look = look
    local v, kind = variant(s.door), M.doorKind(s.door)
    for i = 0, 7 do
        local n, picture = s.at * 8 + i, M.CURTAIN .. (16 + i)
        if s.group == "swing" then
            local name = i < 4 and "Base.SheetDoorClosed" or "Base.SheetDoorOpen"
            if d then
                name = "Base.MinidoracatCoverAny" .. kind .. (i < 4 and "" or "Folded") .. "_" .. d.m .. v
                picture = TILE .. d.m .. "_" .. (v * 8 + i)
            end
            model(n):setModelScriptName(name)
        elseif d then
            local g = (kind == "garage" and 2 or 0) + (s.group == "west" and 1 or 0)
            picture = TILE .. "door_" .. d.m .. "_" .. ((g * 2 + v) * 8 + i)
        end
        -- 旋轉門畫的是模型，但原版選單會拿這張圖當圖示，沒有圖整個選單會斷掉（ISWorldObjectContextMenuLogic.java:2346-2349）
        getSprite(TILE .. s.group .. "_" .. n):LoadSingleTexture(picture)
    end
    s.door:invalidateRenderChunkLevel(DIRTY)
end

local function claim(door)
    if known[door] then return end
    known[door] = true
    local kind, group = M.doorKind(door), "swing"
    if kind == "slide" or kind == "garage" then group = door:isNorth() and "north" or "west" end
    local s = { door = door, group = group, has = true }
    covered[#covered + 1] = s
    local busy = {} -- 槽位 → 鎖在上面的門現在有沒有布；沒有門鎖著的不在表裡
    for _, other in ipairs(covered) do
        if other.group == group and other.at then busy[other.at] = busy[other.at] or other.door:HasCurtains() ~= nil end
    end
    local at, idle
    for i = 0, SLOTS - 1 do
        if busy[i] == nil then at = i break end
        if not busy[i] then idle = i end
    end
    at = at or idle -- 沒有空的，就借布已經拆掉的那扇的
    if not at then
        print("[MinidoracatCoverAnyFor42] too many covered doors nearby; this one looks like a plain sheet")
        return
    end
    local map, vanilla = IsoSpriteManager.instance:getNamedMap(), {}
    for i = 0, 7 do -- 那 8 個原版名字暫時指到槽位，鎖完立刻還原
        local key = M.CURTAIN .. (16 + i)
        vanilla[key] = map:get(key)
        map:put(key, map:get(TILE .. group .. "_" .. (at * 8 + i)))
    end
    pcall(function() door:getCurtainSprite() end)
    for key, sprite in pairs(vanilla) do map:put(key, sprite) end
    local got = door:getCurtainSprite()
    if not luautils.stringStarts(got and got:getName() or "", TILE .. group) then return end -- 已經被原版圖鎖住
    s.at = at
    used[group][at] = s
    skin(s)
end

local function track(door)
    if known[door] or not M.doorKind(door) then return end
    if door:HasCurtains() ~= nil then claim(door) else bare[#bare + 1] = door end
end

-- 多人拆布：客戶端的 removeSheet(null) 在重算之前就丟例外（IsoDoor.java:2381-2387），照單機補做
local function refreshRemoved(door)
    door:getSquare():RecalcProperties()
    invalidateLighting()
    door:invalidateVispolyChunkLevel()
    door:invalidateRenderChunkLevel(DIRTY)
end

local function remove(list, i)
    list[i] = list[#list]
    list[#list] = nil
end

-- 門布到達客戶端沒有 Lua 事件，而且要趕在第一次畫出來之前鎖好，所以每個 tick 都問
local function tick()
    if #pending > 0 then
        local list = pending
        pending = {}
        for _, curtain in ipairs(list) do dress(curtain) end
    end
    for i = #covered, 1, -1 do
        local s = covered[i]
        if not M.alive(s.door) then
            known[s.door] = nil
            if s.at and used[s.group][s.at] == s then used[s.group][s.at] = nil end
            remove(covered, i)
        else
            local has = s.door:HasCurtains() ~= nil
            if s.has and not has and isClient() then refreshRemoved(s.door) end
            s.has = has
            if has then skin(s) end
        end
    end
    for i = #bare, 1, -1 do
        if bare[i]:HasCurtains() ~= nil then
            local door = bare[i]
            remove(bare, i)
            claim(door)
        end
    end
    for _ = 1, math.ceil(#bare / 60) do -- 離開載入範圍的門輪流清掉
        if #bare > 0 then
            cursor = cursor % #bare + 1
            if not M.alive(bare[cursor]) then remove(bare, cursor) end
        end
    end
end

-- World.lua 掛好就叫這支（單機）；多人客戶端由下面的事件叫
function M.look(o)
    if not ready then return end
    if instanceof(o, "IsoDoor") then track(o)
    elseif instanceof(o, "IsoCurtain") and M.coverOf(o) then pending[#pending + 1] = o end
end

Events.LoadGridsquare.Add(function(sq)
    local list = sq:getSpecialObjects()
    for i = 0, list:size() - 1 do M.look(list:get(i)) end
end)
Events.OnObjectAdded.Add(M.look)
Events.OnGameStart.Add(function() Events.OnTick.Add(tick) end) -- 排在最後，才接得到別人在 OnTick 裡掛的
