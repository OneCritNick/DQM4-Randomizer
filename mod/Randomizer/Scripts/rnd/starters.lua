-- Randomizer: the starter helper (option "Starter helper", Settings tab, on by default).
--
-- At a new game the player picks a heroine (Bianca / Nera), then answers three yes/no questions; the answers pick one
-- of that heroine's four starter rows (DT_FirstSelectMonster, rnd/data.lua "starters"). Two overlays, shown
-- automatically, no input (the game keeps the controls):
--   heroine overlay    while the heroine choice is on screen: the four monsters of each heroine
--   questions overlay  from "Now, if you could just answer a few questions..." (or the first question) until the player
--                      keeps a monster ("I thought so! ..."): the heroine's monsters, the questions and the answers that
--                      give each one; the question on screen is highlighted. "No" at "Do you want to keep it?" asks
--                      again from the top: the overlay stays.
-- The monsters are the ones the game will give: the current plan's species of the starter rows (the game's own when
-- the mod is off or starters are not randomized).
--
-- Detection (polled every 10 frames): the text of the talk window
-- (W_TalkWin_Set_01_C > _name_and_text W_TalkWin_01_C > TextBlock _message_text_block_efigs, or any text inside it)
-- compared with the scene's English texts; the heroine screen W_CharacterSelect_C only keeps the heroine overlay open
-- (the game leaves it "on screen" after the choice). Another dialogue closes the heroine overlay; if nothing of the
-- scene was on screen for 45 s, an overlay closes.
-- Diagnostics in the log: state changes, the scene's texts as read, and once whether the dialogue text is readable.
local logic = require("rnd.logic")
local data = require("rnd.data")
local S = require("rnd.settings")

local M = {}

local function log(f, ...) print(string.format("[Randomizer] " .. f .. "\n", ...)) end

local function valid(o)
    if o == nil then return false end
    local ok, r = pcall(function() return o:IsValid() end)
    return ok and r == true
end

local function isTrue(f)
    local ok, v = pcall(f)
    return ok and v == true
end

local HEROINES = { "bianca", "nera" }
local HEROINE_NAME = { bianca = "Bianca", nera = "Nera" }
local POLL = 10              -- frames between checks
local TIMEOUT = 45 * 60      -- frames without anything of the scene on screen before an overlay closes
local MAX_TEXT_LOGS = 80

-- ---------------------------------------------------------------- pure parts (tested by the simulator)

-- only letters and digits, lower case: robust against line breaks, spaces and punctuation
local function norm(s)
    if type(s) ~= "string" then return "" end
    return (s:lower():gsub("[^%w]", ""))
end
M.norm = norm

-- what a talk text is: { kind = "question", heroine = h, q = i } / { kind = "choose" } / ... / nil
local known = nil
local function knownTexts()
    if known then return known end
    known = {}
    local st = data.starters
    for _, h in ipairs(HEROINES) do
        for i, q in ipairs(st.questions[h]) do known[#known + 1] = { n = norm(q), kind = "question", heroine = h, q = i } end
    end
    local map = { choose = "choose", confirmBianca = "confirm", confirmNera = "confirm", intro = "intro", keep = "keep",
        kept = "kept", again = "again" }
    for key, kind in pairs(map) do
        local e = { n = norm(st.texts[key]), kind = kind }
        if key == "confirmBianca" then e.heroine = "bianca" elseif key == "confirmNera" then e.heroine = "nera" end
        known[#known + 1] = e
    end
    return known
end

function M.classify(text)
    local t = norm(text)
    if #t < 6 then return nil end
    for _, e in ipairs(knownTexts()) do
        -- the whole text, or a start of it (in case the window fills while it types)
        if t == e.n or (#t >= 12 and e.n:sub(1, #t) == t) or (#e.n >= 12 and t:find(e.n, 1, true)) then return e end
    end
    return nil
end

-- the species (kind row) the game gives for a starter row: the plan's, else the game's own
local rowById = nil
local function gameSpecies(row)
    if not rowById then
        rowById = {}
        for _, r in ipairs(data.rows) do rowById[r.row] = r end
    end
    return rowById[row] and rowById[row].species
end

function M.starterSpecies(plan)
    local out = {}
    for _, h in ipairs(HEROINES) do
        out[h] = {}
        for i, row in ipairs(data.starters.rows[h]) do
            local e = plan and plan.rows[row]
            local kind = (e and e.species) or gameSpecies(row)
            local sp = kind and logic.species(kind)
            local name = sp and sp.name or ("#" .. tostring(kind))
            -- what the overlays show: the name and the rank, "Slime (G)"
            local label = (sp and sp.rank and sp.rank ~= "") and (name .. " (" .. sp.rank .. ")") or name
            out[h][i] = { row = row, kind = kind, name = name, label = label }
        end
    end
    return out
end

-- answers that give each starter slot of a heroine: list per slot of patterns { "yes" | "no" | "any" } x 3.
-- Two combinations that differ in one answer become one pattern with "any" there.
function M.patterns(heroine)
    local slots = data.starters.rows[heroine]
    local out = {}
    for i, row in ipairs(slots) do
        local combos = {}
        for _, a in ipairs(data.starters.answers) do
            if a[heroine] == row then combos[#combos + 1] = a.yes end
        end
        local used, pats = {}, {}
        for x = 1, #combos do
            if not used[x] then
                local merged = nil
                for y = x + 1, #combos do
                    if not used[y] then
                        local diff, at = 0, nil
                        for k = 1, 3 do
                            if combos[x][k] ~= combos[y][k] then diff, at = diff + 1, k end
                        end
                        if diff == 1 then
                            merged = {}
                            for k = 1, 3 do merged[k] = (k == at) and "any" or (combos[x][k] and "yes" or "no") end
                            used[y] = true
                            break
                        end
                    end
                end
                if not merged then
                    merged = {}
                    for k = 1, 3 do merged[k] = combos[x][k] and "yes" or "no" end
                end
                used[x] = true
                pats[#pats + 1] = merged
            end
        end
        out[i] = pats
    end
    return out
end

local function currentPlan()
    if not S.get("mod.active") then return nil end
    local ok, plan = pcall(logic.plan, S.get("seed"), S.options())
    if ok then return plan end
    log("starter helper: could not work out the plan: %s", tostring(plan))
    return nil
end

-- ---------------------------------------------------------------- the game's screens

local function instances(className)
    local ok, list = pcall(FindAllOf, className)
    if not ok or type(list) ~= "table" then return {} end
    local out = {}
    for _, o in ipairs(list) do
        if valid(o) then
            local okN, name = pcall(function() return o:GetFName():ToString() end)
            if not (okN and type(name) == "string" and name:find("^Default__")) then out[#out + 1] = o end
        end
    end
    return out
end

local function onScreen(w)
    if not isTrue(function() return w:IsVisible() end) then return false end
    if isTrue(function() return w:IsInViewport() end) then return true end
    local ok, p = pcall(function() return w:GetParent() end)
    return ok and valid(p)
end

local function textOf(w)
    local ok, ft = pcall(function() return w:GetText() end)
    if not ok or ft == nil then return nil end
    if type(ft) == "string" then return ft end
    local okS, s = pcall(function() return ft:ToString() end)
    return okS and type(s) == "string" and s or nil
end

-- every text inside a widget (TextBlocks of panels and nested user widgets)
local function collect(w, out, depth)
    if depth > 10 or not valid(w) then return end
    local t = textOf(w)
    if t and t ~= "" then out[#out + 1] = t end
    local okC, n = pcall(function() return w:GetChildrenCount() end)
    if okC and type(n) == "number" then
        for i = 0, n - 1 do
            local okG, c = pcall(function() return w:GetChildAt(i) end)
            if okG then collect(c, out, depth + 1) end
        end
    end
    local okT, tree = pcall(function() return w.WidgetTree end)
    if okT and valid(tree) then
        local okR, root = pcall(function() return tree.RootWidget end)
        if okR then collect(root, out, depth + 1) end
    end
end

local readReport = nil -- logged once: how the dialogue text was read
local function mainText(main)
    for _, prop in ipairs({ "_message_text_block_efigs", "_message_text_block_asia" }) do
        local ok, tb = pcall(function() return main[prop] end)
        if ok and valid(tb) then
            local t = textOf(tb)
            if t and norm(t) ~= "" then return t, prop end
        end
    end
    for _, prop in ipairs({ "_text_widget_efigs", "_text_widget_asia" }) do
        local ok, tw = pcall(function() return main[prop] end)
        if ok and valid(tw) then
            local parts = {}
            collect(tw, parts, 0)
            if #parts > 0 then return table.concat(parts, " "), prop .. " (inner texts)" end
        end
    end
    return nil, nil
end

-- the text of the talk window on screen (nil = none on screen), and whether a talk window was on screen at all
local function talkText()
    local any = false
    for _, set in ipairs(instances("W_TalkWin_Set_01_C")) do
        if onScreen(set) then
            local ok, main = pcall(function() return set._name_and_text end)
            if ok and valid(main) then
                any = true
                local t, how = mainText(main)
                if t then return t, true, how end
            end
        end
    end
    for _, main in ipairs(instances("W_TalkWin_01_C")) do
        if onScreen(main) then
            any = true
            local t, how = mainText(main)
            if t then return t, true, how end
        end
    end
    return nil, any, nil
end

local function heroineScreen()
    for _, w in ipairs(instances("W_CharacterSelect_C")) do
        if onScreen(w) then return true end
    end
    return false
end

-- ---------------------------------------------------------------- overlay widgets

local C = {
    title = { R = 1.0, G = 1.0, B = 1.0, A = 1.0 },
    text = { R = 0.92, G = 0.92, B = 0.92, A = 1.0 },
    value = { R = 1.0, G = 0.85, B = 0.2, A = 1.0 },
    hint = { R = 0.70, G = 0.70, B = 0.70, A = 1.0 },
    yes = { R = 0.55, G = 0.90, B = 0.55, A = 1.0 },
    no = { R = 1.0, G = 0.55, B = 0.45, A = 1.0 },
    any = { R = 0.62, G = 0.62, B = 0.66, A = 1.0 },
    current = { R = 1.0, G = 0.85, B = 0.2, A = 1.0 },
    background = { R = 0.02, G = 0.02, B = 0.04, A = 0.86 },
}
local VIS_COLLAPSED, VIS_HIT_TEST_INVISIBLE = 1, 3
local X, Y = 40.0, 40.0

local cache = {}
local function obj(path)
    if not valid(cache[path]) then
        local o = StaticFindObject(path)
        cache[path] = valid(o) and o or nil
    end
    return cache[path]
end

local tree = nil
local function construct(className)
    local c = obj("/Script/UMG." .. className)
    if not c then error("UMG class " .. className .. " not found") end
    local o = StaticConstructObject(c, tree)
    if not valid(o) then error("could not construct " .. className) end
    return o
end

local function setColor(tb, col)
    pcall(function() tb:SetColorAndOpacity({ SpecifiedColor = C[col], ColorUseRule = 0 }) end)
end

local function text(s, size, col)
    local w = construct("TextBlock")
    pcall(function() w:SetText(FText(s)) end)
    setColor(w, col or "text")
    pcall(function()
        local f = w.Font
        f.Size = size or 16
        w:SetFont(f)
    end)
    return w
end

local function sized(child, wd)
    local sb = construct("SizeBox")
    if wd then sb:SetWidthOverride(wd) end
    sb:SetContent(child)
    return sb
end

local function pad(slot, l, t, r, b)
    pcall(function() slot:SetPadding({ Left = l, Top = t, Right = r, Bottom = b }) end)
end

-- a panel at the top left; fill(vbox) adds the content
local function panel(pc, fill)
    local wbl = obj("/Script/UMG.Default__WidgetBlueprintLibrary")
    local uwc = obj("/Script/UMG.UserWidget")
    if not (wbl and uwc) then error("WidgetBlueprintLibrary / UserWidget not found") end
    local w = wbl:Create(pc, uwc, pc)
    if not valid(w) then error("overlay widget could not be created") end
    tree = w.WidgetTree
    if not valid(tree) then
        tree = StaticConstructObject(obj("/Script/UMG.WidgetTree"), w)
        w.WidgetTree = tree
    end
    local canvas = construct("CanvasPanel")
    tree.RootWidget = canvas
    local border = construct("Border")
    local slot = canvas:AddChildToCanvas(border)
    slot:SetPosition({ X = X, Y = Y })
    slot:SetAutoSize(true)
    border:SetBrushColor(C.background)
    border:SetPadding({ Left = 18.0, Top = 12.0, Right = 18.0, Bottom = 12.0 })
    local vbox = construct("VerticalBox")
    border:SetContent(vbox)
    local refs = fill(vbox) or {}
    w:AddToViewport(1250)
    pcall(function() w:SetVisibility(VIS_HIT_TEST_INVISIBLE) end)
    refs.widget = w
    return refs
end

local function buildHeroine(pc, monsters)
    return panel(pc, function(vbox)
        vbox:AddChildToVerticalBox(text("Starting monsters", 20, "title"))
        local cols = construct("HorizontalBox")
        pad(vbox:AddChildToVerticalBox(cols), 0, 8, 0, 0)
        for i, h in ipairs(HEROINES) do
            local col = construct("VerticalBox")
            local cs = cols:AddChildToHorizontalBox(sized(col, 240))
            if i > 1 then pad(cs, 16, 0, 0, 0) end
            col:AddChildToVerticalBox(text(HEROINE_NAME[h], 17, "title"))
            for _, m in ipairs(monsters[h]) do
                pad(col:AddChildToVerticalBox(text(m.label, 16, "value")), 8, 3, 0, 0)
            end
        end
    end)
end

local ANSWER = { yes = "Yes", no = "No", any = "any" }
local NAME_W, CELL_W = 290, 70 -- names with their rank: "Katsunari, the Dark Daimyo (X)"

local function buildQuestions(pc, heroine, monsters)
    return panel(pc, function(vbox)
        local refs = { questions = {} }
        vbox:AddChildToVerticalBox(text(HEROINE_NAME[heroine] .. ": which answers give which monster", 20, "title"))
        for i, q in ipairs(data.starters.questions[heroine]) do
            local line = text(string.format("%d   %s", i, q), 15, "text")
            pad(vbox:AddChildToVerticalBox(line), 0, i == 1 and 8 or 2, 0, 0)
            refs.questions[i] = line
        end
        local head = construct("HorizontalBox")
        pad(vbox:AddChildToVerticalBox(head), 0, 10, 0, 2)
        head:AddChildToHorizontalBox(sized(text("Monster", 14, "hint"), NAME_W))
        for i = 1, 3 do head:AddChildToHorizontalBox(sized(text(tostring(i), 14, "hint"), CELL_W)) end
        local pats = M.patterns(heroine)
        for slot, m in ipairs(monsters[heroine]) do
            for _, p in ipairs(pats[slot]) do
                local row = construct("HorizontalBox")
                pad(vbox:AddChildToVerticalBox(row), 0, 3, 0, 0)
                row:AddChildToHorizontalBox(sized(text(m.label, 16, "value"), NAME_W))
                for k = 1, 3 do row:AddChildToHorizontalBox(sized(text(ANSWER[p[k]], 16, p[k]), CELL_W)) end
            end
        end
        return refs
    end)
end

-- ---------------------------------------------------------------- state

local st = { frame = 0, mode = "idle", heroine = nil, lastHeroine = nil, q = nil, idle = 0, ui = nil,
    textLogs = 0, lastText = nil, active = false }

local function hide()
    if st.ui and valid(st.ui.widget) then
        pcall(function() st.ui.widget:SetVisibility(VIS_COLLAPSED) end)
        pcall(function() st.ui.widget:RemoveFromParent() end)
    end
    st.ui = nil
end

local function highlight()
    if not (st.ui and st.ui.questions) then return end
    for i, line in ipairs(st.ui.questions) do setColor(line, (st.q == i) and "current" or "text") end
end

local function show(mode, heroine, pc)
    hide()
    if type(pc) == "function" then pc = pc() end -- only looked up when an overlay is built
    if not pc then return end
    local monsters = M.starterSpecies(currentPlan())
    local ok, res
    if mode == "heroine" then
        ok, res = pcall(buildHeroine, pc, monsters)
    else
        ok, res = pcall(buildQuestions, pc, heroine, monsters)
    end
    if ok then
        st.ui = res
        highlight()
    else
        log("starter helper: overlay could not be built: %s", tostring(res))
    end
    local names = {}
    for _, h in ipairs(mode == "heroine" and HEROINES or { heroine }) do
        local t = {}
        for _, m in ipairs(monsters[h]) do t[#t + 1] = m.label end
        names[#names + 1] = HEROINE_NAME[h] .. ": " .. table.concat(t, ", ")
    end
    log("starter helper: %s overlay shown (%s)", mode == "heroine" and "heroine" or "questions", table.concat(names, "; "))
end

local function setMode(mode, heroine, pc, why)
    if mode == st.mode and heroine == st.heroine then return end
    log("starter helper: %s -> %s%s (%s)", st.mode, mode, heroine and (" " .. HEROINE_NAME[heroine]) or "", why)
    st.mode, st.heroine, st.idle = mode, heroine, 0
    if mode == "idle" then
        hide()
        st.q = nil
    else
        show(mode, heroine, pc)
    end
end

function M.mode() return st.mode end
function M.question() return st.q end

local function poll(pc)
    local text, anyTalk, how = talkText()
    local select = heroineScreen()
    if anyTalk and readReport == nil then
        readReport = text and ("read from " .. tostring(how)) or "NOT readable (the overlay at the questions can't work)"
        log("starter helper: the dialogue text is %s%s", readReport, text and (": \"" .. text:sub(1, 60) .. "\"") or "")
    end
    local e = text and M.classify(text) or nil

    -- the scene's texts as read (diagnostics), only around the starter scene
    if text and text ~= st.lastText and (e or st.mode ~= "idle") and st.textLogs < MAX_TEXT_LOGS then
        st.textLogs = st.textLogs + 1
        log("starter helper: text \"%s\"%s", text:gsub("%s+", " "):sub(1, 90), e and (" = " .. e.kind) or "")
    end
    st.lastText = text

    -- the heroine screen only keeps the heroine overlay open: the game keeps W_CharacterSelect_C "on screen" after the
    -- choice (in game 2026-11-29 it reopened the overlay at "... joins your party!"), so only texts open an overlay
    local seen = e ~= nil or (select and st.mode == "heroine")
    if e then
        if e.kind == "kept" then
            if st.mode ~= "idle" then setMode("idle", nil, pc, "a monster was kept") end
            return
        elseif e.kind == "question" then
            st.lastHeroine = e.heroine
            if st.q ~= e.q then
                st.q = e.q
                setMode("questions", e.heroine, pc, "question " .. e.q)
                highlight()
            end
        elseif e.kind == "confirm" then
            st.lastHeroine = e.heroine
            setMode("heroine", nil, pc, "heroine confirmation")
        elseif e.kind == "intro" or e.kind == "again" then
            st.q = nil
            if st.lastHeroine then
                setMode("questions", st.lastHeroine, pc, e.kind)
                highlight()
            end
        elseif e.kind == "choose" then
            setMode("heroine", nil, pc, "heroine choice")
        elseif e.kind == "keep" then
            if st.q ~= nil then
                st.q = nil
                highlight()
            end
        end
    elseif text and st.mode == "heroine" and norm(text) ~= "" then
        setMode("idle", nil, pc, "another dialogue")
    end

    if st.mode ~= "idle" then
        if seen or anyTalk then st.idle = 0 else st.idle = st.idle + POLL end
        if st.idle >= TIMEOUT then setMode("idle", nil, pc, "nothing of the scene on screen for 45 s") end
    end
end

-- called every frame by main.lua; pcFn returns the local player controller
function M.tick(pcFn)
    st.frame = st.frame + 1
    if st.frame % POLL ~= 0 then return end
    if not data.ready then return end -- the game data is built a few seconds after the start (rnd/builder.lua)
    local on = S.get("starter.helper") == true
    if not on then
        if st.mode ~= "idle" then setMode("idle", nil, nil, "option switched off") end
        return
    end
    poll(pcFn)
end

return M
