#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <sdkhooks>

#define PLUGIN_VERSION "1.1.3"
#define RIOT_MODEL_SUBSTR "common_male_riot"
#define MAX_ITEMS 32
#define FRONT_DOT 0.5 // Hits within about 60 degrees of the riot's facing count as front hits

char g_sGunNames[][32] =
{
    "weapon_rifle",
    "weapon_rifle_ak47",
    "weapon_rifle_desert",
    "weapon_rifle_sg552",
    "weapon_rifle_m60",
    "weapon_smg",
    "weapon_smg_silenced",
    "weapon_smg_mp5",
    "weapon_pumpshotgun",
    "weapon_shotgun_chrome",
    "weapon_autoshotgun",
    "weapon_shotgun_spas",
    "weapon_hunting_rifle",
    "weapon_sniper_military",
    "weapon_sniper_scout",
    "weapon_sniper_awp",
    "weapon_pistol",
    "weapon_pistol_magnum",
    "weapon_chainsaw",
    "weapon_grenade_launcher"
};

char g_sMeleeNames[][32] =
{
    "fireaxe",
    "katana",
    "machete",
    "crowbar",
    "baseball_bat",
    "cricket_bat",
    "golfclub",
    "shovel",
    "pitchfork",
    "frying_pan",
    "tonfa",
    "knife",
    "electric_guitar"
};

ConVar g_cvEnable;
ConVar g_cvMult;
ConVar g_cvDebug;
ConVar g_cvGun[MAX_ITEMS];
ConVar g_cvMelee[MAX_ITEMS];

public Plugin myinfo =
{
    name        = "L4D2 Riot Armor Penetration",
    author      = "Workik",
    description = "Lets selected weapons and melee weapons penetrate common_male_riot armor",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    g_cvEnable = CreateConVar("sl4d_riot_pen_enable", "1",
        "Enable riot armor penetration (1 = on, 0 = off).", FCVAR_NOTIFY, true, 0.0, true, 1.0);

    g_cvMult = CreateConVar("sl4d_riot_pen_mult", "2.0",
        "Damage multiplier applied to penetrating hits on riot commons.", FCVAR_NOTIFY, true, 0.0);

    g_cvDebug = CreateConVar("sl4d_riot_pen_debug", "0",
        "Print riot hit details to the server console (1 = on, 0 = off).", FCVAR_NONE, true, 0.0, true, 1.0);

    char name[64];
    char desc[128];

    for (int i = 0; i < sizeof(g_sGunNames); i++)
    {
        Format(name, sizeof(name), "sl4d_riot_pen_%s", g_sGunNames[i]);
        Format(desc, sizeof(desc), "Allow %s to penetrate riot armor (1 = yes, 0 = no).", g_sGunNames[i]);
        g_cvGun[i] = CreateConVar(name, "0", desc, FCVAR_NOTIFY, true, 0.0, true, 1.0);
    }

    for (int i = 0; i < sizeof(g_sMeleeNames); i++)
    {
        Format(name, sizeof(name), "sl4d_riot_pen_melee_%s", g_sMeleeNames[i]);
        Format(desc, sizeof(desc), "Allow melee weapon %s to penetrate riot armor (1 = yes, 0 = no).", g_sMeleeNames[i]);
        g_cvMelee[i] = CreateConVar(name, "0", desc, FCVAR_NOTIFY, true, 0.0, true, 1.0);
    }

    AutoExecConfig(true, "l4d2_riot_penetration");

    // Hook any infected already in the world (e.g. after plugin reload)
    int ent = -1;
    while ((ent = FindEntityByClassname(ent, "infected")) != -1)
    {
        SDKHook(ent, SDKHook_OnTakeDamage, OnInfectedTakeDamage);
    }
}

public void OnEntityCreated(int entity, const char[] classname)
{
    if (StrEqual(classname, "infected"))
    {
        SDKHook(entity, SDKHook_OnTakeDamage, OnInfectedTakeDamage);
    }
}

public Action OnInfectedTakeDamage(int victim, int &attacker, int &inflictor, float &damage,
                                   int &damagetype, int &weapon, float damageForce[3], float damagePosition[3])
{
    if (!g_cvEnable.BoolValue)
        return Plugin_Continue;

    // Players and bots are both clients, so this covers survivor bots too
    if (attacker < 1 || attacker > MaxClients || !IsClientInGame(attacker))
        return Plugin_Continue;

    if (!IsRiotCommon(victim))
        return Plugin_Continue;

    int wpn = GetDamageWeapon(attacker, inflictor, weapon);
    if (wpn <= MaxClients || !IsValidEntity(wpn))
        return Plugin_Continue;

    char cls[64];
    GetEntityClassname(wpn, cls, sizeof(cls));

    bool allowed = IsWeaponAllowed(wpn, cls);
    bool front = false;

    if (allowed)
    {
        damage *= g_cvMult.FloatValue;
        if (g_cvDebug.BoolValue)
            PrintToServer("[riot_pen] %N hit riot with %s: ENABLED, damage x%.2f", attacker, cls, g_cvMult.FloatValue);
        return Plugin_Changed;
    }

    front = IsFrontHit(victim, attacker);

    if (g_cvDebug.BoolValue)
        PrintToServer("[riot_pen] %N hit riot with %s: DISABLED, front=%s", attacker, cls, front ? "yes" : "no");

    if (front)
    {
        damage = 0.0;
        return Plugin_Changed;
    }

    return Plugin_Continue;
}

// Prefer the weapon that dealt the damage, since bots may switch weapons between shots
int GetDamageWeapon(int attacker, int inflictor, int weapon)
{
    if (weapon > MaxClients && IsValidEntity(weapon))
        return weapon;

    if (inflictor > MaxClients && IsValidEntity(inflictor))
    {
        char cls[64];
        GetEntityClassname(inflictor, cls, sizeof(cls));
        if (StrContains(cls, "weapon_") == 0)
            return inflictor;
    }

    return GetEntPropEnt(attacker, Prop_Send, "m_hActiveWeapon");
}

bool IsWeaponAllowed(int wpn, const char[] cls)
{
    if (StrEqual(cls, "weapon_melee"))
    {
        char script[64];
        char model[PLATFORM_MAX_PATH];
        GetEntPropString(wpn, Prop_Data, "m_strMapSetScriptName", script, sizeof(script));
        GetEntPropString(wpn, Prop_Data, "m_ModelName", model, sizeof(model));

        if (g_cvDebug.BoolValue)
            PrintToServer("[riot_pen] melee script='%s' model='%s'", script, model);

        for (int i = 0; i < sizeof(g_sMeleeNames); i++)
        {
            if (!g_cvMelee[i].BoolValue)
                continue;

            if (script[0] != '\0' && StrEqual(script, g_sMeleeNames[i], false))
                return true;

            // Fallback: the model path usually contains the melee name (e.g. w_fireaxe.mdl)
            if (StrContains(model, g_sMeleeNames[i], false) != -1)
                return true;
        }
        return false;
    }

    for (int i = 0; i < sizeof(g_sGunNames); i++)
    {
        if (StrEqual(cls, g_sGunNames[i], false) && g_cvGun[i].BoolValue)
            return true;
    }
    return false;
}

// True if the attacker is in front of the riot common's facing direction
bool IsFrontHit(int victim, int attacker)
{
    float vicPos[3];
    float atkPos[3];
    float angles[3];
    float fwd[3];
    float toAtk[3];

    GetEntPropVector(victim, Prop_Send, "m_vecOrigin", vicPos);
    GetClientAbsOrigin(attacker, atkPos);
    GetEntPropVector(victim, Prop_Data, "m_angRotation", angles);

    GetAngleVectors(angles, fwd, NULL_VECTOR, NULL_VECTOR);
    fwd[2] = 0.0;
    NormalizeVector(fwd, fwd);

    SubtractVectors(atkPos, vicPos, toAtk);
    toAtk[2] = 0.0;
    NormalizeVector(toAtk, toAtk);

    return GetVectorDotProduct(fwd, toAtk) > FRONT_DOT;
}

bool IsRiotCommon(int entity)
{
    char model[PLATFORM_MAX_PATH];
    GetEntPropString(entity, Prop_Data, "m_ModelName", model, sizeof(model));
    return (StrContains(model, RIOT_MODEL_SUBSTR, false) != -1);
}
