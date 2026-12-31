-- 連線：木板的傷由伺服器統一扣（server 的 BoardDamage.lua），這台電腦做兩件事。
-- 回報：這台負責的殭屍捶到木板幾下。別台負責的殭屍在這台也看得到、也會捶，那些由那一台回報。
-- 守住：這台的木板自己也會先扣，打光的話會從這台的格子上消失，還會請伺服器一起刪（IsoBarricade.java:365-369）；伺服器刪東西時只說
-- 「那一格的第幾件」，少了一件就會刪錯（RemoveItemFromSquarePacket.java:77-86）。所以每隻殭屍動手之前，先把牠打得到的木板補到不會斷
if not isClient() then return end
require "MinidoracatCoverAny/Core"

local M = MinidoracatCoverAny
local KEEP = 200  -- 最外面那片至少留這麼多：比一格畫面打得掉的多，又還在「快斷了」那一段，看起來一樣
local SEND = 2000 -- 毫秒：多久回報一次。伺服器每收一次會在紀錄檔寫一行（GameServer.java:2194），不要太密

local acting = nil -- 這一刻正在動的殭屍。捶到東西會發聲音，別台電腦的聲音也會轉送過來，只有牠自己發的才是這台捶到的
local hits, sent = {}, 0

local function keep(b)
    if not b then return end
    local left = b:getThumpCondition() * (b:isMetal() and 5000 or b:isMetalBar() and 3000 or 1000)
    if left < KEEP then b:Damage(left - KEEP) end -- 扣負的＝補回去，只動最外面那片；setHealth 會連裡面幾片一起改
end

-- 這個事件在殭屍這一格的動作之前發（IsoZombie.java:3311、3336）。打的是門、窗或空窗框時兩面都補：玻璃可能這一下就破，換木板挨打
local function guard(z)
    local target = z:getThumpTarget()
    if not target then return end
    acting = z
    if instanceof(target, "IsoBarricade") then keep(target)
    elseif target.getBarricadeOnSameSquare then
        keep(target:getBarricadeOnSameSquare())
        keep(target:getBarricadeOnOppositeSquare())
    end
end

local function thumped(_, _, _, radius, volume, source)
    if acting == nil or source ~= acting or radius ~= 20 or volume ~= 20 or source:isRemoteZombie() then return end
    local target = source:getThumpTarget()
    local b = target and target:getThumpableFor(source)
    if instanceof(b, "IsoBarricade") then
        hits[#hits + 1] = { id = source:getOnlineID(), x = b:getX(), y = b:getY(), z = b:getZ(), dir = tostring(b:getDir()) }
    end
end

local function report()
    acting = nil
    if #hits == 0 then return end
    local now = getTimestampMs()
    if math.abs(now - sent) < SEND then return end
    sendClientCommand(M.KEY, "thumps", hits)
    hits, sent = {}, now
end

local on = false
local function update() -- 沙盒設定玩到一半也會改
    if M.sharesDamage() == on then return end
    on = not on
    local change = on and "Add" or "Remove"
    Events.OnZombieUpdate[change](guard)
    Events.OnWorldSound[change](thumped)
    Events.OnTick[change](report)
end
Events.OnGameStart.Add(update)
Events.EveryOneMinute.Add(update)
