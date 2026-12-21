#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.0.0"
#define WEAPON_COUNT   29
#define TEAM_SURVIVOR  2
#define SLOT_COUNT     5   // primary, secondary, throwable, medkit, pills

// Weapons that get a limit convar. Melee is left out because every melee
// weapon shares the same class (weapon_melee).
static const char g_sWeapons[WEAPON_COUNT][] =
{
	"weapon_pistol",
	"weapon_pistol_magnum",
	"weapon_smg",
	"weapon_smg_silenced",
	"weapon_smg_mp5",
	"weapon_rifle",
	"weapon_rifle_ak47",
	"weapon_rifle_desert",
	"weapon_rifle_sg552",
	"weapon_rifle_m60",
	"weapon_pumpshotgun",
	"weapon_shotgun_chrome",
	"weapon_autoshotgun",
	"weapon_shotgun_spas",
	"weapon_hunting_rifle",
	"weapon_sniper_military",
	"weapon_sniper_scout",
	"weapon_sniper_awp",
	"weapon_grenade_launcher",
	"weapon_chainsaw",
	"weapon_molotov",
	"weapon_pipe_bomb",
	"weapon_vomitjar",
	"weapon_first_aid_kit",
	"weapon_defibrillator",
	"weapon_pain_pills",
	"weapon_adrenaline",
	"weapon_upgradepack_incendiary",
	"weapon_upgradepack_explosive"
};

ConVar g_cvEnable;
ConVar g_cvLimit[WEAPON_COUNT];

public Plugin myinfo =
{
	name        = "L4D2 Weapon Limit",
	author      = "Workik",
	description = "Limits how many survivors can hold each weapon type at once",
	version     = PLUGIN_VERSION,
	url         = ""
};

public void OnPluginStart()
{
	g_cvEnable = CreateConVar("l4d2_weaponlimit_enable", "1",
		"Enable the survivor weapon limit (1 = on, 0 = off).",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	char cvarName[64];
	char cvarDesc[160];
	char shortName[64];

	for (int i = 0; i < WEAPON_COUNT; i++)
	{
		// Build a name like "hunting_rifle" from "weapon_hunting_rifle"
		strcopy(shortName, sizeof(shortName), g_sWeapons[i]);
		ReplaceString(shortName, sizeof(shortName), "weapon_", "");

		Format(cvarName, sizeof(cvarName), "l4d2_weaponlimit_%s", shortName);
		Format(cvarDesc, sizeof(cvarDesc),
			"Max number of survivors that can hold a %s at once. -1 = unlimited, 0 = nobody.",
			shortName);

		g_cvLimit[i] = CreateConVar(cvarName, "-1", cvarDesc, FCVAR_NOTIFY, true, -1.0);
	}

	AutoExecConfig(true, "l4d2_weapon_limit");

	// Hook players that are already in the server (e.g. after a plugin reload)
	for (int client = 1; client <= MaxClients; client++)
	{
		if (IsClientInGame(client))
		{
			SDKHook(client, SDKHook_WeaponCanUse, OnWeaponCanUse);
		}
	}
}

public void OnClientPutInServer(int client)
{
	SDKHook(client, SDKHook_WeaponCanUse, OnWeaponCanUse);
}

public Action OnWeaponCanUse(int client, int weapon)
{
	if (!g_cvEnable.BoolValue)
		return Plugin_Continue;

	if (!IsClientInGame(client) || GetClientTeam(client) != TEAM_SURVIVOR)
		return Plugin_Continue;

	if (!IsValidEntity(weapon))
		return Plugin_Continue;

	char cls[64];
	GetEdictClassname(weapon, cls, sizeof(cls));

	int idx = FindWeaponIndex(cls);
	if (idx == -1)
		return Plugin_Continue;

	int limit = g_cvLimit[idx].IntValue;
	if (limit < 0)
		return Plugin_Continue; // unlimited

	// Already holding this weapon type, so picking it up does not add a holder
	if (HasWeaponClass(client, cls))
		return Plugin_Continue;

	// Count other living survivors who already hold this weapon type
	int holders = 0;
	for (int i = 1; i <= MaxClients; i++)
	{
		if (i == client || !IsClientInGame(i))
			continue;
		if (GetClientTeam(i) != TEAM_SURVIVOR || !IsPlayerAlive(i))
			continue;
		if (HasWeaponClass(i, cls))
			holders++;
	}

	if (holders >= limit)
	{
		PrintHintText(client, "weapon limit reached");
		return Plugin_Handled;
	}

	return Plugin_Continue;
}

int FindWeaponIndex(const char[] cls)
{
	for (int i = 0; i < WEAPON_COUNT; i++)
	{
		if (StrEqual(cls, g_sWeapons[i]))
			return i;
	}
	return -1;
}

bool HasWeaponClass(int client, const char[] cls)
{
	char name[64];
	for (int slot = 0; slot < SLOT_COUNT; slot++)
	{
		int weapon = GetPlayerWeaponSlot(client, slot);
		if (weapon == -1 || !IsValidEntity(weapon))
			continue;

		GetEdictClassname(weapon, name, sizeof(name));
		if (StrEqual(name, cls))
			return true;
	}
	return false;
}
