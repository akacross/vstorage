--[[
    vstorage.store - one file per character, per server.

    WHY THE LIST IS NOT IN THE SETTINGS FILE

    It started there, as `VStorage.Vehicles[server][character]` inside
    config/vstorage/vstorage.json, because that is where autobind kept it and
    the extraction was a move rather than a redesign. Three things were wrong
    with that, and the third is the one that actually bit:

    1. IT ONLY GROWS. Every character on every server accumulates in one file
       that is fully parsed on load and fully rewritten on every save - and a
       save happens whenever any setting changes. autobind's file was 6.3 KB
       for 34 vehicles across four characters on ONE server, at roughly 185
       bytes per vehicle after cjc's type envelopes. Two servers and a full set
       of characters is 30 KB of JSON re-encoded to change a border colour.

    2. YOU ONLY EVER NEED ONE OF THEM. A client is one character on one server.
       Loading every garage to use a single one is work with no reader.

    3. A VEHICLE LIST IS NOT A SETTING, and cjc cannot tell the difference.
       Living in the config table meant its captured default was the empty
       table the clear hook left behind, so "Reset to defaults" wiped the
       user's whole storage - and the fix was to save the table, reset, and put
       it back, in BOTH reset paths. Two copies of a workaround for a modelling
       error. Moving the list out deletes the error and both workarounds.

    A corrupt file also stops being everyone's problem: one unreadable
    character costs that character's cache, not the settings and not the other
    characters.

    THE LAYOUT

        config/vstorage/<server>/<character>.json

    Server first, because that is the coarser key and it makes a server's whole
    set removable by hand. A directory per server sits alongside this mod's
    four settings files and cannot collide with them - those are files, these
    are directories named for an akacross.rp profile id.

    NO `storage/` LEVEL. An earlier cut nested these under one, which read as
    redundant inside a directory already called vstorage - and `moonloader/
    storage/` is admintools' litefoot directory, so the name was about to mean
    two different things in one tree.

    Written through carbJsonConfig, the same codec every other config here uses
    - the records are plain strings and numbers, so none of its cdata machinery
    is exercised, but using it means one format and one set of bugs rather than
    a bespoke reader written for this file alone.

    NO NATIVES ARE ASSUMED PRESENT. Every filesystem call is injected with a
    default, so the whole thing runs under a test harness with a temp directory
    and no MoonLoader at all.
]]

local M = { _VERSION = '0.1.1' }

local cjc = require('akacross.carbJsonConfig')  -- the fork; see its header

local deps = {
    root      = nil,          -- config/vstorage/ , with a trailing separator
    exists    = nil,          -- doesDirectoryExist
    mkdir     = nil,          -- createDirectory
    log       = print,
}

local DEP_KEYS = {'root', 'exists', 'mkdir', 'log'}

--[[
    setup(opts)

    opts.root    the config set's directory (akacross.config exposes it as
                 `cfg.dir`), so this never has to re-derive it and cannot
                 disagree with where the settings actually live
    opts.exists  doesDirectoryExist
    opts.mkdir   createDirectory
]]
function M.setup(opts)
    for _, key in ipairs(DEP_KEYS) do
        if opts and opts[key] ~= nil then deps[key] = opts[key] end
    end
    if deps.exists == nil then deps.exists = rawget(_G, 'doesDirectoryExist') end
    if deps.mkdir == nil then deps.mkdir = rawget(_G, 'createDirectory') end
    if type(deps.root) == 'string' then deps.root = M.normalize(deps.root) end
    return M
end

--[[
    FORWARD SLASHES, EVERYWHERE, and this is a correctness fix rather than a
    style choice.

    carbJsonConfig normalises every path it is handed to '/' before opening it
    (its pathFixer), while the rest of this file was building Windows-style
    '\\' paths for io.open and createDirectory. On Windows the two happen to
    address the same file and nothing shows; anywhere else - including the test
    harness and moondev - cjc wrote to config/vstorage/hrp/X.json while the
    existence probe looked for a file literally named "hrp\\X.json", found
    nothing, and reported every character as never seen. Every write succeeded
    and every read came back nil.

    Win32 accepts '/' in CreateDirectory, GetFileAttributes and fopen, so
    matching cjc costs nothing and removes the chance of the two disagreeing
    again.
]]
function M.normalize(path)
    return (path:gsub('\\', '/'))
end

function M.ready() return deps.root ~= nil end

--[[
    A filename that cannot escape its directory.

    SA-MP names are already [A-Za-z0-9_], so in practice this changes nothing -
    which is exactly why it has to be here rather than assumed. The name comes
    off the wire, from a welcome line this client did not write, and it is
    about to be concatenated into a path. A whitelist (rather than blacklisting
    '..' and separators) means a name this parser has never seen cannot produce
    a path this code did not intend.

    Returns nil for a name with nothing usable left, so the caller declines to
    touch the disk at all rather than writing to a file called "_".
]]
local function safeName(name)
    if type(name) ~= 'string' then return nil end
    local clean = name:gsub('[^%w_%-]', '_')
    -- A name that was ENTIRELY junk is not a name; refuse it rather than
    -- collapsing every such case onto one shared file.
    if clean == '' or clean:match('^_+$') then return nil end
    if #clean > 64 then clean = clean:sub(1, 64) end
    return clean
end

--- The directory a server's characters live in, with a trailing separator, or
--- nil when the store is not set up or the id is unusable.
function M.dirFor(server)
    if not deps.root then return nil end
    local s = safeName(server)
    if not s then return nil end
    return deps.root .. s .. '/'
end

--- The file a character's list lives in, or nil.
function M.pathFor(server, character)
    local dir = M.dirFor(server)
    local c = safeName(character)
    if not dir or not c then return nil end
    return dir .. c .. '.json'
end

--- Create a server's directory. Split out because a read must not create
--- anything - probing for a file that has never existed should not leave an
--- empty directory behind. One level now, since the parent is the config
--- directory akacross.config already made.
local function ensureDir(server)
    local dir = M.dirFor(server)
    if not dir or not deps.exists or not deps.mkdir then return dir end
    if not deps.exists(dir) then deps.mkdir(dir) end
    return dir
end

--[[
    read(server, character) -> list | nil

    nil means "nothing on disk for them", which is different from an empty
    list: the first is a character never seen, the second is a garage known to
    be empty. The caller keeps that distinction.

    THE EXISTENCE PROBE IS NOT REDUNDANT. cjc.load WRITES the target table out
    when the file is missing, so calling it on a path that does not exist
    creates it - and this function would then leave an empty file behind for
    every character ever asked about.

    Contained: a truncated or hand-edited file must cost this one character's
    cache, not the mod's startup.
]]
function M.read(server, character)
    local path = M.pathFor(server, character)
    if not path then return nil end

    local probe = io.open(path, 'r')
    if not probe then return nil end
    probe:close()

    local holder = {vehicles = {}}
    local ok, err = pcall(cjc.load, path, holder)
    if not ok then
        deps.log(('vstorage.store: %s is unreadable (%s)'):format(path, tostring(err)))
        return nil
    end
    if type(holder.vehicles) ~= 'table' then return nil end

    --[[
        Rebuilt field by field rather than handed back as-is. cjc merges into
        the table it was given, and what comes back is whatever the file
        happened to contain - so a record missing `vehicle`, or carrying extra
        keys from a future version, would flow straight into the model. Only
        the four fields this mod knows are copied, and a record with no vehicle
        name is dropped: it cannot be matched, rendered or spawned.
    ]]
    local list = {}
    for _, e in ipairs(holder.vehicles) do
        if type(e) == 'table' and type(e.vehicle) == 'string' and e.vehicle ~= '' then
            list[#list + 1] = {
                id       = tonumber(e.id) or (#list),
                vehicle  = e.vehicle,
                status   = type(e.status) == 'string' and e.status or 'Stored',
                location = type(e.location) == 'string' and e.location or '',
            }
        end
    end
    return list
end

--[[
    write(server, character, list) -> bool

    An EMPTY list is written, not skipped. "This character owns nothing" is a
    fact worth persisting: without it, every launch would look like a character
    whose storage has never been read and the mod would spend a chat line
    asking again.
]]
function M.write(server, character, list)
    local path = M.pathFor(server, character)
    if not path or type(list) ~= 'table' then return false end
    ensureDir(server)

    local out = {}
    for i, e in ipairs(list) do
        out[i] = {
            id       = e.id or (i - 1),
            vehicle  = e.vehicle or '',
            status   = e.status or 'Stored',
            location = e.location or '',
        }
    end

    local ok, err = pcall(cjc.save, path, {vehicles = out})
    if not ok then
        deps.log(('vstorage.store: could not write %s (%s)'):format(path, tostring(err)))
        return false
    end
    return true
end

--- Delete a character's file. Used by nothing in the normal path - a cleared
--- list is WRITTEN empty rather than removed, because empty is a fact - but a
--- user pruning a character they no longer play wants the file gone.
function M.forget(server, character)
    local path = M.pathFor(server, character)
    if not path then return false end
    return os.remove(path) and true or false
end

--- Test seam.
function M.reset()
    deps.root, deps.exists, deps.mkdir, deps.log = nil, nil, nil, print
    return M
end

--- Exposed for the tests, which need to assert the path rules directly.
M._safeName = safeName

return M
