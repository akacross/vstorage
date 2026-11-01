--[[
    vstorage.source.hrp - the vehicle storage dialog on Horizon Roleplay: how
    this client learns what is stored and what just happened to it
    (akacross.source; docs/WANTED_SOURCES.md).

      The dialog     `/vst` opens a style-2 (list) dialog titled
                     "Vehicle storage", one row per owned vehicle:

                         Vehicle: Sultan | Status: Stored | Location: Idlewood

                     Rows are not numbered by the server; renumber() numbers
                     them for display, so the third row is /v 3.

      The chat       eight lines report a change that has already happened,
                     faster than a dialog can be fetched; watching them keeps
                     the overlay live between fetches.

    A line naming a vehicle resolves by that name; the last requested slot is
    only the fallback (storage.resolve()).
]]

local M = {
    _VERSION = '0.1.1',
    id       = 'hrp',
    label    = 'Horizon Roleplay (/vst dialog)',
    -- opening storage puts a chat line on the wire
    sends    = true,
    command  = '/vst',
    -- The storage window's padlock: a source without lockCommand gets no button.
    lockCommand = '/pvlock',
    -- What a character gets, for the header only ("[1/4]", "Slots available: 13").
    capacity = 20,
    spawnCap = 4,
}

-- Injected facts and effects (inert defaults). `mark` and `lastIndex` are all
-- the chat handlers need: what happened, to which vehicle when the line says,
-- else the slot last asked for.
local deps = {
    mark      = function() return false end,  -- storage.mark(status, name, fallback)
    lastIndex = function() return -1 end,     -- driver.lastIndex()
    log       = print,
}

-- table.unpack exists in game through LUAJIT_ENABLE_LUA52COMPAT; the host tests'
-- stock LuaJIT lacks it.
local unpack = table.unpack or unpack

-- The reply colours, as ARGB with alpha (170 on the echoed greys and whites, 255
-- on the rest), so a replaced line matches the lines around it.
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
-- Style 2 is part of the match: the sell and rename confirmations are style-0
-- dialogs with the same words in their titles, and a list selection sent to one
-- sells a car.
local TITLE = 'Vehicle storage'
local STYLE_LIST = 2

function M.matchDialog(d)
    return d ~= nil
        and type(d.title) == 'string'
        and d.title:find(TITLE, 1, true) ~= nil
        and d.style == STYLE_LIST
end

-- Strip SA-MP colour embeds (the location field carries them). Local, so the
-- parser is testable without akacross.functions' installed globals.
local function stripColors(text)
    return (text:gsub('{%x%x%x%x%x%x}', ''))
end

-- The row: three pipe-separated fields, the location to the end of the line.
-- `(.-)` up to each pipe, `(.+)` to the end (a greedy first capture would eat
-- the pipes).
local ROW = 'Vehicle:%s*(.-)%s*|%s*Status:%s*(.-)%s*|%s*Location:%s*(.+)'

-- Long location names overflow the Location column; shortened at parse time, so
-- the short form is what is stored and previewed.
local SHORTEN = {
    {'^Los Santos International', 'LS International'},
}

--[[
    parse(text) -> entries. The id is the LINE number from zero (SA-MP's
    list-item index, what the response names), not a count of matching rows:
    a non-vehicle line is skipped as an entry but still counts, exactly as
    renumber() counts it. Ids need not be contiguous; everything downstream
    looks up by id.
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

-- renumber(text) -> text: every line prefixed with its 1-based slot, matched or
-- not (SA-MP indexes list items by line). Line N is parse()'s id N - 1; the test
-- checks they agree on a dialog with a non-vehicle line.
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
    The eight lines that report a storage change:

        return false        hide this line
        return {clr, text}  replace it
        return nil          leave it alone

    Each is replaced by the server's sentence with a "* " in front (proof in
    game that the overlay is tracking). Matched by pattern, not colour.
]]
local function mark(status, vehName)
    if not deps.mark(status, vehName, deps.lastIndex()) then
        -- Normal before the first fetch; the next one repairs it.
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
    -- These four name no vehicle: attributed to driver.lastIndex(). With -1
    -- nothing is written; the next fetch repairs the row.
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

-- feedMessage(color, text) -> nil | false | {clr, text}: first match wins. A
-- throwing handler is contained (an error in onServerMessage stops chat for
-- every feature in the state).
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

--- Test seam: the handler table.
M.handlers = handlers

return M
