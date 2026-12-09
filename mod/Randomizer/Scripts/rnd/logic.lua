-- Randomizer: the plan. Pure Lua (no game calls), so the simulator can check it: from the game data (rnd/data.lua, built in the game by rnd/builder.lua), the
-- options and the seed it works out, for every enemy row, the species and the values the C++ core writes.
--
-- How the game links monsters (research/randomizer/README.md): a field spawn names a DT_BattleEnemy row; the row names
-- the species (int at row+0x28) and holds level, stats, join bonus, rewards, scout factor and two talents. Changing the
-- species of a row changes every spawn (and battle partner) that uses it, from the next spawn on.
--
-- Rules (user decisions 2026-11-29):
--  * a randomized monster keeps the slot's LEVEL but gets its OWN stats: from its own wild row scaled to that level by
--    the game's level curve, or (species without a wild row) the level curve x its stat caps (fitted on the wild rows)
--  * rewards follow the new species too; "Vanilla Monster Rewards" keeps the slot's
--  * starters / super-strong / boss rows keep their special strength: their values x (new species' profile / old's)
--  * starters get the new species' talent in slot 1 (the game adds no species talent to starters)
--  * boss species only with their own toggles; they can't be scouted unless "Scoutable bosses" is on
--  * "Never swap Metal Slimes": metal rows keep their species and metal species are never put elsewhere
--  * "Every spawn different" (2026-12-07): each wild field row gets a SET of species (M.SPAWN_SET; the species the
--    other rows of the same world map use least come first, so a map uses all species about equally) with a full
--    entry per species (entry.alts); the core re-rolls the row between spawns and pins it to the species of a monster
--    near the player (rnd/spawns.lua). 12 per row gave many repeats in game (10 spawns of one row out of 12 species
--    nearly always repeat one); the core takes up to 64
local M = { SPAWN_SET = 40 }

local D -- the data file

-- ---------------------------------------------------------------- seeded random numbers (splitmix64, Lua 5.4 integers)

local function fnv(s)
    local h = -3750763034362895579 -- 0xCBF29CE484222325
    for i = 1, #s do
        h = h ~ s:byte(i)
        h = h * 1099511628211
    end
    return h
end

-- one independent stream per part of the randomizer, so changing one option doesn't reshuffle the others
function M.rng(seed, stream)
    local state = fnv(tostring(seed) .. "/" .. stream)
    local r = {}
    function r.next()
        state = state + -7046029254386353131 -- 0x9E3779B97F4A7C15
        local z = state
        z = (z ~ (z >> 30)) * -4658895280553007687 -- 0xBF58476D1CE4E5B9
        z = (z ~ (z >> 27)) * -7723592293110705685 -- 0x94D049BB133111EB
        return z ~ (z >> 31)
    end
    function r.int(n) return ((r.next() >> 1) % n) + 1 end -- 1 .. n
    function r.pick(list) return list[r.int(#list)] end
    return r
end

-- a new random seed (first start / Reroll): 1 .. 999,999,999
function M.newSeed(entropy)
    local r = M.rng(tostring(entropy), "seed")
    return r.int(999999999)
end

-- ---------------------------------------------------------------- data access

local bySpecies, rowsBySpecies, rankScout, byRow

function M.init(data)
    D = data
    bySpecies, rowsBySpecies, byRow = {}, {}, {}
    for _, row in ipairs(D.rows) do byRow[row.row] = row end
    for _, s in ipairs(D.species) do bySpecies[s.kind] = s end
    local scouts = {}
    for _, row in ipairs(D.rows) do
        if row.role == "wild" or row.role == "strong" or row.role == "boss" then
            local t = rowsBySpecies[row.species] or {}
            t[#t + 1] = row
            rowsBySpecies[row.species] = t
        end
        local s = bySpecies[row.species]
        if row.role == "wild" and s and row.scout > 0 then
            scouts[s.rank] = scouts[s.rank] or {}
            table.insert(scouts[s.rank], row.scout)
        end
    end
    rankScout = {}
    for rank, list in pairs(scouts) do
        table.sort(list)
        rankScout[rank] = list[(#list + 1) // 2]
    end
end

function M.species(kind) return bySpecies[kind] end
function M.data() return D end

local STATS = { "hp", "mp", "atk", "def", "agi", "wis" }
M.STATS = STATS
local CAP = { hp = 9999, mp = 9999, atk = 999, def = 999, agi = 999, wis = 999 }

local function curve(key, L)
    local c = D.model.curves[key]
    local function f(x) return math.exp(c[1] + c[2] * math.log(x) + c[3] * x) end
    if L < 1 then L = 1 end
    local top = D.model.curveTop or 30 -- the highest level the curve was fitted on (demo 30, full game 70)
    if L <= top then return f(L) end
    return f(top) + (L - top) * f(top) * (c[2] / top + c[3])
end

local function reward(points, L)
    local xs, n = D.model.rewardL, #D.model.rewardL
    if L <= xs[1] then return points[1] end
    if L >= xs[n] then return points[n] + (L - xs[n]) * (points[n] - points[n - 1]) / (xs[n] - xs[n - 1]) end
    for i = 1, n - 1 do
        if L <= xs[i + 1] then
            local t = (L - xs[i]) / (xs[i + 1] - xs[i])
            return math.exp(math.log(points[i]) + t * (math.log(points[i + 1]) - math.log(points[i])))
        end
    end
    return points[n]
end

local function round(v, key)
    v = math.floor(v + 0.5)
    if v < 1 then v = 1 end
    if key and CAP[key] and v > CAP[key] then v = CAP[key] end
    return v
end

-- the species' stat profile for one stat: exp(k ln limit), relative to the median species
local function profile(s, key)
    local p = D.model.profile[key]
    local lim = s.lim[key]
    if not lim or lim <= 0 then lim = p.median_lim end
    return math.exp(p.k * (math.log(lim) - math.log(p.median_lim)))
end

-- the species' own wild row nearest to level L (wild rows first, then super-strong / boss rows)
local function ownRow(kind, L)
    local best, bestD
    for _, row in ipairs(rowsBySpecies[kind] or {}) do
        local d = math.abs(row.level - L) + (row.role == "wild" and 0 or 1000)
        if not best or d < bestD then best, bestD = row, d end
    end
    return best
end

-- values for species s at level L in a normal (wild) slot
local function absoluteValues(s, L)
    local v = { stats = {}, follow = {} }
    local own = ownRow(s.kind, L)
    if own and own.role == "wild" then
        for _, k in ipairs(STATS) do
            local f = curve(k, L) / curve(k, own.level)
            v.stats[k] = round(own.stats[k] * f, k)
            v.follow[k] = math.floor(own.follow[k] * f + 0.5)
        end
        v.exp = round(own.exp * reward(D.model.rewardExp, L) / reward(D.model.rewardExp, own.level))
        v.gold = round(own.gold * reward(D.model.rewardGold, L) / reward(D.model.rewardGold, own.level))
        v.scout = own.scout
        v.source = "own row " .. own.id
    else
        local P = D.model.profile
        for _, k in ipairs(STATS) do
            local lim = s.lim[k]
            if not lim or lim <= 0 then lim = P[k].median_lim end
            local stat = curve(k, L) * math.exp(P[k].a + P[k].k * math.log(lim))
            v.stats[k] = round(stat, k)
            v.follow[k] = math.floor(stat * D.model.followRatio[k] + 0.5)
        end
        v.exp = round(reward(D.model.rewardExp, L))
        v.gold = round(reward(D.model.rewardGold, L))
        v.scout = rankScout[s.rank] or 40
        v.source = "level curve x stat caps"
    end
    return v
end

-- values for species s in a special slot (starter / super-strong / boss): the slot's values x profile ratio
local function relativeValues(row, old, s)
    local v = { stats = {}, follow = {}, exp = row.exp, gold = row.gold, scout = row.scout }
    for _, k in ipairs(STATS) do
        local f = profile(s, k) / profile(old, k)
        -- 0 stays 0; 999 and more means "unlimited" (boss MP 9999) and stays as it is
        local keep = row.stats[k] <= 0 or row.stats[k] >= 999
        v.stats[k] = keep and row.stats[k] or round(row.stats[k] * f, k)
        v.follow[k] = math.floor(row.follow[k] * f + 0.5)
    end
    v.source = "slot x profile"
    return v
end

-- ---------------------------------------------------------------- the plan

local function speciesPool(opt, allowBosses)
    local t = {}
    for _, s in ipairs(D.species) do
        if (not s.boss or allowBosses) and not (s.metal and opt.metalKeep) then t[#t + 1] = s end
    end
    return t
end

-- With matchSpots, a row used on low-air or water spots only gets floating species (a walker would hover in the air
-- or stand in the water); ground spots take any species (the game itself puts floating monsters there).
local function needsFloat(row, matchSpots)
    local sp = row.spots or {}
    return matchSpots and ((sp.air or 0) > 0 or (sp.water or 0) > 0) or false
end
M.needsFloat = needsFloat

local function filterPool(pool, mode, old, float)
    local t = {}
    for _, s in ipairs(pool) do
        local okMode = mode == "random" or not old or (mode == "rank" and s.rank == old.rank) or
            (mode == "family" and s.family == old.family)
        if okMode and (not float or s.floats) then t[#t + 1] = s end
    end
    if #t == 0 and float then -- no floating species of that rank / family: any floating species
        for _, s in ipairs(pool) do
            if s.floats then t[#t + 1] = s end
        end
    end
    if #t == 0 then return pool end
    return t
end

-- picks a species for each slot (rows in order); noRepeats: every species once while there are unused ones
local function assign(slots, mode, pool, rng, noRepeats, matchSpots)
    local used = {}
    local out = {}
    -- rows that need floating species first, so the few floating species go there before ground rows take them
    local order = {}
    for i, row in ipairs(slots) do order[i] = row end
    table.sort(order, function(a, b)
        local fa, fb = needsFloat(a, matchSpots), needsFloat(b, matchSpots)
        if fa ~= fb then return fa end
        return a.row < b.row
    end)
    for _, row in ipairs(order) do
        local old = bySpecies[row.species]
        local cand = filterPool(pool, mode, old, needsFloat(row, matchSpots))
        local fresh = {}
        if noRepeats then
            for _, s in ipairs(cand) do
                if not used[s.kind] then fresh[#fresh + 1] = s end
            end
        end
        local s = rng.pick(#fresh > 0 and fresh or cand)
        used[s.kind] = true
        out[row.row] = s
    end
    return out
end

-- per-spawn species sets for the wild field rows: SPAWN_SET species each, from the same candidates as the single
-- choice (mode, floating spots); spread (Each species once): preferring the species the other rows of the same world
-- map use least, else simply random
local function spawnSets(slots, mode, pool, rng, matchSpots, spread)
    local usedIn = {} -- world map -> kind -> true
    local out = {}
    local order = {}
    for i, row in ipairs(slots) do order[i] = row end
    table.sort(order, function(a, b)
        local fa, fb = needsFloat(a, matchSpots), needsFloat(b, matchSpots)
        if fa ~= fb then return fa end
        return a.row < b.row
    end)
    for _, row in ipairs(order) do
        local cand = {}
        for i, s in ipairs(filterPool(pool, mode, bySpecies[row.species], needsFloat(row, matchSpots))) do cand[i] = s end
        for i = #cand, 2, -1 do -- Fisher-Yates
            local j = rng.int(i)
            cand[i], cand[j] = cand[j], cand[i]
        end
        local maps = row.maps or {}
        local uses, at = {}, {}
        for i, s in ipairs(cand) do
            local n = 0
            for _, wm in ipairs(maps) do n = n + (usedIn[wm] and usedIn[wm][s.kind] or 0) end
            uses[s.kind], at[s.kind] = n, i
        end
        if spread then
            table.sort(cand, function(a, b) -- least used first, the shuffle decides among equals
                if uses[a.kind] ~= uses[b.kind] then return uses[a.kind] < uses[b.kind] end
                return at[a.kind] < at[b.kind]
            end)
        end
        local set = {}
        for i = 1, math.min(M.SPAWN_SET, #cand) do set[i] = cand[i] end
        for _, wm in ipairs(maps) do
            usedIn[wm] = usedIn[wm] or {}
            for _, s in ipairs(set) do usedIn[wm][s.kind] = (usedIn[wm][s.kind] or 0) + 1 end
        end
        out[row.row] = set
    end
    return out
end

-- the entry for species s in a row (nil when s is the row's own species: the game's values)
local function entryFor(row, old, s, opt)
    if not (s and old) or s.kind == row.species then return nil end
    local v
    if row.role == "wild" or row.role == "tutorial" then v = absoluteValues(s, row.level)
    else v = relativeValues(row, old, s) end
    if opt.rewardsOriginal or row.role ~= "wild" then v.exp, v.gold = row.exp, row.gold end
    if row.role == "tutorial" then v.scout = row.scout end -- the scout tutorial needs its easy scouts
    if row.role == "strong" then v.scout = row.scout end
    if s.boss and row.role ~= "boss" then v.scout = opt.bossScout and (row.scout > 0 and row.scout or 10) or 0 end
    if row.role == "boss" then v.scout = 0 end -- boss battles can't scout anyway
    return { species = s.kind, stats = v.stats, follow = v.follow, exp = v.exp, gold = v.gold, scout = v.scout,
             talents = {}, source = v.source }
end

-- the entry that gives a row's own species with the game's values
local function gameEntry(row)
    return { species = row.species, stats = row.stats, follow = row.follow, exp = row.exp, gold = row.gold,
             scout = row.scout, talents = {}, source = "the game's" }
end

-- ---------------------------------------------------------------- fixed species per spot (2026-12-08)
-- Every spawn spot names an enemy row, and the game reads the spot's (resolved) row index at every spawn
-- (research/randomizer/README.md). So each spot can get a species of its own: the core points the spot at a LENT row
-- that holds that species at the level of the spot's own row (stats, rewards and scout like a randomized wild row;
-- the spot row's talents and getting-up value). Rows to lend on a world map: wild rows used only on other world maps,
-- then the other-country rows (他国_*, used by no spot). They are lent per world map: the plan is sent again when the
-- world map changes (rnd/spots.lua), and spots of the other maps keep their own rows meanwhile. Each spot gets its own
-- species while the map has enough rows to lend (one per spot), else the spots of a row share a few, in proportion.
-- Species: with Each species once the least used on the map first (every species before any repeats), else simply
-- random (a row's spots still get different ones); same candidates as the field option (mode, floating species on
-- air / water spots with Realistic spawning, bosses with their toggle).
M.LEND_PREFIX = "他国_"

function M.lendRows(wm)
    local wild, other = {}, {}
    for _, row in ipairs(D.rows) do
        local here = false
        for _, m in ipairs(row.maps or {}) do
            if m == wm then here = true end
        end
        if row.role == "wild" and not here then wild[#wild + 1] = row.row
        elseif row.role == "unused" and row.id:sub(1, #M.LEND_PREFIX) == M.LEND_PREFIX then other[#other + 1] = row.row end
    end
    for _, r in ipairs(other) do wild[#wild + 1] = r end
    return wild
end

local function shuffled(list, rng)
    local t = {}
    for i, x in ipairs(list) do t[i] = x end
    for i = #t, 2, -1 do
        local j = rng.int(i)
        t[i], t[j] = t[j], t[i]
    end
    return t
end

-- base: the plan of M.plan (its talents of the spot rows are copied). Returns nil (no spots on wm) or
-- { wm, rows = { [lent row] = entry }, targets = { [spot 1..n] = lent row or -1 }, spots, lent, budget, lines }
function M.spotPlan(seed, opt, wm, base, talentCap)
    local P = D.places and wm and D.places[wm]
    if not P or opt.field == "off" then return nil end
    talentCap = talentCap or function() return 0 end
    local groups, order, nSpots = {}, {}, 0
    for i, r in ipairs(P.rows) do
        local row = byRow[r]
        local old = row and bySpecies[row.species]
        -- rows without an ID name no field map (WM001: 79, 40 of them hint / surprise objects): not real spawn spots,
        -- and the core can't find their copy anyway
        local real = not P.ids or (P.ids[i] or "") ~= ""
        if real and row and old and row.role == "wild" and not (opt.metalKeep and old.metal) then
            local float = opt.matchSpots and (P.kinds[i] == "air" or P.kinds[i] == "water") or false
            local key = r .. (float and "f" or "")
            local g = groups[key]
            if not g then
                g = { row = row, old = old, float = float, spots = {} }
                groups[key] = g
                order[#order + 1] = g
            end
            g.spots[#g.spots + 1] = i
            nSpots = nSpots + 1
        end
    end
    local out = { wm = wm, rows = {}, targets = {}, spots = nSpots, lent = 0, lines = {} }
    for i = 1, #P.rows do out.targets[i] = -1 end
    local lend = M.lendRows(wm)
    out.budget = #lend
    if nSpots == 0 then return out end
    local total = 0
    for _, g in ipairs(order) do
        g.k = #lend >= nSpots and #g.spots or math.max(1, (#lend * #g.spots) // nSpots)
        total = total + g.k
    end
    while total > #lend do -- (only with very few rows to lend) one species less for the largest group
        local big
        for _, g in ipairs(order) do
            if g.k > 1 and (not big or g.k > big.k) then big = g end
        end
        if not big then break end
        big.k, total = big.k - 1, total - 1
    end
    table.sort(order, function(a, b) -- floating spots first (few floating species), then by row
        if a.float ~= b.float then return a.float end
        return a.row.row < b.row.row
    end)
    local rng = M.rng(seed, "spots/" .. wm)
    local pool = speciesPool(opt, opt.fieldBosses)
    local used, distinct = {}, 0
    for _, g in ipairs(order) do
        local cand = shuffled(filterPool(pool, opt.field, g.old, g.float), rng)
        local at = {}
        for i, s in ipairs(cand) do at[s.kind] = i end
        if opt.noRepeats then
            table.sort(cand, function(a, b) -- least used on this map first, the shuffle decides among equals
                local ua, ub = used[a.kind] or 0, used[b.kind] or 0
                if ua ~= ub then return ua < ub end
                return at[a.kind] < at[b.kind]
            end)
        end
        local holders, names = {}, {}
        for j = 1, math.min(g.k, #cand) do
            if out.lent >= #lend then break end
            local s = cand[j]
            if not used[s.kind] then distinct = distinct + 1 end
            used[s.kind] = (used[s.kind] or 0) + 1
            out.lent = out.lent + 1
            local hold = lend[out.lent]
            local e = entryFor(g.row, g.old, s, opt) or gameEntry(g.row)
            e.getup = g.row.getup
            e.talents = {}
            local src = base and base.rows[g.row.row]
            for slot = 1, 2 do
                local t = src and src.talents and src.talents[slot] or g.row.talents[slot]
                local cap = talentCap(hold, slot)
                if t and t ~= "" and cap > 0 and utf8.len(t) + 1 <= cap then e.talents[slot] = t end
            end
            e.lentFor = g.row.row
            out.rows[hold] = e
            holders[#holders + 1] = hold
            if #names < 8 then names[#names + 1] = s.name end
        end
        if #holders > 0 then
            for j, i in ipairs(shuffled(g.spots, rng)) do out.targets[i] = holders[(j - 1) % #holders + 1] end
            if #holders > 8 then names[#names + 1] = string.format("... (+%d)", #holders - 8) end
            out.lines[#out.lines + 1] = string.format("  %s row %d %s L%d (%d spots%s): %s -> %s", wm, g.row.row,
                g.row.id, g.row.level, #g.spots, g.float and ", floating" or "", g.old.name, table.concat(names, ", "))
        end
    end
    table.insert(out.lines, 1, string.format("fixed spots %s: %d spots -> %d species on %d lent rows (%d to lend%s)",
        wm, nSpots, distinct, out.lent, #lend, #lend < nSpots and ", spots of a row share species" or ", one per spot"))
    return out
end

-- opt: { field, strong, starter = "off" | "random" | "rank" | "family", noRepeats, matchSpots, fieldBosses, strongBosses,
--        starterBosses, bossShuffle, bossScout, rewardsOriginal, metalKeep, talents = "off" | "seed",
--        drops = "off" | "random", perSpawn, perSpot (M.spotPlan: sent with the plan) }
-- talentCap(row, slot) -> capacity of that talent text buffer in UTF-16 units incl. the null (0 = unknown)
-- Returns { rows = { [row] = entry }, drops = { [kind] = { drop, rare } }, lines = { log text } }
function M.plan(seed, opt, talentCap)
    talentCap = talentCap or function() return 0 end
    local plan = { rows = {}, drops = {}, lines = {} }
    local metalRow = function(row)
        local s = bySpecies[row.species]
        return opt.metalKeep and s and s.metal
    end
    local groups = { field = {}, strong = {}, starterB = {}, starterN = {}, boss = {} }
    for _, row in ipairs(D.rows) do
        if bySpecies[row.species] and not metalRow(row) then
            if row.role == "wild" or row.role == "tutorial" then table.insert(groups.field, row)
            elseif row.role == "strong" then table.insert(groups.strong, row)
            elseif row.role == "boss" then table.insert(groups.boss, row)
            elseif row.role == "starter" then
                table.insert(row.id:find("ビアンカ") and groups.starterB or groups.starterN, row)
            end
        end
    end

    local chosen, sets = {}, {}
    if opt.field ~= "off" then
        local m = assign(groups.field, opt.field, speciesPool(opt, opt.fieldBosses), M.rng(seed, "field"), opt.noRepeats, opt.matchSpots)
        for k, v in pairs(m) do chosen[k] = v end
        if opt.perSpawn then
            local wild = {}
            for _, row in ipairs(groups.field) do
                if row.role == "wild" then wild[#wild + 1] = row end
            end
            sets = spawnSets(wild, opt.field, speciesPool(opt, opt.fieldBosses), M.rng(seed, "spawns"), opt.matchSpots,
                opt.noRepeats)
            for k, set in pairs(sets) do chosen[k] = set[1] end
        end
    end
    if opt.strong ~= "off" then
        local m = assign(groups.strong, opt.strong, speciesPool(opt, opt.strongBosses), M.rng(seed, "strong"), opt.noRepeats, opt.matchSpots)
        for k, v in pairs(m) do chosen[k] = v end
    end
    if opt.starter ~= "off" then
        local pool = speciesPool(opt, opt.starterBosses)
        local rng = M.rng(seed, "starter")
        for _, g in ipairs({ groups.starterB, groups.starterN }) do
            local m = assign(g, opt.starter, pool, rng, true, false) -- the 4 choices of one heroine are always different
            for k, v in pairs(m) do chosen[k] = v end
        end
    end
    if opt.bossShuffle and #groups.boss > 1 then
        local rng = M.rng(seed, "boss")
        local kinds = {}
        for i, row in ipairs(groups.boss) do kinds[i] = row.species end
        for i = #kinds, 2, -1 do -- Sattolo: a cycle, so every boss moves
            local j = rng.int(i - 1)
            kinds[i], kinds[j] = kinds[j], kinds[i]
        end
        for i, row in ipairs(groups.boss) do chosen[row.row] = bySpecies[kinds[i]] end
    end

    local talentRng = M.rng(seed, "talents")
    local pool = D.talentPool
    for _, row in ipairs(D.rows) do
        local s = chosen[row.row]
        local old = bySpecies[row.species]
        local e = entryFor(row, old, s, opt)
        local set = sets[row.row]
        if set and old then
            -- every species of the set as a full entry (the row's own species: the game's values)
            e = e or gameEntry(row)
            e.alts = {}
            for i, x in ipairs(set) do
                e.alts[i] = entryFor(row, old, x, opt) or { species = row.species, stats = row.stats, follow = row.follow,
                    exp = row.exp, gold = row.gold, scout = row.scout }
            end
        end
        if e and s and old and s.kind ~= row.species then
            if row.role == "starter" and s.talent ~= "" then
                -- the species talent goes into slot 1; if that buffer is too short for it (full game: Nera's 4th slot
                -- has 息吹), into slot 2 (the starter then has its talent + the row's other one)
                local need, c1, c2 = utf8.len(s.talent) + 1, talentCap(row.row, 1), talentCap(row.row, 2)
                if c1 == 0 or need <= c1 then e.talents[1] = s.talent
                elseif need <= c2 then e.talents[2] = s.talent
                else e.talents[1] = s.talent end -- fits neither: the core keeps the game's (logged)
            end
        end
        if opt.talents == "seed" and (row.role == "wild" or row.role == "tutorial" or row.role == "strong") then
            e = e or { talents = {} }
            local taken = {}
            for slot = 1, 2 do
                local cap = talentCap(row.row, slot)
                local fit = {}
                for _, t in ipairs(pool) do
                    if not taken[t.id] and (cap == 0 or utf8.len(t.id) + 1 <= cap) then fit[#fit + 1] = t end
                end
                if #fit > 0 then
                    local t = talentRng.pick(fit)
                    taken[t.id] = true
                    e.talents[slot] = t.id
                end
            end
        end
        if e then
            plan.rows[row.row] = e
            if e.alts then
                local names = {}
                for i = 1, math.min(8, #e.alts) do
                    local a = e.alts[i]
                    names[i] = bySpecies[a.species] and bySpecies[a.species].name or tostring(a.species)
                end
                if #e.alts > 8 then names[#names + 1] = string.format("... (+%d)", #e.alts - 8) end
                plan.lines[#plan.lines + 1] = string.format("row %d %s L%d: %s -> every spawn one of %d: %s",
                    row.row, row.id, row.level, old.name, #e.alts, table.concat(names, ", "))
            elseif e.species then
                local st = e.stats
                plan.lines[#plan.lines + 1] = string.format("row %d %s L%d: %s -> %s (%s) hp %d mp %d atk %d def %d agi %d wis %d, exp %d, gold %d, scout %d",
                    row.row, row.id, row.level, old.name, s.name, e.source, st.hp, st.mp, st.atk, st.def, st.agi, st.wis,
                    e.exp, e.gold, e.scout)
            end
        end
    end

    if opt.drops == "random" then
        local rng = M.rng(seed, "drops")
        local items = D.items
        for _, s in ipairs(D.species) do
            local a = rng.pick(items)
            local b = rng.pick(items)
            if #items > 1 then
                while b.row == a.row do b = rng.pick(items) end
            end
            plan.drops[s.kind] = { drop = a.row, rare = b.row }
        end
    end
    return plan
end

return M
