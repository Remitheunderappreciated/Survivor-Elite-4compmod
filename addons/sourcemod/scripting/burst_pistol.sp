#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>

#define PLUGIN_VERSION "1.6.0"

// Shots per burst (single pistol)
#define BURST_SHOTS 3
// Seconds between shots inside a burst (raise to 0.12-0.15 if shots look missing)
#define BURST_INTERVAL 0.075
// Seconds between the end of one burst and the start of the next
#define BURST_COOLDOWN 0.40
// Dual pistol speed: 0.65 = 35% slower than the game's own rate
#define DUAL_SPEED_MULT 0.65
// Sound used for extra shots (shot 1 of a burst uses the game's own sound)
#define BURST_SOUND "weapons/pistol/gunfire/pistol_fire.wav"
// Bullet hole decal for extra shots. This path is a guess: confirm it exists in your game files.
#define BURST_DECAL "decals/concrete/shot1"

public Plugin myinfo =
{
    name        = "L4D2 Single Pistol Burst",
    author      = "Workik",
    description = "Single pistol fires 3-round bursts; dual pistols auto-fire while fire is held",
    version     = PLUGIN_VERSION,
    url         = ""
};

int   g_iWeapon[MAXPLAYERS + 1];     // pistol entity we are tracking
int   g_iLastClip[MAXPLAYERS + 1];   // clip size on the previous tick
int   g_iBurstLeft[MAXPLAYERS + 1];  // shots still to fire in the current burst
float g_flNextShot[MAXPLAYERS + 1];  // earliest game time we may inject the next shot
bool  g_bInjected[MAXPLAYERS + 1];   // we added IN_ATTACK last tick (must release it now)
int   g_iDecalIndex;                 // precached index of BURST_DECAL

public void OnMapStart()
{
    PrecacheSound(BURST_SOUND, true);
    g_iDecalIndex = PrecacheDecal(BURST_DECAL, true);
}

public void OnClientPutInServer(int client)
{
    ResetState(client);
}

void ResetState(int client)
{
    g_iWeapon[client]    = -1;
    g_iLastClip[client]  = 0;
    g_iBurstLeft[client] = 0;
    g_flNextShot[client] = 0.0;
    g_bInjected[client]  = false;
}

// True if the entity is a weapon_pistol (single or dual)
bool IsPistolEntity(int entity)
{
    if (entity <= MaxClients || !IsValidEntity(entity))
        return false;

    char classname[32];
    GetEntityClassname(entity, classname, sizeof(classname));
    return StrEqual(classname, "weapon_pistol");
}

// Ignore the shooter when tracing so the trace starts from outside them
public bool TraceFilter_NotSelf(int entity, int mask, any data)
{
    return entity != view_as<int>(data);
}

// Play the sound, muzzle flash and bullet hole for one extra shot
void ShowShotEffects(int client, int weapon)
{
    EmitSoundToAll(BURST_SOUND, weapon, SNDCHAN_WEAPON, SNDLEVEL_NORMAL);

    float eye[3], ang[3], fwd[3], end[3];
    GetClientEyePosition(client, eye);
    GetClientEyeAngles(client, ang);
    GetAngleVectors(ang, fwd, NULL_VECTOR, NULL_VECTOR);

    // Muzzle flash at the eye position (a world effect, so it may not match the first-person flash)
    TE_SetupMuzzleFlash(eye, ang, 1.0, 0);
    TE_SendToAll();

    // Trace the shot and place a decal where it lands on the world
    ScaleVector(fwd, 8192.0);
    AddVectors(eye, fwd, end);

    TR_TraceRayFilter(eye, end, MASK_SHOT, RayType_EndPoint, TraceFilter_NotSelf, client);
    if (TR_DidHit() && TR_GetEntityIndex() == 0)   // 0 = the world, not a prop or player
    {
        float hit[3];
        TR_GetEndPosition(hit);

        TE_Start("World Decal");
        TE_WriteVector("m_vecOrigin", hit);
        TE_WriteNum("m_nIndex", g_iDecalIndex);
        TE_SendToAll();
    }
}

// Dual pistols: while fire is held, press and release on alternating ticks.
// The game's fire gap is stretched by DUAL_SPEED_MULT so the rate is slower.
void HandleDualPistol(int client, int weapon, int &buttons, bool wantsFire)
{
    float now = GetGameTime();

    if (g_iWeapon[client] != weapon)
    {
        ResetState(client);
        g_iWeapon[client]   = weapon;
        g_iLastClip[client] = GetEntProp(weapon, Prop_Send, "m_iClip1");
    }

    int clip = GetEntProp(weapon, Prop_Send, "m_iClip1");

    // A shot was fired since the last tick: slow the wait and add effects
    if (clip < g_iLastClip[client])
    {
        float gameGap = GetEntPropFloat(weapon, Prop_Send, "m_flNextPrimaryAttack") - now;
        if (gameGap > 0.0)
            SetEntPropFloat(weapon, Prop_Send, "m_flNextPrimaryAttack", now + gameGap / DUAL_SPEED_MULT);

        ShowShotEffects(client, weapon);
    }
    g_iLastClip[client] = clip;

    // Release a press we added last tick, so the next shot is a fresh press
    if (g_bInjected[client])
    {
        buttons &= ~IN_ATTACK;
        g_bInjected[client] = false;
        return;
    }

    if (!wantsFire)
        return;

    // Out of ammo: don't press
    if (clip <= 0)
        return;

    // Press fire as soon as the (slowed) next shot is allowed
    if (now >= GetEntPropFloat(weapon, Prop_Send, "m_flNextPrimaryAttack"))
    {
        buttons |= IN_ATTACK;
        g_bInjected[client] = true;
    }
}

public Action OnPlayerRunCmd(int client, int &buttons, int &impulse, float vel[3], float angles[3],
                             int &weapon, int &subtype, int &cmdnum, int &tickcount, int &seed, int mouse[2])
{
    if (!IsClientInGame(client) || !IsPlayerAlive(client))
    {
        ResetState(client);
        return Plugin_Continue;
    }

    int active = GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon");

    if (!IsPistolEntity(active))
    {
        ResetState(client);
        return Plugin_Continue;
    }

    // Did the player hold fire this tick? Read before we change buttons.
    bool wantsFire = (buttons & IN_ATTACK) != 0;

    // Two pistols held: auto-fire while fire is held, at the slowed rate
    if (GetEntProp(active, Prop_Send, "m_hasDualWeapons") != 0)
    {
        HandleDualPistol(client, active, buttons, wantsFire);
        return Plugin_Continue;
    }

    float now  = GetGameTime();
    int   clip = GetEntProp(active, Prop_Send, "m_iClip1");

    // Newly equipped pistol: start fresh
    if (g_iWeapon[client] != active)
    {
        ResetState(client);
        g_iWeapon[client]   = active;
        g_iLastClip[client] = clip;
    }

    // A shot was fired since the last tick
    if (clip < g_iLastClip[client])
    {
        if (g_iBurstLeft[client] == 0)
            g_iBurstLeft[client] = BURST_SHOTS;   // this shot starts a new burst

        g_iBurstLeft[client]--;

        // Shot number within the burst: 1, 2 or 3
        int shotNumber = BURST_SHOTS - g_iBurstLeft[client];

        // The game plays its own sound and effects for shot 1, so add them for shots 2 and 3
        if (shotNumber >= 2)
            ShowShotEffects(client, active);

        float gap = (g_iBurstLeft[client] > 0) ? BURST_INTERVAL : BURST_COOLDOWN;
        g_flNextShot[client] = now + gap;
        SetEntPropFloat(active, Prop_Send, "m_flNextPrimaryAttack", now + gap);
    }
    g_iLastClip[client] = clip;

    // Inside a burst, the plugin controls fire: ignore the player's attack input
    if (g_iBurstLeft[client] > 0)
        buttons &= ~IN_ATTACK;

    if (clip <= 0)
    {
        // Out of ammo: drop any burst and release our injected input
        g_iBurstLeft[client] = 0;
        g_bInjected[client]  = false;
        return Plugin_Continue;
    }

    if (g_bInjected[client])
    {
        // Release the injected press so the next shot is a fresh press
        buttons &= ~IN_ATTACK;
        g_bInjected[client] = false;
    }
    else if (now >= g_flNextShot[client])
    {
        // Fire the next shot of a burst in progress, or start a new burst
        // while the player keeps holding fire
        if (g_iBurstLeft[client] > 0 || wantsFire)
        {
            buttons |= IN_ATTACK;
            g_bInjected[client] = true;
        }
    }

    return Plugin_Continue;
}
