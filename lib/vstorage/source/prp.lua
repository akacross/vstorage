--[[
    vstorage.source.prp - the vehicle storage dialog on Paraiso Roleplay.

    THE SURPRISE HERE IS HOW LITTLE DIFFERS. Paraiso answers the same command
    with the same kind of dialog and, row for row, the same text:

        [ML] onShowDialog: id=20523, style=2,
             title=Vehicle storage (1/12), button1=(De)spawn, button2=Cancel
             Vehicle: Clover | Status: Spawned | Location: Idlewood

    Byte-identical to Horizon's row format. So the parse and the renumbering are
    the SAME FUNCTIONS, required from the hrp source rather than copied - two
    copies of a parser is two places for a server tweak to be half-applied, and
    the half that is missed is the one that silently drops a vehicle.

    Compare wanted, where the two servers could not have been further apart
    (a chat listing against a textdraw panel). The seam is worth having either
    way: it is what makes "the same" expressible without asserting it.

    WHAT DOES DIFFER, and it is all in this file:

      The title    carries counts - "(1/12)" is SPAWNED over OWNED. Both are
                   redundant with the rows, so nothing reads them; see below.
      The limits   are not stated anywhere. Horizon's source declares 20 slots
                   and 4 out at once because those are that server's published
                   rules; nothing on Paraiso has said either, so this declares
                   neither and the window reports what it can count.
      The chat     wording has not been captured. See the note on feedMessage.
      The lock     command has not been confirmed, so there is no padlock in
                   the window here - a button that sends a command the server
                   does not have is worse than no button.
]]

local M = {
    _VERSION = '0.1.0',
    id       = 'prp',
    label    = 'Paraiso Roleplay (/vst dialog)',
    sends    = true,
    command  = '/vst',
    --[[
        DELIBERATELY ABSENT: capacity and spawnCap.

        The title's "(1/12)" is spawned-over-owned, not used-over-capacity - so
        it says nothing about a ceiling, and both of its numbers are already
        derivable from the rows. Declaring Horizon's 20 and 4 here would be a
        guess presented to the user as a fact ("Slots available: 8"), which is
        the kind of wrong someone acts on. nil is the honest answer and the
        header adapts to it.
    ]]
    capacity = nil,
    spawnCap = nil,
    -- No lockCommand: Horizon's /pvlock has not been confirmed here.
}

--[[
    The parser and the renumberer, SHARED with Horizon rather than duplicated.

    Both are pure functions of the dialog text with no server state behind
    them, and the text is the same text. If Paraiso ever changes its row
    format this file grows its own `parse`; until then, one implementation
    means one place to fix.
]]
local hrp = require('vstorage.source.hrp')

M.parse    = hrp.parse
M.renumber = hrp.renumber

--[[
    Injected, same contract as hrp's, so the entry wires both identically. Kept
    even though feedMessage does nothing yet: the moment the chat wording is
    captured, the handlers land here and the wiring is already right.
]]
local deps = {
    mark      = function() return false end,
    lastIndex = function() return -1 end,
    log       = print,
}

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
    The title carries a count, so this cannot be an equality test - and it is
    not a prefix test either, because the words could be preceded by a server
    tag. Plain substring, exactly as Horizon's.

    STYLE 2 IS PART OF THE MATCH for the same reason it is there: the sell and
    rename confirmations carry the same words and are message boxes, and
    answering one of those with a list selection is how a car gets sold.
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
    counts(title) -> spawned, owned

    The pair in the title, as the server states them. NOTHING IN THE MOD READS
    THIS, and that is a deliberate note rather than dead code waiting to be
    deleted: both numbers are already derivable from the rows the same dialog
    carries, so consuming them would be a second source of truth for a fact
    that cannot disagree.

    It is here because it is the one thing about this dialog that is genuinely
    Paraiso's, and because the next person to look at "(1/12)" should find the
    answer written down rather than have to work it out again. If a future
    Paraiso dialog ever paginates - and "1 of 12" is what pagination looks
    like - this is where that discovery starts.
]]
function M.counts(title)
    if type(title) ~= 'string' then return nil end
    local spawned, owned = title:match('%((%d+)%s*/%s*(%d+)%)')
    if not spawned then return nil end
    return tonumber(spawned), tonumber(owned)
end

-- ---------------------------------------------------------------------------
-- Chat
-- ---------------------------------------------------------------------------
--[[
    NOT IMPLEMENTED, AND THAT IS A STATE, NOT AN OVERSIGHT.

    Horizon's eight lines ("You have stored your X. The vehicle has been
    despawned.") are that server's wording. Paraiso's has not been captured,
    and inheriting Horizon's would fail in the worse of the two possible ways:
    silently. A pattern that never matches produces no error and no log line -
    it just means the window quietly stops tracking, and the user finds out by
    trusting a stale status.

    That is the same call akacross.rp makes for the Lawless profile, written
    out at length there: detection without patterns, rather than patterns
    borrowed from a server that happens to be nearby.

    WHAT THIS COSTS, precisely: on Paraiso a status is one dialog stale rather
    than live. It is not unbounded, because driver.handleDialog absorbs the
    parse from EVERY storage dialog including the one opened to spawn - so any
    /v refreshes every row. The window is behind, never wrong for long, and
    never confidently wrong.

    TO FINISH THIS: capture the lines Paraiso prints when a vehicle is stored,
    taken out, respawned, occupied, too damaged, disabled and impounded, then
    copy hrp's handler table and edit the patterns. Nothing else has to change.
]]
function M.feedMessage(color, text)
    return nil
end

return M
