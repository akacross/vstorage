--[[
    akacross.source - "keep a dataset in sync with a server", as a registry.

    WHAT A SOURCE IS

    One server's answer to how this client LEARNS something. Horizon answers
    /wanted in chat; Paraiso published the same data as a textdraw and had no
    command at all. Everything downstream of that difference - the list, the
    expiry sweep, the formatter, the overlay, the settings panel - is identical
    either way, so acquisition is the one thing that has to vary and this is
    the seam it varies behind. See docs/WANTED_SOURCES.md.

    WHY IT IS IN THE RUNTIME

    wanted is not the only mod with this shape. reports runs the same cycle -
    send a command, receive a listing, diff it against what was held, retire
    what fell out - down to the generation counter. A second server for either
    mod is a table, not a rewrite, once the cycle is behind an interface.

    DERIVED, NOT DESIGNED

    This interface is the one lib/wanted/source/hrp.lua already had after the
    handlers were moved into it. Writing the registry first would have meant
    guessing; the fields below exist because a real implementation needed them.

        source.id          matches a profile id from akacross.rp
        source.label       human text, for a settings panel
        source.sends       does this put a line on the wire?
        source.setup(deps) inject facts and effects
        source.feedMessage(color, text) -> nil | false | {clr, text}
        source.feedTextDraw(id, data)   -> nil | {id, data}
        source.feedCommand(command)     what the player typed
        source.tick(now)
        source.stop() / source.start()  optional lifecycle

    `sends` is the field that earns its place. The mute check, the AFK and
    focus guards, the ownership claim and a settings panel's whole Refresh
    section exist to protect a chat line. A textdraw source spends none, and
    every one of those can switch off from this one predicate instead of each
    caller carrying its own idea of which server is which.

    INERT IS THE FAILURE MODE. With nothing selected - an unknown server, or a
    known one this mod has no source for yet - feedMessage suppresses nothing
    and tick sends nothing. That is deliberately not "fall back to the first
    registered source": running Horizon's source on another server means
    sending a command it may not have, every eight seconds, forever.

    USAGE

        local sources = require('akacross.source').new{label = 'WTD'}
        sources:register(require('wanted.source.hrp'))
        sources:selectFor(rp.profileId())
        rp.onProfile(function(p) sources:selectFor(p.id) end)

        function sampev.onServerMessage(c, t) return sources:feedMessage(c, t) end
        -- main loop:  sources:tick(os.clock())
]]

local M = { _VERSION = '0.1.2' }  -- 0.1.2: comments only - Unity, not Paraiso, as the second server
-- The default for this library's `log` option: the script's logger
-- (akacross.log, level read from each line's words), or print without it.
local DEFAULT_LOG do
    local ok, logM = pcall(require, 'akacross.log')
    DEFAULT_LOG = (ok and type(logM) == 'table' and logM.scope) and logM.scope('source').line or print
end

-- 5.2 name, present in game only because MoonLoader builds LuaJIT with
-- LUAJIT_ENABLE_LUA52COMPAT. Resolved once so this module does not care.
local unpack = table.unpack or unpack

local Set = {}
Set.__index = Set

--[[
    new{label =, log =} -> registry

    One per mod, not one global: reports and wanted each keep their own set,
    and a source registered by one has no business being visible to the other.
]]
function M.new(opts)
    opts = opts or {}
    return setmetatable({
        label     = opts.label or 'source',
        log       = opts.log or DEFAULT_LOG,
        sources   = {},     -- id -> impl
        order     = {},     -- registration order, for listing
        active    = nil,
        wanted    = nil,    -- the id asked for, even when nothing matched it
        listeners = {},
        reported  = {},     -- ids already complained about, so it is once
    }, Set)
end

--- register(impl) - impl.id is required; a second registration of the same id
--- replaces the first, which is what a reload wants.
function Set:register(impl)
    if type(impl) ~= 'table' or type(impl.id) ~= 'string' then
        self.log(('akacross.source: %s ignored a source with no id'):format(self.label))
        return self
    end
    if not self.sources[impl.id] then self.order[#self.order + 1] = impl.id end
    self.sources[impl.id] = impl
    return self
end

function Set:get(id) return self.sources[id] end

--- Every registered id, in registration order.
function Set:ids()
    local out = {}
    for i, id in ipairs(self.order) do out[i] = id end
    return out
end

-- ---------------------------------------------------------------------------
-- Selection
-- ---------------------------------------------------------------------------
local function callOptional(self, impl, name)
    if not impl or type(impl[name]) ~= 'function' then return end
    local ok, err = pcall(impl[name], impl)
    if not ok then
        self.log(('akacross.source: %s %s.%s failed: %s')
            :format(self.label, impl.id, name, tostring(err)))
    end
end

local function fire(self)
    for _, fn in ipairs(self.listeners) do
        local ok, err = pcall(fn, self.active)
        if not ok then
            self.log(('akacross.source: %s select listener failed: %s')
                :format(self.label, tostring(err)))
        end
    end
end

--[[
    selectFor(id) -> impl | nil

    The id is a SERVER's id (an akacross.rp profile id), not a source's choice
    of name; they match by convention because a source is written for a server.

    Selecting the one already active is a no-op, so this is safe to call from
    an onProfile listener that fires more than once.
]]
function Set:selectFor(id)
    self.wanted = id
    local impl = id and self.sources[id] or nil

    if impl == self.active then return self.active end

    callOptional(self, self.active, 'stop')
    self.active = impl
    callOptional(self, impl, 'start')

    if impl then
        self.log(('akacross.source: %s using %s'):format(self.label, impl.label or impl.id))
    elseif id then
        -- Once per id: this runs from a detection listener that can fire again
        -- on a reconnect, and the message is the same each time.
        if not self.reported[id] then
            self.reported[id] = true
            self.log(('akacross.source: %s has no source for %q - inert until one exists')
                :format(self.label, id))
        end
    end

    fire(self)
    return self.active
end

--- The active implementation, or nil.
function Set:current() return self.active end

--- The id that was asked for, which is NOT the same question as current():
--- "we are on Unity and have nothing for it" has to be distinguishable from
--- "nobody has told us where we are" for a panel to say anything useful.
function Set:requested() return self.wanted end

--- Does the active source put anything on the wire? False when inert, which is
--- the answer a caller wants anyway: no source means nothing is sent.
function Set:sends()
    return (self.active and self.active.sends) and true or false
end

--- Human text for a settings panel.
function Set:describe()
    if self.active then return self.active.label or self.active.id end
    if self.wanted then return ('no source for %s'):format(self.wanted) end
    return 'not detected yet'
end

--- onSelect(fn) - called with the new implementation (or nil) on every change.
--- Fires immediately if something is already selected.
function Set:onSelect(fn)
    self.listeners[#self.listeners + 1] = fn
    if self.active then pcall(fn, self.active) end
    return self
end

-- ---------------------------------------------------------------------------
-- Forwarding
-- ---------------------------------------------------------------------------
--[[
    Each forward is contained and returns the inert answer on failure.

    A source is fed from sampev handlers, and a handler that throws inside
    samp.events takes the whole chat pipeline down with it - every mod in the
    state stops seeing messages, not just this one. That is worth a pcall on a
    path that runs per chat line.
]]
local function guard(self, name, fn, inert)
    local ok, result = pcall(fn)
    if ok then return result end
    self.log(('akacross.source: %s %s failed: %s'):format(self.label, name, tostring(result)))
    return inert
end

function Set:feedMessage(color, text)
    local impl = self.active
    if not impl or type(impl.feedMessage) ~= 'function' then return nil end
    return guard(self, 'feedMessage', function() return impl.feedMessage(color, text) end, nil)
end

function Set:feedTextDraw(id, data)
    local impl = self.active
    if not impl or type(impl.feedTextDraw) ~= 'function' then return nil end
    return guard(self, 'feedTextDraw', function() return impl.feedTextDraw(id, data) end, nil)
end

--[[
    From sampev.onSendCommand. A source needs this when the SERVER's state can
    be changed by the user typing the same command it uses - Paraiso's wanted
    panel was a toggle, so a hand-typed command flipped it and the source's idea
    of whether the panel is up goes stale.
]]
function Set:feedCommand(command)
    local impl = self.active
    if not impl or type(impl.feedCommand) ~= 'function' then return nil end
    return guard(self, 'feedCommand', function() return impl.feedCommand(command) end, nil)
end

function Set:tick(now)
    local impl = self.active
    if not impl or type(impl.tick) ~= 'function' then return end
    guard(self, 'tick', function() return impl.tick(now) end, nil)
end

--[[
    call(name, ...) - anything else a source may or may not implement.

    Deliberately open rather than a fixed list: `armRefresh` matters to a
    command source and is meaningless to a textdraw one, and a caller should be
    able to ask without first knowing which is live. A source that does not
    implement it simply does nothing, which is the correct answer.
]]
function Set:call(name, ...)
    local impl = self.active
    if not impl or type(impl[name]) ~= 'function' then return nil end
    -- n, not #args: a caller passing an explicit nil would otherwise have the
    -- argument list truncated at it
    local n, args = select('#', ...), {...}
    return guard(self, name, function() return impl[name](unpack(args, 1, n)) end, nil)
end

return M
