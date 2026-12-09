-- Randomizer: "Fixed species per spot" support (2026-12-08, research/randomizer/README.md "Fixed species per spawn
-- spot"). Every spawn spot is a row of DT_FieldMonsterPlacement_WMxxx; the game keeps the enemy row index it resolved
-- for the spot in that row (int32 at +0x1E8) and reads it at every spawn. This module
--  * walks each world map's placement table once (one table per tick) and sends the core every row: the DataTable
--    row's address (ForEachRow: GetStructAddress), the enemy row the data says it spawns, the spot ID and the
--    monster's row name (RND_SpotRow). The resolved index is NOT in the DataTable rows (first game test: 0 there) but in
--    the game's own copy of them; the core finds that copy by the ID and monster texts and checks every index before it
--    writes anything;
--  * watches which world map is loaded (the world's name: PL_wm001_Field_00 -> WM001). The plan lends rows per world
--    map (logic.spotPlan), so main.lua sends it again when the world map changes.
local M = { CHECK = 10, TABLE = "/Game/DataTable/Parameter/Field/FieldMonsterArrangement/DT_FieldMonsterPlacement_" }

local st = { frame = 0, wm = nil, world = nil, data = nil, queue = nil, sent = {}, failed = {}, told = nil }

function M.setData(d)
    st.data, st.queue, st.sent, st.failed = d, nil, {}, {}
end

-- PL_wm001_Field_00 -> WM001 (nil for a world without a world map: title, startup)
function M.wmOf(world)
    local n = type(world) == "string" and world:lower():match("^pl_wm(%d+)_") or nil
    return n and ("WM" .. n) or nil
end

function M.current() return st.wm end

-- the core's search for the game's copy of the spot rows takes a few seconds after the start: in a world map with the
-- option on, a notice while it runs and one when it is done (each once). on: fixed spots wanted. Returns a text or nil
function M.notice(on)
    if not on or not st.wm or type(RND_SpotStatus) ~= "function" then return nil end
    local ok, busy, found = pcall(RND_SpotStatus)
    if not ok then return nil end
    if busy and st.told == nil then
        st.told = "searching"
        return "Little Randomizer: finding the spawn spots (a few seconds). Until then monsters come as one species per kind."
    end
    if not busy and st.told == "searching" then
        st.told = "done"
        return string.format("Little Randomizer: every spawn spot has its own species now (%d spots).", found or 0)
    end
    return nil
end

-- one world map's table -> the core; a log line
local function sendTable(wm)
    local p = st.data.places[wm]
    local okL, dt = pcall(LoadAsset, M.TABLE .. wm .. ".DT_FieldMonsterPlacement_" .. wm)
    if not okL or dt == nil then return string.format("spot table %s: not loaded (%s)", wm, tostring(dt)) end
    local addrs, bad = {}, nil
    local okR, err = pcall(function()
        dt:ForEachRow(function(_, row)
            local okA, a = pcall(function() return row:GetStructAddress() end)
            if okA and math.type(a) == "integer" and a ~= 0 then addrs[#addrs + 1] = a
            elseif not bad then bad = tostring(a) end
            -- (no return: builder.lua)
        end)
    end)
    if not okR then return string.format("spot table %s: ForEachRow: %s", wm, tostring(err)) end
    if bad then return string.format("spot table %s: no row address (%s)", wm, bad) end
    if #addrs ~= #p.rows then
        return string.format("spot table %s: %d rows, the data has %d - not used", wm, #addrs, #p.rows)
    end
    RND_SpotTable(wm, #addrs)
    local rows = st.data.rows
    for i, a in ipairs(addrs) do
        local r = p.rows[i]
        local monster = r >= 0 and rows[r + 1] and rows[r + 1].id or ""
        RND_SpotRow(wm, i - 1, a, r, p.ids and p.ids[i] or "", monster)
    end
    st.sent[wm] = true
    return nil
end

local function worldName(pc)
    local ok, n = pcall(function() return pc:GetWorld():GetFName():ToString() end)
    return ok and type(n) == "string" and n or nil
end

-- every tick. Returns changed (the world map changed: send the plan again), a log line or nil
function M.tick(playerController)
    st.frame = st.frame + 1
    local msg
    if st.data and st.data.places and type(RND_SpotTable) == "function" and type(RND_SpotRow) == "function" then
        if not st.queue then
            st.queue = {}
            for wm in pairs(st.data.places) do st.queue[#st.queue + 1] = wm end
            table.sort(st.queue)
        end
        local wm = table.remove(st.queue, 1)
        if wm then
            msg = sendTable(wm)
            if msg then st.failed[#st.failed + 1] = wm end
            if #st.queue == 0 then
                local n = 0
                for _ in pairs(st.sent) do n = n + 1 end
                msg = (msg and msg .. "; " or "") .. string.format("spawn spot rows sent to the core: %d world maps%s",
                    n, #st.failed > 0 and (" (not: " .. table.concat(st.failed, ", ") .. ")") or "")
            end
        end
    end
    if st.frame % M.CHECK ~= 0 then return false, msg end
    local pc = type(playerController) == "function" and playerController() or playerController
    local w = pc and worldName(pc)
    if not w or w == "" or w == st.world then return false, msg end -- no world (loading): keep the last one
    st.world = w
    local wm = M.wmOf(w)
    if wm == st.wm then return false, msg end
    st.wm = wm
    return true, (msg and msg .. "; " or "") .. string.format("world %s: world map %s", w, tostring(wm))
end

return M
