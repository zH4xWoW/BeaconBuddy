-------------------------------------------------------------------------------
-- BeaconBuddy.lua
-- Core logic: party scanning, role detection, round-robin assignment,
-- wave detection via UPDATE_UI_WIDGET, zone gating, and state persistence.
-------------------------------------------------------------------------------

BeaconBuddy = BeaconBuddy or {}
BM_Beacon = BeaconBuddy -- Legacy alias for older macros/tests.
local addon = BeaconBuddy

-- Widget ID for Black Morass wave counter in TBC Classic
local WIDGET_ID          = 3120
local DEFAULT_WAVES      = { 13, 14, 15, 16, 17 }
local ANNOUNCE_PREFIX    = "[BeaconBuddy]"

-- The Black Morass zone name and instance map ID in TBC Classic
local BLACK_MORASS_ZONE_NAME = "The Black Morass"
local BLACK_MORASS_MAP_ID    = 269  -- GetInstanceInfo() mapID for Black Morass

-- Internal state (mirrors what is persisted in BeaconBuddyDB.session)
addon.assignments      = {}    -- { [waveIndex] = playerName }  (1=wave13 .. 5=wave17)
addon.announced        = {}    -- { [waveIndex] = true }
addon.nextManual       = 1     -- pointer for manual Next button (1-5)
addon.lastPortal       = 0     -- last detected portal number
addon.inDungeon        = false
addon.sessionStarted   = false -- true once AnnounceEntrance fires for this run
addon.announceGeneration = 0   -- incremented on reset/wipe to invalidate pending timers
addon.awaitingConfirmation = false -- true when waiting for user to Accept or Edit before announcing
addon.beaconWaves  = { 13, 14, 15, 16, 17 } -- current session wave numbers (editable)
addon.waveLookup   = {}    -- { [portalNumber] = waveIndex } rebuilt by RebuildWaveLookup()

-- Multi-client sync state (runtime-only, NOT persisted in SavedVariables)
addon.addonUsers       = {}    -- { ["PlayerName"] = true } set of players with the addon
addon.isAnnouncer      = true  -- true if this client is the elected announcer (default true for solo)
addon.syncReceived     = false -- true once this client has received a SYNC from the announcer

-- Entry-handling guard
local announceEntrancePending = false -- prevents stacked AnnounceEntrance timers

-- Temporus (2nd boss) creature ID for auto-announce after boss kill
local TEMPORUS_CREATURE_ID = 17880
local temporusHandled = false  -- debounce: prevents duplicate Temporus death processing

-- Addon communication prefix for multi-client sync (max 16 chars)
local ADDON_MSG_PREFIX = "BeaconBuddy"
local ADDON_VERSION    = "2.0.0"    -- single source of truth for version checks
local lastHelloTime    = 0          -- debounce: max 1 HELLO per 3 seconds to prevent echo loops
local newerVersionNotified = false  -- once-per-session guard for update notification

-------------------------------------------------------------------------------
-- Settings
-------------------------------------------------------------------------------
local function InitSettings()
    if not BeaconBuddyDB.settings then
        BeaconBuddyDB.settings = {
            announceAfterBoss2    = false,
            waveAnnounceEnabled   = true,
            waveAnnounceDelay     = 12,
        }
    end
    -- Backfill new settings for existing users
    if BeaconBuddyDB.settings.waveAnnounceDelay == nil then
        BeaconBuddyDB.settings.waveAnnounceDelay = 12
    end
    if BeaconBuddyDB.settings.waveAnnounceEnabled == nil then
        BeaconBuddyDB.settings.waveAnnounceEnabled = true
    end
    if BeaconBuddyDB.settings.customWaves == nil then
        BeaconBuddyDB.settings.customWaves = { 13, 14, 15, 16, 17 }
    end
end

function addon:GetSetting(key)
    if BeaconBuddyDB and BeaconBuddyDB.settings then
        return BeaconBuddyDB.settings[key]
    end
    return false
end

function addon:SetSetting(key, value)
    if BeaconBuddyDB and BeaconBuddyDB.settings then
        BeaconBuddyDB.settings[key] = value
    end
    -- If the Temporus setting changed, update CLEU registration
    if key == "announceAfterBoss2" and self.UpdateCLEURegistration then
        self:UpdateCLEURegistration()
    end
end

-------------------------------------------------------------------------------
-- Helper: extract creature ID from GUID
-------------------------------------------------------------------------------
local function GetCreatureIDFromGUID(guid)
    if not guid then return 0 end
    -- TBC Classic GUID format: Creature-0-XXXX-XXXX-XXXX-CREATUREID-SPAWNID
    local id = guid:match("%-(%d+)%-[^%-]+$")
    return tonumber(id) or 0
end

-------------------------------------------------------------------------------
-- Zone detection
-- Uses GetRealZoneText() as primary (most reliable in TBC Classic instances)
-- Falls back to GetInstanceInfo() map ID as secondary check
-------------------------------------------------------------------------------
local function IsInBlackMorass()
    local zoneName = GetRealZoneText()
    if zoneName and (zoneName == BLACK_MORASS_ZONE_NAME or zoneName:find("Black Morass")) then
        return true
    end
    local _, _, _, _, _, _, _, mapID = GetInstanceInfo()
    if mapID and mapID == BLACK_MORASS_MAP_ID then
        return true
    end
    return false
end

-------------------------------------------------------------------------------
-- Safe party chat — falls back to local print when not in a group
-------------------------------------------------------------------------------
local function SafeSendParty(msg)
    -- Non-announcers suppress all party chat — only the elected announcer sends
    if not addon.isAnnouncer then return end
    if IsInGroup and IsInGroup() then
        SendChatMessage(msg, "PARTY")
    else
        print(msg)
    end
end

-------------------------------------------------------------------------------
-- Deep copy helper — prevents SavedVariables table aliasing bugs
-------------------------------------------------------------------------------
local function CopyTable(t)
    local copy = {}
    for k, v in pairs(t) do
        copy[k] = v
    end
    return copy
end

-------------------------------------------------------------------------------
-- Wave number management
-- beaconWaves = per-session editable list; customWaves = saved default
-------------------------------------------------------------------------------
function addon:RebuildWaveLookup()
    self.waveLookup = {}
    for i = 1, 5 do
        local w = self.beaconWaves[i]
        if w then
            self.waveLookup[w] = i
        end
    end
end

-- Initialize session waves from saved preference (call after InitSavedVars)
function addon:InitWaves()
    local saved = BeaconBuddyDB and BeaconBuddyDB.settings and BeaconBuddyDB.settings.customWaves
    if saved then
        self.beaconWaves = CopyTable(saved)
    else
        self.beaconWaves = CopyTable(DEFAULT_WAVES)
    end
    self:RebuildWaveLookup()
end

-- Update a single wave slot; persists as the new default
function addon:SetWave(index, waveNum)
    if index < 1 or index > 5 then return end
    self.beaconWaves[index] = waveNum
    self:RebuildWaveLookup()
    -- Save as the new default for future sessions
    if BeaconBuddyDB and BeaconBuddyDB.settings then
        BeaconBuddyDB.settings.customWaves[index] = waveNum
    end
    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
        BeaconBuddyUI:Refresh()
    end
end

-------------------------------------------------------------------------------
-- SavedVariables: persist session state so reloads mid-run recover correctly
-------------------------------------------------------------------------------
local function InitSavedVars()
    -- Try to reuse old DB data if this is installed over the original BM_Beacon build.
    if not BeaconBuddyDB and BM_BeaconDB then
        BeaconBuddyDB = BM_BeaconDB
    end
    if not BeaconBuddyDB then
        BeaconBuddyDB = {}
    end
    BM_BeaconDB = BeaconBuddyDB -- keep the legacy SavedVariables name in sync

    if not BeaconBuddyDB.session then
        BeaconBuddyDB.session = {
            assignments        = {},
            announced          = {},
            nextManual         = 1,
            lastPortal         = 0,
            sessionStarted     = false,
            announceGeneration = 0,
        }
    end
    InitSettings()
end

local function SaveState()
    if not BeaconBuddyDB then return end
    BeaconBuddyDB.session = {
        assignments        = CopyTable(addon.assignments),
        announced          = CopyTable(addon.announced),
        nextManual         = addon.nextManual,
        lastPortal         = addon.lastPortal,
        sessionStarted     = addon.sessionStarted,
        announceGeneration = addon.announceGeneration,
    }
end

-- Expose SaveState so the UI layer can call it after drag-swaps
addon.SaveState = SaveState

local function LoadState()
    local s = BeaconBuddyDB and BeaconBuddyDB.session
    if not s then return false end

    if s.sessionStarted then
        addon.assignments        = CopyTable(s.assignments or {})
        addon.announced          = CopyTable(s.announced   or {})
        addon.nextManual         = s.nextManual          or 1
        addon.lastPortal         = s.lastPortal          or 0
        addon.sessionStarted     = true
        addon.announceGeneration = s.announceGeneration  or 0
        return true
    end
    return false
end

-------------------------------------------------------------------------------
-- Hard reset: wipe all state, clear persistence, rebuild assignments
-------------------------------------------------------------------------------
function addon:HardReset()
    self.assignments      = {}
    self.announced        = {}
    self.nextManual       = 1
    self.lastPortal       = 0
    self.sessionStarted   = false
    -- Invalidate any pending announce timers from before the reset
    self.announceGeneration = self.announceGeneration + 1
    -- Allow entry handler to fire again after a hard reset
    announceEntrancePending  = false
    temporusHandled          = false
    self.awaitingConfirmation = false

    if BeaconBuddyDB then
        BeaconBuddyDB.session = {
            assignments        = {},
            announced          = {},
            nextManual         = 1,
            lastPortal         = 0,
            sessionStarted     = false,
            announceGeneration = self.announceGeneration,
        }
    end

    if self.isAnnouncer then
        self:BuildAssignments()
    else
        -- Non-announcers request fresh data from the announcer
        self:RequestSync()
    end
    print(ANNOUNCE_PREFIX .. " Hard reset complete. Assignments rebuilt.")
end

-------------------------------------------------------------------------------
-- Role detection helpers
-------------------------------------------------------------------------------

local function GetUnitRole(unit)
    local role = UnitGroupRolesAssigned and UnitGroupRolesAssigned(unit)
    if role and role ~= "NONE" then
        return role
    end
    return nil
end

-- Collect party members into a list of { name, role } tables
local function GetPartyMembers()
    local members = {}

    local selfName = UnitName("player")
    local selfRole = GetUnitRole("player")
    table.insert(members, { name = selfName, role = selfRole })

    if IsInGroup and IsInGroup() then
        -- Normalize count to always include the player, then loop count-1
        local count
        if GetNumGroupMembers then
            count = GetNumGroupMembers()  -- includes player
        else
            count = (GetNumPartyMembers() or 0) + 1  -- normalize to match
        end
        for i = 1, count - 1 do
            local unit = "party" .. i
            local name = UnitName(unit)
            if name and name ~= "Unknown" then
                local role = GetUnitRole(unit)
                table.insert(members, { name = name, role = role })
            end
        end
    end

    return members
end

-------------------------------------------------------------------------------
-- Fisher-Yates shuffle
-------------------------------------------------------------------------------
local function Shuffle(t)
    local n = #t
    for i = n, 2, -1 do
        local j = math.random(i)
        t[i], t[j] = t[j], t[i]
    end
end

-------------------------------------------------------------------------------
-- Helper: scan for first un-announced wave index (1-5), or 6 if all done
-------------------------------------------------------------------------------
local function FindFirstUnannounced()
    for i = 1, 5 do
        if not addon.announced[i] then
            return i
        end
    end
    return 6
end

-------------------------------------------------------------------------------
-- Assignment builder
-- Priority: Healer -> DPS -> Tank -> unknown (only unknowns are shuffled)
-- NOTE: Does NOT reset lastPortal — only HardReset does that, so a soft
--       reassign mid-run doesn't lose track of the current wave position.
-------------------------------------------------------------------------------
function addon:BuildAssignments()
    local members = GetPartyMembers()

    local dps     = {}
    local healers = {}
    local tanks   = {}
    local unknown = {}

    for _, m in ipairs(members) do
        if m.role == "DAMAGER" then
            table.insert(dps, m.name)
        elseif m.role == "HEALER" then
            table.insert(healers, m.name)
        elseif m.role == "TANK" then
            table.insert(tanks, m.name)
        else
            table.insert(unknown, m.name)
        end
    end

    -- Only shuffle unknowns — known roles have a fixed priority order
    Shuffle(unknown)

    -- Priority: Healer -> DPS -> Tank, unknowns fill remaining slots randomly
    local pool = {}
    for _, name in ipairs(healers) do table.insert(pool, name) end
    for _, name in ipairs(dps)     do table.insert(pool, name) end
    for _, name in ipairs(tanks)   do table.insert(pool, name) end
    for _, name in ipairs(unknown) do table.insert(pool, name) end

    if #pool == 0 then
        print(ANNOUNCE_PREFIX .. " Error: no players found, cannot build assignments.")
        return
    end

    self.assignments = {}
    for i = 1, 5 do
        local player = pool[((i - 1) % #pool) + 1]
        self.assignments[i] = player
    end

    -- Only wipe announced/nextManual when no progress has been made.
    -- A mid-run "Reset" (soft reassign) should keep wave progress intact.
    if self.lastPortal == 0 then
        self.announced  = {}
        self.nextManual = 1
    end

    SaveState()

    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
        BeaconBuddyUI:Refresh()
    end

    -- Sync assignments to other addon users
    if self.isAnnouncer and self.inDungeon and (IsInGroup and IsInGroup()) then
        self:BroadcastSync()
    end
end

-------------------------------------------------------------------------------
-- Announcement
-------------------------------------------------------------------------------
function addon:Announce(waveIndex)
    if self.announced[waveIndex] then return end

    local wave   = self.beaconWaves[waveIndex]
    local player = self.assignments[waveIndex]
    if not wave or not player then return end

    SafeSendParty(string.format(
        "%s Wave %d: %s - Use your Chrono Beacon now!",
        ANNOUNCE_PREFIX, wave, player
    ))

    self.announced[waveIndex] = true
    SaveState()

    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
        BeaconBuddyUI:Refresh()
    end
end

-- Announce all assignments upfront, one message per wave
function addon:AnnounceAllAssignments()
    for i = 1, 5 do
        local wave   = self.beaconWaves[i]
        local player = self.assignments[i]
        if wave and player then
            SafeSendParty(string.format("%s Wave %d: %s", ANNOUNCE_PREFIX, wave, player))
        end
    end
    -- Ensure session is marked as started so a /reload doesn't treat it as fresh
    if not self.sessionStarted then
        self.sessionStarted = true
        SaveState()
    end
end

-- Fire on fresh dungeon entry: notify party, then show confirmation UI
function addon:AnnounceEntrance()
    if announceEntrancePending then return end  -- already queued, prevent stacking
    announceEntrancePending = true
    self.sessionStarted = true
    self.awaitingConfirmation = true
    SaveState()

    SafeSendParty(ANNOUNCE_PREFIX .. " Chrono Beacon wave assignments ready. Reviewing before announcing...")

    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
        BeaconBuddyUI:Refresh()
    end

    announceEntrancePending = false
end

-- User accepted auto-assignments: announce to party immediately
function addon:AcceptAssignments()
    self.awaitingConfirmation = false
    SaveState()
    self:AnnounceAllAssignments()
    self:BroadcastSync()

    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
        BeaconBuddyUI:Refresh()
    end
end

-- User chose to edit: suppress auto-announce, let them drag-drop then Announce manually
function addon:EditAssignments()
    self.awaitingConfirmation = false
    SaveState()
    print(ANNOUNCE_PREFIX .. " Edit mode: rearrange assignments, then click Announce when ready.")

    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
        BeaconBuddyUI:Refresh()
    end
end

-- Remind a specific player of their wave assignment via party chat
function addon:RemindPlayer(waveIndex)
    local player = self.assignments[waveIndex]
    local wave = self.beaconWaves[waveIndex]
    if not player or not wave then return end
    SafeSendParty(string.format("%s %s - You're on wave %d.", ANNOUNCE_PREFIX, player, wave))
end

-- Manual Next button handler
function addon:AnnounceNext()
    -- Skip already-announced waves
    while self.nextManual <= 5 and self.announced[self.nextManual] do
        self.nextManual = self.nextManual + 1
    end

    if self.nextManual > 5 then
        print(ANNOUNCE_PREFIX .. " All beacon waves have been announced.")
        return
    end

    self:Announce(self.nextManual)
    self.nextManual = self.nextManual + 1
    SaveState()
end

-------------------------------------------------------------------------------
-- Version comparison: returns true if remoteVersion is strictly newer
-- Compares major.minor.patch numerically (e.g. "1.2.0" > "1.1.9")
-------------------------------------------------------------------------------
local function IsNewerVersion(remoteVersion, localVersion)
    if not remoteVersion or not localVersion then return false end
    local rMaj, rMin, rPat = remoteVersion:match("^(%d+)%.(%d+)%.(%d+)$")
    local lMaj, lMin, lPat = localVersion:match("^(%d+)%.(%d+)%.(%d+)$")
    if not rMaj or not lMaj then return false end
    rMaj, rMin, rPat = tonumber(rMaj), tonumber(rMin), tonumber(rPat)
    lMaj, lMin, lPat = tonumber(lMaj), tonumber(lMin), tonumber(lPat)
    if rMaj ~= lMaj then return rMaj > lMaj end
    if rMin ~= lMin then return rMin > lMin end
    return rPat > lPat
end

-------------------------------------------------------------------------------
-- Multi-client sync: HELLO, election, SYNC, and addon message handling
-------------------------------------------------------------------------------

-- Broadcast presence to other addon users in the party
function addon:BroadcastHello()
    if not (IsInGroup and IsInGroup()) then return end
    local now = GetTime()
    if now - lastHelloTime < 3 then return end  -- debounce echo loops
    lastHelloTime = now
    C_ChatInfo.SendAddonMessage(ADDON_MSG_PREFIX, "HELLO|" .. ADDON_VERSION, "PARTY")
end

-- Add a player to the known addon-user set, then re-elect
function addon:AddAddonUser(name)
    name = Ambiguate(name, "none")
    if not self.addonUsers[name] then
        self.addonUsers[name] = true
        self:RunElection()
    end
end

-- Remove a player from the known addon-user set, then re-elect
function addon:RemoveAddonUser(name)
    name = Ambiguate(name, "none")
    if self.addonUsers[name] then
        self.addonUsers[name] = nil
        self:RunElection()
    end
end

-- Deterministic leader election (no network traffic — purely local computation)
-- Priority: party leader if they have the addon, else alphabetically first addon user
function addon:RunElection()
    local myName = Ambiguate(UnitName("player"), "none")

    -- Always include self
    self.addonUsers[myName] = true

    -- Build candidate list from addon users
    local candidates = {}
    for name, _ in pairs(self.addonUsers) do
        table.insert(candidates, name)
    end

    if #candidates == 0 then
        self.isAnnouncer = true
        return
    end

    -- Find the party leader's name (Ambiguated for consistent key matching)
    local leaderName = nil
    if UnitIsGroupLeader("player") then
        leaderName = myName
    else
        for i = 1, 4 do
            local unit = "party" .. i
            if UnitExists(unit) and UnitIsGroupLeader(unit) then
                leaderName = Ambiguate(UnitName(unit), "none")
                break
            end
        end
    end

    -- Elect: party leader if they have the addon, else alphabetical first
    local announcer
    if leaderName and self.addonUsers[leaderName] then
        announcer = leaderName
    else
        table.sort(candidates)
        announcer = candidates[1]
    end

    local wasAnnouncer = self.isAnnouncer
    self.isAnnouncer = (announcer == myName)

    -- If I just became the announcer, broadcast SYNC so others pick up my assignments
    if self.isAnnouncer and not wasAnnouncer and self.inDungeon and next(self.assignments) then
        self:BroadcastSync()
    end

    -- Update UI to reflect sync status
    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
        BeaconBuddyUI:Refresh()
    end
end

-- Announcer sends the current assignment table to all party members
function addon:BroadcastSync()
    if not (IsInGroup and IsInGroup()) then return end
    if not self.isAnnouncer then return end
    if not next(self.assignments) then return end  -- nothing to sync

    local parts = { "SYNC" }
    for i = 1, 5 do
        parts[i + 1] = self.assignments[i] or ""
    end
    local payload = table.concat(parts, "|")
    C_ChatInfo.SendAddonMessage(ADDON_MSG_PREFIX, payload, "PARTY")
end

-- Non-announcer receives and applies assignments from the announcer
function addon:HandleSync(sender, payload)
    if self.isAnnouncer then return end  -- announcers don't accept sync from others

    -- Parse: "SYNC|Name1|Name2|Name3|Name4|Name5"
    -- Use strsplit (WoW global) to correctly handle empty fields between pipes
    local parts = { strsplit("|", payload) }

    -- parts[1] = "SYNC", parts[2..6] = assignments
    for i = 1, 5 do
        local val = parts[i + 1]
        self.assignments[i] = (val and val ~= "") and val or nil
    end

    self.syncReceived = true
    SaveState()

    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
        BeaconBuddyUI:Refresh()
    end
end

-- Non-announcer asks the announcer to re-broadcast assignments
function addon:RequestSync()
    if not (IsInGroup and IsInGroup()) then return end
    if self.isAnnouncer then return end
    C_ChatInfo.SendAddonMessage(ADDON_MSG_PREFIX, "REQ", "PARTY")
end

-- Central handler for all incoming addon messages
function addon:OnAddonMessage(prefix, message, distribution, sender)
    if prefix ~= ADDON_MSG_PREFIX then return end
    if distribution ~= "PARTY" then return end

    local senderName = Ambiguate(sender, "none")
    local myName = Ambiguate(UnitName("player"), "none")

    -- Ignore messages from self
    if senderName == myName then return end

    local msgType = message:match("^([^|]+)")

    if msgType == "HELLO" then
        -- Check for newer version (once per session)
        local remoteVersion = message:match("^HELLO|(.+)$")
        if remoteVersion and not newerVersionNotified and IsNewerVersion(remoteVersion, ADDON_VERSION) then
            newerVersionNotified = true
            print(ANNOUNCE_PREFIX .. " A newer version of |cffffd700BeaconBuddy|r is available (|cff00ff00v" .. remoteVersion .. "|r). You are running |cffff4444v" .. ADDON_VERSION .. "|r.")
        end

        self:AddAddonUser(senderName)
        -- Reply with our own HELLO so the sender knows about us
        self:BroadcastHello()
        -- If I'm the announcer, send SYNC so the new user gets assignments
        if self.isAnnouncer and self.inDungeon and next(self.assignments) then
            C_Timer.After(1, function()
                if addon.isAnnouncer then
                    addon:BroadcastSync()
                end
            end)
        end

    elseif msgType == "SYNC" then
        self:HandleSync(senderName, message)

    elseif msgType == "REQ" then
        -- Only the announcer responds to sync requests
        if self.isAnnouncer and next(self.assignments) then
            self:BroadcastSync()
        end
    end
end

-------------------------------------------------------------------------------
-- Zone tracking: update inDungeon flag + auto-show UI on dungeon entry
-- NOTE: The UI is NOT auto-hidden when leaving. Users can /bb show/hide
--       or use the X button anywhere. Only assignments and announcements
--       are dungeon-gated.
-------------------------------------------------------------------------------
function addon:UpdateZoneState()
    local inBM = IsInBlackMorass()
    local wasInDungeon = self.inDungeon
    self.inDungeon = inBM

    -- Leaving the dungeon: reset transient guards but preserve assignments
    -- and wave progress so a corpse-run re-entry resumes seamlessly.
    -- The widget handler (OnUpdateUIWidget) detects portal-counter resets
    -- and clears wave progress automatically when the counter goes backward.
    if not inBM and wasInDungeon then
        announceEntrancePending = false
        temporusHandled         = false
        -- Reset multi-client sync state (re-established on re-entry via HELLO)
        self.addonUsers         = {}
        self.isAnnouncer        = true
        self.syncReceived       = false
        SaveState()
    end

    -- Auto-show UI when entering the dungeon (but don't auto-hide on exit)
    if inBM and not wasInDungeon then
        if BeaconBuddyUI and BeaconBuddyUI.frame then
            BeaconBuddyUI.frame:Show()
        end
    end

    -- Update CLEU registration based on zone + setting state
    self:UpdateCLEURegistration()
end

-------------------------------------------------------------------------------
-- Dynamic COMBAT_LOG_EVENT_UNFILTERED registration
-- Only needed when inside the dungeon AND the Temporus setting is enabled.
-------------------------------------------------------------------------------
local cleuRegistered = false

function addon:UpdateCLEURegistration()
    local shouldRegister = self.inDungeon and self:GetSetting("announceAfterBoss2")
    local eventFrame = BeaconBuddyFrame  -- the named event frame

    if shouldRegister and not cleuRegistered then
        eventFrame:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
        cleuRegistered = true
    elseif not shouldRegister and cleuRegistered then
        eventFrame:UnregisterEvent("COMBAT_LOG_EVENT_UNFILTERED")
        cleuRegistered = false
    end
end

-------------------------------------------------------------------------------
-- Wave detection via UPDATE_UI_WIDGET
-------------------------------------------------------------------------------
local function OnUpdateUIWidget(data)
    if not data or data.widgetID ~= WIDGET_ID then return end

    local info = C_UIWidgetManager.GetIconAndTextWidgetVisualizationInfo(WIDGET_ID)
    if not (info and info.text) then return end

    local currentPortal = tonumber(info.text:match("(%d+)/18")) or 0

    -- On backward reset (wipe), clear progress and invalidate pending timers
    if currentPortal < addon.lastPortal then
        addon.lastPortal = 0
        addon.announced  = {}
        addon.nextManual = 1
        addon.announceGeneration = addon.announceGeneration + 1
        SaveState()
        if BeaconBuddyUI and BeaconBuddyUI.Refresh then
            BeaconBuddyUI:Refresh()
        end
        -- fall through to process currentPortal below
    end

    if currentPortal <= addon.lastPortal then return end

    addon.lastPortal = currentPortal
    SaveState()  -- persist lastPortal immediately so /reload doesn't revert it

    -- Map portal number -> beacon wave index via dynamic lookup
    local waveIndex = addon.waveLookup[currentPortal]
    if waveIndex and addon:GetSetting("waveAnnounceEnabled") then
        -- Capture generation so a reset during the delay invalidates this timer
        local delay = addon:GetSetting("waveAnnounceDelay") or 12
        local gen = addon.announceGeneration
        C_Timer.After(delay, function()
            if gen ~= addon.announceGeneration then return end  -- stale, skip
            addon:Announce(waveIndex)
            -- Advance nextManual to first un-announced wave
            addon.nextManual = FindFirstUnannounced()
            SaveState()
        end)
    end
end

-------------------------------------------------------------------------------
-- Event frame
-------------------------------------------------------------------------------
local frame = CreateFrame("Frame", "BeaconBuddyFrame")

frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:RegisterEvent("UPDATE_UI_WIDGET")
frame:RegisterEvent("GROUP_ROSTER_UPDATE")
frame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("CHAT_MSG_SYSTEM")
-- COMBAT_LOG_EVENT_UNFILTERED is registered/unregistered dynamically
-- based on zone + setting, via UpdateCLEURegistration()

local zoneUpdatePending = false

frame:SetScript("OnEvent", function(self, event, ...)
    if event == "ADDON_LOADED" then
        local name = ...
        if name == "BeaconBuddy" then
            InitSavedVars()
            addon:InitWaves()
            C_ChatInfo.RegisterAddonMessagePrefix(ADDON_MSG_PREFIX)
        end

    elseif event == "PLAYER_ENTERING_WORLD" then
        -- TBC Classic 2.5.x passes isInitialLogin + isReloadingUi
        local isLogin, isReload = ...
        C_Timer.After(2, function()
            addon:UpdateZoneState()
            if not addon.inDungeon then return end

            -- Reset addon-user set and re-initialize for this session
            addon.addonUsers = {}
            addon.addonUsers[Ambiguate(UnitName("player"), "none")] = true
            addon.syncReceived = false

            if isLogin or isReload then
                -- RELOAD or LOGIN while already inside: restore state silently
                LoadState()
                addon:RunElection()
                addon:BroadcastHello()
                if BeaconBuddyUI and BeaconBuddyUI.Refresh then
                    BeaconBuddyUI:Refresh()
                end
                -- If not announcer, request sync after a delay to get current assignments
                C_Timer.After(3, function()
                    if not addon.isAnnouncer and not addon.syncReceived then
                        addon:RequestSync()
                    end
                end)
            else
                -- ZONE TRANSITION into the dungeon
                addon:BroadcastHello()
                if addon.sessionStarted and next(addon.assignments) then
                    -- Resuming after a corpse run — keep assignments, no chat spam
                    addon:RunElection()
                    if BeaconBuddyUI and BeaconBuddyUI.Refresh then
                        BeaconBuddyUI:Refresh()
                    end
                else
                    -- Truly fresh dungeon entry — defer until election converges.
                    -- Why: every client starts with isAnnouncer=true (only sees
                    -- self in addonUsers before HELLOs arrive). A synchronous
                    -- BuildAssignments+AnnounceEntrance would fire BroadcastSync
                    -- and party chat from every addon user simultaneously.
                    -- Waiting 2s lets HELLOs propagate so RunElection picks a
                    -- single announcer; only that client broadcasts and chats.
                    local gen = addon.announceGeneration
                    C_Timer.After(2, function()
                        if gen ~= addon.announceGeneration then return end
                        if not addon.inDungeon then return end
                        addon:RunElection()
                        if addon.isAnnouncer then
                            addon:BuildAssignments()
                            addon:AnnounceEntrance()
                        end
                        -- Non-announcers receive assignments via the announcer's
                        -- BroadcastSync (called from BuildAssignments above).
                    end)
                end
            end
        end)

    elseif event == "ZONE_CHANGED_NEW_AREA" then
        -- Only update zone state (UI auto-show, inDungeon flag, CLEU registration).
        -- Entry/announce logic lives exclusively in PLAYER_ENTERING_WORLD.
        if not zoneUpdatePending then
            zoneUpdatePending = true
            C_Timer.After(1.5, function()
                zoneUpdatePending = false
                addon:UpdateZoneState()
            end)
        end

    elseif event == "UPDATE_UI_WIDGET" then
        OnUpdateUIWidget(...)

    elseif event == "COMBAT_LOG_EVENT_UNFILTERED" then
        if addon:GetSetting("announceAfterBoss2") and addon.inDungeon then
            local _, subEvent, _, _, _, _, _, destGUID = CombatLogGetCurrentEventInfo()
            if subEvent == "UNIT_DIED" then
                local cid = GetCreatureIDFromGUID(destGUID)
                if cid == TEMPORUS_CREATURE_ID and not temporusHandled then
                    temporusHandled = true  -- debounce duplicate UNIT_DIED
                    -- Capture generation so a reset invalidates this timer
                    local gen = addon.announceGeneration
                    C_Timer.After(75, function()
                        if gen ~= addon.announceGeneration then return end  -- stale, skip
                        local wList = table.concat(addon.beaconWaves, ", ")
                        SafeSendParty(ANNOUNCE_PREFIX .. " Just a reminder - Beacon assignments for waves " .. wList .. ":")
                        addon:AnnounceAllAssignments()
                    end)
                end
            end
        end

    elseif event == "CHAT_MSG_SYSTEM" then
        local msg = ...
        -- Detect instance reset: "The Black Morass has been reset."
        -- INSTANCE_RESET_SUCCESS is a Blizzard global: "%s has been reset."
        if msg and string.match(msg, string.gsub(INSTANCE_RESET_SUCCESS, "%%s", ".+")) then
            local instance = string.match(msg, string.gsub(INSTANCE_RESET_SUCCESS, "%%s", "(.+)"))
            if instance and (instance == BLACK_MORASS_ZONE_NAME or instance:find("Black Morass")) then
                addon.sessionStarted     = false
                addon.assignments        = {}
                addon.announced          = {}
                addon.nextManual         = 1
                addon.lastPortal         = 0
                addon.announceGeneration = addon.announceGeneration + 1
                announceEntrancePending  = false
                temporusHandled          = false
                SaveState()
                print(ANNOUNCE_PREFIX .. " Instance reset detected. Next entry will be a fresh run.")
                if BeaconBuddyUI and BeaconBuddyUI.Refresh then
                    BeaconBuddyUI:Refresh()
                end
            end
        end

    elseif event == "CHAT_MSG_ADDON" then
        addon:OnAddonMessage(...)

    elseif event == "GROUP_ROSTER_UPDATE" then
        -- Prune addon users who have left the party
        -- Collect removals first to avoid modifying addonUsers during pairs() iteration
        if addon.inDungeon then
            local currentMembers = {}
            currentMembers[Ambiguate(UnitName("player"), "none")] = true
            if IsInGroup and IsInGroup() then
                local count = GetNumGroupMembers and GetNumGroupMembers() or ((GetNumPartyMembers() or 0) + 1)
                for i = 1, count - 1 do
                    local pname = UnitName("party" .. i)
                    if pname then currentMembers[Ambiguate(pname, "none")] = true end
                end
            end
            local toRemove = {}
            for addonUser, _ in pairs(addon.addonUsers) do
                if not currentMembers[addonUser] then
                    table.insert(toRemove, addonUser)
                end
            end
            for _, name in ipairs(toRemove) do
                addon:RemoveAddonUser(name)
            end
        end

        -- Rebuild assignments when inside the dungeon and session not started
        if addon.inDungeon and not addon.sessionStarted then
            addon:BuildAssignments()
        end
    end
end)
