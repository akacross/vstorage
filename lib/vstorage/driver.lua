--[[
    vstorage.driver - the request/response state machine around the storage
    dialog.

    THE SHAPE OF THE FEATURE, and the reason it needs a state machine at all:
    the server has exactly one way to tell this client what is in storage, and
    it is a dialog. There is no query - to READ the list you must OPEN the
    menu, and to SPAWN a car you must open the menu and pick a row. So every
    interesting action starts with the same chat line and is distinguished only
    by what this client intends to do when the dialog comes back.

    Three intents, and they are mutually exclusive:

        POPULATING  we only wanted the text. Answer with the cancel button so
                    the menu closes, absorb the parse, show nothing.
        SPAWNING    we want row N. Answer with the select button and the row,
                    show nothing.
        (neither)   the user typed the command themselves. Renumber the rows so
                    the slot numbers on screen match the ones /v takes, and
                    hand it back to be displayed.

    ONE-SHOT, ALWAYS. Each intent clears itself the moment the dialog it was
    waiting for arrives. A flag that stayed set would silently eat the NEXT
    storage dialog the user opened by hand, which is the failure autobind's
    version was already careful about and this keeps.

    WHAT IS SERVER-SPECIFIC HERE: nothing. Matching the dialog, parsing its
    rows and renumbering them are the source's job (lib/vstorage/source/*),
    because that is the part that differs between servers. The
    intents, the response codes and the ordering are the same everywhere.

    THE RESPONSE CODES ARE NOT ARBITRARY. sampSendDialogResponse(id, button,
    listitem, input): button 1 is the left/select button and 0 is the right/
    cancel one. listitem -1 and input "" are SA-MP's "nothing selected, no
    text" defaults - passing nil there crashes the raknet Int16 and #input
    writes (see SF.lua), which is why they are spelled out rather than omitted.
]]

local M = { _VERSION = '0.1.2' }  -- 0.1.2: comments only - Paraiso dropped

--[[
    Injected, so the machine can be driven without a game. The defaults are the
    inert ones: nothing is owned, nothing sends, so a driver that was never set
    up cannot put a response on the wire.
]]
local deps = {
    owns     = function() return false end,  -- akacross.dialog ownership
    send     = function() end,               -- sampSendChat
    respond  = function() end,               -- sampSendDialogResponse
    notify   = function() end,               -- a line to the user
    log      = print,
}

--[[
    The live intent. Deliberately plain Lua booleans and not the cdata
    autobind used (`vehicles.populating[0]`): nothing persists these, nothing
    draws them, and cdata here only existed because they lived in a config
    table that did not need them.

      populating   a fetch is in flight
      spawning     a spawn is in flight, for slot `index`
      index        the SERVER slot (0-based) the spawn is for, or -1
      fetched      a dialog has been parsed at least once this session, so the
                   overlay knows the difference between "empty storage" and
                   "never asked"
      lastIndex    the slot of the most recent spawn request, kept AFTER the
                   intent is consumed - see below

    `lastIndex` outliving the intent is not sloppiness, it is what makes the
    server's replies attributable. Four of the lines this mod watches name no
    vehicle at all ("This vehicle is too damaged to be stored."), so the only
    thing that can say WHICH row they are about is the row we just asked for.
    autobind relied on the same fact by simply never clearing its currentIndex;
    the difference here is that the live intent is cleared on consume - so a
    stale index can no longer cause a stale dialog to be answered - while the
    attribution hint survives, which is all those handlers ever wanted from it.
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

--- The slot of the most recent spawn request, whether or not it is still in
--- flight. This is the fallback the chat handlers attribute a nameless line
--- to; see the note on `lastIndex` above.
function M.lastIndex() return intent.lastIndex end

--[[
    Clear every intent. Called when a dialog that was NOT ours arrives, when
    the player disconnects, and whenever an intent is consumed - so a fetch
    that never got its dialog cannot eat the next one the user opens.
]]
function M.clearIntent()
    intent.populating = false
    intent.spawning = false
    intent.index = -1
end

--- Forget that anything was ever fetched. Part of a reset, not of a refetch:
--- refetching leaves the flag alone because the old list is still on screen.
function M.forget()
    intent.fetched = false
    intent.lastIndex = -1
    M.clearIntent()
end

-- ---------------------------------------------------------------------------
-- Requests
-- ---------------------------------------------------------------------------
--[[
    requestList(command) -> bool

    Open the menu purely to read it. The dialog handler will cancel out of it,
    so from the user's side this is a chat line and nothing else.

    Refused while another intent is live. Two /vst in flight means two dialogs
    and two responses, and the second response lands against whatever menu the
    first one left open - the exact failure akacross.dialog exists to prevent
    ACROSS scripts, arriving here from a single one.
]]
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

--[[
    requestSpawn(command, id) -> bool

    Open the menu in order to pick row `id` (0-based, the server's own
    numbering). Same exclusion as above.
]]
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

    The return value goes straight back to samp.events:

        false   hide this dialog from the game
        table   show it, with these fields
        nil     not ours; leave it alone

    ORDER IS LOAD-BEARING. The parse runs FIRST, before either intent is
    consumed, because a spawn request is also a free look at the current list
    and throwing that away would mean the overlay only ever updates on an
    explicit fetch. autobind did the same, gated on its initialFetch flag; here
    the gate is gone because absorb() merges rather than replaces, so a second
    parse costs nothing and keeps locations fresh.

    NON-OWNERS RETURN nil AND DO NOTHING. Not false - suppressing the dialog
    would hide it from the owner's user as well, and this state has no way to
    know the owner even ran. akacross.dialog already applies this rule at
    dispatch, so this check is the belt to its braces: handleDialog is also
    reachable from the tests and from a future caller that is not the registry.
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

    -- Button 1 = select, with the row. Cleared BEFORE the response so a
    -- respond() that throws cannot leave the intent armed for the next dialog.
    if intent.spawning and intent.index >= 0 then
        local index = intent.index
        M.clearIntent()
        deps.respond(d.id, 1, index, "")
        return false
    end

    --[[
        The user opened this themselves. Renumber so what is on screen agrees
        with what /v takes: the rows arrive unnumbered, the overlay counts from
        1, and a user reading "3rd row" and typing /v 3 has to get the third
        row. A source with no renumber() leaves the text exactly as sent.
    ]]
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
