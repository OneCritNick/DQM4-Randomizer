// Randomizer v0.5.0: C++ core. The Lua script of the same mod (Mods/Randomizer/Scripts) works out the plan (rnd/logic.lua)
// and sends it here through the RND_* functions registered in on_lua_start; this DLL writes it into the game's native
// copies of its data tables and keeps it there. Works with the demo and the full game.
//
// Native copies (research: gameplay/memscan/README.md, research/randomizer/README.md, research/full_release/README.md):
//   slot -> DT_BattleEnemy (rows x 416 bytes): species = int32 DT_MonsterKind row at +0x28; ints Level, exp, gold,
//           scout, getting_up, hp, mp, attack, defence, speed, wise, follow_adjust_hp .. _wise at +0x2C;
//           talents = FStrings {wchar_t*, len incl. null, cap} at +0xB0 / +0xC0 (DT_MonsterSkill ID text)
//   slot -> DT_MonsterKind: drop slots {float rate, int32 DT_Item row}; the item at +0x1B4 / +0x1C8 with 512-byte rows
//           (demo), at +0x1C4 / +0x1D8 with 528-byte rows (full game, MemScan locate 2026-12-07)
// The slots are 8-byte pointers in the exe's data (demo: exe+0xAAC7C58 / exe+0xAAC7B28, full game 2026-12-07:
// exe+0xABE0C60 / exe+0xABE0B30). Known slots are tried first;
// otherwise a background thread searches the exe's writable data for a pointer to an array that passes the checks
// (a game version or patch with other slots), and logs where it found it.
//
// What the arrays must hold comes from the Lua script, which reads the game's own tables at every start (RND_Layout):
// the row counts, every enemy row's species and talents, every species' drop items. An array is used only if every
// row has the table's type pointer (into the exe) at +8, there is no extra row, and every known value matches. The
// values are checked whenever an array is (re)found, before anything is written; nothing is written otherwise.
// The game reads the species when a field monster spawns, stats when a battle's monsters are made, the row when a
// monster joins (talents too), drops at use.
//
// GameplayTweaks compatibility (gameplay/cpp/common/ModBridge.hpp, demo only: its block has the demo's 81 rows): if
// GameplayTweaks is loaded, this DLL does not write level/exp/gold/scout/hp..wisdom itself; it publishes them as base
// values and GameplayTweaks writes base x its multipliers. Everything else is written here.
//
// Talents are written INTO the FString's own buffer, only when the new text fits its capacity, so the game's allocator
// never sees a pointer it didn't make. Everything goes through Read/WriteProcessMemory on our own process (a bad
// pointer can't crash the game).
//
// Lua API (globals in the Randomizer Lua mod):
//   RND_Layout(enemyRows, kindRows)          what the game's tables hold (resets the checks below)
//   RND_ExpectRow(row, species, t1, t2)      enemy row: DT_MonsterKind row (-1 unknown), talent texts ("" = none)
//   RND_ExpectKind(kind, drop, rare)         species: drop item rows (DT_Item, -1 unknown)
//   RND_LayoutDone()                         the checks are complete: the search starts
//   RND_Begin()                              start a new plan (nothing changes until RND_Commit)
//   RND_Row(row, species, hp, mp, atk, def, agi, wis, fhp, fmp, fatk, fdef, fagi, fwis, exp, gold, scout)
//                                            one enemy row (species = DT_MonsterKind row; -1 for a value = the game's)
//   RND_Talent(row, slot, text)              talent 1 / 2 of a row (UTF-8 DT_MonsterSkill ID)
//   RND_Drop(kind, drop, rare)               drop items of a species (DT_Item rows, -1 = the game's)
//   RND_Commit()                             the new plan replaces the old one and is written
//   RND_SetActive(bool)                      off = the game's own values everywhere
//   RND_TalentCap(row, slot) -> int          capacity of that talent buffer (UTF-16 units incl. the null), 0 = not ready,
//                                            -1 = the row has no buffer
//   RND_Status() -> string, int, bool        text, state (0 waiting, 1 ready, 2 not recognised), GameplayTweaks there
//   RND_Alt(row, species, <15 values>)       "Every spawn different": one more variant of the row (as RND_Row); a row
//                                            with variants gets a random one every RollMs (the game reads the species
//                                            per spawn), unless pinned or frozen
//   RND_Pins("k1,k2,..") -> int              a row whose variants hold one of these species keeps the first listed (nearest
//                                            monster first: a battle reads the row when it starts); "" = none
//   RND_Freeze(bool)                         no re-rolls at all (a battle is up: partners and scouts read the rows)
//   RND_Roll(["k1,.."]) -> int               re-roll the unpinned per-spawn rows now (called per constructed field
//                                            monster with its species, which join the avoid list); values written
//   RND_Avoid("k1,k2,..")                    species out in the field now: re-rolls prefer other species
//   RND_Row(..., getup)                      optional 16th value: getting_up (int 4), -1 = the game's
//   RND_SpotTable(wm, rows)                  "Fixed species per spot": a world map's spawn spot table (DT_FieldMonster
//                                            Placement_<wm>) has this many rows; resets that map's rows
//   RND_SpotRow(wm, i, address, enemyRow, id, monster)
//                                            its row i (table order): the DataTable row's address, the enemy row it
//                                            spawns (-1 none), its ID and monster texts. The game keeps the resolved
//                                            enemy row index of a spot at +0x1E8 of ITS OWN COPY of the row (not the
//                                            DataTable's: v0.4.0 read 0 there) and reads it at every spawn
//                                            (research/randomizer/README.md). A background search finds that copy: rows
//                                            starting with a type pointer (the DataTable row's or exe+0x98CEA78) whose
//                                            ID FString (+8) and monster FString (+0x18) are a spot's and whose index is
//                                            the data's. Spots without an ID are not searched (they keep their row).
//                                            v0.4.1 read 6.3 GB in 32 s; v0.4.2 reads only pages in the game's working
//                                            set (QueryWorkingSetEx), in place (SEH), and stops when all are found;
//                                            v0.5.0 reads the game's own map of the spots first (exe+0xABE0B28: every
//                                            spot with an ID, < 1 ms) and searches only if that fails
//   RND_SpotStatus() -> bool, int, int       the search is running, spots found so far, spots wanted
//   RND_Spots(wm, "r0,r1,..")                in a plan: the enemy row each spot of wm spawns (-1 = its own); spots of
//                                            the other maps and everything while off: their own rows

#include <Mod/CppUserModBase.hpp>
#include <DynamicOutput/DynamicOutput.hpp>
#include <LuaMadeSimple/LuaMadeSimple.hpp>

#include <Windows.h>
#include <psapi.h>
#pragma comment(lib, "psapi.lib")
#include <algorithm>
#include <array>
#include <atomic>
#include <cstdint>
#include <map>
#include <memory>
#include <mutex>
#include <random>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "ModBridge.hpp" // a copy of gameplay/cpp/common/ModBridge.hpp (deploy.sh checks that they match)

using namespace RC;

namespace
{
    constexpr size_t EnemyStride = 416;
    constexpr size_t SpeciesOff = 0x28, IntsOff = 0x2C, TalentOff[2] = {0xB0, 0xC0};
    // DT_MonsterKind row layouts seen so far: the first one whose checks pass is used
    struct KindLayout { size_t stride; size_t drop[2]; const char* name; };
    constexpr KindLayout KindLayouts[] = {{512, {0x1B4, 0x1C8}, "demo"}, {528, {0x1C4, 0x1D8}, "full game"}};
    constexpr int MaxRows = 20000;
    // slots seen so far (exe offsets): demo 2026-11-28. A slot that doesn't fit the checks is skipped.
    constexpr uintptr_t KnownEnemySlots[] = {0xAAC7C58, 0xABE0C60};
    constexpr uintptr_t KnownKindSlots[] = {0xAAC7B28, 0xABE0B30};
    // int index after IntsOff: Level 0, exp 1, gold 2, scout 3, getting_up 4, hp 5, mp 6, attack 7, defence 8, speed 9,
    // wise 10, follow_adjust_hp .. _wise 11 .. 16
    // the 15 values of RND_Row after the species, in order, and where each goes
    constexpr int RowValues = 16;
    constexpr int RowInt[RowValues] = {5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 1, 2, 3, 4};
    // which of them are shared with GameplayTweaks (ModBridge field), -1 = ours only (join bonus)
    constexpr int RowBridge[RowValues] = {ModBridge::Hp, ModBridge::Mp, ModBridge::Atk, ModBridge::Def, ModBridge::Agi,
                                          ModBridge::Wis, -1, -1, -1, -1, -1, -1, ModBridge::Exp, ModBridge::Gold,
                                          ModBridge::Scout, -1};
    constexpr ULONGLONG GiveUpMs = 180000, ScanEveryMs = 8000;
    constexpr ULONGLONG RollMs = 0; // per-spawn re-roll interval: every frame (100 ms in v0.3.0 left repeats in spawn bursts)
    constexpr size_t SpotIndexOff = 0x1E8; // placement row: resolved DT_BattleEnemy row index (int32)
    constexpr ULONGLONG SpotCheckMs = 250; // how often the spot indices are checked (the game may resolve them again)
    constexpr int MaxSpots = 4096;

    template <typename T>
    bool read(uintptr_t addr, T& out)
    {
        SIZE_T got = 0;
        return ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<LPCVOID>(addr), &out, sizeof(T), &got) && got == sizeof(T);
    }

    template <typename T>
    bool write(uintptr_t addr, T value)
    {
        SIZE_T done = 0;
        return WriteProcessMemory(GetCurrentProcess(), reinterpret_cast<LPVOID>(addr), &value, sizeof(T), &done) && done == sizeof(T);
    }

    bool write_bytes(uintptr_t addr, const void* p, size_t n)
    {
        SIZE_T done = 0;
        return WriteProcessMemory(GetCurrentProcess(), reinterpret_cast<LPVOID>(addr), p, n, &done) && done == n;
    }

    uintptr_t exe_base() { return reinterpret_cast<uintptr_t>(GetModuleHandleW(nullptr)); }

    uintptr_t exe_end()
    {
        auto base = exe_base();
        auto dos = reinterpret_cast<const IMAGE_DOS_HEADER*>(base);
        auto nt = reinterpret_cast<const IMAGE_NT_HEADERS*>(base + dos->e_lfanew);
        return base + nt->OptionalHeader.SizeOfImage;
    }

    bool in_exe(uintptr_t p) { return p >= exe_base() && p < exe_end(); }

    std::string hex(uintptr_t v)
    {
        char b[32];
        snprintf(b, sizeof b, "0x%llX", static_cast<unsigned long long>(v));
        return b;
    }

    auto log(const std::string& s) -> void
    {
        int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
        std::wstring w(n, L'\0');
        MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
        Output::send<LogLevel::Verbose>(STR("[Randomizer] {}\n"), w);
    }

    std::string narrow(const std::wstring& w)
    {
        int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
        std::string s(n, '\0');
        WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), s.data(), n, nullptr, nullptr);
        return s;
    }

    std::wstring widen(const std::string& s)
    {
        int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
        std::wstring w(n, L'\0');
        MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), w.data(), n);
        return w;
    }

    std::wstring read_text(uintptr_t at, uintptr_t* buf = nullptr, int* capOut = nullptr)
    {
        uintptr_t p = 0;
        int len = 0, cap = 0;
        if (!read(at, p) || !read(at + 8, len) || !read(at + 12, cap)) return L"\x1"; // unreadable
        if (buf) *buf = p;
        if (capOut) *capOut = cap;
        if (!p || len <= 0) return L"";
        if (len > 256 || cap < len) return L"\x1";
        std::wstring s(len, L'\0');
        SIZE_T got = 0;
        if (!ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<LPCVOID>(p), s.data(), len * sizeof(wchar_t), &got)) return L"\x1";
        while (!s.empty() && s.back() == L'\0') s.pop_back();
        return s;
    }

    // ---------------------------------------------------------------- what the tables hold (from the Lua script)

    struct Expect
    {
        int enemyRows = 0, kindRows = 0;
        std::vector<int> species;
        std::vector<std::wstring> talent[2];
        std::vector<int> drop[2];
        bool done = false;
    };

    // the rows of an array at arr with this stride: every row has the type pointer of row 0 (into the exe) at +8, and
    // there is no further row with it
    bool rows_ok(uintptr_t arr, size_t stride, int rows, std::string& why)
    {
        uintptr_t type = 0;
        if (!read(arr + 8, type) || !in_exe(type)) { why = "row 0 has no type pointer"; return false; }
        for (int i = 1; i < rows; i++)
        {
            uintptr_t ti = 0;
            if (!read(arr + i * stride + 8, ti) || ti != type) { why = "row " + std::to_string(i) + " has another type"; return false; }
        }
        uintptr_t after = 0;
        if (read(arr + rows * stride + 8, after) && after == type) { why = "more rows than the table has"; return false; }
        return true;
    }

    bool enemies_ok(uintptr_t arr, const Expect& x, std::string& why)
    {
        if (!rows_ok(arr, EnemyStride, x.enemyRows, why)) return false;
        for (int r = 0; r < x.enemyRows; r++)
        {
            uintptr_t row = arr + r * EnemyStride;
            int sp = 0;
            if (x.species[r] >= 0 && (!read(row + SpeciesOff, sp) || sp != x.species[r]))
            {
                why = "row " + std::to_string(r) + " has species " + std::to_string(sp) + ", the table " + std::to_string(x.species[r]);
                return false;
            }
            for (int s = 0; s < 2; s++)
            {
                const std::wstring& want = x.talent[s][r];
                if (want.empty()) continue;
                std::wstring got = read_text(row + TalentOff[s]);
                if (got != want)
                {
                    why = "row " + std::to_string(r) + " talent " + std::to_string(s + 1) + " is not the table's";
                    return false;
                }
            }
        }
        return true;
    }

    // layout: the KindLayouts index that passed
    bool kinds_ok(uintptr_t arr, const Expect& x, std::string& why, int& layout)
    {
        std::string first;
        for (int l = 0; l < static_cast<int>(std::size(KindLayouts)); l++)
        {
            const KindLayout& L = KindLayouts[l];
            std::string w;
            bool ok = rows_ok(arr, L.stride, x.kindRows, w);
            for (int k = 0; k < x.kindRows && ok; k++)
                for (int s = 0; s < 2 && ok; s++)
                {
                    int want = x.drop[s][k], got = 0;
                    if (want < 0) continue;
                    if (!read(arr + k * L.stride + L.drop[s], got) || got != want)
                    {
                        w = "species " + std::to_string(k) + " drop " + std::to_string(s + 1) + " is item " + std::to_string(got) +
                            ", the table " + std::to_string(want);
                        ok = false;
                    }
                }
            if (ok)
            {
                layout = l;
                return true;
            }
            if (first.empty()) first = std::string(L.name) + " layout: " + w;
        }
        why = first;
        return false;
    }

    // the array a slot (exe offset) points at, if it passes the checks; 0 otherwise
    template <typename Check>
    uintptr_t via_slot(uintptr_t slotOff, Check passes, std::string& why)
    {
        uintptr_t arr = 0;
        if (!read(exe_base() + slotOff, arr) || arr == 0) { why = "slot " + hex(slotOff) + " not set"; return 0; }
        return passes(arr, why) ? arr : 0;
    }

    // searches the exe's writable data for a slot pointing at an array that passes the check; exe offset or 0
    template <typename Check>
    uintptr_t search_slot(std::vector<size_t> strides, Check passes, std::atomic<bool>& stop)
    {
        const uintptr_t base = exe_base(), end = exe_end();
        std::vector<uint64_t> buf(1 << 17); // 1 MB
        uintptr_t at = base;
        while (at < end && !stop)
        {
            MEMORY_BASIC_INFORMATION m{};
            if (!VirtualQuery(reinterpret_cast<LPCVOID>(at), &m, sizeof m)) break;
            uintptr_t rb = reinterpret_cast<uintptr_t>(m.BaseAddress), re = rb + m.RegionSize;
            if (re > end) re = end;
            const DWORD p = m.Protect;
            bool writable = (p & (PAGE_READWRITE | PAGE_WRITECOPY | PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY)) != 0;
            if (m.State == MEM_COMMIT && writable && !(p & (PAGE_GUARD | PAGE_NOACCESS)))
            {
                for (uintptr_t c = rb; c < re && !stop; c += buf.size() * 8)
                {
                    size_t n = static_cast<size_t>(std::min<uintptr_t>(buf.size() * 8, re - c));
                    SIZE_T got = 0;
                    if (!ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<LPCVOID>(c), buf.data(), n, &got)) continue;
                    for (size_t i = 0; i < got / 8; i++)
                    {
                        uint64_t v = buf[i];
                        if (v < 0x10000 || v > 0x7FFFFFFF0000ull || (v & 7) || (v >= base && v < end)) continue;
                        uintptr_t t0 = 0, t1 = 0;
                        if (!read(v + 8, t0) || !in_exe(t0)) continue;
                        bool next = false;
                        for (size_t st : strides) next = next || (read(v + st + 8, t1) && t1 == t0);
                        if (!next) continue;
                        std::string why;
                        if (passes(v, why)) return c + i * 8 - base;
                    }
                }
            }
            at = rb + m.RegionSize;
        }
        return 0;
    }

    // ---------------------------------------------------------------- plan and state

    struct Variant
    {
        int species = -1;
        int v[RowValues];
        Variant() { for (int& x : v) x = -1; }
    };

    struct RowPlan
    {
        int species = -1;
        int v[RowValues];
        std::wstring talent[2]; // empty = the game's
        std::vector<Variant> alts; // "Every spawn different": the variants the row rolls through
        RowPlan() { for (int& x : v) x = -1; }
    };

    struct Plan
    {
        std::map<int, RowPlan> rows;
        std::map<int, std::pair<int, int>> drops;
        std::map<std::string, std::vector<int>> spots; // world map -> enemy row per spot (-1 = its own)
    };

    // a world map's spawn spot rows (from the Lua script) and whether they passed the checks
    struct SpotTable
    {
        std::vector<uintptr_t> dtRows; // the DataTable's rows (from the script; they don't hold the index)
        std::vector<uintptr_t> rows;   // the game's own copy of each spot's row (0 = not found)
        std::vector<int> expect;       // the enemy row the data says each spot spawns (-1 none)
        std::vector<std::wstring> ids, monsters;
        int state = 0;                 // 0 waiting for the search, 3 rows found, 1 checked ok, 2 not recognised
        std::string why;
    };
    constexpr uintptr_t KnownSpotRowTypes[] = {0x98CEA78}; // full game 2026-12-08 (MemScan places)

    struct Talent { uintptr_t buf = 0; int cap = 0; std::wstring orig; };

    std::mutex g_lock;
    bool g_active = false;
    Plan g_plan, g_pending;
    Expect g_exp, g_expPending;
    int g_state = 0; // 0 waiting, 1 ready, 2 not recognised
    std::string g_why, g_wait = "waiting for the monster data from the script";
    uintptr_t g_enemySlot = 0, g_kindSlot = 0; // exe offsets that passed the checks
    uintptr_t g_enemies = 0, g_kinds = 0;
    int g_kl = 0; // KindLayouts index of the species array in use
    std::vector<int> g_origSpecies;
    std::vector<std::array<int, 17>> g_origInts;
    std::vector<std::array<Talent, 2>> g_talents;
    std::vector<std::array<int, 2>> g_origDrop;
    ModBridge::Block* g_bridge = nullptr;
    std::map<std::string, int> g_tooLong; // talent texts that didn't fit (logged once)
    // per-spawn rows: the variant in use, the pinned ones, frozen while a battle is up
    std::map<int, int> g_cur, g_pin;
    bool g_frozen = false;
    std::mt19937 g_rng{static_cast<unsigned>(GetTickCount64())};
    long long g_rolls = 0;
    // species already out in the field (RND_Avoid / RND_Roll): a re-roll skips them while the row has others
    std::vector<char> g_avoid(4096, 0);
    void parse_species(const std::string& text, std::vector<int>& out)
    {
        std::stringstream ss(text);
        std::string item;
        while (std::getline(ss, item, ','))
            if (!item.empty() && item.size() < 8)
            {
                int k = std::atoi(item.c_str());
                if (k >= 0 && k < static_cast<int>(g_avoid.size())) out.push_back(k);
            }
    }

    bool put_int(uintptr_t a, int v); // below
    std::map<std::string, SpotTable> g_spotTables;
    long long g_spotResets = 0; // spot indices the game set back to its own (written again by the check)

    // the checks of one spot table's found rows (caller holds g_lock); state 1 or 2
    void check_spots(const std::string& wm, SpotTable& t)
    {
        uintptr_t type = 0;
        int known = 0, unresolved = 0, found = 0, withId = 0;
        for (auto& id : t.ids) withId += !id.empty();
        for (size_t i = 0; i < t.rows.size(); i++)
        {
            uintptr_t r = t.rows[i], ti = 0;
            int cur = 0;
            if (!r) continue;
            found++;
            if (!read(r, ti) || !in_exe(ti) || !read(r + SpotIndexOff, cur))
            {
                t.state = 2;
                t.why = "row " + std::to_string(i) + " unreadable";
                break;
            }
            if (!type) type = ti;
            else if (ti != type)
            {
                t.state = 2;
                t.why = "row " + std::to_string(i) + " has another type";
                break;
            }
            int want = t.expect[i];
            if (want < 0) continue;
            if (cur < 0) { unresolved++; continue; }
            if (cur != want)
            {
                // our own target from an earlier plan counts too (the script was reloaded)
                auto it = g_plan.spots.find(wm);
                bool ours = it != g_plan.spots.end() && i < it->second.size() && it->second[i] == cur;
                if (!ours)
                {
                    t.state = 2;
                    t.why = "spot " + std::to_string(i) + " spawns enemy row " + std::to_string(cur) + ", the data " + std::to_string(want);
                    break;
                }
            }
            known++;
        }
        if (t.state != 2) t.state = found > 0 ? 1 : 2;
        if (found == 0) t.why = "no row found";
        log("spot table " + wm + ": " + std::to_string(t.rows.size()) + " rows, " + std::to_string(withId) + " with an ID, " +
            std::to_string(found) + " found in the game's copy" +
            (t.state == 1 ? ": OK (" + std::to_string(known) + " spots checked, " + std::to_string(unresolved) + " not resolved yet, row type exe+" + hex(type - exe_base()) + ")"
                          : ": NOT used: " + t.why));
    }

    // writes every spot index that differs from what it should be (caller holds g_lock); values written (fresh: of
    // them in tables checked just now, i.e. not set back by the game)
    int apply_spots(int* fresh = nullptr)
    {
        if (g_state != 1) return 0; // the lent rows' values first
        int written = 0;
        for (auto& [wm, t] : g_spotTables)
        {
            bool isNew = t.state == 3;
            if (isNew) check_spots(wm, t);
            if (t.state != 1) continue;
            int before = written;
            auto it = g_active ? g_plan.spots.find(wm) : g_plan.spots.end();
            for (size_t i = 0; i < t.rows.size(); i++)
            {
                int want = t.expect[i];
                if (it != g_plan.spots.end() && i < it->second.size() && it->second[i] >= 0) want = it->second[i];
                if (!t.rows[i] || want < 0 || want >= g_exp.enemyRows) continue;
                if (put_int(t.rows[i] + SpotIndexOff, want)) written++;
            }
            if (isNew && fresh) *fresh += written - before;
        }
        return written;
    }

    // ---- the background search for the game's own copy of the spot rows
    struct SpotWant { std::string wm; int i; int expect; int target; };
    std::thread g_spotScan;
    std::atomic<bool> g_spotScanBusy{false};
    std::atomic<bool> g_spotScanStop{false};
    ULONGLONG g_lastSpotRowMs = 0;
    int g_spotSearches = 0;

    // 8-byte values in [a, a+bytes) equal to one of the types -> their addresses (at most cap); read in place, a page that
    // goes away meanwhile ends the run (SEH: no C++ objects in here)
    size_t scan_in_place(uintptr_t a, size_t bytes, const uint64_t* types, int nt, uintptr_t* out, size_t cap)
    {
        size_t n = 0;
        __try
        {
            const uint64_t* p = reinterpret_cast<const uint64_t*>(a);
            size_t words = bytes / 8;
            for (size_t k = 0; k < words; k++)
            {
                uint64_t v = p[k];
                for (int t = 0; t < nt; t++)
                    if (v == types[t] && n < cap) out[n++] = a + k * 8;
            }
        }
        __except (EXCEPTION_EXECUTE_HANDLER)
        {
        }
        return n;
    }

    std::atomic<int> g_spotFound{0}, g_spotWanted{0};

    std::wstring fstring_at(uintptr_t at)
    {
        uintptr_t p = 0;
        int len = 0, cap = 0;
        if (!read(at, p) || !read(at + 8, len) || !read(at + 12, cap) || !p || len <= 1 || len > 128 || cap < len) return L"";
        std::wstring w(len, L'\0');
        SIZE_T got = 0;
        if (!ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<LPCVOID>(p), w.data(), len * sizeof(wchar_t), &got)) return L"";
        while (!w.empty() && w.back() == L'\0') w.pop_back();
        return w;
    }

    // ---- the game's map of every spawn spot (v0.5.0, research/randomizer README "Spot rows: pointer root"): a fixed
    // exe slot points to an object whose field +8 is a TMap sparse array {data, num, max}; each element (0x28) holds
    // the key FString "<field map name>!<spot ID>" and the row pointer at +0x10. The map holds every spot with an ID
    // on every world map and is complete at the title screen, so no search is needed. Same slot after a restart
    // (MemScan spotmap 2026-12-09, two starts).
    constexpr uintptr_t SpotMapSlot = 0xABE0B28, SpotMapType = 0x98D58C0;
    constexpr size_t SpotMapElem = 0x28, SpotMapRowOff = 0x10;
    int g_spotMapTries = 0;

    // caller holds g_lock: rows of the tables still waiting, from the map. A table is taken (state 3, checked next)
    // only if every wanted spot of it is found with its index; returns a log line
    std::string find_spots_by_map()
    {
        LARGE_INTEGER f{}, t0{}, t1{};
        QueryPerformanceFrequency(&f);
        QueryPerformanceCounter(&t0);
        uintptr_t obj = 0, ty = 0, data = 0;
        int num = 0, max = 0;
        if (!read(exe_base() + SpotMapSlot, obj) || !obj || !read(obj, ty)) return "slot exe+" + hex(SpotMapSlot) + " empty";
        if (ty != exe_base() + SpotMapType)
            return "object " + hex(obj) + " has type " + (in_exe(ty) ? "exe+" + hex(ty - exe_base()) : hex(ty)) + ", not exe+" + hex(SpotMapType);
        if (!read(obj + 8, data) || !read(obj + 0x10, num) || !read(obj + 0x14, max) || !data || num <= 0 || num > 100000 || max < num)
            return "map not filled (" + std::to_string(num) + " entries)";
        std::set<uintptr_t> rowTypes;
        for (auto off : KnownSpotRowTypes) rowTypes.insert(exe_base() + off);
        std::map<std::wstring, uintptr_t> byKey; // ID \x1 monster -> the game's row
        int bad = 0;
        for (int i = 0; i < num; i++)
        {
            uintptr_t row = 0, rt = 0;
            // free elements of the sparse array (none seen) hold old data: every row is checked by its type and texts
            if (!read(data + i * SpotMapElem + SpotMapRowOff, row) || !row || !read(row, rt) || !rowTypes.count(rt)) { bad++; continue; }
            std::wstring id = fstring_at(row + 8);
            if (id.empty()) { bad++; continue; }
            byKey[id + L'\x1' + fstring_at(row + 0x18)] = row;
        }
        int wanted = 0, found = 0;
        std::string per, missing;
        for (auto& [wm, t] : g_spotTables)
        {
            if (t.state != 0) continue;
            auto plan = g_plan.spots.find(wm);
            std::vector<uintptr_t> rows(t.rows.size(), 0);
            int w = 0, n = 0;
            for (size_t i = 0; i < t.dtRows.size(); i++)
            {
                if (t.ids[i].empty() || t.expect[i] < 0) continue;
                w++;
                auto it = byKey.find(t.ids[i] + L'\x1' + t.monsters[i]);
                int idx = 0, target = plan != g_plan.spots.end() && i < plan->second.size() ? plan->second[i] : -1;
                if (it == byKey.end() || !read(it->second + SpotIndexOff, idx) || (idx != t.expect[i] && idx != target)) continue;
                rows[i] = it->second;
                n++;
            }
            wanted += w;
            found += n;
            if (w > 0 && n == w)
            {
                t.rows = rows;
                t.state = 3;
                per += " " + wm + " " + std::to_string(n);
            }
            else missing += " " + wm + " " + std::to_string(n) + "/" + std::to_string(w);
        }
        g_spotFound = found;
        g_spotWanted = wanted;
        QueryPerformanceCounter(&t1);
        double ms = (t1.QuadPart - t0.QuadPart) * 1000.0 / f.QuadPart;
        return std::to_string(num) + " entries (" + std::to_string(bad) + " skipped), " + std::to_string(found) + " of " +
            std::to_string(wanted) + " spots found in " + std::to_string(ms).substr(0, 5) + " ms" +
            (per.empty() ? "" : "; tables" + per) + (missing.empty() ? "" : "; incomplete (search):" + missing);
    }

    // caller holds g_lock: starts the search for the spot tables still waiting for it
    void start_spot_search()
    {
        if (g_spotScanBusy) return;
        if (g_spotScan.joinable()) g_spotScan.join();
        auto want = std::make_shared<std::map<std::wstring, std::vector<SpotWant>>>();
        auto dt = std::make_shared<std::set<uintptr_t>>();
        std::vector<uintptr_t> types;
        for (auto off : KnownSpotRowTypes) types.push_back(exe_base() + off);
        int spots = 0;
        for (auto& [wm, t] : g_spotTables)
        {
            if (t.state != 0) continue;
            auto plan = g_plan.spots.find(wm);
            for (size_t i = 0; i < t.dtRows.size(); i++)
            {
                if (t.dtRows[i]) dt->insert(t.dtRows[i]);
                uintptr_t ti = 0;
                if (t.dtRows[i] && read(t.dtRows[i], ti) && in_exe(ti) && std::find(types.begin(), types.end(), ti) == types.end())
                    types.push_back(ti);
                if (t.ids[i].empty() || t.expect[i] < 0) continue;
                int target = plan != g_plan.spots.end() && i < plan->second.size() ? plan->second[i] : -1;
                (*want)[t.ids[i] + L'\x1' + t.monsters[i]].push_back({wm, static_cast<int>(i), t.expect[i], target});
                spots++;
            }
        }
        if (spots == 0) return;
        g_spotSearches++;
        g_spotScanBusy = true;
        g_spotScan = std::thread([want, dt, types, spots]() {
            ULONGLONG t0 = GetTickCount64();
            std::map<std::string, std::vector<std::pair<int, uintptr_t>>> found;
            std::set<std::pair<std::string, int>> taken;
            long long typeHits = 0, keyHits = 0, wrongIndex = 0;
            unsigned long long bytes = 0;
            unsigned long long skipped = 0;
            g_spotFound = 0;
            g_spotWanted = spots;
            uint64_t ty[8];
            int nt = 0;
            for (auto t : types)
                if (nt < 8) ty[nt++] = t;
            std::vector<uintptr_t> hits(1 << 14);
            std::vector<PSAPI_WORKING_SET_EX_INFORMATION> ws(4096);
            // a candidate row: its ID and monster texts and its index
            auto take = [&](uintptr_t row) {
                typeHits++;
                if (dt->count(row)) return; // the DataTable's own row
                std::wstring id = fstring_at(row + 8);
                if (id.empty()) return;
                auto it = want->find(id + L'\x1' + fstring_at(row + 0x18));
                if (it == want->end()) return;
                keyHits++;
                int idx = 0;
                if (!read(row + SpotIndexOff, idx)) return;
                for (auto& w : it->second)
                {
                    if (taken.count({w.wm, w.i}) || (idx != w.expect && idx != w.target)) continue;
                    taken.insert({w.wm, w.i});
                    found[w.wm].push_back({w.i, row});
                    g_spotFound = static_cast<int>(taken.size());
                    return;
                }
                wrongIndex++;
            };
            auto scanRun = [&](uintptr_t a, size_t n) {
                bytes += n;
                for (size_t off = 0; off < n; off += 64ull << 20) // 64 MB at a time (hits buffer)
                {
                    size_t len = std::min<size_t>(64ull << 20, n - off);
                    size_t h = scan_in_place(a + off, len, ty, nt, hits.data(), hits.size());
                    for (size_t k = 0; k < h; k++) take(hits[k]);
                }
            };
            uintptr_t at = 0x10000;
            while (at < 0x7FFFFFFF0000ull && !g_spotScanStop && static_cast<int>(taken.size()) < spots)
            {
                MEMORY_BASIC_INFORMATION m{};
                if (!VirtualQuery(reinterpret_cast<LPCVOID>(at), &m, sizeof m)) break;
                uintptr_t rb = reinterpret_cast<uintptr_t>(m.BaseAddress), re = rb + m.RegionSize;
                bool rw = (m.Protect & (PAGE_READWRITE | PAGE_EXECUTE_READWRITE)) != 0 && !(m.Protect & (PAGE_GUARD | PAGE_NOACCESS));
                if (m.State == MEM_COMMIT && m.Type == MEM_PRIVATE && rw)
                {
                    // only the pages in the game's working set: untouched or paged-out pages hold no live rows, and
                    // reading them would make Windows bring them in
                    for (uintptr_t pg = rb; pg < re && !g_spotScanStop; pg += ws.size() * 4096)
                    {
                        size_t np = static_cast<size_t>(std::min<uintptr_t>(ws.size(), (re - pg) / 4096));
                        for (size_t i = 0; i < np; i++) ws[i].VirtualAddress = reinterpret_cast<PVOID>(pg + i * 4096);
                        if (!QueryWorkingSetEx(GetCurrentProcess(), ws.data(), static_cast<DWORD>(np * sizeof(ws[0]))))
                        {
                            skipped += np * 4096;
                            continue;
                        }
                        size_t i = 0;
                        while (i < np)
                        {
                            if (!ws[i].VirtualAttributes.Valid) { skipped += 4096; i++; continue; }
                            size_t j = i;
                            while (j < np && ws[j].VirtualAttributes.Valid) j++;
                            scanRun(pg + i * 4096, (j - i) * 4096);
                            i = j;
                        }
                    }
                }
                at = re;
            }
            std::string per;
            {
                std::lock_guard<std::mutex> lk(g_lock);
                for (auto& [wm, list] : found)
                {
                    auto t = g_spotTables.find(wm);
                    if (t == g_spotTables.end() || t->second.state != 0) continue;
                    for (auto& [i, row] : list)
                        if (i < static_cast<int>(t->second.rows.size())) t->second.rows[i] = row;
                    t->second.state = 3;
                    per += " " + wm + " " + std::to_string(list.size());
                }
            }
            log("spot search " + std::to_string(g_spotSearches) + " (" + std::to_string((GetTickCount64() - t0) / 100 / 10.0).substr(0, 5) + " s, " +
                std::to_string(bytes >> 20) + " MB read, " + std::to_string(skipped >> 20) + " MB not in memory): " + std::to_string(taken.size()) + " of " + std::to_string(spots) + " spots found (" +
                (per.empty() ? std::string("none") : per.substr(1)) + "); " + std::to_string(typeHits) + " rows of the type, " +
                std::to_string(keyHits) + " with a spot's ID and monster, " + std::to_string(wrongIndex) + " of them with another index");
            g_spotScanBusy = false;
        });
    }

    // the background slot search
    std::thread g_scan;
    std::atomic<bool> g_scanBusy{false}, g_scanStop{false};
    uintptr_t g_scanEnemy = 0, g_scanKind = 0; // results (under g_lock)

    // the bridge block holds the demo's 81 rows: with other tables it isn't used
    bool bridge_ok() { return g_bridge && g_exp.enemyRows == ModBridge::Rows; }
    bool gt_present() { return bridge_ok() && g_bridge->gtPresent; }

    // writes text into the FString at `at` (its own buffer); true = written
    bool put_fstring(uintptr_t at, const Talent& t, const std::wstring& text)
    {
        int len = 0;
        uintptr_t p = 0;
        if (!read(at, p) || p != t.buf || !read(at + 8, len)) return false; // the game replaced the string: leave it
        int want = static_cast<int>(text.size()) + 1;
        if (want > t.cap || t.buf == 0) return false;
        std::wstring cur(len > 0 && len <= 256 ? len : 0, L'\0');
        if (!cur.empty()) ReadProcessMemory(GetCurrentProcess(), reinterpret_cast<LPCVOID>(p), cur.data(), cur.size() * sizeof(wchar_t), nullptr);
        while (!cur.empty() && cur.back() == L'\0') cur.pop_back();
        if (cur == text) return false;
        std::wstring z = text;
        z.push_back(L'\0');
        return write_bytes(p, z.data(), z.size() * sizeof(wchar_t)) && write(at + 8, want);
    }

    bool put_int(uintptr_t a, int v)
    {
        int cur = 0;
        return read(a, cur) && cur != v && write(a, v);
    }

    // the species and values a row should hold now: the plan's, or for a per-spawn row its current variant (vals may be
    // null = the game's values); caller holds g_lock
    void current(int r, const RowPlan* p, int& species, const int*& vals)
    {
        species = g_origSpecies[r];
        vals = nullptr;
        if (!p) return;
        if (!p->alts.empty())
        {
            auto c = g_cur.find(r);
            int i = c != g_cur.end() && c->second >= 0 && c->second < static_cast<int>(p->alts.size()) ? c->second : 0;
            const Variant& a = p->alts[i];
            if (a.species >= 0) species = a.species;
            vals = a.v;
            return;
        }
        if (p->species >= 0) species = p->species;
        vals = p->v;
    }

    // species + the 15 values of one row (what differs); caller holds g_lock
    int write_row(int r, int species, const int* vals, bool gt)
    {
        int written = 0;
        uintptr_t row = g_enemies + r * EnemyStride;
        if (put_int(row + SpeciesOff, species)) written++;
        for (int k = 0; k < RowValues; k++)
        {
            int idx = RowInt[k];
            int v = vals && vals[k] >= 0 ? vals[k] : g_origInts[r][idx];
            if (gt && RowBridge[k] >= 0) continue; // GameplayTweaks writes it (base x multiplier)
            if (put_int(row + IntsOff + 4 * idx, v)) written++;
        }
        return written;
    }

    // writes everything that differs from what it should be; caller holds g_lock
    int apply_locked()
    {
        if (g_state != 1) return 0;
        int written = 0;
        bool gt = gt_present();
        uint8_t has[ModBridge::Rows] = {};
        int32_t base[ModBridge::Rows][ModBridge::FieldCount] = {};
        const int rows = g_exp.enemyRows, kinds = g_exp.kindRows;
        for (int r = 0; r < rows; r++)
        {
            uintptr_t row = g_enemies + r * EnemyStride;
            auto it = g_active ? g_plan.rows.find(r) : g_plan.rows.end();
            const RowPlan* p = it != g_plan.rows.end() ? &it->second : nullptr;
            const int* vals = nullptr;
            int species = -1;
            current(r, p, species, vals);
            written += write_row(r, species, vals, gt);
            for (int s = 0; s < 2; s++)
            {
                const Talent& t = g_talents[r][s];
                bool planned = p && !p->talent[s].empty();
                const std::wstring& want = planned ? p->talent[s] : t.orig;
                if (!planned && t.cap == 0) continue; // no talent in the game's row (arena teams): nothing to restore
                if (static_cast<int>(want.size()) + 1 > t.cap)
                {
                    std::string key = std::to_string(r) + "/" + std::to_string(s + 1) + " " + narrow(want);
                    if (!g_tooLong.count(key))
                    {
                        g_tooLong[key] = 1;
                        log("talent " + key + " doesn't fit its buffer (" + std::to_string(t.cap) + ") - kept the game's");
                    }
                    continue;
                }
                if (put_fstring(row + TalentOff[s], t, want)) written++;
            }
            if (r < ModBridge::Rows && p)
            {
                has[r] = 1;
                base[r][ModBridge::Level] = g_origInts[r][0];
                for (int k = 0; k < RowValues; k++)
                    if (RowBridge[k] >= 0) base[r][RowBridge[k]] = vals && vals[k] >= 0 ? vals[k] : g_origInts[r][RowInt[k]];
            }
        }
        for (int c = 0; c < kinds; c++)
        {
            auto it = g_active ? g_plan.drops.find(c) : g_plan.drops.end();
            for (int s = 0; s < 2; s++)
            {
                int v = g_origDrop[c][s];
                if (it != g_plan.drops.end())
                {
                    int w = s == 0 ? it->second.first : it->second.second;
                    if (w >= 0) v = w;
                }
                if (put_int(g_kinds + c * KindLayouts[g_kl].stride + KindLayouts[g_kl].drop[s], v)) written++;
            }
        }
        if (bridge_ok()) ModBridge::publish(g_bridge, has, base);
        written += apply_spots();
        return written;
    }

    // ---------------------------------------------------------------- Lua functions

    int arg_int(const LuaMadeSimple::Lua& lua, int def = -1) { return lua.is_integer() ? static_cast<int>(lua.get_integer()) : def; }

    int lua_layout(const LuaMadeSimple::Lua& lua)
    {
        int e = arg_int(lua, 0), k = arg_int(lua, 0);
        std::lock_guard<std::mutex> lk(g_lock);
        g_expPending = Expect{};
        if (e <= 0 || e > MaxRows || k <= 0 || k > MaxRows) return 0;
        g_expPending.enemyRows = e;
        g_expPending.kindRows = k;
        g_expPending.species.assign(e, -1);
        for (int s = 0; s < 2; s++)
        {
            g_expPending.talent[s].assign(e, L"");
            g_expPending.drop[s].assign(k, -1);
        }
        return 0;
    }

    int lua_expect_row(const LuaMadeSimple::Lua& lua)
    {
        int row = arg_int(lua), sp = arg_int(lua);
        std::string t[2];
        for (auto& s : t) s = lua.is_string() ? std::string(lua.get_string()) : std::string();
        std::lock_guard<std::mutex> lk(g_lock);
        if (row < 0 || row >= g_expPending.enemyRows) return 0;
        g_expPending.species[row] = sp >= 0 && sp < g_expPending.kindRows ? sp : -1;
        for (int s = 0; s < 2; s++) g_expPending.talent[s][row] = t[s].size() <= 200 ? widen(t[s]) : L"";
        return 0;
    }

    int lua_expect_kind(const LuaMadeSimple::Lua& lua)
    {
        int kind = arg_int(lua), a = arg_int(lua), b = arg_int(lua);
        std::lock_guard<std::mutex> lk(g_lock);
        if (kind < 0 || kind >= g_expPending.kindRows) return 0;
        g_expPending.drop[0][kind] = a;
        g_expPending.drop[1][kind] = b;
        return 0;
    }

    int lua_layout_done(const LuaMadeSimple::Lua&)
    {
        std::lock_guard<std::mutex> lk(g_lock);
        if (g_expPending.enemyRows <= 0) return 0;
        if (g_exp.done) return 0; // the first description stays (the arrays may already be in use)
        g_expPending.done = true;
        g_exp = g_expPending;
        g_wait = "searching for the game's data";
        int known = 0;
        for (int r = 0; r < g_exp.enemyRows; r++) known += g_exp.species[r] >= 0;
        log("tables: " + std::to_string(g_exp.enemyRows) + " enemy rows (" + std::to_string(known) + " species known), " +
            std::to_string(g_exp.kindRows) + " species");
        return 0;
    }

    int lua_begin(const LuaMadeSimple::Lua&)
    {
        std::lock_guard<std::mutex> lk(g_lock);
        g_pending = Plan{};
        return 0;
    }

    int lua_row(const LuaMadeSimple::Lua& lua)
    {
        int row = arg_int(lua);
        RowPlan p;
        p.species = arg_int(lua);
        for (int k = 0; k < RowValues; k++)
        {
            int v = arg_int(lua);
            p.v[k] = v >= 0 && v <= 9999999 ? v : -1;
        }
        std::lock_guard<std::mutex> lk(g_lock);
        if (row < 0 || row >= MaxRows || p.species >= MaxRows) return 0;
        RowPlan& dst = g_pending.rows[row];
        dst.species = p.species;
        for (int k = 0; k < RowValues; k++) dst.v[k] = p.v[k];
        return 0;
    }

    int lua_alt(const LuaMadeSimple::Lua& lua)
    {
        int row = arg_int(lua);
        Variant a;
        a.species = arg_int(lua);
        for (int k = 0; k < RowValues; k++)
        {
            int v = arg_int(lua);
            a.v[k] = v >= 0 && v <= 9999999 ? v : -1;
        }
        std::lock_guard<std::mutex> lk(g_lock);
        if (row < 0 || row >= MaxRows || a.species >= MaxRows) return 0;
        auto& alts = g_pending.rows[row].alts;
        if (alts.size() < 64) alts.push_back(a);
        return 0;
    }

    // per-spawn rows: a new random variant for every row that is not pinned (caller holds g_lock); values written
    int roll_locked()
    {
        if (g_state != 1 || !g_active || g_frozen) return 0;
        int written = 0;
        bool gt = gt_present();
        for (auto& [r, p] : g_plan.rows)
        {
            int n = static_cast<int>(p.alts.size());
            if (n < 2 || r >= g_exp.enemyRows || g_pin.count(r)) continue;
            int cur = g_cur.count(r) ? g_cur[r] : 0;
            // a random variant other than the current one, preferably a species not out in the field yet
            int next = -1;
            for (int t = 0; t < 12 && next < 0; t++)
            {
                int c = static_cast<int>(g_rng() % static_cast<unsigned>(n - 1));
                if (c >= cur) c++;
                int sp = p.alts[c].species;
                if (sp < 0 || sp >= static_cast<int>(g_avoid.size()) || !g_avoid[sp]) next = c;
            }
            if (next < 0)
            {
                next = static_cast<int>(g_rng() % static_cast<unsigned>(n - 1));
                if (next >= cur) next++; // never the same one twice in a row
            }
            g_cur[r] = next;
            int species = -1;
            const int* vals = nullptr;
            current(r, &p, species, vals);
            written += write_row(r, species, vals, gt);
        }
        g_rolls++;
        return written;
    }

    int lua_pins(const LuaMadeSimple::Lua& lua)
    {
        std::string text = lua.is_string() ? std::string(lua.get_string()) : std::string();
        // "k1,k2,..." nearest monster first: a row gets the FIRST species of the list that its set holds
        std::map<int, int> rank;
        std::stringstream ss(text);
        std::string item;
        while (std::getline(ss, item, ','))
            if (!item.empty() && item.size() < 8) rank.emplace(std::atoi(item.c_str()), static_cast<int>(rank.size()));
        int pinned = 0;
        {
            std::lock_guard<std::mutex> lk(g_lock);
            g_pin.clear();
            bool gt = gt_present();
            for (auto& [r, p] : g_plan.rows)
            {
                if (p.alts.empty() || r >= g_exp.enemyRows) continue;
                int best = -1, bestRank = 1 << 30;
                for (int i = 0; i < static_cast<int>(p.alts.size()); i++)
                {
                    auto it = rank.find(p.alts[i].species);
                    if (it != rank.end() && it->second < bestRank) { best = i; bestRank = it->second; }
                }
                if (best < 0) continue;
                g_pin[r] = best;
                g_cur[r] = best;
                if (g_state == 1 && g_active)
                {
                    int species = -1;
                    const int* vals = nullptr;
                    current(r, &p, species, vals);
                    write_row(r, species, vals, gt);
                }
                pinned++;
            }
        }
        lua.set_integer(pinned);
        return 1;
    }

    // re-roll every unpinned per-spawn row NOW (Lua calls it when a field monster is constructed: spawns of one
    // frame read the rows one after another, so a roll between them gives each its own species)
    // RND_Roll(["k1,k2"]): the species of the monster just constructed join the avoid list, then a re-roll
    int lua_roll(const LuaMadeSimple::Lua& lua)
    {
        std::vector<int> add;
        if (lua.is_string()) parse_species(std::string(lua.get_string()), add);
        int written = 0;
        {
            std::lock_guard<std::mutex> lk(g_lock);
            for (int k : add) g_avoid[k] = 1;
            written = roll_locked();
        }
        lua.set_integer(written);
        return 1;
    }

    // RND_Avoid("k1,k2,..."): the species of every field monster loaded now (replaces the list); "" = none
    int lua_avoid(const LuaMadeSimple::Lua& lua)
    {
        std::vector<int> list;
        if (lua.is_string()) parse_species(std::string(lua.get_string()), list);
        std::lock_guard<std::mutex> lk(g_lock);
        std::fill(g_avoid.begin(), g_avoid.end(), 0);
        for (int k : list) g_avoid[k] = 1;
        return 0;
    }

    int lua_freeze(const LuaMadeSimple::Lua& lua)
    {
        bool v = lua.is_bool() ? lua.get_bool() : false;
        std::lock_guard<std::mutex> lk(g_lock);
        if (v != g_frozen) log(std::string(v ? "per-spawn rows frozen (battle)" : "per-spawn rows roll again") + ", " +
                               std::to_string(g_pin.size()) + " pinned, " + std::to_string(g_rolls) + " rolls so far");
        g_frozen = v;
        return 0;
    }

    int lua_spot_table(const LuaMadeSimple::Lua& lua)
    {
        std::string wm = lua.is_string() ? std::string(lua.get_string()) : std::string();
        int n = arg_int(lua, 0);
        if (wm.empty() || wm.size() > 16 || n <= 0 || n > MaxSpots) return 0;
        std::lock_guard<std::mutex> lk(g_lock);
        SpotTable& t = g_spotTables[wm];
        t = SpotTable{};
        t.dtRows.assign(n, 0);
        t.rows.assign(n, 0);
        t.expect.assign(n, -1);
        t.ids.assign(n, L"");
        t.monsters.assign(n, L"");
        g_lastSpotRowMs = GetTickCount64();
        return 0;
    }

    int lua_spot_row(const LuaMadeSimple::Lua& lua)
    {
        std::string wm = lua.is_string() ? std::string(lua.get_string()) : std::string();
        int i = arg_int(lua);
        uintptr_t addr = lua.is_integer() ? static_cast<uintptr_t>(lua.get_integer()) : 0;
        int row = arg_int(lua);
        std::string id = lua.is_string() ? std::string(lua.get_string()) : std::string();
        std::string monster = lua.is_string() ? std::string(lua.get_string()) : std::string();
        std::lock_guard<std::mutex> lk(g_lock);
        auto it = g_spotTables.find(wm);
        if (it == g_spotTables.end() || i < 0 || i >= static_cast<int>(it->second.rows.size())) return 0;
        SpotTable& t = it->second;
        t.dtRows[i] = addr;
        t.rows[i] = 0;
        t.expect[i] = row >= 0 && row < MaxRows ? row : -1;
        t.ids[i] = id.size() <= 100 ? widen(id) : L"";
        t.monsters[i] = monster.size() <= 200 ? widen(monster) : L"";
        t.state = 0;
        g_lastSpotRowMs = GetTickCount64();
        return 0;
    }

    int lua_spot_status(const LuaMadeSimple::Lua& lua)
    {
        bool busy = g_spotScanBusy;
        int found = 0, wanted = 0;
        {
            std::lock_guard<std::mutex> lk(g_lock);
            for (auto& [wm, t] : g_spotTables)
            {
                for (size_t i = 0; i < t.rows.size(); i++)
                {
                    bool w = !t.ids[i].empty() && t.expect[i] >= 0;
                    wanted += w;
                    found += w && t.rows[i] && t.state == 1;
                }
                // a table waiting for a search (or for its check) counts as busy
                if (t.state == 3 || (t.state == 0 && (g_spotMapTries < 3 || g_spotSearches < 20))) busy = true;
            }
        }
        lua.set_bool(busy);
        lua.set_integer(found);
        lua.set_integer(wanted);
        return 3;
    }

    int lua_spots(const LuaMadeSimple::Lua& lua)
    {
        std::string wm = lua.is_string() ? std::string(lua.get_string()) : std::string();
        std::string text = lua.is_string() ? std::string(lua.get_string()) : std::string();
        if (wm.empty() || wm.size() > 16) return 0;
        std::vector<int> list;
        std::stringstream ss(text);
        std::string item;
        while (std::getline(ss, item, ',') && list.size() < MaxSpots)
            list.push_back(!item.empty() && item.size() < 8 ? std::atoi(item.c_str()) : -1);
        std::lock_guard<std::mutex> lk(g_lock);
        g_pending.spots[wm] = list;
        return 0;
    }

    int lua_talent(const LuaMadeSimple::Lua& lua)
    {
        int row = arg_int(lua);
        int slot = arg_int(lua, 0);
        std::string text = lua.is_string() ? std::string(lua.get_string()) : std::string();
        if (row < 0 || row >= MaxRows || slot < 1 || slot > 2 || text.empty() || text.size() > 200) return 0;
        std::lock_guard<std::mutex> lk(g_lock);
        g_pending.rows[row].talent[slot - 1] = widen(text);
        return 0;
    }

    int lua_drop(const LuaMadeSimple::Lua& lua)
    {
        int kind = arg_int(lua), a = arg_int(lua), b = arg_int(lua);
        if (kind < 0 || kind >= MaxRows) return 0;
        std::lock_guard<std::mutex> lk(g_lock);
        g_pending.drops[kind] = {a >= 0 && a < 65536 ? a : -1, b >= 0 && b < 65536 ? b : -1};
        return 0;
    }

    // drops plan entries outside the tables (caller holds g_lock)
    void clip_plan()
    {
        if (!g_exp.done) return;
        for (auto it = g_plan.rows.begin(); it != g_plan.rows.end();)
        {
            if (it->first >= g_exp.enemyRows) it = g_plan.rows.erase(it);
            else
            {
                if (it->second.species >= g_exp.kindRows) it->second.species = -1;
                for (auto& v : it->second.alts)
                    if (v.species >= g_exp.kindRows) v.species = -1;
                ++it;
            }
        }
        for (auto it = g_plan.drops.begin(); it != g_plan.drops.end();)
            it = it->first >= g_exp.kindRows ? g_plan.drops.erase(it) : std::next(it);
    }

    int lua_commit(const LuaMadeSimple::Lua&)
    {
        std::lock_guard<std::mutex> lk(g_lock);
        g_plan = g_pending;
        clip_plan();
        g_cur.clear();
        g_pin.clear();
        int perSpawn = 0, spots = 0;
        for (auto& [r, p] : g_plan.rows) perSpawn += !p.alts.empty();
        std::string spotMaps;
        for (auto& [wm, list] : g_plan.spots)
        {
            for (int x : list) spots += x >= 0;
            auto t = g_spotTables.find(wm);
            spotMaps += " " + wm + (t == g_spotTables.end() ? " (no table)" : t->second.state == 2 ? " (table not recognised)" :
                                    t->second.state == 0 ? " (rows not found yet)" : "");
        }
        int n = apply_locked();
        log("plan: " + std::to_string(g_plan.rows.size()) + " rows (" + std::to_string(perSpawn) + " per spawn), " +
            (spots ? std::to_string(spots) + " spots on lent rows (" + spotMaps.substr(1) + "), " : std::string()) +
            std::to_string(g_plan.drops.size()) + " species drops, " +
            std::to_string(n) + " values written" + (g_state == 1 ? "" : " (game data not found yet: written when it is)") +
            (gt_present() ? "; GameplayTweaks writes the stats" : ""));
        return 0;
    }

    int lua_set_active(const LuaMadeSimple::Lua& lua)
    {
        bool v = lua.is_bool() ? lua.get_bool() : false;
        std::lock_guard<std::mutex> lk(g_lock);
        g_active = v;
        int n = apply_locked();
        log(std::string(v ? "switched on" : "switched off") + ": " + std::to_string(n) + " values written");
        return 0;
    }

    int lua_talent_cap(const LuaMadeSimple::Lua& lua)
    {
        int row = arg_int(lua);
        int slot = arg_int(lua, 0);
        int cap = 0;
        {
            std::lock_guard<std::mutex> lk(g_lock);
            if (g_state == 1 && row >= 0 && row < g_exp.enemyRows && slot >= 1 && slot <= 2)
            {
                cap = g_talents[row][slot - 1].cap;
                if (cap <= 0) cap = -1; // the row has no talent buffer (full game: the 15 rewrite rows): nothing fits
            }
        }
        lua.set_integer(cap);
        return 1;
    }

    int lua_status(const LuaMadeSimple::Lua& lua)
    {
        std::string text;
        int state;
        bool gt;
        {
            std::lock_guard<std::mutex> lk(g_lock);
            state = g_state;
            gt = gt_present();
            if (state == 1) text = "Game data found.";
            else if (state == 2) text = "Game data not recognised (" + g_why + "). The randomizer changes nothing.";
            else text = "Waiting for the game data (" + g_wait + ") ...";
        }
        lua.set_string(text);
        lua.set_integer(state);
        lua.set_bool(gt);
        return 3;
    }

    void register_all(const LuaMadeSimple::Lua& lua)
    {
        lua.register_function("RND_Layout", &lua_layout);
        lua.register_function("RND_ExpectRow", &lua_expect_row);
        lua.register_function("RND_ExpectKind", &lua_expect_kind);
        lua.register_function("RND_LayoutDone", &lua_layout_done);
        lua.register_function("RND_Begin", &lua_begin);
        lua.register_function("RND_Row", &lua_row);
        lua.register_function("RND_Talent", &lua_talent);
        lua.register_function("RND_Drop", &lua_drop);
        lua.register_function("RND_Commit", &lua_commit);
        lua.register_function("RND_SetActive", &lua_set_active);
        lua.register_function("RND_TalentCap", &lua_talent_cap);
        lua.register_function("RND_Status", &lua_status);
        lua.register_function("RND_Alt", &lua_alt);
        lua.register_function("RND_Pins", &lua_pins);
        lua.register_function("RND_Freeze", &lua_freeze);
        lua.register_function("RND_Roll", &lua_roll);
        lua.register_function("RND_Avoid", &lua_avoid);
        lua.register_function("RND_SpotTable", &lua_spot_table);
        lua.register_function("RND_SpotRow", &lua_spot_row);
        lua.register_function("RND_Spots", &lua_spots);
        lua.register_function("RND_SpotStatus", &lua_spot_status);
    }

    // reads the game's values of both arrays (caller holds g_lock); false = unreadable
    bool capture_originals(uintptr_t e, uintptr_t k)
    {
        const int rows = g_exp.enemyRows, kinds = g_exp.kindRows;
        g_origSpecies.assign(rows, 0);
        g_origInts.assign(rows, {});
        g_talents.assign(rows, {});
        g_origDrop.assign(kinds, {});
        for (int r = 0; r < rows; r++)
        {
            uintptr_t row = e + r * EnemyStride;
            if (!read(row + SpeciesOff, g_origSpecies[r])) return false;
            for (int i = 0; i < 17; i++)
                if (!read(row + IntsOff + 4 * i, g_origInts[r][i])) return false;
            for (int s = 0; s < 2; s++)
            {
                Talent& t = g_talents[r][s];
                t.orig = read_text(row + TalentOff[s], &t.buf, &t.cap);
                if (t.orig == L"\x1") return false;
            }
        }
        for (int c = 0; c < kinds; c++)
            for (int s = 0; s < 2; s++)
                if (!read(k + c * KindLayouts[g_kl].stride + KindLayouts[g_kl].drop[s], g_origDrop[c][s])) return false;
        return true;
    }
}

class Randomizer : public CppUserModBase
{
    ULONGLONG m_start{GetTickCount64()};
    ULONGLONG m_next{0}, m_nextScan{0}, m_expAt{0}, m_nextRoll{0}, m_nextSpots{0}, m_nextSpotLog{0}, m_nextSpotSearch{0}, m_nextSpotMap{0};
    long long m_spotResetsLogged{0};
    std::string m_lastWhy;

public:
    Randomizer() : CppUserModBase()
    {
        ModName = STR("Randomizer");
        ModVersion = STR("0.5.0");
        ModDescription = STR("Monster randomizer: core (memory) part; the menu and the plan are the Lua script of this mod");
        ModAuthors = STR("");
        g_bridge = ModBridge::open();
        if (g_bridge) InterlockedExchange(&g_bridge->rndPresent, 1);
        wchar_t path[MAX_PATH] = {};
        GetModuleFileNameW(nullptr, path, MAX_PATH);
        std::wstring exe = path;
        exe = exe.substr(exe.find_last_of(L"\\/") + 1);
        log("v0.5.0 core loaded (" + narrow(exe) + ", exe base " + hex(exe_base()) + ", image " +
            std::to_string((exe_end() - exe_base()) >> 20) + " MB, bridge " + (g_bridge ? "open" : "NOT available") + ")");
    }

    ~Randomizer() override
    {
        g_scanStop = true;
        g_spotScanStop = true;
        if (g_scan.joinable()) g_scan.join();
        if (g_spotScan.joinable()) g_spotScan.join();
        if (g_bridge)
        {
            if (bridge_ok())
            {
                uint8_t has[ModBridge::Rows] = {};
                int32_t base[ModBridge::Rows][ModBridge::FieldCount] = {};
                ModBridge::publish(g_bridge, has, base);
            }
            InterlockedExchange(&g_bridge->rndPresent, 0);
        }
    }

    auto on_lua_start(LuaMadeSimple::Lua& lua, LuaMadeSimple::Lua& main_lua, LuaMadeSimple::Lua& async_lua,
                      LuaMadeSimple::Lua* hook_lua) -> void override
    {
        register_all(lua);
        register_all(main_lua);
        register_all(async_lua);
        if (hook_lua) register_all(*hook_lua);
        log("Lua functions registered");
    }

    // a slot search in the background (caller holds g_lock): for the arrays not found through a known slot
    void start_scan(bool needE, bool needK)
    {
        if (g_scanBusy) return;
        if (g_scan.joinable()) g_scan.join();
        g_scanBusy = true;
        Expect x = g_exp;
        g_scan = std::thread([x, needE, needK]() {
            ULONGLONG t0 = GetTickCount64();
            uintptr_t e = 0, k = 0;
            std::vector<size_t> ks;
            for (auto& L : KindLayouts) ks.push_back(L.stride);
            if (needE) e = search_slot({EnemyStride}, [&](uintptr_t a, std::string& w) { return enemies_ok(a, x, w); }, g_scanStop);
            if (needK) k = search_slot(ks, [&](uintptr_t a, std::string& w) { int l = 0; return kinds_ok(a, x, w, l); }, g_scanStop);
            {
                std::lock_guard<std::mutex> lk(g_lock);
                if (needE) g_scanEnemy = e;
                if (needK) g_scanKind = k;
            }
            char buf[200];
            snprintf(buf, sizeof buf, "slot search (%.1f s): enemies %s, species %s", (GetTickCount64() - t0) / 1000.0,
                     needE ? (e ? ("exe+" + hex(e)).c_str() : "not found") : "-", needK ? (k ? ("exe+" + hex(k)).c_str() : "not found") : "-");
            log(buf);
            g_scanBusy = false;
        });
    }

    auto on_update() -> void override
    {
        ULONGLONG now = GetTickCount64();
        if (now >= m_nextRoll)
        {
            m_nextRoll = now + RollMs;
            std::lock_guard<std::mutex> lk(g_lock);
            roll_locked();
        }
        if (now >= m_nextSpots)
        {
            // the spot indices: the game may resolve them again (a world map loaded); written back at once
            m_nextSpots = now + SpotCheckMs;
            std::lock_guard<std::mutex> lk(g_lock);
            int fresh = 0;
            g_spotResets += apply_spots(&fresh) - fresh;
            // the game's copy of the spot rows, once every table is in (no new row for 0.5 s): from the game's map of the
            // spots (v0.5.0: instant; tried 3 times a second apart), else searched, again every 30 s for tables not
            // found (the copy may be built later, e.g. at the first world map), up to 20 times
            if (g_state == 1 && !g_spotScanBusy && g_lastSpotRowMs && now - g_lastSpotRowMs > 500)
            {
                auto waiting = [] {
                    for (auto& [wm, t] : g_spotTables)
                        if (t.state == 0) return true;
                    return false;
                };
                if (waiting() && g_spotMapTries < 3 && now >= m_nextSpotMap)
                {
                    g_spotMapTries++;
                    m_nextSpotMap = now + 1000;
                    log("spot map (try " + std::to_string(g_spotMapTries) + "): " + find_spots_by_map());
                }
                if (waiting() && g_spotMapTries >= 3 && now >= m_nextSpotSearch && g_spotSearches < 20)
                {
                    m_nextSpotSearch = now + 30000;
                    start_spot_search();
                }
            }
            if (g_spotResets != m_spotResetsLogged && now >= m_nextSpotLog)
            {
                log("spot check: " + std::to_string(g_spotResets - m_spotResetsLogged) + " spot indices written again (the game had set them)");
                m_spotResetsLogged = g_spotResets;
                m_nextSpotLog = now + 5000;
            }
        }
        if (now < m_next) return;
        std::lock_guard<std::mutex> lk(g_lock);
        m_next = now + (g_state == 0 ? 50 : 2000);
        if (!g_exp.done)
        {
            if (now - m_start > GiveUpMs * 2 && g_state != 2)
            {
                g_state = 2;
                g_why = "the script never described the tables";
                log("game data not recognised: " + g_why);
            }
            return;
        }
        if (m_expAt == 0) m_expAt = now;

        if (g_state == 1)
        {
            // watchdog: the arrays still where they were (type pointers + row counts), else search again
            std::string we, wk;
            uintptr_t e = 0, k = 0;
            read(exe_base() + g_enemySlot, e);
            read(exe_base() + g_kindSlot, k);
            bool ok = e == g_enemies && k == g_kinds && rows_ok(e, EnemyStride, g_exp.enemyRows, we) &&
                      rows_ok(k, KindLayouts[g_kl].stride, g_exp.kindRows, wk);
            if (ok)
            {
                int n = apply_locked();
                if (n > 0) log("watchdog: " + std::to_string(n) + " values written again");
                return;
            }
            log("the game's data moved or changed (" + (we.empty() ? wk : we) + ") - searching again");
            g_state = 0;
            g_enemies = g_kinds = 0;
            m_lastWhy.clear();
            m_next = now + 50;
            return;
        }
        if (g_state == 2) return;

        // known slots (and the ones found before), then the search
        std::string whyE = "not found", whyK = "not found";
        uintptr_t e = 0, k = 0, es = 0, ks = 0;
        auto enemyCheck = [](uintptr_t a, std::string& w) { return enemies_ok(a, g_exp, w); };
        int lay = 0;
        auto kindCheck = [&lay](uintptr_t a, std::string& w) { return kinds_ok(a, g_exp, w, lay); };
        std::vector<uintptr_t> eSlots(std::begin(KnownEnemySlots), std::end(KnownEnemySlots));
        std::vector<uintptr_t> kSlots(std::begin(KnownKindSlots), std::end(KnownKindSlots));
        if (g_enemySlot) eSlots.insert(eSlots.begin(), g_enemySlot);
        if (g_kindSlot) kSlots.insert(kSlots.begin(), g_kindSlot);
        if (g_scanEnemy) eSlots.insert(eSlots.begin(), g_scanEnemy);
        if (g_scanKind) kSlots.insert(kSlots.begin(), g_scanKind);
        for (auto s : eSlots)
            if (!e && (e = via_slot(s, enemyCheck, whyE))) es = s;
        for (auto s : kSlots)
            if (!k && (k = via_slot(s, kindCheck, whyK))) ks = s;
        std::string w = "DT_BattleEnemy: " + (e ? std::string("OK") : whyE) + "; DT_MonsterKind: " + (k ? std::string("OK") : whyK);

        if (e && k)
        {
            g_kl = lay;
            if (!capture_originals(e, k))
            {
                log("could not read the game's values - trying again");
                m_next = now + 2000;
                return;
            }
            g_enemySlot = es;
            g_kindSlot = ks;
            g_enemies = e;
            g_kinds = k;
            g_state = 1;
            clip_plan();
            int n = apply_locked();
            log("found the game's data " + std::to_string((now - m_start) / 1000.0).substr(0, 5) + " s after start: enemies " +
                std::to_string(g_exp.enemyRows) + " rows at " + hex(e) + " (slot exe+" + hex(es) + "), species " +
                std::to_string(g_exp.kindRows) + " rows at " + hex(k) + " (slot exe+" + hex(ks) + ", " + KindLayouts[g_kl].name + " layout); " + std::to_string(n) +
                " values written" + (gt_present() ? "; GameplayTweaks is loaded: it writes the stats" : ""));
            return;
        }
        if (!g_scanBusy && now >= m_nextScan && now - m_expAt > 1000)
        {
            m_nextScan = now + ScanEveryMs;
            g_wait = "searching the exe's data for the tables";
            start_scan(!e, !k);
        }
        if (now - m_expAt > GiveUpMs && !g_scanBusy)
        {
            log("game data not recognised, the randomizer stays inactive: " + w);
            g_state = 2;
            g_why = w;
            return;
        }
        if (w != m_lastWhy)
        {
            m_lastWhy = w;
            log(std::to_string((now - m_start) / 1000.0).substr(0, 6) + " s: waiting (" + w + ")");
        }
    }
};

#define RANDOMIZER_API __declspec(dllexport)
extern "C"
{
    RANDOMIZER_API CppUserModBase* start_mod() { return new Randomizer(); }
    RANDOMIZER_API void uninstall_mod(CppUserModBase* mod) { delete mod; }
}
