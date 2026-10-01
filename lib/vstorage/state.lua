--[[
    vstorage.state - when the window shows itself.

    ONE RULE, and it is the reason this is a module rather than four lines in
    the entry: the storage window is not primarily something you open, it is
    something that APPEARS while you are typing. You press T, start typing /v,
    and the slot numbers are already on screen to read the number off. autobind
    ran this from a 500 ms poller in features.lua; it runs per frame here,
    because half a second is visible when the thing being tracked is a chat box
    opening.

    THE TWO TOGGLES ARE NOT REDUNDANT, and their names in autobind
    (`chatInput` / `chatInputText`) said nothing about which was which:

      ChatOpen  the box is open at all. Broad - the window is up whenever you
                are typing anything.
      ChatText  the box is open AND what is in it starts with /v. Narrow - it
                appears exactly when you are about to need it.

    Either alone works. Both on is ChatOpen, since it subsumes the other.
    Neither means the window is manual, and the command toggles it.

    WHAT IT MUST NOT DO IS FIGHT THE USER. With both toggles off this returns
    nil - "no opinion" - rather than false, so a window the user opened by hand
    is not slammed shut on the next frame. That distinction is the whole
    difference between a helpful window and one that cannot be opened.

    Natives are injected, so the rule can be tested without a game.
]]

local M = { _VERSION = '0.1.1' }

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

--[[
    The command prefixes that count as "about to use storage". Matched
    case-insensitively against the START of the typed text, which is what
    autobind's `find("/[vV]")` meant to do - though what it actually did was
    search anywhere in the line, so typing an OOC message containing "/v"
    popped the window open mid-sentence.

    Order matters only in that the longest useful prefix is just "/v": every
    alias this mod registers begins with it.
]]
local PREFIXES = {'/v'}

--[[
    shouldShow(chatOpen, chatText) -> true | false | nil

    nil means "no opinion, leave the window as it is". See the note above -
    returning false there is what would make a hand-opened window impossible to
    keep open.
]]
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

-- Same nine autobind polls (features.lua). Movement, entering a vehicle,
-- sprint, fire, crouch, look-behind, walk and jump: anything that means a
-- human is at the keyboard rather than the game merely being in the
-- foreground.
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

--[[
    From onWindowMessage, for WM_SETFOCUS (msg 7) and WM_KILLFOCUS (msg 8).

    Regaining focus does two things at once, exactly as autobind's handler
    does: it records how long we were away (so the entry can decide the wanted
    list is stale enough to drop) and it counts as activity, so alt-tabbing
    back is not still AFK.
]]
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
--[[
    tick() - the AFK poll, run once per frame from the entry's main loop.

    Structure follows autobind's createAFKCheck: pass the timer and you are
    AFK; do anything at all and the timer resets, but no more often than
    AFK_TIMEOUT so the reset itself is cheap.

    The first call only seeds the timers. Without that, a script loaded
    mid-session starts with afkLast = 0 and os.clock() is already well past
    AFK_TIMER, so the player would be declared AFK on the very first frame and
    the refresher would never start.
]]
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


-- AFK and focus only gate automatic login commands; manual storage controls
-- retain their existing behavior, including while an interior is streaming.
function M.loginActive()
    return state.spectating or (not state.afk and state.focused)
end

return M
