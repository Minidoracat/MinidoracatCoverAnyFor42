-- 連線：木板的傷由伺服器統一扣（server 的 BoardDamage.lua），這台電腦做兩件事。
-- 回報：這台負責的殭屍捶到木板幾下。別台負責的殭屍在這台也看得到、也會捶，那些由那一台回報。
-- 守住：這台的木板自己也會先扣，打光就從這台的格子上消失（IsoBarricade.java:365-369）。伺服器刪東西時只說「那一格的第幾件」
-- （RemoveItemFromSquarePacket.java:77-86），這台先少了一件，就會刪到別的東西。所以殭屍動手之前，先借一點耐久給牠打得到的木板，
-- 這一格畫面結束再收回
if not isClient() then return end
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local KEEP = 200  -- 點：借到有這麼多。捶一下最多扣 5 點，每捶一下又會再補
local SEND = 1500 -- 毫秒：第一下之後多久回報。伺服器每收一次會在紀錄檔寫一行（GameServer.java:2194），不要太密；它收到後還會放半秒才算

local acting = nil -- 這一刻正在動的殭屍。捶到東西會發聲音，別台電腦的聲音也會轉送過來，只有牠自己發的才是這台捶到的
local aim = nil    -- 牠的下一下會打到什麼。要在打之前問：打破玻璃的那一下，等聲音發出來玻璃已經不在（IsoWindow.java:439-440），再問就變成屋裡的木板
local lent = {}    -- 木板 → 這一格借了幾點
local hits, first = {}, 0 -- 還沒回報的，一筆是一隻殭屍打一塊；第一下的時間
local rows = {}    -- 木板 → 殭屍編號 → 上面的哪一筆

local function keep(b)
    local short = b and KEEP - M.boardLeft(b) or 0
    if short <= 0 then return end
    b:Damage(-short) -- 扣負的＝補回去，只動最外面那片；setHealth 會連裡面幾片一起改
    lent[b] = (lent[b] or 0) + short
end

-- 這個事件在殭屍這一格的動作之前發（IsoZombie.java:3311、3336）。打的是門、窗或空窗框時兩面都借：玻璃可能這一下就破，換木板挨打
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

local function giveBack()
    if acting == nil then return end
    acting = nil
    for b, n in pairs(lent) do b:Damage(math.min(n, M.boardLeft(b) - 1)) end -- 該斷了也留 1 點：什麼時候斷由伺服器說
    lent = {}
end

local function report()
    giveBack()
    if #hits == 0 or math.abs(getTimestampMs() - first) < SEND then return end
    sendClientCommand(M.KEY, "thumps", hits)
    hits, rows = {}, {}
end

local on = false
local function update() -- 沙盒設定玩到一半也會改
    if M.sharesDamage() == on then return end
    on = not on
    giveBack() -- 每分鐘這一次排在殭屍動完、OnTick 之前（IngameState.java:1525-1554）：現在關掉，借的就沒人收了
    hits, rows = {}, {} -- 關掉之前還沒送的不要了
    local change = on and "Add" or "Remove"
    Events.OnZombieUpdate[change](guard)
    Events.OnWorldSound[change](thumped)
    Events.OnTick[change](report)
end
Events.OnGameStart.Add(update)
Events.EveryOneMinute.Add(update)
