--[[
    akacross.dialog - one owner per dialog, across separate scripts.

    THE PROBLEM
    -----------
    Every Lua state gets its own onShowDialog for the same packet. Autobind
    drives three server dialogs today (vehicle storage, the Black Market locker
    and the faction locker) by sending a dialog response and suppressing the
    line. The moment `lockers` and `vstorage` are their own mods, both they and
    the autobind copy they were extracted from see the same dialog and both
    answer it.

    Two states answering one dialog is not a race that resolves itself - it is
    two responses on the wire. The server sees the second one as a fresh
    selection against whatever menu the first one opened, so the symptom is a
    wrong item bought or a menu walked two steps at once, and it only shows up
    when both scripts are loaded, which is exactly the state an extraction runs
    in on purpose.

    THE POLICY
    ----------
    Claim per LOGICAL dialog, not per event and not per id. Two mods that both
    know how to drive the Black Market both register 'locker.blackMarket', so
    claims resolves one owner and the other stays passive. The id alone is a bad
    key: it is server-assigned, it is reused for unrelated menus, and two mods
    would have to agree on it anyway - the logical name IS the agreement.

    Suppression stays honest. A non-owner returns nil, so it neither answers nor
    hides the dialog; if any state returns false the dialog is hidden for the
    game, which is what the owner wants and what a passive observer must not do.

    LOCAL DIALOG IDS ARE A SEPARATE HAZARD
    --------------------------------------
    A mod that shows its own dialog picks an id, and onSendDialogResponse routes
    purely by that id. Two mods picking the same number steal each other's
    responses, and nothing in claims can see it because no server dialog is
    involved. autobind currently uses 22122-22276, hand-picked. So the ranges
    are allocated here, in one place, and localId() derives from them.

    USAGE
    -----
        local dialog = require('akacross.dialog')
        dialog.setup{script = 'lockers'}

        dialog.register('locker.blackMarket', {
            match  = function(d) return d.title:find('Black Market') ~= nil end,
            handle = function(d) return lockers.drive(d) end,   -- false to hide
        })

        function sampev.onShowDialog(id, style, title, b1, b2, text)
            return dialog.dispatch(id, style, title, b1, b2, text)
        end
]]

local dialog = {}
dialog._VERSION = '0.1.1'
-- The default for this library's `log` option: the script's logger
-- (akacross.log, level read from each line's words), or print without it.
local DEFAULT_LOG do
    local ok, logM = pcall(require, 'akacross.log')
    DEFAULT_LOG = (ok and type(logM) == 'table' and logM.scope) and logM.scope('dialog').line or print
end

--[[
    Local dialog id allocation, 100 ids per mod. A mod shows its own dialogs
    with localId(n) and never a literal, so a new mod takes the next free block
    here instead of guessing a number that happens to be free today.

    autobind's block covers the ids it already ships (22122-22276) so its
    existing dialogs keep working unchanged.
]]
dialog.ID_BASES = {
    autobind = 22100,   -- 22100-22299 (two blocks: it was here first)
    driving  = 22300,
    fastmap  = 22400,
    reports  = 22500,
    leo      = 22600,
    lockers  = 22700,
    vstorage = 22800,
    camera   = 22900,
    hud      = 23000,
}

local CLAIM_PREFIX = 'dialog.'

local state = {
    script = nil,
    claims = nil,
    log = DEFAULT_LOG,
    idBase = nil,
    order = {},
    entries = {},
}

--[[
    setup(opts)

    opts.script  this script's name; also selects the local-id block
    opts.claims  an akacross.claims instance; soft-required when omitted.
                 Pass false to run unarbitrated (a mod alone owns everything).
    opts.idBase  override the local-id block (tests, or a mod not listed above)
]]
function dialog.setup(opts)
    opts = opts or {}
    state.script = opts.script or state.script
    state.log = opts.log or state.log
    state.idBase = opts.idBase or dialog.ID_BASES[state.script or ''] or state.idBase

    if opts.claims ~= nil then
        state.claims = opts.claims or nil
    elseif state.script then
        local ok, claims = pcall(require, 'akacross.claims')
        if ok and claims then
            state.claims = claims
            pcall(claims.setup, {script = state.script})
        end
    end
    return dialog
end

--[[
    localId(offset) -> id

    A stable id inside this mod's block. Without a registered block it falls
    back to the raw offset, which is what an unlisted mod would have picked
    anyway - but it says so, because that is how collisions start.
]]
function dialog.localId(offset)
    if not state.idBase then
        state.log(('akacross.dialog: no id block for %q; add one to ID_BASES')
            :format(tostring(state.script)))
        return offset
    end
    return state.idBase + offset
end

--[[
    register(name, spec) -> dialog

    spec.match    match(d) -> bool. d = {id, style, title, button1, button2, text}
    spec.handle   handle(d) -> value passed straight back to samp.events
                  (false hides the dialog). Only the OWNER's handle runs.
    spec.observe  true = run on every state regardless of ownership, and the
                  return value is discarded. For probes that only watch.
]]
function dialog.register(name, spec)
    assert(type(name) == 'string' and #name > 0, 'akacross.dialog: name required')
    assert(not state.entries[name], 'akacross.dialog: ' .. name .. ' already registered')
    assert(spec and type(spec.match) == 'function', 'akacross.dialog: ' .. name .. ' needs match')
    assert(spec.observe or type(spec.handle) == 'function',
        'akacross.dialog: ' .. name .. ' needs handle')

    state.order[#state.order + 1] = name
    state.entries[name] = spec

    -- An observer never answers, so it never contends.
    if not spec.observe and state.claims then
        pcall(state.claims.claim, CLAIM_PREFIX .. name)
    end
    return dialog
end

function dialog.names()
    local out = {}
    for i, n in ipairs(state.order) do out[i] = n end
    return out
end

--[[
    owns(name) -> bool

    Degrades to owned: a mod that cannot read the registry must still drive its
    own dialogs, and the alternative silently disables the only script running.
]]
function dialog.owns(name)
    local e = state.entries[name]
    if e and e.observe then return true end
    if not state.claims then return true end
    local ok, owns = pcall(state.claims.owns, CLAIM_PREFIX .. name)
    if not ok then return true end
    return owns and true or false
end

--[[
    dispatch(id, style, title, button1, button2, text) -> value or nil

    Runs every registration whose match passes, in registration order, until one
    returns a non-nil value - which is then this script's return value for the
    event. A handler that throws is logged and ends processing, matching what
    the entry's hand-written chain did.
]]
function dialog.dispatch(id, style, title, button1, button2, text)
    local d = {
        id = id, style = style, title = title or '',
        button1 = button1, button2 = button2, text = text or '',
    }

    for _, name in ipairs(state.order) do
        local e = state.entries[name]

        local okMatch, matched = pcall(e.match, d)
        if not okMatch then
            state.log(('akacross.dialog: %s match failed: %s'):format(name, tostring(matched)))
        elseif matched then
            if e.observe then
                local okObs, err = pcall(e.handle, d)
                if not okObs then
                    state.log(('akacross.dialog: %s observer failed: %s'):format(name, tostring(err)))
                end
            elseif dialog.owns(name) then
                local okRun, result = pcall(e.handle, d)
                if not okRun then
                    state.log(('akacross.dialog: %s handler failed: %s'):format(name, tostring(result)))
                    return nil
                end
                if result ~= nil then return result end
            end
            -- not owned: stay completely passive, so the owner's response is
            -- the only one on the wire and the dialog is not hidden by us
        end
    end
    return nil
end

--- Test seam.
function dialog.reset()
    state.order, state.entries = {}, {}
    return dialog
end

return dialog
