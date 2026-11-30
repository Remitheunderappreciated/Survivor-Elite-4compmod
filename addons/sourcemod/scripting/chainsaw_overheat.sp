#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>

#define PLUGIN_VERSION "1.0.0"

#define CHAINSAW_CLASS  "weapon_chainsaw"
#define MAX_CLIP        9       // Full clip size
#define LOCK_TIME       8.0     // Seconds the chainsaw is locked after reaching its last ammo
#define REFILL_TIME     1.0     // Seconds per 1 ammo refilled while not firing
#define TICK_TIME       0.1     // How often the state is checked

// Per-entity state (indexed by entity number)
bool  g_bInit[2049];        // Clip has been set to MAX_CLIP for this entity
bool  g_bLocked[2049];      // Chainsaw is in the 8-second overheat lock
float g_fUnlockTime[2049];  // GameTime when the lock ends
float g_fNextRefill[2049];  // GameTime of the next 1-ammo refill

// Per-client state
bool  g_bAttackHeld[MAXPLAYERS + 1]; // Client is holding attack (after lock filtering)

public Plugin myinfo =
{
    name        = "Chainsaw Overheat",
    author      = "Workik",
    description = "Chainsaw stops at 1 fuel, locks for 8 seconds, and refills 1 per second when not firing",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    CreateTimer(TICK_TIME, Timer_ChainsawTick, _, TIMER_REPEAT);
}

public void OnEntityCreated(int entity, const char[] classname)
{
    if (entity <= 0 || entity > 2048)
    {
        return;
    }

    if (StrEqual(classname, CHAINSAW_CLASS))
    {
        g_bInit[entity]       = false;
        g_bLocked[entity]     = false;
        g_fUnlockTime[entity] = 0.0;
        g_fNextRefill[entity] = 0.0;
    }
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon, int &subtype, int &cmdnum, int &tickcount, int &seed, int mouse[2])
{
    g_bAttackHeld[client] = false;

    if (!IsPlayerAlive(client))
    {
        return Plugin_Continue;
    }

    int active = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");

    // Block firing while the active chainsaw is locked (shove is still allowed)
    if (active > MaxClients && active <= 2048 && g_bLocked[active])
    {
        if (buttons & IN_ATTACK)
        {
            buttons &= ~IN_ATTACK;
            return Plugin_Changed;
        }
    }

    if (buttons & IN_ATTACK)
    {
        g_bAttackHeld[client] = true;
    }

    return Plugin_Continue;
}

public Action Timer_ChainsawTick(Handle timer)
{
    float now = GetGameTime();
    int ent = -1;

    while ((ent = FindEntityByClassname(ent, CHAINSAW_CLASS)) != -1)
    {
        if (ent <= 0 || ent > 2048)
        {
            continue;
        }

        // First time we see this chainsaw: set its clip to 9
        if (!g_bInit[ent])
        {
            SetEntProp(ent, Prop_Send, "m_iClip1", MAX_CLIP);
            g_bInit[ent] = true;
            g_fNextRefill[ent] = now + REFILL_TIME;
            continue;
        }

        // Is the chainsaw being fired by its owner?
        bool attacking = false;
        int owner = GetEntPropEnt(ent, Prop_Data, "m_hOwnerEntity");

        if (owner > 0 && owner <= MaxClients && IsClientInGame(owner) && IsPlayerAlive(owner))
        {
            if (g_bAttackHeld[owner] && GetEntPropEnt(owner, Prop_Send, "m_hActiveWeapon") == ent)
            {
                attacking = true;
            }
        }

        // End the lock once the time has passed
        if (g_bLocked[ent] && now >= g_fUnlockTime[ent])
        {
            g_bLocked[ent] = false;
        }

        int clip = GetEntProp(ent, Prop_Send, "m_iClip1");

        // Keep clip within 0..MAX_CLIP
        if (clip > MAX_CLIP)
        {
            SetEntProp(ent, Prop_Send, "m_iClip1", MAX_CLIP);
            clip = MAX_CLIP;
        }

        // Firing down to the last ammo: hold at 1 and lock for 8 seconds
        if (attacking && !g_bLocked[ent] && clip <= 1)
        {
            if (clip != 1)
            {
                SetEntProp(ent, Prop_Send, "m_iClip1", 1);
            }

            g_bLocked[ent]     = true;
            g_fUnlockTime[ent] = now + LOCK_TIME;
            g_fNextRefill[ent] = now + REFILL_TIME;

            PrintHintText(owner, "chainsaw overheated");
            continue;
        }

        // Refill 1 ammo per second while not being fired
        if (attacking)
        {
            g_fNextRefill[ent] = now + REFILL_TIME;
        }
        else if (now >= g_fNextRefill[ent])
        {
            if (clip < MAX_CLIP)
            {
                SetEntProp(ent, Prop_Send, "m_iClip1", clip + 1);
            }
            g_fNextRefill[ent] = now + REFILL_TIME;
        }
    }

    return Plugin_Continue;
}
