#include <sourcemod>
#include <sdkhooks>
#include <sdktools>

#define PLUGIN_VERSION "1.0.1"

#define TEAM_SURVIVOR 2
#define TEAM_INFECTED 3

ConVar g_cvInfectedDamage;
ConVar g_cvSurvivorDamage;
ConVar g_cvDebug;

public Plugin myinfo =
{
	name        = "L4D2 Pipebomb Damage Adjuster",
	author      = "Workik",
	description = "Overrides pipebomb explosion damage for infected and survivors",
	version     = PLUGIN_VERSION,
	url         = ""
};

public void OnPluginStart()
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		SetFailState("This plugin only works on Left 4 Dead 2.");
	}

	CreateConVar("l4d2_pipebomb_damage_version", PLUGIN_VERSION, "Plugin version", FCVAR_NOTIFY | FCVAR_DONTRECORD);

	g_cvInfectedDamage = CreateConVar("l4d2_pipebomb_infected_damage", "-1",
		"Damage a pipebomb explosion deals to infected (common and special). -1 = leave the game's default.", FCVAR_NOTIFY, true, -1.0);
	g_cvSurvivorDamage = CreateConVar("l4d2_pipebomb_survivor_damage", "-1",
		"Damage a pipebomb explosion deals to survivors. -1 = leave the game's default.", FCVAR_NOTIFY, true, -1.0);
	g_cvDebug = CreateConVar("l4d2_pipebomb_debug", "0",
		"Print pipebomb damage events to the server console (for troubleshooting).", FCVAR_NONE, true, 0.0, true, 1.0);

	AutoExecConfig(true, "l4d2_pipebomb_damage");

	// Hook players that are already in the server (for late loading).
	for (int i = 1; i <= MaxClients; i++)
	{
		if (IsClientInGame(i))
		{
			SDKHook(i, SDKHook_OnTakeDamage, OnPlayerTakeDamage);
		}
	}
}

public void OnClientPutInServer(int client)
{
	SDKHook(client, SDKHook_OnTakeDamage, OnPlayerTakeDamage);
}

public void OnEntityCreated(int entity, const char[] classname)
{
	// Common infected get their classname set after creation, so check it after spawn.
	if (StrEqual(classname, "infected"))
	{
		SDKHook(entity, SDKHook_SpawnPost, OnCommonSpawnPost);
	}
}

public void OnCommonSpawnPost(int entity)
{
	if (!IsValidEntity(entity))
	{
		return;
	}

	char classname[64];
	GetEdictClassname(entity, classname, sizeof(classname));
	if (StrEqual(classname, "infected"))
	{
		SDKHook(entity, SDKHook_OnTakeDamage, OnCommonTakeDamage);
	}
}

public Action OnPlayerTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
	if (!IsPipebombDamage(inflictor))
	{
		return Plugin_Continue;
	}

	if (!IsClientInGame(victim))
	{
		return Plugin_Continue;
	}

	int team = GetClientTeam(victim);

	if (team == TEAM_SURVIVOR)
	{
		return ApplyDamage(g_cvSurvivorDamage, "survivor", victim, damage);
	}
	if (team == TEAM_INFECTED)
	{
		return ApplyDamage(g_cvInfectedDamage, "special infected", victim, damage);
	}

	return Plugin_Continue;
}

public Action OnCommonTakeDamage(int victim, int &attacker, int &inflictor, float &damage, int &damagetype)
{
	if (!IsPipebombDamage(inflictor))
	{
		return Plugin_Continue;
	}

	return ApplyDamage(g_cvInfectedDamage, "common infected", victim, damage);
}

Action ApplyDamage(ConVar cvar, const char[] victimType, int victim, float &damage)
{
	float newDamage = cvar.FloatValue;

	// -1 means "don't touch it", so the game's default damage is used.
	if (newDamage < 0.0)
	{
		return Plugin_Continue;
	}

	if (g_cvDebug.BoolValue)
	{
		PrintToServer("[Pipebomb] %s %d took %.1f damage, set to %.1f", victimType, victim, damage, newDamage);
	}

	damage = newDamage;
	return Plugin_Changed;
}

bool IsPipebombDamage(int inflictor)
{
	if (inflictor <= MaxClients || !IsValidEntity(inflictor))
	{
		return false;
	}

	char classname[64];
	GetEdictClassname(inflictor, classname, sizeof(classname));

	// The thrown pipebomb projectile is "pipe_bomb_projectile" in L4D2.
	bool isPipebomb = (StrContains(classname, "pipe_bomb") != -1);

	if (g_cvDebug.BoolValue && isPipebomb)
	{
		PrintToServer("[Pipebomb] Damage event from inflictor %d (%s)", inflictor, classname);
	}

	return isPipebomb;
}
