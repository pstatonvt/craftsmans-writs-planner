local ADDON_NAME, ns = ...

-- The house style (dark, flat, one orange accent) and the widgets the windows are built from.
-- Shared with Waylaid Crate Costs. Positions are read from and saved to ns.db.

local UI = {}
ns.UI = UI

UI.TITLE = "Craftsman's Writs Planner"
UI.FONT = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
UI.MEDIA = "Interface\\AddOns\\" .. ADDON_NAME .. "\\media\\"

UI.ACCENT = { 1.00, 0.49, 0.04 }
UI.DANGER = { 0.85, 0.25, 0.25 }
UI.GOOD = { 0.32, 0.86, 0.42 }
UI.PANEL_BG = { 0.06, 0.06, 0.07, 0.97 }
UI.PANEL_BORDER = { 0, 0, 0, 1 }
UI.HEADER_BG = { 0.10, 0.10, 0.12, 1 }
UI.WIDGET_BG = { 0.13, 0.13, 0.15, 1 }
UI.WIDGET_BORDER = { 0.30, 0.30, 0.32, 1 }
UI.ROW_BG = { 0.09, 0.09, 0.10, 1 }
UI.ROW_PLANNED = { 0.16, 0.11, 0.06, 1 }
UI.TEXT_MAIN = { 0.92, 0.92, 0.92 }
UI.TEXT_DIM = { 0.58, 0.58, 0.62 }

UI.C_ACCENT, UI.C_DIM, UI.C_GOOD, UI.C_WARN, UI.C_BAD =
    "|cffff7d0a", "|cff94949e", "|cff52dc6b", "|cffff9933", "|cffdf4040"

local function IsNumber(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function UI.SetTexColor(tex, c, a)
    tex:SetColorTexture(c[1], c[2], c[3], a or c[4] or 1)
end
local SetTexColor = UI.SetTexColor

-- 1px border plus a fill, without BackdropTemplate.
function UI.AddBackdrop(frame, bgColor, borderColor)
    local border = frame:CreateTexture(nil, "BACKGROUND", nil, -8)
    border:SetAllPoints(frame)
    SetTexColor(border, borderColor)
    local bg = frame:CreateTexture(nil, "BACKGROUND", nil, -7)
    bg:SetPoint("TOPLEFT", frame, "TOPLEFT", 1, -1)
    bg:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -1, 1)
    SetTexColor(bg, bgColor)
    return bg, border
end
local AddBackdrop = UI.AddBackdrop

-- A single-line font string. Give it one anchor and, when it must not run past something, a width:
-- text longer than the width is cut off with "...".
function UI.CreateText(parent, size, color, justify, flags)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    fs:SetFont(UI.FONT, size, flags or "")
    fs:SetTextColor(color[1], color[2], color[3])
    fs:SetJustifyH(justify or "LEFT")
    if fs.SetWordWrap then fs:SetWordWrap(false) end
    return fs
end
local CreateText = UI.CreateText

function UI.ShowTooltip(owner, text)
    if not text then return end
    GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
    GameTooltip:SetText(text, 1, 1, 1, 1, true)
    GameTooltip:Show()
end
local ShowTooltip = UI.ShowTooltip

function UI.SetButtonEnabled(b, enabled)
    b:SetEnabled(enabled)
    local c = enabled and UI.TEXT_MAIN or UI.TEXT_DIM
    b.label:SetTextColor(c[1], c[2], c[3])
end

function UI.CreateFlatButton(parent, text, w, h)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(w, h)
    b.bgTex, b.borderTex = AddBackdrop(b, UI.WIDGET_BG, UI.PANEL_BORDER)
    b.label = CreateText(b, 11, UI.TEXT_MAIN, "CENTER")
    b.label:SetPoint("CENTER", b, "CENTER", 0, 0)
    b.label:SetText(text)
    b.hoverColor = UI.ACCENT
    b.restColor = UI.PANEL_BORDER
    b:SetScript("OnEnter", function(self)
        if self:IsEnabled() then SetTexColor(self.borderTex, self.hoverColor) end
        ShowTooltip(self, self.tooltip)
    end)
    b:SetScript("OnLeave", function(self)
        SetTexColor(self.borderTex, self.restColor)
        GameTooltip:Hide()
    end)
    b:SetScript("OnMouseDown", function(self)
        if self:IsEnabled() then self.label:SetPoint("CENTER", self, "CENTER", 1, -1) end
    end)
    b:SetScript("OnMouseUp", function(self) self.label:SetPoint("CENTER", self, "CENTER", 0, 0) end)
    return b
end

function UI.CreateSectionHeader(parent, text, y)
    local fs = CreateText(parent, 10, UI.ACCENT)
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 16, y)
    fs:SetText(string.upper(text))
    local line = parent:CreateTexture(nil, "ARTWORK")
    line:SetHeight(1)
    line:SetPoint("LEFT", fs, "RIGHT", 8, 0)
    line:SetPoint("RIGHT", parent, "RIGHT", -16, 0)
    line:SetColorTexture(1, 1, 1, 0.08)
    return fs
end

function UI.CreateCheckbox(parent, label, getter, setter, tooltip)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(120, 18)
    local box = CreateFrame("Frame", nil, b)
    box:SetSize(14, 14)
    box:SetPoint("LEFT", b, "LEFT", 0, 0)
    local _, border = AddBackdrop(box, UI.WIDGET_BG, UI.WIDGET_BORDER)
    local mark = box:CreateTexture(nil, "ARTWORK")
    mark:SetPoint("TOPLEFT", box, "TOPLEFT", 3, -3)
    mark:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -3, 3)
    SetTexColor(mark, UI.ACCENT)
    local text = CreateText(b, 11, UI.TEXT_MAIN)
    text:SetPoint("LEFT", box, "RIGHT", 8, 0)
    text:SetText(label)
    b.label = text
    b:SetWidth(14 + 8 + math.ceil(text:GetStringWidth()) + 4)

    function b:Refresh() mark:SetShown(getter() and true or false) end
    b:SetScript("OnClick", function(self)
        setter(not getter())
        self:Refresh()
    end)
    b:SetScript("OnEnter", function(self)
        SetTexColor(border, UI.ACCENT)
        ShowTooltip(self, tooltip)
    end)
    b:SetScript("OnLeave", function()
        SetTexColor(border, UI.WIDGET_BORDER)
        GameTooltip:Hide()
    end)
    b:Refresh()
    return b
end

function UI.CreateSlider(parent, label, minV, maxV, step, formatter, getter, setter, tooltip)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(190, 34)
    holder:EnableMouse(true)
    holder:SetScript("OnEnter", function(self) ShowTooltip(self, tooltip) end)
    holder:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local title = CreateText(holder, 11, UI.TEXT_DIM)
    title:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, 0)
    title:SetText(label)
    local valueText = CreateText(holder, 11, UI.TEXT_MAIN, "RIGHT")
    valueText:SetPoint("TOPRIGHT", holder, "TOPRIGHT", 0, 0)

    local s = CreateFrame("Slider", nil, holder)
    s:SetOrientation("HORIZONTAL")
    s:SetHeight(14)
    s:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 0, 0)
    s:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 0)
    s:SetHitRectInsets(0, 0, -4, -4)

    local track = s:CreateTexture(nil, "BACKGROUND")
    track:SetHeight(4)
    track:SetPoint("LEFT", s, "LEFT", 0, 0)
    track:SetPoint("RIGHT", s, "RIGHT", 0, 0)
    track:SetColorTexture(0.20, 0.20, 0.22, 1)

    s:SetThumbTexture("Interface\\Buttons\\WHITE8x8")
    local thumb = s:GetThumbTexture()
    thumb:SetSize(8, 14)
    thumb:SetVertexColor(0.95, 0.95, 0.95, 1)
    thumb:SetDrawLayer("OVERLAY")

    local fill = s:CreateTexture(nil, "ARTWORK")
    fill:SetHeight(4)
    fill:SetPoint("LEFT", track, "LEFT", 0, 0)
    fill:SetPoint("RIGHT", thumb, "CENTER", 0, 0)
    SetTexColor(fill, UI.ACCENT)

    s:SetMinMaxValues(minV, maxV)
    s:SetValueStep(step)
    if s.SetObeyStepOnDrag then s:SetObeyStepOnDrag(true) end

    local function Snap(v)
        return math.floor((v - minV) / step + 0.5) * step + minV
    end

    s:SetScript("OnValueChanged", function(_, v)
        if not IsNumber(v) then return end
        v = Snap(v)
        valueText:SetText(formatter(v))
        if v ~= getter() then setter(v) end
    end)
    s:EnableMouseWheel(true)
    s:SetScript("OnMouseWheel", function(self, delta)
        self:SetValue(math.min(maxV, math.max(minV, self:GetValue() + delta * step)))
    end)
    holder.slider = s

    function holder:Refresh()
        s:SetValue(getter())
        valueText:SetText(formatter(getter()))
    end
    holder:Refresh()
    return holder
end

-- Positions are stored in ns.db[key] as { point, relativePoint, x, y } against UIParent.
function UI.ApplyFramePosition(frame, key, point, x, y)
    frame:ClearAllPoints()
    local p = ns.db and ns.db[key]
    if p then
        frame:SetPoint(p[1], UIParent, p[2], p[3], p[4])
    else
        frame:SetPoint(point, UIParent, point, x, y)
    end
end

function UI.SaveFramePosition(frame, key)
    local x, y = frame:GetLeft(), frame:GetTop()
    if not x or not y or not ns.db then return end
    local scale = frame:GetEffectiveScale() / UIParent:GetEffectiveScale()
    ns.db[key] = { "TOPLEFT", "BOTTOMLEFT", x * scale, y * scale }
end

-- A dark window with a title bar that drags it; Esc closes it.
function UI.CreateWindow(name, w, h, positionKey, defaultX, defaultY, subtitleText)
    local f = CreateFrame("Frame", name, UIParent)
    f:SetSize(w, h)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    if f.SetDontSavePosition then f:SetDontSavePosition(true) end
    f:EnableMouse(true)
    f:Hide()
    AddBackdrop(f, UI.PANEL_BG, UI.PANEL_BORDER)
    if UISpecialFrames then table.insert(UISpecialFrames, name) end
    UI.ApplyFramePosition(f, positionKey, "CENTER", defaultX, defaultY)

    local bar = CreateFrame("Frame", nil, f)
    bar:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    bar:SetPoint("TOPRIGHT", f, "TOPRIGHT", -1, -1)
    bar:SetHeight(32)
    bar:EnableMouse(true)
    bar:RegisterForDrag("LeftButton")
    bar:SetScript("OnDragStart", function() f:StartMoving() end)
    bar:SetScript("OnDragStop", function()
        f:StopMovingOrSizing()
        UI.SaveFramePosition(f, positionKey)
        UI.ApplyFramePosition(f, positionKey, "CENTER", defaultX, defaultY)
    end)
    local barBg = bar:CreateTexture(nil, "BACKGROUND")
    barBg:SetAllPoints(bar)
    SetTexColor(barBg, UI.HEADER_BG)
    local line = bar:CreateTexture(nil, "ARTWORK")
    line:SetHeight(1)
    line:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 0, 0)
    line:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
    SetTexColor(line, UI.ACCENT, 0.8)

    local logo = bar:CreateTexture(nil, "ARTWORK")
    logo:SetTexture(UI.MEDIA .. "icon")
    logo:SetSize(20, 20)
    logo:SetPoint("LEFT", bar, "LEFT", 8, 0)
    local title = CreateText(bar, 14, UI.ACCENT)
    title:SetPoint("LEFT", logo, "RIGHT", 6, 0)
    title:SetText(UI.TITLE)
    if subtitleText then
        local sub = CreateText(bar, 11, UI.TEXT_DIM)
        sub:SetPoint("LEFT", title, "RIGHT", 6, -1)
        sub:SetText(subtitleText)
    end

    local close = UI.CreateFlatButton(bar, "X", 20, 20)
    close:SetPoint("RIGHT", bar, "RIGHT", -6, 0)
    close.hoverColor = UI.DANGER
    close:SetScript("OnClick", function() f:Hide() end)
    f.titleBar = bar
    f.closeButton = close
    return f
end
