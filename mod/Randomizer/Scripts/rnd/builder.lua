-- Randomizer: builds the game data (rnd.data) inside the game from the game's own tables, so the mod ships no game
-- data. A Lua port of randomizer/tools/build_data.py (which stays as the reference: the simulator checks that both
-- give the same data). Research: research/randomizer_data/README.md.
--
-- Reading (game thread): LoadAsset returns each table (the game loads most of them itself at startup; the starter
-- scene's tables are loaded by LoadAsset, ~8 ms each). Rows via ForEachRow; the callback must return nothing (UE4SS
-- only cleans its Lua stack for a non-boolean return). Values: numbers / booleans as they are, FString / FName /
-- FText via ToString(). A field the table doesn't have raises an error when read (translation_id in two name tables).
-- One table per tick, so the game never stalls (the largest table takes ~45 ms).
-- A table with "optional" may be missing (the demo has only the WM001 placements); "append" adds its rows to the rows
-- read before under the same key (the full game's world maps WM000..WM006 + WM101).
local M = { VERSION = 6 }

local log = function(f, ...) print(string.format("[Randomizer] " .. f .. "\n", ...)) end
M.setLog = function(fn) log = fn end

-- ---------------------------------------------------------------- the tables

local NAME_PARAM = { "ID", "translation_id?" }
local NAME_POS = { "Label", "eng_sgl_list", "eng_sgl_m" }
M.TABLES = {
    { key = "kinds", path = "Parameter/Monster/MonsterKind/DT_MonsterKind", fields = { "ID", "rank", "lineage_id",
        "base_size", "skill", "limit_hp", "limit_mp", "limit_attack", "limit_defensive", "limit_agility",
        "limit_intelligence", "trial_library_no", "model_id", "drop_item", "drop_item_rare", "name_for_sort?",
        "collabo_original_kind?" } },
    { key = "models", path = "Parameter/Monster/MonsterModel/DT_MonsterModel", fields = { "ID", "idle_anim_z_min",
        "walk_anim_z_min", "model_major_id", "model_minor_id", "model_name" } },
    { key = "enemies", path = "Parameter/Battle/Enemy/DT_BattleEnemy", fields = { "Identifier", "monster_id", "Level",
        "hp", "mp", "attack", "defence", "Speed", "wise", "follow_adjust_hp", "follow_adjust_mp", "follow_adjust_attack",
        "follow_adjust_defence", "follow_adjust_speed", "follow_adjust_wise", "exp", "gold", "scout_factor",
        "getting_up_factor", "skill_id_1", "skill_id_2", "is_strong" } },
    -- the field spawns: WM001 in the demo, every world map in the full game (filled in below)
    { key = "skills", path = "Parameter/Monster/MonsterKind/DT_MonsterSkill", fields = { "ID" } },
    { key = "items", path = "Parameter/Item/ItemKind/DT_Item", fields = { "ID", "category_id" } },
    { key = "firstSelect", path = "Parameter/event/DT_FirstSelectMonster", fields = { "answer1", "answer2", "answer3",
        "bianca_get_monster_id", "flora_get_monster_id" } },
    { key = "talk", path = "Localization/event/TalkText/CSL/DT_B001A01_CS02_EN-GB", fields = { "talk_text_id",
        "talk_text" } },
    { key = "kindNames", path = "Parameter/Monster/MonsterKind/DT_MonsterKindName", fields = NAME_PARAM },
    { key = "kindPos", path = "Localization/PartOfSpeech/DT_MonsterKindName", fields = NAME_POS },
    { key = "skillNames", path = "Parameter/Monster/MonsterKind/DT_MonsterSkillName", fields = NAME_PARAM },
    { key = "skillPos", path = "Localization/PartOfSpeech/DT_MonsterSkillName", fields = NAME_POS },
    { key = "itemNames", path = "Parameter/Item/ItemKind/DT_UITextItemName", fields = NAME_PARAM },
    { key = "itemPos", path = "Localization/PartOfSpeech/DT_UITextItemName", fields = NAME_POS },
}
for i, wm in ipairs({ "WM001", "WM000", "WM002", "WM003", "WM004", "WM005", "WM006", "WM101" }) do
    table.insert(M.TABLES, 4 + i - 1, { key = "placements", append = true, optional = wm ~= "WM001", tag = wm,
        path = "Parameter/Field/FieldMonsterArrangement/DT_FieldMonsterPlacement_" .. wm,
        fields = { "ID", "monster", "first_attendant", "second_attendant", "third_attendant", "arrangement_type" } })
end

local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

-- a property value as plain Lua data
local function conv(v)
    local t = type(v)
    if t == "number" or t == "boolean" or t == "string" or t == "nil" then return v end
    local okS, s = pcall(function() return v:ToString() end)
    if okS and type(s) == "string" then return s end
    local okG, inner = pcall(function() return v:get() end)
    if okG and inner ~= nil and inner ~= v then return conv(inner) end
    return nil
end

-- one table -> list of rows (field -> value), or nil + reason. Fields ending in "?" are optional.
function M.readTable(t)
    local name = t.path:match("([^/]+)$")
    local okL, dt = pcall(LoadAsset, "/Game/DataTable/" .. t.path .. "." .. name)
    if not okL then return nil, name .. ": LoadAsset: " .. tostring(dt) end
    if not valid(dt) then return nil, name .. ": not loaded" end
    local rows, absent, problem = {}, {}, nil
    local okR, errR = pcall(function()
        dt:ForEachRow(function(_, row)
            if problem then return true end -- stop
            local r = {}
            for _, spec in ipairs(t.fields) do
                local f = spec:gsub("%?$", "")
                if not absent[f] then
                    local okV, v = pcall(function() return row[f] end)
                    if okV then
                        r[f] = conv(v)
                    elseif spec:sub(-1) == "?" and #rows == 0 then
                        absent[f] = true -- the table has no such column
                    else
                        problem = name .. ": field " .. f .. " not readable"
                        return true
                    end
                end
            end
            rows[#rows + 1] = r
            -- (no return: see the header)
        end)
    end)
    if not okR then return nil, name .. ": ForEachRow: " .. tostring(errR) end
    if problem then return nil, problem end
    if #rows == 0 then return nil, name .. ": no rows" end
    return rows
end

-- ---------------------------------------------------------------- the build (port of build_data.py)

-- Metal Slime family members that "Never swap Metal Slimes" protects (none is in the demo).
local METAL_IDS = { ["メタルスライム"] = true, ["はぐれメタル"] = true, ["メタルキング"] = true }

-- the game's wild-monster level curves F(L) = exp(c0 + c1 ln L + c2 L) (research/gameplay_level/README.md) and
-- rewards: the demo's, only used if the game has too few wild rows to fit them (M.build fits them from the rows)
local CURVES = {
    hp = { 1.9487, 0.4855, 0.09306 }, mp = { 1.7715, 0.2590, 0.08601 }, atk = { 2.1390, 0.3672, 0.06081 },
    def = { 1.8952, 0.3912, 0.06012 }, agi = { 1.9852, 0.4030, 0.05624 }, wis = { 2.0073, 0.2510, 0.07425 },
}
local REWARD_L = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 20, 25, 30 }
local REWARD_EXP = { 3.5, 5.5, 8.5, 12, 18, 25, 32, 43.5, 51, 64, 376, 604, 911 }
local REWARD_GOLD = { 5.5, 9, 10, 11, 11, 12, 13, 18.5, 24, 28, 269, 346, 427 }

-- our stat key, enemy row column, kind limit column, join bonus column
local STATS = {
    { "hp", "hp", "limit_hp", "follow_adjust_hp" }, { "mp", "mp", "limit_mp", "follow_adjust_mp" },
    { "atk", "attack", "limit_attack", "follow_adjust_attack" }, { "def", "defence", "limit_defensive", "follow_adjust_defence" },
    { "agi", "Speed", "limit_agility", "follow_adjust_speed" }, { "wis", "wise", "limit_intelligence", "follow_adjust_wise" },
}

-- the starter scene (DT_B001A01_CS02_EN-GB; "Flora" is Nera in the English game)
local SCENE_TEXTS = {
    choose = "B001A01_CS02_S03800", confirmBianca = "B001A01_CS02_S03900", confirmNera = "B001A01_CS02_S04000",
    intro = "B001A01_CS02_S04100", keep = "B001A01_CS02_S04900", kept = "B001A01_CS02_S05000",
    again = "B001A01_CS02_S05100",
}
local QUESTION_IDS = {
    bianca = { "B001A01_CS02_S04400_Bianca", "B001A01_CS02_S04500_Bianca", "B001A01_CS02_S04600_Bianca" },
    nera = { "B001A01_CS02_S04400_Flora", "B001A01_CS02_S04500_Flora", "B001A01_CS02_S04600_Flora" },
}

local function startsWith(s, p) return s:sub(1, #p) == p end
local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end
local function mean(t)
    local s = 0
    for _, x in ipairs(t) do s = s + x end
    return s / #t
end
local function median(t)
    local c = {}
    for i, x in ipairs(t) do c[i] = x end
    table.sort(c)
    local n = #c
    if n % 2 == 1 then return c[(n + 1) // 2] end
    return (c[n // 2] + c[n // 2 + 1]) / 2
end

-- parameter "name" table (ID per row) + PartOfSpeech table (Label + English per row): ID -> English. Rows are matched by
-- translation_id = Label when the parameter row has one, else by row order (LibraryBuilder Texts.cs)
local function names(param, pos, into)
    local byLabel = {}
    for _, r in ipairs(pos) do
        local l = r.Label or ""
        if byLabel[l] == nil then byLabel[l] = r end
    end
    for i, p in ipairs(param) do
        local tid = p.translation_id
        local row
        if tid and tid ~= "" then row = byLabel[tid] else row = pos[i] end
        local en = ""
        if row then
            en = trim(row.eng_sgl_list)
            if en == "" then en = trim(row.eng_sgl_m) end
        end
        local id = p.ID or ""
        if en ~= "" and into[id] == nil then into[id] = en end
    end
end

-- the wild-monster curve F(L); above the highest fitted level a straight line with the slope there
local function curve(curves, top, key, L)
    local c = curves[key]
    local f = function(x) return math.exp(c[1] + c[2] * math.log(x) + c[3] * x) end
    L = math.max(1, L)
    if L <= top then return f(L) end
    return f(top) + (L - top) * f(top) * (c[2] / top + c[3])
end

-- least squares y = c1 + c2 ln L + c3 L (normal equations + Gaussian elimination, like build_data.py)
local function fitCurve(Ls, ys)
    local A, b = { { 0, 0, 0 }, { 0, 0, 0 }, { 0, 0, 0 } }, { 0, 0, 0 }
    for i, L in ipairs(Ls) do
        local x = { 1.0, math.log(L), L + 0.0 }
        for r = 1, 3 do
            for c = 1, 3 do A[r][c] = A[r][c] + x[r] * x[c] end
            b[r] = b[r] + x[r] * ys[i]
        end
    end
    for p = 1, 3 do
        for r = p + 1, 3 do
            local f = A[r][p] / A[p][p]
            for c = p, 3 do A[r][c] = A[r][c] - f * A[p][c] end
            b[r] = b[r] - f * b[p]
        end
    end
    local c = { 0, 0, 0 }
    for r = 3, 1, -1 do
        local v = b[r]
        for k = r + 1, 3 do v = v - A[r][k] * c[k] end
        c[r] = v / A[r][r]
    end
    return c
end

-- T: key -> rows (M.TABLES). Returns the data table (the same shape as build_data.py's output).
function M.build(T)
    local kinds, enemies, placements, items = T.kinds, T.enemies, T.placements, T.items
    local models = {}
    for _, m in ipairs(T.models) do models[m.ID] = m end
    local en = {} -- ID -> English (monsters, then talents, then items, like the reference)
    names(T.kindNames, T.kindPos, en)
    names(T.skillNames, T.skillPos, en)
    names(T.itemNames, T.itemPos, en)
    local kindIndex, itemIndex, skillIds = {}, {}, {}
    for i, k in ipairs(kinds) do kindIndex[k.ID] = i - 1 end -- a repeated ID: the last row (like the reference)
    for i, it in ipairs(items) do itemIndex[it.ID] = i - 1 end
    for _, s in ipairs(T.skills) do skillIds[s.ID] = true end

    -- which enemy rows the field uses, and on which kinds of spawn spot (only the spawn's own monster stands on it)
    local SPOT = { ["地上"] = "ground", ["低空"] = "air", ["水中"] = "water", ["地中"] = "under" }
    local spots, used, maps = {}, {}, {}
    for _, p in ipairs(placements) do
        if p.monster and p.monster ~= "" then
            local t = spots[p.monster] or {}
            spots[p.monster] = t
            local k = SPOT[p.arrangement_type] or "ground"
            t[k] = (t[k] or 0) + 1
        end
    end
    for _, p in ipairs(placements) do
        for _, col in ipairs({ "monster", "first_attendant", "second_attendant", "third_attendant" }) do
            local v = p[col]
            if v and v ~= "" then
                used[v] = (used[v] or 0) + 1
                maps[v] = maps[v] or {}
                if p.wm then maps[v][p.wm] = true end
            end
        end
    end

    local function role(e)
        local ident = e.Identifier
        if startsWith(ident, "ボス_") then
            -- a boss's escorts (full game: Jock Barrow's Skeletons, Horationa's Followers / Piña Marauders) have their
            -- own boss-only kinds; they stay as they are
            local m = e.monster_id or ""
            if m:find("お供", 1, true) or m:find("手下", 1, true) then return "escort" end
            return "boss"
        end
        if ident:find("初期仲間", 1, true) then return "starter" end
        if startsWith(ident, "闘技場") then return "arena" end
        if startsWith(ident, "チュートリアル") then return "tutorial" end
        local ki = kindIndex[e.monster_id]
        if ki == nil or startsWith(kinds[ki + 1].ID, "trial_dummy") then return "unused" end
        if e.is_strong then return "strong" end
        return used[ident] and "wild" or "unused"
    end

    -- the world maps a row is used on, sorted (rows of one world map are live together: per-spawn species sets)
    local function mapList(ident)
        local t = {}
        for wm in pairs(maps[ident] or {}) do t[#t + 1] = wm end
        table.sort(t)
        return t
    end

    local outRows = {}
    for r, e in ipairs(enemies) do
        local stats, follow = {}, {}
        for _, s in ipairs(STATS) do
            stats[s[1]] = e[s[2]]
            follow[s[1]] = e[s[4]]
        end
        outRows[#outRows + 1] = {
            row = r - 1, id = e.Identifier, role = role(e), species = kindIndex[e.monster_id] or -1, level = e.Level,
            stats = stats, follow = follow, exp = e.exp, gold = e.gold, scout = e.scout_factor, getup = e.getting_up_factor,
            talents = { e.skill_id_1, e.skill_id_2 }, spawns = used[e.Identifier] or 0, spots = spots[e.Identifier] or {},
            maps = mapList(e.Identifier),
        }
    end

    -- the spawn spots of every world map in table order (the order of the game's own row list, which the core walks):
    -- the enemy row each one spawns (-1 none) and its kind of spot ("Fixed species per spot", logic.lua)
    local firstRow = {}
    for _, row in ipairs(outRows) do
        if firstRow[row.id] == nil then firstRow[row.id] = row.row end
    end
    local places = {}
    for _, p in ipairs(placements) do
        if p.wm then
            local t = places[p.wm]
            if not t then
                t = { rows = {}, kinds = {}, ids = {} }
                places[p.wm] = t
            end
            local m = p.monster or ""
            t.rows[#t.rows + 1] = m ~= "" and firstRow[m] or -1
            t.kinds[#t.kinds + 1] = SPOT[p.arrangement_type] or "ground"
            t.ids[#t.ids + 1] = p.ID or ""
        end
    end

    local bossKinds, airKinds, rowKinds = {}, {}, {}
    for _, row in ipairs(outRows) do
        if row.role == "boss" then bossKinds[row.species] = true end
        if row.spots.air then airKinds[row.species] = true end
        if row.role ~= "unused" and row.role ~= "arena" and row.role ~= "escort" then rowKinds[row.species] = true end
    end
    -- the species: the library's monsters (a reading, no collab copy), the demo's library (trial_library_no), or used
    -- by a story or field row; no placeholders, and no other non-boss kind named "xxx_yyy" (arena specials)
    local species, inPool = {}, {}
    for i0 = 0, #kinds - 1 do
        local k = kinds[i0 + 1]
        local collab = k.collabo_original_kind or ""
        local real = trim(k.name_for_sort) ~= "" and (collab == "" or collab == "None")
        local demo = real or (k.trial_library_no or 0) > 0 or rowKinds[i0]
        local skip = not (demo or bossKinds[i0]) or startsWith(k.ID, "trial_dummy") or startsWith(k.ID, "体験版ダミー")
        if not skip and k.ID:find("_", 1, true) and not bossKinds[i0] and not real then skip = true end
        if not skip then
            local lim = {}
            for _, s in ipairs(STATS) do lim[s[1]] = k[s[3]] end
            local m = models[k.model_id]
            local floats = false
            if m then floats = math.min(m.idle_anim_z_min, m.walk_anim_z_min) >= 20 end
            species[#species + 1] = {
                kind = i0, id = k.ID, name = en[k.ID] or k.ID, rank = k.rank, family = k.lineage_id, size = k.base_size,
                talent = skillIds[k.skill] and k.skill or "", lim = lim, boss = bossKinds[i0] == true,
                metal = METAL_IDS[k.ID] == true, drop = itemIndex[k.drop_item] or -1, rare = itemIndex[k.drop_item_rare] or -1,
                floats = floats or airKinds[i0] == true,
                -- the field actor's class (BP_M<major>_<minor>_<model_name>_C): which species a field monster is
                cls = m and string.format("BP_M%03d_%02d_%s_C", m.model_major_id, m.model_minor_id, m.model_name) or "",
            }
            inPool[i0] = true
        end
    end

    local limOf = {}
    for _, s in ipairs(species) do limOf[s.kind] = s.lim end
    local wild = {}
    for _, row in ipairs(outRows) do
        if (row.role == "wild" or row.role == "strong") and inPool[row.species] and row.exp > 0 and row.stats.hp > 4
            and row.stats.mp < 999 and row.level >= 1 then
            wild[#wild + 1] = row
        end
    end
    -- the wild-monster level curves and rewards from this game's wild rows (per-level medians; the demo's rows give
    -- the constants above, the full game's go up to level 70)
    -- without the metal slime family: their huge exp made the reward curve useless at the levels where only metal
    -- rows exist (full game L37 / L47: the curve read 35870 / 98775 exp, so a Liquid Metal Slime moved to L5 got 17 exp)
    local metalKind = {}
    for _, s in ipairs(species) do if s.metal then metalKind[s.kind] = true end end
    local byLevel, levels = {}, {}
    for _, row in ipairs(wild) do
        if not metalKind[row.species] then
            local t = byLevel[row.level]
            if not t then
                t = {}
                byLevel[row.level] = t
                levels[#levels + 1] = row.level
            end
            t[#t + 1] = row
        end
    end
    table.sort(levels)
    local curves = {}
    for _, s in ipairs(STATS) do
        local key, Ls, ys = s[1], {}, {}
        for _, L in ipairs(levels) do
            local v = {}
            for _, row in ipairs(byLevel[L]) do v[#v + 1] = row.stats[key] end
            local m = median(v)
            if m > 0 then
                Ls[#Ls + 1] = L
                ys[#ys + 1] = math.log(m)
            end
        end
        local c = CURVES[key]
        curves[key] = #Ls >= 3 and fitCurve(Ls, ys) or { c[1], c[2], c[3] }
    end
    local top = #levels >= 3 and levels[#levels] or 30
    local rewardL, rewardExp, rewardGold = REWARD_L, REWARD_EXP, REWARD_GOLD
    if #levels >= 2 then
        rewardL, rewardExp, rewardGold = {}, {}, {}
        for i, L in ipairs(levels) do
            local e, g = {}, {}
            for _, row in ipairs(byLevel[L]) do
                e[#e + 1] = row.exp
                g[#g + 1] = row.gold
            end
            rewardL[i], rewardExp[i], rewardGold[i] = L, median(e), median(g)
        end
    end

    -- species-profile fit on the wild rows: stat / F(L) = exp(a + k ln limit)
    local profile, followRatio = {}, {}
    for _, s in ipairs(STATS) do
        local key = s[1]
        local X, Y = {}, {}
        for _, row in ipairs(wild) do
            local lv = limOf[row.species][key]
            if lv > 0 and row.stats[key] > 0 then
                X[#X + 1] = math.log(lv)
                Y[#Y + 1] = math.log(row.stats[key] / curve(curves, top, key, row.level))
            end
        end
        local mx, my = mean(X), mean(Y)
        local num, den = 0, 0
        for i = 1, #X do
            num = num + (X[i] - mx) * (Y[i] - my)
            den = den + (X[i] - mx) ^ 2
        end
        local k = num / den
        local lims = {}
        for i, x in ipairs(X) do lims[i] = math.exp(x) end
        profile[key] = { a = my - k * mx, k = k, median_lim = median(lims) }
        local ratios = {}
        for _, row in ipairs(wild) do
            if row.stats[key] > 0 then ratios[#ratios + 1] = row.follow[key] / row.stats[key] end
        end
        followRatio[key] = median(ratios)
    end

    local dropItems = {}
    for i, it in ipairs(items) do
        if it.category_id ~= "貴重品" then
            dropItems[#dropItems + 1] = { row = i - 1, id = it.ID, name = en[it.ID] or it.ID, cat = it.category_id }
        end
    end
    -- talents the wild rows use (stat boosters and wards): the pool for "random talents"
    local seen, wildTalents = {}, {}
    for _, row in ipairs(outRows) do
        if row.role == "wild" or row.role == "strong" then
            for _, t in ipairs(row.talents) do
                if t and t ~= "" and not seen[t] then
                    seen[t] = true
                    wildTalents[#wildTalents + 1] = t
                end
            end
        end
    end
    table.sort(wildTalents)
    local talentPool = {}
    for i, t in ipairs(wildTalents) do talentPool[i] = { id = t, name = en[t] or t } end

    -- the starter helper: which personality answers give which starter row, and the scene's English texts
    local byId, talk = {}, {}
    for _, row in ipairs(outRows) do byId[row.id] = row.row end
    for _, r in ipairs(T.talk) do talk[r.talk_text_id] = r.talk_text end
    local answers = {}
    for _, r in ipairs(T.firstSelect) do
        answers[#answers + 1] = { yes = { r.answer1, r.answer2, r.answer3 }, bianca = byId[r.bianca_get_monster_id],
            nera = byId[r.flora_get_monster_id] }
    end
    local slots = {}
    for _, h in ipairs({ "bianca", "nera" }) do
        local set, list = {}, {}
        for _, a in ipairs(answers) do
            if a[h] ~= nil and not set[a[h]] then
                set[a[h]] = true
                list[#list + 1] = a[h]
            end
        end
        table.sort(list)
        slots[h] = list
    end
    local questions, texts = {}, {}
    for h, ids in pairs(QUESTION_IDS) do
        questions[h] = {}
        for i, id in ipairs(ids) do questions[h][i] = talk[id] end
    end
    for k, id in pairs(SCENE_TEXTS) do texts[k] = talk[id] end

    return {
        built = "in the game (builder v" .. M.VERSION .. ")",
        species = species, rows = outRows, items = dropItems, kindCount = #kinds,
        starters = { answers = answers, rows = slots, questions = questions, texts = texts },
        talentPool = talentPool, places = places,
        model = { curves = curves, curveTop = top, rewardL = rewardL, rewardExp = rewardExp, rewardGold = rewardGold,
            profile = profile, followRatio = followRatio },
    }
end

-- a reason the data can't be used, or nil
function M.check(d)
    if #d.species < 20 then return "only " .. #d.species .. " species" end
    if #d.rows < 20 then return "only " .. #d.rows .. " enemy rows" end
    if #d.starters.answers == 0 or #d.starters.rows.bianca == 0 or #d.starters.rows.nera == 0 then
        return "starter table incomplete"
    end
    for k, p in pairs(d.model.profile) do
        if p.k ~= p.k or p.a ~= p.a then return "stat model " .. k .. " not computable" end
    end
    return nil
end

-- ---------------------------------------------------------------- the build in the game (one table per tick)

local st = { phase = "idle", i = 0, tables = {}, onDone = nil, t0 = 0 }

-- starts reading; onDone(data or nil, reason) is called from M.tick when everything is read and built
function M.start(onDone)
    st.phase, st.i, st.tables, st.onDone, st.t0 = "reading", 0, {}, onDone, os.clock()
end

function M.busy() return st.phase == "reading" end

function M.tick()
    if st.phase ~= "reading" then return end
    st.i = st.i + 1
    local t = M.TABLES[st.i]
    if t then
        local rows, why = M.readTable(t)
        if not rows and t.optional then return end -- not in this version of the game
        if not rows then
            st.phase = "idle"
            st.onDone(nil, why)
            return
        end
        if t.tag then
            for _, r in ipairs(rows) do r.wm = t.tag end
        end
        if t.append and st.tables[t.key] then
            for _, r in ipairs(rows) do table.insert(st.tables[t.key], r) end
        else
            st.tables[t.key] = rows
        end
        return
    end
    st.phase = "idle"
    local ok, data = pcall(M.build, st.tables)
    if not ok then
        st.onDone(nil, "build: " .. tostring(data))
        return
    end
    local bad = M.check(data)
    if bad then
        st.onDone(nil, bad)
        return
    end
    log("game data built from the game's tables: %d species, %d enemy rows, %d items in %.0f ms",
        #data.species, #data.rows, #data.items, (os.clock() - st.t0) * 1000)
    st.onDone(data)
end

return M
