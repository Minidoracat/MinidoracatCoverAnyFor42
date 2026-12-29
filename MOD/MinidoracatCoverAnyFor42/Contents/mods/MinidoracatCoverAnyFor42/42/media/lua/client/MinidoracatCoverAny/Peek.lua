-- 窺視：看得到外面，外面的殭屍不會因此發現你。
-- 引擎用同一份視線算「你看不看得到那一格」和「那一格的殭屍看不看得到你」，沒有單向的布。所以布只在自己的遊戲裡打開
-- （伺服器和別人那邊一直蓋著），每次玩家更新時，輪到殭屍看人之前先讓「只能從這個洞看到你」的殭屍不理人，看完馬上還原。
-- 順序（IsoPlayer.java:2070-2079、2286）：OnPlayerUpdate → 殭屍看人 → 動作的 update → 送殭屍封包 → OnTick
require "TimedActions/ISBaseTimedAction"
require "TimedActions/ISTimedActionQueue"
require "ISUI/ISWorldObjectContextMenu"
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local TAIL = 500 -- 毫秒：布蓋回去之後，引擎還有 70～290 毫秒當作看得到
local FRAME = 50 -- 毫秒：遊戲卡住時（例如存檔）引擎也沒有重算，所以 TAIL 每次更新最多扣這麼多
local NEAR = 2 -- 格：離洞口這麼近的殭屍照樣可能發現你
local RADIUS = 25 -- 格：只管這個範圍。殭屍最遠看 20 格（IsoZombie.java:5430）
local SLACK = 0.25 -- 格：引擎一格一格算視線，穿過牆的位置會偏到洞外一點
local LIFT = 110 -- 毫秒：布掀到一半的三格，每格停多久。姿勢花 0.45 秒擺好，布差不多同時掀開

local peek = nil -- 正在窺視的動作；布蓋回去之後還留著 TAIL 毫秒
local hidden = {} -- 這次更新裡動過手腳、還沒還原的殭屍或格子
local press = nil -- 窺視途中按著的那次互動鍵：誰按的、有沒有配過 Shift。留到他真的放開，窺視先結束也算同一次
local muted = nil -- 這一格替誰設了「不理互動鍵」的旗標

ISMinidoracatCoverAnyPeekAction = ISBaseTimedAction:derive("ISMinidoracatCoverAnyPeekAction")
local Action = ISMinidoracatCoverAnyPeekAction

-- 只改自己這個遊戲裡的布，不送封包（多人也一樣）
local function show(cover, open)
    if instanceof(cover, "IsoDoor") then cover:setCurtainOpen(open) else cover:syncIsoObject(true, open and 1 or 0, nil) end
end

local function key(sq) return (sq:getX() * 100000 + sq:getY()) * 100 + sq:getZ() + 32 end -- 地下室的樓層是負的

-- 現在就看得到的格子
local function seen(p)
    local cell, n, out = getCell(), p:getPlayerNum(), {}
    local px, py, pz = math.floor(p:getX()), math.floor(p:getY()), math.floor(p:getZ())
    for z = pz - 1, pz + 1 do
        for x = px - RADIUS, px + RADIUS do
            for y = py - RADIUS, py + RADIUS do
                local sq = cell:getGridSquare(x, y, z)
                if sq and sq:isCouldSee(n) then out[key(sq)] = true end
            end
        end
    end
    return out
end

-- 離洞那面牆多遠（牆的兩邊正負相反）、沿著牆離洞的邊緣多遠（洞是 0 到 1）
local function fromHole(x, y)
    x, y = x - peek.hole.x, y - peek.hole.y
    if peek.hole.north then return y, x end
    return x, y
end

-- 站在那一格的殭屍，是不是只能從這個洞看到人
local function onlyHere(p, sq)
    if peek.known[key(sq)] then return false end
    local mine, from = fromHole(p:getX(), p:getY())
    local other, to = fromHole(sq:getX() + 0.5, sq:getY() + 0.5)
    if mine * other >= 0 then return false end
    local at = from + (to - from) * mine / (mine - other)
    return at >= -SLACK and at <= 1 + SLACK
end

-- 要不要讓這隻不理人。正在翻窗的，引擎連牠的頭在哪一格也看（IsoZombie.java:5656-5684）
local function fooled(p, zombie, sq)
    local n, head = p:getPlayerNum(), zombie:getHeadSquare(p)
    local body, face = sq:isCouldSee(n), head ~= nil and head:isCouldSee(n)
    if not body and not face or body and not onlyHere(p, sq) or face and not onlyHere(p, head) then return false end
    local off, along = fromHole(zombie:getX(), zombie:getY())
    return off * off + (along - 0.5) * (along - 0.5) > NEAR * NEAR
end

local function hunting(sq)
    local list = sq:getMovingObjects()
    for i = 0, list:size() - 1 do
        if instanceof(list:get(i), "IsoZombie") and list:get(i):getTarget() ~= nil then return true end
    end
    return false
end

-- 動畫不播了，直接停在該有的樣子
local function settle()
    if not peek or not peek.pos then return end
    peek.pos = nil
    M.lift(peek.cover, 0)
end

local function hide(p)
    if not peek or p ~= peek.character then return end
    if peek.closing then
        local now = getTimestampMs()
        peek.tail = peek.tail - math.max(0, math.min(now - peek.closing, FRAME)) -- 系統時鐘可能往回調
        peek.closing = now
        if peek.tail <= 0 then
            settle() -- 時鐘往回調過，蓋回去可能還沒播完
            peek = nil
            return
        end
    end
    local list, px, py = getCell():getZombieList(), p:getX(), p:getY()
    for i = 0, list:size() - 1 do
        local zombie = list:get(i)
        local sq = math.abs(zombie:getX() - px) < RADIUS and math.abs(zombie:getY() - py) < RADIUS and zombie:getCurrentSquare()
        if sq and zombie:getTarget() == nil and not zombie:isUseless() and fooled(p, zombie, sq) then
            if not peek.closing then
                zombie:setUseless(true)
                hidden[#hidden + 1] = zombie
            elseif not sq:getProperties():has(IsoFlagType.smoke) and not hunting(sq) then
                -- 動作已經結束，沒有人在送封包之前還原：useless 會跟著封包送出去，改標那一格有煙，煙不會送。
                -- 煙會讓那一格正在追人的也放棄，有那種就不標
                sq:getProperties():set(IsoFlagType.smoke)
                hidden[#hidden + 1] = sq
            end
        end
    end
end

local function restore()
    for i = #hidden, 1, -1 do
        local o = hidden[i]
        if instanceof(o, "IsoZombie") then o:setUseless(false) else o:getProperties():unset(IsoFlagType.smoke) end
        hidden[i] = nil
    end
end

-- 窺視時按 Shift＋互動鍵，意思是不看了，整次按壓只有這個意思。引擎按滿半秒就切一次布，之後每半秒、放開時都再切（IsoPlayer.java:3672-3701），
-- 切到第二次就是真的掀開，多人還直接叫伺服器做。所以到放開為止都不給它：這裡比它早（2286、2351），它看到這個旗標就不動手（4702）。
-- 旗標每格借、OnTick 就還：點門點窗也看它（ISObjectClickHandler.lua:193），教學和別的 MOD 也會設
local function claim(p)
    if not press and p:isInteractButtonDown() then press = { who = p, shift = isShiftKeyDown() } end
end

local function mute(p)
    if peek and p == peek.character and not peek.closing then claim(p) end
    if not press or p ~= press.who then return end
    press.shift = press.shift or isShiftKeyDown() -- 引擎看動手那一刻的 Shift：先按互動鍵、放開時才按 Shift 也是切布
    if not press.shift then return end
    if peek then peek.over = true end
    if p:isIgnoreContextKey() then return end
    p:setIgnoreContextKey(true)
    muted = p
end

-- 手指還按著嗎。打字時、滑鼠移到視窗上時，引擎會說沒有，回來又算一次新的按壓（GameKeyboard.java:122-130）
local function held(key)
    if key < 10000 then return GameKeyboard.isKeyDownRaw(key) end
    return isMouseButtonDown(key - 10000)
end

local function unmute()
    if muted then muted:setIgnoreContextKey(false) end
    muted = nil
    if not press then return end
    local p = press.who -- 死掉之後沒有人再更新他的按鍵，會一直停在按著
    if p:isDead() or not (p:isInteractButtonDown() or held(getCore():getKey("Interact")) or held(getCore():getAltKey("Interact"))) then press = nil end
end

-- 布掀開、蓋回去各播三格（Look.lua）。只是畫面：開合在 start、close 當下就改好了，引擎也當下就換成開好（蓋好）的圖，
-- 所以那兩個地方改完要馬上叫一次，不然會先閃一格
local function animate()
    if not peek or not peek.pos then return end
    local now = getTimestampMs()
    local step = (now - peek.at) / LIFT
    peek.at, peek.pos = now, peek.pos + (peek.closing and -step or step)
    local k = math.floor(peek.pos) + 1
    -- 播完了、換過一片了、蓋回去的途中又開了（伺服器說它真的掀開著，或自己馬上又掀）：照現在的開合畫
    if k < 1 or k > 3 or not peek:there() or peek.closing and peek.cover:isCurtainOpen() then k, peek.pos = 0, nil end
    if k ~= peek.drawn then M.lift(peek.cover, k) end
    peek.drawn = k
end

-- 還是同一片布
function Action:there()
    local d = M.alive(self.cover) and M.coverOf(self.cover)
    return d and d.t == self.t
end

-- 開始之後不再取消：取消會連後面排的動作一起清掉。不能繼續時由 update 收尾
function Action:isValid()
    return self:isStarted() or self:there() and not self.cover:isCurtainOpen() and M.canPeek(self.cover)
        and select(2, M.openingOf(self.cover)) ~= nil
end

local function queued(chr) return #ISTimedActionQueue.getTimedActionQueue(chr).queue > 1 end

-- 離開了站的那一格、在瞄準、排了別的事：不看了
function Action:left()
    return self.character:getCurrentSquare() ~= self.from or self.character:isAiming() or queued(self.character)
end

function Action:waitToStart()
    self.from = self.from or self.character:getCurrentSquare()
    if self:left() then
        self:forceComplete()
        return true
    end
    self.character:faceThisObjectAlt(self.cover)
    -- 上一次的收尾還沒完：那個洞外面還算看得到，現在開始會把那些格子記成「本來就看得到」，整段都不保護
    if peek and peek.closing and peek.character == self.character then return true end
    return self.character:shouldBeTurning() or not M.liftReady(self.cover)
end

function Action:start()
    local _, sq = M.openingOf(self.cover)
    self.hole = { x = sq:getX(), y = sq:getY(), north = self.cover:isNorth() }
    self.known = seen(self.character)
    self.closing = nil
    self.at, self.pos, self.drawn = getTimestampMs(), 0, nil
    peek = self
    claim(self.character) -- 開始之前就按著的，引擎已經記下這次按壓：下一格不管是放開還是先被取消，都要收走
    -- 單機開窗簾會讓這一區在一秒內先存一次（IsoCurtain.java:418、IsoChunkMap.java:248）。留個記號，當掉後讀檔時蓋回去（World.lua）
    if not isClient() then M.coverOf(self.cover).peek = true end
    show(self.cover, true)
    animate()
    self:setOverrideHandModels(nil, nil)
    self:setActionAnim("MinidoracatCoverAny_Peek")
end

-- 把布蓋回去。多人時途中可能有人動過同一片布，我們這邊看不出來：請伺服器把真正的狀態再送一次
function Action:close()
    self.character:setTimedActionToRetrigger(nil) -- 原版開完窗、開關完窗簾會把被打斷的動作接回來，窺視不用
    if self.closing then return end
    self.closing, self.tail, self.pos, self.drawn = getTimestampMs(), TAIL, self.pos or 2.99, nil
    self.at = self.closing
    if not self:there() then return end
    show(self.cover, false)
    animate()
    if isClient() then
        local sq = self.cover:getSquare()
        sendClientCommand(self.character, M.KEY, "peeked", { x = sq:getX(), y = sq:getY(), z = sq:getZ(), t = self.t })
    else
        M.coverOf(self.cover).peek = nil
    end
end

function Action:update()
    restore()
    if self.closing or self.over or self.character:isPlayerMoving() or self:left()
        or not self:there() or not self.cover:isCurtainOpen() or not M.canPeek(self.cover) then
        self:close()
        self:forceComplete()
    end
end

-- 被打、揮武器、按互動鍵開窗：引擎當下就把動作清掉。按鍵在殭屍看人之前（IsoPlayer.java:2351），所以馬上補收尾的標記
function Action:stop()
    restore()
    self:close()
    hide(self.character)
    ISBaseTimedAction.stop(self)
end

function Action:new(character, cover)
    local o = ISBaseTimedAction.new(self, character)
    o.cover = cover
    o.t = M.coverOf(cover).t
    o.maxTime = -1 -- 不會自己結束
    o.useProgressBar = false
    o.stopOnWalk, o.stopOnRun, o.stopOnAim = false, false, false -- 引擎會連後面排的動作一起清掉，改由 update 看
    return o
end

-- 窺視時點布、選「蓋回去」，意思也是不看了。原版排的是「切換」，輪到它時窺視已經自己蓋回去，再切一次就變成真的掀開：
-- 所以不讓它排，直接結束窺視。按鍵在上面的 mute
local function over(o)
    if not peek or peek.closing or peek.cover ~= o then return false end
    peek.over = true
    return true
end
local toggle, later = ISWorldObjectContextMenu.onOpenCloseCurtain, ISTimedActionQueue.addGetUpAndThen
function ISWorldObjectContextMenu.onOpenCloseCurtain(worldobjects, o, player)
    if not over(o) then toggle(worldobjects, o, player) end
end
function ISTimedActionQueue.addGetUpAndThen(character, action)
    if action.Type ~= "ISOpenCloseCurtain" or not over(action.item) then later(character, action) end
end

Events.OnPlayerUpdate.Add(mute)
Events.OnPlayerUpdate.Add(hide)
Events.OnTick.Add(unmute)
Events.OnTick.Add(restore)
Events.OnTick.Add(animate)
-- 存檔時布要是蓋著的，圖也要是。這個事件在存地圖之前（GameWindow.java:1033）
Events.OnSave.Add(function()
    if peek then peek:close() end
    settle()
end)
