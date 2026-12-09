-- Randomizer: "Every spawn different" in the field (2026-12-07, research/randomizer/README.md, per-spot probe).
-- The game reads a row's species when a field monster spawns, but the battle (and a scout) reads the row's CURRENT
-- species when it starts. So the core re-rolls each per-spawn row between spawns (its species set, logic.lua), and
-- this module keeps what the player sees and what the battle gets the same:
--  * every monster within PIN_M of the player pins the rows whose set holds its species (its field actor class
--    BP_M###_##_<model>_C -> species). The key lists the species nearest first and the core gives a row to the
--    first species in the key that its set holds: two monsters of one row next to each other (one row has many spots)
--    -> the row gets the nearer one's species (first test: a Skipper was touched, the Randolfo beside it was fought,
--    because the core took the one listed first in the row's set);
--  * a monster within LOCK_M stays first in the key while it is within LOCK_M (it is about to start the battle: another
--    one pushing in front of the player in the last frames must not take its row);
--  * while a battle is up (W_BattleTop_C in the viewport) every row is frozen: partners and scouts keep their species;
--  * every constructed field monster (NotifyOnNewObject on FieldEnemyComponent, synchronous in its spawn) re-rolls the
--    rows at once (RND_Roll): after a load or teleport many monsters spawn in the same frame, and per-frame rolls gave
--    them all the same species per row (second test: duplicates near the root). Each burst of spawns is logged
--    (monsters, frames, repeats) to see how well that works. Third test: the game spawns about one monster per frame
--    (31 in 31 frames), so the repeats left are chance (one row: 1 in 40; rows share species) and pins (a monster near
--    the player pins every row whose set holds its species, and those rows spawn copies: Wizened Wizard x3). So:
--  * the species of every loaded field monster go to the core (RND_Avoid, and each new one at once with RND_Roll):
--    re-rolls prefer species not out in the field; pins only within 5 m (was 10 m), so they are short.
--  * a pinned species stays pinned for HOLD frames (1.5 s) after its monster left the radius or vanished: fourth
--    test, a battle against a Metal King Slime started with 0 rows pinned (the game hides the touched monster in the
--    switch to the battle before W_BattleTop_C shows, so the pins were released in between).
-- Each species once off (M.spread false): no species are sent to avoid (RND_Avoid "", RND_Roll ""), every re-roll
-- is simply random.
-- Checks one round every STEP frames; calls on game objects only within the round that found them (never on an object
-- kept from an earlier frame: see burst below).
local M = { PIN_M = 5, LOCK_M = 3, HOLD = 90, STEP = 3, BURST_GAP = 60, CLASS = "/Script/Blossom.FieldEnemyComponent",
    spread = true }

local st = { frame = 0, frozen = false, key = "", on = false, byClass = nil, pinned = 0, lock = nil, names = {},
    watching = false, rowInfo = {}, kinds = {}, held = {} }
-- burst.classes: the field actor class of each new monster, read in its spawn. No game object is kept across frames:
-- 0.6.3 kept the new components and called GetOwner on them ~1 s later in the burst line; opening the menu (X) frees
-- field monsters, and the call on a freed component crashed the game (2026-12-08, twice: in ProcessEvent and in UE4SS's
-- member lookup on the freed object).
local burst = { n = 0, first = 0, last = 0, frames = {}, nFrames = 0, classes = {}, rolls = 0 }

local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function name(o)
    local ok, n = pcall(function() return o:GetFName():ToString() end)
    return ok and n or ""
end

-- field actor class -> species kinds (36 models are shared, mostly boss versions: all of them)
function M.setData(data)
    st.byClass, st.names, st.rowInfo, st.kinds = {}, {}, {}, {}
    for _, r in ipairs(data.rows or {}) do st.rowInfo[r.row] = r end
    for _, s in ipairs(data.species or {}) do
        st.kinds[s.kind] = s
        if s.cls and s.cls ~= "" then
            st.names[s.cls] = st.names[s.cls] or s.name
            local t = st.byClass[s.cls] or {}
            t[#t + 1] = s.kind
            st.byClass[s.cls] = t
        end
    end
end

local function battleShown()
    local ok, list = pcall(FindAllOf, "W_BattleTop_C")
    if not ok or type(list) ~= "table" then return false end
    for _, w in ipairs(list) do
        if valid(w) and not name(w):find("^Default__") then
            local okV, vp = pcall(function() return w:IsInViewport() end)
            if okV and vp == true then return true end
        end
    end
    return false
end

-- a field monster's position: its root component's RelativeLocation (a property read, no game function call). The
-- game crashed opening the menu (X) in 0.6.2 inside a UFunction called from Lua on the engine tick (ProcessEvent ->
-- access violation on a freed address, 2026-12-08); K2_GetActorLocation on a monster being torn down (valid actor,
-- freed root component) is the likely one, so monsters being destroyed are skipped and no UFunction is called on them.
-- The player's pawn (never torn down in the field) keeps K2_GetActorLocation.
local function loc(a, isPawn)
    local ok, x, y, z = pcall(function()
        if isPawn then
            local l = a:K2_GetActorLocation()
            return l.X, l.Y, l.Z or 0
        end
        if a.bActorIsBeingDestroyed == true then return nil end
        local rc = a.RootComponent
        if not valid(rc) then return nil end
        local l = rc.RelativeLocation
        return l.X, l.Y, l.Z or 0
    end)
    if ok and type(x) == "number" then return x, y, z end
    return nil
end

local function kindsKey(classes, sorted)
    local t, seen = {}, {}
    for _, cls in ipairs(classes) do
        for _, k in ipairs(st.byClass[cls] or {}) do
            if not seen[k] then seen[k] = true; t[#t + 1] = k end
        end
    end
    if sorted then table.sort(t) end
    return table.concat(t, ",")
end

-- the species of the field monsters near the player, nearest first, as a "k1,k2" key; and of all loaded field
-- monsters (sorted) as the second result
local function nearKey(pc)
    if not (st.byClass and valid(pc)) then return "", nil end
    local okP, pawn = pcall(function() return pc.Pawn end)
    if not (okP and valid(pawn)) then return "", nil end
    local px, py, pz = loc(pawn, true)
    if not px then return "", nil end
    local ok, list = pcall(FindAllOf, "FieldEnemyComponent")
    if not ok then return "", nil end
    if type(list) ~= "table" then return "", "" end
    local r2, l2 = (M.PIN_M * 100) ^ 2, (M.LOCK_M * 100) ^ 2
    local near, all = {}, {}
    for _, c in ipairs(list) do
        local okO, a = pcall(function() return c:GetOwner() end)
        if okO and valid(a) then
            local okC, cls = pcall(function() return a:GetClass():GetFName():ToString() end)
            if okC and st.byClass[cls] then
                all[#all + 1] = cls
                local x, y, z = loc(a)
                local d2 = x and (x - px) ^ 2 + (y - py) ^ 2 + (z - pz) ^ 2
                if d2 and d2 <= r2 then near[#near + 1] = { d2 = d2, cls = cls } end
            end
        end
    end
    table.sort(near, function(a, b) return a.d2 < b.d2 end)
    -- the locked monster's class (about to touch the player) stays first while one of its class is within LOCK_M
    local keep = false
    for i, n in ipairs(near) do
        if n.cls == st.lock and n.d2 <= l2 then
            table.insert(near, 1, table.remove(near, i))
            keep = true
            break
        end
    end
    if not keep then st.lock = near[1] and near[1].d2 <= l2 and near[1].cls or nil end
    local classes = {}
    for i, n in ipairs(near) do classes[i] = n.cls end
    return kindsKey(classes), kindsKey(all, true)
end

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, r = pcall(fn, ...)
    return ok and r or nil
end

-- a field monster is being constructed (inside its spawn, before the next spawn of the same frame reads its row)
local function onNewMonster(c)
    if not st.on then return end
    -- its species (the component's outer is the monster actor) join the core's avoid list before the next spawn
    local key, known = "", nil
    local okO, a = pcall(function() return c:GetOuter() end)
    if okO and valid(a) then
        local okC, cls = pcall(function() return a:GetClass():GetFName():ToString() end)
        if okC and st.byClass and st.byClass[cls] then key, known = kindsKey({ cls }), cls end
    end
    if key ~= "" then burst.known = (burst.known or 0) + 1 end
    if not st.frozen and type(RND_Roll) == "function" and pcall(RND_Roll, M.spread and key or "") then
        burst.rolls = burst.rolls + 1
    end
    if burst.n == 0 then burst.first = st.frame end
    burst.n, burst.last = burst.n + 1, st.frame
    if not burst.frames[st.frame] then burst.frames[st.frame], burst.nFrames = true, burst.nFrames + 1 end
    if #burst.classes < 80 then burst.classes[#burst.classes + 1] = known or false end
end

local function watch()
    if st.watching or type(NotifyOnNewObject) ~= "function" then return end
    st.watching = true
    local ok, err = pcall(NotifyOnNewObject, M.CLASS, onNewMonster)
    if not ok then st.watchErr = tostring(err) end
end

-- the burst is over (no new field monster for BURST_GAP frames): one log line, then reset
local function burstLine()
    local count, total, known = {}, 0, 0
    for _, cls in ipairs(burst.classes) do
        total = total + 1
        if cls then
            known = known + 1
            count[cls] = (count[cls] or 0) + 1
        end
    end
    local distinct, reps = 0, {}
    for cls, n in pairs(count) do
        distinct = distinct + 1
        if n > 1 then reps[#reps + 1] = string.format("%s x%d", st.names[cls] or cls, n) end
    end
    table.sort(reps)
    local line = string.format("spawn burst: %d field monsters in %d frames (%d frames with spawns), %d known: " ..
        "%d species, %d repeats%s; %d re-rolls, %d species known at the spawn", burst.n, burst.last - burst.first + 1,
        burst.nFrames, known, distinct, known - distinct, #reps > 0 and (" (" .. table.concat(reps, ", ") .. ")") or "",
        burst.rolls, burst.known or 0)
    burst.n, burst.frames, burst.nFrames, burst.classes, burst.rolls, burst.known = 0, {}, 0, {}, 0, 0
    return line
end

-- the plan the core has (settings.lua keeps it): for the metal exp line at a battle start
function M.setPlanSource(fn) st.planSource = fn end

-- battle against a metal slime (the nearest pinned species): the exp it gives in each row that can spawn it, so the
-- exp the player sees can be matched with a row and level (2026-12-08: metal exp fix)
local function metalLine()
    local first = tonumber(st.key:match("^(%d+)"))
    local s = first and st.kinds[first]
    if not (s and s.metal and st.planSource) then return nil end
    local plan = st.planSource()
    if not plan then return nil end
    local list = {}
    for row, e in pairs(plan.rows or {}) do
        for _, a in ipairs(e.alts or { e }) do
            if a.species == first and a.exp then
                local r = st.rowInfo[row]
                list[#list + 1] = { level = r and r.level or 0, text = string.format("L%d %d exp (%s)", r and r.level or 0,
                    a.exp, r and r.id or tostring(row)) }
                break
            end
        end
    end
    table.sort(list, function(a, b) return a.level < b.level end)
    local parts = {}
    for i = 1, math.min(#list, 16) do parts[i] = list[i].text end
    return string.format("battle near a %s: it gives %s", s.name, #parts > 0 and table.concat(parts, ", ") or "no row")
end

-- on: the option is in effect (mod active, not paused, per-spawn plan sent). Returns a log line on a change, or nil.
function M.tick(on, playerController)
    st.frame = st.frame + 1
    if not on then
        if st.on then -- switched off: release everything
            st.on, st.frozen, st.key, st.lock, st.all, st.held = false, false, "", nil, nil, {}
            call(RND_Pins, "")
            call(RND_Avoid, "")
            call(RND_Freeze, false)
        end
        return nil
    end
    st.on = true
    watch()
    if st.frame % M.STEP ~= 0 then return nil end
    local msg
    if st.watchErr then
        msg, st.watchErr = "can't watch new field monsters: " .. st.watchErr, nil
        return msg
    end
    if burst.n > 0 and st.frame - burst.last > M.BURST_GAP then return burstLine() end
    local battle = battleShown()
    if battle ~= st.frozen then
        st.frozen = battle
        call(RND_Freeze, battle)
        msg = battle and "battle: per-spawn species frozen" or "battle over: per-spawn species roll again"
        local metal = battle and metalLine()
        if metal then msg = msg .. "; " .. metal end
    end
    if battle then return msg end -- the pins stay as they were when it started
    local pc = type(playerController) == "function" and playerController() or playerController
    local key, all = nearKey(pc)
    -- species near in the last HOLD frames stay pinned (after the ones near now)
    local inKey = {}
    for k in key:gmatch("%d+") do
        inKey[k] = true
        st.held[k] = st.frame
    end
    local extra = {}
    for k, f in pairs(st.held) do
        if st.frame - f > M.HOLD then st.held[k] = nil
        elseif not inKey[k] then extra[#extra + 1] = k end
    end
    if #extra > 0 then
        table.sort(extra, function(a, b) return st.held[a] > st.held[b] or (st.held[a] == st.held[b] and a < b) end)
        key = key == "" and table.concat(extra, ",") or key .. "," .. table.concat(extra, ",")
    end
    if key ~= st.key then
        st.key = key
        st.pinned = call(RND_Pins, key) or 0
    end
    if not M.spread then all = "" end
    if all and all ~= st.all then
        st.all = all
        call(RND_Avoid, all)
    end
    return msg
end

function M.frozen() return st.frozen end
function M.pins() return st.key, st.pinned end

return M
