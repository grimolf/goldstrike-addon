-- Goldstrike 2.0 window look: dark panel with gold accents, five tab groups, bigger default size
-- and a Size slider. Look and layout only: this file never touches scanning, buying, confirming,
-- posting or cancelling. It runs once, after the window is built, and only restyles and regroups
-- what is already there. Every button keeps its name, its click handler and its key binding.
-- Settings > "Classic look" (or /gs classic) turns the new look off after a /reload.

local ADDON, ns = ...

local WHITE = "Interface\\Buttons\\WHITE8X8"
local COL = {
  bg = { 0.071, 0.059, 0.043, 0.97 },
  header = { 0.110, 0.090, 0.067, 1 },
  card = { 0.105, 0.086, 0.064, 1 },
  line = { 0.235, 0.188, 0.122, 1 },
  edge = { 0.60, 0.48, 0.21, 1 },
  gold = { 0.88, 0.70, 0.28, 1 },
  btn = { 0.165, 0.133, 0.098, 1 },
  btnEdge = { 0.353, 0.290, 0.180, 1 },
  btnDown = { 0.110, 0.090, 0.067, 1 },
  btnOff = { 0.100, 0.086, 0.070, 1 },
  primary = { 0.235, 0.172, 0.063, 1 },
  input = { 0.043, 0.035, 0.027, 1 },
  inputEdge = { 0.290, 0.235, 0.149, 1 },
  tabText = { 0.74, 0.67, 0.55 },
  tabOn = { 1, 0.82, 0 },
}

local SIZE_MIN, SIZE_MAX, SIZE_DEFAULT = 80, 150, 115

local function Color(t, c) t:SetColorTexture(c[1], c[2], c[3], c[4] or 1) return t end

local function Tex(parent, layer, sub, c)
  local t = parent:CreateTexture(nil, layer, nil, sub)
  return Color(t, c)
end

-- A filled box in panel coordinates (x1,y1 top-left; x2,y2 bottom-right; y is negative downwards).
local function Box(parent, x1, y1, x2, y2, c, layer, sub)
  local t = Tex(parent, layer or "BACKGROUND", sub or -6, c)
  t:SetPoint("TOPLEFT", x1, y1)
  t:SetPoint("BOTTOMRIGHT", parent, "TOPLEFT", x2, y2)
  return t
end

-- A card: a slightly lighter box with a 1px edge, behind a group of controls.
local function Card(parent, x1, y1, x2, y2)
  Box(parent, x1, y1, x2, y2, COL.line, "BACKGROUND", -7)
  Box(parent, x1 + 1, y1 - 1, x2 - 1, y2 + 1, COL.card, "BACKGROUND", -6)
end

-- A bar along the bottom of a panel (where the big button lives).
local function Footer(parent, height)
  local t = Tex(parent, "BACKGROUND", -6, COL.header)
  t:SetPoint("BOTTOMLEFT", 1, 1)
  t:SetPoint("BOTTOMRIGHT", -1, 1)
  t:SetHeight(height)
  local l = Tex(parent, "BACKGROUND", -5, COL.line)
  l:SetPoint("BOTTOMLEFT", t, "TOPLEFT")
  l:SetPoint("BOTTOMRIGHT", t, "TOPRIGHT")
  l:SetHeight(1)
end

local function Edge(frame, c, size, layer)
  size = size or 1
  local top = Tex(frame, layer or "BORDER", 7, c)
  top:SetPoint("TOPLEFT") top:SetPoint("TOPRIGHT") top:SetHeight(size)
  local bottom = Tex(frame, layer or "BORDER", 7, c)
  bottom:SetPoint("BOTTOMLEFT") bottom:SetPoint("BOTTOMRIGHT") bottom:SetHeight(size)
  local left = Tex(frame, layer or "BORDER", 7, c)
  left:SetPoint("TOPLEFT") left:SetPoint("BOTTOMLEFT") left:SetWidth(size)
  local right = Tex(frame, layer or "BORDER", 7, c)
  right:SetPoint("TOPRIGHT") right:SetPoint("BOTTOMRIGHT") right:SetWidth(size)
end

local function Part(obj, key)
  if type(obj[key]) == "table" then return obj[key] end
  local name = obj.GetName and obj:GetName()
  return name and _G[name .. key] or nil
end

------------------------------------------------------------------------
-- Buttons and inputs
------------------------------------------------------------------------

-- The red panel-button art is the template's Left / Middle / Right pieces. Fade them out and use
-- the button's own normal / pushed / disabled / highlight textures instead. Those are drawn by the
-- game itself, so this adds no Lua to any click (the Buy button stays exactly as fast).
local function IsPanelButton(b)
  if b:GetObjectType() ~= "Button" then return false end
  if Part(b, "Left") and Part(b, "Right") and Part(b, "Middle") then return true end
  local n = b.GetNormalTexture and b:GetNormalTexture()
  local path = n and n.GetTexture and n:GetTexture()
  return type(path) == "string" and path:find("Panel%-Button") ~= nil
end

local function StateTex(b, setter, getter, c, inset, blend)
  b[setter](b, WHITE, blend)
  local t = b[getter](b)
  if not t then return end
  t:SetVertexColor(c[1], c[2], c[3], c[4] or 1)
  t:ClearAllPoints()
  t:SetPoint("TOPLEFT", inset, -inset)
  t:SetPoint("BOTTOMRIGHT", -inset, inset)
  if t.SetTexCoord then t:SetTexCoord(0, 1, 0, 1) end
end

local function SkinButton(b, kind)
  if b.gsSkin then return end
  b.gsSkin = kind or "normal"
  for _, key in ipairs({ "Left", "Middle", "Right" }) do
    local part = Part(b, key)
    if part then part:SetAlpha(0) end
  end
  local primary = kind == "primary"
  local inset = primary and 2 or 1
  local edge = Tex(b, "BACKGROUND", -8, primary and COL.gold or (kind == "accent" and COL.edge or COL.btnEdge))
  edge:SetAllPoints()
  StateTex(b, "SetNormalTexture", "GetNormalTexture", primary and COL.primary or COL.btn, inset)
  StateTex(b, "SetPushedTexture", "GetPushedTexture", COL.btnDown, inset)
  StateTex(b, "SetDisabledTexture", "GetDisabledTexture", COL.btnOff, inset)
  StateTex(b, "SetHighlightTexture", "GetHighlightTexture", { 1, 0.85, 0.45, primary and 0.16 or 0.10 }, inset, "ADD")
end

local function SkinInput(e)
  if e.gsSkin then return end
  local l, m, r = Part(e, "Left"), Part(e, "Middle"), Part(e, "Right")
  if not (l or m or r) then return end
  e.gsSkin = true
  for _, part in ipairs({ l, m, r }) do if part then part:SetAlpha(0) end end
  local edge = Tex(e, "BACKGROUND", -8, COL.inputEdge)
  edge:SetPoint("TOPLEFT", -6, 0)
  edge:SetPoint("BOTTOMRIGHT", 0, 0)
  local fill = Tex(e, "BACKGROUND", -7, COL.input)
  fill:SetPoint("TOPLEFT", edge, "TOPLEFT", 1, -1)
  fill:SetPoint("BOTTOMRIGHT", edge, "BOTTOMRIGHT", -1, 1)
end

-- Walk a frame and everything inside it.
local function SkinTree(frame, seen)
  seen = seen or {}
  if seen[frame] then return end
  seen[frame] = true
  local kind = frame.GetObjectType and frame:GetObjectType()
  if kind == "Button" and IsPanelButton(frame) then SkinButton(frame)
  elseif kind == "EditBox" then SkinInput(frame) end
  if frame.GetChildren then
    for _, child in ipairs({ frame:GetChildren() }) do SkinTree(child, seen) end
  end
end

------------------------------------------------------------------------
-- Window frames (main window, popup, item picker)
------------------------------------------------------------------------

-- Hide the grey Blizzard frame art (every texture the template put on the frame) and draw ours.
local function SkinFrame(frame, keep, headerHeight)
  if frame.gsSkin then return end
  frame.gsSkin = true
  keep = keep or {}
  for _, r in ipairs({ frame:GetRegions() }) do
    if r:GetObjectType() == "Texture" and not keep[r] then r:SetAlpha(0) end
  end
  for _, key in ipairs({ "NineSlice", "Inset", "Bg", "TitleBg", "TopTileStreaks" }) do
    local part = frame[key]
    if type(part) == "table" and part.SetAlpha then part:SetAlpha(0) end
  end
  local bg = Tex(frame, "BACKGROUND", -8, COL.bg)
  bg:SetAllPoints()
  if headerHeight then
    local h = Tex(frame, "BACKGROUND", -7, COL.header)
    h:SetPoint("TOPLEFT", 1, -1)
    h:SetPoint("TOPRIGHT", -1, -1)
    h:SetHeight(headerHeight)
    local l = Tex(frame, "BACKGROUND", -6, COL.line)
    l:SetPoint("TOPLEFT", h, "BOTTOMLEFT")
    l:SetPoint("TOPRIGHT", h, "BOTTOMRIGHT")
    l:SetHeight(1)
  end
  Edge(frame, COL.edge, 1, "BORDER")
  local close = frame.CloseButton or Part(frame, "CloseButton")
  if close then
    close:ClearAllPoints()
    close:SetPoint("TOPRIGHT", 1, 1)
  end
end

------------------------------------------------------------------------
-- Tab groups: Snipe | Sell (Post, Cancel) | Market (Deals, Data, Movers, Gear) | Craft | Ledger,
-- with Settings behind the gear button. The old tab buttons stay (hidden), so every tab is still
-- shown by the same f.ShowTab(i) as before.
------------------------------------------------------------------------

local GROUPS = {
  { name = "Snipe", tabs = { "Snipe" } },
  { name = "Sell", tabs = { "Sell", "Cancel" }, labels = { Sell = "Post", Cancel = "Cancel auctions" } },
  { name = "Market", tabs = { "Deals", "Data", "Movers", "Gear" } },
  { name = "Craft", tabs = { "Craft" } },
  { name = "Ledger", tabs = { "Ledger" } },
}

local function TabButton(parent, text, font, h)
  local b = CreateFrame("Button", nil, parent)
  b:SetHeight(h)
  b.text = b:CreateFontString(nil, "OVERLAY", font)
  b.text:SetPoint("CENTER", 0, 1)
  b.text:SetText(text)
  b:SetWidth(math.max(40, math.floor((b.text:GetStringWidth() or 40) + 20)))
  b.bar = Tex(b, "ARTWORK", 0, COL.gold)
  b.bar:SetPoint("BOTTOMLEFT", 6, 0)
  b.bar:SetPoint("BOTTOMRIGHT", -6, 0)
  b.bar:SetHeight(2)
  b.bar:Hide()
  local hl = b:CreateTexture(nil, "HIGHLIGHT")
  hl:SetColorTexture(1, 0.85, 0.45, 0.08)
  hl:SetAllPoints()
  return b
end

local function SetTabOn(b, on)
  local c = on and COL.tabOn or COL.tabText
  b.text:SetTextColor(c[1], c[2], c[3])
  b.bar:SetShown(on and true or false)
end

local function BuildTabs(f, db)
  local index = {}
  for i, t in ipairs(f.tabs) do index[t:GetText() or ""] = i end

  -- Any tab not in a group (a future module) gets a group of its own, so nothing is ever lost.
  local groups, used = {}, {}
  for _, g in ipairs(GROUPS) do
    local entry = { name = g.name, tabs = {}, labels = g.labels or {} }
    for _, name in ipairs(g.tabs) do
      if index[name] then entry.tabs[#entry.tabs + 1] = index[name] used[index[name]] = true end
    end
    if #entry.tabs > 0 then groups[#groups + 1] = entry end
  end
  local settings = index.Settings
  if settings then used[settings] = true end
  for i, t in ipairs(f.tabs) do
    if not used[i] then groups[#groups + 1] = { name = t:GetText() or ("Tab " .. i), tabs = { i }, labels = {} } end
  end

  local groupOf, last = {}, {}
  local x = 130
  for gi, g in ipairs(groups) do
    for _, i in ipairs(g.tabs) do groupOf[i] = gi end
    g.button = TabButton(f, g.name, "GameFontNormal", 26)
    g.button:SetPoint("TOPLEFT", x, -1)
    x = x + g.button:GetWidth() + 2
    g.button:SetScript("OnClick", function() f.ShowTab(last[gi] or g.tabs[1]) end)
    if #g.tabs > 1 then
      g.subs = {}
      local sx = 10
      for si, i in ipairs(g.tabs) do
        local name = f.tabs[i]:GetText() or ""
        local s = TabButton(f, g.labels[name] or name, "GameFontHighlightSmall", 20)
        s:SetPoint("TOPLEFT", sx, -31)
        sx = sx + s:GetWidth() + 2
        s:SetScript("OnClick", function() f.ShowTab(i) end)
        s:Hide()
        g.subs[si] = s
      end
    end
  end

  -- Gear button (Settings), left of the close button.
  local gear
  if settings then
    gear = CreateFrame("Button", nil, f)
    gear:SetSize(22, 22)
    gear:SetPoint("TOPRIGHT", -28, -3)
    gear.icon = gear:CreateTexture(nil, "ARTWORK")
    gear.icon:SetPoint("TOPLEFT", 2, -2)
    gear.icon:SetPoint("BOTTOMRIGHT", -2, 2)
    gear.icon:SetTexture("Interface\\Icons\\INV_Misc_Gear_01")
    gear.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    gear.ring = Tex(gear, "BACKGROUND", 0, COL.gold)
    gear.ring:SetAllPoints()
    gear.ring:Hide()
    local hl = gear:CreateTexture(nil, "HIGHLIGHT")
    hl:SetColorTexture(1, 0.85, 0.45, 0.2)
    hl:SetAllPoints()
    gear:SetScript("OnClick", function() f.ShowTab(settings) end)
    gear:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
      GameTooltip:SetText("Settings")
      GameTooltip:Show()
    end)
    gear:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.gsGear = gear
  end

  for _, t in ipairs(f.tabs) do t:Hide() end
  f.gsGroups = groups

  local function Update()
    local cur = db.tab
    if not f.panels[cur] then cur = 1 end
    local gi = groupOf[cur]
    if gi then last[gi] = cur end
    for i, g in ipairs(groups) do
      SetTabOn(g.button, i == gi)
      for si, s in ipairs(g.subs or {}) do
        s:SetShown(i == gi)
        SetTabOn(s, g.tabs[si] == cur)
      end
    end
    if gear then gear.ring:SetShown(cur == settings) end
    for _, t in ipairs(f.tabs) do t:Hide() end
  end

  local show = f.ShowTab
  f.ShowTab = function(i)
    show(i)
    Update()
  end
  Update()
end

------------------------------------------------------------------------
-- Cards behind each screen's groups, and one main button per screen
------------------------------------------------------------------------

local function PanelByName(f, name)
  for i, t in ipairs(f.tabs) do
    if t:GetText() == name then return f.panels[i] end
  end
end

local function Dress(f)
  local snipe = f.panels[1]
  Card(snipe, 8, -26, 632, -165)
  Box(snipe, 416, -32, 417, -118, COL.line, "BACKGROUND", -5)
  Card(snipe, 8, -167, 632, -300)
  Card(snipe, 8, -301, 632, -408)
  Footer(snipe, 102)
  if f.buy then SkinButton(f.buy, "primary") end
  if f.add then SkinButton(f.add, "accent") end

  local sell = PanelByName(f, "Sell")
  if sell then
    Card(sell, 8, -26, 632, -214)
    Box(sell, 9, -216, 631, -217, COL.line, "BACKGROUND", -5)
    Footer(sell, 46)
    if sell.post then SkinButton(sell.post, "primary") end
  end

  local cancel = PanelByName(f, "Cancel")
  if cancel then
    Card(cancel, 8, -26, 632, -306)
    Footer(cancel, 46)
    if cancel.cancel then SkinButton(cancel.cancel, "primary") end
  end

  local ledger = PanelByName(f, "Ledger")
  if ledger then
    Card(ledger, 8, -26, 632, -82)
    Card(ledger, 8, -84, 632, -338)
  end
end

------------------------------------------------------------------------
-- Size: Settings > Window size (80% to 150%), /gs size <n>
------------------------------------------------------------------------

local function ApplySize(db)
  local pct = math.floor((tonumber(db.uiSize) or SIZE_DEFAULT) + 0.5)
  pct = math.max(SIZE_MIN, math.min(SIZE_MAX, pct))
  local ui = ns.GetUI()
  -- Never bigger than the screen: on a small screen (or a big UI scale) the top sizes stop at what fits.
  local screen = UIParent and UIParent:GetHeight() or 0
  local h = ui and ui:GetHeight() or 0
  if screen > 0 and h > 0 then
    local fit = math.floor(screen * 0.98 / h * 100 / 5) * 5
    if fit >= SIZE_MIN and pct > fit then pct = fit end
  end
  db.uiSize = pct
  if ui then ui:SetScale(pct / 100) end
  if GoldstrikePopup then GoldstrikePopup:SetScale(pct / 100) end
  return pct
end
ns.ApplySize = ApplySize

local function BuildSizeControls(f, db)
  local p = PanelByName(f, "Settings")
  if not p then return end
  ns.Label(p, "Window size", 14, -404, "GameFontNormal")
  ns.Label(p, "Size", 14, -428)
  local value = ns.Label(p, "", 262, -428, "GameFontHighlight")

  local slider = CreateFrame("Slider", "GoldstrikeSizeSlider", p)
  slider:SetOrientation("HORIZONTAL")
  slider:SetSize(170, 16)
  slider:SetPoint("TOPLEFT", 82, -426)
  slider:SetMinMaxValues(SIZE_MIN, SIZE_MAX)
  slider:SetValueStep(5)
  if slider.SetObeyStepOnDrag then slider:SetObeyStepOnDrag(true) end
  local track = Tex(slider, "BACKGROUND", 0, COL.inputEdge)
  track:SetPoint("LEFT")
  track:SetPoint("RIGHT")
  track:SetHeight(4)
  slider:SetThumbTexture(WHITE)
  local thumb = slider:GetThumbTexture()
  if thumb then
    thumb:SetVertexColor(COL.gold[1], COL.gold[2], COL.gold[3], 1)
    thumb:SetSize(10, 16)
  end

  local function Show(pct) value:SetText(("%d%%"):format(pct)) end
  local function Set(pct)
    db.uiSize = pct
    pct = ApplySize(db) -- clamps to 80-150 and resizes the window
    slider.gsSetting = true
    slider:SetValue(pct)
    slider.gsSetting = nil
    Show(pct)
  end
  slider:SetValue(db.uiSize)
  Show(db.uiSize)
  -- The window is resized when you let go, so it doesn't jump under the mouse while you drag.
  slider:SetScript("OnValueChanged", function(self, v)
    if self.gsSetting then return end
    local pct = math.floor(v / 5 + 0.5) * 5
    Show(pct)
    self.gsPending = pct
  end)
  slider:SetScript("OnMouseUp", function(self)
    if self.gsPending then Set(self.gsPending) self.gsPending = nil end
  end)
  slider:EnableMouseWheel(true)
  slider:SetScript("OnMouseWheel", function(_, delta) Set(db.uiSize + (delta > 0 and 5 or -5)) end)

  local minus = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  minus:SetSize(22, 20) minus:SetPoint("TOPLEFT", 300, -425) minus:SetText("-")
  minus:SetScript("OnClick", function() Set(db.uiSize - 5) end)
  local plus = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  plus:SetSize(22, 20) plus:SetPoint("LEFT", minus, "RIGHT", 2, 0) plus:SetText("+")
  plus:SetScript("OnClick", function() Set(db.uiSize + 5) end)
  local reset = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  reset:SetSize(60, 20) reset:SetPoint("LEFT", plus, "RIGHT", 2, 0) reset:SetText("Default")
  reset:SetScript("OnClick", function() Set(SIZE_DEFAULT) end)

  local classic = ns.Check(p, "Classic look (the old window; takes effect after /reload)", 14, -452, "classicLook")
  classic:HookScript("OnClick", function(self)
    ns.Print(self:GetChecked() and "Classic look is on after /reload." or "New look is on after /reload.")
  end)
  f.gsSize = { slider = slider, set = Set }
end

------------------------------------------------------------------------
-- Wiring: runs after every other window hook (this file loads last)
------------------------------------------------------------------------

table.insert(ns.uiHooks, function(f)
  local db = ns.GetDB()
  if db.uiSize == nil then db.uiSize = SIZE_DEFAULT end
  ApplySize(db)
  BuildSizeControls(f, db)
  if db.classicLook then return end

  local keep = {}
  if f.flash then keep[f.flash] = true end
  SkinFrame(f, keep, 28)
  if f.title then
    f.title:ClearAllPoints()
    f.title:SetPoint("TOPLEFT", 32, -8)
    f.title:SetFontObject("GameFontNormalLarge")
    local coin = f:CreateTexture(nil, "ARTWORK")
    coin:SetSize(18, 18)
    coin:SetPoint("TOPLEFT", 9, -6)
    coin:SetTexture("Interface\\Icons\\INV_Misc_Coin_01")
    coin:SetTexCoord(0.08, 0.92, 0.08, 0.92)
  end
  if f.matches then SkinFrame(f.matches, nil, nil) end
  if GoldstrikePopup then SkinFrame(GoldstrikePopup, nil, 24) end

  BuildTabs(f, db)
  Dress(f)
  SkinTree(f)
  if GoldstrikePopup then SkinTree(GoldstrikePopup) end
end)

local baseCmd = SlashCmdList.GOLDSTRIKE
SlashCmdList.GOLDSTRIKE = function(msg)
  local cmd, rest = (msg or ""):match("^(%S*)%s*(.-)%s*$")
  cmd = (cmd or ""):lower()
  local db = ns.GetDB()
  if cmd == "size" and db then
    local n = tonumber((rest or ""):match("%d+"))
    local ui = ns.GetUI()
    if n and ui and ui.gsSize then ui.gsSize.set(n)
    elseif n then db.uiSize = n ApplySize(db) end
    return ns.Print(("Window size %d%% (%d-%d). /gs size <n> to change."):format(db.uiSize or SIZE_DEFAULT, SIZE_MIN, SIZE_MAX))
  end
  if cmd == "classic" and db then
    db.classicLook = not db.classicLook
    return ns.Print((db.classicLook and "Classic look" or "New look") .. " is on after /reload.")
  end
  baseCmd(msg)
  if cmd == "help" then ns.Print("/gs size <80-150> (window size) | /gs classic (old look, after /reload)") end
end
