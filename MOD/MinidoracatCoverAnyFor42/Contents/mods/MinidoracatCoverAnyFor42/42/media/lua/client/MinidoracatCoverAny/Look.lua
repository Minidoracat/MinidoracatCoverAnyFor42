-- 長相：單機與多人客戶端把遮布畫成對應的材料，把原版床單畫成門窗的大小。規則在 shared/MinidoracatCoverAny/Core.lua
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local TILE = "MinidoracatCoverAny_"
local DIRTY = 256 -- FBORenderChunk 的「物件改變」旗標
local ready = false -- 圖塊都載入了才換圖；沒有就照原版窗簾顯示，功能不受影響

local ORDER = {}
for i, shape in ipairs(M.SHAPES) do ORDER[shape] = i - 1 end

-- 每一套窗圖 → 存檔裡寫成哪 8 張原版窗簾（第一張的編號）。fit 是原版床單用的，寫的就是它自己
local FULL = #M.SHAPES * 16
local SETS = { fit = 16 }
for _, info in pairs(M.INFO) do SETS[info.art] = info.base end

-- 兩款花樣照位置輪流，隔壁一定不同
local function variant(o) return (math.floor(o:getX()) + math.floor(o:getY())) % 2 end

-- 存檔只寫圖塊編號（IsoObject.java:1105-1114、IsoCurtain.java:146-151）。讓我們的圖塊「對外報」原版窗簾的編號，
-- 單機存進去的就是原版窗簾，拿掉 MOD 也讀得回來；查編號時仍然對到原版那張
Events.OnLoadedTileDefinitions.Add(function(manager)
    local map, ok = IsoSpriteManager.instance:getNamedMap(), true
    for art, base in pairs(SETS) do
        local last = map:get(TILE .. art .. "_" .. (FULL - 1))
        ok = ok and last ~= nil and not last:hasNoTextures()
        for n = 0, FULL - 1 do
            if ok then
                local ours, vanilla = getSprite(TILE .. art .. "_" .. n), getSprite(M.CURTAIN .. (base + n % 8))
                local id = vanilla:getID()
                IsoSprite.setSpriteID(manager, id, ours)
                IsoSprite.setSpriteID(manager, id, vanilla)
                ok = ours:getID() == id -- 有一張沒對到就都不換圖：寫進存檔的會是我們的編號，拿掉 MOD 讀不回來
            end
        end
    end
    ready = ok
    if not ok then print("[MinidoracatCoverAnyFor42] tiles are missing; covers will look like vanilla curtains") end
end)

-- 第一人稱 MOD（Project Viewpoint）只查遊戲本體那份「圖塊用哪張深度圖」，不查我們的 tileDepthTextureAssignments.txt，窗上的布就畫不出來。
-- 替它在本體那份也登記一次；它第一次看到圖塊就記住結果，所以要在進世界之前。
-- 沒裝它就不動那份：除錯用的圖塊編輯器一存檔，會把那份整張寫回遊戲資料夾（TileGeometryEditor_EditMode.lua:1226-1229）
Events.OnGameBoot.Add(function()
    if not Viewpoint then return end -- 它的 Java 部分載入後才有這個全域
    local depth = TileDepthTextureAssignmentManager.getInstance()
    for art in pairs(SETS) do
        for n = 0, FULL - 1 do depth:assignTileName("game", TILE .. art .. "_" .. n, M.CURTAIN .. (n % 4)) end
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
    local new = IsoCurtain.new(getCell(), sq, TILE .. M.INFO[d.m].art .. "_" .. n, curtain:isNorth())
    for key, value in pairs(curtain:getModData()) do new:getModData()[key] = value end
    sq:getObjects():set(curtain:getObjectIndex(), new)
    local list = sq:getSpecialObjects()
    for i = 0, list:size() - 1 do
        if list:get(i) == curtain then list:set(i, new) end
    end
    new:syncIsoObject(true, curtain:IsOpen() and 1 or 0, nil) -- true＝當成收到別人的狀態：設開關、重算視線，不送封包
    if M.watch then M.watch(new) end -- 單機：換過的物件要重新登記
end

local function remove(list, i)
    list[i] = list[#list]
    list[#list] = nil
end

-- 窗上的原版床單 --------------------------------------------------------------------------------------
-- 只換它現在畫的那張圖，物件、規則、存檔都還是原版的。每次開關引擎都會換回自己記的原版圖，同時發 OnContainerUpdate
-- （IsoCurtain.java:350-414），同一格畫面還沒畫之前的 OnTick 再換過來

local known = {} -- 登記過的門 → true；登記過的床單 → 現在該畫的那張（還沒決定是 true）
local sheets, stale, waiting = {}, false, false

local function isSheet(o)
    local group, n = M.tileOf(o)
    return group .. "_" == M.CURTAIN and n >= 16 and n < 24
end

local function fitSheets()
    stale, waiting = false, false
    for i = #sheets, 1, -1 do
        local o = sheets[i]
        if not M.alive(o) then
            known[o] = nil
            remove(sheets, i)
        elseif o:getSprite() ~= known[o] and isSheet(o) then
            local opening, there = M.openingOf(o)
            local _, n = M.tileOf(o)
            if opening then
                known[o] = getSprite(TILE .. "fit_" .. ((ORDER[M.shapeOf(opening)] * 2 + variant(o)) * 8 + n - 16))
                o:setSprite(known[o])
            end
            waiting = waiting or not there -- 開口在隔壁那塊還沒載入的地圖上
        end
    end
end

-- 單機：避難屋的床單是在那一格的事件都發完之後才掛的（IsoChunk.java:3875-4007），沒有事件可接。
-- 所以有新的地圖塊載入，就把附近的窗分批看一遍。多人由伺服器掛好再送來，走 OnObjectAdded
local left = 0 -- 還有幾扇沒看；-1＝重新數
local function sweep()
    local windows = getCell():getWindowList()
    if left < 0 then left = windows:size() end
    for _ = 1, math.min(left, 50) do
        left = left - 1
        M.look(left < windows:size() and windows:get(left):HasCurtains() or nil)
    end
end
Events.LoadChunk.Add(function() if not isClient() then left = -1 end end)
Events.OnContainerUpdate.Add(function() stale = true end)

-- 門 ------------------------------------------------------------------------------------------------
-- 門第一次畫布時會把 8 張圖塊鎖死在門物件上（IsoDoor.java:2222-2240），之後拿掉再掛也不換。
-- 所以每扇掛了布的門先鎖到自己專用的 8 張「槽位」圖塊，換材料只改槽位的內容；原版床單也要先鎖，之後才換得了

-- shortcut: 每組 64 個槽位（圖塊數固定，見 scripts/covers/build.py）。附近掛過布的門超過 64 扇，多的顯示成原版床單，
-- 布拆掉也不讓位，走遠再回來才重排；不夠就加圖塊
local SLOTS = 64
local used = { swing = {}, north = {}, west = {} } -- 槽位 → 鎖在上面的門
local covered = {}                                 -- 有布（或有過布）的門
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

-- 把槽位的 8 張換成這扇門現在的材料。沒有 3D 模型的旋轉門，床單維持原版的圖
local function skin(s)
    if not s.at then return end
    local d, look = M.coverOf(s.door), "vanilla"
    if d then look = M.INFO[d.m].art
    elseif s.group == "swing" and M.fitsSheet(s.door) and s.door:getSpriteModel() ~= nil then look = "fit" end
    if look == s.look then return end
    s.look = look
    local v, kind = variant(s.door), M.doorKind(s.door)
    for i = 0, 7 do
        local n, picture = s.at * 8 + i, M.CURTAIN .. (16 + i)
        if s.group == "swing" then
            local name = i < 4 and "Base.SheetDoorClosed" or "Base.SheetDoorOpen"
            if look ~= "vanilla" then
                name = "Base.MinidoracatCoverAny" .. kind .. (i < 4 and "" or "Folded") .. "_" .. look .. v
                picture = TILE .. look .. "_" .. (v * 8 + i)
            end
            model(n):setModelScriptName(name)
        elseif d then
            local g = (kind == "garage" and 2 or 0) + (s.group == "west" and 1 or 0)
            picture = TILE .. "door_" .. look .. "_" .. ((g * 2 + v) * 8 + i)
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
    local slots, at = used[group], 0
    while slots[at] and M.alive(slots[at].door) do at = at + 1 end
    if at == SLOTS then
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
    s.at, slots[at] = at, s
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

-- 門布到達客戶端沒有 Lua 事件，而且要趕在第一次畫出來之前鎖好，所以每個 tick 都問
local function tick()
    if #pending > 0 then
        local list = pending
        pending = {}
        for _, curtain in ipairs(list) do dress(curtain) end
    end
    if left ~= 0 then sweep() end
    if stale then fitSheets() end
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
    elseif instanceof(o, "IsoCurtain") then
        if M.coverOf(o) then
            pending[#pending + 1] = o
        elseif not known[o] and isSheet(o) and M.fitsSheet(o) then
            known[o], stale = true, true
            sheets[#sheets + 1] = o
        end
    end
end

Events.LoadGridsquare.Add(function(sq)
    stale = stale or waiting
    local list = sq:getSpecialObjects()
    for i = 0, list:size() - 1 do M.look(list:get(i)) end
end)
Events.OnObjectAdded.Add(M.look)
-- 原版組選單時會問門布的圖（ISWorldObjectContextMenuLogic.java:2336-2349），一問就鎖死：布剛到、還沒輪到 tick 就按右鍵，要先鎖
Events.OnPreFillWorldObjectContextMenu.Add(function()
    local door = ISWorldObjectContextMenu.fetchVars.door
    if instanceof(door, "IsoDoor") and door:HasCurtains() ~= nil then M.look(door) end
end)
Events.OnGameStart.Add(function() Events.OnTick.Add(tick) end) -- 排在最後，才接得到別人在 OnTick 裡掛的
