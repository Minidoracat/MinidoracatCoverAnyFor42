--[[
煙霧測試：用假引擎載入**真正的** MOD Lua，跑行為情境並斷言結果。

    lua scripts/smoke_harness.lua        （repo 根目錄執行；標準 Lua 5.3 以上）

假引擎照反編譯寫，和直覺不同的幾件事（出處見知識庫 api-sources）：
- 遊戲的 Kahlua 對負數取 % 會回負的（KahluaThread.java:1044-1050），標準 Lua 不會：這裡測不出那種錯
- IsoDoor.addSheet 吃掉主背包第一張床單、掛上去是掀開的；removeSheet 塞一張床單到背包最後
- 布的圖塊在第一次問的時候鎖死在門上，之後不換
- 被打壞的門掉一張床單，車庫門不掉；車庫門的移除事件會重複發
- OnObjectAboutToBeRemoved 裡不能拿掉那個物件，也不該動同一格
- 燒掉：門窗與窗簾先被拿掉，整格燒完才標焦黑；車庫門每一片的格子都會被燒一次；地圖上的空窗框留著，玩家蓋的整個換成焦牆、不發事件
- Java 例外不會中斷 Lua：記一筆錯誤、回 nil（fault）。每個情境最後都要求沒有錯誤
- Moveables.<圖塊> 沒有物品腳本：背包的 AddItem(名字) 回 nil；造出來的物品型別是 Base.<圖塊>（InventoryItemFactory.java:144-147）
- 水是單精度，照比例扣；差 0.0001 公升以內當成空的（FluidContainer.java:697-710、1005-1007）
- 窺視時每次玩家更新的順序（W.step）：OnPlayerUpdate → 殭屍看人 → 動作的 update → 送殭屍封包 → OnTick

限制：這是標準 Lua，不是 Kahlua；長相、光線、封包先後要實機（.claude/skills/coverany-e2e/）。
]]

local MOD = "MOD/MinidoracatCoverAnyFor42/Contents/mods/MinidoracatCoverAnyFor42/42/media"
local MEDIA = MOD .. "/lua"
local DEPTH = "MOD/MinidoracatCoverAnyFor42/Contents/mods/MinidoracatCoverAnyFor42/common/media/tileDepthTextureAssignments.txt"
local INFO = assert(io.open("MOD/MinidoracatCoverAnyFor42/Contents/mods/MinidoracatCoverAnyFor42/42/mod.info", "rb"))
VERSION = INFO:read("*a"):match("modversion=(%d+%.%d+%.%d+)%-") -- 這一版是給哪個遊戲版本的
INFO:close()
local CURTAIN = "fixtures_windows_curtains_01_"
local itemFile = assert(io.open(MOD .. "/scripts/MinidoracatCoverAny_items.txt", "rb"))
local ITEMS = itemFile:read("*a") -- 自己加的物品和配方
itemFile:close()
-- 每套圖的名字；兩種美國旗共用一套，尾巴的 b、c＝報紙、紙箱、破爛的紙箱的第三四款、第五六款
local PICTURES = { "news", "card", "bag", "sheet", "tarp", "flagus", "flagky", "tarpbio", "newsb", "cardb", "cardlarge", "cardtorn", "cardtornb", "newsc", "cardc" }
local WINDOWS = { "fit", table.unpack(PICTURES) } -- 窗的圖多一套：原版床單用的

local failures = 0
local function check(ok, label)
    if ok then print("  PASS  " .. label)
    else failures = failures + 1; print("  FAIL  " .. label) end
end
local function same(got, want, label)
    check(got == want, got == want and label or string.format("%s（要 %s，得到 %s）", label, tostring(want), tostring(got)))
end

-- 模型腳本裡寫了哪些：名稱 → 內容
local scripts
function modelScripts()
    if scripts then return scripts end
    scripts = {}
    local file = assert(io.open(MOD .. "/scripts/MinidoracatCoverAny_models.txt", "rb"))
    for name, body in file:read("*a"):gmatch("model (%w+_%w+)%s*(%b{})") do scripts["Base." .. name] = body end
    file:close()
    return scripts
end

-- ===== 假引擎 =======================================================================================
-- mode：sp（單機）、server、client；firstPerson：裝了第一人稱 MOD；before：進遊戲（開伺服器）的前一刻要改的。每次呼叫都是全新的世界，回傳操作它的把手
local function world(mode, sandbox, firstPerson, before)
    local W = { faults = {}, sent = {}, removed = {}, logs = {} }
    local function fault(msg) W.faults[#W.faults + 1] = msg end
    local function sent(what) W.sent[what] = (W.sent[what] or 0) + 1 end
    print = function(...) W.logs[#W.logs + 1] = table.concat({ ... }, " ") end

    local ev = {}
    Events = setmetatable({}, { __index = function(_, k)
        ev[k] = ev[k] or {}
        return { Add = function(f) table.insert(ev[k], f) end, Remove = function(f) for i, x in ipairs(ev[k]) do if x == f then table.remove(ev[k], i) return end end end }
    end })
    function W.fire(k, ...) for _, f in ipairs({ table.unpack(ev[k] or {}) }) do f(...) end end
    local clock, shift = 1000000, 0 -- 真的時鐘是一個很大的數字；shift＝主機對時調掉多少
    local passed = 0
    function W.tick(n, ms) for _ = 1, n or 1 do passed = ms or 34; clock = clock + passed; W.fire("OnTick") end end -- 一個 tick 34 毫秒；ms 給小一點＝畫面很快的電腦
    -- W.speed＝大家都睡著，時間快轉幾倍；W.fps＝引擎估的畫面快慢，主機的時鐘被往回調會變成負的、很大的（GameTime.java:960-1012、GameServer.java:1148-1156）
    getGameTime = function() return {
        getTimeDelta = function() return passed / 1000 * (W.fps or 1) * (W.speed or 1) end,
        getUnmoddedMultiplier = function() return passed / 1000 * (W.fps or 1) * 60 end,
    } end

    isServer, isClient = function() return mode == "server" end, function() return mode == "client" end
    instanceof = function(o, t) return type(o) == "table" and rawget(o, "is") ~= nil and o.is[t] == true end
    luautils = {
        stringStarts = function(s, p) return s:sub(1, #p) == p end,
        walkAdjWindowOrDoor = function(_, _, _, keep) W.keptQueue = keep; return true end,
    }
    getText = function(key, ...) return table.concat({ key, ... }, "|") end
    FluidUtil = { getAmountFormatted = function(n) -- FluidUtil.java:63-70，收的是單精度
        local function single(v) return (string.unpack("f", string.pack("f", v))) end
        n = single(n)
        if n < 1 then return math.floor(single(n * 1000) + 0.5) .. "mL" end
        return string.format(n < 10 and "%.2f" or "%.1f", n):gsub("%.?0+$", "") .. "L"
    end }
    getItemName = function(t) return "name:" .. t end
    Translator = { getMoveableDisplayName = function(n) return "moveable:" .. n end }
    ZombRandFloat = function(a) return a end
    ZombRand = function() return 0 end
    SandboxVars = { MinidoracatCoverAny = { SmallCost = 1, LargeCost = 2, TapeUses = 1, TimeMultiplier = 1, NewspaperNeedsGlass = true, AllowPeek = true, FitSheets = true,
        FitBarricades = true, ShareBarricadeDamage = true }, ZombieLore = { Strength = 2 } }
    for k, v in pairs(sandbox or {}) do SandboxVars.MinidoracatCoverAny[k] = v end
    W.options = {} -- 引擎那份；SandboxVars 故意留在舊值
    getSandboxOptions = function() return { getOptionByName = function(_, name)
        local key = name:match("^MinidoracatCoverAny%.(.+)$")
        return { getValue = function() if W.options[key] ~= nil then return W.options[key] end return SandboxVars.MinidoracatCoverAny[key] end }
    end } end
    ItemTag = { TAPE = "Tape", GARBAGE_BAG = "GarbageBag" }
    IsoFlagType = { burntOut = "burntOut", smoke = "smoke" }
    getTimestampMs = function() if not W.sameMs then clock = clock + 1 end return clock + shift end
    GameTime = { getServerTimeMills = function() -- 不管對時（GameTime.java:159-173），從哪一刻算起不一定，這裡從負的開始。客戶端要連上一陣子才準
        assert(mode == "server")
        if not W.sameMs then clock = clock + 1 end
        return clock - 1001000
    end }
    function W.wait(ms) clock = clock + ms end
    function W.adjust(ms) shift = shift + ms end
    getNumActivePlayers = function() return W.players or 1 end
    -- 按鍵：W.key＝手指按著互動鍵，W.shift＝Shift 按著，W.bind＝互動鍵綁在哪（沒寫＝主鍵，"alt"＝副鍵，"mouse"＝滑鼠側鍵）。
    -- W.typing＝正在打字，鍵盤的鍵引擎都當作沒按（滑鼠側鍵照算）；W.masked＝滑鼠移到物品欄上、或組合鍵的 Ctrl 先放，只有互動鍵當作沒按
    -- （GameKeyboard.java:96-130、CharacterInputKeyBinding.java:55-68、Core.java:2393-2429）
    isShiftKeyDown = function() return not W.typing and W.shift == true end
    GameKeyboard = { isKeyDownRaw = function(code)
        assert(code < 256, "滑鼠鍵不在鍵盤的表裡")
        return code == (W.bind == "alt" and 33 or 18) and W.bind ~= "mouse" and W.key == "Interact"
    end }
    isMouseButtonDown = function(n) return n == 3 and W.bind == "mouse" and W.key == "Interact" end
    getCore = function() return {
        getKey = function(_, name) return name == "Interact" and (W.bind == "mouse" and 10003 or 18) or 0 end,
        getAltKey = function(_, name) return name == "Interact" and W.bind == "alt" and 33 or 0 end,
        getVersionNumber = function() return W.version or VERSION end,
    } end
    getServerOptions = function() return { getBoolean = function(_, name)
        assert(name == "SwitchZombiesOwnershipEachUpdate", "沒有這個伺服器選項")
        return W.shuffle == true
    end } end
    IsoObjectChange = { STATE = "STATE", WAKE_UP = "WAKE_UP" }
    sendClientCommand = function(p, module, command, args)
        if type(p) == "string" then module, command, args = p, module, command end -- 不帶玩家的那一種（LuaManager.java:8842）
        if command == "thumps" and not next(args) then W.asked = (W.asked or 0) + 1 return end -- 進遊戲時問伺服器的，分開記
        W.commands = W.commands or {}
        table.insert(W.commands, { module, command, args })
    end
    sendServerCommand = function(p, module, command, args) -- 第一個給玩家＝只送他，沒給＝送每個人（LuaManager.java:8878、8888）
        assert(mode == "server")
        if type(p) == "string" then p, module, command, args = "all", p, module, command end
        W.told = W.told or {}
        table.insert(W.told, { p, module, command, args })
    end
    W.zombies = {}
    Metabolics = {}
    invalidateLighting = function() sent("lighting") end

    -- 沒有的方法一律當錯字；方法名都是駝峰，欄位名都不是
    local function class(...)
        local is = {}
        for _, n in ipairs({ ... }) do is[n] = true end
        local c, name = {}, (...)
        function c.make(fields)
            fields.is = is
            return setmetatable(fields, { __index = function(_, k)
                local v = c[k]
                if v == nil and type(k) == "string" and k:match("^[A-Za-z]+[A-Z]") and k ~= "getBarricadeOnSameSquare" then error(name .. " 沒有 " .. k, 2) end -- 那一支是拿來問「能不能釘木板」的
                return v
            end })
        end
        return c
    end
    local function jlist(t)
        local function ok(i, what) if i >= 0 and i < #t then return true end fault(what .. " " .. i .. " of " .. #t) end
        return {
            size = function() return #t end,
            get = function(_, i) if ok(i, "get") then return t[i + 1] end end,
            set = function(_, i, v) if ok(i, "set") then t[i + 1] = v end end,
        }
    end

    -- 圖塊 -------------------------------------------------------------------------------------------
    local named, byId, nextId = {}, {}, 1000
    local Sprite = class("IsoSprite")
    function Sprite:getName() return self.name end
    function Sprite:getID() return self.id end
    function Sprite:LoadSingleTexture(n) self.art = n end
    function Sprite:hasNoTextures() return W.noArt == true end
    getSprite = function(n)
        if not named[n] then nextId = nextId + 1; named[n] = Sprite.make({ name = n, id = nextId, art = n }); byId[nextId] = named[n] end
        return named[n]
    end
    local map = { get = function(_, k) return named[k] end, put = function(_, k, v) named[k] = v end, containsKey = function(_, k) return named[k] ~= nil end }
    IsoSpriteManager = { instance = { getNamedMap = function() return map end } }
    IsoSprite = { setSpriteID = function(_, id, s) if byId[s.id] then byId[s.id] = nil; s.id = id; byId[id] = s end end } -- IsoSprite.java
    W.models = {}
    -- 排在後面的 MOD 會把前面的設定全抄一份，圖塊認的是第一份，改後面的沒有用（SpriteModels.java:66-79、SpriteModelsFile.java:267-278）
    SpriteModelManager = { getInstance = function() return {
        getModIDs = function() return jlist({ "game", "\\Before", "\\MinidoracatCoverAnyFor42", "\\After" }) end,
        findTileset = function(_, id, sheet) return sheet == "MinidoracatCoverAny_swing" and (id == "\\MinidoracatCoverAnyFor42" or id == "\\After") and {} or nil end,
        getTileProperties = function(_, id, sheet, col, row)
            assert(sheet == "MinidoracatCoverAny_swing" and col < 8 and row < 64)
            return { setModelScriptName = function(_, n) if id == "\\MinidoracatCoverAnyFor42" then W.models[row * 8 + col] = n end end }
        end,
    } end }
    Viewpoint, FittedSheets, FittedBarricades, MinidoracatBoardDamage = firstPerson and {} or nil, nil, nil, nil
    W.depth = {} -- 遊戲本體那份「圖塊用哪張深度圖」；專用伺服器沒有這份，名字不對也找不到，都丟 NPE（TileDepthTextureAssignmentManager.java:61-90）
    TileDepthTextureAssignmentManager = { getInstance = function() return {
        assignTileName = function(_, id, tile, other)
            if id ~= "game" or mode == "server" then fault("沒有 " .. id .. " 這份登記")
            elseif W.entered then fault("進世界之後才登記，第一人稱 MOD 已經記住這張畫不出來")
            else W.depth[tile] = other end
        end,
    } end }
    -- 圖包裡的圖第一次問才開始讀；W.slow＝還沒讀好的有哪些（比對名字）
    getTexture = function(n)
        if W.noArt or n == W.lost then return nil end
        return { splitIcon = function() return "icon:" .. n end, isReady = function() return not (W.slow and n:find(W.slow)) end, isFailure = function() return false end }
    end
    W.preloaded = {}
    getScriptManager = function() return { getModelScript = function(_, name) -- 沒有這支模型就回 nil，照著用會出錯
        return modelScripts()[name] and { getMeshName = function() return "mesh:" .. name end, getTextureName = function() return "texture:" .. name end } or nil
    end } end
    loadStaticZomboidModel = function(name, mesh, texture)
        assert(mesh == "mesh:" .. name and texture == "texture:" .. name)
        W.preloaded[name] = true
    end
    W.byId, W.sprite = byId, function(n) return named[n] end

    -- 物品 -------------------------------------------------------------------------------------------
    local Item, Inv = class("InventoryItem"), class("ItemContainer")
    local CANON = { ["Base.Mov_CardboardBox"] = "trashcontainers_01_24", ["Base.Mov_FlagUSA"] = "walls_decoration_01_16",
        ["Base.Mov_FlagUSALarge"] = "location_military_knox_01_8", ["Base.Mov_FlagAdmin"] = "walls_decoration_01_18" }
    local WEIGHT = { ["Base.Mov_CardboardBox"] = 2, ["Base.furniture_storage_02_16"] = 2, ["Base.trashcontainers_01_26"] = 2,
        ["Base.Garbagebag"] = 0.1, ["Base.Sheet"] = 0.1, ["Base.Tarp"] = 2,
        ["Base.Mov_FlagUSA"] = 3, ["Base.Mov_FlagUSALarge"] = 1, ["Base.Mov_FlagAdmin"] = 3, ["Base.MinidoracatCoverAny_BioTarp"] = tonumber(ITEMS:match("Weight = ([%d.]+),")) }
    instanceItem = function(t)
        local tile = t:match("^Moveables%.(.+)$") or CANON[t]
        local item = Item.make({ type = t:gsub("^Moveables%.", "Base."), uses = 1, max = 1, world = tile })
        if tile then item.is = { InventoryItem = true, Moveable = true } end
        if t == "Base.DuctTape" then item.uses, item.max, item.tape = 4, 4, true end
        if t == "Base.Scotchtape" then item.tape = true end
        if t == "Base.Garbagebag" or t == "Base.Bag_TrashBag" then
            item.inside, item.is = Inv.make({ list = {} }), { InventoryItem = true, InventoryContainer = true }
        end
        return item
    end
    function Item:getFullType() return self.type end
    function Item:getContainer() return self.box end
    function Item:getInventory() return self.inside end
    function Item:getWorldSprite() return self.world end
    function Item:isFavorite() return self.fav == true end
    function Item:hasTag(tag) return tag == "Tape" and self.tape == true or tag == "GarbageBag" and self.inside ~= nil end
    function Item:getCurrentUses() return self.uses end
    function Item:getMaxUses() return self.max end
    function Item:getActualWeight() return WEIGHT[self.type] or 0.1 end
    function Item:getConditionMax() return self.full or 10 end
    function Item:getCondition() return self.cond or self:getConditionMax() end
    function Item:setCondition(n) assert(math.type(n) == "integer"); self.cond = math.max(0, math.min(n, self:getConditionMax())); self.broken = self.cond == 0 end
    function Item:isBroken() return self.broken == true end
    function Item:UseAndSync() self.uses = self.uses - 1; if self.uses <= 0 then self.box:Remove(self) end end
    -- 裝液體的東西
    local Can, WATER = class("FluidContainer"), { Water = true, TaintedWater = true, CarbonatedWater = true }
    local function float(n) return (string.unpack("f", string.pack("f", n))) end
    function Can:isEmpty() return next(self.fluids) == nil end
    function Can:isTainted() return self.fluids.TaintedWater ~= nil end
    function Can:getAmount() local n = 0; for _, v in pairs(self.fluids) do n = float(n + v) end return n end
    function Can:adjustAmount(n)
        if self:isEmpty() then return end
        local ratio = float(float(math.max(n, 0)) / self:getAmount())
        for k, v in pairs(self.fluids) do
            v = float(v * ratio)
            self.fluids[k] = v > 0.0001 and v or nil
        end
    end
    function Can:isWaterOnlySource()
        for k in pairs(self.fluids) do if not WATER[k] then return false end end
        return not self:isEmpty()
    end
    function Can:canPlayerEmpty() return not self.sealed end
    function Can:isInputLocked() return self.locked == true end
    function Item:getFluidContainer() return self.can end
    function W.bottle(inv, fluids, f)
        local item = inv:AddItem("Base.WaterBottle")
        item.can = Can.make(f or {})
        item.can.fluids = {}
        for k, v in pairs(fluids) do item.can.fluids[k] = float(v) end
        return item
    end
    W.stats = {} -- 伺服器送出去的：哪一瓶、送的時候剩多少
    sendItemStats = function(item) if mode == "server" then W.stats[#W.stats + 1] = { item = item, left = item.can:getAmount() } end end
    function Inv:isEmpty() return #self.list == 0 end
    function Inv:getItems() return jlist(self.list) end
    function Inv:AddItem(it)
        if type(it) == "string" then
            if it:find("^Moveables%.") then return nil end
            it = instanceItem(it)
        end
        it.box = self
        self.list[#self.list + 1] = it
        return it
    end
    function Inv:Remove(item)
        for i, x in ipairs(self.list) do if x == item then table.remove(self.list, i); item.box = nil return end end
        fault("Remove: item is not here")
    end
    function Inv:walk(fn, out)
        for _, x in ipairs(self.list) do
            if fn(x) then out[#out + 1] = x end
            if x.inside then x.inside:walk(fn, out) end
        end
        return out
    end
    function Inv:getFirstEvalRecurse(fn) return self:walk(fn, {})[1] end
    function Inv:getCountEvalRecurse(fn) return #self:walk(fn, {}) end
    function Inv:getAllEvalRecurse(fn) return jlist(self:walk(fn, {})) end
    function Inv:hasRoomFor(_, weight) return weight <= (self.room or 50) end
    sendRemoveItemFromContainer = function(_, it) sent("take " .. it.type) end
    sendAddItemToContainer = function(_, it) sent("give " .. it.type) end

    -- 世界 -------------------------------------------------------------------------------------------
    local squares, removing = {}, nil
    local Square = class("IsoGridSquare")
    local function squareAt(x, y, z)
        local k = x .. "," .. y .. "," .. z
        if W.unloaded and W.unloaded[k] then return nil end
        squares[k] = squares[k] or Square.make({ x = x, y = y, z = z, objs = {}, specials = {}, items = {} })
        return squares[k]
    end
    W.windows = {}
    getCell = function() return {
        getGridSquare = function(_, x, y, z) return squareAt(x, y, z) end,
        getZombieList = function() return jlist(W.zombies) end, getWindowList = function() return jlist(W.windows) end,
    } end
    local function touching(sq) if removing == sq then fault("動到正在移除物件的那一格") end end
    function Square:getX() return self.x end
    function Square:getY() return self.y end
    function Square:getZ() return self.z end
    function Square:getChunk() return not self.gone and {} or nil end
    function Square:getObjects() return jlist(self.objs) end
    function Square:getSpecialObjects() return jlist(self.specials) end
    function Square:getWorldObjects() return jlist(self.items) end
    function Square:isFree() return not self.full end
    function Square:getBuilding() return self.house end
    function Square:has(flag) return flag == "burntOut" and self.burnt == true end
    function Square:getProperties()
        return { has = function(_, k) return self[k] == true end, set = function(_, k) self[k] = true end, unset = function(_, k) self[k] = nil end }
    end
    function Square:isCouldSee() return W.sees ~= nil and W.sees(self) end
    function Square:getMovingObjects()
        local out = {}
        for _, z in ipairs(W.zombies) do if z.sq == self then out[#out + 1] = z end end
        return jlist(out)
    end
    function Square:RecalcProperties() sent("recalc") end
    function Square:AddSpecialObject(o, at)
        table.insert(self.objs, at >= 0 and at + 1 or #self.objs + 1, o)
        self.specials[#self.specials + 1] = o
        self.burnt = false -- IsoGridSquare.java:5774
    end
    function Square:AddWorldInventoryItem(t)
        touching(self)
        local sq, it = self, type(t) == "string" and instanceItem(t) or t
        local o = { getItem = function() return it end, getObjectIndex = function(o) for i, x in ipairs(sq.items) do if x == o then return i end end return -1 end }
        self.items[#self.items + 1] = o
        return it
    end
    local function drop(t, o) for i, x in ipairs(t) do if x == o then table.remove(t, i) return true end end end
    function Square:transmitRemoveItemFromSquare(o)
        if drop(self.items, o) then return end
        if o:getObjectIndex() < 0 then return end
        touching(self)
        W.removed[#W.removed + 1] = o
        removing = self
        W.fire("OnObjectAboutToBeRemoved", o)
        if W.twice then W.fire("OnObjectAboutToBeRemoved", o) end
        removing = nil
        if not drop(self.objs, o) then fault("事件裡把物件拿掉了") end
        drop(self.specials, o)
    end

    local function object(...)
        local c = class(...)
        function c:getSquare() return self.sq end
        function c:getX() return self.sq.x end
        function c:getY() return self.sq.y end
        function c:getZ() return self.sq.z end
        function c:isNorth() return self.north end
        function c:getSprite() return self.spr end
        function c:setSprite(spr) assert(type(spr) == "table", "給名字的那支會另造一張圖塊（IsoObject.java:2049）"); self.spr = spr; sent("redraw") end
        function c:getProperties() return { has = function(_, k) return self.props ~= nil and self.props[k] == true end } end
        function c:getObjectIndex() for i, o in ipairs(self.sq.objs) do if o == self then return i - 1 end end return -1 end
        function c:hasModData() return self.md ~= nil end
        function c:getModData() self.md = self.md or {}; return self.md end
        function c:transmitModData() assert(mode == "server"); sent("modData") end
        function c:invalidateRenderChunkLevel() sent("redraw") end
        function c:invalidateVispolyChunkLevel() sent("vispoly") end
        function c:getAddSheetSquare(chr)
            local s = self.sq
            if self.north then return chr:getY() >= s.y and s or squareAt(s.x, s.y - 1, s.z) end
            return chr:getX() >= s.x and s or squareAt(s.x - 1, s.y, s.z)
        end
        return c
    end

    local Curtain = object("IsoCurtain")
    IsoCurtain = { new = function(_, sq, gid, north)
        local sheet, n = gid:match("^(.*_)(%d+)$")
        assert(tonumber(n) % 8 >= 4, "要給掀開的那張")
        local open = getSprite(gid)
        return Curtain.make({ sq = sq, north = north, open = true, up = open, down = getSprite(sheet .. (n - 4)), spr = open })
    end }
    -- 每次開關都換回自己記的那兩張，再發事件（IsoCurtain.java:250-273、350-414）
    function Curtain:put(open)
        self.open, self.spr = open, open and self.up or self.down
        if self:getObjectIndex() >= 0 then W.fire("OnContainerUpdate") end
    end
    function Curtain:IsOpen() return self.open end
    function Curtain:isCurtainOpen() return self.open end
    function Curtain:ToggleDoorSilent() self:put(not self.open) end
    function Curtain:syncIsoObject(remote, v)
        if self:getObjectIndex() < 0 then fault("sync: not in the world") end
        if remote then self:put(v == 1) else assert(mode == "server"); sent("curtainState") end -- 不是 remote：照自己現在的狀態送（IsoCurtain.java:366-399）
    end
    function Curtain:transmitCompleteItemToClients() assert(mode == "server"); if self.open then fault("送出去時還開著") end sent("curtain") end
    function Curtain:removeSheet(chr) chr:getInventory():AddItem("Base.Sheet"); self.sq:transmitRemoveItemFromSquare(self) end

    local function curtainOf(o)
        local s = o.sq
        local far = o.north and squareAt(s.x, s.y - 1, s.z) or squareAt(s.x - 1, s.y, s.z)
        local function find(sq, side)
            for _, c in ipairs(sq and sq.objs or {}) do
                if c.is.IsoCurtain and tonumber(c.spr.name:match("(%d+)$")) % 4 == side then return c end
            end
        end
        return find(s, o.north and 2 or 0) or find(far, o.north and 3 or 1)
    end
    local Window, Frame, Thumpable, Board = object("IsoWindow"), object("IsoWindowFrame"), object("IsoThumpable"), object("IsoBarricade")
    -- 原版掛床單只看自己要放的那一側有沒有窗簾（IsoWindow.java:671-729、IsoWindowFrame.java:269-）
    local function addSheet(o, chr)
        local sq = o:getAddSheetSquare(chr)
        local side = (o.north and 2 or 0) + (sq == o.sq and 0 or 1)
        for _, c in ipairs(sq.objs) do if c.is.IsoCurtain and tonumber(c.spr.name:match("(%d+)$")) % 4 == side then return end end
        sq:AddSpecialObject(IsoCurtain.new(nil, sq, CURTAIN .. (20 + side), o.north), -1)
        for _, x in ipairs(chr.inv.list) do if x.type == "Base.Sheet" then chr.inv:Remove(x) break end end
    end
    for _, c in ipairs({ Window, Frame, Thumpable }) do c.HasCurtains, c.addSheet = curtainOf, addSheet end
    -- 窗那格不在室內就去隔壁格找，拿掉那格第一片窗簾；燒掉、睡覺時被打破都走這裡，chr 是 nil（IsoWindow.java:638-667、SleepingEvent.java）
    function Window:removeSheet(chr)
        local s = not self.sq.outside and self.sq or self.north and squareAt(self.sq.x, self.sq.y - 1, self.sq.z) or squareAt(self.sq.x - 1, self.sq.y, self.sq.z)
        for _, c in ipairs(s.specials) do
            if c.is.IsoCurtain then
                s:transmitRemoveItemFromSquare(c)
                if chr then chr.inv:AddItem("Base.Sheet") end
                break
            end
        end
    end
    function Window:isSmashed() return self.broken == true end
    function Window:isInvincible() return self.tough == true end
    function Thumpable:isWindow() return self.hole == true end
    function Thumpable:isDoor() return self.gate == true end

    local Door = object("IsoDoor")
    function Door:IsOpen() return self.open == true end
    function Door:ToggleDoor() self.open, self.toggled = not self.open, (self.toggled or 0) + 1 end
    function Door:isDestroyed() return self.dead == true end
    function Door:canAddCurtain() return self.glass == true end
    function Door:getSpriteModel() return not self.flat and {} or nil end -- flat：沒有 3D 模型的門
    function Door:HasCurtains() return self.sheet and self or nil end
    function Door:isCurtainOpen() return self.sheet == true and self.up == true end
    function Door:toggleCurtain() self.up = not self.up end
    function Door:setCurtainOpen(open) if self.sheet then self.up = open end end
    function Door:transmitSetCurtainOpen(open) assert(mode == "server" and open == self.up); sent("curtainState") end
    function Door:getSheetSquare() if not self.cut then return self.sq end end -- cut＝那格還沒載入
    function Door:getCurtainSprite()
        if not self.sheet then return nil end
        if not self.lock then
            self.lock = {}
            for i = 0, 7 do self.lock[i] = named[CURTAIN .. (16 + i)] end
        end
        return self.lock[(self.north and 2 or 0) + (self.up and 4 or 0)]
    end
    function Door:addSheet(chr)
        if self.sheet or W.broken then return end
        for _, x in ipairs(chr.inv.list) do if x.type == "Base.Sheet" then W.eaten = x; chr.inv:Remove(x) break end end
        self.sheet, self.up = true, true
    end
    function Door:removeSheet(chr) if self.sheet then self.sheet = false; chr.inv:AddItem("Base.Sheet") end end
    -- IsoDoor.java:1192-1225
    function Door:destroy()
        self.dead = true
        if self.sheet and not self.spr.name:find("garage") then self.sq:AddWorldInventoryItem("Base.Sheet") end
        self.sq:transmitRemoveItemFromSquare(self)
    end
    -- 木板（IsoBarricade.java）。dir＝釘在那一格的哪一邊；planks＝每片剩多少，metal、bar＝鐵板、鐵條剩多少
    local function boardOn(sq, dir) for _, b in ipairs(sq and sq.specials or {}) do if b.is.IsoBarricade and b.dir == dir then return b end end end
    for _, c in ipairs({ Window, Frame, Thumpable, Door }) do
        function c:getBarricadeOnSameSquare() return boardOn(self.sq, self.north and "N" or "W") end
        function c:getBarricadeOnOppositeSquare()
            return boardOn(self.north and squareAt(self.sq.x, self.sq.y - 1, self.sq.z) or not self.north and squareAt(self.sq.x - 1, self.sq.y, self.sq.z), self.north and "S" or "E")
        end
        function c:getThumpableFor(z) -- 先是殭屍那一面的；玻璃破了、空的框、門，才輪到另一面
            if self.is.IsoThumpable and not self.hole and not self.gate then return self end
            local near, back = self:getBarricadeOnSameSquare(), self:getBarricadeOnOppositeSquare()
            if self.north and z.y < self.sq.y or not self.north and z.x < self.sq.x then near, back = back, near end
            return near or (self.broken or not self.is.IsoWindow) and back or self
        end
    end
    function Board:getDir() return self.dir end
    function Board:getNumPlanks() local n = 0; for _, left in ipairs(self.planks or {}) do if left > 0 then n = n + 1 end end return n end
    function Board:isMetal() return (self.metal or 0) > 0 end
    function Board:isMetalBar() return (self.bar or 0) > 0 end
    function Board:isDestroyed() return not self:isMetal() and not self:isMetalBar() and self:getNumPlanks() == 0 end
    function Board:getThumpableFor() return not self:isDestroyed() and self or nil end
    local function single(x) return (string.unpack("f", string.pack("f", x))) end -- Java 的 float：0.003 傳到 Lua 是 0.0030000000261
    function Board:getThumpCondition() -- 木板只看最外面那片，超過滿格的截掉
        if self:isMetal() then return single(math.min(self.metal, 5000) / 5000) end
        if self:isMetalBar() then return single(math.min(self.bar, 3000) / 3000) end
        return single(math.min(self.planks[self:getNumPlanks()] or 0, 1000) / 1000)
    end
    function Board:getHealth() -- 鐵板、鐵條不截掉；木板是每一片的平均
        if self:isMetal() then return self.metal elseif self:isMetalBar() then return self.bar end
        local n, sum = self:getNumPlanks(), 0
        for i = 1, n do sum = sum + self.planks[i] end
        return n > 0 and sum // n or 0
    end
    function Board:choose() -- 引擎自己選的圖（chooseSprite）
        local side = ({ W = 1, N = 2, E = 3, S = 4 })[self.dir]
        if self:isMetal() then self.spr = getSprite("constructedobjects_01_" .. ({ 24, 25, 28, 29 })[side] + (self.metal <= 2500 and 2 or 0))
        elseif self:isMetalBar() then self.spr = getSprite("constructedobjects_01_" .. ({ 55, 53, 52, 54 })[side])
        elseif self:getNumPlanks() > 0 then self.spr = getSprite("carpentry_01_" .. ({ 8, 9, 0, 1 })[side] + (self:getNumPlanks() - 1) * 2) end
    end
    function Board:Damage(amount) -- 只動最外面那片，多的丟掉；少了一片才重新選圖。負的就是補回去
        local list, i = self, self:isMetal() and "metal" or self:isMetalBar() and "bar"
        if not i then list, i = self.planks, self:getNumPlanks() end
        list[i] = math.max(math.floor(list[i] - amount), 0)
        if list[i] == 0 then self:choose() end
        if mode == "server" then sent("sync") end
    end
    function Board:Thump(z, hits)
        self.hits = (self.hits or 0) + hits
        self:Damage((z.strength * math.min(hits, 2147483647) + 2147483648) % 4294967296 - 2147483648) -- Java 的整數乘完會溢位
        if self:isDestroyed() then self.sq:transmitRemoveItemFromSquare(self) end
        W.fire("OnWorldSound", self.sq.x, self.sq.y, self.sq.z, 20, 20, z)
    end
    function Board:addPlank() self.planks[self:getNumPlanks() + 1] = 1000; self:choose() end
    function Board:removeMetalBar(...) -- 引擎寫反的那一段（IsoBarricade.java:173-190）。W.mended＝它或別的 MOD 已經改好，還這麼多
        assert(select("#", ...) == 1) -- Java 的方法參數個數不對就丟錯（LuaJavaInvoker.java:64-73）
        if not self:isMetalBar() then return nil end
        local left = self.bar
        self.bar = 0
        self.sq:transmitRemoveItemFromSquare(self)
        local bar = instanceItem("Base.MetalBar")
        bar.full = 8
        bar:setCondition(W.mended or math.floor(math.min(8 * math.min(left / 3000, 1), 1)))
        return bar
    end
    function Board:sendObjectChange(what) assert(mode == "server" and what == "STATE"); sent("state") end
    function Board:getBarricadedObject() -- 引擎的找法：西、北往前找最近的，東、南拿隔壁那格最後一件方向一樣的，木箱也算
        local far = self.dir == "E" or self.dir == "S"
        local sq = far and squareAt(self.sq.x + (self.dir == "E" and 1 or 0), self.sq.y + (self.dir == "S" and 1 or 0), self.sq.z) or not far and self.sq
        for i = sq and (far and #sq.objs or self:getObjectIndex()) or 0, 1, -1 do
            local o = sq.objs[i]
            if o.getBarricadeOnSameSquare and o.north == (self.dir == "N" or self.dir == "S") then return o end
        end
    end
    local function garage(o, step)
        for _, d in ipairs(squareAt(o.sq.x + step, o.sq.y, o.sq.z).objs) do if d.is.IsoDoor and d.spr.name:find("garage") then return d end end
    end
    __classmetatables = { IsoDoor = { __index = Door }, IsoBarricade = { __index = Board } }
    IsoBarricade = { class = "IsoBarricade" }
    IsoDoor = {
        class = "IsoDoor",
        getGarageDoorFirst = function(o) while garage(o, -1) do o = garage(o, -1) end return o end,
        getGarageDoorNext = function(o) return garage(o, 1) end,
    }

    local function place(c, x, y, z, side, sprite, fields)
        local o = fields or {}
        o.sq, o.north, o.spr = squareAt(x, y, z), side == "N", getSprite(sprite)
        o = c.make(o)
        o.sq.objs[#o.sq.objs + 1] = o
        if c ~= Frame then o.sq.specials[#o.sq.specials + 1] = o end -- 地圖上的空窗框不在 special 清單（CellLoader.java:332-334）
        if c == Window then W.windows[#W.windows + 1] = o end
        return o
    end
    function W.window(x, y, side, sprite, f) return place(Window, x, y, f and f.z or 0, side, sprite or "fixtures_windows_01_0", f) end
    function W.frame(x, y, side, sprite) return place(Frame, x, y, 0, side, sprite or "walls_exterior_house_01_8") end
    function W.built(x, y, side, sprite) return place(Thumpable, x, y, 0, side, sprite or "carpentry_02_80", { hole = true }) end
    function W.board(x, y, side, f) -- f 不寫＝一片新木板；side 也可以是 E、S：釘在隔壁那格開口的外面
        local b = place(Board, x, y, 0, side, "carpentry_01_8", f or { planks = { 1000 } })
        b.dir = side
        b:choose()
        return b
    end
    function W.crate(x, y, side, f) return place(Thumpable, x, y, 0, side, "carpentry_01_16", f) end
    function W.door(x, y, side, sprite, f)
        f = f or {}
        if f.glass == nil then f.glass = not sprite:find("garage") and not sprite:match("_01_11[67]$") end
        return place(Door, x, y, 0, side, sprite, f)
    end
    W.square = function(x, y) return squareAt(x, y, 0) end
    -- 燒掉一格（IsoGridSquare.BurnWalls，:6183-6538；車庫門：IsoObjectUtils.java:64-82）
    function W.burn(sq, single)
        for _, o in ipairs({ table.unpack(sq.specials) }) do
            if o.is.IsoWindow then o:removeSheet(nil) end
        end
        for _, o in ipairs(sq.burnt and {} or { table.unpack(sq.objs) }) do
            local parts = { o }
            if o.is.IsoDoor and o.spr.name:find("garage") then
                parts = { IsoDoor.getGarageDoorFirst(o) }
                while IsoDoor.getGarageDoorNext(parts[#parts]) do parts[#parts + 1] = IsoDoor.getGarageDoorNext(parts[#parts]) end
                for _, p in ipairs(single and {} or parts) do if p ~= o then W.burn(p.sq, true) end end
            end
            if o.is.IsoDoor or o.is.IsoWindow or o.is.IsoCurtain then
                for _, p in ipairs(parts) do p.sq:transmitRemoveItemFromSquare(p) end
            elseif o.is.IsoThumpable then
                drop(sq.objs, o)
                drop(sq.specials, o)
            end
        end
        sq.burnt = true
    end

    -- 人 ---------------------------------------------------------------------------------------------
    local Player = class("IsoPlayer")
    function Player:getX() return self.x end
    function Player:getY() return self.y end
    function Player:getZ() return self.z end
    function Player:getInventory() return self.inv end
    function Player:getVehicle() return self.car end
    function Player:getCurrentSquare() return squareAt(math.floor(self.x), math.floor(self.y), self.z) end
    function Player:isTimedActionInstant() return self.instant == true end
    function Player:getPlayerNum() return 0 end
    function Player:getOnlineID() return self.online end -- 第幾條連線 × 4＋分割畫面的第幾個人
    function Player:isAsleep() return self.asleep == true end
    function Player:sendObjectChange(what) -- 叫醒他（IsoGameCharacter.java:10824）
        assert(mode == "server" and what == "WAKE_UP")
        self.asleep, self.woken = false, (self.woken or 0) + 1
    end
    function Player:isPlayerMoving() return self.moving == true end
    function Player:isAiming() return self.aiming == true end
    function Player:setTimedActionToRetrigger(a) self.retrigger = a end
    function Player:getUsername() return "p" end
    function Player:setX(x) self.x = x end
    function Player:setY(y) self.y = y end
    function Player:setVariable(name, v) self.vars[name] = v end
    function Player:isPerformingAnAction() return self.vars.IsPerformingAnAction == true end
    function Player:faceThisObjectAlt() self.faced = "object" end
    function Player:canStandAt() return self.blocked ~= true end
    function Player:faceLocationF(x, y) self.faced, self.dir = { x, y }, math.deg(math.atan(y - self.y, x - self.x)) end
    -- p.turns＝還要轉幾格才對正。引擎在另一個執行緒重算（IsoWorld.java:2890），剛說要轉的那兩格問，答案可能還是「不用轉」
    function Player:shouldBeTurning() return (self.twist or 0) > 0 end
    -- p.dir＝要面對的方向、p.body＝身體現在的方向（度）
    function Player:getDirectionAngle() return self.dir or 0 end
    function Player:getAnimAngle() return self.body or self.dir or 0 end
    function Player:setTargetAndCurrentDirection(x, y) self.dir = math.deg(math.atan(y, x)); self.body = self.dir end
    function Player:isDead() return self.dead == true end
    -- W.pad＝按著手把的互動鍵。按著的時候死掉，之後沒有人再更新他的按鍵，會一直停在按著
    function Player:isInteractButtonDown()
        return self.dead == true or W.pad == true or not W.masked and (not W.typing or W.bind == "mouse") and W.key == "Interact"
    end
    function Player:isIgnoreContextKey() return self.muted == true end
    function Player:setIgnoreContextKey(v) self.muted = v end
    function W.player(x, y, items)
        local p = Player.make({ x = x + 0.5, y = y + 0.5, z = 0, vars = {}, inv = Inv.make({ list = {} }) })
        for t, n in pairs(items or {}) do for _ = 1, n do p.inv:AddItem(instanceItem(t)) end end
        W.chr = W.chr or p
        W.people = W.people or {}
        p.online = #W.people * 4
        W.people[#W.people + 1] = p
        return p
    end
    getOnlinePlayers = function() return jlist(W.people or {}) end
    getPlayerByOnlineID = function(id) for _, p in ipairs(W.people or {}) do if p.online == id then return p end end end
    getSpecificPlayer = function() return W.chr end
    local Zombie = class("IsoZombie")
    function Zombie:getX() return self.x end
    function Zombie:getY() return self.y end
    function Zombie:getZ() return self.sq.z end
    function Zombie:getOnlineID() return self.id end
    function Zombie:isRemoteZombie() return self.remote == true end
    function Zombie:getOwnerPlayer() return self.owner end -- 伺服器：現在歸誰管
    function Zombie:getCurrentSquare() return self.sq end
    function Zombie:getHeadSquare() return self.head end
    function Zombie:getTarget() return self.target end
    function Zombie:isUseless() return self.useless == true end
    function Zombie:setUseless(v) self.useless = v end
    function Zombie:isDead() return self.dead == true end
    function Zombie:getThumpTarget() return self.thumps end
    function Zombie:getForwardDirection() return { getX = function() return self.dx or 0 end, getY = function() return self.dy or 0 end } end
    function W.zombie(x, y, f)
        f = f or {}
        f.x, f.y, f.sq, f.strength = x + 0.5, y + 0.5, squareAt(x, y, 0), 3
        W.zombies[#W.zombies + 1] = Zombie.make(f)
        f.id = #W.zombies
        return f
    end
    -- 殭屍看人：W.sees 說的那些格子看得到人
    function W.look(p)
        for _, z in ipairs(W.zombies) do
            if z.useless or z.sq.smoke then z.target = nil -- IsoZombie.java:2061-2067
            elseif z.sq:isCouldSee() or z.head and z.head:isCouldSee() then z.target = p end
        end
    end
    -- 引擎的互動鍵（IsoPlayer.java:3666-3701）：按滿半秒做一次，放開再做一次；有做成才重新計時，不然每格都再試。旗標設著就不動手（4701-4703）。
    -- 做的那一刻 Shift 按著是切換布，沒按是開關門窗。W.facing＝面前那片，W.used＝引擎動了幾次手
    local armed, since = false, 0
    local function useKey(p)
        local down, o = p:isInteractButtonDown(), W.facing
        if down and clock - since < 500 then armed = true return end
        if W.typing then armed = false end
        local did = armed and o ~= nil and not p.muted
        if did then W.used = (W.used or 0) + 1 end
        if not did or not isShiftKeyDown() then
        elseif instanceof(o, "IsoCurtain") then ISWorldObjectContextMenu.onOpenCloseCurtain(nil, o, 0) -- ISContextualActions.lua:32-58
        elseif mode == "client" then sendClientCommand(p, "object", "openCloseCurtain", { open = not o.up }) -- IsoDoor.java:2303-2329
        else o:toggleCurtain() end
        if did or not down then armed, since = false, clock end
    end
    -- 一次玩家更新。leaked＝封包裡「不理人」的有幾隻
    function W.step(p)
        W.fire("OnPlayerUpdate", p)
        useKey(p)
        W.look(p)
        local queue = ISTimedActionQueue.getTimedActionQueue(p).queue
        local a = queue[1]
        if a and a.started then
            a:update()
            if a.finished then
                table.remove(queue, 1)
                a:perform()
            end
        end
        W.leaked = 0
        for _, z in ipairs(W.zombies) do if z.useless then W.leaked = W.leaked + 1 end end
        p.late = p.faced and (p.late or 0) + 1
        if p.turns and p.late and p.late > 1 then
            p.twist, p.turns = p.turns, math.max(p.turns - 1, 0)
            if p.twist > 0 then p.y = p.y + (p.drift or 0) end -- 轉身的動畫自己帶著人移動
        end
        W.tick(1, 0) -- 這裡的時間由 W.frames、W.wait 管
    end
    SafeHouse = { isSafehouseAllowInteract = function(sq, _) return not sq.private end }
    buildUtil = { setHaveConstruction = function() W.construction = true end }

    -- 原版動作：只留 complete、isValid、getDuration 的內容（ISRemoveSheetAction.lua、ISDestroyStuffAction.lua:176-227、244-247）
    local Base = {}
    function Base:derive(name) local c = setmetatable({ Type = name }, self); self.__index = self; return c end
    -- told＝連線時送給隊友的，依序：那一刻站在哪、先前用 setAnimVariable 設了哪隻手；over＝自己叫引擎再送一次結束（BaseAction.java:213-279）
    function Base.new(cls, chr)
        cls.__index = cls
        local o = setmetatable({ character = chr, sent = {}, told = {} }, cls)
        o.action = { stopTimedActionAnim = function() o.told[#o.told + 1] = { over = true }; chr:setVariable("IsPerformingAnAction", false) end }
        return o
    end
    function Base:isStarted() return self.started end
    function Base:forceComplete() self.finished = true end
    function Base:setAnimVariable(name, v) self.sent[name] = v; self.character:setVariable(name, v) end
    function Base:setActionAnim(name)
        self:setAnimVariable("PerformingAction", name)
        self.character:setVariable("IsPerformingAnAction", true)
        self.told[#self.told + 1] = { hand = self.sent[name .. "Hand"], x = self.character.x, y = self.character.y }
    end
    function Base:setOverrideHandModels() end
    function Base:perform() self.character:setVariable("IsPerformingAnAction", false) end
    function Base:stop() self:perform(); ISTimedActionQueue.getTimedActionQueue(self.character).queue = {} end
    ISBaseTimedAction = Base
    ISOpenCloseCurtain = Base:derive("ISOpenCloseCurtain")
    function ISOpenCloseCurtain:new(chr, item) local o = Base.new(self, chr); o.item = item; return o end
    function ISOpenCloseCurtain:begin() -- 長度 0：一開始就做完，有沒有效都一樣（IsoGameCharacter.java:9205-9209）
        if instanceof(self.item, "IsoDoor") then self.item:toggleCurtain() else self.item:put(not self.item.open) end
        ISTimedActionQueue.getTimedActionQueue(self.character):onCompleted(self)
    end
    ISOpenCloseDoor = Base:derive("ISOpenCloseDoor")
    function ISOpenCloseDoor:new(chr, item) local o = Base.new(self, chr); o.item = item; return o end
    ISRemoveSheetAction = Base:derive()
    function ISRemoveSheetAction:new(chr, item) local o = Base.new(self, chr); o.item = item; o.maxTime = o:getDuration(); return o end
    function ISRemoveSheetAction:getDuration() return self.character:isTimedActionInstant() and 1 or 50 end
    function ISRemoveSheetAction:isValid() return self.item:getObjectIndex() ~= -1 and (instanceof(self.item, "IsoCurtain") or self.item:HasCurtains() ~= nil) end
    function ISRemoveSheetAction:complete()
        if instanceof(self.item, "IsoCurtain") or instanceof(self.item, "IsoDoor") then self.item:removeSheet(self.character) end
        return true
    end
    ISAddSheetAction = Base:derive()
    function ISAddSheetAction:new(chr, item) local o = Base.new(self, chr); o.item = item; return o end
    function ISAddSheetAction:complete()
        if self.item:getObjectIndex() ~= -1 then self.item:addSheet(self.character) end
        return true
    end
    ISDestroyStuffAction = Base:derive()
    function ISDestroyStuffAction:new(chr, item) local o = Base.new(self, chr); o.item = item; return o end
    function ISDestroyStuffAction:complete()
        local o = self.item
        local sq = o:getSquare()
        if self.wall then -- 拆牆：貼在上面的窗簾被連拿兩次，不掉床單
            for _, x in ipairs({ table.unpack(sq.objs) }) do if x.is.IsoCurtain then sq:transmitRemoveItemFromSquare(x) end end
            return true
        end
        if instanceof(o, "IsoWindow") and o:HasCurtains() then
            local c = o:HasCurtains()
            c:getSquare():transmitRemoveItemFromSquare(c)
            sq:AddWorldInventoryItem("Base.Sheet")
        end
        if instanceof(o, "IsoCurtain") then sq:AddWorldInventoryItem("Base.Sheet") end
        sq:transmitRemoveItemFromSquare(o)
        return true
    end
    -- 搬家具、拆家具：把物件拿掉、另外給東西（ISMoveableSpriteProps.lua:1380、3696）
    ISMoveableSpriteProps = {}
    function ISMoveableSpriteProps:pickUpMoveableInternal(chr, sq, o) sq:transmitRemoveItemFromSquare(o); return chr.inv:AddItem("Base.Mov_WhiteCurtain") end
    function ISMoveableSpriteProps:scrapObjectInternal(chr, _, sq, o) sq:transmitRemoveItemFromSquare(o); chr.inv:AddItem("Base.RippedSheets"); return 1 end

    -- 選單 -------------------------------------------------------------------------------------------
    local subs = {}
    ISContextMenu = {}
    ISContextMenu.__index = ISContextMenu
    function ISContextMenu:getNew() subs[#subs + 1] = setmetatable({ options = {}, player = 0, id = #subs + 1 }, ISContextMenu); return subs[#subs] end
    function ISContextMenu:addSubMenu(option, menu) option.subOption = menu.id end
    function ISContextMenu:getSubMenu(id) return subs[id] end
    function ISContextMenu:calcWidth() return 1 end
    function ISContextMenu:setWidth() self.fitted = true end
    -- 先排「站起來」，輪到它才做；手上沒有別的事就馬上輪到（ISContextMenu.lua:1046-1055）
    local function getUp(fn)
        local now = ISTimedActionQueue.getTimedActionQueue().queue
        if #now > 0 then now[#now + 1] = { after = fn } else fn() end
    end
    function ISContextMenu:onGetUpAndThen(fn, a, b, c) getUp(function() fn(a, b, c) end) end
    function ISContextMenu:addOption(name, target, onSelect, p1, p2, p3, p4)
        local o = { name = name, target = target, onSelect = onSelect, param1 = p1, param2 = p2, param3 = p3, param4 = p4 }
        self.options[#self.options + 1] = o
        return o
    end
    function ISContextMenu:addGetUpOption(name, target, fn, p2, p3) return self:addOption(name, self, self.onGetUpAndThen, fn, target, p2, p3) end
    function ISContextMenu:insertOptionAfter(prev, ...)
        local o = self:addOption(...)
        table.remove(self.options)
        for i, v in ipairs(self.options) do if v.name == prev then table.insert(self.options, i + 1, o) return o end end
        error("沒有這個選項：" .. prev)
    end
    ISInventoryPaneContextMenu = { ghs = "<GHC>", bhs = "<BHC>" }
    ISWorldObjectContextMenu = {
        fetchVars = {}, addToolTip = function() return {} end, setTest = function() W.test = true; return true end,
        restoreDoor = function(chr, door, open) if door:IsOpen() ~= open then door:ToggleDoor(chr) end end,
        -- 布那一格有家具就先清掉排著的動作（ISWorldObjectContextMenu.lua:2150-2156、luautils.lua:229-232）
        onOpenCloseCurtain = function(_, o)
            if o:getSquare().full then ISTimedActionQueue.clear() end
            ISTimedActionQueue.add(ISOpenCloseCurtain:new(W.chr, o))
        end,
        onRemoveCurtain = function() end,
    }
    ISWalkToTimedAction = { new = function() return { setOnComplete = function(self, f, ...) local a = { ... }; self.arrive = function() f(table.unpack(a)) end end, walk = true } end }
    local queue = { queue = {} }
    function queue:onCompleted(action) for i, a in ipairs(self.queue) do if a == action then table.remove(self.queue, i) end end end
    ISTimedActionQueue = {
        add = function(a) -- W.queue 記下排過什麼；queue 是引擎現在的，這裡只有「切換」真的會輪到（W.finish）
            W.queue = W.queue or {}
            W.queue[#W.queue + 1] = a
            if a.Type == "ISOpenCloseCurtain" then queue.queue[#queue.queue + 1] = a end
        end,
        getTimedActionQueue = function() return queue end,
        addGetUpAndThen = function(_, a) getUp(function() ISTimedActionQueue.add(a) end) end, -- 點布、點門（ISObjectClickHandler.lua:111-160）
        clear = function()
            local now = queue.queue[1]
            queue.queue = {}
            if now and now.started then now:stop() end
        end,
    }
    function W.finish() -- 前面的做完了，後面排的照順序做
        while queue.queue[1] do
            local a = queue.queue[1]
            if a.after then table.remove(queue.queue, 1); a.after() else a:begin() end
        end
    end
    function W.grab(action) -- 引擎真的開始做這個動作：手正要伸出去，還沒碰到布
        queue.queue = { action }
        if not action:isValid() then return false end
        local asked = 0
        while action:waitToStart() do -- 前兩次一定等
            asked = asked + 1
            if action.finished or asked == 3 then return false end
        end
        action.started = true
        action:start()
        return true
    end
    function W.frames(p, n) for _ = 1, n do clock = clock + 50; W.step(p) end end
    function W.begin(action) return W.grab(action) and (W.frames(action.character, 8) or true) end -- 380 毫秒後手碰到布邊，這時才看得到外面
    function W.lower(p) W.frames(p, 16) end -- 手扶著布放下，最久約 0.5 秒
    function W.rest(p) W.frames(p, 42) end -- 碰到布滿兩秒，隊友那邊也收乾淨了，才會開始下一次窺視
    function W.menu(objects, test) -- fetchVars：原版把點到的那一格上的東西各記一個（ISWorldObjectContextMenuLogic.java:117-355）
        local top, seen = ISContextMenu:getNew(), {}
        for _, picked in ipairs(objects) do
            for _, o in ipairs(picked.sq.objs) do
                if instanceof(o, "IsoWindow") then seen.window = o
                elseif instanceof(o, "IsoDoor") then seen.door = o
                elseif instanceof(o, "IsoWindowFrame") then seen.windowFrame = o
                elseif instanceof(o, "IsoThumpable") then seen.thumpableWindow = o end
            end
        end
        ISWorldObjectContextMenu.fetchVars = seen
        W.fire("OnPreFillWorldObjectContextMenu", 0, top, objects, test)
        if seen.door and seen.door:HasCurtains() then seen.door:getCurtainSprite() end -- 原版組選單時問圖示，第一次問就鎖死
        W.fire("OnFillWorldObjectContextMenu", 0, top, objects, test)
        return top
    end
    function W.item(menu, name) for _, o in ipairs(menu.options) do if o.name:find(name, 1, true) then return o end end end
    function W.click(option) option.onSelect(option.target, option.param1, option.param2, option.param3, option.param4) end
    function W.pick(menu, mat, nth) -- 第 nth 個選項（「遮起來」或「整排貼上」）底下的這種材料
        for _, o in ipairs(menu:getSubMenu(menu.options[nth or 1].subOption).options) do if o.param4 == mat then return o end end
    end
    function W.runQueue()
        local list = W.queue or {}
        W.queue = {}
        for _, a in ipairs(list) do if not a.walk and a:isValid() then a:complete() end end
    end

    -- 載入 MOD ---------------------------------------------------------------------------------------
    for _, picture in ipairs(WINDOWS) do
        for n = 0, 111 do getSprite("MinidoracatCoverAny_" .. picture .. "_" .. n) end
    end
    for n = 0, 79 do getSprite(CURTAIN .. n) end
    for _, picture in ipairs(PICTURES) do
        for n = 0, 7 do getSprite("MinidoracatCoverAny_lift_" .. picture .. "_" .. n) end
    end
    for _, g in ipairs({ "swing", "north", "west" }) do for n = 0, 511 do getSprite("MinidoracatCoverAny_" .. g .. "_" .. n) end end
    for n = 0, 431 do getSprite("MinidoracatCoverAny_wood_" .. n) end
    for n = 0, 215 do getSprite("MinidoracatCoverAny_metal_" .. n) end
    MinidoracatCoverAny, ISMinidoracatCoverAnyAction = nil, nil
    local loaded = {}
    function require(name)
        if loaded[name] then return end
        loaded[name] = true
        local chunk = loadfile(MEDIA .. "/shared/" .. name .. ".lua") or loadfile(MEDIA .. "/client/" .. name .. ".lua")
        if chunk then chunk() end -- 原版的檔已經造好假的
    end
    local function load(path) loaded[path] = true; assert(loadfile(MEDIA .. "/" .. path .. ".lua"))() end
    require("MinidoracatCoverAny/Core")
    require("TimedActions/ISMinidoracatCoverAnyAction")
    require("TimedActions/ISMinidoracatCoverAnyTearAction")
    if mode ~= "server" then
        load("client/MinidoracatCoverAny/BoardGuard"); load("client/MinidoracatCoverAny/Look"); load("client/MinidoracatCoverAny/Peek"); load("client/MinidoracatCoverAny/Menu")
        W.fire("OnGameBoot") -- 在主選單，還沒有世界（core/Core.java:3575-3588）
    end
    W.entered = true
    -- 釘木板的配方做完叫這支：游標那個假的物件拿掉，釘上一片或補一片（server/BuildRecipeCode/buildRecipeCode.lua:98-168）
    BuildRecipeCode = { barricade = { OnCreate = function(params)
        local sq = params.thumpable:getSquare()
        local b = boardOn(sq, params.facing)
        if b then b:addPlank() else b = W.board(sq.x, sq.y, params.facing) end
        params.thumpable = nil
        return { objectAlreadyTransmitted = true, board = b }
    end } }
    load("server/MinidoracatCoverAny/World"); load("server/MinidoracatCoverAny/BoardDamage")
    if mode == "server" then W.fire("OnGameBoot") end -- 專用伺服器先載完 server/ 才發（GameServer.java:1476-1503）
    W.fire("OnLoadedTileDefinitions", {})
    if before then before(W) end
    W.fire("OnGameStart")
    if mode == "server" then W.fire("OnServerStarted") end
    W.M = MinidoracatCoverAny
    return W
end

local real = print
local function scenario(title, fn)
    print = real
    print(title)
    local list = {}
    local check0, same0 = check, same
    check = function(ok, label) list[#list + 1] = { check0, ok, label } end
    same = function(got, want, label) list[#list + 1] = { same0, got, want, label } end
    local W = fn()
    print, check, same = real, check0, same0
    for _, c in ipairs(list) do c[1](c[2], c[3], c[4]) end
    for _, f in ipairs(W.faults) do check(false, "引擎例外：" .. f) end
end

-- 幫手 -----------------------------------------------------------------------------------------------
local function count(chr, t) local n = 0; for _, x in ipairs(chr.inv.list) do if x.type == t then n = n + 1 end end return n end
local function uses(chr) local n = 0; for _, x in ipairs(chr.inv.list) do if x.tape then n = n + x.uses end end return n end
local function ground(sq, t) local n = 0; for _, x in ipairs(sq.items) do if x:getItem().type == t then n = n + 1 end end return n end
local function has(o) return o:HasCurtains() ~= nil end
-- 圖包裡有沒有這張；名字前面是 4 個位元組的長度，所以 _1 不會認成 _10
local packText
local function inPack(name)
    if not packText then
        local file = assert(io.open(MOD .. "/texturepacks/MinidoracatCoverAny.pack", "rb"))
        packText = file:read("*a")
        file:close()
    end
    return packText:find(string.char(#name, 0, 0, 0) .. name, 1, true) ~= nil
end
-- 單機、客戶端：原版選單的寫法。伺服器：照客戶端送來的參數重建
local function tearing(chr, o)
    local d = MinidoracatCoverAny.coverOf(o)
    if isServer() and d then return ISMinidoracatCoverAnyTearAction:new(chr, o, d.t) end
    return ISRemoveSheetAction:new(chr, o)
end
local function tear(chr, o) return tearing(chr, o):complete() end
local FULL = { ["Base.Newspaper"] = 9, ["Base.Mov_CardboardBox"] = 9, ["Base.Garbagebag"] = 9, ["Base.Sheet"] = 9, ["Base.Tarp"] = 9, ["Base.DuctTape"] = 3,
    ["Base.Mov_FlagUSA"] = 9, ["Base.Mov_FlagUSALarge"] = 9, ["Base.Mov_FlagAdmin"] = 9, ["Base.MinidoracatCoverAny_BioTarp"] = 9,
    ["Moveables.furniture_storage_02_16"] = 9, ["Moveables.trashcontainers_01_26"] = 9 }
local SMALL, TALL, GLASS = "fixtures_windows_01_0", nil, "fixtures_doors_01_41"

-- 找一個大開口的窗圖塊（尺寸表由 scripts/covers/build.py 產生）
do
    local W = world("sp")
    for group, digits in pairs(W.M.OPENINGS) do
        for i = 1, #digits do
            if W.M.LARGE[W.M.SHAPES[tonumber(digits:sub(i, i)) + 1]] and group ~= "fixtures_doors_01" and not TALL then TALL = group .. "_" .. (i - 1) end
        end
    end
    print = real
end

-- ===== 情境 =========================================================================================

scenario("貼與撕：每種材料的份數、膠帶、退料", function()
    local W = world("sp")
    local M, x = W.M, 10
    -- 材料、物品、小開口幾份、大開口幾份、退不退、要不要膠帶、每份幾公升水
    for _, case in ipairs({ { "news", "Base.Newspaper", 1, 2, 0, 1, 0 }, { "newswet", "Base.Newspaper", 1, 2, 0, 0, 0.2 }, { "card", "Base.Mov_CardboardBox", 1, 2, 1, 1, 0 },
        { "cardlarge", "Base.furniture_storage_02_16", 1, 1, 1, 1, 0 }, { "cardtorn", "Base.trashcontainers_01_26", 1, 2, 1, 1, 0 },
        { "bag", "Base.Garbagebag", 1, 2, 1, 1, 0 }, { "sheet", "Base.Sheet", 1, 1, 1, 0, 0 }, { "tarp", "Base.Tarp", 1, 1, 1, 0, 0 },
        { "flagus", "Base.Mov_FlagUSA", 1, 1, 1, 0, 0 }, { "flaguslarge", "Base.Mov_FlagUSALarge", 1, 1, 1, 0, 0 }, { "flagky", "Base.Mov_FlagAdmin", 1, 1, 1, 0, 0 },
        { "tarpbio", "Base.MinidoracatCoverAny_BioTarp", 1, 1, 1, 0, 0 } }) do
        local mat, item, small, large, back, tape, water = table.unpack(case)
        for _, spot in ipairs({ { "小窗", W.window(x, 10, "N", SMALL), small }, { "高窗", W.window(x + 1, 10, "N", TALL), large }, { "玻璃門", W.door(x + 2, 10, "N", GLASS), large }, { "半玻璃門", W.door(x + 3, 10, "N", "fixtures_doors_01_1"), small } }) do
            local name, o, n = table.unpack(spot)
            local chr = W.player(o.sq.x, o.sq.y, FULL)
            local bottle = W.bottle(chr.inv, { Water = 1 })
            check(M.hang(chr, o, mat) and has(o), mat .. " " .. name .. "：掛上")
            same(string.format("%.3f", bottle.can:getAmount()), string.format("%.3f", 1 - water * n), mat .. " " .. name .. "：水剩多少")
            same(count(chr, item), 9 - n, mat .. " " .. name .. "：扣 " .. n .. " 份")
            same(uses(chr), 12 - tape, mat .. " " .. name .. "：膠帶扣 " .. tape)
            same(count(chr, "Base.Sheet"), 9 - (mat == "sheet" and 1 or 0), mat .. " " .. name .. "：床單沒有多扣")
            W.tick()
            local cover = o.is.IsoDoor and o or o:HasCurtains()
            check(not cover:isCurtainOpen(), mat .. " " .. name .. "：貼上時是蓋住的")
            check(tear(chr, cover) and not has(o), mat .. " " .. name .. "：撕下")
            same(count(chr, item), 9 - n + n * back, mat .. " " .. name .. "：退 " .. n * back .. " 份")
            same(count(chr, "Base.Sheet"), 9, mat .. " " .. name .. "：沒有多拿床單")
            check(M.coverOf(o) == nil, mat .. " " .. name .. "：記號清掉")
        end
        x = x + 10
    end
    check(W.construction, "有登記成玩家改過的地方")
    return W
end)

scenario("不該貼的都貼不上，也不扣東西", function()
    local W = world("sp")
    local M = W.M
    local w = W.window(10, 10, "N")
    local function refuse(label, chr, o, mat)
        local before = #chr.inv.list
        check(M.hang(chr, o, mat) == false and not has(o), label)
        same(#chr.inv.list, before, label .. "：東西沒少")
    end
    refuse("材料不夠", W.player(10, 10, { ["Base.DuctTape"] = 1 }), w, "news")
    refuse("沒有膠帶", W.player(10, 10, { ["Base.Newspaper"] = 5 }), w, "news")
    refuse("亂給材料名", W.player(10, 10, FULL), w, "gold")
    refuse("站太遠", W.player(14, 10, FULL), w, "news")
    local up = W.player(10, 10, FULL); up.z = 1
    refuse("不同樓層", up, w, "news")
    w.sq.private = true
    refuse("別人的安全屋", W.player(10, 10, FULL), w, "news")
    w.sq.private = nil
    refuse("打不破的窗", W.player(20, 10, FULL), W.window(20, 10, "N", nil, { tough = true }), "bag")
    refuse("圍籬門", W.player(22, 10, FULL), W.door(22, 10, "N", "fencing_01_4"), "bag")
    refuse("四片一組的大柵門", W.player(24, 10, FULL), W.door(24, 10, "N", "walls_logs_80", { props = { DoubleDoor = true } }), "bag")
    refuse("不透明的門", W.player(26, 10, FULL), W.door(26, 10, "N", "fixtures_doors_01_4", { glass = false }), "bag")
    refuse("牢房鐵柵門貼報紙", W.player(28, 10, FULL), W.door(28, 10, "N", "location_community_police_01_5"), "news")
    refuse("破窗貼報紙", W.player(30, 10, FULL), W.window(30, 10, "N", nil, { broken = true }), "news")
    refuse("空窗框貼報紙", W.player(32, 10, FULL), W.frame(32, 10, "N"), "news")
    refuse("鐵絲網門貼報紙", W.player(48, 10, FULL), W.door(48, 10, "N", "d_doors_02_73"), "news")
    refuse("鐵絲網門貼報紙（另一款）", W.player(48, 12, FULL), W.door(48, 12, "N", "d_doors_02_77"), "news")
    W.square(36, 10).full, W.square(38, 10).full = true, true
    refuse("門前那格被家具佔住", W.player(36, 10, FULL), W.door(36, 10, "N", GLASS), "bag")
    check(M.hang(W.player(38, 10, FULL), W.window(38, 10, "N"), "bag"), "窗前那格被家具佔住：站旁邊也貼得到")
    local driver = W.player(40, 10, FULL); driver.car = {}
    refuse("坐在車上", driver, W.window(40, 10, "N"), "bag")
    refuse("推拉門開著", W.player(42, 10, FULL), W.door(42, 10, "N", "fixtures_doors_01_117", { open = true }), "bag")
    refuse("車庫門升起來", W.player(44, 10, FULL), W.door(44, 10, "W", "walls_garage_02_59", { open = true }), "bag")
    local border, by = W.window(50, 10, "N"), W.player(50, 9, FULL)
    W.square(50, 9).private = true
    refuse("窗在外面、要貼的那格是別人的安全屋", by, border, "bag")
    W.square(50, 9).private = nil
    M.hang(by, border, "bag")
    border.sq.private = true
    check(tear(by, border:HasCurtains()) == false and has(border), "布在外面、窗那格是別人的安全屋：撕不到")
    border.sq.private = nil
    W.unloaded = { ["50,10,0"] = true }
    check(tear(by, border:HasCurtains()) == false, "窗那格還沒載入，問不到是誰的：先不動")
    W.unloaded = nil
    check(has(border) and tear(by, border:HasCurtains()), "載入之後就撕得下")
    check(M.hang(W.player(46, 10, FULL), W.door(46, 10, "N", GLASS, { open = true }), "bag"), "一般的門開著也能貼")
    local chr = W.player(34, 10, FULL)
    local twice = W.window(34, 10, "N")
    M.hang(chr, twice, "bag")
    local before = #chr.inv.list
    check(M.hang(chr, twice, "card") == false, "已經遮了不能再遮")
    same(#chr.inv.list, before, "已經遮了：東西沒少")
    check(M.hang(W.player(28, 10, FULL), W.sprite and W.door(28, 12, "N", "location_community_police_01_5"), "bag"), "鐵柵門可以貼垃圾袋")
    return W
end)

scenario("沙盒：不要膠帶、不要玻璃、改份數後的退料", function()
    local W = world("sp", { TapeUses = 0, NewspaperNeedsGlass = false, SmallCost = 3, LargeCost = 5, TimeMultiplier = 2 })
    local M = W.M
    local chr = W.player(10, 10, { ["Base.Newspaper"] = 3, ["Base.Mov_CardboardBox"] = 3 })
    check(M.hang(chr, W.frame(10, 10, "N"), "news"), "空窗框貼得上報紙，沒有膠帶也行")
    same(count(chr, "Base.Newspaper"), 0, "扣 3 份")
    local w, set = W.window(11, 10, "N"), SandboxVars.MinidoracatCoverAny
    check(M.hang(chr, w, "card"), "貼 3 份紙箱")
    W.tick()
    set.SmallCost = 1
    same(M.refund(w:HasCurtains()), 3, "只調低小窗的份數：付 3 份還是退 3 份")
    set.LargeCost = 2
    tear(chr, w:HasCurtains())
    same(count(chr, "Base.Mov_CardboardBox"), 2, "大小窗都調低：最多退現在最貴的 2 份")
    M.hang(chr, w, "card")
    W.tick()
    w:HasCurtains():getModData().MinidoracatCoverAny.n = 99
    tear(chr, w:HasCurtains())
    same(count(chr, "Base.Mov_CardboardBox"), 3, "份數被亂改：也只退 2 份")
    M.hang(chr, w, "card")
    same(ISRemoveSheetAction:new(chr, w:HasCurtains()):getDuration(), 100, "撕的時間乘倍率")
    same(ISMinidoracatCoverAnyAction:new(chr, W.window(12, 10, "N"), "card").maxTime, 200, "貼的時間乘倍率")
    chr.instant = true
    same(ISRemoveSheetAction:new(chr, w:HasCurtains()):getDuration(), 1, "作弊瞬間完成不受倍率影響")
    return W
end)

scenario("扣料：收藏的不動、先用只剩一次的膠帶、袋子裡的也找得到", function()
    local W = world("sp")
    local M = W.M
    local chr = W.player(10, 10, { ["Base.DuctTape"] = 1 })
    local fav = chr.inv:AddItem("Base.Sheet"); fav.fav = true
    local bag = chr.inv:AddItem("Base.Garbagebag")
    bag.inside:AddItem("Base.Newspaper"); bag.inside:AddItem("Base.Newspaper")
    chr.inv:AddItem("Base.Scotchtape")
    local d = W.door(10, 10, "N", GLASS)
    check(M.have(chr, "bag") == 0, "裝了東西的垃圾袋不算")
    local scavenger = W.player(18, 10, { ["Base.DuctTape"] = 1 })
    local looted = scavenger.inv:AddItem("Base.Bag_TrashBag")
    local rubbish = looted.inside:AddItem("Base.TinCanEmpty")
    check(M.have(scavenger, "bag") == 0, "垃圾桶翻出來、還裝著垃圾的袋子不算")
    looted.inside:Remove(rubbish)
    local pane = W.window(18, 10, "N")
    check(M.hang(scavenger, pane, "bag") and #scavenger.inv.list == 1, "倒空就能貼，用掉的是那個袋子")
    check(tear(scavenger, pane:HasCurtains()) and count(scavenger, "Base.Garbagebag") == 1, "撕下拿回一個垃圾袋")
    check(M.have(chr, "sheet") == 0, "收藏的床單不算")
    check(M.hang(chr, d, "news"), "報紙在袋子裡也能貼")
    check(fav.box == chr.inv and W.eaten ~= fav, "門布沒有吃掉收藏的床單")
    check(bag.inside:isEmpty(), "袋子裡的兩份報紙用掉了")
    local taper = W.player(14, 10, { ["Base.Mov_CardboardBox"] = 1 })
    taper.inv:AddItem("Base.DuctTape"); taper.inv:AddItem("Base.Scotchtape")
    M.hang(taper, W.window(14, 10, "N"), "card")
    same(count(taper, "Base.Scotchtape"), 0, "先用掉透明膠帶")
    same(uses(taper), 4, "大力膠帶沒動")
    local tidy, left = W.player(16, 10), {}
    for _, t in ipairs({ "Base.Sheet", "Base.Newspaper", "Base.Newspaper", "Base.Scotchtape", "Base.Tarp", "Base.Garbagebag" }) do tidy.inv:AddItem(t) end
    M.hang(tidy, W.door(16, 10, "N", GLASS), "news")
    for _, x in ipairs(tidy.inv.list) do left[#left + 1] = x.type end
    same(table.concat(left, " "), "Base.Sheet Base.Tarp Base.Garbagebag", "貼門：背包裡其他東西的順序不動")
    local other = W.player(12, 10, FULL)
    W.broken = true
    local before = #other.inv.list
    check(M.hang(other, W.door(12, 10, "N", GLASS), "bag") == false, "引擎沒掛上去就回報失敗")
    same(#other.inv.list, before, "沒掛上去不扣東西、不多床單")
    return W
end)

scenario("旗子：從牆上哪個方向拿下來、讀過檔都認得，退原來那一種", function()
    local W = world("server")
    local M = W.M
    -- 從牆上拿下、讀過檔或過了網路：型別是圖塊名
    local function flag(chr, tile)
        local item = chr.inv:AddItem("Base." .. tile)
        item.world, item.is = tile, { InventoryItem = true, Moveable = true }
        return item
    end
    local x = 10
    for _, case in ipairs({
        { "flagus", "Base.Mov_FlagUSA", "walls_decoration_01_16", "walls_decoration_01_17" },
        { "flaguslarge", "Base.Mov_FlagUSALarge", "location_military_knox_01_8", "location_military_knox_01_13" }, -- 三格寬，朝南、朝東的第一格
        { "flagky", "Base.Mov_FlagAdmin", "walls_decoration_01_18", "walls_decoration_01_19" },
    }) do
        for i = 3, 4 do
            local w, chr = W.window(x, 10, "N", TALL), W.player(x, 10)
            local item = flag(chr, case[i])
            for _, mat in ipairs(M.MATS) do same(M.have(chr, mat), mat == case[1] and 1 or 0, case[i] .. "：算不算 " .. mat) end
            item.fav = true
            check(M.have(chr, case[1]) == 0 and not M.hang(chr, w, case[1]), case[i] .. "：收藏的不用")
            item.fav = nil
            check(M.hang(chr, w, case[1]) and #chr.inv.list == 0, case[i] .. "：一面遮高窗，不用膠帶")
            check(tear(chr, w:HasCurtains()) and #chr.inv.list == 1, case[i] .. "：撕下拿回一面")
            same(count(chr, case[2]), 1, case[i] .. "：拿回原來那一種")
            x = x + 2
        end
    end
    -- 圖塊編號緊鄰的別的牆飾、別的旗子
    local other = W.player(40, 10)
    for _, tile in ipairs({ "walls_decoration_01_15", "walls_decoration_01_20", "location_military_knox_01_7", "location_military_knox_01_14" }) do flag(other, tile) end
    for _, mat in ipairs(M.MATS) do same(M.have(other, mat), 0, "隔壁編號的牆飾不算 " .. mat) end
    -- 小面和州旗 3 公斤、大面 1 公斤
    for mat, kg in pairs({ flagus = 3, flaguslarge = 1, flagky = 3 }) do
        local w, chr = W.window(x, 10, "N"), W.player(x, 10, FULL)
        M.hang(chr, w, mat)
        chr.inv.room = kg
        check(M.canCarry(chr, w:HasCurtains()), mat .. "：剛好背得動 " .. kg .. " 公斤")
        chr.inv.room = kg - 0.1
        check(not M.canCarry(chr, w:HasCurtains()) and tear(chr, w:HasCurtains()), mat .. "：背不動也撕得下")
        same(ground(w.sq, M.INFO[mat].name), 1, mat .. "：放在腳邊")
        x = x + 2
    end
    return W
end)

scenario("三種紙箱：各認各的，退自己那一種，退回來的能再用", function()
    local W = world("server", { TapeUses = 3, SmallCost = 3, LargeCost = 1 })
    local M, x = W.M, 10
    local function box(chr, tile) return chr.inv:AddItem(instanceItem("Moveables." .. tile)) end
    -- 地上搬起來的，不管哪個方向、單放還是疊上面的
    for _, case in ipairs({ { "card", "trashcontainers_01_", 24, 25 }, { "cardtorn", "trashcontainers_01_", 26, 27 }, { "cardlarge", "furniture_storage_02_", 16, 17, 18, 19, 24, 25, 26, 27 },
        { "none", "furniture_storage_02_", 15, 20, 21, 22, 23, 28 }, { "none", "trashcontainers_01_", 23, 28 } }) do
        for i = 3, #case do
            local chr, wrong = W.player(x, 10), {}
            box(chr, case[2] .. case[i])
            for _, mat in ipairs(M.MATS) do if M.have(chr, mat) ~= (mat == case[1] and 1 or 0) then wrong[#wrong + 1] = mat end end
            same(table.concat(wrong, " "), "", case[2] .. case[i] .. "：只算 " .. case[1])
        end
    end
    for _, case in ipairs({ { "cardlarge", "furniture_storage_02_27", "furniture_storage_02_16", 1, 1 }, { "cardtorn", "trashcontainers_01_27", "trashcontainers_01_26", 3, 1 } }) do
        local mat, from, to, small, large = table.unpack(case)
        for i, size in ipairs({ SMALL, TALL }) do
            local n, name = i == 1 and small or large, mat .. (i == 1 and " 小窗" or " 高窗")
            local w, chr = W.window(x, 10, "N", size), W.player(x, 10, { ["Base.DuctTape"] = 3 })
            for _ = 1, n - 1 do box(chr, from) end
            check(not M.hang(chr, w, mat) and #chr.inv.list == n + 2, name .. "：少一個就不能貼")
            box(chr, from).fav = true
            check(not M.hang(chr, w, mat), name .. "：收藏的不算")
            chr.inv.list[#chr.inv.list].fav = nil
            check(M.hang(chr, w, mat) and uses(chr) == 9 and #chr.inv.list == 3, name .. "：用掉 " .. n .. " 個和 3 格膠帶")
            same(w:HasCurtains().md.MinidoracatCoverAny.m, mat, name .. "：存檔記的是自己")
            check(tear(chr, w:HasCurtains()), name .. "：撕得下")
            same(count(chr, "Base." .. to), n, name .. "：退 " .. n .. " 個")
            same(W.sent["give Base." .. to], (i == 1 and 0 or small) + n, name .. "：有告訴客戶端")
            check(M.hang(chr, w, mat) and count(chr, "Base." .. to) == 0, name .. "：退回來的能再貼")
            -- 背不動：放在腳邊，撿起來還能貼
            chr.inv.room = 2 * n
            check(M.canCarry(chr, w:HasCurtains()), name .. "：剛好背得動，一個 2 公斤")
            chr.inv.room = 2 * n - 0.1
            check(not M.canCarry(chr, w:HasCurtains()) and tear(chr, w:HasCurtains()), name .. "：背不動也撕得下")
            same(ground(w.sq, "Base." .. to), n, name .. "：放在腳邊")
            for _, o in ipairs(w.sq.items) do chr.inv:AddItem(o:getItem()) end
            check(M.hang(chr, w, mat), name .. "：撿起來能再貼")
            x = x + 2
        end
        local d = W.door(x, 10, "N", "fixtures_doors_01_1")
        check(M.hang(W.player(x, 10, FULL), d, mat), mat .. "：半玻璃門")
        d:destroy()
        W.tick()
        same(ground(d.sq, "Base." .. to) .. " " .. #d.sq.items, small .. " " .. small, mat .. "：門被打壞掉自己那一種，沒有多掉床單")
        x = x + 2
    end
    return W
end)

-- 這張圖是哪一套、哪一款，寫成 1～6
local function lookOf(name)
    local set, n = name:match("^MinidoracatCoverAny_(%l+)_(%d+)$")
    return math.floor(n / 8) % 2 + (({ b = 3, c = 5 })[set:match("^news([bc])$") or set:match("^card([bc])$") or set:match("^cardtorn([bc])$")] or 1)
end

scenario("花樣：同一款不會太快又出現，各款一樣常見，讀檔不變，存檔還是原版窗簾", function()
    local W = world("sp")
    -- 往後幾扇都不同款；款數是它的兩倍
    for at, case in ipairs({ { "news", 3 }, { "newswet", 3 }, { "card", 3 }, { "cardtorn", 2 }, { "cardlarge", 1 }, { "bag", 1 }, { "sheet", 1 } }) do
        local mat, half = case[1], case[2]
        for _, side in ipairs({ "N", "W" }) do -- 北牆沿 x 排，西牆沿 y 排
            local seen, close, kept, saved, rows = {}, 0, 0, 0, {}
            for row = 1, 2 do
                local line = {}
                for i = 1, 24 do
                    local x, y = at * 100 + i, row * 10
                    if side == "W" then x, y = at * 100 + row * 10, 100 + i end
                    local w, chr = W.window(x, y, side), W.player(x, y, FULL)
                    W.bottle(chr.inv, { Water = 1 })
                    W.M.hang(chr, w, mat)
                    local plain = w:HasCurtains()
                    W.tick()
                    local c = w:HasCurtains()
                    local k = lookOf(c.spr.name)
                    line[i], seen[k] = k, (seen[k] or 0) + 1
                    for back = 1, half do close = close + (line[i - back] == k and 1 or 0) end
                    if half == 1 and k ~= (x + y) % 2 + 1 then close = close + 1 end -- 只有兩款的，和舊版畫的一樣
                    if c.spr.id == plain.spr.id then saved = saved + 1 end
                    local back = IsoCurtain.new(nil, w.sq, W.byId[c.up.id].name, side == "N") -- 讀檔：只剩原版圖與 modData
                    back.md = c.md
                    c.sq.objs[c:getObjectIndex() + 1], c.sq.specials[2] = back, back
                    W.fire("LoadGridsquare", w.sq)
                    W.tick()
                    if w:HasCurtains() ~= back and lookOf(w:HasCurtains().spr.name) == k then kept = kept + 1 end
                end
                rows[row] = table.concat(line)
            end
            local name = mat .. side .. "："
            same(close .. "," .. kept .. "," .. saved, "0,48,48", name .. "往後 " .. half .. " 扇都不同款、讀檔後同一款、存檔報的是原版窗簾 " .. table.concat(rows, " "))
            local rare = 0
            for k = 1, half * 2 do if math.abs((seen[k] or 0) - 24 / half) > 2 then rare = rare + 1 end end
            same(rare, 0, name .. half * 2 .. " 款都用到，次數差不多")
            if half > 1 then check(rows[1] ~= rows[1]:sub(1, half * 2):rep(12 / half), name .. "不是同一串一直重複") end
        end
    end
    return W
end)

scenario("花樣：六款的，牆角兩邊、上下兩扇不同款；旋轉門、推拉門和窗同一種挑法", function()
    local W = world("sp")
    local function hung(o, x, y)
        local chr = W.player(x, y, FULL)
        chr.z = o:getZ()
        W.M.hang(chr, o, "card")
        W.tick()
        return o.is.IsoDoor and o:getCurtainSprite() or lookOf(o:HasCurtains().spr.name)
    end
    local wrong, doors, all = {}, {}, 0
    for i = 1, 24 do
        local north = hung(W.window(i, 10, "N"), i, 10)
        if north == hung(W.window(i, 10, "W"), i, 10) then wrong[#wrong + 1] = i .. "牆角" end
        if north == hung(W.window(i, 10, "N", nil, { z = 1 }), i, 10) then wrong[#wrong + 1] = i .. "樓上" end
        -- 三個都在西牆、x + y 一樣，要畫同一款
        local look = hung(W.window(200, i + 2, "W"), 200, i + 2)
        local swing, slide = hung(W.door(201, i + 1, "W", GLASS), 201, i + 1), hung(W.door(202, i, "W", "fixtures_doors_01_116"), 202, i)
        local set, v = W.models[tonumber(swing.name:match("_swing_(%d+)$"))]:match("^Base%.MinidoracatCoverAnyLong_(%l+)(%d)$")
        if lookOf("MinidoracatCoverAny_" .. set .. "_" .. v * 8) ~= look then wrong[#wrong + 1] = i .. "旋轉門" end
        if lookOf((slide.art:gsub("_door_", "_"))) ~= look then wrong[#wrong + 1] = i .. "推拉門" end
        if not doors[look] then doors[look], all = true, all + 1 end
    end
    same(table.concat(wrong, " "), "", "一處都沒錯")
    same(all, 6, "六款都出現過")
    -- 從另一側貼：布掛在隔壁那格，款式還是照開口那一格
    local clash, moved, far = 0, 0, {}
    for i = 1, 24 do
        for _, side in ipairs({ "N", "W" }) do
            local x, y = 300 + i, 10
            if side == "W" then x, y = 400, 100 + i end
            local bx, by = side == "W" and x - 1 or x, side == "W" and y or y - 1
            local pane = W.window(x, y, side)
            local door = i % 2 == 0
            local look = hung(door and W.door(x, y, side, side == "N" and "fixtures_doors_01_117" or "fixtures_doors_01_116") or pane, bx, by)
            if door then look = lookOf((look.art:gsub("_door_", "_"))) end
            if look == far[side] then clash = clash + 1 end
            far[side] = look
            if not door then
                W.M.tear(W.player(bx, by, FULL), pane:HasCurtains())
                if hung(pane, x, y) ~= look then moved = moved + 1 end
            end
        end
    end
    same(clash .. "," .. moved, "0,0", "從另一側貼：推拉門和旁邊的固定玻璃不同款，換一側重貼還是同一款")
    -- 座標從負的跨到正的：一樣往後三扇不同款、八扇內六款都有、牆角和樓上不同款
    local line, bad = {}, {}
    for i = -24, 24 do
        line[i] = hung(W.window(i, 5, "N"), i, 5)
        for back = 1, 3 do if line[i - back] == line[i] then bad[#bad + 1] = i .. "往後" .. back end end
        if hung(W.window(i, 5, "W"), i, 5) == line[i] then bad[#bad + 1] = i .. "牆角" end
        if hung(W.window(i, 5, "N", nil, { z = 1 }), i, 5) == line[i] then bad[#bad + 1] = i .. "樓上" end
        local seen, n = {}, 0
        for back = 0, 7 do
            local look = line[i - back]
            if look and not seen[look] then seen[look], n = true, n + 1 end
        end
        if i >= -17 and n < 6 then bad[#bad + 1] = i .. "只有" .. n .. "款" end
    end
    same(table.concat(bad, " "), "", "座標從負的跨到正的，排法不變")
    return W
end)

scenario("報紙用水貼：每份 0.2 公升，髒水先用，只貼完好的玻璃", function()
    local W = world("server", { NewspaperNeedsGlass = false, TapeUses = 0 })
    local M, x = W.M, 100
    local function near(got, want, label) check(math.abs(got - want) < 0.00005, label .. "（要 " .. want .. "，得到 " .. got .. "）") end
    local function setup(papers, ...) -- 一個人和他旁邊的小窗；每個參數是一瓶
        x = x + 2
        local chr, bottles = W.player(x, 10, { ["Base.Newspaper"] = papers }), {}
        for i, fluids in ipairs({ ... }) do bottles[i] = W.bottle(chr.inv, fluids) end
        return chr, W.window(x, 10, "N", SMALL), table.unpack(bottles)
    end
    local function refuse(label, chr, o)
        local papers, water = count(chr, "Base.Newspaper"), M.haveWater(chr)
        local action = ISMinidoracatCoverAnyAction:new(chr, o, "newswet", o:isNorth())
        check(not action:isValid() and action:complete() == false and not has(o), label .. "：貼不上")
        check(count(chr, "Base.Newspaper") == papers and M.haveWater(chr) == water, label .. "：報紙和水都沒少")
    end
    -- 一瓶貼好幾扇：單精度的誤差不能讓最後一扇貼不上，也不能去動別瓶
    for litres, times in pairs({ [1] = 5, [2] = 10 }) do
        local chr, o, bottle = setup(times + 1, { Water = litres })
        local n = 0
        while n <= times and M.hang(chr, o, "newswet") do
            n, x = n + 1, x + 2
            o, chr.x = W.window(x, 10, "N", SMALL), x + 0.5
        end
        same(n, times, litres .. " 公升貼得上 " .. times .. " 扇")
        check(bottle.can:isEmpty(), litres .. " 公升用光")
        refuse("水用光了", chr, o)
    end
    local chr, w, bottle, other = setup(1, { TaintedWater = 0.19999988 }, { Water = 1 })
    check(M.hang(chr, w, "newswet") and other.can:getAmount() == 1, "只差計算誤差：不去動另一瓶")
    same(#W.stats, 16, "一扇送一次水量，沒動的不送")
    chr, w = setup(1, { Water = 0.194 })
    refuse("194 毫升", chr, w)
    -- 髒水混乾淨水，扣完剩下的兩種各不到 0.1 毫升，引擎會清掉：第二扇只差這一點，要貼得上
    chr = setup(4, { Water = 0.20008, TaintedWater = 0.20008 }, { Water = 0.39984 })
    for i = 1, 2 do
        x = x + 2
        chr.x = x + 0.5
        check(M.hang(chr, W.window(x, 10, "N", TALL), "newswet"), "髒水混乾淨水：第 " .. i .. " 扇")
    end
    -- 一排四片、一片一瓶：每瓶都清掉一點點，累積到最後一片差 0.54 毫升
    local function mix() return { Water = 0.20009, TaintedWater = 0.20009 } end
    chr = setup(8, mix(), mix(), mix(), { Water = 0.39946 })
    check(M.haveWater(chr) >= 1.6, "整排混水：總量夠")
    for i = 1, 4 do
        x = x + 2
        chr.x = x + 0.5
        check(M.hang(chr, W.window(x, 10, "N", TALL), "newswet"), "整排混水：第 " .. i .. " 片")
    end
    chr, w = setup(1)
    refuse("沒有水，沙盒膠帶 0 格", chr, w)
    chr, w = setup(0, { Water = 1 })
    refuse("沒有報紙", chr, w)
    chr, w, bottle = setup(1, { Water = 1 })
    bottle.fav = true
    refuse("收藏的水", chr, w)
    check(bottle.can:getAmount() == 1, "收藏的水沒少")
    chr, w = setup(1, { Water = 0.9, Bleach = 0.1 }, { Petrol = 1 }, {})
    refuse("加了漂白水的、汽油、空瓶", chr, w)
    chr, w = setup(1)
    local dispenser, sealed = W.bottle(chr.inv, { Water = 15 }, { locked = true }), W.bottle(chr.inv, { Water = 1 }, { sealed = true })
    refuse("整台搬走的飲水機、沒開封的罐子", chr, w)
    W.bottle(chr.inv, { Water = 1 })
    check(M.hang(chr, w, "newswet") and dispenser.can:getAmount() == 15 and sealed.can:getAmount() == 1, "旁邊有一般的水瓶就用水瓶")
    chr, w, bottle = setup(1, { CarbonatedWater = 0.2 })
    W.stats = {}
    check(M.hang(chr, w, "newswet") and bottle.can:isEmpty() and #W.stats == 1 and W.stats[1].left == 0, "只有氣泡水也行，用光也有送")
    for _, kind in ipairs({ "Base.Newspaper_Recent", "Base.Newspaper_Dispatch_New" }) do
        for _, mat in ipairs({ "news", "newswet" }) do
            chr, w = setup(0, { Water = 1 })
            chr.inv:AddItem(kind)
            check(M.hang(chr, w, mat) and count(chr, kind) == 0, kind .. " " .. mat .. "：哪一種報紙都行")
        end
    end
    -- 先用髒水（髒的只佔一點點也算），袋子裡的也找得到，不夠再用乾淨的
    local clean, fizzy
    chr, w, clean, fizzy = setup(4, { Water = 1 }, { CarbonatedWater = 1 })
    local bag = chr.inv:AddItem("Base.Garbagebag")
    local deep = bag.inside:AddItem("Base.Garbagebag")
    local dirty = W.bottle(deep.inside, { Water = 0.25, TaintedWater = 0.05 })
    W.stats = {}
    check(M.hang(chr, w, "newswet"), "髒水在袋子裡的袋子裡")
    near(dirty.can:getAmount(), 0.1, "先用髒水")
    same(#W.stats == 1 and W.stats[1].item, dirty, "只送髒水那一瓶")
    near(W.stats[1].left, 0.1, "送的是扣完的量")
    local tall = W.window(x, 9, "N", TALL)
    chr.y = 9.5
    check(M.hang(chr, tall, "newswet") and dirty.can:isEmpty(), "高窗：髒水用光")
    near(clean.can:getAmount(), 0.7, "剩下的 0.3 用乾淨的")
    same(fizzy.can:getAmount(), 1, "還沒輪到的不動")
    same(#W.stats, 3, "用到的兩瓶都送")
    same(count(chr, "Base.Newspaper"), 1, "用掉 1 + 2 份報紙")
    same(tall:HasCurtains().md.MinidoracatCoverAny.m, "news", "存檔記成一般的報紙，舊版也認得")
    -- 設定關掉「要貼在玻璃上」，用水貼還是要玻璃
    for label, o in pairs({ ["空窗框"] = W.frame(20, 10, "N"), ["破窗"] = W.window(22, 10, "N", nil, { broken = true }), ["牢房鐵柵門"] = W.door(24, 10, "N", "location_community_police_01_5"),
        ["鐵絲網門"] = W.door(26, 10, "N", "d_doors_02_73"), ["鐵絲網門（另一款）"] = W.door(28, 10, "N", "d_doors_02_77") }) do
        local p = W.player(o.sq.x, 10, FULL)
        W.bottle(p.inv, { Water = 1 })
        refuse(label, p, o)
        check(M.hang(p, o, "news"), label .. "：設定關掉，不用水就貼得上")
    end
    -- 開始之後水沒了、別人先貼了、亂給材料名
    chr, w, bottle = setup(1, { Water = 0.2 })
    local action = ISMinidoracatCoverAnyAction:new(chr, w, "newswet", true)
    check(action:isValid(), "開始時水夠")
    bottle.can:adjustAmount(0.1)
    check(action:complete() == false and not has(w) and count(chr, "Base.Newspaper") == 1, "途中喝掉：貼不上，報紙沒少")
    chr, w = setup(1, { Water = 1 })
    M.hang(W.player(x, 10, FULL), w, "bag")
    check(M.hang(chr, w, "newswet") == false and count(chr, "Base.Newspaper") == 1 and M.haveWater(chr) == 1, "別人先貼了：報紙和水都沒少")
    chr, w = setup(1, { Water = 1 })
    action = ISMinidoracatCoverAnyAction:new(chr, w, "gold", true)
    check(not action:isValid() and action:complete() == false, "亂給材料名：不收，也不出錯")
    W.broken = true
    chr, w = W.player(60, 10, { ["Base.Newspaper"] = 2 }), W.door(60, 10, "N", GLASS)
    W.bottle(chr.inv, { Water = 1 })
    check(M.hang(chr, w, "newswet") == false and count(chr, "Base.Newspaper") == 2 and M.haveWater(chr) == 1, "引擎沒掛上去：報紙和水都沒少")
    return W
end)

-- 貼好之後和一般的報紙一樣：玻璃破了掉不掉看設定，都拿不回來
for _, falls in ipairs({ true, false }) do
    scenario("用水貼的報紙，玻璃破了" .. (falls and "會掉（設定開）" or "不掉（設定關）"), function()
        local W = world("sp", { NewspaperNeedsGlass = falls })
        local chr, w = W.player(10, 10, { ["Base.Newspaper"] = 1 }), W.window(10, 10, "N", SMALL)
        W.bottle(chr.inv, { Water = 1 })
        W.M.hang(chr, w, "newswet")
        W.tick()
        check(w:HasCurtains().spr.name:find("^MinidoracatCoverAny_news[bc]?_%d+$"), "畫成報紙")
        w.broken = true
        W.tick(200)
        same(has(w), not falls, falls and "掉了" or "還在")
        same(#w.sq.items, 0, "沒有東西可以撿")
        return W
    end)
end

scenario("選單：用水貼的報紙、同名的紙箱", function()
    local W = world("sp")
    local w, chr = W.window(10, 10, "N", TALL), W.player(10, 10, { ["Base.Newspaper"] = 2 })
    local wet = W.pick(W.menu({ w }), "newswet")
    same(wet.name .. " " .. wet.iconTexture, "ContextMenu_MinidoracatCoverAny_Wet|name:Base.Newspaper x2 icon:MinidoracatCoverAny_news_2", "名字和小圖")
    check(wet.notAvailable and wet.toolTip.description:find("<GHC>name:Base.Newspaper 2/2", 1, true)
        and wet.toolTip.description:find("<BHC>Fluid_Name_Water 0mL/400mL", 1, true), "沒水：變灰，只有水是紅的")
    check(not wet.toolTip.description:find("_Tape", 1, true), "不提膠帶")
    W.bottle(chr.inv, { Water = 1 })
    wet = W.pick(W.menu({ w }), "newswet")
    check(not wet.notAvailable and wet.toolTip.description:find("<GHC>Fluid_Name_Water 1L/400mL", 1, true), "1 公升對 400 毫升：夠，是綠的")
    check(not W.pick(W.menu({ w }), "news").toolTip.description:find("Fluid", 1, true), "用膠帶貼的不提水")
    W.click(wet)
    W.runQueue()
    check(has(w), "點了就貼上")
    W.tick()
    local ctx = ISContextMenu:getNew()
    ctx:addGetUpOption("Remove Curtains", {}, ISWorldObjectContextMenu.onRemoveCurtain, w:HasCurtains(), 0)
    W.fire("OnFillWorldObjectContextMenu", 0, ctx, { w }, false)
    same(ctx.options[1].name, "ContextMenu_MinidoracatCoverAny_Remove|name:Base.Newspaper", "撕下報紙")
    check(ctx.options[1].toolTip.description:find("_Lost", 1, true), "寫拿不回來")
    -- 整排：破掉的那片不算報紙也不算水
    local all = {}
    for i = 1, 3 do all[i] = W.window(20 + i, 10, "N", "fixtures_doors_01_113", { broken = i == 2 }) end
    W.chr = W.player(21, 10, FULL)
    W.bottle(W.chr.inv, { Water = 1 })
    wet = W.pick(W.menu({ all[1] }), "newswet", 2)
    check(wet.name:find("x4", 1, true) and #wet.param3 == 2 and wet.toolTip.description:find("1L/800mL", 1, true), "三片破一片：2 片、4 份、800 毫升")
    W.queue = {}
    W.click(wet)
    for _, a in ipairs(W.queue) do if not a.walk then a.character.x = a.item.sq.x + 0.5; if a:isValid() then a:complete() end end end
    check(has(all[1]) and not has(all[2]) and has(all[3]), "好的兩片貼上，破的沒貼")
    same(count(W.chr, "Base.Newspaper") .. " " .. string.format("%.3f", (W.M.haveWater(W.chr))) .. " " .. uses(W.chr), "5 0.200 12", "用掉 4 份、0.8 公升，膠帶沒動")
    tear(W.chr, all[1]:HasCurtains()) tear(W.chr, all[3]:HasCurtains())
    W.chr.x = 21.5
    local row = {}
    for i = 1, 3 do row[i] = W.window(60 + i, 10, "N", "fixtures_doors_01_113") end
    W.chr = W.player(61, 10, FULL)
    W.bottle(W.chr.inv, { Water = 1.199 })
    wet = W.pick(W.menu({ row[1] }), "newswet", 2)
    check(wet.notAvailable and wet.toolTip.description:find("<BHC>Fluid_Name_Water 1.19L/1.2L", 1, true), "差 1 毫升：變灰，兩個數字不能一樣")
    W.chr = W.player(61, 10, FULL)
    for _, fluids in ipairs({ { Water = 0.20008, TaintedWater = 0.20008 }, { Water = 0.20008, TaintedWater = 0.20008 }, { Water = 0.39484 } }) do W.bottle(W.chr.inv, fluids) end
    check(W.pick(W.menu({ row[1] }), "newswet", 2).notAvailable, "整排混水差 4.8 毫升：貼到最後一片會不夠，先變灰")
    W.chr = W.player(21, 10, FULL)
    W.bottle(W.chr.inv, { Water = 0.1995 })
    wet = W.pick(W.menu({ W.window(21, 14, "N", SMALL) }), "newswet")
    check(wet.notAvailable and wet.toolTip.description:find("<BHC>Fluid_Name_Water 199mL/200mL", 1, true), "差半毫升多一點點：不會寫成 200mL/200mL")
    W.chr = W.player(21, 10, FULL)
    same(#W.pick(W.menu({ all[1] }), "cardlarge", 2).param3, 3, "大紙箱三片都能遮")
    check(W.pick(W.menu({ all[1] }), "cardlarge", 2).name:find("moveable:Cartbox x3", 1, true), "大紙箱一片一個")
    -- 阿根廷西班牙文兩種紙箱同名
    local translate = Translator.getMoveableDisplayName
    Translator.getMoveableDisplayName = function(name) return name:find("^Battered") and "torn" or "same" end
    W.chr = W.player(30, 10, FULL)
    local menu = W.menu({ W.window(30, 10, "N") })
    Translator.getMoveableDisplayName = translate
    same(W.pick(menu, "card").name .. "," .. W.pick(menu, "cardlarge").name, "same x1,same (UI_optionscreen_Large) x1", "兩種紙箱同名時分得出來")
    return W
end)

scenario("旗子、兩種篷布：存檔寫的是同一種原版窗簾，讀檔後各自換回自己的圖", function()
    local W = world("sp")
    local M, x = W.M, 10
    for mat, picture in pairs({ flagus = "flagus", flaguslarge = "flagus", flagky = "flagky", tarp = "tarp", tarpbio = "tarpbio" }) do
        local w, chr = W.window(x, 10, "N", TALL), W.player(x, 10, FULL)
        local shut, up = CURTAIN .. (mat:find("^tarp") and 2 or 26), CURTAIN .. (mat:find("^tarp") and 6 or 30)
        M.hang(chr, w, mat)
        same(w:HasCurtains().spr.name, shut, mat .. "：先掛的是原版窗簾")
        W.tick()
        local c = w:HasCurtains()
        check(c.spr.name:find("^MinidoracatCoverAny_" .. picture .. "_%d+$"), mat .. "：換成自己的圖")
        same(W.byId[c.down.id].name .. " " .. W.byId[c.up.id].name, shut .. " " .. up, mat .. "：存檔時關著、掀開兩張都報那種原版窗簾")
        local back = IsoCurtain.new(nil, w.sq, up, true) -- 讀檔：只剩原版圖與 modData
        back.md = c.md
        c.sq.objs[c:getObjectIndex() + 1], c.sq.specials[2] = back, back
        W.fire("LoadGridsquare", w.sq)
        W.tick()
        c = w:HasCurtains()
        check(c.open and c.spr.name:find("^MinidoracatCoverAny_" .. picture .. "_%d+$"), mat .. "：讀檔後換回自己的圖")
        check(tear(chr, c) and count(chr, M.INFO[mat].name) == 9, mat .. "：讀檔後拿回原來那一種")
        local d = W.door(x, 14, "N", GLASS)
        chr.y = 14.5
        M.hang(chr, d, mat)
        local n = tonumber(d:getCurtainSprite().name:match("^MinidoracatCoverAny_swing_(%d+)$"))
        check(n and W.models[n]:find("^Base%.MinidoracatCoverAnyLong_" .. picture .. "%d$") and W.models[n + 4]:find("^Base%.MinidoracatCoverAnyLongFolded_" .. picture .. "%d$"), mat .. "：玻璃門的模型")
        check(d:getCurtainSprite().art:find("^MinidoracatCoverAny_" .. picture .. "_%d+$"), mat .. "：玻璃門在選單有圖示")
        local slide = W.door(x, 18, "N", "fixtures_doors_01_117")
        chr.y = 18.5
        M.hang(chr, slide, mat)
        check(slide:getCurtainSprite().art:find("^MinidoracatCoverAny_door_" .. picture .. "_%d+$"), mat .. "：推拉門的圖")
        x = x + 2
    end
    -- 選單寫的名字和背包裡看到的一樣
    local w, chr = W.window(x, 10, "N"), W.player(x, 10, { ["Base.Mov_FlagUSALarge"] = 1 })
    W.chr = chr
    local menu = W.menu({ w })
    for mat, name in pairs({ flagus = "Stars n Stripes Flag", flaguslarge = "USA Flag", flagky = "Administrative Flag" }) do
        same(W.pick(menu, mat).name, "moveable:" .. name .. " x1", "選單寫 " .. name)
        same(W.pick(menu, mat).notAvailable, mat ~= "flaguslarge", name .. "：身上有才能選")
    end
    same(W.pick(menu, "flaguslarge").iconTexture, "icon:MinidoracatCoverAny_flagus_2", "大面美國旗的小圖")
    W.click(W.pick(menu, "flaguslarge"))
    W.runQueue()
    W.tick()
    local ctx = ISContextMenu:getNew()
    ctx:addGetUpOption("Remove Curtains", {}, ISWorldObjectContextMenu.onRemoveCurtain, w:HasCurtains(), 0)
    W.fire("OnFillWorldObjectContextMenu", 0, ctx, { w }, false)
    same(ctx.options[1].name, "ContextMenu_MinidoracatCoverAny_Remove|moveable:USA Flag", "撕下大面美國旗")
    -- 烏克蘭文兩種美國旗同名
    local translate = Translator.getMoveableDisplayName
    Translator.getMoveableDisplayName = function(name) return name == "Administrative Flag" and name or "same" end
    menu = W.menu({ W.window(x + 2, 10, "N") })
    same(W.pick(menu, "flagus").name .. "," .. W.pick(menu, "flaguslarge").name, "same x1,same (1/1) x1", "兩種美國旗同名時分得出來")
    Translator.getMoveableDisplayName = translate
    return W
end)

scenario("生化警示篷布：和篷布各算各的，退自己那一種", function()
    local W = world("server")
    local M, BIO = W.M, "Base.MinidoracatCoverAny_BioTarp"
    local plain, bio = W.player(10, 10, { ["Base.Tarp"] = 1 }), W.player(12, 10, { [BIO] = 1 })
    for _, mat in ipairs(M.MATS) do
        same(M.have(plain, mat), mat == "tarp" and 1 or 0, "篷布：算不算 " .. mat)
        same(M.have(bio, mat), mat == "tarpbio" and 1 or 0, "生化警示篷布：算不算 " .. mat)
    end
    check(not M.hang(plain, W.window(10, 10, "N"), "tarpbio") and #plain.inv.list == 1, "只有篷布：貼不了生化警示的，篷布也沒少")
    local w = W.window(12, 10, "N", TALL)
    bio.inv.list[1].fav = true
    check(not M.hang(bio, w, "tarpbio"), "收藏的不用")
    bio.inv.list[1].fav = nil
    check(M.hang(bio, w, "tarpbio") and #bio.inv.list == 0, "一張遮高窗，不用膠帶")
    bio.inv.room = 2
    check(M.canCarry(bio, w:HasCurtains()), "剛好背得動 2 公斤")
    bio.inv.room = 1.9
    check(not M.canCarry(bio, w:HasCurtains()) and tear(bio, w:HasCurtains()), "2 公斤背不動也撕得下")
    same(ground(w.sq, BIO) .. "," .. ground(w.sq, "Base.Tarp"), "1,0", "放在腳邊的是生化警示篷布")
    -- 伺服器沒有翻譯：腳本沒寫 DisplayName 的物品在專用伺服器上重量是 0；帶了垃圾袋標籤會被當成垃圾袋用掉
    local body = ITEMS:match("item MinidoracatCoverAny_BioTarp%s*(%b{})")
    check(body:find("DisplayName = %w") and not body:find("garbagebag"), "物品腳本：有英文名、沒有垃圾袋標籤")
    -- 腳本裡的名字對得到圖檔和翻譯：對不上時圖示是問號、配方名直接露出代號
    local function read(path) local file = io.open(MOD .. "/" .. path, "rb"); local text = file and file:read("*a"); if file then file:close() end return text end
    check(read("textures/Item_" .. body:match("Icon = ([%w_]+),") .. ".png"), "圖示檔在")
    check(read("textures/" .. ITEMS:match("model " .. body:match("WorldStaticModel = ([%w_]+),") .. "%s*%b{}"):match("texture = ([%w_/]+),") .. ".png"), "地上的貼圖檔在")
    check(read("lua/shared/Translate/EN/ItemName.json"):find('"' .. BIO .. '"', 1, true), "物品名有翻譯")
    local recipes, n = read("lua/shared/Translate/EN/Recipes.json"), 0
    for name in ITEMS:gmatch("craftRecipe ([%w_]+)") do
        n = n + 1
        check(recipes:find('"' .. name .. '"', 1, true), name .. "：配方名有翻譯")
    end
    same(n, 2, "製作和拆回兩個配方")
    return W
end)

scenario("貼好之後開口變小：付幾份退幾份", function()
    local W = world("sp")
    local M = W.M
    local frame, chr = W.built(10, 10, "N", TALL), W.player(10, 10, FULL)
    check(M.isLarge(frame) and M.hang(chr, frame, "card"), "大窗框貼 2 個紙箱")
    W.tick()
    local pane = W.window(10, 10, "N", SMALL) -- 之後裝上小一號的木窗
    local c = pane:HasCurtains()
    check(M.openingOf(c) == pane and not M.isLarge(pane), "現在遮的是小窗")
    check(tear(chr, c) and not has(pane), "撕得下")
    same(count(chr, "Base.Mov_CardboardBox"), 9, "付 2 個退 2 個")
    -- 同一扇窗：完好、打破、清掉玻璃，量出來要一樣大（openings.py）
    for _, n in ipairs({ 13, 70, 78, 14, 71, 79, 18, 68, 76, 19, 69, 77 }) do
        same(M.shapeOf(W.window(n, 40, "N", "location_shop_greenes_01_" .. n)), "tall", "雜貨店的窗 " .. n)
    end
    return W
end)

-- 預期都是照圖人工看的（2026-12-28），不是從 MOD 的表算的
scenario("別的 MOD 的門：種類、份數、開著能不能貼", function()
    local W = world("sp")
    local M, x = W.M, 10
    -- 一款門四張圖：關著朝西、關著朝北、打開朝西、打開朝北。寫第一張的編號
    for _, row in ipairs({
        { "Long", "d_doors_01", 8, 16 }, { "Long", "d_doors_02", 0, 4 }, { "Long", "edit_ddd_RUS_Doors_house_01", 4, 12, 20, 28, 36, 44, 52, 60, 68 },
        { "Long", "pert_doors_01", 4, 20 }, { "Long", "pert_more_dbl_doors_01", 88, 92, 96, 100, 104, 108 },
        { "Long", "pert_more_dbl_doors_02", 104, 108, 112, 116, 120, 124 }, { "Long", "pert_re-phoenix_1", 8, 12 },
        { "slide", "d_doors_01", 40, 48 }, { "slide", "d_doors_02", 24 }, { "slide", "industry_railroad_ddd_01", 44, 52 },
        -- 緊鄰著的上半玻璃門、平面門，和沒列過的圖塊包
        { "Half", "d_doors_01", 4, 12, 20, 36, 44, 52 }, { "Half", "d_doors_02", 8, 20, 28, 72 }, { "Half", "edit_ddd_RUS_Doors_house_01", 0, 8, 64 },
        { "Half", "pert_doors_01", 0, 8, 16, 24 }, { "Half", "pert_more_dbl_doors_01", 84, 112 }, { "Half", "pert_more_dbl_doors_02", 100 },
        { "Half", "pert_re-phoenix_1", 4 }, { "Half", "somebody_elses_doors_01", 0, 8 },
    }) do
        local wrong = {}
        for i = 3, #row do
            for n = 0, 3 do
                local side, open = n % 2 == 0 and "W" or "N", n >= 2
                local door, chr = W.door(x, 10, side, row[2] .. "_" .. (row[i] + n), { open = open }), W.player(x, 10, FULL)
                local ok, why = M.canHang(chr, door, "bag")
                local shut = row[1] == "slide" and open -- 推拉門要先關上
                if M.doorKind(door) ~= row[1] or ok ~= not shut or (why == "open") ~= shut then wrong[#wrong + 1] = row[i] + n end
                if not shut then
                    M.hang(chr, door, "bag")
                    if 9 - count(chr, "Base.Garbagebag") ~= (row[1] == "Half" and 1 or 2) then wrong[#wrong + 1] = "cost of " .. row[i] + n end
                end
                x = x + 1
            end
        end
        same(table.concat(wrong, " "), "", row[1] .. " " .. row[2])
    end
    same(#M.row(W.player(500, 10, FULL), W.door(500, 10, "N", "d_doors_01_41")), 0, "別的 MOD 的推拉門一扇一扇遮，不進整排")
    return W
end)

scenario("別的 MOD 的窗與空窗框：大小", function()
    local W = world("sp")
    local M, x = W.M, 10
    for shape, tiles in pairs({
        small = "more_walls_ddd_01_9 d_walls_interior_bathroom_01_9 somebody_elses_windows_01_3 "
            .. "en_newburbs_construction_tiles_01_framing_type1_5 " -- 這張和下面八張，圖和它寫的方向對不上
            .. "en_newburbs_interiors_03_5 en_newburbs_interiors_03_52 en_newburbs_interiors_03_69 en_newburbs_interiors_03_116 "
            .. "en_newburbs_interiors_04_5 en_newburbs_interiors_04_52 en_newburbs_interiors_04_69 en_newburbs_interiors_04_116",
        mid = "fixtures_windows_ddd_01_57 fixtures_windows_ddd_02_25 en_newburbs_windows_02_melo_1 en_newburbs_interiors_01_newset_53", -- 後兩張是同一種圓窗：有玻璃、空框
        tall = "fixtures_windows_ddd_02_1 fixtures_windows_ddd_02_9 walls_long_window_ddd_01_15 more_walls_ddd_01_29 pert_big-gym_01_17",
        full = "fixtures_windows_ddd_01_49 fixtures_windows_ddd_02_49",
        wideL = "fixtures_windows_ddd_01_2 walls_double_window_ddd_01_34 walls_double_window_ddd_01_10 fixtures_windows_ddd_01_33 fixtures_windows_ddd_01_37", -- 後兩張是同一扇窗：完好、打破
        wideR = "fixtures_windows_ddd_01_3 walls_double_window_ddd_01_35 walls_double_window_ddd_01_11",
        -- 靠天花板的橫條窗（有玻璃、空框）；原版閣樓的圓窗（空框、有玻璃）
        high = "en_newburbs_windows_03_melo_1 en_newburbs_interiors_04_newset_63 walls_exterior_house_05_31 walls_exterior_house_08_30 fixtures_windows_white_30",
    }) do
        local wrong = {}
        for tile in tiles:gmatch("%S+") do
            local o = W.frame(x, 10, "N", tile)
            if M.shapeOf(o) ~= shape or M.isLarge(o) ~= (shape ~= "small" and not shape:find("wide")) then wrong[#wrong + 1] = tile .. "=" .. M.shapeOf(o) end
            x = x + 1
        end
        same(table.concat(wrong, " "), "", shape)
    end
    return W
end)

-- 0.1.0 把這些門窗都當小的：付 1 份、窗記的是小窗、推拉門開著也貼得上
scenario("舊版貼在別的 MOD 門窗上的：門換成新的大小，窗維持原樣，都退當初付的 1 份", function()
    local W = world("sp")
    local M, x = W.M, 10
    local function old(t, s) return { MinidoracatCoverAny = { m = "card", n = 1, t = t, s = s } } end
    for _, case in ipairs({ { "d_doors_02_1", "swing" }, { "d_doors_01_41", "north" }, { "d_doors_01_43", "north", true }, { "industry_railroad_ddd_01_45", "north" } }) do
        local tile, group, open = table.unpack(case)
        local door, chr = W.door(x, 10, "N", tile, { open = open, sheet = true, md = old(x) }), W.player(x, 10)
        W.fire("LoadGridsquare", door.sq)
        W.tick()
        local slot = tonumber(door:getCurtainSprite().name:match("^MinidoracatCoverAny_" .. group .. "_(%d+)$"))
        if group == "swing" then check(slot and W.models[slot]:find("^Base%.MinidoracatCoverAnyLong_card[bc]?%d$"), tile .. "：換成蓋滿的模型")
        else check(slot and door:getCurtainSprite().art:find("^MinidoracatCoverAny_door_card[bc]?_"), tile .. (open and "（開著）" or "") .. "：換成推拉門的圖") end
        check(tear(chr, door) and not has(door), tile .. "：撕得下")
        same(count(chr, "Base.Mov_CardboardBox"), 1, tile .. "：退 1 個")
        x = x + 2
    end
    local w = W.window(x, 10, "N", "fixtures_windows_ddd_02_1")
    local c = IsoCurtain.new(nil, w.sq, CURTAIN .. "46", true)
    c:put(false)
    c.md = old(x, "small")
    w.sq.objs[#w.sq.objs + 1], w.sq.specials[#w.sq.specials + 1] = c, c
    W.fire("LoadGridsquare", w.sq)
    W.tick()
    c = w:HasCurtains()
    local n = tonumber(c.spr.name:match("^MinidoracatCoverAny_card[bc]?_(%d+)$"))
    same(n and M.SHAPES[math.floor(n / 16) + 1], "small", "窗：還是小窗的布")
    local chr = W.player(x, 10, { ["Base.Mov_CardboardBox"] = 1, ["Base.DuctTape"] = 1 })
    check(tear(chr, c), "窗：撕得下")
    same(count(chr, "Base.Mov_CardboardBox"), 2, "窗：退 1 個")
    check(M.hang(chr, w, "card"), "窗：重貼")
    same(count(chr, "Base.Mov_CardboardBox"), 0, "窗：重貼要 2 個")
    W.tick()
    n = tonumber(w:HasCurtains().spr.name:match("(%d+)$"))
    same(M.SHAPES[math.floor(n / 16) + 1], "tall", "窗：重貼後蓋滿")
    return W
end)

scenario("撕下來背不動：放在腳邊", function()
    local W = world("server")
    local M = W.M
    local w, chr = W.window(10, 10, "N", TALL), W.player(10, 10, FULL)
    M.hang(chr, w, "card")
    chr.x, chr.inv.room = 11.5, 3.9 -- 兩個紙箱 4 公斤
    check(tear(chr, w:HasCurtains()) and not has(w), "撕得下")
    same(count(chr, "Base.Mov_CardboardBox"), 7, "沒有塞進背包")
    same(ground(W.square(11, 10), "Base.Mov_CardboardBox"), 2, "兩個都在腳邊")
    same(W.sent["give Base.Mov_CardboardBox"], nil, "沒有跟大家說背包多了東西")
    chr.inv.room = 4
    M.hang(chr, w, "card")
    tear(chr, w:HasCurtains())
    same(count(chr, "Base.Mov_CardboardBox"), 7, "剛好背得動：收進背包")
    M.hang(chr, w, "news")
    chr.inv.room = -1
    check(M.canCarry(chr, w:HasCurtains()), "報紙沒有東西要拿：早就超重也撕得下")
    return W
end)

scenario("換圖出錯：材料照扣", function()
    local W = world("sp")
    local M = W.M
    M.look = function() error("look") end
    for name, o in pairs({ ["窗"] = W.window(10, 10, "N", TALL), ["門"] = W.door(10, 12, "N", GLASS) }) do
        local chr = W.player(10, o.sq.y, FULL)
        pcall(M.hang, chr, o, "bag")
        check(has(o), name .. "：布掛著")
        same(count(chr, "Base.Garbagebag"), 7, name .. "：扣 2 個垃圾袋")
        same(uses(chr), 11, name .. "：膠帶扣 1")
    end
    return W
end)

scenario("原版掛床單：有遮布就什麼都不做，空門上的舊記錄要清掉", function()
    local W = world("server")
    local M = W.M
    for mat, x in pairs({ card = 10, sheet = 20 }) do
        local w, inside, outside = W.window(x, 10, "N"), W.player(x, 10, FULL), W.player(x, 9, FULL)
        local late = ISAddSheetAction:new(outside, w) -- 兩個人從兩邊同時動手，我們的先完成
        check(M.hang(inside, w, mat), mat .. "：先從裡面貼上")
        local finished = late:complete()
        same(#W.square(x, 9).objs, 0, mat .. "：外面的人慢一步，不會再多一片床單")
        check(finished == true, mat .. "：動作算做完，他後面排的事照做")
        same(count(outside, "Base.Sheet"), 9, mat .. "：床單沒被收走")
    end
    local glass, first, second = W.door(16, 10, "N", GLASS), W.player(16, 10, FULL), W.player(16, 10, FULL)
    local late = ISAddSheetAction:new(second, glass)
    M.hang(first, glass, "card")
    check(late:complete() == true and M.coverOf(glass).m == "card", "門：慢一步的人動作算做完，門上還是紙箱")
    same(count(second, "Base.Sheet"), 9, "門：床單沒被收走")
    local w, inside, outside = W.window(30, 10, "N"), W.player(30, 10, FULL), W.player(30, 9, FULL)
    check(ISAddSheetAction:new(outside, w):complete() and has(w), "真床單先掛上")
    check(M.hang(inside, w, "card") == false and #w.sq.objs == 1, "我們慢一步：不會再多一片")
    same(count(inside, "Base.Mov_CardboardBox"), 9, "紙箱沒被收走")
    -- 拿掉 MOD 的期間把布拆了：布不在，記錄還留在門上
    local d, p = W.door(12, 10, "N", GLASS, { md = { MinidoracatCoverAny = { m = "card", n = 2, t = 1 } } }), W.player(12, 10, FULL)
    check(ISAddSheetAction:new(p, d):complete() and has(d), "空門掛得上真床單")
    check(M.coverOf(d) == nil and W.sent.modData == 2, "床單不會被認成以前的紙箱，也跟大家說了")
    ISRemoveSheetAction:new(p, d):complete()
    same(count(p, "Base.Sheet"), 9, "拆下來是床單")
    same(count(p, "Base.Mov_CardboardBox"), 9, "沒有多拿紙箱")
    ISAddSheetAction:new(p, W.door(14, 10, "N", GLASS)):complete()
    same(W.sent.modData, 2, "沒有舊記錄的門：不用多說")
    return W
end)

scenario("睡覺時窗被打破：掉哪一片就退哪一片", function()
    local W = world("sp")
    local M = W.M
    local function night(w) w.broken = true; if has(w) then w:removeSheet(nil) end W.tick(200) end
    local inner, outer = W.window(10, 10, "N", TALL), W.window(20, 10, "N", TALL)
    M.hang(W.player(10, 10, FULL), inner, "card")
    M.hang(W.player(20, 9, FULL), outer, "card")
    W.tick()
    night(inner)
    night(outer)
    check(not has(inner), "貼在裡面：跟著掉")
    same(ground(inner.sq, "Base.Mov_CardboardBox"), 2, "貼在裡面：地上退 2 個紙箱")
    same(ground(inner.sq, "Base.Sheet"), 0, "貼在裡面：沒有掉床單")
    check(has(outer), "貼在外面：原版只找室內那格，留著")
    -- 同一格有兩扇窗：原版拿掉那格的第一片，不一定是破的那扇
    local north, west, p = W.window(30, 10, "N"), W.window(30, 10, "W"), W.player(30, 10, FULL)
    M.hang(p, north, "card")
    M.hang(p, west, "bag")
    W.tick()
    night(west)
    check(not has(north) and has(west), "同一格兩扇：原版拿掉第一片")
    same(ground(north.sq, "Base.Mov_CardboardBox"), 1, "退的是掉下來那一片的紙箱")
    same(ground(north.sq, "Base.Garbagebag"), 0, "還掛著的不退")
    return W
end)

scenario("東、南兩側與空窗框", function()
    local W = world("sp")
    local M = W.M
    local w = W.window(10, 10, "N", TALL)
    local chr = W.player(10, 9, FULL) -- 站在窗的北邊：遮布掛在隔壁那格的南側
    W.board(10, 10, "N")
    check(M.hang(chr, w, "bag"), "從另一側貼")
    local c = w:HasCurtains()
    check(c.sq == W.square(10, 9) and tonumber(c.spr.name:match("(%d+)$")) % 4 == 3, "掛在隔壁格的南側")
    check(M.openingOf(c) == w, "找得回那扇窗")
    W.tick(200)
    check(has(w), "一直都在")
    local inner = W.window(20, 10, "W")
    W.board(20, 10, "W")
    M.hang(W.player(20, 10, FULL), inner, "card")
    same(inner:HasCurtains():getObjectIndex(), 2, "同一格：排在窗和木板後面")
    for name, f in pairs({ ["地圖的空窗框"] = W.frame(30, 10, "W"), ["自己蓋的空窗框"] = W.built(40, 10, "W") }) do
        local p = W.player(f.sq.x, 10, FULL)
        check(M.hang(p, f, "tarp") and has(f), name .. "貼得上")
        W.tick(100)
        check(has(f), name .. "一直都在")
        check(tear(p, f:HasCurtains()) and not has(f), name .. "撕得下")
        same(count(p, "Base.Tarp"), 9, name .. "退回篷布")
    end
    local frame, glass = W.frame(50, 10, "N"), W.window(50, 10, "N")
    check(not M.canHang(W.player(50, 10, FULL), frame, nil), "窗框上有窗：不算空窗框")
    check(M.openingAt(frame.sq, true) == glass, "窗框上有窗：由窗來遮")
    glass = W.window(52, 10, "N"); W.frame(52, 10, "N")
    check(M.openingAt(glass.sq, true) == glass, "窗框排在窗後面：還是由窗來遮")
    return W
end)

scenario("沒了支撐：破窗掉報紙、窗框沒了退料、隔壁沒載入不誤判", function()
    local W = world("sp")
    local M = W.M
    local a, b, c, d = W.window(10, 10, "N"), W.window(12, 10, "N"), W.window(14, 10, "N"), W.window(16, 10, "N")
    M.hang(W.player(10, 10, FULL), a, "news")
    M.hang(W.player(12, 10, FULL), b, "bag")
    M.hang(W.player(14, 10, FULL), c, "card")
    M.hang(W.player(16, 9, FULL), d, "card")
    W.tick(60)
    check(has(a) and has(b) and has(c) and has(d), "好好的都不掉")
    a.broken, b.broken = true, true
    W.tick(60)
    check(not has(a), "破窗的報紙掉了")
    same(#a.sq.items, 0, "報紙不留在地上")
    check(has(b), "破窗的垃圾袋還在")
    W.unloaded = { ["16,10,0"] = true }
    W.tick(200)
    W.unloaded = nil
    check(has(d), "隔壁沒載入：不當成窗沒了")
    local kept = c:HasCurtains()
    table.remove(c.sq.objs, 1) -- 換玻璃的瞬間：拿掉再裝回去。剩 3 片，每個 tick 看 1 片，剛好看過一輪
    W.tick(3)
    table.insert(c.sq.objs, 1, c)
    W.tick(100)
    check(c:HasCurtains() == kept, "換玻璃的瞬間不掉")
    table.remove(c.sq.objs, 1)
    W.tick(200)
    same(#c.sq.objs, 0, "窗整個沒了，遮布跟著掉")
    same(ground(c.sq, "Base.Mov_CardboardBox"), 1, "地上退一個紙箱")
    same(ground(c.sq, "Base.Sheet"), 0, "沒有掉床單")
    return W
end)

scenario("伺服器讀檔後照樣檢查支撐", function()
    local W = world("server")
    local w = W.window(10, 10, "N")
    local c = IsoCurtain.new(nil, w.sq, CURTAIN .. "46", true)
    c.md = { MinidoracatCoverAny = { m = "card", n = 1, s = "small" } }
    w.sq:AddSpecialObject(c, -1)
    W.fire("LoadGridsquare", w.sq)
    W.tick(50)
    check(has(w), "窗還在：遮布不掉")
    table.remove(w.sq.objs, 1)
    W.tick(50)
    same(ground(w.sq, "Base.Mov_CardboardBox"), 1, "窗沒了：掉下來退一個紙箱")
    return W
end)

scenario("被打壞、拆掉", function()
    local W = world("sp")
    local M = W.M
    local function broken(label, x, sprite, mat, item, n, how)
        local d = W.door(x, 10, "N", sprite)
        d.sq:AddWorldInventoryItem("Base.Sheet") -- 地上原本就有一張別人的床單
        check(M.hang(W.player(x, 10, FULL), d, mat), label .. "：掛上")
        W.tick()
        how(d)
        W.tick()
        same(ground(d.sq, item), n + (item == "Base.Sheet" and 1 or 0), label .. "：地上退 " .. n)
        same(ground(d.sq, "Base.Sheet"), 1 + (item == "Base.Sheet" and n or 0), label .. "：地上原本的床單還在，也沒有多")
    end
    local function smash(d) d:destroy() end
    broken("殭屍打壞玻璃門", 10, GLASS, "bag", "Base.Garbagebag", 2, smash)
    broken("打壞掛床單的門", 12, GLASS, "sheet", "Base.Sheet", 1, smash)
    broken("打壞貼報紙的門", 14, GLASS, "news", "Base.Newspaper", 0, smash)
    broken("打壞掛生化警示篷布的門", 24, GLASS, "tarpbio", "Base.MinidoracatCoverAny_BioTarp", 1, smash)
    W.twice = true
    broken("車庫門（事件發兩次）", 16, "walls_garage_02_51", "card", "Base.Mov_CardboardBox", 2, smash)
    W.twice = nil
    broken("燒掉", 18, GLASS, "bag", "Base.Garbagebag", 0, function(d) W.burn(d.sq) end)
    broken("大錘拆門", 20, GLASS, "tarp", "Base.Tarp", 1, function(d) ISDestroyStuffAction:new(W.chr, d):complete() end)
    W.square(22, 10).burnt = true
    broken("老早燒過的房子", 22, GLASS, "bag", "Base.Garbagebag", 2, smash)
    local function sledge(label, x, from, target, wall)
        local w = W.window(x, 10, "N", TALL)
        w.sq:AddWorldInventoryItem("Base.Sheet")
        M.hang(W.player(x, from, FULL), w, "card")
        W.tick()
        local action = ISDestroyStuffAction:new(W.chr, target == "curtain" and w:HasCurtains() or w)
        action.wall = wall
        W.twice = wall
        action:complete()
        W.twice = nil
        W.tick()
        check(not has(w), label .. "：遮布沒了")
        same(ground(W.square(x, 10), "Base.Mov_CardboardBox") + ground(W.square(x, 9), "Base.Mov_CardboardBox"), 2, label .. "：退 2 個紙箱")
        same(ground(W.square(x, 10), "Base.Sheet") + ground(W.square(x, 9), "Base.Sheet"), 1, label .. "：床單沒有多也沒有少")
    end
    sledge("大錘拆窗", 30, 10, "window")
    sledge("大錘拆窗，遮布在另一側", 32, 9, "window")
    sledge("大錘拆遮布", 34, 10, "curtain")
    sledge("大錘拆牆", 36, 10, "window", true)
    local plain = W.window(40, 10, "N")
    plain.sq:AddSpecialObject(IsoCurtain.new(nil, plain.sq, CURTAIN .. "22", true), -1)
    ISDestroyStuffAction:new(W.chr, plain):complete()
    W.tick()
    same(ground(plain.sq, "Base.Sheet"), 1, "拆掛原版床單的窗：照原版掉一張床單")
    return W
end)

scenario("燒掉的不退", function()
    local W = world("sp")
    local M = W.M
    local function none(sq, label) same(#sq.items, 0, label) end
    local gate = {}
    for i = 1, 4 do
        gate[i] = W.door(9 + i, 10, "N", "walls_garage_02_" .. (i == 1 and 51 or i == 4 and 53 or 52))
        M.hang(W.player(9 + i, 10, FULL), gate[i], "card")
    end
    W.tick()
    W.burn(gate[2].sq)
    W.tick()
    for i = 1, 4 do none(gate[i].sq, "車庫門燒一片，第 " .. i .. " 片不退") end
    -- 窗在室外那格、遮布在室內那格
    local far = W.window(20, 10, "N")
    far.sq.outside = true
    M.hang(W.player(20, 9, FULL), far, "card")
    W.tick()
    W.burn(far.sq)
    W.tick(100)
    check(not has(far), "窗那格燒起來，隔壁格的遮布一起沒了")
    none(W.square(20, 9), "隔壁格的遮布也不退")
    -- 玩家蓋的空窗框會整個燒掉，掛在另一側的布沒燒到、只是沒了支撐：自己掉、撕下、大錘拆，誰先做完都拿回一樣多
    for x, how in pairs({ [30] = "自己掉", [32] = "馬上撕", [34] = "馬上用大錘拆", [36] = "巡查過一次之後焦黑被清掉" }) do
        local built, p, label = W.built(x, 10, "N"), W.player(x, 9, FULL), "玩家蓋的框燒光，外側的布" .. how
        M.hang(p, built, "card")
        W.tick(100)
        local cloth = built:HasCurtains()
        W.burn(built.sq)
        if x == 32 then tear(p, cloth) end
        if x == 34 then ISDestroyStuffAction:new(W.chr, cloth):complete() end
        W.tick()
        if x == 36 then built.sq.burnt = false end
        W.tick(100)
        same(#W.square(x, 9).objs, 0, label .. "：布沒了")
        same(count(p, "Base.Mov_CardboardBox") + ground(W.square(x, 9), "Base.Mov_CardboardBox"), 9, label .. "：紙箱一個不少")
        same(ground(W.square(x, 9), "Base.Sheet"), 0, label .. "：沒有床單")
    end
    -- 火被撲滅也會留下焦黑（IsoGridSquare.java:8997-9002），布還好好的：之後被拆掉照退
    for x, y in pairs({ [110] = 9, [112] = 10 }) do
        local o, label = W.frame(x, 10, "N"), (y == 9 and "布" or "窗框") .. "那格的火被撲滅"
        M.hang(W.player(x, 9, FULL), o, "bag")
        W.tick(100)
        W.square(x, y).burnt = true
        W.tick(100)
        check(has(o), label .. "：布還在")
        ISDestroyStuffAction:new(W.chr, o:HasCurtains()):complete()
        W.tick()
        same(ground(W.square(x, 9), "Base.Garbagebag"), 1, label .. "：之後用大錘拆，照退")
    end
    -- 地圖上的窗洞燒焦了還在（IsoGridSquare.java:6352-6353），掛在外側的布引擎不會拿掉，同原版床單：留著，撕得下來。
    -- 不管那格以前焦過沒有、焦黑有沒有被人往那格放東西清掉（:5774）
    local chr
    local function hole(label, x, before)
        local o = W.frame(x, 10, "N")
        chr = W.player(x, 9, FULL)
        if before then o.sq.burnt = true end
        M.hang(chr, o, "bag")
        W.tick(100)
        if before then o.sq.burnt = false end
        W.burn(o.sq)
        W.tick(100)
        check(has(o), label .. "：外側的遮布留著")
        check(tear(chr, o:HasCurtains()) and count(chr, "Base.Garbagebag") == 9, label .. "：撕得下來，拿得回材料")
    end
    hole("窗框燒焦", 40)
    hole("以前就焦的窗框，焦黑剛被清掉馬上又燒", 100, true)
    local gone, wall = W.window(45, 10, "N"), W.frame(45, 10, "N")
    M.hang(W.player(45, 9, FULL), gone, "bag")
    W.tick(100)
    W.burn(gone.sq)
    W.tick(100)
    check(has(wall), "窗燒掉、牆上的洞還在：外側的遮布留著")
    -- 老早燒過的房子
    W.square(50, 10).burnt, W.square(50, 9).burnt = true, true
    local ruin = W.window(50, 10, "N")
    chr = W.player(50, 9, FULL)
    M.hang(chr, ruin, "bag")
    W.tick(100)
    check(has(ruin) and tear(chr, ruin:HasCurtains()), "老早燒過的房子：貼得住，也撕得下")
    same(count(chr, "Base.Garbagebag"), 9, "老早燒過的房子：照樣退")
    -- 窗框焦了、布沒燒到，之後被大錘拆掉：照退。那格早就焦了，不能當成這次燒掉的
    local hit = W.frame(60, 10, "N")
    M.hang(W.player(60, 9, FULL), hit, "bag")
    W.tick(100)
    W.burn(hit.sq)
    ISDestroyStuffAction:new(W.chr, hit:HasCurtains()):complete()
    W.tick()
    check(not has(hit), "焦掉的窗框上的布用大錘拆：拆得掉")
    same(ground(W.square(60, 9), "Base.Garbagebag"), 1, "焦掉的窗框上的布用大錘拆：退一個垃圾袋")
    same(ground(W.square(60, 9), "Base.Sheet"), 0, "焦掉的窗框上的布用大錘拆：沒有床單")
    -- 只燒到遮布自己那格，開口那格沒事
    local beside = W.frame(90, 10, "N")
    M.hang(W.player(90, 9, FULL), beside, "bag")
    W.tick(100)
    W.burn(W.square(90, 9))
    W.tick(100)
    check(not has(beside), "只燒到遮布那格：遮布沒了")
    none(W.square(90, 9), "只燒到遮布那格：不退")
    -- 老早燒過的那格，掛上去之後焦黑會被引擎清掉；這次又燒，要認得出來
    W.square(80, 10).burnt = true
    local again = W.frame(80, 10, "N")
    M.hang(W.player(80, 10, FULL), again, "bag")
    W.tick(100)
    check(has(again), "掛布那格老早燒過：先貼得住")
    W.burn(again.sq)
    W.tick(100)
    check(not has(again), "掛布那格老早燒過，又燒一次：遮布沒了")
    none(again.sq, "掛布那格老早燒過，又燒一次：不退")
    return W
end)

scenario("兩個人同時撕", function()
    local W = world("server")
    local M = W.M
    local w, d = W.window(10, 10, "N"), W.door(12, 10, "N", GLASS)
    local a, b = W.player(10, 10, FULL), W.player(10, 10, FULL)
    M.hang(a, w, "card")
    local c = w:HasCurtains()
    check(not c.open and W.sent.curtain == 1, "伺服器：先關好再送出去")
    check(tear(a, c) == true and tear(b, c) == false, "窗：只有第一個人撕得到")
    same(count(b, "Base.Mov_CardboardBox"), 9, "窗：第二個人沒拿到紙箱")
    same(count(b, "Base.Sheet"), 9, "窗：第二個人沒拿到床單")
    a.x, b.x = 12.5, 12.5
    M.hang(a, d, "bag")
    same(W.sent.modData, 1, "門：材料先送給大家")
    check(tear(a, d), "門：第一個人撕下")
    tear(b, d)
    same(count(b, "Base.Garbagebag") + count(b, "Base.Sheet"), 18, "門：第二個人什麼都沒拿到")
    same(W.sent["take Base.Garbagebag"], 2, "扣掉的 2 個垃圾袋有同步")
    same(W.sent["give Base.Garbagebag"], 2, "退回的 2 個垃圾袋有同步")
    M.hang(a, w, "card")
    b.x = 14.5 -- 窗在 10.5
    local sent = W.sent.recalc
    check(tear(b, w:HasCurtains()) == false and has(w), "離窗 4 格的人撕不到")
    same(count(b, "Base.Mov_CardboardBox"), 9, "撕不到就沒拿到紙箱")
    same(W.sent.recalc, sent, "撕不到就什麼都沒動")
    return W
end)

scenario("開始撕之後，布被別人換成另一片", function()
    local W = world("server")
    local M = W.M
    W.sameMs = true -- 全部在同一毫秒貼上，也要分得出是哪一片
    local d = W.door(10, 10, "N", GLASS)
    local a, b = W.player(10, 10, FULL), W.player(10, 10, FULL)
    local hangs = {
        ["紙箱"] = function() M.hang(a, d, "card") end,
        ["垃圾袋"] = function() M.hang(a, d, "bag") end,
        ["原版床單"] = function() d:addSheet(a) end,
    }
    for _, case in ipairs({ { "紙箱", "垃圾袋" }, { "紙箱", "紙箱" }, { "紙箱", "原版床單" }, { "原版床單", "紙箱" } }) do
        local label = case[1] .. "換成" .. case[2]
        hangs[case[1]]()
        local slow = tearing(b, d)
        tear(a, d)
        check(not has(d), label .. "：先撕掉")
        hangs[case[2]]()
        local before = #b.inv.list
        check(slow:complete() == false and has(d), label .. "：慢一步的人拆不到新的")
        same(#b.inv.list, before, label .. "：慢一步的人什麼都沒拿到")
        check(tear(a, d) and not has(d), label .. "：重新撕就撕得下")
    end
    -- 送到的時候門剛好空著，之後別人掛上原版床單
    local late = ISMinidoracatCoverAnyTearAction:new(b, d, 1)
    d:addSheet(a)
    check(late:complete() == false and has(d), "送到時門是空的：之後掛上的床單拆不到")
    -- 同一格有兩片，第一片先被別人撕掉：送來的物件編號指到第二片
    a.x, b.x = 20.5, 20.5
    local north, west = W.window(20, 10, "N"), W.window(20, 10, "W")
    M.hang(a, north, "card")
    M.hang(a, west, "bag")
    local other, t = west:HasCurtains(), M.coverOf(north:HasCurtains()).t
    tear(a, north:HasCurtains())
    local before = #b.inv.list
    check(ISMinidoracatCoverAnyTearAction:new(b, other, t):complete() == false and has(west), "編號指到同一格的另一片：不拆")
    check(ISRemoveSheetAction:new(b, other):complete() == false and has(west), "用原版的拆窗簾拆遮布：不給拆")
    same(#b.inv.list, before, "兩次都沒拿到東西")
    return W
end)

scenario("改過的客戶端、送到時物件已經變了", function()
    local W = world("server", { LargeCost = 5 })
    local M = W.M
    local chr = W.player(10, 10, FULL)
    local function boxes() return count(chr, "Base.Mov_CardboardBox") end
    local w = W.window(10, 10, "N")
    -- 份數與尺寸被亂改：退的不會比現在的設定裡最貴的份數多，也不會是小數或負的
    for _, case in ipairs({ { "99", 99, 5 }, { "1.5", 1.5, 1 }, { "0.5", 0.5, 0 }, { "-1", -1, 0 }, { "NaN", 0 / 0, 0 }, { "字串", "9", 0 } }) do
        M.hang(chr, w, "card")
        local d = w:HasCurtains():getModData().MinidoracatCoverAny
        d.n, d.s = case[2], "high"
        local before = boxes()
        check(tear(chr, w:HasCurtains()), "份數改成 " .. case[1] .. "：撕得下")
        same(boxes(), before + case[3], "份數改成 " .. case[1] .. "：退 " .. case[3] .. " 份")
        chr.inv:AddItem("Base.Mov_CardboardBox")
    end
    local tall, by = W.window(18, 10, "N", TALL), W.player(18, 10, FULL)
    M.hang(by, tall, "card")
    local record = tall:HasCurtains():getModData().MinidoracatCoverAny
    record.n = 2.7
    same(M.refund(tall:HasCurtains()), 2, "份數改成 2.7：只算 2 份")
    -- 記錄寫在別種物件上
    local fake = W.board(20, 10, "N")
    fake.md = { MinidoracatCoverAny = { m = "card", n = 5, s = "high" } }
    fake.sq:transmitRemoveItemFromSquare(fake)
    W.tick()
    same(#fake.sq.items, 0, "寫在木板上的記錄不掉東西")
    -- 把遮布當家具搬走、拆解
    M.hang(chr, w, "card")
    local cover, before = w:HasCurtains(), #chr.inv.list
    ISMoveableSpriteProps:pickUpMoveableInternal(chr, cover.sq, cover, nil, "x", true, false)
    same(ISMoveableSpriteProps:scrapObjectInternal(chr, {}, cover.sq, cover, nil, 0, "x"), 0, "遮布不能當家具拆解")
    check(has(w) and #chr.inv.list == before, "遮布不能當家具搬走")
    local plain = W.window(12, 10, "N")
    plain.sq:AddSpecialObject(IsoCurtain.new(nil, plain.sq, CURTAIN .. "46", true), -1)
    check(ISMoveableSpriteProps:pickUpMoveableInternal(chr, plain.sq, plain:HasCurtains(), nil, "x", true, false) and not has(plain), "原版窗簾照樣搬得走")
    M.hang(chr, W.door(11, 10, "N", GLASS), "tarp")
    same(ISMoveableSpriteProps:scrapObjectInternal(chr, {}, W.square(11, 10), W.square(11, 10).objs[1], nil, 0, "x"), 1, "貼了遮布的門照樣能拆解")
    W.tick()
    same(ground(W.square(11, 10), "Base.Tarp"), 1, "拆解門：篷布掉在地上")
    -- 物件編號變了
    local north, west = W.window(14, 10, "N"), W.window(14, 10, "W")
    local near = W.player(14, 10, FULL)
    local action = ISMinidoracatCoverAnyAction:new(near, north, "bag", true)
    action.item = west
    check(action:complete() == false and not has(west), "指到同一格的另一面：取消")
    action.item = north
    check(action:complete() and has(north), "指對了就貼上")
    check(ISMinidoracatCoverAnyAction:new(near, nil, "bag", true):complete() == false, "要貼的東西已經不在：取消")
    local lone = IsoCurtain.new(nil, W.square(22, 10), CURTAIN .. "46", true)
    lone.sq:AddSpecialObject(lone, -1)
    check(ISMinidoracatCoverAnyAction:new(near, lone, "bag", true):complete() == false, "指到一片窗已經不在的原版窗簾：取消")
    before = #near.inv.list
    ISRemoveSheetAction:new(near, nil):complete()
    same(#near.inv.list, before, "要撕的東西已經不在：什麼都不給")
    -- 引擎沒有把床單塞進來：不能把別的東西當成床單收走
    local door = W.door(16, 10, "N", GLASS)
    M.hang(near, door, "bag")
    door.removeSheet = function(self) self.sheet = false end
    near.inv:AddItem("Base.Sheet")
    before = count(near, "Base.Sheet")
    tear(near, door)
    same(count(near, "Base.Sheet"), before, "自己的床單沒有被收走")
    return W
end)

scenario("長相：窗換成對應的圖，內容不變", function()
    local W = world("sp")
    local M = W.M
    local w = W.window(10, 10, "W", TALL)
    local chr = W.player(10, 10, FULL)
    M.hang(chr, w, "card")
    local plain = w:HasCurtains()
    same(plain.spr.name, CURTAIN .. "40", "先掛的是原版窗簾")
    W.tick()
    local c = w:HasCurtains()
    check(c ~= plain and c.spr.name:find("^MinidoracatCoverAny_card[bc]?_"), "下一個 tick 換成紙箱")
    local n, shape = tonumber(c.spr.name:match("(%d+)$")), M.shapeOf(w)
    same(M.SHAPES[math.floor(n / 16) + 1], shape, "尺寸對")
    same(n % 8, 0, "方向與開合對")
    same(c.spr.id, plain.spr.id, "存檔時報的是原版編號")
    same(W.byId[c.spr.id].name, CURTAIN .. "40", "用編號查回來是原版窗簾")
    check(c:getObjectIndex() >= 0 and c.sq.specials[2] == c, "兩份清單都換了")
    c:put(true)
    W.fire("LoadGridsquare", w.sq)
    W.tick(3)
    check(w:HasCurtains() == c, "已經換過的不再換")
    -- 讀檔：物件只剩原版圖與 modData
    local back = IsoCurtain.new(nil, w.sq, CURTAIN .. "44", false)
    back.md = c.md
    c.sq.objs[c:getObjectIndex() + 1], c.sq.specials[2] = back, back
    W.fire("LoadGridsquare", w.sq)
    W.tick()
    c = w:HasCurtains()
    check(c.open and c.spr.name:find("^MinidoracatCoverAny_card[bc]?_"), "讀檔後換回來，掀開的還是掀開")
    w.broken = true
    table.remove(w.sq.objs, 1)
    W.tick(200)
    check(not has(w), "讀檔後仍然會檢查支撐")
    local v = {}
    for x = 20, 21 do
        local o = W.window(x, 10, "N")
        M.hang(W.player(x, 10, FULL), o, "news")
        W.tick()
        v[#v + 1] = lookOf(o:HasCurtains().spr.name)
    end
    check(v[1] ~= v[2], "隔壁兩扇花樣不同")
    return W
end)

scenario("長相：門的槽位", function()
    local W = world("sp")
    local M = W.M
    local d, half, slide, gate = W.door(10, 10, "N", GLASS), W.door(12, 10, "W", "fixtures_doors_01_1"), W.door(14, 10, "W", "fixtures_doors_01_116"), W.door(16, 10, "N", "walls_garage_02_51")
    for _, o in ipairs({ d, half, slide, gate }) do W.fire("LoadGridsquare", o.sq) end
    local chr = W.player(10, 10, FULL)
    M.hang(chr, d, "bag")
    check(d:getCurtainSprite().name:find("^MinidoracatCoverAny_swing_"), "鎖到自己的槽位")
    same(W.sprite(CURTAIN .. "16").name, CURTAIN .. "16", "原版名字有還原")
    local n = tonumber(d:getCurtainSprite().name:match("(%d+)$"))
    check(W.models[n]:find("^Base%.MinidoracatCoverAnyLong_bag%d$"), "玻璃門用長的模型：" .. W.models[n])
    check(W.models[n + 4]:find("^Base%.MinidoracatCoverAnyLongFolded_bag%d$"), "掀開用折下的模型")
    check(d:getCurtainSprite().art:find("^MinidoracatCoverAny_bag_%d"), "選單拿得到圖示")
    tear(chr, d)
    M.hang(chr, d, "card")
    W.tick()
    check(W.models[n]:find("_card"), "換材料：同一個槽位換內容")
    tear(chr, d)
    d:addSheet(chr)
    W.tick()
    check(W.models[n]:find("^Base%.MinidoracatCoverAnyLong_fit%d$") and W.models[n + 4]:find("^Base%.MinidoracatCoverAnyLongFolded_fit%d$"), "改掛原版床單：畫成整片門的大小")
    M.hang(W.player(12, 10, FULL), half, "news")
    n = tonumber(half:getCurtainSprite().name:match("(%d+)$"))
    check(W.models[n]:find("^Base%.MinidoracatCoverAnyHalf_news[bc]?%d$"), "半玻璃門用短的模型")
    M.hang(W.player(14, 10, FULL), slide, "tarp")
    local g, v = 1, (14 + 10) % 2
    same(slide:getCurtainSprite().art, "MinidoracatCoverAny_door_tarp_" .. ((g * 2 + v) * 8), "西向推拉門的圖")
    M.hang(W.player(16, 10, FULL), gate, "sheet")
    g, v = 2, (16 + 10) % 2
    same(gate:getCurtainSprite().art, "MinidoracatCoverAny_door_sheet_" .. ((g * 2 + v) * 8 + 2), "北向車庫門的圖")
    -- 圖包那一頁還在讀就畫，引擎會畫成紅白格子
    local late = W.door(22, 10, "N", "walls_garage_02_51")
    W.fire("LoadGridsquare", late.sq)
    W.slow = ""
    M.hang(W.player(22, 10, FULL), late, "bag")
    W.tick(3)
    check(late:getCurtainSprite().art == "MinidoracatCoverAny_blank" and inPack("MinidoracatCoverAny_blank"), "圖還在讀：先空著，不閃原版的小床單")
    W.slow = nil
    W.tick()
    check(late:getCurtainSprite().art:find("^MinidoracatCoverAny_door_bag_"), "讀好就換")
    tear(W.player(22, 10, FULL), late)
    W.slow = "door_tarp"
    M.hang(W.player(22, 10, FULL), late, "tarp")
    W.tick()
    local drawn = W.sent.redraw
    W.tick(3)
    check(late:getCurtainSprite().art == "MinidoracatCoverAny_blank" and W.sent.redraw == drawn, "同一扇門換貼還沒讀過的材料：也先空著，不停在上一種；等的時候不重畫")
    W.slow = nil
    W.tick()
    check(late:getCurtainSprite().art:find("^MinidoracatCoverAny_door_tarp_") and W.sent.redraw > drawn, "讀好就換")
    M.lift(late, 1)
    check(late:getCurtainSprite().art:find("^MinidoracatCoverAny_door_tarp_%d+_1$"), "窺視：撥開的那張")
    tear(W.player(22, 10, FULL), late)
    W.slow = "door_news"
    M.hang(W.player(22, 10, FULL), late, "news")
    W.tick()
    drawn = W.sent.redraw
    W.tick(3)
    check(late:getCurtainSprite().art == "MinidoracatCoverAny_blank" and W.sent.redraw == drawn, "還在撥開就換成有好幾款的報紙，圖還沒讀：一樣先空著")
    W.slow = nil
    W.tick()
    check(late:getCurtainSprite().art:find("^MinidoracatCoverAny_door_news[bc]?_%d+_1$"), "讀好就換，還是撥開的")
    M.lift(late, nil)
    check(late:getCurtainSprite().art:find("^MinidoracatCoverAny_door_news[bc]?_%d+$"), "看完蓋回去")
    -- 原版的門先掛原版床單，走進來時也要先鎖好
    local old = W.door(18, 10, "N", GLASS, { sheet = true })
    W.fire("LoadGridsquare", old.sq)
    check(old:getCurtainSprite().name:find("^MinidoracatCoverAny_swing_"), "原本掛床單的門也鎖到槽位")
    -- 超過 64 扇
    local doors = {}
    for i = 1, 70 do
        doors[i] = W.door(100 + i, 50, "N", GLASS, { sheet = true })
        W.fire("LoadGridsquare", doors[i].sq)
    end
    W.tick()
    check(doors[70]:getCurtainSprite().name:find("^fixtures"), "槽位用完：顯示原版床單")
    check(M.hang(W.player(170, 50, FULL), W.door(171, 50, "N", GLASS), "bag"), "槽位用完：功能照常")
    for i = 1, 70 do doors[i].sq.gone = true end
    W.tick(2)
    local fresh = W.door(200, 50, "N", GLASS, { sheet = true })
    W.fire("LoadGridsquare", fresh.sq)
    check(fresh:getCurtainSprite().name:find("^MinidoracatCoverAny_swing_"), "走遠之後槽位收回來用")
    return W
end)

scenario("長相：附近同一類的門貼過超過 64 扇", function()
    local W = world("sp")
    local M = W.M
    local doors, chrs = {}, {}
    local function cover(i, mat) M.hang(chrs[i], doors[i], mat) W.tick() end
    local function uncover(i) tear(chrs[i], doors[i]) W.tick() end
    local function slot(i) return tonumber(doors[i]:getCurtainSprite().name:match("^MinidoracatCoverAny_swing_(%d+)$")) end
    local function look(i) return slot(i) and W.models[slot(i)]:match("_(%a-)[bc]?%d$") end
    for i = 1, 69 do doors[i], chrs[i] = W.door(100 + i, 50, "N", GLASS), W.player(100 + i, 50, FULL) end
    -- 早就被原版圖鎖住的門：換不了圖，也不占槽位
    doors[69].lock = {}
    for i = 0, 7 do doors[69].lock[i] = W.sprite(CURTAIN .. (16 + i)) end
    cover(69, "bag")
    for i = 1, 64 do cover(i, "news") uncover(i) end
    cover(65, "bag")
    check(has(doors[65]) and slot(65) == nil, "第 65 扇：照樣遮得住，看起來是原版床單")
    cover(64, "tarp")
    same(look(64), "tarp", "貼過的門再貼別的：換得了")
    -- 走遠的門當下就讓出槽位，不用等下一個 tick
    doors[1].sq.gone = true
    M.hang(chrs[66], doors[66], "card")
    same(look(66), "card", "有門走遠了：下一扇新的馬上用得到")
    W.tick()
    cover(67, "bag")
    check(slot(67) == nil and look(66) == "card", "槽位給了別扇，清掉走遠的門時不會又放出來")
    doors[2].sq.gone = true
    W.tick()
    cover(68, "sheet")
    check(look(68) == "sheet" and slot(68) ~= slot(66), "再走遠一扇：又有一個能用")
    return W
end)

for _, side in ipairs({ "N", "W" }) do
    scenario("長相：推拉門貼超過 64 扇（" .. side .. "）", function()
        local W = world("sp")
        local M = W.M
        local doors, chrs, wrong = {}, {}, {}
        local tiles = side == "N" and { "fixtures_doors_01_117", "d_doors_01_41", "industry_railroad_ddd_01_53" } or { "fixtures_doors_01_116", "d_doors_01_40", "industry_railroad_ddd_01_52" }
        for i = 1, 65 do -- 原版的和別的 MOD 的共用同一組槽位
            doors[i], chrs[i] = W.door(100 + i * 2, 50, side, tiles[i % 3 + 1]), W.player(100 + i * 2, 50, FULL)
            M.hang(chrs[i], doors[i], i % 2 == 0 and "news" or "bag")
            W.tick()
        end
        for i = 1, 64 do
            local group, n = doors[i]:getCurtainSprite().name:match("^(.*_)(%d+)$")
            for k = 0, 7 do -- 門打開時引擎改畫另一個方向的那張（IsoDoor.java:303-477），那張在圖包裡要沒有圖，布才會跟門片一起不見
                local art = W.sprite(group .. (n - n % 8 + k)).art
                local shut = (k % 4 >= 2) == (side == "N")
                if not art:find("^MinidoracatCoverAny_door_" .. (i % 2 == 0 and "news[bc]?" or "bag") .. "_") or inPack(art) ~= shut then wrong[#wrong + 1] = i .. ":" .. k end
            end
        end
        same(table.concat(wrong, " "), "", "前 64 扇各自是自己的材料，關著有圖、打開沒有圖")
        check(doors[65]:getCurtainSprite().name:find("^fixtures") and has(doors[65]), "第 65 扇：照樣遮得住，看起來是原版床單")
        check(tear(chrs[65], doors[65]), "第 65 扇：撕得下")
        same(count(chrs[65], "Base.Garbagebag"), 9, "第 65 扇：垃圾袋全拿回來")
        -- 別的 MOD 的推拉門掛得了真的床單，樣子要和沒裝 MOD 一樣
        doors[1].sq.gone = true
        W.tick()
        local real = W.door(400, 50, side, tiles[2], { sheet = true })
        W.fire("LoadGridsquare", real.sq)
        local slot = tonumber(real:getCurtainSprite().name:match("^MinidoracatCoverAny_" .. (side == "N" and "north" or "west") .. "_(%d+)$"))
        for i = 0, 7 do if not slot or W.sprite("MinidoracatCoverAny_" .. (side == "N" and "north" or "west") .. "_" .. (slot - slot % 8 + i)).art ~= CURTAIN .. (16 + i) then wrong[#wrong + 1] = i end end
        same(table.concat(wrong, " "), "", "真的床單：8 張都是原版的圖")
        return W
    end)
end

scenario("圖包裡每一張都在", function()
    local W = world("sp")
    local wrong, n = {}, 0
    local function want(name, there)
        local found = inPack(name)
        if found then n = n + 1 end
        if found ~= there then wrong[#wrong + 1] = name end
    end
    for i = 0, #W.M.SHAPES * 16 - 1 do want("MinidoracatCoverAny_fit_" .. i, true) end
    for _, mat in ipairs(PICTURES) do
        for i = 0, #W.M.SHAPES * 16 - 1 do
            want("MinidoracatCoverAny_" .. mat .. "_" .. i, true)
            -- 窺視時撥開的兩格，跟著蓋著的那張編號；5 和 13 是沒有模型的旋轉門從外面看西牆用的，多一張 0
            local east = i == 5 or i == 13
            for k = 0, 2 do want("MinidoracatCoverAny_" .. mat .. "_" .. i .. "_" .. k, k > 0 and i % 8 < 4 or east) end
        end
        -- 推拉門、車庫門只能有關著的內外兩側（北向 2、3，西向 0、1）：門開著時沒有圖，引擎就不畫（IsoSprite.java:1331）
        for g = 0, 3 do for v = 0, 1 do for i = 0, 7 do for _, k in ipairs({ "", "_0", "_1", "_2" }) do -- 窺視時畫成第幾格
            want("MinidoracatCoverAny_door_" .. mat .. "_" .. ((g * 2 + v) * 8 + i) .. k, (i % 4 >= 2) == (g % 2 == 0))
        end end end end
    end
    same(table.concat(wrong, " "), "", "該有的都有，開著的門沒有圖")
    same(n, 16 * 112 + 15 * (112 + 6) + 15 * 32 * 4, "窗 1792 張加撥開的 1770 張，門 480 張加窺視用的 1440 張")
    return W
end)

scenario("門布的模型：腳本寫的模型和貼圖檔都在，遊戲會問的每一個都有", function()
    local W = world("sp")
    local function read(path) local file = io.open(MOD .. "/" .. path, "rb"); if not file then return "" end local all = file:read("*a"); file:close() return all end
    local wrong, n = {}, 0
    for name, body in pairs(modelScripts()) do
        n = n + 1
        local mesh, node = body:match("mesh = ([^|]+)|([^,]+),")
        -- 引擎用「|」後面那個名字到檔案裡找網格，找不到整個畫面都會壞（ProcessedAiScene.processAiScene > No such mesh）
        if not read("models_X/" .. mesh .. ".fbx"):find("S" .. string.pack("<s4", node .. "\0\1Model"), 1, true) or read("textures/" .. body:match("texture = ([^,]+),") .. ".png") == "" then wrong[#wrong + 1] = name end
    end
    for _, look in ipairs(WINDOWS) do
        for _, state in ipairs(look == "fit" and { "", "Folded" } or { "", "Folded", "R1", "R2", "L1", "L2" }) do
            for _, kind in ipairs({ "Long", "Half" }) do
                for v = 0, 1 do
                    local name = "Base.MinidoracatCoverAny" .. kind .. state .. "_" .. look .. v
                    if not modelScripts()[name] then wrong[#wrong + 1] = name end
                end
            end
        end
    end
    same(table.concat(wrong, " "), "", "一個不缺，模型檔裡寫的名字也對")
    same(n, 15 * 24 + 8, "遮布 15 套各 24 個，原版床單 8 個")
    return W
end)

-- 原版床單 -------------------------------------------------------------------------------------------
local function sheetOn(W, o, mode) -- 照原版選單掛
    local chr = W.player(o.sq.x, o.sq.y, FULL)
    ISAddSheetAction:new(chr, o):complete()
    return o:HasCurtains(), chr
end

scenario("原版床單：掛上去畫成門窗的大小，其他都和原版一樣", function()
    local W = world("sp")
    local M = W.M
    local w = W.window(10, 10, "W", TALL)
    local c, chr = sheetOn(W, w)
    W.tick()
    check(w:HasCurtains() == c, "物件沒有換掉")
    local n = tonumber(c.spr.name:match("^MinidoracatCoverAny_fit_(%d+)$"))
    check(n and M.SHAPES[math.floor(n / 16) + 1] == M.shapeOf(w), "圖的尺寸對")
    same(n % 8, 4, "方向對；剛掛上去是拉開的，和原版一樣")
    same(c.spr.id, W.sprite(CURTAIN .. "20").id, "存檔時寫的是原版床單的編號")
    same(W.byId[c.spr.id].name, CURTAIN .. "20", "用編號查回來是原版床單")
    check(c.up.name == CURTAIN .. "20" and c.down.name == CURTAIN .. "16", "引擎自己記的兩張不動")
    check(M.coverOf(c) == nil and c.md == nil, "不留記錄：不算我們的遮布")
    c:put(false)
    same(c.spr.name, CURTAIN .. "16", "拉上的當下，引擎換回原版那張")
    W.tick()
    same(c.spr.name, "MinidoracatCoverAny_fit_" .. n - 4, "同一個 tick 換成蓋滿的圖")
    local redraws = W.sent.redraw
    W.fire("OnContainerUpdate")
    W.tick(5)
    same(W.sent.redraw, redraws, "沒有變就不重畫")
    check(tear(chr, c) and not has(w), "拆得下來")
    same(count(chr, "Base.Sheet"), 9, "拿回一張床單")
    c = sheetOn(W, w)
    W.tick()
    check(c.spr.name:find("^MinidoracatCoverAny_fit_"), "再掛一張也一樣")
    local small = W.window(12, 10, "N", SMALL)
    c = sheetOn(W, small)
    W.tick()
    same(math.floor(tonumber(c.spr.name:match("_fit_(%d+)$")) / 16), 0, "小窗用小的")
    for i, o in ipairs({ W.frame(14, 10, "N"), W.built(16, 10, "N") }) do
        c = sheetOn(W, o)
        W.tick()
        check(c.spr.name:find("^MinidoracatCoverAny_fit_"), i == 1 and "空窗框也一樣" or "自己蓋的窗也一樣")
    end
    -- 真的窗簾不是床單
    local real = W.window(18, 10, "N")
    local curtain = IsoCurtain.new(nil, real.sq, CURTAIN .. "14", true)
    real.sq:AddSpecialObject(curtain, -1)
    W.fire("LoadGridsquare", real.sq)
    W.fire("OnContainerUpdate")
    W.tick()
    same(curtain.spr.name, CURTAIN .. "14", "原本的窗簾不動")
    return W
end)

scenario("原版床單：讀檔、開口在還沒載入的隔壁格、房子生成時掛的", function()
    local W = world("sp")
    local function put(x, y, tile, north) -- 不經過選單
        local c = IsoCurtain.new(nil, W.square(x, y), CURTAIN .. tile, north)
        W.square(x, y):AddSpecialObject(c, -1)
        return c
    end
    local fitted = function(c) return c.spr.name:find("^MinidoracatCoverAny_fit_") ~= nil end
    W.window(10, 10, "N")
    local c = put(10, 10, 22, true)
    W.fire("LoadGridsquare", c.sq)
    W.tick()
    check(fitted(c), "讀檔就換")
    W.window(21, 10, "W", TALL)
    c = put(20, 10, 21, false) -- 掛在窗西邊那格的東側
    W.unloaded = { ["21,10,0"] = true }
    W.fire("LoadGridsquare", c.sq)
    W.tick(3)
    check(not fitted(c), "窗那格還沒載入：先不動")
    W.unloaded = nil
    W.fire("LoadGridsquare", W.square(21, 10))
    W.tick()
    check(fitted(c) and tonumber(c.spr.name:match("(%d+)$")) % 8 == 5, "載入之後換，方向對")
    -- 避難屋：事件都發完才掛
    local late = {}
    for i = 1, 120 do W.window(100 + i, 10, "N") end
    for i = 1, 120 do late[i] = put(100 + i, 10, 22, true) end
    W.tick(3)
    check(not fitted(late[1]) and not fitted(late[120]), "沒有事件就不知道")
    W.fire("LoadChunk", {})
    W.tick(5)
    local n = 0
    for _, o in ipairs(late) do if fitted(o) then n = n + 1 end end
    same(n, 120, "地圖塊載入後分批看過，全部換到")
    local looked, real = 0, W.M.look
    W.M.look = function(o) looked = looked + 1; return real(o) end
    W.tick(5)
    same(looked, 0, "看完就停")
    return W
end)

scenario("原版床單：沙盒關掉、裝了 Fitted Sheets、門", function()
    local W = world("sp", { FitSheets = false })
    local c = sheetOn(W, W.window(10, 10, "N", TALL))
    local d = W.door(12, 10, "N", GLASS)
    sheetOn(W, d)
    W.tick()
    same(c.spr.name, CURTAIN .. "22", "關掉：窗維持原版")
    local looked, look = 0, W.M.look
    W.M.look = function(o) looked = looked + 1; return look(o) end
    W.fire("LoadChunk", {})
    W.tick(3)
    same(looked, 0, "關掉：載入地圖塊時不用把附近的窗看一遍")
    same(W.models[tonumber(d:getCurtainSprite().name:match("(%d+)$"))], "Base.SheetDoorOpen", "關掉：門維持原版")
    W = world("sp")
    FittedSheets = {}
    c = sheetOn(W, W.window(10, 10, "N", TALL))
    d = W.door(12, 10, "N", GLASS)
    sheetOn(W, d)
    W.tick()
    same(c.spr.name, CURTAIN .. "22", "裝了 Fitted Sheets：窗讓它管")
    check(W.models[tonumber(d:getCurtainSprite().name:match("(%d+)$"))]:find("^Base%.MinidoracatCoverAnyLongFolded_fit%d$"), "裝了 Fitted Sheets：門還是我們換")
    FittedSheets = nil
    local half, flat = W.door(14, 10, "N", "fixtures_doors_01_1"), W.door(16, 10, "N", GLASS, { flat = true })
    sheetOn(W, half)
    sheetOn(W, flat)
    W.tick()
    check(W.models[tonumber(half:getCurtainSprite().name:match("(%d+)$"))]:find("^Base%.MinidoracatCoverAnyHalfFolded_fit%d$"), "半玻璃門用短的")
    same(flat:getCurtainSprite().art, CURTAIN .. "22", "沒有 3D 模型的門維持原版的圖")
    return W
end)

scenario("原版床單：多人", function()
    local W = world("client")
    local w = W.window(10, 10, "N", TALL)
    local c = IsoCurtain.new(nil, w.sq, CURTAIN .. "22", true)
    w.sq:AddSpecialObject(c, -1)
    W.fire("OnObjectAdded", c)
    W.tick()
    check(c.spr.name:find("^MinidoracatCoverAny_fit_") and w:HasCurtains() == c, "收到別人掛的：換圖，物件不動")
    c:syncIsoObject(true, 0)
    W.tick()
    same(tonumber(c.spr.name:match("_fit_(%d+)$")) % 8, 2, "別人拉上：跟著換")
    W.fire("LoadChunk", {})
    W.tick()
    same(W.sent.curtainState, nil, "不送封包")
    W = world("server")
    w = W.window(10, 10, "N", TALL)
    c = sheetOn(W, w)
    W.tick()
    same(c.spr.name, CURTAIN .. "22", "伺服器上一直是原版")
    return W
end)

scenario("多人客戶端：只管長相", function()
    local W = world("client")
    local M = W.M
    check(M.hang == nil and M.tear == nil, "沒有貼、撕的權力")
    local w, d = W.window(10, 10, "N"), W.door(12, 10, "N", GLASS)
    W.fire("LoadGridsquare", d.sq)
    local c = IsoCurtain.new(nil, w.sq, CURTAIN .. "46", true)
    c.md = { MinidoracatCoverAny = { m = "card", n = 1, s = "small" } }
    c:put(false)
    w.sq:AddSpecialObject(c, -1)
    W.fire("OnObjectAdded", c)
    W.tick()
    check(w:HasCurtains().spr.name:find("^MinidoracatCoverAny_card[bc]?_") and not w:HasCurtains().open, "收到別人貼的窗：換圖、維持蓋住")
    d.sheet = true -- 門布到了，材料還沒到
    W.tick()
    local n = tonumber(d:getCurtainSprite().name:match("(%d+)$"))
    check(W.models[n]:find("_fit%d$"), "材料還沒到：先當床單")
    d.md = { MinidoracatCoverAny = { m = "bag", n = 2 } }
    W.tick()
    check(W.models[n]:find("_bag"), "材料到了：換成垃圾袋")
    d.sheet = false
    W.tick()
    check(W.sent.vispoly == 1 and W.sent.lighting == 1, "別人拆掉門布：重算視線")
    local chr = W.player(12, 10, FULL)
    d.sheet = true
    d.md = { MinidoracatCoverAny = { m = "bag", n = 2, t = 1 } }
    local action = ISRemoveSheetAction:new(chr, d)
    check(action:isValid(), "可以開始撕")
    action.started, d.sheet, d.md = true, false, {}
    check(action:isValid(), "開始之後遮布消失：動作不取消，後面排的才不會被清掉")
    -- 布剛到、還沒輪到 tick 就按右鍵
    local quick = W.door(14, 10, "N", GLASS)
    W.fire("LoadGridsquare", quick.sq)
    quick.sheet, quick.md = true, { MinidoracatCoverAny = { m = "tarp", n = 1, t = 3 } }
    W.menu({ quick })
    W.tick()
    n = tonumber(quick:getCurtainSprite().name:match("^MinidoracatCoverAny_swing_(%d+)$"))
    check(n and W.models[n]:find("_tarp"), "布剛到就按右鍵：還是換得成篷布")
    -- 還在走過去的途中
    d.sheet, d.md = true, { MinidoracatCoverAny = { m = "bag", n = 2, t = 1 } }
    local waiting = ISRemoveSheetAction:new(chr, d)
    d.md = { MinidoracatCoverAny = { m = "bag", n = 2, t = 2 } }
    check(not waiting:isValid(), "走到之前別人換了一片：取消")
    d.md = {}
    check(not waiting:isValid(), "走到之前換成原版床單：取消")
    waiting = ISRemoveSheetAction:new(chr, d)
    check(waiting:isValid(), "原版床單沒動過：照常")
    action = ISRemoveSheetAction:new(chr, d)
    action.started = true
    check(action:isValid(), "原版床單照原版判斷：還在就繼續")
    d.sheet = false
    check(not action:isValid(), "原版床單照原版判斷：不見了就取消")
    return W
end)

-- 每個 tick 都做的檢查，成本不能跟著畫面數長：畫面很快的電腦一秒好幾百格
local function counted(doors)
    local asked = {}
    for _, o in ipairs(doors) do
        asked[o] = 0
        o.HasCurtains = function(self) asked[self] = asked[self] + 1; return self.sheet and self or nil end
    end
    return asked
end

scenario("單機一秒畫 500 格：窗布和掛過布的門一秒各看 30 次，沒掛過的不問", function()
    local W = world("sp")
    local M, seen = W.M, 0
    for i = 1, 40 do M.hang(W.player(i * 2, 10, FULL), W.window(i * 2, 10, "N"), "bag") end
    local on, off = W.door(10, 20, "N", GLASS), W.door(20, 20, "N", GLASS)
    for _, o in ipairs({ on, off }) do W.fire("LoadGridsquare", o.sq) end
    M.hang(W.player(10, 20, FULL), on, "bag")
    local openingOf = M.openingOf
    M.openingOf = function(o) seen = seen + 1; return openingOf(o) end
    W.tick(100) -- 掛上去的窗布會換成我們的，換下來的舊物件先清掉
    seen = 0
    local asked = counted({ on, off })
    W.sameMs = true -- 時鐘只跟著 tick 走
    W.tick(500, 2)
    check(seen >= 56 and seen <= 62, "40 片窗布：一秒看 30 次、每次兩片：" .. seen)
    check(asked[on] >= 50 and asked[on] <= 64, "有布的門：一秒看 30 次、每次問兩下：" .. asked[on])
    same(asked[off], 0, "沒掛布的門：一次都不問")
    seen = 0
    W.tick(10, 100)
    same(seen, 20, "一秒只有 10 格（專用伺服器的步調）：每格看三十分之一")
    W.wait(-3600000)
    seen, asked[on] = 0, 0
    W.tick(500, 2)
    check(seen >= 56 and asked[on] >= 50, "系統時鐘往回調一小時：照樣看，不會停住：" .. seen .. "、" .. asked[on])
    M.hang(W.player(20, 20, FULL), off, "card")
    check(off:getCurtainSprite().name:find("^MinidoracatCoverAny_swing_"), "沒在盯的門：掛上去當場就鎖好")
    local chr, n = W.player(10, 20, FULL), tonumber(on:getCurtainSprite().name:match("(%d+)$"))
    tear(chr, on)
    asked[on] = 0
    W.tick(500, 2)
    check(asked[on] >= 28 and asked[on] <= 34, "布拆掉的門：一秒也看 30 次：" .. asked[on])
    M.hang(chr, on, "card")
    check(W.models[n]:find("_card"), "拆掉再貼別種：當場就換圖")
    tear(chr, on)
    W.tick(50, 2)
    on:addSheet(chr)
    check(W.models[n]:find("_fit%d$"), "拆掉再掛床單：當場就換圖")
    return W
end)

scenario("單機：別的 MOD 直接叫引擎掛門布，也要在畫出來之前鎖好", function()
    local W = world("sp")
    local d, chr = W.door(10, 10, "N", GLASS), W.player(10, 10, FULL)
    W.fire("LoadGridsquare", d.sq)
    d:addSheet(chr)
    local n = tonumber(d:getCurtainSprite().name:match("^MinidoracatCoverAny_swing_(%d+)$")) -- 這一問就等於畫了第一次
    check(n, "第一次畫的就是我們的槽位")
    d:removeSheet(chr)
    W.tick()
    check(W.M.hang(chr, d, "bag"), "拆掉再貼垃圾袋：貼得上")
    W.tick()
    check(n and W.models[n]:find("_bag"), "拆掉再貼垃圾袋：看起來是垃圾袋")
    return W
end)

scenario("多人一秒畫 500 格：沒布的門每格都問；拆掉再掛，布送到的那一格就換好", function()
    local W = world("client")
    local d = W.door(12, 10, "N", GLASS)
    W.fire("LoadGridsquare", d.sq)
    W.sameMs = true
    local asked = counted({ d })
    W.tick(100, 2)
    same(asked[d], 100, "沒布的門：100 格問 100 次")
    local function arrive(mat) d.sheet, d.md = true, { MinidoracatCoverAny = { m = mat, n = 2 } } end
    arrive("bag")
    W.tick(1, 2)
    local n = tonumber(d:getCurtainSprite().name:match("^MinidoracatCoverAny_swing_(%d+)$"))
    check(W.models[n]:find("_bag"), "第一次送到：同一格就換好")
    d.sheet = false
    W.tick(20, 2)
    same(W.sent.vispoly, 1, "別人拆掉：40 毫秒內重算視線")
    arrive("card")
    W.tick(1, 2)
    check(W.models[n]:find("_card"), "拆掉再掛別種：同一格就換好")
    return W
end)

scenario("圖包沒載入：照原版窗簾顯示，功能不受影響", function()
    local W = world("sp")
    -- 重新觸發一次載入事件，這次圖塊有定義、但都沒有圖
    W.noArt = true
    W.fire("OnLoadedTileDefinitions", {})
    local w, chr = W.window(10, 10, "N"), W.player(10, 10, FULL)
    check(W.M.hang(chr, w, "bag"), "貼得上")
    W.tick(3)
    same(w:HasCurtains().spr.name, CURTAIN .. "74", "看起來是原版窗簾")
    check(tear(chr, w:HasCurtains()), "撕得下")
    same(count(chr, "Base.Garbagebag"), 9, "退料照常")
    local menu = W.menu({ w })
    local sub = menu:getSubMenu(menu.options[1].subOption)
    same(#sub.options, 12, "選單照樣開得出來")
    W.click(W.pick(menu, "bag"))
    W.runQueue()
    check(has(w), "從選單貼得上")
    return W
end)

scenario("第一人稱 MOD：裝了它，窗的圖塊在遊戲本體也登記成同方向的原版窗簾；沒裝就不動遊戲本體那份", function()
    same(next(world("client").depth), nil, "沒裝就不登記")
    local W = world("client", nil, true)
    local n, wrong = 0, 0
    for _, art in ipairs(WINDOWS) do
        for i = 0, #W.M.SHAPES * 16 - 1 do
            local tile = "MinidoracatCoverAny_" .. art .. "_" .. i
            if W.depth[tile] ~= CURTAIN .. i % 4 then wrong = wrong + 1 end
            W.depth[tile] = nil
            n = n + 1
        end
    end
    for i = 0, 647 do -- 木板類：前 432 張是木板，每 12 張同一面；後 216 張是鐵板和鐵條，每 6 張同一面
        local tile, side = i < 432 and "wood_" .. i or "metal_" .. i - 432, i < 432 and i // 12 or (i - 432) // 6
        if W.depth["MinidoracatCoverAny_" .. tile] ~= CURTAIN .. side % 4 then wrong = wrong + 1 end
        W.depth["MinidoracatCoverAny_" .. tile] = nil
        n = n + 1
    end
    same(n, 1792 + 648, "1792 張窗圖塊、648 張木板類")
    same(wrong, 0, "一張不差")
    same(next(W.depth), nil, "沒有多登記別的")
    return W
end)

-- 沒指定深度圖的，引擎算錯前後順序，布會蓋住站在門口的人。引擎拿整個圖塊名去查，所以名字整個比
scenario("每一張圖塊都指定了深度圖，方向也對；深度圖自己讀得進來", function()
    local W = world("client")
    local file = io.open((DEPTH:gsub("tileDepthTextureAssignments.txt", "depthmaps/DEPTH_MinidoracatCoverAny_depth.png")), "rb")
    check(file, "有這張深度圖")
    if file then file:close() end
    check(inPack("MinidoracatCoverAny_depth_0"), "圖包裡有同一組的圖，引擎才會讀它")
    local want, wrong, n = {}, {}, 0
    for _, mat in ipairs(WINDOWS) do
        for i = 0, #W.M.SHAPES * 16 - 1 do want["MinidoracatCoverAny_" .. mat .. "_" .. i] = i % 4 end
    end
    for _, mat in ipairs(PICTURES) do
        for i = 0, 7 do want["MinidoracatCoverAny_lift_" .. mat .. "_" .. i] = i % 4 end
    end
    for _, group in ipairs({ "swing", "north", "west" }) do -- 門的槽位也畫真的床單，8 張都要
        for i = 0, 511 do want["MinidoracatCoverAny_" .. group .. "_" .. i] = i % 4 end
    end
    for name, each in pairs({ wood = 12, metal = 6 }) do -- 西、北的木板釘在布前面，旋轉門（第 8 種開口）的再近一點，另外 4 張
        for i = 0, each * 36 - 1 do
            local face = i // each % 4
            want["MinidoracatCoverAny_" .. name .. "_" .. i] = face % 2 == 1 and face or face + 4 + (i // each // 4 == 7 and 1 or 0)
        end
    end
    for line in io.lines(DEPTH) do
        local tile, other = line:match("^%s*(%S+)%s*=%s*(%S-),?%s*$")
        if tile and tile ~= "VERSION" then
            n = n + 1
            if other ~= "MinidoracatCoverAny_depth_" .. tostring(want[tile]) then wrong[#wrong + 1] = tile end -- 借錯、重複、或根本沒有這張圖塊
            want[tile] = nil
        end
    end
    for tile in pairs(want) do wrong[#wrong + 1] = tile .. " 沒指定" end
    same(n, 1792 + 120 + 3 * 512 + 648, "窗 1792 張、窺視時借用的 120 張、三組門的槽位各 512 張、木板類 648 張")
    same(table.concat(wrong, " "), "", "一張不差")
    return W
end)

-- 標了 Translucent 就不寫深度，同一格裡後加的蓋在最上面：從房間裡看的西、北標了，布會蓋住擺在窗前的家具
scenario("從房間裡看的西、北靠深度排前後，從牆外看的東、南標 Translucent", function()
    local W, n, wrong, group, tile, side = world("client"), 0, {}, nil, nil, nil
    for line in io.lines((DEPTH:gsub("tileDepthTextureAssignments.txt", "tileGeometry.txt"))) do
        group = line:match("^%s*name = (%S+),") or group
        local column, row = line:match("^%s*xy = (%d+)x(%d+),")
        if column then
            local i = row * 8 + column
            tile, side = group .. "_" .. i, (group:find("_wood$") and i // 12 or group:find("_metal$") and i // 6 or i) % 2 -- 木板類同一面的連著排
        end
        local property = line:match("^%s*(%a+) = true,")
        if property then
            n = n + 1
            if property ~= (side == 0 and "OpaquePixelsOnly" or "Translucent") then wrong[#wrong + 1] = tile end
        end
    end
    same(n, 1792 + 120 + 648, "窗的每一張，加上掀到一半借用的 120 張、木板類 648 張")
    same(table.concat(wrong, " "), "", "一張不差")
    return W
end)

scenario("圖塊編號沒對好：一張都不換圖", function()
    local W = world("sp")
    W.sprite("MinidoracatCoverAny_tarp_3").id = -1 -- 引擎找不到原本的編號就什麼都不做（IsoSprite.java）
    W.fire("OnLoadedTileDefinitions", {})
    local w, chr = W.window(10, 10, "W"), W.player(10, 10, FULL)
    check(W.M.hang(chr, w, "card"), "貼得上")
    W.tick(3)
    same(w:HasCurtains().spr.name, CURTAIN .. "40", "看起來是原版窗簾")
    check(table.concat(W.logs, "\n"):find("tiles are missing", 1, true), "log 有寫")

    W = world("sp")
    W.lost = "MinidoracatCoverAny_blank"
    W.fire("OnLoadedTileDefinitions", {})
    w = W.window(10, 10, "W")
    check(W.M.hang(W.player(10, 10, FULL), w, "card"), "貼得上")
    W.tick(3)
    same(w:HasCurtains().spr.name, CURTAIN .. "40", "圖包少了空白那張：也不換圖")
    return W
end)

scenario("選單", function()
    local W = world("sp")
    local M = W.M
    local w = W.window(10, 10, "N")
    local chr = W.player(10, 10, { ["Base.Newspaper"] = 1, ["Base.Garbagebag"] = 1, ["Base.DuctTape"] = 1 })
    local menu = W.menu({ w })
    check(menu:getSubMenu(menu.options[1].subOption).options[1].iconTexture == "icon:MinidoracatCoverAny_news_2", "材料旁邊有小圖")
    same(#menu.options, 1, "一扇窗只有「遮起來」")
    local sub = menu:getSubMenu(menu.options[1].subOption)
    same(#sub.options, 12, "每種材料一項，報紙兩種貼法各一項")
    check(not sub.options[1].notAvailable and sub.options[1].name:find("x1"), "報紙可以選，寫 x1")
    local box = W.pick(menu, "card")
    check(box.notAvailable and box.toolTip.description:find("<BHC>moveable:Cartboard Box 0/1", 1, true), "沒有紙箱：變灰，寫 0/1")
    check(W.pick(menu, "bag").toolTip.description:find("_Back|name:Base.Garbagebag|1", 1, true), "垃圾袋寫拿得回來")
    check(sub.options[1].toolTip.description:find("_Lost", 1, true), "報紙寫拿不回來")
    local bio = W.pick(menu, "tarpbio")
    same(bio.name .. " " .. bio.iconTexture, "name:Base.MinidoracatCoverAny_BioTarp x1 icon:MinidoracatCoverAny_tarpbio_2", "生化警示篷布：名字和小圖")
    W.click(sub.options[1])
    W.runQueue()
    check(has(w), "點了就貼上")
    W.tick()
    -- 原版的窗簾選項
    local ctx = ISContextMenu:getNew()
    ctx:addGetUpOption("Close Curtains", {}, ISWorldObjectContextMenu.onOpenCloseCurtain, w:HasCurtains(), 0)
    ctx:addGetUpOption("Remove Curtains", {}, ISWorldObjectContextMenu.onRemoveCurtain, w:HasCurtains(), 0)
    ctx:addGetUpOption("Other", {}, function() end, 5, 0)
    W.fire("OnFillWorldObjectContextMenu", 0, ctx, { w }, false)
    check(ctx.options[1].name:find("_Fold", 1, true) and ctx.options[1].toolTip.description:find("_Fold", 1, true), "蓋著：掀開，有說明")
    check(ctx.options[2].name:find("_Peek", 1, true) and ctx.options[2].toolTip.description:find("_Peek", 1, true), "下面多一個窺視")
    check(ctx.options[3].name:find("_Remove|name:Base.Newspaper", 1, true), "移除窗簾改成撕下報紙")
    same(ctx.options[4].name, "Other", "別的選項不動")
    same(#ctx.options, 4, "已經遮了就沒有「遮起來」")
    check(ctx.fitted, "選單寬度重算")
    W.queue = {}
    W.click(ctx.options[2])
    check(#W.queue == 2 and W.queue[1].walk and W.queue[2].cover == w:HasCurtains(), "點窺視：走過去再開始")
    -- 什麼時候不給窺視
    local function peeks(o)
        local menu = ISContextMenu:getNew()
        menu:addGetUpOption("Close Curtains", {}, ISWorldObjectContextMenu.onOpenCloseCurtain, o, 0)
        W.fire("OnFillWorldObjectContextMenu", 0, menu, { w }, false)
        return menu.options[2] ~= nil and menu.options[2].name:find("_Peek", 1, true) ~= nil, menu.options[1], menu
    end
    check(peeks(w:HasCurtains()), "蓋著：可以窺視")
    w:HasCurtains():put(true)
    local more, fold = peeks(w:HasCurtains())
    check(not more, "已經掀開：沒有窺視")
    check(fold.name:find("_Unfold", 1, true) and fold.toolTip == nil, "蓋回去：不用說明")
    w:HasCurtains():put(false)
    W.players = 2
    check(not peeks(w:HasCurtains()), "分割畫面兩個人：沒有窺視")
    W.players = nil
    W.options.AllowPeek = false
    check(not peeks(w:HasCurtains()), "玩到一半把沙盒關掉：馬上沒有窺視")
    W.options.AllowPeek = nil
    -- 兩片在同一層選單（別的 MOD 會把子選單攤平）：各自插在自己下面，不會繞不出來
    local east = W.window(10, 10, "W")
    M.hang(W.player(10, 10, FULL), east, "card")
    W.tick()
    local flat = ISContextMenu:getNew()
    for _, o in ipairs({ w, east }) do flat:addGetUpOption("Close Curtains", {}, ISWorldObjectContextMenu.onOpenCloseCurtain, o:HasCurtains(), 0) end
    W.fire("OnFillWorldObjectContextMenu", 0, flat, { w }, false)
    same(#flat.options, 4, "兩片：四個選項")
    check(flat.options[2].param3 == w:HasCurtains() and flat.options[4].param3 == east:HasCurtains(), "各自的窺視排在自己下面")
    -- 站起來的時候布不見了、門前被家具佔住：不排動作
    W.queue = {}
    local lost = flat.options[4]
    east:HasCurtains().sq:transmitRemoveItemFromSquare(east:HasCurtains())
    W.click(lost)
    same(#W.queue, 0, "布被撕掉了：不做")
    local glass = W.door(14, 10, "N", GLASS)
    M.hang(W.player(14, 10, FULL), glass, "tarp")
    W.tick()
    local _, _, doorMenu = peeks(glass)
    glass.sq.full = true
    W.click(doorMenu.options[2])
    same(#W.queue, 0, "門前被家具佔住：不做")
    glass.sq.full, glass.cut = nil, true
    W.click(doorMenu.options[2])
    same(#W.queue, 0, "門前那格還沒載入：不做，也不出錯")
    glass.cut = nil
    W.click(doorMenu.options[2])
    same(#W.queue, 2, "搬開就可以")
    box = W.window(12, 10, "N")
    M.hang(W.player(12, 10, FULL), box, "card")
    W.tick()
    chr.inv.room = 1
    ctx = ISContextMenu:getNew()
    ctx:addGetUpOption("Remove Curtains", {}, ISWorldObjectContextMenu.onRemoveCurtain, box:HasCurtains(), 0)
    W.fire("OnFillWorldObjectContextMenu", 0, ctx, { box }, false)
    check(ctx.options[1].notAvailable and ctx.options[1].toolTip.description:find("IGUI_ToHeavy", 1, true), "拿不動紙箱：變灰")
    -- 空窗框：報紙要變灰並寫原因
    local f = W.frame(10, 12, "N")
    chr.y = 12.5
    menu = W.menu({ f })
    sub = menu:getSubMenu(menu.options[1].subOption)
    check(sub.options[1].notAvailable and sub.options[1].toolTip.description:find("_NoGlass", 1, true), "空窗框：報紙變灰並寫原因")
    local wet = W.pick(menu, "newswet")
    check(wet.notAvailable and wet.name:find("_Wet|", 1, true) and wet.toolTip.description:find("_NoGlass", 1, true), "空窗框：用水貼的也是，名字分得出來")
    W.menu({ f }, true)
    check(W.test, "手把：回報有選項")
    -- 點在那一格的地板上也找得到；那一格沒有開口就沒有選項
    same(#W.menu({ { sq = f.sq } }).options, 1, "點窗框那一格的地板：有「遮起來」")
    same(#W.menu({ { sq = getCell():getGridSquare(30, 30, 0) } }).options, 0, "點空地：沒有選項")
    chr.car = {}
    same(#W.menu({ f }).options, 0, "坐在車上：沒有選項")
    -- 推拉門開著：選項要在，但變灰並寫原因；關上就能選。已經遮了的開門不再出現
    chr.car, chr.x, chr.y = nil, 20.5, 10.5
    local slide = W.door(20, 10, "N", "fixtures_doors_01_117", { open = true })
    menu = W.menu({ slide })
    check(#menu.options == 1 and menu.options[1].name:find("_Cover", 1, true) and menu.options[1].notAvailable
        and menu.options[1].toolTip.description:find("_ShutFirst", 1, true), "推拉門開著：「遮起來」變灰，寫先關上")
    slide.open = false
    menu = W.menu({ slide })
    check(#menu.options == 1 and not menu.options[1].notAvailable, "關上：可以選")
    same(#menu:getSubMenu(menu.options[1].subOption).options, 12, "關上：每種材料都在")
    M.hang(W.player(20, 10, FULL), slide, "tarp")
    slide.open = true
    same(#W.menu({ slide }).options, 0, "遮好再打開：沒有「遮起來」")
    -- 遮好的推拉門、車庫門開著：布看不見，「掀開」變灰；已經掀著的照樣能蓋回去。旋轉門開著看得到布，不管
    local gate, swing = W.door(30, 10, "N", "walls_garage_02_51"), W.door(32, 10, "N", GLASS)
    M.hang(W.player(30, 10, FULL), gate, "tarp")
    M.hang(W.player(32, 10, FULL), swing, "tarp")
    W.tick()
    local function shiftClick(o) -- 站在引擎以為有布的那一側按 Shift 點門（ISObjectClickHandler.lua:122-126）：最後排的是什麼、對誰
        ISTimedActionQueue.addGetUpAndThen(chr, ISOpenCloseCurtain:new(chr, o))
        local last = W.queue[#W.queue]
        ISTimedActionQueue.getTimedActionQueue(chr):onCompleted(last)
        return last.item == o and last.Type
    end
    for _, c in ipairs({ { "推拉門", slide, true }, { "車庫門", gate, true }, { "旋轉門", swing, false } }) do
        local name, o = c[1], c[2]
        o.open = true
        local _, opt = peeks(o)
        check(opt.name:find("_Fold", 1, true) and opt.notAvailable == c[3] and opt.toolTip.description:find(c[3] and "_ShutFirst" or "_Fold", 1, true), name .. "開著：掀開" .. (c[3] and "變灰，寫先關上" or "照常"))
        same(shiftClick(o), c[3] and "ISOpenCloseDoor" or "ISOpenCloseCurtain", name .. "開著：按 Shift 點門" .. (c[3] and "是關門，不動看不見的布" or "照常掀布"))
        o.open = false
        _, opt = peeks(o)
        check(opt.name:find("_Fold", 1, true) and not opt.notAvailable and opt.toolTip.description:find("_Fold", 1, true), name .. "關上：掀得了")
        same(shiftClick(o), "ISOpenCloseCurtain", name .. "關上：按 Shift 點門照常掀布")
        o.up = true -- 掀著一角
        for _, open in ipairs({ true, false }) do
            o.open = open
            _, opt = peeks(o)
            check(opt.name:find("_Unfold", 1, true) and not opt.notAvailable, name .. (open and "開著" or "關上") .. "、已經掀著：可以蓋回去")
        end
    end
    local plain = W.door(34, 10, "N", "fixtures_doors_01_117")
    sheetOn(W, plain)
    plain.open = true
    same(shiftClick(plain), "ISOpenCloseCurtain", "推拉門上是原版床單：不插手")
    same(#W.menu({ W.door(22, 10, "N", "fixtures_doors_01_4", { glass = false, open = true }) }).options, 0, "不透明的門開著：沒有選項")
    -- 原本就有窗簾：變灰並寫先拆下來。同一格還有能遮的，就不講
    local corner = W.window(24, 10, "N")
    sheetOn(W, corner)
    menu = W.menu({ corner })
    check(#menu.options == 1 and menu.options[1].name:find("_Cover", 1, true) and menu.options[1].notAvailable
        and menu.options[1].toolTip.description:find("_CurtainFirst", 1, true), "已經有窗簾：「遮起來」變灰，寫先拆下來")
    local beside = W.door(24, 10, "W", GLASS)
    menu = W.menu({ corner })
    check(#menu.options == 1 and not menu.options[1].notAvailable, "同一格另一面的門還能遮：照常給選項，不寫提示")
    sheetOn(W, beside)
    check(W.menu({ beside }).options[1].notAvailable, "門上有床單：也是變灰")
    local tough = W.window(26, 10, "N", nil, { tough = true })
    sheetOn(W, tough)
    same(#W.menu({ tough }).options, 0, "本來就不能遮的窗：不寫提示")
    return W
end)

-- 窺視：窗（door＝玻璃門）在 (10,10) 北牆，人在 (10,10)。洞外正對面的殭屍在 y=5。W.sees 照布開沒開回答
local function peeking(mode, door)
    local W = world(mode)
    local w, chr = door and W.door(10, 10, "N", GLASS) or W.window(10, 10, "N"), W.player(10, 10, FULL)
    local c
    if mode == "client" and door then
        w:addSheet(chr)
        w.up, w.md = false, { MinidoracatCoverAny = { m = "tarp", n = 1, t = 7 } }
        W.fire("LoadGridsquare", w.sq)
    elseif mode == "client" then
        c = IsoCurtain.new(nil, w.sq, CURTAIN .. "46", true)
        c.md = { MinidoracatCoverAny = { m = "card", n = 1, s = "small", t = 5 } }
        c:put(false)
        w.sq:AddSpecialObject(c, -1)
        W.fire("OnObjectAdded", c)
    else
        W.M.hang(chr, w, "card")
    end
    W.tick(3)
    W.other = {} -- 不靠這個洞也看得到的格子
    W.sees = function(sq) return W.other[sq] == true or w:HasCurtains() ~= nil and w:HasCurtains():isCurtainOpen() and sq.y < 10 end
    W.w = w
    local action = ISMinidoracatCoverAnyPeekAction:new(chr, w:HasCurtains())
    return W, chr, w:HasCurtains(), action
end

scenario("窺視：正對面的殭屍不會發現，貼近的、從別處看得到的照樣會", function()
    local W, chr, c, action = peeking("sp")
    local far, near, side, slant = W.zombie(10, 5), W.zombie(10, 8), W.zombie(12, 5), W.zombie(30, 5)
    W.other[side.sq] = true -- 從隔壁的窗看得到
    local climbing = W.zombie(10, 6, { head = W.square(14, 9) }) -- 頭在別處露出來
    W.other[climbing.head] = true
    check(W.begin(action), "開始")
    same(chr.vars.PerformingAction, "MinidoracatCoverAny_Peek", "做窺視的姿勢")
    check(c.open, "自己這邊的布打開")
    W.step(chr)
    check(far.target == nil and W.leaked == 0, "正對面的：沒發現，封包裡沒有不理人")
    check(near.target == chr, "離洞口 1.5 格：會發現")
    check(side.target == chr, "從隔壁的窗看得到的：會發現")
    check(slant.target == chr, "連線沒穿過這個洞：不歸窺視管")
    check(climbing.target == chr, "翻窗的頭從別處露出來：會發現")
    check(not far.useless and not far.sq.smoke, "每次都還原")
    local chasing = W.zombie(10, 4, { target = chr })
    W.step(chr)
    check(chasing.target == chr, "已經在追的：不會被洗掉")
    for _ = 1, 5 do W.step(chr) end
    check(not action.finished, "沒事就一直看下去")
    return W
end)

scenario("窺視：走動、瞄準、排了別的事就蓋布結束，之後半秒還是不會被發現", function()
    for _, case in ipairs({ "moving", "pushed", "fell", "aiming", "queue", "folded", "gone", "second", "off" }) do
        local W, chr, c, action = peeking("sp")
        local far = W.zombie(10, 5)
        W.begin(action)
        W.step(chr)
        if case == "queue" then table.insert(ISTimedActionQueue.getTimedActionQueue().queue, {})
        elseif case == "folded" then c:put(false)
        elseif case == "gone" then c.sq:transmitRemoveItemFromSquare(c)
        elseif case == "second" then W.players = 2
        elseif case == "off" then W.options.AllowPeek = false
        elseif case == "pushed" then chr.x = 11
        elseif case == "fell" then chr.z = -1
        else chr[case] = true end
        W.step(chr)
        if case ~= "gone" then check(not c.open, case .. "：布蓋回去") end
        check(action.finished, case .. "：結束，後面的事馬上做")
        W.sees = function(sq) return sq.y < 10 end -- 引擎還當作看得到
        W.step(chr)
        W.wait(2000) -- 遊戲卡住兩秒（存檔）：這段時間引擎也沒重算
        W.step(chr)
        for _ = 1, 8 do W.wait(50); W.step(chr) end
        check(far.target == nil and W.leaked == 0 and not far.sq.smoke, case .. "：這段時間還是沒被發現，煙也收走")
        for _ = 1, 2 do W.wait(50); W.step(chr) end
        check(far.target == chr, case .. "：之後不再插手")
        same(#W.faults, 0, case .. "：沒有引擎例外")
    end
    return world("sp")
end)

scenario("窺視：被打、開窗，動作當場被清掉", function()
    local W, chr, c, action = peeking("client")
    local far, chaser = W.zombie(10, 5), W.zombie(10, 3, { target = chr })
    local mate = W.zombie(10, 3)
    W.begin(action)
    W.step(chr)
    chr.retrigger = "peek"
    W.fire("OnPlayerUpdate", chr) -- 標了之後、還原之前被清掉
    check(far.useless, "這時殭屍還標著")
    W.sees = function(sq) return sq.y < 10 end -- 布蓋了，引擎還當作看得到
    action:stop()
    check(not far.useless and not c.open, "當下就還原、蓋布")
    same(chr.retrigger, nil, "不讓原版接回來")
    W.look(chr) -- 按鍵在殭屍看人之前：同一次更新裡牠們還會再看一次
    check(far.target == nil, "清掉動作的那一次更新也沒被發現")
    W.tick()
    check(not far.sq.smoke, "煙收走")
    W.step(chr)
    check(far.target == nil and W.leaked == 0 and not far.sq.smoke, "收尾：沒被發現，封包乾淨，煙也收走")
    check(chaser.target == chr and mate.target == chr, "那一格有正在追人的：不標，追的繼續追；同格另一隻護不到（README 的限制）")
    for _ = 1, 10 do W.wait(50); W.step(chr) end
    check(far.target == chr, "半秒後不再插手")
    same(#W.commands, 1, "多人：問伺服器一次")
    local cmd = W.commands[1]
    check(cmd[1] == "MinidoracatCoverAny" and cmd[2] == "peeked" and cmd[3].x == 10 and cmd[3].y == 10 and cmd[3].t == 5, "問的是這片布")
    return W
end)

-- 三種蓋回去的方法：選單、點布、按互動鍵（Java 直接叫 onOpenCloseCurtain，ISContextualActions.lua:32-38）
local function toggle(W, way, chr, c)
    if way == "click" then ISTimedActionQueue.addGetUpAndThen(chr, ISOpenCloseCurtain:new(chr, c))
    elseif way == "key" then ISWorldObjectContextMenu.onOpenCloseCurtain(nil, c, 0)
    else
        local menu = ISContextMenu:getNew()
        menu:addGetUpOption("Close Curtains", {}, ISWorldObjectContextMenu.onOpenCloseCurtain, c, 0)
        W.fire("OnFillWorldObjectContextMenu", 0, menu, { W.w }, false)
        W.click(menu.options[1])
    end
end

scenario("窺視：途中選蓋回去、點布或按互動鍵，布留在蓋著；之後真的要掀開就照做", function()
    for _, mode in ipairs({ "sp", "client" }) do
        for _, way in ipairs({ "menu", "click", "key" }) do
            for _, furniture in ipairs({ false, true }) do
                local case = mode .. "，" .. way .. (furniture and "，窗前有家具" or "")
                local W, chr, c, action = peeking(mode)
                c.sq.full = furniture or nil
                W.begin(action)
                W.step(chr)
                chr.retrigger = action -- 按鍵時原版記下「等一下接回來」
                toggle(W, way, chr, c)
                W.step(chr)
                check(not c.open and not action.finished, case .. "：引擎那邊馬上蓋回去，手還扶著布")
                W.lower(chr)
                check(action.finished, case .. "：窺視結束")
                W.finish()
                check(not c.open, case .. "：不會變成真的掀開")
                same(chr.retrigger, nil, case .. "：窺視不會被接回來")
                toggle(W, way, chr, c)
                W.finish()
                check(c.open, case .. "：蓋好之後馬上真的要掀開：照做")
                toggle(W, way, chr, c)
                W.finish()
                check(not c.open, case .. "：再蓋回去")
            end
        end
    end
    -- 窺視因為別的事結束，半秒內要真的掀開
    local W, chr, c, action = peeking("sp")
    W.begin(action)
    W.step(chr)
    local line = ISTimedActionQueue.getTimedActionQueue().queue
    line[2] = { after = function() end }
    W.step(chr)
    W.finish()
    check(action.finished and not c.open, "去做別的事：蓋回去")
    toggle(W, "key", chr, c)
    W.finish()
    check(c.open, "馬上又要掀開：照做，不會被吃掉")
    return world("sp")
end)

scenario("窺視：Shift＋互動鍵不管按多久、途中做什麼、先放哪個鍵，都只是不看了；放開後再按一次才真的掀開", function()
    for _, mode in ipairs({ "sp", "client" }) do
        for _, door in ipairs({ false, true }) do
            for _, held in ipairs({ 100, 700, 1200 }) do -- 引擎分別做 1、2、3 次
                for _, cut in ipairs({ "", "aiming", "moving", "typing" }) do
                    for _, order in ipairs({ "先放互動鍵", "先放 Shift", "一起放", "放開時在打字" }) do
                        local W, chr, c, action = peeking(mode, door)
                        local real, why = false, nil -- real＝多人的門在伺服器那份
                        local function must(ok, what) if not ok then why = why or what end end
                        W.facing = c
                        local function frames(ms)
                            for _ = 1, ms / 50 do
                                W.wait(50)
                                W.step(chr)
                                for _, cmd in ipairs(W.commands or {}) do -- 伺服器照順序做，做完告訴大家（ClientCommands.lua:63-72）
                                    if cmd[1] == "object" and cmd[2] == "openCloseCurtain" then
                                        real = cmd[3].open
                                        c.up = real
                                    end
                                end
                                W.commands = nil
                                if action.finished then W.finish() end
                                must(not chr.muted, "旗標沒有當格就還")
                            end
                        end
                        local function press(ms, how)
                            W.key, W.shift = "Interact", true
                            frames(50)
                            if how and cut == "typing" then W.typing = true elseif how and cut ~= "" then chr[cut] = true end
                            if how and cut ~= "" then frames(50) end
                            W.typing, chr.aiming, chr.moving = nil, nil, nil
                            frames(ms)
                            if how == "放開時在打字" then W.typing = true; frames(50) end
                            if how == "先放 Shift" then W.shift = nil else W.key = nil end
                            if how == "一起放" then W.shift = nil end
                            frames(50)
                            W.key, W.shift = nil, nil
                            frames(50)
                            W.typing = nil
                        end
                        W.begin(action)
                        frames(200)
                        press(held, order)
                        must(not c:isCurtainOpen() and not real, "放開後布開著")
                        must(not W.used, "引擎動過手")
                        frames(800)
                        must(action.finished and not c:isCurtainOpen() and not real, "之後沒有結束，或自己打開")
                        press(100)
                        must(c:isCurtainOpen() and (real or mode == "sp" or not door), "再按一次沒有真的掀開")
                        press(100)
                        must(not c:isCurtainOpen() and not real, "再按一次沒有蓋回去")
                        must(#W.faults == 0, "引擎例外")
                        same(why, nil, string.format("%s，%s，按 %d 毫秒，途中 %s，%s", mode, door and "門" or "窗", held, cut, order))
                    end
                end
            end
        end
    end
    return world("sp")
end)

scenario("窺視：哪些按法算「不看了」，哪些照舊交給引擎", function()
    for _, mode in ipairs({ "sp", "client" }) do
        local W, chr, d, first = peeking(mode, true)
        W.facing = d
        local function start()
            W.key, W.shift, W.typing, W.used, chr.moving = nil, nil, nil, nil, true -- 上一次還在看的話，走開就收
            W.rest(chr)
            chr.moving = nil
            local action = ISMinidoracatCoverAnyPeekAction:new(chr, d)
            check(W.begin(action) and d.up, mode .. "：開始窺視")
            W.step(chr)
            return action
        end
        -- 開始之前就按著，引擎先記下這次按壓：下一格怎麼放、有沒有先被取消（按 Esc，比 OnPlayerUpdate 早），都不能漏給引擎
        for _, how in ipairs({ "先放互動鍵", "先放 Shift", "一起放", "取消再放" }) do
            W.key, W.shift = "Interact", true
            W.step(chr)
            local action = ISMinidoracatCoverAnyPeekAction:new(chr, d)
            check(W.grab(action), mode .. "：按著鍵的時候開始窺視")
            if how == "取消再放" then action:stop() end
            if how ~= "先放 Shift" then W.key = nil end
            if how == "先放 Shift" or how == "一起放" then W.shift = nil end
            W.step(chr)
            W.key, W.shift = nil, nil
            W.step(chr)
            W.lower(chr)
            check(not d.up and not W.used, mode .. "：開始之前就按著，" .. how .. "：也算，布從頭到尾沒打開")
        end
        local action = start()
        W.key = "Interact"
        W.step(chr)
        W.key, W.shift = nil, true
        W.step(chr)
        check(not d.up and not W.used, mode .. "：放開的那一刻才按下 Shift：也算")
        W.lower(chr)
        check(action.finished and not d.up and not W.used, mode .. "：布放下就結束")
        for _, late in ipairs({ true, false }) do
            action = start()
            W.key = "Interact"
            W.step(chr)
            chr.aiming = true
            W.step(chr)
            chr.aiming = nil
            check(action.finished and not d.up, mode .. "：按著互動鍵時瞄準：蓋回去")
            W.key, W.shift = nil, late
            W.step(chr)
            same(W.used, not late and 1 or nil, mode .. (late and "：放開時才按 Shift：還是同一次，不切布" or "：一直沒按 Shift：交給引擎"))
            check(not d.up, mode .. "：布都還蓋著")
        end
        action = start()
        W.key, W.shift = "Interact", true
        W.step(chr)
        W.lower(chr)
        W.rest(chr)
        local again = ISMinidoracatCoverAnyPeekAction:new(chr, d)
        check(action.finished and not d.up and W.begin(again) and d.up, mode .. "：按著不放，布放下之後又從選單窺視：照常開始")
        for _ = 1, 12 do W.wait(50); W.step(chr) end
        check(not again.finished and d.up, mode .. "：那次按壓只算前一次的，繼續看")
        W.key, W.shift = nil, nil
        W.step(chr)
        check(d.up and not W.used, mode .. "：放開也不切布")
        action = start()
        W.shift = true
        for _ = 1, 3 do W.step(chr) end
        check(not action.finished, mode .. "：只按 Shift：繼續看")
        W.typing, W.key = true, "Interact"
        for _ = 1, 3 do W.step(chr) end
        W.typing, W.key = nil, nil
        W.step(chr)
        check(not action.finished, mode .. "：打字時按到這兩個鍵：繼續看")
        for _, watching in ipairs({ true, false }) do -- 打字時側鍵照算、Shift 不算：離開文字框的那一格放開側鍵、按下 Shift
            action = start()
            if not watching then
                chr.moving = true
                for _ = 1, 12 do W.wait(50); W.step(chr) end
                chr.moving = nil
            end
            W.bind, W.typing, W.key = "mouse", true, "Interact"
            W.step(chr)
            W.typing, W.key, W.shift = nil, nil, true
            W.step(chr)
            W.bind, W.shift = nil, nil
            if watching then W.lower(chr) end
            same(W.used, not watching and 1 or nil, mode .. "：打字時按著側鍵，離開才按 Shift：" .. (watching and "也是不看了" or "沒在窺視，交給引擎"))
            check(action.finished and (not watching or not d.up), mode .. "：窺視的布蓋回去")
            d.up = false
        end
        action = start()
        W.key = "Interact"
        W.step(chr)
        W.key = nil
        W.step(chr)
        same(W.used, 1, mode .. "：只按互動鍵：交給引擎，門打開")
        d.open = true
        W.step(chr)
        check(action.finished and not d.up, mode .. "：門開了：蓋回去")
        d.open = false
        action = start()
        chr.moving = true
        W.step(chr)
        chr.moving, W.commands = nil, nil
        W.key, W.shift = "Interact", true
        W.step(chr)
        W.key = nil
        W.step(chr)
        check(action.finished and (d.up or W.commands and W.commands[1][3].open), mode .. "：剛收好又按一次：那是新的一次，真的掀開")
        d.up = false
        action = start()
        W.key, W.shift = "Interact", true
        W.step(chr)
        chr.muted = true -- 教學、別的 MOD 也用這個旗標：按到一半他設的，我們不能替他還
        W.step(chr)
        W.key, W.shift = nil, nil
        W.step(chr)
        check(chr.muted, mode .. "：旗標是別人設的：留給他")
        chr.muted = nil
        for _, by in ipairs({ "main", "alt", "mouse", "pad" }) do -- 途中引擎有一格說沒按（W.masked）；手把的互動鍵配鍵盤的 Shift
            action = start()
            W.bind = by
            local function down(on)
                if by == "pad" then W.pad = on else W.key = on and "Interact" or nil end
            end
            down(true)
            W.shift = true
            for _ = 1, 4 do W.wait(50); W.step(chr) end
            W.masked = true
            W.step(chr)
            W.masked = nil
            for _ = 1, 14 do W.wait(50); W.step(chr) end
            down(nil)
            W.step(chr)
            W.shift, W.bind = nil, nil
            check(action.finished and not d.up and not W.used, mode .. "：" .. by .. "：按很久也只是不看了")
        end
    end
    -- 按著的時候，隊友真的掀開同一片：放開鍵不能去關他的
    local W, chr, d, action = peeking("client", true)
    W.facing = d
    W.begin(action)
    W.step(chr)
    W.key, W.shift = "Interact", true
    W.step(chr)
    W.commands = nil
    d.up = true
    for _ = 1, 14 do W.wait(50); W.step(chr) end
    W.key, W.shift = nil, nil
    W.step(chr)
    check(d.up and W.commands == nil, "隊友真的掀開的：留著，什麼都不送")
    -- 半秒在窺視開始前就到：那一下是玩家自己真的掀開。伺服器的回音還沒到，窺視照樣會開始，可是同一次按壓不再切第二次
    d.up = false
    W.rest(chr)
    W.key, W.shift, W.used, W.commands = "Interact", true, nil, nil
    while not W.used do W.wait(50); W.step(chr) end
    check(W.commands[1][3].open and not d.up, "窺視開始前就按滿半秒：請伺服器掀開，回音還沒到")
    check(W.begin(ISMinidoracatCoverAnyPeekAction:new(chr, d)), "窺視照樣開始")
    W.step(chr)
    d.up = true
    for _ = 1, 14 do W.wait(50); W.step(chr) end
    W.key, W.shift = nil, nil
    W.step(chr)
    check(d.up and W.used == 1, "同一次按壓不再切第二次，布照伺服器說的開著")
    -- 按著的時候死掉、換了新角色：旗標不留在舊的身上，新的照常
    action = ISMinidoracatCoverAnyPeekAction:new(chr, d)
    d.up = false
    W.rest(chr)
    W.begin(action)
    W.key, W.shift = "Interact", true
    W.step(chr)
    action:stop()
    local other = W.player(10, 10)
    W.fire("OnPlayerUpdate", chr)
    W.fire("OnPlayerUpdate", other)
    check(chr.muted and not other.muted, "按著的時候有人用手把加入同一台：旗標不設在他身上")
    W.tick()
    check(not chr.muted, "同一格更新過別人，旗標照樣還給原來那個人")
    chr.dead = true
    local new = W.player(10, 10)
    W.step(new)
    check(not chr.muted and not new.muted, "換了角色：旗標兩邊都沒留")
    W.key, W.shift = nil, nil
    W.step(new)
    local function press()
        W.key, W.shift, W.used = "Interact", true, nil
        W.step(new)
        W.key, W.shift = nil, nil
        W.step(new)
        return W.used
    end
    for _ = 1, 12 do W.wait(50); W.step(new) end
    same(press(), 1, "新角色按一次：照常交給引擎")
    d.up = false
    action = ISMinidoracatCoverAnyPeekAction:new(new, d)
    check(W.begin(action), "新角色也能窺視")
    check(not press() and not d.up, "新角色窺視時按：不看了")
    W.lower(new)
    check(action.finished and not d.up, "新角色：放下就結束")
    return W
end)

scenario("窺視：系統時鐘往回調，收尾還是半秒", function()
    local W, chr, _, action = peeking("sp")
    local far = W.zombie(10, 5)
    W.begin(action)
    W.step(chr)
    chr.moving = true
    W.step(chr)
    W.sees = function(sq) return sq.y < 10 end
    W.wait(-3600000)
    W.step(chr)
    check(far.target == nil, "還在收尾：沒被發現")
    for _ = 1, 11 do W.wait(50); W.step(chr) end
    check(far.target == chr, "半秒後不再插手")
    return W
end)

scenario("窺視：剛結束又窺視，等上一次收尾完才開始", function()
    local W, chr, c, action = peeking("sp")
    local far = W.zombie(10, 5)
    W.begin(action)
    W.step(chr)
    chr.moving = true
    W.step(chr)
    chr.moving = nil
    local again = ISMinidoracatCoverAnyPeekAction:new(chr, c)
    local real = W.sees
    W.sees = function(sq) return sq.y < 10 end -- 布蓋了，引擎還當作看得到
    check(again:isValid() and again:waitToStart() and not again.finished, "收尾中：先等")
    for _, why in ipairs({ "walks", "moved", "aiming", "queued" }) do -- 等的時候改變主意
        local other = ISMinidoracatCoverAnyPeekAction:new(chr, c)
        other:waitToStart()
        local line = ISTimedActionQueue.getTimedActionQueue().queue
        if why == "walks" then chr.moving = true
        elseif why == "moved" then chr.x = 11.5
        elseif why == "aiming" then chr.aiming = true
        else line[1], line[2] = {}, {} end
        check(other:waitToStart() and other.finished and not c.open, why .. "：不等了，布沒動")
        chr.x, chr.moving, chr.aiming, line[1], line[2] = 10.5, nil, nil, nil, nil
    end
    for _ = 1, 5 do W.wait(50); W.step(chr) end
    check(again:waitToStart() and far.target == nil, "等的時候照樣沒被發現")
    W.sees = real
    for _ = 1, 6 do W.wait(50); W.step(chr) end
    check(not again:waitToStart() and W.begin(again) and c.open, "收尾完：開始")
    for _ = 1, 5 do W.step(chr) end
    check(far.target == nil, "第二次也沒被發現")
    return W
end)

scenario("窺視：走過去做完的那一刻，引擎還說他在走：照樣開始；下一次問還在走才取消", function()
    local last
    for _, still in ipairs({ false, true }) do
        local W, chr, c, action = peeking("sp")
        chr.moving = true
        check(action:isValid() and action:waitToStart() and not action.finished, "第一次問：等")
        chr.moving = still
        if still then check(action:waitToStart() and action.finished and not c.open, "還在走：不看了，布沒動")
        else check(W.begin(action) and c.open, "停下來了：開始") end
        last = W
    end
    return last
end)

scenario("多人：走進門、門關上又被隊友的遊戲打開：等他那邊走完再關，關好才往下做", function()
    local W, d, chr, walk, shut
    -- 站在門外選「遮起來」；open＝走過去之前門就開著
    local function enter(mode, open)
        W = world(mode)
        d, chr = W.door(10, 10, "N", GLASS, { open = open }), W.player(10, 9, FULL)
        W.queue = {}
        W.click(W.menu({ d }):getSubMenu(W.item(W.menu({ d }), "_Cover").subOption).options[1])
        walk, shut = W.queue[1], W.queue[2]
        return #W.queue
    end
    local function waits(ms) -- 每 50 毫秒問一次，問滿 ms：一直在等
        for _ = 1, ms / 50 do
            W.wait(50)
            if not shut:isValid() or not shut:waitToStart() or shut.finished then return false end
        end
        return true
    end
    -- 走路做完的當下先問下一個動作，門才關回去
    local function arrive() d.open = true; check(waits(50), "剛走過來、門還開著：等"); walk.arrive(); check(not d.open, "走到了：門關回去") end
    same(enter("sp"), 2, "單機：走過去就貼，不多等")
    same(enter("client", true), 2, "門本來就開著：照原樣留著，不關")
    same(enter("client"), 3, "多人：走過去之後先確定門關著")
    check(not waits(50) and not d.toggled, "本來就在屋裡，沒走過那扇門：不等")
    enter("client"); arrive()
    check(waits(300) and not waits(100) and d.toggled == 1, "關好了 0.3 秒沒再開：往下做，沒有多關")
    enter("client"); arrive()
    chr.twist = 1
    check(waits(700), "還在轉身：等")
    chr.twist = 0
    check(not waits(50), "轉好了：往下做")
    enter("client"); arrive()
    check(waits(100), "剛關上")
    d.open = true -- 隊友的遊戲替還沒進來的人偶打開
    check(waits(600) and d.open, "又開了：先不關，不然那邊還沒走完，又會打開")
    check(waits(100) and not d.open, "0.6 秒後關上")
    check(waits(250) and not waits(100) and d.toggled == 2, "這次關好了：往下做")
    enter("client"); arrive()
    local n = 0
    while n < 200 and not shut.finished do n = n + 1; d.open = true; waits(50) end
    check(shut.finished and d.toggled == 4 and n < 45, "一直被打開：再關三次就不試了，後面的自己看著辦（" .. n * 50 .. " 毫秒）")
    return W
end)

scenario("窺視到一半當掉：讀檔時蓋回去；真的掀開的不動", function()
    local W, chr, c, action = peeking("sp")
    local d = W.door(20, 10, "N", GLASS)
    chr.x = 20.5
    W.M.hang(chr, d, "tarp")
    W.tick()
    chr.x = 10.5
    W.begin(action)
    check(c.open and c.md.MinidoracatCoverAny.peek, "窺視中：留了記號")
    W.fire("LoadGridsquare", c.sq) -- 引擎把開著的樣子存進去了，重新讀到它
    check(not c.open and not c.md.MinidoracatCoverAny.peek, "窗：蓋回去，記號清掉")
    d.up, d.md.MinidoracatCoverAny.peek = true, true
    W.fire("LoadGridsquare", d.sq)
    check(not d.up and not d.md.MinidoracatCoverAny.peek, "門：蓋回去，記號清掉")
    c:put(true)
    d.up = true
    W.fire("LoadGridsquare", c.sq); W.fire("LoadGridsquare", d.sq)
    check(c.open and d.up, "真的掀開的：照原樣")
    local W2, chr2, c2, action2 = peeking("sp")
    W2.begin(action2)
    chr2.moving = true
    W2.step(chr2)
    check(not c2.md.MinidoracatCoverAny.peek, "正常結束：沒有留記號")
    local W3, _, c3, action3 = peeking("client")
    W3.begin(action3)
    check(not c3.md.MinidoracatCoverAny.peek, "多人：不留記號，伺服器那邊本來就蓋著")
    return W
end)

scenario("窺視：走到之前布被換掉或掀開就不做；存檔前先蓋回去；門也一樣", function()
    local W, chr, c, action = peeking("sp")
    c:put(true)
    check(not action:isValid(), "已經被掀開：不做")
    local line = ISTimedActionQueue.getTimedActionQueue().queue
    line[1], line[2] = action, {}
    check(action:isValid() and action:waitToStart() and action.finished and c.open, "已經被掀開、後面還排著別的事：讓過，引擎才不會連後面的一起清掉")
    line[1], line[2] = nil, nil
    c:put(false)
    c:getModData().MinidoracatCoverAny.t = 99
    check(not action:isValid(), "換了一片：不做")
    action = ISMinidoracatCoverAnyPeekAction:new(chr, c)
    local openingOf = W.M.openingOf
    W.M.openingOf = function() return nil, nil end
    check(not action:isValid(), "開口在還沒載入的隔壁格：不做")
    W.M.openingOf = openingOf
    W.begin(action)
    W.fire("OnSave")
    check(not c.open, "存檔時布是蓋著的")
    same(W.commands, nil, "單機不送指令")
    for _ = 1, 11 do W.wait(50); W.step(chr) end
    local d = W.door(20, 10, "N", GLASS)
    chr.x = 20.5
    W.M.hang(chr, d, "tarp")
    W.tick()
    local peek = ISMinidoracatCoverAnyPeekAction:new(chr, d)
    check(W.begin(peek) and d.up, "門：打開")
    W.step(chr)
    d.open = true
    W.step(chr)
    check(not d.up, "門被打開：蓋回去")
    check(not ISMinidoracatCoverAnyPeekAction:new(chr, d):isValid(), "開著的門不能窺視")
    return W
end)

-- 窗、旋轉門、沒有模型的旋轉門（flat）、推拉門各一扇，都貼紙板，人往北看；look()＝現在畫的是第幾格（0＝蓋著、1 和 2＝右手撥開、"open"＝掀開）。
-- 站在 11,10：這一格的紙板是第二套圖，窺視忘了換套就抓得到
local function lifting(kind)
    local W, w = world("sp")
    if kind == "window" then w = W.window(11, 10, "N", TALL)
    else w = W.door(11, 10, "N", kind == "slide" and "fixtures_doors_01_117" or GLASS, { flat = kind == "flat" }) end
    local chr = W.player(11, 10, FULL)
    W.M.hang(chr, w, "card")
    W.tick(3)
    W.sameMs = true -- 時鐘只跟著 tick 走：問幾次時間都不影響布走到哪
    local cover = kind == "window" and w:HasCurtains() or w
    local function look()
        local sprite = kind == "window" and cover.spr or w:getCurtainSprite()
        if kind == "swing" then
            local state = W.models[tonumber(sprite.name:match("(%d+)$"))]:match("^Base%.MinidoracatCoverAnyLong(%w*)_card[bc]?%d$")
            return state == "" and 0 or state == "Folded" and "open" or tonumber(state:match("^R(%d)$"))
        end
        local n, k = (kind == "window" and not sprite.name:find("_lift_") and sprite.name or sprite.art):match("_card[bc]?_(%d+)_?(%d*)$")
        return k ~= "" and tonumber(k) or n % 8 < 4 and 0 or "open"
    end
    -- 走 n 格、每格 50 毫秒，記下每格的樣子；手＝這時動畫播到第幾毫秒
    local hands = {}
    local function run(n)
        local seen = {}
        hands = {}
        for i = 1, n do
            W.frames(chr, 1)
            seen[i], hands[i] = look(), math.floor(chr.vars.MinidoracatCoverAny_PeekAt * 5760 + 0.5)
        end
        return table.concat(seen, " ")
    end
    return W, chr, cover, look, run, function() return table.concat(hands, " ") end
end

local function rest(W, chr) W.frames(chr, 11) end -- 上一次的收尾（500 毫秒）過完

scenario("窺視：手和布照同一個時間走，側邊撥開一條縫就停著，放下時倒著播", function()
    for _, kind in ipairs({ "window", "swing", "flat", "slide" }) do
        local W, chr, cover, look, run, hand = lifting(kind)
        -- 正在播的時候被存檔：寫進去的編號（自己這張、反面那張）要和平常一樣（IsoCurtain.java:141-154）
        local function saved(up)
            if kind ~= "window" then return end
            check(cover.spr.name == "MinidoracatCoverAny_lift_cardb_" .. (up and 6 or 2), "窗借的是這種材料、這個開合的那張")
            same(cover.spr.id, W.sprite(CURTAIN .. (up and 46 or 42)).id, (up and "掀開" or "蓋回去") .. "的途中存檔：寫的是原版編號，開合也對")
        end
        local function peek(n) -- 還在看的先走開，收尾完重新開始，走 n 格
            chr.moving = true
            W.step(chr)
            chr.moving = false
            rest(W, chr)
            local action = ISMinidoracatCoverAnyPeekAction:new(chr, cover)
            check(W.grab(action), kind .. "：開始")
            return action, run(n)
        end
        same(look(), 0, kind .. "：蓋著")
        local action = ISMinidoracatCoverAnyPeekAction:new(chr, cover)
        check(action:waitToStart() and action:waitToStart(), kind .. "：引擎還沒算要不要轉身，前兩次都等")
        for _, k in ipairs({ "_1$", "_2$" }) do
            W.slow = k
            check(action:waitToStart() == (kind ~= "swing"), kind .. "：途中的圖有一張還沒讀好就先等")
        end
        W.slow = nil
        check(not action:waitToStart(), kind .. "：讀好了就開始")
        local path
        action, path = peek(7)
        same(path, "0 0 0 0 0 0 0", kind .. "：手伸過去的時候布不動")
        same(hand(), "50 100 150 200 250 300 350", kind .. "：手在往前伸")
        check(not cover:isCurtainOpen(), kind .. "：手還沒碰到布，引擎那邊也還蓋著")
        same(run(1), 0 .. "", kind .. "：碰到布邊的那一格，引擎打開了，畫面還是蓋著的")
        check(cover:isCurtainOpen(), kind .. "：引擎打開了")
        saved(true)
        same(run(8), "0 1 1 1 2 2 2 2", kind .. "：手往旁邊撥，布跟著開一條縫，停在那裡")
        same(hand(), "450 500 550 600 650 700 750 800", kind .. "：手的時間和布是同一個")
        saved(true)
        -- 走開：手放掉，布自己落下，引擎馬上蓋好
        chr.moving = true
        W.step(chr)
        same(look(), 2, kind .. "：一放還是撥開的樣子，不先閃一下蓋著的")
        check(action.finished and not cover:isCurtainOpen(), kind .. "：引擎那邊當下就蓋著，動作也結束了")
        saved(false)
        same(run(5), "2 1 0 0 0", kind .. "：布自己落下")
        -- 自己說不看了：手扶著布放下，手回到身邊動作才結束
        action = peek(16)
        W.facing, W.key, W.shift = cover, "Interact", true
        W.step(chr)
        check(not cover:isCurtainOpen() and look() == 2 and not action.finished, kind .. "：按下去引擎就蓋好，畫面從撥開的樣子開始放")
        same(run(10), "2 1 1 0 0 0 0 0 0 0", kind .. "：手扶著布放下")
        same(hand(), "660 580 500 420 340 260 180 100 20 0", kind .. "：手和布倒著走同一段時間")
        check(action.finished, kind .. "：手收回來才結束")
        same(run(24), string.rep("0 ", 23) .. "0", kind .. "：一直按著也不會再打開")
        W.key, W.shift, W.facing = nil, nil, nil
        W.step(chr)
        same(look(), 0, kind .. "：放開也不動")
        -- 張望到一半才放下：先把臉轉回正面（手的時間快轉到最近的那一次），再放
        action = peek(37) -- 張望到 1.19 秒：臉轉到最旁邊
        action.over = true
        run(3)
        same(hand(), "890 660 580", kind .. "：先轉回來再放下")
        action = peek(73) -- 2.99 秒：離第二次朝正面（2.5 秒）比較近
        same(hand():match("%d+$"), "3650", kind .. "：張望到 3 秒")
        action.over = true
        run(2)
        same(hand(), "660 580", kind .. "：往近的那邊轉")
        action = peek(116)
        same(hand():match("%d+$"), "800", kind .. "：張望一圈 5 秒，接回圈頭")
        same(look(), 2, kind .. "：看完一圈還是停在那條縫")
        -- 剛撥到底就走開：從那一格落下
        _, path = peek(13)
        same(path:sub(-1), "2", kind .. "：剛撥到第二格")
        chr.moving = true
        same(run(3), "1 0 0", kind .. "：中途走開")
        -- 放下的途中又開了（多人：伺服器說別人真的掀開著）：馬上畫成掀開，不把放下播完
        action = peek(16)
        action.over = true
        run(2)
        same(look(), 1, kind .. "：開始放下")
        if kind == "window" then cover:syncIsoObject(true, 1) else cover:setCurtainOpen(true) end
        same(run(3), "open open open", kind .. "：又開了就停在掀開")
        check(action.finished, kind .. "：手也不扶了")
        if kind == "window" then cover:syncIsoObject(true, 0) else cover:setCurtainOpen(false) end
        -- 落下到一半，系統時鐘往回調
        peek(16)
        chr.moving = true
        run(2)
        W.wait(-3600000)
        rest(W, chr)
        same(look(), 0, kind .. "：時鐘往回調，最後還是蓋好的樣子")
        -- 遊戲卡住兩秒：手和布一起慢一拍，不會跳過去
        peek(9)
        W.wait(2000)
        W.step(chr)
        same(look(), 1, kind .. "：卡住之後接著播下一格")
        -- 存檔、又看一次、布被撕掉重貼：都不會停在半路
        action = peek(12)
        W.fire("OnSave")
        same(look(), 0, kind .. "：存檔時畫的是蓋著的那張")
        same(run(2), "0 0", kind .. "：存完也不再動")
        check(action.finished, kind .. "：存完就結束")
        peek(12)
        if kind ~= "window" then
            tear(chr, cover)
            W.wait(50)
            W.M.hang(chr, cover, "card")
            W.step(chr)
            same(look(), cover.up and "open" or 0, kind .. "：撕掉重貼，畫的是新的那片")
        end
        same(#W.faults, 0, kind .. "：沒有引擎例外")
    end
    return world("sp")
end)

scenario("窺視：沒有模型的旋轉門，西牆從外面看的那張在布打開時會畫偏，用墊回來的那份", function()
    local W = world("sp")
    local door = W.door(10, 10, "W", GLASS, { flat = true })
    W.M.hang(W.player(9, 10, FULL), door, "card")
    W.tick(3)
    local function art(i) return W.sprite((door:getCurtainSprite().name:gsub("%d+$", i))).art end
    for k = 0, 2 do
        W.M.lift(door, k, true)
        same(art(5), "MinidoracatCoverAny_card_13_" .. k, "打開的那張，第 " .. k .. " 格")
        same(art(1), "MinidoracatCoverAny_card_9" .. (k > 0 and "_" .. k or ""), "蓋著的那張，第 " .. k .. " 格")
    end
    W.M.lift(door, nil)
    same(art(5), "MinidoracatCoverAny_card_13", "看完換回掀開的圖")
    return W
end)

scenario("窺視：停在那條縫時門被打開，布馬上跟著門走，不在開著的門上慢慢落下", function()
    for _, kind in ipairs({ "swing", "flat", "slide" }) do
        for _, how in ipairs({ "別人開的", "自己按鍵開的" }) do -- 自己按鍵時引擎先把動作清掉，門才開
            local W, chr, cover, look = lifting(kind)
            local action = ISMinidoracatCoverAnyPeekAction:new(chr, cover)
            W.begin(action)
            W.frames(chr, 8)
            same(look(), 2, kind .. "，" .. how .. "：停在那條縫")
            if how == "自己按鍵開的" then action:stop() end
            cover.open = true
            W.step(chr)
            check(action.finished or how == "自己按鍵開的", kind .. "，" .. how .. "：結束")
            check(look() == 0 and not cover:isCurtainOpen(), kind .. "，" .. how .. "：當下就是蓋著的樣子")
        end
    end
    return world("sp")
end)

scenario("窺視：停在那條縫時隊友真的掀開同一片布，還在看就補回那條縫，看完照伺服器說的", function()
    local W, chr, c, action = peeking("client")
    W.begin(action)
    W.frames(chr, 8)
    local slit = c.spr
    check(slit.name == "MinidoracatCoverAny_lift_card_6" and slit.art == "MinidoracatCoverAny_card_2_2", "停在那條縫")
    c:syncIsoObject(true, 1)
    check(c.spr ~= slit, "引擎換成整片掀開的圖")
    W.tick()
    check(c.spr == slit and slit.art == "MinidoracatCoverAny_card_2_2" and not action.finished, "還在看：補回那條縫")
    local drawn = W.sent.redraw
    W.frames(chr, 5)
    same(W.sent.redraw, drawn, "沒人再動就不重畫")
    chr.moving = true
    W.step(chr)
    same(W.commands[1][2], "peeked", "看完問伺服器")
    c:syncIsoObject(true, 1)
    W.tick()
    check(c.open and c.spr.name == "MinidoracatCoverAny_card_6", "伺服器說真的掀開著：馬上畫成掀開")
    return W
end)

scenario("窺視：手還沒碰到布就取消，等於什麼都沒做過", function()
    for _, mode in ipairs({ "sp", "client" }) do
        for _, how in ipairs({ "moving", "aiming", "stop", "key", "click", "save", "folded" }) do
            local W, chr, c, action = peeking(mode)
            local far = W.zombie(10, 5)
            check(W.grab(action), "開始")
            W.frames(chr, 4)
            check(not c.open, mode .. "，" .. how .. "：手還在路上，布沒動")
            if how == "stop" then action:stop()
            elseif how == "key" then W.facing, W.key, W.shift = c, "Interact", true
            elseif how == "click" then toggle(W, "click", chr, c) -- 分不出想掀開還是不看了：當作不看了
            elseif how == "save" then W.fire("OnSave")
            elseif how == "folded" then toggle(W, "key", chr, c) -- 這時選單寫的是「掀開」：照做
            else chr[how] = true end
            W.lower(chr)
            check(action.finished or how == "stop", mode .. "，" .. how .. "：結束")
            W.finish()
            check(c.open == (how == "folded"), mode .. "，" .. how .. (how == "folded" and "：真的掀開" or "：布還蓋著"))
            check(not c.md.MinidoracatCoverAny.peek, mode .. "，" .. how .. "：沒有留記號")
            for _, cmd in ipairs(W.commands or {}) do check(cmd[2] ~= "peeked", mode .. "，" .. how .. "：不用問伺服器") end
            W.key, W.shift = nil, nil
            W.step(chr)
            check(how == "folded" or far.target == nil, mode .. "，" .. how .. "：殭屍沒看到")
            chr.moving, chr.aiming = nil, nil
            check(how == "folded" or W.begin(ISMinidoracatCoverAnyPeekAction:new(chr, c)) and c.open, mode .. "，" .. how .. "：馬上又可以窺視")
        end
    end
    return world("sp")
end)

scenario("窺視：背對著窗，轉過去了才開始伸手", function()
    local W, chr, c, action = peeking("sp")
    chr.turns = 3
    ISTimedActionQueue.getTimedActionQueue(chr).queue[1] = action
    local waited = 0
    while action:waitToStart() and waited < 20 do
        waited = waited + 1
        W.step(chr)
    end
    same(waited, 5, "還在轉身就等，轉好才開始")
    check(W.begin(action) and c.open, "轉好之後照常窺視")
    -- 蹲著轉身會被動畫往後帶，跨到隔壁那格；本來就站在格子邊的，一格就跨出去
    for _, y in ipairs({ 10.85, 10.99 }) do
        W = world("sp")
        local w
        w, chr = W.window(10, 10, "N"), W.player(10, 10, FULL)
        W.M.hang(chr, w, "card")
        W.tick(3)
        chr.y, chr.turns, chr.drift = y, 6, 0.06
        action = ISMinidoracatCoverAnyPeekAction:new(chr, w:HasCurtains())
        ISTimedActionQueue.getTimedActionQueue(chr).queue[1] = action
        waited = 0
        while action:waitToStart() and not action.finished and waited < 20 do
            waited = waited + 1
            W.step(chr)
        end
        check(waited > 5 and not action.finished and chr.y == y, "離牆 " .. y - 10 .. " 格，轉身時被動畫帶走：放回原地，照樣開始")
        check(W.begin(action) and w:HasCurtains().open and math.abs(chr.y - 10.5) < 1e-9, "離牆 " .. y - 10 .. " 格：照樣滑到布邊")
    end
    return W
end)

scenario("窺視：旋轉門往哪邊看，就用那隻手撥開的模型", function()
    for _, c in ipairs({ { "N", 10, 10, "R2" }, { "N", 10, 9, "L2" }, { "W", 10, 10, "L2" }, { "W", 9, 10, "R2" } }) do
        local W = world("sp")
        local d, chr = W.door(10, 10, c[1], GLASS), W.player(c[2], c[3], FULL)
        W.M.hang(chr, d, "bag")
        W.tick(3)
        W.begin(ISMinidoracatCoverAnyPeekAction:new(chr, d))
        W.frames(chr, 6)
        local slot = tonumber(d:getCurtainSprite().name:match("(%d+)$"))
        for i = slot - slot % 8, slot - slot % 8 + 7 do -- 引擎照開合、內外挑其中一張
            check(W.models[i]:find("^Base%.MinidoracatCoverAnyLong" .. c[4] .. "_bag%d$"), c[1] .. " 牆，人在 " .. c[2] .. "," .. c[3] .. "：" .. W.models[i])
        end
        W.M.lift(d, 2, c[4] == "R2")
        check(W.models[slot]:find(c[4] == "R2" and "L2" or "R2", 1, true), "同一格換另一隻手，模型也換：" .. W.models[slot])
    end
    return world("sp")
end)

scenario("窺視：伸手時滑到布邊剛好在手邊的位置，正對著牆；縫開在座標大的那邊", function()
    -- 牆在 (10,10) 的北邊或西邊；人在牆的哪一側 → 站到哪裡、用哪隻手。小窗的布邊在 0.76，寬的在 0.94
    for _, c in ipairs({
        { "N", 10, 10, nil, 10.385, 10.5, "往北看，小窗", "right" }, { "N", 10, 9, nil, 10.385, 9.5, "往南看，小窗", "left" },
        { "W", 10, 10, nil, 10.5, 10.385, "往西看，小窗", "left" }, { "W", 9, 10, nil, 9.5, 10.385, "往東看，小窗", "right" },
        { "N", 10, 10, "walls_commercial_01_17", 10.565, 10.5, "往北看，高窗", "right" }, { "N", 10, 9, "walls_commercial_01_17", 10.565, 9.5, "往南看，高窗", "left" },
    }) do
        local W = world("sp")
        local w, chr = W.window(10, 10, c[1], c[4]), W.player(c[2], c[3], FULL)
        W.M.hang(chr, w, "card")
        W.tick(3)
        chr.x, chr.y = c[2] + 0.2, c[3] + 0.7
        local action = ISMinidoracatCoverAnyPeekAction:new(chr, w:HasCurtains())
        check(W.grab(action), c[7] .. "：開始")
        same(chr.vars.MinidoracatCoverAny_PeekHand, c[8], c[7] .. "：用哪隻手")
        check(c[1] == "N" and chr.faced[1] == chr.x and chr.faced[2] == 10 or c[1] == "W" and chr.faced[1] == 10 and chr.faced[2] == chr.y, c[7] .. "：正對著牆")
        local wall = chr.dir
        local function off() return math.abs((chr.body - wall + 540) % 360 - 180) end
        chr.body = wall + 14
        W.frames(chr, 1)
        check(math.abs(chr.x - c[2] - 0.2) <= 0.0751 and math.abs(chr.y - c[3] - 0.7) <= 0.0751, c[7] .. "：慢慢滑，不是瞬間移動")
        check(math.abs(off() - 4) < 1e-6, c[7] .. "：慢慢轉，不是一下轉正")
        W.frames(chr, 7)
        check(math.abs(chr.x - c[5]) < 1e-9 and math.abs(chr.y - c[6]) < 1e-9, c[7] .. "：滑到位")
        check(off() < 1e-6, c[7] .. "：身體轉正了")
        chr.x = chr.x + 0.01
        W.frames(chr, 3)
        check(math.abs(chr.x - c[5] - 0.01) < 1e-9, c[7] .. "：碰到布之後不再挪人")
    end
    -- 正前方那格有家具：站在旁邊那格斜著看，不挪
    local W = world("sp")
    local w, chr = W.window(10, 10, "N"), W.player(10, 10, FULL)
    W.M.hang(chr, w, "card")
    W.tick(3)
    chr.x = 11.4
    check(W.begin(ISMinidoracatCoverAnyPeekAction:new(chr, w:HasCurtains())) and w:HasCurtains().open, "站在旁邊那格：照樣窺視")
    check(chr.x == 11.4 and chr.y == 10.5 and chr.faced == "object", "站在旁邊那格：不挪，面向窗")
    for _, why in ipairs({ "站在樓梯上", "那裡停著車" }) do
        W = world("sp")
        w, chr = W.window(10, 10, "N"), W.player(10, 10, FULL)
        W.M.hang(chr, w, "card")
        W.tick(3)
        chr.x = 10.2
        if why == "站在樓梯上" then chr.z = 0.6 else chr.blocked = true end
        check(W.begin(ISMinidoracatCoverAnyPeekAction:new(chr, w:HasCurtains())) and w:HasCurtains().open, why .. "：照樣窺視")
        check(chr.x == 10.2 and chr.y == 10.5 and chr.faced == "object", why .. "：不挪，面向窗")
    end
    return W
end)

scenario("窺視：隊友等人滑到位、手碰到布了才看到姿勢，手也是同一隻", function()
    for _, door in ipairs({ false, true }) do
        local W, chr, _, action = peeking("client", door)
        local tag = door and "門" or "窗"
        chr.x, chr.y = 10.1, 10.9
        check(W.grab(action), tag .. "：開始")
        W.frames(chr, 7)
        check(#action.told == 1 and action.told[1].hand == nil, tag .. "：手還在伸，人還在滑：不說哪隻手，隊友那邊什麼都不播")
        W.frames(chr, 5)
        local shown = action.told[2] or { x = 0, y = 0 }
        check(#action.told == 2 and shown.hand == "right", tag .. "：碰到布：再送一次，這次說了哪隻手")
        check(math.abs(shown.x - (door and 10.575 or 10.385)) < 0.01 and math.abs(shown.y - 10.5) < 0.01, tag .. "：送的是滑到位之後的位置")
        check(chr.vars.PerformingAction == "MinidoracatCoverAny_Peek" and chr.vars.MinidoracatCoverAny_PeekHand == "right" and chr.vars.MinidoracatCoverAny_PeekHere == true, tag .. "：自己這邊還是同一個姿勢")
    end
    local W, chr, _, action = peeking("client")
    W.grab(action)
    W.frames(chr, 3)
    chr.moving = true
    W.frames(chr, 8)
    check(action.finished and #action.told == 1, "手還沒碰到布就走開：隊友從頭到尾沒看到姿勢")
    W.frames(chr, 50)
    check(#action.told == 1, "什麼都沒送出去：事後也不用再說結束")
    W, chr, _, action = peeking("sp")
    W.begin(action)
    chr.moving = true
    W.frames(chr, 50)
    same(#action.told, 1, "單機：不用再送")
    -- 碰到布之後幾毫秒走開；兩秒後還在做別的動作（busy）、還在看（stays），就等做完、看完。後面排著、正在走過去的（walks）不用等
    for _, c in ipairs({ { 0 }, { 300 }, { 1500 }, { 300, "busy" }, { 0, "stays" }, { 300, "walks" } }) do
        W, chr, _, action = peeking("client")
        W.begin(action)
        W.frames(chr, c[1] / 50)
        local tag = "碰到布 " .. c[1] .. " 毫秒後" .. (c[2] == "stays" and "還在看" or "走開") .. (c[2] == "busy" and "，去做別的動作" or c[2] == "walks" and "，走去做別的事" or "")
        local waits = c[2] == "busy" or c[2] == "stays"
        chr.moving = c[2] ~= "stays"
        W.frames(chr, 36 - c[1] / 50) -- 假時鐘每問一次就走 1 毫秒，留點餘裕
        check(#action.told == 2 and action.finished == (c[2] ~= "stays" or nil), tag .. "：還不到兩秒，不急著說")
        if c[2] == "busy" then chr.vars.IsPerformingAnAction = true end
        if c[2] == "walks" then ISTimedActionQueue.getTimedActionQueue().queue[1] = {} end
        W.frames(chr, 5)
        local over = action.told[3]
        check(waits and not over or not waits and over and over.over, tag .. "：兩秒後" .. (waits and "先不" or "") .. "再說一次結束")
        if c[2] == "busy" then
            check(chr:isPerformingAnAction(), tag .. "：那個動作沒有被停掉")
            chr.vars.IsPerformingAnAction = false
        end
        if c[2] == "walks" then ISTimedActionQueue.getTimedActionQueue().queue[1] = nil end
        chr.moving = true
        W.frames(chr, 60)
        same(#action.told, 3, tag .. "：做完了，只說一次")
    end
    -- 剛碰到布就換一扇再看：等隊友那邊收乾淨才開始（多人一共兩秒）。早就碰過布的、單機、換了新角色的都不用等，收好布就能看
    for _, c in ipairs({ { "client", 100, true }, { "client", 3000, false }, { "sp", 100, false }, { "client", 100, false, "new" } }) do
        W, chr, _, action = peeking(c[1])
        W.begin(action)
        W.frames(chr, c[2] / 50)
        action:stop()
        local who, waited = c[4] and W.player(10, 10, FULL) or chr, 0
        chr.vars.IsPerformingAnAction = c[4] ~= nil -- 死的時候旗標可能還留著
        local again = ISMinidoracatCoverAnyPeekAction:new(who, W.w:HasCurtains())
        ISTimedActionQueue.getTimedActionQueue().queue[1] = again
        while again:waitToStart() and waited < 5000 do
            waited = waited + 50
            W.frames(who, 1)
        end
        local tag = (c[1] == "sp" and "單機" or "多人") .. "：碰到布 " .. c[2] .. " 毫秒後不看了，" .. (c[4] and "換了新角色" or "馬上") .. "再看：等 " .. waited .. " 毫秒"
        if c[3] then check(not again.finished and waited > 1700 and waited < 2000 and action.told[3] and action.told[3].over, tag .. "，隊友那邊說過結束了才開始")
        else check(not again.finished and waited < 700, tag .. "，收好就開始") end
    end
    return W
end)

scenario("窺視的動作節點：自己、隊友、隊友還在等的時候，引擎各挑中對的那一個", function()
    local P, nodes = "MinidoracatCoverAny_Peek", {}
    for _, name in ipairs({ "", "Left", "Lift", "LiftLeft", "Wait" }) do
        local file = assert(io.open(MOD .. "/AnimSets/player/actions/" .. P .. name .. ".xml", "rb"))
        local node = { name = name, body = file:read("*a"), want = {}, n = 0 }
        file:close()
        for key, value in node.body:gmatch("<m_Conditions>%s*<m_Name>([^<]+)</m_Name>%s*<m_Type>[^<]+</m_Type>%s*<m_Value>([^<]+)</m_Value>") do
            node.want[key], node.n = value, node.n + 1
        end
        nodes[#nodes + 1] = node
    end
    -- 條件都符合的裡面挑條件最多的，一樣多就一起播；一個都沒有會播原版的舉手投降（AnimState.java:40-53、actions/default-fallback.xml）
    local function picked(hand, here)
        local vars, most, out = { PerformingAction = P, [P .. "Hand"] = hand, [P .. "Here"] = here }, 0, {}
        for _, node in ipairs(nodes) do
            local fits = node.n >= most
            for key, value in pairs(node.want) do fits = fits and vars[key] == value end
            if fits then
                if node.n > most then out = {} end
                most, out[#out + 1] = node.n, "[" .. node.name .. "]"
            end
        end
        return table.concat(out)
    end
    for hand, side in pairs({ right = "", left = "Left" }) do
        same(picked(hand, "true"), "[Lift" .. side .. "]", hand .. "：自己看到的")
        same(picked(hand, nil), "[" .. side .. "]", hand .. "：隊友看到的")
    end
    same(picked(nil, nil), "[Wait]", "手還沒碰到布，隊友那邊")
    local wait, covers = nodes[5].body, 0
    for weight in wait:gmatch("<weight>([%d.]+)</weight>") do covers = covers + tonumber(weight) end
    check(covers == 0 and select(2, wait:gsub("<boneName>", "")) == select(2, wait:gsub("<weight>", "")), "等的時候一根骨頭也不套：人偶照常走路、轉身")
    return world("sp")
end)

scenario("窺視：換看另一扇時等前一扇蓋好；裝了第一人稱 MOD 就不播", function()
    local W, chr, cover, look = lifting("window")
    local second = W.window(12, 10, "N", TALL)
    chr.x = 12.5
    W.M.hang(chr, second, "card")
    W.tick(3)
    chr.x = 10.5
    W.begin(ISMinidoracatCoverAnyPeekAction:new(chr, cover))
    W.frames(chr, 14)
    chr.moving = true
    W.frames(chr, 2)
    chr.moving, chr.x = false, 12.5
    local other = ISMinidoracatCoverAnyPeekAction:new(chr, second:HasCurtains())
    check(not W.begin(other) and look() == 1, "第一扇還在蓋回去：第二扇先等")
    rest(W, chr)
    check(W.begin(other) and look() == 0, "第一扇蓋好了：第二扇才開始")
    W = world("sp", nil, true)
    local w = W.window(10, 10, "N", TALL)
    chr = W.player(10, 10, FULL)
    W.M.hang(chr, w, "card")
    W.tick(3)
    W.begin(ISMinidoracatCoverAnyPeekAction:new(chr, w:HasCurtains()))
    W.step(chr)
    check(w:HasCurtains().spr.name:find("^MinidoracatCoverAny_card[bc]?_%d+$") and w:HasCurtains().open, "第一人稱：直接換成掀開的圖")
    return W
end)

scenario("門布的模型：掛上去就先讀好，換材料再讀一次", function()
    local W = world("sp")
    local d, chr = W.door(10, 10, "N", GLASS), W.player(10, 10, FULL)
    W.M.hang(chr, d, "bag")
    W.tick()
    for _, state in ipairs({ "", "Folded", "R1", "R2", "L1", "L2" }) do check(W.preloaded["Base.MinidoracatCoverAnyLong" .. state .. "_bag0"], "垃圾袋 " .. state) end
    tear(chr, d)
    d:addSheet(chr)
    W.tick()
    check(W.preloaded["Base.MinidoracatCoverAnyLong_fit0"] and W.preloaded["Base.MinidoracatCoverAnyLongFolded_fit0"], "原版床單：蓋著和拉開的")
    return W
end)

scenario("窺視完問伺服器：真的掀開著才重送，亂給的不理", function()
    local W = world("server")
    local w, d, chr = W.window(10, 10, "N"), W.door(12, 10, "N", GLASS), W.player(10, 10, FULL)
    W.M.hang(chr, w, "card")
    chr.x = 12.5
    W.M.hang(chr, d, "tarp")
    local c = w:HasCurtains()
    local mine, his = W.M.coverOf(c).t, W.M.coverOf(d).t
    local function ask(x, t, z)
        W.wait(100)
        W.fire("OnClientCommand", "MinidoracatCoverAny", "peeked", chr, { x = x, y = 10, z = z or 0, t = t })
    end
    ask(10, mine); ask(12, his)
    same(W.sent.curtainState, nil, "蓋著：不用送")
    c:put(true)
    d.up = true
    ask(10, mine)
    same(W.sent.curtainState, 1, "窗的布被人掀開了：重送")
    ask(12, his)
    same(W.sent.curtainState, 2, "門的布被人掀開了：重送")
    check(c.open and d.up, "伺服器這邊不變")
    W.fire("OnClientCommand", "MinidoracatCoverAny", "peeked", chr, { x = 12, y = 10, z = 0, t = his })
    same(W.sent.curtainState, 2, "馬上又問：不理")
    table.insert(c.sq.objs, 1, W.board(10, 10, "N")) -- 途中有人釘了木板：排在布前面，布的順序就變了
    ask(10, mine)
    same(W.sent.curtainState, 3, "同一格多了木板：照樣找得到")
    W.options.AllowPeek = false
    ask(10, mine)
    W.options.AllowPeek = nil
    same(W.sent.curtainState, 4, "窺視剛被關掉：正在看的人蓋回去之後一樣要拿到真的狀態")
    chr.x = 15.5
    ask(10, mine)
    chr.x, chr.z = 12.5, 1
    ask(10, mine)
    chr.z = 0
    same(W.sent.curtainState, 4, "離超過 5 格、不同樓層：不理")
    ask(10, mine + 1); ask(10, his); ask(11, mine)
    W.fire("OnClientCommand", "other", "peeked", chr, {})
    same(W.sent.curtainState, 4, "換過一片了、不是那一片、那一格沒有布、別的 MOD 的指令：不理")
    ask("10", mine); ask(nil, mine); ask(10, tostring(mine)); ask(10, nil); ask({}, true)
    ask(10.5, mine); ask(math.huge, 0); ask(0 / 0, 0)
    W.fire("OnClientCommand", "MinidoracatCoverAny", "peeked", chr, nil)
    same(W.sent.curtainState, 4, "型別不對、少欄位、小數、無限大：不理，也不出錯")
    return W
end)

scenario("整排貼上", function()
    local W = world("sp")
    local gates = {}
    for i = 0, 3 do gates[i + 1] = W.door(10 + i, 10, "N", "walls_garage_02_" .. (i == 0 and 51 or i == 3 and 53 or 52)) end
    local chr = W.player(13, 10, { ["Base.Garbagebag"] = 7, ["Base.DuctTape"] = 1 })
    local menu = W.menu({ gates[2] })
    same(menu.options[2].name, "ContextMenu_MinidoracatCoverAny_Row|4", "車庫門 4 片")
    local bags = W.pick(menu, "bag", 2)
    check(bags.notAvailable and bags.name:find("x8"), "差一個垃圾袋：變灰，寫 x8")
    chr.inv:AddItem("Base.Garbagebag")
    menu = W.menu({ gates[2] })
    bags = W.pick(menu, "bag", 2)
    check(not bags.notAvailable, "材料夠了")
    W.click(bags)
    check(W.queue[2].item == gates[4], "從離人近的那頭開始")
    local n = 0
    for i, a in ipairs(W.queue) do if not a.walk then a.character.x = a.item.sq.x + 0.5; if a:isValid() and a:complete() then n = n + 1 end end end
    same(n, 4, "4 片都貼上")
    same(count(chr, "Base.Garbagebag"), 0, "用掉 8 個垃圾袋")
    same(uses(chr), 0, "用掉 4 格膠帶")
    -- 推拉門與兩旁的固定玻璃；其中一片已經遮了
    local all = {}
    for i, n2 in ipairs({ 113, 113, 117, 113 }) do
        all[i] = n2 == 117 and W.door(30 + i, 10, "N", "fixtures_doors_01_117") or W.window(30 + i, 10, "N", "fixtures_doors_01_113")
    end
    W.window(30, 10, "N", SMALL)
    local p = W.player(31, 10, FULL)
    W.M.hang(p, all[1], "tarp")
    same(#W.M.row(p, all[3]), 3, "推拉門那排：扣掉已經遮的，不含隔壁一般的窗")
    same(W.M.row(p, all[3])[1], all[2], "從近的排起")
    same(#W.M.row(p, W.window(40, 10, "N")), 0, "一般的窗沒有整排")
    return W
end)

-- 木板 -----------------------------------------------------------------------------------------------
-- 圖塊怎麼排寫在 scripts/covers/build.py 開頭，這裡另外照它算一次。planks＝幾片，或 "metal"、"bar"；worn＝完好 0、裂了 1、快斷 2
local HOLES, FACES = { "small", "mid", "tall", "full", "high", "wideL", "wideR", "door", "slide" }, { "W", "E", "N", "S" }
local function nailed(hole, face, planks, worn)
    local h, f
    for i, v in ipairs(HOLES) do if v == hole then h = i - 1 end end
    for i, v in ipairs(FACES) do if v == face then f = i - 1 end end
    if type(planks) == "number" then return "MinidoracatCoverAny_wood_" .. h * 48 + f * 12 + (planks - 1) * 3 + worn end
    return "MinidoracatCoverAny_metal_" .. h * 24 + f * 6 + (planks == "bar" and 3 or 0) + worn
end
local function load(W, x, y) W.fire("LoadGridsquare", W.square(x, y)) end

scenario("木板：每種開口、每一面、幾片、破到哪裡，都換成對的那張", function()
    local W = world("sp")
    local M = W.M
    local tile = { small = SMALL, door = "fixtures_doors_01_0", slide = "fixtures_doors_01_117" }
    for group, digits in pairs(M.OPENINGS) do
        for i = 1, #digits do
            local shape = M.SHAPES[tonumber(digits:sub(i, i)) + 1]
            tile[shape] = tile[shape] or group .. "_" .. i - 1
        end
    end
    local STATES = { -- 剩多少 → 第幾段。門檻是剩八成、四成，剛好等於就算過了；木板看最外面那片，超過滿格的算滿格
        { 1, 1000, 0 }, { 1, 1500, 0 }, { 2, 801, 0 }, { 3, 800, 1 }, { 4, 401, 1 }, { 4, 400, 2 }, { 2, 1, 2 },
        { "metal", 5000, 0 }, { "metal", 4001, 0 }, { "metal", 4000, 1 }, { "metal", 2001, 1 }, { "metal", 2000, 2 },
        { "bar", 3000, 0 }, { "bar", 2401, 0 }, { "bar", 2400, 1 }, { "bar", 1201, 1 }, { "bar", 1200, 2 },
    }
    local all, wrong = {}, {}
    for h, hole in ipairs(HOLES) do
        for f, face in ipairs(FACES) do
            for i, s in ipairs(STATES) do
                local x, y, side = i * 4, (h * 4 + f) * 4, (face == "N" or face == "S") and "N" or "W"
                if h > 7 then W.door(x, y, side, tile[hole]) else W.window(x, y, side, tile[hole]) end
                local left = { [s[1]] = s[2] }
                if type(s[1]) == "number" then
                    for k = 1, s[1] - 1 do left[k] = 1000 end
                    left = { planks = left }
                end
                local b = W.board(face == "E" and x - 1 or x, face == "S" and y - 1 or y, face, left)
                load(W, b.sq.x, b.sq.y)
                all[#all + 1] = { b, nailed(hole, face, s[1], s[3]) }
            end
        end
    end
    W.tick()
    for _, v in ipairs(all) do if v[1].spr.name ~= v[2] then wrong[#wrong + 1] = v[2] .. "←" .. v[1].spr.name end end
    same(#all, 9 * 4 * 17, "9 種開口、4 面、17 種狀態")
    same(table.concat(wrong, " "), "", "一張不差")
    for n = 0, 431 do if not inPack("MinidoracatCoverAny_wood_" .. n) then wrong[#wrong + 1] = "wood_" .. n end end
    for n = 0, 215 do if not inPack("MinidoracatCoverAny_metal_" .. n) then wrong[#wrong + 1] = "metal_" .. n end end
    same(table.concat(wrong, " "), "", "圖包裡 432 張木板、216 張鐵板和鐵條都在")
    return W
end)

scenario("木板：被引擎換回原版的圖，畫出來之前就換回來", function()
    local W = world("sp")
    local w = W.window(10, 10, "N")
    local b = W.board(10, 10, "N", { planks = { 1000, 1000, 30 } })
    load(W, 10, 10)
    W.tick()
    same(b.spr.name, nailed("small", "N", 3, 2), "三片，最外面那片快斷了")
    b:Damage(30)
    same(b.spr.name, "carpentry_01_11", "斷了一片，引擎換成原版兩片的圖")
    W.tick(1, 1)
    same(b.spr.name, nailed("small", "N", 2, 0), "同一格就換回來，露出來的那片是好的")
    b:addPlank()
    W.tick(1, 1)
    same(b.spr.name, nailed("small", "N", 3, 0), "補一片也是")
    b:Damage(250)
    W.tick(1, 1)
    same(b.spr.name, nailed("small", "N", 3, 0), "受傷不會觸發引擎換圖：下次輪到才看")
    W.tick(4)
    same(b.spr.name, nailed("small", "N", 3, 1), "0.1 秒內看得到裂痕")
    w.spr = getSprite(TALL)
    W.tick(65)
    check(b.spr.name ~= nailed("small", "N", 3, 1), "開口被換成別種大小：2 秒內跟著變")
    b.sq:transmitRemoveItemFromSquare(b)
    b.getNumPlanks = function() error("還在看已經不在的木板") end
    W.tick(10)
    check(b:getObjectIndex() < 0, "拿掉之後就不再看它")
    return W
end)

scenario("木板：單機自己釘的當場換；引擎偷偷釘的（避難屋）3 秒內換", function()
    local W = world("sp")
    local w, d, sq = W.window(10, 10, "N"), W.door(20, 10, "W", "fixtures_doors_01_0"), W.square(10, 9)
    for i = 1, 170 do W.window(100 + i, 10, "N"); load(W, 100 + i, 10) end -- 輪流問門窗要 170 格以後才輪到下面兩個
    load(W, 10, 10); load(W, 20, 10)
    local made = BuildRecipeCode.barricade.OnCreate({ thumpable = { getSquare = function() return sq end }, facing = "S" })
    check(made.objectAlreadyTransmitted and made.board, "原版的回傳值照樣傳出去")
    W.tick()
    same(made.board.spr.name, nailed("small", "S", 1, 0), "釘在外面的，下一格就換")
    BuildRecipeCode.barricade.OnCreate({ thumpable = { getSquare = function() return sq end }, facing = "S" })
    W.tick(1, 1)
    same(made.board.spr.name, nailed("small", "S", 2, 0), "再釘一片")
    local crate = W.crate(30, 10, "N")
    load(W, 30, 10)
    crate.getBarricadeOnSameSquare = function() error("玩家蓋的牆、木箱也在輪流問") end
    local a, b = W.board(20, 10, "W"), W.board(19, 10, "E", { metal = 5000 })
    W.tick(180, 16)
    same(a.spr.name .. " " .. b.spr.name, nailed("door", "W", 1, 0) .. " " .. nailed("door", "E", "metal", 0), "門的兩面都看得到")
    local c = W.board(10, 10, "N")
    W.tick(90, 33)
    same(c.spr.name, nailed("small", "N", 1, 0), "一秒只畫 30 格的電腦也是 3 秒內")
    local slow = 0
    for round = 1, 4 do -- 輪到第幾扇的時候卸掉，每次不一樣
        local far, late = {}, {}
        for i = 1, 100 do far[i] = W.window(round * 1000 + i, 10, "N").sq; load(W, round * 1000 + i, 10) end
        for i = 1, 20 do W.window(round * 1000 + 200 + i, 10, "N"); load(W, round * 1000 + 200 + i, 10); late[i] = W.board(round * 1000 + 200 + i, 10, "N") end
        for _, s in ipairs(far) do s.gone = true end
        W.tick(30, 100)
        for _, o in ipairs(late) do if o.spr.name ~= nailed("small", "N", 1, 0) then slow = slow + 1 end end
    end
    same(slow, 0, "走遠了，一次卸掉 100 扇門窗：剩下的還是 3 秒內輪到")
    w.sq.gone, d.sq.gone = true, true
    W.tick(400, 16)
    d.getBarricadeOnSameSquare = function() error("還在問已經卸載的門") end
    W.tick(400, 16)
    same(#W.faults, 0, "卸載之後就不再問")
    return W
end)

scenario("木板：同一扇又貼布，各畫各的", function()
    local W = world("sp")
    local M = W.M
    for i, o in ipairs({ W.window(10, 10, "N"), W.door(20, 10, "N", GLASS) }) do
        local x, hole, chr = i * 10, i == 1 and "small" or "door", W.player(i * 10, 10, FULL)
        local function cloth()
            local c = i == 1 and o:HasCurtains() or o
            return c, i == 1 and c.spr.name or W.models[tonumber(o:getCurtainSprite().name:match("(%d+)$"))]
        end
        check(M.hang(chr, o, "news"), "先貼布")
        local b = W.board(x, 10, "N", { planks = { 1000, 700 } })
        load(W, x, 10)
        W.tick()
        local c, plain = cloth()
        check(plain:find("_news[bc]?_?%d+$"), "布是報紙：" .. plain)
        same(b.spr.name, nailed(hole, "N", 2, 1), "木板是裂了的兩片")
        M.lift(c, 1)
        check(select(2, cloth()) ~= plain, "窺視：布撥開")
        same(b.spr.name, nailed(hole, "N", 2, 1), "木板沒變")
        M.lift(c, nil)
        same(select(2, cloth()), plain, "蓋回去")
        b:Damage(700)
        W.tick(1, 1)
        same(b.spr.name, nailed(hole, "N", 1, 0), "打掉一片")
        b.sq:transmitRemoveItemFromSquare(b)
        W.tick(4)
        same(select(2, cloth()), plain, "木板打光了，布還是原樣")
        b = W.board(x, 10, "N")
        load(W, x, 10)
        tear(chr, (cloth()))
        W.tick()
        same(b.spr.name, nailed(hole, "N", 1, 0), "撕掉布，木板還在")
        check(M.hang(chr, o, "card"), "有木板也貼得上")
        W.tick()
        check(select(2, cloth()):find("_card[bc]?_?%d+$") and b.spr.name == nailed(hole, "N", 1, 0), "後貼的布也是對的那張")
    end
    return W
end)

scenario("木板：不歸我們畫的不動", function()
    local W = world("sp")
    W.door(10, 10, "N", "fixtures_doors_fences_01_4")
    local fence = W.board(10, 10, "N")
    W.crate(20, 10, "N", { gate = true })
    local built = W.board(20, 10, "N")
    W.crate(30, 10, "N", { hole = true })
    local frame = W.board(30, 9, "S")
    W.window(50, 10, "N", "fixtures_windows_metal_5")
    local outside = W.board(50, 9, "S")
    W.crate(50, 10, "N") -- 屋裡窗邊擺了木箱：引擎會把它當成開口
    W.window(60, 10, "W")
    local odd = W.board(60, 10, "N")
    odd.dir = "NW"
    load(W, 60, 10)
    W.unloaded = { ["41,10,0"] = true }
    local edge = W.board(40, 10, "E")
    for _, x in ipairs({ 10, 20, 30, 40, 50 }) do load(W, x, 10); load(W, x, 9) end
    W.tick(3)
    same(fence.spr.name, "carpentry_01_9", "圍籬門維持原版的圖")
    same(built.spr.name, nailed("door", "N", 1, 0), "自己蓋的門算門")
    same(frame.spr.name, nailed("small", "S", 1, 0), "自己蓋的窗框算窗")
    same(outside.spr.name, nailed("tall", "S", 1, 0), "釘在外面、屋裡窗邊擺了木箱：照窗的大小")
    same(edge.spr.name, "carpentry_01_0", "開口在還沒載入的那塊：先不動")
    same(odd.spr.name, "carpentry_01_9", "不是東西南北的木板：不動，也不出錯")
    W.unloaded = nil
    W.window(41, 10, "W", TALL)
    W.tick(5)
    check(edge.spr.name:find("MinidoracatCoverAny_wood_", 1, true) and edge.spr.name ~= nailed("small", "E", 1, 0), "載入之後照那個開口的大小")
    local off = world("sp", { FitBarricades = false })
    off.window(10, 10, "N")
    local b = off.board(10, 10, "N")
    off.fire("LoadGridsquare", off.square(10, 10))
    off.tick(100)
    same(b.spr.name, "carpentry_01_9", "沙盒關掉：維持原版")
    same(#off.faults, 0, "沒有錯誤")
    return W
end)

scenario("木板：和 Fitted Barricades 一起裝", function()
    local W = world("sp")
    local asked = {}
    FittedBarricades = { PREFIX = "fittedbarricades", targetClass = function(o) asked[#asked + 1] = o; return o.big and 0 or nil end } -- 0 是它的第一種尺寸，不是「沒有」
    local big = W.window(10, 10, "N", nil, { big = true })
    W.window(20, 10, "N"); W.window(30, 10, "N")
    local theirs, ours, kept = W.board(10, 10, "N"), W.board(20, 10, "N"), W.board(30, 10, "N")
    kept.spr = getSprite("fittedbarricades_00_12") -- 它先認過，後來開口變了它也不重認
    for _, x in ipairs({ 10, 20, 30 }) do load(W, x, 10) end
    W.tick(100)
    same(theirs.spr.name, "carpentry_01_9", "它有做的尺寸：我們完全不碰")
    same(ours.spr.name, nailed("small", "N", 1, 0), "它沒做的：我們畫")
    same(kept.spr.name, "fittedbarricades_00_12", "已經畫成它的：讓給它")
    big.big = nil
    theirs:addPlank()
    W.tick(1, 1)
    same(theirs.spr.name, nailed("small", "N", 2, 0), "它本來畫的那塊後來不畫了：同一格就由我們接手，不露出原版的圖")
    FittedBarricades.targetClass = nil
    ours:addPlank()
    W.tick(100)
    same(ours.spr.name, "carpentry_01_11", "它改版、認不出來：全部讓")
    return W
end)

scenario("木板：圖沒載入就維持原版", function()
    local W = world("sp")
    W.noArt = true
    W.fire("OnLoadedTileDefinitions", {})
    W.window(10, 10, "N")
    local b = W.board(10, 10, "N")
    load(W, 10, 10)
    W.tick(5)
    same(b.spr.name, "carpentry_01_9", "不換")
    check(table.concat(W.logs, "\n"):find("barricades will look vanilla", 1, true), "log 有寫")
    return W
end)

scenario("拆下鐵條：照拆之前還剩多少還耐久", function()
    local W
    local function take(what)
        W.window(10, 10, "N")
        local bar = W.board(10, 10, "N", what):removeMetalBar(nil)
        return bar and (bar:isBroken() and "壞的" or bar:getCondition())
    end
    local ROWS = {
        { 5000, 8, "全新的" }, { 7500, 8, "金工 10 級釘的，不會超過滿格" }, { 3125, 5, "用 5 點的釘" }, { 3000, 4, "房子裡本來就有的" },
        { 2500, 4, "打到一半" }, { 1250, 2, "剛好 2 點" }, { 1249, 1, "不到 2 點算 1 點" }, { 100, 1, "快斷了：不會是壞的" },
    }
    for _, mode in ipairs({ "sp", "server" }) do
        W = world(mode)
        for _, row in ipairs(ROWS) do
            W.mended = nil
            same(take({ bar = row[1] }), row[2], mode .. "：" .. row[3])
            W.mended = row[2]
            same(take({ bar = row[1] }), row[2], mode .. "，修正模組先載入、已經改好了：" .. row[3])
        end
        W.mended = 2
        same(take({ bar = 5000 }), 2, mode .. "：引擎或別的 MOD 已經還超過 1 點，就照它的")
        W.mended = nil
        for _, other in ipairs({ { bar = 0 }, { metal = 5000 }, { planks = { 1000 } } }) do same(take(other), nil, mode .. "：沒有鐵條就沒有東西") end
        same(#W.faults, 0, mode .. "：沒有引擎例外")
    end
    W = world("client")
    same(take({ bar = 5000 }), 1, "多人的客戶端不碰，照引擎的：1 點")
    same(take({ bar = 100 }), "壞的", "多人的客戶端不碰，照引擎的：壞的")
    return W
end)

-- 殭屍 z 捶到 o 的那一刻發的聲音。每台電腦捶到都會發，也都會送給伺服器、再轉送給附近的人
local function bang(W, z, o) W.fire("OnWorldSound", o.sq.x, o.sq.y, 0, 20, 20, z) end
-- 這台電腦上的殭屍 z 輪到牠動，這一次更新捶了幾下（引擎是一個迴圈，每一下都重新問打到什麼）。窗的 glass＝玻璃還能捶幾下：先破，才發聲音（IsoWindow.java:439-440）
local function swing(W, z, ...)
    W.fire("OnZombieUpdate", z)
    for _ = 1, ... or 1 do
        local o = z.thumps:getThumpableFor(z)
        if o.is.IsoBarricade then o:Thump(z, 1)
        else
            if o.is.IsoWindow and o.glass then o.glass = o.glass - 1; o.broken = o.glass <= 0 end
            bang(W, z, o)
        end
    end
end

scenario("連線：這台負責的殭屍捶到木板才回報", function()
    local W = world("client")
    W.sameMs = true
    local w = W.window(10, 10, "N")
    local outside = W.board(10, 9, "S")
    local z, other, far = W.zombie(10, 9, { thumps = w }), W.zombie(10, 9, { thumps = w }), W.zombie(10, 9, { thumps = w, remote = true })
    local function reported() -- 上次問過以後送了幾下、分成幾筆
        local n, rows = 0, 0
        for _, c in ipairs(W.commands or {}) do
            check(c[1] == "MinidoracatCoverAny" and c[2] == "thumps", "送的是這個指令")
            for _, row in ipairs(c[3]) do n, rows = n + row.n, rows + 1 end
        end
        W.commands = nil
        return n, rows
    end
    W.tick()
    same(W.asked, 1, "進遊戲第一格：問伺服器有沒有在做")
    swing(W, z)
    W.tick(14, 100)
    same(W.commands, nil, "剛捶的先存 1.5 秒，不要每一下都送")
    W.tick(1, 100)
    local row = W.commands[1][3][1]
    check(row.id == z.id and row.x == 10 and row.y == 9 and row.z == 0 and row.dir == "S", "說得出是哪隻、哪一塊")
    same(reported(), 1, "捶一下，回報一下")
    for _ = 1, 3 do swing(W, z); swing(W, other); W.tick(1, 100) end
    W.tick(20, 100)
    same(#W.commands, 1, "合成一次送")
    local n, rows = reported()
    check(n == 6 and rows == 2, "兩隻各三下：一隻一筆")
    W.tick(100, 100)
    same(W.commands, nil, "停手就不送")
    swing(W, far)
    W.tick(30, 100)
    same(reported(), 0, "別台負責的：那一台會報")
    bang(W, z, outside)
    W.fire("OnZombieUpdate", z); W.tick(1, 100); bang(W, z, outside)
    W.fire("OnZombieUpdate", other); bang(W, z, outside)
    W.tick(30, 100)
    same(reported(), 0, "別台電腦捶出來、轉送過來的聲音：不算")
    W.fire("OnZombieUpdate", z)
    W.fire("OnWorldSound", 10, 9, 0, 30, 20, z); W.fire("OnWorldSound", 10, 9, 0, 20, 10, z)
    W.fire("OnWorldSound", 10, 9, 0, 20, 20, nil); W.fire("OnWorldSound", 10, 9, 0, 20, 20, W.player(10, 9))
    W.tick(30, 100)
    same(reported(), 0, "別種聲音：不算")
    -- 打到的不是木板
    local glass = W.window(20, 10, "N")
    local inside = W.board(20, 10, "N")
    z = W.zombie(20, 9, { thumps = glass })
    swing(W, z)
    z.thumps = W.crate(30, 10, "N")
    swing(W, z)
    W.fire("OnZombieUpdate", z); z.thumps = nil; bang(W, z, inside)
    W.tick(30, 100)
    same(reported(), 0, "打玻璃、打木箱、這一下之後就沒目標了：不算")
    glass.broken, z.thumps = true, glass
    swing(W, z)
    z.thumps = w; swing(W, z); z.thumps = glass; swing(W, z, 40)
    W.tick(30, 100)
    check(W.commands[1][3][1].dir == "N" and W.commands[1][3][1].n == 41, "玻璃破了，換裡面那塊挨打；一次更新連捶 40 下也數得到")
    n, rows = reported()
    check(n == 42 and rows == 2, "同一隻來回打兩塊：一塊一筆")
    local thin = W.window(25, 10, "N", nil, { glass = 3 })
    W.board(25, 10, "N")
    z.thumps = thin
    swing(W, z); swing(W, z); swing(W, z)
    check(thin.broken and W.commands == nil, "第三下把玻璃打破")
    W.tick(30, 100)
    same(reported(), 0, "打破玻璃的那一下，是玻璃挨的：不算在屋裡那塊木板上")
    swing(W, z)
    thin.glass, thin.broken = 3, false
    swing(W, z, 5)
    W.tick(30, 100)
    same(reported(), 3, "之後的才算；一次更新連捶 5 下、第 3 下破，算 2 下")
    for _ = 1, 300 do swing(W, W.zombie(10, 9, { thumps = w })) end
    W.tick(30, 100)
    n, rows = reported()
    check(n == 300 and rows == 300, "三百隻一起捶：一隻都不漏")
    z.thumps = w
    swing(W, z, 5)
    outside.sq:transmitRemoveItemFromSquare(outside)
    W.board(10, 9, "S")
    swing(W, z)
    W.tick(30, 100)
    same(reported(), 1, "送出前那塊拆掉、換了新的：只報打在新的上面的 1 下")
    -- 伺服器說它不做
    swing(W, z)
    W.fire("OnServerCommand", "Other", "unshared", {}); W.fire("OnServerCommand", "MinidoracatCoverAny", "other", {})
    W.tick(30, 100)
    same(reported(), 1, "別的消息：照常回報")
    swing(W, z)
    W.tick()
    W.fire("OnServerCommand", "MinidoracatCoverAny", "unshared", {})
    swing(W, z)
    W.tick(30, 100)
    same(W.commands, nil, "伺服器說它不做：不報了，還沒送的也不送")
    same(W.asked, 1, "全程只問那一次")
    W.fire("OnServerCommand", "MinidoracatCoverAny", "unshared")
    same(#W.faults, 0, "它又說一次：不出錯")
    return W
end)

-- 有人送來一份回報；伺服器放半秒才算
local function thumps(W, who, args, ...)
    W.fire("OnClientCommand", "MinidoracatCoverAny", ... or "thumps", who, args)
end
local function settle(W) W.tick(5, 100) end

scenario("連線：殭屍打木板的傷由伺服器扣", function()
    -- 真的從客戶端捶出來的那份，原封不動交給伺服器
    local W = world("client")
    W.window(10, 10, "N")
    W.board(10, 9, "S")
    local z = W.zombie(10, 9, { thumps = W.window(10, 10, "N") })
    swing(W, z); swing(W, z)
    W.tick(60)
    local report = W.commands[1][3]

    W = world("server")
    W.sameMs = true
    W.speed = 1000 -- 快轉中不看速度的上限，另外測
    same(W.M.GAME, VERSION, "核對過的遊戲版本就是這一版 MOD 的")
    W.window(10, 10, "N")
    W.crate(10, 10, "N") -- 屋裡窗邊的木箱
    local b = W.board(10, 9, "S", { planks = { 1000, 1000, 1000, 1000 } })
    local owner = W.player(10, 5)
    z = W.zombie(10, 9, { owner = owner })
    local function send(args) thumps(W, owner, args); settle(W) end -- 負責牠的人送的
    local function row(n, ...) -- 一筆 n 下；後面那張表改掉其中幾欄
        local out = { id = z.id, x = 10, y = 9, z = 0, dir = "S", n = n }
        for k, v in pairs(... or {}) do out[k] = v end
        return { out }
    end
    send(report)
    same(b.hits, nil, "沒聽過那隻殭屍捶東西：不算")
    thumps(W, owner, report)
    W.tick(4, 100)
    bang(W, z, b)
    same(b.hits, nil, "收到先放半秒")
    W.tick(1, 100)
    check(b.hits == 2 and b.planks[4] == 994, "聲音比回報晚到：等得到。報幾下就扣幾下，一下 3 點")
    same(W.sent.sync, 1, "同一隻的合成一次送給大家")
    local pal = W.zombie(10, 9, { owner = owner })
    bang(W, pal, b)
    send({ row(1)[1], row(2, { id = pal.id })[1], row(1)[1] })
    check(b.hits == 6 and W.sent.sync == 2, "好幾隻打同一塊：也合成一次")
    thumps(W, owner, row(2), "peeked"); W.fire("OnClientCommand", "Other", "thumps", owner, row(2))
    for _, args in ipairs({ {}, { 5 }, { { id = z.id } } }) do thumps(W, owner, args) end
    thumps(W, owner, nil)
    settle(W)
    for i, f in ipairs({ { id = "1" }, { id = 99 }, { x = 0 / 0 }, { x = 1 / 0 }, { x = 10.5 }, { y = 8 }, { z = 2 }, { dir = "N" }, { dir = 5 },
        { n = 0 }, { n = -3 }, { n = 1.5 }, { n = 0 / 0 }, { n = "2" } }) do
        thumps(W, owner, row(1, f))
        if i % 5 == 0 then settle(W) end -- 分批送：一起送的，第 9 份起是被份數上限擋掉的，不是因為寫錯
    end
    settle(W)
    same(b.hits, 6, "別的指令、亂寫的、那裡沒有木板：都不算，也不出錯")
    local far = W.board(20, 9, "S")
    send(row(1, { x = 20 }))
    check(b.hits == 6 and not far.hits, "牠離那塊木板 10 格：不算")
    z.x, z.y = 12, 7.5
    send(row(1))
    same(b.hits, 7, "伺服器知道的位置慢了一點：照算")
    local many = {}
    for i = 1, 1100 do many[i] = row(1)[1] end
    b.planks[4], b.hits = 9000, 0
    send(many)
    same(b.hits, 1000, "一次最多看 1000 筆")
    -- 最外面那片只剩一點：多的要接著打下一片，不能丟掉
    b.planks = { 1000, 1000, 1000, 4 }
    send(row(12))
    check(b:getNumPlanks() == 3 and b.planks[3] == 970, "打斷一片只用掉 2 下，剩下 10 下打下一片")
    b.planks, z.strength = { 1000, 1000, 25 }, 5
    send(row(6))
    check(b:getNumPlanks() == 2 and b.planks[2] == 995, "剩 25 點剛好 5 下：不能因為小數多用掉一下")
    z.strength = 3
    -- 停手以後全部對齊
    same(W.sent.state, nil, "還在打，不送整份狀態")
    W.tick(40, 100)
    same(W.sent.state, nil, "剛停手，還不送")
    W.tick(20, 100)
    same(W.sent.state, 1, "停手 5 秒，整份狀態送一次")
    W.tick(100, 100)
    same(W.sent.state, 1, "只送一次")
    send(row(1))
    same(b.planks[2], 995, "10 秒沒捶東西的殭屍就忘了")
    local weak = setmetatable({ W.zombie(10, 9, { owner = owner }) }, { __mode = "v" })
    bang(W, weak[1], b)
    table.remove(W.zombies) -- 世界上沒有牠了
    W.tick(120, 100)
    collectgarbage()
    same(weak[1], nil, "忘了就是真的放掉，不然伺服器開越久佔越多")
    bang(W, z, b); send(row(1))
    b.sq.gone = true
    W.tick(100, 100)
    same(W.sent.state, 1, "那塊地圖卸掉了：不送舊的狀態")
    b.sq.gone = nil
    bang(W, z, b)
    b.planks = { 6 }
    send(row(9))
    same(b:getObjectIndex(), -1, "打光了就從世界上拿掉")
    W.tick(100, 100)
    same(W.sent.state, 1, "拿掉的不再送")
    bang(W, z, b)
    send(row(9))
    -- 同一邊有兩塊：和引擎一樣打先釘的那塊
    local one, two = W.board(10, 9, "S"), W.board(10, 9, "S")
    bang(W, z, b)
    send(row(3))
    check(one.hits == 3 and not two.hits, "同一邊有兩塊：打第一塊")
    -- 回報收到以後、還沒算的半秒裡，那塊被拆掉換了新的
    thumps(W, owner, row(5))
    W.tick(2, 100)
    one.sq:transmitRemoveItemFromSquare(one)
    settle(W)
    check(one.hits == 3 and not two.hits, "打的那塊已經拆掉：不算到另一塊上")
    send(row(2))
    same(two.hits, 2, "之後打的才算")
    return W
end)

scenario("連線：伺服器只認負責那隻殭屍的人，一隻一秒最多算 2 下", function()
    local W = world("server")
    W.sameMs = true
    W.window(10, 10, "N")
    local b = W.board(10, 9, "S", { metal = 5000 })
    local owner, mate, stranger = W.player(10, 5), W.player(10, 5), W.player(10, 5)
    owner.online, mate.online, stranger.online = 8, 11, 12 -- 第三條連線的第一、第四個人，第四條連線
    local z = W.zombie(10, 9, { owner = owner })
    local called -- 回報裡寫的編號，和那隻現在的不一樣才給
    local function took(who, ...) -- 這個人說捶了幾下（一筆一個數），半秒後扣了幾下
        local rows = {}
        for i, n in ipairs({ ... }) do rows[i] = { id = called or z.id, x = 10, y = 9, z = 0, dir = "S", n = n } end
        b.metal, b.hits = 5000, 0
        thumps(W, who, rows)
        settle(W)
        return b.hits
    end
    W.tick(100, 100)
    bang(W, z, b)
    same(took(stranger, 1), 0, "不是他負責的：不算")
    same(took(owner, 1), 1, "負責的人：算")
    same(took(mate, 1), 1, "分割畫面：同一條連線的另一個人代送，也算")
    W.tick(60, 100)
    same(took(owner, 5000), 10, "一次說 5000 下：最多算前 5 秒的份，10 下")
    for _ = 1, 300 do bang(W, z, b) end
    same(took(owner, 5000), 1, "再送、灌 300 個假的聲音：只有剛過去那半秒的 1 下")
    same(took(owner, -5000, 5000), 1, "先報負的，想把用掉的要回來：沒有用")
    local n = 0
    for _ = 1, 40 do bang(W, z, b); n = n + took(owner, 5000) end
    same(n, 40, "一直這樣送 20 秒：就是一秒 2 下")
    -- 主機的時鐘被往回調：引擎估的畫面快慢會先變負的，再經過零、變得很大
    W.adjust(-60000)
    bang(W, z, b)
    for _, fps in ipairs({ -0.5, 0, 400, math.huge }) do W.fps = fps; W.tick(1, 100) end
    W.fps = nil
    same(took(owner, 5000), 1, "主機的時鐘往回調一分鐘：還是一秒 2 下")
    W.adjust(120000)
    same(took(owner, 5000), 1, "往前跳兩分鐘：也一樣")
    -- 大家都睡著，時間快轉
    local late = W.zombie(10, 9, { owner = owner })
    W.tick(60, 100)
    W.speed = 3
    bang(W, z, b)
    W.tick(1, 100)
    W.speed = nil
    W.tick(10, 100)
    bang(W, late, b)
    same(took(owner, 300), 300, "只快轉一格、只快 3 倍，捶的 300 下醒來一秒後才報到：照算")
    called = late.id
    same(took(owner, 300), 300, "快轉時才第一次捶的，聲音醒來才聽到：一樣照算")
    called = nil
    same(took(owner, 4000000000), 10000, "快轉時亂寫一個很大的數字：最多一萬下")
    b.metal = 5000
    thumps(W, owner, { { id = z.id, x = 10, y = 9, z = 0, dir = "S", n = 1000000000 } })
    settle(W)
    check(b:getObjectIndex() < 0, "十億下：打光，不會因為溢位變成補滿")
    b = W.board(10, 9, "S", { metal = 5000 })
    n = 0
    for i = 1, 8 do -- 伺服器忙，一格不是剛好 0.1 秒
        W.tick(40 + i, 140)
        bang(W, z, b)
        b.hits = 0
        thumps(W, owner, { { id = z.id, x = 10, y = 9, z = 0, dir = "S", n = 5000 } })
        W.tick(4, 140)
        n = math.max(n, b.hits)
    end
    same(n, 10, "醒來超過 5 秒、伺服器一格 0.14 秒：一樣最多 10 下")
    -- 連線卡住：10 秒的回報擠在一起到，照最快的捶法（一秒 0.8 下）捶的都要算
    W.tick(100, 100)
    bang(W, z, b)
    b.hits = 0
    for _ = 1, 8 do thumps(W, owner, { { id = z.id, x = 10, y = 9, z = 0, dir = "S", n = 1 } }) end
    settle(W)
    same(b.hits, 8, "10 秒份擠在一起到：一下都沒少")
    -- 灌一大堆回報：同一條連線最多等 8 份，不擋別人的
    W.speed = 3
    W.tick(1, 100)
    b.hits = 0
    for _ = 1, 300 do thumps(W, owner, { { id = z.id, x = 10, y = 9, z = 0, dir = "S", n = 1 } }) end
    local theirs = W.zombie(10, 9, { owner = stranger })
    bang(W, theirs, b)
    thumps(W, stranger, { { id = theirs.id, x = 10, y = 9, z = 0, dir = "S", n = 100 } })
    settle(W)
    same(b.hits, 108, "半秒灌 300 份：只看 8 份，別人的照算")
    W.speed = nil
    W.tick(100, 100)
    bang(W, z, b)
    b.hits = 0
    for _ = 1, 4 do W.tick(40, 100); thumps(W, owner, { { id = z.id, x = 10, y = 9, z = 0, dir = "S", n = 1 } }); settle(W) end
    same(b.hits, 2, "只聽到牠捶一次就一直報：10 秒後不算。伺服器自己扣的那幾下不能當成又聽到")
    bang(W, z, b)
    -- 換人負責
    W.tick(60, 100)
    z.owner = stranger
    bang(W, z, b)
    same(took(stranger, 2), 2, "換他負責了：算")
    same(took(owner, 2), 2, "前一個人最後那批晚到：也算")
    for _ = 1, 11 do W.tick(10, 100); bang(W, z, b) end
    same(took(owner, 1), 0, "過了 10 秒：前一個人不算了")
    same(took(stranger, 1), 1, "現在這個人照算")
    z.owner = nil -- 沒有人負責的那一下
    bang(W, z, b)
    same(took(stranger, 1), 1, "聽到的時候剛好沒人負責：不出錯，剛才負責的還算")
    -- 負責的人離線，編號馬上給了新來的
    stranger.online = nil
    local newcomer = W.player(10, 5)
    newcomer.online = 12
    same(took(newcomer, 1), 0, "新來的拿到同一個編號：不能接著用前一個人的")
    z.owner = newcomer
    bang(W, z, b)
    same(took(newcomer, 1), 1, "那隻真的歸他管了才算")
    -- 編號給了別隻
    local old = z
    z = W.zombie(10, 9, { owner = owner })
    z.id = old.id
    bang(W, z, b)
    same(took(newcomer, 1), 0, "編號給了另一隻：以前是誰負責的不算")
    same(took(owner, 1), 1, "照現在這隻的算")
    -- 剛被打死，最後那份回報才到：編號已經沒了
    local function heard() -- 新的一隻，捶了一下
        z = W.zombie(10, 9, { owner = owner })
        called = z.id
        bang(W, z, b)
    end
    local function kill() W.fire("OnZombieDead", z); z.id = -1 end -- 引擎先發事件，編號之後才拿掉
    heard()
    kill()
    same(took(owner, 2), 2, "死前捶的兩下：照算")
    called = -1
    same(took(owner, 1), 0, "說的是沒有編號的那隻：不算")
    heard()
    W.tick(40, 100)
    kill()
    W.tick(20, 100)
    same(took(owner, 2), 2, "捶完 4 秒才被打死：從死的時候起算 5 秒")
    heard()
    kill()
    W.tick(50, 100)
    same(took(owner, 2), 0, "死了超過 5 秒：物件可能已經是別隻了，不算")
    heard()
    z.id = 9999
    same(took(owner, 2), 0, "離開地圖，物件馬上變成旁邊的另一隻：不能拿舊編號來報")
    kill()
    same(took(owner, 2), 0, "那另一隻接著被打死：死的不是原本那隻，還是不行")
    heard()
    z.id = 9999
    bang(W, z, b)
    called = nil
    same(took(owner, 2), 2, "照牠現在的編號報才算")
    n = 0
    for _ = 1, 10 do -- 清掉舊紀錄的時間每次都不一樣
        heard()
        W.tick(98, 100)
        n = n + took(owner, 1)
        W.tick(1, 100)
    end
    same(n, 10, "最後一聲之後 9.8 秒才收到：等那半秒的時候不能先把牠忘了")
    return W
end)

scenario("連線：木板打光，屋裡睡著的人會醒", function()
    local W = world("server")
    local home, other = {}, {}
    for _, at in ipairs({ { 10, 10 }, { 10, 12 }, { 11, 12 } }) do W.square(at[1], at[2]).house = home end
    W.square(30, 12).house = other
    W.window(10, 10, "N")
    local near, awake, far = W.player(10, 12, {}), W.player(11, 12, {}), W.player(30, 12, {})
    near.asleep, far.asleep = true, true
    local z = W.zombie(10, 9, { owner = awake })
    local function hit(b, n)
        W.tick(60, 100)
        bang(W, z, b)
        thumps(W, awake, { { id = z.id, x = b.sq.x, y = b.sq.y, z = 0, dir = b.dir, n = n } })
        settle(W)
    end
    local b = W.board(10, 10, "N", { planks = { 1000, 6 } })
    hit(b, 2)
    check(b:getNumPlanks() == 1 and near.woken == nil, "少一片、還沒打光：不吵人")
    b.planks[1] = 9
    hit(b, 5)
    check(b:getObjectIndex() < 0 and near.woken == 1, "打光了：同一棟睡著的人醒來，只叫一次")
    check(awake.woken == nil and far.woken == nil and far.asleep, "本來就醒著的、睡在別棟的：不吵")
    -- 釘在屋外那面：引擎本來就不叫人
    near.asleep = true
    b = W.board(10, 9, "S", { planks = { 9 } })
    hit(b, 5)
    check(b:getObjectIndex() < 0 and near.woken == 1, "屋外那面打光：照原版不叫")
    return W
end)

scenario("連線：好幾隻一起打，結果和一下一下打完全一樣", function()
    local seed = 7
    local function rand(n) seed = (seed * 1103515245 + 12345) % 2147483648; return seed // 65536 % n + 1 end
    local W
    for strength = 1, 6 do -- 第五種：開機時選「弱」，玩到一半改成「強」，已經在場的還是 1 點。第六種：改成「強」，還沒人回報又改回來
        W = world("server")
        W.sameMs, W.speed = true, 1000
        for _, option in ipairs(({ { 1 }, { 2 }, { 3 }, { 4 }, { 3, 1 }, { 3, 1, 3 } })[strength]) do
            SandboxVars.ZombieLore.Strength = option
            W.tick()
        end
        local owner, wrong = W.player(10, 5), {}
        for case = 1, 60 do
            local x = case * 10
            W.window(x, 10, "N")
            local left = {}
            for i = 1, rand(4) do left[i] = rand(40) end
            local f = case % 5 == 0 and { metal = rand(80) } or case % 5 == 1 and { bar = rand(80) } or { planks = left }
            local b = W.board(x, 9, "S", f)
            local want = f.planks and { table.unpack(left) } or { f.metal or f.bar } -- 一下一下打：每一下只扣最外面那片，多的丟掉
            local rows = {}
            for i = 1, 3 do
                local z = W.zombie(x, 9, { owner = owner })
                z.strength = ({ 5, 3, 1, rand(4), i == 1 and 1 or 5, i == 2 and 5 or 1 })[strength]
                local n = rand(12)
                rows[i] = { id = z.id, x = x, y = 9, z = 0, dir = "S", n = n }
                bang(W, z, b)
                for _ = 1, n do
                    if #want > 0 then
                        want[#want] = math.max(want[#want] - z.strength, 0)
                        if want[#want] == 0 then want[#want] = nil end
                    end
                end
            end
            thumps(W, owner, rows)
            settle(W)
            local got = f.planks and table.concat(b.planks, " ", 1, b:getNumPlanks()) or tostring(f.metal or f.bar)
            local expect = f.planks and table.concat(want, " ") or tostring(want[1] or 0)
            if got ~= expect or (b:getObjectIndex() < 0) ~= (#want == 0) then wrong[#wrong + 1] = got .. "≠" .. expect end
        end
        same(table.concat(wrong, "；"), "", "殭屍力氣第 " .. strength .. " 種：60 塊、每塊 3 隻")
    end
    return W
end)

scenario("連線：開機時關著、遊戲改版、別的 MOD 也在做，就整個不動", function()
    local W
    for _, case in ipairs({ { "沙盒關掉", function(w) w.options.ShareBarricadeDamage = false end },
        { "遊戲改版", function(w) w.version = "42.24.0" end, "checked on " .. VERSION .. ", this is 42.24.0" },
        { "伺服器讓殭屍一直換人管", function(w) w.shuffle = true end, "SwitchZombiesOwnershipEachUpdate is on" },
        { "別的 MOD 先登記", function() MinidoracatBoardDamage = "Other" end } }) do
        W = world("server", nil, nil, case[2])
        W.window(10, 10, "N")
        local b = W.board(10, 9, "S")
        local owner = W.player(10, 5)
        local z = W.zombie(10, 9, { owner = owner })
        W.tick(60, 100)
        thumps(W, owner, nil)
        check(#W.told == 1 and W.told[1][1] == owner and W.told[1][2] == "MinidoracatCoverAny" and W.told[1][3] == "unshared", case[1] .. "：有人進遊戲來問，跟他說沒有在做")
        bang(W, z, b)
        thumps(W, owner, { { id = z.id, x = 10, y = 9, z = 0, dir = "S", n = 1 } })
        settle(W)
        check(b.hits == nil and #W.told == 2, case[1] .. "：他在聽到之前送來的回報，不算，再說一次")
        local said = table.concat(W.logs, "\n")
        check(case[3] and said:find(case[3], 1, true) or not case[3] and not said:find("works like the base game", 1, true), case[1] .. "：" .. (case[3] and "在紀錄檔說一聲為什麼" or "紀錄檔不用說"))
        W = world("client", nil, nil, case[2])
        W.tick()
        same(W.asked, not W.version and 1 or nil, case[1] .. "：客戶端" .. (W.version and "沒核對過，連試都不試" or "先問"))
        if W.asked then W.fire("OnServerCommand", "MinidoracatCoverAny", "unshared") end
        local w = W.window(10, 10, "N")
        b = W.board(10, 9, "S", { planks = { 2 } })
        swing(W, W.zombie(10, 9, { thumps = w }))
        W.tick(30, 100)
        check(b:getObjectIndex() < 0 and W.commands == nil, case[1] .. "：客戶端不守也不報，和原版一樣自己打光")
    end
    W = world("sp")
    local b = W.board(10, 9, "S", { planks = { 2 } })
    swing(W, W.zombie(10, 9, { thumps = b }))
    W.tick(30, 100)
    check(b:getObjectIndex() < 0 and b.hits == 1 and W.commands == nil and W.asked == nil, "單機本來就對：不動")
    return W
end)

scenario("連線：玩到一半改開關，伺服器重新啟動才算數", function()
    local W
    for _, first in ipairs({ true, false }) do -- 開機時開著、關著
        local name = first and "開機時開著，玩到一半關掉" or "開機時關著，玩到一半打開"
        W = world("server", nil, nil, function(w) w.options.ShareBarricadeDamage = first end)
        W.window(10, 10, "N")
        local b = W.board(10, 9, "S")
        local owner = W.player(10, 5)
        local z = W.zombie(10, 9, { owner = owner })
        W.tick(60, 100)
        for round = 1, 2 do -- 改之前、改之後
            bang(W, z, b)
            thumps(W, owner, { { id = z.id, x = 10, y = 9, z = 0, dir = "S", n = 1 } })
            if round == 1 then W.options.ShareBarricadeDamage = not first end -- 排隊的那份還沒算
            W.tick(20, 100)
        end
        same(b.hits, first and 2 or nil, name .. "：照開機時的，改之前改之後都一樣")
        same(MinidoracatBoardDamage, first and "MinidoracatCoverAny" or nil, name .. "：" .. (first and "登記自己在做" or "沒在做就不登記") .. "，別的 MOD 才知道")
        W.told = nil
        thumps(W, W.player(10, 5), nil)
        check(first and W.told == nil or not first and #W.told == 1, name .. "：之後才進來的人來問，也照開機時的回答")
        -- 後來才進來的那台：沙盒已經是改過的值，跟伺服器在做的相反
        W = world("client", nil, nil, function(w) w.options.ShareBarricadeDamage = not first end)
        local w = W.window(10, 10, "N")
        b = W.board(10, 9, "S", { planks = { 2 } })
        W.tick()
        if not first then W.fire("OnServerCommand", "MinidoracatCoverAny", "unshared") end
        swing(W, W.zombie(10, 9, { thumps = w }))
        W.tick(30, 100)
        check((b:getObjectIndex() >= 0) == first and (W.commands ~= nil) == first, name .. "：後來才進來的那台" .. (first and "一樣守、一樣報" or "不守也不報"))
    end
    return W
end)

scenario("連線：自己這台的殭屍打不光木板，等伺服器說", function()
    local W = world("client")
    local w = W.window(10, 10, "N")
    local near, far = W.board(10, 10, "N", { planks = { 1000, 5 } }), W.board(10, 9, "S", { bar = 9 })
    local z = W.zombie(10, 9, {})
    W.fire("OnZombieUpdate", z)
    check(near.planks[2] == 5 and far.bar == 9, "沒在打東西的殭屍：不動")
    z.thumps = w
    W.fire("OnZombieUpdate", z)
    check(near.planks[2] == 200 and near.planks[1] == 1000 and far.bar == 200, "打窗：動手之前兩面都墊到 200，裡面那幾片不動")
    W.tick()
    check(near.planks[2] == 5 and far.bar == 9, "這一格沒捶到：還原")
    swing(W, z)
    W.tick()
    check(near.planks[2] == 5 and far.bar == 9, "捶到了也還原：少幾點等伺服器說")
    swing(W, z, 500)
    check(far:getObjectIndex() >= 0, "一次更新連捶 500 下：還在")
    W.tick()
    same(far.bar, 9, "該斷了也一樣，等伺服器說")
    near.planks[2], far.bar = 201, 402 -- 伺服器送來新的
    W.fire("OnZombieUpdate", z)
    check(near.planks[2] == 201 and far.bar == 402, "本來就夠的不用墊")
    swing(W, z, 10)
    swing(W, W.zombie(10, 9, { thumps = w }), 10)
    W.tick()
    check(near.planks[2] == 201 and far.bar == 402, "兩隻各捶 10 下：這一格結束，都是伺服器說的")
    -- 釘的人手藝好，一片不只 1,000 點；鐵板、鐵條也不只引擎說的滿格
    for _, full in ipairs({ 200, 999, 1000, 1001, 1497, 1500 }) do
        near.planks, far.bar = { 1000, 1500, full }, full * 5
        swing(W, z, 30)
        W.tick()
        check(table.concat(near.planks, " ") == "1000 1500 " .. full and far.bar == full * 5, "一片 " .. full .. " 點、鐵條 " .. full * 5 .. " 點：一點都沒少")
    end
    near.planks = { 1000, 1497 }
    z.thumps = near
    swing(W, z, 300)
    W.tick()
    check(near.planks[2] == 1497 and near.planks[1] == 1000, "一次更新連捶 300 下，扣到 1,000 點以下：也還原")
    -- 玻璃這一下就破，同一次更新接著打裡面那塊
    local glass = W.window(20, 10, "N", nil, { glass = 1 })
    local inside = W.board(20, 10, "N", { planks = { 4 } })
    z.thumps = glass
    swing(W, z, 91)
    W.tick()
    check(inside:getObjectIndex() >= 0 and inside.planks[1] == 4, "玻璃破了接著連捶裡面那塊：還在，也還原")
    local plate = W.board(30, 10, "N", { metal = 1 })
    z.thumps = plate
    swing(W, z, 90)
    W.tick()
    same(plate.metal, 1, "直接打在鐵板上")
    z.thumps = W.crate(40, 10, "N")
    W.fire("OnZombieUpdate", z)
    z.thumps = { getThumpableFor = function() end } -- 車子這種
    W.fire("OnZombieUpdate", z)
    same(#W.faults, 0, "打的是沒辦法釘木板的東西：不出錯")
    z.remote, z.thumps = true, plate
    swing(W, z, 90)
    W.tick()
    check(plate:getObjectIndex() >= 0 and plate.metal == 1, "別台負責的殭屍在這台也會捶：一樣要守")
    -- 殭屍一直捶，畫面上的裂痕不能自己先變
    local wide = W.window(50, 10, "W")
    local b = W.board(50, 10, "W", { planks = { 1000, 402 } })
    W.fire("OnObjectAdded", b)
    z = W.zombie(50, 10, { thumps = wide })
    local seen = {}
    for _ = 1, 60 do
        swing(W, z, 9)
        W.tick()
        seen[#seen + 1] = b.spr.name ~= seen[#seen] and b.spr.name or nil
    end
    check(b.hits == 540 and #seen == 1 and seen[1] == nailed("small", "W", 2, 1), "剩 402 點，捶了 540 下：一直是裂了那張")
    b.planks[2] = 399
    W.tick(4)
    same(b.spr.name, nailed("small", "W", 2, 2), "伺服器說剩 399 點：換成快斷那張")
    W.fire("OnServerCommand", "MinidoracatCoverAny", "unshared", {})
    b.planks[2] = 2
    swing(W, z)
    check(b:getNumPlanks() == 1, "伺服器說它不做：和原版一樣自己打掉")
    return W
end)

print = real
print()
if failures > 0 then
    print(failures .. " 項失敗")
    os.exit(1)
end
print("全部通過")
