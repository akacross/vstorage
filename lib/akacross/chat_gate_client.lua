-- SPDX-License-Identifier: GPL-3.0-or-later
--[[
    akacross.chat_gate_client - a mod's handle on the chat gate.

    Instead of `return false` (or a rewritten table) from onServerMessage:

        local gate = require('akacross.chat_gate_client').new()
        -- main loop: gate:pump()
        function sampev.onServerMessage(color, text)
            -- whatever you would have returned: nil, false, or {clr, text}
            return gate:route(color, text, handle(color, text))
        end

    hide/replace answer false whenever the gate cannot take the line, and the
    caller then does what it always did. So a missing, crashed or misplaced
    gate costs exactly the old behaviour, never a line shown that was hidden.

    hide/replace never CONNECT: import() inside a dispatch would load the gate
    mid-line. pump() connects, from the main loop. Script order does not
    matter: the gate settles a line in samp.dll's handler, after every script
    has had it (akacross.chat_hook), and refuses marks when it is not hooked.
]]
local M = {_VERSION = '0.2.0'}
M.HOST = 'akacross.chat_gate'

function M.new(env)
    env = env or {}
    local find = env.find or function() return script.find(M.HOST) end
    local clock = env.clock or os.clock
    local connect = env.connect or function()
        return import(getWorkingDirectory() .. '\\lib\\akacross\\chat_gate.lua')
    end
    -- The gate's load counter (see chat_gate.lua). nil when it cannot be read.
    local currentEpoch = env.epoch or function()
        if type(isSampfuncsGlobalVarDefined) ~= 'function'
            or not isSampfuncsGlobalVarDefined('akacross_chat_gate_epoch') then return nil end
        local ok, value = getSampfuncsGlobalVar('akacross_chat_gate_epoch')
        return ok and value or nil
    end

    local api, hostId, hostEpoch, retry, tried = nil, nil, nil, 0, nil
    local client = {}

    --[[
        A reloaded gate keeps its script id, so the id alone cannot show that
        `api` now reaches the dead copy (marks there are never settled: lines
        then show that should be hidden). The load counter can. A gate too old
        to report one is trusted by id, as before.
    ]]
    local function live()
        if not api then return false end
        local host = find()
        if host and host.id == hostId
            and (hostEpoch == nil or currentEpoch() == hostEpoch) then return true end
        api, hostId, hostEpoch = nil, nil, nil -- reloaded or gone: pump() reconnects
        return false
    end

    local function identity(host)
        return host and (tostring(host.id) .. ':' .. tostring(currentEpoch())) or nil
    end

    --- Connect or reconnect. Call from the main loop, never from an event.
    function client:pump()
        if live() then return true end
        local host = find()
        -- A gate that merely moved (reloaded) is reconnected at once; anything
        -- else waits out the retry, so a failing import cannot spin.
        local moved = host ~= nil and identity(host) ~= tried
        if not moved and clock() < retry then return false end
        retry = clock() + 2
        local ok, found = pcall(connect)
        host = find()
        tried = identity(host)
        if ok and found and host then -- import's proxy: truthy, type unpromised
            local okEpoch, epoch = pcall(function() return found.epoch() end)
            api, hostId = found, host.id
            hostEpoch = okEpoch and type(epoch) == 'number' and epoch or nil
            return true
        end
        return false
    end

    local function call(name, ...)
        if not live() then return false end
        local ok, result = pcall(function(...) return api[name](...) end, ...)
        if not ok then api, hostId, hostEpoch = nil, nil, nil; return false end
        return result == true
    end

    --- Hide this line from the client only. False: hide it yourself.
    function client:hide(color, text) return call('hide', color, text) end

    --- Show the client this instead; others see the original. False: rewrite it yourself.
    function client:replace(color, text, newColor, newText)
        return call('replace', color, text, newColor, newText)
    end

    --[[
        route(color, text, result) -> what onServerMessage should return.

        `result` is what the mod would have returned: nil, false (hide) or
        {clr, text} (rewrite). The gate takes it when it can, and the line
        then goes on untouched (nil); otherwise `result` comes back as is.
            return gate:route(color, text, handle(color, text))
    ]]
    function client:route(color, text, result)
        if result == false then
            if self:hide(color, text) then return nil end
        elseif type(result) == 'table' and type(result[1]) == 'number' and type(result[2]) == 'string' then
            if self:replace(color, text, result[1], result[2]) then return nil end
        end
        return result
    end

    function client:connected() return live() end

    return client
end

return M
