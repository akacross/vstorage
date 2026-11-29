--[[
    vstorage.settings - the settings window body, laid out with
    akacross.style's section(), labelled() and toggle(). The colour editors
    carry their own AlphaBar. Scratch buffers (the editors want float[3]/[4],
    the config holds ImVec4) are module state, so anything that changes the
    config behind this panel - a reset, a reload - must call resync().
]]

local M = { _VERSION = '0.1.6' }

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

--- Where a swatch beside a toggle sits, so they line up down the panel (as in
--- wanted and reports).
local SWATCH_X = 195

local onSizeChanged   -- optional; set by the entry
local onResetStorage  -- optional; set by the entry
local sources         -- the akacross.source registry, for the "which server" line

function M.setSizeCallback(fn) onSizeChanged = fn end
function M.setResetCallback(fn) onResetStorage = fn end
function M.setSourceRegistry(registry) sources = registry end

-- resync(): pull the config back into the scratch buffers - after a reset, a
-- reload, a migration. Cheap; called liberally.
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

    -- Which server, and whether it has a source that has read anything: without
    -- it "my list is empty" has no answer in the UI.
    if sources then
        imgui.TextDisabled(('Source: %s'):format(sources:describe()))
        imgui.Spacing()
    end

    -- And whose storage: the list is keyed by character.
    if storageM.ready() then
        -- Either limit may be nil: say what is held, never an invented ceiling.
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

    imgui.Checkbox('Read storage once after login', VStorage.ReadOnLogin)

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

    -- Together these decide whether the command toggles the window (both off) or
    -- opens the server's dialog (either on, the window showing itself): said
    -- here.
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
            -- Settings only; the vehicle lists live in their own files.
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
-- Sample rows for the preview while nothing is stored (when the window is set
-- up); real vehicles win when there are any. Panel's, shared with the live
-- window being placed.
local SAMPLE_ROWS = panelM.SAMPLE_ROWS

local previewSize = imgui.ImVec2(0, 0)
local noBackground = imgui.ImVec4(0, 0, 0, 0)

-- A live preview drawn by the same code as the real window (panel.render,
-- `inert`) in a child with the config's background, border, rounding and
-- padding - so it cannot drift. `inert` swallows clicks and tooltips.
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
    imgui.PushStyleVar(imgui.StyleVar.ChildBorderSize, VStorage.BorderSize[0])
    imgui.PushStyleVar(imgui.StyleVar.ChildRounding, VStorage.Rounding[0])
    imgui.PushStyleVar(imgui.StyleVar.WindowPadding, VStorage.Padding)

    -- border = true, or ChildBorderSize and the Border colour preview as no-ops.
    if imgui.BeginChild('##vstPreview', previewSize, imgui.ChildFlags.Borders) then
        panelM.render{
            label = 'Vehicle Storage',
            -- The padlock, whenever the user has it on.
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

-- The preview has a tab of its own (it would make the Window tab the tallest).
local function renderPreviewTab()
    styleM.section('Preview')
    imgui.TextDisabled('The real window, drawn by the same code, at the menu scale.')
    imgui.Spacing()
    renderPreview()
end

local function renderWindow()
    styleM.section('Appearance')

    styleM.labelled('Border size')
    imgui.SliderFloat('##vstBorder', VStorage.BorderSize, 0.0, 5.0, '%.0f px')
    styleM.endLabelled()
    imgui_funcs.CustomTooltip('Thickness of the window outline. Zero for none.')

    styleM.labelled('Corner rounding')
    imgui.SliderFloat('##vstRounding', VStorage.Rounding, 0.0, 10.0, '%.0f px')
    styleM.endLabelled()
    imgui_funcs.CustomTooltip('How rounded the window corners are.')

    -- One control, two numbers: labelled.
    styleM.labelled('Padding X / Y')
    if imgui.SliderFloat2('##vstPadding', padding, 0.0, 20.0, '%.0f px') then
        VStorage.Padding.x, VStorage.Padding.y = padding[0], padding[1]
        if onSizeChanged then onSizeChanged() end
    end
    styleM.endLabelled()
    imgui_funcs.CustomTooltip('Space between the window edge and the table inside it.')

    -- The pivot is the anchor the window is placed FROM (which way it grows);
    -- changing it reclamps, or a right-hand pivot could anchor off screen.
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

-- This module's tabs, in order; the entry appends Keybinds and Interface.
M.TABS = {
    {id = 'storage', label = 'Storage', draw = renderStorage},
    {id = 'window',  label = 'Window',  draw = renderWindow},
    {id = 'preview', label = 'Preview', draw = renderPreviewTab},
}

return M
