--[[
    vstorage.driver - the request/response state machine around the storage
    dialog. The server's only answer is a dialog: reading the list means
    opening the menu, spawning means opening it and picking a row. So every
    action is the same chat line, told apart by what this client intends:

        POPULATING  we only wanted the text. Answer with the cancel button so
                    the menu closes, absorb the parse, show nothing.
        SPAWNING    we want row N. Answer with the select button and the row,
                    show nothing.
        (neither)   the user typed the command themselves. Renumber the rows so
                    the slot numbers on screen match the ones /v takes, and
                    hand it back to be displayed.

    Each intent clears itself when its dialog arrives (one left set would eat
    the next dialog the user opens). Matching, parsing and renumbering are the
    source's. sampSendDialogResponse(id, button, listitem, input): button 1
    selects, 0 cancels; listitem -1 and input "" are SA-MP's "nothing"
    defaults (nil crashes raknet's Int16 and #input writes, SF.lua).
]]

local M = { _VERSION = '0.1.3' }

-- Injected (a game-free machine); the inert defaults own nothing and send
-- nothing.
local deps = {
    owns     = function() return false end,  -- akacross.dialog ownership
    send     = function() end,               -- sampSendChat
    respond  = function() end,               -- sampSendDialogResponse
    notify   = function() end,               -- a line to the user
    log      = print,
}

--[[
    The live intent, plain Lua (nothing persists or draws it):

      populating   a fetch is in flight
      spawning     a spawn is in flight, for slot `index`
      index        the SERVER slot (0-based) the spawn is for, or -1
      fetched      a dialog has been parsed at least once this session, so the
                   overlay knows the difference between "empty storage" and
                   "never asked"
      lastIndex    the slot of the most recent spawn request, kept AFTER the
                   intent is consumed

    `lastIndex` outlives the intent: four server lines name no vehicle ("This
    vehicle is too damaged to be stored."), and only the slot just asked for
    can say which row they mean. The live intent itself clears on consume.
]]
local intent = {
    populating = false,
    spawning   = false,
    index      = -1,
    lastIndex  = -1,
    fetched    = false,
    requestId  = 0, -- distinguish a login read from a newer manual intent
}

--[[
    setup(opts)
        opts.owns()             may this state answer the storage dialog?
        opts.send(text)         sampSendChat
        opts.respond(id, button, listitem, input)   sampSendDialogResponse
        opts.notify(text)       user-facing chat line
        opts.log(msg)           diagnostics
]]
function M.setup(opts)
    for key in pairs(deps) do
        if opts and opts[key] then deps[key] = opts[key] end
    end
    return M
end

function M.state() return intent end
function M.fetched() return intent.fetched end
function M.busy() return intent.populating or intent.spawning end

--- The slot a spawn is waiting on right now, or -1.
function M.pendingIndex() return intent.index end

--- The slot of the most recent spawn request, in flight or not: where the chat
--- handlers attribute a nameless line (see `lastIndex`).
function M.lastIndex() return intent.lastIndex end

-- Clear every intent: when a dialog that is not ours arrives, on disconnect, and
-- on consume (an unanswered fetch must not eat the next dialog).
function M.clearIntent()
    intent.populating = false
    intent.spawning = false
    intent.index = -1
end

--- Forget that anything was fetched (a reset; a refetch keeps the flag).
function M.forget()
    intent.fetched = false
    intent.lastIndex = -1
    M.clearIntent()
end

-- ---------------------------------------------------------------------------
-- Requests
-- ---------------------------------------------------------------------------
-- requestList(command) -> bool: open the menu only to read it (the handler
-- cancels out of it). Refused while another intent is live: two dialogs in
-- flight would answer each other's menus.
function M.requestList(command)
    if M.busy() then return false end
    intent.requestId = intent.requestId + 1
    intent.populating = true
    intent.spawning = false
    intent.index = -1
    local ok, result = pcall(deps.send, command)
    if not ok or result == false then
        M.clearIntent()
        return false
    end
    return true
end

-- requestSpawn(command, id) -> bool: open the menu to pick row `id` (0-based,
-- the server's). Same exclusion.
function M.requestSpawn(command, id)
    if M.busy() then return false end
    if type(id) ~= 'number' or id < 0 then return false end
    intent.requestId = intent.requestId + 1
    intent.spawning = true
    intent.populating = false
    intent.index = id
    intent.lastIndex = id
    local ok, result = pcall(deps.send, command)
    if not ok or result == false then
        M.clearIntent()
        return false
    end
    return true
end

-- ---------------------------------------------------------------------------
-- The dialog
-- ---------------------------------------------------------------------------
--[[
    handleDialog(d, source, absorb) -> nil | false | {id, style, title, b1, b2, text}
    straight back to samp.events:

        false   hide this dialog from the game
        table   show it, with these fields
        nil     not ours; leave it alone

    The parse runs FIRST, before an intent is consumed: a spawn is also a free
    look at the list (absorb() merges, so it costs nothing). Non-owners
    return nil and do nothing (akacross.dialog already gates dispatch; this
    covers other callers and the tests).
]]
function M.handleDialog(d, source, absorb)
    if not source or type(source.matchDialog) ~= 'function' then return nil end
    if not source.matchDialog(d) then return nil end
    if not deps.owns() then return nil end

    if type(source.parse) == 'function' and type(absorb) == 'function' then
        local ok, entries = pcall(source.parse, d.text)
        if ok and entries then
            local okAbsorb, err = pcall(absorb, entries)
            if not okAbsorb then
                deps.log(('vstorage: absorbing the storage dialog failed: %s'):format(tostring(err)))
            else
                intent.fetched = true
            end
        elseif not ok then
            deps.log(('vstorage: parsing the storage dialog failed: %s'):format(tostring(entries)))
        end
    end

    -- Button 0 = cancel. We asked only to read; close the menu behind us.
    if intent.populating then
        M.clearIntent()
        deps.respond(d.id, 0, -1, "")
        return false
    end

    -- Select with the row; cleared before responding, so a throwing respond()
    -- cannot leave it armed.
    if intent.spawning and intent.index >= 0 then
        local index = intent.index
        M.clearIntent()
        deps.respond(d.id, 1, index, "")
        return false
    end

    -- The user opened it: renumbered so the screen agrees with /v (a source
    -- without renumber() leaves the text as sent).
    M.clearIntent()
    local text = d.text
    if type(source.renumber) == 'function' then
        local ok, decorated = pcall(source.renumber, d.text)
        if ok and type(decorated) == 'string' then text = decorated end
    end
    return {d.id, d.style, d.title, d.button1, d.button2, text}
end

--- Test seam.
function M.reset()
    deps.owns = function() return false end
    deps.send = function() end
    deps.respond = function() end
    deps.notify = function() end
    deps.log = print
    intent.populating, intent.spawning = false, false
    intent.index, intent.lastIndex, intent.fetched = -1, -1, false
    intent.requestId = 0
    return M
end

return M
