#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>
#include <left4dhooks>

#define PLUGIN_VERSION "1.1.0"
#define CHECK_TICK 0.2
#define TEAM_SURVIVOR 2

ConVar g_cvDebug;
ConVar g_cvHoldTime;
ConVar g_cvMaxDrift;

public Plugin myinfo =
{
    name = "Survivor Bot Saferoom Wait",
    author = "Workik",
    description = "Keeps survivor bots in the saferoom for a set time. A bot that moves too far from its start spot is returned to it. The hold ends early when a human survivor leaves the saferoom. Never changes human survivors.",
    version = PLUGIN_VERSION,
    url = ""
};

bool g_bHolding;
Handle g_hHoldTimer;
Handle g_hCheckTimer;

float g_vStartPos[MAXPLAYERS + 1][3];
bool g_bHasStartPos[MAXPLAYERS + 1];

public void OnPluginStart()
{
    g_cvDebug = CreateConVar("sm_survivorwait_debug", "1", "Log saferoom hold events to the SourceMod log (1 = on).", FCVAR_NONE, true, 0.0, true, 1.0);
    g_cvHoldTime = CreateConVar("sm_survivorwait_hold_time", "30.0", "Seconds survivor bots stay in the saferoom after round start.", FCVAR_NONE, true, 0.0);
    g_cvMaxDrift = CreateConVar("sm_survivorwait_max_drift", "200.0", "Max units a survivor bot may move from its start spot during the hold before it is returned.", FCVAR_NONE, true, 0.0);

    AutoExecConfig(true, "survivor_wait");

    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    HookEvent("map_transition", Event_MapTransition, EventHookMode_PostNoCopy);
}

public void OnMapEnd()
{
    StopHold();
}

public void OnPluginEnd()
{
    StopHold();
}

void Debug(const char[] fmt, any ...)
{
    if (!g_cvDebug.BoolValue)
    {
        return;
    }
    char buffer[256];
    VFormat(buffer, sizeof(buffer), fmt, 2);
    LogMessage("[SurvivorWait] %s", buffer);
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    StartHold();
}

public void Event_MapTransition(Event event, const char[] name, bool dontBroadcast)
{
    StopHold();
}

void StartHold()
{
    StopHold();

    for (int i = 0; i <= MaxClients; i++)
    {
        g_bHasStartPos[i] = false;
    }

    float holdTime = g_cvHoldTime.FloatValue;
    g_bHolding = true;
    Debug("Hold started for %.1f seconds (max drift %.1f)", holdTime, g_cvMaxDrift.FloatValue);
    g_hHoldTimer = CreateTimer(holdTime, Timer_HoldExpired);
    g_hCheckTimer = CreateTimer(CHECK_TICK, Timer_Check, _, TIMER_REPEAT);
}

void StopHold()
{
    if (g_hHoldTimer != null)
    {
        KillTimer(g_hHoldTimer);
        g_hHoldTimer = null;
    }
    if (g_hCheckTimer != null)
    {
        KillTimer(g_hCheckTimer);
        g_hCheckTimer = null;
    }
    g_bHolding = false;
}

public Action Timer_HoldExpired(Handle timer)
{
    g_hHoldTimer = null;
    Debug("Hold expired");
    StopHold();
    return Plugin_Stop;
}

public Action Timer_Check(Handle timer)
{
    if (!g_bHolding)
    {
        g_hCheckTimer = null;
        return Plugin_Stop;
    }
    ResetDriftingBots();
    return Plugin_Continue;
}

// Returns any survivor bot that has moved more than the max drift from its start spot.
void ResetDriftingBots()
{
    float cur[3];
    float zero[3];
    float maxDrift = g_cvMaxDrift.FloatValue;

    for (int i = 1; i <= MaxClients; i++)
    {
        if (!IsClientInGame(i) || !IsFakeClient(i) || GetClientTeam(i) != TEAM_SURVIVOR || !IsPlayerAlive(i))
        {
            continue;
        }

        GetClientAbsOrigin(i, cur);

        if (!g_bHasStartPos[i])
        {
            g_vStartPos[i] = cur;
            g_bHasStartPos[i] = true;
            continue;
        }

        if (GetVectorDistance(cur, g_vStartPos[i]) > maxDrift)
        {
            Debug("Bot %d moved past %.1f units, returning it to its start spot", i, maxDrift);
            TeleportEntity(i, g_vStartPos[i], NULL_VECTOR, zero);
        }
    }
}

// A human survivor left the saferoom first: release the bots now.
public Action L4D_OnFirstSurvivorLeftSafeArea(int client)
{
    if (g_bHolding && client > 0 && client <= MaxClients && !IsFakeClient(client))
    {
        Debug("Human survivor %d left the saferoom, releasing bots", client);
        StopHold();
    }
    return Plugin_Continue;
}
