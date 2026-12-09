# Randomizer 0.8.0

A **seeded monster randomizer** for **DRAGON QUEST MONSTERS: The Withered World (PC)**. Field monsters, the
super-strong monsters, your starting monsters and (optionally) the bosses become other species. Talents and item drops
can be randomized too. The same seed and options always give the same monsters, so a run can be shared or replayed.

Requires **[Mod Hub](https://github.com/OneCritNick/DQM4-ModHub)** 1.2.0 or newer (its main download includes UE4SS
v4.0.0). Please play offline while using mods.

## Installation

1. Install [Mod Hub](https://github.com/OneCritNick/DQM4-ModHub/releases/latest) first, if you don't have it yet.
2. Go to the [latest release](https://github.com/OneCritNick/DQM4-Randomizer/releases/latest) and download the zip.
3. Open your game directory: right-click the game in your Steam library, then "Manage" -> "Browse local files".
4. Drag and drop the `DragonQuestMonsters4` folder from the zip directly into your game directory (not into any of
   the folders in it). Afterwards this file exists:
   `DragonQuestMonsters4\Binaries\Win64\ue4ss\Mods\Randomizer\dlls\main.dll`
5. Start the game and open the Mod Hub menu (**F4**, or **R1 + L3** on a controller) > **Randomizer**. Pick a preset
   (for example **Random monsters**) and a seed.

To uninstall, delete the `Randomizer` folder again. Its settings stay in `ue4ss\Mods\ModHub\settings\Randomizer.lua`
until you delete that file too.

## Options

**Monsters**

| Option | |
|---|---|
| Seed | the number every random choice comes from. Type one to share or replay a run, or press New seed |
| Field monsters | which species replace the wild monsters: game / any species / same rank / same family. They keep the level of the monster they replace, with their own stats |
| Every spawn different | every monster that appears is a new random species, instead of one species per kind of monster and area |
| Fixed species per spot | every spawn spot in the world gets its own species, the same one each time |
| Each species once | species are spread out: none comes twice while unused ones are left (on by default) |
| Realistic spawning | monsters in the air or on water are only replaced by floating species |
| Super-strong monsters | the 15 super-strong monsters at fixed places (Drakularge, Ursa Major ...) become other species with the same strength |
| Starting monsters | the four monsters each heroine can start with (new game only) |
| Vanilla Monster Rewards | a randomized field monster gives the EXP and gold of the monster it replaced, instead of its own |
| Never swap Metal Slimes | Metal Slimes, Liquid Metal Slimes and Metal King Slimes stay where they are and appear nowhere else |

**Bosses** (all off by default)

| Option | |
|---|---|
| Shuffle bosses | the bosses trade places; each keeps the strength of the fight it is put in |
| Bosses in the field / as super-strong / as starters | the boss versions (boss stats, skills and resistances) may appear there |
| Scoutable bosses | boss versions in the field or as super-strong monsters can be scouted |

Boss versions are monsters the normal game never gives you: once one joins your party it stays in your save, also
without the mod, so keep them out of online play. The normal monsters that look like the bosses are in the pool either
way.

**Extras**

| Option | |
|---|---|
| Random talents | the talents of wild and super-strong monsters come from the talents wild monsters have in the game |
| Random item drops | every species drops other items (key items excluded); the drop chances stay the game's |
| Starter helper | at a new game: shows which monsters each heroine can start with and which answers to the personality questions give which one (on by default, also without randomized starters) |

Presets: **Vanilla**, **Same rank**, **Same family**, **Random monsters**, **Chaos** (+ random talents and item drops)
and **Boss chaos** (+ every boss option). Each option's help text in the menu tells exactly what it does.

## Good to know

* New field monsters show from the next area you enter or after a teleport (with Every spawn different or Fixed
  species per spot: from the next monster that appears). Starting monsters only change for a **new game**.
* The mod contains no game data: when the game starts it reads what it needs from the game itself (the menu says
  "Reading the game's monster data..." for a few seconds) and keeps a copy in `ue4ss\Mods\Randomizer\gamedata.lua`
  (safe to delete).
* Everything is changed in memory only, never in the game files. Your save holds the monsters you scouted; turning the
  mod off brings back the normal monsters in the field.
* Online: Mod Hub pauses the Randomizer while an online screen is open.
* With Mod Hub 1.3.0 or newer, options that do nothing with the current settings are greyed out with the reason.
* Full game only.
* Something wrong? Open an [issue](https://github.com/OneCritNick/DQM4-Randomizer/issues) and attach
  `DragonQuestMonsters4\Binaries\Win64\ue4ss\UE4SS.log` (the lines with `[Randomizer]` tell what it did).

## Source

A UE4SS mod in two parts: a Lua part that registers its options with Mod Hub and works out the plan from the seed,
and a C++ core that writes it into the game's monster tables.

| File | |
|---|---|
| `mod/Randomizer/Scripts/main.lua` | Mod Hub registration, status line, sending the plan to the core |
| `mod/Randomizer/Scripts/rnd/settings.lua` | options, presets and help texts |
| `mod/Randomizer/Scripts/rnd/logic.lua` | the plan: seeded choices, species pools, stats, rewards, talents, drops (plain Lua) |
| `mod/Randomizer/Scripts/rnd/builder.lua` | reads the game's own data tables in the game (the mod ships no game data) |
| `mod/Randomizer/Scripts/rnd/spawns.lua` | Every spawn different: keeps the monster you walk into the one you fight |
| `mod/Randomizer/Scripts/rnd/spots.lua` | Fixed species per spot: the spawn spots of the loaded world map |
| `mod/Randomizer/Scripts/rnd/starters.lua` | the starter helper overlays |
| `cpp/Randomizer/dllmain.cpp` | the C++ core (`dlls/main.dll`): finds the game's tables in memory and writes the plan |

The core is a UE4SS C++ mod (UE4SS v4.0.0 headers, CMake target `Randomizer`).

No game files are included: everything is taken from your installed game while it runs.
