require "TimedActions/ISBaseTimedAction"
require "MinidoracatCoverAny/Core"

-- 把一種材料貼上一扇門、一扇窗或一個空窗框；mat 是 MinidoracatCoverAny.MATS 裡的名字，north 是 item:isNorth()。
-- new 的參數名要和欄位名一樣：多人由伺服器照參數名重建這個動作（NetTimedAction.java:36-55）
ISMinidoracatCoverAnyAction = ISBaseTimedAction:derive("ISMinidoracatCoverAnyAction")
local M = MinidoracatCoverAny

function ISMinidoracatCoverAnyAction:isValid()
    -- 多人開始之後交給伺服器決定：遮布一到 isValid 就變 false，會把後面排的動作清光
    if isClient() and self:isStarted() then return true end
    return M.canHang(self.character, self.item, self.mat)
        and M.canPay(self.character, self.mat, M.cost(self.mat, M.isLarge(self.item)), M.tape(self.mat))
end

function ISMinidoracatCoverAnyAction:waitToStart()
    self.character:faceThisObjectAlt(self.item)
    return self.character:shouldBeTurning()
end

function ISMinidoracatCoverAnyAction:update()
    self.character:faceThisObjectAlt(self.item)
    self.character:setMetabolicTarget(Metabolics.LightDomestic)
end

function ISMinidoracatCoverAnyAction:start()
    self:setActionAnim("Loot")
    self.character:SetVariable("LootPosition", "High")
    self:setOverrideHandModels(nil, nil)
    self.sound = self.character:playSound(M.tape(self.mat) > 0 and "FixWithTape" or "CurtainSheetAdd")
end

function ISMinidoracatCoverAnyAction:stop()
    if self.sound and self.character:getEmitter():isPlaying(self.sound) then self.character:stopOrTriggerSound(self.sound) end
    ISBaseTimedAction.stop(self)
end

function ISMinidoracatCoverAnyAction:complete()
    -- 網路上只傳「哪一格的第幾個物件」（NetObject.java:42-68）：同一格先有東西被拆掉，就會變成另一面的開口
    if not M.canHang(self.character, self.item, self.mat) or self.item:isNorth() ~= self.north then return false end
    return M.hang(self.character, self.item, self.mat)
end

function ISMinidoracatCoverAnyAction:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    return M.time(self.item and M.isLarge(self.item) and 150 or 100) -- 伺服器收到時，那個物件可能已經不在了
end

function ISMinidoracatCoverAnyAction:new(character, item, mat, north)
    local o = ISBaseTimedAction.new(self, character)
    o.item = item
    o.mat = mat
    o.north = north
    o.maxTime = o:getDuration()
    return o
end
