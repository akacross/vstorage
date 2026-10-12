--[[
    vstorage.panel - the on-screen storage window.

    Descended from autobind's renderVStorageMenu (lib/autobind/ui/menus.lua) -
    same four columns, same three corner buttons, same one-click-to-spawn
    status cell, so a user of autobind finds everything where they left it.

    THE STATUS CELL IS A BUTTON, AND THAT IS THE WHOLE FEATURE. Clicking it
    asks for that slot, which is the same thing /v 3 does without leaving the
    window. Everything else on a row is text.

    WHAT THE LAYOUT PASS CHANGED, AND WHY EACH ONE HAD TO

    1. THE HEIGHT IS MEASURED, NOT FIXED. autobind's window was 165px whatever
       it held, which fails in both directions at once: two vehicles left a
       half-empty box, and six left the last row SLICED THROUGH THE MIDDLE at
       the bottom edge. A half-drawn row does not read as "scroll for more", it
       reads as a broken window. The height now comes from the row count and
       always lands on a whole row.

       Measuring text requires a live ImGui frame, so measure() is called from
       the OnFrame draw callback and never from a window sizer - the same rule
       (and the same reason) as wanted's overlay: a sizer runs at LOAD time,
       before the context and the font atlas exist, and the text metrics there
       are a null dereference inside cimguidx9.dll rather than a Lua error.

    2. THE GRID FOLLOWS THE CONTENT. The Vehicle column was 85px, which is not
       enough for the names San Andreas actually has - "Hotring Racer B" and
       "Blista Compact" both truncated. The window is a little wider and the
       space went to the two text columns.

    3. ROWS ARE BANDED AND THE HEADER IS RULED OFF. Four columns of same-size
       text with nothing between them means the eye has to track a row across
       140px of gap; and the column headers rendered exactly like the data, so
       they read as row zero.

    A NOTE ON THE HEADER CACHE. autobind rebuilt the title string every frame
    by walking the vehicle list, then added a 2 Hz cache when that showed up in
    a profile (UI plan Phase C). Kept, for the same reason: this window draws
    every frame the chat box is open, and the count it shows changes a few
    times an hour.

    WHY THIS IS NOT IN settings.lua. The window and the settings panel are read
    at completely different distances - one at a glance from across the screen
    while driving, the other leaned into - which is why they get separate font
    faces and separate scale multipliers. Two surfaces, two modules.
]]

local M = { _VERSION = '0.3.0' }  -- 0.3.0: opts.sample (SAMPLE_ROWS in the live window, rows inert); 0.2.3: the pin is the layout edit's button (tooltips); 0.2.2: comments only - Paraiso dropped

local imgui       = require('akacross.mimgui')
local scaleM      = require('akacross.scale')
local imgui_funcs = require('akacross.imgui_funcs')
local uiM         = require('akacross.ui')
local storageM    = require('vstorage.storage')

--[[
    The design grid, in unscaled pixels. Every draw call multiplies through
    scaleM, so these are the numbers to edit and nothing below is a literal.

    Column x positions are where each cell STARTS, measured from the left of
    the table body. They are sized to the content they actually hold:

      id        two digits, up to slot 20
      status    the widest status word - "Impounded" - plus its frame padding
      vehicle   the longest model name a player can own
      location  whatever is left, which is the column best able to truncate
                because a place name stays recognisable from its first half
]]
local DESIGN = {
    window   = {w = 360},
    col      = {id = 0, status = 26, vehicle = 100, location = 210},
    --[[
        The three corner buttons, laid out from the right edge. `gap` is the
        pitch, so gap - size is the space BETWEEN two of them: at 18 and 15
        they were three pixels apart and read as one blob of chrome rather than
        three separate controls.
    ]]
    button   = {size = 16, gap = 22},
    padLeft  = 2,
    -- breathing room between a fitted cell and the column after it, so a
    -- truncated name never sits flush against its neighbour
    colGap   = 8,
    -- reserved on the right of the last column: the body child grows a
    -- scrollbar there the moment the list is taller than the window, and a
    -- Location fitted to the full width would then run under it
    scrollbar = 14,
    --[[
        Vertical space between table rows. autobind pulled each row UP two
        pixels with a negative SetCursorPosY to get this effect, which fought
        the layout engine and made the last row's clipping worse; setting the
        spacing is the same result asked for directly.
    ]]
    rowSpacing = 3,
    --[[
        The window sizes itself to its contents between these two, in rows.

        MIN is one row, which is all the empty-state sentence needs - the
        window is meant to be exactly as big as what it holds, and a floor of
        three left visible dead space under a two-vehicle list. MAX is where it
        stops growing and starts scrolling: past a dozen rows this stops being
        a glance and becomes a list, and a window tall enough to hold twenty
        covers a third of the screen while you are driving.
    ]]
    minRows = 1,
    maxRows = 12,
}

--[[
    Scaled copies, rebuilt whenever the UI factor changes. Vectors are
    allocated ONCE and mutated in place: ImGui holds no reference past the
    frame, but building several ImVec2 per row per frame is garbage a 60 Hz
    draw loop does not need to make.
]]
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

-- Scratch for the row banding and the button placement, so the draw list and
-- the cursor get a handful of vectors rather than several per row per frame.
local bandMin, bandMax = imgui.ImVec2(0, 0), imgui.ImVec2(0, 0)
local cursorAt = imgui.ImVec2(0, 0)
local rowSpacingVec = imgui.ImVec2(0, 0)

--[[
    What the last render actually cost, in pixels. See measure(): the height of
    this window is described ONCE, by the code that draws it, and read back
    here rather than predicted a second time.

      pad     the window padding in force
      chrome  title bar + rule + column headers + rule
      rowH    one table row, including its spacing

    Nil until the first frame has drawn, which measure() handles.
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

--[[
    designSize() -> w, h

    The WIDTH is the design grid; the height is only a starting guess, because
    the real one is measured every frame (see measure). The registry wants a
    size at registration time, long before a frame exists, and a window that
    started at zero height would flash at its minimum on the first frame.
]]
function M.designSize()
    return DESIGN.window.w, 140
end

-- ---------------------------------------------------------------------------
-- Injected
-- ---------------------------------------------------------------------------
--[[
    Everything the panel does that is not drawing. Defaults are no-ops, so a
    panel that was never wired renders correctly and does nothing when clicked
    rather than erroring inside a frame - which would take the whole ImGui
    stack for that frame with it.

      spawn(id)     ask for a slot (driver.requestSpawn)
      lock()        the server's vehicle lock/unlock command
      toggleEnter() enter or exit the nearest vehicle
      colorOf(s)    ImVec4 for a status word
      dragging      the window's dragging cdata bool, for the pin
      smallFont()   the face the corner icons draw in, or nil for none

    `smallFont` IS A FUNCTION, NOT A POINTER, and that is not style.

    ImFont pointers do not survive a font atlas rebuild: commitUIScale calls
    InvalidateFontsTexture and Fonts:Clear(), which destroys every ImFont the
    atlas owned, and PushFont on one of those is a use-after-free inside
    cimguidx9.dll. A cached pointer therefore has to be re-injected after every
    rebuild - which the first version tried to do, and got wrong in the other
    direction: it only ever set the pointer INSIDE the rebuild branch, so at
    boot there was none at all and the corner icons drew in the 14px overlay
    face inside a 15px box, clipped on every side.

    Resolving per frame is both correct and impossible to forget.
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

--[[
    The chrome, as ImVec4. Module state rather than config, because these are
    the frame around a control and not something the settings panel offers -
    the colours a user actually tunes (background, border) belong to the WINDOW
    and are pushed by the registry's style hook.
]]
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
    --[[
        The banding behind every other row. Deliberately almost invisible on
        its own - the job is to give the eye a rail across a 340px row, not to
        be a visible stripe. Anything stronger fights the user's chosen
        background colour, which they can set to anything.
    ]]
    band         = imgui.ImVec4(1.00, 1.00, 1.00, 0.05),
    rule         = imgui.ImVec4(1.00, 1.00, 1.00, 0.14),
}

-- ---------------------------------------------------------------------------
-- Header text
-- ---------------------------------------------------------------------------
local titleCache = {stamp = -1, text = ''}
local TITLE_HZ = 0.5

--[[
    title() -> string

    Four states, and they say different things on purpose:

      no character   we do not know whose storage this is yet
      nothing held   we know, and the list is empty - which is either an empty
                     garage or a fetch that has not happened
      limits known   the counts, against the server's own ceiling
      limits unknown what can be counted, and no ceiling claimed

    autobind had only the middle two and printed a bare "Vehicle Storage" for
    the first, which read as "you own nothing" during the several seconds after
    a connect when the name is not yet known.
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

    --[[
        BUILT FROM WHAT THE SERVER HAS ACTUALLY SAID. Both limits may be nil
        (see storage.setLimits): Horizon's source states 20 slots and 4 out at
        once; a source may state neither (Paraiso's did not), and the header then reports the two
        counts it can derive from the rows and claims no ceiling. Printing
        "slots free: 8" against a capacity that server never mentioned is a
        confident lie, and it is the kind a user acts on.
    ]]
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

--- Drop the cached header. Called after anything that changes the counts
--- behind the panel's back - a reset, a fetch - so the next frame is correct
--- rather than up to half a second stale.
function M.invalidate() titleCache.stamp = -1 end

-- ---------------------------------------------------------------------------
-- Measurement
-- ---------------------------------------------------------------------------
--[[
    measure(size) - set the window's height from what it holds.

    MUST BE CALLED INSIDE A LIVE FRAME, from the OnFrame draw callback,
    immediately before windows:render(). Never from a sizer: a sizer runs at
    LOAD time, before the ImGui context and the font atlas exist, and the text
    metrics below dereference both. That is not a Lua error a pcall can catch,
    it is an access violation inside cimguidx9.dll - wanted.lua carries the
    same warning and the crash address that earned it.

    Width is NOT measured. The columns are at fixed x positions by design, so
    the window is exactly as wide as its grid and the sizer owns that.

    Mutates in place, because the registry holds this vector.
]]
function M.measure(size, rowCount)
    if not size then return end

    local rows = rowCount or #storageM.list()
    if rows == 0 then rows = 1 end   -- the empty-state sentence occupies one
    rows = math.max(DESIGN.minRows, math.min(DESIGN.maxRows, rows))

    --[[
        MEASURED FROM WHAT WAS ACTUALLY DRAWN, not reconstructed from style
        constants - and that is the fix for a whole class of bug rather than
        one instance of it.

        The obvious version adds up WindowPadding, a title line, two
        separators, a header line and rows * frame height. It is a SECOND
        description of the layout, sitting a hundred lines away from the first,
        and it was wrong twice in a row: once because GetFrameHeight() outside
        the window reports the theme's FramePadding rather than the tighter one
        the table pushes, and again because a Separator does not consume
        exactly the spacing you would predict. Each error was a row of dead
        space at the bottom of the window.

        render() now records what its own chrome cost and what a row cost, and
        this reads those back. One description of the layout, and it cannot
        drift from itself. The first frame has nothing recorded yet and falls
        back to the estimate below; the lerp absorbs the one-frame correction.
    ]]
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

    --[[
        Eased, not snapped. A list that gains or loses a vehicle changes height
        by one row, and a window that jumps is far more distracting than one
        that settles over a few frames - especially since this one appears
        while the user is typing. Same lerp wanted's overlay uses.

        Snapped once the gap is under a pixel, or the easing never terminates
        and the window creeps forever.
    ]]
    local delta = want - size.y
    if math.abs(delta) < 1.0 then
        size.y = want
    else
        size.y = size.y + delta * 0.35
    end
end

--[[
    heightFor(rowCount) -> pixels

    The measured height, without the easing - what measure() converges ON. The
    settings preview wants the answer immediately, because it is drawn at a
    fixed size inside a panel rather than eased into place.

    Same live-frame requirement as measure().
]]
local heightProbe = imgui.ImVec2(0, 0)

function M.heightFor(rowCount)
    local probe = heightProbe
    probe.y = 0
    -- Two passes rather than one: measure() eases, and a single pass from zero
    -- would land 35% of the way there. Calling it until it snaps is the same
    -- arithmetic without duplicating the formula, which is the point - one
    -- definition of how tall this window is.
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
--- A rule across the content width, in the panel's own colour rather than the
--- theme's - the window is transparent over the game world and the theme's
--- separator is tuned for an opaque menu.
local function rule()
    imgui.PushStyleColor(imgui.Col.Separator, M.colors.rule)
    imgui.Separator()
    imgui.PopStyleColor()
end

--[[
    fitText(text, maxWidth) -> text

    Truncate to a column width, MEASURED rather than counted - the face is
    proportional, so "Hotring Racer B" and "BF Injection" are the same number
    of characters and nowhere near the same number of pixels.

    THIS IS NOT POLISH. The columns are at fixed x positions, so a cell wider
    than its column does not wrap or clip, it OVERPRINTS the one beside it:
    "Hotring Racer BEast Los Santos" was on screen in the first build, and
    reads as one corrupted field rather than two truncated ones. autobind's
    window had the same defect.

    Plain ".." rather than an ellipsis character on purpose: the fonts in this
    stack cannot be trusted outside ASCII, and a missing glyph renders as '?'.
]]
local ELLIPSIS = '..'

local function fitText(text, maxWidth)
    if type(text) ~= 'string' or text == '' or maxWidth <= 0 then return text or '' end
    if imgui_funcs.calcTextSize(text).x <= maxWidth then return text end

    local budget = maxWidth - imgui_funcs.calcTextSize(ELLIPSIS).x
    if budget <= 0 then return ELLIPSIS end

    -- Linear from the end, not a binary search: a cell is at most a few
    -- characters over, and this runs once per VISIBLE row.
    for n = #text - 1, 1, -1 do
        local candidate = text:sub(1, n)
        if imgui_funcs.calcTextSize(candidate).x <= budget then
            return candidate .. ELLIPSIS
        end
    end
    return ELLIPSIS
end

--- Text in a colour, without the {RRGGBB} parser TextColoredRGB runs. The cells
--- here are plain data - a model name, a place name - and putting each through
--- a colour-tag scanner once per row per frame buys nothing.
local function cell(text, color)
    imgui.PushStyleColor(imgui.Col.Text, color)
    -- igText is printf and every cell here is server-supplied - a model name, a
    -- place name - so the text is an ARGUMENT, not the format string.
    imgui.Text('%s', text)
    imgui.PopStyleColor()
end

--- One corner button at an explicit window position. Icons degrade to a letter
--- when the glyph file is missing - see akacross.ui.
local function cornerButton(x, y, icon, fallback, textColor, tooltip, onClick, idTag)
    cursorAt.x, cursorAt.y = x, y
    imgui.SetCursorPos(cursorAt)
    -- Resolved now, not cached - see the note on smallFont. Guarded because
    -- PushFont(nil) faults, and a failed atlas rebuild leaves it nil.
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

--[[
    The sample rows: the settings preview draws them when nothing is stored,
    and so does the live window while it is being placed (opts.sample) - one
    row per status colour.
]]
M.SAMPLE_ROWS = {
    {id = 0, vehicle = 'Sultan',          status = 'Spawned',   location = 'Idlewood'},
    {id = 1, vehicle = 'Hotring Racer B', status = 'Stored',    location = 'Marina'},
    {id = 2, vehicle = 'Sandking',        status = 'Impounded', location = 'Verdant Meadows'},
}

--[[
    render(opts) - the whole window body.

    opts.label       the header's name
    opts.lockLabel   tooltip for the lock button, or nil to leave it out
    opts.canSpawn    false while a request is already in flight, so a second
                     click cannot queue a second dialog
    opts.rows        draw these instead of the live list (the settings preview)
    opts.inert       draw the controls but swallow every click and tooltip
    opts.sample      the live window being placed with nothing real to show:
                     SAMPLE_ROWS, each row's click and tooltip swallowed (a
                     sample row must never send /v), "- sample" in the header;
                     the corner buttons stay live

    `inert` is what lets the settings panel show the REAL window rather than a
    mock-up of it. A drawing that is merely similar drifts the first time
    either side is edited, and then the preview is lying about the thing it
    exists to preview; the same function drawing the same widgets cannot.
    Swallowing the clicks is the whole difference - a preview whose padlock
    sends /pvlock is a trap.

    DRAWN EVERY FRAME THE WINDOW IS OPEN, including with an empty list. An
    empty table with its headers still visible says "nothing here"; drawing
    nothing at all reads as a broken window.
]]
function M.render(opts)
    opts = opts or {}

    local style   = imgui.GetStyle()
    local avail   = imgui.GetContentRegionAvail()
    local originX = imgui.GetCursorPosX()
    local originY = imgui.GetCursorPosY()

    -- ------------------------------------------------------------- title bar
    --[[
        The buttons are laid out from the right edge of the CONTENT area, so
        they follow the user's WindowPadding instead of sitting at a hardcoded
        offset that overlaps it at padding 0 and floats at padding 20.

        Built as a list because the lock button is conditional: a source with
        no lock command gets no padlock, and the two that remain must close the
        gap rather than leave a hole where it would have been.
    ]]
    local buttons = {}
    if deps.dragging then buttons[#buttons + 1] = 'pin' end
    if opts.lockLabel then buttons[#buttons + 1] = 'lock' end
    buttons[#buttons + 1] = 'enter'

    local strip = #buttons * S.buttonGap
    local right = originX + avail.x
    -- Raised by half the difference between a button and a text line, so the
    -- buttons sit optically level with the title rather than one notch below.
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

    --[[
        The title is centred in what the BUTTONS LEAVE, not on the window. It
        carries up to three counts, so a title centred on the full width slides
        under the strip as it grows. Fitted as well as positioned: at a small
        scale the two can still collide, and truncating is better than
        overprinting.
    ]]
    local usable = math.max(avail.x - strip, scaleM.f(60))
    local title  = fitText(opts.sample and ((opts.label or 'Vehicle Storage') .. ' - sample')
        or M.title(opts.label), usable)
    cursorAt.x = originX + math.max(0, (usable - imgui_funcs.calcTextSize(title).x) / 2)
    cursorAt.y = originY
    imgui.SetCursorPos(cursorAt)
    cell(title, M.colors.title)

    -- Back below the taller of the title and the button strip, so the rule
    -- clears both.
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
    --[[
        Everything above this line is the chrome, so its cost is exactly the
        distance the cursor has travelled. Recorded for measure(), which is how
        the window's height stays correct without a second description of this
        layout existing anywhere.

        Not recorded from the PREVIEW: it draws at a fixed size inside the
        settings panel and its padding is the config's rather than the live
        window's, so letting it write here would size the real window from the
        preview's geometry.
    ]]
    if not opts.inert then
        observed.pad    = style.WindowPadding.y
        observed.chrome = imgui.GetCursorPosY() - originY
    end

    -- Fills whatever the measured height left, so the child and the window
    -- agree without either one carrying the other's number.
    if imgui.BeginChild('##vstBody' .. (opts.idTag or ''),
                        imgui.GetContentRegionAvail(), false) then
        M.renderTable(opts)
    end
    imgui.EndChild()
end

--- The table alone: one row per vehicle. Split out of render() so anything
--- that wants the rows without the window chrome can draw just these.
function M.renderTable(opts)
    opts = opts or {}

    -- The settings preview passes its own rows; everything else draws what is
    -- actually stored.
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
    -- The scrollbar only exists once the content overflows; reserving for it
    -- unconditionally would leave a permanent gutter in a short list.
    local gutter  = (#list > DESIGN.maxRows) and S.scrollbar or 0

    rowSpacingVec.x = imgui.GetStyle().ItemSpacing.x
    rowSpacingVec.y = S.rowSpacing.y
    imgui.PushStyleVarVec2(imgui.StyleVar.ItemSpacing, rowSpacingVec)
    imgui.PushStyleVarVec2(imgui.StyleVar.FramePadding, S.rowPadding)

    local drawList  = imgui.GetWindowDrawList()
    local bandColor = imgui.ColorConvertFloat4ToU32(M.colors.band)
    -- INSIDE the pushed FramePadding, which is the only place this is the real
    -- number: read outside the push it reports the theme's, six pixels taller.
    local rowH      = imgui.GetFrameHeight()
    if not opts.inert then observed.rowH = rowH + S.rowSpacing.y end

    --[[
        ipairs, not pairs. autobind used pairs() here, which for a pure array
        happens to iterate in order under LuaJIT but is not required to - and
        the slot numbers in this column are what the user then types into /v,
        so an out-of-order render is a wrong car spawned.
    ]]
    for index, entry in ipairs(list) do
        -- The USER's slot: what /v takes, and what the renumbered dialog shows.
        local slot = (entry.id or (index - 1)) + 1

        -- Band behind every other row, drawn BEFORE the content so the text
        -- lands on top of it rather than under.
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
        -- Refused rather than queued: a second request while one is in flight
        -- is a second dialog, and the response to it lands against the menu
        -- the first one opened.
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
