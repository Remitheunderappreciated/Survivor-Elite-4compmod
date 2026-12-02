#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>

#define PLUGIN_VERSION "1.1.0"
#define WEAPON_CLASS   "weapon_sniper_awp"

// L4D2 upgrade bit for explosive ammo (L4D2_WEPUPGFLAG_EXPLOSIVE)
#define UPGRADE_EXPLOSIVE (1 << 1)

#define CHECK_INTERVAL 0.1

int g_iLastClip[MAXPLAYERS + 1];
int g_iLastWeapon[MAXPLAYERS + 1];

public Plugin myinfo =
{
    name        = "AWP Explosive Ammo",
    author      = "Workik",
    description = "Gives sniper_awp explosive ammo that persists through reloads, and shows reserve ammo after each reload",
    version     = PLUGIN_VERSION,
    url         = ""
};

public void OnPluginStart()
{
    CreateTimer(CHECK_INTERVAL, Timer_EnforceExplosive, _, TIMER_REPEAT);
}

public void OnClientPutInServer(int client)
{
    g_iLastClip[client] = -1;
    g_iLastWeapon[client] = -1;
}

public Action Timer_EnforceExplosive(Handle timer)
{
    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || !IsPlayerAlive(client))
        {
            g_iLastClip[client] = -1;
            g_iLastWeapon[client] = -1;
            continue;
        }

        int weapon = GetPlayerWeaponSlot(client, 0); // primary slot
        if (weapon == -1)
        {
            g_iLastClip[client] = -1;
            g_iLastWeapon[client] = -1;
            continue;
        }

        char classname[64];
        GetEntityClassname(weapon, classname, sizeof(classname));
        if (!StrEqual(classname, WEAPON_CLASS))
        {
            g_iLastClip[client] = -1;
            g_iLastWeapon[client] = -1;
            continue;
        }

        int ammoType = GetEntProp(weapon, Prop_Send, "m_iPrimaryAmmoType");
        int clip     = GetEntProp(weapon, Prop_Send, "m_iClip1");
        int reserve  = GetEntProp(client, Prop_Send, "m_iAmmo", _, ammoType);
        int bits     = GetEntProp(weapon, Prop_Send, "m_upgradeBitVec");

        // Reset tracking when the player switches to a different AWP entity
        if (weapon != g_iLastWeapon[client])
        {
            g_iLastWeapon[client] = weapon;
            g_iLastClip[client] = clip;
        }

        if (clip + reserve > 0)
        {
            // Keep explosive ammo enabled and track the loaded clip as explosive rounds
            if (!(bits & UPGRADE_EXPLOSIVE))
                SetEntProp(weapon, Prop_Send, "m_upgradeBitVec", bits | UPGRADE_EXPLOSIVE);

            SetEntProp(weapon, Prop_Send, "m_nUpgradedPrimaryAmmoLoaded", clip);
        }
        else if (bits & UPGRADE_EXPLOSIVE)
        {
            // No ammo left at all: remove explosive flag
            SetEntProp(weapon, Prop_Send, "m_upgradeBitVec", bits & ~UPGRADE_EXPLOSIVE);
            SetEntProp(weapon, Prop_Send, "m_nUpgradedPrimaryAmmoLoaded", 0);
        }

        // A clip that goes up means a reload just finished
        if (clip > g_iLastClip[client])
        {
            PrintHintText(client, "Reserve ammo: %d", reserve);
        }

        g_iLastClip[client] = clip;
    }

    return Plugin_Continue;
}
