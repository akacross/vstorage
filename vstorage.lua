script_name("vstorage")
script_description("Vehicle storage, per server and per character. Reads the storage dialog, tracks what is out, and spawns a slot by number or by name.")
script_version("0.1.3")
script_authors("akacross")
script_url("https://akacross.net/")

--[[
    vstorage - the vehicle storage feature, extracted from autobind
    (SPLIT_RP.md B5).

    Scaffolded from wanted.lua, which is the template the last four extractions
    settled on: self-heal, akacross.deps, a namespaced config set,
    akacross.window, an owns() predicate over akacross.claims, and per-server
    acquisition behind akacross.source.

    WHAT MAKES THIS ONE DIFFERENT FROM WANTED

    wanted reads a stream. This one DRIVES A DIALOG, and that is a harder
    problem for exactly one reason: a dialog response is a decision the server
    acts on. Two scripts answering one storage dialog is not a race that
    settles itself - the second response lands as a fresh selection against the
    menu the first one opened, and the visible result is the wrong car spawned
    or sold. That is what akacross.dialog exists for (SPLIT_RP.md A4), and this
    is its first real consumer: both this mod and the autobind copy it came out
    of register the logical dialog `vehicleStorage`, claims resolves one owner,
    and the loser stays completely passive - it neither answers nor hides it.

    THE STORE IS KEYED BY SERVER AND BY CHARACTER, both. autobind held a flat
    `Vehicles[characterName]` because it only ever ran on Horizon; the same
    name on another server is a different garage and slot 7 there is a
    different car. See lib/vstorage/storage.lua.

    COEXISTENCE. autobind still owns its copy - nothing has been deleted from
    it yet, per the rule that has held for every extraction here: the old
    implementation stays until the new one is confirmed running in game. While
    both are loaded, this script supersedes autobind for the storage dialog,
    the window and the commands, so autobind goes quiet with no flag to
    remember to flip back, and unloading this hands the feature straight back.

    Settings live in config/vstorage/.
]]

local thisScriptRef = thisScript()
local scriptName    = thisScriptRef.name
local scriptVersion = thisScriptRef.version

-- Exit gate. Set true in onScriptTerminate so the OnFrame draw callback stops
-- before the D3D teardown. docs/CRASH_ANALYSIS.md step 0 (the #7/#8/#9 family):
-- the fault fires on a plain /q quit, drawing into a device that is being
-- released, so a renderer that keeps running through teardown is the exposure.
local terminating = false
local shortName   = "vst"

-- ---------------------------------------------------------------------------
-- Dependencies
-- ---------------------------------------------------------------------------
local DEPENDENCIES = {
    {name = 'moonloader',           var = 'moonloader'},
    {name = 'ffi',                  var = 'ffi'},
    {name = 'bit',                  var = 'bit'},
    {name = 'mimgui',               var = 'imgui'},
    {name = 'game.keys',            var = 'gkeys'},
    {name = 'samp.events',          var = 'sampev'},
    {name = 'vkeys'},                                    -- VK_* globals, a load side effect
    {name = 'akacross.colors',      var = 'colors'},     -- clr_* globals, likewise
    {name = 'akacross.functions',   var = 'extra_funcs'},
    {name = 'akacross.scale',       var = 'scaleM'},
    {name = 'akacross.config',      var = 'configM'},
    {name = 'akacross.window',      var = 'windowM'},
    {name = 'akacross.cursor',      var = 'cursorM'},
    {name = 'akacross.keybinds',    var = 'keybindsM'},
    {name = 'akacross.imgui_funcs', var = 'imgui_funcs'},
    {name = 'akacross.interface',   var = 'interfaceM'}, -- the shared UI-scale tab
    {name = 'akacross.source',      var = 'sourceM'},    -- the acquisition registry
    {name = 'akacross.dialog',      var = 'dialogM'},    -- one owner per logical dialog
    {name = 'akacross.ui',          var = 'uiM'},
    {name = 'akacross.rp',          var = 'rpM'},        -- mute + identity, derived locally
    {name = 'akacross.style'},                           -- required by the settings panel
    {name = 'akacross.claims',      var = 'claimsM', required = false},
    {name = 'vstorage.storage',     var = 'storageM'},
    {name = 'vstorage.store',       var = 'storeM'},
    {name = 'vstorage.driver',      var = 'driverM'},
    {name = 'vstorage.panel',       var = 'panelM'},
    {name = 'vstorage.settings',    var = 'settingsM'},
    {name = 'vstorage.state',       var = 'stateM'},
    -- acquisition, per server. Registered by id; the registry picks one from
    -- rp.profileId() and goes INERT on a server nothing is registered for.
    {name = 'vstorage.source.hrp',  var = 'sourceHrpM'},
    {name = 'vstorage.source.prp',  var = 'sourcePrpM'},
}

--[[
    Self-heal: the files this mod ships, and where to refetch them. Same
    contract as wanted's - a plain path list checked BEFORE anything is
    required, using nothing but MoonLoader natives, because the point is to
    repair the very files require() is about to look for.

    Third-party libraries (mimgui, vkeys, game.keys, samp.events, fAwesome)
    are excluded: not ours to redistribute, and a missing one is a broken
    install rather than a missing update.
]]
local LIB_URL = 'https://gitlab.com/akacross/vstorage/-/raw/main/lib/'
local OWN_FILES = {
    'akacross/claims.lua', 'akacross/colors.lua', 'akacross/config.lua',
    'akacross/cursor.lua', 'akacross/deps.lua', 'akacross/hash.lua', 'akacross/dialog.lua',
    'akacross/functions.lua', 'akacross/imgui_funcs.lua', 'akacross/interface.lua',
    'akacross/keybinds.lua', 'akacross/rp.lua', 'akacross/scale.lua',
    'akacross/source.lua', 'akacross/style.lua', 'akacross/ui.lua',
    'akacross/window.lua',
    'vstorage/driver.lua', 'vstorage/panel.lua', 'vstorage/settings.lua',
    'vstorage/state.lua', 'vstorage/storage.lua', 'vstorage/store.lua',
    'vstorage/source/hrp.lua', 'vstorage/source/prp.lua',
}

-- BOOTSTRAP: fetch the healer itself, if the healer is what is missing.
-- deps.selfHeal repairs lib/, and it lives in lib/akacross/deps.lua, so it is
-- the one file it cannot restore - and it is exactly the file a partial
-- extraction drops. Twelve lines of natives, then reload. This is the only
-- part that cannot be shared, because it is what makes the shared thing
-- loadable. See lib/akacross/deps.lua.
local function bootstrapDeps()
    if type(lua_thread) ~= 'table' or type(downloadUrlToFile) ~= 'function' then
        return false
    end
    local path = getWorkingDirectory() .. '\\lib\\akacross\\deps.lua'
    local probe = io.open(path, 'rb')
    local text = probe and probe:read('*a') or ''
    if probe then probe:close() end
    -- Present AND able to resolve release manifests (deps 0.5.0 `sync`). An
    -- older copy is replaced at most once per script version: the marker stops
    -- a branch still serving the old file from being refetched every launch.
    if text:find('function deps.sync', 1, true) then return false end
    if #text > 0 then
        local markerDir = getWorkingDirectory() .. '\\config\\vstorage'
        local mf = io.open(markerDir .. '\\.depsboot', 'rb')
        local seen = mf and mf:read('*a')
        if mf then mf:close() end
        if seen == scriptVersion then return false end
        createDirectory(markerDir)
        mf = io.open(markerDir .. '\\.depsboot', 'wb')
        if mf then mf:write(scriptVersion); mf:close() end
    end

    print('[' .. shortName:upper() .. '] lib/akacross/deps.lua is ' .. (#text > 0 and 'too old' or 'missing') .. ' - fetching it, then repairing the rest')
    createDirectory(getWorkingDirectory() .. '\\lib')
    createDirectory(getWorkingDirectory() .. '\\lib\\akacross')
    local staging = path .. '.new'
    os.remove(staging)
    downloadUrlToFile(LIB_URL .. 'akacross/deps.lua', staging, function(_, status)
        -- Reload rather than continue: everything below this point has already
        -- decided what deps is.
        if status == 6 then
            lua_thread.create(function()
                wait(750)   -- settle: status 6 fires before the handle closes
                if not loadfile(staging) then os.remove(staging) return end
                os.remove(path)
                if not os.rename(staging, path) then
                    -- Wine/Windows: rename fails while any handle is open
                    local src = io.open(staging, 'rb')
                    local dst = src and io.open(path, 'wb')
                    if dst then dst:write(src:read('*a')); dst:close() end
                    if src then src:close() end
                    os.remove(staging)
                end
                thisScriptRef:reload()
            end)
        end
    end)
    return true
end

if bootstrapDeps() then
    function main() wait(-1) end
    return
end

--[[
    SELF-HEAL, through akacross.deps.

    This was ~80 lines here, and the same ~80 lines in four other entries. The
    implementation is deps.selfHeal now; what stays is the only part that was
    ever per-mod - which files, from where, and where to put the loop-guard
    marker.

    SOFT-REQUIRED, and it has to be: deps.lua is itself one of the files a
    broken install may be missing, so a healer that cannot be loaded simply
    does not run. That is the honest answer rather than a fallback copy, which
    is what the five copies were.
]]
local function selfHeal()
    local okHeal, healer = pcall(require, 'akacross.deps')
    if not (okHeal and type(healer) == 'table') then return false end
    --[[
        deps 0.5.0 resolves this release's manifest (lib/vstorage/manifest.lua)
        against every other installed mod's: missing, stale and incompatible
        libraries are repaired, and a library another mod needs older is left
        alone. It falls back to the missing-files-only heal below when no
        manifest for this version can be had (a working copy).
    ]]
    if healer.sync then
        return healer.sync{
            label        = shortName:upper(),
            mod          = 'vstorage',
            version      = scriptVersion,
            manifestUrls = {
                'https://gitlab.com/akacross/vstorage/-/raw/main/lib/vstorage/manifest.lua',
                'https://gitlab.com/akacross/vstorage/-/raw/v' .. scriptVersion .. '/lib/vstorage/manifest.lua',
            },
            files        = OWN_FILES,
            baseUrl      = LIB_URL,
            markerDir    = getWorkingDirectory() .. '\\config\\vstorage',
            reinstallUrl = 'https://gitlab.com/akacross/vstorage/-/releases',
            reload       = function() thisScriptRef:reload() end,
        }
    end
    if not healer.selfHeal then return false end
    return healer.selfHeal{
        label        = shortName:upper(),
        files        = OWN_FILES,
        baseUrl      = LIB_URL,
        markerDir    = getWorkingDirectory() .. '\\config\\vstorage',
        reinstallUrl = 'https://gitlab.com/akacross/vstorage/-/releases',
        reload       = function() thisScriptRef:reload() end,
    }
end
if selfHeal() then
    function main() wait(-1) end
    return
end

-- akacross.deps is OPTIONAL: deleting lib/akacross/deps.lua must never stop a
-- script loading (docs/SHARED_RUNTIME.md).
local modules, depReport
local okDeps, deps = pcall(require, 'akacross.deps')
if okDeps and type(deps) == 'table' and deps.load then
    modules, depReport = deps.load(DEPENDENCIES, {label = shortName:upper()})
else
    modules, depReport = {}, {ok = true, missing = {}}
    for _, dep in ipairs(DEPENDENCIES) do
        local ok, result = pcall(require, dep.name)
        if ok and result then
            modules[dep.var] = result
        elseif dep.required ~= false then
            depReport.ok = false
            depReport.missing[#depReport.missing + 1] = dep.name
        end
    end
    if not depReport.ok then
        print(("[%s] cannot start - missing required module(s): %s")
            :format(shortName:upper(), table.concat(depReport.missing, ", ")))
    end
end
if not depReport.ok then return end

local imgui       = modules.imgui
local gkeys       = modules.gkeys
local sampev      = modules.sampev
local scaleM      = modules.scaleM
local configM     = modules.configM
local windowM     = modules.windowM
local cursorM     = modules.cursorM
local keybindsM   = modules.keybindsM
local imgui_funcs = modules.imgui_funcs
local interfaceM  = modules.interfaceM
local sourceM     = modules.sourceM
local dialogM     = modules.dialogM
local uiM         = modules.uiM
local rpM         = modules.rpM
local claimsM     = modules.claimsM
local storageM    = modules.storageM
local storeM      = modules.storeM
local driverM     = modules.driverM
local panelM      = modules.panelM
local settingsM   = modules.settingsM
local stateM      = modules.stateM
local sourceHrpM  = modules.sourceHrpM
local sourcePrpM  = modules.sourcePrpM

local new = imgui.new

--[[
    THE ACCENT, AND THE TITLE BAR FILL - the whole theme change for this mod.

    akacross.style 0.5.0 takes the accent pair as parameters, and deriveAccentColors
    pushes it through the section headings, the card edge and title, the
    checkmarks, the slider grabs, the tab highlights and the registry's default
    title bar. The metrics, the greys and the rounding stay the shared theme's,
    so this mod keeps tracking that file rather than drifting from a copy. There
    is no palette here.

    TWO COLOURS, BECAUSE THERE ARE TWO JOBS. ACCENT is the LIVE mark - check
    marks, slider grabs, the section headings, the card edge - and it is meant
    to be bright, because those are small. ACCENT_DIM is the RESTING FILL:
    tabs, headers, hover states, borders, separators. Those are large areas,
    and painting them at full accent turns a selected tab into a solid bar of
    pure colour with the label sitting on top of it. #1C6E78 is autofps's own
    dim half of the same pair, so this is that palette rather than a guess.

    style.apply takes both (0.5.0); pass one and it behaves like 0.4.0, pass
    none and the shared purple pair is unchanged.

    {r,g,b} floats: that is what style.toAccent takes (it also accepts an ImVec4
    out of a colour picker, which is how autobind feeds it a user setting). A
    hex integer is silently ignored and the shared purple comes back. Each mod
    declares its own pair rather than reading one from akacross.style, because
    autobind's accent is a USER SETTING - the shared module owns the role split,
    not the hue.

    TITLEBAR_FILL is the second argument. window 0.3.0's default onTitleBar lets
    the bar fill default to the ACTIVE ACCENT, which renders as a solid cyan
    strip; the look this matches puts the dark panel colour there and keeps the
    accent for things that are actually live.
]]
local ACCENT = {0x3A / 255, 0xCF / 255, 0xDE / 255}          -- autofps cyan #3ACFDE
local ACCENT_DIM = {0x1C / 255, 0x6E / 255, 0x78 / 255}      -- the resting fill, #1C6E78
local TITLEBAR_FILL = imgui.ImVec4(0x1A / 255, 0x20 / 255, 0x29 / 255, 1.0)  -- #1A2029

-- akacross.functions does setfenv(1, extra_funcs), so everything that LOOKS
-- like a global definition in that file (keycheck, PressTypes, string:upperFirst,
-- ...) actually lands on the module table. Requiring it is not enough; this call
-- publishes the helpers into _G. Without it `keycheck` is nil and the keybind
-- poll dies on the first press.
require('akacross.functions').install_globals()

-- ---------------------------------------------------------------------------
-- Chat helper
-- ---------------------------------------------------------------------------
--[[
    The chat tag.

    `formattedAddChatMessage` used to be written out here, and identically in
    four other entries - the shared runtime owns it now (akacross.functions).
    All this does is tell it which name to print.
]]
setChatTag(scriptName)

-- ---------------------------------------------------------------------------
-- Config
-- ---------------------------------------------------------------------------
--[[
    A global, read at call time by the modules, exactly as it was under
    autobind - which is why the settings panel moved across with its call sites
    untouched.

    Values stay cdata because that is what carbJsonConfig persists and rebuilds
    ({"cdata","<ctype>",[value]}); a plain-value table would have it construct
    cdata INTO the table, and a cdata `false` is truthy.

    RENAMED FIELDS, and only where the old name was actively misleading:

        enable        -> Enabled
        menu          -> Menu
        chatInput     -> ChatOpen    (the box is open)
        chatInputText -> ChatText    (the box is open AND starts with /v)

    The last two are the ones that mattered: nothing in "chatInput" versus
    "chatInputText" says which is the broader condition, and both read as
    internal state rather than as settings. migrateFromAutobind() below maps
    the old names onto the new, so a user's tuned settings come across.
]]
--[[
    THE VEHICLE LIST IS NOT IN HERE, and that is the point of the split.

    It started as `VStorage.Vehicles[server][character]`, because that is where
    autobind kept it. It now lives in one file per character per server under
    config/vstorage/<server>/ - see lib/vstorage/store.lua for the three reasons,
    the third of which was that a vehicle list living in a config table made
    "Reset to defaults" wipe the user's storage, and the fix for THAT was a
    save-reset-restore dance in both reset paths. Moving the list out deleted
    the modelling error and both workarounds with it.

    What is left here is settings, and only settings.
]]
VStorage = {
    Enabled  = new.bool(true),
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

    --[[
        The window's own size multiplier, independent of Settings.uiScale on
        purpose - same split wanted's list and driving's speedo make. The
        settings window is a menu you lean into; this one is read at a glance
        while the chat box is open, and the two want different sizes.

        It rides the RESOLUTION factor (scaleM.auto) and never the UI-scale
        slider, so making the menu bigger does not drag the table up with it.
    ]]
    OverlayScale = new.float[1](1.0),
}

-- ---------------------------------------------------------------------------
-- The store
-- ---------------------------------------------------------------------------
--[[
    Both keys come from akacross.rp, and neither is this mod's to derive.

    BOUND BEFORE THE MIGRATION RUNS, and that ordering is load-bearing:
    migrateFromAutobind() imports through this module, so a model with no
    `write` silently migrates nothing - and silently, because "no list to
    migrate" and "nowhere to put it" are the same return value. Binding is
    pure assignment and reads nothing, so it is safe this early.

    The STORE is set up later, once akacross.config has created the directory
    it writes into and can say where it is; nothing calls read or write in
    between.

    The character name is the one that is NOT available at load: it arrives
    with the welcome line and the /stats reply, several seconds after a
    connect. Everything downstream is written to cope with nil - the store
    returns an empty list, the window says "identifying...", and a dialog that
    somehow arrived first is dropped rather than filed under the wrong name.
]]
storageM.bind{
    character = function() return rpM.identity().name end,
    server    = function() return rpM.profileId() end,
    read      = function(server, name) return storeM.read(server, name) end,
    write     = function(server, name, list) return storeM.write(server, name, list) end,
    log       = print,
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
        -- not persisted open: a settings window that reopens itself every
        -- launch is a nuisance, and it is one command away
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

-- Captured before any config machinery has touched the table: the clear hook
-- empties these lists before cjc snapshots them, so cjc's own "default" for a
-- bind is no keys at all. See akacross.keybinds.
local KEYBIND_DEFAULTS = keybindsM.captureDefaults(Keybinds)
local function restoreDefaultKeybinds()
    keybindsM.restoreDefaults(Keybinds, KEYBIND_DEFAULTS)
end

-- ---------------------------------------------------------------------------
-- Config migration: autobind -> vstorage
-- ---------------------------------------------------------------------------
--[[
    Adopt the user's tuned settings and their stored vehicle list on first run
    instead of handing them defaults. READ-ONLY against autobind's file, always:
    autobind still reads its own copy until the feature is deleted from it, and
    a user who unloads this mod must find their old settings intact.

    NOT A FILE COPY, unlike wanted's migration, and it could not have been. Two
    things are different in this config:

      1. Four keys were RENAMED (enable -> Enabled, and so on), so a byte copy
         would land settings under names nothing reads.
      2. `Vehicles` changed shape - autobind's flat map by character has to be
         folded under a server id.

    So this decodes autobind's file, maps what it recognises, and writes
    nothing back. Idempotent by construction: it only runs when this mod has no
    config of its own yet.

    HORIZON, not "whatever server we are on now". autobind's parser is
    Horizon's dialog format, so a list in its file could not have come from
    anywhere else - folding it under the CURRENT server would file a Horizon
    garage under Paraiso the first time this mod started there.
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

    --[[
        The vehicle list, read back through carbJsonConfig - the codec that
        WROTE the file. Every value in there is enveloped - a string becomes
        a two-element array of "string" and the text, a bool becomes three
        elements of "cdata", the ctype and a one-element array - and cjc is
        what knows how to unwrap each form. A second JSON reader would have to
        agree with it about all of them, and would drift the first time cjc
        changed.

        A THROWAWAY TARGET, never the live config. cjc merges every key it
        finds, including the four renamed booleans and the ImVec2/ImVec4
        fields, and the point here is to read autobind's names rather than let
        them land on ours.

        Contained in a pcall for one specific reason: cjc rebuilds cdata by
        ctype name, so a config carrying a struct this build does not declare
        raises out of ffi.new. That must degrade to "no list migrated", not to
        a mod that will not start.
    ]]
    local probe = {Vehicles = {}}
    local okProbe, err = pcall(function()
        require('carbJsonConfig').load(path, probe)
    end)
    if not okProbe then
        print(("[%s] could not read autobind's storage list: %s")
            :format(shortName:upper(), tostring(err)))
    elseif type(probe.Vehicles) == 'table' then
        local n = storageM.importFlat(probe.Vehicles, AUTOBIND_SOURCE_SERVER)
        if n > 0 then moved[#moved + 1] = ('%d character list(s)'):format(n) end
    end

    --[[
        The four booleans, under their old names. Taken from the probe when it
        loaded, and from the raw text when it did not - cjc writes a bool as
        the string "cdata", then the ctype, then a one-element array holding
        the value, so the value is simply the first true/false after the key
        name, which a pattern can lift without a parser.

        Worth the fallback: these are the settings a user would actually notice
        missing, and they are recoverable even from a file whose cdata this
        build cannot rebuild.
    ]]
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
        print(("[%s] migrated from autobind: %s")
            :format(shortName:upper(), table.concat(moved, ', ')))
    end
end

-- register() must see the defaults: cjc snapshots them for reset on first load
local cfg = configM.open('vstorage')
    -- No clear hook: every field in here is a scalar or a cdata struct, so
    -- cjc's merge is a straight overwrite. The one field that needed one - the
    -- vehicle list, which must replace rather than merge or a sold car comes
    -- back every launch - is not in this table any more.
    :register('vstorage', VStorage)
    :register('settings', Settings)
    :register('windows', Windows)
    :register('keybinds', Keybinds, {
        -- Lists must replace, not merge, or a rebound key accumulates - but
        -- clear ONLY the binds the file will restore, or a bind added in a
        -- later version loads with no keys at all.
        clear = function(t, raw)
            for name, bind in pairs(t) do
                if type(bind) == 'table' and raw:find('"' .. name .. '"', 1, true) then
                    bind.Keys, bind.Types = {}, {}
                end
            end
        end
    })

--[[
    The store writes a directory per server under config/vstorage/, so it is
    set up the moment the config set has created that - and it is told the
    directory rather than re-deriving it, so the two can never disagree about
    where this mod's files live.
]]
storeM.setup{
    root   = cfg.dir,
    exists = doesDirectoryExist,
    mkdir  = createDirectory,
    log    = print,
}

--[[
    migrateOwnLayout() - from this mod's FIRST layout to its current one.

    Builds before this one kept the vehicle lists inside vstorage.json as
    `Vehicles[serverId][characterName]`. Anyone who ran one of those has a
    garage in there, and an update that simply stopped reading the field would
    look exactly like the update having wiped it.

    RUNS AFTER cfg:load() AND READS MEMORY, not the file. `Vehicles` is not a
    registered field any more, but cjc's merge copies in every key it finds -
    including ones the target never had - so after a load the old table is
    sitting on VStorage whether this mod wants it or not.

    That same behaviour is why the field has to be actively DELETED and the
    file rewritten. Left alone it would be read back and written out on every
    launch forever: a fossil of the exact bloat the split was meant to remove,
    carried in the settings file that is rewritten every time a colour changes.

    Idempotent by construction - after the strip and the save there is no
    `Vehicles` key to find, so the next launch does nothing and costs one
    absent-field test.
]]
local function migrateOwnLayout()
    local held = VStorage.Vehicles
    VStorage.Vehicles = nil
    if type(held) ~= 'table' or next(held) == nil then return end

    local n = storageM.importNested(held)
    if n > 0 then
        print(("[%s] moved %d character list(s) into config/vstorage/<server>/")
            :format(shortName:upper(), n))
    end
    -- Rewrite without the field. Unconditional on having found one: getting
    -- here at all means the file still carries it.
    cfg:save('vstorage')
end

-- "Is this our first run?" must be answered BEFORE the migration, which fills
-- in the very values being probed for.
local firstRun
do
    local probe = io.open(getWorkingDirectory() .. '\\config\\vstorage\\vstorage.json', 'r')
    firstRun = probe == nil
    if probe then probe:close() end
end

cfg:load()

-- Immediately after load, before anything reads a list: cjc has just put the
-- old nested table back on VStorage, and this is what takes it off again.
migrateOwnLayout()

--[[
    AFTER load(), and that ordering matters. cjc snapshots the config table on
    its first load to implement reset, so a table mutated BEFORE load() bakes
    the mutation in as its permanent factory default - "Reset to defaults"
    would then restore the migrated values instead of the real ones. Applying
    it after leaves cjc's defaults pristine and makes the migrated values
    ordinary live settings.
]]
if firstRun then
    migrateFromAutobind()
    cfg:save('vstorage')
end

-- A settings window is never restored open.
Windows.states.Settings[0] = false

if keybindsM.noneBound(Keybinds) then
    restoreDefaultKeybinds()
    cfg:save('keybinds')
end

-- ---------------------------------------------------------------------------
-- Ownership
-- ---------------------------------------------------------------------------
--[[
    Declared before anything is driven, so autobind's copy stands down on its
    next check rather than fighting us for a frame.

    Three claims, because the three halves fail differently and a user
    verifying an extraction wants to be able to split them:

      vstorage.dialog    who ANSWERS the storage dialog. Two responses on one
                         dialog is the wrong car spawned or sold - the one that
                         must arbitrate. Held through akacross.dialog rather
                         than claimed by hand here; see dialogM.register below.
      vstorage.commands  who registers /v, /vst and friends.
                         sampRegisterChatCommand does not arbitrate - a second
                         registration silently shadows the first - so autobind
                         gates its registrar on this.
      vstorage.window    who draws the window. A duplicate is two tables on the
                         same pixels: ugly, not harmful.
]]
local function owns(what)
    if not claimsM then return true end
    return claimsM.owns(what)
end

if claimsM then
    claimsM.setup{script = scriptName, supersedes = {'autobind'}}
    claimsM.claim('vstorage.commands', 'vstorage.window')
    local taken = claimsM.deferring('vstorage.commands')
    if taken then
        print(("[%s] %s owns vstorage.commands; standing down"):format(shortName:upper(), taken))
    end
end

-- Shared roleplay facts. This mod reads exactly two: the character name (which
-- is what the store is keyed by) and the mute state (so a refetch does not
-- spend a chat line that will be eaten). `script` is what claims uses to
-- arbitrate the /stats request - this mod parses the reply but does not need
-- to be the one that asks.
rpM.setup{script = scriptName, claims = claimsM}

-- ---------------------------------------------------------------------------
-- Server detection
-- ---------------------------------------------------------------------------
--[[
    Not optional here, and for a sharper reason than in wanted: the store is
    KEYED by the server id. Running without detection would file every garage
    under 'hrp', which is the default profile - so a Paraiso character's list
    would be written into the Horizon bucket and, worse, would read a Horizon
    list back out and offer to spawn slots that do not exist there.

    RETRIED, not called once: sampGetCurrentServerName() is empty until the
    connection completes, and a single attempt at load would leave the default
    profile in place for the whole session.

    Guarded on the API existing: akacross.rp gained detection in 0.2.0 and an
    install carrying an older copy must still load and run.
]]
local DETECT_RETRY = 1.0
local lastDetect = 0

local function detectServer()
    if not (rpM.attach and rpM.detected) or rpM.detected() then return end
    local now = os.clock()
    if (now - lastDetect) < DETECT_RETRY then return end
    lastDetect = now

    local profile = rpM.attach()
    if profile then
        print(("[%s] server: %s (%s)"):format(shortName:upper(), profile.name, profile.id))
    end
end

-- ---------------------------------------------------------------------------
-- The acquisition source
-- ---------------------------------------------------------------------------
--[[
    HOW THIS CLIENT LEARNS WHAT IS IN STORAGE - the one server-specific part of
    the mod, behind a seam. The dialog's title, its row format and the chat
    lines that report a change all belong to a server; the store, the lookup
    rules, the request machine and the window do not.

    A server with no source registered goes INERT rather than falling back to
    whichever one happens to exist. That is the whole point: driving Horizon's
    dialog on another server means answering a menu whose rows mean something
    else, and a dialog response is not a read - it acts.
]]
--[[
    Both sources take the SAME injection, because both need the same two facts:
    what just happened and which slot was last asked for. Written as a loop so
    a third server is a line in the register list rather than a third copy of
    this block.
]]
local SOURCE_DEPS = {
    mark      = function(status, vehName, fallback)
        return storageM.mark(status, vehName, fallback)
    end,
    lastIndex = function() return driverM.lastIndex() end,
    log       = print,
}

local sources = sourceM.new{label = shortName:upper()}
for _, impl in ipairs({sourceHrpM, sourcePrpM}) do
    impl.setup(SOURCE_DEPS)
    sources:register(impl)
end

--[[
    Server facts follow the source. `capacity` and `spawnCap` only fill in the
    window header, but filing them here rather than in the model is what keeps
    the model server-agnostic - and it means a second server is a table.
]]
sources:onSelect(function(impl)
    if impl then storageM.setLimits(impl.capacity, impl.spawnCap) end
    if impl and type(impl.statuses) == 'table' then
        for name, spec in pairs(impl.statuses) do storageM.addStatus(name, spec) end
    end
    panelM.invalidate()
end)

--[[
    Selection follows the server, and the initial call is not redundant:
    rp.profileId() is 'hrp' before detection because that is the default
    profile, so the mod behaves exactly as it did on Horizon from the first
    frame, and onProfile only ever has to correct that.
]]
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
--[[
    dialogM.setup selects this mod's local-id block AND wires the claim, so
    `vehicleStorage` is claimed by the register() call below rather than by
    hand. Both this and autobind register the same logical name; claims
    resolves one owner and the loser stays completely passive.
]]
dialogM.setup{script = scriptName, claims = claimsM}

driverM.setup{
    owns    = function() return dialogM.owns('vehicleStorage') end,
    send    = sampSendChat,
    respond = sampSendDialogResponse,
    notify  = formattedAddChatMessage,
    log     = print,
}

--[[
    Ask the server for the list. Guarded on everything that would waste the
    chat line it costs:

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

--[[
    Clear this character's list and read it back. The two halves are separate
    on purpose: clearing without refetching leaves an empty window, and
    refetching without clearing cannot remove a vehicle that was SOLD - absorb
    merges, so a row the dialog no longer lists would otherwise live forever.
    That accumulation is visible in autobind's file today.
]]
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

--[[
    Fold the parse into the store, and drop the header cache with it - the
    counts it shows have just changed, and half a second of a stale header
    immediately after a fetch is exactly when someone is looking at it.
]]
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
        -- Tracking off means the dialog is the server's business, not ours:
        -- no parse, no response, no suppression.
        if not VStorage.Enabled[0] then return nil end
        local src = activeSource()
        local result = driverM.handleDialog(d, src, absorb)
        --[[
            The renumbering is a SETTING, so undo it here rather than teaching
            the driver about the config. handleDialog returns the decorated
            text; with the toggle off, hand back the server's own.
        ]]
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
    THREE faces from one file, baked at sizes that come from TWO different
    scales, because the two surfaces are read differently:

      menu     the settings window, its popups and tooltips. Follows the shared
               UI-scale slider (scaleM.font -> the full factor).
      overlay  the storage window. Follows the RESOLUTION factor times
               VStorage.OverlayScale, never the slider - see the config note.
      xsmall   the three corner buttons, so they tuck into the window's top
               edge without setting the line height. Sized off the overlay face
               at the same 8:14 ratio, so they grow with the table they sit in.

    Baked, not stretched: FontGlobalScale resizes every face at once, which is
    the thing being separated here.

    ORDER IS LOAD-BEARING, so this is a list and not a pairs() loop. ImGui
    draws with Fonts[0] whenever nothing is pushed - that is the settings
    window, every combo popup and every tooltip - and Fonts[0] is simply
    whichever face was added first. Under pairs() that was whichever one the
    hash order happened to yield, so a build could come up with the whole menu
    rendering in the 8px button face.
]]
local UI_FONT_PX = 14.0
local SMALL_RATIO = 8.0 / 14.0

fontData = {
    menu    = {size = new.float(scaleM.font(UI_FONT_PX)), ptr = nil},
    overlay = {size = new.float(scaleM.font(UI_FONT_PX)), ptr = nil},
    xsmall  = {size = new.float(scaleM.font(UI_FONT_PX * SMALL_RATIO)), ptr = nil},
}
local FONT_ORDER = {'menu', 'overlay', 'xsmall'}

--- The window's pixel size: the resolution factor (so it grows on a bigger
--- display like everything else) times its own multiplier, with the same
--- readability floor scaleM.font applies. Never the UI-scale slider.
local function overlayFontPx()
    return math.max(8, UI_FONT_PX * scaleM.auto() * VStorage.OverlayScale[0])
end

local function measureFonts()
    fontData.menu.size[0]    = scaleM.font(UI_FONT_PX)
    fontData.overlay.size[0] = overlayFontPx()
    fontData.xsmall.size[0]  = math.max(8, overlayFontPx() * SMALL_RATIO)
end

local fontPaths = {
    getWorkingDirectory() .. '\\resource\\fonts\\SamsungSans-Medium.ttf',
    getFolderPath(0x14) .. '\\trebucbd.ttf', -- CSIDL_FONTS, autobind's fallback
}
local fontDefaultPath, fontBakedFactor
local fontRebuildDisabled = false

--[[
    Merge the Font Awesome glyphs into the atlas, immediately after the text
    face they belong beside.

    NOT OPTIONAL DECORATION. The fAwesome table gives codepoints; the glyphs
    live in fa-solid-900.ttf, and ImGui draws its fallback character - '?' -
    for any codepoint with no glyph behind it. MergeMode folds the icon ranges
    into the font added last, so this must be called after each
    AddFontFromFileTTF, at that font's size, every time the atlas is built.
]]
local function mergeIconFont(sizePx)
    if not uiM.available then return end
    imgui_funcs.loadFontIcons(true, sizePx, uiM.minRange, uiM.maxRange, uiM.iconFont)
end

-- Forward declaration: commitUIScale rebuilds the window sizes and is defined
-- before the registry exists. Without this it resolves `windows` as a nil
-- global and silently skips the resize.
local windows

local function bakeFonts()
    local fonts = imgui.GetIO().Fonts
    measureFonts()
    for _, key in ipairs(FONT_ORDER) do
        local f = fontData[key]
        if fontDefaultPath then
            f.ptr = fonts:AddFontFromFileTTF(fontDefaultPath, f.size[0])
        else
            f.ptr = fonts:AddFontDefault()
        end
        mergeIconFont(f.size[0])
    end
end

--[[
    Re-bake the atlas at the current factor so text is crisp rather than a
    stretched 1.0x bake. Ordering matters: release the D3D texture BEFORE
    building the new one, because re-creating without releasing crashes the DX9
    backend.

    MUST run on the render thread - only ever called from the OnFrame
    before-frame hook via uiScaleDirty. Calling it from a lua_thread crashes
    the game.
]]
local function rebuildFontAtlas()
    if fontRebuildDisabled then
        if fontBakedFactor then
            imgui.GetIO().FontGlobalScale = scaleM.get() / fontBakedFactor
        end
        return
    end
    local ok, err = pcall(function()
        imgui.InvalidateFontsTexture()
        imgui.GetIO().Fonts:Clear()
        bakeFonts()
        imgui.CreateFontsTexture()
    end)
    if ok then
        fontBakedFactor = scaleM.get()
        imgui.GetIO().FontGlobalScale = 1.0 -- baked at the exact factor: crisp
    else
        fontRebuildDisabled = true
        if fontBakedFactor then
            imgui.GetIO().FontGlobalScale = scaleM.get() / fontBakedFactor
        end
        print(("[%s] font atlas rebuild failed, fell back to FontGlobalScale: %s")
            :format(shortName:upper(), tostring(err)))
    end
end

local function buildScaledConstants()
    panelM.buildScaledConstants()
end

uiScaleDirty = false
function commitUIScale()
    scaleM.recompute(Settings.uiScale[0])
    rebuildFontAtlas()
    pcall(function() require('akacross.style').apply(ACCENT, ACCENT_DIM) end)
    buildScaledConstants()
    if windows then windows:buildSizes() end
end

imgui.OnInitialize(function()
    imgui.GetIO().IniFilename = nil

    -- Seed the scale, fold in the OS DPI, THEN record what the atlas is about
    -- to bake at. Order matters: the bake below reads the factor AFTER the DPI
    -- fold, so recording fontBakedFactor first would apply DPI twice.
    scaleM.recompute(Settings.uiScale[0])
    local okDpi, d = pcall(function() return imgui.GetDpiScale() end)
    scaleM.setDpi(okDpi and d or 1.0)
    fontBakedFactor = scaleM.get()
    -- Explicit, not inherited: mimgui's own init sets FontGlobalScale to the
    -- DPI scale under scaling modes 1 and 2.
    imgui.GetIO().FontGlobalScale = 1.0

    for _, path in ipairs(fontPaths) do
        if doesFileExist(path) then fontDefaultPath = path break end
    end
    if not fontDefaultPath then
        print(("[%s] no usable font found; the window will draw with the default face")
            :format(shortName:upper()))
    end

    --[[
        A full REBUILD, not an append. mimgui has already added trebucbd@14 as
        font #1 by the time script initialisers run (lib/mimgui/init.lua), and
        ImGui draws with Fonts[0]. Appending here leaves every menu rendering
        in mimgui's font at mimgui's size, and only the windows that PUSH a
        face ever look right. Clearing first makes `menu` font #0 at boot, so
        boot looks exactly like every rebuild after it.
    ]]
    rebuildFontAtlas()

    if not uiM.available then
        print(("[%s] icons unavailable - %s; the buttons will use plain letters")
            :format(shortName:upper(), uiM.unavailableReason() or 'unknown reason'))
    end

    require('akacross.style').apply(ACCENT, ACCENT_DIM)
end)

-- ---------------------------------------------------------------------------
-- Windows
-- ---------------------------------------------------------------------------
local mousePos = imgui.ImVec2(0, 0)
local noBackground = imgui.ImVec4(0, 0, 0, 0)

windows = windowM.new{
    screenRes = screenRes,
    mousePos = mousePos,
    -- The registry's own bar, with the fill passed in - see TITLEBAR_FILL above.
    -- Overlays never reach this: the registry only calls the hook for windows
    -- whose `overlay` flag is false.
    onTitleBar = function(name, title)
        local e = windows and windows:get(name)
        if not e then return end
        local h = e.titlebarHeight and e.titlebarHeight[0]
        require('akacross.style').titleBar{
            title = title,
            color = TITLEBAR_FILL,
            -- the number the drag zone uses, so what you can see and what you
            -- can grab stay one rectangle
            scaledHeight = (h and h > 0) and h or nil,
            onClose = function() e.open[0] = false end,
        }
    end,
}

local STORAGE_W, STORAGE_H = panelM.designSize()

--[[
    The storage window.

    Fixed-size, unlike wanted's list: this is a TABLE with four columns whose x
    positions are part of the design, so it cannot auto-size to its content
    without the columns moving under the user every time a vehicle is spawned.
    That also means it never measures text, so a plain arithmetic sizer is
    correct here - see the long note in wanted.lua about why measuring inside a
    sizer takes the game down.
]]
windows:add('Storage', {
    open = Windows.states.Storage,
    conditions = function()
        return owns('vstorage.window')
            and VStorage.Enabled[0]
            and VStorage.Menu[0]
    end,
    pos = Windows.positions.Storage,
    pivot = VStorage.Pivot,
    borderSize = VStorage.BorderSize,
    size = imgui.ImVec2(STORAGE_W, STORAGE_H),
    -- Starts pinned, as autobind's did. The pin button in the corner is what
    -- unlocks it, and the state is deliberately not persisted: a window left
    -- draggable is a window that gets dragged by accident.
    dragging = new.bool(false),
    titlebarHeight = new.int(-1),
    overlay = new.bool(true),
    allowCursor = new.bool(false),
    --[[
        WIDTH ONLY. The height is measured from the row count every frame, in
        panelM.measure() below, because a table whose height is a fixed number
        of pixels either wastes space or slices its last row in half - and this
        one did both, at two vehicles and at six.

        The sizer still clamps, so a huge UI scale on a small screen cannot
        push the window off it; measure() then works inside whatever height
        that left.
    ]]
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
        -- the window's own face, so VStorage.OverlayScale sizes the table
        -- without touching the menu. Guarded: a failed atlas rebuild leaves
        -- the pointers nil and PushFont(nil) faults.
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
        }
    end,
})

-- ---------------------------------------------------------------------------
-- Settings window
-- ---------------------------------------------------------------------------
--[[
    Tall enough for the Window tab to show its preview AND the controls that
    change it without scrolling - which is the whole reason the preview sits at
    the top of that tab. 560 left Colors half off the bottom; 640 left the
    Border row there, so this is re-measured rather than trusted.

    Measured against the Window tab specifically. Storage carries dead space
    below its last button as a result: the preview is 160px of fixed height
    that only one tab pays for, and splitting it out would defeat the reason it
    is on the same tab as the sliders it previews.

    Still well inside the sizer's 0.92-of-screen clamp at 1280x800, and the
    clamp handles anything smaller.
]]
local SETTINGS_DESIGN = {w = 640, h = 700}
local settingsBody = imgui.ImVec2(0, 0)

-- ---------------------------------------------------------------------------
-- The status card
-- ---------------------------------------------------------------------------
--[[
    What the window is configuring, live, at the top of it - the pattern autofps
    settled on and akacross.style.card now carries for every mod here.

    The fact it exists to surface is WHOSE GARAGE THIS IS. The store is keyed
    on server and character, so a settings panel that says nothing about either
    leaves "my list is empty" and "the character name has not arrived yet"
    looking exactly alike - and the second is the normal state for the first
    few seconds after a connect.

    Every string is cached on the value that decides it. style.card calls these
    once per frame.
]]
local styleM = require('akacross.style')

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

--- The most disabling reason wins. Ordered by how far it is from the user's
--- control: something else owning the feature, then the switch, then not yet
--- knowing who they are, then merely having nothing stored.
local function cardStatus()
    local taken = claimsM and claimsM.deferring('vstorage.window') or nil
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

--[[
    The Interface tab, as data - the same shape wanted, reports and driving
    pass, so the four mods' Interface tabs are literally the same tab.

    Two scales, because there are two surfaces: the MENU slider (pending behind
    Apply, since committing re-bakes the atlas) and the WINDOW multiplier,
    which is live geometry with one re-bake when the drag ends.
]]
local INTERFACE_OPTS = {
    uiScale = Settings.uiScale,
    -- onApply raises the flag rather than committing: re-baking the font atlas
    -- is D3D work and must happen in the before-frame hook, on the render
    -- thread.
    onApply = function() uiScaleDirty = true end,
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
            -- drag-END only: this re-bakes the font atlas, and one re-bake per
            -- frame of a slider drag would stutter
            onCommit = function() uiScaleDirty = true end,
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

local KEYBIND_ROWS = {
    {key = 'StorageWindow', label = 'Toggle Storage Window', trigger = 'KeyPressed',
     desc = 'Shows or hides the storage window. Unbound by default.'},
    {key = 'Refetch', label = 'Refetch Storage', trigger = 'KeyPressed',
     desc = 'Clears the list for this character and reads it back from the server.\n' ..
            'Costs one chat line. Unbound by default.'},
}

--[[
    The settings window's tab bar, in order.

    The first two (Storage, Window) come from vstorage.settings, which owns
    everything they edit. Keybinds and Interface are SHARED modules and are
    wired here instead, because only the entry holds the tables they need - the
    bind set and the two scales.
]]
local TABS = {}
for _, tab in ipairs(settingsM.TABS) do TABS[#TABS + 1] = tab end
TABS[#TABS + 1] = {
    id = 'keys', label = 'Keybinds',
    draw = function() keybindsM.render(Keybinds, KEYBIND_ROWS) end,
}
TABS[#TABS + 1] = {
    id = 'iface', label = 'Interface',
    draw = function()
        -- Re-pointed each frame: a config reset is free to hand back a
        -- different cdata object for the same field.
        INTERFACE_OPTS.uiScale = Settings.uiScale
        INTERFACE_OPTS.overlays[1].cdata = VStorage.OverlayScale
        interfaceM.render(INTERFACE_OPTS)
    end,
}

--[[
    Point the window specs back at the config's cdata after a reset.

    cjc copies a cdata field IN PLACE whenever the on-disk type matches the
    in-memory one, which keeps every reference valid. Its fallback path (nil
    target, or a changed type) REPLACES the object - and the registry holds
    direct references to VStorage.Pivot, VStorage.BorderSize and the
    Windows.*.* bools. A replaced object there detaches a window from its own
    settings silently: it keeps drawing, at the old anchor, ignoring the panel.
]]
local function rebindWindowConfig()
    if not windows then return end
    local storage = windows:get('Storage')
    if storage then
        storage.pos        = Windows.positions.Storage
        storage.open       = Windows.states.Storage
        storage.pivot      = VStorage.Pivot
        storage.borderSize = VStorage.BorderSize
    end
    local settings = windows:get('Storage Settings')
    if settings then
        settings.pos  = Windows.positions.Settings
        settings.open = Windows.states.Settings
    end
end

--- Height for a tab body: measured, never guessed. GetContentRegionAvail is
--- already past the title and tab bar inside a tab item, so the only thing to
--- reserve is one button row plus the padding under it.
local function bodySize()
    local avail = imgui.GetContentRegionAvail()
    local st = imgui.GetStyle()
    local footer = imgui.GetFrameHeightWithSpacing() + st.ItemSpacing.y + st.WindowPadding.y
    settingsBody.x = 0
    settingsBody.y = math.max(avail.y - footer, scaleM.i(120))
    return settingsBody
end

windows:add('Storage Settings', {
    open = Windows.states.Settings,
    pos = Windows.positions.Settings,
    pivot = imgui.ImVec2(0.5, 0.5),
    size = imgui.ImVec2(SETTINGS_DESIGN.w, SETTINGS_DESIGN.h),
    -- NoTitleBar: akacross.window 0.3.0 draws the shared bar for every
    -- non-overlay window, so this wears the same one autobind does instead of
    -- ImGui's stock grey strip. titlebarHeight below is both its height and the
    -- drag zone.
    flags = imgui.WindowFlags.NoResize + imgui.WindowFlags.NoCollapse
        + imgui.WindowFlags.NoSavedSettings + imgui.WindowFlags.NoTitleBar,
    borderSize = new.float(1),
    dragging = new.bool(true),
    titlebarHeight = new.int(30),
    overlay = new.bool(false),
    allowCursor = new.bool(true),
    sizer = function(size)
        size.x = scaleM.i(SETTINGS_DESIGN.w)
        size.y = scaleM.i(SETTINGS_DESIGN.h)
        scaleM.clampToScreen(size, 0.92)
    end,
    draw = function()
        styleM.card(CARD)

        if imgui.BeginTabBar("##vstTabs") then
            for _, tab in ipairs(TABS) do
                if imgui.BeginTabItem(tab.label) then
                    if imgui.BeginChild("##vstBody_" .. tab.id, bodySize(), false) then
                        tab.draw()
                    end
                    imgui.EndChild()
                    imgui.EndTabItem()
                end
            end
            imgui.EndTabBar()
        end

        -- Footer outside every child, so it cannot be scrolled away from.
        imgui.Separator()
        if imgui.Button("Save") then
            cfg:save()
            formattedAddChatMessage("Settings saved.", clr_REALGREEN)
        end
        imgui.SameLine()
        if imgui.Button("Reset to defaults") then
            -- Resets settings only. The vehicle list is not in this config any
            -- more, so it is not something a reset can reach - which is one of
            -- the reasons it moved out. See lib/vstorage/store.lua.
            cfg:reset()
            -- cjc cannot reset the binds: the clear hook emptied them before it
            -- captured its defaults, so its "default" is no keys at all.
            restoreDefaultKeybinds()
            keybindsM.cancel()   -- an armed rebind now points at a stale chord
            settingsM.resync()   -- the scratch buffers still hold the old colours
            interfaceM.resync(Settings.uiScale) -- and so does the pending scale
            rebindWindowConfig() -- and the registry may hold replaced cdata
            panelM.invalidate()
            -- the reset restores states.Settings to its default (closed), which
            -- would slam this window shut mid-tweak
            Windows.states.Settings[0] = true
            uiScaleDirty = true
            windows:buildSizes()
            formattedAddChatMessage("Settings reset to defaults.", clr_YELLOW)
        end
        imgui.SameLine()
        if imgui.Button("Close") then Windows.states.Settings[0] = false end
    end,
})

-- ---------------------------------------------------------------------------
-- Panel wiring
-- ---------------------------------------------------------------------------
--[[
    The colour of a status word. Derived from the model's own table rather than
    from a second hardcoded list, so a source that adds a status gets a sane
    colour without editing the UI: out is amber, spawnable is green, and
    anything the server has taken away is red.

    autobind kept a flat statusVehicleColors map with a colour per word, which
    meant a new status rendered in the fallback red regardless of what it
    meant.
]]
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

panelM.setup{
    spawn = function(id) spawnSlot(id) end,
    lock = function()
        local src = activeSource()
        if src and src.lockCommand then sampSendChat(src.lockCommand) end
    end,
    --[[
        Enter or exit the nearest vehicle, by holding the game key for one
        frame. Moved across from autobind verbatim, including the 100 ms wait:
        the click that fired this is still being processed by ImGui, and
        pressing the key in the same frame is eaten.
    ]]
    toggleEnter = function()
        lua_thread.create(function()
            wait(100)
            local ped = playerPed
            if not isCharInAnyCar(ped) then
                setGameKeyState(gkeys.player.ENTERVEHICLE, 255)
                wait(0)
                setGameKeyState(gkeys.player.ENTERVEHICLE, 0)
            else
                setGameKeyState(gkeys.vehicle.EXITVEHICLE, 255)
                wait(0)
                setGameKeyState(gkeys.vehicle.EXITVEHICLE, 0)
            end
        end)
    end,
    colorOf = colorForStatus,
    dragging = windows:get('Storage') and windows:get('Storage').dragging or nil,
    -- A FUNCTION, so the panel reads the CURRENT face every frame. The atlas is
    -- rebuilt whenever the UI scale changes, and that destroys every ImFont it
    -- owned - a pointer handed over once here would be dangling from the first
    -- rebuild onward. See the note in vstorage.panel.
    smallFont = function() return fontData.xsmall.ptr end,
}

settingsM.setSourceRegistry(sources)
settingsM.setResetCallback(resetStorage)
settingsM.setSizeCallback(function()
    uiScaleDirty = true
    windows:buildSizes()
end)
settingsM.resync()
buildScaledConstants()
windows:buildSizes()
scaleM.onRebuild(function()
    buildScaledConstants()
    windows:buildSizes()
end)

stateM.setup{
    chatActive = sampIsChatInputActive,
    chatText   = sampGetChatInputText,
}

-- THREE arguments: imgui.OnFrame(cond, beforeFrame, draw). The atlas rebuild
-- MUST go in the before-frame hook, which runs on the render thread BEFORE
-- NewFrame; doing it from the draw callback tears the font out from under the
-- frame ImGui is already building and faults inside cimguidx9.dll.
local mainFrame = imgui.OnFrame(function() return not terminating end,
function()
    if uiScaleDirty then
        uiScaleDirty = false
        commitUIScale()
        -- No font re-injection needed: the panel resolves its face through a
        -- function every frame, so a re-baked atlas is picked up for free.
    end
end,
function(player)
    -- Do NOT touch player.HideCursor / .LockPlayer here: attach() below hands
    -- both fields to akacross.cursor, which rewrites them every update from the
    -- live consumer set.
    mousePos.x, mousePos.y = getCursorPos()
    --[[
        Inside the frame, which is the ONLY place text may be measured - see
        the warning on panel.measure(). Skipped while the window is closed:
        measuring a window nobody is looking at costs a text-metrics call per
        frame and leaves its height mid-ease when it reopens, which is a
        visible settle the user did not ask for.
    ]]
    local storage = windows:get('Storage')
    if storage and Windows.states.Storage[0] then
        panelM.measure(storage.size)
    end
    windows:render()
end)

cursorM.setup{guards = {spawned = false}}
cursorM.attach(mainFrame)
windows:attachCursor(cursorM, scriptName)

-- ---------------------------------------------------------------------------
-- Server messages
-- ---------------------------------------------------------------------------
--[[
    samp.events allows ONE onServerMessage per Lua state, so the wiring lives
    here even though the handlers do not: the source owns the eight lines that
    report a storage change, and akacross.rp owns the identity and mute lines
    every mod derives from the same stream.

    rp.feed FIRST, and it never returns anything - it only observes. The
    character name it derives is what the store is keyed by, so it has to have
    been fed before a dialog can be filed.
]]
function sampev.onServerMessage(color, text)
    rpM.feed(color, text)
    if not VStorage.Enabled[0] then return end
    return sources:feedMessage(color, text)
end

function sampev.onShowDialog(id, style, title, button1, button2, text)
    return dialogM.dispatch(id, style, title, button1, button2, text)
end

--[[
    A fresh connection is a fresh session: the server despawns personal
    vehicles when their owner leaves, so every transient status held from last
    time is now false. normalize() runs on the identity rather than here,
    because here we do not yet know whose list to sweep - but the intents have
    to be dropped immediately, or a request left in flight across a
    disconnection would answer the first dialog seen after the next one.
]]
function sampev.onConnectionRejected() driverM.forget() end

--[[
    A NEW CHARACTER MEANS A NEW LIST, and the sweep that goes with it.

    Polled, rather than hung off rpM.onIdentity - and that is not laziness. rp
    fires onIdentity on the /stats ORG LINE, which is a different and much later
    event than learning the name: the welcome line names you immediately, the
    org line needs a /stats to have been sent, arbitrated, answered and parsed.
    Wiring the sweep to the org line left a window - sometimes a long one, and
    on a server whose org line does not parse, a permanent one - in which the
    window showed last session's vehicles as still spawned.

    A poll also covers the case no single event does: switching character
    without reconnecting. The comparison is against a plain string, so this
    costs one table read per frame.
]]
--[[
    Persist changed lists on a timer rather than on every change.

    A busy minute is a dozen storage lines - each one a status change - and
    none of them is worth a file write on its own. Ten seconds bounds what a
    crash can cost to "the statuses of the last few seconds", which the next
    fetch repairs anyway, and a quiet session never touches the disk at all
    because dirty() is false.
]]
local FLUSH_EVERY = 10.0
local lastFlush = 0

-- Window anchors are plain ImVec2 values, so moving a window does not pass
-- through the config widgets' save path. Watch both VST windows and persist
-- once the user has stopped moving them instead of writing once per frame.
local WINDOW_SAVE_AFTER = 0.75
local windowPositionWatch = {
    Storage = {x = Windows.positions.Storage.x, y = Windows.positions.Storage.y},
    Settings = {x = Windows.positions.Settings.x, y = Windows.positions.Settings.y},
    dirtyAt = nil,
}

local function watchWindowPositions()
    local changed = false
    local positions = {
        Storage = Windows.positions.Storage,
        Settings = Windows.positions.Settings,
    }
    for name, pos in pairs(positions) do
        local saved = windowPositionWatch[name]
        if pos.x ~= saved.x or pos.y ~= saved.y then
            saved.x, saved.y = pos.x, pos.y
            changed = true
        end
    end

    local now = os.clock()
    if changed then windowPositionWatch.dirtyAt = now end
    if windowPositionWatch.dirtyAt and now - windowPositionWatch.dirtyAt >= WINDOW_SAVE_AFTER then
        windowPositionWatch.dirtyAt = nil
        cfg:save()
    end
end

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
    if name == lastCharacter then return end
    lastCharacter = name
    if not name then return end

    --[[
        The server despawns personal vehicles when their owner leaves, so every
        transient status held from the last session is now false. Only the
        transient ones: Impounded and Disabled outlive a session and must
        survive, or the window offers to spawn a car the server will refuse.
    ]]
    --[[
        Flush the OUTGOING character before switching. The cache is keyed by
        (server, character), so nothing is lost by leaving it dirty - but a
        crash before the next timed flush would be, and a character switch is
        exactly when someone is about to quit or reconnect.
    ]]
    storageM.flush()

    local swept = storageM.normalize()
    panelM.invalidate()
    print(("[%s] %s on %s - %d vehicle(s) held%s"):format(
        shortName:upper(), name, storageM.serverId(), #storageM.list(),
        swept > 0 and (', %d reset to Stored'):format(swept) or ''))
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

-- Longest chord first, so a two-key bind cannot be shadowed by a one-key one.
local bindOrder = {}
for name in pairs(Keybinds) do bindOrder[#bindOrder + 1] = name end
table.sort(bindOrder, function(a, b) return #Keybinds[a].Keys > #Keybinds[b].Keys end)

local BIND_DEBOUNCE = 0.1
local lastFired = {}

--[[
    Key capture for the Keybinds tab. onWindowMessage is the only place a press
    arrives exactly once, with its virtual-key code, before the game acts on
    it. The message is CONSUMED while capturing, so binding a key does not also
    fire its action on the press that bound it.
]]
function onWindowMessage(msg, wparam, lparam)
    -- Escape closes the top menu instead of opening the game's pause screen.
    if windowM.escapeKey(msg, wparam, lparam) then return end

    -- WM_KEYDOWN / WM_SYSKEYDOWN only: KEYUP would bind on release, and CHAR
    -- gives a character rather than a key.
    if msg == 256 or msg == 260 then
        -- Never steal keys destined for chat or a dialog, even mid-rebind: the
        -- capture consumes the message, so arming a rebind and then typing
        -- would swallow the user's text.
        if not checkChatDialogScoreboardConsolePause(true, true, false, true, false) then
            return
        end
        if keybindsM.isCapturing() and keybindsM.captureKey(wparam) then
            consumeWindowMessage(true, false)
        end
    end
end

local function pollKeybinds()
    if keybindsM.isCapturing() then return end
    -- All five guards: typing in chat, a dialog, the scoreboard, the SAMPFUNCS
    -- console and the pause menu all mean the keypress belongs to something
    -- else.
    if not checkChatDialogScoreboardConsolePause(true, true, true, true, true) then
        return
    end
    local now = os.clock()
    for _, name in ipairs(bindOrder) do
        local bind = Keybinds[name]
        if bind.Toggle[0] and #bind.Keys > 0 and #bind.Types > 0 and keycheck(bind) then
            if not lastFired[name] or (now - lastFired[name]) >= BIND_DEBOUNCE then
                local fn = keyFunctions[name]
                if fn then
                    local ok, err = pcall(fn)
                    if not ok then
                        print(("[%s] bind %s error: %s"):format(shortName:upper(), name, tostring(err)))
                    end
                end
                lastFired[name] = now
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- The window's own visibility
-- ---------------------------------------------------------------------------
--[[
    vstorage.state answers "should the window be up right now" from the two
    chat toggles. nil means it has no opinion - both toggles off - and the
    window is left exactly as the user put it. See the long note there: this is
    the difference between a window that helps and one that cannot be kept
    open.
]]
local function updateAutoVisibility()
    if not VStorage.Enabled[0] or not VStorage.Menu[0] then return end
    local want = stateM.shouldShow(VStorage.ChatOpen[0], VStorage.ChatText[0])
    if want ~= nil then Windows.states.Storage[0] = want end
end

-- ---------------------------------------------------------------------------
-- Commands
-- ---------------------------------------------------------------------------
--[[
    One command surface, three aliases, exactly the set autobind registered so
    a user's muscle memory is unchanged: /v, /vstorage, /vst.

    SUB-COMMANDS ARE CHECKED FIRST, and they can never shadow a vehicle: a
    lookup only ever runs on a slot NUMBER or a partial model name, and
    "settings" is neither a number nor any vehicle in San Andreas. Spelled out
    rather than left to chance, because the failure would be a spawn.
]]
--- Forward declaration: handleStorageCommand calls this and it is defined
--- below, next to the driver detail it needs. A `function refetchOrSend()`
--- without this would be a GLOBAL - it would work, since globals resolve at
--- call time, and it would be the only one this file leaks.
local refetchOrSend

local function printUsage(cmd)
    formattedAddChatMessage(("v%s - vehicle storage."):format(scriptVersion))
    formattedAddChatMessage(("{6BB6E8}/%s{FFFFFF} - open the window, or the server dialog"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s [slot]{FFFFFF} - take out or store that slot"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s [name]{FFFFFF} - the same, by partial vehicle name"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s settings{FFFFFF} - the settings window"):format(cmd))
    formattedAddChatMessage(("{6BB6E8}/%s refetch{FFFFFF} - clear and read the list back"):format(cmd))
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

    --[[
        Tracking off: the command is the server's, unchanged. Not a refusal -
        a user who turns this mod's tracking off still wants /v to open their
        storage.
    ]]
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
        --[[
            WHAT A BARE COMMAND DOES DEPENDS ON THE CHAT TOGGLES, and this is
            autobind's rule carried over. With either toggle on the window
            shows ITSELF while you type, so toggling it here would fight that -
            and the useful thing left to do is open the server's own dialog.
            With both off the window is manual, and this is how you open it.
        ]]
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

    --[[
        A SLOT is all digits. Deliberately not tonumber(): `tonumber("inf")` is
        a number in Lua, and autobind carried an explicit `params ~= "inf"`
        guard for exactly that - typing /v inf otherwise took the numeric path
        with a slot of infinity. A digit test has no such holes and needs no
        special case.
    ]]
    if params:match('^%d+$') then
        local slot = tonumber(params)
        local capacity = select(3, storageM.counts())
        if slot < 1 or slot > capacity then
            formattedAddChatMessage(("Pick a slot between 1 and %d."):format(capacity), clr_YELLOW)
            return
        end
        local entry = storageM.bySlot(slot)
        if not entry then
            --[[
                An empty list is not "no such vehicle" - it is "we have not
                read the list yet", and refusing there would make the command
                useless on the first use after a connect. So the slot is sent
                on trust and the server decides, which is what autobind did.
            ]]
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

--- A bare command with the window auto-showing: open the server's dialog. Goes
--- through the driver so it is one code path, and so a request already in
--- flight is refused rather than doubled.
function refetchOrSend()
    local command = storageCommand()
    if not command then
        sampSendChat('/vst')
        return
    end
    if driverM.busy() then return end
    -- NOT requestList: that one cancels out of the dialog. The user asked to
    -- SEE it, so no intent is armed and the dialog falls through to be shown
    -- (renumbered).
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
    while not isSampAvailable() do wait(100) end

    if claimsM then claimsM.refresh() end

    --[[
        Registered only when this state owns them. sampRegisterChatCommand does
        not arbitrate - a second registration silently shadows the first - so
        taking these while autobind still has them would leave the user driving
        this mod's handler with autobind's window on screen. autobind gates its
        own registrar on the same claim (its registrar UNREGISTERS before it
        registers, so it would otherwise steal them straight back).
    ]]
    if owns('vstorage.commands') then
        for _, cmd in ipairs(COMMANDS) do
            sampRegisterChatCommand(cmd, function(params)
                local ok, err = pcall(handleStorageCommand, cmd, params)
                if not ok then print(("[%s] /%s error: %s"):format(shortName:upper(), cmd, tostring(err))) end
            end)
        end
        for _, cmd in ipairs(RESET_COMMANDS) do
            sampRegisterChatCommand(cmd, function()
                local ok, err = pcall(resetStorage)
                if not ok then print(("[%s] /%s error: %s"):format(shortName:upper(), cmd, tostring(err))) end
            end)
        end
        print(("[%s] ready - /v, /vstorage, /vst, /resetvst, /v settings, /v help")
            :format(shortName:upper()))
    else
        print(("[%s] another script owns the storage commands; window and dialog only")
            :format(shortName:upper()))
    end

    while true do
        wait(0)
        detectServer()
        watchCharacter()
        updateAutoVisibility()
        pollKeybinds()
        flushStorage()
        watchWindowPositions()
    end
end

-- ---------------------------------------------------------------------------
-- Teardown
-- ---------------------------------------------------------------------------
function onScriptTerminate(scr, quitGame)
    if scr ~= thisScriptRef then return end
    -- Close the exit gate first: everything below can yield or fault, and the
    -- renderer must not still be drawing while it does.
    terminating = true
    --[[
        The vehicle lists are flushed even on a game QUIT, unlike the settings.

        They are the one thing here that changed without the user asking - a
        status arrives off the chat stream - so the state worth keeping is
        newest at exit, and losing it means the next launch spends a chat line
        refetching. Settings only change when someone edits them, and cjc has
        already been asked to save on every one of those, which is why that
        call is still skipped on a quit (a save racing the game's own teardown
        is how a config file gets truncated).
    ]]
    pcall(function() storageM.flush() end)
    if not quitGame then pcall(function() cfg:save() end) end
    if claimsM then pcall(claimsM.shutdown) end
end

-- A superseding or superseded script appearing/leaving changes who owns what.
function onScriptLoad() if claimsM then claimsM.refresh() end end
