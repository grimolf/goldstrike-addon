# Goldstrike 2.0.3: User Manual

Goldstrike is an Auction House addon for buying items cheap, selling them for more, and tracking every copper.
It works on WoW Forever and on every other WoW version (it detects the modern and the classic Auction House on its own).

It does four jobs in one window:

| Job | Tabs |
| --- | --- |
| **Snipe:** find listings under your price and buy them | Snipe |
| **Sell:** post at the right price and repost when undercut | Sell, Cancel |
| **Find great deals:** the top 10 items under their normal price, and vendor flips | Deals |
| **Know where to invest:** the items that trade the most, live and over hours | Movers |
| **Gear up cheaply:** AH upgrades for your level and class | Gear |
| **Know prices:** build your own market values and history | Data, tooltips |
| **Track profit:** log buys, sales, crafting plans and budget | Ledger, Craft, Settings |

> **The one rule:** every buy, post and cancel takes one key press or click from you. Goldstrike never buys on its
> own and always waits for the game's own search cooldown. That keeps it inside Blizzard's rules (more in
> [Rules and limits](#12-rules-and-limits)).

> **New in 2.0.3:** a fix for sales that were sometimes logged twice when you emptied many sale mails at once
> (for example with "Open all"). A sale is now logged when its gold actually arrives. Your saved ledger is repaired
> once, automatically; `/gs ledger undofix` puts the removed entries back (see [Ledger](#ledger)).
>
> **New in 2.0.1:** the Ledger is per character, with a "Gold in minus gold out" line, and sales now record how many
> units sold (see [Ledger](#ledger)).
>
> **New in 2.0:** a new look for the window (dark panel with gold accents), five tab groups instead of ten tabs,
> a bigger default size (115%) and a Size slider. Only the look changed: searching, buying, confirming, posting and
> cancelling work exactly as in 1.9.0, and every key binding and button name is the same. Prefer the old window?
> Tick **Settings > Classic look** (or type `/gs classic`) and `/reload`.

---

## Contents

1. [Install](#1-install)
2. [Coming from FlipSniper](#2-coming-from-flipsniper)
3. [Keybinds](#3-keybinds)
4. [The window at a glance](#4-the-window-at-a-glance)
5. [Snipe tab](#5-snipe-tab)
6. [Sell tab](#6-sell-tab)
7. [Cancel tab](#7-cancel-tab)
8. [Deals tab, Movers tab, Data tab and tooltips](#8-deals-tab-movers-tab-data-tab-and-tooltips)
9. [Ledger, Craft and Settings tabs](#9-ledger-craft-and-settings-tabs)
10. [Chat commands](#10-chat-commands)
11. [How to flip: profit math and worked examples](#11-how-to-flip-profit-math-and-worked-examples)
12. [Rules and limits](#12-rules-and-limits)
13. [Troubleshooting](#13-troubleshooting)

---

## 1. Install

1. Unzip `Goldstrike-2.0.3.zip`. Inside is a folder named `Goldstrike`.
2. Open the Battle.net app, pick your game (for example WoW Forever), click the **gear** next to Play and choose
   **Show in Explorer**. Open the game's folder, then `Interface` > `AddOns`. Create `AddOns` if it isn't there.
3. Copy the `Goldstrike` folder into `AddOns`. It must contain `Goldstrike.toc`, `Goldstrike.lua`, `Modules.lua`, `Skin.lua` and
   `Bindings.xml` directly (not inside another folder).
4. Restart WoW completely. At character select click **AddOns**, make sure Goldstrike is ticked, and tick
   **Load out of date AddOns** if it shows as out of date.
5. In game, open the Auction House. The Goldstrike window opens docked beside it. You can also type `/gs` or click
   the gold coin on the minimap.

If the AddOns list says **Incompatible**, type `/run print(GetBuildInfo())` and send the 4th number. It gets
added to the addon.

## 2. Coming from FlipSniper

Goldstrike is the new name for FlipSniper. To keep your targets, ledger and price history, do this once with WoW
fully closed:

1. Delete the old `FlipSniper` folder from `Interface\AddOns`. Running both causes conflicts.
2. Open `WTF\Account\<your account>\SavedVariables\`. The `WTF` folder is in the same game folder as `Interface`.
   Your account folder is usually your account name in capitals or a number like `12345678#1`.
3. If there is already a small (about 1 KB) `Goldstrike.lua`, delete it. It's empty and would block the import.
4. Copy `FlipSniper.lua`, paste it in the same folder, and rename the copy to `Goldstrike.lua`. Leave `.bak` files alone.
5. Start WoW. Chat says *"imported your FlipSniper targets, ledger and price data"*. Then re-bind your keys (next section).

`/fs` still works as a command, and lists exported from FlipSniper still import.

## 3. Keybinds

Esc > Options > **Keybindings** > **AddOns** > **Goldstrike**:

| Binding | What one press does | Suggested key |
| --- | --- | --- |
| **Smart key** | Everything on one key: confirms a bulk quote or buys the next deal; on the Sell tab posts the next queued item; on the Cancel tab cancels the next undercut | Your main key |
| **Buy next deal** | Buys the best deal on the list (bulk goods: one press, see One-press buying) | Mouse wheel down |
| **Post selected item** | Posts the item selected on the Sell tab | A key near your mouse hand |
| **Post next item in the sell queue** | Posts the next item that has a Floor, at its suggested price | Same hand, next key |
| **Cancel next undercut auction** | Cancels one of your undercut auctions | Another nearby key |
| **Start / stop scanning** | Toggles sniping | Optional |
| **Confirm bulk quote only** | Confirms a pending bulk quote, nothing else | Optional second key |

Mouse wheel binds are the quickest way to react to a deal.

**Faster:** Settings > **Quick keys** sets these right inside Goldstrike. Click *Buy next / confirm* or *Confirm only*,
then press any key, a key with Shift/Ctrl/Alt, mouse button 3/4/5, or the mouse wheel. Esc cancels. An odd key like
`Num Pad -` or a side mouse button keeps it away from your normal keys. Each press is still one buy or one confirm.

## 4. The window at a glance

- **Tabs** across the top: **Snipe**, **Sell**, **Market**, **Craft** and **Ledger**. Sell and Market have sub-tabs in the
  row underneath: Sell has **Post** (the old Sell tab) and **Cancel auctions** (the old Cancel tab); Market has **Deals**,
  **Data**, **Movers** and **Gear**. The **gear icon** at the top right opens **Settings**.
- **Size:** Settings > Window size, from 80% to 150% (default 115%), with **-**, **+** and **Default** buttons, or
  `/gs size 130` in chat. On a small screen the largest sizes stop at what fits.
- **Classic look:** Settings > Classic look (or `/gs classic`), then `/reload`, brings back the 1.9.0 window. Your size
  setting still applies.
- **Hover any item icon** for its tooltip, with Goldstrike's market value, lowest seller, your average cost and vendor price.
- Drag the title bar to move the window, or press **Esc** to close it. With **Dock** on (Settings), it sits next to the AH.
- Search, buy, post and cancel need the AH open. Tooltips, Data, Ledger, Craft, lists and Settings work anywhere.

## 5. Snipe tab

This is where you tell Goldstrike what to buy and at what price.

### Adding a target

| Field | What to enter | Example |
| --- | --- | --- |
| **Item** | Type the name, or shift-click or drag an item into the box. Case doesn't matter. If several items match, a pick list appears. | `Linen Cloth` |
| **Min / unit** | Skip anything cheaper than this. Always at least `1c` (1.7.9). | `1c` |
| **Max** | The most you'll pay per unit: a price, or a % of market value | `22c` or `75%` |
| **Amount** | How many to buy in total. Buying stops exactly here. | `300` |
| **Sell at** + **Margin %** | Instead of Max: your planned sell price and the profit you want. Goldstrike works out the Max for you and shows it as "Auto max". | `30c`, `20` → max 22c |

**Auto max (from Margin %)** (checkbox, on by default, 1.7.9): when you type or drop in an item, Max fills in by
itself so that reselling at the item's normal price leaves your **Margin %** after the 5% AH cut and deposit risk:
max = (normal x 0.95 - deposit risk) / (1 + margin %). Change Margin % and Max follows. It shows *Normal 1s* next to
the box, or *No normal yet* if the item needs a few Full AH scans first. Untick it to type Max yourself. Opening a
saved target to edit keeps its saved Max.

Press **Add**. Prices accept `22c`, `1s50c`, `2g`, or a plain number (copper).

### The target list

Each row shows the icon, max price, market value and progress (`bought/amount`).

- **Click a row** to edit it. The button changes to **Save**. Press **Cancel** to leave edit mode. Typing a
  *different* item while editing adds a new target instead of overwriting.
- **On / Off** pauses a target without losing anything: max, amount, sell price, margin and progress all stay.
  An Off target isn't searched or bought. Turn it back On any time.
- **\*** marks a priority target, which is searched twice as often.
- **Reset** clears its bought count and spend.
- **X** removes it.
- **< >** pages through long lists.

You can watch as many items at once as you like, but each extra target slows how often each one is checked.

### Target lists (top right)

Keep separate lists, for example `Cloth`, `Herbs`, `Crafting mats`.

- Click the list name to switch lists. **New** and **Delete** work as you'd expect.
- **Export** gives you text to back up or share. **Import** takes Goldstrike, FlipSniper or Auctionator list text.
  Auctionator lists have no prices, so imported items get Max 80% of market and Amount 20. Edit them afterwards.

### Sniping

**One-press buying (1.9.0, Settings: *One press per bulk buy*, on):** for bulk goods, your press asks for the
quote, and the moment the quote comes back within your max (plus Quote tolerance %) and passes the reserve and
spend limits, Goldstrike confirms it. Over your max, or blocked by a limit, it's cancelled. Each press starts at
most one buy: nothing starts a buy without your press, and nothing moves on to the next deal by itself. If the game
re-prices after the confirm, the button shows *Confirm* again and your next press decides, as before. It never
confirms on its own if the target was switched off, removed or filled before the quote came back (cancelled), if
the quote is more than 10% under what the listings cost (likely a late answer to an earlier buy: your press
confirms it), or if a bulk buy was started outside Goldstrike, e.g. in Blizzard's AH window (Goldstrike steps aside). Untick the
setting to go back to two presses (quote, then confirm).

**Big buy button (1.7.8):** the large button at the bottom right of the Snipe tab. Click it over and over: each
click does the next step. It quotes a deal, confirms the quote, then takes the next deal. It shows what the next
click will do (*Buy 30 @ 18c*, *Getting quote...*, *CONFIRM 5s40c*, *Watching...*) and glows when a click will act.
It reacts the moment you press the mouse button down, and it's never greyed out, so no click is lost. (In 1.7.7 this
was a separate floating button; it now lives in the window and replaces the old Buy button. The Smart key still does
the same thing from any tab.)

**Fastest confirm (1.7.6):**
- **Any key confirms a ready quote** (Settings, on): once a bulk quote is waiting, the next key you press, any key,
  confirms it. You don't have to find the Buy key. The key still does its normal job, and typing in chat never
  confirms anything. Each confirm is still your own key press.
- **Mouse wheel = Smart key at the AH** (Settings, off): every wheel notch is one press of the Smart key while the AH
  is open, so spinning the wheel quotes and confirms as fast as the game allows. Keep the cursor over the game world
  (a scrolling list eats the wheel). Camera zoom comes back when you close the AH.
- **Price safety at the moment of confirming:** the quote must still be under your max (if you lowered it, a quote
  above the new max is cancelled) and less than 3 seconds old. An old quote is cancelled and your next press asks
  for a fresh one, so a confirm can never buy a price that jumped.

**Turbo scan** (Settings, off by default): one search returns the lowest price of every target at once. Worth it
with 4 or more targets. A bulk-goods hit is buyable straight away as a small slice (your bulk-buy size, or 20),
checked against your max like any quote. With 1-3 targets leave it off: one-by-one searches give buyable listings
directly, which is faster. If the AH never answers turbo searches, it switches back by itself.

1. Press **Start**. The status line shows *Scanning*.
2. Goldstrike searches each target as soon as the game allows a search. It also reads the results of **any** search,
   including the AH window's own Browse and item pages. If you open an item there that's on your target list, its
   deals appear in Goldstrike the moment the AH window shows them.
3. When a deal appears it plays a sound, flashes the window and taskbar, and shows it under **Deals in range** with a
   big icon. You can turn sound and flash off.
4. Press your **Buy** key or the **Buy** button.
   - **Single listings:** one press buys it.
   - **Bulk goods** (cloth, ore, herbs on the modern AH): one press. It asks for a quote and confirms it if it's
     within your max. With one-press buying off, press 1 asks for the quote and press 2 confirms (the button shows
     *Confirm 6s60c*).
   - **Price limit (bulk goods):** by default (fast mode) a quote goes through as long as its average is within your
     max (plus Quote tolerance %), even if someone took the cheapest units first. If the game re-prices after your
     confirm and it's still within your max, the button re-arms as Confirm, so your next press buys. Over your max it
     cancels. Settings > *Strict price lock* instead cancels anything above the dearest unit you saw.
   - **Someone bought part of the stack first?** The game fixes the quantity at the quote, so Goldstrike cancels and
     puts what's left at your locked price on the button, e.g. *Buy 14 @ 18c*. Press to take it (twice with one-press buying off),
     with no new search. It also re-checks that item instantly; if nothing is left, the offer disappears and scanning
     carries on. An unpressed offer expires after 3 seconds.
   - **No stale quotes:** a deal disappears as soon as a newer search (or turbo scan) shows it's gone, and any deal not
     re-confirmed by a search within 4 seconds is dropped. Listings that just failed a quote are skipped for 6 seconds
     if the AH keeps showing them (they already sold); a genuinely new listing is offered straight away.
   - While a buy is open, every other AH request (snipe searches, price checks, item lookups, full scan) waits.
     Cancels don't wait at all; after an error message it pauses a quarter second.
   - A buy never blocks for long: a quote with no answer is dropped after 2 seconds, a confirmed buy after 3, and an
     unconfirmed quote after 4. Searching resumes at once. A late success for a dropped buy is still logged in the
     background; nothing waits on it.
5. Repeat. When a target reaches its amount it stops, and when all are filled scanning stops.

If you see **"Missed it (Internal database error)"**, someone else bought that listing a split second before you.
Goldstrike drops it and searches that item again first.

## 6. Sell tab

1. Click an item in the **Bag items** list (use **Prev/Next** for more pages, or **Rescan bags**).
2. Goldstrike checks the AH and fills in a **Price / unit**: the lowest *other* seller minus your undercut.
3. Check or change these fields:

| Field | Meaning |
| --- | --- |
| **Price / unit** | What each unit sells for. Type your own to override the suggestion. |
| **Quantity** (modern AH) | How many to post as one listing. Buyers can buy any part of it. |
| **Stack size / Stacks** (classic AH) | Size of each stack and how many stacks. Hidden on the modern AH, which has no stacks. |
| **All** (next to Quantity) | Fills Quantity with every unit of this item in your bags |
| **Floor (never below)** | Your minimum price for this item. Goldstrike never suggests or posts below it. Saved per item. |
| **Undercut by** | How far under the lowest seller to post (default 1c) |
| **Duration** | Click to cycle 12h / 24h / 48h. Shorter means a smaller deposit. |
| **Check price** | Re-check the AH now |

4. Press **Post** (or your Post key). One press posts one listing.

Under the price fields, Goldstrike shows how many units other sellers list **cheaper than your price** and **at the same
price**, from the last price check. A big number cheaper means you'll wait behind them; a big wall at one price (like
4,700 Silk at 2s) is a good place to post just under.

### Sell queue (Post next)

Every bag item that has a **Floor** set is in your sell queue. Set a Floor once per item you sell (Wool, Linen, gear),
then press **Post next** (button at the bottom of the Sell tab, or the key from Settings > Quick keys) to work through
your bags:

1. The first press checks the price of everything in the queue.
2. Each further press posts the next item at its suggested price, all of it as one listing for bulk goods. Single
   items post one copy per press until the last is up.
3. If an item's price check is older than 5 minutes, that press re-checks it instead. Press again a moment later.
4. When everything is posted, chat says so. The next press starts a new round.

One press still makes one post, and nothing posts below your Floor. To leave an item out, clear its Floor.

**Whole silver for single items:** on the modern AH, gear, bags and other single items can only be listed in whole
silver. A price like 3s99c fails with "Internal auction error". Since you can't undercut by copper, Goldstrike **matches**
the lowest price for these by default (lowest seller 4s → you post at 4s). Settings > *Singles: undercut 1s*
switches to undercutting by a whole silver. A typed price with copper is rounded down to whole silver, never below
your floor. Bulk goods like cloth still take copper and use your normal undercut.

**Tip:** post part of your stock at a time (for example 80 of 300 cloth). Smaller listings get undercut less and
sell faster.

## 7. Cancel tab

1. Press **Scan my auctions**. Goldstrike reads your listings and price-checks each item.
2. Each listing shows **lowest** (green) or **UNDERCUT by X** (red).
3. Press **Cancel next undercut** (or your Cancel key) once per listing to cancel it.
4. Repost from the Sell tab at the new price.

Cancelling loses the deposit, so don't cancel a cheap item over 1c.

## 8. Deals tab, Movers tab, Data tab and tooltips

### Deals tab: the great-deals finder

Every **Full AH scan** compares every listing on the AH with that item's **normal price** (its market value from
your earlier scans) and shows the **top 10 by estimated profit**. Placeholder listings (anything over 5,000g per unit, or a
"normal" price over 1000x the vendor price) are ignored, so prices like 12,984,394g can't show up as deals:

`1. Wool Cloth  50c  vs 1s  -50%  x20  +8s80c`

| Column | Meaning |
| --- | --- |
| Cheapest now | Lowest price listed right now |
| vs | Normal price (median of earlier samples) |
| -% | Discount from normal |
| x | Units listed at or under the deal price |
| + | Estimated profit if you buy all of them and resell at the normal price, after the 5% cut and deposit risk |

- **Deal = at or under 70%** of normal by default. Change the % at the top (10-95). It applies from the next scan.
- **Guards against fake deals:** an item only counts if it has **5+ price samples spanning 6+ hours**, and is
  normally worth 5c or more. Your own and ignored sellers' listings are skipped. New items need a few scans over
  the day before they can show up.
- **Buy** right from the row. Click 1 searches that item at once (the button shows `...`). When it's found, the
  button shows the price, for example `1s50c`, and the next click buys it. If the search finds the listings already
  gone, the row is removed. Bulk goods take one more click to
  confirm the quote. Keep clicking to buy more units. Goldstrike sets up the target, max price and amount for you, and
  bought deals leave the list. If the button goes back to **Buy**, the listing was gone, so click again to re-search.
- **Chart** opens its price history. Check it before buying a lot: a price that has been falling for days isn't a deal.
- Deals go stale fast, since other players see them too. **Refresh list** re-checks every row on the AH right away,
  with no 15-minute wait. Gone listings drop off and the rest update their quantity and profit. The button shows
  `Checking N...` while it works. The Gear tab has the same button.

### Vendor flips (Deals tab > "Show: vendor flips")

Some players list items on the AH for less than a vendor pays for them. Goldstrike finds every listing priced
**under the item's vendor sell price** in each full scan and shows the top 10 by profit:

`1. Junk Blade  1s50c  vendor 2s  x2  +60c`

This profit is certain: buy it, then sell it to any vendor. There's no AH cut, no deposit and no waiting.
**Buy** works the same way (search click, then buy click), with max 1c under the vendor price.

**Selling them:** open any vendor and a **Goldstrike: sell flips (N)** button appears beside the vendor window. Each click
sells one stack of an item you bought as a vendor flip. It never sells anything else. Items the game hasn't loaded
yet show up on the next scan. Vendor sales aren't logged in the Ledger.


### Movers tab: where to invest (1.7.8, reworked in 1.7.9)

The Movers tab shows which items trade the most, so you know where your gold turns over fastest. The game has no
record of finished trades, so Goldstrike measures what **disappears**: units that were listed and are gone a while
later were bought (or cancelled, or expired). It compares the units at each price, so a partly bought stack counts
only the units taken.

**After one Full AH scan** the tab fills straight away: *Most traffic* lists the items with the most units listed,
and *Best picks* lists the biggest markets (units listed x normal price), items that are cheap right now first.
**From the second scan** (15+ minutes later; the game allows one per 15 min) you get real traffic, gone/h, and the
lists re-rank by it. The last scan is saved, so a /reload or relog between scans is fine. Totals build up over the
day, with recent hours counting most (12 hour half-life). Scans under 5 minutes or over 4 hours apart aren't compared.

Three views:

- **Best picks:** ranked by *traded/h* = gone per hour x normal price, the gold that changes hands per hour. Items
  must have moved in 2+ scan gaps. Start here when choosing what to flip.
- **Most traffic:** ranked by units gone per hour.
- **Live now:** units gone in the last 5 and 15 minutes, and when the last ones went. It counts units that vanish
  between Goldstrike's searches of an item (your switched-on snipe targets) or the item searches you make by
  clicking an item in the AH. Browsing a category only lists items as *watching*: browse totals change with the
  search and filters, so they never count as sales. If most of an item's stock vanishes between two looks, it's
  taken as a reloading list and ignored. No extra searches are sent for any of this.

Columns: **gone/h**, **new/h** (units newly listed per hour), **listed** (units up now), **lowest vs normal**,
**margin** = normal x 0.95 - lowest now - deposit risk, per unit. Normal is the item's usual *lowest* price, so a
green margin means the item is cheaper than usual right now; *none* means it's at or above its usual price.
*~* means the item has no price history yet, so the price that buys the cheapest 10% stands in for normal.

**Snipe** on a row adds the item as a switched-on target with a max that leaves your **Margin %** (Snipe tab) after
the cut, and an amount of about one hour's traffic. **Chart** shows its price history.

Read it with care: *gone* includes cancels and expiries, so it's an upper bound on real sales, and traded/h is the
whole market, not what you alone will make. A high-traffic item with a bot camping it (like Silk) is better to sell
into than to snipe.

### Full AH scan

**Full AH scan** reads the whole Auction House in one go and records the lowest price of every item. The game
allows one about every 15 minutes, and sniping pauses while it runs. Run one at the start of each session. Three or
more scans give every item a market value.

### Market value

Goldstrike builds its own prices, with no TSM needed. Every search records the lowest price, at most one sample
per minute. **Market value** is the median of the last 24 hours of samples (it needs 3 or more).

### Price history chart

Type or drag an item and press **Show**. Green bars are the lowest price per sample, oldest on the left. The gold
line is the market value. Use it to see whether an item is steady, rising or crashing before you buy a lot.

### Tooltips

Every item tooltip gets a Goldstrike section with market value, lowest other seller (and how long ago), your average
buy cost, and vendor sell price.

## 9. Ledger, Craft and Settings tabs

### Ledger

- Every Goldstrike purchase is logged automatically. (Buys made with Blizzard's own Buy button aren't.)
- Every post's **deposit** is logged as a cost. A sold auction refunds its deposit inside the sale money; expired or
  cancelled ones don't, so lost deposits count against your profit.
- Sales are logged when you **take the money from the AH sale mail**. Sale gold arrives by mail, about an hour
  after the sale on classic-style servers.
- Each sale is logged at the exact money in the mail, and only once, even with "Open all".
- Per item: bought, spent, average cost, sold, revenue after the 5% cut, and profit (sold units x (sale price - your
  average buy) - deposits).
- Top line: **Flip profit** (items you bought), **Other sales** (things you never bought through Goldstrike, like farmed
  loot, kept apart so they don't inflate flipping profit), and **Deposits**.
- **Gold in minus gold out:** sale money minus what you spent minus deposits, for the last 7 days and all time. It's
  plain recorded money, so it is right even when unit counts are missing. It is not flip profit: unsold stock counts
  as money out until you sell it.
- Third line: unsold stock at cost, the last 7 days, and your gold.
- **Characters (2.0.1):** each new entry records the character that made it. **View** (under the list) switches
  between **This character** (the default), **All characters** and **Older entries** (logged before 2.0.1, with no
  character). **Give older entries to <name>** (type YES) gives all older entries to the character you're on; a full
  copy of the ledger is kept first, and `/gs ledger undo` takes it back. Chat: `/gs ledger me`, `all`, `old`, `mine`,
  `undo`.
- **Sales are logged when the gold arrives (2.0.3).** Before 2.0.3, emptying many sale mails quickly could log some
  sales twice, which made "Gold in minus gold out" and profit too high. The first time 2.0.3 loads, it removes those
  copies: a sale that repeats the entry right before it (same item, units, gold and character, within 1 second).
  Chat says how many it removed. `/gs ledger undofix` puts them back.
- Average cost always uses every character's buys, so cloth bought on one character and sold on another is
  costed at what you paid.
- **Sales before 2.0.1** were logged without a unit count (Goldstrike read the wrong field of the sale mail). Their
  money is right, but their units are unknown: they show as `+?` sold and "units unknown", are left out of Flip
  profit and Unsold stock (marked `*`), and are counted in Gold in minus gold out. New sales record their units.
- Use it to drop items that aren't making money. **Clear ledger** wipes the log; type YES to confirm.

### Craft: profit planner and leveling path

Open your profession window once so Goldstrike learns its recipes. Open it again after you skill up, so recipe
colours stay current. Prices come from your scans (market value, or the last seen low).

**View: best profit** (what to craft today) lists each recipe's reagent cost, its value after the 5% cut, and
profit per craft, best first. `+?` means a reagent price is unknown, so scan it first.

**View: cheapest leveling** (click the View button) lists only recipes that still give skill points, cheapest per
point first:

| Colour | Skill-up chance used |
| --- | --- |
| Orange | always (100%) |
| Yellow | usually (75%) |
| Green | sometimes (25%) |
| Grey | never (hidden) |

Cost per point = (reagent cost − what the result sells back for after the cut) ÷ chance. A recipe whose result
sells for more than its reagents costs nothing to level with. Your skill (for example `Skill 50 / 75`) shows at the top.

**Shopping list:** click any recipe, set **Crafts**, and Goldstrike shows what to buy *after counting what's already
in your bags*, with the total cost. **Add what's missing to target list** adds only those amounts (max 100% of
market) to your Snipe list.

### Gear: upgrade scout

Finds equippable items from your last **Full AH scan** that beat what you're wearing:

`Green Belt  -  Waist  -  now  -  ilvl 22 vs 12 (+10)  -  50s`

- Only items your **class can use** (armor type and weapon type), with mail and plate opening at level 40.
- **Look ahead** (default 3 levels) also shows items you can wear soon, marked *at 23*. Items you can wear now are listed first.
- **Max price** limits the list (blank = any price).
- The best upgrade per slot is shown, compared by **item level** against your equipped item (the weaker one for rings,
  trinkets and dual wield).
- **Buy**: click once to search, then click the price to buy it (amount 1, max its scanned price). Bought items leave the list.
  Hover for the tooltip and hold Shift to compare stats.
  Item level is a good guide, but stats matter too. Weapons may need the weapon skill trained.

### Settings

| Setting | What it does |
| --- | --- |
| Sound / Flash on new deal | Deal alerts |
| Dock next to the Auction House | Window sticks to the AH |
| Minimap button | Show or hide the coin button |
| Undercut by | Default undercut for Sell |
| Max units / buy | Splits big bulk buys (cloth, ore) into chunks of this size, one press each. Small quotes get through more often when other buyers take some units first. 0 = buy all at once. Try 20-40 for Wool. |
| Quote tolerance % | Accept a bulk quote up to this % over your max (or over the dearest unit you saw, with Strict price lock on). |
| Strict price lock | Off (fast, default): only your max limits a quote. On: cancel any quote above the dearest unit you saw. |
| Turbo scan | Off (default). On: all targets in one search; best with 4+ targets. |
| Deposit risk / unit | Copper per unit set aside for lost deposits in the Sell at / Margin math (default 1c) |
| **Keep in reserve** | Goldstrike refuses a buy that would drop your gold below this |
| **Max spend per target** | Goldstrike refuses a buy that would push a target's spend past this. Reset on the target clears it. |
| Ignored sellers | Their listings are skipped. On the modern AH, bulk goods always sell cheapest first, so ignoring can't skip those. |

## 10. Chat commands

`/gs`, `/goldstrike` and `/fs` all work.

```
/gs                                open / close the window
/gs add [Linen Cloth] 15c-22c 200  add a target (min-max, amount)
/gs add [Linen Cloth] 22c 200      add a target (max only)
/gs list                           list targets      /gs list Cloth    switch to list "Cloth"
/gs remove 2   /gs reset 1   /gs clear
/gs start | stop                   start / stop sniping
/gs scan                           full AH scan (refreshes the Deals and Gear tabs)
/gs price <item>                   market value       /gs history <item>   open its chart
/gs deposit 2c                     deposit risk per unit
/gs ignore <name> | unignore <name>
/gs export | import                list text
/gs minimap                        toggle minimap button
/gs help
```

## 11. How to flip: profit math and worked examples

### The math

The AH takes **5%** of every sale, and listings that expire lose their deposit. So:

```
Profit per unit = sell price × 0.95 − buy price − deposit risk
Max buy price   = (sell price × 0.95 − deposit risk) ÷ (1 + margin)
```

That second line is exactly what **Sell at + Margin %** does for you. Examples with 1c deposit risk and a 20% margin:

| Sell at | Auto max buy |
| --- | --- |
| 30c | 22c |
| 1s | 78c |
| 1s50c | 1s17c |
| 5s | 3s95c |

### Example 1: Linen Cloth (starter flip)

Market: lots of Linen at 25c, other flippers relist at 27-30c.

1. **Snipe:** Item `Linen Cloth`, Sell at `30c`, Margin `20` (auto max 22c), Amount sized to your gold. At 1g, use 300
   and keep about a third of your gold free.
2. Press **Start** and buy each deal with your scroll wheel.
3. **Sell:** click Linen, Floor `27c`, Quantity `80`, 12h, **Post**. Repost as it sells.
4. **Result:** buying at about 21c and selling at about 27c gives 27 × 0.95 − 21 ≈ **4.6c profit per cloth**,
   about 14s per 300.

### Example 2: Wool Cloth (step up)

1. **Snipe:** Item `Wool Cloth`, Max `76c`, Amount 70 (about 30% of a 1g80s bankroll).
2. **Sell:** Floor `1s`. Sold at 1s, that's 1s × 0.95 − 76c ≈ **19c profit per cloth**, about 4 times Linen per press.
3. First check `/gs price Wool Cloth` after a full scan. Only buy if the market sits at or above your floor.

### Example 3: Copper Ore (supply flip)

Ore floods the AH when people farm it and dries up later, so it's a good "buy the dip" item.

1. Run a few full scans across a day and check the chart (`/gs history Copper Ore`) for a normal price, for example 10s.
2. **Snipe:** Item `Copper Ore`, Max `75%` (follows the market automatically), Amount 40.
3. **Sell:** Floor at about the normal price, for example 9s50c, and post when supply is low (evenings).
4. 7s50c bought and 10s sold gives 10s × 0.95 − 7s50c = **2s profit per ore**.

These prices are examples. Always use your realm's numbers from the Data tab.

### Crafting example: should you craft?

A Woolen Bag in WoW Forever needs 3 Bolts of Woolen Cloth (3 Wool each, so 9 Wool) and 1 Fine Thread.

```
Max Wool price to break even = (bag price × 0.95 − deposit − thread) ÷ 9
```

At a 10s AH bag price and 10c thread, Wool can cost up to about 1s04c. Selling the bag to a vendor almost never
pays. The Craft tab does this math for every recipe.

### Bankroll rules

- Never put more than **30%** of your gold into one item.
- Keep a **20% reserve** (Settings > Keep in reserve).
- Hold no more than about **3 days** of sales of any item.
- If an item's market stays under your floor for 3 days, stop buying it and sell what you have.
- Judge items by the Ledger's **7-day profit**, not single sales.
- Busy prices (like Linen under 22c) are where the fast buyers compete. A max one notch higher often wins more and
  still profits.

### Daily routine (20-40 minutes)

1. **Mailbox:** take all sale money, so the Ledger logs it.
2. **Data:** Full AH scan.
3. **Cancel:** scan your auctions and cancel the undercut ones.
4. **Sell:** repost at the suggested price.
5. **Snipe:** Start, and buy deals as they appear.
6. **Ledger:** check profit and adjust amounts.

## 12. Rules and limits

Goldstrike is built to stay within Blizzard's Terms of Service:

- **One press per action.** Every buy, post and cancel needs a key press or click from you. A bulk purchase starts
  with your press (the game requires a hardware event to start it); with one-press buying on, Goldstrike confirms
  the quote for that press only if it's within your max. Confirming has no such game restriction. Turn the setting
  off for two presses.
- **No automatic buying,** no bots, and nothing that runs while you're away.
- **No throttle tricks.** Searches go out only when the game says a search is allowed.

Some players use bots that break these rules. Goldstrike won't race them on speed, so it gives you an edge in
other ways: better prices, fewer misses, smarter selling and real profit tracking.

## 13. Troubleshooting

| Problem | Fix |
| --- | --- |
| Not in the AddOns list | Check the folder is `AddOns\Goldstrike\Goldstrike.toc` (not nested twice) and restart WoW fully. |
| "Incompatible" | Tick *Load out of date AddOns*, or send `/run print(GetBuildInfo())` output. |
| No Goldstrike under Keybindings | The addon isn't loaded. See the two rows above. |
| Typed item not found | Open the AH first (Goldstrike searches by name there), or shift-click the item into the box. |
| Second item replaced the first | You were editing a target (button said *Save*). Press Cancel first. Fixed since 1.0.2. |
| "Internal database error" | Someone bought that listing first. Normal. Goldstrike searches again. |
| Sold but no gold | Sale gold arrives by mail about an hour later. Take it from the mail so the Ledger logs it. |
| "Internal auction error" when posting gear | Fixed in 1.5.1: single items must be priced in whole silver, and Goldstrike now does that. |
| Can't edit Stacks | The modern AH has no stacks. Set Quantity instead. |
| Market shows "-" | Needs 3+ price samples. Run a few full scans. |
| Deals tab is empty | Items need 5+ samples over 6+ hours. Run full scans a few times across the day. |
| Gear tab is empty | Run a Full AH scan this session, then raise Look ahead or Max price. |
| No leveling recipes | Open the profession window again so Goldstrike reads the current recipe colours. |
| FlipSniper data didn't carry over | See [Coming from FlipSniper](#2-coming-from-flipsniper). Delete the small Goldstrike.lua first. |

Found a bug? Send the exact Lua error text (or a screenshot) and what you clicked.
