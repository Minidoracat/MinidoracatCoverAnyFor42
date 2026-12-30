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
-- 手和布走同一個時間（self.at），從伸手開始算，單位毫秒：伸手到布邊、把布邊撥開、停著張望一圈、整支動畫。照 scripts/peek_anim.py
local REACH, LIFT, LOOK, TOTAL = 380, 280, 5000, 5760
local STAGES = { 0.35, 0.8 } -- 布邊撥到 LIFT 的幾成時布換下一格；最後一格是一條小縫，一直停到看完。照 scripts/covers/gap.py 的 STEPS
local DOWN, FALL = 1.6, 2.5 -- 倒著播的速度：手扶著放下；手放開，布自己落下
local SIDE, SLIDE = 0.375, 0.0015 -- 格：站的位置離布邊多遠，手才剛好碰到；格／毫秒：滑到那裡多快，同原版開窗
local TURN = 0.2 -- 度／毫秒：伸手時身體轉正多快
local DOOR = 0.95 -- 門布的布邊，同 M.EDGE
local SETTLE = 2000 -- 毫秒：告訴隊友是哪隻手之後，他那邊的人偶走到位最慢 0.6 秒，留三倍
local ANIM = "MinidoracatCoverAny_Peek"

local peek = nil -- 正在窺視的動作；布蓋回去之後還留著，到 TAIL 過完、布也落下為止
local hidden = {} -- 這次更新裡動過手腳、還沒還原的殭屍或格子
local press = nil -- 窺視途中按著的那次互動鍵：誰按的、有沒有配過 Shift、按在哪一次窺視。留到他真的放開，窺視先結束也算同一次
local muted = nil -- 這一格替誰設了「不理互動鍵」的旗標
local telling = nil -- 多人：最近一次告訴隊友是哪隻手的窺視，過了 SETTLE 就不管（settle）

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
local function fromHole(hole, x, y)
    x, y = x - hole.x, y - hole.y
    if hole.north then return y, x end
    return x, y
end

-- 站在那一格的殭屍，是不是只能從這個洞看到人
local function onlyHere(p, sq)
    if peek.known[key(sq)] then return false end
    local mine, from = fromHole(peek.hole, p:getX(), p:getY())
    local other, to = fromHole(peek.hole, sq:getX() + 0.5, sq:getY() + 0.5)
    if mine * other >= 0 then return false end
    local at = from + (to - from) * mine / (mine - other)
    return at >= -SLACK and at <= 1 + SLACK
end

-- 要不要讓這隻不理人。正在翻窗的，引擎連牠的頭在哪一格也看（IsoZombie.java:5656-5684）
local function fooled(p, zombie, sq)
    local n, head = p:getPlayerNum(), zombie:getHeadSquare(p)
    local body, face = sq:isCouldSee(n), head ~= nil and head:isCouldSee(n)
    if not body and not face or body and not onlyHere(p, sq) or face and not onlyHere(p, head) then return false end
    local off, along = fromHole(peek.hole, zombie:getX(), zombie:getY())
    return off * off + (along - 0.5) * (along - 0.5) > NEAR * NEAR
end

local function hunting(sq)
    local list = sq:getMovingObjects()
    for i = 0, list:size() - 1 do
        if instanceof(list:get(i), "IsoZombie") and list:get(i):getTarget() ~= nil then return true end
    end
    return false
end

local function hide(p)
    if not peek or p ~= peek.character or not peek.known then return end
    if peek.closing then
        local now = getTimestampMs()
        peek.tail = peek.tail - math.max(0, math.min(now - peek.closing, FRAME)) -- 系統時鐘可能往回調
        peek.closing = now
        if peek.tail <= 0 then return end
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
    if not press and p:isInteractButtonDown() then press = { who = p, shift = isShiftKeyDown(), peek = peek } end
end

local function mute(p)
    if peek and p == peek.character and not peek.closing then claim(p) end
    if not press or p ~= press.who then return end
    press.shift = press.shift or isShiftKeyDown() -- 引擎看動手那一刻的 Shift：先按互動鍵、放開時才按 Shift 也是切布
    if not press.shift then return end
    if peek and peek == press.peek then peek.over = true end -- 按著不放又從選單開始下一次窺視：那一次不算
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

-- 時間走 dt 毫秒；back＝倒著播。張望一圈裡臉有兩次朝正面，那兩刻的姿勢一樣：倒著播要先快轉到最近的那一次，頭才不會跳一下
local function advance(at, dt, back)
    local held, half = REACH + LIFT, LOOK / 2
    if not back then return at + dt < held + LOOK and at + dt or at + dt - LOOK end
    if at <= held then return at - dt end
    local front = held + math.floor((at - held) / half + 0.5) * half
    if math.abs(front - at) <= dt * 12 then return held end
    return at + (front > at and dt or -dt) * 12
end

-- 手：動畫播到哪由這個變數決定（AnimSets 的 m_TrackTimeToVariable）
function Action:play()
    local now = getTimestampMs()
    local dt = math.max(0, math.min(now - self.clock, FRAME))
    self.clock = now
    if not self.at then return end
    if not self.back and not self.known then self:slide(dt) end
    self.at = math.max(0, advance(self.at, dt * (self.ended and FALL or self.back and DOWN or 1), self.back))
    if not self.ended then self.character:setVariable(ANIM .. "At", self.at / TOTAL) end
    if self.back and self.at <= (self.ended and REACH or 0) then self.at = nil end -- 播完了
end

-- 布：只是畫面。開合在 open、close 當下就改好了，窗的圖引擎也當下換成開好（蓋好）的，所以每格都比對，被換掉就在畫出來之前補回去。
-- 多人時別人真的掀開同一扇窗的布也一樣：還在看就補回小縫，看完再照伺服器說的
function Action:draw()
    local k = nil -- 第幾格；nil＝照它的開合
    -- 換過一片了；放下的途中門開了，或布又開了（伺服器說它真的掀開著，或自己馬上又掀）：不播了
    if self.known and (not self:there() or self.closing and (self.cover:isCurtainOpen() or not M.canPeek(self.cover))) then self.at = nil end
    if self.known and self.at then
        k = 0
        for _, share in ipairs(STAGES) do
            if self.at >= REACH + LIFT * share then k = k + 1 end
        end
    end
    if k ~= self.drawn or self.sprite and self.cover:getSprite() ~= self.sprite then self.sprite = M.lift(self.cover, k, self.lefty) end
    self.drawn = k
end

-- 動作還在的時候時間由它自己的 update 走；動作結束了，布在這裡落下
local function animate()
    if not peek then return end
    if peek.ended then peek:play() end
    peek:draw()
    if peek.ended and not peek.at and not (peek.closing and peek.tail > 0) then peek = nil end
end

-- 還是同一片布
function Action:there()
    local d = M.alive(self.cover) and M.coverOf(self.cover)
    return d and d.t == self.t
end

local function queued(chr) return #ISTimedActionQueue.getTimedActionQueue(chr).queue > 1 end

-- 開始之後、後面還排著別的事時都不取消：取消會連後面的動作一起清掉。不能繼續時由 update、waitToStart 收尾
function Action:isValid()
    return self:isStarted() or queued(self.character) or self:there() and not self.cover:isCurtainOpen() and M.canPeek(self.cover)
        and select(2, M.openingOf(self.cover)) ~= nil
end

-- 在走路、在瞄準、排了別的事、不在該在的地方了（被推開、掉下去）：不看了。
-- 第一次問是在「走過去」做完的當下，引擎那一格記的還是在走（IsoPlayer.java:2431-2436）：下一次再看
function Action:left()
    local p = self.character
    return self.asked > 1 and p:isPlayerMoving() or p:isAiming() or queued(p)
        or math.abs(p:getX() - self.x) + math.abs(p:getY() - self.y) + math.abs(p:getZ() - self.z) > 0.3
end

-- 看到外面之前每格都放回該在的地方：轉身的動畫自己會帶著人移動（蹲著 0.33 秒就 0.15 格），一跨到隔壁格就滑不到布邊了
function Action:put()
    self.character:setX(self.x)
    self.character:setY(self.y)
end

-- 正對著牆，不是對著窗的中間：手才會在布邊那裡。順便算好用哪隻手、要站的位置（伸手時滑過去，一定在同一格裡）
function Action:face()
    local p, _, sq = self.character, M.openingOf(self.cover)
    local hole = { x = sq:getX(), y = sq:getY(), north = self.cover:isNorth() }
    self.hole, self.spot = hole, nil
    local off, along = fromHole(hole, p:getX(), p:getY())
    self.lefty = (off >= 0) ~= hole.north -- 縫開在座標大的那一邊：面向北、東時在右手邊，面向南、西時在左手邊
    if off >= -1 and off < 1 and along >= 0 and along < 1 and math.abs(p:getZ() - sq:getZ()) < 0.1 then
        along = (M.EDGE[M.coverOf(self.cover).s] or DOOR) - SIDE
        off = off >= 0 and 0.5 or -0.5
        local x, y = hole.x + off, hole.y + along
        if hole.north then x, y = hole.x + along, hole.y + off end
        if p:canStandAt(x, y, p:getZ()) then self.spot = { x = x, y = y } end
    end
    if self.spot then p:faceLocationF(hole.north and p:getX() or hole.x, hole.north and hole.y or p:getY())
    else p:faceThisObjectAlt(self.cover) end -- 站在旁邊那格、樓梯上，或那裡停著車：不挪他
end

function Action:waitToStart()
    -- 要不要轉身，引擎在另一個執行緒算（IsoWorld.java:2890、IsoGameCharacter.java:10957-10963）：前兩次問到的可能是轉之前的答案，
    -- 會變成邊轉身邊開始、手跟不上布。第三次才一定算過了
    self.asked = (self.asked or 0) + 1
    if not self.x then self.x, self.y, self.z = self.character:getX(), self.character:getY(), self.character:getZ() end
    if self:left() then
        self:forceComplete()
        return true
    end
    self:put()
    self:face()
    -- 上一次的收尾還沒完：那個洞外面還算看得到，現在開始會把那些格子記成「本來就看得到」，整段都不保護。
    -- 剛碰到布就換一扇再看的，還要等隊友那邊收乾淨（settle）：不然他會看到人停在上一扇、用著那隻手，或舉手投降
    if peek and peek.character == self.character or telling and telling.character == self.character then return true end
    return self.asked < 3 or self.character:shouldBeTurning() or not M.liftReady(self.cover)
end

function Action:start()
    self.at, self.clock, self.facing = 0, getTimestampMs(), self.character:getDirectionAngle()
    self.known, self.closing, self.back, self.ended = nil, nil, nil, nil
    peek = self
    claim(self.character) -- 開始之前就按著的，引擎已經記下這次按壓：下一格不管是放開還是先被取消，都要收走
    -- 這三個變數不會送給別人：自己這邊播時間由我們指定的那支，隊友看到的是一直張望的那支（scripts/peek_anim.py），等手碰到布才擺（open）
    self.hand = self.lefty and "left" or "right"
    self.character:setVariable(ANIM .. "At", 0)
    self.character:setVariable(ANIM .. "Here", true)
    self.character:setVariable(ANIM .. "Hand", self.hand)
    self:setOverrideHandModels(nil, nil)
    self:setActionAnim(ANIM)
end

local function near(from, to, most) return from + math.max(-most, math.min(most, to - from)) end -- 往 to 走，最多走 most

-- 伸手的時候把人滑到位、轉正，偏了手就碰不到布邊。原版開窗、翻窗也這樣挪人（ClimbThroughWindowState.java:300-312）。
-- 差不到 16 度（蹲著是 71 度）的，引擎不會自己轉（IsoGameCharacter.java:11115-11135）
function Action:slide(dt)
    if not self.spot then return end
    local p = self.character
    self.x, self.y = near(self.x, self.spot.x, dt * SLIDE), near(self.y, self.spot.y, dt * SLIDE)
    self:put()
    local off = p:getAnimAngle() - self.facing
    local to = math.rad(self.facing + near(off - math.floor(off / 360 + 0.5) * 360, 0, dt * TURN))
    p:setTargetAndCurrentDirection(math.cos(to), math.sin(to))
end

-- 手碰到布邊了：從這裡起才真的看得到外面
function Action:open()
    self.known = seen(self.character)
    if isClient() then
        -- 隊友那邊的人偶先走到封包寫的位置才擺姿勢，擺了就走不動、也不轉身（IsoPlayer.java:6870-6893、PathFindBehavior2.java:1019-1051）。
        -- 開始時送的是滑過去之前的位置，所以那次不說哪隻手，對方什麼都不播；現在人到位了，帶著手再送一次。
        -- 不能先停再送：一般的玩家封包也帶「正在做動作」（NetworkPlayerVariables.java:34），中間那段對方不知道是哪個動作，會舉手投降
        self:setAnimVariable(ANIM .. "Hand", self.hand) -- 會送給別人；動作結束時引擎自己清掉
        self:setActionAnim(ANIM)
        telling, self.toldAt = self, getTimestampMs()
    else
        -- 單機開窗簾會讓這一區在一秒內先存一次（IsoCurtain.java:418、IsoChunkMap.java:248）。留個記號，當掉後讀檔時蓋回去（World.lua）
        M.coverOf(self.cover).peek = true
    end
    show(self.cover, true)
end

-- 剛碰到布就不看了：隊友那邊先收到結束，帶著手的那次還在等人偶走到位，走到才套用。那一刻人偶正好在轉身就擺不出來，也沒有人收尾，
-- 他兩手的東西在隊友那邊會一直不見（20 次有 2 次；PlayerActionsState.java:125-147、ModelManager.java:645-648）。
-- 所以等那邊一定套用過了，再說一次結束，多說沒有關係。還在看、或在做別的動作就等做完：現在說會把那個動作停掉。只是在走路就不用等
local function settle()
    if not telling or getTimestampMs() - telling.toldAt < SETTLE or telling.character:isPerformingAnAction() then return end
    telling.action:stopTimedActionAnim()
    telling = nil
end

-- 不看了：引擎那邊馬上蓋回去，畫面上布再慢慢放下。多人時途中可能有人動過同一片布，我們這邊看不出來：請伺服器把真正的狀態再送一次
function Action:close()
    self.character:setTimedActionToRetrigger(nil) -- 原版開完窗、開關完窗簾會把被打斷的動作接回來，窺視不用
    self.back = true
    if not self.known or self.closing then return end -- 手還沒碰到布，什麼都沒動過
    self.closing, self.tail = getTimestampMs(), TAIL
    if not self:there() then return end
    show(self.cover, false)
    if isClient() then
        local sq = self.cover:getSquare()
        sendClientCommand(self.character, M.KEY, "peeked", { x = sq:getX(), y = sq:getY(), z = sq:getZ(), t = self.t })
    else
        M.coverOf(self.cover).peek = nil
    end
end

function Action:update()
    restore()
    local open = self.known ~= nil and not self.closing
    if self:left() or not self:there() or not M.canPeek(self.cover) or self.cover:isCurtainOpen() ~= open then
        self:close()
        self:forceComplete()
        return
    end
    if self.over and not self.back then self:close() end -- 自己說不看了：手扶著布放下，動作播完才結束
    self:play()
    if not self.at then
        self:forceComplete()
    elseif not self.back and not self.known and self.at >= REACH then
        self:open()
    end
end

function Action:perform()
    self.ended = true
    ISBaseTimedAction.perform(self)
end

-- 被打、揮武器、按互動鍵開窗：引擎當下就把動作清掉。按鍵在殭屍看人之前（IsoPlayer.java:2351），所以馬上補收尾的標記
function Action:stop()
    restore()
    self:close()
    self.ended = true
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
-- 所以不讓它排，直接結束窺視。按鍵在上面的 mute。手還沒碰到布的時候布是蓋著的：選單寫的是「掀開」，照排；
-- 直接點布的（click）分不出想掀開還是不看了，當作不看了，外面才不會突然看得到你
function M.endPeek(o, click)
    if not peek or peek.cover ~= o or peek.closing or not (peek.known or click and not peek.back) then return false end
    peek.over = true
    return true
end
local toggle, later = ISWorldObjectContextMenu.onOpenCloseCurtain, ISTimedActionQueue.addGetUpAndThen
function ISWorldObjectContextMenu.onOpenCloseCurtain(worldobjects, o, player)
    if not M.endPeek(o, false) then toggle(worldobjects, o, player) end
end
function ISTimedActionQueue.addGetUpAndThen(character, action)
    local o = action.Type == "ISOpenCloseCurtain" and action.item
    if o and M.endPeek(o, true) then return end
    -- 推拉門、車庫門開著時引擎以為布在另一側，站那邊按 Shift 點門會掀到看不見的布。跟站在布那側一樣，改成關門
    if o and M.mustShut(o) and M.coverOf(o) then action = ISOpenCloseDoor:new(character, o) end
    later(character, action)
end

Events.OnPlayerUpdate.Add(mute)
Events.OnPlayerUpdate.Add(hide)
Events.OnTick.Add(unmute)
Events.OnTick.Add(restore)
Events.OnTick.Add(animate)
Events.OnTick.Add(settle)
-- 存檔時布要是蓋著的，圖也要是。這個事件在存地圖之前（GameWindow.java:1033）
Events.OnSave.Add(function()
    if not peek then return end
    peek:close()
    peek.at = nil
    peek:draw()
end)
