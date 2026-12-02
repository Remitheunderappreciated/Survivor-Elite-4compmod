#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>

#define PLUGIN_VERSION "1.2.2"
#define ZOMBIE_CLASS_BOOMER 2
#define POLL_INTERVAL 0.05
#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3
#define SF_ENVEXPLOSION_NODAMAGE 1

ConVar g_cvDistance;
ConVar g_cvRadius;
ConVar g_cvSurvivorDamage;
ConVar g_cvInfectedDamage;
ConVar g_cvVomitInfected;

bool  g_bInAir[MAXPLAYERS + 1];
float g_fPeakZ[MAXPLAYERS + 1];

public Plugin myinfo =
{
    name        = "Boomer Fall Explode",
    author      = "You",
    description = "Boomers explode when landing after a fall of a set distance",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    g_cvDistance = CreateConVar("boomer_fall_explode_distance", "400.0",
        "Fall distance (units) that makes a boomer explode on landing.",
        FCVAR_NOTIFY, true, 0.0);

    g_cvRadius = CreateConVar("boomer_fall_explode_radius", "200.0",
        "Radius (units) of the death explosion. Larger = bigger blast.",
        FCVAR_NOTIFY, true, 0.0);

    g_cvSurvivorDamage = CreateConVar("boomer_fall_explode_survivor_damage", "50.0",
        "Max damage the explosion does to survivors at its center. Falls off to 0 at the radius edge.",
        FCVAR_NOTIFY, true, 0.0);

    g_cvInfectedDamage = CreateConVar("boomer_fall_explode_infected_damage", "100.0",
        "Max damage the explosion does to infected (players, common, witches) at its center. Falls off to 0 at the radius edge. 0 turns off damage to all infected.",
        FCVAR_NOTIFY, true, 0.0);

    g_cvVomitInfected = CreateConVar("boomer_fall_explode_vomit_infected", "0",
        "1 = the death explosion also covers infected players and common infected in the radius with bile. 0 = survivors only.",
        FCVAR_NOTIFY, true, 0.0, true, 1.0);

    AutoExecConfig(true, "boomer_fall_explode");

    CreateTimer(POLL_INTERVAL, Timer_CheckFalls, _, TIMER_REPEAT);
}

public void OnClientDisconnect(int client)
{
    g_bInAir[client] = false;
}

public Action Timer_CheckFalls(Handle timer)
{
    float threshold = g_cvDistance.FloatValue;

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || !IsPlayerAlive(client)
            || GetClientTeam(client) != TEAM_INFECTED)
        {
            g_bInAir[client] = false;
            continue;
        }

        if (GetEntProp(client, Prop_Send, "m_zombieClass") != ZOMBIE_CLASS_BOOMER)
        {
            g_bInAir[client] = false;
            continue;
        }

        // Ghost = spawned but not yet materialized. Ignore it and clear any fall
        // tracking so the drop from spawn point to ground never counts.
        if (GetEntProp(client, Prop_Send, "m_isGhost") == 1)
        {
            g_bInAir[client] = false;
            continue;
        }

        float pos[3];
        GetClientAbsOrigin(client, pos);

        // FL_ONGROUND is set whether standing on the world or on a prop.
        bool onGround = (GetEntityFlags(client) & FL_ONGROUND) != 0;

        if (!onGround)
        {
            if (!g_bInAir[client])
            {
                // Just left the ground: start tracking from here.
                g_bInAir[client] = true;
                g_fPeakZ[client] = pos[2];
            }
            else if (pos[2] > g_fPeakZ[client])
            {
                g_fPeakZ[client] = pos[2];
            }
        }
        else if (g_bInAir[client])
        {
            // Just landed.
            g_bInAir[client] = false;

            float drop = g_fPeakZ[client] - pos[2];
            if (drop >= threshold)
            {
                ExplodeBoomer(client);
            }
        }
    }

    return Plugin_Continue;
}

void ExplodeBoomer(int client)
{
    float origin[3];
    GetClientAbsOrigin(client, origin);

    float radius      = g_cvRadius.FloatValue;
    float survivorDmg = g_cvSurvivorDamage.FloatValue;
    float infectedDmg = g_cvInfectedDamage.FloatValue;
    bool  vomitInf    = g_cvVomitInfected.BoolValue;

    if (radius > 0.0)
    {
        // Players: survivors, and infected players (specials and Tanks).
        for (int victim = 1; victim <= MaxClients; victim++)
        {
            if (victim == client || !IsClientInGame(victim) || !IsPlayerAlive(victim))
                continue;

            int team = GetClientTeam(victim);
            float maxDmg;

            if (team == TEAM_SURVIVOR)
                maxDmg = survivorDmg;
            else if (team == TEAM_INFECTED)
                maxDmg = infectedDmg;
            else
                continue;

            float victimPos[3];
            GetClientAbsOrigin(victim, victimPos);

            float dist = GetVectorDistance(origin, victimPos);
            if (dist > radius)
                continue;

            // Bile: survivors always get vomited in the radius. Infected players
            // only when the vomit ConVar is on. Done before the damage check so
            // it still applies when the damage value is 0.
            if (team == TEAM_SURVIVOR || (team == TEAM_INFECTED && vomitInf))
                L4D_CTerrorPlayer_OnVomitedUpon(victim, client);

            float dmg = maxDmg * (1.0 - dist / radius);
            if (dmg <= 0.0)
                continue;

            SDKHooks_TakeDamage(victim, client, client, dmg, DMG_BLAST);
        }

        // Common infected: bile if enabled. Independent of the damage value.
        if (vomitInf)
        {
            VomitInfectedEntities(origin, radius, client, "infected");
        }

        // Common, witches and bride witches: only when the infected damage ConVar is above 0.
        if (infectedDmg > 0.0)
        {
            DamageInfectedEntities(origin, radius, infectedDmg, client, "infected");
            DamageInfectedEntities(origin, radius, infectedDmg, client, "witch");
            DamageInfectedEntities(origin, radius, infectedDmg, client, "witch_bride");
        }
    }

    // Visual-only explosion (no damage flag), so it doesn't double up with the damage above.
    CreateVisualExplosion(origin, radius);

    // Normal boomer death.
    ForcePlayerSuicide(client);
}

void DamageInfectedEntities(const float origin[3], float radius, float maxDmg, int attacker, const char[] classname)
{
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, classname)) != -1)
    {
        // Skip entities that are already dead.
        if (GetEntProp(ent, Prop_Data, "m_iHealth") <= 0)
            continue;

        float entPos[3];
        GetEntPropVector(ent, Prop_Send, "m_vecOrigin", entPos);

        float dist = GetVectorDistance(origin, entPos);
        if (dist > radius)
            continue;

        float dmg = maxDmg * (1.0 - dist / radius);
        if (dmg <= 0.0)
            continue;

        SDKHooks_TakeDamage(ent, attacker, attacker, dmg, DMG_BLAST);
    }
}

void VomitInfectedEntities(const float origin[3], float radius, int attacker, const char[] classname)
{
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, classname)) != -1)
    {
        // Skip entities that are already dead.
        if (GetEntProp(ent, Prop_Data, "m_iHealth") <= 0)
            continue;

        float entPos[3];
        GetEntPropVector(ent, Prop_Send, "m_vecOrigin", entPos);

        if (GetVectorDistance(origin, entPos) > radius)
            continue;

        // Covers common infected in bile (L4D2 only).
        L4D2_Infected_OnHitByVomitJar(ent, attacker);
    }
}

void CreateVisualExplosion(const float pos[3], float radius)
{
    if (radius <= 0.0)
        return;

    int ent = CreateEntityByName("env_explosion");
    if (ent == -1)
        return;

    char buf[32];
    IntToString(RoundToNearest(radius), buf, sizeof(buf));
    DispatchKeyValue(ent, "iRadiusOverride", buf);
    DispatchKeyValue(ent, "iMagnitude", "0");

    IntToString(SF_ENVEXPLOSION_NODAMAGE, buf, sizeof(buf));
    DispatchKeyValue(ent, "spawnflags", buf);

    TeleportEntity(ent, pos, NULL_VECTOR, NULL_VECTOR);
    DispatchSpawn(ent);
    ActivateEntity(ent);
    AcceptEntityInput(ent, "Explode");

    CreateTimer(1.0, Timer_RemoveEntity, EntIndexToEntRef(ent));
}

public Action Timer_RemoveEntity(Handle timer, int ref)
{
    int ent = EntRefToEntIndex(ref);
    if (ent != INVALID_ENT_REFERENCE)
        RemoveEntity(ent);

    return Plugin_Stop;
}
