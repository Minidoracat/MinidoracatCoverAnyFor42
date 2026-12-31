-- 連線：殭屍打木板、鐵板、鐵條的傷由伺服器統一扣，每個人看到的才一樣。單機本來就對，不用做。
-- 照原版處理門的做法：負責那隻殭屍的電腦回報牠捶到了（ZombieHitThumpablePacket.java），伺服器扣，再告訴每個人。木板原版漏了回報，
-- 由 client 的 BoardGuard.lua 補上
if not isServer() then return end
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local WAIT = 500     -- 毫秒：回報收到後放這麼久才算。最後那一兩下的聲音可能比它晚到，還沒聽過聲音就不認得那隻殭屍
local MOST = 1000    -- 一次回報最多看幾筆。一筆是一隻殭屍打一塊，兩秒裡捶得到木板的沒有這麼多
local REACH = 3      -- 格：殭屍離木板多遠以內才算。打得到的只有半格多，但伺服器知道的位置會慢一兩秒
local FORGET = 10000 -- 毫秒：殭屍這麼久沒捶東西就忘掉；換人負責以後，前一個人的回報也只認這麼久
local RATE = 2       -- 下：一隻殭屍一秒最多算這麼多。照捶門的動畫，最快的（在地上爬的）一秒 0.7 下，站著的 0.4 下
local SPAN = 5       -- 秒：這幾秒裡沒用到的下數還能補算，連線卡一下、好幾份回報擠在一起才不會少算
local SETTLE = 5000  -- 毫秒：停手這麼久以後，把木板原樣再送一次
local HARDEST = 5    -- 點：捶一下最多扣這麼多，沙盒的殭屍力氣選「強」的時候
local RANDOM = 4     -- 沙盒的殭屍力氣選「隨機」：每隻是 1～4 點

local heard = {}     -- 殭屍編號 → { z = 那隻, at = 上次聽到的時間, by = { 玩家 → 那隻歸他管時，上次聽到的時間 }, paid = 算到第幾秒 }
local waiting = {}   -- 收到、還沒算的回報
local struck = {}    -- 木板 → 上次扣的時間
local lived = 0      -- 殭屍活動了幾秒：大家都睡著、時間快轉的時候，跟著變快
local marks = { 0 }  -- 最近 SPAN 秒，每秒記一次 lived；第一個最舊
local born, mixed    -- 開機時的殭屍力氣；每隻力氣可能不一樣＝true

-- 回報裡只有殭屍的編號。每捶一下，電腦還會送來一個原版的聲音，裡面就有那隻殭屍（IsoBarricade.java:378、WorldSoundManager.java:191-197）。
-- 聲音只拿來認是哪隻、歸誰管，不能拿來數幾下：看得到的電腦都會送，一下會聽到好幾聲，伺服器也不驗真假（WorldSoundPacket.java:111-114）
Events.OnWorldSound.Add(function(_, _, _, radius, volume, source)
    if radius ~= 20 or volume ~= 20 or not instanceof(source, "IsoZombie") then return end
    local id, now, owner = source:getOnlineID(), getTimestampMs(), source:getOwnerPlayer()
    local h = heard[id]
    if not h or h.z ~= source then -- 死了的編號會給別隻用
        h = { z = source, by = {}, paid = 0 }
        heard[id] = h
    end
    h.at = now
    if owner then h.by[owner] = now end
end)

-- 送這份回報的人，剛剛有沒有負責過那隻
local function owned(h, report)
    for _, p in ipairs(report.from) do
        if math.abs(report.at - (h.by[p] or 0)) < FORGET then return true end
    end
    return false
end

-- 說捶了 n 下，其中幾下可以算：每算一下，用掉那隻的 1 / RATE 秒
local function afford(h, n)
    local from = math.max(h.paid, marks[1])
    n = math.min(n, math.floor((lived - from) * RATE))
    h.paid = from + n / RATE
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
    mixed = mixed or born == RANDOM or born ~= SandboxVars.ZombieLore.Strength -- 開機後改過：已經在場的那些不會跟著變（IsoZombie.java:3839-3852）
    local blows = {}
    for i = 1, MOST do
        local hit = report.hits[i]
        if type(hit) ~= "table" then break end
        local h = M.whole(hit, "id", "x", "y", "z", "n") and heard[hit.id]
        if h and hit.n > 0 and owned(h, report)
            and math.abs(h.z:getX() - hit.x - 0.5) <= REACH and math.abs(h.z:getY() - hit.y - 0.5) <= REACH and math.abs(h.z:getZ() - hit.z) <= 1 then
            local b = boardAt(hit)
            local n = b and afford(h, hit.n) or 0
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
        struck[b] = getTimestampMs()
    end
end

Events.OnClientCommand.Add(function(module, command, player, args)
    if module ~= M.KEY or command ~= "thumps" or type(args) ~= "table" or not M.sharesDamage() then return end
    -- 分割畫面最多四個人共用一條連線，編號連在一起（GameServer.java:2596、2608）。記人、不記編號：有人離線，編號馬上會給下一個進來的
    local first, from = player:getOnlineID(), {}
    first = first - first % 4
    for id = first, first + 3 do from[#from + 1] = getPlayerByOnlineID(id) end
    waiting[#waiting + 1] = { at = getTimestampMs(), from = from, hits = args }
end)

-- 有兩種情形會自己停用（Core.lua 的 M.sharesDamage）：管理員從遊戲裡看不出原因，在紀錄檔說一聲
Events.OnServerStarted.Add(function()
    born = SandboxVars.ZombieLore.Strength
    local now = getCore():getVersionNumber()
    local why = now ~= M.GAME and "sharing it was checked on " .. M.GAME .. ", this is " .. now
        or getServerOptions():getBoolean(M.SHUFFLE) and M.SHUFFLE .. " is on"
    if why then print("[MinidoracatCoverAnyFor42] barricade damage works like the base game: " .. why) end
end)

local looked = 0
Events.OnTick.Add(function()
    local now = getTimestampMs()
    lived = lived + getGameTime():getTimeDelta()
    while waiting[1] and math.abs(now - waiting[1].at) >= WAIT do take(table.remove(waiting, 1)) end
    if math.abs(now - looked) < 1000 then return end
    looked = now
    marks[#marks + 1] = lived
    if #marks > SPAN then table.remove(marks, 1) end
    local recent, fresh = {}, {}
    for id, h in pairs(heard) do
        if math.abs(now - h.at) < FORGET then recent[id] = h end
    end
    for b, at in pairs(struck) do
        if not M.alive(b) then -- 打光了，或那塊地圖卸掉了
        elseif math.abs(now - at) < SETTLE then fresh[b] = at
        else b:sendObjectChange(IsoObjectChange.STATE) end -- 每台電腦自己也會先扣，停手後全部對齊
    end
    heard, struck = recent, fresh
end)
