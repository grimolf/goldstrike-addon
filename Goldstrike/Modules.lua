-- Goldstrike modules: tooltips, full scan + price history chart, lists, ledger + budget guard,
-- crafting, settings, minimap button and docking. Every buy, post and cancel still needs its own press.

local ADDON, ns = ...
local Print, Money, ParseMoney = ns.Print, ns.Money, ns.ParseMoney
local GetItemInfo = ns.GetItemInfo
local db

local function Now() return time() end
local function Refresh() ns.Refresh() end

local function Button(parent, text, w, h, x, y, onClick)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(w, h)
  b:SetPoint("TOPLEFT", x, y)
  b:SetText(text)
  b:SetScript("OnClick", onClick)
  return b
end

-- Label a Deals / Gear Buy button with what its next click will do.
function ns.SetQuickButton(b, id)
  local state, d = ns.QuickState(id)
  if state == "confirm" then b:SetText("Confirm")
  elseif state == "buy" then b:SetText(Money(d.unit))
  elseif state == "searching" or state == "busy" then b:SetText("...")
  else b:SetText("Buy") end
  b:SetEnabled(ns.IsAHOpen() and state ~= "searching" and state ~= "busy")
end

------------------------------------------------------------------------
-- Ledger data (needed by tooltips, so defined first)
------------------------------------------------------------------------

-- Profit only counts sales with a known quantity (each sold unit costs your average buy price),
-- minus the deposits you paid posting that item. Sales of items never bought through Goldstrike are
-- "other sales", not flip profit. (Before 1.7.0, sales with an unknown quantity added revenue
-- with no cost, which made profit look too high.)
-- 2.0.1: every new ledger entry carries the character that made it (e.who = "Name-Realm"). Entries from
-- before 2.0.1 have none; they show under "Older entries" until you give them to a character.
local function Who()
  local name = UnitName and UnitName("player") or "?"
  local realm = GetRealmName and GetRealmName() or "?"
  return name .. "-" .. realm
end
ns.Who = Who

-- Does entry e belong to the ledger view? view: nil/"all" = every entry, "old" = entries with no
-- character, anything else = that character's entries.
local function InView(e, view)
  if not view or view == "all" then return true end
  if view == "old" then return e.who == nil end
  return e.who == view
end
ns.InView = InView

-- A sale's unit count is known only when it is above 0. Before 2.0.1 every sale was logged with 0 units
-- (the wrong field of the sale mail was read), so those sales have money but no unit count.
local function KnownQty(e) return e.qty and e.qty > 0 end

-- Average cost always uses every character's buys, so cloth bought on one character and sold on
-- another is costed at what you paid for it.
local function Stats(id, view)
  local st = { bought = 0, spent = 0, sold = 0, soldKnown = 0, revenue = 0, revKnown = 0, revUnknown = 0, salesUnknown = 0, fees = 0 }
  local allBought, allSpent = 0, 0
  for _, e in ipairs(db.log) do
    if e.id == id then
      if e.k == "buy" then allBought, allSpent = allBought + (e.qty or 0), allSpent + e.total end
      if InView(e, view) then
        if e.k == "buy" then
          st.bought, st.spent = st.bought + e.qty, st.spent + e.total
        elseif e.k == "sell" then
          st.revenue = st.revenue + e.total
          if KnownQty(e) then st.sold, st.soldKnown, st.revKnown = st.sold + e.qty, st.soldKnown + 1, st.revKnown + e.total
          else st.revUnknown, st.salesUnknown = st.revUnknown + e.total, st.salesUnknown + 1 end
        elseif e.k == "fee" then
          st.fees = st.fees + e.total
        end
      end
    end
  end
  st.allBought = allBought
  st.avg = allBought > 0 and math.floor(allSpent / allBought) or nil
  st.profit = (st.avg and st.sold > 0) and (st.revKnown - st.avg * st.sold - st.fees) or nil
  return st
end
ns.LedgerStats = Stats

function ns.LogFee(id, amt)
  if not (db and id and amt and amt > 0) then return end
  db.log[#db.log + 1] = { t = Now(), k = "fee", id = id, total = amt, who = Who() }
end

local function LogBuy(id, qty, total)
  db.log[#db.log + 1] = { t = Now(), k = "buy", id = id, qty = qty, total = total, who = Who() }
end

function ns.AvgCost(id) return Stats(id).avg end

local function PruneFinds(list, id, qty)
  for i = #(list or {}), 1, -1 do
    local d = list[i]
    if d.id == id then
      d.qty = d.qty - qty
      if d.qty <= 0 then table.remove(list, i) end
    end
  end
end

-- A fresh search of a Deals / Gear item: update or drop its row.
local function SyncFind(list, id, qty, low)
  for i = #(list or {}), 1, -1 do
    local d = list[i]
    if d.id == id then
      if qty <= 0 then
        table.remove(list, i)
      else
        local unitValue = d.vendor or math.floor(d.normal * 0.95)
        d.qty, d.low = qty, low
        d.profit = (d.vendor and d.vendor * qty or unitValue * qty) - low * qty
      end
    end
  end
end

-- A price check (Refresh list button): recount what's still listed under each row's buy price.
function ns.OnPriceCheck(id, rows)
  local touched = false
  for _, list in ipairs({ db.finds or {}, db.vendorFinds or {} }) do
    for i = #list, 1, -1 do
      local d = list[i]
      if d.id == id then
        touched = true
        local limit = d.vendor and (d.vendor - 1) or math.floor(d.normal * (db.dealPct or 70) / 100)
        local qty, cost, low, high = 0, 0, nil, nil
        for _, r in ipairs(rows) do
          if r[1] <= limit then
            qty, cost = qty + r[2], cost + r[1] * r[2]
            low, high = math.min(low or r[1], r[1]), math.max(high or r[1], r[1])
          end
        end
        if qty <= 0 then
          table.remove(list, i)
        else
          d.qty, d.low, d.high = qty, low, high
          d.profit = d.vendor and (d.vendor * qty - cost) or (math.floor(d.normal * 0.95) * qty - cost - qty * (db.depositRisk or 1))
        end
      end
    end
  end
  if db.gearLows and db.gearLows[id] then
    local low
    for _, r in ipairs(rows) do if r[2] == 1 then low = math.min(low or r[1], r[1]) end end
    db.gearLows[id] = low
    db.gearAt = Now()
    touched = true
  end
  if touched then Refresh() end
end

function ns.OnQuickResult(t, qty, low)
  SyncFind(db.finds, t.itemID, qty, low)
  SyncFind(db.vendorFinds, t.itemID, qty, low)
  if t.tag == "gear" and db.gearLows then
    if qty <= 0 then db.gearLows[t.itemID] = nil else db.gearLows[t.itemID] = low end
    db.gearAt = Now()
  end
  if qty <= 0 then
    Print(("%s: those listings are gone (someone else bought them). Removed from the list."):format(t.name or t.itemID))
  end
end

function ns.OnBought(t, qty, total)
  LogBuy(t.itemID, qty, total)
  t.spent = (t.spent or 0) + total
  -- Bought deals leave the Deals / Gear lists.
  PruneFinds(db.finds, t.itemID, qty)
  PruneFinds(db.vendorFinds, t.itemID, qty)
  if t.tag == "gear" and db.gearLows then db.gearLows[t.itemID] = nil db.gearAt = Now() end
  if t.tag == "vendor" then db.vendorFlip[t.itemID] = (db.vendorFlip[t.itemID] or 0) + qty end
end

-- Budget guard, checked before every purchase.
function ns.CanBuy(t, cost)
  cost = cost or 0
  if (db.reserve or 0) > 0 and GetMoney() - cost < db.reserve then
    return false, ("Blocked: buying would drop you below your %s reserve."):format(Money(db.reserve))
  end
  if (db.maxSpend or 0) > 0 and (t.spent or 0) + cost > db.maxSpend then
    return false, ("Blocked: %s would pass the %s spend limit for this target."):format(t.name or "this item", Money(db.maxSpend))
  end
  return true
end

-- AH sale mails: log a sale when its money is taken. The amount is the money actually in the mail
-- (sale price minus the AH cut, plus the deposit refund).
-- 2.0.3: a sale is logged only when its gold actually arrives. Before 2.0.3 a sale was logged when the
-- take was asked for, and "Open all" (or a quick second click) could ask twice for the same mail while
-- its money still showed, so some sales were logged twice. The server pays a mail once, so tying each
-- entry to a gold arrival logs every mail exactly once, also when several identical mails are emptied.
local invoices = {}
local function ReadInvoice(i)
  -- Returns: invoiceType, itemName, playerName, bid, buyout, deposit, consignment, moneyDelay, etaHour,
  -- etaMin, count. Before 2.0.1 Goldstrike read etaMin (always 0 for a finished sale) as the unit count.
  local kind, itemName, _, bid, _, deposit, consignment, _, _, _, count = GetInboxInvoiceInfo(i)
  if kind == "seller" and itemName and bid then
    if not (count and count > 0) and GetInboxHeaderInfo then
      -- Fallback: a stack sale's subject ends in "(20)".
      local subject = select(4, GetInboxHeaderInfo(i))
      count = type(subject) == "string" and tonumber(subject:match("%((%d+)%)%s*$")) or nil
    end
    return { name = itemName, total = bid + (deposit or 0) - (consignment or 0), qty = (count and count > 0) and count or nil, bid = bid }
  end
end
local function SnapshotMail()
  wipe(invoices)
  if not GetInboxNumItems then return end
  for i = 1, GetInboxNumItems() do invoices[i] = ReadInvoice(i) end
end

local SALE_WAIT = 30          -- seconds a take may wait for its gold
local pendingSales, lastMoney = {}, nil
local function CurMoney() return GetMoney and GetMoney() or 0 end

local function WriteSale(p)
  local id = db.names[p.name:lower()] or ns.ResolveItem(p.name)
  db.log[#db.log + 1] = { t = Now(), k = "sell", id = id, name = p.name, qty = p.qty, total = p.amt, who = Who() }
  Print(("Sale logged: %s%s for %s (after AH cut)."):format(p.qty and (p.qty .. " x ") or "", p.name, Money(p.amt)))
end

local function DropStale()
  local now = GetTime()
  for j = #pendingSales, 1, -1 do
    if now - pendingSales[j].at > SALE_WAIT then table.remove(pendingSales, j) end
  end
end

local function LogSale(i)
  if not db then return end
  local v = ReadInvoice(i) or invoices[i]
  if not v then return end
  -- Only a mail that still holds money: its invoice stays after the money is taken.
  local money = select(5, GetInboxHeaderInfo(i))
  if money ~= nil and money <= 0 then return end
  local amt = (money and money > 0) and money or v.total
  if not (amt and amt > 0) then return end
  DropStale()
  if not lastMoney then lastMoney = CurMoney() end
  -- A second ask for the same mail just waits here too; it gets no gold, so it is never logged.
  if #pendingSales < 200 then
    pendingSales[#pendingSales + 1] = { amt = amt, name = v.name, qty = v.qty, at = GetTime() }
  end
end
if TakeInboxMoney then hooksecurefunc("TakeInboxMoney", LogSale) end
if AutoLootMailItem then hooksecurefunc("AutoLootMailItem", LogSale) end

local function OnMoney()
  local now = CurMoney()
  local delta = now - (lastMoney or now)
  lastMoney = now
  if not db or delta <= 0 or #pendingSales == 0 then return end
  DropStale()
  -- The waiting take whose amount matches this gold exactly (oldest first).
  for j, p in ipairs(pendingSales) do
    if p.amt == delta then
      table.remove(pendingSales, j)
      WriteSale(p)
      return
    end
  end
  -- Several takes answered at once: the oldest waiting takes that add up to it exactly.
  local sum = 0
  for j, p in ipairs(pendingSales) do
    sum = sum + p.amt
    if sum == delta then
      for _ = 1, j do WriteSale(table.remove(pendingSales, 1)) end
      return
    end
    if sum > delta then return end
  end
end
local moneyEv = CreateFrame("Frame")
moneyEv:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_MONEY" then OnMoney() else lastMoney = CurMoney() end
end)
pcall(moneyEv.RegisterEvent, moneyEv, "PLAYER_MONEY")
pcall(moneyEv.RegisterEvent, moneyEv, "PLAYER_ENTERING_WORLD")



------------------------------------------------------------------------
-- Item tooltips
------------------------------------------------------------------------

local function AddTooltipLines(tt, id)
  if not (db and id) then return end
  local mkt, low, st = ns.Market(id), db.lastLow[id], Stats(id)
  local vendor = select(11, GetItemInfo(id))
  if not (mkt or low or st.bought > 0 or (vendor and vendor > 0)) then return end
  tt:AddLine(" ")
  tt:AddLine("|cff33ff99Goldstrike|r")
  if mkt then tt:AddDoubleLine("Market (24h median)", Money(mkt), 1, 1, 1, 1, 1, 1) end
  if low and low.p then
    local mins = math.floor((Now() - low.t) / 60)
    tt:AddDoubleLine(("Lowest other seller (%dm ago)"):format(mins), Money(low.p), 1, 1, 1, 1, 1, 1)
  end
  if st.avg then tt:AddDoubleLine(("Your avg buy (%d bought)"):format(st.bought), Money(st.avg), 1, 1, 1, 1, 1, 1) end
  if vendor and vendor > 0 then tt:AddDoubleLine("Vendor sell", Money(vendor), 1, 1, 1, 1, 1, 1) end
  tt:Show()
end

if TooltipDataProcessor and Enum and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
    if tt == GameTooltip or tt == ItemRefTooltip then AddTooltipLines(tt, data and data.id) end
  end)
else
  local function Hook(tt)
    tt:HookScript("OnTooltipSetItem", function(self)
      local _, link = self:GetItem()
      AddTooltipLines(self, link and tonumber(link:match("item:(%d+)")))
    end)
  end
  Hook(GameTooltip)
  if ItemRefTooltip then Hook(ItemRefTooltip) end
end

------------------------------------------------------------------------
-- Full AH scan (respects the game's ~15 min cooldown)
------------------------------------------------------------------------

local full = { state = "idle" }

------------------------------------------------------------------------
-- Great-deals finder: during a full scan, compare every listing with the item's
-- normal price (median of its earlier samples) and keep the 10 biggest profits.
------------------------------------------------------------------------

local DEAL_TOP = 10
local MIN_HISTORY = 5          -- samples needed before an item's normal price is trusted
local MIN_HISTORY_AGE = 6 * 3600 -- and they must span at least 6 hours
local MIN_NORMAL = 5           -- ignore items normally worth under 5c (noise)

-- Normal price before this scan, or nil if the history is too thin to trust.
local function NormalPrice(id)
  local h = db.history[id]
  if not h or #h < MIN_HISTORY then return nil end
  if Now() - h[1].t < MIN_HISTORY_AGE then return nil end
  local m = ns.Market(id)
  if not m or m < MIN_NORMAL or m > ns.SANE_MAX then return nil end
  -- Also distrust a "normal" price over 1000x what a vendor pays (and over 10g): placeholder listings.
  local vendor = select(11, GetItemInfo(id))
  if vendor and vendor > 0 and m > vendor * 1000 and m > 100000 then return nil end
  return m
end

local function DealThreshold() return (db.dealPct or 70) / 100 end

local function BuildFinds(cands)
  local list = {}
  local risk = db.depositRisk or 1
  for id, c in pairs(cands) do
    local profit = c.qty * math.floor(c.normal * 0.95) - c.cost - c.qty * risk
    if profit > 0 then
      list[#list + 1] = { id = id, low = c.low, high = c.high, normal = c.normal, qty = c.qty, cost = c.cost, profit = profit,
        listings = c.listings, seen = c.seen }
    end
  end
  table.sort(list, function(a, b) return a.profit > b.profit end)
  for i = #list, DEAL_TOP + 1, -1 do list[i] = nil end
  return list
end

-- Vendor flips: listings you can buy and sell straight to a vendor for more (no AH cut or deposit).
local function BuildVendorFinds(vc)
  local list = {}
  for id, c in pairs(vc) do
    if c.profit > 0 then
      list[#list + 1] = { id = id, low = c.low, high = c.high, vendor = c.vendor, qty = c.qty, cost = c.cost, profit = c.profit }
    end
  end
  table.sort(list, function(a, b) return a.profit > b.profit end)
  for i = #list, DEAL_TOP + 1, -1 do list[i] = nil end
  return list
end

local function FinishScan(lows, cands, vcands, levels)
  if levels and ns.RecordMoves then
    local ok, err = pcall(ns.RecordMoves, levels)
    if not ok then Print("Movers: could not process this scan (" .. tostring(err) .. ")") end
  end
  db.finds = BuildFinds(cands or {})
  db.vendorFinds = BuildVendorFinds(vcands or {})
  db.findsAt = Now()
  local n = 0
  for id, p in pairs(lows) do
    ns.RecordPrice(id, p)
    n = n + 1
  end
  db.lastFullScan = Now()
  full.state, ns.scanLock = "idle", nil
  Print(("Full scan done: prices recorded for %d items. %d great deals and %d vendor flips found (Deals tab)."):format(
    n, #db.finds, #db.vendorFinds))
  Refresh()
end

-- Walk the results in chunks so the game doesn't freeze.
local function ProcessResults(total, getRow)
  local lows, i = {}, 0
  local levels = {} -- levels[id][unitPrice] = units listed at that price (for the Movers tab)
  local normals, cands = {}, {}
  local vendors, vcands = {}, {}
  local gear, gearLows = {}, {}
  local cut = DealThreshold()
  local me = UnitName and UnitName("player")
  full.state = "processing"
  local function Step()
    local stop = math.min(i + 1500, total)
    for k = i, stop - 1 do
      local id, count, buyout, owner = getRow(k)
      if id and buyout and buyout > 0 and buyout / math.max(count or 1, 1) <= ns.SANE_MAX then
        count = math.max(count or 1, 1)
        local unit = math.floor(buyout / count)
        if not lows[id] or unit < lows[id] then lows[id] = unit end
        local lv = levels[id]
        if not lv then lv = {} levels[id] = lv end
        lv[unit] = (lv[unit] or 0) + count
        -- Deal check (normal price looked up once per item, before this scan is recorded)
        local normal = normals[id]
        if normal == nil then normal = NormalPrice(id) or false normals[id] = normal end
        if normal and unit <= normal * cut and owner ~= me and not (owner and ns.IsIgnored(owner)) then
          local c = cands[id]
          if not c then c = { normal = normal, qty = 0, cost = 0, listings = 0 } cands[id] = c end
          c.qty, c.cost, c.listings = c.qty + count, c.cost + buyout, c.listings + 1
          c.low, c.high = math.min(c.low or unit, unit), math.max(c.high or unit, unit)
        end
        -- Vendor flip check (vendor price looked up once per item)
        local vendor = vendors[id]
        if vendor == nil then
          local nm, _, _, _, _, _, _, _, equipLoc, _, sell = GetItemInfo(id)
          if not nm and C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
          vendor = sell or false
          vendors[id] = vendor
          if equipLoc and equipLoc ~= "" then gear[id] = true end
        end
        if gear[id] and (not gearLows[id] or unit < gearLows[id]) and owner ~= me then gearLows[id] = unit end
        if vendor and vendor > 0 and unit < vendor and owner ~= me then
          local v = vcands[id]
          if not v then v = { vendor = vendor, qty = 0, cost = 0, profit = 0 } vcands[id] = v end
          v.qty, v.cost, v.profit = v.qty + count, v.cost + buyout, v.profit + (vendor * count - buyout)
          v.low, v.high = math.min(v.low or unit, unit), math.max(v.high or unit, unit)
        end
      end
    end
    i = stop
    full.progress = ("%d / %d"):format(i, total)
    Refresh()
    if i < total then C_Timer.After(0, Step) else
      db.gearLows, db.gearAt = gearLows, Now()
      FinishScan(lows, cands, vcands, levels)
    end
  end
  Step()
end

function ns.StartFullScan()
  if not ns.IsAHOpen() then return Print("Open the Auction House first.") end
  if full.state ~= "idle" then return end
  if ns.IsBusy() then return Print("Wait a second for the current search or purchase to finish, then try again.") end
  if ns.MODERN then
    full.state, ns.scanLock = "waiting", true
    C_AuctionHouse.ReplicateItems()
  else
    local _, canAll = CanSendAuctionQuery()
    if not canAll then return Print("The game only allows a full scan every 15 minutes. Try again later.") end
    full.state, ns.scanLock = "waiting", true
    QueryAuctionItems("", nil, nil, 0, false, nil, true)
  end
  full.started = Now()
  local started = full.started
  -- If the game never sends results, unpause sniping after 2 minutes.
  C_Timer.After(120, function()
    if full.state == "waiting" and full.started == started then
      full.state, ns.scanLock = "idle", nil
      Print("Full scan got no reply from the AH. Sniping resumed; try again later.")
      Refresh()
    end
  end)
  Print("Full scan started. Sniping pauses until it finishes.")
  Refresh()
end

local function OnReplicate()
  if full.state ~= "waiting" then return end
  ProcessResults(C_AuctionHouse.GetNumReplicateItems(), function(k)
    local _, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, id = C_AuctionHouse.GetReplicateItemInfo(k)
    -- Bulk (commodity) rows report the price PER UNIT with a quantity, so make it a total like other rows.
    -- (1.4.3 and earlier divided it again, e.g. 444 at 3s each read as 0c.)
    if buyout and count and count > 1 then buyout = buyout * count end
    return id, count, buyout, owner
  end)
end

local function OnLegacyList()
  if full.state ~= "waiting" then return end
  ProcessResults(GetNumAuctionItems("list"), function(k)
    local _, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, id = GetAuctionItemInfo("list", k + 1)
    return id, count, buyout, owner
  end)
end

------------------------------------------------------------------------
-- Lists: named target lists, import/export, Auctionator import
------------------------------------------------------------------------

local function ListNames()
  local names = {}
  for name in pairs(db.lists) do names[#names + 1] = name end
  table.sort(names)
  return names
end

local function UseList(name)
  if not db.lists[name] then return end
  ns.ClearDeals()
  db.activeList = name
  db.targets = db.lists[name]
  Refresh()
end

local function Opt(v) return v and tostring(v) or "" end
local function Num(v) return v ~= "" and tonumber(v) or nil end

local function ExportList(name)
  local parts = { "GS1", name }
  for _, t in ipairs(db.lists[name] or {}) do
    parts[#parts + 1] = table.concat({ t.itemID, Opt(t.min), Opt(t.max), Opt(t.maxPct), Opt(t.sell), Opt(t.sellPct),
      Opt(t.margin), Opt(t.amount), t.priority and "1" or "" }, ",")
  end
  return table.concat(parts, "^")
end

local function UniqueName(base)
  local name, n = base, 2
  while db.lists[name] do name, n = base .. " " .. n, n + 1 end
  return name
end

local function ImportText(text)
  text = ns.Trim(text)
  if text == "" then return end
  local parts = {}
  for part in (text .. "^"):gmatch("(.-)%^") do parts[#parts + 1] = part end
  local list, added, unknown = {}, 0, 0
  local name
  local native = parts[1] == "GS1" or parts[1] == "FS1" -- FS1 = lists exported by FlipSniper
  if native then
    name = UniqueName(parts[2] ~= "" and parts[2] or "Imported")
    for i = 3, #parts do
      local f = {}
      for v in (parts[i] .. ","):gmatch("(.-),") do f[#f + 1] = v end
      local id = tonumber(f[1])
      if id then
        list[#list + 1] = { itemID = id, name = GetItemInfo(id) or ("item " .. id), min = Num(f[2]) or 0, max = Num(f[3]),
          maxPct = Num(f[4]), sell = Num(f[5]), sellPct = Num(f[6]), margin = Num(f[7]), amount = Num(f[8]) or 1,
          priority = f[9] == "1" or nil, bought = 0 }
        added = added + 1
      end
    end
  else
    -- Auctionator shopping list: Name^"Item one";;filters^"Item two"...
    name = UniqueName((parts[1] ~= "" and parts[1] or "Auctionator") .. " (Auctionator)")
    for i = 2, #parts do
      local term = parts[i]:match('^"([^"]+)"') or parts[i]:match("^([^;]+)")
      term = term and ns.Trim(term)
      if term and term ~= "" then
        local id, nm = ns.ResolveItem(term)
        if id then
          list[#list + 1] = { itemID = id, name = nm, min = 1, maxPct = 80, amount = 20, bought = 0 }
          added = added + 1
        else
          unknown = unknown + 1
        end
      end
    end
  end
  db.lists[name] = list
  UseList(name)
  Print(("Imported %d targets into list \"%s\"."):format(added, name))
  if unknown > 0 then
    Print(("%d names weren't known yet. Add them by typing their name with the AH open."):format(unknown))
  end
  if not native and added > 0 then
    Print("Auctionator lists carry no prices: imported targets use max 80% of market and amount 20. Click one to edit.")
  end
end

------------------------------------------------------------------------
-- Seller ignore list
------------------------------------------------------------------------

function ns.IsIgnored(name)
  if not (db and name) then return false end
  name = name:lower()
  return db.ignore[name] or db.ignore[(name:gsub("%-.*$", ""))] or false
end

------------------------------------------------------------------------
-- Crafting: capture recipes when a profession window is open
------------------------------------------------------------------------

local DIFF_MODERN = { [0] = "optimal", [1] = "medium", [2] = "easy", [3] = "trivial" }

local function CaptureRecipes()
  local prof, list, skill = nil, {}, nil
  if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
    local base = C_TradeSkillUI.GetBaseProfessionInfo and C_TradeSkillUI.GetBaseProfessionInfo()
    prof = base and base.professionName
    if base then skill = { base.skillLevel, base.maxSkillLevel } end
    for _, rid in ipairs(C_TradeSkillUI.GetAllRecipeIDs() or {}) do
      local info = C_TradeSkillUI.GetRecipeInfo(rid)
      local sch = info and info.learned and C_TradeSkillUI.GetRecipeSchematic(rid, false)
      if sch and sch.outputItemID then
        local reagents = {}
        for _, slot in ipairs(sch.reagentSlotSchematics or {}) do
          local basic = not (Enum and Enum.CraftingReagentType) or slot.reagentType == Enum.CraftingReagentType.Basic
          if basic and slot.reagents and slot.reagents[1] and slot.reagents[1].itemID then
            reagents[#reagents + 1] = { id = slot.reagents[1].itemID, n = slot.quantityRequired or 1 }
          end
        end
        list[#list + 1] = { name = info.name, out = sch.outputItemID, made = sch.quantityMin or 1, reagents = reagents,
          diff = DIFF_MODERN[info.relativeDifficulty] }
      end
    end
  elseif GetNumTradeSkills then
    local rank, maxRank
    if GetTradeSkillLine then prof, rank, maxRank = GetTradeSkillLine() end
    if rank then skill = { rank, maxRank } end
    for i = 1, GetNumTradeSkills() do
      local name, kind = GetTradeSkillInfo(i)
      local link = GetTradeSkillItemLink(i)
      local out = link and tonumber(link:match("item:(%d+)"))
      if name and kind ~= "header" and out then
        local reagents = {}
        for j = 1, GetTradeSkillNumReagents(i) do
          local _, _, count = GetTradeSkillReagentInfo(i, j)
          local rlink = GetTradeSkillReagentItemLink(i, j)
          local rid = rlink and tonumber(rlink:match("item:(%d+)"))
          if rid then reagents[#reagents + 1] = { id = rid, n = count or 1 } end
        end
        list[#list + 1] = { name = name, out = out, made = (GetTradeSkillNumMade(i)) or 1, reagents = reagents, diff = kind }
      end
    end
  end
  if prof and prof ~= "" and prof ~= "UNKNOWN" and #list > 0 then
    db.recipes[prof] = list
    db.recipeSkill[prof] = skill
    db.craftProf = db.craftProf or prof
    Refresh()
  end
end

local function PriceOf(id)
  local m = ns.Market(id)
  if m then return m end
  local l = db.lastLow[id]
  return l and l.p
end

-- Chance of a skill point per craft, by recipe colour.
local SKILLUP = { optimal = 1, medium = 0.75, easy = 0.25 }
local DIFF_COLOR = { optimal = "|cffff8040", medium = "|cffffff00", easy = "|cff40c040", trivial = "|cff808080" }

-- Leveling: recipes that still give skill, cheapest per point first. Net cost = reagents minus what
-- the result sells for (after the 5% cut), so profitable skill-ups cost nothing.
local function LevelRows(prof)
  local rows = {}
  for _, r in ipairs(db.recipes[prof] or {}) do
    local chance = SKILLUP[r.diff or ""]
    if chance then
      local cost, missing = 0, false
      for _, rg in ipairs(r.reagents) do
        local p = PriceOf(rg.id)
        if p then cost = cost + p * rg.n else missing = true end
      end
      local val = PriceOf(r.out)
      local back = val and math.floor(val * r.made * 0.95) or 0
      local net = math.max(0, cost - back)
      rows[#rows + 1] = { r = r, cost = cost, missing = missing, value = back, net = net, perPoint = math.floor(net / chance) }
    end
  end
  table.sort(rows, function(a, b)
    if a.missing ~= b.missing then return not a.missing end
    return a.perPoint < b.perPoint
  end)
  return rows
end

local function CraftRows(prof)
  local rows = {}
  for _, r in ipairs(db.recipes[prof] or {}) do
    local cost, missing = 0, false
    for _, rg in ipairs(r.reagents) do
      local p = PriceOf(rg.id)
      if p then cost = cost + p * rg.n else missing = true end
    end
    local val = PriceOf(r.out)
    local value = val and math.floor(val * r.made * 0.95) or nil
    rows[#rows + 1] = { r = r, cost = cost, missing = missing, value = value,
      profit = (value and not missing) and (value - cost) or nil }
  end
  table.sort(rows, function(a, b)
    if (a.profit ~= nil) ~= (b.profit ~= nil) then return a.profit ~= nil end
    return (a.profit or 0) > (b.profit or 0)
  end)
  return rows
end

------------------------------------------------------------------------
-- Minimap button and docking
------------------------------------------------------------------------

local mini
local function PlaceMini()
  local a = math.rad(db.minimapAngle or 200)
  mini:ClearAllPoints()
  mini:SetPoint("CENTER", Minimap, "CENTER", 80 * math.cos(a), 80 * math.sin(a))
end

local function BuildMinimap()
  if not Minimap then return end
  mini = CreateFrame("Button", "GoldstrikeMinimapButton", Minimap)
  mini:SetSize(31, 31)
  mini:SetFrameStrata("MEDIUM")
  mini:SetFrameLevel(8)
  local icon = mini:CreateTexture(nil, "BACKGROUND")
  icon:SetTexture("Interface\\Icons\\INV_Misc_Coin_02")
  icon:SetSize(20, 20)
  icon:SetPoint("CENTER")
  local border = mini:CreateTexture(nil, "OVERLAY")
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetSize(53, 53)
  border:SetPoint("TOPLEFT")
  mini:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  mini:RegisterForDrag("LeftButton")
  mini:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local cx, cy = GetCursorPosition()
      local s = Minimap:GetEffectiveScale()
      db.minimapAngle = math.deg(math.atan2(cy / s - my, cx / s - mx))
      PlaceMini()
    end)
  end)
  mini:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  mini:SetScript("OnClick", function()
    local ui = ns.GetUI()
    if ui then ui:SetShown(not ui:IsShown()) end
  end)
  mini:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Goldstrike")
    GameTooltip:AddLine("Click to open or close. Drag to move.", 1, 1, 1)
    GameTooltip:Show()
  end)
  mini:SetScript("OnLeave", function() GameTooltip:Hide() end)
  PlaceMini()
  mini:SetShown(db.minimap)
end

local function Dock()
  local ui = ns.GetUI()
  local ah = AuctionHouseFrame or AuctionFrame
  if not (db.dock and ui and ah) then return end
  ui:ClearAllPoints()
  ui:SetPoint("TOPLEFT", ah, "TOPRIGHT", 4, 0)
end

------------------------------------------------------------------------
-- Popup for import / export / new list
------------------------------------------------------------------------

local popup
local function BuildPopup()
  popup = CreateFrame("Frame", "GoldstrikePopup", UIParent, "BasicFrameTemplateWithInset")
  popup:SetSize(420, 220)
  popup:SetPoint("CENTER")
  popup:SetFrameStrata("DIALOG")
  popup:EnableMouse(true)
  popup:Hide()
  popup.title = popup:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  popup.title:SetPoint("TOP", 0, -5)
  popup.hint = ns.Label(popup, "", 14, -30, "GameFontHighlightSmall")
  local sf = CreateFrame("ScrollFrame", nil, popup, "UIPanelScrollFrameTemplate")
  sf:SetPoint("TOPLEFT", 14, -48)
  sf:SetPoint("BOTTOMRIGHT", -34, 44)
  popup.edit = CreateFrame("EditBox", nil, sf)
  popup.edit:SetMultiLine(true)
  popup.edit:SetFontObject(ChatFontNormal)
  popup.edit:SetWidth(360)
  popup.edit:SetAutoFocus(true)
  popup.edit:SetScript("OnEscapePressed", function() popup:Hide() end)
  sf:SetScrollChild(popup.edit)
  popup.ok = Button(popup, "OK", 90, 22, 220, -190, function()
    local text = popup.edit:GetText()
    popup:Hide()
    if popup.onOK then popup.onOK(text) end
  end)
  Button(popup, "Close", 90, 22, 316, -190, function() popup:Hide() end)
end

local function ShowPopup(title, hint, text, onOK)
  popup.title:SetText(title)
  popup.hint:SetText(hint)
  popup.edit:SetText(text or "")
  popup.edit:HighlightText()
  popup.onOK = onOK
  popup.ok:SetShown(onOK ~= nil)
  popup:Show()
end

------------------------------------------------------------------------
-- Panels
------------------------------------------------------------------------

local function BuildListControls(f)
  local p = f.panels[1]
  ns.Label(p, "Target list", 424, -32)
  f.listBtn = Button(p, "", 160, 22, 424, -46, function()
    local names, cur = ListNames(), 1
    for i, n in ipairs(names) do if n == db.activeList then cur = i end end
    UseList(names[cur % #names + 1])
  end)
  Button(p, "New", 78, 20, 424, -72, function()
    ShowPopup("New list", "Type a name for the new list.", "", function(text)
      local name = UniqueName(ns.Trim(text) ~= "" and ns.Trim(text) or "List")
      db.lists[name] = {}
      UseList(name)
    end)
  end)
  Button(p, "Delete", 78, 20, 506, -72, function()
    local names = ListNames()
    if #names <= 1 then return Print("Keep at least one list.") end
    db.lists[db.activeList] = nil
    UseList(ListNames()[1])
  end)
  Button(p, "Export", 78, 20, 424, -96, function()
    ShowPopup("Export list", "Copy this text (Ctrl+C) to back up or share the list.", ExportList(db.activeList), nil)
  end)
  Button(p, "Import", 78, 20, 506, -96, function()
    ShowPopup("Import list", "Paste a Goldstrike or Auctionator list (Ctrl+V), then OK.", "", ImportText)
  end)
  table.insert(ns.refreshHooks, function()
    f.listBtn:SetText(("%s (%d)"):format(db.activeList, #db.targets))
  end)
end

local CHART_BARS = 60

local function BuildDataPanel(f)
  local p, tabIndex = f.AddTab("Data")
  local d = {}
  d.scan = Button(p, "Full AH scan", 130, 22, 14, -32, function() ns.StartFullScan() end)
  d.scanInfo = ns.Label(p, "", 152, -37, "GameFontHighlightSmall")

  ns.Label(p, "Price history for (type a name, shift-click or drag):", 14, -66)
  d.item = ns.Input(p, "GoldstrikeHistoryBox", 300, 18, -80)
  d.item:SetScript("OnEnterPressed", function(self)
    self:ClearFocus()
    local id = ns.ResolveItem(self:GetText())
    d.itemID = id
    if not id then Print("Item not known yet. Scan or add it as a target first.") end
    Refresh()
  end)
  d.item:SetScript("OnReceiveDrag", function(self)
    local kind, id = GetCursorInfo()
    if kind == "item" then d.itemID = id self:SetText(GetItemInfo(id) or id) ClearCursor() Refresh() end
  end)
  Button(p, "Show", 70, 22, 326, -79, function() d.item:GetScript("OnEnterPressed")(d.item) end)

  d.icon = p:CreateTexture(nil, "ARTWORK")
  d.icon:SetSize(36, 36)
  d.icon:SetPoint("TOPLEFT", 14, -112)
  d.title = ns.Label(p, "", 56, -114, "GameFontNormal")
  d.stats = ns.Label(p, "", 56, -132, "GameFontHighlightSmall")

  -- Bar chart of the last 60 scan lows, with a market (median) line.
  d.chart = CreateFrame("Frame", nil, p)
  d.chart:SetSize(560, 180)
  d.chart:SetPoint("TOPLEFT", 14, -160)
  local bg = d.chart:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.35)
  d.bars = {}
  local bw = 560 / CHART_BARS
  for i = 1, CHART_BARS do
    local b = d.chart:CreateTexture(nil, "ARTWORK")
    b:SetColorTexture(0.2, 0.8, 0.4, 0.85)
    b:SetWidth(bw - 1)
    b:SetPoint("BOTTOMLEFT", (i - 1) * bw, 0)
    d.bars[i] = b
  end
  d.mline = d.chart:CreateTexture(nil, "OVERLAY")
  d.mline:SetColorTexture(1, 0.82, 0, 0.9)
  d.mline:SetHeight(2)
  d.mline:SetWidth(560)
  d.hi = ns.Label(d.chart, "", 4, -4, "GameFontHighlightSmall")
  d.lo = d.chart:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  d.lo:SetPoint("BOTTOMLEFT", 4, 4)
  d.empty = d.chart:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  d.empty:SetPoint("CENTER")
  ns.Label(p, "|cff888888Green bars: lowest price per scan (oldest left). Gold line: market value.|r", 14, -346, "GameFontHighlightSmall")

  function ns.ShowHistory(id)
    d.itemID = id
    d.item:SetText(id and (GetItemInfo(id) or tostring(id)) or "")
    f.ShowTab(tabIndex)
  end

  table.insert(ns.refreshHooks, function()
    if db.tab ~= tabIndex then return end
    local last = db.lastFullScan
    local wait = last and math.max(0, 900 - (Now() - last)) or 0
    d.scanInfo:SetText(full.state == "processing" and ("Processing " .. (full.progress or "")) or
      full.state == "waiting" and "Waiting for the AH..." or
      (last and ("Last full scan %dm ago%s"):format(math.floor((Now() - last) / 60),
        wait > 0 and (", next allowed in ~%dm"):format(math.ceil(wait / 60)) or "") or "No full scan yet"))
    d.scan:SetEnabled(full.state == "idle" and ns.IsAHOpen())

    local id = d.itemID
    local h = id and db.history[id]
    if not id then
      d.icon:Hide() d.title:SetText("") d.stats:SetText("")
      for _, b in ipairs(d.bars) do b:Hide() end
      d.mline:Hide() d.hi:SetText("") d.lo:SetText("")
      d.empty:SetText("|cff888888Pick an item to see its price history|r")
      return
    end
    d.icon:SetTexture(ns.ItemIcon(id)) d.icon:Show()
    d.title:SetText(ns.QColor(id) .. (GetItemInfo(id) or id) .. "|r")
    if not h or #h == 0 then
      d.stats:SetText("No samples yet.")
      for _, b in ipairs(d.bars) do b:Hide() end
      d.mline:Hide() d.hi:SetText("") d.lo:SetText("")
      d.empty:SetText("|cff888888No price samples yet. Scan this item first.|r")
      return
    end
    d.empty:SetText("")
    local first = math.max(1, #h - CHART_BARS + 1)
    local lo, hi = math.huge, 0
    for i = first, #h do lo, hi = math.min(lo, h[i].p), math.max(hi, h[i].p) end
    local floor = math.floor(lo * 0.9)
    local span = math.max(1, hi - floor)
    for i = 1, CHART_BARS do
      local smp = h[first + i - 1]
      local b = d.bars[i]
      if smp then
        b:SetHeight(math.max(2, (smp.p - floor) / span * 170))
        b:Show()
      else
        b:Hide()
      end
    end
    local mkt = ns.Market(id)
    if mkt then
      d.mline:ClearAllPoints()
      d.mline:SetPoint("BOTTOMLEFT", 0, math.max(0, (mkt - floor) / span * 170))
      d.mline:Show()
    else
      d.mline:Hide()
    end
    d.hi:SetText("High " .. Money(hi))
    d.lo:SetText("Low " .. Money(lo))
    local mins = math.floor((Now() - h[first].t) / 60)
    d.stats:SetText(("%d samples over %dh %dm   Market %s   Latest %s"):format(#h - first + 1, math.floor(mins / 60), mins % 60,
      mkt and Money(mkt) or "-", Money(h[#h].p)))
  end)
end

local function BuildDealsPanel(f)
  local p, tabIndex = f.AddTab("Deals")
  local D = {}
  D.title = ns.Label(p, "", 14, -32, "GameFontNormal")
  D.refresh = Button(p, "Refresh list", 100, 22, 336, -50, function()
    if not ns.IsAHOpen() then return Print("Open the Auction House first.") end
    local list = (db.dealMode == "vendor" and db.vendorFinds or db.finds) or {}
    for _, d in ipairs(list) do ns.QueueCheck(d.id) end
    Print(("Re-checking %d items. Gone listings drop off as each one is checked."):format(#list))
    Refresh()
  end)
  D.mode = Button(p, "", 170, 22, 440, -50, function()
    db.dealMode = db.dealMode == "vendor" and "market" or "vendor"
    Refresh()
  end)
  D.scan = Button(p, "Full AH scan", 130, 22, 14, -50, function() ns.StartFullScan() end)
  D.info = ns.Label(p, "", 152, -55, "GameFontHighlightSmall")
  D.info:SetWidth(180)
  D.info:SetJustifyH("LEFT")
  D.pctLabel = ns.Label(p, "Deal = at or under", 14, -82)
  D.pct = ns.Input(p, "GoldstrikeDealPctBox", 40, 120, -77)
  D.pct:SetNumeric(true)
  D.pct:SetText(tostring(db.dealPct or 70))
  D.pct:SetScript("OnTextChanged", function(self, user)
    local v = tonumber(self:GetText())
    if user and v and v >= 10 and v <= 95 then db.dealPct = v end
  end)
  D.pctHint = ns.Label(p, "% of normal price (applies from the next scan)", 166, -82, "GameFontHighlightSmall")
  D.header = ns.Label(p, "", 14, -104, "GameFontHighlightSmall")
  D.rows = {}
  for i = 1, DEAL_TOP do
    local r = ns.IconRow(p, 480, 18, 14, -122 - (i - 1) * 21)
    r.text:SetWidth(455)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.snipe = Button(p, "Buy", 56, 18, 500, -122 - (i - 1) * 21, function()
      local d = r.find
      if not d then return end
      -- Click 1 searches it now, the next click buys it (bulk goods: quote, then confirm).
      -- Max = the dearest listing that made up this deal (exactly what the row shows), never above the profit limit.
      local limit = d.vendor and (d.vendor - 1) or math.floor(d.normal * DealThreshold())
      ns.QuickBuy(d.id, GetItemInfo(d.id), math.min(d.high or d.low, limit), d.qty, d.vendor and "vendor" or "deal")
    end)
    r.hist = Button(p, "Chart", 56, 18, 560, -122 - (i - 1) * 21, function()
      if r.find and ns.ShowHistory then ns.ShowHistory(r.find.id) end
    end)
    D.rows[i] = r
  end
  D.note = ns.Label(p, "", 14, -340, "GameFontHighlightSmall")
  D.note:SetWidth(600)
  D.note:SetJustifyH("LEFT")

  table.insert(ns.refreshHooks, function()
    if db.tab ~= tabIndex then return end
    D.scan:SetEnabled(full.state == "idle" and ns.IsAHOpen())
    D.refresh:SetEnabled(ns.IsAHOpen() and full.state == "idle")
    local left = ns.ChecksLeft()
    D.refresh:SetText(left > 0 and ("Checking %d..."):format(left) or "Refresh list")
    local vendorMode = db.dealMode == "vendor"
    local finds = (vendorMode and db.vendorFinds or db.finds) or {}
    D.mode:SetText(vendorMode and "Show: under market" or "Show: vendor flips")
    D.title:SetText(vendorMode and "Vendor flips: buy on the AH, sell to any vendor for more"
      or "Great deals: items listed far below their normal price")
    D.pct:SetShown(not vendorMode) D.pctLabel:SetShown(not vendorMode) D.pctHint:SetShown(not vendorMode)
    D.header:SetText(vendorMode
      and "|cff888888#  Item  -  cheapest now  -  vendor pays  -  units under vendor price  -  profit (no AH cut)|r"
      or "|cff888888#  Item  -  cheapest now  -  normal  -  discount  -  units under the deal price  -  est. profit|r")
    D.note:SetText(vendorMode
      and "|cff888888Vendor price comes from the game's item data, so this profit is certain once you buy: no AH cut, no deposit, no waiting. Sell at any vendor. Items the game hasn't loaded yet are found on the next scan.|r"
      or "|cff888888Only items with 5+ price samples over 6+ hours count, so one-off prices can't fake a deal. Profit assumes you resell at the normal price after the 5% cut and deposit risk. Check the Chart before buying a lot.|r")
    if full.state ~= "idle" then
      D.info:SetText(full.state == "processing" and ("Scanning " .. (full.progress or "")) or "Waiting for the AH...")
    elseif db.findsAt then
      local mins = math.floor((Now() - db.findsAt) / 60)
      D.info:SetText(("Last scan %dm ago: %d %s%s"):format(mins, #finds, vendorMode and "vendor flips" or "deals",
        mins > 30 and " (old, scan again)" or ""))
    else
      D.info:SetText("No scan yet. Run a Full AH scan (needs a few scans over the day to learn normal prices).")
    end
    for i = 1, DEAL_TOP do
      local d, r = finds[i], D.rows[i]
      r.find = d
      if d and vendorMode then
        r:SetItem(d.id, ("%d. %s%s|r  %s  vendor %s  x%d  |cff33ff99+%s|r"):format(i, ns.QColor(d.id),
          GetItemInfo(d.id) or d.id, Money(d.low), Money(d.vendor), d.qty, Money(d.profit)))
        ns.SetQuickButton(r.snipe, d.id)
        r.snipe:Show() r.hist:Show()
      elseif d then
        local off = math.floor((1 - d.low / d.normal) * 100 + 0.5)
        r:SetItem(d.id, ("%d. %s%s|r  %s  vs %s  |cff33ff99-%d%%|r  x%d  |cff33ff99+%s|r"):format(i, ns.QColor(d.id),
          GetItemInfo(d.id) or d.id, Money(d.low), Money(d.normal), off, d.qty, Money(d.profit)))
        ns.SetQuickButton(r.snipe, d.id)
        r.snipe:Show() r.hist:Show()
      else
        r:SetItem(nil, i == 1 and (vendorMode and "|cff888888No vendor flips in the last scan.|r" or "|cff888888No great deals in the last scan.|r") or "")
        r.snipe:Hide() r.hist:Hide()
      end
    end
  end)
end

------------------------------------------------------------------------
-- Movers: which items trade the most (where to invest)
------------------------------------------------------------------------
-- The game has no feed of completed trades, so turnover is measured from what disappears:
--  * Traffic (hours): each full scan is compared with the previous one. Units that were listed at a price
--    and are gone next scan were bought, cancelled or expired; units that appear are new listings.
--  * Live (minutes): every time Goldstrike searches an item (your snipe targets) or you browse the AH,
--    the units at each price are compared with the last look at that item a few minutes earlier.
-- Comparing price levels (not single auctions) means a partly bought stack counts only the units taken.

local MOVE_MIN_GAP = 5 * 60   -- scans closer than this aren't compared
local MOVE_MAX_GAP = 4 * 3600 -- scans further apart than this aren't compared (too much changes)
local LIVE_KEEP = 30 * 60     -- live events kept
local LIVE_MAX_GAP = 15 * 60  -- two looks at an item further apart than this aren't compared
local MOVER_ROWS = 12
-- The last full scan's price levels ({ at, levels }) are saved (db.moveBase), so the next scan can be
-- compared with it even after a /reload or relog.
local live = {}              -- live[id] = { at, levels, full, total, events = { {t, gone, new} } }
ns.live = live

-- Cheapest price at which a tenth of the listed units can be bought (a fair "buy around" price).
local function CheapPrice(lv)
  local prices, total = {}, 0
  for price, n in pairs(lv) do prices[#prices + 1] = price total = total + n end
  table.sort(prices)
  local want, half, got, cheap = math.max(1, math.floor(total * 0.1)), math.max(1, math.floor(total * 0.5)), 0, nil
  for _, price in ipairs(prices) do
    got = got + lv[price]
    if not cheap and got >= want then cheap = price end
    if got >= half then return cheap or price, total, price, prices[1] end
  end
  return cheap or prices[#prices], total, prices[#prices], prices[1]
end

-- Units gone / new between two snapshots of price levels, only for prices up to 'cap' (nil = all).
local function Diff(old, new, cap)
  local gone, added, base = 0, 0, 0
  for price, n in pairs(old) do
    if not cap or price <= cap then
      base = base + n
      local m = new[price] or 0
      if n > m then gone = gone + (n - m) end
    end
  end
  for price, n in pairs(new) do
    if not cap or price <= cap then
      local m = old[price] or 0
      if n > m then added = added + (n - m) end
    end
  end
  return gone, added, base
end

-- Traffic is kept as running totals that fade with a 12 hour half-life, so recent hours count most
-- and the saved data stays small (one entry per item, not one per scan).
local MOVE_HALF = 12 * 3600
local function Fade(since) return 0.5 ^ (math.max(0, Now() - since) / MOVE_HALF) end

function ns.RecordMoves(levels)
  local now = Now()
  db.moves = db.moves or {}
  db.moveNow = {} -- latest listed units, cheap (10%) and middle (50%) price per item
  db.moveNowAt = now
  ns.moveVersion = (ns.moveVersion or 0) + 1
  for id, lv in pairs(levels) do
    local cheap, qty, mid, low = CheapPrice(lv)
    db.moveNow[id] = { qty = qty, cheap = cheap, mid = mid, low = low }
  end
  local prev = db.moveBase
  db.moveBase = { at = now, levels = levels }
  if not prev then
    db.moveNote = "First scan saved: listings and margins are shown now. Scan again in 15+ minutes to measure what sells (gone/h)."
    return
  end
  local gap = now - prev.at
  if gap < MOVE_MIN_GAP then
    db.moveBase = prev -- too soon to compare: keep measuring from the earlier scan
    db.moveNote = ("Scans were only %d min apart, so this one wasn't compared. Scan again 15+ minutes after the last one."):format(math.floor(gap / 60))
    return
  elseif gap > MOVE_MAX_GAP then
    db.moveNote = ("Scans were %d h apart (too long to compare). This scan is the new starting point."):format(math.floor(gap / 3600))
    return
  end
  local H = db.moveH or { h = 0, t = now, n = 0 }
  H.h, H.t, H.n = H.h * Fade(H.t) + gap / 3600, now, H.n + 1
  db.moveH = H
  local empty, seen = {}, {}
  local function Add(id, gone, added)
    if gone <= 0 and added <= 0 then return end
    local e = db.moves[id]
    if e then
      local k = Fade(e.t)
      e.gone, e.new, e.t, e.n = e.gone * k + gone, e.new * k + added, now, e.n + (gone > 0 and 1 or 0)
    else
      db.moves[id] = { gone = gone, new = added, t = now, n = gone > 0 and 1 or 0 }
    end
  end
  for id, lv in pairs(levels) do
    seen[id] = true
    Add(id, Diff(prev.levels[id] or empty, lv))
  end
  for id, lv in pairs(prev.levels) do
    if not seen[id] then Add(id, Diff(lv, empty)) end -- sold out completely
  end
  -- Forget items whose traffic has faded to almost nothing.
  for id, e in pairs(db.moves) do
    local k = Fade(e.t)
    if (e.gone + e.new) * k < 0.5 then db.moves[id] = nil end
  end
  db.moveNote = nil
end

local function TrafficHours()
  local H = db.moveH
  return H and H.h * Fade(H.t) or 0
end

-- Per-item traffic: units gone per hour, new units per hour (recent hours weigh most).
local function Traffic(id)
  local hours = TrafficHours()
  if hours <= 0 then return nil end
  local e = (db.moves or {})[id]
  if not e then return 0, 0, hours, 0 end
  local k = Fade(e.t)
  return e.gone * k / hours, e.new * k / hours, hours, e.n
end

-- Flip room per unit: what the lowest listing resells for after the 5% cut and deposit risk, minus its price.
-- "Normal" (market value) is the usual LOWEST price (the median of scan lows), so it is compared with the
-- current lowest listing. (1.7.8 compared it with the 10% price, which is above the lowest, so every margin
-- read "none".) With no price history yet, the 10% price stands in for normal (shown with ~).
local function Margin(id, low, cheap)
  local m, guess = ns.Market(id), false
  if not m and cheap then m, guess = cheap, true end
  if not m or m > ns.SANE_MAX then return nil end
  if not low then return nil, m, guess end
  return math.floor(m * 0.95) - low - (db.depositRisk or 1), m, guess
end

-- Live: called with the price levels of an item each time its listings are seen.
local function LiveSeen(id, lv, isFull, cap)
  local now = GetTime()
  local L = live[id]
  if not L then L = { events = {} } live[id] = L end
  if L.levels and now - L.at <= LIVE_MAX_GAP then
    -- With partial results, only compare prices both looks fully covered.
    local c = (not isFull or not L.full) and math.min(cap or math.huge, L.cap or math.huge) or nil
    if c == math.huge then c = nil end
    local gone, added, base = Diff(L.levels, lv, c and c - 1 or nil)
    -- Most of an item's stock vanishing between two looks a few seconds or minutes apart is almost always
    -- a short or reloading result list, not real buying (1.7.8 showed 7700 Runecloth "gone"). Skip it.
    local suspicious = base >= 20 and gone > base * 0.6
    if (gone > 0 or added > 0) and not suspicious then L.events[#L.events + 1] = { t = now, gone = gone, new = added } end
  end
  L.at, L.levels, L.full, L.cap = now, lv, isFull, cap
  while L.events[1] and now - L.events[1].t > LIVE_KEEP do table.remove(L.events, 1) end
end

-- Bulk goods: read the latest search results for the item (no new search is sent).
function ns.LiveCommodity(itemID)
  if not (C_AuctionHouse and C_AuctionHouse.GetNumCommoditySearchResults) then return end
  local n = C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0
  if n == 0 then return end
  local lv, last = {}, nil
  for i = 1, n do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
    if r and r.unitPrice and r.quantity and r.unitPrice <= ns.SANE_MAX then
      lv[r.unitPrice] = (lv[r.unitPrice] or 0) + r.quantity
      last = r.unitPrice
    end
  end
  if not last then return end
  local isFull = C_AuctionHouse.HasFullCommoditySearchResults and C_AuctionHouse.HasFullCommoditySearchResults(itemID)
  LiveSeen(itemID, lv, isFull and true or false, last)
end

-- Gear and other single items: read the latest search results for the item (no new search is sent).
function ns.LiveItems(itemKey)
  if not (itemKey and itemKey.itemID and C_AuctionHouse and C_AuctionHouse.GetNumItemSearchResults) then return end
  local n = C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0
  if n == 0 then return end
  local lv, last = {}, nil
  for i = 1, n do
    local r = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
    local unit = r and r.buyoutAmount
    if unit and unit <= ns.SANE_MAX then
      lv[unit] = (lv[unit] or 0) + math.max(r.quantity or 1, 1)
      last = math.max(last or 0, unit)
    end
  end
  if not last then return end
  local isFull = C_AuctionHouse.HasFullItemSearchResults and C_AuctionHouse.HasFullItemSearchResults(itemKey)
  LiveSeen(itemKey.itemID, lv, isFull and true or false, last)
end

-- Browsing the AH: totals differ between searches and filters, so they are never counted as sales
-- (1.7.8 did, which showed whole stacks as gone). Browsed items are only listed as "watching".
function ns.LiveBrowse()
  if not (C_AuctionHouse and C_AuctionHouse.GetBrowseResults) then return end
  local now = GetTime()
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local id = r.itemKey and r.itemKey.itemID
    if id and r.totalQuantity and r.totalQuantity > 0 then
      local L = live[id]
      if not L then L = { events = {} } live[id] = L end
      L.total, L.totalAt = r.totalQuantity, now
    end
  end
end

-- Units gone / new in the last 'secs' seconds, and seconds since the last units went.
local function LiveRecent(id, secs)
  local L = live[id]
  if not L then return 0, 0, nil end
  local now, gone, added, lastGone = GetTime(), 0, 0, nil
  for _, e in ipairs(L.events) do
    if now - e.t <= secs then gone, added = gone + e.gone, added + e.new end
    if e.gone > 0 then lastGone = now - e.t end
  end
  return gone, added, lastGone
end
ns.LiveRecent, ns.Traffic = LiveRecent, Traffic

local function BuildMoverList(mode)
  local list = {}
  local now = (db.moveNow or {})
  if mode == "live" then
    local t = GetTime()
    for id, L in pairs(live) do
      -- Every item looked at in the last 15 minutes is listed (watching), busiest first.
      if (L.at and t - L.at <= 900) or (L.totalAt and t - L.totalAt <= 900) then
        local g5, n5 = LiveRecent(id, 300)
        local g15, n15, last = LiveRecent(id, 900)
        local snap = now[id] or {}
        local cheap, low, _
        if L.levels then cheap, _, _, low = CheapPrice(L.levels) end
        cheap, low = cheap or snap.cheap, low or snap.low
        local margin, _, guess = Margin(id, low, cheap)
        list[#list + 1] = { id = id, g5 = g5, n5 = n5, g15 = g15, n15 = n15, last = last, low = low,
          margin = margin, guess = guess, total = L.total }
      end
    end
    table.sort(list, function(a, b)
      if a.g15 ~= b.g15 then return a.g15 > b.g15 end
      if a.g5 ~= b.g5 then return a.g5 > b.g5 end
      return a.id < b.id
    end)
  else
    local hours = TrafficHours()
    local gaps = db.moveH and db.moveH.n or 0
    local measured = hours > 0
    for id, snap in pairs(now) do
      local sold, added, _, n = Traffic(id)
      local margin, market, guess = Margin(id, snap.low, snap.cheap)
      local d = { id = id, sold = sold, added = added, qty = snap.qty or 0, low = snap.low, market = market,
        margin = margin, guess = guess, n = n or 0 }
      if mode == "best" then
        if measured then
          -- Gold traded per hour (units gone/h x normal price): where money turns over fastest.
          -- Needs real traffic: moving in 2+ scan gaps once there have been 2.
          d.score = (sold and market and not guess) and sold * market or 0
          if d.score > 0 and d.n >= math.min(2, gaps) then list[#list + 1] = d end
        elseif market and d.qty >= 5 then
          -- One scan so far: the biggest markets (units listed x normal price), cheap-right-now first.
          d.score = d.qty * market
          d.dip = margin and margin > 0
          list[#list + 1] = d
        end
      elseif not measured or (sold and sold > 0) then
        list[#list + 1] = d
      end
    end
    for id, e in pairs(db.moves or {}) do -- sold out completely: not in the latest scan
      if not now[id] and mode == "traffic" and measured then
        local sold, added, _, n = Traffic(id)
        if sold and sold > 0 then list[#list + 1] = { id = id, sold = sold, added = added, qty = 0, n = n, market = ns.Market(id) } end
      end
    end
    if mode == "best" then
      table.sort(list, function(a, b)
        if (a.dip and true or false) ~= (b.dip and true or false) then return a.dip and true or false end
        return a.score > b.score
      end)
    elseif measured then table.sort(list, function(a, b) return a.sold > b.sold end)
    else table.sort(list, function(a, b) return a.qty > b.qty end) end -- one scan: most listed first
  end
  for i = #list, MOVER_ROWS + 1, -1 do list[i] = nil end
  return list
end
ns.BuildMoverList = BuildMoverList

local function Rate(x)
  if x >= 100 then return ("%d"):format(math.floor(x + 0.5)) end
  if x >= 10 then return ("%.0f"):format(x) end
  return ("%.1f"):format(x)
end

local function BuildMoversPanel(f)
  local p, tabIndex = f.AddTab("Movers")
  local M = { list = {} }
  ns.moversUI = M
  db.moverMode = db.moverMode or "best"
  M.title = ns.Label(p, "", 14, -32, "GameFontNormal")
  M.scan = Button(p, "Full AH scan", 110, 22, 14, -54, function() ns.StartFullScan() end)
  local modes = { { "best", "Best picks" }, { "traffic", "Most traffic" }, { "live", "Live now" } }
  M.modes = {}
  for i, m in ipairs(modes) do
    M.modes[i] = Button(p, m[2], 100, 22, 300 + (i - 1) * 104, -54, function() db.moverMode = m[1] Refresh() end)
    M.modes[i].mode = m[1]
  end
  M.info = ns.Label(p, "", 132, -59, "GameFontHighlightSmall")
  M.info:SetWidth(165)
  M.info:SetJustifyH("LEFT")
  M.header = ns.Label(p, "", 14, -84, "GameFontHighlightSmall")
  M.rows = {}
  for i = 1, MOVER_ROWS do
    local y = -102 - (i - 1) * 21
    local r = ns.IconRow(p, 480, 18, 14, y)
    r.text:SetWidth(454) -- ends before the Snipe button (2.0.1; was 470 and ran under it)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    -- Add it as a snipe target (switched on) with a max that leaves your Margin % after the cut.
    r.add = Button(p, "Snipe", 56, 18, 500, y, function()
      local d = r.mover
      if not d then return end
      local m = ns.Market(d.id)
      if not m then return Print("No normal price for that item yet: it needs a few scans first.") end
      local t = ns.TargetFor and ns.TargetFor(d.id)
      if t then
        t.off = nil
        return Print(("%s is already a target (switched on). Edit it on the Snipe tab."):format(GetItemInfo(d.id) or d.id))
      end
      local amount = math.max(20, math.floor((d.sold or d.g15 or 20) + 0.5))
      -- Max leaves the Snipe tab's Margin % after the AH cut, reselling at the normal price.
      local box = _G.GoldstrikeMarginBox
      local margin = tonumber(box and box:GetText() or "") or 20
      local mx = ns.FlipMax(m, margin)
      local ok, err = ns.AddTarget(tostring(d.id), { min = 1, max = mx, margin = margin }, amount, nil, d.id, GetItemInfo(d.id))
      if not ok then return Print(err) end
      Print(("Added %s: buys up to %d at %s or less (%d%% margin after the cut). Change it on the Snipe tab."):format(
        GetItemInfo(d.id) or d.id, amount, Money(mx), margin))
      Refresh()
    end)
    r.hist = Button(p, "Chart", 56, 18, 560, y, function()
      if r.mover and ns.ShowHistory then ns.ShowHistory(r.mover.id) end
    end)
    M.rows[i] = r
  end
  M.note = ns.Label(p, "", 14, -360, "GameFontHighlightSmall")
  M.note:SetWidth(600)
  M.note:SetJustifyH("LEFT")

  local lastBuild = 0
  table.insert(ns.refreshHooks, function()
    if db.tab ~= tabIndex then return end
    local mode = db.moverMode
    M.scan:SetEnabled(full.state == "idle" and ns.IsAHOpen())
    for _, b in ipairs(M.modes) do
      if b.LockHighlight then if b.mode == mode then b:LockHighlight() else b:UnlockHighlight() end end
    end
    -- Live is rebuilt once a second; the scan views when a scan lands (or every 15 s), not on every refresh.
    local t = GetTime()
    if M.mode ~= mode or (mode == "live" and t - lastBuild > 1) or (mode ~= "live" and (M.version ~= ns.moveVersion or t - lastBuild > 15)) then
      M.list, M.mode, M.version, lastBuild = BuildMoverList(mode), mode, ns.moveVersion, t
    end
    local hours = TrafficHours()
    local measured = hours > 0
    if full.state ~= "idle" then
      M.info:SetText(full.state == "processing" and ("Scanning " .. (full.progress or "")) or "Waiting for the AH...")
    elseif mode == "live" then
      M.info:SetText("Last 5 and 15 minutes")
    elseif measured then
      M.info:SetText(("Traffic from %.1f h of scans"):format(hours))
    elseif db.moveNowAt then
      M.info:SetText(("1 scan (%dm ago): scan again for gone/h"):format(math.floor((Now() - db.moveNowAt) / 60)))
    else
      M.info:SetText("Run a Full AH scan")
    end
    if mode == "live" then
      M.title:SetText("Live now: what is selling in the last few minutes")
      M.header:SetText("|cff888888#  Item  -  gone 5m / 15m  -  new 15m  -  last sale  -  lowest  -  margin|r")
      M.note:SetText("|cff888888Live counts units that vanish between Goldstrike's searches of an item (your switched-on snipe targets) or the item searches you make by clicking an item in the AH. Browsed items are listed as watching (0 gone) until an item search sees them twice. A sudden drop of most of the stock is ignored as a reloading list. \"Gone\" is units bought, but also cancelled or expired.|r")
    else
      if mode == "best" then
        M.title:SetText(measured and "Best picks: where the most gold changes hands" or "Best picks (1 scan): biggest markets, cheap-right-now first")
      else
        M.title:SetText(measured and "Most traffic: items bought the most" or "Most traffic (1 scan): most units listed")
      end
      M.header:SetText("|cff888888#  Item  -  gone/h  -  new/h  -  listed  -  lowest vs normal  -  margin" ..
        (mode == "best" and (measured and "  -  traded/h|r" or "  -  market size|r") or "|r"))
      M.note:SetText("|cff888888Each Full AH scan (one per 15 min) is compared with the last one, so gone/h shows from the 2nd scan. Gone = bought, cancelled or expired (an upper bound on sales). Normal = the usual lowest price. Margin = normal x 0.95 - lowest now - deposit risk: green means the item is cheap right now. Traded/h = gone/h x normal. ~ = no price history yet. " ..
        (db.moveNote and ("|r|cffffd100" .. db.moveNote) or "") .. "|r")
    end
    for i = 1, MOVER_ROWS do
      local d, r = M.list[i], M.rows[i]
      r.mover = d
      if d then
        local name = ("%d. %s%s|r"):format(i, ns.QColor(d.id), GetItemInfo(d.id) or d.id)
        local margin = d.margin and (d.margin > 0 and ("|cff33ff99+%s|r"):format(Money(d.margin)) or "|cff888888none|r") or "|cff888888?|r"
        local tilde = d.guess and "~" or ""
        if mode == "live" then
          local last = d.last and (d.last < 60 and ("%ds ago"):format(math.floor(d.last)) or ("%dm ago"):format(math.floor(d.last / 60))) or "-"
          r:SetItem(d.id, ("%s  |cff33ff99%d|r / %d  +%d  %s  %s  %s%s"):format(name, d.g5, d.g15, d.n15, last,
            d.low and Money(d.low) or "?", tilde, margin))
        else
          local tail = ""
          if mode == "best" then
            tail = measured and ("  |cffffd100%s/h|r"):format(Money(math.floor(d.score))) or ("  |cffffd100%s|r"):format(Money(math.floor(d.score)))
          end
          r:SetItem(d.id, ("%s  |cff33ff99%s|r  +%s  x%d  %s vs %s%s  %s%s"):format(name,
            d.sold and Rate(d.sold) or "?", d.added and Rate(d.added) or "?", d.qty,
            d.low and Money(d.low) or "?", tilde, d.market and Money(d.market) or "?", margin, tail))
        end
        r.add:Show() r.hist:Show()
        r.add:SetEnabled(ns.Market(d.id) ~= nil)
      else
        local empty = mode == "live" and "|cff888888Nothing seen yet. Start sniping, or click items in the AH; they show up here as they are searched.|r"
          or "|cff888888Nothing yet. Run a Full AH scan: listings and margins show right away, gone/h after the next scan.|r"
        r:SetItem(nil, i == 1 and empty or "")
        r.add:Hide() r.hist:Hide()
      end
    end
  end)
end

local LEDGER_ROWS = 12

local function Signed(c)
  return (c >= 0 and "|cff33ff99+" or "|cffff5555-") .. Money(math.abs(c)) .. "|r"
end

-- Give every entry without a character to one character. A full copy of the ledger is kept first
-- (db.logBackup); "/gs ledger undo" takes the assignment back.
local function AssignOld(who)
  local copy = {}
  for i, e in ipairs(db.log) do
    local c = {}
    for k, v in pairs(e) do c[k] = v end
    copy[i] = c
  end
  db.logBackup = { at = Now(), log = copy }
  local n = 0
  for _, e in ipairs(db.log) do
    if e.who == nil then e.who, e.assigned = who, true n = n + 1 end
  end
  Print(("%d older ledger entries are now %s's. A backup was kept: /gs ledger undo takes this back."):format(n, who))
  return n
end
ns.AssignOldLedger = AssignOld

local function UndoAssign()
  local n = 0
  for _, e in ipairs(db.log) do
    if e.assigned then e.who, e.assigned = nil, nil n = n + 1 end
  end
  Print(n > 0 and ("%d ledger entries are back under Older entries."):format(n) or "Nothing to undo.")
end
ns.UndoAssignLedger = UndoAssign

-- 2.0.3 repair: before 2.0.3 some sales were logged twice. A copy shows up as the very next ledger entry,
-- a sale with the same item, units, gold and character, at most 1 second later. Each such pair loses its
-- second entry (so 3 in a row keep 2, 4 keep 2). Removed entries are kept in db.dupBackup with their
-- places; "/gs ledger undofix" puts them back.
local function FindDupSales(log)
  local out, prev = {}, nil
  for i, e in ipairs(log) do
    if e.k == "sell" and prev and log[i - 1] == prev and prev.name == e.name and prev.id == e.id
      and prev.qty == e.qty and prev.total == e.total and prev.who == e.who
      and math.abs((e.t or 0) - (prev.t or 0)) <= 1 then
      out[#out + 1] = i
      prev = nil
    else
      prev = (e.k == "sell") and e or nil
    end
  end
  return out
end
ns.FindDupSales = FindDupSales

local function FixDupSales()
  local idx = FindDupSales(db.log)
  local removed, gold = {}, 0
  for j = #idx, 1, -1 do
    local i = idx[j]
    local e = table.remove(db.log, i)
    table.insert(removed, 1, { i = i, e = e })
    gold = gold + (e.total or 0)
  end
  if #removed > 0 then
    db.dupBackup = { at = Now(), removed = removed }
    Print(("Ledger repair (2.0.3): removed %d sales that were logged twice (%s). A copy was kept: /gs ledger undofix puts them back."):format(#removed, Money(gold)))
  end
  return #removed, gold
end
ns.FixDupSales = FixDupSales

local function UndoDupFix()
  local b = db.dupBackup
  if not (b and b.removed and #b.removed > 0) then return Print("No ledger repair to undo.") end
  for _, r in ipairs(b.removed) do
    table.insert(db.log, math.min(r.i, #db.log + 1), r.e)
  end
  Print(("%d sales are back in the ledger, as before the 2.0.3 repair."):format(#b.removed))
  db.dupBackup = nil
end
ns.UndoDupFix = UndoDupFix

local function BuildLedgerPanel(f)
  local p = f.AddTab("Ledger")
  local L = { page = 1 }
  L.totals = ns.Label(p, "", 14, -32, "GameFontNormal")
  L.cash = ns.Label(p, "", 14, -50, "GameFontHighlightSmall")
  L.week = ns.Label(p, "", 14, -66, "GameFontHighlightSmall")
  ns.Label(p, "|cff888888Item  -  bought / spent / avg cost  -  sold / revenue (after cut)  -  profit|r", 14, -88, "GameFontHighlightSmall")
  L.rows = {}
  for i = 1, LEDGER_ROWS do L.rows[i] = ns.IconRow(p, 570, 18, 14, -104 - (i - 1) * 19) end
  Button(p, "<", 24, 20, 14, -346, function() L.page = math.max(1, L.page - 1) Refresh() end)
  Button(p, ">", 24, 20, 90, -346, function() L.page = L.page + 1 Refresh() end)
  L.pageText = ns.Label(p, "", 44, -350, "GameFontHighlightSmall")
  -- View: this character / all characters / older entries (logged before 2.0.1, no character).
  L.view = Button(p, "", 260, 22, 124, -345, function()
    local v = db.ledgerView or "me"
    db.ledgerView = (v == "me" and "all") or (v == "all" and "old") or "me"
    L.page = 1
    Refresh()
  end)
  ns.Label(p, "|cff888888Sales log when you take an AH mail's money. Profit = sold units x (sale - avg buy) - deposits.|r", 14, -374, "GameFontHighlightSmall")
  L.note = ns.Label(p, "", 14, -392, "GameFontHighlightSmall")
  L.note:SetWidth(600)
  L.note:SetJustifyH("LEFT")
  L.assign = Button(p, "", 260, 22, 14, -442, function()
    local me = Who()
    ShowPopup("Give older entries to " .. me, "Type YES and press OK. A backup is kept; /gs ledger undo takes it back.", "", function(text)
      if ns.Trim(text):upper() == "YES" then AssignOld(me) Refresh() end
    end)
  end)
  Button(p, "Clear ledger", 110, 22, 470, -346, function()
    ShowPopup("Clear ledger", "Type YES and press OK to delete all buy and sale records.", "", function(text)
      if ns.Trim(text):upper() == "YES" then wipe(db.log) Print("Ledger cleared.") Refresh() end
    end)
  end)

  table.insert(ns.refreshHooks, function()
    if db.tab ~= L.tabIndex then return end
    local me = Who()
    local mode = db.ledgerView or "me"
    local view = (mode == "me" and me) or mode
    local ids, seen, spent, fees, sold = {}, {}, 0, 0, 0
    local wSpent, wRev, wFees, old = 0, 0, 0, 0
    local week = Now() - 7 * 86400
    for i = #db.log, 1, -1 do
      local e = db.log[i]
      if e.who == nil then old = old + 1 end
      if InView(e, view) then
        local recent = e.t >= week
        if e.k == "buy" then spent = spent + e.total if recent then wSpent = wSpent + e.total end
        elseif e.k == "fee" then fees = fees + e.total if recent then wFees = wFees + e.total end
        elseif e.k == "sell" then sold = sold + e.total if recent then wRev = wRev + e.total end end
        if e.id and not seen[e.id] then seen[e.id] = true ids[#ids + 1] = e.id end
      end
    end
    -- Flip profit counts only sales with a known unit count. Sales with unknown units (logged before
    -- 2.0.1) are shown apart, so their deposits alone don't read as a loss.
    local flip, other, stock, unknownRev, unknownSales, stockSkipped = 0, 0, 0, 0, 0, 0
    for _, id in ipairs(ids) do
      local st = Stats(id, view)
      if st.avg then
        if st.profit then flip = flip + st.profit end
        unknownRev, unknownSales = unknownRev + st.revUnknown, unknownSales + st.salesUnknown
        if st.salesUnknown > 0 then stockSkipped = stockSkipped + 1
        else stock = stock + math.max(0, st.bought - st.sold) * st.avg end
      else
        other = other + st.revenue - st.fees
      end
    end
    L.totals:SetText(("Flip profit %s on sold units  |  Other sales %s  |  Deposits %s"):format(Signed(flip), Money(other), Money(fees)))
    L.cash:SetText(("Gold in minus gold out (sold - spent - deposits):  last 7 days %s  |  all time %s"):format(
      Signed(wRev - wSpent - wFees), Signed(sold - spent - fees)))
    L.week:SetText(("Unsold stock (at cost) %s%s  |  Last 7 days: spent %s, sold %s  |  Gold now %s"):format(
      Money(stock), stockSkipped > 0 and "*" or "", Money(wSpent), Money(wRev), Money(GetMoney())))
    local label = (mode == "me" and ("This character: " .. (UnitName and UnitName("player") or "?")))
      or (mode == "all" and "All characters") or "Older entries (no character)"
    L.view:SetText("View: " .. label)
    local notes = {}
    if unknownSales > 0 then
      notes[#notes + 1] = ("%d sales worth %s were logged before 2.0.1 without a unit count, so they aren't in Flip profit%s."):format(
        unknownSales, Money(unknownRev), stockSkipped > 0 and " and those items (*) aren't in Unsold stock" or "")
    end
    if old > 0 then
      notes[#notes + 1] = ("%d entries from before 2.0.1 have no character: they show under All characters and Older entries."):format(old)
    end
    L.note:SetText(#notes > 0 and ("|cffffd100" .. table.concat(notes, " ") .. "|r") or "")
    L.assign:SetText(("Give older entries to %s"):format(UnitName and UnitName("player") or "?"))
    L.assign:SetShown(old > 0)
    local pages = math.max(1, math.ceil(#ids / LEDGER_ROWS))
    L.page = math.min(L.page, pages)
    L.pageText:SetText(("%d/%d"):format(L.page, pages))
    for i = 1, LEDGER_ROWS do
      local id = ids[(L.page - 1) * LEDGER_ROWS + i]
      if id then
        local st = Stats(id, view)
        local profit
        if st.profit then profit = Signed(st.profit)
        elseif not st.avg then profit = "|cff888888not bought|r"
        elseif st.salesUnknown > 0 then profit = "|cff888888units unknown|r"
        else profit = "-" end
        local soldText = (st.soldKnown > 0 and st.sold or 0) .. (st.salesUnknown > 0 and "+?" or "")
        L.rows[i]:SetItem(id, ("%s%s|r  -  %d / %s / %s  -  %s / %s  -  %s"):format(ns.QColor(id), GetItemInfo(id) or id,
          st.bought, Money(st.spent), st.avg and Money(st.avg) or "-", soldText, Money(st.revenue), profit))
      else
        L.rows[i]:SetItem(nil, i == 1 and #ids == 0 and "|cff888888Nothing logged yet. Buys are logged automatically.|r" or "")
      end
    end
  end)
  return L
end

local CRAFT_ROWS = 11

local function BuildCraftPanel(f)
  local p = f.AddTab("Craft")
  local C = { page = 1 }
  ns.Label(p, "Open a profession window once to load its recipes (again after skilling up). Uses live AH prices.", 14, -32, "GameFontHighlightSmall")
  C.prof = Button(p, "", 200, 22, 14, -50, function()
    local profs = {}
    for name in pairs(db.recipes) do profs[#profs + 1] = name end
    table.sort(profs)
    if #profs == 0 then return end
    local cur = 1
    for i, n in ipairs(profs) do if n == db.craftProf then cur = i end end
    db.craftProf = profs[cur % #profs + 1]
    C.sel, C.page = nil, 1
    Refresh()
  end)
  C.mode = Button(p, "", 170, 22, 220, -50, function()
    db.craftMode = db.craftMode == "level" and "profit" or "level"
    C.sel, C.page = nil, 1
    Refresh()
  end)
  C.skill = ns.Label(p, "", 400, -55, "GameFontHighlightSmall")
  C.header = ns.Label(p, "", 14, -80, "GameFontHighlightSmall")
  C.rows = {}
  for i = 1, CRAFT_ROWS do
    local r = ns.IconRow(p, 600, 18, 14, -98 - (i - 1) * 19)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r:SetScript("OnClick", function(self) C.sel = self.recipe Refresh() end)
    C.rows[i] = r
  end
  Button(p, "<", 24, 20, 14, -314, function() C.page = math.max(1, C.page - 1) Refresh() end)
  Button(p, ">", 24, 20, 90, -314, function() C.page = C.page + 1 Refresh() end)
  C.pageText = ns.Label(p, "", 44, -318, "GameFontHighlightSmall")
  C.detail = ns.Label(p, "", 14, -342, "GameFontHighlightSmall")
  C.detail:SetWidth(600)
  C.detail:SetJustifyH("LEFT")
  C.buy = ns.Label(p, "", 14, -370, "GameFontHighlightSmall")
  C.buy:SetWidth(600)
  C.buy:SetJustifyH("LEFT")
  ns.Label(p, "Crafts", 14, -414)
  C.count = ns.Input(p, "GoldstrikeCraftCount", 50, 60, -409)
  C.count:SetNumeric(true)
  C.count:SetText("5")

  -- What still has to be bought for N crafts, after what's already in your bags.
  local function Shopping(recipe, n)
    local list, total, unknown = {}, 0, false
    for _, rg in ipairs(recipe.reagents) do
      local need = rg.n * n
      local have = GetItemCount and GetItemCount(rg.id) or 0
      local buy = math.max(0, need - have)
      local pr = PriceOf(rg.id)
      if buy > 0 then
        if pr then total = total + pr * buy else unknown = true end
      end
      list[#list + 1] = { id = rg.id, need = need, have = have, buy = buy, price = pr }
    end
    return list, total, unknown
  end

  C.add = Button(p, "Add what's missing to target list", 240, 22, 120, -408, function()
    if not C.sel then return end
    local n = tonumber(C.count:GetText()) or 1
    local added = 0
    for _, it in ipairs((Shopping(C.sel, n))) do
      if it.buy > 0 then
        ns.AddTarget(tostring(it.id), { min = 0, maxPct = 100, margin = 20 }, it.buy, nil, it.id, GetItemInfo(it.id))
        added = added + 1
      end
    end
    if added == 0 then Print("You already have every reagent for that many crafts.") end
    Refresh()
  end)

  table.insert(ns.refreshHooks, function()
    if db.tab ~= C.tabIndex then return end
    local level = db.craftMode == "level"
    C.prof:SetText(db.craftProf and ("Profession: " .. db.craftProf) or "No recipes loaded yet")
    C.mode:SetText(level and "View: cheapest leveling" or "View: best profit")
    local sk = db.craftProf and db.recipeSkill[db.craftProf]
    C.skill:SetText(sk and ("Skill %d / %d"):format(sk[1] or 0, sk[2] or 0) or "")
    C.header:SetText(level
      and "|cff888888Recipe (colour = skill-up chance)  -  reagent cost  -  sells back for  -  cost per skill point|r"
      or "|cff888888Recipe  -  reagent cost  -  value after 5% cut  -  profit per craft|r")
    local rows = db.craftProf and (level and LevelRows(db.craftProf) or CraftRows(db.craftProf)) or {}
    local pages = math.max(1, math.ceil(#rows / CRAFT_ROWS))
    C.page = math.min(C.page, pages)
    C.pageText:SetText(("%d/%d"):format(C.page, pages))
    for i = 1, CRAFT_ROWS do
      local row = rows[(C.page - 1) * CRAFT_ROWS + i]
      local w = C.rows[i]
      w.recipe = row and row.r
      if row and level then
        w:SetItem(row.r.out, ("%s%s%s|r  -  %s%s  -  %s  -  |cffffffff%s|r per point"):format(C.sel == row.r and "> " or "",
          DIFF_COLOR[row.r.diff] or "", row.r.name, Money(row.cost), row.missing and "+?" or "", Money(row.value),
          row.missing and "?" or Money(row.perPoint)))
      elseif row then
        local profit = row.profit and ((row.profit >= 0 and "|cff33ff99+" or "|cffff5555-") .. Money(math.abs(row.profit)) .. "|r") or "?"
        w:SetItem(row.r.out, ("%s%s%s|r  -  %s%s  -  %s  -  %s"):format(C.sel == row.r and "> " or "", ns.QColor(row.r.out), row.r.name,
          Money(row.cost), row.missing and "+?" or "", row.value and Money(row.value) or "?", profit))
      else
        w:SetItem(nil, i == 1 and (level and "|cff888888No skill-up recipes known. Open the profession window to refresh.|r"
          or "|cff888888No recipes. Open a profession window, then come back.|r") or "")
      end
    end
    if C.sel then
      local n = tonumber(C.count:GetText()) or 1
      local list, total, unknown = Shopping(C.sel, n)
      local parts, buys = {}, {}
      for _, it in ipairs(list) do
        local nm = GetItemInfo(it.id) or it.id
        parts[#parts + 1] = ("%d x %s (%s)"):format(it.need / n, nm, it.price and Money(it.price) or "?")
        if it.buy > 0 then buys[#buys + 1] = ("%d %s"):format(it.buy, nm) end
      end
      C.detail:SetText(("%s makes %d. Reagents each: %s"):format(C.sel.name, C.sel.made, table.concat(parts, ", ")))
      C.buy:SetText(#buys == 0 and ("|cff33ff99You have every reagent for %d crafts.|r"):format(n)
        or ("To craft %d, buy: %s  =  about %s%s (bags counted)"):format(n, table.concat(buys, ", "), Money(total), unknown and " + unknown" or ""))
    else
      C.detail:SetText(level and "|cff888888Orange always gives a point, yellow usually, green sometimes, grey never. Click a recipe for its shopping list.|r"
        or "|cff888888Best profit first. Click a recipe for its shopping list.|r")
      C.buy:SetText("")
    end
    C.add:SetEnabled(C.sel ~= nil)
  end)
  return C
end

------------------------------------------------------------------------
-- Gear upgrade scout: equippable AH items (from the last full scan) that beat what you wear
------------------------------------------------------------------------

-- Armor (class 4) and weapon (class 2) subclasses each class can use. A number is the level it opens up.
local ARMOR = {
  WARRIOR = { [0] = true, [1] = true, [2] = true, [3] = true, [4] = 40, [6] = true },
  PALADIN = { [0] = true, [1] = true, [2] = true, [3] = true, [4] = 40, [6] = true, [7] = true },
  HUNTER  = { [0] = true, [1] = true, [2] = true, [3] = 40 },
  SHAMAN  = { [0] = true, [1] = true, [2] = true, [3] = 40, [6] = true, [9] = true },
  ROGUE   = { [0] = true, [1] = true, [2] = true },
  DRUID   = { [0] = true, [1] = true, [2] = true, [8] = true },
  PRIEST  = { [0] = true, [1] = true }, MAGE = { [0] = true, [1] = true }, WARLOCK = { [0] = true, [1] = true },
}
local function Set(...) local t = {} for _, v in ipairs({ ... }) do t[v] = true end return t end
local WEAPON = {
  WARRIOR = Set(0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 13, 15, 16, 18),
  PALADIN = Set(0, 1, 4, 5, 6, 7, 8),
  HUNTER  = Set(0, 1, 2, 3, 6, 7, 8, 10, 13, 15, 16, 18),
  ROGUE   = Set(2, 3, 4, 7, 13, 15, 16, 18),
  PRIEST  = Set(4, 10, 15, 19),
  SHAMAN  = Set(0, 1, 4, 5, 10, 13, 15),
  MAGE    = Set(7, 10, 15, 19),
  WARLOCK = Set(7, 10, 15, 19),
  DRUID   = Set(4, 5, 10, 13, 15),
}
local DUAL = Set("WARRIOR", "ROGUE", "HUNTER")

-- Equip slot -> inventory slots to compare with, and a short name.
local SLOTS = {
  INVTYPE_HEAD = { { 1 }, "Head" }, INVTYPE_NECK = { { 2 }, "Neck" }, INVTYPE_SHOULDER = { { 3 }, "Shoulder" },
  INVTYPE_CHEST = { { 5 }, "Chest" }, INVTYPE_ROBE = { { 5 }, "Chest" }, INVTYPE_WAIST = { { 6 }, "Waist" },
  INVTYPE_LEGS = { { 7 }, "Legs" }, INVTYPE_FEET = { { 8 }, "Feet" }, INVTYPE_WRIST = { { 9 }, "Wrist" },
  INVTYPE_HAND = { { 10 }, "Hands" }, INVTYPE_FINGER = { { 11, 12 }, "Ring" }, INVTYPE_TRINKET = { { 13, 14 }, "Trinket" },
  INVTYPE_CLOAK = { { 15 }, "Back" }, INVTYPE_WEAPON = { { 16 }, "One-hand" }, INVTYPE_2HWEAPON = { { 16 }, "Two-hand" },
  INVTYPE_WEAPONMAINHAND = { { 16 }, "Main hand" }, INVTYPE_WEAPONOFFHAND = { { 17 }, "Off hand" },
  INVTYPE_SHIELD = { { 17 }, "Shield" }, INVTYPE_HOLDABLE = { { 17 }, "Off hand" }, INVTYPE_RANGED = { { 18 }, "Ranged" },
  INVTYPE_RANGEDRIGHT = { { 18 }, "Ranged" }, INVTYPE_THROWN = { { 18 }, "Thrown" }, INVTYPE_RELIC = { { 18 }, "Relic" },
}

local function EquippedLevel(slot)
  local link = GetInventoryItemLink and GetInventoryItemLink("player", slot)
  if not link then return 0 end
  return select(4, GetItemInfo(link)) or 0
end

local function CanUse(class, plevel, useLevel, classID, sub)
  if classID == 4 then
    local a = ARMOR[class] and ARMOR[class][sub]
    if a == true then return true end
    return type(a) == "number" and math.max(plevel, useLevel) >= a
  elseif classID == 2 then
    return WEAPON[class] and WEAPON[class][sub] or false
  end
  return false
end

-- Returns the upgrade list and how many items still had no data from the game.
local function FindUpgrades()
  local plevel = UnitLevel and UnitLevel("player") or 1
  local class = UnitClass and select(2, UnitClass("player")) or "WARRIOR"
  local ahead = db.gearAhead or 3
  local maxPrice = db.gearMaxPrice or 0
  local best, missing = {}, 0
  for id, price in pairs(db.gearLows or {}) do
    local name, _, quality, ilvl, minLevel, _, _, _, equipLoc, _, _, classID, sub = GetItemInfo(id)
    if not name then
      missing = missing + 1
      if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
    else
      local slot = SLOTS[equipLoc]
      minLevel = minLevel or 0
      if slot and ilvl and minLevel <= plevel + ahead and (maxPrice <= 0 or price <= maxPrice)
        and CanUse(class, plevel, minLevel, classID, sub) then
        local slots = slot[1]
        if equipLoc == "INVTYPE_WEAPON" and DUAL[class] then slots = { 16, 17 } end
        local cur = math.huge
        for _, sl in ipairs(slots) do cur = math.min(cur, EquippedLevel(sl)) end
        local gain = ilvl - cur
        if gain > 0 then
          local key = slot[2]
          local b = best[key]
          if not b or gain > b.gain or (gain == b.gain and price < b.price) then
            best[key] = { id = id, slot = key, ilvl = ilvl, cur = cur, gain = gain, price = price, minLevel = minLevel, quality = quality }
          end
        end
      end
    end
  end
  local list = {}
  for _, b in pairs(best) do list[#list + 1] = b end
  table.sort(list, function(a, b)
    local an, bn = a.minLevel <= plevel, b.minLevel <= plevel
    if an ~= bn then return an end
    if a.gain ~= b.gain then return a.gain > b.gain end
    return a.price < b.price
  end)
  return list, missing, plevel
end

local GEAR_ROWS = 12

local function BuildGearPanel(f)
  local p, tabIndex = f.AddTab("Gear")
  local G = { tries = 0 }
  ns.Label(p, "Gear upgrade scout: AH items better than what you wear (from your last Full AH scan)", 14, -32, "GameFontNormal")
  G.scan = Button(p, "Full AH scan", 110, 22, 14, -50, function() ns.StartFullScan() end)
  G.find = Button(p, "Refresh list", 100, 22, 128, -50, function()
    G.list, G.tries = nil, 0
    if ns.IsAHOpen() and G.shown then
      for _, b in ipairs(G.shown) do ns.QueueCheck(b.id) end
      Print(("Re-checking %d items. Sold items drop off as each one is checked."):format(#G.shown))
    end
    Refresh()
  end)
  G.info = ns.Label(p, "", 236, -55, "GameFontHighlightSmall")
  ns.Label(p, "Look ahead", 14, -82)
  G.ahead = ns.Input(p, "GoldstrikeGearAhead", 30, 84, -77)
  G.ahead:SetNumeric(true)
  G.ahead:SetText(tostring(db.gearAhead or 3))
  G.ahead:SetScript("OnTextChanged", function(self, user)
    if user and tonumber(self:GetText()) then db.gearAhead = math.min(20, tonumber(self:GetText())) G.list = nil end
  end)
  ns.Label(p, "levels     Max price", 120, -82)
  G.max = ns.Input(p, "GoldstrikeGearMax", 80, 236, -77)
  G.max:SetText((db.gearMaxPrice or 0) > 0 and Money(db.gearMaxPrice) or "")
  G.max:SetScript("OnTextChanged", function(self, user)
    if user then db.gearMaxPrice = ParseMoney(self:GetText()) or 0 G.list = nil end
  end)
  ns.Label(p, "|cff888888(blank = any)|r", 322, -82, "GameFontHighlightSmall")
  ns.Label(p, "|cff888888Item  -  slot  -  needs level  -  item level vs yours  -  cheapest price|r", 14, -104, "GameFontHighlightSmall")
  G.rows = {}
  for i = 1, GEAR_ROWS do
    local r = ns.IconRow(p, 540, 18, 14, -122 - (i - 1) * 19)
    r.text:SetWidth(515)
    r.snipe = Button(p, "Buy", 56, 18, 560, -122 - (i - 1) * 19, function()
      local b = r.up
      if b then ns.QuickBuy(b.id, GetItemInfo(b.id), b.price, 1, "gear") end
    end)
    G.rows[i] = r
  end
  ns.Label(p, "|cff888888Higher item level is usually better, but check the stats: hover for the tooltip (hold Shift to compare). Weapons may need the weapon skill trained. Mail and plate open at level 40.|r", 14, -360, "GameFontHighlightSmall"):SetWidth(600)

  table.insert(ns.refreshHooks, function()
    if db.tab ~= tabIndex then return end
    G.scan:SetEnabled(full.state == "idle" and ns.IsAHOpen())
    if G.at ~= db.gearAt then G.list, G.at, G.tries = nil, db.gearAt, 0 end
    if not G.list and db.gearLows then
      local list, missing, plevel = FindUpgrades()
      G.list, G.missing, G.plevel = list, missing, plevel
      -- Item data loads in the background: look again a few times.
      if missing > 0 and G.tries < 5 and C_Timer then
        G.tries = G.tries + 1
        C_Timer.After(1.5, function() G.list = nil Refresh() end)
      end
    end
    local list = G.list or {}
    G.shown = {}
    for i = 1, math.min(GEAR_ROWS, #list) do G.shown[i] = list[i] end
    if not db.gearLows then
      G.info:SetText("Run a Full AH scan first.")
    else
      G.info:SetText(("%d upgrades for your level %d%s"):format(#list, G.plevel or 0,
        (G.missing or 0) > 0 and (", loading %d items..."):format(G.missing) or ""))
    end
    for i = 1, GEAR_ROWS do
      local b, r = list[i], G.rows[i]
      r.up = b
      if b then
        local need = b.minLevel <= (G.plevel or 0) and "|cff33ff99now|r" or ("|cffffd100at %d|r"):format(b.minLevel)
        r:SetItem(b.id, ("%s%s|r  -  %s  -  %s  -  ilvl %d vs %d |cff33ff99(+%d)|r  -  %s"):format(ns.QColor(b.id),
          GetItemInfo(b.id) or b.id, b.slot, need, b.ilvl, b.cur, b.gain, Money(b.price)))
        ns.SetQuickButton(r.snipe, b.id)
        r.snipe:Show()
      else
        r:SetItem(nil, i == 1 and db.gearLows and "|cff888888No upgrades found. Try more look-ahead levels or a higher max price.|r" or "")
        r.snipe:Hide()
      end
    end
  end)
end

local function BuildSettingsPanel(f)
  local p = f.AddTab("Settings")
  ns.Label(p, "Alerts", 14, -32, "GameFontNormal")
  ns.Check(p, "Sound on new deal", 14, -50, "alertSound")
  ns.Check(p, "Flash on new deal", 180, -50, "alertFlash")

  ns.Label(p, "Window", 14, -82, "GameFontNormal")
  local dock = ns.Check(p, "Dock next to the Auction House", 14, -100, "dock")
  dock:HookScript("OnClick", Dock)
  local mm = ns.Check(p, "Minimap button", 260, -100, "minimap")
  mm:HookScript("OnClick", function() if mini then mini:SetShown(db.minimap) end end)

  local function MoneyField(label, x, y, key, default)
    ns.Label(p, label, x, y)
    local e = ns.Input(p, nil, 100, x + 4, y - 14)
    e:SetText(Money(db[key] or default))
    e:SetScript("OnEditFocusLost", function(self)
      db[key] = ParseMoney(self:GetText()) or default
      self:SetText(Money(db[key]))
      Refresh()
    end)
    return e
  end
  ns.Label(p, "Pricing", 14, -128, "GameFontNormal")
  MoneyField("Undercut by", 14, -144, "undercut", 1)
  MoneyField("Deposit risk / unit", 150, -144, "depositRisk", 1)
  ns.Check(p, "Singles: undercut 1s (off = match lowest)", 14, -181, "silverUndercut")
  ns.Check(p, "Strict price lock (off = only your max)", 360, -278, "strictLock")
  local turbo = ns.Check(p, "Turbo scan (best with 4+ targets)", 360, -300, "turbo")
  local ak = ns.Check(p, "Any key confirms a ready quote", 360, -322, "anyKeyConfirm")
  local wh = ns.Check(p, "Mouse wheel = Smart key at the AH", 360, -344, "wheelSmart")
  -- 1.9.0: one press per bulk buy (on by default; off = 1.7.9's quote press + confirm press)
  local oc = ns.Check(p, "One press per bulk buy (within max)", 360, -366, "oneClick")
  oc:SetChecked(db.oneClick ~= false)
  wh:HookScript("OnClick", function() if ns.SyncWheel then pcall(ns.SyncWheel) end end)
  -- Bulk buying speed options
  local function NumField(label, x, y, key, default, maxv)
    ns.Label(p, label, x, y)
    local e = ns.Input(p, nil, 50, x + 4, y - 14)
    e:SetNumeric(true)
    e:SetText(tostring(db[key] or default))
    e:SetScript("OnTextChanged", function(self, user)
      local v = tonumber(self:GetText())
      if user and v then db[key] = math.min(v, maxv) end
    end)
  end
  NumField("Max units / buy (0 = all)", 290, -228, "chunk", 0, 10000)
  NumField("Quote tolerance % over max", 450, -228, "quoteTol", 0, 25)

  ns.Label(p, "Budget guard (0 = off)", 14, -204, "GameFontNormal")
  MoneyField("Keep in reserve", 14, -220, "reserve", 0)
  MoneyField("Max spend per target", 150, -220, "maxSpend", 0)

  -- Quick keys: bind Buy next / Confirm to any key or extra mouse button right here.
  ns.Label(p, "Quick keys (any key or mouse button)", 290, -134, "GameFontNormal")
  local catcher = CreateFrame("Frame", "GoldstrikeKeyCatcher", UIParent)
  catcher:SetAllPoints(UIParent)
  catcher:SetFrameStrata("FULLSCREEN_DIALOG")
  catcher:EnableMouse(true)
  catcher:EnableMouseWheel(true)
  catcher:Hide()
  local hint = catcher:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
  hint:SetPoint("CENTER")
  hint:SetText("Goldstrike: press the key or mouse button to use (Esc cancels)")
  local MODS = { LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true, LALT = true, RALT = true }
  local keyButtons = {}
  local function KeyText(action)
    local k = GetBindingKey and GetBindingKey(action)
    return k and (GetBindingText and GetBindingText(k) or k) or "not set"
  end
  local function Finish(key)
    catcher:Hide()
    catcher:EnableKeyboard(false)
    local action = catcher.action
    catcher.action = nil
    if not (key and action) then Refresh() return end
    if InCombatLockdown and InCombatLockdown() then return Print("Can't change key bindings in combat.") end
    local mods = (IsAltKeyDown() and "ALT-" or "") .. (IsControlKeyDown() and "CTRL-" or "") .. (IsShiftKeyDown() and "SHIFT-" or "")
    key = mods .. key
    local old = GetBindingAction(key)
    while GetBindingKey(action) do SetBinding(GetBindingKey(action)) end -- remove this action's old keys
    SetBinding(key, action)
    SaveBindings(GetCurrentBindingSet and GetCurrentBindingSet() or 1)
    local names = { GOLDSTRIKE_SMART = "Smart key", GOLDSTRIKE_BUY = "Buy next", GOLDSTRIKE_CONFIRM = "Confirm", GOLDSTRIKE_POSTNEXT = "Post next" }
    Print(("%s is now on %s%s."):format(names[action] or action, key,
      (old and old ~= "" and old ~= action) and (" (it was " .. old .. ")") or ""))
    Refresh()
  end
  catcher:SetScript("OnKeyDown", function(_, key)
    if key == "ESCAPE" then return Finish(nil) end
    if MODS[key] then return end
    Finish(key)
  end)
  catcher:SetScript("OnMouseDown", function(_, button)
    local map = { MiddleButton = "BUTTON3", Button4 = "BUTTON4", Button5 = "BUTTON5" }
    if map[button] then Finish(map[button]) end -- left/right click are kept for the game
  end)
  catcher:SetScript("OnMouseWheel", function(_, delta) Finish(delta > 0 and "MOUSEWHEELUP" or "MOUSEWHEELDOWN") end)
  local function KeyButton(label, action, y, x, w)
    local b = Button(p, "", w or 300, 22, x or 290, y, function()
      catcher.action = action
      catcher:Show()
      catcher:EnableKeyboard(true)
      if catcher.SetPropagateKeyboardInput then catcher:SetPropagateKeyboardInput(false) end
    end)
    b.label, b.action = label, action
    keyButtons[#keyButtons + 1] = b
  end
  -- WoW allows one action per key, so the Smart key is the "same key for everything" option.
  KeyButton("Smart key (does it all)", "GOLDSTRIKE_SMART", -152)
  KeyButton("Buy", "GOLDSTRIKE_BUY", -176, 290, 148)
  KeyButton("Confirm", "GOLDSTRIKE_CONFIRM", -176, 442, 148)
  KeyButton("Post next", "GOLDSTRIKE_POSTNEXT", -200, 290, 148) -- each press still does one buy, confirm, post or cancel
  table.insert(ns.refreshHooks, function()
    for _, b in ipairs(keyButtons) do
      b:SetText(catcher.action == b.action and "Press a key..." or ("%s: %s"):format(b.label, KeyText(b.action)))
    end
  end)

  ns.Label(p, "Ignored sellers (their listings are skipped)", 14, -262, "GameFontNormal")
  local name = ns.Input(p, "GoldstrikeIgnoreBox", 160, 18, -280)
  local list = ns.Label(p, "", 14, -306, "GameFontHighlightSmall")
  list:SetWidth(570)
  list:SetJustifyH("LEFT")
  Button(p, "Ignore", 70, 22, 186, -279, function()
    local n = ns.Trim(name:GetText()):lower()
    if n ~= "" then db.ignore[n] = true name:SetText("") Refresh() end
  end)
  Button(p, "Unignore", 80, 22, 260, -279, function()
    db.ignore[ns.Trim(name:GetText()):lower()] = nil
    name:SetText("")
    Refresh()
  end)
  local cheapNote = ns.Label(p, "|cff888888On the modern AH, bulk goods (commodities) always sell cheapest-first, so ignoring can't skip them.|r", 14, -340, "GameFontHighlightSmall")
  cheapNote:SetWidth(330) -- wraps before the right-hand checkboxes
  cheapNote:SetJustifyH("LEFT")

  table.insert(ns.refreshHooks, function()
    local names = {}
    for n in pairs(db.ignore) do names[#names + 1] = n end
    table.sort(names)
    list:SetText(#names > 0 and table.concat(names, ", ") or "|cff888888Nobody ignored.|r")
  end)
end

------------------------------------------------------------------------
-- Wiring
------------------------------------------------------------------------

table.insert(ns.uiHooks, function(f)
  db = ns.GetDB()
  db.log = db.log or {}
  db.ignore = db.ignore or {}
  db.recipes = db.recipes or {}
  db.recipeSkill = db.recipeSkill or {}
  db.vendorFlip = db.vendorFlip or {}
  if not db.fix203 then
    db.fix203 = true
    FixDupSales()
  end
  if not db.fix170 then
    -- Placeholder listings at millions of gold got into price history and the Deals list. Drop them.
    db.fix170 = true
    for id, h in pairs(db.history or {}) do
      for i = #h, 1, -1 do if h[i].p > ns.SANE_MAX then table.remove(h, i) end end
      if #h == 0 then db.history[id] = nil end
    end
    for _, key in ipairs({ "finds", "vendorFinds" }) do
      local list = db[key]
      for i = #(list or {}), 1, -1 do
        local d = list[i]
        if (d.low or 0) > ns.SANE_MAX or (d.normal or 0) > ns.SANE_MAX or (d.profit or 0) > ns.SANE_MAX * 10 then table.remove(list, i) end
      end
    end
    for id, p in pairs(db.gearLows or {}) do if p > ns.SANE_MAX then db.gearLows[id] = nil end end
  end
  if not db.fix144 then
    -- Full scans before 1.4.4 stored bulk-item prices far too low. Start price data fresh.
    db.fix144 = true
    if db.lastFullScan then
      wipe(db.history)
      db.finds, db.vendorFinds, db.gearLows, db.findsAt, db.gearAt, db.lastFullScan = nil, nil, nil, nil, nil, nil
      C_Timer.After(5, function()
        Print("Price history was reset: earlier full scans misread bulk items. Run a Full AH scan to rebuild it.")
      end)
    end
  end
  if db.minimap == nil then db.minimap = true end
  if db.dock == nil then db.dock = true end
  db.reserve = db.reserve or 0
  db.maxSpend = db.maxSpend or 0
  if not db.lists then
    db.lists = { Default = db.targets }
    db.activeList = "Default"
  end
  if not db.lists[db.activeList] then db.activeList = next(db.lists) end
  db.targets = db.lists[db.activeList]

  BuildPopup()
  BuildListControls(f)
  BuildDealsPanel(f)
  BuildMoversPanel(f)
  BuildDataPanel(f)
  local L = BuildLedgerPanel(f)
  L.tabIndex = #f.panels
  local C = BuildCraftPanel(f)
  C.tabIndex = #f.panels
  BuildGearPanel(f)
  BuildSettingsPanel(f)
  BuildMinimap()
end)

------------------------------------------------------------------------
-- Vendor flips: sell what you bought for vendoring, one stack per click at any vendor
------------------------------------------------------------------------

local sellBtn
local function FlipStacks()
  local out, total = {}, 0
  local NumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
  for bag = 0, (NUM_BAG_SLOTS or 4) do
    for slot = 1, (NumSlots and NumSlots(bag)) or 0 do
      local id, count
      if C_Container and C_Container.GetContainerItemInfo then
        local i = C_Container.GetContainerItemInfo(bag, slot)
        id, count = i and i.itemID, i and i.stackCount
      else
        local _, c, _, _, _, _, _, _, _, iid = GetContainerItemInfo(bag, slot)
        id, count = iid, c
      end
      if id and (db.vendorFlip[id] or 0) > 0 then
        out[#out + 1] = { bag = bag, slot = slot, id = id, count = count or 1 }
        total = total + (count or 1)
      end
    end
  end
  return out, total
end

local function UpdateSellBtn()
  if not sellBtn then return end
  local stacks = FlipStacks()
  sellBtn:SetText(("Goldstrike: sell flips (%d)"):format(#stacks))
  sellBtn:SetShown(#stacks > 0)
end

local function ShowSellBtn()
  local mf = MerchantFrame
  if not mf then return end
  if not sellBtn then
    sellBtn = CreateFrame("Button", "GoldstrikeVendorSellButton", mf, "UIPanelButtonTemplate")
    sellBtn:SetSize(190, 24)
    sellBtn:SetPoint("TOPLEFT", mf, "TOPRIGHT", 4, -30)
    sellBtn:SetScript("OnClick", function()
      local s = FlipStacks()[1]
      if not s then return UpdateSellBtn() end
      local Use = (C_Container and C_Container.UseContainerItem) or UseContainerItem
      Use(s.bag, s.slot) -- with a vendor open, this sells the stack (one stack per click)
      local left = (db.vendorFlip[s.id] or 0) - s.count
      db.vendorFlip[s.id] = left > 0 and left or nil
      C_Timer.After(0.3, UpdateSellBtn)
    end)
  end
  UpdateSellBtn()
end

local ev = CreateFrame("Frame")
ev:SetScript("OnEvent", function(_, event)
  if not db then return end
  if event == "REPLICATE_ITEM_LIST_UPDATE" then OnReplicate()
  elseif event == "AUCTION_ITEM_LIST_UPDATE" then OnLegacyList()
  elseif event == "MAIL_INBOX_UPDATE" or event == "MAIL_SHOW" then SnapshotMail()
  elseif event == "MERCHANT_SHOW" then ShowSellBtn()
  elseif event == "AUCTION_HOUSE_SHOW" then Dock()
  elseif event == "AUCTION_HOUSE_CLOSED" then
    if full.state == "waiting" then full.state, ns.scanLock = "idle", nil end
  else CaptureRecipes() end
end)
for _, e in ipairs({ "REPLICATE_ITEM_LIST_UPDATE", "AUCTION_ITEM_LIST_UPDATE", "MAIL_INBOX_UPDATE", "MAIL_SHOW",
  "AUCTION_HOUSE_SHOW", "AUCTION_HOUSE_CLOSED", "MERCHANT_SHOW", "TRADE_SKILL_SHOW", "TRADE_SKILL_LIST_UPDATE", "TRADE_SKILL_DATA_SOURCE_CHANGED" }) do
  pcall(ev.RegisterEvent, ev, e)
end

-- Extra chat commands
local baseCmd = SlashCmdList.GOLDSTRIKE
SlashCmdList.GOLDSTRIKE = function(msg)
  local cmd, rest = (msg or ""):match("^(%S*)%s*(.-)%s*$")
  cmd = (cmd or ""):lower()
  if cmd == "scan" then return ns.StartFullScan() end
  if cmd == "history" then
    local id = ns.ResolveItem(rest)
    if not id then return Print("Item not known yet.") end
    local ui = ns.GetUI()
    if ui then ui:Show() end
    return ns.ShowHistory(id)
  end
  if cmd == "export" then
    return ShowPopup("Export list", "Copy this text (Ctrl+C) to back up or share the list.", ExportList(db.activeList), nil)
  end
  if cmd == "import" then
    return ShowPopup("Import list", "Paste a Goldstrike or Auctionator list (Ctrl+V), then OK.", "", ImportText)
  end
  if cmd == "ignore" and rest ~= "" then db.ignore[rest:lower()] = true return Print("Ignoring " .. rest) end
  if cmd == "unignore" and rest ~= "" then db.ignore[rest:lower()] = nil return Print("No longer ignoring " .. rest) end
  if cmd == "list" and rest ~= "" and db.lists[rest] then return UseList(rest) end
  if cmd == "minimap" then db.minimap = not db.minimap if mini then mini:SetShown(db.minimap) end return end
  if cmd == "ledger" then
    local sub = (rest or ""):lower()
    if sub == "undo" then UndoAssign() Refresh() return end
    if sub == "undofix" then UndoDupFix() Refresh() return end
    if sub == "mine" then AssignOld(Who()) Refresh() return end
    if sub == "all" or sub == "me" or sub == "old" then db.ledgerView = sub Refresh() return end
    return Print("/gs ledger me | all | old (which entries the Ledger shows) | mine (give entries with no character to this one) | undo | undofix (put back the sales the 2.0.3 repair removed)")
  end
  return baseCmd(msg)
end

ns.ExportList, ns.ImportText = ExportList, ImportText
ns.FindUpgrades, ns.LevelRows, ns.CraftRows = FindUpgrades, LevelRows, CraftRows
