-- 長相：單機與多人客戶端把遮布畫成對應的材料，把原版床單畫成門窗的大小。規則在 shared/MinidoracatCoverAny/Core.lua
require "MinidoracatCoverAny/Core"
require "MinidoracatCoverAny/Boards"

local M = MinidoracatCoverAny
local TILE = "MinidoracatCoverAny_"
local DIRTY = 256 -- FBORenderChunk 的「物件改變」旗標
local ready = false -- 圖塊都載入了才換圖；沒有就照原版窗簾顯示，功能不受影響

local ORDER = {}
for i, shape in ipairs(M.SHAPES) do ORDER[shape] = i - 1 end

-- 每一套窗圖 → 存檔裡寫成哪 8 張原版窗簾（第一張的編號）。fit 是原版床單用的，寫的就是它自己
local FULL = #M.SHAPES * 16
local SETS = { fit = 16 }
local MORE = { "", "b", "c" } -- 第三四款、第五六款那兩套圖，名字的尾巴
for _, info in pairs(M.INFO) do
    for i = 1, info.sets or 1 do SETS[info.art .. MORE[i]] = info.base end
end
-- 窺視時側邊撥開的圖不做成圖塊：圖塊的圖一進世界就全部載入。窗借這幾張空的，每套圖 8 張，圖要用才從圖包讀。
-- 分成蓋著 4 張、掀開 4 張：單機隨時會把附近存一次（IsoChunkMap.java:248），撞上正在窺視，寫進去的編號也要和開合一致
local LIFT = TILE .. "lift_"
local STEPS = 2 -- 撥開有幾格（scripts/covers/gap.py）

-- 花樣照位置算，不寫進存檔：每個人看到的一樣，重進遊戲也不變。回傳哪一套圖、那一套的哪一款（0、1）。
-- 款式分兩堆（1、3、5 與 2、4、6），沿著牆輪流各出一堆，出之前先洗牌：六款的往後三扇都不同款，四款的往後兩扇，只有兩款的就是輪流。
-- 西牆、樓上各挪兩扇，牆角兩邊、上下兩扇才不會剛好同款；只有兩款的照舊版，還是會同款
local FIT = { art = "fit" }
local function mod(a, b) return a - math.floor(a / b) * b end -- Kahlua 的 % 遇到負數會回負的（KahluaThread.java:1044-1050），地圖往西、往北可以是負的
local function pick(info, o)
    local half = info.sets or 1
    local k = math.floor(o:getX()) + math.floor(o:getY()) + 2 * math.floor(o:getZ()) + (o:isNorth() and 0 or 2)
    if instanceof(o, "IsoCurtain") then -- 從另一側貼的掛在隔壁那格（同 M.openingOf），算成開口那一格：和推拉門排在一起才不會撞款
        local _, n = M.tileOf(o)
        k = k + n % 2
    end
    local pile = math.floor(k / half)
    local n = mod(pile * 374761, 1000003)
    local r = n * n % 1000003 % (half * 2) -- 前一半順著排、後一半倒著排，三款的六種順序都有
    return info.art .. MORE[mod(r + k * (r < half and 1 or half - 1), half) + 1], mod(pile, 2)
end

-- 存檔只寫圖塊編號（IsoObject.java:1105-1114、IsoCurtain.java:146-151）。讓我們的圖塊「對外報」原版窗簾的編號，
-- 單機存進去的就是原版窗簾，拿掉 MOD 也讀得回來；查編號時仍然對到原版那張
Events.OnLoadedTileDefinitions.Add(function(manager)
    local map, ok = IsoSpriteManager.instance:getNamedMap(), getTexture(TILE .. "blank") ~= nil -- 圖包是舊的就沒有這張，門等讀圖時沒東西可畫，右鍵選單會斷掉
    local function report(name, n) -- 有一張沒對到就都不換圖：寫進存檔的會是我們的編號，拿掉 MOD 讀不回來
        if not ok then return end
        local ours, vanilla = getSprite(name), getSprite(M.CURTAIN .. n)
        local id = vanilla:getID()
        IsoSprite.setSpriteID(manager, id, ours)
        IsoSprite.setSpriteID(manager, id, vanilla)
        ok = ours:getID() == id
    end
    for art, base in pairs(SETS) do
        local last = map:get(TILE .. art .. "_" .. (FULL - 1))
        ok = ok and last ~= nil and not last:hasNoTextures()
        for n = 0, FULL - 1 do report(TILE .. art .. "_" .. n, base + n % 8) end
        for n = 0, art == "fit" and -1 or 7 do report(LIFT .. art .. "_" .. n, base + n) end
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

-- 這片遮布用哪一套圖、在這一側的第一張是第幾張（蓋著的）
local function place(d, curtain, side)
    local art, v = pick(M.INFO[d.m], curtain)
    return art, ((ORDER[d.s] or 0) * 2 + v) * 8 + side
end

local function dress(curtain)
    local d = M.coverOf(curtain)
    local group, side = M.tileOf(curtain)
    if not d or not M.alive(curtain) or luautils.stringStarts(group, "MinidoracatCoverAny") then return end
    local art, n = place(d, curtain, side % 4)
    local sq = curtain:getSquare()
    local new = IsoCurtain.new(getCell(), sq, TILE .. art .. "_" .. n + 4, curtain:isNorth())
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

local known = {} -- 登記過的門 → 它的槽位資料；登記過的床單 → 現在該畫的那張（還沒決定是 true）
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
                local _, v = pick(FIT, o)
                known[o] = getSprite(TILE .. "fit_" .. ((ORDER[M.shapeOf(opening)] * 2 + v) * 8 + n - 16))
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
Events.LoadChunk.Add(function() if not isClient() and M.fitsSheet(nil) then left = -1 end end)
Events.OnContainerUpdate.Add(function() stale = true end)

-- 門 ------------------------------------------------------------------------------------------------
-- 門第一次畫布時會把 8 張圖塊鎖死在門物件上（IsoDoor.java:2222-2240），之後拿掉再掛也不換。
-- 所以每扇掛了布的門先鎖到自己專用的 8 張「槽位」圖塊，換材料只改槽位的內容；原版床單也要先鎖，之後才換得了

-- shortcut: 每組 64 個槽位（圖塊數固定，見 scripts/covers/build.py）。附近掛過布的門超過 64 扇，多的顯示成原版床單，
-- 布拆掉也不讓位，走遠再回來才重排；不夠就加圖塊
local SLOTS = 64
local used = { swing = {}, north = {}, west = {} } -- 槽位 → 鎖在上面的門
local covered = {}                                 -- 有布（或有過布）的門
local bare, cursor = {}, 0                         -- 多人：還沒掛過布的門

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

-- 圖包裡的這張圖讀好了沒，沒有就開始讀。沒讀好就畫，引擎畫的是紅白格子，讀好了也不會重畫（Texture.java:682-692）
local function loaded(name)
    local texture = getTexture(name)
    return not texture or texture:isReady() or texture:isFailure()
end

-- 門布的模型。state："" 蓋著、"Folded" 掀開、"R1" "R2" "L1" "L2" 窺視時右手、左手撥開的第幾格
local function modelName(kind, state, look, v) return "Base.MinidoracatCoverAny" .. kind .. state .. "_" .. look .. v end

-- 第一次畫到才讀模型的話，讀好之前門上沒有布，引擎還要再過 0.25 秒才重畫（FBORenderCell.java:4012-4016）：掛上去就全部先讀
local function preload(kind, look, v)
    for _, state in ipairs(look == "fit" and { "", "Folded" } or { "", "Folded", "R1", "R2", "L1", "L2" }) do
        local name = modelName(kind, state, look, v)
        local script = getScriptManager():getModelScript(name)
        loadStaticZomboidModel(name, script:getMeshName(), script:getTextureName())
    end
end

-- 旋轉門畫的是模型；別的 MOD 的門可能沒有模型，引擎就拿槽位的圖貼在門上
local function modeled(s) return s.group == "swing" and s.door:getSpriteModel() ~= nil end

-- 槽位第 i 張要用哪張圖（look、v＝哪一套、哪一款）；lift 見 M.lift。有模型的也要給圖：原版選單拿它當圖示，沒有圖整個選單會斷掉（ISWorldObjectContextMenuLogic.java:2346-2349）
local function picture(s, look, v, i, lift)
    if look == "vanilla" then return M.CURTAIN .. (16 + i) end
    local at = v * 8
    if s.group == "swing" then
        if not lift or modeled(s) then return TILE .. look .. "_" .. at + i end
        if i == 5 then return TILE .. look .. "_" .. at + i .. "_" .. lift end -- 從外面看西牆：布打開時引擎畫偏幾個像素（IsoDoor.java:413-425），用墊回來的那份
        return TILE .. look .. "_" .. at + i % 4 .. (lift > 0 and "_" .. lift or "") -- 窗的圖，開合都借蓋著的
    end
    at = at + i + ((M.doorKind(s.door) == "garage" and 2 or 0) + (s.group == "west" and 1 or 0)) * 16
    return TILE .. "door_" .. look .. "_" .. at .. (lift and "_" .. lift or "")
end

-- 材料的圖讀好之前（約 0.1 秒）門上先畫什麼。平面的門空著：原版床單只有一小塊，上一種材料是整片，閃一下都很明顯。旋轉門要有圖，選單拿它當圖示
local function hold(s)
    for i = 0, 7 do getSprite(TILE .. s.group .. "_" .. (s.at * 8 + i)):LoadSingleTexture(s.group == "swing" and M.CURTAIN .. (16 + i) or TILE .. "blank") end
end

-- 把槽位的 8 張換成這扇門現在的材料（s.lift、s.lefty＝窺視時畫成第幾格、哪隻手）。沒有模型的旋轉門，床單維持原版的圖
local function skin(s)
    if not s.at then return end
    local d = M.coverOf(s.door)
    local mat = d and d.m or M.fitsSheet(s.door) and modeled(s) and "fit" or "vanilla"
    local lift, ok = d and s.lift or nil, true
    if mat == s.mat and lift == s.drawn and s.lefty == s.hand then return end
    local look, v = "vanilla"
    if mat ~= "vanilla" then look, v = pick(M.INFO[mat] or FIT, s.door) end
    for i = 0, 7 do ok = loaded(picture(s, look, v, i, lift)) and ok end
    if not ok then -- 還在讀，下個 tick 再換
        if s.mat and mat ~= s.mat and s.group ~= "swing" then
            s.mat = nil
            hold(s)
            s.door:invalidateRenderChunkLevel(DIRTY)
        end
        return
    end
    local kind = M.doorKind(s.door)
    if s.group == "swing" and mat ~= "vanilla" and mat ~= s.mat then preload(kind, look, v) end
    s.mat, s.drawn, s.hand = mat, lift, s.lefty
    for i = 0, 7 do
        local n = s.at * 8 + i
        if s.group == "swing" then
            local name = i < 4 and "Base.SheetDoorClosed" or "Base.SheetDoorOpen"
            local state = i < 4 and "" or "Folded"
            if lift then state = lift > 0 and (s.lefty and "L" or "R") .. lift or "" end
            if look ~= "vanilla" then name = modelName(kind, state, look, v) end
            model(n):setModelScriptName(name)
        end
        getSprite(TILE .. s.group .. "_" .. n):LoadSingleTexture(picture(s, look, v, i, lift))
    end
    s.door:invalidateRenderChunkLevel(DIRTY)
end

local function claim(door)
    if known[door] then return end
    local kind, group = M.doorKind(door), "swing"
    if kind == "slide" or kind == "garage" then group = door:isNorth() and "north" or "west" end
    local s = { door = door, group = group, has = true }
    known[door] = s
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
    hold(s)
    skin(s)
end

local function track(door)
    local s, has = known[door], door:HasCurtains() ~= nil
    if s then
        if has then skin(s) end -- 拆掉又掛上：槽位早就鎖好了，當場換圖
    elseif not M.doorKind(door) then return
    elseif has then claim(door)
    elseif isClient() then bare[#bare + 1] = door end
end

-- 單機的門布一定經過 addSheet（IsoDoor.java:2352-2379），別的 MOD 掛的也是：包住它，在畫出來之前鎖好，就不必每格問遍沒布的門。
-- 多人客戶端是引擎收到封包自己掛的，包不到，由 tick 盯著 bare
if not isClient() then
    local methods = __classmetatables[IsoDoor.class].__index
    local add = methods.addSheet
    function methods.addSheet(door, ...)
        add(door, ...)
        if not M.coverOf(door) then M.look(door) end -- 自己貼的由 M.hang 叫，扣完料才換圖
    end
end

-- 多人拆布：客戶端的 removeSheet(null) 在重算之前就丟例外（IsoDoor.java:2381-2387），照單機補做
local function refreshRemoved(door)
    door:getSquare():RecalcProperties()
    invalidateLighting()
    door:invalidateVispolyChunkLevel()
    door:invalidateRenderChunkLevel(DIRTY)
end

-- 多人的門布送到時沒有 Lua 事件，而且要趕在畫出來之前換好，所以沒有布的門（拆掉了的也算）每個 tick 都問；其他的一秒看 30 次就夠
local looked = 0
local function tick()
    local now = getTimestampMs()
    local all = math.abs(now - looked) >= 33
    if all then looked = now end
    if #pending > 0 then
        local list = pending
        pending = {}
        for _, curtain in ipairs(list) do dress(curtain) end
    end
    if left ~= 0 then sweep() end
    if stale then fitSheets() end
    for i = (all or isClient()) and #covered or 0, 1, -1 do
        local s = covered[i]
        if s.has and not all then -- 下次再看
        elseif not M.alive(s.door) then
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

-- 窺視：把布畫成第幾格：0 蓋著、1～STEPS 側邊撥開；nil＝照它現在的開合。lefty＝用左手撥。只是畫面，開合早就定了。
-- 引擎每次開關會換回自己記的那張，所以開關之後要再叫一次；窗借用了哪張圖塊會回傳，給人看有沒有被換掉。
-- 裝了第一人稱 MOD 不播：它第一次看到圖塊就記住結果
function M.lift(o, k, lefty)
    local d, s = M.coverOf(o), known[o]
    local group, n = M.tileOf(o)
    if not ready or Viewpoint then return end
    if s then
        s.lift, s.lefty = k, lefty
        skin(s)
    elseif d and luautils.stringStarts(group, "MinidoracatCoverAny") then
        local look, at = place(d, o, n % 4)
        local up = o:isCurtainOpen() and 4 or 0
        local sprite = getSprite(k and LIFT .. look .. "_" .. n % 4 + up or TILE .. look .. "_" .. at + up)
        if k then sprite:LoadSingleTexture(TILE .. look .. "_" .. at .. (k > 0 and "_" .. k or "")) end
        o:setSprite(sprite)
        o:invalidateRenderChunkLevel(DIRTY)
        return k and sprite
    end
end

-- 途中會用到的圖都讀好了沒。模型掛上去就讀了
function M.liftReady(o)
    local d, s, ok = M.coverOf(o), known[o], true
    if not ready or Viewpoint or not d or s and modeled(s) then return true end
    local look, v = pick(M.INFO[d.m], o)
    local _, n = M.tileOf(o)
    local _, at = place(d, o, n % 4)
    for k = 0, STEPS do
        if s then
            for i = 0, 7 do ok = loaded(picture(s, look, v, i, k)) and ok end
        elseif k > 0 then
            ok = loaded(TILE .. look .. "_" .. at .. "_" .. k) and ok
        end
    end
    return ok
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
    for i = 0, list:size() - 1 do
        M.look(list:get(i))
        M.board(list:get(i))
    end
end)
Events.OnObjectAdded.Add(M.look)
-- 原版組選單時會問門布的圖（ISWorldObjectContextMenuLogic.java:2336-2349），一問就鎖死：布剛到、還沒輪到 tick 就按右鍵，要先鎖
Events.OnPreFillWorldObjectContextMenu.Add(function()
    local door = ISWorldObjectContextMenu.fetchVars.door
    if instanceof(door, "IsoDoor") and door:HasCurtains() ~= nil then M.look(door) end
end)
Events.OnGameStart.Add(function() Events.OnTick.Add(tick) end) -- 排在最後，才接得到別人在 OnTick 裡掛的
