#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.0.0"

public Plugin myinfo =
{
    name        = "L4D2 Spit Damages Everyone",
    author      = "Workik",
    description = "Spitter acid pools damage both infected and survivors",
    version     = PLUGIN_VERSION,
    url         = ""
};

ConVar g_cvEnabled;
ConVar g_cvRadius;
ConVar g_cvInterval;
ConVar g_cvMaxLife;
ConVar g_cvDmgInfected;
ConVar g_cvDmgSurvivor;

public void OnPluginStart()
{
    g_cvEnabled     = CreateConVar("l4d2_spit_enabled", "1", "Enable spit damage to everyone (1 = on, 0 = off).", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvRadius      = CreateConVar("l4d2_spit_radius", "90.0", "Radius of the acid pool damage in units.", FCVAR_NOTIFY, true, 1.0);
    g_cvInterval    = CreateConVar("l4d2_spit_interval", "0.5", "Seconds between damage ticks.", FCVAR_NOTIFY, true, 0.1);
    g_cvMaxLife     = CreateConVar("l4d2_spit_maxlife", "10.0", "Safety limit: maximum seconds a pool can keep damaging.", FCVAR_NOTIFY, true, 1.0);
    g_cvDmgInfected = CreateConVar("l4d2_spit_dmg_infected", "5.0", "Damage per tick to infected (special and common).", FCVAR_NOTIFY, true, 0.0);
    g_cvDmgSurvivor = CreateConVar("l4d2_spit_dmg_survivor", "2.0", "Extra damage per tick to survivors (on top of the game's own acid damage).", FCVAR_NOTIFY, true, 0.0);

    AutoExecConfig(true, "l4d2_spit_damage");
}

public void OnEntityCreated(int entity, const char[] classname)
{
    if (!g_cvEnabled.BoolValue)
    {
        return;
    }

    // The spitter's acid pool entity in L4D2.
    if (!StrEqual(classname, "insect_swarm"))
    {
        return;
    }

    DataPack pack = new DataPack();
    pack.WriteCell(EntIndexToEntRef(entity));
    pack.WriteFloat(GetGameTime() + g_cvMaxLife.FloatValue);

    CreateTimer(g_cvInterval.FloatValue, Timer_SpitPool, pack, TIMER_REPEAT | TIMER_DATA_HNDL_CLOSE);
}

public Action Timer_SpitPool(Handle timer, DataPack pack)
{
    pack.Reset();
    int ref = pack.ReadCell();
    float endTime = pack.ReadFloat();

    int swarm = EntRefToEntIndex(ref);
    if (swarm == INVALID_ENT_REFERENCE || GetGameTime() >= endTime)
    {
        return Plugin_Stop;
    }

    float pos[3];
    GetEntPropVector(swarm, Prop_Send, "m_vecOrigin", pos);

    DamageAroundPool(swarm, pos);

    return Plugin_Continue;
}

void DamageAroundPool(int swarm, const float pos[3])
{
    float radius  = g_cvRadius.FloatValue;
    float dmgInf  = g_cvDmgInfected.FloatValue;
    float dmgSur  = g_cvDmgSurvivor.FloatValue;
    float vPos[3];

    // Players: survivors (team 2) and infected (team 3).
    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsPlayerAlive(i))
        {
            continue;
        }

        int team = GetClientTeam(i);
        float damage;

        if (team == 3)
        {
            damage = dmgInf;
        }
        else if (team == 2)
        {
            damage = dmgSur;
        }
        else
        {
            continue;
        }

        if (damage <= 0.0)
        {
            continue;
        }

        GetClientAbsOrigin(i, vPos);
        if (GetVectorDistance(pos, vPos) > radius)
        {
            continue;
        }

        SDKHooks_TakeDamage(i, swarm, 0, damage, DMG_GENERIC);
    }

    // Common infected.
    if (dmgInf > 0.0)
    {
        int ent = -1;
        while ((ent = FindEntityByClassname(ent, "infected")) != -1)
        {
            GetEntPropVector(ent, Prop_Send, "m_vecOrigin", vPos);
            if (GetVectorDistance(pos, vPos) <= radius)
            {
                SDKHooks_TakeDamage(ent, swarm, 0, dmgInf, DMG_GENERIC);
            }
        }
    }
}
