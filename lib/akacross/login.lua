-- SPDX-License-Identifier: GPL-3.0-or-later
--[[
    akacross.login - login command phases derived from the server stream.

    The welcome line is identity, not readiness. Sending /stats there raced
    interior streaming; retrying it every two seconds raced storage and wanted
    as well. Every state now observes the same welcome, spawn, object and
    dialog events. Only the rp.stats owner sends, but everyone learns from the
    org reply. No timestamps leave this Lua state and no claim carries data.

    A silent storage dialog can be suppressed before the native dialog flag
    ever turns on. feedDialog therefore supplements polling. In its absence,
    wanted reserves the predicted storage slot plus its entire reply timeout.
    That reservation is an estimate, not evidence that another state sent:
    private guards (disabled settings, a busy driver) cannot be observed here.

    All entry points contain errors, including injected natives and callbacks.
    Requiring this module never calls a native or installs an event handler.
]]
local M = {_VERSION = '0.1.0'}
local C = {
    SETTLE_AFTER_SPAWN = 2.0, -- Outdoors: allow a loading textdraw to arrive after spawn.
    SETTLE_AFTER_OBJECTS_LOADED = 1.5, -- Let streaming finish after the loaded announcement.
    MIN_GAP = 3.0, -- Space login commands and wait after dialogs close.
    STATS_REPLY_TIMEOUT = 8.0, -- Wait for the org line before retrying or giving up.
    STATS_MAX_ATTEMPTS = 2, -- One initial request and at most one unanswered retry.
    VST_AFTER_STATS = 3.0, -- Leave room after the stats reply before reading storage.
    VST_FALLBACK_AFTER_READY = 12.0, -- Permit storage when no org line parses.
    VST_REPLY_TIMEOUT = 8.0, -- Reserve time for storage's one-shot dialog response.
    WANTED_FLOOR_AFTER_READY = 20.0, -- Wanted is the last automatic login command.
    WANTED_AFTER_VST = 3.0, -- Leave room after storage completes or times out.
    LOGIN_DELAY_MIN = 10.0, -- Lower bound of the wanted login-delay setting.
    LOGIN_DELAY_MAX = 60.0, -- Upper bound of the wanted login-delay setting.
}
M.constants = C
local td = require('akacross.textdraw')
local opts, s = {}, {}
local function now() return (opts.clock or os.clock)() end
local function native(key, name)
    local fn = opts[key] or _G[name]
    if type(fn) ~= 'function' then return nil end
    return fn()
end
local function log(level, message, ...)
    if type(opts.log) == 'table' and type(opts.log[level]) == 'function' then
        pcall(opts.log[level], message, ...)
    elseif type(opts.log) == 'function' then
        pcall(opts.log, level, message:format(...))
    end
end
local function notify(event)
    if opts.onStats then pcall(opts.onStats, event) end
end
local function copy(t)
    local out = {}
    for k, v in pairs(t) do out[k] = type(v) == 'table' and copy(v) or v end
    return out
end
function M.setup(injected)
    for k, v in pairs(injected or {}) do opts[k] = v end
    return M
end
function M.reset()
    s = {sentAt = {}, doneAt = {}, attempts = 0, pending = false, loading = false}
    notify('reset')
    return M
end
function M.state() return copy(s) end
function M.feedRp(key)
    if key == 'welcome' then
        M.reset()
        s.welcomeAt, s.pending = now(), true
        log('debug', 'login: welcome seen')
        notify('welcome')
    elseif key == 'org' then
        s.identityAt = now()
        M.markDone('stats')
    end
end
function M.feedTextDraw(text)
    if type(text) ~= 'string' then return end
    local plain = td.strip(text)
    if plain:find('Objects loading', 1, true) then
        s.loading, s.loadSeen, s.loadingSince, s.loadedAt = true, true, now(), nil
    elseif plain:find('Objects loaded', 1, true) then
        s.loading, s.loadSeen, s.loadedAt = false, true, now()
    end
end
function M.loadingObjects()
    return s.loading or (s.loadedAt ~= nil and now() - s.loadedAt < C.SETTLE_AFTER_OBJECTS_LOADED)
end
function M.worldReady()
    if native('gamestate', 'sampGetGamestate') ~= 3
        or not native('spawned', 'sampIsLocalPlayerSpawned')
        or not s.welcomeAt or not s.spawnedAt or M.loadingObjects() then return false end
    return (s.loadSeen and s.loadedAt ~= nil)
        or (not s.loadSeen and now() - s.spawnedAt >= C.SETTLE_AFTER_SPAWN)
end
function M.readyAt() return s.readyAt end
-- Incoming dialogs may be answered and hidden within this very RPC. Remember
-- the event until the next poll, which observes either open or already closed.
function M.feedDialog() s.dialogOpen = true end
function M.dialogClosed()
    s.dialogOpen, s.dialogClosedAt = false, now()
end
local function commonReady()
    return M.worldReady() and s.readyAt ~= nil
        and native('dialogActive', 'sampIsDialogActive') == false and not s.dialogOpen
        and (not s.dialogClosedAt or now() - s.dialogClosedAt >= C.MIN_GAP)
        and (not opts.rp or not opts.rp.muted())
        and (not opts.allowed or opts.allowed())
end
local function storageDueAt()
    if not s.readyAt or not s.statsSlotAt then return nil end
    local earliest = s.doneAt.stats and (s.doneAt.stats + C.VST_AFTER_STATS)
        or (s.statsSlotAt + C.VST_FALLBACK_AFTER_READY)
    return math.max(earliest, (s.statsRetrySlotAt or s.statsSlotAt) + C.MIN_GAP)
end

function M.tick()
    local connected = native('gamestate', 'sampGetGamestate') == 3
    if not connected then
        if s.connected or s.welcomeAt then M.reset() end
        return
    end
    s.connected = true
    local spawned = native('spawned', 'sampIsLocalPlayerSpawned') and true or false
    if spawned and not s.spawned then s.spawnedAt = now() end
    s.spawned = spawned
    local dialog = native('dialogActive', 'sampIsDialogActive')
    if dialog == nil then return end -- unavailable natives fail closed
    if s.dialogOpen and not dialog then s.dialogClosedAt = now() end
    s.dialogOpen = dialog
    if not s.readyAt and M.worldReady() then
        s.readyAt = now()
        log('debug', 'login: world ready')
    end
    --[[
        Reserve slots in EVERY state, including non-owners. A long mute or an
        open dialog must move the storage reservation; otherwise both storage
        and wanted become overdue and fire together on the first usable frame.
        These are predictions from public/player facts, never sent timestamps
        copied from another script. Private feature guards remain unknowable.
    ]]
    if commonReady() then
        s.availableSince = s.availableSince or now()
        if not s.statsSlotAt then s.statsSlotAt = now() end
        if not s.doneAt.stats and not s.statsRetrySlotAt
            and now() - s.statsSlotAt >= C.STATS_REPLY_TIMEOUT then
            s.statsRetrySlotAt = math.max(s.statsSlotAt + C.STATS_REPLY_TIMEOUT, s.availableSince)
        end
        if not s.vstorageSlotAt and now() >= storageDueAt() then
            s.vstorageSlotAt = math.max(storageDueAt(), s.availableSince)
        end
    else
        s.availableSince = nil
    end
    if s.sentAt.vstorage and not s.doneAt.vstorage
        and now() - s.sentAt.vstorage >= C.VST_REPLY_TIMEOUT then
        M.markDone('vstorage')
    end
    if s.manualStatsAt and now() - s.manualStatsAt >= C.STATS_REPLY_TIMEOUT then
        s.manualStatsAt = nil
        notify('timeout')
    end
    if s.statsInFlight and now() - s.statsInFlight >= C.STATS_REPLY_TIMEOUT then
        s.statsInFlight = nil
        log('debug', 'login: stats timed out (attempt %d)', s.attempts)
        notify('timeout')
        if s.pending and s.attempts >= C.STATS_MAX_ATTEMPTS then
            s.pending, s.gaveUp = false, true
            log('warn', 'login: gave up on /stats after %d attempts', s.attempts)
        end
    end
end
function M.due(step)
    if not commonReady() then return false end
    if native('dialogActive', 'sampIsDialogActive') ~= false then return false end
    local t = now()
    if s.dialogOpen or (s.dialogClosedAt and t - s.dialogClosedAt < C.MIN_GAP)
        or (s.lastLoginSendAt and t - s.lastLoginSendAt < C.MIN_GAP) then return false end
    if step == 'stats' then
        return s.pending and not s.doneAt.stats and not M.statsInFlight()
            and s.attempts < C.STATS_MAX_ATTEMPTS
            and (not s.sentAt.stats or t - s.sentAt.stats >= C.STATS_REPLY_TIMEOUT)
    elseif step == 'vstorage' then
        return not s.sentAt.vstorage and not s.doneAt.vstorage
            and s.vstorageSlotAt ~= nil and t >= storageDueAt()
    elseif step == 'wanted' then
        if s.doneAt.wanted or not s.vstorageSlotAt then return false end
        local delay = opts.wantedDelay and opts.wantedDelay() or C.WANTED_FLOOR_AFTER_READY
        delay = math.max(C.LOGIN_DELAY_MIN, math.min(C.LOGIN_DELAY_MAX, tonumber(delay) or C.WANTED_FLOOR_AFTER_READY))
        local storageEnd = s.doneAt.vstorage
            or ((s.sentAt.vstorage or s.vstorageSlotAt) + C.VST_REPLY_TIMEOUT)
        return t >= math.max(s.readyAt + delay, storageEnd + C.WANTED_AFTER_VST)
    end
    return false
end
function M.markSent(step)
    if step ~= 'stats' and step ~= 'vstorage' and step ~= 'wanted' then return false end
    local t = now()
    s.sentAt[step], s.lastLoginSendAt = t, t
    if step == 'stats' then
        s.attempts, s.statsInFlight = s.attempts + 1, t
        log('debug', 'login: stats sent (attempt %d)', s.attempts)
        notify('sent')
    else
        log('debug', 'login: %s sent', step)
    end
    return true
end
function M.markDone(step)
    if step ~= 'stats' and step ~= 'vstorage' and step ~= 'wanted' then return false end
    if not s.doneAt[step] then s.doneAt[step] = now() end
    if step == 'stats' then
        s.pending, s.statsInFlight, s.manualStatsAt = false, nil, nil
        log('debug', 'login: stats answered')
        notify('answered')
    end
    return true
end
function M.statsInFlight()
    return s.statsInFlight ~= nil and now() - s.statsInFlight < C.STATS_REPLY_TIMEOUT
end
function M.sendingStats() return s.sendingStats == true end
function M.automaticStats() return s.automaticStats == true end
function M.blockStats() if s.sendingStats then s.statsBlocked = true end end
-- User requests before the automatic send satisfy the pending request too.
-- They are observed, never delayed by the login schedule or retried for them.
function M.manualStatsSent()
    s.pending, s.manualStatsAt = false, now()
    notify('manual')
end
--[[
    Shared actuator, also used by /ab detectmode. sampSendChat often returns
    nil even on success; the local onSendCommand guard explicitly calls
    blockStats() when rejecting it. Counts and rp.statsRequested follow the
    send, never a blocked attempt. A caller can also return false from send.
]]
function M.sendStats(manual)
    if M.statsInFlight() or (s.manualStatsAt and now() - s.manualStatsAt < C.STATS_REPLY_TIMEOUT) then
        return false
    end
    if opts.rp and opts.rp.muted() then return false end
    if not manual and opts.allowed and not opts.allowed() then return false end
    if not manual and (not opts.rp or not opts.rp.ownsStats() or not M.due('stats')) then return false end
    local send = opts.send or _G.sampSendChat
    if type(send) ~= 'function' then return false end
    s.sendingStats, s.automaticStats, s.statsBlocked = true, not manual, false
    local ok, result = pcall(send, opts.rp and opts.rp.statsCommand() or '/stats')
    s.sendingStats, s.automaticStats = false, false
    if not ok or result == false or s.statsBlocked then return false end
    if manual then M.manualStatsSent() else M.markSent('stats') end
    if opts.rp then opts.rp.statsRequested() end
    return true
end
function M.tickStats() return M.sendStats(false) end

M.reset()
-- Keep faults inside hooks. Even test injectables can fail; no partial native
-- read should authorize a command, so failures return nil (a closed guard).
for name, fn in pairs(M) do
    if type(fn) == 'function' then
        M[name] = function(...)
            local ok, result = pcall(fn, ...)
            if ok then return result end
            log('debug', 'login: %s failed: %s', name, tostring(result))
            return nil
        end
    end
end
return M
