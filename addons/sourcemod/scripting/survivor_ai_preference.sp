// survivor_grab.sp
// Makes L4D2 and L4D1 survivor bots grab weapons from their per-character preference list,
// switch their weapons for combat (melee, SMG, shotgun, magnum, sniper), and spawn with
// a starting loadout in versus.
// Later entries in a list are higher priority. A bot goes for a nearby weapon
// only if it is later on the list than the weapon it holds in the same slot.
// Secondaries are checked first. An empty slot takes the first listed weapon
// for that slot before any other. Bots cannot pick up guns that are not on their list.
// Each bot takes at most one weapon from each map spawner. When a bot swaps weapons,
// the one it gives up is deleted, so it can't be picked back up.
// Melee: Coach, Ellis, Louis and Bill can take any melee weapon (their own melee
// entries come first, then the melee:* wildcard). Once a bot holds one melee, it
// refuses every other melee. Zoey, Francis, Nick and Rochelle refuse all melee.
// Walking away after a pickup is off by default (sm_botgrab_walk 0). When it is on,
// a bot walks away only after it holds a listed weapon in both buckets, or after
// PAIR_TIME passes with no second weapon found (needs Left4DHooks).
// Combat switching (Timer_Combat, every COMBAT_INTERVAL seconds):
//   Any bot holding a melee: melee when 5+ common or a special within 50 units.
//   Zoey, Rochelle: sniper (bucket 0) when a teammate is pinned; SMG (bucket 1) when
//     15+ common within 500 units, back to bucket 0 below 3 common.
//   Francis: shotgun (bucket 0) when 10+ common or a special within 350 units;
//     magnum (bucket 1) when a special is 350 to MAGNUM_MAX units away.
//   Otherwise the weapon goes back to bucket 0 when a mode ends.
// Starting gear (versus only, on every round_start): each survivor bot gets the two
// items for its character from g_sStart, after START_DELAY seconds. "w_<name>" is a melee.
// Every grab attempt starts a short cooldown on its target. A failed equip extends it.
// The game's own AI item choice is filtered through L4D2_OnFindScavengeItem, using the
// same rules as the pickup hook. A blocked item is cleared from the AI's choice, so the
// AI doesn't keep retrying it.
// The character is found from the survivor's model, not m_survivorCharacter, because
// L4D1 and L4D2 characters share the same m_survivorCharacter numbers.
// Melee weapons are matched by model or script name (knife, tonfa, golfclub, frying_pan),
// because every melee shows as weapon_melee. Melee map spawners (weapon_melee_spawn) are
// searched too, and the script name and model are copied onto the melee created from one.
// Dropped and newly taken weapons are forced visible (EF_NODRAW cleared).

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>
#include <left4dhooks>

#pragma semicolon 1
#pragma newdecls required

#define PLUGIN_VERSION   "2.6.1"
#define MAX_PREFS        8
#define NAME_LEN         32
#define MAX_ENTS         2048
#define MAX_COMMON       2048
#define SKIP_TIME        10.0      // base cooldown (seconds) after a failed equip; grows with each failure
#define FAIL_MAX         60.0      // longest cooldown (seconds) after repeated failures
#define GRAB_COOLDOWN    5.0       // cooldown (seconds) on every grab attempt, successful or not
#define PAIR_TIME        60.0      // seconds to look for the second bucket's weapon before walking away anyway
#define PENDING_RADIUS   2000.0    // search radius (units) for the second bucket's weapon
#define WALK_DIST        300.0     // how far a bot walks away from the spawn after a pickup (units)
#define WALK_TIME        6.0       // give up walking after this many seconds
#define WALK_ARRIVE      120.0     // considered arrived when this close to the destination (units)
#define REFUSE_LOG_GAP   3.0       // at most one refusal log line per bot every this many seconds
#define MELEE_PREFIX     "melee:"  // prefs starting with this match weapon_melee by model or script name
#define NO_PREF          -1        // rank for empty slots or unlisted weapons (worse than any index)
#define EF_NODRAW        32        // entity effect flag: entity is not drawn

// Starting gear
#define START_DELAY      2.0       // seconds after round_start before bots get their starting weapons
#define START_ITEMS      2         // items per character (primary and secondary)

// Combat settings
#define COMBAT_INTERVAL  0.5       // how often (seconds) combat weapon switching is checked
#define MELEE_NEAR       50.0      // radius (units) for the melee switch
#define MELEE_CROWD      5         // common needed within MELEE_NEAR to switch to melee
#define SMG_RADIUS       500.0     // radius (units) for the Zoey and Rochelle SMG rule
#define SMG_ON           15        // common within SMG_RADIUS to switch to the SMG
#define SMG_OFF          3         // below this many common within SMG_RADIUS, switch back
#define SHOT_RADIUS      350.0     // radius (units) for Francis's shotgun rule
#define SHOT_CROWD       10        // common within SHOT_RADIUS to switch to the shotgun
#define MAGNUM_MIN       350.0     // Francis switches to the magnum for a special beyond this (units)
#define MAGNUM_MAX       1500.0    // ...and within this range (units); a guess, change if needed

// Combat modes
#define M_NONE    0
#define M_MELEE   1
#define M_SMG     2
#define M_SNIPER  3
#define M_SHOTGUN 4
#define M_MAGNUM  5

// Preference list indexes. Each character has one list, whichever game it is from.
#define CH_NICK      0
#define CH_ROCHELLE  1
#define CH_COACH     2
#define CH_ELLIS     3
#define CH_BILL      4
#define CH_ZOEY      5
#define CH_FRANCIS   6
#define CH_LOUIS     7
#define NUM_CHARS    8

char  g_sPref[NUM_CHARS][MAX_PREFS][NAME_LEN];
int   g_iPrefCount[NUM_CHARS];
char  g_sStart[NUM_CHARS][START_ITEMS][NAME_LEN];  // starting items per character
float g_fNextGrab[MAXPLAYERS + 1];
float g_fNextReport;
float g_fNextRefuseLog[MAXPLAYERS + 1];  // throttles refusal log lines per bot

bool  g_bWalking[MAXPLAYERS + 1];        // bot is currently walking away after a pickup
float g_fWalkUntil[MAXPLAYERS + 1];      // give up the walk after this game time
float g_vWalkTo[MAXPLAYERS + 1][3];      // destination of the walk

bool  g_bPending[MAXPLAYERS + 1];        // bot took one weapon and is looking for the other bucket
float g_fPendingUntil[MAXPLAYERS + 1];   // walk away anyway after this game time
float g_vPendingFrom[MAXPLAYERS + 1][3]; // spawn the first weapon came from

int   g_iDroppedBy[MAX_ENTS + 1];        // client that dropped this entity (0 = nobody)
int   g_iUsedSpawnRef[MAXPLAYERS + 1][MAX_ENTS + 1];  // per bot: entity ref of each map spawner this bot already took from
float g_fSkipUntil[MAX_ENTS + 1];        // game time before which this entity is ignored
int   g_iFailCount[MAX_ENTS + 1];        // failed equip attempts on this entity

// Combat state
float g_vCommon[MAX_COMMON][3];          // positions of common infected this tick
int   g_iCommonCount;
float g_vSpecial[MAXPLAYERS + 1][3];     // positions of live special infected this tick
int   g_iSpecialCount;
bool  g_bPinned[MAXPLAYERS + 1];         // survivor is pinned by a special this tick
int   g_iCombatMode[MAXPLAYERS + 1];     // current combat mode of each bot

ConVar g_cvRadius;
ConVar g_cvInterval;
ConVar g_cvDebug;
ConVar g_cvWalk;    // 1 = bots walk away after a pickup, 0 = never walk away
bool   g_bReport;   // true on the 10-second report tick, so SearchPref can log rejections

public Plugin myinfo =
{
    name        = "Survivor Bot Weapon Preferences",
    author      = "Workik",
    description = "Survivor bots grab weapons from a per-character list, switch weapons in combat, and spawn with starting gear in versus",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    SetupPrefs();
    SetupStartGear();

    g_cvRadius   = CreateConVar("sm_botgrab_radius", "600.0",
                                "Max distance (units) a bot will look for a preferred weapon", FCVAR_NOTIFY, true, 0.0);
    g_cvInterval = CreateConVar("sm_botgrab_interval", "1.0",
                                "How often (seconds) bots check for preferred weapons", FCVAR_NOTIFY, true, 0.1);
    g_cvDebug    = CreateConVar("sm_botgrab_debug", "1",
                                "1 = print bot weapon decisions to the server console", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvWalk     = CreateConVar("sm_botgrab_walk", "0",
                                "1 = bots walk away from the spawn after a pickup, 0 = never walk away", FCVAR_NONE, true, 0.0, true, 1.0);

    AutoExecConfig(true, "survivor_grab");

    // Hook clients already in the game (plugin reloads mid-round)
    for (int i = 1; i <= MaxClients; i++)
    {
        if (IsClientInGame(i))
            SDKHook(i, SDKHook_WeaponCanUse, Hook_WeaponCanUse);
    }

    CreateTimer(g_cvInterval.FloatValue, Timer_BotGrab, _, TIMER_REPEAT);
    CreateTimer(COMBAT_INTERVAL, Timer_Combat, _, TIMER_REPEAT);

    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);

    Dbg("plugin loaded, version %s", PLUGIN_VERSION);
    Dbg("search radius is %.0f units (sm_botgrab_radius)", g_cvRadius.FloatValue);
}

public void OnClientPutInServer(int client)
{
    g_bWalking[client] = false;
    g_bPending[client] = false;
    g_fNextRefuseLog[client] = 0.0;
    g_iCombatMode[client] = M_NONE;
    SDKHook(client, SDKHook_WeaponCanUse, Hook_WeaponCanUse);
}

public void OnClientDisconnect(int client)
{
    g_bWalking[client] = false;
    g_bPending[client] = false;
    g_iCombatMode[client] = M_NONE;
}

public void OnEntityCreated(int entity, const char[] classname)
{
    // Entity indexes get reused, so clear old records
    if (entity >= 0 && entity <= MAX_ENTS)
    {
        g_iDroppedBy[entity] = 0;
        g_fSkipUntil[entity] = 0.0;
        g_iFailCount[entity] = 0;
    }
}

void Dbg(const char[] fmt, any ...)
{
    if (!g_cvDebug.BoolValue)
        return;

    char buf[256];
    VFormat(buf, sizeof(buf), fmt, 2);
    PrintToServer("[botgrab] %s", buf);
    LogMessage("%s", buf);
}

// Logs why a bot is refused a weapon, at most once per REFUSE_LOG_GAP seconds per bot.
void LogRefuse(int client, int weapon, const char[] why)
{
    if (!g_cvDebug.BoolValue)
        return;

    float now = GetGameTime();
    if (now < g_fNextRefuseLog[client])
        return;

    g_fNextRefuseLog[client] = now + REFUSE_LOG_GAP;

    char cls[NAME_LEN];
    char model[PLATFORM_MAX_PATH];
    char script[NAME_LEN];
    GetEntityClassname(weapon, cls, sizeof(cls));
    GetEntPropString(weapon, Prop_Data, "m_ModelName", model, sizeof(model));
    GetEntPropString(weapon, Prop_Data, "m_strMapSetScriptName", script, sizeof(script));
    Dbg("bot %N refuses %s #%d: %s (model='%s' script='%s')", client, cls, weapon, why, model, script);
}

void AddPref(int ch, const char[] name)
{
    strcopy(g_sPref[ch][g_iPrefCount[ch]], NAME_LEN, name);
    g_iPrefCount[ch]++;
}

void SetupPrefs()
{
    // Francis
    AddPref(CH_FRANCIS, "weapon_pistol_magnum");
    AddPref(CH_FRANCIS, "weapon_pumpshotgun");
    AddPref(CH_FRANCIS, "weapon_shotgun_chrome");
    AddPref(CH_FRANCIS, "weapon_rifle_ak47");

    // Bill (any melee, once)
    AddPref(CH_BILL, MELEE_PREFIX ... "knife");
    AddPref(CH_BILL, "weapon_smg_mp5");
    AddPref(CH_BILL, "weapon_rifle");
    AddPref(CH_BILL, "weapon_rifle_sg552");
    AddPref(CH_BILL, "weapon_sniper_military");
    AddPref(CH_BILL, "weapon_rifle_desert");
    AddPref(CH_BILL, MELEE_PREFIX ... "*");

    // Louis (any melee, once)
    AddPref(CH_LOUIS, MELEE_PREFIX ... "tonfa");
    AddPref(CH_LOUIS, "weapon_smg_mp5");
    AddPref(CH_LOUIS, "weapon_rifle");
    AddPref(CH_LOUIS, "weapon_rifle_sg552");
    AddPref(CH_LOUIS, MELEE_PREFIX ... "*");

    // Zoey (no melee on her list, so she refuses every melee weapon)
    AddPref(CH_ZOEY, "weapon_smg");
    AddPref(CH_ZOEY, "weapon_smg_silenced");
    AddPref(CH_ZOEY, "weapon_sniper_scout");
    AddPref(CH_ZOEY, "weapon_hunting_rifle");

    // Coach (any melee, once)
    AddPref(CH_COACH, MELEE_PREFIX ... "golfclub");
    AddPref(CH_COACH, "weapon_smg_mp5");
    AddPref(CH_COACH, "weapon_rifle_ak47");
    AddPref(CH_COACH, "weapon_rifle_desert");
    AddPref(CH_COACH, MELEE_PREFIX ... "*");

    // Rochelle
    AddPref(CH_ROCHELLE, "weapon_smg");
    AddPref(CH_ROCHELLE, "weapon_smg_silenced");
    AddPref(CH_ROCHELLE, "weapon_sniper_scout");
    AddPref(CH_ROCHELLE, "weapon_hunting_rifle");

    // Ellis (any melee, once)
    AddPref(CH_ELLIS, MELEE_PREFIX ... "frying_pan");
    AddPref(CH_ELLIS, "weapon_pumpshotgun");
    AddPref(CH_ELLIS, "weapon_shotgun_chrome");
    AddPref(CH_ELLIS, "weapon_rifle_ak47");
    AddPref(CH_ELLIS, MELEE_PREFIX ... "*");

    // Nick
    AddPref(CH_NICK, "weapon_pistol_magnum");
    AddPref(CH_NICK, "weapon_smg_mp5");
    AddPref(CH_NICK, "weapon_rifle");
    AddPref(CH_NICK, "weapon_rifle_sg552");
    AddPref(CH_NICK, "weapon_sniper_military");
}

// True if this character's list has at least one melee entry. Characters without one refuse all melee.
bool CharUsesMelee(int ch)
{
    for (int i = 0; i < g_iPrefCount[ch]; i++)
    {
        if (strncmp(g_sPref[ch][i], MELEE_PREFIX, sizeof(MELEE_PREFIX) - 1) == 0)
            return true;
    }
    return false;
}

// True if the client's secondary slot already holds a melee weapon.
bool HoldsMelee(int client)
{
    int ent = GetPlayerWeaponSlot(client, 1);
    if (ent == -1)
        return false;

    char cls[NAME_LEN];
    GetEntityClassname(ent, cls, sizeof(cls));
    return StrEqual(cls, "weapon_melee");
}

// Preference list index for a survivor, found from its model. L4D1 and L4D2 characters
// share m_survivorCharacter numbers, so the number can't tell Bill from Nick.
// Returns -1 for a model that isn't one of the eight survivors.
int GetCharIndex(int client)
{
    char model[PLATFORM_MAX_PATH];
    GetClientModel(client, model, sizeof(model));

    if (StrContains(model, "gambler") != -1)   return CH_NICK;
    if (StrContains(model, "producer") != -1)  return CH_ROCHELLE;
    if (StrContains(model, "coach") != -1)     return CH_COACH;
    if (StrContains(model, "mechanic") != -1)  return CH_ELLIS;
    if (StrContains(model, "namvet") != -1)    return CH_BILL;
    if (StrContains(model, "teenangst") != -1) return CH_ZOEY;
    if (StrContains(model, "biker") != -1)     return CH_FRANCIS;
    if (StrContains(model, "manager") != -1)   return CH_LOUIS;
    return -1;
}

// Class name of an entity with any "_spawn" suffix removed, e.g. weapon_smg_silenced_spawn -> weapon_smg_silenced
void BaseClassName(int ent, char[] out, int maxlen)
{
    char cls[NAME_LEN];
    GetEntityClassname(ent, cls, sizeof(cls));

    int p = StrContains(cls, "_spawn");
    if (p > 0)
        cls[p] = '\0';

    strcopy(out, maxlen, cls);
}

// Inventory slot for a weapon class: 1 = secondary bucket, 0 = primary bucket.
// smg and smg_silenced are bucket 1 on this server; mp5, scout and rifles are bucket 0.
// Change the list here if another weapon is in the wrong bucket.
int SlotForClass(const char[] cls)
{
    if (strncmp(cls, "weapon_pistol", 13) == 0)   return 1;
    if (strncmp(cls, "weapon_melee", 12) == 0)    return 1;
    if (StrEqual(cls, "weapon_smg"))              return 1;
    if (StrEqual(cls, "weapon_smg_silenced"))     return 1;
    if (StrEqual(cls, "weapon_smg_mp5"))          return 0;  // explicit: MP5 is always the primary bucket
    return 0;
}

// True for guns and melee weapons. Pills, kits, grenades and other items are never blocked.
bool IsGunOrMelee(const char[] cls)
{
    return strncmp(cls, "weapon_smg", 10) == 0
        || strncmp(cls, "weapon_rifle", 12) == 0
        || strncmp(cls, "weapon_shotgun", 14) == 0
        || strncmp(cls, "weapon_pumpshotgun", 18) == 0
        || strncmp(cls, "weapon_sniper", 13) == 0
        || strncmp(cls, "weapon_hunting_rifle", 20) == 0
        || strncmp(cls, "weapon_pistol", 13) == 0
        || strncmp(cls, "weapon_melee", 12) == 0
        || strncmp(cls, "weapon_chainsaw", 15) == 0
        || strncmp(cls, "weapon_grenade_launcher", 23) == 0;
}

// Clip size and reserve ammo for a weapon class. Values are L4D2 defaults from
// memory; adjust here if your server differs. Pistols have no reserve (0).
void GetWeaponAmmo(const char[] cls, int &clip, int &reserve)
{
    clip = 0;
    reserve = 0;

    if (StrEqual(cls, "weapon_pistol"))                 { clip = 15; }
    else if (StrEqual(cls, "weapon_pistol_magnum"))     { clip = 8;  }
    else if (StrEqual(cls, "weapon_smg") ||
             StrEqual(cls, "weapon_smg_silenced") ||
             StrEqual(cls, "weapon_smg_mp5"))           { clip = 50; reserve = 650; }
    else if (StrEqual(cls, "weapon_rifle") ||
             StrEqual(cls, "weapon_rifle_sg552"))       { clip = 50; reserve = 360; }
    else if (StrEqual(cls, "weapon_rifle_ak47"))        { clip = 40; reserve = 360; }
    else if (StrEqual(cls, "weapon_rifle_desert"))      { clip = 60; reserve = 360; }
    else if (StrEqual(cls, "weapon_pumpshotgun") ||
             StrEqual(cls, "weapon_shotgun_chrome"))    { clip = 8;  reserve = 56;  }
    else if (StrEqual(cls, "weapon_sniper_scout") ||
             StrEqual(cls, "weapon_hunting_rifle"))     { clip = 15; reserve = 150; }
    else if (StrEqual(cls, "weapon_sniper_military"))   { clip = 30; reserve = 180; }
}

// Fills the clip if it is empty and raises reserve ammo to the default, so a bot never holds an empty gun.
void FillAmmo(int client, int weapon, const char[] cls)
{
    int clip, reserve;
    GetWeaponAmmo(cls, clip, reserve);

    if (clip > 0 && GetEntProp(weapon, Prop_Send, "m_iClip1") <= 0)
        SetEntProp(weapon, Prop_Send, "m_iClip1", clip);

    int type = GetEntProp(weapon, Prop_Send, "m_iPrimaryAmmoType");
    if (reserve > 0 && type >= 0)
    {
        int cur = GetEntProp(client, Prop_Send, "m_iAmmo", _, type);
        if (cur < reserve)
            SetEntProp(client, Prop_Send, "m_iAmmo", reserve, _, type);
    }
}

// Clears the no-draw flag so a weapon is drawn. Used on weapons the bot takes,
// which can otherwise end up invisible.
void ShowWeapon(int ent)
{
    if (!IsValidEntity(ent))
        return;

    int fx = GetEntProp(ent, Prop_Send, "m_fEffects");
    if (fx & EF_NODRAW)
        SetEntProp(ent, Prop_Send, "m_fEffects", fx & ~EF_NODRAW);
}

// Slot a preference belongs to: 1 = secondary, 0 = primary.
int PrefSlot(const char[] pref)
{
    if (strncmp(pref, MELEE_PREFIX, sizeof(MELEE_PREFIX) - 1) == 0)
        return 1;
    return SlotForClass(pref);
}

// Slot a weapon entity goes in: 1 = secondary, 0 = primary.
int ClassSlot(int ent)
{
    char cls[NAME_LEN];
    BaseClassName(ent, cls, sizeof(cls));
    return SlotForClass(cls);
}

// Slot the client actually holds this weapon in, or -1 if it isn't held.
int FindHeldSlot(int client, int weapon)
{
    for (int s = 0; s < 5; s++)
    {
        if (GetPlayerWeaponSlot(client, s) == weapon)
            return s;
    }
    return -1;
}

// A weapon_melee is identified by its model or its script name. The key is one of
// knife, tonfa, golfclub or frying_pan. The key "*" matches any melee weapon.
// Either field containing the key is a match.
bool MeleeMatches(int ent, const char[] key)
{
    if (key[0] == '*')
        return true;

    char model[PLATFORM_MAX_PATH];
    char script[NAME_LEN];
    GetEntPropString(ent, Prop_Data, "m_ModelName", model, sizeof(model));
    GetEntPropString(ent, Prop_Data, "m_strMapSetScriptName", script, sizeof(script));

    return StrContains(model, key) != -1 || StrContains(script, key) != -1;
}

// Does this entity match one preference entry?
bool IsPrefEntity(int ent, const char[] pref)
{
    char cls[NAME_LEN];
    BaseClassName(ent, cls, sizeof(cls));

    if (strncmp(pref, MELEE_PREFIX, sizeof(MELEE_PREFIX) - 1) == 0)
    {
        if (!StrEqual(cls, "weapon_melee"))
            return false;

        return MeleeMatches(ent, pref[sizeof(MELEE_PREFIX) - 1]);
    }

    return StrEqual(cls, pref);
}

// Position of an entity in the character's list, or NO_PREF if it isn't listed.
int GetPrefRank(int ch, int ent)
{
    for (int i = 0; i < g_iPrefCount[ch]; i++)
    {
        if (IsPrefEntity(ent, g_sPref[ch][i]))
            return i;
    }
    return NO_PREF;
}

// True if the entity matches any entry in the character's list.
bool IsListedForChar(int ch, int ent)
{
    return GetPrefRank(ch, ent) != NO_PREF;
}

// Rank of the weapon held in each slot. Empty or unlisted slots are NO_PREF,
// so any listed weapon counts as an upgrade there.
void GetHeldRanks(int client, int ch, int heldRank[2])
{
    for (int slot = 0; slot < 2; slot++)
    {
        heldRank[slot] = NO_PREF;

        int ent = GetPlayerWeaponSlot(client, slot);
        if (ent != -1)
            heldRank[slot] = GetPrefRank(ch, ent);
    }
}

// True when the bot holds a listed weapon in both the primary and secondary bucket.
bool HasBothBuckets(int client, int ch)
{
    int heldRank[2];
    GetHeldRanks(client, ch, heldRank);
    return heldRank[0] != NO_PREF && heldRank[1] != NO_PREF;
}

// True if this bot has already taken a weapon from this map spawner. Per bot, so
// other bots can still take from the same spawner. Uses entity refs, so a reused
// entity index is not mistaken for a used spawner.
bool IsSpawnerUsed(int client, int ent)
{
    if (ent < 0 || ent > MAX_ENTS)
        return false;
    return g_iUsedSpawnRef[client][ent] == EntIndexToEntRef(ent);
}

// Puts an entity on cooldown after a failed attempt. Each further failure
// doubles the wait (10s, 20s, 40s, capped at FAIL_MAX).
void SkipEntity(int ent)
{
    if (ent < 0 || ent > MAX_ENTS)
        return;

    if (g_iFailCount[ent] < 10)
        g_iFailCount[ent]++;

    float wait = SKIP_TIME * float(1 << (g_iFailCount[ent] - 1));
    if (wait > FAIL_MAX)
        wait = FAIL_MAX;

    g_fSkipUntil[ent] = GetGameTime() + wait;
}

// Finds the nearest weapon (real or map spawner) matching list entry idx and keeps
// it if it is closer than bestDist. Skips spawners this bot already used,
// recently attempted or failed entities and weapons this client dropped.
// Melee entries search both loose weapon_melee and weapon_melee_spawn, and are
// skipped entirely while the bot already holds a melee.
// On the report tick, each rejected match is logged with its reason.
void SearchPref(int client, int ch, int idx, const float cpos[3], float &bestDist, int &best)
{
    char base[NAME_LEN];
    bool melee = (strncmp(g_sPref[ch][idx], MELEE_PREFIX, sizeof(MELEE_PREFIX) - 1) == 0);
    if (melee)
    {
        if (HoldsMelee(client))
            return;
        strcopy(base, sizeof(base), "weapon_melee");
    }
    else
    {
        strcopy(base, sizeof(base), g_sPref[ch][idx]);
    }

    float now = GetGameTime();

    // n == 0: loose weapon. n == 1: map spawner (melee spawners included).
    for (int n = 0; n < 2; n++)
    {
        char search[NAME_LEN];
        if (n == 0)
            strcopy(search, sizeof(search), base);
        else
            Format(search, sizeof(search), "%s_spawn", base);

        bool fromSpawner = (n == 1);
        int ent = -1;
        while ((ent = FindEntityByClassname(ent, search)) != -1)
        {
            if (!IsPrefEntity(ent, g_sPref[ch][idx]))
                continue;

            if (GetEntPropEnt(ent, Prop_Data, "m_hOwnerEntity") != -1)
            {
                if (g_bReport) Dbg("  reject %s #%d for %N: held by someone", search, ent, client);
                continue;
            }

            if (fromSpawner && IsSpawnerUsed(client, ent))
            {
                if (g_bReport) Dbg("  reject %s #%d for %N: spawner already used", search, ent, client);
                continue;
            }

            if (ent <= MAX_ENTS && now < g_fSkipUntil[ent])
            {
                if (g_bReport) Dbg("  reject %s #%d for %N: on cooldown (%.1f s left)", search, ent, client, g_fSkipUntil[ent] - now);
                continue;
            }

            if (ent <= MAX_ENTS && g_iDroppedBy[ent] == client)
            {
                if (g_bReport) Dbg("  reject %s #%d for %N: dropped by this bot", search, ent, client);
                continue;
            }

            float wpos[3];
            GetEntPropVector(ent, Prop_Send, "m_vecOrigin", wpos);

            float d = GetVectorDistance(cpos, wpos);
            if (d < bestDist)
            {
                bestDist = d;
                best = ent;
            }
        }
    }
}

// Picks the weapon to go for, in this order:
// 1. Any listed secondary-bucket weapon that is an upgrade over the held one.
// 2. If a bucket is empty, the first listed weapon for that bucket.
// 3. Any listed primary-bucket weapon that is an upgrade over the held one.
int FindBestUpgrade(int client, int ch, const float cpos[3], float radius, const int heldRank[2])
{
    int   best = -1;
    float bestDist = radius;

    // 1. Secondary bucket first, regardless of primaries nearby
    for (int i = 0; i < g_iPrefCount[ch]; i++)
    {
        if (PrefSlot(g_sPref[ch][i]) != 1 || i <= heldRank[1])
            continue;
        SearchPref(client, ch, i, cpos, bestDist, best);
    }
    if (best != -1)
        return best;

    // 2. Empty primary bucket: first listed primary before anything else
    if (heldRank[0] == NO_PREF)
    {
        for (int i = 0; i < g_iPrefCount[ch]; i++)
        {
            if (PrefSlot(g_sPref[ch][i]) != 0)
                continue;

            SearchPref(client, ch, i, cpos, bestDist, best);
            break;  // only the first listed primary in this step
        }
        if (best != -1)
            return best;
    }

    // 3. Any later primary that upgrades the held one
    for (int i = 0; i < g_iPrefCount[ch]; i++)
    {
        if (PrefSlot(g_sPref[ch][i]) != 0 || i <= heldRank[0])
            continue;
        SearchPref(client, ch, i, cpos, bestDist, best);
    }
    return best;
}

// Creates a real weapon at a map spawner's position. For melee, the script name and
// model are copied from the spawner first, so the melee isn't created blank.
// Returns -1 on failure.
int CreateFromSpawner(int spawner)
{
    char base[NAME_LEN];
    BaseClassName(spawner, base, sizeof(base));

    int ent = CreateEntityByName(base);
    if (ent == -1)
        return -1;

    if (StrEqual(base, "weapon_melee"))
    {
        char script[NAME_LEN];
        char model[PLATFORM_MAX_PATH];
        GetEntPropString(spawner, Prop_Data, "m_strMapSetScriptName", script, sizeof(script));
        GetEntPropString(spawner, Prop_Data, "m_ModelName", model, sizeof(model));

        if (script[0] != '\0')
            SetEntPropString(ent, Prop_Data, "m_strMapSetScriptName", script);
        if (model[0] != '\0')
            SetEntityModel(ent, model);

        Dbg("  melee from spawner #%d: script='%s' model='%s'", spawner, script, model);
    }

    float pos[3], ang[3];
    GetEntPropVector(spawner, Prop_Send, "m_vecOrigin", pos);
    GetEntPropVector(spawner, Prop_Send, "m_angRotation", ang);
    TeleportEntity(ent, pos, ang, NULL_VECTOR);
    DispatchSpawn(ent);
    ShowWeapon(ent);
    return ent;
}

// True if Left4DHooks provides the bot command native.
bool HasBotCommand()
{
    return GetFeatureStatus(FeatureType_Native, "L4D2_CommandABot") == FeatureStatus_Available;
}

// Ignores players in traces so only the world and props block the walk.
bool TraceFilterWorldOnly(int entity, int mask, any data)
{
    return entity == 0 || entity > MaxClients;
}

// Sends the bot to a point WALK_DIST units away from the spawn it just took its weapon from.
// Does nothing unless sm_botgrab_walk is 1 and Left4DHooks is loaded.
void StartWalkAway(int client, const float from[3])
{
    if (!g_cvWalk.BoolValue || !HasBotCommand())
        return;

    float cpos[3];
    GetClientAbsOrigin(client, cpos);

    float dir[3];
    SubtractVectors(cpos, from, dir);
    dir[2] = 0.0;
    if (GetVectorLength(dir) < 1.0)
    {
        dir[0] = GetRandomFloat(-1.0, 1.0);
        dir[1] = GetRandomFloat(-1.0, 1.0);
        dir[2] = 0.0;
    }
    NormalizeVector(dir, dir);

    float start[3], dest[3];
    start[0] = cpos[0];
    start[1] = cpos[1];
    start[2] = cpos[2] + 36.0;  // trace from chest height, not the floor

    dest[0] = cpos[0] + dir[0] * WALK_DIST;
    dest[1] = cpos[1] + dir[1] * WALK_DIST;
    dest[2] = cpos[2];

    // Stop short of walls so the bot isn't sent into geometry
    Handle tr = TR_TraceRayFilterEx(start, dest, MASK_PLAYERSOLID, RayType_EndPoint, TraceFilterWorldOnly, client);
    if (TR_DidHit(tr))
    {
        float hit[3];
        TR_GetEndPosition(hit, tr);
        dest[0] = hit[0] - dir[0] * 40.0;
        dest[1] = hit[1] - dir[1] * 40.0;
        dest[2] = cpos[2];
    }
    delete tr;

    g_vWalkTo[client] = dest;
    g_fWalkUntil[client] = GetGameTime() + WALK_TIME;
    g_bWalking[client] = true;

    bool ok = L4D2_CommandABot(client, 0, BOT_CMD_MOVE, dest);
    Dbg("bot %N walk command accepted=%d to (%.0f %.0f %.0f)", client, ok, dest[0], dest[1], dest[2]);
}

// Hands the bot back to the game AI and clears the walk.
void EndWalkAway(int client)
{
    if (g_bWalking[client] && HasBotCommand())
        L4D2_CommandABot(client, 0, BOT_CMD_RESET);
    g_bWalking[client] = false;
}

// Takes the weapon the bot holds in the target's slot and replaces it with the target.
// The old weapon is deleted once the new one is equipped, so it can't be picked up again.
// If the equip fails, the old weapon is restored and the target is left alone for a while.
void GrabWeapon(int client, int ent)
{
    // Don't retry this target for 5 s, whether the pickup works or not
    if (ent <= MAX_ENTS)
        g_fSkipUntil[ent] = GetGameTime() + GRAB_COOLDOWN;

    char srcCls[NAME_LEN];
    GetEntityClassname(ent, srcCls, sizeof(srcCls));
    bool fromSpawner = (StrContains(srcCls, "_spawn") != -1);

    // Where the weapon was, for the walk-away after a successful pickup
    float srcPos[3];
    GetEntPropVector(ent, Prop_Send, "m_vecOrigin", srcPos);

    int weapon = ent;
    if (fromSpawner)
    {
        weapon = CreateFromSpawner(ent);
        if (weapon == -1)
        {
            Dbg("could not create weapon from %s", srcCls);
            SkipEntity(ent);
            return;
        }
    }

    int slot = ClassSlot(weapon);

    char newCls[NAME_LEN];
    GetEntityClassname(weapon, newCls, sizeof(newCls));

    // Take the old weapon out of the bot's hands. It stays as an entity until the new one is equipped.
    int old = GetPlayerWeaponSlot(client, slot);
    if (old != -1)
    {
        char oldCls[NAME_LEN];
        GetEntityClassname(old, oldCls, sizeof(oldCls));
        RemovePlayerItem(client, old);
        Dbg("bot %N gives up %s (slot %d)", client, oldCls, slot);
    }

    EquipPlayerWeapon(client, weapon);

    int held = FindHeldSlot(client, weapon);
    if (held != -1)
    {
        // Delete the old weapon so the bot can't pick it back up
        if (old != -1 && IsValidEntity(old))
            RemoveEntity(old);

        ShowWeapon(weapon);
        FillAmmo(client, weapon, newCls);

        // Mark the spawner used by this bot, but leave it on the ground so the weapon doesn't vanish
        if (fromSpawner && ent <= MAX_ENTS)
            g_iUsedSpawnRef[client][ent] = EntIndexToEntRef(ent);

        Dbg("bot %N equipped %s (actual slot %d)", client, newCls, held);

        // Walk away only once both buckets hold a listed weapon; otherwise keep looking for the other bucket
        int ch = GetCharIndex(client);
        if (ch >= 0 && HasBothBuckets(client, ch))
        {
            g_bPending[client] = false;
            Dbg("bot %N has a weapon in both buckets, walking away", client);
            StartWalkAway(client, srcPos);
        }
        else
        {
            g_bPending[client] = true;
            g_fPendingUntil[client] = GetGameTime() + PAIR_TIME;
            g_vPendingFrom[client] = srcPos;
            Dbg("bot %N has one bucket filled, looking for the other for up to %.0f s", client, PAIR_TIME);
        }
        return;
    }

    // Equip failed: remove our copy only, put the old weapon back, and cool this target down
    Dbg("bot %N FAILED to equip %s (expected slot %d)", client, newCls, slot);

    if (fromSpawner)
        RemoveEntity(weapon);

    if (old != -1 && IsValidEntity(old))
        EquipPlayerWeapon(client, old);

    SkipEntity(ent);
}

// True if the game's pickup of this weapon should be refused for this bot: not on the
// list, a melee weapon when the character has no melee on its list or already holds one,
// a map spawner this bot already took from, or the same or a lower-ranked weapon than
// what the bot holds in that slot.
bool PickupRefused(int client, int ch, int weapon)
{
    char cls[NAME_LEN];
    BaseClassName(weapon, cls, sizeof(cls));

    if (StrEqual(cls, "weapon_melee"))
    {
        if (!CharUsesMelee(ch))
            return true;
        if (HoldsMelee(client))
            return true;
    }

    if (!IsListedForChar(ch, weapon))
        return true;

    char full[NAME_LEN];
    GetEntityClassname(weapon, full, sizeof(full));
    if (StrContains(full, "_spawn") != -1 && IsSpawnerUsed(client, weapon))
        return true;

    int held = GetPlayerWeaponSlot(client, SlotForClass(cls));
    if (held != -1)
    {
        int newRank  = GetPrefRank(ch, weapon);
        int heldRank = GetPrefRank(ch, held);
        if (heldRank != NO_PREF && newRank <= heldRank)
            return true;
    }

    return false;
}

// Filters the game's own item choice for survivor bots. A blocked item is replaced
// with no item (item = 0, Plugin_Changed), so the AI stops targeting it instead of retrying every frame.
public Action L4D2_OnFindScavengeItem(int client, int &item)
{
    if (item <= 0 || !IsValidEntity(item) || !IsFakeClient(client) || GetClientTeam(client) != 2)
        return Plugin_Continue;

    char full[NAME_LEN];
    GetEntityClassname(item, full, sizeof(full));

    bool blocked = false;
    if (StrContains(full, "_spawn") != -1 && IsSpawnerUsed(client, item))
        blocked = true;

    int ch = GetCharIndex(client);
    if (!blocked && ch >= 0)
    {
        char base[NAME_LEN];
        BaseClassName(item, base, sizeof(base));
        if (IsGunOrMelee(base) && PickupRefused(client, ch, item))
            blocked = true;
    }

    if (!blocked)
        return Plugin_Continue;

    Dbg("bot %N AI target %s blocked", client, full);
    item = 0;
    return Plugin_Changed;
}

// Blocks bots from picking up weapons they don't need (see PickupRefused).
public Action Hook_WeaponCanUse(int client, int weapon)
{
    if (!IsFakeClient(client) || GetClientTeam(client) != 2)
        return Plugin_Continue;

    char cls[NAME_LEN];
    BaseClassName(weapon, cls, sizeof(cls));
    if (!IsGunOrMelee(cls))
        return Plugin_Continue;

    int ch = GetCharIndex(client);
    if (ch < 0)
        return Plugin_Continue;

    if (PickupRefused(client, ch, weapon))
    {
        LogRefuse(client, weapon, "pickup hook");
        return Plugin_Handled;
    }
    return Plugin_Continue;
}

// ---------- Starting gear (versus) ----------

// Starting loadout from the patch file, per character. Bucket 0 item first, then bucket 1.
// "w_<name>" is a melee weapon, and <name> is its melee script name.
void SetupStartGear()
{
    // Francis
    strcopy(g_sStart[CH_FRANCIS][0], NAME_LEN, "weapon_pumpshotgun");
    strcopy(g_sStart[CH_FRANCIS][1], NAME_LEN, "weapon_pistol_magnum");

    // Bill
    strcopy(g_sStart[CH_BILL][0], NAME_LEN, "weapon_smg_mp5");
    strcopy(g_sStart[CH_BILL][1], NAME_LEN, "w_knife");

    // Louis
    strcopy(g_sStart[CH_LOUIS][0], NAME_LEN, "weapon_smg_mp5");
    strcopy(g_sStart[CH_LOUIS][1], NAME_LEN, "w_tonfa");

    // Zoey
    strcopy(g_sStart[CH_ZOEY][0], NAME_LEN, "weapon_sniper_scout");
    strcopy(g_sStart[CH_ZOEY][1], NAME_LEN, "weapon_smg");

    // Coach
    strcopy(g_sStart[CH_COACH][0], NAME_LEN, "weapon_smg_mp5");
    strcopy(g_sStart[CH_COACH][1], NAME_LEN, "w_golfclub");

    // Rochelle
    strcopy(g_sStart[CH_ROCHELLE][0], NAME_LEN, "weapon_sniper_scout");
    strcopy(g_sStart[CH_ROCHELLE][1], NAME_LEN, "weapon_smg");

    // Ellis
    strcopy(g_sStart[CH_ELLIS][0], NAME_LEN, "weapon_pumpshotgun");
    strcopy(g_sStart[CH_ELLIS][1], NAME_LEN, "w_frying_pan");

    // Nick
    strcopy(g_sStart[CH_NICK][0], NAME_LEN, "weapon_smg_mp5");
    strcopy(g_sStart[CH_NICK][1], NAME_LEN, "weapon_pistol_magnum");
}

// True when the server is running a versus game mode (mp_gamemode contains "versus").
bool IsVersus()
{
    ConVar cv = FindConVar("mp_gamemode");
    if (cv == null)
        return false;

    char mode[NAME_LEN];
    cv.GetString(mode, sizeof(mode));
    return StrContains(mode, "versus") != -1;
}

// Replaces a bot's weapon in the item's slot with the starting item.
// "w_<name>" creates a weapon_melee with melee_script_name <name>.
void GiveStartItem(int client, const char[] item)
{
    int ent = -1;
    char cls[NAME_LEN];

    if (strncmp(item, "w_", 2) == 0)
    {
        strcopy(cls, sizeof(cls), "weapon_melee");
        ent = CreateEntityByName("weapon_melee");
        if (ent == -1)
            return;
        DispatchKeyValue(ent, "melee_script_name", item[2]);
    }
    else
    {
        strcopy(cls, sizeof(cls), item);
        ent = CreateEntityByName(item);
        if (ent == -1)
            return;
    }

    DispatchSpawn(ent);

    // Remove what the bot holds in this slot so the starting item replaces it
    int slot = SlotForClass(cls);
    int old = GetPlayerWeaponSlot(client, slot);
    if (old != -1)
    {
        RemovePlayerItem(client, old);
        RemoveEntity(old);
    }

    EquipPlayerWeapon(client, ent);

    if (FindHeldSlot(client, ent) != -1)
    {
        ShowWeapon(ent);
        FillAmmo(client, ent, cls);
        Dbg("bot %N starts with %s (slot %d)", client, item, slot);
    }
    else
    {
        Dbg("bot %N failed to start with %s (slot %d)", client, item, slot);
        RemoveEntity(ent);
    }
}

// Gives every living survivor bot its starting loadout.
public Action Timer_StartGear(Handle timer)
{
    if (!IsVersus())
        return Plugin_Stop;

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || !IsFakeClient(client) || GetClientTeam(client) != 2 || !IsPlayerAlive(client))
            continue;

        int ch = GetCharIndex(client);
        if (ch < 0)
            continue;

        for (int i = 0; i < START_ITEMS; i++)
            GiveStartItem(client, g_sStart[ch][i]);
    }

    return Plugin_Stop;
}

// Round start (first round and every new round). Bots are not spawned yet, so the gear is given after a short delay.
public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    if (!IsVersus())
        return;

    CreateTimer(START_DELAY, Timer_StartGear);
}

// ---------- Combat switching ----------

// Name of a combat mode, for the log.
void ModeName(int mode, char[] out, int maxlen)
{
    switch (mode)
    {
        case M_MELEE:   strcopy(out, maxlen, "melee");
        case M_SMG:     strcopy(out, maxlen, "smg");
        case M_SNIPER:  strcopy(out, maxlen, "sniper");
        case M_SHOTGUN: strcopy(out, maxlen, "shotgun");
        case M_MAGNUM:  strcopy(out, maxlen, "magnum");
        default:        strcopy(out, maxlen, "bucket 0");
    }
}

// Name of a pin property on a special infected, by index (L4D2 victim properties).
void PinProp(int i, char[] out, int maxlen)
{
    switch (i)
    {
        case 0: strcopy(out, maxlen, "m_pummelVictim");
        case 1: strcopy(out, maxlen, "m_pounceVictim");
        case 2: strcopy(out, maxlen, "m_jockeyVictim");
        case 3: strcopy(out, maxlen, "m_tongueVictim");
        default: strcopy(out, maxlen, "m_carryVictim");
    }
}

// True if the entity in the given slot has a class name starting with prefix.
bool SlotPrefix(int client, int slot, const char[] prefix)
{
    int w = GetPlayerWeaponSlot(client, slot);
    if (w == -1)
        return false;

    char cls[NAME_LEN];
    GetEntityClassname(w, cls, sizeof(cls));
    return strncmp(cls, prefix, strlen(prefix)) == 0;
}

// Counts common infected within radius of origin.
int CountCommonWithin(const float origin[3], float radius)
{
    int n = 0;
    for (int i = 0; i < g_iCommonCount; i++)
    {
        if (GetVectorDistance(origin, g_vCommon[i]) <= radius)
            n++;
    }
    return n;
}

// Counts special infected whose distance from origin is greater than lo and at most hi.
int CountSpecialBetween(const float origin[3], float lo, float hi)
{
    int n = 0;
    for (int i = 0; i < g_iSpecialCount; i++)
    {
        float d = GetVectorDistance(origin, g_vSpecial[i]);
        if (d > lo && d <= hi)
            n++;
    }
    return n;
}

// True if a survivor other than client is pinned by a special infected this tick.
bool TeammatePinned(int client)
{
    for (int i = 1; i <= MaxClients; i++)
    {
        if (i != client && g_bPinned[i] && IsClientInGame(i) && GetClientTeam(i) == 2 && IsPlayerAlive(i))
            return true;
    }
    return false;
}

// Collects common and special infected positions and which survivors are pinned.
void CollectCombatTargets()
{
    g_iCommonCount = 0;
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "infected")) != -1 && g_iCommonCount < MAX_COMMON)
    {
        GetEntPropVector(ent, Prop_Send, "m_vecOrigin", g_vCommon[g_iCommonCount]);
        g_iCommonCount++;
    }

    g_iSpecialCount = 0;
    for (int i = 1; i <= MaxClients; i++)
        g_bPinned[i] = false;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || GetClientTeam(i) != 3 || !IsPlayerAlive(i))
            continue;
        if (HasEntProp(i, Prop_Send, "m_isGhost") && GetEntProp(i, Prop_Send, "m_isGhost"))
            continue;

        GetClientAbsOrigin(i, g_vSpecial[g_iSpecialCount]);
        g_iSpecialCount++;

        for (int p = 0; p < 5; p++)
        {
            char prop[32];
            PinProp(p, prop, sizeof(prop));
            if (!HasEntProp(i, Prop_Send, prop))
                continue;

            int victim = GetEntPropEnt(i, Prop_Send, prop);
            if (victim > 0 && victim <= MaxClients && IsClientInGame(victim)
                && GetClientTeam(victim) == 2 && IsPlayerAlive(victim))
            {
                g_bPinned[victim] = true;
            }
        }
    }
}

// Works out which combat mode a bot should be in. prev is the mode from the last tick,
// used so the SMG rule holds until the common count falls below SMG_OFF.
int ComputeMode(int client, int ch, const float cpos[3], int prev)
{
    // Melee: any bot holding a melee
    if (HoldsMelee(client))
    {
        if (CountCommonWithin(cpos, MELEE_NEAR) >= MELEE_CROWD || CountSpecialBetween(cpos, -1.0, MELEE_NEAR) >= 1)
            return M_MELEE;
        return M_NONE;
    }

    // Zoey and Rochelle: sniper when a teammate is pinned, otherwise SMG in a crowd
    if (ch == CH_ZOEY || ch == CH_ROCHELLE)
    {
        if (TeammatePinned(client) && SlotPrefix(client, 0, "weapon_"))
            return M_SNIPER;

        if (SlotPrefix(client, 1, "weapon_smg"))
        {
            int near = CountCommonWithin(cpos, SMG_RADIUS);
            if (near >= SMG_ON || (prev == M_SMG && near >= SMG_OFF))
                return M_SMG;
        }
        return M_NONE;
    }

    // Francis: shotgun for a close crowd or special, magnum for a special further away
    if (ch == CH_FRANCIS)
    {
        bool shotgun = SlotPrefix(client, 0, "weapon_pumpshotgun") || SlotPrefix(client, 0, "weapon_shotgun");
        if (shotgun && (CountCommonWithin(cpos, SHOT_RADIUS) >= SHOT_CROWD || CountSpecialBetween(cpos, -1.0, SHOT_RADIUS) >= 1))
            return M_SHOTGUN;

        if (SlotPrefix(client, 1, "weapon_pistol_magnum") && CountSpecialBetween(cpos, MAGNUM_MIN, MAGNUM_MAX) >= 1)
            return M_MAGNUM;
        return M_NONE;
    }

    return M_NONE;
}

// Makes the bot's active weapon the one for mode. Bucket 0 for sniper, shotgun and none;
// bucket 1 for melee, SMG and magnum. Does nothing if the bot doesn't hold that slot
// or already has it out.
void ApplyMode(int client, int mode)
{
    int slot = (mode == M_MELEE || mode == M_SMG || mode == M_MAGNUM) ? 1 : 0;
    int w = GetPlayerWeaponSlot(client, slot);
    if (w == -1)
        return;
    if (GetEntPropEnt(client, Prop_Send, "m_hActiveWeapon") == w)
        return;

    SetEntPropEnt(client, Prop_Send, "m_hActiveWeapon", w);
}

public Action Timer_Combat(Handle timer)
{
    CollectCombatTargets();

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || !IsFakeClient(client) || GetClientTeam(client) != 2)
            continue;
        if (!IsPlayerAlive(client) || GetEntProp(client, Prop_Send, "m_isIncapacitated")
            || GetEntProp(client, Prop_Send, "m_isHangingFromLedge"))
        {
            g_iCombatMode[client] = M_NONE;
            continue;
        }

        int ch = GetCharIndex(client);
        float cpos[3];
        GetClientAbsOrigin(client, cpos);

        int prev = g_iCombatMode[client];
        int want = ComputeMode(client, ch, cpos, prev);

        if (want != prev)
        {
            char name[16];
            ModeName(want, name, sizeof(name));
            Dbg("bot %N combat mode -> %s", client, name);
        }
        g_iCombatMode[client] = want;

        if (want != M_NONE)
            ApplyMode(client, want);
        else if (prev != M_NONE)
            ApplyMode(client, M_NONE);  // switch back to bucket 0 once when a mode ends
    }

    return Plugin_Continue;
}

// ---------- Grab logic ----------

public Action Timer_BotGrab(Handle timer)
{
    float radius = g_cvRadius.FloatValue;
    float now    = GetGameTime();

    bool report = (now >= g_fNextReport);
    if (report)
        g_fNextReport = now + 10.0;

    g_bReport = report;

    int bots = 0;

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || !IsFakeClient(client))
            continue;
        if (GetClientTeam(client) != 2)
            continue;

        bots++;

        if (!IsPlayerAlive(client))
        {
            g_bWalking[client] = false;
            g_bPending[client] = false;
            if (report) Dbg("bot %N is dead, skipped", client);
            continue;
        }
        if (GetEntProp(client, Prop_Send, "m_isIncapacitated") ||
            GetEntProp(client, Prop_Send, "m_isHangingFromLedge"))
        {
            EndWalkAway(client);
            g_bPending[client] = false;
            if (report) Dbg("bot %N is incapped or hanging, skipped", client);
            continue;
        }

        // Finish the walk-away first: stop when arrived or timed out, otherwise keep walking
        if (g_bWalking[client])
        {
            float cur[3];
            GetClientAbsOrigin(client, cur);
            if (now >= g_fWalkUntil[client] || GetVectorDistance(cur, g_vWalkTo[client]) < WALK_ARRIVE)
                EndWalkAway(client);
            else
                continue;
        }

        if (g_fNextGrab[client] > now)
            continue;

        int ch = GetCharIndex(client);
        if (ch < 0 || g_iPrefCount[ch] == 0)
        {
            if (report)
            {
                char model[PLATFORM_MAX_PATH];
                GetClientModel(client, model, sizeof(model));
                Dbg("bot %N has unrecognised model %s, skipped", client, model);
            }
            continue;
        }

        int heldRank[2];
        GetHeldRanks(client, ch, heldRank);

        float cpos[3];
        GetClientAbsOrigin(client, cpos);

        // While waiting for the second bucket, search a wider area so the weapon isn't missed
        float searchRadius = g_bPending[client] ? PENDING_RADIUS : radius;
        int ent = FindBestUpgrade(client, ch, cpos, searchRadius, heldRank);

        if (report)
            Dbg("bot %N (char %d) held primary=%d secondary=%d, candidate=%d%s at (%.0f %.0f %.0f)",
                client, ch, heldRank[0], heldRank[1], ent, g_bPending[client] ? " (waiting for 2nd bucket)" : "",
                cpos[0], cpos[1], cpos[2]);

        if (ent == -1)
        {
            // Nothing found for the missing bucket: walk away once PAIR_TIME runs out
            if (g_bPending[client])
            {
                if (now >= g_fPendingUntil[client])
                {
                    g_bPending[client] = false;
                    Dbg("bot %N found no second weapon in %.0f s, walking away", client, PAIR_TIME);
                    StartWalkAway(client, g_vPendingFrom[client]);
                }
            }
            continue;
        }

        char cls[NAME_LEN];
        GetEntityClassname(ent, cls, sizeof(cls));
        Dbg("bot %N found %s", client, cls);

        g_fNextGrab[client] = now + 1.5;
        GrabWeapon(client, ent);
    }

    if (report && bots == 0)
        Dbg("no survivor bots found in game");

    return Plugin_Continue;
}
