// ModBridge: a small shared memory block inside the game process, so GameplayTweaks and Randomizer don't overwrite
// each other's values in DT_BattleEnemy (design: research/randomizer/README.md, "Compatibility with GameplayTweaks").
//
// Both mods open it in their constructor (UE4SS starts every C++ mod long before the game's tables exist) and set
// their presence flag, so each knows from the start whether the other is there. Whoever comes first creates it
// (zero-filled), the other opens the same one: the start order doesn't matter. The block lives as long as the process.
//
// The Randomizer owns the BASE values of the fields both mods touch (level, exp, gold, scout factor, hp .. wisdom):
// for every row it changes it sets has[row] = 1 and base[row][*]. GameplayTweaks uses base as its "game value" for
// such rows and multiplies on top; it writes those fields into the game. When GameplayTweaks is not there, the
// Randomizer writes them itself. Every other field (species, join bonus, talents, drop items) only the Randomizer touches.
#pragma once

#include <Windows.h>
#include <cstdint>
#include <cstring>
#include <cwchar>

namespace ModBridge
{
    constexpr uint32_t Magic = 0x42514D44; // "DMQB"
    constexpr uint32_t Version = 1;
    constexpr int Rows = 81; // DT_BattleEnemy rows in the demo; a game update with more rows -> both mods ignore the block

    enum Field : int { Level, Exp, Gold, Scout, Hp, Mp, Atk, Def, Agi, Wis, FieldCount };

    struct Block
    {
        uint32_t magic;
        uint32_t version;
        volatile LONG gtPresent;   // GameplayTweaks loaded
        volatile LONG rndPresent;  // Randomizer loaded
        volatile LONG seq;         // odd while the Randomizer writes has/base
        uint32_t rows;
        uint8_t has[Rows];
        int32_t base[Rows][FieldCount];
    };

    // opens (or creates) the block; nullptr if Windows refuses (then both mods behave as if alone)
    inline Block* open()
    {
        static Block* block = nullptr;
        if (block) return block;
        wchar_t name[64];
        swprintf(name, 64, L"Local\\DQM4ModBridge_%lu", GetCurrentProcessId());
        HANDLE h = CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr, PAGE_READWRITE, 0, sizeof(Block), name);
        if (!h) return nullptr;
        void* p = MapViewOfFile(h, FILE_MAP_ALL_ACCESS, 0, 0, sizeof(Block));
        if (!p) return nullptr; // the handle stays open on purpose: the block lives as long as the process
        block = static_cast<Block*>(p);
        if (block->magic == 0) // new: both mods write the same header, so a race is harmless
        {
            block->version = Version;
            block->rows = Rows;
            MemoryBarrier();
            block->magic = Magic;
        }
        if (block->magic != Magic || block->version != Version || block->rows != Rows) block = nullptr;
        return block;
    }

    // a consistent copy of has/base (false while the Randomizer keeps writing, or no block)
    inline bool snapshot(const Block* b, uint8_t has[Rows], int32_t base[Rows][FieldCount])
    {
        if (!b) return false;
        for (int tries = 0; tries < 100; tries++)
        {
            LONG s1 = b->seq;
            if (s1 & 1) { Sleep(0); continue; }
            MemoryBarrier();
            std::memcpy(has, const_cast<const uint8_t*>(b->has), sizeof(b->has));
            std::memcpy(base, const_cast<const int32_t(*)[FieldCount]>(b->base), sizeof(b->base));
            MemoryBarrier();
            if (b->seq == s1) return true;
        }
        return false;
    }

    // the Randomizer publishes new base values
    inline void publish(Block* b, const uint8_t has[Rows], const int32_t base[Rows][FieldCount])
    {
        if (!b) return;
        InterlockedIncrement(&b->seq); // odd: writing
        std::memcpy(b->has, has, sizeof(b->has));
        std::memcpy(b->base, base, sizeof(b->base));
        InterlockedIncrement(&b->seq); // even: done
    }
}
