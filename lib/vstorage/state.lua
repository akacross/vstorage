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

local M = { _VERSION = '0.1.2' }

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

local gkeys = require('game.keys')

-- The keys that mean a human is at the keyboard: movement, entering a vehicle,
-- sprint, fire, crouch, look-behind, walk and jump.
local AFK_KEYS = {
    gkeys.player.GOLEFT_GORIGHT,
    gkeys.player.GOFORWARD_GOBACK,
    gkeys.player.ENTERVEHICLE,
    gkeys.player.SPRINT,
    gkeys.player.FIREWEAPON,
    gkeys.player.CROUCH,
    gkeys.player.LOOKBEHIND,
    gkeys.player.WALK,
    gkeys.player.JUMP
}

-- autobind's values, kept identical so both copies flip AFK on the same tick.
local AFK_TIMER   = 90.0  -- inactive this long -> AFK
local AFK_TIMEOUT = 5.0   -- min gap between activity resets
local PAUSE_TIMER = 2.5

local clock = os.clock

local state = {
    spectating     = false,
    focused        = true,
    afk            = false,
    pausedLength   = 0,
    afkLast        = 0,
    afkSentTime    = 0,
    pauseLast      = 0,
    started        = false,
}

-- ---------------------------------------------------------------- queries
function M.spectating()     return state.spectating end
function M.focused()        return state.focused end
function M.afk()            return state.afk end


function M.feedSpectating(on) state.spectating = on and true or false end

-- From onWindowMessage, for WM_SETFOCUS (7) and WM_KILLFOCUS (8). Regaining
-- focus records how long we were away and counts as activity.
function M.feedFocus(focused)
    local now = clock()
    if focused then
        state.pausedLength = now - state.pauseLast
        state.pauseLast = now
        state.focused = true
        if state.afk or (now - state.afkLast >= AFK_TIMER) then
            state.afkLast, state.afkSentTime = now, now
            state.afk = false
        end
    else
        state.focused = false
        state.pauseLast = now
    end
end

-- -------------------------------------------------------------------- tick
-- tickActivity(): the AFK poll, once per frame. Pass the timer and you are AFK;
-- any activity resets it (no more often than AFK_TIMEOUT). The first call only
-- seeds the timers (else a mid-session load is AFK on its first frame).
function M.tickActivity()
    local now = clock()

    if not state.started then
        state.started = true
        state.afkLast, state.afkSentTime = now, now
        state.pauseLast = now
        state.afk = false
        return
    end

    if now - state.afkLast >= AFK_TIMER then
        state.afkLast = now
        state.afk = true
        return
    end

    -- Rate-limit the activity reset; everything below is a "still here" signal.
    if now - state.afkSentTime <= AFK_TIMEOUT then return end

    local function active()
        state.afk = false
        state.afkLast, state.afkSentTime = now, now
    end

    if sampIsChatInputActive() then active() return end

    local ped = PLAYER_PED
    if isCharInAnyCar(ped) then
        local veh = storeCarCharIsInNoSave(ped)
        if getCarSpeed(veh) > 1.0 then active() return end
    end

    local h = PLAYER_HANDLE
    for _, key in ipairs(AFK_KEYS) do
        if isButtonPressed(h, key) then active() return end
    end
end


-- AFK and focus gate only automatic login commands; manual storage controls work
-- regardless, interior streaming included.
function M.loginActive()
    return state.spectating or (not state.afk and state.focused)
end

return M
