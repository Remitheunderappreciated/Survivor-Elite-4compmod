/*
 * L4D2 - Tactical Shotgun (weapon_autoshotgun) as a flamethrower
 *
 * Behaviour ported from Rectus' VScript flamethrower (MIT licensed).
 * The weapon keeps its own autoshotgun models. Flames are a particle, the
 * shotgun's pellets and reload are suppressed, and fire damage is applied
 * with traces in a cone in front of the player.
 *
 * Controls while holding the weapon:
 *   - Hold attack (primary fire): flame, uses fuel
 *   - Reload key: does nothing (the shotgun reload is blocked, and the flamethrower never refuels)
 *   - Fire is ignored while stumbled, bumped, punched, pinned or incapacitated
 *   - A hint shows the remaining fuel while the flamethrower is held
 *   - Fuel refills only on respawn
 *
 * Test command (root admins only):
 *   - sm_flame_sndtest: plays the start cue and the loop file to you directly
 */

#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION     "1.8.10"
#define WEAPON_CLASS       "weapon_autoshotgun"
#define FLAME_PARTICLE     "fire_jet_01"
#define FLAME_START_SOUND  "Fire.Plasma"                       // soundscript name from game_sounds.txt (one-shot start cue)
#define FLAME_LOOP_WAV     "ambient/fire/fire_big_loop1.wav"   // loop file from game_sounds.txt
#define FLAME_LOOP_REPEAT  1.0                                 // seconds between loop re-emits while firing (set to the loop file's length)
#define FUEL_HINT_REPEAT   0.5                                 // seconds between fuel hint refreshes
#define MAX_TRACKED_EDICTS 2048
#define AUTOSHOTGUN_CLIP   9

#define FT_IN_ATTACK (1 << 0)
#define FT_IN_RELOAD (1 << 13)

// Cone of rays, relative to the eye angles (pitch, yaw), same spread as the original.
float g_rayPitch[5] = { 0.0, 10.0, -5.0, 0.0, 0.0 };
float g_rayYaw[5]   = { 0.0, 0.0, 0.0, -10.0, 10.0 };

ConVar g_cvDps;
ConVar g_cvRange;
ConVar g_cvFuelDrain;
ConVar g_cvFuelMax;
ConVar g_cvLowFuel;
ConVar g_cvMuteShot;     // Block all autoshotgun sounds on the server
ConVar g_cvDebugSounds;  // Log sample paths from autoshotgun sources
ConVar g_cvStunTime;     // Seconds the flamethrower stays locked after a bump or punch
ConVar g_cvFFDamage;     // Damage to a survivor per flame hit
ConVar g_cvFFInterval;   // Minimum seconds between flame hits on the same survivor

float g_fuel[MAXPLAYERS + 1];
bool  g_lowFuelWarned[MAXPLAYERS + 1];
bool  g_firing[MAXPLAYERS + 1];
int   g_flameEnt[MAXPLAYERS + 1];
float g_nextLoop[MAXPLAYERS + 1];      // next time to re-emit the flame loop
float g_nextFuelHint[MAXPLAYERS + 1];  // next time to refresh the fuel hint
float g_stunUntil[MAXPLAYERS + 1];
float g_ffNextHit[MAXPLAYERS + 1];

int   g_hitStamp[MAX_TRACKED_EDICTS];
int   g_stamp;

public Plugin myinfo =
{
	name        = "L4D2 Autoshotgun Flamethrower",
	author      = "Workik",
	description = "Turns weapon_autoshotgun into a flamethrower",
	version     = PLUGIN_VERSION,
	url         = ""
};

public void OnPluginStart()
{
	g_cvDps       = CreateConVar("sm_flame_dps", "120.0", "Fire damage per second to each target.", FCVAR_NOTIFY, true, 0.0);
	g_cvRange     = CreateConVar("sm_flame_range", "200.0", "How far the flames reach, in units.", FCVAR_NOTIFY, true, 1.0);
	g_cvFuelDrain = CreateConVar("sm_flame_fuel_drain", "18.0", "Fuel used per second while firing.", FCVAR_NOTIFY, true, 0.0);
	g_cvFuelMax   = CreateConVar("sm_flame_fuel_max", "100.0", "Maximum fuel.", FCVAR_NOTIFY, true, 1.0);
	g_cvLowFuel   = CreateConVar("sm_flame_low_fuel", "20.0", "Fuel level that triggers the low-fuel warning in the fuel hint.", FCVAR_NOTIFY, true, 0.0);
	g_cvMuteShot    = CreateConVar("sm_flame_mute_shot", "1", "Block all weapon_autoshotgun sounds on the server.", FCVAR_NOTIFY, true, 0.0, true, 1.0);
	g_cvDebugSounds = CreateConVar("sm_flame_debug_sounds", "0", "Log sound sample paths from autoshotgun sources, to find the right match.", 0, true, 0.0, true, 1.0);
	g_cvStunTime    = CreateConVar("sm_flame_stun_time", "1.5", "Seconds the flamethrower stays locked after a charger bump or tank punch.", FCVAR_NOTIFY, true, 0.0);
	g_cvFFDamage    = CreateConVar("sm_flame_ff_damage", "1.0", "Damage the flamethrower deals to a survivor per hit.", FCVAR_NOTIFY, true, 0.0);
	g_cvFFInterval  = CreateConVar("sm_flame_ff_interval", "0.25", "Minimum seconds between flame hits on the same survivor. 0 hits every tick.", FCVAR_NOTIFY, true, 0.0);

	AddNormalSoundHook(NormalSHook);

	HookEvent("player_spawn", Event_PlayerSpawn);
	HookEvent("player_death", Event_PlayerDeath);
	HookEvent("charger_impact", Event_ChargerImpact);
	HookEvent("player_hurt", Event_PlayerHurt);

	RegAdminCmd("sm_flame_sndtest", Cmd_FlameSoundTest, ADMFLAG_ROOT, "Play the flamethrower sounds to yourself");

	AutoExecConfig(true, "l4d2_autoshotgun_flamethrower");
}

public void OnMapStart()
{
	// Start cue is a soundscript name; the loop is a raw file path.
	PrecacheScriptSound(FLAME_START_SOUND);
	PrecacheSound(FLAME_LOOP_WAV, true);

	// Entities are removed on map change, so just forget the old indexes.
	for (int i = 1; i <= MaxClients; i++)
	{
		g_firing[i] = false;
		g_flameEnt[i] = 0;
		g_nextLoop[i] = 0.0;
		g_nextFuelHint[i] = 0.0;
		g_stunUntil[i] = 0.0;
		g_ffNextHit[i] = 0.0;
	}
}

public void OnClientPutInServer(int client)
{
	ResetFuel(client);
	g_stunUntil[client] = 0.0;
	g_ffNextHit[client] = 0.0;
}

public void OnClientDisconnect(int client)
{
	StopFlame(client);
}

public void OnPluginEnd()
{
	RemoveNormalSoundHook(NormalSHook);

	for (int i = 1; i <= MaxClients; i++)
	{
		StopFlame(i);
	}
}

// Plays the start cue and the loop file directly to the caller, to test the sound files alone.
public Action Cmd_FlameSoundTest(int client, int args)
{
	if (client <= 0 || !IsClientInGame(client))
	{
		return Plugin_Handled;
	}

	PrecacheSound(FLAME_LOOP_WAV, true);
	EmitSoundToClient(client, FLAME_START_SOUND, client, SNDCHAN_VOICE);
	EmitSoundToClient(client, FLAME_LOOP_WAV, client, SNDCHAN_STATIC);
	ReplyToCommand(client, "[Flame] Played start cue and loop file.");
	return Plugin_Handled;
}

public void Event_PlayerSpawn(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client > 0)
	{
		ResetFuel(client);
		g_stunUntil[client] = 0.0;
	}
}

public void Event_PlayerDeath(Event event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(event.GetInt("userid"));
	if (client > 0)
	{
		StopFlame(client);
		g_stunUntil[client] = 0.0;
	}
}

// A charger bump staggers the survivor.
public void Event_ChargerImpact(Event event, const char[] name, bool dontBroadcast)
{
	LockFlame(GetClientOfUserId(event.GetInt("victim")));
}

// A tank punch or rock hit staggers the survivor.
public void Event_PlayerHurt(Event event, const char[] name, bool dontBroadcast)
{
	char weapon[32];
	event.GetString("weapon", weapon, sizeof(weapon));

	if (StrEqual(weapon, "tank_claw") || StrEqual(weapon, "tank_rock"))
	{
		LockFlame(GetClientOfUserId(event.GetInt("userid")));
	}
}

static void LockFlame(int client)
{
	if (client > 0 && client <= MaxClients && IsClientInGame(client) && GetClientTeam(client) == 2)
	{
		g_stunUntil[client] = GetGameTime() + g_cvStunTime.FloatValue;
	}
}

// True while the survivor is stumbled, pinned or incapacitated.
static bool IsRestrained(int client)
{
	if (GetGameTime() < g_stunUntil[client])
	{
		return true;
	}

	if (IsPinnedBy(client, "m_pounceAttacker")
		|| IsPinnedBy(client, "m_tongueOwner")
		|| IsPinnedBy(client, "m_jockeyAttacker")
		|| IsPinnedBy(client, "m_pummelAttacker")
		|| IsPinnedBy(client, "m_carryAttacker"))
	{
		return true;
	}

	if (HasEntProp(client, Prop_Send, "m_isIncapacitated") && GetEntProp(client, Prop_Send, "m_isIncapacitated") != 0)
	{
		return true;
	}

	if (HasEntProp(client, Prop_Send, "m_isHangingFromLedge") && GetEntProp(client, Prop_Send, "m_isHangingFromLedge") != 0)
	{
		return true;
	}

	return false;
}

// Special infected hold a survivor through an entity netprop that holds the attacker's index.
static bool IsPinnedBy(int client, const char[] prop)
{
	if (!HasEntProp(client, Prop_Send, prop))
	{
		return false;
	}
	return GetEntPropEnt(client, Prop_Send, prop) > 0;
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3], int &weapon, int &subtype, int &cmdnum, int &tickcount, int &seed, int mouse[2])
{
	if (!IsHoldingFlamethrower(client))
	{
		if (g_firing[client])
		{
			StopFlame(client);
		}
		return Plugin_Continue;
	}

	int oldButtons = buttons;

	// A stumbled, bumped, punched or pinned survivor can't fire.
	bool restrained = IsRestrained(client);
	bool wantsFire = !restrained && (buttons & FT_IN_ATTACK) != 0;

	// Keep the shotgun from firing or reloading on the client too (see BlockShotgunFire).
	BlockShotgunFire(GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon"));

	// Stop the shotgun's pellets and its reload animation. The reload key does nothing else.
	buttons &= ~(FT_IN_ATTACK | FT_IN_RELOAD);

	if (wantsFire && g_fuel[client] > 0.0)
	{
		if (!g_firing[client])
		{
			StartFlame(client);
		}

		float dt = GetTickInterval();
		UpdateFlamePosition(client);

		// Re-emit the loop on a timer. Stop the previous copy first, so only one copy plays at a time.
		if (GetGameTime() >= g_nextLoop[client])
		{
			StopSound(client, SNDCHAN_STATIC, FLAME_LOOP_WAV);
			EmitSoundToAll(FLAME_LOOP_WAV, client, SNDCHAN_STATIC);
			g_nextLoop[client] = GetGameTime() + FLAME_LOOP_REPEAT;
		}

		DamageFlames(client, dt);

		g_fuel[client] -= g_cvFuelDrain.FloatValue * dt;

		if (g_fuel[client] <= 0.0)
		{
			g_fuel[client] = 0.0;
			StopFlame(client);
		}
		else if (!g_lowFuelWarned[client] && g_fuel[client] < g_cvLowFuel.FloatValue)
		{
			g_lowFuelWarned[client] = true;
		}
	}
	else if (g_firing[client])
	{
		// Covers the restrained case and releasing fire: the flame stops as soon as fire isn't held.
		StopFlame(client);
	}

	// Show the remaining fuel while the flamethrower is held.
	ShowFuelHint(client);

	if (buttons != oldButtons)
	{
		return Plugin_Changed;
	}
	return Plugin_Continue;
}

// Refreshes the fuel hint a few times a second, since hint text fades on its own.
static void ShowFuelHint(int client)
{
	float now = GetGameTime();
	if (now < g_nextFuelHint[client])
	{
		return;
	}
	g_nextFuelHint[client] = now + FUEL_HINT_REPEAT;

	float max = g_cvFuelMax.FloatValue;
	int percent = RoundToFloor(g_fuel[client] / max * 100.0);

	if (g_fuel[client] <= 0.0)
	{
		PrintHintText(client, "Flamethrower fuel: EMPTY");
	}
	else if (g_fuel[client] < g_cvLowFuel.FloatValue)
	{
		PrintHintText(client, "Flamethrower fuel: %d%% - LOW", percent);
	}
	else
	{
		PrintHintText(client, "Flamethrower fuel: %d%%", percent);
	}
}

// The client predicts the shotgun's shot from its own weapon timers, so stripping
// buttons on the server doesn't stop the shot sound. Pushing the next primary attack
// ahead and keeping the clip full means the client never predicts a shot or reload.
// The secondary timer is left alone, because shove uses it.
static void BlockShotgunFire(int wep)
{
	if (wep <= MaxClients || !IsValidEntity(wep))
	{
		return;
	}

	float until = GetGameTime() + 0.5;
	SetEntPropFloat(wep, Prop_Send, "m_flNextPrimaryAttack", until);
	SetEntProp(wep, Prop_Send, "m_iClip1", AUTOSHOTGUN_CLIP);
}

// Sound hook: blocks every sound emitted by a weapon_autoshotgun entity (server copy only).
// Player-emitted flame sounds are not affected.
public Action NormalSHook(int clients[MAXPLAYERS], int &numClients, char sample[PLATFORM_MAX_PATH], int &entity, int &channel, float &volume, int &level, int &pitch, int &flags, char entry[PLATFORM_MAX_PATH], int &seed)
{
	if (!g_cvMuteShot.BoolValue && !g_cvDebugSounds.BoolValue)
	{
		return Plugin_Continue;
	}

	if (!IsAutoShotgunSource(entity))
	{
		return Plugin_Continue;
	}

	if (g_cvDebugSounds.BoolValue)
	{
		LogMessage("autoshotgun sound sample: %s (entry: %s)", sample, entry);
	}

	if (g_cvMuteShot.BoolValue)
	{
		return Plugin_Stop;
	}

	return Plugin_Continue;
}

// True only for sounds emitted by a weapon_autoshotgun entity.
static bool IsAutoShotgunSource(int entity)
{
	if (entity <= MaxClients || !IsValidEntity(entity))
	{
		return false;
	}

	char cls[64];
	GetEntityClassname(entity, cls, sizeof(cls));
	return StrEqual(cls, WEAPON_CLASS);
}

static bool IsHoldingFlamethrower(int client)
{
	if (!IsClientInGame(client) || !IsPlayerAlive(client))
	{
		return false;
	}

	int wep = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");
	if (wep <= MaxClients || !IsValidEntity(wep))
	{
		return false;
	}

	char cls[64];
	GetEntityClassname(wep, cls, sizeof(cls));
	return StrEqual(cls, WEAPON_CLASS);
}

static void ResetFuel(int client)
{
	g_fuel[client] = g_cvFuelMax.FloatValue;
	g_lowFuelWarned[client] = false;
}

static void StartFlame(int client)
{
	g_firing[client] = true;

	int ent = CreateEntityByName("info_particle_system");
	if (ent != -1)
	{
		DispatchKeyValue(ent, "effect_name", FLAME_PARTICLE);
		DispatchKeyValue(ent, "start_active", "0");
		DispatchSpawn(ent);
		ActivateEntity(ent);

		g_flameEnt[client] = ent;
		UpdateFlamePosition(client);
		AcceptEntityInput(ent, "Start");
	}

	// One-shot start cue from the soundscript.
	EmitSoundToAll(FLAME_START_SOUND, client, SNDCHAN_VOICE);
	LogMessage("[Flame] start cue emitted for client %d", client);

	// The loop is emitted from OnPlayerRunCmd on a timer, starting on the next firing tick.
	g_nextLoop[client] = 0.0;
}

// Stops the loop and the particle. Runs whenever fire is released, the fuel runs out,
// the survivor is restrained, the weapon is switched, or the player dies or disconnects.
static void StopFlame(int client)
{
	bool wasFiring = g_firing[client];
	g_firing[client] = false;
	g_nextLoop[client] = 0.0;

	if (client > 0 && client <= MaxClients && IsClientInGame(client))
	{
		// Send an explicit stop for the loop file, using the same entity, channel and level as the emit.
		EmitSoundToAll(FLAME_LOOP_WAV, client, SNDCHAN_STATIC, SNDLEVEL_NORMAL, SND_STOP);

		// Also stop it on the other channels, in case the emit landed on one of them.
		StopSound(client, SNDCHAN_STATIC, FLAME_LOOP_WAV);
		StopSound(client, SNDCHAN_AUTO, FLAME_LOOP_WAV);

		if (wasFiring)
		{
			LogMessage("[Flame] loop stop sent for client %d (SND_STOP + StopSound)", client);
		}
	}

	int ent = g_flameEnt[client];
	if (ent > 0 && IsValidEntity(ent))
	{
		AcceptEntityInput(ent, "Stop");
		AcceptEntityInput(ent, "Kill");
	}
	g_flameEnt[client] = 0;
}

// Moves the flame particle to the nozzle, in front of and below the eyes.
static void UpdateFlamePosition(int client)
{
	int ent = g_flameEnt[client];
	if (ent <= 0 || !IsValidEntity(ent))
	{
		return;
	}

	float eye[3], ang[3], fwd[3], right[3], up[3], muzzle[3];
	GetClientEyePosition(client, eye);
	GetClientEyeAngles(client, ang);
	GetAngleVectors(ang, fwd, right, up);

	for (int i = 0; i < 3; i++)
	{
		muzzle[i] = eye[i] + fwd[i] * 40.0 + right[i] * 8.0 - up[i] * 13.0;
	}

	TeleportEntity(ent, muzzle, ang, NULL_VECTOR);
}

// Traces the flame cone and burns every infected, witch or enemy hit this tick.
// Survivors take a flat amount per hit, limited by sm_flame_ff_interval.
static void DamageFlames(int client, float dt)
{
	float eye[3], ang[3];
	GetClientEyePosition(client, eye);
	GetClientEyeAngles(client, ang);

	float range = g_cvRange.FloatValue;
	float damage = g_cvDps.FloatValue * dt;
	float now = GetGameTime();

	g_stamp++; // Used so each target is only damaged once per tick.

	for (int i = 0; i < sizeof(g_rayPitch); i++)
	{
		float rayAng[3], dir[3], end[3];
		rayAng[0] = ang[0] + g_rayPitch[i];
		rayAng[1] = ang[1] + g_rayYaw[i];
		rayAng[2] = 0.0;

		GetAngleVectors(rayAng, dir, NULL_VECTOR, NULL_VECTOR);
		for (int j = 0; j < 3; j++)
		{
			end[j] = eye[j] + dir[j] * range;
		}

		TR_TraceRayFilter(eye, end, MASK_SHOT, RayType_EndPoint, TraceFilterSkipClient, client);
		if (!TR_DidHit())
		{
			continue;
		}

		int hit = TR_GetEntityIndex();
		if (hit <= 0 || hit >= MAX_TRACKED_EDICTS)
		{
			continue;
		}
		if (g_hitStamp[hit] == g_stamp)
		{
			continue;
		}
		g_hitStamp[hit] = g_stamp;

		float dmg = 0.0;
		if (hit <= MaxClients)
		{
			if (!IsClientInGame(hit) || !IsPlayerAlive(hit))
			{
				continue;
			}

			int team = GetClientTeam(hit);
			if (team == 3) // Infected player
			{
				dmg = damage;
			}
			else if (team == 2) // Survivor: flat friendly-fire damage per hit
			{
				if (now < g_ffNextHit[hit])
				{
					continue;
				}
				g_ffNextHit[hit] = now + g_cvFFInterval.FloatValue;
				dmg = g_cvFFDamage.FloatValue;
			}
			else
			{
				continue;
			}
		}
		else
		{
			char cls[32];
			GetEntityClassname(hit, cls, sizeof(cls));
			if (!StrEqual(cls, "infected") && !StrEqual(cls, "witch"))
			{
				continue;
			}
			dmg = damage;
		}

		SDKHooks_TakeDamage(hit, client, client, dmg, DMG_BURN);
	}
}

public bool TraceFilterSkipClient(int entity, int contentsMask, any data)
{
	return entity != data;
}
