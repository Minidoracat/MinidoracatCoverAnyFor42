require "TimedActions/ISBaseTimedAction"
require "MinidoracatCoverAny/Core"

-- 把一種材料貼上一扇門、一扇窗或一個空窗框；mat 是 MinidoracatCoverAny.MATS 裡的名字。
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
    return M.hang(self.character, self.item, self.mat)
end

function ISMinidoracatCoverAnyAction:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    return M.time(M.isLarge(self.item) and 150 or 100)
end

function ISMinidoracatCoverAnyAction:new(character, item, mat)
    local o = ISBaseTimedAction.new(self, character)
    o.item = item
    o.mat = mat
    o.maxTime = o:getDuration()
    return o
end
