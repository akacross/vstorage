--[[
    vstorage.storage - the vehicle list: the server-agnostic half (the dialog's
    shape, its command and slot counts are a source's). No ImGui, no natives,
    no globals: everything comes through bind(), so the lookup rules ("/v
    sultan" must not spawn the wrong car) are tested without a game.

    A list belongs to a (server, character) pair, one file each through
    vstorage.store; this module caches the pairs touched this session and
    tracks unsaved changes, never opening a file itself. Lazy: the character
    is known only seconds after a connect. Persisted so the window has
    content right after spawn, before /vst (a chat line and a dialog) is
    sent.

    An entry:
        id        the SERVER's slot number, 0-based, as it appears in the
                  dialog's list-item ordering. This is what goes back on the
                  wire in sampSendDialogResponse.
        vehicle   the model name as the server writes it
        status    one word: Stored, Spawned, Occupied, Damaged, Disabled,
                  Impounded. Sources may add to this set; see STATUSES.
        location  free text

    Slot numbers shown to the player are id+1.
]]

local M = { _VERSION = '0.1.2' }

--[[
    The statuses, and what each means: OUT (counts against the spawn cap),
    SPAWNABLE (offering a spawn is not a wasted chat line), PERSISTENT
    (outlives the session: Impounded and Disabled do; Spawned does not - the
    server despawns personal vehicles on disconnect). A source may extend the
    set (addStatus), never remove from it; an unknown word still renders
    (statusOf()).
]]
M.STATUSES = {
    Stored    = {out = false, spawnable = true,  persistent = true},
    Spawned   = {out = true,  spawnable = false, persistent = false},
    Occupied  = {out = true,  spawnable = false, persistent = false},
    Damaged   = {out = true,  spawnable = false, persistent = false},
    Disabled  = {out = false, spawnable = false, persistent = true},
    Impounded = {out = false, spawnable = false, persistent = true},
}

-- A status no source declared: rendered, neither out nor spawnable (it must not
-- take a spawn slot), and persistent (normalize() leaves an unknown word alone).
local UNKNOWN = {out = false, spawnable = false, persistent = true, unknown = true}

-- Injected facts; the inert defaults mean no character, so an empty list.
local deps = {
    character = function() return nil end,  -- akacross.rp identity name
    server    = function() return 'hrp' end,-- akacross.rp profileId
    read      = nil,                        -- store.read(server, character)
    write     = nil,                        -- store.write(server, character, list)
    log       = print,
}

-- The keys bind() copies, spelled out: two start nil, so pairs(deps) would skip
-- them and bind{read = ...} would do nothing.
local DEP_KEYS = {'character', 'server', 'read', 'write', 'log'}

-- Server facts, replaced when a source is selected. Either may be NIL, meaning
-- unknown (not zero): Horizon states 20 slots and 4 out at once; a source that
-- states neither gets the counts it can derive and no invented ceiling.
local limits = {capacity = 20, spawnCap = 4}

--[[
    bind(opts)
        opts.character  function() -> the current character name, or nil
        opts.server     function() -> an akacross.rp profile id
        opts.read       function(server, character) -> list | nil
        opts.write      function(server, character, list) -> bool
        opts.log        where a failure is reported
    Without read/write the model works in memory (the tests).
]]
function M.bind(opts)
    for _, key in ipairs(DEP_KEYS) do
        if opts and opts[key] ~= nil then deps[key] = opts[key] end
    end
    return M
end

-- setLimits(capacity, spawnCap): assigned unconditionally, nil included (a
-- source that states neither must not inherit Horizon's). Header only.
function M.setLimits(capacity, spawnCap)
    limits.capacity = capacity
    limits.spawnCap = spawnCap
    return M
end

function M.limits() return limits.capacity, limits.spawnCap end

--- addStatus(name, spec) - a source declaring a word this mod did not know.
function M.addStatus(name, spec)
    M.STATUSES[name] = {
        out = spec and spec.out or false,
        spawnable = spec and spec.spawnable or false,
        -- Not persistent by default: an undeclared transient status clears on
        -- reconnect instead of showing a vehicle as out.
        persistent = spec and spec.persistent or false,
    }
    return M
end

--- What a status word means; never nil (an unrecognised word still renders).
function M.statusOf(status)
    return M.STATUSES[status] or UNKNOWN
end

-- ---------------------------------------------------------------------------
-- The store
-- ---------------------------------------------------------------------------
--- The character whose list is live, or nil ("no list" is not "an empty list").
function M.character()
    local name = deps.character()
    if type(name) ~= 'string' or name == '' then return nil end
    return name
end

function M.serverId()
    local id = deps.server()
    return (type(id) == 'string' and id ~= '') and id or 'unknown'
end

--[[
    The lists this session has touched, keyed "<server>:<character>":

      list   the entries
      dirty  changed since the last flush

    A cache (the files are the truth): no disk read per drawn row, and writes
    on a timer.
]]
local cache = {}

local function keyFor(server, character)
    return server .. ':' .. character
end

--- ready() - is there somewhere to put a parsed dialog? False until the
--- character name is learned.
function M.ready()
    return M.character() ~= nil
end

-- entry() -> {list =, dirty =} | nil: the current pair's slot, loaded on first
-- touch; nil without a character (do not write). An absent or failed read still
-- creates the slot, empty, so a new character does not hit the disk every frame.
local function entry()
    local name = M.character()
    if not name then return nil end
    local server = M.serverId()
    local key = keyFor(server, name)

    local held = cache[key]
    if held then return held end

    local loaded
    if deps.read then
        local ok, result = pcall(deps.read, server, name)
        if ok then
            loaded = result
        else
            deps.log(('vstorage: could not read %s on %s: %s')
                :format(name, server, tostring(result)))
        end
    end

    held = {list = loaded or {}, dirty = false, server = server, character = name}
    cache[key] = held
    return held
end

--- Mark the current list changed (every mutation goes through this).
local function touch()
    local e = entry()
    if e then e.dirty = true end
end

-- list() -> array, never nil. Without a character a throwaway, not cached
-- (writes into it vanish, correctly). ready() tells them apart.
function M.list()
    local e = entry()
    return e and e.list or {}
end

--- Drop the current character's list (the refetch is the caller's).
function M.clear()
    local e = entry()
    if not e then return false end
    e.list = {}
    e.dirty = true
    return true
end

-- flush() -> written: persist every changed list (on a timer, a character change
-- and shutdown). `dirty` clears only on a successful write, so a failure retries.
function M.flush()
    if not deps.write then return 0 end
    local n = 0
    for _, e in pairs(cache) do
        if e.dirty then
            local ok, wrote = pcall(deps.write, e.server, e.character, e.list)
            if ok and wrote then
                e.dirty = false
                n = n + 1
            elseif not ok then
                deps.log(('vstorage: could not write %s on %s: %s')
                    :format(e.character, e.server, tostring(wrote)))
            end
        end
    end
    return n
end

--- Anything waiting to be written? (A quiet session never touches the disk.)
function M.dirty()
    for _, e in pairs(cache) do
        if e.dirty then return true end
    end
    return false
end

--- Forget every cached list without writing (tests, a reload after a flush).
function M.dropCache()
    cache = {}
    return M
end

-- ---------------------------------------------------------------------------
-- Ingest
-- ---------------------------------------------------------------------------
-- absorb(entries) -> count: merge a source's parse of the dialog. Merge, not
-- replace: the dialog's statuses lag the chat lines, which are immediate.
-- Matched on id AND model together (ids shift on a sale; two of one model).
function M.absorb(entries)
    if type(entries) ~= 'table' then return 0 end
    if not M.ready() then return 0 end

    local list = M.list()
    local n = 0
    for _, e in ipairs(entries) do
        if e.vehicle and e.id then
            local found = false
            for _, held in ipairs(list) do
                if held.vehicle == e.vehicle and held.id == e.id then
                    held.status = e.status
                    held.location = e.location
                    found = true
                    break
                end
            end
            if not found then
                list[#list + 1] = {
                    id = e.id,
                    vehicle = e.vehicle,
                    status = e.status,
                    location = e.location,
                }
            end
            n = n + 1
        end
    end
    -- Dirty even with nothing changed: an empty garage, once read, is a fact
    -- worth remembering (it saves the next launch a chat line).
    touch()
    return n
end

-- normalize(): the connect-time sweep. Transient statuses go back to Stored (the
-- server despawned them); persistent ones stay - STATUSES[].persistent decides.
function M.normalize()
    if not M.ready() then return 0 end
    local n = 0
    for _, held in ipairs(M.list()) do
        if held.status and not M.statusOf(held.status).persistent then
            held.status = 'Stored'
            n = n + 1
        end
    end
    if n > 0 then touch() end
    return n
end

-- setStatus(id, status) -> bool. `id` is the SERVER slot (0-based), looked up by
-- id (a sold vehicle leaves a gap in positions), positionally as the fallback.
function M.setStatus(id, status)
    if not M.ready() or type(id) ~= 'number' or id < 0 then return false end
    local list = M.list()

    for _, held in ipairs(list) do
        if held.id == id then
            held.status = status
            touch()
            return true
        end
    end

    local positional = list[id + 1]
    if positional then
        positional.status = status
        touch()
        return true
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Lookup
-- ---------------------------------------------------------------------------
--- bySlot(n) -> entry | nil. `n` is what the USER typed: 1-based.
function M.bySlot(n)
    n = tonumber(n)
    if not n then return nil end
    local id = n - 1
    for _, held in ipairs(M.list()) do
        if held.id == id then return held end
    end
    return nil
end

-- byName(partial) -> array of entries: case-insensitive PLAIN substring (a model
-- name can hold '-'). Every match is returned: the handler asks, never guesses.
function M.byName(partial)
    local out = {}
    if type(partial) ~= 'string' or partial == '' then return out end
    local needle = partial:lower()
    for _, held in ipairs(M.list()) do
        if held.vehicle and held.vehicle:lower():find(needle, 1, true) then
            out[#out + 1] = held
        end
    end
    return out
end

--[[
    resolve(vehName, fallbackId) -> id | nil: which slot a server line means.
    The name wins when it names exactly one row; the last requested slot is
    only the fallback (for lines naming nothing, and the player may store
    another car than the one asked for). Ambiguous (two Sultans): the
    fallback if it is one of them, else nil - write nothing, since a wrong
    row is never corrected by the next fetch.
]]
function M.resolve(vehName, fallbackId)
    fallbackId = tonumber(fallbackId)
    if fallbackId and fallbackId < 0 then fallbackId = nil end

    if type(vehName) ~= 'string' or vehName == '' then return fallbackId end

    local needle = vehName:lower():gsub('^%s+', ''):gsub('%s+$', '')
    local matches = {}
    for _, held in ipairs(M.list()) do
        if held.vehicle and held.vehicle:lower() == needle then
            matches[#matches + 1] = held
        end
    end
    -- A substring only when nothing matched exactly (servers that decorate the
    -- name, "Sultan (Personal)").
    if #matches == 0 then
        for _, held in ipairs(M.list()) do
            if held.vehicle and held.vehicle:lower():find(needle, 1, true) then
                matches[#matches + 1] = held
            end
        end
    end

    if #matches == 1 then return matches[1].id end
    if #matches == 0 then return fallbackId end

    for _, held in ipairs(matches) do
        if held.id == fallbackId then return fallbackId end
    end
    return nil
end

-- mark(status, vehName, fallbackId) -> bool: resolve() then setStatus(); false
-- when nothing could be attributed.
function M.mark(status, vehName, fallbackId)
    local id = M.resolve(vehName, fallbackId)
    if not id then return false end
    return M.setStatus(id, status)
end

-- counts() -> out, held, capacity, spawnCap. `out` is the header's "[n/4]",
-- from the status table. The last two may be nil (`limits`): "not said", not 0.
function M.counts()
    local list = M.list()
    local out = 0
    for _, held in ipairs(list) do
        if held.status and M.statusOf(held.status).out then out = out + 1 end
    end
    return out, #list, limits.capacity, limits.spawnCap
end

-- ---------------------------------------------------------------------------
-- Migration
-- ---------------------------------------------------------------------------
--[[
    importFlat(flat, serverId) -> count: fold an autobind-shaped
    `Vehicles[characterName]` map into per-character files under serverId
    (only ever 'hrp': autobind parsed Horizon's dialog). Written straight
    through (at startup no character is cached, and a crash cannot lose the
    import). Non-destructive by the DISK: a character with a file here keeps
    it. Empty lists are skipped.
]]
function M.importFlat(flat, serverId)
    if type(flat) ~= 'table' or not deps.write then return 0 end
    serverId = serverId or 'hrp'

    local n = 0
    for name, entries in pairs(flat) do
        if type(name) == 'string' and type(entries) == 'table' and #entries > 0 then
            local existing = deps.read and deps.read(serverId, name) or nil
            if not existing then
                local copy = {}
                for i, e in ipairs(entries) do
                    copy[i] = {
                        id = e.id or (i - 1), vehicle = e.vehicle,
                        status = e.status, location = e.location,
                    }
                end
                if deps.write(serverId, name, copy) then n = n + 1 end
            end
        end
    end
    return n
end

-- importNested(byServer) -> count: the same for `Vehicles[serverId][characterName]`,
-- this mod's first layout (inside its own vstorage.json).
function M.importNested(byServer)
    if type(byServer) ~= 'table' then return 0 end
    local n = 0
    for server, characters in pairs(byServer) do
        if type(server) == 'string' and type(characters) == 'table' then
            n = n + M.importFlat(characters, server)
        end
    end
    return n
end

--- Test seam: drop every injected fact and restore Horizon's limits.
function M.reset()
    deps.character = function() return nil end
    deps.server = function() return 'hrp' end
    deps.read, deps.write = nil, nil
    deps.log = print
    limits.capacity, limits.spawnCap = 20, 4
    cache = {}
    return M
end

return M
