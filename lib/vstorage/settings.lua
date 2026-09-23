--[[
    vstorage.settings - the settings window body.

    Carried over from autobind's renderVehicleStorage (lib/autobind/ui/menus.lua),
    which was one section of a tab in the big settings window. Same controls,
    same ranges, same meanings, so the knobs are where a user of autobind
    expects to find them.

    THE LAYOUT PASS THE OTHER MODS ALREADY HAD. autobind's version was a run of
    bare imgui.Text headings and SameLine chains with per-widget PushItemWidth
    values as small as 20 scaled pixels - a DragFloat you had to hit a 20px
    target to move, three to a row. This uses akacross.style's three helpers
    exactly as wanted and reports do: section() for a titled divider,
    labelled() for a fixed label gutter with a uniform control width, and
    toggle() for On/Off checkboxes on a column grid. Nothing about what the
    knobs DO changed.

    The two standalone alpha sliders went, as they did in wanted: both colour
    editors already carry an AlphaBar, so alpha had two widgets - and the extra
    slider is what forced the cramped rows in the first place.

    SCRATCH BUFFERS ARE MODULE STATE, and that is why resync() exists. ImGui's
    colour editors want a float[3]/[4] while the config holds an ImVec4, so the
    buffers are copies - and anything that changes the config behind this
    panel's back (a factory reset, a config reload) has to push the new values
    into them, or the next frame draws from stale scratch and the first click
    writes the stale value back.
]]

local M = { _VERSION = '0.1.1' }

local imgui       = require('akacross.mimgui')
local scaleM      = require('akacross.scale')
local styleM      = require('akacross.style')
local imgui_funcs = require('akacross.imgui_funcs')
local uiM         = require('akacross.ui')
local storageM    = require('vstorage.storage')
local panelM      = require('vstorage.panel')

local new = imgui.new

-- --------------------------------------------------------------- scratch
local bgClr     = new.float[4](0, 0, 0, 0)
local borderClr = new.float[4](0, 0, 0, 0)
local padding   = new.float[2](0, 0)

--- Where a swatch that pairs with a toggle sits, so the On/Off box and the
--- colour beside it line up down the whole panel. Same x wanted and reports use.
local SWATCH_X = 195

local onSizeChanged   -- optional; set by the entry
local onResetStorage  -- optional; set by the entry
local sources         -- the akacross.source registry, for the "which server" line

function M.setSizeCallback(fn) onSizeChanged = fn end
function M.setResetCallback(fn) onResetStorage = fn end
function M.setSourceRegistry(registry) sources = registry end

--[[
    resync() - pull the config back into the scratch buffers.

    Call after anything this panel did not do itself: a reset, a config
    reload, a migration. Cheap, so the entry calls it more often than strictly
    necessary rather than reasoning about which paths need it.
]]
function M.resync()
    bgClr[0], bgClr[1], bgClr[2], bgClr[3] =
        VStorage.BackgroundColor.x, VStorage.BackgroundColor.y,
        VStorage.BackgroundColor.z, VStorage.BackgroundColor.w
    borderClr[0], borderClr[1], borderClr[2], borderClr[3] =
        VStorage.BorderColor.x, VStorage.BorderColor.y,
        VStorage.BorderColor.z, VStorage.BorderColor.w
    padding[0], padding[1] = VStorage.Padding.x, VStorage.Padding.y
    return M
end

-- ---------------------------------------------------------------------------
-- Storage tab
-- ---------------------------------------------------------------------------
local function renderStorage()
    styleM.section('Vehicle storage')

    --[[
        WHICH SERVER, AND HOW. Without this line "my list is empty" has no
        answer anywhere in the UI - not whether the mod recognised the server,
        not whether it has a source for it, not whether that source has read
        anything yet. Same line wanted's List tab carries, for the same reason.
    ]]
    if sources then
        imgui.TextDisabled(('Source: %s'):format(sources:describe()))
        imgui.Spacing()
    end

    -- And whose storage, which is the other half of the same question: the
    -- list is keyed by character, so "empty" on the wrong character is not
    -- the same problem as "empty" on the right one.
    if storageM.ready() then
        -- Both limits may be nil: a server that has never stated a capacity or
        -- a spawn cap gets a line about what is held, not one about a ceiling
        -- this mod made up. See storage.setLimits.
        local out, held, capacity, spawnCap = storageM.counts()
        if capacity then
            imgui.TextDisabled(('%s - %d of %d slots used, %d out')
                :format(storageM.character(), held, capacity, out))
        else
            imgui.TextDisabled(('%s - %d stored, %d out')
                :format(storageM.character(), held, out))
        end
        if spawnCap then
            imgui.SameLine()
            imgui.TextDisabled((' (max %d at once)'):format(spawnCap))
        end
    else
        imgui.TextDisabled('Character not identified yet.')
    end
    imgui.Spacing()

    styleM.toggle('Track storage', 'vstEnabled', VStorage.Enabled, 1)
    imgui_funcs.CustomTooltip('Read the storage dialog and keep the list up to date.\n' ..
        'Off, the command falls through to the server and nothing is tracked.')
    styleM.toggle('Show window', 'vstMenu', VStorage.Menu, 2)
    imgui_funcs.CustomTooltip('Draw the storage window on screen.\n' ..
        'Off, the command opens the server dialog instead.')

    styleM.toggle('Lock button', 'vstLock', VStorage.ShowLock, 1)
    imgui_funcs.CustomTooltip('Show the padlock in the window corner, which locks\n' ..
        'and unlocks your vehicle without leaving the window.')
    styleM.toggle('Number the dialog', 'vstRenumber', VStorage.Renumber, 2)
    imgui_funcs.CustomTooltip('Prefix each row of the server dialog with its slot number,\n' ..
        'so what you read is what you type into the command.')

    styleM.section('Open with chat')
    imgui.TextDisabled('When the window should appear on its own.')
    imgui.Spacing()

    styleM.toggle('Chat open', 'vstChatOpen', VStorage.ChatOpen, 1)
    imgui_funcs.CustomTooltip('Show the window whenever the chat input box is open.')
    styleM.toggle('Only after /v', 'vstChatText', VStorage.ChatText, 2)
    imgui_funcs.CustomTooltip('Narrower: show it only once what you have typed\n' ..
        'starts with /v, so it appears exactly when you need the slot numbers.')

    --[[
        These two together are what decides whether the command TOGGLES the
        window or opens the server dialog, and that is not obvious from either
        checkbox on its own - so it is stated rather than left to be
        discovered. With either on, the window shows itself and the command
        goes to the server; with both off, the command is the only way to see
        the window.
    ]]
    imgui.Spacing()
    if VStorage.ChatOpen[0] or VStorage.ChatText[0] then
        imgui.TextDisabled('The window opens by itself, so the command opens the')
        imgui.TextDisabled('server dialog instead of toggling it.')
    else
        imgui.TextDisabled('The command toggles this window.')
    end

    styleM.section('Stored list')
    if imgui.Button('Refetch storage') then
        if onResetStorage then onResetStorage() end
    end
    imgui_funcs.CustomTooltip('Clear the list for this character and read it back\n' ..
        'from the server. Use it if the window has gone out of step.')
    imgui.SameLine()
    imgui.TextDisabled('Sends the storage command once.')

    imgui.Spacing()
    imgui.Separator()
    imgui.Spacing()
    if imgui.Button('Reset all storage settings') then
        --[[
            Settings only, and it takes no care to be. The vehicle list used to
            live in this same config table, so its captured default was empty
            and this button wiped a user's whole garage - the fix at the time
            was to hold the table across the call and put it back. The list now
            lives in its own files (lib/vstorage/store.lua), so there is
            nothing here for a reset to reach.
        ]]
        VStorage('reset')
        M.resync()
        if onSizeChanged then onSizeChanged() end
    end
    imgui_funcs.CustomTooltip('Restores every storage setting - this tab, the window\n' ..
        'appearance and the window scale - to its default.\n' ..
        'Your stored vehicle list and your keybinds are not touched.')
end

-- ---------------------------------------------------------------------------
-- Window tab
-- ---------------------------------------------------------------------------
--[[
    Rows for the preview when there is nothing stored yet - which is exactly
    when someone is most likely to be in here setting the thing up, before they
    have ever opened their storage. A preview of an empty table tells you
    nothing about the colours you are picking.

    Real vehicles win when there are any: the point of a preview is to show
    YOUR window, and no invented row is as convincing as your own Sultan.
]]
local SAMPLE_ROWS = {
    {id = 0, vehicle = 'Sultan',          status = 'Spawned',   location = 'Idlewood'},
    {id = 1, vehicle = 'Hotring Racer B', status = 'Stored',    location = 'Marina'},
    {id = 2, vehicle = 'Sandking',        status = 'Impounded', location = 'Verdant Meadows'},
}

local previewSize = imgui.ImVec2(0, 0)
local noBackground = imgui.ImVec4(0, 0, 0, 0)

--[[
    A live preview of the storage window, drawn by the SAME CODE that draws the
    real one - panel.render with `inert`, inside a child carrying the config's
    own background, border, rounding and padding.

    NOT A MOCK-UP, and that distinction is the whole value. A hand-drawn
    approximation drifts the first time either side is edited, and then the
    preview is quietly lying about the one thing it exists to show. Sharing the
    function makes that impossible.

    `inert` swallows every click and tooltip. A preview whose padlock actually
    sends /pvlock is a trap, and one whose status cells spawn a car is worse.
]]
local function renderPreview()
    local rows = storageM.list()
    if #rows == 0 then rows = SAMPLE_ROWS end
    local shown = math.min(#rows, 3)

    previewSize.x = math.min(scaleM.f(360), imgui.GetContentRegionAvail().x)
    previewSize.y = panelM.heightFor(shown)

    imgui.PushStyleColor(imgui.Col.ChildBg,
        VStorage.ShowBackground[0] and VStorage.BackgroundColor or noBackground)
    imgui.PushStyleColor(imgui.Col.Border,
        VStorage.ShowBorder[0] and VStorage.BorderColor
            or (VStorage.ShowBackground[0] and VStorage.BackgroundColor or noBackground))
    imgui.PushStyleVarFloat(imgui.StyleVar.ChildBorderSize, VStorage.BorderSize[0])
    imgui.PushStyleVarFloat(imgui.StyleVar.ChildRounding, VStorage.Rounding[0])
    imgui.PushStyleVarVec2(imgui.StyleVar.WindowPadding, VStorage.Padding)

    -- border = true, so ChildBorderSize and the Border colour above actually
    -- draw. A child with border=false ignores both and the outline controls
    -- would preview as no-ops.
    if imgui.BeginChild('##vstPreview', previewSize, true) then
        panelM.render{
            label = 'Vehicle Storage',
            -- the padlock is per-server; show it here whenever the user has it
            -- switched on, so the toggle has a visible effect
            lockLabel = VStorage.ShowLock[0] and 'Lock' or nil,
            rows = {rows[1], rows[2], rows[3]},
            inert = true,
            idTag = 'Prev',
        }
    end
    imgui.EndChild()

    imgui.PopStyleVar(3)
    imgui.PopStyleColor(2)
end

local function renderWindow()
    --[[
        THE PREVIEW GOES FIRST, above the controls rather than under them.

        Every knob on this tab changes how that box looks, and a preview below
        four sections is off the bottom of a 440px body - you adjust a colour,
        see nothing happen, and have to scroll to check. At the top it shares
        the first screen with Border size, Rounding and Padding, which are the
        three that most need watching while they move.
    ]]
    styleM.section('Preview')
    renderPreview()
    imgui.TextDisabled('The real window, drawn by the same code, at the menu scale.')
    imgui.Spacing()

    styleM.section('Appearance')

    styleM.labelled('Border size')
    imgui.SliderFloat('##vstBorder', VStorage.BorderSize, 0.0, 5.0, '%.0f px')
    styleM.endLabelled()
    imgui_funcs.CustomTooltip('Thickness of the window outline. Zero for none.')

    styleM.labelled('Corner rounding')
    imgui.SliderFloat('##vstRounding', VStorage.Rounding, 0.0, 10.0, '%.0f px')
    styleM.endLabelled()
    imgui_funcs.CustomTooltip('How rounded the window corners are.')

    -- Two numbers in one control need saying which is which: the first build
    -- drew a pair of unlabelled boxes both reading 8.
    styleM.labelled('Padding X / Y')
    if imgui.SliderFloat2('##vstPadding', padding, 0.0, 20.0, '%.0f px') then
        VStorage.Padding.x, VStorage.Padding.y = padding[0], padding[1]
        if onSizeChanged then onSizeChanged() end
    end
    styleM.endLabelled()
    imgui_funcs.CustomTooltip('Space between the window edge and the table inside it.')

    --[[
        The pivot is the anchor the window is positioned FROM, and it decides
        which way the window grows. Changing it moves the window, so the size
        callback reclamps - without that a window pinned to a right-hand pivot
        can end up anchored off the screen edge.
    ]]
    styleM.labelled('Align')
    if imgui.BeginCombo('##vstAlign', uiM.findPivotIndex(VStorage.Pivot)) then
        for _, pivot in ipairs(uiM.pivotTypes) do
            if imgui.Selectable(pivot.name .. ' ' .. pivot.icon,
                uiM.comparePivots(VStorage.Pivot, pivot.value)) then
                VStorage.Pivot.x, VStorage.Pivot.y = pivot.value.x, pivot.value.y
                if onSizeChanged then onSizeChanged() end
            end
        end
        imgui.EndCombo()
    end
    styleM.endLabelled()
    imgui_funcs.CustomTooltip('Which corner or edge the window is anchored to.')

    styleM.section('Colors')

    styleM.toggle('Background', 'vstShowBg', VStorage.ShowBackground, 1)
    imgui_funcs.CustomTooltip('Fill behind the table. Off, the window is transparent.')
    imgui.SameLine(scaleM.f(SWATCH_X))
    uiM.editColor('##vstBgClr', bgClr, VStorage.BackgroundColor, '', true)
    imgui_funcs.CustomTooltip('The background colour and its opacity.')

    styleM.toggle('Border', 'vstShowBorder', VStorage.ShowBorder, 1)
    imgui_funcs.CustomTooltip('Draw the outline. Off, the border takes the background colour.')
    imgui.SameLine(scaleM.f(SWATCH_X))
    uiM.editColor('##vstBorderClr', borderClr, VStorage.BorderColor, '', true)
    imgui_funcs.CustomTooltip('The border colour and its opacity.')
end

--[[
    The tabs this module owns, in order. The entry appends Keybinds and
    Interface, because only it holds the bind set and the two scales.
]]
M.TABS = {
    {id = 'storage', label = 'Storage', draw = renderStorage},
    {id = 'window',  label = 'Window',  draw = renderWindow},
}

return M
