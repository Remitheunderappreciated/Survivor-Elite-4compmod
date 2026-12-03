#pragma semicolon 1
#pragma newdecls required

#include <sourcemod>
#include <sdktools>

#define PLUGIN_VERSION "1.5.0"
#define FLAG_ONGROUND (1 << 0)
#define LADDER_MODEL_LEN 64
#define HULL_DIST 18.0          // how far the player's origin is kept from the ladder face
#define SIMPLE_PAD 8.0          // extra room around a prop's box when checking for func_simpleladder overlap

public Plugin myinfo =
{
    name        = "L4D2 Ladder Props",
    author      = "Workik",
    description = "Lets survivors and infected climb ladder props",
    version     = PLUGIN_VERSION,
    url         = ""
};

// Ladder prop models. Forward slashes, lowercase. Matched case-insensitively.
char g_sLadderModels[][LADDER_MODEL_LEN] =
{
    "models/props/cs_assault/ladder_tall.mdl",
    "models/props/cs_assault/ladderaluminium128.mdl",
    "models/props/cs_militia/ladderrung.mdl",
    "models/props/cs_militia/ladderwood.mdl",
    "models/props/cs_office/ladder1.mdl",
    "models/props/de_train/ladderaluminium.mdl",
    "models/props_buildables/ladder.mdl",
    "models/props_buildables/ladder_w_guides.mdl",
    "models/props_c17/metalladder001.mdl",
    "models/props_equipment/metalladder002.mdl",
    "models/props_highway/billboard_ladder.mdl",
    "models/props_unique/metalladderbarge.mdl",
    "models/props_urban/pool_ladder001.mdl",
    "models/props_vehicles/train_ladder.mdl"
};

// Layout of one stored ladder entry.
enum
{
    L_OX = 0, L_OY, L_OZ,        // world origin
    L_YAW,                       // yaw in degrees
    L_MINX, L_MINY, L_MINZ,      // local collision bounds
    L_MAXX, L_MAXY, L_MAXZ,
    L_THINX,                     // 1.0 if the ladder is thinner along X than Y
    L_SIZE
};

ConVar g_cvEnabled;
ConVar g_cvSpeed;
ConVar g_cvMargin;

ArrayList g_Ladders;               // each entry: float[L_SIZE]
bool      g_bClimbing[MAXPLAYERS + 1];
float     g_fNoClimbUntil[MAXPLAYERS + 1];

public void OnPluginStart()
{
    g_cvEnabled = CreateConVar("l4d2_ladderprops_enable", "1", "Enable ladder props climbing (1 = on, 0 = off).", FCVAR_NOTIFY, true, 0.0, true, 1.0);
    g_cvSpeed   = CreateConVar("l4d2_ladderprops_speed", "100.0", "Vertical climb speed in units per second.", FCVAR_NOTIFY, true, 10.0, true, 500.0);
    g_cvMargin  = CreateConVar("l4d2_ladderprops_margin", "12.0", "Extra distance beyond the ladder's edges that still counts as being on it.", FCVAR_NONE, true, 0.0, true, 64.0);

    AutoExecConfig(true, "l4d2_ladder_props");

    g_Ladders = new ArrayList(L_SIZE);

    HookEvent("round_start", Event_RoundStart, EventHookMode_PostNoCopy);
    RegAdminCmd("sm_ladderscan", Cmd_Scan, ADMFLAG_CHEATS, "Rescans the map for ladder props.");
}

public void OnMapStart()
{
    g_Ladders.Clear();
    CreateTimer(3.0, Timer_Scan);
}

public void Event_RoundStart(Event event, const char[] name, bool dontBroadcast)
{
    CreateTimer(2.0, Timer_Scan);
}

public Action Timer_Scan(Handle timer)
{
    ScanLadders();
    return Plugin_Stop;
}

public Action Cmd_Scan(int client, int args)
{
    ScanLadders();
    ReplyToCommand(client, "[Ladder] Found %d ladder prop(s).", g_Ladders.Length);
    return Plugin_Handled;
}

public void OnClientDisconnect(int client)
{
    g_bClimbing[client] = false;
    g_fNoClimbUntil[client] = 0.0;
}

// Returns true if the model path is in the ladder list.
bool IsLadderModel(const char[] model)
{
    char norm[PLATFORM_MAX_PATH];
    strcopy(norm, sizeof(norm), model);
    ReplaceString(norm, sizeof(norm), "\\", "/");

    for (int i = 0; i < sizeof(g_sLadderModels); i++)
    {
        if (StrEqual(norm, g_sLadderModels[i], false))
            return true;
    }
    return false;
}

// World-space axis-aligned box of an entity, from its origin, yaw and bounds.
void GetEntWorldBox(int ent, float box[6])
{
    float org[3], ang[3], mins[3], maxs[3];
    GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", org);
    GetEntPropVector(ent, Prop_Data, "m_angRotation", ang);
    GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
    GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);

    float yaw = ang[1] * 0.01745329252;
    float cs = Cosine(yaw);
    float sn = Sine(yaw);

    box[0] = 9999.0;  box[1] = 9999.0;  box[2] = 9999.0;
    box[3] = -9999.0; box[4] = -9999.0; box[5] = -9999.0;

    for (int xi = 0; xi < 2; xi++)
    for (int yi = 0; yi < 2; yi++)
    for (int zi = 0; zi < 2; zi++)
    {
        float x = (xi == 0) ? mins[0] : maxs[0];
        float y = (yi == 0) ? mins[1] : maxs[1];
        float z = (zi == 0) ? mins[2] : maxs[2];

        float wx = org[0] + x * cs - y * sn;
        float wy = org[1] + x * sn + y * cs;
        float wz = org[2] + z;

        if (wx < box[0]) box[0] = wx;
        if (wy < box[1]) box[1] = wy;
        if (wz < box[2]) box[2] = wz;
        if (wx > box[3]) box[3] = wx;
        if (wy > box[4]) box[4] = wy;
        if (wz > box[5]) box[5] = wz;
    }
}

// True if any func_simpleladder's box overlaps the given box (padded by SIMPLE_PAD).
bool HasSimpleLadderInside(const float box[6])
{
    float lb[6];
    int ent = -1;

    while ((ent = FindEntityByClassname(ent, "func_simpleladder")) != -1)
    {
        GetEntWorldBox(ent, lb);

        if (lb[0] > box[3] + SIMPLE_PAD || lb[3] < box[0] - SIMPLE_PAD) continue;
        if (lb[1] > box[4] + SIMPLE_PAD || lb[4] < box[1] - SIMPLE_PAD) continue;
        if (lb[2] > box[5] + SIMPLE_PAD || lb[5] < box[2] - SIMPLE_PAD) continue;

        return true;
    }
    return false;
}

void ScanLadders()
{
    g_Ladders.Clear();

    char classes[4][32] = { "prop_dynamic", "prop_dynamic_override", "prop_physics", "prop_physics_override" };

    for (int c = 0; c < sizeof(classes); c++)
    {
        int ent = -1;
        while ((ent = FindEntityByClassname(ent, classes[c])) != -1)
        {
            char model[PLATFORM_MAX_PATH];
            GetEntPropString(ent, Prop_Data, "m_ModelName", model, sizeof(model));
            if (!IsLadderModel(model))
                continue;

            float mins[3], maxs[3], org[3], ang[3];
            GetEntPropVector(ent, Prop_Send, "m_vecMins", mins);
            GetEntPropVector(ent, Prop_Send, "m_vecMaxs", maxs);
            GetEntPropVector(ent, Prop_Data, "m_vecAbsOrigin", org);
            GetEntPropVector(ent, Prop_Data, "m_angRotation", ang);

            // Skip props with no collision volume.
            if (maxs[0] - mins[0] <= 0.0 || maxs[1] - mins[1] <= 0.0 || maxs[2] - mins[2] <= 0.0)
                continue;

            // Skip props that already have an engine ladder inside them.
            float propBox[6];
            GetEntWorldBox(ent, propBox);
            if (HasSimpleLadderInside(propBox))
            {
                LogMessage("[Ladder] Skipped %d: %s (func_simpleladder inside its collision box)", ent, model);
                continue;
            }

            float ladder[L_SIZE];
            ladder[L_OX] = org[0];
            ladder[L_OY] = org[1];
            ladder[L_OZ] = org[2];
            ladder[L_YAW] = ang[1];
            ladder[L_MINX] = mins[0];
            ladder[L_MINY] = mins[1];
            ladder[L_MINZ] = mins[2];
            ladder[L_MAXX] = maxs[0];
            ladder[L_MAXY] = maxs[1];
            ladder[L_MAXZ] = maxs[2];
            ladder[L_THINX] = ((maxs[0] - mins[0]) <= (maxs[1] - mins[1])) ? 1.0 : 0.0;

            g_Ladders.PushArray(ladder);
            LogMessage("[Ladder] Registered %d: %s size %.1f x %.1f x %.1f, thin axis %s",
                ent, model, maxs[0] - mins[0], maxs[1] - mins[1], maxs[2] - mins[2],
                ladder[L_THINX] > 0.5 ? "X" : "Y");
        }
    }

    LogMessage("[Ladder] Found %d ladder prop(s).", g_Ladders.Length);
}

// World position -> ladder-local position (rotated by the ladder's yaw).
void ToLocal(const float ladder[L_SIZE], const float pos[3], float local[3])
{
    float yaw = ladder[L_YAW] * 0.01745329252;
    float cs = Cosine(yaw);
    float sn = Sine(yaw);
    float dx = pos[0] - ladder[L_OX];
    float dy = pos[1] - ladder[L_OY];

    local[0] = dx * cs + dy * sn;
    local[1] = -dx * sn + dy * cs;
    local[2] = pos[2] - ladder[L_OZ];
}

// Ladder-local position -> world position.
void ToWorld(const float ladder[L_SIZE], const float local[3], float out[3])
{
    float yaw = ladder[L_YAW] * 0.01745329252;
    float cs = Cosine(yaw);
    float sn = Sine(yaw);

    out[0] = ladder[L_OX] + local[0] * cs - local[1] * sn;
    out[1] = ladder[L_OY] + local[0] * sn + local[1] * cs;
    out[2] = ladder[L_OZ] + local[2];
}

// Returns the index of the ladder the player's body touches, or -1.
// hullTop is the player's top height above their origin (m_vecMaxs z),
// so a ladder counts as soon as any part of the body overlaps its bottom edge.
int FindLadderAt(const float pos[3], float hullTop, float margin, float local[3], float ladder[L_SIZE])
{
    float reach = HULL_DIST + margin;

    for (int i = 0; i < g_Ladders.Length; i++)
    {
        g_Ladders.GetArray(i, ladder);
        ToLocal(ladder, pos, local);

        bool thinX = ladder[L_THINX] > 0.5;
        float tv   = thinX ? local[0] : local[1];   // across the thin face
        float lv   = thinX ? local[1] : local[0];   // along the ladder's width
        float tmin = thinX ? ladder[L_MINX] : ladder[L_MINY];
        float tmax = thinX ? ladder[L_MAXX] : ladder[L_MAXY];
        float lmin = thinX ? ladder[L_MINY] : ladder[L_MINX];
        float lmax = thinX ? ladder[L_MAXY] : ladder[L_MAXX];

        if (tv < tmin - reach || tv > tmax + reach) continue;
        if (lv < lmin - margin || lv > lmax + margin) continue;

        // Vertical overlap: the body spans [local z, local z + hullTop].
        if (local[2] + hullTop < ladder[L_MINZ]) continue;   // whole body below the bottom edge
        if (local[2] > ladder[L_MAXZ] + 16.0) continue;      // feet above the top

        return i;
    }
    return -1;
}

// Moves the local position to HULL_DIST in front of the face on the player's side.
void ClampToFace(const float ladder[L_SIZE], float local[3])
{
    bool thinX = ladder[L_THINX] > 0.5;
    int  t     = thinX ? 0 : 1;
    float tmin = thinX ? ladder[L_MINX] : ladder[L_MINY];
    float tmax = thinX ? ladder[L_MAXX] : ladder[L_MAXY];
    float mid  = (tmin + tmax) * 0.5;

    float side = (local[t] >= mid) ? 1.0 : -1.0;
    float face = (side > 0.0) ? tmax : tmin;

    local[t] = face + side * HULL_DIST;
}

// True if the player is closer to the face than HULL_DIST, on the side they are on.
bool NeedsPushOut(const float ladder[L_SIZE], const float local[3])
{
    bool thinX = ladder[L_THINX] > 0.5;
    int  t     = thinX ? 0 : 1;
    float tmin = thinX ? ladder[L_MINX] : ladder[L_MINY];
    float tmax = thinX ? ladder[L_MAXX] : ladder[L_MAXY];
    float mid  = (tmin + tmax) * 0.5;

    float side = (local[t] >= mid) ? 1.0 : -1.0;
    float face = (side > 0.0) ? tmax : tmin;

    return FloatAbs(local[t] - face) < HULL_DIST;
}

// Puts the player on the top surface of the ladder, centred across its thickness.
// Called when a climbing player reaches the top, so they can step off over it.
void LiftOntoTop(const float ladder[L_SIZE], float local[3])
{
    bool thinX = ladder[L_THINX] > 0.5;
    int  t     = thinX ? 0 : 1;
    float tmin = thinX ? ladder[L_MINX] : ladder[L_MINY];
    float tmax = thinX ? ladder[L_MAXX] : ladder[L_MAXY];

    local[t] = (tmin + tmax) * 0.5;
    local[2] = ladder[L_MAXZ] + 2.0;   // just above the top edge so they land on it
}

bool CanClimb(int client)
{
    int team = GetClientTeam(client);

    if (team == 3) // Infected
    {
        if (GetEntProp(client, Prop_Send, "m_isGhost") == 1)
            return false;
        return true;
    }

    if (team != 2) // Survivor only past this point
        return false;

    if (GetEntProp(client, Prop_Send, "m_isIncapacitated") == 1)
        return false;

    static const char attackerProps[5][24] =
    {
        "m_pounceAttacker", "m_tongueOwner", "m_pummelAttacker", "m_jockeyAttacker", "m_carryAttacker"
    };

    for (int i = 0; i < sizeof(attackerProps); i++)
    {
        if (GetEntPropEnt(client, Prop_Send, attackerProps[i]) > 0)
            return false;
    }

    return true;
}

void StopClimb(int client)
{
    g_bClimbing[client] = false;
    if (IsClientInGame(client))
        SetEntityGravity(client, 1.0);
}

public void OnGameFrame()
{
    if (!g_cvEnabled.BoolValue || g_Ladders == null || g_Ladders.Length == 0)
        return;

    float speed  = g_cvSpeed.FloatValue;
    float margin = g_cvMargin.FloatValue;
    float now    = GetGameTime();

    for (int client = 1; client <= MaxClients; client++)
    {
        if (!IsClientInGame(client) || !IsPlayerAlive(client) || !CanClimb(client))
        {
            if (g_bClimbing[client])
                StopClimb(client);
            continue;
        }

        float pos[3], maxs[3], local[3], ladder[L_SIZE];
        GetClientAbsOrigin(client, pos);
        GetEntPropVector(client, Prop_Send, "m_vecMaxs", maxs);

        int  idx      = FindLadderAt(pos, maxs[2], margin, local, ladder);
        bool inLadder = (idx != -1);

        int  buttons  = GetClientButtons(client);
        bool wantUp   = (buttons & IN_FORWARD) != 0;
        bool wantDown = (buttons & IN_BACK) != 0;
        bool jump     = (buttons & IN_JUMP) != 0;
        bool onGround = (GetEntityFlags(client) & FLAG_ONGROUND) != 0;

        // Height of the ladder's top edge (only meaningful when inLadder).
        float topZ = inLadder ? (ladder[L_OZ] + ladder[L_MAXZ]) : 0.0;

        if (g_bClimbing[client])
        {
            // Left the ladder, jumped, or landed without pressing up: let go.
            if (!inLadder || jump || (onGround && !wantUp))
            {
                StopClimb(client);
                if (jump)
                    g_fNoClimbUntil[client] = now + 0.5;
                continue;
            }

            // Reached the top while pressing up: step onto the top surface.
            if (wantUp && pos[2] >= topZ - 2.0)
            {
                StopClimb(client);
                LiftOntoTop(ladder, local);

                float top[3], zero[3];
                ToWorld(ladder, local, top);
                TeleportEntity(client, top, NULL_VECTOR, zero);
                continue;
            }

            float vel[3];
            vel[2] = wantUp ? speed : (wantDown ? -speed : 0.0);

            // Keep the player in front of the face so they cannot pass into the ladder.
            ClampToFace(ladder, local);
            float target[3];
            ToWorld(ladder, local, target);
            bool moveIt = GetVectorDistance(target, pos) > 0.5;

            TeleportEntity(client, moveIt ? target : NULL_VECTOR, NULL_VECTOR, vel);
        }
        else
        {
            // Grab only from below the top, so a player who reached the top is not pulled back on.
            bool below = inLadder && (pos[2] < topZ - 24.0);
            bool start = below && !jump && now >= g_fNoClimbUntil[client]
                         && (wantUp || (wantDown && !onGround));

            if (start)
            {
                g_bClimbing[client] = true;
                SetEntityGravity(client, 0.0);

                float vel[3];
                vel[2] = wantUp ? speed : -speed;

                ClampToFace(ladder, local);
                float target[3];
                ToWorld(ladder, local, target);

                TeleportEntity(client, target, NULL_VECTOR, vel);
                continue;
            }

            // Not climbing and below the top: stop the player walking into the face.
            // Players standing on the top are left alone so they can walk off.
            if (inLadder && pos[2] < topZ - 8.0 && NeedsPushOut(ladder, local))
            {
                ClampToFace(ladder, local);
                float target[3];
                ToWorld(ladder, local, target);
                TeleportEntity(client, target, NULL_VECTOR, NULL_VECTOR);
            }
        }
    }
}
