-- 連線：殭屍打木板、鐵板、鐵條的傷由伺服器統一扣，每個人看到的才一樣。單機本來就對，不用做。
-- 照原版處理門的做法：負責那隻殭屍的電腦回報牠捶到了（ZombieHitThumpablePacket.java），伺服器扣，再告訴每個人。木板原版漏了回報，
-- 由 client 的 BoardGuard.lua 補上
if not isServer() then return end
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local clock = GameTime.getServerTimeMills -- 毫秒。不用 getTimestampMs：主機對時會把它往回調。從哪一刻算起不一定，只能拿兩次相減
local SHUFFLE = "SwitchZombiesOwnershipEachUpdate" -- 伺服器開了這個選項就不做：殭屍一直換人管，還不記是誰（NetworkZombieManager.java:62-80），分不出該聽誰的
local WAIT = 500     -- 毫秒：回報收到後放這麼久才算。最後那一兩下的聲音可能比它晚到，還沒聽過聲音就不認得那隻殭屍
local MOST = 1000    -- 一次回報最多看幾筆。一筆是一隻殭屍打一塊，兩秒裡捶得到木板的沒有這麼多
local REACH = 3      -- 格：殭屍離木板多遠以內才算。打得到的只有半格多，但伺服器知道的位置會慢一兩秒
local FORGET = 10000 -- 毫秒：殭屍這麼久沒捶東西就忘掉；換人負責以後，前一個人的回報也只認這麼久
local EACH = 500     -- 毫秒：一隻殭屍捶一下，至少算牠花了這麼久。照捶門的動畫，最快的捶法是 1.25 秒一下
local SPAN = 5000    -- 毫秒：最近這段時間沒用到的還能補算，連線卡一下、好幾份回報擠在一起才不會少算
local PLENTY = 10000 -- 下：快轉時一筆最多算這麼多。最耐打的一塊（木工 10 級釘的鐵板）是 7,500 點；再多，引擎的整數會溢位，變成在補木板
local SETTLE = 5000  -- 毫秒：停手這麼久以後，把木板原樣再送一次
local BODY = 5000    -- 毫秒：殭屍被打死以後，引擎隔這麼久才把牠的物件拿去當別隻用（VirtualZombieManager.java:141）
local HARDEST = 5    -- 點：捶一下最多扣這麼多，沙盒的殭屍力氣選「強」的時候
local RANDOM = 4     -- 沙盒的殭屍力氣選「隨機」：每隻是 1～4 點
local QUEUE = 8      -- 一台電腦最多幾份回報在等。正常 1.5 秒一份、半秒就算掉；連線卡住 FORGET 那麼久再一起送到，也放得下

local on = false     -- 這一場有沒有在做
local heard = {}     -- 殭屍編號 → { z = 那隻, at = 上次聽到的時間, by = { 玩家 → 那隻歸他管時，上次聽到的時間 }, paid = 算到什麼時候, died = 被打死的時間 }
local waiting = {}   -- 收到、還沒算的回報
local striking = false -- 正在扣：這時的聲音是引擎替伺服器自己這幾下發的（IsoBarricade.java:378），不能當成聽到牠在捶
local struck = {}    -- 木板 → 上次扣的時間
local rushed         -- 上次在快轉的時間
local born, mixed    -- 開機時的殭屍力氣；每隻力氣可能不一樣＝true

-- 回報裡只有殭屍的編號。每捶一下，電腦還會送來一個原版的聲音，裡面就有那隻殭屍（IsoBarricade.java:378、WorldSoundManager.java:191-197）。
-- 聲音只拿來認是哪隻、歸誰管，不能拿來數幾下：看得到的電腦都會送，一下會聽到好幾聲，伺服器也不驗真假（WorldSoundPacket.java:111-114）
Events.OnWorldSound.Add(function(_, _, _, radius, volume, source)
    if not on or striking or radius ~= 20 or volume ~= 20 or not instanceof(source, "IsoZombie") then return end
    local id, now, owner = source:getOnlineID(), clock(), source:getOwnerPlayer()
    local h = heard[id]
    if not h or h.z ~= source then -- 死了的編號會給別隻用
        h = { z = source, by = {}, paid = now - SPAN }
        heard[id] = h
    end
    h.at = now
    if owner then h.by[owner] = now end
end)

-- 被打死的當下發，這時編號還在（IsoZombie.java:5372-5386）
Events.OnZombieDead.Add(function(z)
    local h = heard[z:getOnlineID()]
    if h and h.z == z then h.died = clock() end
end)

-- 送這份回報的人，剛剛有沒有負責過那隻。那隻離開地圖以後，引擎會把同一個物件拿去當別隻用，編號就對不上了。被打死的編號也沒了，
-- 但物件還會留一下，死前最後那幾下要算
local function owned(h, id, report, now)
    if h.z:getOnlineID() ~= id and not (h.died and now - h.died < BODY) then return false end
    for _, p in ipairs(report.from) do
        local at = h.by[p]
        if at and report.at - at < FORGET then return true end
    end
    return false
end

-- 說捶了 n 下，其中幾下可以算：每算一下，用掉那隻 EACH 的時間，最多補算 SPAN。快轉時一格就過好幾分鐘，回報又晚一兩秒才到，
-- 不知道牠捶得了幾下，所以快轉中和剛結束的 SPAN 裡照單全收
local function afford(h, n, now)
    if rushed and now - rushed <= SPAN then return math.min(n, PLENTY) end
    h.paid = math.max(h.paid, now - SPAN)
    n = math.min(n, math.floor((now - h.paid) / EACH))
    h.paid = h.paid + n * EACH
    return n
end

-- 和引擎一樣，同一邊有好幾塊時只認第一塊（IsoBarricade.java 的 GetBarricadeOnSquare）
local function boardAt(hit)
    local sq = getCell():getGridSquare(hit.x, hit.y, hit.z)
    local list = sq and sq:getSpecialObjects()
    for i = 0, list and list:size() - 1 or -1 do
        local o = list:get(i)
        if instanceof(o, "IsoBarricade") and tostring(o:getDir()) == hit.dir then return o end
    end
end

-- 引擎一次只扣最外面那片，多的會丟掉（IsoBarricade.java:475-484）：一次頂多打「力氣最大的剛好打斷這片」的下數，剩下的再打
local function strike(b, z, hits)
    while hits > 0 and b:getObjectIndex() >= 0 do
        local n = hits
        if b:getNumPlanks() > 1 then n = math.min(hits, math.ceil(M.boardLeft(b) / HARDEST)) end
        b:Thump(z, n)
        hits = hits - n
    end
end

-- 木板打光時引擎會叫醒那棟屋裡睡著的人，可是只叫得到自己這台的（IsoBarricade.java:361-364）。每台電腦的木板現在都由伺服器說了才不見，
-- 所以照殭屍咬到人的做法，請他們的電腦叫醒（AttackState.java:244-246）
local function wake(house)
    local all = getOnlinePlayers()
    for i = 0, all:size() - 1 do
        local p = all:get(i)
        local sq = p:isAsleep() and p:getCurrentSquare()
        if sq and sq:getBuilding() == house then p:sendObjectChange(IsoObjectChange.WAKE_UP) end
    end
end

-- 一筆：{ id = 哪隻殭屍, x、y、z、dir = 哪一塊, n = 幾下 }。和原版驗打門的回報一樣，只認負責那隻的人，那隻也要在旁邊
-- （ZombieHitThumpablePacket.java:65-78）。原版不管打得多快，這裡一筆能寫好幾下，所以另外限制速度；沒超過的話，
-- 負責的人還是可以把捶別的東西的下數改算到旁邊的木板上
local function take(report)
    local now, blows = clock(), {}
    for _, hit in ipairs(report.hits) do
        local b = hit.board
        local h = M.alive(b) and heard[hit.id]
        if h and hit.n > 0 and owned(h, hit.id, report, now)
            and math.abs(h.z:getX() - hit.x - 0.5) <= REACH and math.abs(h.z:getY() - hit.y - 0.5) <= REACH and math.abs(h.z:getZ() - hit.z) <= 1 then
            local n = afford(h, hit.n, now)
            if n > 0 then
                local list = blows[b] or {}
                blows[b] = list
                if list[1] and not mixed then list[1].n = list[1].n + n else list[#list + 1] = { z = h.z, n = n } end
            end
        end
    end
    for b, list in pairs(blows) do -- 力氣都一樣就合起來打一次：引擎每扣一次就送給全伺服器的人（IsoObject.java 的 sync）
        local house = b:getSquare():getBuilding()
        for _, blow in ipairs(list) do strike(b, blow.z, blow.n) end
        if house and b:getObjectIndex() < 0 then wake(house) end
        struck[b] = now
    end
end

Events.OnClientCommand.Add(function(module, command, player, args)
    if module ~= M.KEY or command ~= "thumps" then return end
    if not on then return sendServerCommand(player, M.KEY, "unshared", {}) end
    if type(args) ~= "table" then return end -- 每台電腦進遊戲時送來問的那份是空的，空的表引擎會送成 nil（GameClient.java:1660）
    -- 分割畫面最多四個人共用一條連線，編號連在一起（GameServer.java:2596、2608）。記人、不記編號：有人離線，編號馬上會給下一個進來的
    local first, from = player:getOnlineID(), {}
    first = first - first % 4
    local queued = 0
    for _, report in ipairs(waiting) do
        if report.first == first then queued = queued + 1 end
    end
    if queued >= QUEUE then return end
    for id = first, first + 3 do from[#from + 1] = getPlayerByOnlineID(id) end
    -- 是哪一塊收到就認好：等著算的半秒裡可能拆了又釘，不能算到新的那塊上
    local hits = {}
    for i = 1, MOST do
        local hit = args[i]
        if type(hit) ~= "table" then break end
        hit.board = M.whole(hit, "id", "x", "y", "z", "n") and boardAt(hit) or nil
        if hit.board then hits[#hits + 1] = hit end
    end
    waiting[#waiting + 1] = { at = clock(), first = first, from = from, hits = hits }
end)

-- 做不做在開機時決定，管理員玩到一半改開關，要重新啟動才算數。不做的時候各扣各的，有人的畫面上可能已經少了幾塊木板，這時換成由伺服器叫大家刪，
-- 就會刪到別的東西（BoardGuard.lua 開頭）；反過來也一樣，已經送出去的刪除還在路上。
-- 有兩種情形會自己停用，管理員從遊戲裡看不出原因，在紀錄檔說一聲
Events.OnServerStarted.Add(function()
    local now = getCore():getVersionNumber()
    local why = now ~= M.GAME and "sharing it was checked on " .. M.GAME .. ", this is " .. now
        or getServerOptions():getBoolean(SHUFFLE) and SHUFFLE .. " is on"
    if why then print("[MinidoracatCoverAnyFor42] barricade damage works like the base game: " .. why) end
    on = not why and MinidoracatBoardDamage == nil and getSandboxOptions():getOptionByName("MinidoracatCoverAny.ShareBarricadeDamage"):getValue()
    if on then MinidoracatBoardDamage = M.KEY end -- 別的 MOD 也要做的話，先登記的那個做，不能兩個一起扣
end)

local looked = clock()
Events.OnTick.Add(function()
    if not on then return end
    local now, time, power = clock(), getGameTime(), SandboxVars.ZombieLore.Strength
    -- 大家都睡著，時間在快轉。沒有函式直接說，拿有算快轉的和沒算的比（GameTime.java:960-989、1008-1012）
    if time:getTimeDelta() * 60 / time:getUnmoddedMultiplier() > 1.01 then rushed = now end
    born = born or power
    mixed = mixed or power == RANDOM or power ~= born -- 開機後改過，改回來也一樣：每隻的力氣在出現時就定了（IsoZombie.java:3839-3852）
    striking = true
    while waiting[1] and now - waiting[1].at >= WAIT do take(table.remove(waiting, 1)) end
    striking = false
    if now - looked < 1000 then return end
    looked = now
    local recent, fresh = {}, {}
    for id, h in pairs(heard) do
        if now - h.at < FORGET + WAIT then recent[id] = h end -- 加 WAIT：還在等的回報也認得
    end
    for b, at in pairs(struck) do
        if not M.alive(b) then -- 打光了，或那塊地圖卸掉了
        elseif now - at < SETTLE then fresh[b] = at
        else b:sendObjectChange(IsoObjectChange.STATE) end -- 邊打邊走過來的人，地圖還在路上時的那幾下收不到；引擎只替門窗補送（IsoDoor.java:794）
    end
    heard, struck = recent, fresh
end)
