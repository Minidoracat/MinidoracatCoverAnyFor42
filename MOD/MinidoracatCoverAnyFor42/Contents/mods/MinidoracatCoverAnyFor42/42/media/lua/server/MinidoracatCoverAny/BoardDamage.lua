-- 連線：殭屍打木板、鐵板、鐵條的傷由伺服器統一扣，每個人看到的才一樣。單機本來就對，不用做。
-- 照原版處理門的做法：負責那隻殭屍的電腦回報牠捶到了（ZombieHitThumpablePacket.java），伺服器扣，再告訴每個人。木板原版漏了回報，
-- 由 client 的 BoardGuard.lua 補上
if not isServer() then return end
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local MOST = 200     -- 一次回報最多看幾下。正常兩秒送一次，一百隻一起捶也才一百下左右
local REACH = 3      -- 格：殭屍離木板多遠以內才算。打得到的只有半格多，但伺服器知道的位置會慢一兩秒
local FORGET = 10000 -- 毫秒：殭屍這麼久沒捶東西就忘掉
local SETTLE = 5000  -- 停手這麼久以後，把木板原樣再送一次
local FORCE = { 5, 3, 1, 2.5 } -- 捶一下扣幾點，照沙盒的殭屍力氣；隨機那一種每隻是 1～4，取平均

local heard = {}  -- 殭屍編號 → { z = 那隻, at = 上次聽到的時間 }
local struck = {} -- 木板 → 上次扣的時間

-- 回報裡只有殭屍的編號。每捶一下，電腦還會送來一個原版的聲音，裡面就有那隻殭屍（IsoBarricade.java:378、WorldSoundManager.java:191-197）
Events.OnWorldSound.Add(function(x, y, z, radius, volume, source)
    if radius == 20 and volume == 20 and instanceof(source, "IsoZombie") then
        heard[source:getOnlineID()] = { z = source, at = getTimestampMs() }
    end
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

-- 引擎一次只扣最外面那片，多的會丟掉（IsoBarricade.java:463-475）：先打完這片要的下數，剩下的再打下一片
local function strike(b, z, hits)
    local force = FORCE[SandboxVars.ZombieLore.Strength]
    while hits > 0 and b:getObjectIndex() >= 0 do
        local n = hits
        if b:getNumPlanks() > 1 then n = math.min(hits, math.max(math.ceil(b:getThumpCondition() * 1000 / force), 1)) end
        b:Thump(z, n)
        hits = hits - n
    end
end

-- 一筆是一下：{ id = 哪隻殭屍, x、y、z、dir = 哪一塊 }。不限一隻能捶多快：原版打門的回報也不限，而且任何一台電腦本來就能請伺服器
-- 拿掉任何東西（RemoveItemFromSquarePacket.java 只要求登入），擋這裡沒有用
Events.OnClientCommand.Add(function(module, command, _, args)
    if module ~= M.KEY or command ~= "thumps" or type(args) ~= "table" or not M.sharesDamage() then return end
    local count, by = {}, {}
    for i = 1, MOST do
        local hit = args[i]
        if type(hit) ~= "table" then break end
        local h = M.whole(hit, "id", "x", "y", "z") and heard[hit.id]
        if h and math.abs(h.z:getX() - hit.x - 0.5) <= REACH and math.abs(h.z:getY() - hit.y - 0.5) <= REACH and math.abs(h.z:getZ() - hit.z) <= 1 then
            local b = boardAt(hit)
            if b then count[b], by[b] = (count[b] or 0) + 1, h.z end
        end
    end
    local now = getTimestampMs()
    for b, n in pairs(count) do -- 同一塊的合起來打一次：引擎每扣一次就送給全伺服器的人（IsoObject.java 的 sync）
        strike(b, by[b], n)
        struck[b] = now
    end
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
        if b:getObjectIndex() < 0 then -- 打光了
        elseif math.abs(now - at) < SETTLE then fresh[b] = at
        else b:sendObjectChange(IsoObjectChange.STATE) end -- 每台電腦自己也會先扣，停手後全部對齊
    end
    heard, struck = recent, fresh
end)
