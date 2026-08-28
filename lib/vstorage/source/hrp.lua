--[[
    vstorage.source.hrp - the vehicle storage dialog on Horizon Roleplay.

    A SOURCE owns exactly one thing: how this client LEARNS what is in storage
    and what just happened to it. Everything downstream - the store, the
    lookup rules, the request/response machine, the overlay, the settings
    panel - is server-agnostic already and does not change with which source is
    live. Same seam wanted uses (akacross.source, docs/WANTED_SOURCES.md).

    WHAT HORIZON DOES

      The dialog     `/vst` opens a style-2 (list) dialog titled
                     "Vehicle storage", one row per owned vehicle:

                         Vehicle: Sultan | Status: Stored | Location: Idlewood

                     Rows are NOT numbered by the server. They are numbered on
                     the way out by renumber(), because /v takes a slot number
                     and a user reading the third row has to be able to type 3.

      The chat       eight lines report a change that has already happened, and
                     they arrive faster than a dialog can be fetched. Watching
                     them is what keeps the overlay live between fetches.

    CAPTURED VERBATIM FROM autobind. The patterns, their replacement text and
    the "Los Santos International" shortening are moved, not rewritten, so the
    behaviour is meant to be identical and lib/vstorage/test/vstorage_test.lua
    exists to say so. The one deliberate change is attribution: autobind wrote
    every status onto the last requested slot; here a line that names a vehicle
    resolves by that name, and the last slot is only the fallback. See
    storage.resolve() for why that mattered.
]]

local M = {
    _VERSION = '0.1.0',
    id       = 'hrp',
    label    = 'Horizon Roleplay (/vst dialog)',
    -- opening storage puts a chat line on the wire
    sends    = true,
    command  = '/vst',
    --[[
        The corner padlock in the storage window. Server-specific, and it is
        the reason that button is data rather than a literal: a source with no
        lockCommand simply does not get the button, instead of drawing one that
        sends a command the server does not have.
    ]]
    lockCommand = '/pvlock',
    -- What a character gets, as the header reports it. Cosmetic - nothing is
    -- refused on these numbers, they only fill in "[1/4]" and "Slots
    -- available: 13".
    capacity = 20,
    spawnCap = 4,
}

--[[
    Injected facts and effects. Defaults are the inert ones, so a source that
    was never set up writes nothing and reports nothing.

    `mark` and `lastIndex` are the whole interface the chat handlers need:
    what happened, to which vehicle if the line said, and which slot was last
    asked for if it did not.
]]
local deps = {
    mark      = function() return false end,  -- storage.mark(status, name, fallback)
    lastIndex = function() return -1 end,     -- driver.lastIndex()
    log       = print,
}

--[[
    `table.unpack` is 5.2. It exists in game only because MoonLoader builds
    LuaJIT with LUAJIT_ENABLE_LUA52COMPAT, but it is nil on a stock LuaJIT 2.1,
    which is what the host tests run on. Resolved once so the module does not
    depend on how the interpreter it landed in was compiled.
]]
local unpack = table.unpack or unpack

--[[
    The three chat colours these handlers reply in, in the ARGB form
    onServerMessage wants - and built the way autobind builds them, because a
    replaced line has to look like the line it replaced.

    ALPHA IS NOT DECORATION HERE. SA-MP renders a chat colour with its alpha,
    and autobind sets 170 on the greys and whites it echoes and 255 on the
    rest. Hardcoding 0xFFFFFF instead would print these seven lines noticeably
    brighter than every other server line around them.
]]
local colorsM = require('akacross.colors')
local CLR = {}
do
    local palette = colorsM.list()
    for name, alpha in pairs({WHITE = 170, GREY = 170, GRAD1 = 255}) do
        local c = colorsM.convertColor(palette[name], false, true, false)
        CLR[name] = colorsM.joinARGB(c.r, c.g, c.b, alpha, false)
    end
end

function M.setup(opts)
    for key in pairs(deps) do
        if opts and opts[key] then deps[key] = opts[key] end
    end
    return M
end

-- ---------------------------------------------------------------------------
-- The dialog
-- ---------------------------------------------------------------------------
--[[
    STYLE 2 IS PART OF THE MATCH, not decoration. Horizon shows several dialogs
    whose titles contain the words "Vehicle storage" - the confirmation prompts
    for selling and for renaming among them - and those are style 0 message
    boxes. Answering one of those with a list selection is how you sell a car
    you meant to spawn.
]]
local TITLE = 'Vehicle storage'
local STYLE_LIST = 2

function M.matchDialog(d)
    return d ~= nil
        and type(d.title) == 'string'
        and d.title:find(TITLE, 1, true) ~= nil
        and d.style == STYLE_LIST
end

--[[
    Strip SA-MP colour embeds. The dialog text arrives with {RRGGBB} runs in
    it, and the location field is the one that carries them, so a pattern that
    did not strip first would put "{FFFFFF}Idlewood" in the overlay.

    Local rather than akacross.functions' removeHexBrackets: that module
    setfenv's its definitions into a globals table the entry has to install,
    and a parser that only works after a UI helper has been loaded is a parser
    that cannot be tested on its own.
]]
local function stripColors(text)
    return (text:gsub('{%x%x%x%x%x%x}', ''))
end

--[[
    The row. Three fields, pipe-separated, with the location running to the end
    of the line because it contains spaces and commas.

    `(.-)` on the first two and `(.+)` on the last is deliberate: non-greedy up
    to each pipe, then greedy to the end. A greedy first capture would swallow
    the pipes.
]]
local ROW = 'Vehicle:%s*(.-)%s*|%s*Status:%s*(.-)%s*|%s*Location:%s*(.+)'

--[[
    Long location names overflow the overlay's Location column, and this is the
    only one that does on Horizon. autobind shortened it inline in the parser
    and so does this - it is display text either way, and shortening at parse
    time means the shortened form is what gets persisted and what the settings
    preview shows.
]]
local SHORTEN = {
    {'^Los Santos International', 'LS International'},
}

--[[
    parse(text) -> entries

    THE ID IS THE LINE NUMBER, COUNTED FROM ZERO - not a count of the rows that
    happened to match.

    That distinction is the whole correctness of this function. For a style-2
    dialog SA-MP splits `text` on newlines and every line is a selectable item,
    indexed from zero; `listitem` in the response is that index. So the id has
    to be the LINE, because the line is the only thing the server can be told
    about.

    The first version counted matches instead, which is the same number right
    up until the dialog contains one line that is not a vehicle. Neither server
    sends a header today, so nothing was visibly wrong - but with one, parse()
    would call the first vehicle id 0 while renumber() (which numbers every
    line, as SA-MP does) called it 2, and a click on it would have selected the
    HEADER. Two descriptions of one numbering, drifting the moment the input
    changed shape.

    Both functions are line-based now, so they cannot disagree. The visible
    consequence is that ids are no longer necessarily contiguous, which
    everything downstream already handles: lookups are by id, absorb() matches
    on id AND model together, and the panel prints `id + 1`.

    Lines that do not match the row pattern are still skipped as ENTRIES - a
    header is not a vehicle and must not appear in the table - they just no
    longer shift the numbering of the vehicles after them.
]]
function M.parse(text)
    local entries = {}
    if type(text) ~= 'string' then return entries end

    local line0 = -1
    for line in text:gmatch('[^\n]+') do
        line0 = line0 + 1
        local vehicle, status, location = stripColors(line):match(ROW)
        if vehicle and status and location then
            for _, rule in ipairs(SHORTEN) do
                location = location:gsub(rule[1], rule[2])
            end
            entries[#entries + 1] = {
                id = line0,
                vehicle = vehicle,
                status = status,
                location = location,
            }
        end
    end
    return entries
end

--[[
    renumber(text) -> text

    Prefix every line with its 1-based slot, for the dialog the USER opened.

    EVERY line, not just the ones that parsed - SA-MP indexes list items by
    line, so skipping a header here would put every number one off for the rest
    of the dialog, which is the worst possible outcome for a control whose
    entire job is telling you which number to type.

    Line N here is `id = N - 1` in parse() above, which is the same line. The
    two are deliberately the same rule stated once each; the test asserts they
    agree on a dialog that has a non-vehicle line in it.
]]
function M.renumber(text)
    if type(text) ~= 'string' then return text end
    local out, n = {}, 0
    for line in text:gmatch('[^\n]+') do
        n = n + 1
        out[n] = ('%d: %s'):format(n, line)
    end
    return table.concat(out, '\n') .. '\n'
end

-- ---------------------------------------------------------------------------
-- Chat
-- ---------------------------------------------------------------------------
--[[
    The eight lines that report a storage change, sliced out of autobind's
    109-row messageHandlersHRP by name.

        return false        hide this line
        return {clr, text}  replace it
        return nil          leave it alone

    Every one of these REPLACES rather than suppresses, and the replacement is
    the server's own sentence with a "* " in front - which is autobind's
    behaviour carried over exactly. It reads as a roleplay action line and it
    proves the mod saw the event, which is the only in-game signal that the
    overlay is tracking rather than stale.

    Matched by pattern alone and not by colour. Colour is the first thing to
    rot when a server retunes its palette, and the same reasoning is written
    out at length in akacross.rp.
]]
local function mark(status, vehName)
    if not deps.mark(status, vehName, deps.lastIndex()) then
        -- Not an error the user should see: an untracked vehicle is the normal
        -- state before the first fetch, and the next one repairs it.
        deps.log(('vstorage: could not attribute "%s"%s to a slot'):format(
            status, vehName and (' for ' .. vehName) or ''))
    end
end

local handlers = {
    {
        name = 'Vehicle Stored',
        pattern = 'You have stored your (.-)%. The vehicle has been despawned%.',
        action = function(vehName)
            mark('Stored', vehName)
            return {CLR.WHITE, ('* You have stored your %s. The vehicle has been despawned.'):format(vehName)}
        end
    },
    {
        name = 'Vehicle Spawned',
        pattern = 'You have taken your (.-) out of storage%. The vehicle has been spawned at the last parking location%.',
        action = function(vehName)
            mark('Spawned', vehName)
            return {CLR.WHITE, ('* You have taken your %s out of storage. The vehicle has been spawned at the last parking location.'):format(vehName)}
        end
    },
    {
        name = 'Vehicle Respawned',
        pattern = 'Your (.-) has been sent to the location at which you last parked it%.$',
        action = function(vehName)
            mark('Spawned', vehName)
            return {CLR.GRAD1, ('* Your %s has been sent to the location at which you last parked it.'):format(vehName)}
        end
    },
    --[[
        The four below name NO vehicle. They can only be attributed to the slot
        that was last asked for, which is what driver.lastIndex() is; see the
        note there. On a fallback of -1 nothing is written and the next fetch
        repairs the row - deliberately, because writing "Damaged" onto an
        arbitrary row is worse than writing nothing.
    ]]
    {
        name = 'Vehicle Occupied',
        pattern = 'You can not store this vehicle as someone is currently occupying it%.$',
        action = function()
            mark('Occupied', nil)
            return {CLR.GREY, '* You cannot store this vehicle as someone is currently occupying it.'}
        end
    },
    {
        name = 'Vehicle Damaged',
        pattern = 'This vehicle is too damaged to be stored%.$',
        action = function()
            mark('Damaged', nil)
            return {CLR.GREY, '* This vehicle is too damaged to be stored.'}
        end
    },
    {
        name = 'Vehicle Disabled',
        pattern = "^You can't spawn a disabled vehicle%. It is disabled due to your Donator level %(vehicle restrictions%)%.$",
        action = function()
            mark('Disabled', nil)
            return {CLR.WHITE, "* You can't spawn a disabled vehicle. It is disabled due to your Donator level (vehicle restrictions)."}
        end
    },
    {
        name = 'Vehicle Impounded',
        pattern = "^You can't spawn an impounded vehicle%. If you wish to reclaim it, do so at the DMV in Dillimore%.$",
        action = function()
            mark('Impounded', nil)
            return {CLR.WHITE, "* You can't spawn an impounded vehicle. If you wish to reclaim it, do so at the DMV in Dillimore."}
        end
    },
}

--[[
    feedMessage(color, text) -> nil | false | {clr, text}

    First match wins and the scan stops. Eight rows does not need the
    colour-keyed index autobind builds for its 109.

    A handler that throws is contained rather than propagated: this runs inside
    samp.events' onServerMessage, and an error there takes the whole chat
    pipeline down for every feature in the state, not just this one.
]]
function M.feedMessage(color, text)
    if type(text) ~= 'string' then return nil end
    for _, handler in ipairs(handlers) do
        local captures = {text:match(handler.pattern)}
        if captures[1] ~= nil then
            local ok, result = pcall(handler.action, unpack(captures))
            if not ok then
                deps.log(('vstorage: handler %s failed: %s'):format(handler.name, tostring(result)))
                return nil
            end
            return result
        end
    end
    return nil
end

--- Test seam: the handler table, so a test can assert on names and patterns
--- without reaching into an upvalue.
M.handlers = handlers

return M
