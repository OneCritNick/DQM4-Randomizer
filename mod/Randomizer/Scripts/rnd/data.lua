-- Randomizer: the game data. Empty at the start: rnd/builder.lua builds it inside the game from the game's own tables
-- (the mod ships no game data) and fills this table in place (main.lua), then sets ready = true. Shape: species, rows,
-- items, starters, talentPool, model (see rnd/builder.lua; the reference is randomizer/tests/data_reference.lua).
return { ready = false }
