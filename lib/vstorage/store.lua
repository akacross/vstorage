--[[
    vstorage.store - one file per character, per server:

        config/vstorage/<server>/<character>.json

    Not in the settings file: it would only grow (re-encoded on every
    setting change), you only ever need one garage, and a vehicle list is not
    a setting (a settings reset must never reach it). A corrupt file costs
    only its own character. Server first, so a server's set is removable by
    hand; directories named for akacross.rp profile ids, beside this mod's
    settings files. Written through carbJsonConfig (one format). Every
    filesystem call is injected with a default, so it runs under a test
    harness without MoonLoader.
]]

local M = { _VERSION = '0.1.2' }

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
        opts.root    the config set's directory (akacross.config's `cfg.dir`),
                     never re-derived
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

-- Forward slashes everywhere: carbJsonConfig normalises paths to '/' (its
-- pathFixer), and off Windows a '\\' path names a different file (every read
-- came back nil). Win32 accepts '/' in CreateDirectory, GetFileAttributes and
-- fopen.
function M.normalize(path)
    return (path:gsub('\\', '/'))
end

function M.ready() return deps.root ~= nil end

-- A filename that cannot escape its directory: a whitelist, since the name comes
-- off the wire. nil when nothing usable is left (no shared "_" file).
local function safeName(name)
    if type(name) ~= 'string' then return nil end
    local clean = name:gsub('[^%w_%-]', '_')
    -- A name that was entirely junk is refused.
    if clean == '' or clean:match('^_+$') then return nil end
    if #clean > 64 then clean = clean:sub(1, 64) end
    return clean
end

--- A server's directory with a trailing separator, or nil when the store is not
--- set up or the id is unusable.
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

--- Create a server's directory (a read must not create anything). One level: the
--- parent is the config directory.
local function ensureDir(server)
    local dir = M.dirFor(server)
    if not dir or not deps.exists or not deps.mkdir then return dir end
    if not deps.exists(dir) then deps.mkdir(dir) end
    return dir
end

-- read(server, character) -> list | nil. nil: nothing on disk (a character never
-- seen), unlike an empty list (a garage known to be empty). The existence probe
-- matters: cjc.load WRITES a missing file. Contained: a bad file costs this
-- character's cache only.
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

    -- Rebuilt field by field: only the four known fields are copied, and a
    -- record without a vehicle name is dropped (it cannot be matched or drawn).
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

-- write(server, character, list) -> bool. An empty list is written: "owns
-- nothing" is a fact, and it saves the next launch a chat line.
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

--- Delete a character's file (nothing in the normal path uses it: a cleared list
--- is written empty). For pruning a character no longer played.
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
