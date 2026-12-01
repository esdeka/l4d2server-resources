/*=======================================================================================
	Plugin Info:

*	Name	:	Survivor Chat Select
*	Author	:	mi123645
*	Descrp	:	This plugin allows players to change their character or model
*	Link	:	https://forums.alliedmods.net/showthread.php?t=107121

*   Edits by:   DeathChaos25
*	Descrp	:	Compatibility with fakezoey plugin added
*   Link    :   https://forums.alliedmods.net/showthread.php?t=258189

*   Edits by:   Cookie
*	Descrp	:	Support for cookies added

*   Edits by:   Merudo
*	Descrp	:	Fixed bugs with misplaced weapon models after selecting a survivor & added admin menu support (!sm_admin)
*   Link    :   "https://forums.alliedmods.net/showthread.php?p=2399150#post2399150"

*   Edits by:   Claude (Anthropic)
*	Descrp	:	Migrated persistent storage from SourceMod client cookies (clientprefs.sqlite)
*				to a dedicated KeyValues file in data/, keyed by SteamID64. Includes a
*				one-time automatic migration from legacy cookie data so no player loses
*				their saved character.
*				Fixed: Timer_LoadCharacter() (auto-restore on spawn/AFK-return) wasn't
*				calling ReEquipWeapons() after SetEntityModel(), unlike SurvivorChange(),
*				leaving the weapon visually misplaced after returning from idle.
*
*   Edits by:   Claude (Anthropic) - v1.7.2
*	Descrp	:	Avoid repeated characters: a manual change or a saved-character restore now swaps characters
*				with the survivor that already uses it (auto-restore never takes it from another human).
*				Character index + model are applied together and only if the model is precached (otherwise a
*				survivor could end up with the new index but the old model = offset animations).
*				Auto-restore runs a second, verify-only check 1.5s after spawn (only acts if the engine
*				overwrote the saved character). Saved player name is sanitized (quotes could
*				break the .cfg), saved character index is validated (0-7), sm_scs from the server console no
*				longer errors, and the admin menu reports an invalid target to the admin.
*				ReEquipWeapons() no longer aborts when there is no active weapon at that instant (that left every
*				weapon mounted to the old model, i.e. stuck at the model pivot / "at the feet").

========================================================================================*/
#pragma semicolon 1
#define PLUGIN_VERSION "1.7.2"
#define PLUGIN_NAME "Survivor Chat Character Select Menu"
#define PLUGIN_PREFIX "\x01[\x04SCS\x01]"

#include <multicolors>
#include <sourcemod>
#include <sdktools>
#include <clientprefs>
#include <adminmenu>

#pragma newdecls required

TopMenu hTopMenu;

ConVar convarSpawn;
ConVar convarAdminsOnly;
ConVar convarCookies;

#define MODEL_BILL "models/survivors/survivor_namvet.mdl"
#define MODEL_FRANCIS "models/survivors/survivor_biker.mdl"
#define MODEL_LOUIS "models/survivors/survivor_manager.mdl"
#define MODEL_ZOEY "models/survivors/survivor_teenangst.mdl"

#define MODEL_NICK "models/survivors/survivor_gambler.mdl"
#define MODEL_ROCHELLE "models/survivors/survivor_producer.mdl"
#define MODEL_COACH "models/survivors/survivor_coach.mdl"
#define MODEL_ELLIS "models/survivors/survivor_mechanic.mdl"

#define NICK 0
#define ROCHELLE 1
#define COACH 2
#define ELLIS 3
#define BILL 4
#define ZOEY 5
#define FRANCIS 6
#define LOUIS 7

int g_iSelectedClient[MAXPLAYERS+1];

char survivor_names[8][] = {"Nick", "Rochelle", "Coach", "Ellis", "Bill", "Zoey", "Francis", "Louis"};

// Legacy cookie handles: kept ONLY to migrate old data once. No longer written to.
Handle g_hClientID;
Handle g_hClientModel;

// New persistent storage: KeyValues file in data/, keyed by SteamID64.
Handle g_hKvData;
char g_sDataPath[PLATFORM_MAX_PATH];

public Plugin myinfo =
{
	name = PLUGIN_NAME,
	author = "DeatChaos25, Mi123456, & Merudo modded by Huckster,Nico_Okasi",
	description = "Select a survivor character by typing their name or csm in to chat.",
	version = PLUGIN_VERSION,
	url = ""
}

public void OnPluginStart()  
{  
    LoadTranslations("survivor_chat_select.phrases");
	
	// Legacy cookies: registered only so we can read old cached values once per client
	// and migrate them into the new KeyValues store. We never write to these again.
	g_hClientID = RegClientCookie("Player_Character", "Legacy: player's default character ID (migrated to KeyValues).", CookieAccess_Protected);
	g_hClientModel = RegClientCookie("Player_Model", "Legacy: player's default character model (migrated to KeyValues).", CookieAccess_Protected);

	BuildPath(Path_SM, g_sDataPath, sizeof(g_sDataPath), "data/survivor_chat_csm_data.cfg");
	LoadCharacterData();

	RegConsoleCmd("sm_zoey", ZoeyUse, "Changes your survivor character into Zoey");  
	RegConsoleCmd("sm_nick", NickUse, "Changes your survivor character into Nick");  
	RegConsoleCmd("sm_ellis", EllisUse, "Changes your survivor character into Ellis");  
	RegConsoleCmd("sm_coach", CoachUse, "Changes your survivor character into Coach");  
	RegConsoleCmd("sm_rochelle", RochelleUse, "Changes your survivor character into Rochelle");  
	RegConsoleCmd("sm_bill", BillUse, "Changes your survivor character into Bill");  
	RegConsoleCmd("sm_francis", BikerUse, "Changes your survivor character into Francis");  
	RegConsoleCmd("sm_louis", LouisUse, "Changes your survivor character into Louis");  
	
	RegConsoleCmd("sm_z", ZoeyUse, "Changes your survivor character into Zoey");
	RegConsoleCmd("sm_n", NickUse, "Changes your survivor character into Nick");
	RegConsoleCmd("sm_e", EllisUse, "Changes your survivor character into Ellis");
	RegConsoleCmd("sm_c", CoachUse, "Changes your survivor character into Coach");
	RegConsoleCmd("sm_r", RochelleUse, "Changes your survivor character into Rochelle");
	RegConsoleCmd("sm_b", BillUse, "Changes your survivor character into Bill");
	RegConsoleCmd("sm_f", BikerUse, "Changes your survivor character into Francis");
	RegConsoleCmd("sm_l", LouisUse, "Changes your survivor character into Louis");
	
	RegAdminCmd("sm_scs", InitiateMenuAdmin, ADMFLAG_ROOT, "Brings up a menu to change a client's characters");
	RegConsoleCmd("sm_csm", ShowMenu, "Brings up a menu to select a client's character");
	
	HookEvent("player_spawn", Event_PlayerSpawn, EventHookMode_Post);
	HookEvent("player_bot_replace", Event_PlayerToBot, EventHookMode_Post);

	convarAdminsOnly = CreateConVar("sc_csm_admins_only", "0", "Changes access to the sm_csm and sm_scs command. 0:Everyone, 1=Admins only.", 0, true, 0.0, true, 1.0);			
	convarSpawn	= CreateConVar("sc_csm_botschange", "1", "Change new bots to least prevalent survivor? 1:Enable, 0:Disable", 0, true, 0.0, true, 1.0);
	convarCookies = CreateConVar("sc_csm_cookies", "1", "Store a player's survivor? 1:Enable, 0:Disable", 0, true, 0.0, true, 1.0);
	
	AutoExecConfig(true, "survivor_chat_csm");
	
	/* Account for late loading */
	TopMenu topmenu;
	if (LibraryExists("adminmenu") && ((topmenu = GetAdminTopMenu()) != null))
	{
		OnAdminMenuReady(topmenu);
	}
}

public void OnPluginEnd()
{
	// Safety net: make sure the last change is on disk even if it wasn't flushed yet.
	SaveCharacterData();
	delete g_hKvData;
}

// *********************************************************************************
// Persistent storage (KeyValues in data/, keyed by SteamID64)
// *********************************************************************************

void LoadCharacterData()
{
	delete g_hKvData; // delete on a null Handle is safe, no need to check first
	g_hKvData = CreateKeyValues("SurvivorChatCSM");

	if (FileExists(g_sDataPath) && !FileToKeyValues(g_hKvData, g_sDataPath))
	{
		LogError("[SCS] No se pudo leer %s, se usara un almacenamiento vacio en memoria.", g_sDataPath);
	}
}

void SaveCharacterData()
{
	if (g_hKvData == null) return;

	if (!KeyValuesToFile(g_hKvData, g_sDataPath))
	{
		LogError("[SCS] No se pudo escribir en %s (revisa permisos de la carpeta data/).", g_sDataPath);
	}
}

// Called right after a player changes character. Writes/creates their node and flushes to disk.
// Character changes only happen when a player types a command, so a disk write here is cheap
// and guarantees the file is never left stale if the server crashes instead of shutting down cleanly.
void SaveClientCharacter(int client, int prop, const char[] model)
{
	if (IsFakeClient(client) || !IsClientAuthorized(client)) return;

	char sSteamID[32], sName[MAX_NAME_LENGTH];
	if (!GetClientAuthId(client, AuthId_SteamID64, sSteamID, sizeof(sSteamID))) return;

	GetClientName(client, sName, sizeof(sName));
	// Las comillas y barras invertidas en un valor KeyValues pueden dejar el archivo ilegible al releerlo.
	ReplaceString(sName, sizeof(sName), "\"", "'");
	ReplaceString(sName, sizeof(sName), "\\", "/");

	KvRewind(g_hKvData);
	if (KvJumpToKey(g_hKvData, sSteamID, true))
	{
		KvSetString(g_hKvData, "name", sName); // solo para que el .cfg sea legible al inspeccionarlo
		KvSetNum(g_hKvData, "character", prop);
		KvSetString(g_hKvData, "model", model);
		KvGoBack(g_hKvData);
	}
	SaveCharacterData();
}

// Reads a player's saved character from the KeyValues store. Returns true if a valid entry was found.
bool LoadClientCharacter(int client, int &prop, char[] model, int maxlength)
{
	char sSteamID[32];
	if (!IsClientAuthorized(client) || !GetClientAuthId(client, AuthId_SteamID64, sSteamID, sizeof(sSteamID)))
		return false;

	bool found = false;
	KvRewind(g_hKvData);
	if (KvJumpToKey(g_hKvData, sSteamID))
	{
		prop = KvGetNum(g_hKvData, "character", -1);
		KvGetString(g_hKvData, "model", model, maxlength);
		KvGoBack(g_hKvData);
		found = (prop >= NICK && prop <= LOUIS && strlen(model) > 0);
	}
	return found;
}

// One-time migration path: only reached when a client has no node yet in the new store.
// Reads the legacy cookie (if cached), applies it, and immediately persists it into the
// KeyValues file so this branch is never hit again for that player.
bool MigrateLegacyCookie(int client, int &prop, char[] model, int maxlength)
{
	if (!AreClientCookiesCached(client)) return false;

	char sID[4];
	GetClientCookie(client, g_hClientID, sID, sizeof(sID));
	GetClientCookie(client, g_hClientModel, model, maxlength);

	if (strlen(sID) == 0 || strlen(model) == 0) return false;

	prop = StringToInt(sID);
	if (prop < NICK || prop > LOUIS) return false;
	SaveClientCharacter(client, prop, model);
	return true;
}

// *********************************************************************************
// Character Select functions
// *********************************************************************************	

public Action NickUse(int client, int args)
{
	SurvivorChange(client, NICK, MODEL_NICK, "Nick");
	return Plugin_Continue;	
}
public Action EllisUse(int client, int args)  
{
	SurvivorChange(client, ELLIS, MODEL_ELLIS, "Ellis");
	return Plugin_Continue;	
}

public Action CoachUse(int client, int args)
{
	SurvivorChange(client, COACH, MODEL_COACH, "Coach");
	return Plugin_Continue;	
}

public Action RochelleUse(int client, int args)  
{  
	SurvivorChange(client, ROCHELLE, MODEL_ROCHELLE, "Rochelle");	
	return Plugin_Continue;
} 
 
public Action BillUse(int client, int args)
{
	SurvivorChange(client, BILL, MODEL_BILL, "Bill");
	return Plugin_Continue;
}

public Action ZoeyUse(int client, int args)
{
	SurvivorChange(client, ZOEY, MODEL_ZOEY, "Zoey");
	return Plugin_Continue;	
}
 
public Action BikerUse(int client, int args)  
{  
	SurvivorChange(client, FRANCIS, MODEL_FRANCIS, "Francis");	
	return Plugin_Continue;
} 
 
public Action LouisUse(int client, int args)
{
	SurvivorChange(client, LOUIS, MODEL_LOUIS, "Louis");
	return Plugin_Continue;
}

// Function changes the survivor
void SurvivorChange(int client, int prop, char[] model, char[] name, bool save = true)
{
	if (!IsSurvivor(client))
	{
		CPrintToChat(client, "{default}%t", "Must_Be_Survivor");
		return;
	}

	// Evita personajes repetidos: si otro survivor ya usa este personaje, intercambian.
	// Si el cambio no se pudo aplicar (modelo sin precachear) no se guarda ni se avisa.
	if (!SetSurvivorCharacter(client, prop, model, name, true))
	{
		return;
	}
	
	if (convarCookies.BoolValue && save)
	{
		SaveClientCharacter(client, prop, model);
		CPrintToChat(client, "{default}%t", "Default_Character_Set", name);
	}
}
	
public void OnMapStart()
{
	SetConVarInt(FindConVar("precache_all_survivors"), 1);
	
	if (!IsModelPrecached("models/survivors/survivor_teenangst.mdl"))
		PrecacheModel("models/survivors/survivor_teenangst.mdl", false); 
	if (!IsModelPrecached("models/survivors/survivor_biker.mdl"))     
		PrecacheModel("models/survivors/survivor_biker.mdl", false); 
	if (!IsModelPrecached("models/survivors/survivor_manager.mdl"))
		PrecacheModel("models/survivors/survivor_manager.mdl", false); 
	if (!IsModelPrecached("models/survivors/survivor_namvet.mdl"))
		PrecacheModel("models/survivors/survivor_namvet.mdl", false); 
	if (!IsModelPrecached("models/survivors/survivor_gambler.mdl"))
		PrecacheModel("models/survivors/survivor_gambler.mdl", false); 
	if (!IsModelPrecached("models/survivors/survivor_coach.mdl"))
		PrecacheModel("models/survivors/survivor_coach.mdl", false); 
	if (!IsModelPrecached("models/survivors/survivor_mechanic.mdl"))
		PrecacheModel("models/survivors/survivor_mechanic.mdl", false); 
	if (!IsModelPrecached("models/survivors/survivor_producer.mdl"))
		PrecacheModel("models/survivors/survivor_producer.mdl", false); 
}

bool IsSurvivor(int client)
{
	if(client > 0 && client <= MaxClients && IsClientInGame(client) && GetClientTeam(client) == 2)
	{
		return true;
	}
	return false;
}

// *********************************************************************************
// Character Select menu
// *********************************************************************************

/* This Admin Menu was taken from csm, all credits go to Mi123645 */ 
public Action InitiateMenuAdmin(int client, int args)  
{ 
	if (client == 0)  
	{ 
		ReplyToCommand(client, "Menu is in-game only.");
		return Plugin_Handled;
	} 
	
	char name[MAX_NAME_LENGTH]; char number[10]; 
	
	Handle menu = CreateMenu(ShowMenu2);
	SetMenuTitle(menu, "Select a client:");
	
	for (int i = 1; i <= MaxClients; i++)
	{
		if (!IsClientInGame(i)) continue;
		if (GetClientTeam(i) != 2) continue;
		//if (i == client) continue;
		
		Format(name, sizeof(name), "%N", i);
		Format(number, sizeof(number), "%i", i);
		AddMenuItem(menu, number, name);
	}
	
	SetMenuExitButton(menu, true);
	DisplayMenu(menu, client, MENU_TIME_FOREVER);
	return Plugin_Continue;
} 

public int ShowMenu2(Handle menu, MenuAction action, int client, int param2)  
{ 
	switch (action)  
	{ 
		case MenuAction_Select:  
		{ 
			char number[4]; 
			GetMenuItem(menu, param2, number, sizeof(number)); 
			
			g_iSelectedClient[client] = StringToInt(number);

			ShowMenuAdmin(client, 0);
		}
		case MenuAction_Cancel: 
		{ 
			if (param2 == MenuCancel_ExitBack && hTopMenu != INVALID_HANDLE)
			{
				DisplayTopMenu(hTopMenu, client, TopMenuPosition_LastCategory);
			}
		}
		case MenuAction_End:  
		{ 
			CloseHandle(menu); 
		}
	}
	return 0;	
} 

public Action ShowMenuAdmin(int client, int args)  
{ 
    char sMenuEntry[8], sBuffer[32]; 
    
    Handle menu = CreateMenu(CharMenuAdmin); 
    SetMenuTitle(menu, "%t", "Choose_Character"); // Tarjima kaliti
    
    // Personaj nomlarini tarjima bilan qo'shish
    IntToString(NICK, sMenuEntry, sizeof(sMenuEntry)); 
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Nick");
    AddMenuItem(menu, sMenuEntry, sBuffer); 
    
    IntToString(ROCHELLE, sMenuEntry, sizeof(sMenuEntry)); 
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Rochelle");
    AddMenuItem(menu, sMenuEntry, sBuffer); 
    
    IntToString(COACH, sMenuEntry, sizeof(sMenuEntry)); 
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Coach");
    AddMenuItem(menu, sMenuEntry, sBuffer); 
    
    IntToString(ELLIS, sMenuEntry, sizeof(sMenuEntry)); 
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Ellis");
    AddMenuItem(menu, sMenuEntry, sBuffer); 
    
    IntToString(BILL, sMenuEntry, sizeof(sMenuEntry)); 
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Bill");
    AddMenuItem(menu, sMenuEntry, sBuffer);     
    
    IntToString(ZOEY, sMenuEntry, sizeof(sMenuEntry)); 
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Zoey");
    AddMenuItem(menu, sMenuEntry, sBuffer); 
    
    IntToString(FRANCIS, sMenuEntry, sizeof(sMenuEntry)); 
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Francis");
    AddMenuItem(menu, sMenuEntry, sBuffer); 
    
    IntToString(LOUIS, sMenuEntry, sizeof(sMenuEntry)); 
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Louis");
    AddMenuItem(menu, sMenuEntry, sBuffer); 
    
    SetMenuExitButton(menu, true);
    DisplayMenu(menu, client, MENU_TIME_FOREVER);
    return Plugin_Continue;
}

public int CharMenuAdmin(Handle menu, MenuAction action, int client, int param2)  
{ 
	switch (action)  
	{ 
		case MenuAction_Select:  
		{ 
			char item[8]; 
			GetMenuItem(menu, param2, item, sizeof(item)); 
			
			int target = g_iSelectedClient[client];
			if (!IsSurvivor(target))
			{
				CPrintToChat(client, "{default}%t", "Must_Be_Survivor");
				return 0;
			}
			
			switch(StringToInt(item))
			{
				case NICK: {SurvivorChange(g_iSelectedClient[client], NICK, MODEL_NICK, "Nick",false);}
				case ROCHELLE: {SurvivorChange(g_iSelectedClient[client], ROCHELLE, MODEL_ROCHELLE,	"Rochelle",false);}
				case COACH: {SurvivorChange(g_iSelectedClient[client], COACH, MODEL_COACH, "Coach",false);}
				case ELLIS: {SurvivorChange(g_iSelectedClient[client], ELLIS, MODEL_ELLIS, "Ellis",false);}
				case BILL: {SurvivorChange(g_iSelectedClient[client], BILL, MODEL_BILL, "Bill",false);}
				case ZOEY: {SurvivorChange(g_iSelectedClient[client], ZOEY, MODEL_ZOEY, "Zoey",false);}
				case FRANCIS: {SurvivorChange(g_iSelectedClient[client], FRANCIS, MODEL_FRANCIS, "Francis",false);}
				case LOUIS: {SurvivorChange(g_iSelectedClient[client], LOUIS, MODEL_LOUIS, "Louis", false);}
			}
		}
		case MenuAction_Cancel: {} 
		case MenuAction_End: {CloseHandle(menu);} 
	}
	return 0;
} 

public Action ShowMenu(int client, int args)
{
    if (client == 0)
    {
        ReplyToCommand(client, "%t", "Menu_Only_Ingame");
        return Plugin_Continue;
    }
    if (GetClientTeam(client) != 2)
    {
        ReplyToCommand(client, "%t", "Menu_Only_Survivors");
        return Plugin_Continue;
    }
    if (!IsPlayerAlive(client)) 
    {
        ReplyToCommand(client, "%t", "Must_Be_Alive");
        return Plugin_Continue;
    }
    if (GetUserFlagBits(client) == 0 && convarAdminsOnly.BoolValue)
    {
        ReplyToCommand(client, "%t", "Admins_Only");
        return Plugin_Continue;
    }

    char sMenuEntry[8], sBuffer[32];
    Handle menu = CreateMenu(CharMenu);
    SetMenuTitle(menu, "%t", "Choose_Character"); // Tarjima kaliti

    // Personaj nomlarini tarjima bilan qo'shish
    IntToString(NICK, sMenuEntry, sizeof(sMenuEntry));
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Nick");
    AddMenuItem(menu, sMenuEntry, sBuffer);

    IntToString(ROCHELLE, sMenuEntry, sizeof(sMenuEntry));
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Rochelle");
    AddMenuItem(menu, sMenuEntry, sBuffer);

    IntToString(COACH, sMenuEntry, sizeof(sMenuEntry));
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Coach");
    AddMenuItem(menu, sMenuEntry, sBuffer);

    IntToString(ELLIS, sMenuEntry, sizeof(sMenuEntry));
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Ellis");
    AddMenuItem(menu, sMenuEntry, sBuffer);

    IntToString(BILL, sMenuEntry, sizeof(sMenuEntry));
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Bill");
    AddMenuItem(menu, sMenuEntry, sBuffer);

    IntToString(ZOEY, sMenuEntry, sizeof(sMenuEntry));
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Zoey");
    AddMenuItem(menu, sMenuEntry, sBuffer);

    IntToString(FRANCIS, sMenuEntry, sizeof(sMenuEntry));
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Francis");
    AddMenuItem(menu, sMenuEntry, sBuffer);

    IntToString(LOUIS, sMenuEntry, sizeof(sMenuEntry));
    Format(sBuffer, sizeof(sBuffer), "%t", "Character_Louis");
    AddMenuItem(menu, sMenuEntry, sBuffer);

    SetMenuExitButton(menu, true);
    DisplayMenu(menu, client, MENU_TIME_FOREVER);
    return Plugin_Continue;
}

public int CharMenu(Handle menu, MenuAction action, int param1, int param2) 
{
	switch (action)
	{
		case MenuAction_Select:
		{
			char item[8];
			GetMenuItem(menu, param2, item, sizeof(item));
			
			switch(StringToInt(item))
			{
				case NICK: {NickUse(param1, NICK);}
				case ROCHELLE: {RochelleUse(param1, ROCHELLE);}
				case COACH: {CoachUse(param1, COACH);}
				case ELLIS: {EllisUse(param1, ELLIS);}
				case BILL: {BillUse(param1, BILL);}
				case ZOEY: {ZoeyUse(param1, ZOEY);}
				case FRANCIS: {BikerUse(param1, FRANCIS);}
				case LOUIS: {LouisUse(param1, LOUIS);}
			}
		}

		case MenuAction_Cancel: {} 
		case MenuAction_End: {CloseHandle(menu);}
	}
	return 0;
}

// *********************************************************************************
// Admin Menu entry
// *********************************************************************************

//// Added for admin menu
public void OnAdminMenuReady(Handle aTopMenu)
{
	TopMenu topmenu = TopMenu.FromHandle(aTopMenu);

	/* Block us from being called twice */
	if (topmenu == hTopMenu)
	{
		return;
	}
	
	/* Save the Handle */
	hTopMenu = topmenu;
	
	// Find player's menu ...
	TopMenuObject player_commands = hTopMenu.FindCategory(ADMINMENU_PLAYERCOMMANDS);

	if (player_commands != INVALID_TOPMENUOBJECT)
	{
		AddToTopMenu (hTopMenu, "Select player's survivor", TopMenuObject_Item, InitiateMenuAdmin2, player_commands, "Select player's survivor", ADMFLAG_GENERIC);
	}
}

public void InitiateMenuAdmin2(Handle topmenu, TopMenuAction action, TopMenuObject object_id, int client, char[] buffer, int maxlength)
{
	if (action == TopMenuAction_DisplayOption)
	{
		Format(buffer, maxlength, "Select player's survivor", "", client);
	}
	else if (action == TopMenuAction_SelectOption)
	{
		InitiateMenuAdmin(client, 0);
	}
}
// *********************************************************************************
// Loading saved character on spawn (KeyValues, with legacy cookie migration)
// *********************************************************************************

public void Event_PlayerSpawn(Handle event, const char[] name, bool dontBroadcast)
{
	int client = GetClientOfUserId(GetEventInt(event, "userid"));
	if(client && IsClientInGame(client) && !IsFakeClient(client) && GetClientTeam(client) == 2 && convarCookies.BoolValue)
	{
		int userid = GetClientUserId(client);
		CreateTimer(0.3, Timer_LoadCharacter, userid);
		// 2.a pasada (solo verifica): durante transiciones de mapa el motor puede reasignar el personaje despues de los 0.3s.
		// Solo actua si el personaje/modelo actual ya no coincide con el guardado (ver Timer_VerifyCharacter).
		CreateTimer(1.5, Timer_VerifyCharacter, userid);
	}
}

// 1.a pasada (0.3s tras el spawn): comportamiento original, aplica siempre el personaje guardado y reequipa las armas.
public Action Timer_LoadCharacter(Handle timer, int userid)
{
	LoadSavedCharacter(userid, false);
	return Plugin_Handled;
}

// 2.a pasada (1.5s tras el spawn): solo cambia si el motor u otro plugin modifico el personaje/modelo guardado.
public Action Timer_VerifyCharacter(Handle timer, int userid)
{
	LoadSavedCharacter(userid, true);
	return Plugin_Handled;
}

void LoadSavedCharacter(int userid, bool onlyIfDifferent)
{
	int client = GetClientOfUserId(userid);

	if (!client || !IsClientInGame(client) || IsFakeClient(client) || GetClientTeam(client) != 2 || !convarCookies.BoolValue)
		return;

	int prop;
	char sModel[PLATFORM_MAX_PATH];

	// 1) Ruta normal: el jugador ya tiene su personaje guardado en el KeyValues.
	// 2) Si no hay nada (primer login desde la actualizacion), se intenta migrar la cookie vieja.
	bool loaded = LoadClientCharacter(client, prop, sModel, sizeof(sModel));
	if (!loaded) loaded = MigrateLegacyCookie(client, prop, sModel, sizeof(sModel));

	if (loaded && IsModelPrecached(sModel))
	{
		if (onlyIfDifferent)
		{
			char sCurrent[PLATFORM_MAX_PATH];
			GetClientModel(client, sCurrent, sizeof(sCurrent));

			if (GetEntProp(client, Prop_Send, "m_survivorCharacter") == prop && StrEqual(sCurrent, sModel, false))
				return; // ya coincide, no se tocan las armas
		}

		// SetSurvivorCharacter() llama a ReEquipWeapons(), que corrige el arma mal colocada tras AFK + restauracion de CSM.
		// false: la restauracion automatica nunca le quita su personaje a otro jugador humano.
		SetSurvivorCharacter(client, prop, sModel, survivor_names[prop], false);
	}
	else if (loaded && !onlyIfDifferent) // habia datos pero el modelo ya no es valido (mod/actualizacion cambio rutas)
	{
		CPrintToChat(client, "{default}%t", "Failed_To_Load_Default");
	}
}

// *********************************************************************************
// Bots spawn as survivor with fewest clones
// *********************************************************************************

char survivor_models[8][] = {MODEL_NICK, MODEL_ROCHELLE, MODEL_COACH, MODEL_ELLIS, MODEL_BILL, MODEL_ZOEY, MODEL_FRANCIS, MODEL_LOUIS};
char survivor_commands[8][] = {"sm_nick", "sm_rochelle", "sm_coach", "sm_ellis", "sm_bill", "sm_zoey", "sm_francis", "sm_louis"};

// *********************************************************************************
// Evitar personajes repetidos
// *********************************************************************************

// Devuelve otro survivor que ya use ese personaje (0 = nadie).
int GetSurvivorUsingCharacter(int prop, int ignoreClient)
{
	for (int i = 1; i <= MaxClients; i++)
	{
		if (i == ignoreClient || !IsSurvivor(i)) continue;
		if (GetEntProp(i, Prop_Send, "m_survivorCharacter") == prop) return i;
	}
	return 0;
}

// Aplica personaje + modelo + armas a un survivor.
void ApplyCharacter(int client, int prop, const char[] model, const char[] name)
{
	if (IsFakeClient(client))  // if bot, change name
	{
		SetClientInfo(client, "name", name);
	}

	SetEntProp(client, Prop_Send, "m_survivorCharacter", prop);
	SetEntityModel(client, model);
	ReEquipWeapons(client);
}

// Cambia el personaje evitando repetidos: si otro survivor ya lo usa, intercambian personajes.
// takeFromHumans = false: si quien lo usa es un jugador humano no se cambia nada.
// Devuelve false si no se aplico el cambio.
// Si el modelo no esta precacheado no se toca nada: poner el m_survivorCharacter nuevo con el modelo
// viejo deja al survivor con animaciones desfasadas.
bool SetSurvivorCharacter(int client, int prop, const char[] model, const char[] name, bool takeFromHumans)
{
	if (!IsModelPrecached(model))
	{
		LogError("[SCS] El modelo %s no esta precacheado; se omite el cambio de personaje del cliente %d.", model, client);
		return false;
	}

	int other = GetSurvivorUsingCharacter(prop, client);
	if (other > 0)
	{
		if (!takeFromHumans && !IsFakeClient(other))
		{
			return false;
		}

		int oldProp = GetEntProp(client, Prop_Send, "m_survivorCharacter");
		if (oldProp != prop && oldProp >= NICK && oldProp <= LOUIS)
		{
			ApplyCharacter(other, oldProp, survivor_models[oldProp], survivor_names[oldProp]);
		}
	}

	ApplyCharacter(client, prop, model, name);
	return true;
}

public Action Event_PlayerToBot(Handle event, char[] name, bool dontBroadcast)
{
	int player = GetClientOfUserId(GetEventInt(event, "player"));
	int bot = GetClientOfUserId(GetEventInt(event, "bot")); 

	// If bot replace bot (due to bot creation)
	if(player > 0 && GetClientTeam(player)== 2 && IsFakeClient(player) && convarSpawn.BoolValue)
	{
		FakeClientCommand(bot, survivor_commands[GetFewestSurvivor(bot)]);
	}
	return Plugin_Handled;
}

int GetFewestSurvivor(int clientignore = -1)
{
	char Model[128];
	int Survivors[8];

	for (int client=1; client <= MaxClients; client++)
	{
		if (IsClientInGame(client) && GetClientTeam(client) == 2 && client != clientignore)
		{
			GetClientModel(client, Model, 128);
			for (int s = 0; s < 8; s++)
			{
				if (StrEqual(Model, survivor_models[s])) Survivors[s] = Survivors[s] + 1;
			}
		}
	}
	
	int minS = 1;
	int min = 9999;
	
	for (int s = 0; s < 8; s++)
	{
		if (Survivors[s] < min)
		{
			minS = s;
			min = Survivors[s];
		}
	}
	return minS;
}

// *********************************************************************************
// Reequip weapons functions
// *********************************************************************************

enum
{
	iClip = 0,
	iAmmo,
	iUpgrade,
	iUpAmmo,
};

// ------------------------------------------------------------------
// Save weapon details, remove weapon, create new weapons with exact same properties
// Needed otherwise there will be animation bugs after switching characters due to different weapon mount points
// ------------------------------------------------------------------
void ReEquipWeapons(int client)
{
	// Don't bother with the weapon fix if dead. If unarmed there is simply nothing to re-equip below.
	// Antes tambien se salia aqui si no habia arma activa en ese instante (p. ej. justo tras un spawn o transicion),
	// dejando SIN corregir el resto de armas del inventario: quedaban ancladas al modelo anterior (pegadas al pivote).
	if (!IsPlayerAlive(client)) return;

	int iSlot0 = GetPlayerWeaponSlot(client, 0);
	int iSlot1 = GetPlayerWeaponSlot(client, 1);
	int iSlot2 = GetPlayerWeaponSlot(client, 2);
	int iSlot3 = GetPlayerWeaponSlot(client, 3);
	int iSlot4 = GetPlayerWeaponSlot(client, 4);
	
	char sWeapon[64];
	sWeapon[0] = '\0';
	GetClientWeapon(client, sWeapon, sizeof(sWeapon));
	
	//  Protection against grenade duplication exploit (throwing grenade then quickly changing character)
	if (iSlot2 > 0 && strcmp(sWeapon, "weapon_vomitjar", true) && strcmp(sWeapon, "weapon_pipe_bomb", true) && strcmp(sWeapon, "weapon_molotov", true))
	{
		GetEdictClassname(iSlot2, sWeapon, 64);
		DeletePlayerSlot(client, iSlot2);
		CheatCommand(client, "give", sWeapon, "");
	}
	if (iSlot3 > 0)
	{
		GetEdictClassname(iSlot3, sWeapon, 64);
		DeletePlayerSlot(client, iSlot3);
		CheatCommand(client, "give", sWeapon, "");
	}
	if (iSlot4 > 0)
	{
		GetEdictClassname(iSlot4, sWeapon, 64);
		DeletePlayerSlot(client, iSlot4);
		CheatCommand(client, "give", sWeapon, "");
	}
	if (iSlot1 > 0) ReEquipSlot1(client, iSlot1);
	if (iSlot0 > 0) ReEquipSlot0(client, iSlot0);
}

// --------------------------------------
// Extra work to save/load ammo details
// --------------------------------------
void ReEquipSlot0(int client, int iSlot0)
{
	int iWeapon0[4];
	char sWeapon[64];
	
	GetEdictClassname(iSlot0, sWeapon, 64);
		
	iWeapon0[iClip] = GetEntProp(iSlot0, Prop_Send, "m_iClip1", 4);
	iWeapon0[iAmmo] = GetClientAmmo(client, sWeapon);
	iWeapon0[iUpgrade] = GetEntProp(iSlot0, Prop_Send, "m_upgradeBitVec", 4);
	iWeapon0[iUpAmmo] = GetEntProp(iSlot0, Prop_Send, "m_nUpgradedPrimaryAmmoLoaded", 4);
		
	DeletePlayerSlot(client, iSlot0);
	CheatCommand(client, "give", sWeapon, "");
		
	iSlot0 = GetPlayerWeaponSlot(client, 0);
	if (iSlot0 > 0)
	{
		SetEntProp(iSlot0, Prop_Send, "m_iClip1", iWeapon0[iClip], 4);
		SetClientAmmo(client, sWeapon, iWeapon0[iAmmo]);
		SetEntProp(iSlot0, Prop_Send, "m_upgradeBitVec", iWeapon0[iUpgrade], 4);
		SetEntProp(iSlot0, Prop_Send, "m_nUpgradedPrimaryAmmoLoaded", iWeapon0[iUpAmmo], 4);
	}
}

// --------------------------------------
// Extra work to identify melee weapon, & save/load ammo details
// --------------------------------------
void ReEquipSlot1(int client, int iSlot1)
{
	char className[64];
	char modelName[64];
	
	char sWeapon[64];
	sWeapon[0] = '\0';
	int Ammo = -1;
	int iSlot = -1;
	
	GetEdictClassname(iSlot1, className, sizeof(className));
	
	// Try to find weapon name without models
	if (!strcmp(className, "weapon_melee", true))
	{	
		GetEntPropString(iSlot1, Prop_Data, "m_strMapSetScriptName", sWeapon, 64);
	}
	else if (strcmp(className, "weapon_pistol", true)) 
	{
		GetEdictClassname(iSlot1, sWeapon, 64);
	}
	
	// IF model checking is required
	if (sWeapon[0] == '\0')
	{
		GetEntPropString(iSlot1, Prop_Data, "m_ModelName", modelName, sizeof(modelName));

		if (StrContains(modelName, "v_pistolA.mdl", true) != -1) sWeapon = "weapon_pistol";
		else if (StrContains(modelName, "v_dual_pistolA.mdl", true) != -1) sWeapon = "dual_pistol";
		else if (StrContains(modelName, "v_desert_eagle.mdl", true) != -1) sWeapon = "weapon_pistol_magnum";
		else if (StrContains(modelName, "v_bat.mdl", true) != -1) sWeapon = "baseball_bat";
		else if (StrContains(modelName, "v_cricket_bat.mdl", true) != -1) sWeapon = "cricket_bat";
		else if (StrContains(modelName, "v_crowbar.mdl", true) != -1) sWeapon = "crowbar";
		else if (StrContains(modelName, "v_fireaxe.mdl", true) != -1) sWeapon = "fireaxe";
		else if (StrContains(modelName, "v_katana.mdl", true) != -1) sWeapon = "katana";
		else if (StrContains(modelName, "v_golfclub.mdl", true) != -1) sWeapon = "golfclub";
		else if (StrContains(modelName, "v_machete.mdl", true) != -1) sWeapon = "machete";
		else if (StrContains(modelName, "v_tonfa.mdl", true) != -1) sWeapon = "tonfa";
		else if (StrContains(modelName, "v_electric_guitar.mdl", true) != -1) sWeapon = "electric_guitar";
		else if (StrContains(modelName, "v_frying_pan.mdl", true) != -1) sWeapon = "frying_pan";
		else if (StrContains(modelName, "v_knife_t.mdl", true) != -1) sWeapon = "knife";
		else if (StrContains(modelName, "v_chainsaw.mdl", true) != -1) sWeapon = "weapon_chainsaw";
		else if (StrContains(modelName, "v_riotshield.mdl", true) != -1) sWeapon = "alliance_shield";
		else if (StrContains(modelName, "v_fubar.mdl", true) != -1) sWeapon = "fubar";
		else if (StrContains(modelName, "v_paintrain.mdl", true) != -1) sWeapon = "nail_board";
		else if (StrContains(modelName, "v_sledgehammer.mdl", true) != -1) sWeapon = "sledgehammer";
		else if (StrContains(modelName, "v_shovel.mdl", true) != -1) sWeapon = "shovel";
		else if (StrContains(modelName, "v_pitchfork.mdl", true) != -1) sWeapon = "pitchfork";
	}

	// IF Weapon properly identified, save then delete then reequip
	if (sWeapon[0] != '\0')
	{
		// IF Weapon uses ammo, save it
		if (!strcmp(sWeapon, "dual_pistol", true) || !strcmp(sWeapon, "weapon_pistol", true)
		|| !strcmp(sWeapon, "weapon_pistol_magnum", true) || !strcmp(sWeapon, "weapon_chainsaw", true))
		{
			Ammo = GetEntProp(iSlot1, Prop_Send, "m_iClip1", 4);
		}
	
		DeletePlayerSlot(client, iSlot1);
		
		// Reequip weapon (special code for dual pistols)
		if (!strcmp(sWeapon, "dual_pistol", true))
		{
			 CheatCommand(client, "give", "weapon_pistol", "");
			 CheatCommand(client, "give", "weapon_pistol", "");
		}
		else CheatCommand(client, "give", sWeapon, "");
		
		// Restore ammo
		if (Ammo >= 0)
		{
			iSlot = GetPlayerWeaponSlot(client, 1);
			if (iSlot > 0) SetEntProp(iSlot, Prop_Send, "m_iClip1", Ammo, 4);
		}
	}
}

void DeletePlayerSlot(int client, int weapon)
{
	if(RemovePlayerItem(client, weapon)) AcceptEntityInput(weapon, "Kill");
}

void CheatCommand(int client, const char[] command, const char[] argument1, const char[] argument2)
{
	int userFlags = GetUserFlagBits(client);
	SetUserFlagBits(client, ADMFLAG_GENERIC);
	int flags = GetCommandFlags(command);
	SetCommandFlags(command, flags & ~FCVAR_CHEAT);
	FakeClientCommand(client, "%s %s %s", command, argument1, argument2);
	SetCommandFlags(command, flags);
	SetUserFlagBits(client, userFlags);
}

// *********************************************************************************
// Get/Set ammo
// *********************************************************************************

int GetClientAmmo(int client, char[] weapon)
{
	int weapon_offset = GetWeaponOffset(weapon);
	int iAmmoOffset = FindSendPropInfo("CTerrorPlayer", "m_iAmmo");
	
	return weapon_offset > 0 ? GetEntData(client, iAmmoOffset+weapon_offset) : 0;
}

void SetClientAmmo(int client, char[] weapon, int count)
{
	int weapon_offset = GetWeaponOffset(weapon);
	int iAmmoOffset = FindSendPropInfo("CTerrorPlayer", "m_iAmmo");
	
	if (weapon_offset > 0) SetEntData(client, iAmmoOffset+weapon_offset, count);
}

int GetWeaponOffset(char[] weapon)
{
	int weapon_offset;

	if (StrEqual(weapon, "weapon_rifle") || StrEqual(weapon, "weapon_rifle_sg552") || StrEqual(weapon, "weapon_rifle_desert") || StrEqual(weapon, "weapon_rifle_ak47"))
	{
		weapon_offset = 12;
	}
	else if (StrEqual(weapon, "weapon_rifle_m60"))
	{
		weapon_offset = 24;
	}
	else if (StrEqual(weapon, "weapon_smg") || StrEqual(weapon, "weapon_smg_silenced") || StrEqual(weapon, "weapon_smg_mp5"))
	{
		weapon_offset = 20;
	}
	else if (StrEqual(weapon, "weapon_pumpshotgun") || StrEqual(weapon, "weapon_shotgun_chrome"))
	{
		weapon_offset = 28;
	}
	else if (StrEqual(weapon, "weapon_autoshotgun") || StrEqual(weapon, "weapon_shotgun_spas"))
	{
		weapon_offset = 32;
	}
	else if (StrEqual(weapon, "weapon_hunting_rifle"))
	{
		weapon_offset = 36;
	}
	else if (StrEqual(weapon, "weapon_sniper_scout") || StrEqual(weapon, "weapon_sniper_military") || StrEqual(weapon, "weapon_sniper_awp"))
	{
		weapon_offset = 40;
	}
	else if (StrEqual(weapon, "weapon_grenade_launcher"))
	{
		weapon_offset = 68;
	}

	return weapon_offset;
}