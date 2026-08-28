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

local M = { _VERSION = '0.1.0' }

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

return M
