-- SPDX-License-Identifier: GPL-3.0-or-later
script_name("vstorage")
script_description("Vehicle storage, per server and per character. Reads the storage dialog, tracks what is out, and spawns a slot by number or by name.")
script_version("0.1.15")
script_authors("akacross")
script_url("https://github.com/akacross/vstorage")

-- Profiler first (akacross.perf): it has to see every wait() and event handler
-- this script registers. Inert until /perf turns it on for every mod at once.
do local ok, perf = pcall(require, 'akacross.perf'); if ok then perf.setup{env = getfenv(1)} end end

--[[
    vstorage - vehicle storage (docs/SPLIT_RP.md B5). It DRIVES a server
    dialog, so two scripts answering one would spawn or sell the wrong car:
    this mod and autobind's copy register the same logical dialog
    (`vehicleStorage`) through akacross.dialog, claims picks one owner, and
    the other stays passive. The store is keyed by server AND character
    (lib/vstorage/storage.lua). `supersedes = {'autobind'}`: while both are
    loaded autobind's storage goes quiet. Settings: config/vstorage/.
]]

local thisScriptRef = thisScript()
local scriptName    = thisScriptRef.name
local scriptVersion = thisScriptRef.version

-- Exit gate: set in onScriptTerminate so the draw callback stops before the D3D
-- teardown (docs/CRASH_ANALYSIS.md step 0).
local terminating = false
local shortName   = "vst"
local MOD_ID      = 'vstorage'
local REPO_URL    = 'https://updates.akacross.com/akacross/vstorage'
local RELEASE_REF = 'v' .. scriptVersion

-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
local DEPENDENCIES = {
    {name = 'moonloader',           var = 'moonloader'},
    {name = 'ffi',                  var = 'ffi'},
    {name = 'bit',                  var = 'bit'},
    {name = 'akacross.mimgui',               var = 'imgui'},
    {name = 'game.keys',            var = 'gkeys'},
    {name = 'akacross.pad',         var = 'pad'},
    {name = 'samp.events',          var = 'sampev'},
    {name = 'vkeys'},                                    -- VK_* globals, a load side effect
    {name = 'akacross.colors',      var = 'colors'},     -- clr_* globals, likewise
    {name = 'akacross.functions',   var = 'extra_funcs'},
    {name = 'akacross.scale',       var = 'scaleM'},
    {name = 'akacross.config',      var = 'configM'},
    {name = 'akacross.window',      var = 'windowM'},
    {name = 'akacross.app',         var = 'appM'},
    {name = 'akacross.updater',       var = 'updaterM'},   -- the release flow (UI-free)
    {name = 'akacross.update_ui',     var = 'updateUiM'},   -- its banner, section and window
    {name = 'akacross.style',       var = 'styleM'},
    {name = 'akacross.cursor',      var = 'cursorM'},
    {name = 'akacross.notifications', var = 'notification'},
    {name = 'akacross.log', var = 'logM'},
    {name = 'akacross.commands', var = 'cmdM'},   -- chat commands, handed back on terminate
    {name = 'akacross.hotkeys',    var = 'hotkeysM'},   -- the bind set (editor: akacross.keybinds)
    {name = 'akacross.imgui_funcs', var = 'imgui_funcs'},
    {name = 'akacross.font_atlas',  var = 'fontAtlasM'},
    {name = 'akacross.interface',   var = 'interfaceM'}, -- the shared UI-scale tab
    {name = 'akacross.source',      var = 'sourceM'},    -- the acquisition registry
    {name = 'akacross.dialog',      var = 'dialogM'},    -- one owner per logical dialog
    {name = 'akacross.ui',          var = 'uiM'},
    {name = 'akacross.login',       var = 'loginM'},
    {name = 'akacross.rp',          var = 'rpM'},        -- mute + identity, derived locally
    {name = 'akacross.style'},                           -- required by the settings panel
    {name = 'akacross.claims',      var = 'claimsM'},
    {name = 'akacross.chat_gate_client', var = 'chatGateM', required = false}, -- hide for the client only
    {name = 'vstorage.storage',     var = 'storageM'},
    {name = 'vstorage.store',       var = 'storeM'},
    {name = 'vstorage.driver',      var = 'driverM'},
    {name = 'vstorage.panel',       var = 'panelM'},
    {name = 'vstorage.settings',    var = 'settingsM'},
    {name = 'vstorage.state',       var = 'stateM'},
    -- Acquisition, per server, registered by id; inert on a server with none.
    {name = 'vstorage.source.hrp',  var = 'sourceHrpM'},
}

-- ---------------------------------------------------------------------------
-- Bootstrap (BOOT-2/3): the same bytes in every mod - only the identity locals
-- (MOD_ID, REPO_URL, RELEASE_REF) and DEPENDENCIES above it differ. All it can
-- leave to the shared runtime is deps.boot (sync this release's manifest,
-- repair, load); what stays here fetches lib/akacross/deps.lua itself when it
-- is missing or too old to boot. Natives only: it repairs what it would import.
-- lib/akacross/test/entry_check.lua fails any entry whose copy has drifted.
-- ---------------------------------------------------------------------------
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then return false end
    local wd = getWorkingDirectory()
    local path = wd .. '\\lib\\akacross\\deps.lua'
    local f = io.open(path, 'rb')
    local text = f and f:read('*a') or ''
    if f then f:close() end
    if text:find('function deps.boot', 1, true) then return false end

    -- this release's manifest, for THIS version only: it names deps.lua's URL
    -- (the shared runtime's tag the release was built with)
    local function manifestAt(file)
        local h = io.open(file, 'rb')
        local chunk = h and loadstring(h:read('*a') or '')
        if h then h:close() end
        if not chunk then return nil end
        local ok, m = pcall(setfenv(chunk, {}))
        return ok and type(m) == 'table' and m.version == scriptVersion and type(m.files) == 'table' and m or nil
    end
    -- download, prove it, install, reload
    local function fetch(url, target, proven)
        local staging = target .. '.new'
        createDirectory(target:match('^(.*)\\'))
        os.remove(staging)
        downloadUrlToFile(url, staging, function(_, status)
            if status ~= 6 then return end
            lua_thread.create(function()
                wait(750)   -- status 6 fires before the handle closes
                if not proven(staging) then os.remove(staging) return end
                os.remove(target)
                if not os.rename(staging, target) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(target, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end)
    end

    local say = '[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing')
    local manifestPath = wd .. '\\lib\\' .. MOD_ID .. '\\manifest.lua'
    local m = manifestAt(manifestPath)
    if not m then
        print(say .. " - fetching this release's manifest to find it")
        fetch(REPO_URL .. '/-/raw/' .. RELEASE_REF .. '/lib/' .. MOD_ID .. '/manifest.lua', manifestPath, manifestAt)
        return true
    end
    local spec = m.files['akacross/deps.lua']
    local url = type(spec) == 'table' and type(spec.url) == 'string' and spec.url:find('^https://') and spec.url
    if not url then return false end
    if #text > 0 then
        -- an old copy is replaced at most once per version: a tag still
        -- serving it must not be refetched every launch
        local marker = wd .. '\\config\\' .. MOD_ID .. '\\.depsboot'
        local mf = io.open(marker, 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(wd .. '\\config\\' .. MOD_ID)
        mf = io.open(marker, 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end
    print(say .. ' - fetching it, then repairing the rest')
    fetch(url, path, function(file) return loadfile(file) ~= nil end)
    return true
end
-- 64-bit (ReSAMP's MoonLoader): the releases it would fetch are 32-bit, and deps.lua is
-- installed in lib64. bootstrapDeps itself stays the shared copy (entry_check).
if not (jit and jit.arch == 'x64') and bootstrapDeps() then
    function main() wait(-1) end
    return
end

-- deps.boot: sync against this release's manifest (fetched once when absent),
-- repair what is missing, then load DEPENDENCIES in order. `repairing` means a
-- download is under way and the script reloads when it lands, so this
-- instance parks; a failed load has printed what is missing and installed a
-- main() that repeats it in chat - a module cannot end the chunk that called it.
local okDeps, deps = pcall(require, 'akacross.deps')
if not (okDeps and type(deps) == 'table' and deps.boot) then
    print('[' .. shortName:upper() .. '] cannot start - lib/akacross/deps.lua is unavailable')
    return
end
local modules, depReport, repairing = deps.boot{
    mod = MOD_ID, repo = REPO_URL, ref = RELEASE_REF, version = scriptVersion,
    label = shortName:upper(), script = thisScriptRef, dependencies = DEPENDENCIES,
}
if repairing then
    function main() wait(-1) end
    return
end
if not depReport.ok then return end

local imgui         = modules.imgui
local gkeys         = modules.gkeys
local pad           = modules.pad
local sampev        = modules.sampev
local scaleM        = modules.scaleM
local configM       = modules.configM
local windowM       = modules.windowM
local appM          = modules.appM
local updaterM   = modules.updaterM
local updateUiM  = modules.updateUiM
local styleM        = modules.styleM
local cursorM       = modules.cursorM
local notification  = modules.notification
local hotkeysM      = modules.hotkeysM
local imgui_funcs   = modules.imgui_funcs
local fontAtlasM    = modules.fontAtlasM
local interfaceM    = modules.interfaceM
local sourceM       = modules.sourceM
local dialogM       = modules.dialogM
local uiM           = modules.uiM
local rpM           = modules.rpM
local loginM        = modules.loginM
local claimsM       = modules.claimsM
local chatGateM     = modules.chatGateM
local chatGate      = chatGateM and chatGateM.new() or nil
local storageM      = modules.storageM
local storeM        = modules.storeM
local driverM       = modules.driverM
local panelM        = modules.panelM
local settingsM     = modules.settingsM
local stateM        = modules.stateM
local sourceHrpM    = modules.sourceHrpM

-- The script's logger (akacross.log).
local logM = modules.logM
local cmdM = modules.cmdM
local log = logM.setup{name = scriptName}

local new = imgui.new

--[[
    The accent pair (akacross.style): ACCENT for small live marks (checks,
    grabs, headings, the card edge), ACCENT_DIM for large resting fills (tabs,
    headers, hovers, borders) - autofps's cyan pair. {r,g,b} floats (a hex
    integer is ignored). The title bar is akacross.app's dark #1A2029.
]]
local ACCENT = {0x3A / 255, 0xCF / 255, 0xDE / 255}          -- autofps cyan #3ACFDE
local ACCENT_DIM = {0x1C / 255, 0x6E / 255, 0x78 / 255}      -- the resting fill, #1C6E78

-- akacross.functions defines its helpers on the module table (setfenv); this
-- publishes them into _G - without it keycheck is nil and the keybind poll
-- dies on the first press.
require('akacross.functions').install_globals()

-- ---------------------------------------------------------------------------
-- Chat helper
-- ---------------------------------------------------------------------------
-- The chat tag for akacross.functions' formattedAddChatMessage.
setChatTag(scriptName)

-- ---------------------------------------------------------------------------
-- Config
-- ---------------------------------------------------------------------------
--[[
    A global, read at call time by the modules. Values stay cdata (what
    carbJsonConfig persists; a cdata `false` is truthy, so no plain values).
    Four names differ from autobind's (enable -> Enabled, menu -> Menu,
    chatInput -> ChatOpen, chatInputText -> ChatText); migrateFromAutobind()
    maps them. The vehicle lists are not here: one file per character per
    server under config/vstorage/<server>/ (lib/vstorage/store.lua), so a
    settings reset never touches a garage.
]]
VStorage = {
    Enabled  = new.bool(true),
    ReadOnLogin = new.bool(true),
    Menu     = new.bool(true),
    ChatOpen = new.bool(true),
    ChatText = new.bool(false),
    ShowLock = new.bool(true),
    Renumber = new.bool(true),

    ShowBackground  = imgui.new.bool(true),
    BackgroundColor = imgui.ImVec4(0.0, 0.0, 0.0, 1.0),
    ShowBorder      = new.bool(true),
    BorderColor     = imgui.ImVec4(1.0, 1.0, 1.0, 1.0),
    BorderSize      = new.float[1](2.0),
    Pivot           = imgui.ImVec2(0.5, 0.0),
    Padding         = imgui.ImVec2(8.0, 8.0),
    Rounding        = new.float[1](5.0),

    -- The storage window's own size multiplier, on the RESOLUTION factor
    -- (scaleM.auto), never the UI-scale slider: read at a glance, not leaned
    -- into like the menu.
    OverlayScale = new.float[1](1.0),
}

-- ---------------------------------------------------------------------------
-- The store
-- ---------------------------------------------------------------------------
-- Both keys come from akacross.rp. Bound before migrateFromAutobind(), which
-- imports through it (pure assignment, safe this early); the store itself is set
-- up once akacross.config made its directory. The character name arrives seconds
-- after a connect: until then the list is empty, the window says
-- "identifying...", and a dialog is dropped rather than filed under a wrong name.
storageM.bind{
    character = function() return rpM.identity().name end,
    server    = function() return rpM.profileId() end,
    read      = function(server, name) return storeM.read(server, name) end,
    write     = function(server, name, list) return storeM.write(server, name, list) end,
    log       = log.scope('storage').line,
}

local screenX, screenY = getScreenResolution()
screenRes = imgui.ImVec2(screenX, screenY) -- global: akacross.scale reads it

Windows = {
    positions = {
        Storage  = imgui.ImVec2(screenRes.x / 2, screenRes.y / 4),
        Settings = imgui.ImVec2(screenRes.x / 2, screenRes.y / 2),
    },
    states = {
        Storage = new.bool(false),
        -- Never restored open.
        Settings = new.bool(false),
    },
}

Settings = {
    uiScale = new.float[1](1.0),
}

Keybinds = {
    StorageWindow = {Toggle = new.bool(false), Keys = {}, Types = {}},
    Refetch       = {Toggle = new.bool(false), Keys = {}, Types = {}},
}

local KEYBIND_ROWS = {
    {key = 'StorageWindow', label = 'Toggle Storage Window', trigger = 'KeyPressed',
     desc = 'Shows or hides the storage window. Unbound by default.'},
    {key = 'Refetch', label = 'Refetch Storage', trigger = 'KeyPressed',
     desc = 'Clears the list for this character and reads it back from the server.\n' ..
            'Costs one chat line. Unbound by default.'},
}

-- The bind set (akacross.hotkeys), made before the config loads; `menu` adds
-- the (unbound) Menu key.
local bindSet = hotkeysM.set{binds = Keybinds, rows = KEYBIND_ROWS, menu = Windows.states.Settings, log = log}

-- ---------------------------------------------------------------------------
-- Config migration: autobind -> vstorage
-- ---------------------------------------------------------------------------
--[[
    First run: adopt autobind's settings and stored vehicle list, READ-ONLY
    against its file (autobind still reads it). Not a file copy: four keys
    were renamed and `Vehicles` has to fold under a server id - Horizon's,
    since autobind's parser only ever read Horizon's dialog. Runs only while
    this mod has no config of its own.
]]
local AUTOBIND_SOURCE_SERVER = 'hrp'

local function migrateFromAutobind()
    local path = getWorkingDirectory() .. '\\config\\autobind\\vehiclestorage.json'
    local f = io.open(path, 'rb')
    if not f then return end
    local body = f:read('*a')
    f:close()
    if not body or #body == 0 then return end

    local moved = {}

    -- The vehicle list, read back through carbJsonConfig (the codec that wrote
    -- it; its envelopes are cjc's to unwrap), into a throwaway target so
    -- autobind's names never land on ours. pcall'd: cjc rebuilds cdata by ctype
    -- name, and an undeclared struct raises from ffi.new.
    local probe = {Vehicles = {}}
    local okProbe, err = pcall(function()
        require('akacross.carbJsonConfig').load(path, probe)
    end)
    if not okProbe then
        log.error("could not read autobind's storage list: %s", tostring(err))
    elseif type(probe.Vehicles) == 'table' then
        local n = storageM.importFlat(probe.Vehicles, AUTOBIND_SOURCE_SERVER)
        if n > 0 then moved[#moved + 1] = ('%d character list(s)'):format(n) end
    end

    -- The four booleans under their old names: from the probe, else from the raw
    -- text (cjc writes "cdata", the ctype, then [value]: the first true/false
    -- after the key).
    for oldName, target in pairs({
        enable        = VStorage.Enabled,
        menu          = VStorage.Menu,
        chatInput     = VStorage.ChatOpen,
        chatInputText = VStorage.ChatText,
    }) do
        local value
        local held = okProbe and probe[oldName] or nil
        if type(held) == 'cdata' then
            value = held[0]
        elseif type(held) == 'boolean' then
            value = held
        else
            local text = body:match('"' .. oldName .. '"%s*:.-(%a+)%s*%]%s*%]')
            if text == 'true' or text == 'false' then value = (text == 'true') end
        end
        if type(value) == 'boolean' then
            target[0] = value
            moved[#moved + 1] = oldName
        end
    end

    if #moved > 0 then
        log.info("migrated from autobind: %s", table.concat(moved, ', '))
    end
end

-- The release (akacross.updater): config/vstorage/update.json; the UI half is
-- akacross.update_ui.

local release = updaterM.release{
    label = 'Vstorage', mod = MOD_ID, repo = REPO_URL, version = scriptVersion,
    scriptPath = thisScriptRef.path, command = '/v', log = log,
    say = function(t) formattedAddChatMessage(t) end,
    toast = function(text, kind) notification.Notification(scriptName, text, kind or 'info', 8.0) end,
    reload = function() thisScriptRef:reload() end,
}

local cfg = configM.open('vstorage')
    -- No clear hook: every field is a scalar or a cdata struct.
    :register('vstorage', VStorage, {schema = {version = 1}})
    :register('settings', Settings, {schema = {version = 1, ranges = {uiScale = {0.5, 2.0}}}})
    :register('windows', Windows, {schema = {version = 1}})
    :register('keybinds', Keybinds, {
        schema = {version = 1},
        -- Clears only the binds the file restores.
        clear = hotkeysM.clearSaved,
    })

-- The store writes a directory per server under config/vstorage/, told the
-- directory the config set created.
storeM.setup{
    root   = cfg.dir,
    exists = doesDirectoryExist,
    mkdir  = createDirectory,
    log    = log.scope('store').line,
}

--[[
    migrateOwnLayout(): this mod's first builds kept the lists inside
    vstorage.json as `Vehicles[serverId][characterName]`. After cfg:load()
    cjc has merged that key onto VStorage (it copies every key it finds), so
    this moves the lists to the store, deletes the field and rewrites the
    file. Idempotent: afterwards there is no `Vehicles` to find.
]]
local function migrateOwnLayout()
    local held = VStorage.Vehicles
    VStorage.Vehicles = nil
    if type(held) ~= 'table' or next(held) == nil then return end

    local n = storageM.importNested(held)
    if n > 0 then
        log.info("moved %d character list(s) into config/vstorage/<server>/", n)
    end
    -- Rewrite without the field.
    cfg:save('vstorage')
end

-- "First run?" is asked before the migration, which fills in what is probed.
local firstRun
do
    local probe = io.open(getWorkingDirectory() .. '\\config\\vstorage\\vstorage.json', 'r')
    firstRun = probe == nil
    if probe then probe:close() end
end

release:register(cfg)   -- config/vstorage/update.json
cfg:load()
cfg:autosave{quiet = 2000}

-- Right after load, before anything reads a list.
migrateOwnLayout()

-- After load(): cjc snapshots the table on first load for reset, and migrated
-- values applied before would become the factory defaults.
if firstRun then
    migrateFromAutobind()
    cfg:save('vstorage')
end

-- A settings window is never restored open.
Windows.states.Settings[0] = false

-- A file in which every bind is empty gets the shipped chords back.
bindSet:repair(cfg, 'keybinds')

-- ---------------------------------------------------------------------------
-- Ownership
-- ---------------------------------------------------------------------------
--[[
    Declared before anything is driven. Three claims:

      vstorage.dialog    who ANSWERS the storage dialog (through akacross.dialog,
                         dialogM.register below)
      vstorage.commands  who registers /v, /vst and friends (registration does
                         not arbitrate; autobind gates its registrar on this)
      vstorage.window    who draws the window
]]
-- The claim set (akacross.claims): supersedes autobind's copy, refreshed by
-- the main loop, handed back on unload. Logs who it stands down for.
local claimSet = claimsM.join{script = scriptName, supersedes = {'autobind'},
    claims = {'vstorage.commands', 'vstorage.window'}, log = log}

-- Shared roleplay facts: the character name (the store's key) and the mute
-- state (a refetch must not spend an eaten chat line). `script` arbitrates
-- the /stats request; this mod parses the reply.
rpM.setup{script = scriptName, claims = claimsM, log = log.scope('rp').line}
loginM.setup{
    rp = rpM,
    log = log.scope('commands'),
    allowed = function() return stateM.loginActive() end,
}
local loginRead
local loginReadEpoch

-- ---------------------------------------------------------------------------
-- Server detection: rpM.tick() in main(). The store is keyed by server id, so
-- without it another server's garage would land in Horizon's bucket.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- The acquisition source
-- ---------------------------------------------------------------------------
-- How this client learns what is stored (the dialog's title and rows, the chat
-- lines reporting changes) is per server; everything else is not. A server
-- without a source is INERT: a dialog response acts, so another server's rows
-- must never be answered. Horizon is the only source (Unity: none until
-- captured). Every source takes the same injection.
local SOURCE_DEPS = {
    mark      = function(status, vehName, fallback)
        return storageM.mark(status, vehName, fallback)
    end,
    lastIndex = function() return driverM.lastIndex() end,
    log       = log.scope('source').line,
}

local sources = sourceM.new{label = shortName:upper()}
for _, impl in ipairs({sourceHrpM}) do
    impl.setup(SOURCE_DEPS)
    sources:register(impl)
end

-- Server facts follow the source (`capacity`, `spawnCap`, for the header), so
-- the model stays server-agnostic.
sources:onSelect(function(impl)
    if impl then storageM.setLimits(impl.capacity, impl.spawnCap) end
    if impl and type(impl.statuses) == 'table' then
        for name, spec in pairs(impl.statuses) do storageM.addStatus(name, spec) end
    end
    panelM.invalidate()
end)

-- Selection follows the server; before detection rp.profileId() is the default
-- 'hrp', and onProfile corrects it.
sources:selectFor(rpM.profileId())
if rpM.onProfile then
    rpM.onProfile(function(profile) sources:selectFor(profile.id) end)
end

local function activeSource() return sources:current() end
local function storageCommand()
    local src = activeSource()
    return src and src.command or nil
end

-- ---------------------------------------------------------------------------
-- The dialog driver
-- ---------------------------------------------------------------------------
-- dialogM.setup selects this mod's local-id block and wires the claim:
-- register() below claims `vehicleStorage`.
dialogM.setup{script = scriptName, claims = claimsM}

driverM.setup{
    owns    = function() return dialogM.owns('vehicleStorage') end,
    send    = sampSendChat,
    respond = sampSendDialogResponse,
    notify  = formattedAddChatMessage,
    log     = log.scope('driver').line,
}

--[[
    Ask the server for the list, unless it would waste the chat line:

      no source     nothing knows what to send or how to read the reply
      not enabled   the user turned tracking off; the command falls through
      muted         a command sent while muted is eaten and extends the mute
      not in game   gamestate 3 is "connected and spawned"
]]
local function refetch(quiet)
    local command = storageCommand()
    if not command then
        if not quiet then
            formattedAddChatMessage("No storage source for this server yet.", clr_YELLOW)
        end
        return false
    end
    if not VStorage.Enabled[0] then return false end
    if sampGetGamestate() ~= 3 then return false end
    if rpM.muted() then
        if not quiet then
            formattedAddChatMessage(("Muted for another %.0fs; try again after.")
                :format(rpM.muteRemaining()), clr_YELLOW)
        end
        return false
    end
    return driverM.requestList(command)
end

--- Ask for a specific slot. Same guards; `id` is the SERVER slot, 0-based.
local function spawnSlot(id)
    local command = storageCommand()
    if not command or not VStorage.Enabled[0] then return false end
    if sampGetGamestate() ~= 3 then return false end
    if rpM.muted() then
        formattedAddChatMessage(("Muted for another %.0fs; try again after.")
            :format(rpM.muteRemaining()), clr_YELLOW)
        return false
    end
    return driverM.requestSpawn(command, id)
end

-- Clear this character's list and read it back: absorb() merges, so only a
-- clear removes a vehicle that was sold.
local function resetStorage()
    if not storageM.ready() then
        formattedAddChatMessage("Your character is not identified yet.", clr_YELLOW)
        return
    end
    storageM.clear()
    driverM.forget()
    panelM.invalidate()
    if refetch() then
        formattedAddChatMessage("Storage cleared, reading it back...")
    else
        formattedAddChatMessage("Storage cleared.", clr_YELLOW)
    end
end

-- Fold the parse into the store and drop the header cache (its counts changed).
local function absorb(entries)
    local n = storageM.absorb(entries)
    panelM.invalidate()
    return n
end

dialogM.register('vehicleStorage', {
    match  = function(d)
        local src = activeSource()
        return src ~= nil and type(src.matchDialog) == 'function' and src.matchDialog(d)
    end,
    handle = function(d)
        -- Tracking off: the dialog is the server's (no parse, no response, no
        -- suppression).
        if not VStorage.Enabled[0] then return nil end
        local src = activeSource()
        local result = driverM.handleDialog(d, src, absorb)
        if loginRead and loginRead.sent and not driverM.busy() then
            loginM.markDone('vstorage')
            loginRead = nil
        end
        -- Renumbering is a setting: with it off, the server's own text.
        if type(result) == 'table' and not VStorage.Renumber[0] then
            result[6] = d.text
        end
        return result
    end
})

-- ---------------------------------------------------------------------------
-- Fonts
-- ---------------------------------------------------------------------------
--[[
    Three faces from one file, in this order (Fonts[0] - the first added - is
    what the menu, popups and tooltips draw with):

      menu     the settings window. Follows the UI-scale slider.
      overlay  the storage window: the RESOLUTION factor times
               VStorage.OverlayScale, never the slider.
      xsmall   the three corner buttons, at 8:14 of the overlay face.

    Baked at size, not stretched (FontGlobalScale resizes every face).
]]
local UI_FONT_PX = 14.0
local SMALL_RATIO = 8.0 / 14.0

local FONT_ORDER = {'menu', 'overlay', 'xsmall'}

--- The window's pixel size: the resolution factor times its own multiplier,
--- with scaleM.font's readability floor. Never the UI-scale slider.
local function overlayFontPx()
    return math.max(8, UI_FONT_PX * scaleM.auto() * VStorage.OverlayScale[0])
end

-- The shared UI half (akacross.app): the FONT_ORDER faces, each with the Font
-- Awesome glyphs merged (without them ImGui draws '?'), re-baked on every scale
-- commit. `fontData` stays the global the panel reads.
-- Placing the storage window: with the settings window open or the layout
-- edited it shows even when closed or switched off; with nothing stored (or
-- off) it shows the panel's sample rows, whose clicks are swallowed (never a
-- /v). Not when another copy owns the window.
local function placingStorage()
    return Windows.states.Settings[0] or windowM.editing()
end

local function storageSample()
    return placingStorage() and (not VStorage.Enabled[0] or #storageM.list() == 0)
end

local app   -- the hooks below close over it
app = appM.new{
    imgui = imgui, scale = scaleM, style = styleM, window = windowM, cursor = cursorM,
    notification = notification, fontAtlas = fontAtlasM, icons = uiM, imguiF = imgui_funcs,
    name = scriptName, label = shortName:upper(), log = log,
    alive = function() return not terminating end,
    accent = ACCENT, accentDim = ACCENT_DIM, uiScale = Settings.uiScale,
    screenRes = screenRes,
    fonts = {faces = {
        {name = 'menu', icons = true},
        {name = 'overlay', size = overlayFontPx, icons = true},
        {name = 'xsmall', size = function() return math.max(8, overlayFontPx() * SMALL_RATIO) end, icons = true},
    }},
    onScale = function() panelM.buildScaledConstants() end,
    -- Inside the frame, the only place text may be measured (panel.measure());
    -- skipped while the window is closed.
    prepare = function()
        local storage = app.windows:get('Storage')
        if storage and (Windows.states.Storage[0] or placingStorage()) then
            panelM.measure(storage.size, storageSample() and #panelM.SAMPLE_ROWS or nil)
        end
    end,
}
local windows = app.windows
fontData = app.fonts

local function buildScaledConstants()
    panelM.buildScaledConstants()
end

-- ---------------------------------------------------------------------------
-- Windows
-- ---------------------------------------------------------------------------
local noBackground = imgui.ImVec4(0, 0, 0, 0)

local STORAGE_W, STORAGE_H = panelM.designSize()

-- The storage window: a table whose four column positions are the design, so a
-- fixed width (no auto-size moving columns), and no text measured in its sizer.
windows:add('Storage', {
    refresh = 15,   -- a list that changes on events; held in between
    -- Always open: Windows.states.Storage is read in conditions, so the window
    -- can show while placed even when closed or off.
    open = new.bool(true),
    conditions = function()
        return claimSet:owns('vstorage.window')
            and ((VStorage.Enabled[0] and VStorage.Menu[0] and Windows.states.Storage[0])
                or placingStorage())
    end,
    pos = Windows.positions.Storage,
    pivot = VStorage.Pivot,
    borderSize = VStorage.BorderSize,
    size = imgui.ImVec2(STORAGE_W, STORAGE_H),
    -- Moved and resized only while the layout is edited; the corner pin is this
    -- mod's Edit layout (a local edit, never persisted). The wheel sets the
    -- Window scale (a re-bake once it rests).
    movable = true, label = 'Storage',
    resize = {get = function() return VStorage.OverlayScale end, min = 0.5, max = 3.0,
        onCommit = function() app:requestScale() end},
    titlebarHeight = new.int(-1),
    overlay = new.bool(true),
    -- ROLE_WINDOW though `overlay` is true (title chrome vs focus/input policy):
    -- ROLE_OVERLAY adds NoMouseInputs, and every control here is a button (the
    -- row's spawn cell, the corner pin/lock/enter). Escape: no `escape` field and
    -- allowCursor false, so this window never takes it.
    role = windowM.ROLE_WINDOW,
    allowCursor = new.bool(false),
    -- Width only: the height is measured from the row count every frame
    -- (panelM.measure()), inside the clamp this leaves.
    sizer = function(size)
        size.x = scaleM.i(STORAGE_W)
        scaleM.clampToScreen(size, 0.92)
    end,
    style = function(p)
        p:color(imgui.Col.WindowBg, VStorage.ShowBackground[0] and VStorage.BackgroundColor or noBackground)
        p:color(imgui.Col.Border, VStorage.ShowBorder[0] and VStorage.BorderColor
            or (VStorage.ShowBackground[0] and VStorage.BackgroundColor or noBackground))
        p:varFloat(imgui.StyleVar.WindowBorderSize, VStorage.BorderSize[0])
        p:varFloat(imgui.StyleVar.WindowRounding, VStorage.Rounding[0])
        p:varVec2(imgui.StyleVar.WindowPadding, VStorage.Padding)
        -- The window's own face (VStorage.OverlayScale). PushFont(nil) faults
        -- after a failed atlas rebuild.
        if fontData.overlay.ptr then p:font(fontData.overlay.ptr) end
    end,
    draw = function()
        local src = activeSource()
        panelM.render{
            label = 'Vehicle Storage',
            lockLabel = (VStorage.ShowLock[0] and src and src.lockCommand)
                and ('Lock and unlock your vehicle (%s).'):format(src.lockCommand)
                or nil,
            canSpawn = not driverM.busy(),
            sample = storageSample(),
        }
    end,
})

-- ---------------------------------------------------------------------------
-- Settings window
-- ---------------------------------------------------------------------------
-- Sized by the tallest tab, Storage (~425px of body at 1.00x in moondev), plus
-- ~180px of title, card, tabs and footer: 618 leaves ~20px. Inside the sizer's
-- 0.92-of-screen clamp at 1280x800.
local SETTINGS_DESIGN = {w = 640, h = 618}

-- ---------------------------------------------------------------------------
-- The status card
-- ---------------------------------------------------------------------------
-- Whose garage this is: the store is keyed on server and character, and "my list
-- is empty" otherwise looks like "the name has not arrived yet" (normal for a
-- few seconds after a connect). Strings cached on what decides them.

local cardCache = {onFor = nil, on = '', whoFor = nil, who = '', statusFor = nil, status = ''}

local function cardTitle()
    local on = VStorage.Enabled[0]
    if cardCache.onFor ~= on then
        cardCache.onFor = on
        cardCache.on = on and 'VEHICLE STORAGE ON' or 'VEHICLE STORAGE OFF'
    end
    return cardCache.on
end

--- Which garage the numbers below belong to.
local function cardRight()
    local who = storageM.character()
    local key = who and (storageM.serverId() .. ':' .. who) or false
    if cardCache.whoFor ~= key then
        cardCache.whoFor = key
        cardCache.who = key or 'no character yet'
    end
    return cardCache.who
end

--- The most disabling reason wins: another owner, then the switch, then an
--- unknown character, then nothing stored.
local function cardStatus()
    local taken = claimSet:deferring('vstorage.window')
    local out, held, capacity = storageM.counts()
    local key = taken
        or (not VStorage.Enabled[0] and 'off')
        or (not storageM.ready() and 'unknown')
        or (out * 100000 + held * 100 + (capacity or 0))

    if cardCache.statusFor ~= key then
        cardCache.statusFor = key
        if taken then
            cardCache.status = ('%s owns the storage window; this copy is standing down'):format(taken)
        elseif key == 'off' then
            cardCache.status = 'Vehicle storage is switched off'
        elseif key == 'unknown' then
            cardCache.status = 'Waiting for the character name'
        elseif held == 0 then
            cardCache.status = 'Nothing stored for this character yet'
        else
            cardCache.status = ('%d of %d stored, %d out'):format(held, capacity or held, out)
        end
    end
    return cardCache.status
end

local CARD = {
    title = cardTitle,
    right = cardRight,
    status = cardStatus,
    tooltip = 'Click to switch vehicle storage on or off.',
    onClick = function() VStorage.Enabled[0] = not VStorage.Enabled[0] end,
}

-- The Interface tab (akacross.interface): the menu slider (pending behind Apply,
-- a re-bake) and the window multiplier (live, one re-bake when the drag ends).
local INTERFACE_OPTS = {
    uiScale = Settings.uiScale,
    -- Raises the flag: the re-bake runs in the before-frame hook.
    onApply = function() app:requestScale() end,
    scaleTooltip = 'Size of the settings window and every tooltip.\n' ..
        'The storage window has its own scale below.',
    overlays = {
        {
            label = 'Window scale',
            id = 'vstOverlay',
            cdata = VStorage.OverlayScale,
            min = 0.5, max = 3.0,
            tooltip = 'Size of the on-screen storage window, independent of the menu.\n' ..
                'It already grows with your resolution; this is on top of that.',
            -- Drag end only: one re-bake.
            onCommit = function() app:requestScale() end,
        },
    },
    factors = {
        {label = 'Menu', value = scaleM.get},
        {label = 'Window', value = function() return scaleM.auto() * VStorage.OverlayScale[0] end},
    },
    notes = {
        'Each scale bakes its own face; the window ignores the menu slider by design.',
        "The window's border, padding and alignment are on the Window tab.",
    },
}

-- The settings tabs: Storage and Window from vstorage.settings; Keybinds,
-- Interface and Updates are shared modules wired here (the entry holds the bind set and
-- the scales).
local TABS = {}
for _, tab in ipairs(settingsM.TABS) do TABS[#TABS + 1] = tab end
TABS[#TABS + 1] = {
    id = 'keys', label = 'Keybinds',
    draw = function() bindSet:render() end,
}
TABS[#TABS + 1] = {
    id = 'iface', label = 'Interface',
    draw = function()
        -- Re-pointed each frame: a config reset can swap the cdata.
        INTERFACE_OPTS.uiScale = Settings.uiScale
        INTERFACE_OPTS.overlays[1].cdata = VStorage.OverlayScale
        interfaceM.render(INTERFACE_OPTS)
    end,
}
TABS[#TABS + 1] = {
    id = 'upd', label = 'Updates',
    draw = function() updateUiM.tab(release) end,
}

-- Point the window specs back at the config's cdata after a reset: cjc REPLACES
-- an object when the type changed, and the registry holds VStorage.Pivot,
-- VStorage.BorderSize and the Windows.*.* bools directly.
local function rebindWindowConfig()
    if not windows then return end
    local storage = windows:get('Storage')
    if storage then
        storage.pos        = Windows.positions.Storage
        -- Not `open`: the window keeps its always-true one.
        storage.pivot      = VStorage.Pivot
        storage.borderSize = VStorage.BorderSize
    end
    local settings = windows:get('Storage Settings')
    if settings then
        settings.pos  = Windows.positions.Settings
        settings.open = Windows.states.Settings
    end
end

-- Save / Reset to defaults / Close (akacross.style).
local settingsFooter = styleM.footer{
    save = function()
        cfg:save()
        notification.Notification(scriptName, "Settings saved.", "success", 5.0)
    end,
    reset = function()
        -- Settings only (the vehicle lists are not in this config).
        cfg:reset()
        bindSet:reset()   -- cjc cannot reset binds; the set restores its own
        settingsM.resync()   -- the scratch buffers still hold the old colours
        interfaceM.resync(Settings.uiScale) -- and so does the pending scale
        rebindWindowConfig() -- and the registry may hold replaced cdata
        panelM.invalidate()
        -- Keep this window open (the reset closes states.Settings).
        Windows.states.Settings[0] = true
        app:requestScale()
        notification.Notification(scriptName, "Settings reset to defaults.", "warn", 6.0)
    end,
    close = function() Windows.states.Settings[0] = false end,
}

windows:add('Storage Settings', {
    open = Windows.states.Settings,
    pos = Windows.positions.Settings,
    pivot = imgui.ImVec2(0.5, 0.5),
    size = imgui.ImVec2(SETTINGS_DESIGN.w, SETTINGS_DESIGN.h),
    -- NoTitleBar: the registry's shared bar; titlebarHeight is its height and the
    -- drag zone.
    flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse
        + imgui.WindowFlags.NoSavedSettings + imgui.WindowFlags.NoTitleBar,
    borderSize = new.float(1),
    dragging = new.bool(true),
    titlebarHeight = new.int(30),
    overlay = new.bool(false),
    role = windowM.ROLE_WINDOW,
    allowCursor = new.bool(true),
    sizer = function(size)
        size.x = scaleM.i(SETTINGS_DESIGN.w)
        size.y = scaleM.i(SETTINGS_DESIGN.h)
        scaleM.clampToScreen(size, 0.92)
    end,
    draw = function()
        styleM.card(CARD)
        updateUiM.banner(release)

        styleM.tabBodies("##vstTabs", "##vstBody_", TABS, styleM.tabBodySize)

        settingsFooter()
    end,
})

-- ---------------------------------------------------------------------------
-- Panel wiring
-- ---------------------------------------------------------------------------
-- A status word's colour from the model's own table: out is amber, spawnable
-- green, anything the server took away red - so a new status needs no UI edit.
local STATUS_COLORS = {
    spawnable = imgui.ImVec4(0.30, 0.86, 0.30, 1.0),  -- ready to take out
    out       = imgui.ImVec4(1.00, 0.80, 0.20, 1.0),  -- away from storage
    blocked   = imgui.ImVec4(0.90, 0.30, 0.30, 1.0),  -- the server will refuse
}

local function colorForStatus(status)
    local spec = storageM.statusOf(status)
    if spec.out then return STATUS_COLORS.out end
    if spec.spawnable then return STATUS_COLORS.spawnable end
    return STATUS_COLORS.blocked
end

-- Set by the ImGui callback, consumed by main() next tick (injected from the
-- callback it would be a frame late for GTA controls).
local enterTogglePending = false

local function enterToggleTick()
    if not enterTogglePending then return end
    enterTogglePending = false

    if pad.areControlsDisabled() then return end

    local ped = playerPed
    local key = isCharInAnyCar(ped)
        and gkeys.vehicle.EXITVEHICLE
        or gkeys.player.ENTERVEHICLE
    pad.setKeyJustDown(key)
end

panelM.setup{
    spawn = function(id) spawnSlot(id) end,
    lock = function()
        local src = activeSource()
        if src and src.lockCommand then sampSendChat(src.lockCommand) end
    end,
    toggleEnter = function()
        enterTogglePending = true
    end,
    colorOf = colorForStatus,
    -- [0] is "editing": setting it starts or ends this mod's layout edit.
    dragging = setmetatable({}, {
        __index = function(_, k) if k == 0 then return windowM.editing() end end,
        __newindex = function(_, k, v) if k == 0 then windowM.setEditing('local', v) end end,
    }),
    -- A function: every atlas rebuild (a UI-scale change) destroys the ImFonts,
    -- so the current face is read each frame (vstorage.panel).
    smallFont = function() return fontData.xsmall.ptr end,
}

settingsM.setSourceRegistry(sources)
settingsM.setResetCallback(resetStorage)
settingsM.setSizeCallback(function() app:requestScale() end)
settingsM.resync()
buildScaledConstants()
scaleM.onRebuild(buildScaledConstants)   -- before app:start()'s buildSizes

stateM.setup{
    chatActive = sampIsChatInputActive,
    chatText   = sampGetChatInputText,
}

updateUiM.attach(release, app)
app:start()

-- ---------------------------------------------------------------------------
-- Server messages
-- ---------------------------------------------------------------------------
-- One onServerMessage per Lua state: the source owns the lines reporting a
-- storage change, akacross.rp the identity and mute lines. rp.feed first (it
-- only observes): the character name must be known before a dialog is filed.
function sampev.onServerMessage(color, text)
    local key = rpM.feed(color, text)
    loginM.feedRp(key)
    if key == 'welcome' then
        driverM.forget()
        loginRead, loginReadEpoch = nil, nil
    end
    -- The reply to the login /stats this script sent: hidden through the gate
    -- only (scripts after us need its org line).
    if chatGate and loginM.ownStatsLine(text) and chatGate:hide(color, text) then return end
    if not VStorage.Enabled[0] then return end
    -- A hidden or rewritten line still reaches every later script as sent; the
    -- gate applies it for the client only.
    local result = sources:feedMessage(color, text)
    if chatGate then return chatGate:route(color, text, result) end
    return result
end

function sampev.onSendCommand(command)
    if command == '/stats' and not loginM.sendingStats() then loginM.manualStatsSent() end
end

function sampev.onShowTextDraw(id, data)
    if type(data) == 'table' then loginM.feedTextDraw(data.text) end
end

function sampev.onTogglePlayerSpectating(on) stateM.feedSpectating(on) end

function sampev.onSendDialogResponse() loginM.dialogClosed() end

function sampev.onShowDialog(id, style, title, button1, button2, text)
    loginM.feedDialog()
    return dialogM.dispatch(id, style, title, button1, button2, text)
end

-- A fresh connection is a fresh session: the server despawns personal vehicles
-- when their owner leaves. The intents are dropped now (a request in flight must
-- not answer the next connection's first dialog); normalize() runs once the
-- identity is known.
function sampev.onConnectionRejected()
    driverM.forget()
    loginM.reset()
    loginRead, loginReadEpoch = nil, nil
end

-- A new character means a new list and its sweep. Polled (one string compare a
-- frame), not on rpM.onIdentity: that fires on the /stats org line, far later
-- than the name (or never, where the org line does not parse), and a poll also
-- catches a character switch without a reconnect.
-- Changed lists are written every ten seconds at most (a quiet session never
-- writes); a crash costs a few seconds of statuses, which the next fetch repairs.
local FLUSH_EVERY = 10.0
local lastFlush = 0

local function flushStorage()
    if not storageM.dirty() then return end
    local now = os.clock()
    if (now - lastFlush) < FLUSH_EVERY then return end
    lastFlush = now
    storageM.flush()
end

local lastCharacter = nil

local function watchCharacter()
    local name = storageM.character()
    local epoch = loginM.state().welcomeAt
    if name == lastCharacter and epoch == loginReadEpoch then return end
    -- A welcome already reset loginM, even for the same character reconnecting:
    -- not again here.
    if name ~= lastCharacter and lastCharacter and epoch == loginReadEpoch then
        loginM.feedRp('welcome')
        epoch = loginM.state().welcomeAt
    end
    lastCharacter, loginReadEpoch = name, epoch
    loginRead = (name and epoch) and {character = name, sent = false} or nil
    driverM.forget()
    if not name or not epoch then return end

    -- Only the transient statuses end with the session (the server despawns
    -- personal vehicles); Impounded and Disabled outlive it.
    -- Flush the outgoing character before switching (someone switching is about
    -- to quit or reconnect).
    storageM.flush()

    local swept = storageM.normalize()
    panelM.invalidate()
    log.info("%s on %s - %d vehicle(s) held%s", name, storageM.serverId(), #storageM.list(),
        swept > 0 and (', %d reset to Stored'):format(swept) or '')
end

-- One login read, no resend. A refusal before sending keeps the request armed;
-- after sending, a missing dialog ends at the shared timeout and its intent is
-- cleared (or the next manual dialog would be eaten).
local function readOnLogin()
    if not loginRead then return end
    if loginRead.sent then
        if loginM.state().doneAt.vstorage then
            local intent = driverM.state()
            if intent.populating and intent.requestId == loginRead.requestId then
                driverM.clearIntent()
            end
            loginRead = nil
        end
        return
    end
    if not claimSet:owns('vstorage.commands') or not VStorage.ReadOnLogin[0]
        or not storageM.ready() or driverM.busy() or not stateM.loginActive()
        or not loginM.due('vstorage') then return end
    if refetch(true) then
        loginRead.sent = true
        loginRead.requestId = driverM.state().requestId
        loginM.markSent('vstorage')
    end
end

-- ---------------------------------------------------------------------------
-- Keybinds
-- ---------------------------------------------------------------------------
local keyFunctions = {
    StorageWindow = function()
        Windows.states.Storage[0] = not Windows.states.Storage[0]
    end,
    Refetch = function() resetStorage() end,
}

-- Key capture for the Keybinds tab (consumed, so binding a key does not also fire
-- it).
function onWindowMessage(msg, wparam, lparam)
    -- An armed rebind takes the key first (Escape cancels it).
    if bindSet:message(msg, wparam) then return end
    if msg == 7 then stateM.feedFocus(true) elseif msg == 8 then stateM.feedFocus(false) end
    -- Escape closes the focused menu instead of opening the game's pause screen.
    if windowM.escapeKey(msg, wparam, lparam) then return end
end

-- ---------------------------------------------------------------------------
-- The window's own visibility: vstorage.state, from the two chat toggles; nil
-- (both off) leaves the window as the user put it.
-- ---------------------------------------------------------------------------
local function updateAutoVisibility()
    if not VStorage.Enabled[0] or not VStorage.Menu[0] then return end
    local want = stateM.shouldShow(VStorage.ChatOpen[0], VStorage.ChatText[0])
    if want ~= nil then Windows.states.Storage[0] = want end
end

-- ---------------------------------------------------------------------------
-- Commands
-- ---------------------------------------------------------------------------
-- /v, /vstorage, /vst. Sub-commands first: a lookup only runs on a slot number
-- or a partial model name, and "settings" is neither.
--- Forward-declared: defined below, next to the driver detail it needs.
local refetchOrSend

local function printUsage(cmd)
    formattedAddChatMessage(("v%s - vehicle storage."):format(scriptVersion))
    formattedAddChatMessage(("{6BB6E8}/%s{FFFFFF} - open the window, or the server dialog"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s [slot]{FFFFFF} - take out or store that slot"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s [name]{FFFFFF} - the same, by partial vehicle name"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s settings{FFFFFF} - the settings window"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s refetch{FFFFFF} - clear and read the list back"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s log{FFFFFF} - what vstorage shows in chat"):format(cmd))
end

local function listMatches(cmd, matches)
    formattedAddChatMessage(("Multiple vehicles match:"))
    for _, entry in ipairs(matches) do
        formattedAddChatMessage(("[Slot %d] %s - %s - %s"):format(
            (entry.id or 0) + 1,
            entry.vehicle or '?',
            entry.status or 'N/A',
            entry.location or 'N/A'))
    end
    formattedAddChatMessage(("Use /%s [slot] for the one you want."):format(cmd))
end

local function handleStorageCommand(cmd, params)
    params = (params or ""):gsub("^%s+", ""):gsub("%s+$", "")
    -- `/v log [level|area]` first, even with storage off (the whole word; no
    -- vehicle starts with "log").
    local logArgs = params:match('^%s*[Ll][Oo][Gg]%f[%A]%s*(.-)%s*$')
    if logArgs then log.reply(logArgs, ('/%s log'):format(cmd)) return end
    if release:command(params) then return end   -- /v update

    -- Tracking off: /v is the server's, unchanged.
    if not VStorage.Enabled[0] then
        local command = storageCommand()
        sampSendChat(command or ('/' .. cmd))
        return
    end

    local sub = params:lower()
    if sub == 'help' then printUsage(cmd) return end
    if sub == 'settings' then
        Windows.states.Settings[0] = not Windows.states.Settings[0]
        return
    end
    if sub == 'refetch' or sub == 'reset' then resetStorage() return end

    if params == "" then
        -- A bare command: with a chat toggle on the window shows itself while
        -- typing, so open the server's dialog; with both off, toggle the window.
        if VStorage.Menu[0] and not VStorage.ChatOpen[0] and not VStorage.ChatText[0] then
            Windows.states.Storage[0] = not Windows.states.Storage[0]
        else
            refetchOrSend()
        end
        return
    end

    if not storageM.ready() then
        formattedAddChatMessage("Your character is not identified yet; try again in a moment.", clr_YELLOW)
        return
    end

    -- A SLOT is all digits (not tonumber(): "inf" is a number).
    if params:match('^%d+$') then
        local slot = tonumber(params)
        local capacity = select(3, storageM.counts())
        if slot < 1 or slot > capacity then
            formattedAddChatMessage(("Pick a slot between 1 and %d."):format(capacity), clr_YELLOW)
            return
        end
        local entry = storageM.bySlot(slot)
        if not entry then
            -- An empty list means "not read yet": the slot is sent on trust and
            -- the server decides.
            if #storageM.list() == 0 then
                formattedAddChatMessage("Storage has not been read yet; trying that slot anyway...")
                spawnSlot(slot - 1)
            else
                formattedAddChatMessage("No vehicle in that slot.", clr_YELLOW)
            end
            return
        end
        spawnSlot(entry.id)
        return
    end

    local matches = storageM.byName(params)
    if #matches == 0 then
        formattedAddChatMessage(("No vehicle matches '%s'."):format(params), clr_YELLOW)
    elseif #matches == 1 then
        spawnSlot(matches[1].id)
    else
        listMatches(cmd, matches)
    end
end

--- A bare command with the window auto-showing: open the server's dialog through
--- the driver (a request in flight is refused, not doubled).
function refetchOrSend()
    local command = storageCommand()
    if not command then
        sampSendChat('/vst')
        return
    end
    if driverM.busy() then return end
    -- Not requestList (that cancels out of the dialog): no intent, so the dialog
    -- is shown (renumbered).
    driverM.clearIntent()
    sampSendChat(command)
end

-- ---------------------------------------------------------------------------
-- Main
-- ---------------------------------------------------------------------------
local COMMANDS = {'v', 'vstorage', 'vst'}
local RESET_COMMANDS = {'resetvst', 'rvst'}

function main()
    if not isSampLoaded() then return end
    -- the SA-MP API is SAMPFUNCS' (and it needs CLEO for its opcodes)
    if not isSampfuncsLoaded() then log.error('SAMPFUNCS (with CLEO) is required - not starting') return end
    while not isSampAvailable() do wait(100) end
    release:start()   -- the post-update notice, then the startup check when turned on


    -- Only while this state owns them: registration does not arbitrate, and
    -- autobind's registrar unregisters before it registers.
    if claimSet:owns('vstorage.commands') then
        for _, cmd in ipairs(COMMANDS) do
            cmdM.register(cmd, function(params)
                local ok, err = pcall(handleStorageCommand, cmd, params)
                if not ok then log.error("/%s error: %s", cmd, tostring(err)) end
            end)
        end
        for _, cmd in ipairs(RESET_COMMANDS) do
            cmdM.register(cmd, function()
                local ok, err = pcall(resetStorage)
                if not ok then log.error("/%s error: %s", cmd, tostring(err)) end
            end)
        end
        log.info("ready - /v, /vstorage, /vst, /resetvst, /v settings, /v help")
    else
        log.info("another script owns the storage commands; window and dialog only")
    end
    -- a config file the schema had to reset was backed up first; say where
    for _, note in ipairs(cfg:notes()) do formattedAddChatMessage(note, clr_YELLOW) end

    -- Login, /stats, claims and config count in seconds: 20 times a second
    -- (loginM.state() copies a table per call). Input and the window that
    -- follows the chat stay every frame.
    local SLOW_EVERY, slowAt = 0.05, -math.huge
    while true do
        wait(0)
        enterToggleTick()
        local now = os.clock()
        local slow = now - slowAt >= SLOW_EVERY
        if slow then
            slowAt = now
            claimSet:tick()   -- claims refresh every 2 s
            rpM.tick()   -- server detection, once a second until a profile is known
            if chatGate then chatGate:pump() end
            loginM.tick()
            stateM.tickActivity()
            watchCharacter()
            loginM.tickStats()
            readOnLogin()
        end
        updateAutoVisibility()
        bindSet:poll(keyFunctions)
        if slow then
            flushStorage()
            cfg:poll(getGameTimer())
        end
    end
end

-- ---------------------------------------------------------------------------
-- Teardown
-- ---------------------------------------------------------------------------
function onScriptTerminate(scr, quitGame)
    if scr ~= thisScriptRef then return end
    -- Close the exit gate first.
    terminating = true
    pcall(cmdM.release, quitGame)   -- our chat commands; none while the game quits
    -- Both flushed even on a game quit (file I/O, not SA-MP): the lists change
    -- unasked, and settings writes are staged with a .bak.
    pcall(function() storageM.flush() end)
    pcall(function() cfg:flush() end)
    claimSet:shutdown()
end

-- A superseding or superseded script appearing/leaving changes who owns what.
function onScriptLoad() claimSet:loaded() end   -- another script came up: look now
