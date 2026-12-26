-- Goldstrike: price-range Auction House sniper.
-- You choose an item, a price range per unit and an amount. Goldstrike searches
-- the AH as fast as the game's own search throttle allows and lists deals.
-- Every purchase needs one key press (or click) from you. Nothing is bought
-- automatically, and the AH throttle is always respected.

local ADDON, ns = ...
ns.uiHooks, ns.refreshHooks = {}, {}

local MODERN = C_AuctionHouse ~= nil and C_AuctionHouse.SendSearchQuery ~= nil
local GetItemInfo = (C_Item and C_Item.GetItemInfo) or GetItemInfo

local db                 -- saved variables
local deals = {}         -- current buyable deals, cheapest unit price first
local scanning = false
local ahOpen = false
local scanIdx = 0
local waiting = nil      -- { target, sent } while a search is in flight
local pending = nil      -- purchase in progress
local legacyHoldUntil = 0
local lookup = nil       -- { text, sent } while an item-name search is in flight
local editing = nil      -- index of the target being edited in the window
local ui
local OnLookupResults    -- set in the UI section
local checkQueue = {}    -- itemIDs waiting for a price check (Sell / Cancel)
local ownedRequest = nil -- true when an owned-auctions query should be sent
local OnOwnedUpdate      -- set in the Cancel section
local lastPostAt         -- time of the last post that the game hasn't confirmed yet
local pendingFees = {}   -- { id, amt, at } deposits of posts not yet confirmed, oldest first
local holdUntil = 0      -- after a failed / cancelled buy, AH requests wait until this time
local HOLD_AFTER_FAIL = 0.25 -- only after an error message / failed buy; clean cancels don't wait
local turboMisses, turboBroken = 0, false -- turbo scan falls back if the client never answers it
local ghosts = {}         -- itemID -> { sig, untilT }: listings that failed a quote (already sold)
local turboQueue = {}     -- targets the last turbo scan found within their max, searched next
local QuoteLimit          -- set in the purchase section
local BuyLabel           -- set in the UI section
local QUOTE_MAX_AGE = 3  -- never confirm a quote older than this (prices may have jumped)
local latePending = nil  -- a confirmed buy that timed out: still logged if the AH answers late
local lastRows = {}      -- itemID -> { {unit, qty}, ... } other sellers' listings from the last price check
local sellRound = nil    -- Sell queue: { done = {itemID=true}, started = time }

local QUERY_TIMEOUT = 2.5
local QUOTE_WAIT = 4     -- an unconfirmed quote is dropped after this long, so searching resumes
local DEAL_TTL = 4       -- a deal not re-confirmed by a search within this long is dropped as stale
local GHOST_TTL = 6      -- listings that just failed a quote are ignored this long if a search still shows them
local RETRY_TTL = 3      -- a "what's left" offer after a missed buy is only shown this long
local STUCK_QUOTE = 2    -- a new Buy press replaces a quote request with no answer after this long
local STUCK_CONFIRM = 3  -- ...or a confirmed buy with no answer
local LEGACY_HOLD = 4    -- seconds to keep a legacy result page alive so row indexes stay valid

------------------------------------------------------------------------
-- Helpers
------------------------------------------------------------------------

local function Print(msg)
  DEFAULT_CHAT_FRAME:AddMessage("|cffffd100Goldstrike|r: " .. tostring(msg))
end

local function Money(c)
  c = math.floor(c or 0)
  local g, s, cc = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  local out = ""
  if g > 0 then out = out .. g .. "g" end
  if s > 0 then out = out .. s .. "s" end
  if cc > 0 or out == "" then out = out .. cc .. "c" end
  return out
end

-- "1g2s3c", "22c", "1s50c", "150" (bare number = copper)
local function ParseMoney(s)
  if not s or s == "" then return nil end
  s = s:lower()
  if s:match("^%d+$") then return tonumber(s) end
  local total, found = 0, false
  for digits, unit in s:gmatch("(%d+)%s*([gsc])") do
    local num = tonumber(digits)
    found = true
    if unit == "g" then total = total + num * 10000
    elseif unit == "s" then total = total + num * 100
    else total = total + num end
  end
  return found and total or nil
end

-- "18c-22c" or "22c" (max only, min = 0)
local function ParseRange(s)
  local a, b = s:match("^([^%-]+)%-(.+)$")
  if a then
    local lo, hi = ParseMoney(a), ParseMoney(b)
    if lo and hi and lo <= hi then return lo, hi end
    return nil
  end
  local hi = ParseMoney(s)
  if hi then return 0, hi end
end

local function Trim(s) return ((s or ""):gsub("^%s+", ""):gsub("%s+$", "")) end

-- Remember every item name we learn, so typed names resolve even when the game hasn't cached the item.
local function LearnName(id, name)
  if db and id and type(name) == "string" and name ~= "" then db.names[name:lower()] = id end
end

local function BagLookup(lname)
  local NumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
  for bag = 0, (NUM_BAG_SLOTS or 4) do
    for slot = 1, (NumSlots and NumSlots(bag)) or 0 do
      local id
      if C_Container and C_Container.GetContainerItemInfo then
        local i = C_Container.GetContainerItemInfo(bag, slot)
        id = i and i.itemID
      else
        id = select(10, GetContainerItemInfo(bag, slot))
      end
      local n = id and GetItemInfo(id)
      if n and n:lower() == lname then return id, n end
    end
  end
end

local function ResolveItem(text)
  text = Trim(text)
  local id = tonumber(text) or tonumber(text:match("item:(%d+)"))
  local name, link
  if id then
    name, link = GetItemInfo(id)
  else
    local plain = Trim(text:match("%[(.-)%]") or text)
    name, link = GetItemInfo(plain)
    if link then id = tonumber(link:match("item:(%d+)")) end
    if not id then id, name = BagLookup(plain:lower()) end
    if not id and db and db.names[plain:lower()] then
      id = db.names[plain:lower()]
      name = GetItemInfo(id) or plain
    end
    name = name or plain
  end
  if id then LearnName(id, name) end
  return id, name or text
end

local function Remaining(t) return math.max(0, t.amount - t.bought) end

-- True while t is still on the active target list (it may have been removed, or the list switched).
local function IsTarget(t)
  for _, x in ipairs(db.targets) do if x == t then return true end end
  return false
end

local function ActiveTargets()
  local list = {}
  for _, t in ipairs(db.targets) do
    if not t.off and Remaining(t) > 0 then list[#list + 1] = t end
  end
  return list
end

------------------------------------------------------------------------
-- Price history and market value (our own data; works without TSM)
------------------------------------------------------------------------

local HISTORY_MAX = 300   -- samples kept per item
local MIN_SAMPLES = 3     -- samples needed before a market value is trusted

local marketCache = {}

-- Listings above this per-unit price are placeholders / troll listings (some show up at millions
-- of gold). They're never recorded and never count as deals.
local SANE_MAX = 50000000 -- 5,000g per unit

local function RecordPrice(itemID, price)
  if not price or price <= 0 or price > SANE_MAX then return end
  marketCache[itemID] = nil
  local h = db.history[itemID]
  if not h then h = {} db.history[itemID] = h end
  local now, last = time(), h[#h]
  if last and now - last.t < 60 then
    last.p = math.min(last.p, price)      -- one sample per minute: keep that minute's low
  else
    h[#h + 1] = { t = now, p = price }
    if #h > HISTORY_MAX then table.remove(h, 1) end
  end
end

-- Median of the last 24h of scan lows (all samples if fewer than MIN_SAMPLES in 24h).
local function MarketRaw(itemID)
  local h = db.history[itemID]
  if not h then return nil end
  local cutoff, vals = time() - 86400, {}
  for _, smp in ipairs(h) do if smp.t >= cutoff then vals[#vals + 1] = smp.p end end
  if #vals < MIN_SAMPLES then
    vals = {}
    for _, smp in ipairs(h) do vals[#vals + 1] = smp.p end
  end
  if #vals < MIN_SAMPLES then return nil end
  table.sort(vals)
  return vals[math.floor((#vals + 1) / 2)]
end

-- Cached for a few seconds: the window refreshes 10 times a second.
local function Market(itemID)
  if not itemID then return nil end
  local c, now = marketCache[itemID], GetTime()
  if c and now - c.at < 3 then return c.v end
  local v = MarketRaw(itemID)
  marketCache[itemID] = { v = v, at = now }
  return v
end

local function SellPrice(t)
  if t.sell then return t.sell end
  if t.sellPct then
    local m = Market(t.itemID)
    return m and math.floor(m * t.sellPct / 100)
  end
end

-- Flip math: max buy = (sell after 5% AH cut - deposit risk) / (1 + margin).
local function FlipMax(sell, margin)
  return math.max(0, math.floor((0.95 * sell - (db.depositRisk or 1)) / (1 + (margin or 20) / 100)))
end

-- The max price actually used this scan, or nil if it depends on a market value we don't have yet.
local function EffMax(t)
  if t.sell or t.sellPct then
    local sell = SellPrice(t)
    return sell and FlipMax(sell, t.margin)
  end
  if t.maxPct then
    local m = Market(t.itemID)
    return m and math.floor(m * t.maxPct / 100)
  end
  return t.max
end

local function InRange(t, unit)
  local mx = EffMax(t)
  return mx ~= nil and unit >= t.min and unit <= mx
end

-- How a target's max is set, for display.
local function MaxLabel(t)
  local mx = EffMax(t)
  local cur = mx and Money(mx) or "?"
  if t.sell then return ("%s (sell %s, %d%%)"):format(cur, Money(t.sell), t.margin or 20) end
  if t.sellPct then return ("%s (sell %d%% mkt, %d%%)"):format(cur, t.sellPct, t.margin or 20) end
  if t.maxPct then return ("%s (%d%% mkt)"):format(cur, t.maxPct) end
  return cur
end

------------------------------------------------------------------------
-- Deal alert: sound + flash when a new best deal appears
------------------------------------------------------------------------

local alertSig = {}

local function Alert(d)
  if db.alertSound then
    local kit = SOUNDKIT and SOUNDKIT.RAID_WARNING or 8959
    pcall(PlaySound, kit, "Master")
  end
  if db.alertFlash then
    if FlashClientIcon then pcall(FlashClientIcon) end
    if ui and ui.flashAnim then ui.flashAnim:Stop() ui.flashAnim:Play() end
    if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo then
      RaidNotice_AddMessage(RaidWarningFrame, ("Goldstrike: %d x %s @ %s"):format(d.qty, d.target.name or "?", Money(d.unit)),
        ChatTypeInfo["RAID_WARNING"])
    end
  end
end

------------------------------------------------------------------------
-- Deals
------------------------------------------------------------------------

local function ClearDeals(target)
  for i = #deals, 1, -1 do
    if not target or deals[i].target == target then table.remove(deals, i) end
  end
end

local function AddDeal(d)
  d.expires = d.expires or (GetTime() + DEAL_TTL)
  deals[#deals + 1] = d
  table.sort(deals, function(a, b) return a.unit < b.unit end)
end

-- Call after a target's results are collected: alerts once per new best deal.
-- After searching a Deals / Gear item: tell the Deals and Gear lists what's really still there,
-- so listings other players already bought disappear.
local function QuickResult(t)
  if not (t.quick and ns.OnQuickResult) then return end
  local qty, low = 0, nil
  for _, d in ipairs(deals) do
    if d.target == t then qty = qty + d.qty low = math.min(low or d.unit, d.unit) end
  end
  ns.OnQuickResult(t, qty, low)
  if qty == 0 then
    -- Gone: stop treating it as a quick buy, and drop the target if nothing was bought.
    t.quick = nil
    if t.bought == 0 then
      for i, x in ipairs(db.targets) do if x == t then table.remove(db.targets, i) break end end
    end
  end
end

local function CheckAlert(t)
  local best
  for _, d in ipairs(deals) do
    if d.target == t then best = d break end
  end
  if not best then alertSig[t] = nil return end
  local sig = best.unit .. ":" .. best.qty
  if alertSig[t] ~= sig then
    alertSig[t] = sig
    Alert(best)
  end
end

------------------------------------------------------------------------
-- Modern AH (C_AuctionHouse)
------------------------------------------------------------------------

local SORTS
local function ModernSorts()
  if not SORTS then
    SORTS = { { sortOrder = Enum.AuctionHouseSortOrder.Price, reverseSort = false } }
  end
  return SORTS
end

local function ModernReady() return C_AuctionHouse.IsThrottledMessageSystemReady() end

local function ModernQuery(t)
  C_AuctionHouse.SendSearchQuery(C_AuctionHouse.MakeItemKey(t.itemID), ModernSorts(), true)
end

local function CollectCommodity(t)
  ClearDeals(t)
  if not IsTarget(t) then return end
  local need = Remaining(t)
  -- Smaller bulk buys get through more often: if others grab some of the cheapest units first,
  -- a small quote still averages under your max. (Settings: Max units per bulk buy, 0 = no limit.)
  if (db.chunk or 0) > 0 then need = math.min(need, db.chunk) end
  local n = C_AuctionHouse.GetNumCommoditySearchResults(t.itemID) or 0
  local first = n > 0 and C_AuctionHouse.GetCommoditySearchResultInfo(t.itemID, 1)
  if first then RecordPrice(t.itemID, first.unitPrice) end
  local mx = EffMax(t)
  if not mx then return end
  local qty, cost, high, sig = 0, 0, nil, {}
  for i = 1, n do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(t.itemID, i)
    if not r or r.unitPrice > mx then break end
    -- The game sells commodities cheapest-first, so a min price can't skip rows:
    -- stop if the cheapest available rows are under the range.
    if r.unitPrice < t.min then
      qty = 0
      break
    end
    local avail = r.quantity - (r.numOwnerItems or 0)
    if avail > 0 then
      local take = math.min(avail, need - qty)
      qty, cost, high = qty + take, cost + take * r.unitPrice, r.unitPrice
      sig[#sig + 1] = r.unitPrice .. "x" .. avail
      if qty >= need then break end
    end
  end
  sig = table.concat(sig, ",")
  -- The AH can keep showing listings for a moment after they sold. If these exact listings just
  -- failed a quote, don't offer them again until they change or a few seconds pass.
  local g = ghosts[t.itemID]
  if g and g.sig == sig and GetTime() < g.untilT then qty = 0 end
  if qty > 0 then
    AddDeal({ target = t, commodity = true, qty = qty, total = cost, unit = math.floor(cost / qty), high = high, sig = sig })
  end
  CheckAlert(t)
  QuickResult(t)
end

local function CollectItems(t, itemKey)
  ClearDeals(t)
  if not IsTarget(t) then return end
  local n = C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0
  local low
  for i = 1, n do
    local r = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
    local ignored = r and ns.IsIgnored and r.owners and ns.IsIgnored(r.owners[1])
    if r and r.buyoutAmount and not r.containsOwnerItem and not ignored then
      local q = math.max(r.quantity or 1, 1)
      -- buyoutAmount is the price PER UNIT (the AH window shows "444 @ 3s" for such lots), so the lot costs unit x q.
      -- PlaceBid gets buyoutAmount exactly as the game gave it, like Blizzard's own Buyout button.
      local unit = r.buyoutAmount
      low = math.min(low or unit, unit)
      if InRange(t, unit) and q <= Remaining(t) then
        AddDeal({ target = t, auctionID = r.auctionID, buyout = r.buyoutAmount, total = unit * q, qty = q, unit = unit })
      end
    end
  end
  RecordPrice(t.itemID, low)
  CheckAlert(t)
  QuickResult(t)
end

------------------------------------------------------------------------
-- Legacy AH (QueryAuctionItems, Classic-style clients)
------------------------------------------------------------------------

local function LegacyReady()
  return CanSendAuctionQuery() and GetTime() >= legacyHoldUntil
end

local function LegacyQuery(t)
  pcall(SortAuctionClearSort, "list")
  pcall(SortAuctionSetSort, "list", "unitprice", false)
  QueryAuctionItems(t.name, nil, nil, 0, false, nil, false, true)
end

local function CollectLegacy(t)
  ClearDeals()
  if not IsTarget(t) then return end
  local me = UnitName("player")
  local low
  for i = 1, GetNumAuctionItems("list") do
    local _, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, itemID = GetAuctionItemInfo("list", i)
    if itemID == t.itemID and buyout and buyout > 0 and owner ~= me and not (ns.IsIgnored and ns.IsIgnored(owner)) then
      count = math.max(count or 1, 1)
      local unit = math.floor(buyout / count)
      low = math.min(low or unit, unit)
      if InRange(t, unit) and count <= Remaining(t) then
        AddDeal({ target = t, index = i, buyout = buyout, qty = count, unit = unit, itemID = itemID })
      end
    end
  end
  RecordPrice(t.itemID, low)
  CheckAlert(t)
  QuickResult(t)
  if #deals > 0 then legacyHoldUntil = GetTime() + LEGACY_HOLD end
end

------------------------------------------------------------------------
-- Scan loop: sends the next search only when the game says it may.
------------------------------------------------------------------------

local forceNext = nil -- target to search again first, after a missed buy

local function NextTarget()
  if forceNext then
    local t = forceNext
    forceNext = nil
    if IsTarget(t) and not t.off and Remaining(t) > 0 then return t end
  end
  while turboQueue[1] do
    local t = table.remove(turboQueue, 1)
    if IsTarget(t) and not t.off and Remaining(t) > 0 then return t end
  end
  local list = {}
  for _, t in ipairs(ActiveTargets()) do
    list[#list + 1] = t
    if t.priority then list[#list + 1] = t end
  end
  if #list == 0 then return nil end
  scanIdx = scanIdx % #list + 1
  return list[scanIdx]
end

local function Tick()
  local now = GetTime()
  if waiting and now - waiting.sent > QUERY_TIMEOUT then
    if waiting.turbo then
      turboMisses = turboMisses + 1
      if turboMisses >= 2 then turboBroken = true Print("Turbo scan got no answer from this AH. Using one-by-one searches.") end
    end
    waiting = nil
  end
  -- A buy with no answer is dropped quickly so searching (and the next deal) never waits on it:
  -- a quote request after 2s, a confirmed buy after 3s, an unconfirmed quote after 4s.
  local limit = pending and ((pending.stage == "price" and STUCK_QUOTE) or (pending.stage == "done" and STUCK_CONFIRM) or QUOTE_WAIT)
  if pending and now - pending.started > limit then
    if pending.commodity and pending.stage ~= "done" then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
    local t = pending.target
    if pending.stage == "confirm" then
      Print("Quote expired before you confirmed. Nothing was bought.")
    elseif pending.stage == "done" then
      -- The buy was sent. On a slow connection the answer can still come. It's kept aside (nothing
      -- waits on it) so a late success is still logged and counted.
      Print("No answer yet for that buy. Moving on; if it goes through it's still logged.")
      latePending = pending
      latePending.expires = now + 60
    else
      Print("No answer for that quote. Moving on.")
    end
    pending = nil
    if t and IsTarget(t) and not t.off and Remaining(t) > 0 then forceNext = t end
  end
  if ns.scanLock then return end -- a full AH scan is running
  -- Nothing else goes to the AH while a buy is open, or for a moment after one failed.
  if pending or now < holdUntil then return end
  if lookup then
    if lookup.sent and now - lookup.sent > QUERY_TIMEOUT then
      local l = lookup
      lookup = nil
      OnLookupResults(l, {})
      return
    end
    if not lookup.sent and ahOpen and not waiting then
      local ready = MODERN and ModernReady() or (not MODERN and CanSendAuctionQuery())
      if ready then
        lookup.sent = now
        if MODERN then
          C_AuctionHouse.SendBrowseQuery({ searchString = lookup.text, sorts = ModernSorts(), filters = {}, itemClassFilters = {} })
        else
          QueryAuctionItems(lookup.text, nil, nil, 0, false, nil, false, not lookup.broad)
        end
      end
    end
    return
  end
  if ahOpen and not waiting and not pending and (ownedRequest or #checkQueue > 0) then
    local ready = MODERN and ModernReady() or (not MODERN and CanSendAuctionQuery())
    if not ready then return end
    if ownedRequest then
      ownedRequest = nil
      if MODERN then C_AuctionHouse.QueryOwnedAuctions(ModernSorts()) else GetOwnerAuctionItems() end
      return
    end
    local id = checkQueue[1]
    local name = GetItemInfo(id)
    if not MODERN and not name then return end
    table.remove(checkQueue, 1)
    waiting = { check = true, itemID = id, sent = now }
    if MODERN then
      C_AuctionHouse.SendSearchQuery(C_AuctionHouse.MakeItemKey(id), ModernSorts(), true)
    else
      pcall(SortAuctionClearSort, "list")
      pcall(SortAuctionSetSort, "list", "unitprice", false)
      QueryAuctionItems(name, nil, nil, 0, false, nil, false, true)
    end
    return
  end
  -- forceNext also runs while stopped: a missed bulk buy re-checks its item at once.
  if not ((scanning or forceNext) and ahOpen) or waiting or pending then return end
  if MODERN and not ModernReady() then return end
  if not MODERN and not LegacyReady() then return end

  -- Turbo scan: one search returns the lowest price of EVERY target, so with 3 targets each item is
  -- checked about 3x as often as searching them one by one. A target priced within its max is then
  -- searched on its own straight away to get the listings to buy. Falls back to one-by-one searching
  -- if this client doesn't answer turbo searches.
  if MODERN and scanning and not forceNext and not turboQueue[1] and db.turbo ~= false and not turboBroken and C_AuctionHouse.SearchForItemKeys then
    local list, keys = ActiveTargets(), {}
    if #list >= 2 then
      for _, x in ipairs(list) do keys[#keys + 1] = C_AuctionHouse.MakeItemKey(x.itemID) end
      waiting = { turbo = true, targets = list, sent = now }
      C_AuctionHouse.SearchForItemKeys(keys, ModernSorts())
      return
    end
  end

  local t
  if scanning then
    t = NextTarget()
  else
    t, forceNext = forceNext, nil
    if not (IsTarget(t) and not t.off and Remaining(t) > 0) then return end
  end
  if not t then
    scanning = false
    local anyOn = false
    for _, x in ipairs(db.targets) do if not x.off then anyOn = true end end
    Print(#db.targets == 0 and "No targets yet. Add one on the Snipe tab, then press Start."
      or (not anyOn and "All targets are turned off. Turn one on in the target list.") or "All targets filled. Scanning stopped.")
    return
  end
  if not t.name or t.name == "" then t.name = select(1, GetItemInfo(t.itemID)) end
  if not MODERN and not t.name then return end

  waiting = { target = t, sent = now }
  if MODERN then ModernQuery(t) else LegacyQuery(t) end
end

------------------------------------------------------------------------
-- Buying: one call per key press
------------------------------------------------------------------------

local function StartPending(d, extra)
  pending = { target = d.target, qty = d.qty, total = d.total or d.buyout, started = GetTime() }
  for k, v in pairs(extra or {}) do pending[k] = v end
end

-- onlyItem (optional): buy the best deal for that item only (Buy buttons on the Deals and Gear tabs).
function Goldstrike_BuyNext(onlyItem)
  if not ahOpen then return end
  if type(onlyItem) ~= "number" then onlyItem = nil end

  -- Second press on a commodity: confirm the quoted price.
  if pending and pending.stage == "confirm" then
    -- Price safety, checked again at the moment of confirming: the quote must still be within your
    -- max (in case you changed it) and fresh. A stale quote is cancelled; your next press re-quotes.
    local age = GetTime() - pending.started
    if age > QUOTE_MAX_AGE or math.floor(pending.total / pending.qty) > QuoteLimit(pending) then
      pcall(C_AuctionHouse.CancelCommoditiesPurchase)
      Print(age > QUOTE_MAX_AGE and "That quote was too old to trust. Cancelled; press again for a fresh one."
        or "That quote is now over your max. Cancelled.")
      local t = pending.target
      pending = nil
      if t and IsTarget(t) and not t.off and Remaining(t) > 0 then forceNext = t end
      ns.Refresh()
      return
    end
    pending.stage = "done"
    pending.started = GetTime()
    C_AuctionHouse.ConfirmCommoditiesPurchase(pending.target.itemID, pending.qty)
    ns.Refresh()
    return
  end
  if pending then
    -- A buy with no answer for a while must never block the next deal: drop it and carry on.
    -- (A confirmed one is kept aside, so a late success is still logged.)
    local age = GetTime() - pending.started
    if (pending.stage == "price" and age > STUCK_QUOTE) or (pending.stage == "done" and age > STUCK_CONFIRM) then
      if pending.commodity then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
      if pending.stage == "done" then latePending = pending latePending.expires = GetTime() + 60 end
      Print("The last buy got no answer. Moving on to this deal.")
      pending = nil
    else
      return
    end
  end

  -- Take the first deal that still fits what's left to buy (amounts change after every purchase).
  local d
  local i = 1
  while deals[i] do
    local c = deals[i]
    if c.expires and GetTime() > c.expires then
      table.remove(deals, i)
    elseif onlyItem and c.target.itemID ~= onlyItem then
      i = i + 1
    else
      table.remove(deals, i)
      local rem = (IsTarget(c.target) and not c.target.off) and Remaining(c.target) or 0
      if rem > 0 and (c.commodity or c.qty <= rem) then
        if c.commodity and c.qty > rem then
          c.total = math.floor(c.total * rem / c.qty)
          c.qty = rem
        end
        d = c
        break
      end
    end
  end
  if not d then return end
  if ns.CanBuy then
    local ok, why = ns.CanBuy(d.target, d.total or d.buyout)
    if not ok then
      table.insert(deals, 1, d)
      Print(why)
      return
    end
  end

  if MODERN then
    if d.commodity then
      -- Price lock: the dearest unit price in this deal. The quote must come back at or under it.
      -- Fast mode (default): the only limit is your max. Strict lock (Settings): the dearest unit you saw.
      StartPending(d, { commodity = true, stage = "price", sig = d.sig, lock = db.strictLock and (d.high or d.unit) or EffMax(d.target) })
      ns.ourStart = true
      C_AuctionHouse.StartCommoditiesPurchase(d.target.itemID, d.qty)
      ns.ourStart = nil
      ns.Refresh()
    else
      StartPending(d, { auctionID = d.auctionID, stage = "done" })
      C_AuctionHouse.PlaceBid(d.auctionID, d.buyout)
    end
  else
    -- Re-check the row: the result page may have changed since the scan.
    local _, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = GetAuctionItemInfo("list", d.index)
    if itemID ~= d.itemID or buyout ~= d.buyout or count ~= d.qty then
      Print("That listing changed. Skipped it.")
      return
    end
    StartPending(d, { stage = "done" })
    PlaceAuctionBid("list", d.index, d.buyout)
  end
end

local function PurchaseDone(ok)
  if not pending then return end
  local t = pending.target
  if ok then
    t.bought = t.bought + pending.qty
    if ns.OnBought then ns.OnBought(t, pending.qty, pending.total) end
    Print(("Bought %d x %s for %s. %d/%d done."):format(pending.qty, t.name or t.itemID, Money(pending.total), t.bought, t.amount))
    -- Drop or shrink remaining deals for this target so nothing buys past the amount.
    local rem = Remaining(t)
    for i = #deals, 1, -1 do
      local d = deals[i]
      if d.target == t then
        if rem <= 0 or (not d.commodity and d.qty > rem) then
          table.remove(deals, i)
        elseif d.commodity and d.qty > rem then
          d.total = math.floor(d.total * rem / d.qty)
          d.qty = rem
        end
      end
    end
    if rem <= 0 then
      Print(("%s target reached (%d/%d)."):format(t.name or t.itemID, t.bought, t.amount))
      if #ActiveTargets() == 0 then
        scanning = false
        Print("All targets filled. Scanning stopped.")
      end
    end
  end
  pending = nil
  if not ok then holdUntil = GetTime() + HOLD_AFTER_FAIL end
  -- Search the same item again straight away: the next chunk or a fresh listing is likely there.
  if ok and IsTarget(t) and Remaining(t) > 0 then forceNext = t end
end

------------------------------------------------------------------------
-- UI
------------------------------------------------------------------------

local DEAL_ROWS, TARGET_ROWS = 5, 6

------------------------------------------------------------------------
-- Graphics helpers: item icons, quality colours, hover tooltips
------------------------------------------------------------------------

local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"

local function ItemIcon(id)
  if not id then return QUESTION end
  local icon = (C_Item and C_Item.GetItemIconByID and C_Item.GetItemIconByID(id)) or (GetItemIcon and GetItemIcon(id))
  return icon or select(10, GetItemInfo(id)) or QUESTION
end

local function QColor(id)
  local q = id and select(3, GetItemInfo(id))
  local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  return (c and c.hex) or "|cffffffff"
end

local function AttachItemTooltip(frame)
  frame:SetScript("OnEnter", function(self)
    if self.itemID then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetItemByID(self.itemID)
      GameTooltip:Show()
    end
  end)
  frame:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- A row with an item icon, text and a hover tooltip.
local function IconRow(parent, width, height, x, y)
  local r = CreateFrame("Button", nil, parent)
  r:SetSize(width, height)
  r:SetPoint("TOPLEFT", x, y)
  r.icon = r:CreateTexture(nil, "ARTWORK")
  r.icon:SetSize(height, height)
  r.icon:SetPoint("LEFT")
  r.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  r.text:SetPoint("LEFT", r.icon, "RIGHT", 4, 0)
  r.text:SetWidth(width - height - 8)
  r.text:SetJustifyH("LEFT")
  r.text:SetWordWrap(false)
  AttachItemTooltip(r)
  function r:SetItem(id, text)
    self.itemID = id
    if id then self.icon:SetTexture(ItemIcon(id)) self.icon:Show() else self.icon:Hide() end
    self.text:SetText(text or "")
    self:Show()
  end
  return r
end

-- spec = { min, max | maxPct | sell | sellPct, margin }
-- Returns true, or nil + error text, or "lookup" when an AH name search was started.
local function AddTarget(itemText, spec, amount, editIndex, forcedID, forcedName)
  if not itemText or itemText == "" then return nil, "Type an item name, or shift-click / drag one in." end
  if not spec then return nil, "Bad price. Use e.g. 22c, 1s50c or 75%." end
  if not (spec.max or spec.maxPct or spec.sell or spec.sellPct) then
    return nil, "Set a Max price (22c or 75%), or a Sell price for automatic max."
  end
  spec.min = math.max(1, spec.min or 0) -- min buy is always at least 1c
  if spec.max and spec.min > spec.max then return nil, "Min is above Max." end
  amount = tonumber(amount)
  if not amount or amount < 1 then return nil, "Amount must be 1 or more." end
  local id, name = forcedID, forcedName
  if not id then id, name = ResolveItem(itemText) end
  if not id then
    if not ahOpen then return nil, "Item not known yet. Open the AH so I can search for it by name." end
    lookup = { text = Trim(itemText:match("%[(.-)%]") or itemText), tries = 0, spec = spec, amount = amount, editIndex = editIndex }
    return "lookup"
  end
  local t = editIndex and db.targets[editIndex]
  -- Typing a different item while a target is open for editing adds a new target
  -- instead of overwriting the one being edited.
  if t and t.itemID ~= id then t, editIndex = nil, nil end
  if t then
    ClearDeals(t)
  else
    t = { bought = 0 }
    db.targets[#db.targets + 1] = t
  end
  t.itemID, t.name, t.amount = id, name, amount
  t.min, t.max, t.maxPct, t.sell, t.sellPct, t.margin = spec.min or 0, spec.max, spec.maxPct, spec.sell, spec.sellPct, spec.margin
  alertSig[t] = nil
  Print(("%s %s: max %s, min %s, %d wanted."):format(editIndex and "Updated" or "Added", name, MaxLabel(t), Money(t.min), amount))
  return true
end

------------------------------------------------------------------------
-- Quick buy (Buy buttons on the Deals and Gear tabs). Click 1 searches the item right away,
-- the next click buys the cheapest listing in range (bulk goods: quote, then confirm).
-- Still one click per action; nothing is bought without a click.
------------------------------------------------------------------------

local function TargetFor(id)
  for _, t in ipairs(db.targets) do if t.itemID == id then return t end end
end

local function DealFor(id)
  for _, d in ipairs(deals) do if d.target.itemID == id then return d end end
end

-- "confirm", "buy" (+deal), "searching", or nil
function ns.QuickState(id)
  if pending and pending.target.itemID == id then return pending.stage == "confirm" and "confirm" or "busy" end
  local d = DealFor(id)
  if d then return "buy", d end
  local t = TargetFor(id)
  if t and t.quick and scanning and Remaining(t) > 0 and (forceNext == t or (waiting and waiting.target == t) or GetTime() - (t.quick or 0) < 8) then
    return "searching"
  end
end

function ns.QuickBuy(id, name, maxUnit, qty, tag)
  if not ahOpen then return Print("Open the Auction House first.") end
  local state = ns.QuickState(id)
  if state == "confirm" or state == "buy" then return Goldstrike_BuyNext(id) end
  if state == "busy" or state == "searching" then return end
  local t = TargetFor(id)
  if not t then
    local ok, err = AddTarget(tostring(id), { min = 0, max = maxUnit, margin = 20 }, qty, nil, id, name or GetItemInfo(id))
    if not ok then return Print(err) end
    t = TargetFor(id)
  else
    t.max, t.maxPct, t.sell, t.sellPct = maxUnit, nil, nil, nil
    t.amount = t.bought + qty -- exactly the units on offer, not more
  end
  t.tag, t.quick = tag or t.tag, GetTime()
  t.off = nil -- a Buy click means you want it, even if the target was switched off
  forceNext = t
  scanning = true
  Print(("Searching for %d x %s at up to %s each... click the button again when it shows the price."):format(qty, t.name or id, Money(maxUnit)))
  ns.Refresh() -- (Refresh is defined further down; ns.Refresh is set by load time)
end

local function RemoveTarget(n)
  local t = db.targets[n]
  if not t then return end
  ClearDeals(t)
  table.remove(db.targets, n)
  if editing and ui and ui.ResetForm then ui.ResetForm() end
  editing = nil
end

-- "22c" -> copper, "75%" -> nil, 75
local function ParsePriceOrPct(s)
  s = (s or ""):gsub("%s", "")
  if s == "" then return nil, nil end
  local pct = s:match("^(%d+)%%$")
  if pct then return nil, tonumber(pct) end
  return ParseMoney(s), nil
end

-- What the next click will do.
function BuyLabel()
  if pending and pending.stage == "confirm" then return ("|cff33ff99CONFIRM %s|r"):format(Money(pending.quoted)) end
  if pending and pending.stage == "price" then return "Getting quote..." end
  if pending then return "Buying..." end
  if deals[1] then return ("Buy %d @ %s"):format(deals[1].qty, Money(deals[1].unit)) end
  return scanning and "Watching..." or "Buy next"
end

local function Refresh()
  if ns.SyncAnyKey then ns.SyncAnyKey() end
  for i = #deals, 1, -1 do if deals[i].expires and GetTime() > deals[i].expires then table.remove(deals, i) end end
  if not ui then return end
  local active = #ActiveTargets()
  ui.status:SetText(("%s  |  %d active  |  %s"):format(
    scanning and "|cff33ff99Scanning|r" or "|cffff5555Stopped|r", active, MODERN and "modern AH" or "legacy AH"))

  local pages = math.max(1, math.ceil(#db.targets / TARGET_ROWS))
  ui.targetPage = math.min(ui.targetPage or 1, pages)
  ui.targetPageText:SetText(pages > 1 and ("%d/%d"):format(ui.targetPage, pages) or "")
  for i = 1, TARGET_ROWS do
    local idx = (ui.targetPage - 1) * TARGET_ROWS + i
    local row, t = ui.targetRows[i], db.targets[idx]
    row.index = idx
    if t then
      local done = Remaining(t) == 0 or t.off
      local mkt = Market(t.itemID)
      row:SetItem(t.itemID, ("%s%s%s|r  max %s  mkt %s  %d/%d%s"):format(t.priority and "|cffffd100*|r" or "",
        done and "|cff888888" or QColor(t.itemID), t.name or t.itemID, MaxLabel(t), mkt and Money(mkt) or "-", t.bought, t.amount,
        t.off and "  |cffff5555off|r" or ""))
      row.star:SetText(t.priority and "|cffffd100*|r" or "*")
      row.onoff:SetText(t.off and "|cffff5555Off|r" or "|cff33ff99On|r")
    else
      row:Hide()
    end
  end
  ui.noTargets:SetShown(#db.targets == 0)

  for i = 1, DEAL_ROWS do
    local d = deals[i]
    if d then
      ui.dealRows[i]:SetItem(d.target.itemID, ("%d x %s%s|r @ |cffffffff%s|r each (%s)"):format(d.qty, QColor(d.target.itemID),
        d.target.name or d.target.itemID, Money(d.unit), Money(d.total or d.buyout)))
    else
      ui.dealRows[i]:SetItem(nil, i == 1 and "|cff888888No deals in range yet|r" or "")
    end
  end
  if deals[1] then
    ui.bestIcon:SetTexture(ItemIcon(deals[1].target.itemID))
    ui.bestIcon:Show()
  else
    ui.bestIcon:Hide()
  end

  -- Live preview of the flip math while typing a Sell price.
  local sell, sellPct = ParsePriceOrPct(ui.sell:GetText())
  local margin = tonumber(ui.margin:GetText()) or 20
  if sell then
    ui.preview:SetText(("Auto max: %s"):format(Money(FlipMax(sell, margin))))
  elseif sellPct then
    ui.preview:SetText("Auto max: follows market")
  else
    ui.preview:SetText(db.autoMax and ui.autoInfo or "")
  end

  -- The buy buttons are never disabled: a disabled button swallows the click, and a click that
  -- started while it was disabled was lost even after it lit up. Each click does the right next step.
  local label = BuyLabel()
  ui.buy:SetText(label)
  ui.buy:SetEnabled(ahOpen)
  local ready = (pending and pending.stage == "confirm") or (not pending and deals[1] ~= nil)
  ui.buy.glow:SetShown(ready and true or false)
  ui.toggle:SetText(scanning and "Stop" or "Start")
  ui.toggle:SetEnabled(ahOpen)
  if ui.RefreshSell then ui.RefreshSell() end
  if ui.RefreshCancel then ui.RefreshCancel() end
  for _, fn in ipairs(ns.refreshHooks) do fn(ui) end
end

local function Label(parent, text, x, y, font)
  local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontNormalSmall")
  fs:SetPoint("TOPLEFT", x, y)
  fs:SetText(text)
  return fs
end

local function Input(parent, name, width, x, y)
  local e = CreateFrame("EditBox", name, parent, "InputBoxTemplate")
  e:SetSize(width, 20)
  e:SetPoint("TOPLEFT", x, y)
  e:SetAutoFocus(false)
  e:SetScript("OnEscapePressed", e.ClearFocus)
  e:SetScript("OnEnterPressed", e.ClearFocus)
  return e
end

local function Check(parent, text, x, y, key)
  local c = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
  c:SetSize(22, 22)
  c:SetPoint("TOPLEFT", x, y)
  c:SetChecked(db[key] and true or false)
  c:SetScript("OnClick", function(self) db[key] = self:GetChecked() and true or false end)
  local l = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  l:SetPoint("LEFT", c, "RIGHT", 0, 1)
  l:SetText(text)
  return c
end

------------------------------------------------------------------------
-- Price checks (used by Sell and Cancel): lowest price from OTHER sellers
------------------------------------------------------------------------

local function QueueCheck(itemID)
  for _, v in ipairs(checkQueue) do if v == itemID then return end end
  checkQueue[#checkQueue + 1] = itemID
end

local function StoreLow(itemID, low)
  db.lastLow[itemID] = { p = low, t = time() }
  RecordPrice(itemID, low)
  Refresh()
end

-- rows = { {unit, qty}, ... } from other sellers, passed on so the Deals / Gear lists can re-check themselves.
local function Checked(itemID, rows)
  lastRows[itemID] = rows
  if ns.OnPriceCheck then ns.OnPriceCheck(itemID, rows) end
end

local function CheckCommodity(itemID)
  local low, rows = nil, {}
  for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0 do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
    local avail = r and (r.quantity - (r.numOwnerItems or 0)) or 0
    if avail > 0 then
      low = low or r.unitPrice
      rows[#rows + 1] = { r.unitPrice, avail }
    end
  end
  StoreLow(itemID, low)
  Checked(itemID, rows)
end

local function CheckItems(itemKey)
  local low, rows = nil, {}
  for i = 1, C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0 do
    local r = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
    if r and r.buyoutAmount and not r.containsOwnerItem then
      local q = math.max(r.quantity or 1, 1)
      local unit = r.buyoutAmount -- per unit (see CollectItems)
      low = math.min(low or unit, unit)
      rows[#rows + 1] = { unit, q }
    end
  end
  StoreLow(itemKey.itemID, low)
  Checked(itemKey.itemID, rows)
end

local function CheckLegacy(itemID)
  ClearDeals() -- the result page changed, so old snipe row indexes are stale
  local me, low, rows = UnitName("player"), nil, {}
  for i = 1, GetNumAuctionItems("list") do
    local _, _, count, _, _, _, _, _, _, buyout, _, _, _, owner, _, _, id = GetAuctionItemInfo("list", i)
    if id == itemID and buyout and buyout > 0 and owner ~= me then
      local q = math.max(count or 1, 1)
      local unit = math.floor(buyout / q)
      low = math.min(low or unit, unit)
      rows[#rows + 1] = { unit, q }
    end
  end
  StoreLow(itemID, low)
  Checked(itemID, rows)
end

local function LastLow(itemID, since)
  local l = db.lastLow[itemID]
  if l and (not since or l.t >= since) then return l end
end

------------------------------------------------------------------------
-- Bags
------------------------------------------------------------------------

local NumSlots = (C_Container and C_Container.GetContainerNumSlots) or GetContainerNumSlots
local PickupBagItem = (C_Container and C_Container.PickupContainerItem) or PickupContainerItem

local function SlotInfo(bag, slot)
  if C_Container and C_Container.GetContainerItemInfo then
    local i = C_Container.GetContainerItemInfo(bag, slot)
    if i then return i.itemID, i.stackCount, i.isBound, i.hyperlink end
    return nil
  end
  local _, count, _, _, _, _, link, _, _, id, bound = GetContainerItemInfo(bag, slot)
  return id, count, bound, link
end

local sellItems, sellPage, sel = {}, 1, nil

local function ScanBags()
  local byID, list = {}, {}
  for bag = 0, (NUM_BAG_SLOTS or 4) do
    for slot = 1, NumSlots(bag) or 0 do
      local id, count, bound, link = SlotInfo(bag, slot)
      if id and not bound then
        local e = byID[id]
        if not e then
          e = { itemID = id, count = 0, bag = bag, slot = slot, link = link, name = GetItemInfo(id) or link }
          LearnName(id, GetItemInfo(id))
          byID[id] = e
          list[#list + 1] = e
        end
        e.count = e.count + (count or 1)
      end
    end
  end
  table.sort(list, function(a, b) return tostring(a.name) < tostring(b.name) end)
  sellItems = list
  if sel then
    local e = byID[sel.itemID]
    if e then sel.bag, sel.slot, sel.count = e.bag, e.slot, e.count else sel = nil end
  end
end

-- Suggested post price: lowest other seller minus undercut, never under your floor.
-- On the modern AH, single items (gear, bags...) can only be posted in whole silver: a price with
-- copper in it fails with "Internal auction error". Bulk goods (cloth etc.) take copper.
local function SilverOnly(itemID)
  if not MODERN then return false end
  local stack = select(8, GetItemInfo(itemID))
  return stack == 1
end

-- Round down to whole silver, but never under the floor (then round the floor up instead).
local function ToSilver(price, floor)
  local p = math.floor(price / 100) * 100
  if p < 100 then p = 100 end
  if floor and p < floor then p = math.ceil(floor / 100) * 100 end
  return p
end

local function Suggest(itemID)
  local l = LastLow(itemID)
  local silver = SilverOnly(itemID)
  -- Single items can't be undercut by copper, so by default they MATCH the lowest price
  -- (Settings: "Single items: undercut by 1s" switches to undercutting by a whole silver).
  local cut = silver and (db.silverUndercut and 100 or 0) or (db.undercut or 1)
  local base = (l and l.p) and (l.p - cut) or (db.lastPost[itemID] or Market(itemID))
  if not base then return nil end
  local floor = db.floors[itemID]
  if floor and base < floor then base = floor end
  base = math.max(1, base)
  if silver then base = ToSilver(base, floor) end
  return base
end

local DURATION_NAMES = MODERN and { "12h", "24h", "48h" } or { "Short", "Medium", "Long" }

function Goldstrike_Post()
  if not (ahOpen and sel and ui) then return end
  local s = ui.sellPanel
  local unit = ParseMoney(s.price:GetText())
  if not unit or unit < 1 then return Print("Set a price per unit first.") end
  local floor = db.floors[sel.itemID]
  if floor and unit < floor then return Print(("%s is under your floor of %s. Not posted."):format(Money(unit), Money(floor))) end
  ScanBags()
  if not sel then return Print("That item is no longer in your bags.") end
  local dur = db.duration or 2
  local size = math.min(tonumber(s.size:GetText()) or sel.count, sel.count)
  if size < 1 then return end

  if MODERN then
    local loc = ItemLocation:CreateFromBagAndSlot(sel.bag, sel.slot)
    local status = C_AuctionHouse.GetItemCommodityStatus(loc)
    if status == Enum.ItemCommodityStatus.Commodity then
      local ok, dep = pcall(C_AuctionHouse.CalculateCommodityDeposit, sel.itemID, dur, size)
      pendingFees[#pendingFees + 1] = { id = sel.itemID, amt = ok and tonumber(dep) or 0, at = GetTime() }
      C_AuctionHouse.PostCommodity(loc, dur, size, unit)
    else
      -- Single items only take whole silver (copper gives "Internal auction error").
      if unit % 100 ~= 0 then
        local fixed = ToSilver(unit, floor)
        Print(("Single items can only be listed in whole silver: posting at %s instead of %s."):format(Money(fixed), Money(unit)))
        unit = fixed
      end
      local ok, dep = pcall(C_AuctionHouse.CalculateItemDeposit, loc, dur, 1)
      pendingFees[#pendingFees + 1] = { id = sel.itemID, amt = ok and tonumber(dep) or 0, at = GetTime() }
      C_AuctionHouse.PostItem(loc, dur, 1, nil, unit) -- one item per auction; press again for the next
      size = 1
    end
  else
    local stacks = math.max(1, math.min(tonumber(s.stacks:GetText()) or 1, math.floor(sel.count / size)))
    ClearCursor()
    PickupBagItem(sel.bag, sel.slot)
    ClickAuctionSellItemButton()
    ClearCursor()
    if not GetAuctionSellItemInfo() then return Print("Couldn't put the item in the sell slot. Try again.") end
    local buyout = unit * size
    PostAuction(buyout, buyout, dur, size, stacks)
    size = size * stacks
  end
  db.lastPost[sel.itemID] = unit
  Print(("Posting %d x %s at %s each."):format(size, sel.name or sel.itemID, Money(unit)))
  -- Some AH versions silently refuse prices with copper in them. Say so if the post never shows up.
  local postedAt = GetTime()
  lastPostAt = postedAt
  if MODERN and C_Timer then
    C_Timer.After(4, function()
      if lastPostAt == postedAt then
        Print("The game didn't confirm that post. Check the Cancel tab: if it's missing, this AH may only take prices in whole silver.")
      end
    end)
  end
end

------------------------------------------------------------------------
-- Owned auctions (Cancel tab)
------------------------------------------------------------------------

local owned, ownedScanAt, ownedBusy = {}, 0, false

local function RequestOwned()
  ownedRequest = true
  ownedBusy = true
  Refresh()
end

OnOwnedUpdate = function()
  owned = {}
  ownedScanAt = time()
  local seen = {}
  if MODERN then
    for i = 1, C_AuctionHouse.GetNumOwnedAuctions() or 0 do
      local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
      if a and a.status == 0 and a.buyoutAmount and a.itemKey then
        local info = C_AuctionHouse.GetItemKeyInfo(a.itemKey)
        local id = a.itemKey.itemID
        local unit = a.buyoutAmount -- per unit, same as search results
        owned[#owned + 1] = { auctionID = a.auctionID, itemID = id, qty = a.quantity, unit = unit,
          name = (info and info.itemName) or GetItemInfo(id) or id }
      end
    end
  else
    for i = 1, GetNumAuctionItems("owner") do
      local name, _, count, _, _, _, _, _, _, buyout, _, _, _, _, _, saleStatus, id = GetAuctionItemInfo("owner", i)
      if name and id and saleStatus ~= 1 and buyout and buyout > 0 then
        owned[#owned + 1] = { index = i, itemID = id, qty = count, unit = math.floor(buyout / math.max(count or 1, 1)), name = name }
      end
    end
  end
  for _, o in ipairs(owned) do
    if not seen[o.itemID] then seen[o.itemID] = true QueueCheck(o.itemID) end
  end
  ownedBusy = false
  Refresh()
end

local function OwnedState(o)
  if o.cancelled then return "cancelled" end
  local l = LastLow(o.itemID, ownedScanAt)
  if not l then return "checking" end
  if l.p and l.p < o.unit then return "undercut", o.unit - l.p end
  return "ok"
end

local function UndercutList()
  local list = {}
  for _, o in ipairs(owned) do
    if OwnedState(o) == "undercut" then list[#list + 1] = o end
  end
  return list
end

function Goldstrike_CancelNext()
  if not ahOpen or ownedBusy then return end
  local o = UndercutList()[1]
  if not o then return end
  o.cancelled = true
  if MODERN then
    C_AuctionHouse.CancelAuction(o.auctionID)
  else
    CancelAuction(o.index)
    -- Legacy indexes shift after a cancel: block more cancels until the list is re-read.
    ownedBusy = true
    GetOwnerAuctionItems()
  end
  Print(("Cancelling %d x %s at %s."):format(o.qty or 1, o.name, Money(o.unit)))
  Refresh()
end

------------------------------------------------------------------------
-- Sell and Cancel panels
------------------------------------------------------------------------

local SELL_ROWS, OWNED_ROWS = 8, 14

local function SelectSellItem(e)
  sel = { itemID = e.itemID, bag = e.bag, slot = e.slot, count = e.count, name = e.name }
  local s = ui.sellPanel
  s.size:SetText(tostring(math.min(e.count, select(8, GetItemInfo(e.itemID)) or e.count)))
  s.stacks:SetText("1")
  s.floor:SetText(db.floors[e.itemID] and Money(db.floors[e.itemID]) or "")
  s.userPrice = false
  local sug = Suggest(e.itemID)
  s.price:SetText(sug and Money(sug) or "")
  QueueCheck(e.itemID)
  Refresh()
end

------------------------------------------------------------------------
-- Sell queue: every bag item with a Floor set is "for sale". Each press of Post next posts the
-- next one at its suggested price (one post per press, like the Post key). Prices are checked
-- first, so a press on an unchecked item only checks it.
------------------------------------------------------------------------

local CHECK_FRESH = 300 -- a price check counts as fresh for 5 minutes

local function SellQueue()
  local list = {}
  for _, e in ipairs(sellItems) do
    if db.floors[e.itemID] and not (sellRound and sellRound.done[e.itemID]) then list[#list + 1] = e end
  end
  return list
end

local function CheckFirst(itemID)
  for i, v in ipairs(checkQueue) do if v == itemID then table.remove(checkQueue, i) break end end
  table.insert(checkQueue, 1, itemID)
end

function Goldstrike_PostNext()
  if not (ahOpen and ui) then return end
  if lastPostAt and GetTime() - lastPostAt < 4 then return Print("Waiting for the game to confirm the last post...") end
  ScanBags()
  if not sellRound then
    sellRound = { done = {}, started = time() }
    local q = SellQueue()
    if #q == 0 then
      sellRound = nil
      return Print("Sell queue is empty. On the Sell tab, set a Floor on each item you want to sell.")
    end
    for _, e in ipairs(q) do if not LastLow(e.itemID, time() - CHECK_FRESH) then QueueCheck(e.itemID) end end
    Print(("Sell queue: %d items. Checking prices, then each press posts one."):format(#q))
  end
  local e = SellQueue()[1]
  if not e then
    sellRound = nil
    Refresh()
    return Print("Sell queue done: everything with a Floor is posted. Press again to start a new round.")
  end
  if not (sel and sel.itemID == e.itemID) then SelectSellItem(e) end
  local s = ui.sellPanel
  if MODERN then s.size:SetText(tostring(e.count)) end -- bulk goods go up as one listing
  if not LastLow(e.itemID, time() - CHECK_FRESH) then
    CheckFirst(e.itemID)
    Refresh()
    return Print(("Checking the price of %s. Press again in a moment."):format(e.name or e.itemID))
  end
  s.userPrice = false
  local sug = Suggest(e.itemID)
  if not sug then return Print(("No price known for %s. Skipped."):format(e.name or e.itemID)) end
  s.price:SetText(Money(sug))
  -- Single items post one per press, so stay on them until the last copy is up.
  local single = MODERN and SilverOnly(e.itemID)
  if not single or e.count <= 1 then sellRound.done[e.itemID] = true end
  Goldstrike_Post()
end

-- Smart key: one binding for everything. WoW allows only one action per key, so this picks the
-- action that fits right now. Each press still does exactly one buy, confirm, post or cancel.
--   1. a bulk quote to confirm, or a deal on the list -> Buy next / Confirm
--   2. Cancel tab open with an undercut auction       -> Cancel next
--   3. Sell tab open                                  -> Post next (sell queue)
--   4. otherwise                                      -> Buy next
function Goldstrike_Smart()
  if not ahOpen then return end
  if pending or #deals > 0 then return Goldstrike_BuyNext() end
  if db.tab == 3 and #UndercutList() > 0 then return Goldstrike_CancelNext() end
  if db.tab == 2 then return Goldstrike_PostNext() end
  Goldstrike_BuyNext()
end

-- Units other sellers list cheaper than / at your price (from the last price check).
local function Ahead(itemID, price)
  local rows = lastRows[itemID]
  if not (rows and price) then return end
  local below, same = 0, 0
  for _, r in ipairs(rows) do
    if r[1] < price then below = below + r[2] elseif r[1] == price then same = same + r[2] end
  end
  return below, same
end

local function BuildSellPanel(f, p)
  local s = p
  Label(s, "Bag items (click one to sell)", 14, -32, "GameFontNormal")
  s.rows = {}
  for i = 1, SELL_ROWS do
    local b = IconRow(s, 560, 16, 14, -50 - (i - 1) * 17)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b:SetScript("OnClick", function(self) if self.entry then SelectSellItem(self.entry) end end)
    s.rows[i] = b
  end
  s.prev = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
  s.prev:SetSize(60, 20) s.prev:SetPoint("TOPLEFT", 14, -190) s.prev:SetText("Prev")
  s.prev:SetScript("OnClick", function() sellPage = math.max(1, sellPage - 1) Refresh() end)
  s.next = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
  s.next:SetSize(60, 20) s.next:SetPoint("LEFT", s.prev, "RIGHT", 4, 0) s.next:SetText("Next")
  s.next:SetScript("OnClick", function() sellPage = sellPage + 1 Refresh() end)
  s.page = Label(s, "", 150, -194, "GameFontHighlightSmall")
  s.rescan = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
  s.rescan:SetSize(90, 20) s.rescan:SetPoint("TOPRIGHT", -16, -190) s.rescan:SetText("Rescan bags")
  s.rescan:SetScript("OnClick", function() ScanBags() Refresh() end)

  s.selIcon = s:CreateTexture(nil, "ARTWORK")
  s.selIcon:SetSize(34, 34)
  s.selIcon:SetPoint("TOPLEFT", 14, -218)
  s.selName = Label(s, "", 54, -222, "GameFontNormal")
  s.selInfo = Label(s, "", 54, -240, "GameFontHighlightSmall")

  Label(s, "Price / unit", 14, -262)
  Label(s, MODERN and "Quantity" or "Stack size", 110, -262)
  s.stacksLabel = Label(s, "Stacks", 196, -262)
  Label(s, "Floor (never below)", 262, -262)
  s.price = Input(s, "GoldstrikePostPriceBox", 82, 18, -276)
  s.price:SetScript("OnTextChanged", function(_, user) if user then s.userPrice = true end end)
  s.size = Input(s, "GoldstrikePostSizeBox", 70, 114, -276)
  s.size:SetNumeric(true)
  s.stacks = Input(s, "GoldstrikePostStacksBox", 50, 200, -276)
  s.stacks:SetNumeric(true)
  if MODERN then
    -- The modern AH has no stacks: bulk goods are one listing of N units that buyers buy any part of.
    s.stacks:Hide() s.stacksLabel:Hide()
    -- "All": put everything of this item in your bags into the quantity box.
    s.all = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
    s.all:SetSize(44, 20) s.all:SetPoint("TOPLEFT", 196, -275) s.all:SetText("All")
    s.all:SetScript("OnClick", function()
      ScanBags()
      if sel then s.size:SetText(tostring(sel.count)) end
      Refresh()
    end)
  end
  s.floor = Input(s, "GoldstrikeFloorBox", 90, 266, -276)
  -- Saved as you type, so pressing Post right away (box still focused) already uses it.
  s.floor:SetScript("OnTextChanged", function(self, user)
    if user and sel then db.floors[sel.itemID] = ParseMoney(self:GetText()) end
  end)

  Label(s, "Undercut by", 14, -304)
  s.undercut = Input(s, "GoldstrikeUndercutBox", 82, 18, -318)
  s.undercut:SetText(Money(db.undercut or 1))
  s.undercut:SetScript("OnTextChanged", function(self, user)
    if user and ParseMoney(self:GetText()) then db.undercut = ParseMoney(self:GetText()) end
  end)
  s.undercut:SetScript("OnEditFocusLost", function(self)
    db.undercut = ParseMoney(self:GetText()) or 1
    self:SetText(Money(db.undercut))
    if sel and not s.userPrice then local sug = Suggest(sel.itemID) s.price:SetText(sug and Money(sug) or "") end
  end)
  Label(s, "Duration", 110, -304)
  s.duration = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
  s.duration:SetSize(80, 22) s.duration:SetPoint("TOPLEFT", 110, -317)
  s.duration:SetScript("OnClick", function()
    db.duration = (db.duration or 2) % 3 + 1
    Refresh()
  end)
  s.check = CreateFrame("Button", nil, s, "UIPanelButtonTemplate")
  s.check:SetSize(110, 22) s.check:SetPoint("TOPLEFT", 200, -317) s.check:SetText("Check price")
  s.check:SetScript("OnClick", function() if sel then s.userPrice = false QueueCheck(sel.itemID) Refresh() end end)

  s.post = CreateFrame("Button", "GoldstrikePostButton", s, "UIPanelButtonTemplate")
  s.post:SetSize(200, 26)
  s.post:SetPoint("BOTTOMRIGHT", -12, 10)
  s.post:SetScript("OnClick", function() Goldstrike_Post() end)
  s.postNext = CreateFrame("Button", "GoldstrikePostNextButton", s, "UIPanelButtonTemplate")
  s.postNext:SetSize(150, 26)
  s.postNext:SetPoint("RIGHT", s.post, "LEFT", -6, 0)
  s.postNext:SetScript("OnClick", function() Goldstrike_PostNext() end)
  s.queueInfo = s:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  s.queueInfo:SetPoint("BOTTOMLEFT", 14, 16)
  s.queueInfo:SetJustifyH("LEFT")
  s.queueInfo:SetWidth(250) s.queueInfo:SetWordWrap(false)
  s.ahead = Label(s, "", 14, -346, "GameFontHighlightSmall")

  function f.RefreshSell()
    local pages = math.max(1, math.ceil(#sellItems / SELL_ROWS))
    sellPage = math.min(sellPage, pages)
    for i = 1, SELL_ROWS do
      local e = sellItems[(sellPage - 1) * SELL_ROWS + i]
      local b = s.rows[i]
      b.entry = e
      if e then
        local mkt = Market(e.itemID)
        b:SetItem(e.itemID, ("%s%s|r  x%d  mkt %s"):format(sel and sel.itemID == e.itemID and "|cff33ff99> " or QColor(e.itemID),
          e.name or e.itemID, e.count, mkt and Money(mkt) or "-"))
      else
        b:Hide()
      end
    end
    s.page:SetText(("Page %d/%d"):format(sellPage, pages))
    local q = SellQueue()
    s.postNext:SetText(sellRound and ("Post next (%d left)"):format(#q) or ("Post next (%d)"):format(#q))
    s.postNext:SetEnabled(ahOpen and #q > 0)
    s.queueInfo:SetText(#q > 0 and ("Sell queue: %s%s"):format(q[1].name or q[1].itemID, #q > 1 and (" + %d more"):format(#q - 1) or "")
      or "|cff888888Sell queue: set a Floor on items to add them|r")
    s.duration:SetText(DURATION_NAMES[db.duration or 2])
    if sel then
      local l = LastLow(sel.itemID)
      local busy = waiting and waiting.check and waiting.itemID == sel.itemID
      local lowTxt = busy and "checking..." or (l and (l.p and Money(l.p) or "none listed") or "not checked")
      s.selIcon:SetTexture(ItemIcon(sel.itemID))
      s.selIcon:Show()
      s.selName:SetText(("%s%s|r (%d in bags)"):format(QColor(sel.itemID), sel.name or sel.itemID, sel.count))
      s.selInfo:SetText(("Lowest other seller: %s   Market: %s"):format(lowTxt, Market(sel.itemID) and Money(Market(sel.itemID)) or "-"))
      if not s.userPrice and not s.price:HasFocus() then
        local sug = Suggest(sel.itemID)
        if sug then s.price:SetText(Money(sug)) end
      end
      s.post:SetText(("Post @ %s"):format(s.price:GetText() ~= "" and s.price:GetText() or "?"))
      local below, same = Ahead(sel.itemID, ParseMoney(s.price:GetText()))
      if below then
        s.ahead:SetText(below == 0 and ("|cff33ff99Nobody is cheaper.|r %d listed at the same price."):format(same)
          or ("|cffffd100%d units listed cheaper|r than your price, %d at the same price."):format(below, same))
      else
        s.ahead:SetText("")
      end
      s.post:SetEnabled(ahOpen)
    else
      s.selIcon:Hide()
      s.selName:SetText("|cff888888Pick an item above|r")
      s.selInfo:SetText("")
      s.post:SetText("Post")
      s.post:SetEnabled(false)
      s.ahead:SetText("")
    end
  end
end

local function BuildCancelPanel(f, p)
  local c = p
  c.scan = CreateFrame("Button", nil, c, "UIPanelButtonTemplate")
  c.scan:SetSize(150, 22) c.scan:SetPoint("TOPLEFT", 14, -32) c.scan:SetText("Scan my auctions")
  c.scan:SetScript("OnClick", function() RequestOwned() end)
  c.status = Label(c, "", 175, -37, "GameFontHighlightSmall")
  c.rows = {}
  for i = 1, OWNED_ROWS do
    c.rows[i] = IconRow(c, 560, 16, 14, -64 - (i - 1) * 17)
  end
  Label(c, "|cff888888Cancelling an auction loses its deposit. Repost at the new price from the Sell tab.|r", 14, -310, "GameFontHighlightSmall")
  c.cancel = CreateFrame("Button", "GoldstrikeCancelButton", c, "UIPanelButtonTemplate")
  c.cancel:SetSize(220, 26)
  c.cancel:SetPoint("BOTTOMRIGHT", -12, 10)
  c.cancel:SetScript("OnClick", function() Goldstrike_CancelNext() end)

  function f.RefreshCancel()
    local under = UndercutList()
    c.status:SetText(ownedBusy and "Reading your auctions..." or (#owned == 0 and "No active auctions loaded" or
      ("%d active, %d undercut, %d price checks left"):format(#owned, #under, #checkQueue)))
    for i = 1, OWNED_ROWS do
      local o = owned[i]
      if o then
        local state, by = OwnedState(o)
        local tag = state == "undercut" and ("|cffff5555UNDERCUT by %s|r"):format(Money(by))
          or state == "ok" and "|cff33ff99lowest|r" or state == "cancelled" and "|cff888888cancelled|r" or "|cffffd100checking|r"
        c.rows[i]:SetItem(o.itemID, ("%d x %s%s|r @ %s   %s"):format(o.qty or 1, QColor(o.itemID), o.name, Money(o.unit), tag))
      else
        c.rows[i]:SetItem(nil, i == 1 and #owned == 0 and "|cff888888Click Scan my auctions|r" or "")
      end
    end
    c.cancel:SetText(("Cancel next undercut (%d)"):format(#under))
    c.cancel:SetEnabled(ahOpen and #under > 0 and not ownedBusy)
  end
end

local function BuildUI()
  local f = CreateFrame("Frame", "GoldstrikeFrame", UIParent, "BasicFrameTemplateWithInset")
  f:SetSize(640, 540)
  f:SetPoint("CENTER", 320, 0)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:SetClampedToScreen(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  f:Hide()
  tinsert(UISpecialFrames, "GoldstrikeFrame") -- Esc closes it

  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  f.title:SetPoint("TOP", 0, -5)
  f.title:SetText("Goldstrike")

  -- Flash overlay for deal alerts
  f.flash = f:CreateTexture(nil, "OVERLAY")
  f.flash:SetPoint("TOPLEFT", 4, -24)
  f.flash:SetPoint("BOTTOMRIGHT", -4, 4)
  f.flash:SetColorTexture(1, 0.82, 0, 0.35)
  f.flash:SetAlpha(0)
  f.flashAnim = f.flash:CreateAnimationGroup()
  local a1 = f.flashAnim:CreateAnimation("Alpha")
  a1:SetFromAlpha(0) a1:SetToAlpha(1) a1:SetDuration(0.12) a1:SetOrder(1)
  local a2 = f.flashAnim:CreateAnimation("Alpha")
  a2:SetFromAlpha(1) a2:SetToAlpha(0) a2:SetDuration(0.5) a2:SetOrder(2)

  -- Tabs ----------------------------------------------------------------
  local function Panel()
    local p = CreateFrame("Frame", nil, f)
    p:SetPoint("TOPLEFT", 0, -28)
    p:SetPoint("BOTTOMRIGHT")
    p:Hide()
    return p
  end
  f.panels, f.tabs, f.tabShown = {}, {}, {}
  function f.AddTab(name, onShow)
    local i = #f.panels + 1
    f.panels[i] = Panel()
    local t = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    t:SetSize(60, 22)
    t:SetPoint("TOPLEFT", 10 + (i - 1) * 62, -28)
    t:SetText(name)
    t:SetScript("OnClick", function() f.ShowTab(i) end)
    f.tabs[i], f.tabShown[i] = t, onShow
    return f.panels[i], i
  end
  f.AddTab("Snipe")
  f.AddTab("Sell", function() ScanBags() end)
  f.AddTab("Cancel")
  function f.ShowTab(i)
    if not f.panels[i] then i = 1 end
    db.tab = i
    if f.tabShown[i] then f.tabShown[i]() end
    for j, panel in ipairs(f.panels) do
      panel:SetShown(i == j)
      f.tabs[j]:SetEnabled(i ~= j)
    end
    Refresh()
  end
  local p = f.panels[1]

  -- New target ---------------------------------------------------------
  Label(p, "Item (type a name, or shift-click / drag an item)", 14, -32)
  f.item = Input(p, "GoldstrikeItemBox", 386, 18, -46)
  f.item:SetScript("OnReceiveDrag", function(self)
    local kind, _, link = GetCursorInfo()
    if kind == "item" and link then self:SetText(link) ClearCursor() end
  end)
  f.item:SetScript("OnMouseDown", function(self)
    if GetCursorInfo() then self:GetScript("OnReceiveDrag")(self) end
  end)

  Label(p, "Min / unit", 14, -74)
  Label(p, "Max (22c or 75%)", 104, -74)
  Label(p, "Amount", 214, -74)
  f.min = Input(p, "GoldstrikeMinBox", 74, 18, -88)
  f.max = Input(p, "GoldstrikeMaxBox", 96, 108, -88)
  f.amount = Input(p, "GoldstrikeAmountBox", 70, 218, -88)
  f.amount:SetNumeric(true)
  f.min:SetText("1c")

  Label(p, "Sell at (30c or 110%)", 14, -114)
  Label(p, "Margin %", 150, -114)
  f.sell = Input(p, "GoldstrikeSellBox", 120, 18, -128)
  f.margin = Input(p, "GoldstrikeMarginBox", 50, 154, -128)
  f.margin:SetNumeric(true)
  f.margin:SetText("20")
  f.preview = Label(p, "", 214, -132, "GameFontHighlightSmall")

  -- Auto max: fill Max with the price that leaves your Margin % after the 5% AH cut and deposit risk,
  -- reselling at the item's normal price: max = (normal x 0.95 - deposit risk) / (1 + margin%).
  f.autoMax = Check(p, "Auto max (from Margin %)", 410, -126, "autoMax")
  function f.AutoMax()
    if not db.autoMax or f.loading then return end
    if f.max.HasFocus and f.max:HasFocus() then return end
    local text = f.item:GetText() or ""
    if text == "" then return end
    local id = ResolveItem(text)
    local m = id and Market(id)
    if not m then
      f.autoInfo = id and "|cffff5555No normal yet|r" or nil -- needs a few Full AH scans
      return
    end
    local margin = tonumber(f.margin:GetText()) or 20
    f.max:SetText(Money(FlipMax(m, margin)))
    f.autoInfo = ("Normal %s"):format(Money(m))
  end
  f.autoMax:HookScript("OnClick", function() f.AutoMax() Refresh() end)
  f.item:HookScript("OnTextChanged", function() f.autoInfo = nil f.AutoMax() end)
  f.margin:HookScript("OnTextChanged", function() f.AutoMax() end)

  f.add = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  f.add:SetSize(90, 22)
  f.add:SetPoint("TOPLEFT", 314, -87)
  f.add:SetText("Add")
  f.add:SetScript("OnClick", function() f.Submit() end)

  f.cancel = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  f.cancel:SetSize(90, 22)
  f.cancel:SetPoint("TOPLEFT", 314, -127)
  f.cancel:SetText("Cancel")
  f.cancel:Hide()

  f.error = Label(p, "", 14, -154, "GameFontHighlightSmall")

  function f.ResetForm()
    editing = nil
    f.item:SetText("")
    f.amount:SetText("")
    f.min:SetText("1c")
    f.max:SetText("")
    f.sell:SetText("")
    f.margin:SetText("20")
    f.add:SetText("Add")
    f.cancel:Hide()
    f.matches:Hide()
  end
  f.cancel:SetScript("OnClick", function() f.ResetForm() f.error:SetText("") Refresh() end)

  -- Reads the form into a spec. Sell price, when set, overrides Max.
  function f.ReadSpec()
    local spec = { min = ParseMoney(f.min:GetText()) or 0, margin = tonumber(f.margin:GetText()) or 20 }
    local sell, sellPct = ParsePriceOrPct(f.sell:GetText())
    if sell or sellPct then
      spec.sell, spec.sellPct = sell, sellPct
      return spec
    end
    local mx, mxPct = ParsePriceOrPct(f.max:GetText())
    if f.max:GetText() ~= "" and not (mx or mxPct) then return nil end
    spec.max, spec.maxPct = mx, mxPct
    return spec
  end

  function f.Submit(forcedID, forcedName)
    local ok, err = AddTarget(f.item:GetText(), f.ReadSpec(), f.amount:GetText(), editing, forcedID, forcedName)
    if ok == "lookup" then
      f.error:SetText("|cffffd100Searching the AH for that name...|r")
    elseif ok then
      f.ResetForm()
      f.error:SetText("")
    else
      f.error:SetText("|cffff5555" .. err .. "|r")
    end
    Refresh()
  end

  function f.EditTarget(i)
    local t = db.targets[i]
    if not t then return end
    if IsShiftKeyDown() then t.priority = not t.priority Refresh() return end
    if not t then return end
    editing = i
    f.loading = true -- keep the saved Max while the fields load (Auto max applies when you change them)
    f.item:SetText(t.name or tostring(t.itemID))
    f.min:SetText(Money(t.min))
    f.max:SetText(t.maxPct and (t.maxPct .. "%") or (t.max and Money(t.max)) or "")
    f.sell:SetText(t.sellPct and (t.sellPct .. "%") or (t.sell and Money(t.sell)) or "")
    f.margin:SetText(tostring(t.margin or 20))
    f.amount:SetText(tostring(t.amount))
    f.loading = nil
    f.add:SetText("Save")
    f.cancel:Show()
    f.error:SetText(("|cffffd100Editing %s. Change fields, then Save.|r"):format(t.name or t.itemID))
  end

  -- Pick list shown when a typed name matches several items.
  f.matches = CreateFrame("Frame", nil, p, "BasicFrameTemplateWithInset")
  f.matches:SetSize(390, 150)
  f.matches:SetPoint("TOPLEFT", 14, -168)
  f.matches:SetFrameLevel(f:GetFrameLevel() + 10)
  f.matches:Hide()
  f.matches.title = f.matches:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  f.matches.title:SetPoint("TOP", 0, -5)
  f.matches.title:SetText("Pick the item")
  f.matches.buttons = {}
  for i = 1, 6 do
    local b = CreateFrame("Button", nil, f.matches, "UIPanelButtonTemplate")
    b:SetSize(360, 18)
    b:SetPoint("TOP", 0, -26 - (i - 1) * 20)
    b:SetScript("OnClick", function(self)
      f.matches:Hide()
      f.item:SetText(self.itemName)
      f.Submit(self.itemID, self.itemName)
    end)
    f.matches.buttons[i] = b
  end

  -- Targets ------------------------------------------------------------
  Label(p, "Targets", 14, -172, "GameFontNormal")
  Label(p, "|cff888888(click to edit, * = scan more often)|r", 80, -174, "GameFontHighlightSmall")
  f.noTargets = Label(p, "|cff888888None yet. Add one above.|r", 14, -190, "GameFontHighlightSmall")
  f.targetRows = {}
  for i = 1, TARGET_ROWS do
    local row = IconRow(p, 570, 18, 14, -188 - (i - 1) * 18)
    row.text:SetWidth(400)
    row:SetScript("OnClick", function(self) f.EditTarget(self.index) end)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

    row.remove = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.remove:SetSize(22, 18)
    row.remove:SetPoint("RIGHT")
    row.remove:SetText("X")
    row.remove:SetScript("OnClick", function() RemoveTarget(row.index) Refresh() end)

    row.reset = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.reset:SetSize(48, 18)
    row.reset:SetPoint("RIGHT", row.remove, "LEFT", -2, 0)
    row.reset:SetText("Reset")
    row.reset:SetScript("OnClick", function()
      local t = db.targets[row.index]
      if t then t.bought, t.spent = 0, 0 end
      Refresh()
    end)

    -- On/off: an "off" target keeps all its settings but isn't searched or bought.
    row.onoff = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.onoff:SetSize(36, 18)
    row.onoff:SetPoint("RIGHT", row.reset, "LEFT", -2, 0)
    row.onoff:SetScript("OnClick", function()
      local t = db.targets[row.index]
      if t then
        t.off = not t.off
        if t.off then ClearDeals(t) end
        Print(("%s turned %s."):format(t.name or t.itemID, t.off and "off (settings kept)" or "on"))
      end
      Refresh()
    end)

    row.star = CreateFrame("Button", nil, row, "UIPanelButtonTemplate")
    row.star:SetSize(22, 18)
    row.star:SetPoint("RIGHT", row.onoff, "LEFT", -2, 0)
    row.star:SetScript("OnClick", function()
      local t = db.targets[row.index]
      if t then t.priority = not t.priority end
      Refresh()
    end)
    f.targetRows[i] = row
  end
  f.targetPrev = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  f.targetPrev:SetSize(24, 18) f.targetPrev:SetPoint("TOPLEFT", 480, -170) f.targetPrev:SetText("<")
  f.targetPrev:SetScript("OnClick", function() f.targetPage = math.max(1, (f.targetPage or 1) - 1) Refresh() end)
  f.targetNext = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
  f.targetNext:SetSize(24, 18) f.targetNext:SetPoint("TOPLEFT", 550, -170) f.targetNext:SetText(">")
  f.targetNext:SetScript("OnClick", function() f.targetPage = (f.targetPage or 1) + 1 Refresh() end)
  f.targetPageText = Label(p, "", 508, -173, "GameFontHighlightSmall")

  -- Deals --------------------------------------------------------------
  Label(p, "Deals in range", 14, -304, "GameFontNormal")
  f.dealRows = {}
  for i = 1, DEAL_ROWS do
    f.dealRows[i] = IconRow(p, 560, 16, 14, -322 - (i - 1) * 16)
  end

  f.status = Label(p, "", 14, -424)
  Check(p, "Sound", 250, -419, "alertSound")
  Check(p, "Flash", 320, -419, "alertFlash")

  f.toggle = CreateFrame("Button", "GoldstrikeToggleButton", p, "UIPanelButtonTemplate")
  f.toggle:SetSize(90, 26)
  f.toggle:SetPoint("BOTTOMLEFT", 12, 10)
  f.toggle:SetScript("OnClick", function()
    scanning = not scanning
    Refresh()
  end)

  -- The big buy button: click it over and over for everything. Each click does the next step
  -- (quote a deal, confirm the quote, take the next deal). It acts on mouse DOWN (no waiting for your
  -- finger to come up) and is never greyed out, so no click is swallowed. Shows what the next click does.
  f.buy = CreateFrame("Button", "GoldstrikeBuyButton", p, "UIPanelButtonTemplate")
  f.buy:SetSize(280, 44)
  f.buy:SetPoint("BOTTOMRIGHT", -12, 8)
  if f.buy.SetNormalFontObject then f.buy:SetNormalFontObject("GameFontNormalLarge") f.buy:SetHighlightFontObject("GameFontHighlightLarge") end
  f.buy:RegisterForClicks("AnyDown")
  f.buy:SetScript("OnClick", function() Goldstrike_Smart() end)
  f.buy.glow = f.buy:CreateTexture(nil, "OVERLAY")
  f.buy.glow:SetAllPoints()
  f.buy.glow:SetTexture("Interface\\Buttons\\UI-Panel-Button-Highlight")
  f.buy.glow:SetBlendMode("ADD")
  f.buy.glow:Hide()
  f.bestIcon = p:CreateTexture(nil, "ARTWORK")
  f.bestIcon:SetSize(36, 36)
  f.bestIcon:SetPoint("RIGHT", f.buy, "LEFT", -8, 0)
  f.bestIcon:Hide()

  BuildSellPanel(f, f.panels[2])
  BuildCancelPanel(f, f.panels[3])
  f.sellPanel = f.panels[2]
  ui = f
  for _, fn in ipairs(ns.uiHooks) do fn(f) end
  f.ShowTab(db.tab or 1)
end

OnLookupResults = function(l, found)
  if not ui then return end
  local want, exact = l.text:lower(), nil
  for _, m in ipairs(found) do
    LearnName(m.itemID, m.name)
    if m.name:lower() == want then exact = m break end
  end
  -- Names starting with what was typed come first in the pick list.
  table.sort(found, function(a, b)
    local sa, sb = a.name:lower():sub(1, #want) == want, b.name:lower():sub(1, #want) == want
    if sa ~= sb then return sa end
    return a.name < b.name
  end)
  if exact or #found == 1 then
    local m = exact or found[1]
    ui.item:SetText(m.name)
    ui.Submit(m.itemID, m.name)
  elseif #found == 0 then
    ui.error:SetText(("|cffff5555No AH listings match \"%s\" right now. Try shift-clicking the item.|r"):format(l.text))
  else
    for i, b in ipairs(ui.matches.buttons) do
      local m = found[i]
      if m then
        b.itemID, b.itemName = m.itemID, m.name
        b:SetText(m.name)
        b:Show()
      else
        b:Hide()
      end
    end
    ui.error:SetText(("|cffffd100%d items match. Pick one.|r"):format(#found))
    ui.matches:Show()
  end
end

-- Shift-clicking an item while the item box has focus puts its link there.
local function OnInsertLink(link)
  if ui and ui.item:HasFocus() and type(link) == "string" and link:find("item:") then ui.item:SetText(link) end
end
if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", OnInsertLink) end
if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", OnInsertLink) end

------------------------------------------------------------------------
-- Slash commands
------------------------------------------------------------------------

local HELP = {
  "/gs add <item> <min>-<max> <amount>   e.g. /gs add [Linen Cloth] 15c-22c 200",
  "/gs add <item> <max> <amount>         (min defaults to 0)",
  "/gs list | /gs remove <n> | /gs reset <n> | /gs clear",
  "/gs (opens the window) | /gs start | /gs stop | /gs help",
  "/gs price <item> (market value from your scans) | /gs deposit <copper> (deposit risk per unit, default 1c)",
  "Buy: bind 'Buy next deal' under Key Bindings > AddOns > Goldstrike (scroll wheel works).",
}

local function Cmd(msg)
  msg = msg or ""
  local cmd, rest = msg:match("^(%S*)%s*(.-)%s*$")
  cmd = (cmd or ""):lower()

  if cmd == "add" then
    local item, range, amount = rest:match("^(.-)%s+(%S+)%s+(%d+)$")
    if not item then return Print(HELP[1]) end
    local lo, hi = ParseRange(range)
    local ok, err = AddTarget(item, lo and { min = lo, max = hi } or nil, amount)
    if not ok then Print(err) end
  elseif cmd == "list" then
    if #db.targets == 0 then return Print("No targets. " .. HELP[1]) end
    for i, t in ipairs(db.targets) do
      local mkt = Market(t.itemID)
      Print(("%d. %s  min %s  max %s  mkt %s  %d/%d"):format(i, t.name or t.itemID, Money(t.min), MaxLabel(t),
        mkt and Money(mkt) or "-", t.bought, t.amount))
    end
  elseif cmd == "remove" then
    RemoveTarget(tonumber(rest))
  elseif cmd == "reset" then
    local n = tonumber(rest)
    if n and db.targets[n] then db.targets[n].bought = 0 Print("Reset bought count.") end
  elseif cmd == "clear" then
    wipe(db.targets)
    ClearDeals()
    Print("All targets cleared.")
  elseif cmd == "deposit" then
    local c = ParseMoney(rest)
    if c then db.depositRisk = c end
    Print("Deposit risk per unit used in flip math: " .. Money(db.depositRisk))
  elseif cmd == "price" then
    local id = ResolveItem(rest)
    local m = id and Market(id)
    Print(m and ("Market value: " .. Money(m) .. " (" .. #(db.history[id] or {}) .. " samples)") or "No market value yet (needs 3+ scans).")
  elseif cmd == "start" then
    scanning = true
  elseif cmd == "stop" then
    scanning = false
  elseif cmd == "show" or cmd == "" then
    if ui then ui:SetShown(not ui:IsShown()) end
  elseif cmd == "help" then
    for _, line in ipairs(HELP) do Print(line) end
  else
    for _, line in ipairs(HELP) do Print(line) end
  end
  Refresh()
end

SLASH_GOLDSTRIKE1 = "/gs"
SLASH_GOLDSTRIKE2 = "/goldstrike"
SLASH_GOLDSTRIKE3 = "/fs" -- old FlipSniper command still works
SlashCmdList.GOLDSTRIKE = Cmd

BINDING_HEADER_GOLDSTRIKE = "Goldstrike"
BINDING_NAME_GOLDSTRIKE_BUY = "Buy next deal (one per press)"
BINDING_NAME_GOLDSTRIKE_TOGGLE = "Start / stop scanning"
BINDING_NAME_GOLDSTRIKE_POST = "Post selected item (one per press)"
BINDING_NAME_GOLDSTRIKE_SMART = "Smart key: buy, confirm, post or cancel (one per press)"
BINDING_NAME_GOLDSTRIKE_POSTNEXT = "Post next item in the sell queue (one per press)"
BINDING_NAME_GOLDSTRIKE_CANCEL = "Cancel next undercut auction (one per press)"
BINDING_NAME_GOLDSTRIKE_CONFIRM = "Confirm bulk quote only (one per press)"

-- Confirm only (for a separate Confirm key): confirms a pending bulk quote, nothing else.
function Goldstrike_Confirm()
  if ahOpen and pending and pending.stage == "confirm" then Goldstrike_BuyNext() end
end

function Goldstrike_Toggle()
  scanning = not scanning
  Refresh()
end

------------------------------------------------------------------------
-- Events
------------------------------------------------------------------------

local ev = CreateFrame("Frame")
local elapsed = 0
ev:SetScript("OnUpdate", function(_, dt)
  -- Send the next search on the first frame the game allows it (Tick still waits for the
  -- game's own throttle). Only the window redraw is limited to 10 times a second.
  Tick()
  elapsed = elapsed + dt
  if elapsed < 0.1 then return end
  elapsed = 0
  Refresh()
end)

local handlers = {}

function handlers.ADDON_LOADED(name)
  if name ~= ADDON then return end
  -- Carry over data saved under the old FlipSniper name (see README: copy FlipSniper.lua to Goldstrike.lua
  -- in WTF\Account\<account>\SavedVariables).
  if not GoldstrikeDB and FlipSniperDB then
    GoldstrikeDB = FlipSniperDB
    print("|cffffd100Goldstrike|r: imported your FlipSniper targets, ledger and price data.")
  end
  FlipSniperDB = nil
  GoldstrikeDB = GoldstrikeDB or {}
  db = GoldstrikeDB
  db.targets = db.targets or {}
  db.history = db.history or {}
  if db.alertSound == nil then db.alertSound = true end
  -- 1.7.5: Turbo scan off by default. It added a search round-trip before a deal could be bought,
  -- which costs snipes when you only watch a few items.
  if not db.fix175 then db.fix175 = true db.turbo = false end
  if db.autoMax == nil then db.autoMax = true end
  if not db.fix179 then -- 1.7.9: min buy is at least 1c on every target
    db.fix179 = true
    for _, list in pairs(db.lists or { db.targets }) do
      for _, t in ipairs(list) do if (t.min or 0) < 1 then t.min = 1 end end
    end
  end
  if db.anyKeyConfirm == nil then db.anyKeyConfirm = true end
  if db.alertFlash == nil then db.alertFlash = true end
  db.depositRisk = db.depositRisk or 1
  db.lastLow = db.lastLow or {}
  db.names = db.names or {}
  db.lastPost = db.lastPost or {}
  db.floors = db.floors or {}
  db.undercut = db.undercut or 1
  db.duration = db.duration or 2
  BuildUI()
end

-- Any key confirms a ready quote: while a bulk quote is waiting for your confirm, the next key you
-- press (any key, no need to find the right one) confirms it. That key press is the hardware event
-- for the confirm, exactly like pressing the Buy key. The key still does its normal job too, and
-- nothing happens while you're typing in chat (the chat box gets those keys, not us).
local anyKey = CreateFrame("Frame", "GoldstrikeAnyKey", UIParent)
anyKey:Hide()
anyKey:SetScript("OnKeyDown", function(self, key)
  if self.SetPropagateKeyboardInput then self:SetPropagateKeyboardInput(true) end
  if key == "ESCAPE" or key == "LSHIFT" or key == "RSHIFT" or key == "LCTRL" or key == "RCTRL" or key == "LALT" or key == "RALT" then return end
  if pending and pending.stage == "confirm" and db.anyKeyConfirm ~= false then Goldstrike_BuyNext() end
end)
local function SyncAnyKey()
  local want = ahOpen and pending and pending.stage == "confirm" and db.anyKeyConfirm ~= false
  if want and not anyKey:IsShown() then
    anyKey:Show()
    anyKey:EnableKeyboard(true)
    if anyKey.SetPropagateKeyboardInput then anyKey:SetPropagateKeyboardInput(true) end
  elseif not want and anyKey:IsShown() then
    anyKey:EnableKeyboard(false)
    anyKey:Hide()
  end
end
ns.SyncAnyKey = SyncAnyKey

-- Optional (Settings): the mouse wheel acts as the Smart key while the AH is open. Each wheel notch
-- is one input, so spinning the wheel lands your confirm within moments of the quote arriving.
-- Restored the moment the AH closes. (Point the cursor at the game world, not a scrolling list.)
local wheelOwner = CreateFrame("Frame", "GoldstrikeWheelOwner", UIParent)
local function SyncWheel()
  if InCombatLockdown and InCombatLockdown() then return end
  ClearOverrideBindings(wheelOwner)
  if ahOpen and db.wheelSmart then
    SetOverrideBinding(wheelOwner, true, "MOUSEWHEELUP", "GOLDSTRIKE_SMART")
    SetOverrideBinding(wheelOwner, true, "MOUSEWHEELDOWN", "GOLDSTRIKE_SMART")
  end
end
ns.SyncWheel = SyncWheel

function handlers.AUCTION_HOUSE_SHOW()
  ahOpen = true
  if ui then ui:Show() end
  pcall(SyncWheel)
end

function handlers.AUCTION_HOUSE_CLOSED()
  ahOpen, scanning, waiting, lookup, ownedRequest = false, false, nil, nil, nil
  pcall(SyncWheel)
  sellRound = nil
  wipe(checkQueue)
  if pending and pending.commodity then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
  pending = nil
  ClearDeals()
  if ui then ui:Hide() end
end

-- Modern results
-- Results from ANY search count, including the AH window's own Browse / item pages and other addons:
-- if the item is one of your targets, its deals show at once instead of waiting for Goldstrike's
-- own search to come round. (Reading results the game already sent is passive and allowed.)
local function ActiveTargetFor(id)
  local t = TargetFor(id)
  if t and not t.off and Remaining(t) > 0 then return t end
end

function handlers.COMMODITY_SEARCH_RESULTS_UPDATED(itemID)
  if ns.LiveCommodity then pcall(ns.LiveCommodity, itemID) end -- Movers tab: live traffic (reads only)
  if waiting and waiting.check and waiting.itemID == itemID then
    waiting = nil
    CheckCommodity(itemID)
  elseif waiting and waiting.target and waiting.target.itemID == itemID then
    local t = waiting.target
    waiting = nil
    CollectCommodity(t)
  else
    local t = ActiveTargetFor(itemID)
    if t then CollectCommodity(t) end
  end
  Refresh()
end

function handlers.ITEM_SEARCH_RESULTS_UPDATED(itemKey)
  if not itemKey then return end
  if ns.LiveItems then pcall(ns.LiveItems, itemKey) end -- Movers tab: live traffic (reads only)
  local id = itemKey.itemID
  if waiting and waiting.check and waiting.itemID == id then
    waiting = nil
    CheckItems(itemKey)
  elseif waiting and waiting.target and waiting.target.itemID == id then
    local t = waiting.target
    waiting = nil
    CollectItems(t, itemKey)
  else
    local t = ActiveTargetFor(id)
    if t then CollectItems(t, itemKey) end
  end
  Refresh()
end

-- Units still listed at or under a price, from the latest commodity results for that item.
local function UnitsAtOrUnder(itemID, price, need)
  local qty, cost = 0, 0
  for i = 1, C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0 do
    local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
    if not r or r.unitPrice > price then break end
    local avail = r.quantity - (r.numOwnerItems or 0)
    if avail > 0 then
      local take = math.min(avail, need - qty)
      qty, cost = qty + take, cost + take * r.unitPrice
      if qty >= need then break end
    end
  end
  return qty, cost
end

-- A bulk quote came back too high (someone bought part of the stack first). The quantity is fixed
-- once quoted, so offer what's left at the locked price as the next Buy (one press quotes it, the
-- next confirms). If our results still show the old stack, they're stale: search that item now.
local function Fallback(t, lock, qty)
  ClearDeals(t)
  if not (IsTarget(t) and not t.off) then return end
  forceNext = t -- re-check this item right away; fresh results replace the offer below
  local need = math.min(qty, Remaining(t))
  local left, cost = UnitsAtOrUnder(t.itemID, lock, need)
  if left > 0 and left < qty then
    table.insert(deals, 1, { target = t, commodity = true, qty = left, total = cost, unit = math.floor(cost / left), high = lock,
      retry = true, expires = GetTime() + RETRY_TTL })
    Print(("Only %d %s left at %s or less. Press Buy to grab them."):format(left, t.name or t.itemID, Money(lock)))
  else
    Print(("Re-checking %s for what's left at %s or less..."):format(t.name or t.itemID, Money(lock)))
  end
end

-- Highest average unit price a quote may have: the lock (your max in fast mode), plus Quote tolerance %.
function QuoteLimit(p)
  local mx = EffMax(p.target) or p.lock or 0
  return math.floor(math.min(p.lock or mx, mx) * (1 + (db.quoteTol or 0) / 100))
end

local function QuoteTooHigh(t, totalPrice, why)
  Print(("%s %s each (limit %s). Cancelled."):format(why, Money(math.floor(totalPrice / pending.qty)), Money(QuoteLimit(pending))))
  pcall(C_AuctionHouse.CancelCommoditiesPurchase)
  if pending.sig then ghosts[t.itemID] = { sig = pending.sig, untilT = GetTime() + GHOST_TTL } end
  local lock, qty = pending.lock, pending.qty
  pending = nil
  Fallback(t, lock, qty)
  Refresh()
end

-- Modern commodity purchase: price quote, then a second press confirms (or, with one-press buying
-- on, the quote for your press is confirmed as soon as it arrives within your max).
-- The game can send a new price at any point: while quoting, while waiting for your confirm, or
-- right after the confirm (when units were taken in between). Within your limit the button simply
-- (re)arms as Confirm so your next press goes through; over the limit it cancels.
function handlers.COMMODITY_PRICE_UPDATED(_, totalPrice)
  if not (pending and pending.commodity) then return end
  local t = pending.target
  if math.floor(totalPrice / pending.qty) > QuoteLimit(pending) then
    return QuoteTooHigh(t, totalPrice, pending.stage == "done" and "Price rose after your confirm:" or "Quote came back at")
  end
  local rearm = pending.stage == "done"
  -- 1.9.0 one-press buying (Settings, on by default): the first quote for YOUR press is confirmed right
  -- here, if it's within your max and passes the reserve / spend checks. ConfirmCommoditiesPurchase has
  -- no hardware-event restriction (StartCommoditiesPurchase does, so every buy still starts with your press).
  -- Only once per press: a re-price after this confirm falls back to the next press, as in 1.7.9.
  if pending.stage == "price" and db.oneClick ~= false and not pending.autoTried then
    pending.autoTried = true
    -- QA fixes (1.9.0): the target must still be on and still need these units...
    if not (IsTarget(t) and not t.off and Remaining(t) >= pending.qty) then
      Print(("%s was switched off, removed or filled before the quote came back. Cancelled."):format(t.name or t.itemID))
      pcall(C_AuctionHouse.CancelCommoditiesPurchase)
      pending = nil
      Refresh()
      return
    end
    -- ...and a quote far under what those listings cost (an answer to an earlier, cancelled buy can
    -- arrive late) is not confirmed automatically. It waits for your press like in 1.7.9.
    local seen = pending.total or 0
    local ok, why = true, nil
    if ns.CanBuy then ok, why = ns.CanBuy(t, totalPrice) end
    if ok and totalPrice < seen * 0.9 then
      pending.stage, pending.started = "confirm", GetTime()
      pending.quoted, pending.total = totalPrice, totalPrice
      Print(("%d x %s quoted at %s, well under the %s expected. Not confirmed automatically: press Buy to confirm."):format(
        pending.qty, t.name or t.itemID, Money(totalPrice), Money(seen)))
      Refresh()
      return
    end
    if not ok then
      Print(why .. " Cancelled.")
      pcall(C_AuctionHouse.CancelCommoditiesPurchase)
      pending = nil
      Refresh()
      return
    end
    pending.quoted, pending.total = totalPrice, totalPrice
    pending.stage = "done"
    pending.started = GetTime()
    C_AuctionHouse.ConfirmCommoditiesPurchase(t.itemID, pending.qty)
    Print(("%d x %s quoted at %s (within your max): confirmed."):format(pending.qty, t.name or t.itemID, Money(totalPrice)))
    Refresh()
    return
  end
  if pending.stage == "price" or rearm then
    pending.stage = "confirm"
    pending.started = GetTime()
  end
  pending.quoted, pending.total = totalPrice, totalPrice
  if rearm then
    Print(("Price changed to %s after your confirm (still within your max). Press Buy once more."):format(Money(totalPrice)))
  elseif pending.stage == "confirm" then
    Print(("%d x %s quoted at %s. Press Buy again to confirm."):format(pending.qty, t.name or t.itemID, Money(totalPrice)))
  end
  Refresh() -- show "Confirm" on the button at once
end

-- QA fix (1.9.0): a bulk buy started outside Goldstrike (Blizzard's AH window, another addon) replaces
-- ours in the game, so its quote must never be confirmed by Goldstrike. Goldstrike steps aside.
if C_AuctionHouse and C_AuctionHouse.StartCommoditiesPurchase and hooksecurefunc then
  hooksecurefunc(C_AuctionHouse, "StartCommoditiesPurchase", function()
    if ns.ourStart or db.oneClick == false then return end -- switch off: exactly 1.7.9
    if pending and pending.commodity and pending.stage ~= "done" then
      pending = nil
      Print("A bulk buy was started outside Goldstrike. Goldstrike's quote was dropped; that one is up to you.")
      Refresh()
    end
  end)
end

function handlers.COMMODITY_PRICE_UNAVAILABLE()
  if pending and pending.commodity then
    Print("Those units were already bought. Cancelled.")
    pcall(C_AuctionHouse.CancelCommoditiesPurchase)
    local t, lock, qty = pending.target, pending.lock, pending.qty
    pending = nil
    if lock then Fallback(t, lock, qty) end
    Refresh()
  end
end

-- The game says searching is allowed again: send the next one right away.
function handlers.AUCTION_HOUSE_THROTTLED_SYSTEM_READY() Tick() end

-- A success that arrives after the purchase timed out still belongs to that purchase.
local function ClaimLate(match)
  if not pending and latePending and GetTime() < latePending.expires and match(latePending) then
    pending, latePending = latePending, nil
    return true
  end
end

function handlers.COMMODITY_PURCHASE_SUCCEEDED()
  if not pending then ClaimLate(function(p) return p.commodity end) end
  PurchaseDone(true) Refresh()
end
function handlers.COMMODITY_PURCHASE_FAILED()
  -- Only a confirmed buy can fail. One that arrives while a new quote is open belongs to an earlier,
  -- cancelled buy (slow connection): ignore it instead of killing the new quote.
  if pending and pending.stage ~= "done" then return end
  local t = pending and pending.target
  latePending = nil
  PurchaseDone(false)
  if t and IsTarget(t) and not t.off and Remaining(t) > 0 then forceNext = t end
end

function handlers.AUCTION_HOUSE_PURCHASE_COMPLETED(auctionID)
  ClaimLate(function(p) return p.auctionID == auctionID end)
  if pending and pending.auctionID == auctionID then PurchaseDone(true) end
end

-- Item names can arrive a moment after the results, so retry a few times before deciding.
local function CollectBrowse(l)
  local found, seen, missing = {}, {}, 0
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local id = r.itemKey and r.itemKey.itemID
    if id and not seen[id] then
      seen[id] = true
      local info = C_AuctionHouse.GetItemKeyInfo(r.itemKey)
      local name = (info and info.itemName) or GetItemInfo(id)
      if name then
        found[#found + 1] = { itemID = id, name = name }
      else
        missing = missing + 1
        if C_Item and C_Item.RequestLoadItemDataByID then pcall(C_Item.RequestLoadItemDataByID, id) end
      end
    end
  end
  if missing > 0 and l.tries < 4 and C_Timer then
    l.tries = l.tries + 1
    C_Timer.After(0.5, function() CollectBrowse(l) end)
    return
  end
  OnLookupResults(l, found)
end

local function OnTurboResults(w)
  turboMisses = 0
  local byID = {}
  for _, r in ipairs(C_AuctionHouse.GetBrowseResults() or {}) do
    local id = r.itemKey and r.itemKey.itemID
    if id and r.minPrice and r.minPrice > 0 then byID[id] = r end
  end
  local hits = {}
  for _, t in ipairs(w.targets) do
    local r = byID[t.itemID]
    if r then
      RecordPrice(t.itemID, r.minPrice)
      local mx = EffMax(t)
      if mx and r.minPrice <= mx and r.minPrice >= (t.min or 0) then
        hits[#hits + 1] = { t = t, p = r.minPrice / mx }
        -- Bulk goods: make the hit buyable right away (no wait for the item search). The slice is
        -- small (your bulk-buy size, or 20), and the quote is still checked against your max.
        local stack = select(8, GetItemInfo(t.itemID))
        if stack and stack > 1 and not r.containsOwnerItem then
          ClearDeals(t)
          local qty = math.min((db.chunk or 0) > 0 and db.chunk or 20, Remaining(t), r.totalQuantity or 20)
          if qty > 0 then
            AddDeal({ target = t, commodity = true, qty = qty, total = r.minPrice * qty, unit = r.minPrice, high = r.minPrice, probe = true })
            CheckAlert(t)
          end
        end
      else ClearDeals(t) end -- cheapest price is now over max: that deal is gone
    else
      ClearDeals(t)
    end
  end
  -- Best deal (furthest under its max) first.
  table.sort(hits, function(a, b) return a.p < b.p end)
  wipe(turboQueue)
  for _, h in ipairs(hits) do turboQueue[#turboQueue + 1] = h.t end
end

function handlers.AUCTION_HOUSE_BROWSE_RESULTS_UPDATED()
  if ns.LiveBrowse then pcall(ns.LiveBrowse) end -- Movers tab: live traffic (reads only)
  if waiting and waiting.turbo then
    local w = waiting
    waiting = nil
    OnTurboResults(w)
    Tick() -- search the best hit right away
    Refresh()
    return
  end
  if not (lookup and lookup.sent) then return end
  local l = lookup
  lookup = nil
  CollectBrowse(l)
end

-- Legacy results and purchase confirmation
function handlers.AUCTION_ITEM_LIST_UPDATE()
  if lookup and lookup.sent and not MODERN then
    local l = lookup
    lookup = nil
    local found, seen = {}, {}
    for i = 1, GetNumAuctionItems("list") do
      local name, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, id = GetAuctionItemInfo("list", i)
      if id and name and not seen[id] then
        seen[id] = true
        found[#found + 1] = { itemID = id, name = name }
      end
    end
    if #found == 0 and not l.broad then
      -- No exact-name match: search again for names containing the text.
      l.broad, l.sent = true, nil
      lookup = l
      return
    end
    OnLookupResults(l, found)
    return
  end
  if waiting and waiting.check and not MODERN then
    local id = waiting.itemID
    waiting = nil
    CheckLegacy(id)
    return
  end
  if waiting and not MODERN then
    CollectLegacy(waiting.target)
    waiting = nil
  end
end

-- Owned auctions and posting
function handlers.OWNED_AUCTIONS_UPDATED() OnOwnedUpdate() end
function handlers.AUCTION_OWNED_LIST_UPDATE() if not MODERN then OnOwnedUpdate() end end
function handlers.AUCTION_CANCELED() Refresh() end
function handlers.AUCTION_HOUSE_AUCTION_CREATED()
  lastPostAt = nil
  -- Log the oldest unconfirmed post's deposit (posts older than 10s never got confirmed: dropped).
  while pendingFees[1] and GetTime() - pendingFees[1].at > 10 do table.remove(pendingFees, 1) end
  local fee = table.remove(pendingFees, 1)
  if fee and ns.LogFee then ns.LogFee(fee.id, fee.amt) end
  ScanBags() Refresh()
end
function handlers.BAG_UPDATE_DELAYED() if ui and db.tab == 2 then ScanBags() Refresh() end end

function handlers.CHAT_MSG_SYSTEM(msg)
  if MODERN or not pending then return end
  if msg == ERR_AUCTION_BID_PLACED then PurchaseDone(true) end
end

-- "Internal database error" (and similar) means the listing was already gone, usually bought by
-- someone else a moment earlier. Free up Goldstrike at once instead of waiting for the timeout,
-- drop that target's stale deals and search it again next.
local function IsBuyError(msg)
  if not msg then return false end
  if msg == ERR_ITEM_NOT_FOUND or msg == ERR_AUCTION_HIGHER_BID or msg == ERR_NOT_ENOUGH_MONEY
    or msg == ERR_AUCTION_DATABASE_ERROR or msg == ERR_AUCTION_ITEM_NOT_FOUND then return true end
  local m = msg:lower()
  return m:find("database error", 1, true) or m:find("internal auction error", 1, true)
end

function handlers.UI_ERROR_MESSAGE(a, b)
  local msg = type(b) == "string" and b or (type(a) == "string" and a) or nil -- (type, msg) or (msg) on older clients
  if not (pending and IsBuyError(msg)) then return end
  local t = pending.target
  if pending.commodity then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
  Print("Missed it (" .. msg .. "). Already sold. Searching again.")
  PurchaseDone(false)
  if t then
    ClearDeals(t)
    forceNext = t
  end
end

ev:SetScript("OnEvent", function(_, event, ...)
  local h = handlers[event]
  if h then h(...) end
end)

for event in pairs(handlers) do
  pcall(ev.RegisterEvent, ev, event) -- some events only exist on one AH system
end

------------------------------------------------------------------------
-- Shared with the other Goldstrike files
------------------------------------------------------------------------

ns.MODERN = MODERN
ns.SANE_MAX = SANE_MAX
ns.Print, ns.Money, ns.ParseMoney, ns.Trim = Print, Money, ParseMoney, Trim
ns.Market, ns.RecordPrice, ns.FlipMax, ns.EffMax = Market, RecordPrice, FlipMax, EffMax
ns.ResolveItem, ns.LearnName, ns.AddTarget, ns.TargetFor = ResolveItem, LearnName, AddTarget, TargetFor
ns.ItemIcon, ns.QColor, ns.IconRow, ns.Label, ns.Input, ns.Check = ItemIcon, QColor, IconRow, Label, Input, Check
ns.Refresh, ns.ClearDeals, ns.ModernSorts = Refresh, ClearDeals, ModernSorts
ns.QueueCheck = QueueCheck
ns.ChecksLeft = function() return #checkQueue + ((waiting and waiting.check) and 1 or 0) end
ns.GetItemInfo = GetItemInfo
ns.GetDB = function() return db end
ns.GetUI = function() return ui end
ns.IsAHOpen = function() return ahOpen end
ns.IsBuying = function() return pending ~= nil end
ns.IsBusy = function() return waiting ~= nil or pending ~= nil or lookup ~= nil end
