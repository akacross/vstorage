--[[
    vstorage.storage - the vehicle list, and nothing else.

    This is the server-AGNOSTIC half of the mod. What a /vst dialog looks like,
    which command opens it and how many slots a character gets are all facts
    that belong to a source (lib/vstorage/source/*.lua); what is held, how a
    status changes, and how a slot is looked up by number or by partial name
    are the same everywhere and live here.

    NO IMGUI, NO NATIVES, NO GLOBALS REACHED FOR. Everything it cannot derive
    is injected through bind(), which is what lets the whole model be tested
    without a game - and the lookup rules are the part most worth testing,
    because "/v sultan" picking the wrong car is a real vehicle spawned in the
    wrong place.

    ONE LIST AT A TIME, KEYED BY SERVER AND BY CHARACTER
    ----------------------------------------------------
    autobind held `VehicleStorage.Vehicles[playerName]`, a flat map, because it
    only ever ran on Horizon. Two servers make that wrong in a way that is
    quiet and expensive: the same character name on another server would inherit
    Horizon's slots, and slot 7 there is a different car.

    So a list belongs to a (server, character) pair - and it lives in a FILE OF
    ITS OWN, one per pair, written through vstorage.store. This module holds a
    small cache of the pairs it has touched this session and knows which of
    them have unsaved changes; it never opens a file itself. See store.lua for
    why the list is not in the settings file.

    LAZY, because it has to be. The character name is not known at load - it
    arrives with the welcome line, seconds after a connect - so there is no
    moment at startup when the right list could be read. The first read after
    the name is known is what loads it.

    WHY THE LIST IS PERSISTED AT ALL
    --------------------------------
    It is a cache of something the server will happily re-send, so persisting
    it looks redundant. It is not: the dialog only arrives when /vst is sent,
    and sending /vst is a visible chat line plus a dialog on screen. Holding
    the list across a reconnect means the overlay has content in the first
    second after spawn, before anything has been asked for - which is the
    moment a user types /v 3.

    An entry:
        id        the SERVER's slot number, 0-based, as it appears in the
                  dialog's list-item ordering. This is what goes back on the
                  wire in sampSendDialogResponse.
        vehicle   the model name as the server writes it
        status    one word: Stored, Spawned, Occupied, Damaged, Disabled,
                  Impounded. Sources may add to this set; see STATUSES.
        location  free text

    User-facing slot numbers are id+1 throughout, because a dialog that lists
    "1." first must not be answered by typing 0.
]]

local M = { _VERSION = '0.1.1' }  -- 0.1.1: comments only - Paraiso dropped

--[[
    The statuses this mod knows, and what each means for the two questions
    anything downstream actually asks: is the car OUT (so it counts against the
    spawn cap), and is it SPAWNABLE (so offering to spawn it is not a wasted
    chat line).

    `persistent` is the third question and it is the one normalize() turns on:
    does this status outlive the session? Spawned does not - the server
    despawns personal vehicles when their owner disconnects - while Impounded
    and Disabled are server-side facts that are still true tomorrow.

    Horizon's six are the set autobind shipped. A source may extend this with
    addStatus(); it may not remove one, because a status that arrives and is
    not in the table still has to render - see statusOf().
]]
M.STATUSES = {
    Stored    = {out = false, spawnable = true,  persistent = true},
    Spawned   = {out = true,  spawnable = false, persistent = false},
    Occupied  = {out = true,  spawnable = false, persistent = false},
    Damaged   = {out = true,  spawnable = false, persistent = false},
    Disabled  = {out = false, spawnable = false, persistent = true},
    Impounded = {out = false, spawnable = false, persistent = true},
}

--[[
    Fallback for a status no source declared. Rendered, counted as neither out
    nor spawnable - an unknown word must never silently consume a spawn slot -
    and PERSISTENT, so normalize() leaves it alone rather than rewriting a word
    it does not understand into "Stored".
]]
local UNKNOWN = {out = false, spawnable = false, persistent = true, unknown = true}

--[[
    Injected facts. The defaults are the inert ones: with nothing bound there
    is no character and therefore no list, so every reader gets an empty table
    rather than a nil index a frame later.
]]
local deps = {
    character = function() return nil end,  -- akacross.rp identity name
    server    = function() return 'hrp' end,-- akacross.rp profileId
    read      = nil,                        -- store.read(server, character)
    write     = nil,                        -- store.write(server, character, list)
    log       = print,
}

--[[
    The keys bind() will copy, SPELLED OUT rather than taken from pairs(deps).

    Two of them start nil, so they are not keys of that table - pairs() would
    skip them and bind{read = ...} would silently do nothing, leaving every
    list empty and every change unsaved. Every other module here can iterate
    its own defaults because none of them has a nil one; this one cannot, and
    the failure is invisible rather than loud.
]]
local DEP_KEYS = {'character', 'server', 'read', 'write', 'log'}

--[[
    Server facts, replaced whenever a source is selected.

    EITHER MAY BE NIL, and nil means UNKNOWN rather than zero. Horizon's dialog
    is a bare list and the numbers come from the server's own rules (20 slots,
    4 out at once), which is why the source can state them. Paraiso's dialog
    puts a pair of counts in its title but neither is a limit - they are
    spawned-over-owned, which the rows already say - so that source declares
    neither, and the window shows what it knows instead of inventing a ceiling
    and reporting "slots available" against it.
]]
local limits = {capacity = 20, spawnCap = 4}

--[[
    bind(opts)

    opts.character  function() -> the current character name, or nil
    opts.server     function() -> an akacross.rp profile id
    opts.read       function(server, character) -> list | nil
    opts.write      function(server, character, list) -> bool
    opts.log        where a failure is reported

    Without read/write the model still works entirely in memory, which is what
    most of the tests want - a list that is never saved is a testable list.
]]
function M.bind(opts)
    for _, key in ipairs(DEP_KEYS) do
        if opts and opts[key] ~= nil then deps[key] = opts[key] end
    end
    return M
end

--[[
    setLimits(capacity, spawnCap) - how many slots a character has, and how many
    vehicles may be out at once.

    ASSIGNS UNCONDITIONALLY, including nil. An earlier version kept the old
    value when handed nil, which meant selecting a source that declares neither
    silently inherited Horizon's 20 and 4 - so the window would have told a
    Paraiso user they had "slots available: 8" out of a capacity nothing on
    that server had ever said.

    Both are only ever used to draw the header. Nothing is refused on them, so
    a wrong number is cosmetic - but a confidently wrong number is worse than
    an absent one, which is why the absent case is representable.
]]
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
        -- defaults to NOT persistent, so a source that adds a transient status
        -- and forgets to say so gets it cleared on reconnect rather than left
        -- showing a vehicle as out when it is not
        persistent = spec and spec.persistent or false,
    }
    return M
end

--- What a status word means. Never nil: an unrecognised word still has to be
--- rendered, and returning nil here would put a nil-index one call up in the
--- overlay's per-row loop.
function M.statusOf(status)
    return M.STATUSES[status] or UNKNOWN
end

-- ---------------------------------------------------------------------------
-- The store
-- ---------------------------------------------------------------------------
--- The character whose list is live, or nil. Separated out because "no list"
--- and "an empty list" are different answers and the UI says different things.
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
    The lists this session has touched, keyed "<server>:<character>".

      list   the entries
      dirty  changed since the last flush

    A CACHE, not the truth - the files are. It exists because the alternative
    is a disk read every time the overlay draws a row, and because `dirty`
    is what lets a write happen on a timer instead of on every chat line.
]]
local cache = {}

local function keyFor(server, character)
    return server .. ':' .. character
end

--- ready() - is there somewhere to put a parsed dialog? False before the
--- character name has been learned, which is most of the first few seconds
--- after a connect.
function M.ready()
    return M.character() ~= nil
end

--[[
    entry() -> {list =, dirty =} | nil

    The cache slot for the current pair, loading it from disk on first touch.
    Nil when there is no character yet - the caller must not write.

    A FAILED OR ABSENT READ STILL CREATES THE SLOT, with an empty list. It has
    to: without it every access would retry the disk, and a character with no
    file yet (the normal case for someone new) would hammer it once per frame.
]]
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

--- Mark the current list as changed. Every mutation below goes through this,
--- so there is one place that decides what needs saving.
local function touch()
    local e = entry()
    if e then e.dirty = true end
end

--[[
    list() -> array

    ALWAYS a table, never nil, so every caller can `#list()` and `ipairs` it
    without a guard. With no character the table is a fresh throwaway that is
    deliberately NOT cached: writing into it is a no-op that vanishes, which is
    the correct outcome for a parse that arrived before we knew who we were.
    Use ready() to tell the two apart.
]]
function M.list()
    local e = entry()
    return e and e.list or {}
end

--- Drop the current character's list. The refetch is the caller's business -
--- this module never sends anything.
function M.clear()
    local e = entry()
    if not e then return false end
    e.list = {}
    e.dirty = true
    return true
end

--[[
    flush() -> written

    Persist every list that has changed. Called on a timer, on a character
    change and at shutdown - never per mutation, because a busy minute is a
    dozen chat lines and none of them is worth a file write on its own.

    Clears `dirty` only on a SUCCESSFUL write, so a failure (a full disk, a
    read-only config directory) is retried on the next flush rather than
    silently dropped.
]]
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

--- Is anything waiting to be written? The main loop reads this before doing
--- any work, so a quiet session never touches the disk at all.
function M.dirty()
    for _, e in pairs(cache) do
        if e.dirty then return true end
    end
    return false
end

--- Forget every cached list WITHOUT writing. For tests, and for a reload -
--- anything unsaved should have been flushed first, deliberately.
function M.dropCache()
    cache = {}
    return M
end

-- ---------------------------------------------------------------------------
-- Ingest
-- ---------------------------------------------------------------------------
--[[
    absorb(entries) -> count

    Take a source's parse of the storage dialog and merge it in. MERGE, not
    replace, and that is autobind's behaviour carried over deliberately: the
    dialog reports a status that is already stale by the time it is read (the
    server says "Stored" for a car you took out two seconds ago and have not
    driven yet), while the chat lines this mod also watches are immediate. A
    wholesale replace would let a slow dialog walk a live status backwards.

    Matched on id AND model name together, exactly as autobind did. Either
    alone is wrong: ids shift when a vehicle is sold, and a character can own
    two of the same model.
]]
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
    --[[
        MARKED DIRTY EVEN WHEN NOTHING CHANGED, and that is not sloppiness.

        Being called at all means a storage dialog was read, and "this
        character owns nothing" is exactly as much a fact as a list of twenty -
        it is the one that stops the next launch spending a chat line asking
        again. Gating on `n > 0` made an empty garage indistinguishable from a
        garage never looked at, so it was never written and never remembered.
    ]]
    touch()
    return n
end

--[[
    normalize() - the connect-time sweep.

    A vehicle that was Spawned when the client last exited is NOT spawned now:
    the server despawns personal vehicles when their owner leaves. So on the
    stats line that tells us who we are, everything transient goes back to
    Stored - and only the transient ones. Disabled and Impounded are server
    state that outlives a session and must survive, or the overlay would offer
    to spawn a car the server will refuse.

    Driven entirely by STATUSES[].persistent rather than autobind's inline
    "~= Disabled and ~= Impounded" chain, so a source that adds a status says
    for itself whether the sweep may touch it.
]]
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

--[[
    setStatus(id, status) -> bool

    `id` is the SERVER slot (0-based), which is what every caller already
    holds: the command handler took it from a lookup, and the chat handlers
    take it from vstorage.currentIndex, which was set when the spawn was asked
    for.

    Looked up BY id rather than by array position. autobind indexed the array
    with currentIndex+1 and got away with it because its parser numbers entries
    from 0 in array order, so the two always coincided - until a sold vehicle
    left a gap, at which point it silently wrote the status onto the wrong car.
    Falls back to the positional read so behaviour is unchanged when they do
    coincide, which is the common case.
]]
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

--[[
    byName(partial) -> array of entries

    Case-insensitive substring, PLAIN (the 4th argument to find), because a
    model name can contain a '-' and a user typing one means the character, not
    a pattern range. Returns every match: the command handler prints them and
    asks for a slot rather than guessing, since guessing spawns a car.
]]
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
    resolve(vehName, fallbackId) -> id | nil

    Which slot does a server line refer to?

    THIS IS THE ONE PLACE autobind WAS ACTUALLY WRONG, rather than merely
    narrow. Its updateVehicleStorage() ignored the model name the message
    carried and wrote the status onto whatever slot was last requested - so
    typing `/v 3` and then storing a DIFFERENT car by walking up to it and
    using the server's own command marked slot 3 as Stored. The car in slot 3
    stayed on screen as parked and the one actually stored kept showing as out.

    So the name wins when it identifies exactly one row, and the last requested
    slot is only the fallback - which is all it can be for the four messages
    that name nothing at all.

    An ambiguous name (two Sultans) resolves to the fallback if the fallback is
    one of the matches, and to nil otherwise. Nil means "do not write
    anything": a status on the wrong row is worse than a missing one, because a
    missing one is corrected by the next fetch and a wrong one is not.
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
    -- Only widen to a substring when nothing matched outright. The server
    -- writes the model name exactly as it appears in the dialog, so an exact
    -- hit is the normal case and substring matching is here for the servers
    -- that decorate it ("Sultan (Personal)").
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

--[[
    mark(status, vehName, fallbackId) -> bool

    resolve() then setStatus(), which is the whole of what a chat handler
    wants. Returns false when nothing could be attributed, so a caller can say
    so in the log rather than believing it updated something.
]]
function M.mark(status, vehName, fallbackId)
    local id = M.resolve(vehName, fallbackId)
    if not id then return false end
    return M.setStatus(id, status)
end

--[[
    counts() -> out, held, capacity, spawnCap

    `out` is what the header's "[n/4]" shows: vehicles currently away from
    storage. Derived from the status table rather than a hardcoded word list,
    so a source that adds a status decides for itself whether it counts.

    The last two may be nil - see the note on `limits`. Callers must treat that
    as "this server has not said", not as zero.
]]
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
    importFlat(flat, serverId) -> count

    Fold an autobind-shaped `Vehicles[characterName]` map into this mod's
    per-character files, under the server id given.

    Only ever 'hrp' in practice: autobind's parser is Horizon's dialog format,
    so a list in its file could not have come from anywhere else. Passed in
    rather than assumed so the tests can say so explicitly.

    WRITES STRAIGHT THROUGH, one file per character, rather than filling the
    cache and waiting for a flush. A migration runs once, at startup, before
    the character is known - so there is no cache slot for any of these names
    and no later event that would write them out. It also means a crash between
    the migration and the first flush cannot lose the import.

    NON-DESTRUCTIVE, and it checks the DISK rather than memory: a character who
    already has a file here has a newer list than anything autobind wrote at
    its last exit. Empty lists are skipped - there is nothing to carry, and
    writing them would claim "this garage is known to be empty" about a
    character this mod has never seen.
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

--[[
    importNested(byServer) -> count

    The same, for a `Vehicles[serverId][characterName]` map - which is the
    shape THIS mod used before the split into per-character files. Kept because
    an install that ran the earlier build has one of those inside its own
    vstorage.json, and dropping it silently would look exactly like the garage
    having been wiped by an update.
]]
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
