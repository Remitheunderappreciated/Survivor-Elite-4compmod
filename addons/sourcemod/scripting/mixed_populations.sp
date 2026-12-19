#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.1.0"
#define MAX_COMMON 18
#define ITEM_REMOVE_RADIUS 64.0

// Common infected model names (from population.txt), without the path or extension.
static const char g_sCommonNames[MAX_COMMON][] =
{
	"common_male_tshirt_cargos",
	"common_male_tankTop_jeans",
	"common_male_dressShirt_jeans",
	"common_female_tankTop_jeans",
	"common_female_tshirt_skirt",
	"common_male_ceda",
	"common_male_mud",
	"common_shadertest",
	"common_male_riot",
	"common_male_polo_jeans",
	"common_male_roadcrew",
	"common_female_tshirt_skirt_swamp",
	"common_male_tshirt_cargos_swamp",
	"common_male_tanktop_jeans_swamp",
	"common_male_tankTop_overalls",
	"common_male_formal",
	"common_female_formal",
	"common_male_biker"
};

ConVar g_cvEnable;
ConVar g_cvNoItems;
ConVar g_cvCommon[MAX_COMMON];

public Plugin myinfo =
{
	name        = "L4D2 Force Common Models",
	author      = "Workik",
	description = "Forces selected common infected models to spawn on every map and stops commons dropping items",
	version     = PLUGIN_VERSION,
	url         = ""
};

public void OnPluginStart()
{
	g_cvEnable = CreateConVar("l4d2_force_common_enable", "1",
		"Master switch for the forced common models plugin (1 = on, 0 = off).",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	g_cvNoItems = CreateConVar("l4d2_no_common_items", "1",
		"Remove weapons and items that common infected drop on death (1 = on, 0 = off).",
		FCVAR_NOTIFY, true, 0.0, true, 1.0);

	char name[64], desc[128];
	for (int i = 0; i < MAX_COMMON; i++)
	{
		FormatEx(name, sizeof(name), "l4d2_force_%s", g_sCommonNames[i]);
		FormatEx(desc, sizeof(desc), "Spawn %s.mdl on every map (1 = enabled, 0 = disabled).", g_sCommonNames[i]);
		g_cvCommon[i] = CreateConVar(name, "0", desc, FCVAR_NOTIFY, true, 0.0, true, 1.0);
	}

	HookEvent("infected_death", Event_InfectedDeath, EventHookMode_Post);

	AutoExecConfig(true, "l4d2_force_common");
}

public void OnMapStart()
{
	// Precache every model so it can be swapped in at any time.
	char path[PLATFORM_MAX_PATH];
	for (int i = 0; i < MAX_COMMON; i++)
	{
		FormatEx(path, sizeof(path), "models/infected/%s.mdl", g_sCommonNames[i]);
		PrecacheModel(path, true);
	}
}

public void OnEntityCreated(int entity, const char[] classname)
{
	if (StrEqual(classname, "infected"))
	{
		SDKHook(entity, SDKHook_SpawnPost, OnCommonSpawnPost);
	}
}

public void OnCommonSpawnPost(int entity)
{
	if (!g_cvEnable.BoolValue || !IsValidEntity(entity))
		return;

	// Collect every enabled common model.
	int enabled[MAX_COMMON];
	int count = 0;
	for (int i = 0; i < MAX_COMMON; i++)
	{
		if (g_cvCommon[i].BoolValue)
			enabled[count++] = i;
	}

	if (count == 0)
		return; // Nothing enabled, leave the default model alone.

	int pick = enabled[GetRandomInt(0, count - 1)];

	char path[PLATFORM_MAX_PATH];
	FormatEx(path, sizeof(path), "models/infected/%s.mdl", g_sCommonNames[pick]);
	SetEntityModel(entity, path);
}

public void Event_InfectedDeath(Event event, const char[] name, bool dontBroadcast)
{
	if (!g_cvNoItems.BoolValue)
		return;

	int infected = event.GetInt("infected_id");
	if (infected <= 0 || !IsValidEntity(infected))
		return;

	float pos[3];
	GetEntPropVector(infected, Prop_Send, "m_vecOrigin", pos);

	// Items are often created on the frame after death, so check now and again next frame.
	RemoveItemsNear(pos);
	RequestFrame(OnNextFrameRemoveItems, pos[0]);
	DataPack pack = new DataPack();
	pack.WriteFloat(pos[0]);
	pack.WriteFloat(pos[1]);
	pack.WriteFloat(pos[2]);
	RequestFrame(OnNextFrameRemoveItemsPack, pack);
}

public void OnNextFrameRemoveItems(float x)
{
	// Unused placeholder kept for RequestFrame signature; real work is in OnNextFrameRemoveItemsPack.
}

public void OnNextFrameRemoveItemsPack(DataPack pack)
{
	pack.Reset();
	float pos[3];
	pos[0] = pack.ReadFloat();
	pos[1] = pack.ReadFloat();
	pos[2] = pack.ReadFloat();
	delete pack;

	if (g_cvNoItems.BoolValue)
		RemoveItemsNear(pos);
}

void RemoveItemsNear(const float pos[3])
{
	int max = GetMaxEntities();
	char classname[64];
	float entPos[3];

	for (int ent = MaxClients + 1; ent <= max; ent++)
	{
		if (!IsValidEntity(ent))
			continue;

		GetEntityClassname(ent, classname, sizeof(classname));
		if (strncmp(classname, "weapon_", 7) != 0 && strncmp(classname, "upgrade_", 8) != 0)
			continue;

		// Leave anything owned by a player alone (e.g. weapons being carried).
		if (GetEntPropEnt(ent, Prop_Data, "m_hOwnerEntity") != -1)
			continue;

		GetEntPropVector(ent, Prop_Send, "m_vecOrigin", entPos);
		if (GetVectorDistance(pos, entPos) <= ITEM_REMOVE_RADIUS)
			RemoveEntity(ent);
	}
}
