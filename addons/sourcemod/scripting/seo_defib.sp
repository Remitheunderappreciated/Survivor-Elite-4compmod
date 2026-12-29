#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>

#define PLUGIN_VERSION "1.1.0"
#define DEFIB_CLASS "weapon_defibrillator"

ConVar g_cvUses;
int g_iUsesThisRound;

public Plugin myinfo =
{
	name = "SEO Defib Limit",
	author = "Workik",
	description = "Limits how many times a defibrillator can be used per round",
	version = PLUGIN_VERSION,
	url = ""
};

public void OnPluginStart()
{
	g_cvUses = CreateConVar("seo_defib_uses", "-1",
		"Max defib uses per round. -1 = unlimited, 0 = no defib uses.",
		FCVAR_NOTIFY, true, -1.0);

	HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
	HookEvent("defibrillator_begin", Event_DefibBegin, EventHookMode_Post);
	HookEvent("defibrillator_used", Event_DefibUsed, EventHookMode_Post);

	AutoExecConfig(true, "seo_defib");
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
	g_iUsesThisRound = 0;
}

public void Event_DefibBegin(Event event, const char[] name, bool dontBroadcast)
{
	int limit = g_cvUses.IntValue;
	if (limit < 0 || g_iUsesThisRound < limit)
		return;

	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client <= 0 || !IsClientInGame(client))
		return;

	int weapon = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
	if (weapon <= MaxClients || !IsValidEntity(weapon))
		return;

	char classname[64];
	GetEntityClassname(weapon, classname, sizeof(classname));
	if (!StrEqual(classname, DEFIB_CLASS))
		return;

	RemovePlayerItem(client, weapon);
	RemoveEntity(weapon);

	PrintToChat(client, "[SEO Defib] No defib uses left this round.");
}

public void Event_DefibUsed(Event event, const char[] name, bool dontBroadcast)
{
	g_iUsesThisRound++;

	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client <= 0 || !IsClientInGame(client))
		return;

	int limit = g_cvUses.IntValue;

	// Unlimited: always give the defib back.
	if (limit < 0)
	{
		GiveDefibLater(client);
		return;
	}

	int remaining = limit - g_iUsesThisRound;
	if (remaining < 0)
		remaining = 0;

	PrintHintText(client, "Defib uses left this round: %d", remaining);

	// Give it back only if uses are left. The last use is allowed to consume it.
	if (remaining > 0)
		GiveDefibLater(client);
}

// The game removes the defib after it is used, so give a new one on the next
// tick. Waiting a moment avoids the new one being removed by the same action.
void GiveDefibLater(int client)
{
	CreateTimer(0.1, Timer_GiveDefib, GetClientUserId(client));
}

public Action Timer_GiveDefib(Handle timer, any userid)
{
	int client = GetClientOfUserId(userid);
	if (client <= 0 || !IsClientInGame(client) || !IsPlayerAlive(client))
		return Plugin_Stop;

	// Don't give a second defib if the player still has one.
	if (!HasDefib(client))
		GivePlayerItem(client, DEFIB_CLASS);

	return Plugin_Stop;
}

bool HasDefib(int client)
{
	for (int slot = 0; slot <= 4; slot++)
	{
		int weapon = GetPlayerWeaponSlot(client, slot);
		if (weapon <= MaxClients || !IsValidEntity(weapon))
			continue;

		char classname[64];
		GetEntityClassname(weapon, classname, sizeof(classname));
		if (StrEqual(classname, DEFIB_CLASS))
			return true;
	}
	return false;
}
