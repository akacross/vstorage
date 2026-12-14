--[[
    vstorage.state - when the window shows itself: while you type, so the slot
    numbers are on screen to read off. Per frame (a chat box opening is
    visible in half a second).

      ChatOpen  the box is open at all. Broad - the window is up whenever you
                are typing anything.
      ChatText  the box is open AND what is in it starts with /v. Narrow - it
                appears exactly when you are about to need it.

    Both on is ChatOpen. Neither returns nil - "no opinion" - so a window the
    user opened by hand is not closed next frame. Natives are injected.
]]

local M = { _VERSION = '0.2.0' }

local deps = {
    chatActive = function() return false end,  -- sampIsChatInputActive
    chatText   = function() return '' end,     -- sampGetChatInputText
}

function M.setup(opts)
    for key in pairs(deps) do
        if opts and opts[key] then deps[key] = opts[key] end
    end
    return M
end

-- The prefixes that count as "about to use storage", matched case-insensitively
-- at the START of the typed text (not anywhere: an OOC line containing "/v").
-- Every alias begins with "/v".
local PREFIXES = {'/v'}

-- shouldShow(chatOpen, chatText) -> true | false | nil; nil leaves the window as
-- it is.
function M.shouldShow(chatOpen, chatText)
    if not chatOpen and not chatText then return nil end
    if not deps.chatActive() then return false end
    if chatOpen then return true end

    local typed = deps.chatText()
    if type(typed) ~= 'string' then return false end
    typed = typed:lower()
    for _, prefix in ipairs(PREFIXES) do
        if typed:sub(1, #prefix) == prefix then return true end
    end
    return false
end

--- Test seam.
function M.reset()
    deps.chatActive = function() return false end
    deps.chatText = function() return '' end
    return M
end

local playerM = require('akacross.player')   -- the AFK timer

local PAUSE_TIMER = 2.5

local clock = os.clock

local state = {
    spectating     = false,
    focused        = true,
    pausedLength   = 0,
    pauseLast      = 0,
    started        = false,
}

-- ---------------------------------------------------------------- queries
function M.spectating()     return state.spectating end
function M.focused()        return state.focused end
function M.afk()            return playerM.isAfk() end


function M.feedSpectating(on) state.spectating = on and true or false end

-- From onWindowMessage, for WM_SETFOCUS (7) and WM_KILLFOCUS (8). Regaining
-- focus records how long we were away and counts as activity.
function M.feedFocus(focused)
    local now = clock()
    if focused then
        state.pausedLength = now - state.pauseLast
        state.pauseLast = now
        state.focused = true
        playerM.markActive()
    else
        state.focused = false
        state.pauseLast = now
    end
end

-- -------------------------------------------------------------------- tick
-- tickActivity(): once per frame. The AFK timer is akacross.player's; the first
-- call also starts the pause clock.
function M.tickActivity()
    if not state.started then
        state.started = true
        state.pauseLast = clock()
    end
    playerM.afkTick()
end


-- AFK and focus gate only automatic login commands; manual storage controls work
-- regardless, interior streaming included.
function M.loginActive()
    return state.spectating or (not playerM.isAfk() and state.focused)
end

return M
