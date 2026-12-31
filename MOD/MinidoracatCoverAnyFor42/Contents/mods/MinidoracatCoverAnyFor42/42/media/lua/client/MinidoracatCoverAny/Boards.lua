-- 長相：釘在門窗上的木板、鐵板、鐵條畫成開口的大小，快壞了看得到裂痕。單機與多人客戶端。
-- 只換現在畫的那張圖：能釘幾片、多耐打、擋不擋視線、拆下退什麼都是原版的。存檔裡本來就不寫圖（IsoBarricade.java:627-639），拿掉 MOD 就變回原版。
-- 引擎每次多一片、少一片、收到伺服器的狀態都會自己換回原版的圖，沒有事件可接：每個 tick 比一次，在畫出來之前再換過來
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local TILE = "MinidoracatCoverAny_"
local FACE = { W = 0, E = 1, N = 2, S = 3 }
local HOLES, COUNT = { door = #M.SHAPES, slide = #M.SHAPES + 1 }, #M.SHAPES + 2 -- 開口 → 圖塊裡排第幾（scripts/covers/boardsizes.py）
for i, shape in ipairs(M.SHAPES) do HOLES[shape] = i - 1 end
local WOOD = { name = TILE .. "wood_", each = 12 } -- each＝一面牆幾張；[編號] = 圖塊，用到才查
local METAL = { name = TILE .. "metal_", each = 6 }
local LOOK = 100  -- 毫秒：多久看一次破到哪裡
local ASK = 2000  -- 多久重問一次釘在什麼上面：門窗可能被換掉
local MEND = 3000 -- 變好要撐這麼久才換圖：連線時這台自己先扣、伺服器說了又補回來，不等的話裂痕會閃
local ROUND = 3000 -- 單機：看過的門窗多久輪流問完一遍

local known, boards = {}, {} -- 木板 → 它的紀錄；同一批紀錄排成一列
local openings, cursor, swept = {}, 0, 0 -- 單機：看過的門窗、問到第幾個、上次問的時間
local ready = false

Events.OnLoadedTileDefinitions.Add(function()
    local map = IsoSpriteManager.instance:getNamedMap()
    ready = true
    for _, set in ipairs({ WOOD, METAL }) do
        local last = map:get(set.name .. (COUNT * 4 * set.each - 1))
        ready = ready and last ~= nil and not last:hasNoTextures()
    end
    if not ready then print("[MinidoracatCoverAnyFor42] tiles are missing; barricades will look vanilla") end
end)

-- 第一人稱 MOD 要在遊戲本體那份也登記深度圖，原因見 Look.lua
Events.OnGameBoot.Add(function()
    if not Viewpoint then return end
    local depth = TileDepthTextureAssignmentManager.getInstance()
    for _, set in ipairs({ WOOD, METAL }) do
        for n = 0, COUNT * 4 * set.each - 1 do depth:assignTileName("game", set.name .. n, M.CURTAIN .. math.floor(n / set.each) % 4) end
    end
end)

-- 裝了 Fitted Barricades：它有做的尺寸由它畫。它只看引擎說的開口，認過一次就記住、開口後來變了也不重認（它的 FB_Client.lua 的 fit），
-- 所以現在已經是它的圖也讓，不然兩邊每格搶著換。它改版改了名字就全部讓
local function theirs(b)
    local other = FittedBarricades
    return other ~= nil and (not other.targetClass or not other.PREFIX or other.targetClass(b:getBarricadedObject()) ~= nil
        or luautils.stringStarts(M.tileOf(b), other.PREFIX))
end

-- 圖塊裡排第幾個開口；false＝不歸我們畫，nil＝開口在隔壁那塊還沒載入的地圖上
local function holeOf(b)
    local o = M.boarded(b)
    if not o then return nil end
    local shape = not theirs(b) and M.boardShape(o)
    return shape and HOLES[shape] or false
end

-- 換成現在該有的那張。引擎每次都只扣最外面那片，getThumpCondition 問的也是那片（鐵板、鐵條就是整塊）
local function show(s, now)
    local b, set, n = s.b, WOOD, (s.b:getNumPlanks() - 1) * 3
    if b:isMetal() then set, n = METAL, 0 elseif b:isMetalBar() then set, n = METAL, 3 end
    if n < 0 then return end -- 打光了，等引擎拿掉
    local left = b:getThumpCondition()
    local worn = left > 0.80001 and 0 or left > 0.40001 and 1 or 2 -- 完好、裂了、快斷；和「快被打破了」同一組門檻
    if set ~= s.set or n ~= s.n or worn >= s.worn then s.worn, s.mend = worn, nil
    elseif not s.mend then s.mend = now
    elseif math.abs(now - s.mend) >= MEND then s.worn, s.mend = worn, nil end
    s.set, s.n = set, n
    local i = (s.hole * 4 + s.face) * set.each + n + s.worn
    set[i] = set[i] or getSprite(set.name .. i)
    s.sprite = set[i]
    if b:getSprite() ~= s.sprite then b:setSprite(s.sprite) end
end

-- 地圖塊載入、多人送來、自己釘好都叫這支
function M.board(o)
    if not ready or not o or known[o] or not SandboxVars.MinidoracatCoverAny.FitBarricades then return end
    local face = instanceof(o, "IsoBarricade") and FACE[tostring(o:getDir())]
    if face then
        known[o] = { b = o, face = face, at = 0, asked = 0 }
        boards[#boards + 1] = known[o]
    elseif not isClient() and M.isOpening(o) then
        openings[#openings + 1] = o
    end
end

local function remove(list, i)
    list[i] = list[#list]
    list[#list] = nil
end

-- 單機：避難屋、軍械店的木板是引擎在那一格的事件都發完之後才釘的（IsoChunk.java:3875-4007），別的 MOD 也可能直接釘，都沒有事件。
-- 所以把看過的門窗輪流問一遍。多人由伺服器釘好再送來
local function sweep(now)
    local passed = math.min(math.abs(now - swept), 100) -- 卡住很久之後不要一次補完
    swept = now
    for _ = 1, math.ceil(#openings * passed / ROUND) do
        if #openings == 0 then return end
        cursor = cursor % #openings + 1
        local o = openings[cursor]
        if M.alive(o) then
            M.board(o:getBarricadeOnSameSquare())
            M.board(o:getBarricadeOnOppositeSquare())
        else
            remove(openings, cursor)
            cursor = cursor - 1 -- 最後一扇搬到這個位置了，接著就問它
        end
    end
end

local function tick()
    local now = getTimestampMs()
    sweep(now)
    for i = #boards, 1, -1 do
        local s = boards[i]
        local changed = s.sprite ~= nil and s.b:getSprite() ~= s.sprite
        if changed or math.abs(now - s.at) >= LOOK then
            if not M.alive(s.b) then
                known[s.b] = nil
                remove(boards, i)
            else
                s.at = now - ZombRand(LOOK / 2) -- 錯開：同時載入的一批不要永遠擠在同一格算
                if changed or s.hole == nil or math.abs(now - s.asked) >= ASK then
                    s.hole, s.asked = holeOf(s.b), now - ZombRand(ASK / 2)
                end
                if s.hole then show(s, now) else s.sprite = s.b:getSprite() end -- 別人畫的也記著：換圖那一刻馬上重問，它可能不畫了
            end
        end
    end
end

Events.OnObjectAdded.Add(M.board)
Events.OnGameStart.Add(function()
    if not isClient() then -- 自己釘的，做完當場就換。這支原版函式在 server 資料夾，進了世界才有
        local code = BuildRecipeCode.barricade
        local create = code.OnCreate
        function code.OnCreate(params)
            local sq = params.thumpable:getSquare() -- 要先問：做完它就不在世界上了
            local result = create(params)
            local list = sq:getSpecialObjects()
            for i = 0, list:size() - 1 do
                if instanceof(list:get(i), "IsoBarricade") then M.board(list:get(i)) end
            end
            return result
        end
    end
    Events.OnTick.Add(tick) -- 排在別的 MOD 後面，才看得到它們這一格換成了什麼
end)
