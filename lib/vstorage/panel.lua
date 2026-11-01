--[[
    vstorage.panel - the on-screen storage window: four columns, three corner
    buttons, and the status cell, a button that asks for that slot (what /v 3
    does). Its height is measured from the row count and lands on a whole
    row; text can be measured only in a live frame, so measure() runs from
    the OnFrame callback, never a sizer (at load there is no context or font
    atlas: an access violation in cimguidx9.dll, not a Lua error). Rows are
    banded and the header ruled off. The header string is cached (2 Hz):
    this draws every frame the chat box is open.
]]

local M = { _VERSION = '0.3.1' }

local imgui       = require('akacross.mimgui')
local scaleM      = require('akacross.scale')
local imgui_funcs = require('akacross.imgui_funcs')
local uiM         = require('akacross.ui')
local storageM    = require('vstorage.storage')

--[[
    The design grid in unscaled pixels (every draw scales through scaleM).
    Column x positions are where each cell STARTS, from the table body's left:

      id        two digits, up to slot 20
      status    the widest status word - "Impounded" - plus its frame padding
      vehicle   the longest model name a player can own
      location  whatever is left (a place name survives truncation best)
]]
local DESIGN = {
    window   = {w = 360},
    col      = {id = 0, status = 26, vehicle = 100, location = 210},
    -- The three corner buttons from the right edge; `gap` is the pitch.
    button   = {size = 16, gap = 22},
    padLeft  = 2,
    -- Between a fitted cell and the next column.
    colGap   = 8,
    -- Kept free on the right of the last column for the body's scrollbar.
    scrollbar = 14,
    -- Vertical space between table rows.
    rowSpacing = 3,
    -- The window sizes to its contents between these, in rows: one row (the
    -- empty-state line) up to where it scrolls (a dozen is a glance; twenty
    -- covers a third of the screen while driving).
    minRows = 1,
    maxRows = 12,
}

-- Scaled copies, rebuilt when the UI factor changes; vectors made once and
-- mutated.
local S = {
    buttonSize = imgui.ImVec2(0, 0),
    rowPadding = imgui.ImVec2(5, 1),
    rowSpacing = imgui.ImVec2(0, 0),
    col        = {},
    colGap     = 0,
    scrollbar  = 0,
    padLeft    = 0,
    buttonGap  = 0,
}

-- Scratch for the row banding and the button placement.
local bandMin, bandMax = imgui.ImVec2(0, 0), imgui.ImVec2(0, 0)
local cursorAt = imgui.ImVec2(0, 0)
local rowSpacingVec = imgui.ImVec2(0, 0)

--[[
    What the last render cost, in pixels, read back by measure() (one
    description of the layout: the code that draws it):

      pad     the window padding in force
      chrome  title bar + rule + column headers + rule
      rowH    one table row, including its spacing

    Nil until the first frame has drawn.
]]
local observed = {pad = nil, chrome = nil, rowH = nil}

function M.buildScaledConstants()
    S.buttonSize.x = scaleM.f(DESIGN.button.size)
    S.buttonSize.y = scaleM.f(DESIGN.button.size)
    for key, value in pairs(DESIGN.col) do S.col[key] = scaleM.f(value) end
    S.colGap     = scaleM.f(DESIGN.colGap)
    S.scrollbar  = scaleM.f(DESIGN.scrollbar)
    S.padLeft    = scaleM.f(DESIGN.padLeft)
    S.buttonGap  = scaleM.f(DESIGN.button.gap)
    S.rowSpacing.y = scaleM.f(DESIGN.rowSpacing)
    return M
end

-- designSize() -> w, h. The width is the grid; the height a starting guess (the
-- registry wants a size before any frame; zero would flash).
function M.designSize()
    return DESIGN.window.w, 140
end

-- ---------------------------------------------------------------------------
-- Injected
-- ---------------------------------------------------------------------------
--[[
    Everything the panel does that is not drawing; no-op defaults, so an
    unwired panel draws and ignores clicks.

      spawn(id)     ask for a slot (driver.requestSpawn)
      lock()        the server's vehicle lock/unlock command
      toggleEnter() enter or exit the nearest vehicle
      colorOf(s)    ImVec4 for a status word
      dragging      the window's dragging cdata bool, for the pin
      smallFont()   the face the corner icons draw in, or nil for none

    `smallFont` is a FUNCTION: an atlas rebuild (commitUIScale) destroys every
    ImFont, and PushFont on a stale one is a use-after-free in cimguidx9.dll.
]]
local deps = {
    spawn       = function() end,
    lock        = function() end,
    toggleEnter = function() end,
    colorOf     = function() return nil end,
    dragging    = nil,
    smallFont   = function() return nil end,
}

local DEP_KEYS = {'spawn', 'lock', 'toggleEnter', 'colorOf', 'dragging', 'smallFont'}

function M.setup(opts)
    for _, key in ipairs(DEP_KEYS) do
        if opts and opts[key] ~= nil then deps[key] = opts[key] end
    end
    return M
end

-- The chrome colours (the frame around controls). The colours a user tunes
-- (background, border) belong to the window's style hook.
M.colors = {
    buttonBg     = imgui.ImVec4(0.20, 0.20, 0.23, 0.90),
    buttonHover  = imgui.ImVec4(0.32, 0.32, 0.37, 1.00),
    buttonActive = imgui.ImVec4(0.42, 0.42, 0.49, 1.00),
    pinOn        = imgui.ImVec4(0.35, 0.85, 0.40, 1.00),
    pinOff       = imgui.ImVec4(0.58, 0.60, 0.68, 1.00),
    ok           = imgui.ImVec4(0.72, 0.75, 0.83, 1.00),
    heading      = imgui.ImVec4(0.58, 0.60, 0.68, 1.00),
    title        = imgui.ImVec4(0.93, 0.94, 0.97, 1.00),
    text         = imgui.ImVec4(0.89, 0.90, 0.93, 1.00),
    location     = imgui.ImVec4(0.68, 0.70, 0.76, 1.00),
    slot         = imgui.ImVec4(0.53, 0.55, 0.62, 1.00),
    -- The banding behind every other row: nearly invisible, a rail for the eye
    -- that cannot fight the user's background.
    band         = imgui.ImVec4(1.00, 1.00, 1.00, 0.05),
    rule         = imgui.ImVec4(1.00, 1.00, 1.00, 0.14),
}

-- ---------------------------------------------------------------------------
-- Header text
-- ---------------------------------------------------------------------------
local titleCache = {stamp = -1, text = ''}
local TITLE_HZ = 0.5

--[[
    title() -> string, in four states:

      no character   we do not know whose storage this is yet
      nothing held   we know, and the list is empty - which is either an empty
                     garage or a fetch that has not happened
      limits known   the counts, against the server's own ceiling
      limits unknown what can be counted, and no ceiling claimed
]]
function M.title(label)
    local now = os.clock()
    if now - titleCache.stamp <= TITLE_HZ then return titleCache.text end
    titleCache.stamp = now

    label = label or 'Vehicle Storage'
    if not storageM.ready() then
        titleCache.text = label .. ' - identifying...'
        return titleCache.text
    end

    -- Built from what the server has said: both limits may be nil
    -- (storage.setLimits), and then only the counts derivable from the rows
    -- show - no invented ceiling.
    local out, held, capacity, spawnCap = storageM.counts()
    if held == 0 then
        titleCache.text = label .. ' - empty'
    elseif capacity and spawnCap then
        titleCache.text = ('%s    %d/%d out    %d free')
            :format(label, out, spawnCap, math.max(0, capacity - held))
    elseif spawnCap then
        titleCache.text = ('%s    %d/%d out    %d stored'):format(label, out, spawnCap, held)
    elseif capacity then
        titleCache.text = ('%s    %d out    %d free')
            :format(label, out, math.max(0, capacity - held))
    else
        titleCache.text = ('%s    %d of %d out'):format(label, out, held)
    end
    return titleCache.text
end

--- Drop the cached header (after a reset or a fetch changed the counts).
function M.invalidate() titleCache.stamp = -1 end

-- ---------------------------------------------------------------------------
-- Measurement
-- ---------------------------------------------------------------------------
-- measure(size): the window's height from what it holds. INSIDE a live frame
-- (the OnFrame callback, right before windows:render()), never from a sizer.
-- Width is the sizer's (fixed columns). Mutates the registry's vector.
function M.measure(size, rowCount)
    if not size then return end

    local rows = rowCount or #storageM.list()
    if rows == 0 then rows = 1 end   -- the empty-state sentence occupies one
    rows = math.max(DESIGN.minRows, math.min(DESIGN.maxRows, rows))

    -- From what render() recorded drawing (chrome and row cost), not rebuilt
    -- from style constants (a second description of the layout was wrong
    -- twice). The first frame falls back to the estimate below.
    local want
    if observed.chrome and observed.rowH then
        want = observed.pad * 2 + observed.chrome + rows * observed.rowH
    else
        local style = imgui.GetStyle()
        local line  = imgui.GetTextLineHeightWithSpacing()
        want = style.WindowPadding.y * 2
            + math.max(line, S.buttonSize.y + style.ItemSpacing.y)
            + (style.ItemSpacing.y * 2 + 1)
            + line
            + (style.ItemSpacing.y * 2 + 1)
            + rows * (imgui.GetTextLineHeight() + S.rowPadding.y * 2 + S.rowSpacing.y)
    end

    -- Eased (a window that jumps a row while you type distracts), snapped under
    -- a pixel so it settles.
    local delta = want - size.y
    if math.abs(delta) < 1.0 then
        size.y = want
    else
        size.y = size.y + delta * 0.35
    end
end

-- heightFor(rowCount) -> pixels: where measure() converges, without the easing
-- (the settings preview is drawn at a fixed size). Same live-frame rule.
local heightProbe = imgui.ImVec2(0, 0)

function M.heightFor(rowCount)
    local probe = heightProbe
    probe.y = 0
    -- measure() run to its snap: one definition of the height.
    for _ = 1, 40 do
        local before = probe.y
        M.measure(probe, rowCount)
        if probe.y == before then break end
    end
    return probe.y
end

-- ---------------------------------------------------------------------------
-- Draw
-- ---------------------------------------------------------------------------
--- A rule across the content width in the panel's colour (the theme's separator
--- is tuned for an opaque menu).
local function rule()
    imgui.PushStyleColor(imgui.Col.Separator, M.colors.rule)
    imgui.Separator()
    imgui.PopStyleColor()
end

-- fitText(text, maxWidth) -> text, truncated by measured width (a proportional
-- face). Fixed columns mean an overlong cell overprints its neighbour. Plain
-- ".." (a non-ASCII ellipsis may be missing: '?').
local ELLIPSIS = '..'

local function fitText(text, maxWidth)
    if type(text) ~= 'string' or text == '' or maxWidth <= 0 then return text or '' end
    if imgui_funcs.calcTextSize(text).x <= maxWidth then return text end

    local budget = maxWidth - imgui_funcs.calcTextSize(ELLIPSIS).x
    if budget <= 0 then return ELLIPSIS end

    -- Linear from the end: a cell is a few characters over, once per visible row.
    for n = #text - 1, 1, -1 do
        local candidate = text:sub(1, n)
        if imgui_funcs.calcTextSize(candidate).x <= budget then
            return candidate .. ELLIPSIS
        end
    end
    return ELLIPSIS
end

--- Text in a colour, without TextColoredRGB's tag scan (plain data).
local function cell(text, color)
    imgui.PushStyleColor(imgui.Col.Text, color)
    -- igText is printf, and the cells are server-supplied: an argument.
    imgui.Text('%s', text)
    imgui.PopStyleColor()
end

--- One corner button at a window position; icons degrade to a letter without
--- the glyph file (akacross.ui).
local function cornerButton(x, y, icon, fallback, textColor, tooltip, onClick, idTag)
    cursorAt.x, cursorAt.y = x, y
    imgui.SetCursorPos(cursorAt)
    -- Resolved now (see smallFont); PushFont(nil) faults.
    local face = deps.smallFont()
    if face then imgui.PushFont(face) end
    local glyph = uiM.icon(icon)
    if glyph == '' then glyph = fallback end
    local clicked = imgui_funcs.CustomButton(
        glyph .. '##vst_' .. icon .. (idTag or ''),
        M.colors.buttonBg, M.colors.buttonHover, M.colors.buttonActive,
        textColor, S.buttonSize)
    if face then imgui.PopFont() end
    if tooltip and imgui.IsItemHovered() then imgui_funcs.CustomTooltip(tooltip) end
    if clicked and onClick then onClick() end
end

-- The sample rows, one per status colour: the settings preview when nothing is
-- stored, and the live window while placed (opts.sample).
M.SAMPLE_ROWS = {
    {id = 0, vehicle = 'Sultan',          status = 'Spawned',   location = 'Idlewood'},
    {id = 1, vehicle = 'Hotring Racer B', status = 'Stored',    location = 'Marina'},
    {id = 2, vehicle = 'Sandking',        status = 'Impounded', location = 'Verdant Meadows'},
}

--[[
    render(opts) - the whole window body, drawn even for an empty list (the
    headers say "nothing here").

    opts.label       the header's name
    opts.lockLabel   tooltip for the lock button, or nil to leave it out
    opts.canSpawn    false while a request is already in flight, so a second
                     click cannot queue a second dialog
    opts.rows        draw these instead of the live list (the settings preview)
    opts.inert       draw the controls but swallow every click and tooltip (the
                     settings preview is the real window; its padlock must not
                     send /pvlock)
    opts.sample      the live window being placed with nothing real to show:
                     SAMPLE_ROWS, each row's click and tooltip swallowed (a
                     sample row must never send /v), "- sample" in the header;
                     the corner buttons stay live
]]
function M.render(opts)
    opts = opts or {}

    local style   = imgui.GetStyle()
    local avail   = imgui.GetContentRegionAvail()
    local originX = imgui.GetCursorPosX()
    local originY = imgui.GetCursorPosY()

    -- ------------------------------------------------------------- title bar
    -- Buttons laid out from the content area's right edge (they follow the
    -- WindowPadding); a list, since the lock button is conditional.
    local buttons = {}
    if deps.dragging then buttons[#buttons + 1] = 'pin' end
    if opts.lockLabel then buttons[#buttons + 1] = 'lock' end
    buttons[#buttons + 1] = 'enter'

    local strip = #buttons * S.buttonGap
    local right = originX + avail.x
    -- Raised by half the button/text height difference: optically level.
    local buttonY = originY - math.max(0, (S.buttonSize.y - imgui.GetTextLineHeight()) / 2)

    for i, kind in ipairs(buttons) do
        local x = right - strip + (i - 1) * S.buttonGap
        if kind == 'pin' then
            -- `dragging` true means the window MOVES, so the pin is open.
            local pinned = not deps.dragging[0]
            cornerButton(x, buttonY, 'MAP_PIN', '+',
                pinned and M.colors.pinOff or M.colors.pinOn,
                not opts.inert and (pinned and 'Click to edit the layout: move this window, scroll to resize it.'
                    or 'Click to finish editing the layout.') or nil,
                not opts.inert and function()
                    deps.dragging[0] = not deps.dragging[0]
                    imgui_funcs.resetCurrentWindowDragging()
                end or nil, opts.idTag)
        elseif kind == 'lock' then
            cornerButton(x, buttonY, 'LOCK', 'L', M.colors.ok,
                not opts.inert and opts.lockLabel or nil,
                not opts.inert and deps.lock or nil, opts.idTag)
        else
            cornerButton(x, buttonY, 'CAR_SIDE', 'E', M.colors.ok,
                not opts.inert and 'Enter or exit the vehicle you are near.' or nil,
                not opts.inert and deps.toggleEnter or nil, opts.idTag)
        end
    end

    -- The title is centred in what the buttons leave, and fitted (it can grow by
    -- three counts).
    local usable = math.max(avail.x - strip, scaleM.f(60))
    local title  = fitText(opts.sample and ((opts.label or 'Vehicle Storage') .. ' - sample')
        or M.title(opts.label), usable)
    cursorAt.x = originX + math.max(0, (usable - imgui_funcs.calcTextSize(title).x) / 2)
    cursorAt.y = originY
    imgui.SetCursorPos(cursorAt)
    cell(title, M.colors.title)

    -- Below the taller of the title and the buttons.
    imgui.SetCursorPosY(originY + math.max(imgui.GetTextLineHeightWithSpacing(),
        S.buttonSize.y + style.ItemSpacing.y))
    rule()

    -- --------------------------------------------------------- column headers
    local headX = originX + S.padLeft
    imgui.SetCursorPosX(headX + S.col.id)
    cell('ID', M.colors.heading)
    imgui.SameLine(headX + S.col.status);   cell('STATUS', M.colors.heading)
    imgui.SameLine(headX + S.col.vehicle);  cell('VEHICLE', M.colors.heading)
    imgui.SameLine(headX + S.col.location); cell('LOCATION', M.colors.heading)
    rule()

    -- ------------------------------------------------------------------ rows
    -- The chrome's cost is the distance the cursor travelled: recorded for
    -- measure() - but not from the preview (fixed size, the config's padding).
    if not opts.inert then
        observed.pad    = style.WindowPadding.y
        observed.chrome = imgui.GetCursorPosY() - originY
    end

    -- Fills what the measured height left.
    if imgui.BeginChild('##vstBody' .. (opts.idTag or ''),
                        imgui.GetContentRegionAvail(), false) then
        M.renderTable(opts)
    end
    imgui.EndChild()
end

--- The table alone, one row per vehicle, without the window chrome.
function M.renderTable(opts)
    opts = opts or {}

    -- The settings preview's rows, else what is stored.
    local list = opts.rows or (opts.sample and M.SAMPLE_ROWS) or storageM.list()
    local inertRows = opts.inert or opts.sample
    if #list == 0 then
        imgui.Spacing()
        imgui.PushStyleColor(imgui.Col.Text, M.colors.location)
        imgui.TextWrapped(storageM.ready()
            and 'Nothing stored, or storage has not been read yet.'
            or 'Waiting for your character name...')
        imgui.PopStyleColor()
        return
    end

    local originX = imgui.GetCursorPosX()
    local width   = imgui.GetContentRegionAvail().x
    -- A gutter only once the list overflows.
    local gutter  = (#list > DESIGN.maxRows) and S.scrollbar or 0

    rowSpacingVec.x = imgui.GetStyle().ItemSpacing.x
    rowSpacingVec.y = S.rowSpacing.y
    imgui.PushStyleVarVec2(imgui.StyleVar.ItemSpacing, rowSpacingVec)
    imgui.PushStyleVarVec2(imgui.StyleVar.FramePadding, S.rowPadding)

    local drawList  = imgui.GetWindowDrawList()
    local bandColor = imgui.ColorConvertFloat4ToU32(M.colors.band)
    -- Read inside the pushed FramePadding (outside it is the theme's, 6px taller).
    local rowH      = imgui.GetFrameHeight()
    if not opts.inert then observed.rowH = rowH + S.rowSpacing.y end

    -- ipairs: the slot numbers shown are what the player types into /v.
    for index, entry in ipairs(list) do
        -- The USER's slot: what /v takes, and what the renumbered dialog shows.
        local slot = (entry.id or (index - 1)) + 1

        -- The band goes down before the row's content.
        if index % 2 == 0 then
            local p = imgui.GetCursorScreenPos()
            bandMin.x, bandMin.y = p.x - S.padLeft, p.y
            bandMax.x, bandMax.y = p.x + width - gutter, p.y + rowH
            drawList:AddRectFilled(bandMin, bandMax, bandColor, 0, 0)
        end

        imgui.SetCursorPosX(originX + S.col.id)
        cell(tostring(slot), M.colors.slot)

        imgui.SameLine(originX + S.col.status)
        local status = entry.status or '?'
        local clicked = imgui_funcs.CustomButton(
            status .. '##vstRow' .. (opts.idTag or '') .. index,
            M.colors.buttonBg, M.colors.buttonHover, M.colors.buttonActive,
            deps.colorOf(status))
        if not inertRows and imgui.IsItemHovered() then
            imgui_funcs.CustomTooltip(('Slot %d - click to take out or store your %s.')
                :format(slot, entry.vehicle or 'vehicle'))
        end
        -- Refused while a request is in flight: a second dialog's response would
        -- land against the first one's menu.
        if clicked and not inertRows and opts.canSpawn ~= false then deps.spawn(entry.id) end

        imgui.SameLine(originX + S.col.vehicle)
        cell(fitText(entry.vehicle or '', S.col.location - S.col.vehicle - S.colGap),
             M.colors.text)

        imgui.SameLine(originX + S.col.location)
        cell(fitText(entry.location or '', width - S.col.location - gutter - S.colGap),
             M.colors.location)
    end

    imgui.PopStyleVar(2)
end

return M
