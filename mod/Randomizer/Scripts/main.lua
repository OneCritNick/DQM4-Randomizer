--[[
Little Randomizer: a seeded monster randomizer for Dragon Quest Monsters: The Withered World (the full game and the demo).
Needs Mod Hub (its options, presets and the seed are in the Mod Hub menu, default key F4).

Two parts in one mod folder:
  dlls/main.dll       C++ core: finds the game's own copy of its monster tables in memory and writes the plan
  Scripts/main.lua    this script: registers the options with Mod Hub; rnd/logic.lua works out the plan from the seed
                      and the options (rnd/data.lua = the game's data); rnd/starters.lua = the starter helper overlay

The game data (species, enemy rows, items, names, the starter scene) is built inside the game from the game's own
tables (rnd/builder.lua, about a second after the start; nothing of the game is shipped) and kept in gamedata.lua in
the mod folder as a fallback. The core gets a description of the tables from that data (RND_Layout: row counts, each
row's species and talents, each species' drops) and only uses arrays in memory that hold exactly that. The plan is sent
to the core once the data is there, the hub has sent the settings, the core's RND_* functions exist and it has found
the game's data (talent texts must fit the game's own buffers, so the plan needs their sizes), and again on every
change in the menu. Field monsters take their species when they spawn: changes show from the next area entered.
Online: Mod Hub's online guard pauses the mod while an online screen is open (hub.isActive() false: the core writes
the game's own values back, as with Mod active off).
Every spawn different (rnd/spawns.lua): the core re-rolls the field rows between spawns; monsters near the player pin
their rows to their species and a battle freezes all rows, so the battle and the scout get the monster you saw.
Fixed species per spot (rnd/spots.lua, logic.spotPlan): every spawn spot of the loaded world map is pointed at a lent
enemy row holding its own seeded species; the plan is sent again when the world map changes.
]]

for _, dir in ipairs({ "ue4ss/Mods/Randomizer/Scripts/", "Mods/Randomizer/Scripts/",
    "ue4ss/Mods/ModHub/Scripts/", "Mods/ModHub/Scripts/" }) do
    package.path = dir .. "?.lua;" .. package.path
end

local VERSION = "0.8.0"
local function log(f, ...) print(string.format("[Randomizer] " .. f .. "\n", ...)) end

local okHub, hub = pcall(require, "modhub.client")
if not okHub then
    log("v%s: Mod Hub is not installed. The Randomizer needs it (its options are in the Mod Hub menu): nothing changes.",
        VERSION)
    return
end

local logic = require("rnd.logic")
local data = require("rnd.data")
local builder = require("rnd.builder")
local store = require("mh.store") -- Mod Hub's serializer (the mod already needs Mod Hub)
local S = require("rnd.settings")
local starters = require("rnd.starters")
local spawns = require("rnd.spawns")
local spots = require("rnd.spots")

S.hub = hub
S.spots = spots
hub.register(S.schema(VERSION))
log("v%s loaded: options are in the Mod Hub menu", VERSION)
-- the online guard lives in Mod Hub (1.2.0+); the client comes from the hub's folder, so an older hub has none
if type(hub.online) ~= "function" then
    log("this Mod Hub has no online guard: update Mod Hub to 1.2.0 or newer (it pauses the mods on online screens)")
    hub.notice("Little Randomizer: please update Mod Hub to 1.2.0 or newer (online guard).", 8)
end

local function logPlan(full)
    if full then
        log("plan for seed %s: %d monsters changed", tostring(S.get("seed")), #S.lastLines)
        for _, l in ipairs(S.lastLines) do log("  %s", l) end
    end
    local sp = S.lastSpots
    if sp then
        for _, l in ipairs(sp.lines) do log("%s", l) end
    end
end

-- a change in the menu: send the plan again (in the tick, once the core is there)
local needPush, firstValues = false, true
hub.onApply(function(_, active, changed, first)
    if first then
        log("settings from Mod Hub: seed %s, mod %s", tostring(S.get("seed")), active and "active" or "OFF")
    elseif #changed > 0 then
        log("changed: %s", table.concat(changed, ", "))
    end
    needPush = true
end)

-- ---------------------------------------------------------------- the game data (built in the game)

local modDir = "ue4ss/Mods/Randomizer/"
for _, d in ipairs({ "ue4ss/Mods/Randomizer/", "Mods/Randomizer/" }) do
    local f = io.open(d .. "Scripts/main.lua", "r")
    if f then
        f:close()
        modDir = d
        break
    end
end
local CACHE = modDir .. "gamedata.lua"
local BUILD_AT, RETRY_FRAMES, ATTEMPTS = 60, 600, 3
local dataState = { phase = "waiting", attempts = 0, nextTry = BUILD_AT, why = nil, fromCache = false }

local function useData(d)
    for k in pairs(data) do data[k] = nil end
    for k, v in pairs(d) do data[k] = v end
    logic.init(data)
    spawns.setData(data)
    spawns.setPlanSource(function() return S.lastPlan end)
    spots.setData(data)
    data.ready = true
    dataState.phase = "ready"
end

local function onBuilt(d, why)
    if d then
        useData(d)
        local ok, err = store.saveFile(CACHE, "-- The Randomizer's game data, built in the game from the game's own tables " ..
            "(rebuilt at every start; this copy is only a fallback). Delete it any time.\n", d)
        if not ok then log("could not save %s: %s", CACHE, tostring(err)) end
        return
    end
    dataState.attempts = dataState.attempts + 1
    dataState.why = why
    log("could not read the game's monster data (attempt %d of %d): %s", dataState.attempts, ATTEMPTS, tostring(why))
    if dataState.attempts < ATTEMPTS then
        dataState.phase = "waiting"
        dataState.nextTry = dataState.nextTry + RETRY_FRAMES
        return
    end
    local cached = store.loadFile(CACHE)
    if cached and not builder.check(cached) then
        useData(cached)
        dataState.fromCache = true
        log("using the game data built at an earlier start (%s)", CACHE)
    else
        dataState.phase = "failed"
        log("no game data: the Randomizer can't change anything this session")
    end
end

-- the table description for the core (once per start, as soon as the data and the core are there)
local layoutSent = false
local function sendLayout()
    if layoutSent or not data.ready or type(RND_Layout) ~= "function" then return end
    layoutSent = true
    local kinds = data.kindCount or 0
    if kinds == 0 then
        for _, s in ipairs(data.species) do kinds = math.max(kinds, s.kind + 1) end
    end
    RND_Layout(#data.rows, kinds)
    for _, row in ipairs(data.rows) do
        RND_ExpectRow(row.row, row.species, row.talents[1] or "", row.talents[2] or "")
    end
    for _, s in ipairs(data.species) do RND_ExpectKind(s.kind, s.drop, s.rare) end
    RND_LayoutDone()
    log("table description sent to the core: %d enemy rows, %d species", #data.rows, kinds)
end

local pushedFull = false -- the whole plan was logged once in state 1
local pushedState = nil -- the core state the last push happened in (0 = data not found yet, 1 = found)
local frame = 0
local warned = false
local starterErr = false
local spawnErr = false
local spotErr = false
local lastStatus = nil

local function coreState()
    if type(RND_Status) ~= "function" then return nil end
    local ok, text, s, gt = pcall(RND_Status)
    if not ok then return nil end
    return s, text, gt
end

local function tick()
    frame = frame + 1
    hub.tick()
    if dataState.phase == "waiting" and frame >= dataState.nextTry then
        dataState.phase = "reading"
        builder.start(onBuilt)
    end
    if builder.busy() then builder.tick() end
    local okL, errL = pcall(sendLayout)
    if not okL then log("could not describe the tables to the core: %s", tostring(errL)) end
    local state, text, gt = coreState()
    if hub.connected() and state ~= nil and (needPush or (state == 1 and pushedState ~= 1)) then
        local ok, res, changed = pcall(S.pushToCore)
        if ok and res then
            local wasFirst = firstValues
            firstValues = false
            needPush = false
            pushedState = state
            if state == 1 then
                logPlan(changed or wasFirst or pushedFull ~= true)
                pushedFull = true
                if changed and not wasFirst then
                    hub.notice("Little Randomizer: the new monsters appear from the next area you enter (or teleport).", 5)
                end
            end
        elseif not ok then
            log("could not send the plan to the core: %s", tostring(res))
            needPush, pushedState = false, 1 -- don't spam
        end
    elseif state == nil and frame > 3000 and not warned then
        warned = true
        log("the core (dlls/main.dll) did not register its functions: is it installed and enabled?")
    end
    if frame % 30 == 1 then
        local st, level = "The mod's core (main.dll) is not loaded - check that dlls/main.dll is installed.", "warn"
        if state ~= nil then
            st = tostring(text) .. ((gt and state == 1) and " Gameplay Tweaks found: its options apply on top." or "")
            level = state == 1 and "ok" or (state == 0 and "info" or "warn")
        end
        if dataState.phase == "failed" then
            st, level = "Could not read the game's monster data (" .. tostring(dataState.why) .. "): see UE4SS.log.", "warn"
        elseif dataState.phase ~= "ready" then
            st, level = "Reading the game's monster data...", "info"
        elseif dataState.fromCache then
            st = st .. " (game data from an earlier start)"
        end
        if st ~= lastStatus then
            lastStatus = st
            hub.status(st, level)
        end
    end
    local perSpawn = state == 1 and S.active() and S.get("field.mode") ~= "off" and
        S.get("field.perSpawn") == true and (S.altsSent or 0) > 0
    spawns.spread = S.get("field.noRepeats") ~= false
    local okP, msg = pcall(spawns.tick, perSpawn, hub.playerController)
    if not okP and not spawnErr then
        spawnErr = true
        log("every-spawn-different error: %s", tostring(msg))
    elseif okP and msg then
        log("%s", msg)
    end
    local okW, mapChanged, wmsg = pcall(spots.tick, hub.playerController)
    if not okW and not spotErr then
        spotErr = true
        log("fixed-spot error: %s", tostring(mapChanged))
    elseif okW then
        if wmsg then log("%s", wmsg) end
        -- a new world map: the rows lent to spots are another map's now
        local spotsOn = S.active() and S.get("field.perSpot") == true and
            S.get("field.perSpawn") ~= true and S.get("field.mode") ~= "off"
        if mapChanged and spotsOn then needPush = true end
        if frame % 30 == 15 then
            local text = spots.notice(spotsOn)
            if text then
                log("%s", text)
                hub.notice(text, 6)
            end
        end
    end
    local okS, errS = pcall(starters.tick, hub.playerController)
    if not okS and not starterErr then
        starterErr = true -- once: it runs every 10 frames
        log("starter helper error: %s", tostring(errS))
    end
end

if EngineTickAvailable then
    LoopInGameThreadAfterFrames(1, function() tick(); return false end)
else
    LoopInGameThreadWithDelay(10, function() tick(); return false end)
end
