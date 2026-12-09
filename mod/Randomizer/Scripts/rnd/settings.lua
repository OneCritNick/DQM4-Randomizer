-- Randomizer: its options (registered with Mod Hub, which draws the menu and stores the settings: presets, Custom
-- 1-3, the seed) and the plan sent to the C++ core. Conventions: every option independent; in every list the game's
-- behaviour comes first. The seed and the Starter helper are global: not part of presets or custom slots.
local logic = require("rnd.logic")

local M = {}

M.hub = nil -- the Mod Hub client (main.lua)

local MODES = { "off", "random", "rank", "family" }
local MODE_NAMES = { off = "game", random = "any species", rank = "same rank", family = "same family" }

M.TABS = { "Monsters", "Bosses", "Extras" }
M.SEED_MAX = 999999999

M.DEFS = {
    {
        id = "seed", tab = "Monsters", label = "Seed", kind = "seed", max = M.SEED_MAX, button = "New seed",
        help = "The number every random choice comes from: the same seed and options always give the same monsters. " ..
            "Type one (only digits) to share or replay a run, or press New seed. Not part of presets.",
    },
    {
        id = "field.mode", tab = "Monsters", label = "Field monsters", kind = "list", values = MODES, default = "off",
        names = MODE_NAMES,
        help = "Which species replace the wild monsters (one species per kind of monster and area; their battle partners " ..
            "follow). They keep the level of the monster they replace, with their own stats. Same rank / same family: " ..
            "only species of the replaced monster's rank or family.",
    },
    {
        id = "field.perSpawn", tab = "Monsters", label = "Every spawn different", kind = "bool", default = false,
        disabledBy = "field.mode", disabledIf = "off", disabledText = "Needs Field monsters",
        help = "On: every monster that appears in the field is a new random species (each kind of monster gets a set " ..
            "of 40), instead of one species per kind and area. Leaving an area and coming back gives new monsters. " ..
            "The monster you walk into is the one you fight and can scout.",
    },
    {
        id = "field.perSpot", tab = "Monsters", label = "Fixed species per spot", kind = "bool", default = false,
        disabledBy = { { by = "field.mode", is = "off", text = "Needs Field monsters" },
            { by = "field.perSpawn", text = "Every spawn different is on" } },
        help = "On: every spawn spot in the world gets its own species, picked by the seed. A spot always brings the " ..
            "same monster (for this seed and these options), and the spots next to it bring others. Needs Field " ..
            "monsters; Every spawn different replaces it while that is on.",
    },
    {
        id = "field.noRepeats", tab = "Monsters", label = "Each species once", kind = "bool", default = true,
        disabledBy = { { all = { { by = "field.mode", is = "off" }, { by = "strong.mode", is = "off" } },
            text = "Needs Field or Super-strong monsters" } },
        help = "On: species are spread out, none comes twice while unused ones are left (across the game for Field " ..
            "and Super-strong monsters, per region with Every spawn different or Fixed species per spot). Off: every " ..
            "pick is plain random, the same species can come in many places.",
    },
    {
        id = "field.matchSpots", tab = "Monsters", label = "Realistic spawning", kind = "bool", default = false,
        disabledBy = { { by = "field.mode", is = "off", text = "Needs Field monsters" } },
        help = "On: monsters that appear in the air or on water are replaced by floating species only (a walker would " ..
            "hover above the ground or stand in the water). Off: any species anywhere, a little jank included.",
    },
    {
        id = "strong.mode", tab = "Monsters", label = "Super-strong monsters", kind = "list", values = MODES, default = "off",
        names = MODE_NAMES,
        help = "The 15 super-strong monsters at fixed places in the regions (Drakularge, Ursa Major, Green Dragon ...). " ..
            "The new species keeps their level and strength, and they still give their own rewards.",
    },
    {
        id = "starter.mode", tab = "Monsters", label = "Starting monsters", kind = "list", values = MODES, default = "off",
        names = MODE_NAMES,
        help = "The four monsters each heroine can start with (picked by the personality questions). Only for a NEW game: " ..
            "they are given at the start.",
    },
    {
        id = "rewards.original", tab = "Monsters", label = "Vanilla Monster Rewards", kind = "bool", default = false,
        disabledBy = { { by = "field.mode", is = "off", text = "Needs Field monsters" } },
        help = "Field monsters only. Off: the randomized monster gives its own rewards (EXP and gold. Lucky Metal " ..
            "Slime spawns are fun.). On: it gives the EXP and gold the vanilla monster would have given. Item drops " ..
            "always come from the randomized species.",
    },
    {
        id = "metal.keep", tab = "Monsters", label = "Never swap Metal Slimes", kind = "bool", default = false,
        disabledBy = { { all = { { by = "field.mode", is = "off" }, { by = "strong.mode", is = "off" },
            { by = "starter.mode", is = "off" } }, text = "Needs Field, Super-strong or Starting monsters" } },
        help = "Metal Slimes, Liquid Metal Slimes and Metal King Slimes keep their places and never appear elsewhere, " ..
            "in every field mode. Off: they are part of the shuffle like any other species.",
    },
    {
        id = "boss.shuffle", tab = "Bosses", label = "Shuffle bosses", kind = "bool", default = false,
        help = "The bosses trade places: every boss fight has another boss. They keep the strength of the fight they " ..
            "are put in. The boss fights themselves stay unscoutable.",
    },
    {
        id = "boss.field", tab = "Bosses", label = "Bosses in the field", kind = "bool", default = false,
        disabledBy = { { by = "field.mode", is = "off", text = "Needs Field monsters" } },
        help = "The boss versions (as fought in boss battles: boss stats, skills and resistances, immune to most " ..
            "ailments) may replace wild monsters. Very strong for their level. The normal monsters with the same look " ..
            "are in the pool either way.",
    },
    {
        id = "boss.strong", tab = "Bosses", label = "Bosses as super-strong", kind = "bool", default = false,
        disabledBy = { { by = "strong.mode", is = "off", text = "Needs Super-strong monsters" } },
        help = "The boss versions (boss stats, skills and resistances) may replace the super-strong monsters. The " ..
            "normal monsters with the same look are in the pool either way.",
    },
    {
        id = "boss.starter", tab = "Bosses", label = "Bosses as starters", kind = "bool", default = false,
        disabledBy = { { by = "starter.mode", is = "off", text = "Needs Starting monsters" } },
        help = "The boss versions (boss stats, skills and resistances) may be among the starting monsters (new " ..
            "game only). The normal monsters with the same look can be starters either way. " ..
            "Note: boss versions are monsters the normal game never gives you. Once in your party they stay in " ..
            "your save, also without the mod, so keep them out of online play.",
    },
    {
        id = "boss.scout", tab = "Bosses", label = "Scoutable bosses", kind = "bool", default = false,
        disabledBy = { { all = { { by = "boss.field", is = false }, { by = "boss.strong", is = false } },
            text = "Needs Bosses in the field or as super-strong" } },
        help = "Boss versions in the field or as super-strong monsters can be scouted. Off: they can be fought but not " ..
            "scouted. (Real boss fights never allow scouting.) " ..
            "Note: boss versions are monsters the normal game never gives you. Once in your party they stay in " ..
            "your save, also without the mod, so keep them out of online play.",
    },
    {
        id = "talents.mode", tab = "Extras", label = "Random talents", kind = "list", values = { "off", "seed" },
        default = "off", names = { off = "game", seed = "by seed" },
        help = "The two talents of every wild and super-strong monster are picked from the 25 talents wild monsters " ..
            "have in the game (stat boosters, wards, ailment guards). A scouted monster gets its species talent plus " ..
            "one of these.",
    },
    {
        id = "drops.mode", tab = "Extras", label = "Random item drops", kind = "list", values = { "off", "random" },
        default = "off", names = { off = "game", random = "random" },
        help = "Every species drops other items (its normal and its rare drop), picked from all items except key items. " ..
            "The drop chances stay the game's.",
    },
    {
        id = "starter.helper", tab = "Extras", label = "Starter helper", kind = "bool", default = true, global = true,
        help = "At a new game: shows the four monsters each heroine can start with, then at the personality questions " ..
            "which answers give which monster. Closes once you keep a monster. Works with or without randomized " ..
            "starters, also while the mod is off. Not part of presets.",
    },
}

M.PRESETS = {
    { name = "Vanilla", values = {} },
    { name = "Same rank", values = { ["field.mode"] = "rank", ["strong.mode"] = "rank" } },
    { name = "Same family", values = { ["field.mode"] = "family", ["strong.mode"] = "family" } },
    { name = "Random monsters", values = { ["field.mode"] = "random", ["strong.mode"] = "random", ["starter.mode"] = "random" } },
    { name = "Chaos", values = { ["field.mode"] = "random", ["strong.mode"] = "random", ["starter.mode"] = "random",
        ["talents.mode"] = "seed", ["drops.mode"] = "random" } },
    { name = "Boss chaos", values = { ["field.mode"] = "random", ["strong.mode"] = "random", ["starter.mode"] = "random",
        ["talents.mode"] = "seed", ["drops.mode"] = "random", ["boss.shuffle"] = true, ["boss.field"] = true,
        ["boss.strong"] = true, ["boss.starter"] = true, ["boss.scout"] = true } },
}

M.byId = {}
for _, d in ipairs(M.DEFS) do M.byId[d.id] = d end

function M.schema(version)
    return {
        protocol = 1, id = "Randomizer", name = "Randomizer", version = version,
        description = "Seeded monster randomizer: field and super-strong monsters, starters, bosses, talents and item " ..
            "drops. New monsters show from the next area you enter (with Every spawn different or Fixed species per " ..
            "spot: from the next monster that appears).",
        tabs = M.TABS, options = M.DEFS, presets = M.PRESETS,
    }
end

function M.active() return M.hub ~= nil and M.hub.isActive() end

-- the current value from Mod Hub ("mod.active" = the Mod active switch)
function M.get(id)
    if id == "mod.active" then return M.active() end
    if M.hub then return M.hub.get(id) end
    return M.byId[id] and M.byId[id].default
end

-- ---------------------------------------------------------------- the plan -> C++ core

function M.options()
    return {
        field = M.get("field.mode"), strong = M.get("strong.mode"), starter = M.get("starter.mode"),
        noRepeats = M.get("field.noRepeats"), matchSpots = M.get("field.matchSpots"), fieldBosses = M.get("boss.field"),
        strongBosses = M.get("boss.strong"), starterBosses = M.get("boss.starter"), bossShuffle = M.get("boss.shuffle"),
        bossScout = M.get("boss.scout"), rewardsOriginal = M.get("rewards.original"), metalKeep = M.get("metal.keep"),
        talents = M.get("talents.mode"), drops = M.get("drops.mode"), perSpawn = M.get("field.perSpawn"),
        perSpot = M.get("field.perSpot"),
    }
end

M.lastLines = {}   -- what the last plan changed (for the log)
M.lastSignature = nil

local function signature(plan)
    local t = {}
    for row, e in pairs(plan.rows) do
        local alts = {}
        for i, a in ipairs(e.alts or {}) do alts[i] = a.species end
        t[#t + 1] = row .. ":" .. tostring(e.species) .. ":" .. tostring(e.talents[1]) .. ":" .. tostring(e.talents[2]) ..
            ":" .. table.concat(alts, "/")
    end
    for kind, d in pairs(plan.drops) do t[#t + 1] = "d" .. kind .. ":" .. d.drop .. ":" .. d.rare end
    table.sort(t)
    return table.concat(t, ",")
end

-- works out the plan and sends it to the C++ core; false while the core's functions don't exist yet or the hub has
-- not sent the settings. Returns true, changed (the plan differs from the last one sent)
function M.pushToCore()
    if type(RND_Begin) ~= "function" or type(RND_Commit) ~= "function" or type(RND_SetActive) ~= "function" then return false end
    if not (M.hub and M.hub.connected()) then return false end
    if not (logic.data() and logic.data().ready) then return false end -- the game data is not built yet
    local cap = function(row, slot)
        if type(RND_TalentCap) ~= "function" then return 0 end
        local ok, c = pcall(RND_TalentCap, row, slot)
        return ok and c or 0
    end
    local opt = M.options()
    local seed = M.get("seed") or 1
    local plan = logic.plan(seed, opt, cap)
    -- the menu's plan, without the world map ("Fixed species per spot" lends rows per world map: a new world map
    -- sends the plan again, which is not a change of the options)
    local sig = signature(plan) .. "|spots:" .. tostring(opt.perSpot and not opt.perSpawn)
    local spots = nil
    if opt.perSpot and not opt.perSpawn and M.spots and type(RND_Spots) == "function" then
        spots = logic.spotPlan(seed, opt, M.spots.current(), plan, cap)
        if spots then
            for row, e in pairs(spots.rows) do plan.rows[row] = e end
        end
    end
    local function v(x) return x or -1 end
    local function values(e)
        local st, fo = e.stats or {}, e.follow or {}
        return v(st.hp), v(st.mp), v(st.atk), v(st.def), v(st.agi), v(st.wis),
            v(fo.hp), v(fo.mp), v(fo.atk), v(fo.def), v(fo.agi), v(fo.wis), v(e.exp), v(e.gold), v(e.scout)
    end
    M.altsSent = 0
    RND_Begin()
    for row, e in pairs(plan.rows) do
        local a = { values(e) }
        a[16] = v(e.getup)
        RND_Row(row, v(e.species), table.unpack(a, 1, 16))
        if e.alts and type(RND_Alt) == "function" then -- an older core has no per-spawn species
            for _, a in ipairs(e.alts) do RND_Alt(row, v(a.species), values(a)) end
            M.altsSent = M.altsSent + 1
        end
        for slot = 1, 2 do
            if e.talents[slot] then RND_Talent(row, slot, e.talents[slot]) end
        end
    end
    for kind, d in pairs(plan.drops) do RND_Drop(kind, d.drop, d.rare) end
    if spots then
        local t = {}
        for i, r in ipairs(spots.targets) do t[i] = tostring(r) end
        RND_Spots(spots.wm, table.concat(t, ","))
    end
    RND_Commit()
    RND_SetActive(M.active())
    local changed = sig ~= M.lastSignature
    M.lastSignature = sig
    M.lastLines = plan.lines
    M.lastPlan = plan
    M.lastSpots = spots
    return true, changed
end

return M
