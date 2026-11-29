#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION            "1.0.0"
#define MAX_EDICT_SLOTS           2048
#define MAX_GARBAGE_PROJECTILES   32
#define SPAWN_HEIGHT              50.0   // hand height above infected feet
#define TARGET_HEIGHT             40.0   // aim at roughly survivor chest
#define PROJECTILE_LIFETIME       8.0    // safety cleanup, seconds

static const char g_sGarbageModels[][] =
{
	"models/props_junk/garbage_hubcap01a.mdl",
	"models/props_junk/garbage_milkcarton002a.mdl",
	"models/props_junk/garbage_glassbottle003a.mdl",
	"models/props_junk/garbage_plasticbottle003a.mdl",
	"models/props_junk/garbage_smallbox01a.mdl",
	"models/props_junk/garbage_sodacan01a.mdl",
	"models/props_junk/garbage_sodacan01a_crushed.mdl",
	"models/props_junk/garbage_sodacup01a.mdl",
	"models/props_junk/garbage_spraypaintcan01a.mdl",
	"models/props_junk/garbage_takeoutbox01a.mdl",
	"models/props_junk/garbage_tunacan01a.mdl",
	"models/props_junk/garbage_glassbottle001a.mdl",
	"models/props_junk/garbage_cleanercan01a.mdl",
	"models/props_junk/garbage_beancan01a.mdl",
	"models/props_fairgrounds/garbage_popcorn_box.mdl",
	"models/props_fairgrounds/garbage_hamburger_container.mdl",
	"models/props_fairgrounds/garbage_drinks_container.mdl",
	"models/props_junk/garbage_cellphone01a.mdl",
	"models/props_junk/garbage_metalcan002a.mdl"
};

// Sound played on the survivor when garbage hits them
static const char g_sShoveSounds[][] =
{
	"player/survivor/hit/rifle_swing_hit_01.wav"
};

static const char g_sWallHitSounds[][] =
{
	"physics/concrete/concrete_impact_hard1.wav",
	"physics/concrete/concrete_impact_hard2.wav",
	"physics/concrete/concrete_impact_hard3.wav",
	"physics/metal/metal_solid_impact_hard1.wav",
	"physics/metal/metal_solid_impact_hard2.wav",
	"physics/metal/metal_solid_impact_hard3.wav"
};

public Plugin myinfo =
{
	name        = "L4D2 Common Garbage Throw",
	author      = "Workik",
	description = "Common infected pause and throw garbage at survivors standing above them",
	version     = PLUGIN_VERSION,
	url         = ""
};

ConVar g_cvEnabled;
ConVar g_cvSpeed;
ConVar g_cvMinHeight;
ConVar g_cvMaxRange;
ConVar g_cvCooldown;
ConVar g_cvPause;
ConVar g_cvDamage;
ConVar g_cvGravity;

// Flying garbage, indexed by entity index
bool  g_bProj[MAX_EDICT_SLOTS + 1];
int   g_iProjRef[MAX_EDICT_SLOTS + 1];
int   g_iProjOwner[MAX_EDICT_SLOTS + 1];
float g_flProjPos[MAX_EDICT_SLOTS + 1][3];
float g_flProjVel[MAX_EDICT_SLOTS + 1][3];
float g_flProjAng[MAX_EDICT_SLOTS + 1][3];
float g_flProjDie[MAX_EDICT_SLOTS + 1];
int   g_iProjCount;

// Infected state, indexed by entity index
bool     g_bThrowing[MAX_EDICT_SLOTS + 1];
float    g_flNextThrow[MAX_EDICT_SLOTS + 1];
MoveType g_SavedMoveType[MAX_EDICT_SLOTS + 1];

public void OnPluginStart()
{
	if (GetEngineVersion() != Engine_Left4Dead2)
	{
		SetFailState("This plugin only works on Left 4 Dead 2.");
	}

	g_cvEnabled   = CreateConVar("gd_enabled", "1", "Enable common infected garbage throws.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvSpeed     = CreateConVar("gd_throw_speed", "600.0", "Launch speed of thrown garbage (pipebomb speed).", FCVAR_NOTIFY, true, 1.0);
	g_cvMinHeight = CreateConVar("gd_min_height", "30.0", "Minimum units a survivor must be above the infected.", FCVAR_NOTIFY, true, 0.0);
	g_cvMaxRange  = CreateConVar("gd_max_range", "500.0", "Maximum horizontal distance for a throw.", FCVAR_NOTIFY, true, 1.0);
	g_cvCooldown  = CreateConVar("gd_cooldown", "6.0", "Seconds between throws from the same infected.", FCVAR_NOTIFY, true, 0.0);
	g_cvPause     = CreateConVar("gd_pause", "0.6", "Seconds the infected stops moving before it throws.", FCVAR_NOTIFY, true, 0.1, true, 5.0);
	g_cvDamage    = CreateConVar("gd_damage", "1.0", "Damage dealt to a survivor hit by garbage.", FCVAR_NOTIFY, true, 0.0);

	g_cvGravity = FindConVar("sv_gravity");
	if (g_cvGravity == null)
	{
		SetFailState("Could not find sv_gravity.");
	}
}

public void OnMapStart()
{
	for (int i = 0; i < sizeof(g_sShoveSounds); i++)
	{
		PrecacheSound(g_sShoveSounds[i], true);
	}

	for (int i = 0; i < sizeof(g_sWallHitSounds); i++)
	{
		PrecacheSound(g_sWallHitSounds[i], true);
	}

	for (int i = 0; i < sizeof(g_sGarbageModels); i++)
	{
		PrecacheModel(g_sGarbageModels[i], true);
	}

	for (int i = 0; i <= MAX_EDICT_SLOTS; i++)
	{
		g_bProj[i] = false;
		g_bThrowing[i] = false;
		g_flNextThrow[i] = 0.0;
	}
	g_iProjCount = 0;

	CreateTimer(0.25, Timer_Scan, _, TIMER_REPEAT);
}

public void OnEntityCreated(int entity, const char[] classname)
{
	// A new entity may reuse an old infected's index, so clear its state
	if (entity < 0 || entity > MAX_EDICT_SLOTS)
	{
		return;
	}
	g_bThrowing[entity] = false;
	g_flNextThrow[entity] = 0.0;
}

// Finds infected that can throw and starts their pause
public Action Timer_Scan(Handle timer)
{
	if (!g_cvEnabled.BoolValue || g_iProjCount >= MAX_GARBAGE_PROJECTILES)
	{
		return Plugin_Continue;
	}

	int inf = -1;
	while ((inf = FindEntityByClassname(inf, "infected")) != -1)
	{
		if (g_bThrowing[inf] || GetGameTime() < g_flNextThrow[inf])
		{
			continue;
		}

		float spawn[3];
		float vel[3];
		if (!FindThrowAim(inf, spawn, vel))
		{
			continue;
		}

		StartPause(inf);
	}

	return Plugin_Continue;
}

void StartPause(int inf)
{
	g_bThrowing[inf] = true;
	g_SavedMoveType[inf] = GetEntityMoveType(inf);
	SetEntityMoveType(inf, MOVETYPE_NONE);
	CreateTimer(g_cvPause.FloatValue, Timer_ThrowAndResume, EntIndexToEntRef(inf));
}

// Runs at the end of the pause: aims again, throws, and lets the infected move
public Action Timer_ThrowAndResume(Handle timer, int ref)
{
	int inf = EntRefToEntIndex(ref);
	if (inf == INVALID_ENT_REFERENCE)
	{
		return Plugin_Stop;
	}

	float spawn[3];
	float vel[3];
	if (FindThrowAim(inf, spawn, vel))
	{
		int proj = SpawnGarbage(spawn, vel, inf);
		if (proj != -1)
		{
			g_flNextThrow[inf] = GetGameTime() + g_cvCooldown.FloatValue;
		}
	}

	SetEntityMoveType(inf, g_SavedMoveType[inf]);
	g_bThrowing[inf] = false;
	return Plugin_Stop;
}

// Finds a survivor at least gd_min_height above the infected, within gd_max_range,
// and computes a launch velocity at gd_throw_speed that reaches them.
bool FindThrowAim(int inf, float spawn[3], float vel[3])
{
	float infPos[3];
	GetEntPropVector(inf, Prop_Send, "m_vecOrigin", infPos);

	spawn[0] = infPos[0];
	spawn[1] = infPos[1];
	spawn[2] = infPos[2] + SPAWN_HEIGHT;

	float speed = g_cvSpeed.FloatValue;
	float gravity = g_cvGravity.FloatValue;
	float minHeight = g_cvMinHeight.FloatValue;
	float maxRange = g_cvMaxRange.FloatValue;

	for (int c = 1; c <= MaxClients; c++)
	{
		if (!IsSurvivor(c))
		{
			continue;
		}

		float sPos[3];
		GetClientAbsOrigin(c, sPos);

		if (sPos[2] - infPos[2] < minHeight)
		{
			continue;
		}

		float dx = sPos[0] - infPos[0];
		float dy = sPos[1] - infPos[1];
		if (SquareRoot(dx * dx + dy * dy) > maxRange)
		{
			continue;
		}

		float target[3];
		target[0] = sPos[0];
		target[1] = sPos[1];
		target[2] = sPos[2] + TARGET_HEIGHT;

		if (SolveThrow(spawn, target, speed, gravity, vel))
		{
			return true;
		}
	}

	return false;
}

// Low-arc solution for a projectile with fixed speed under constant gravity.
// tan(theta) = (v^2 - sqrt(v^4 - g(g*d^2 + 2*h*v^2))) / (g*d)
bool SolveThrow(const float from[3], const float to[3], float speed, float gravity, float vel[3])
{
	float dx = to[0] - from[0];
	float dy = to[1] - from[1];
	float d = SquareRoot(dx * dx + dy * dy);
	float h = to[2] - from[2];

	if (d < 1.0 || gravity <= 0.0)
	{
		return false;
	}

	float v2 = speed * speed;
	float disc = v2 * v2 - gravity * (gravity * d * d + 2.0 * h * v2);
	if (disc < 0.0)
	{
		return false; // target out of reach at this speed
	}

	float t = (v2 - SquareRoot(disc)) / (gravity * d);
	float cosT = 1.0 / SquareRoot(1.0 + t * t);
	float sinT = t * cosT;

	vel[0] = (dx / d) * speed * cosT;
	vel[1] = (dy / d) * speed * cosT;
	vel[2] = speed * sinT;
	return true;
}

int SpawnGarbage(const float pos[3], const float vel[3], int owner)
{
	if (g_iProjCount >= MAX_GARBAGE_PROJECTILES)
	{
		return -1;
	}

	int ent = CreateEntityByName("prop_dynamic_override");
	if (ent == -1)
	{
		return -1;
	}

	DispatchKeyValue(ent, "model", g_sGarbageModels[GetRandomInt(0, sizeof(g_sGarbageModels) - 1)]);
	DispatchKeyValue(ent, "solid", "0");
	if (!DispatchSpawn(ent))
	{
		RemoveEntity(ent);
		return -1;
	}

	float ang[3];
	ang[0] = GetRandomFloat(0.0, 360.0);
	ang[1] = GetRandomFloat(0.0, 360.0);
	ang[2] = GetRandomFloat(0.0, 360.0);

	// Movement is manual (OnGameFrame), so the engine doesn't move it
	SetEntityMoveType(ent, MOVETYPE_NONE);
	TeleportEntity(ent, pos, ang, NULL_VECTOR);

	g_bProj[ent] = true;
	g_iProjRef[ent] = EntIndexToEntRef(ent);
	g_iProjOwner[ent] = (owner > 0 && IsValidEntity(owner)) ? EntIndexToEntRef(owner) : INVALID_ENT_REFERENCE;
	g_flProjDie[ent] = GetGameTime() + PROJECTILE_LIFETIME;
	for (int i = 0; i < 3; i++)
	{
		g_flProjPos[ent][i] = pos[i];
		g_flProjVel[ent][i] = vel[i];
		g_flProjAng[ent][i] = ang[i];
	}
	g_iProjCount++;

	return ent;
}

void RemoveGarbage(int ent)
{
	if (!g_bProj[ent])
	{
		return;
	}

	g_bProj[ent] = false;
	g_iProjCount--;

	if (EntRefToEntIndex(g_iProjRef[ent]) == ent)
	{
		RemoveEntity(ent);
	}
}

// Plays the hit sound on the survivor that was struck
void PlayShove(int victim)
{
	char sound[PLATFORM_MAX_PATH];
	strcopy(sound, sizeof(sound), g_sShoveSounds[GetRandomInt(0, sizeof(g_sShoveSounds) - 1)]);
	EmitSoundToAll(sound, victim, SNDCHAN_BODY);
}

// Plays a melee-style impact sound at the point where the garbage struck a wall, floor or prop
void PlayWallHit(const float pos[3])
{
	char sound[PLATFORM_MAX_PATH];
	strcopy(sound, sizeof(sound), g_sWallHitSounds[GetRandomInt(0, sizeof(g_sWallHitSounds) - 1)]);
	EmitSoundToAll(sound, SOUND_FROM_WORLD, SNDCHAN_AUTO, SNDLEVEL_NORMAL, SND_NOFLAGS,
		SNDVOL_NORMAL, SNDPITCH_NORMAL, -1, pos);
}

// Moves each garbage prop with gravity and checks its path for a hit
public void OnGameFrame()
{
	if (g_iProjCount <= 0)
	{
		return;
	}

	float dt = GetGameFrameTime();
	if (dt <= 0.0)
	{
		return;
	}

	float gravity = g_cvGravity.FloatValue;
	float now = GetGameTime();

	for (int ent = 1; ent <= MAX_EDICT_SLOTS; ent++)
	{
		if (!g_bProj[ent])
		{
			continue;
		}

		if (EntRefToEntIndex(g_iProjRef[ent]) != ent || now >= g_flProjDie[ent])
		{
			RemoveGarbage(ent);
			continue;
		}

		float prev[3];
		float next[3];
		g_flProjVel[ent][2] -= gravity * dt;
		for (int i = 0; i < 3; i++)
		{
			prev[i] = g_flProjPos[ent][i];
			next[i] = prev[i] + g_flProjVel[ent][i] * dt;
		}

		Handle tr = TR_TraceRayFilterEx(prev, next, MASK_SHOT, RayType_EndPoint, TraceFilter_Garbage, ent);
		bool hit = TR_DidHit(tr);
		int hitEnt = TR_GetEntityIndex(tr);

		float hitPos[3];
		if (hit)
		{
			// Read this before the trace handle is deleted
			TR_GetEndPosition(hitPos, tr);
		}
		delete tr;

		if (hit)
		{
			if (IsSurvivor(hitEnt))
			{
				int attacker = EntRefToEntIndex(g_iProjOwner[ent]);
				if (attacker == INVALID_ENT_REFERENCE)
				{
					attacker = 0;
				}
				SDKHooks_TakeDamage(hitEnt, ent, attacker, g_cvDamage.FloatValue, DMG_GENERIC);

				// Garbage connected with a survivor: play the hit sound
				PlayShove(hitEnt);
			}
			else
			{
				// Missed the survivor and hit a wall, floor, ceiling or prop
				PlayWallHit(hitPos);
			}

			// Wall, floor, ceiling, prop or survivor: the garbage vanishes
			RemoveGarbage(ent);
			continue;
		}

		for (int i = 0; i < 3; i++)
		{
			g_flProjPos[ent][i] = next[i];
		}

		g_flProjAng[ent][0] += 540.0 * dt;
		g_flProjAng[ent][1] += 360.0 * dt;
		TeleportEntity(ent, next, g_flProjAng[ent], NULL_VECTOR);
	}
}

// Garbage passes through infected and ignores other garbage
public bool TraceFilter_Garbage(int entity, int mask, any data)
{
	int self = data;
	if (entity == self)
	{
		return false;
	}

	if (entity > 0 && entity <= MAX_EDICT_SLOTS && g_bProj[entity])
	{
		return false;
	}

	if (entity > MaxClients)
	{
		char cls[32];
		GetEntityClassname(entity, cls, sizeof(cls));
		if (StrEqual(cls, "infected"))
		{
			return false;
		}
	}

	return true;
}

bool IsSurvivor(int client)
{
	return client >= 1 && client <= MaxClients && IsClientInGame(client)
		&& GetClientTeam(client) == 2 && IsPlayerAlive(client);
}
