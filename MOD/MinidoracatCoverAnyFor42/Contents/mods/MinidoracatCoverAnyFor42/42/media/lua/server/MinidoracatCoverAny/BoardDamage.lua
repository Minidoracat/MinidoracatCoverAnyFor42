-- 連線：殭屍打木板、鐵板、鐵條的傷由伺服器統一扣，每個人看到的才一樣。單機本來就對，不用做。
-- 照原版處理門的做法：負責那隻殭屍的電腦回報牠捶到了（ZombieHitThumpablePacket.java），伺服器扣，再告訴每個人。木板原版漏了回報，
-- 由 client 的 BoardGuard.lua 補上
if not isServer() then return end
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local MOST = 1000    -- 一次回報最多看幾筆。一筆是一隻殭屍打一塊，兩秒裡捶得到木板的沒有這麼多
local REACH = 3      -- 格：殭屍離木板多遠以內才算。打得到的只有半格多，但伺服器知道的位置會慢一兩秒
local FORGET = 10000 -- 毫秒：殭屍這麼久沒捶東西就忘掉；換人負責以後，前一個人的回報也只認這麼久
local SPARE = 2      -- 下：最後那一兩下的聲音可能比回報晚到，先認
local SETTLE = 5000  -- 毫秒：停手這麼久以後，把木板原樣再送一次
local RANDOM = 4     -- 沙盒的殭屍力氣選「隨機」：每隻是 1～4 點
local FORCE = { 5, 3, 1, [RANDOM] = 4 } -- 捶一下扣幾點，照沙盒的殭屍力氣；隨機照最大的算，寧可多分幾次打

local heard = {}   -- 殭屍編號 → { z = 那隻, at = 上次聽到的時間, n = 聽到幾下、還沒扣掉的, by = { 第幾條連線 → 牠歸這條管時，上次聽到的時間 } }
local struck = {}  -- 木板 → 上次扣的時間
local ours = false -- 正在扣的是我們自己：引擎扣一次也會發一個聲音，那不是殭屍又捶了一下

-- 第幾條連線。分割畫面最多四個人共用一條，編號連在一起（GameServer.java:2596、2608）
local function line(player) return math.floor(player:getOnlineID() / 4) end

-- 回報裡只有殭屍的編號。每捶一下，電腦還會送來一個原版的聲音，裡面就有那隻殭屍（IsoBarricade.java:378、WorldSoundManager.java:191-197）
Events.OnWorldSound.Add(function(_, _, _, radius, volume, source)
    if ours or radius ~= 20 or volume ~= 20 or not instanceof(source, "IsoZombie") then return end
    local id, now, owner = source:getOnlineID(), getTimestampMs(), source:getOwnerPlayer()
    local h = heard[id]
    if not h or h.z ~= source then -- 死了的編號會給別隻用
        h = { z = source, n = 0, by = {} }
        heard[id] = h
    end
    h.at, h.n = now, h.n + 1
    if owner then h.by[line(owner)] = now end
end)

-- 和引擎一樣，同一邊有好幾塊時只認第一塊（IsoBarricade.java 的 GetBarricadeOnSquare）
local function boardAt(hit)
    local sq = getCell():getGridSquare(hit.x, hit.y, hit.z)
    local list = sq and sq:getSpecialObjects()
    for i = 0, list and list:size() - 1 or -1 do
        local o = list:get(i)
        if instanceof(o, "IsoBarricade") and tostring(o:getDir()) == hit.dir then return o end
    end
end

-- 引擎一次只扣最外面那片，多的會丟掉（IsoBarricade.java:475-484）：先打完這片要的下數，剩下的再打下一片
local function strike(b, z, hits)
    local force = FORCE[SandboxVars.ZombieLore.Strength]
    ours = true
    while hits > 0 and b:getObjectIndex() >= 0 do
        local n = hits
        if b:getNumPlanks() > 1 then n = math.min(hits, math.ceil(M.boardLeft(b) / force)) end
        b:Thump(z, n)
        hits = hits - n
    end
    ours = false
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
-- （ZombieHitThumpablePacket.java:75-88）。原版一下就是一個封包，這裡一次報好幾下，所以再加一條：聽到幾下的聲音才認幾下。
-- 牠捶別的東西也算在裡面，所以負責的人頂多把捶門的下數改算到旁邊的木板上
Events.OnClientCommand.Add(function(module, command, player, args)
    if module ~= M.KEY or command ~= "thumps" or type(args) ~= "table" or not M.sharesDamage() then return end
    local now, from, each = getTimestampMs(), line(player), SandboxVars.ZombieLore.Strength == RANDOM
    local blows = {}
    for i = 1, MOST do
        local hit = args[i]
        if type(hit) ~= "table" then break end
        local h = M.whole(hit, "id", "x", "y", "z", "n") and heard[hit.id]
        local n = h and math.min(hit.n, h.n + SPARE) or 0
        if n > 0 and math.abs(now - (h.by[from] or 0)) < FORGET
            and math.abs(h.z:getX() - hit.x - 0.5) <= REACH and math.abs(h.z:getY() - hit.y - 0.5) <= REACH and math.abs(h.z:getZ() - hit.z) <= 1 then
            local b = boardAt(hit)
            if b then
                h.n = h.n - n
                local list = blows[b] or {}
                blows[b] = list
                if list[1] and not each then list[1].n = list[1].n + n else list[#list + 1] = { z = h.z, n = n } end
            end
        end
    end
    for b, list in pairs(blows) do -- 力氣都一樣就合起來打一次：引擎每扣一次就送給全伺服器的人（IsoObject.java 的 sync）
        local house = b:getSquare():getBuilding()
        for _, blow in ipairs(list) do strike(b, blow.z, blow.n) end
        if house and b:getObjectIndex() < 0 then wake(house) end
        struck[b] = now
    end
end)

-- 遊戲改版後會自己停用（Core.lua 的 M.GAME）：管理員從遊戲裡看不出原因，在紀錄檔說一聲
Events.OnServerStarted.Add(function()
    local now = getCore():getVersionNumber()
    if now ~= M.GAME then print("[MinidoracatCoverAnyFor42] barricade damage works like the base game: sharing it was checked on " .. M.GAME .. ", this is " .. now) end
end)

local looked = 0
Events.OnTick.Add(function()
    local now = getTimestampMs()
    if math.abs(now - looked) < 1000 then return end
    looked = now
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
