-- 連線：木板的傷由伺服器統一扣（server 的 BoardDamage.lua），這台電腦做兩件事。
-- 回報：這台負責的殭屍捶到木板幾下。別台負責的殭屍在這台也看得到、也會捶，那些由那一台回報。
-- 還原：捶下去，這台的木板也會扣，打光就從這台的格子上消失（IsoBarricade.java:365-369）。伺服器刪東西時只說「那一格的第幾件」
-- （RemoveItemFromSquarePacket.java:77-86），這台先少了一件，就會刪到別的東西。所以捶的時候墊著不讓它斷，這一格畫面結束再還原：
-- 剩幾點、什麼時候斷，都等伺服器說。伺服器的消息在殭屍動手之前就收完了（GameWindow.java:281），不會被蓋掉
if not isClient() then return end
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local KEEP = 200  -- 點：捶的時候至少墊到這麼多。捶一下最多扣 5 點，每捶一下又會再補
local SEND = 1500 -- 毫秒：第一下之後多久回報。伺服器每收一次會在紀錄檔寫一行（GameServer.java:2194），不要太密；它收到後還會放半秒才算

local asked = false -- 問過伺服器有沒有在做了
local acting = nil -- 這一刻正在動的殭屍。捶到東西會發聲音，別台電腦的聲音也會轉送過來，只有牠自己發的才是這台捶到的
local aim = nil    -- 牠的下一下會打到什麼。要在打之前問：打破玻璃的那一下，等聲音發出來玻璃已經不在（IsoWindow.java:439-440），再問就變成屋裡的木板
local real = {}    -- 木板 → 這一格動手之前剩幾點，就是伺服器上次說的
local hits, first = {}, 0 -- 還沒回報的，一筆是一隻殭屍打一塊；第一下的時間
local rows = {}    -- 木板 → 殭屍編號 → 上面的哪一筆

-- 最外面那片真正剩幾點。木工等級高的人釘的最多 1,500 點（IsoGameCharacter.java:4423-4446），引擎只說得出 1,000 以內的：先扣 500 再問
local function points(b)
    local left = M.boardLeft(b)
    if left ~= 1000 then return left end
    b:Damage(500)
    left = M.boardLeft(b) + 500
    b:Damage(-500) -- 扣負的＝補回去，只動最外面那片；setHealth 會連裡面幾片一起改
    return left
end

local function keep(b)
    if not b then return end
    real[b] = real[b] or points(b)
    local short = KEEP - M.boardLeft(b)
    if short > 0 then b:Damage(-short) end
end

-- 這個事件在殭屍這一格的動作之前發（IsoZombie.java:3311、3336）。打的是門、窗或空窗框時兩面都墊：玻璃可能這一下就破，換木板挨打
local function guard(z)
    local target = z:getThumpTarget()
    if not target then return end
    acting, aim = z, target:getThumpableFor(z)
    if instanceof(target, "IsoBarricade") then keep(target)
    elseif target.getBarricadeOnSameSquare then
        keep(target:getBarricadeOnSameSquare())
        keep(target:getBarricadeOnOppositeSquare())
    end
end

local function thumped(_, _, _, radius, volume, source)
    if acting == nil or source ~= acting or radius ~= 20 or volume ~= 20 then return end
    local b, target = aim, source:getThumpTarget()
    aim = target and target:getThumpableFor(source)
    if not instanceof(b, "IsoBarricade") then return end
    keep(b) -- 一次更新會連捶很多下（ThumpState.java:93-110）：睡覺快轉時量到 227 下
    if source:isRemoteZombie() then return end
    local id = source:getOnlineID()
    rows[b] = rows[b] or {}
    local row = rows[b][id]
    if not row then
        if #hits == 0 then first = getTimestampMs() end
        row = { id = id, x = b:getX(), y = b:getY(), z = b:getZ(), dir = tostring(b:getDir()), n = 0 }
        rows[b][id], hits[#hits + 1] = row, row
    end
    row.n = row.n + 1
end

local function finish()
    if acting ~= nil then
        acting = nil
        for b, left in pairs(real) do b:Damage(points(b) - left) end
        real = {}
    end
    -- 進遊戲第一格先送一份空的，問伺服器有沒有在做。不能看自己的沙盒：管理員玩到一半改過的話，要等重新啟動才算數
    if asked and (#hits == 0 or math.abs(getTimestampMs() - first) < SEND) then return end
    asked = true
    for b, list in pairs(rows) do -- 送出前就拆掉或打光的不報，不然同一個位置新釘的會替它挨打
        if b:getObjectIndex() < 0 then
            for _, row in pairs(list) do row.n = 0 end
        end
    end
    sendClientCommand(M.KEY, "thumps", hits)
    hits, rows = {}, {}
end

Events.OnGameStart.Add(function()
    if getCore():getVersionNumber() ~= M.GAME then return end
    Events.OnZombieUpdate.Add(guard)
    Events.OnWorldSound.Add(thumped)
    Events.OnTick.Add(finish)
end)

-- 伺服器說它不做，就回到原版各扣各的
Events.OnServerCommand.Add(function(module, command)
    if module ~= M.KEY or command ~= "unshared" then return end
    Events.OnZombieUpdate.Remove(guard)
    Events.OnWorldSound.Remove(thumped)
    Events.OnTick.Remove(finish)
end)
