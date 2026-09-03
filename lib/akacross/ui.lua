--[[
    akacross.ui - the small UI helpers a mod with a settings panel needs:
    the Font Awesome icon lookup, the nine overlay pivots, and the colour
    editor that bridges an ImVec4 config field to ImGui's float[3]/[4].

    PROMOTED FROM wanted.ui, unchanged. It was written there to give that mod a
    seam of exactly zero against autobind (EXTRACTION.md step 5, the same call
    driving's settings module made), and nothing in it was ever about wanted
    lists - it is a colour picker, a pivot combo and an icon lookup. The moment
    vstorage needed the same three, the choice was one copy here or two copies
    drifting apart, and the copy that drifts is the copy that stops working.
    lib/wanted/ui.lua is now a re-export, so that mod's call sites are
    untouched.

    ICONS ARE TWO SEPARATE THINGS, AND THE FIRST BUILD GOT BOTH WRONG.

    1. The CODEPOINT TABLE (fAwesome) maps a name to a UTF-8 codepoint.
    2. The GLYPHS themselves live in fa-solid-900.ttf, which must be MERGED
       into the ImGui font atlas next to the text face.

    Miss either and every icon renders as ImGui's fallback character - which is
    literally '?'. That is what put rows of question marks in the wanted list
    on the first in-game run.

    It must be fAwesome5, not fAwesome6. autobind ships fa-solid-900.ttf, which
    is Font Awesome 5, and the two tables do not even use the same key naming:
    fAwesome5 has ICON_FA_STAR, while fAwesome6 keys are bare (TROPHY_STAR,
    PODIUM_STAR, ...) with no ICON_FA_ prefix, so ICON_FA_STAR is nil there.
    Their ranges disagree too - 0xF000..0xF83E against 0x22..0xF8FF.

    Both halves are soft: a missing table or a missing TTF leaves `available`
    false, and callers fall back to text rather than drawing junk. The ENTRY
    merges the TTF into its own atlas; this module only reports what is needed
    and whether it is there.
]]
local M = { _VERSION = '0.3.0' }

local imgui = require('mimgui')

-- ------------------------------------------------------------------- icons
local fa
do
    local ok, mod = pcall(require, 'fAwesome5')
    if ok and type(mod) == 'table' and mod.ICON_FA_STAR then fa = mod end
end

-- The glyph file the codepoints above actually index into.
M.iconFont = getWorkingDirectory() .. '\\resource\\fonts\\fa-solid-900.ttf'

local haveFont = false
do
    local f = io.open(M.iconFont, 'rb')
    if f then haveFont = true; f:close() end
end

--- True only when BOTH halves are present. Callers must degrade to text when
--- this is false - drawing a codepoint with no glyph behind it is what
--- produces '?'.
M.available = (fa ~= nil) and haveFont
M.fa = fa
M.minRange = fa and fa.min_range or 0xF000
M.maxRange = fa and fa.max_range or 0xF83E

--- Why icons are unavailable, for a one-line startup warning. nil when they are
--- fine. Keyed on `available` first so it stays consistent with it, rather than
--- re-deriving from the probes and disagreeing.
function M.unavailableReason()
    if M.available then return nil end
    if not fa then return 'fAwesome5 (lib/fAwesome5.lua) is missing' end
    if not haveFont then return ('the glyph file is missing (%s)'):format(M.iconFont) end
    return 'icons are disabled'
end

local iconCache = {}

--- "STAR" -> the glyph, or "" when icons are unavailable. Empty rather than
--- "?": an absent icon should leave a gap, not print punctuation that looks
--- like corrupted data. Memoized - the overlay asks for the star once per
--- charge per entry per frame.
function M.icon(name)
    local cached = iconCache[name]
    if cached then return cached end
    cached = (M.available and fa and fa['ICON_FA_' .. name]) or ''
    iconCache[name] = cached
    return cached
end

--- Test seam: force availability and drop the memoized glyphs.
--- Production never calls this - `available` is decided once, at load, and the
--- cache is only valid for as long as that answer holds.
function M._setAvailableForTest(v)
    M.available = v and (fa ~= nil)
    iconCache = {}
end

-- ------------------------------------------------------------------ pivots
-- The nine anchor points a draggable overlay can be pinned to. The pivot is
-- what makes an auto-sized window grow in a sensible direction: the wanted
-- list defaults to Bottom-Center, so new entries push the list upward from a
-- fixed bottom edge instead of walking the whole window down the screen.
M.pivotTypes = {
    {name = 'Top-Left',      value = imgui.ImVec2(0.0, 0.0), icon = M.icon('ARROW_LEFT')},
    {name = 'Top-Center',    value = imgui.ImVec2(0.5, 0.0), icon = M.icon('ARROW_UP')},
    {name = 'Top-Right',     value = imgui.ImVec2(1.0, 0.0), icon = M.icon('ARROW_RIGHT')},
    {name = 'Center-Left',   value = imgui.ImVec2(0.0, 0.5), icon = M.icon('ARROW_LEFT')},
    {name = 'Center',        value = imgui.ImVec2(0.5, 0.5), icon = M.icon('SQUARE')},
    {name = 'Center-Right',  value = imgui.ImVec2(1.0, 0.5), icon = M.icon('ARROW_RIGHT')},
    {name = 'Bottom-Left',   value = imgui.ImVec2(0.0, 1.0), icon = M.icon('ARROW_LEFT')},
    {name = 'Bottom-Center', value = imgui.ImVec2(0.5, 1.0), icon = M.icon('ARROW_DOWN')},
    {name = 'Bottom-Right',  value = imgui.ImVec2(1.0, 1.0), icon = M.icon('ARROW_RIGHT')}
}

function M.comparePivots(a, b)
    return a.x == b.x and a.y == b.y
end

function M.findPivotIndex(pivot)
    for _, p in ipairs(M.pivotTypes) do
        if M.comparePivots(p.value, pivot) then
            return p.name .. ' ' .. p.icon
        end
    end
    return 'Unknown'
end

-- ------------------------------------------------------------------ colors
--[[
    editColor(label, buf, colorVec, displayLabel, useAlpha)

    ImGui's colour editors want a float[3]/[4]; the config stores an ImVec4
    because that is what the style pusher and cjc both take. This copies in,
    draws, and copies back only on a change, so the buffer is scratch and the
    ImVec4 stays the single source of truth.

    Returns true when the user actually moved something, so the caller can
    resync a dependent widget (the alpha sliders) on the same frame.
]]
function M.editColor(label, buf, colorVec, displayLabel, useAlpha)
    buf[0], buf[1], buf[2] = colorVec.x, colorVec.y, colorVec.z
    if useAlpha then buf[3] = colorVec.w end

    local flags = imgui.ColorEditFlags.NoInputs + imgui.ColorEditFlags.NoLabel
        + (useAlpha and imgui.ColorEditFlags.AlphaBar or 0)
    -- The FUNCTION is picked, then called once. `useAlpha and f(...) or g(...)`
    -- reads like a ternary and is not one: a colour editor returns whether the
    -- user CHANGED it, so on every frame they are not dragging it the first
    -- call returns false and the `or` arm runs the second editor as well -
    -- two swatches, the second wrapping onto its own line. hud shipped exactly
    -- that bug (1.4.42); this form cannot have it, because a function value is
    -- never false.
    local editor = useAlpha and 'ColorEdit4' or 'ColorEdit3'

    local changed = false
    if imgui[editor](label .. displayLabel, buf, flags) then
        colorVec.x, colorVec.y, colorVec.z = buf[0], buf[1], buf[2]
        if useAlpha then colorVec.w = buf[3] end
        changed = true
    end
    imgui.SameLine()
    imgui.Text(displayLabel)
    return changed
end

return M
