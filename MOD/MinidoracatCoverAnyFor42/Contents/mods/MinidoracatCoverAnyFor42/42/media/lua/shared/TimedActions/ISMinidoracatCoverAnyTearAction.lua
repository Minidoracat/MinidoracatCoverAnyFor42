require "TimedActions/ISRemoveSheetAction"
require "MinidoracatCoverAny/Core"

-- 撕下一片遮布；動作與聲音照原版拆窗簾。網路上只傳「哪一格的第幾個物件」（NetObject.java:42-68），同一格先少了一片，
-- 那個編號就指到別片去，所以多帶 t（這一片什麼時候貼的），伺服器認得才撕。new 的參數名要和欄位名一樣（NetTimedAction.java:36-55）
ISMinidoracatCoverAnyTearAction = ISRemoveSheetAction:derive("ISMinidoracatCoverAnyTearAction")
local M = MinidoracatCoverAny

-- 還是排進來的時候那一片
local function same(action)
    local d = M.coverOf(action.item)
    return d ~= nil and d.t == action.t
end

function ISMinidoracatCoverAnyTearAction:isValid()
    -- 多人開始之後交給伺服器決定：遮布一消失 isValid 就變 false，會把後面排的動作清光
    if isClient() and self:isStarted() then return true end
    return same(self) and self.item:getObjectIndex() >= 0
end

function ISMinidoracatCoverAnyTearAction:complete()
    return same(self) and M.tear(self.character, self.item)
end

function ISMinidoracatCoverAnyTearAction:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    return M.time(50) -- 同原版（ISRemoveSheetAction.lua:51）
end

function ISMinidoracatCoverAnyTearAction:new(character, item, t)
    local o = ISBaseTimedAction.new(self, character)
    o.item = item
    o.t = t
    o.maxTime = o:getDuration()
    return o
end

-- 原版選單和別的 MOD 都從這裡拆窗簾：是我們的遮布就換成上面那個動作
local vanillaNew = ISRemoveSheetAction.new
function ISRemoveSheetAction:new(character, item)
    local d = not isServer() and M.coverOf(item)
    if d then return ISMinidoracatCoverAnyTearAction:new(character, item, d.t) end
    return vanillaNew(self, character, item)
end

-- 原版的動作拆到我們的遮布，是編號指錯了片，或是改過的客戶端：不給拆，拆了會變成床單
local vanillaComplete = ISRemoveSheetAction.complete
function ISRemoveSheetAction:complete()
    if M.coverOf(self.item) then return false end
    return vanillaComplete(self)
end
