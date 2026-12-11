# Forever Sniper (Phases 1 and 2; Phase 3 started)

Finds auctions priced well below their market value on WoW Forever and queues them.
**You press a key (or click) for every purchase. It never buys by itself.**

## Install

Copy the `ForeverSniper` folder (from `dist/ForeverSniper-0.2.141.zip`) into
your Forever client's `Interface/AddOns/` folder, then restart the game.

Bind the key: Options → Keybindings → AddOns → **Buy next deal**.

## Use

- Open the auction house: the window opens (and closes with it, 0.2.21). Press **Start**.
- About every 15 minutes it does a full scan, checks the cheap listings it found with a real
  search, and plays a sound for each new deal.
- Start-up (0.2.29): Start runs a Rare+ round and a greenHigh round first (about 10 s), then calls
  the full scan. Browse rounds pause only while the scan's answer is awaited (searches then can
  stop it coming); they go on while it is read and evaluated. If the list ever changes while it
  is read, that scan is dropped (nothing half-read is kept) and rounds pause during reads from
  then on. The scan's candidates no longer hold rounds up: plain searches are checked between a
  round's pages (best first), gear needing a name lookup one per gap between rounds.
  `/snipe report` shows the start-up timeline: Start, round 1, scan called, answer, read done,
  evaluated, checks done.
- Each deal in the window has its own **Buy** button (0.2.49): pick the ones you want. The
  **Buy next** key binding still buys the top deal. Both work as below:
  - Gear: one press buys one auction at the price shown.
  - Commodities (0.2.22): one press asks for a price quote and buys when it arrives, if it is still a
    deal. It cancels when the quote is more than 5% above what was seen, or when the profit at the
    quoted price is under that deal type's minimum. If the game wants a key press for the confirm,
    the chat says so, your next press buys, and `onePress` turns itself off (two presses from then on).
  - A deal last checked more than 8 seconds ago is checked again first: press once more. The top
    deal is re-checked about every 5 s in the background, between a browse round's pages too
    (0.24), so it stays fresh and one press is enough. "(old)" on a deal below the top is normal:
    those are re-checked when they reach the top.
- For the first 3 days it offers **vendor deals** (cheaper than what a merchant pays) and
  **disenchant deals** while it builds market data. Market resale deals start after that.
  Disenchant deals need each material to have `deMinScans` (8) full-scan prices from today and
  yesterday; until 3 days exist the material is priced cautiously at the lower quartile of those
  scans (or SkillRoute's AH price, if lower).

Disenchant deals (0.2.22): a material is priced at its newest day's median when that is lower than
its 14-day value, so a falling material isn't overpaid for. Disenchant buys are capped per main
material (`deSellDays`); the deal line shows the room left and the full room, e.g. `3/8`.

Missed deals (0.2.20): when a deal in the list is checked again and its listings are gone (bought by
someone else, cancelled or expired; the AH doesn't say which), chat prints `missed: <item> (+profit):
listed <time>, still there <time>, gone by <time>`, the window's bottom row shows the count and the
last one, and `/snipe report` lists the last 20. "Gone by" is when the check found it gone; it went
some time after "still there". Your own purchases, a new cheap auction in its place, and a price change
that only stops it being a deal are not counted. Only deals checked again are covered: below the top
of the list that happens when they reach the top. An item no longer listed at all now leaves the list
at once (it used to stay for 3 tries).

The window's first line is the full scan; the second starts with `round X of N` (0.2.25, own line 0.2.27): where the browse rounds are in their full
cycle. The order repeats every 4 x lcm(vendorEvery, midEvery, lowEvery) rounds (60 with the
defaults: each 4 rounds are two Rare+, one goods or vendor and one big gear round), so when it
reaches N every kind of round has run.

Both windows (the sniper window and the report) stay where you drag them, across `/reload` and logins.
The report window can be resized from its bottom-right corner (0.2.28, at least 400 x 200); its size
is kept the same way.

Commands: `/snipe` (window), `/snipe start | stop | status | test <item> | price <item> | filtertest | census | report | set [name value] | reset yes`.

`/snipe price <item>` (0.2.26; shift-click, name or id; a shift-clicked suffix item gives that
version) shows how the sniper values it: the 14-day value, each day's median and scans, the sale
speed and the hours it rests on, why market deals are off for it (if they are), its vendor and
disenchant value, and its buy limit.

`/snipe report` opens a window with everything `/snipe status` and `/snipe census` print, for one
screenshot (the census counts again by itself while the game loads items); its text can also be copied (click in it, Ctrl+A, Ctrl+C) and pasted as text.

Where the searches go (0.2.30): `/snipe report` shows, for the last full cycle (round 1 of N to the
next round 1) and the cycle so far, the requests by purpose — browse (round pages), deal check,
re-check (the top deal, about every 5 s), name lookup (a gear item's versions by name), filter test,
test — each with the seconds spent queued (the game's throttle, a search ahead) and waiting for
answers; the time with nothing to send (idle) and waiting on the full scan; full scans called, key
names asked, item loads asked (the census in the report itself asks these; they are not AH
searches) and scan candidates skipped. Below that: the last and the slowest deal check (ms, searches,
queued and answer seconds), and how often each kind of round starts since Start. "searches: N sent"
counts every request, browse pages included.

Fewer searches (0.2.30): a gear item is listed under one key per version (random suffix and level),
and a check used to search all of them. Now a re-check searches only the keys its deal's auctions are
under; a browse candidate searches just the row's own key (no name lookup); a full-scan candidate
searches its version's keys (plus versions not named yet). A full-scan candidate checked within the
hour that showed nothing worth buying at that cheapest price is not checked again at the same price.
A browse candidate at the same price is already skipped for an hour (that also covers a minPrice that
is really a bid).

Candidates that are real deals (0.2.31): browse rounds and full scans now judge a candidate as the
check does: a market value needs sale speed (at least one sale in sellDays), a disenchant value
needs room left, gear needs the full minimum profit from one copy, and a commodity's profit counts
only the units its cap allows. Before, about 9 in 10 checks found nothing ("no listing under the
limit"), mostly market values with too little sale speed known. Checks go in this order: priority
first (from a Rare+ or greenHigh round, or an expected profit of at least 2x minProfit), then by
expected profit; up to 2 priority checks go ahead of each next browse page. A full-scan candidate
still waiting after 3 minutes is dropped (the rounds see its listing again if it is still there).
`/snipe report` lists why candidate checks found no deal (counts by class, and the last 20 with the
price seen against the cheapest buyout found, the version seen and listed, the check's limit and any
lowest bid), checks and deals by source, and how long the last and slowest check waited before its
first search ("queued" adds up every search's wait, so a check over many versions counts its waits
many times).

Greens 1-20: `/snipe report` measures, for greenLow rounds, how many rows (of items whose level is
known) are levels 1-20, and the rounds' pages and seconds. `/snipe set greenLowFrom 21` leaves them to
the full scan.

Greys (0.2.33): `/snipe report` shows vendor rounds' rows by quality (grey, white, other, not known
yet) with their average pages and seconds, and for each source (round kind or scan, "grey" added for
Poor items) the candidates found, checked, the deals and the purchases. If grey vendor flips are rare,
`/snipe set vendorGreys 0` makes vendor rounds browse whites only; the full scan still reads greys.

Greys are vendor flips only (0.2.34), wherever they are judged: browse rounds, the full scan and the
deal check. Market history or a disenchant value never make a Poor item a deal. An item is known as
Poor from the full scan's own rows, its item data or the AH's quality cache (saved). In vendor,
goods and unfiltered rounds, a row whose item isn't loaded yet (no vendor price) is held for 30 s
(at most 500 at a time) and judged again when the game's item data arrives, so a valuable grey isn't
passed over the first time it is seen; `/snipe report` counts held, judged, made candidates and
expired.

The round cycle survives a reload (0.2.35): its position is saved as each round ends, so after a
/reload or relog the cycle goes on where it was (after the two start-up rounds) instead of starting
again at round 1. A round cut off by the reload runs again.

Several copies (0.2.36): a gear deal holds up to maxCopies auctions; the window shows the next one,
which a press buys. A bought copy leaves the deal at once, so the next copy shows (or the deal goes
and the item is checked again). A missed note counts only the copies someone else took, with their
profit, and says when it came after your purchase ("1 copy, after you bought 1").

Copies and gone-at-press (0.2.37): the window and the deal alert show a gear deal's copies
("(3 copies)"). When a press finds its auction already gone (the game's "item not found", as an AH
error or its red message), the window says so ("already gone when you pressed"), it is noted as
missed ("gone when you pressed") and the next copy shows. A purchase with no answer in 10 s re-checks
the deal. `/snipe report` shows what the last press got back (bought, an error by name, a game
message, or no answer) and how fast.

Fewer checks that can't pass (0.2.38): a candidate's best possible profit is bounded by everything
the check also applies: gear one copy; a commodity as many units as maxUnits, its sale-speed cap,
the spend cap, your gold and (browse) the quantity listed allow, and in a full scan the units
actually listed under the limit. A price above the spend cap or your gold is no candidate.
Commodities are not held to the minimum per unit: a real deal is often many units at a small margin
each; `/snipe report` counts the commodity deals that reached the minimum only over several units.
Full-scan candidates are checked only when no browse candidate is waiting. greenLow rounds start at
level 21 (`greenLowFrom`; a saved 1 moves to 21 once): greens 1-20 are left to the full scan.

Scan depth (0.2.39): a full scan keeps each commodity's cheapest listings (up to maxUnits units)
and its total. A browse commodity candidate is not checked when that scan, under 20 minutes old,
had too few units under the limit to reach the minimum profit and nothing changed since: the browse
price is not below the scan's cheapest and the listed total is exactly the scan's. Anything else (a
new cheaper listing, units added or sold, an unknown quantity) is checked as usual. `/snipe report`
counts the checks this saved (each item at each price once).

Gold (0.2.40): a check that failed only because the price was over the spend cap or your gold
("spend cap or money") is not remembered for the hour: a browse row at that price is taken again
after 5 minutes, or at once when your gold has risen; a full-scan candidate is checked again.

Window (0.2.48): line 2 is short: "round 32/60 greenHigh 3000 items 4s" while a round runs,
"round 32/60 greenHigh took 4s" between rounds, then "N to check" only when checks wait. Rounds
done and stopped early are in `/snipe report`.

Window (0.2.49): the deals are a table (item, type, price, market, profit, sale speed) with a
Buy button on each row. The item shows as a chat link would (quality colour, brackets, its icon);
"20× " in front is a commodity's quantity, "×3" after is a gear deal's copies under the limit (disenchant
or vendor copies, each a deal on its own; Buy takes the cheapest first). Hover a row for the item's tooltip; a row not checked for 4 s or more is
checked again as you hover, and a row past the 8 s re-check age is dimmed. Click a row to search
for the item in the AH window (Blizzard's search box; if another AH UI hides it, the link goes to
the chat box instead). Shift-click a row to link the item in chat. The Report button opens
`/snipe report`. A Buy on another deal while a commodity quote waits cancels that quote.

Minimum profit slider (0.2.46): between Start and Report, "min profit" sets `minProfit` (the
resale minimum) from 0 to 20g in 50s steps (drag it or use the mouse wheel; `/snipe set minProfit`
can go higher, and the slider follows). A new minimum takes effect at once: raised, the listed deals
under it leave the window; lowered, items held back for the hour ("same price, checked lately")
are checked again. Vendor and disenchant minimums (`vendorMinProfit`, `deMinProfit`) stay as set.
Green weapons and armour are back on the slider (0.2.51; `greenMinProfit` is gone).

One listing per resale (0.2.52; replaces 0.2.51's "buy all"): for items bought one auction per
press (gear, recipes, anything listed as single auctions), a resale deal is the cheapest copy alone,
judged against the next listing above it. A bulk of cheap copies is no deal: with 4g98, 4g99 and 5g
listed under 8g98, relisting the 4g98 copy would have to undercut the 4g99 one, a loss after the
cut and deposit. A real gap is judged on what it leaves: 20g, then 50g, then 90g offers the 20g copy
(resold under 50g); once you buy it, the 50g copy is judged against 90g. Copies in one auction row
(a quantity bucket) count as listings too. Disenchant and vendor copies don't relist, so several
can still be bought, each clearing its minimum on its own and all within your gold. Commodities
are unchanged: one purchase buys a quantity, resold under the first unit left after it.

Buckets (0.2.45): the AH lists identical auctions of a one-per-auction item as one row with a
quantity ("6" at 5g 20s). A press buys one copy; the other copies stay listed at that price, so the
resale ceiling now counts them: it is the cheapest listing left after the copies a deal buys,
including the rest of a bucket. Before, the ceiling skipped every row a deal bought from and so
jumped past them (Pattern: Warbear Harness: 6 at 5g 20s, 1 at 5g 30s, 3 at 5g 55s, then 9g was
valued at 9g, "+3g 10s"; now no deal). For a stackable item, a row's quantity is one auction's stack,
bought whole, so nothing is left behind. A deal still takes one copy per row.

One copy per auction (0.2.42): recipes, patterns, librams, formulas and other items that stack to 1
are listed one per auction, and the deal check holds each such auction to the full minimum profit.
Candidates are now judged the same way (like gear): one copy must reach the minimum. An item counts
as one per auction when it is gear, its stack size is 1, or a deal check found it listed as items;
if the stack size isn't known yet, it is judged as a commodity (several units), as before. In a
0.2.39 run, 56 checks of such items failed "profit under the minimum"; they are no longer sent.
(They'd make 30s-2g each: to take them, lower `minProfit`.)

Unanswered presses (0.2.41): if the game sends no answer to a gear press within 2 s, the sniper
searches that auction's item key once (this search may go out while the purchase waits):
- the auction is gone: "not bought: X is gone, someone was faster", noted as missed, and the next
  copy (or deal) shows;
- it is still listed: "not bought: X is still listed (the game didn't answer the press): press
  again". The next press goes at once. The same auction can't be bought twice, so this can't
  double-buy, and an older unanswered press on that auction is dropped.
- A purchase the game answers late still counts. So does the chat message "You won an auction for
  X" (counted even if the AH event never comes), and an "Auction won" mail at that price, within
  5 minutes of an unanswered press, that no recorded purchase accounts for. A message that
  belongs to a purchase already answered (within 10 s) is not taken as proof of an older one.

The top deal is re-checked every 3 s after its last check for its first 30 s on top, so a deal that
is gone leaves the window before you press. If the same deal stays on top unbought (you're away, or
it's over the spend cap), this backs off (0.2.43): every 6 s up to 1 minute on top, 12 s up to
2 minutes, then every 30 s; a different top deal starts again at 3 s. Three minutes on top costs
about 20 searches instead of about 50. A press on a deal older than `recheckAge` (8 s) still
re-checks it first ("press once more"). `/snipe report` shows the top deal's interval and the
top-deal re-checks per cycle.

Sale speed notice (0.2.40): until 6 hours of close full-scan pairs (at most 2 h apart) have been
watched in the last 7 days, the window says "resale deals need 6 h of watched scans (X h so far):
disenchant and vendor deals only for now".

`/snipe census levels` measures greens 41-60 in 5-level bands with the AH's own level filter (four
browse rounds, about 20-30 s, items loaded or not): rows, pages and time per band, and the greenHigh
round time each starting level would give. The results print when done and show in `/snipe report`.

Random suffixes (0.2.18): a gear row's version is the suffix in its name ("of the Eagle"). When the
item's own name isn't loaded, the name's last "of ..." part is used, but only for a version already
known (this scan or saved history); other such rows are left out rather than pooled. `/snipe status`
also counts the bonus IDs in links per version, to show whether one suffix name ever covers several.
A browse row's unnamed suffix is asked of the AH once per 10 minutes; its answer, which comes later,
is now read when it arrives.

`/snipe census` (after a gear round) counts that round's rows by quality and, for greens, by required
level, with each group's pages, time and median disenchant value, and how one item's versions differ.

`/snipe status` shows the last scan's timings (server answer, reading, evaluating), the search round trip
and how long the last purchase took to be answered.

## Settings (`/snipe set name value`)

| name | default | meaning |
|---|---|---|
| maxPct | 0.70 | buy at most at this share of market value |
| minProfit | 50000 | copper per market resale (5g) after the 5% cut and the expected lost deposit (maxPct already means at least ~35% return) |
| vendorMinProfit | 1000 | copper per vendor flip (10s) |
| deMinProfit | 2000 | copper per disenchant deal (20s) |
| maxSpend | 5000000 | copper per purchase (500g) |
| maxUnits | 20 | commodity units per deal |
| maxCopies | 3 | copies of one gear item per session |
| minDays / staleDays | 3 / 2 | days of data needed; the newest data must be at most this old |
| maxSellerShare | 0.8 | skip items where one seller holds more of the cheap listings |
| depositRate / relists | 0.6 / 1 | lost deposit = sell price × rate (the 24 h deposit, measured) × the share of `postDuration` (2 h 1/12, 8 h 1/3, 24 h 1) × expected failed relists |
| recheckAge | 8 | seconds a deal's auctions are trusted |
| dealHold | 8 | seconds other searches wait after a new deal is found, so your press finds the AH free (0: off) |
| quoteTolerance | 0.05 | how far a commodity quote may rise above what was seen |
| testCap | 50000 | the buy test never spends more (5g) |
| sound | 1 | 0 turns the alert sound off |
| minSales / sellDays | 1 / 3 | market deals only for items selling this many a day; buy at most what sells in this many days |
| resaleNeedsSales | 1 | a resale deal needs 5 units of its own version seen sold in 14 days (0.2.68); 0: listings and sale speed alone, as before |
| disenchant / dePct | 1 / 0.85 | value gear by disenchanting (needs SkillRoute); buy at most at this share of that value |
| deSellDays | 2 | buy for disenchanting at most what the main material's AH sales take in this many days, less what recent disenchant buys will yield (no cap while the material's sale speed is unknown); a disenchant deal shows "room/full" |
| onePress | 1 | a commodity is confirmed as soon as its quote arrives, if it passes the same checks; 0: press again to confirm |
| deMinScans | 8 | full-scan prices a material needs (today and yesterday) before its early price is used |
| browseFilters | 1 | browse rounds use the AH's quality and category filters (0: browse everything) |
| vendorEvery | 5 | every 5th goods round browses greys and whites instead, for vendor flips only (0: never; full scans still check them) |
| keyNames | 1 | ask the AH for the names of unnamed browse suffixes (each key at most every 10 min); 0: learn them only from deal checks |
| lowEvery | 5 | every 5th big gear round browses greens below 41 (0: never) |
| midEvery | 3 | every 3rd big gear round browses greens from 41 up to the greenHigh level, when that is above 41 (0: never) |
| greenLevel | 0 | greenHigh rounds start at this required level (41, 46, 51 or 56 to fix it higher); 0 tunes it to ~10 s rounds, never above 41 |
| vendorGreys | 1 | vendor rounds browse greys and whites; 0: whites only (greys left to the full scan) |
| greenLowFrom | 21 | greenLow rounds start at this required level (greens below it are left to the full scan; 1: all) |

## How it values items

- For each scan, a price from the cheapest 15–30% of units, with outliers dropped.
- The median of each day's scans, then a recency-weighted median over 14 days (half weight every 4 days).
- Deals are judged only against saved history, never against the listings of the same scan, so a
  wall of 9,999g listings left after a sell-out cannot make a normal price look cheap.
- Skipped when data covers too few days, is stale, or one seller makes up the market.
- **Resale ceiling** (0.2.23): a resale is worth at most the cheapest listing of the same item (and
  suffix) left after the ones the deal buys, because that is what a relist has to undercut. A cheap
  listing in front of a wall at the same price (a market that has come down) is not a deal; a lone
  cheap listing with the next at the usual price is, valued at that next price ("mkt" shows it).
  The full scan applies the same check before it spends a deal search on an item.

- **Random suffixes** (0.2.11): weapons and armour with a random suffix are priced per item and
  suffix ("of the Eagle" and "of the Monkey" separately). Forever's links carry no suffix number
  (it is a bonus ID), so the suffix is read from the link's name. Gear rows that come without a
  link (item not loaded) are read again after the game loads them; rows that still have none are
  left out for items listed in several versions, so suffixes never mix. Browse keys number
  suffixes their own way: each number is named from a deal check's links (kept between sessions).
  A browse row whose suffix has no name yet is judged against the item's cheapest priced version
  (cheap against that is cheap for any suffix); the deal check then judges the real auction. Disenchant
  value stays per item: an item's versions share one item level. `/snipe status` shows how many
  versions the last full scan priced separately, and whether browse keys and links agree on the suffix.
- Disenchant deals need SkillRoute; the window says so when it isn't loaded.

## In-game checklist (do these in order)

1. **Buy test first.** At the AH, find a cheap commodity (e.g. a cloth or herb under 5g) and an item
   that isn't a commodity (a cheap green). For each: `/snipe test` + shift-click the item, then press your Buy next key
   (twice for the commodity). Expect: chat says "bought for …", and the item is in your mail or bags.
   - If you see **"the game blocked PlaceBid / StartCommoditiesPurchase…"**, Forever refuses addon
     purchases: tell me. The fallback is a guided flow that fills the default AH tabs.
2. Press **Start**. Within about 15 minutes `/snipe status` should show a full scan with a few hundred
   thousand auctions. Write down the answer, read and evaluate times.
3. `/snipe status` after a few deal checks: searches answered, none (or few) timed out.
4. While a scan's answer is awaited, search for something yourself in the AH: the sniper pauses for
   10 s and your search works normally.
5. Deposit: measured as 60% of vendor price for 24 h (Silken Thread: 125c vendor, 75c per unit).
   Shorter posts follow `postDuration` (2 h 1/12, 8 h 1/3 of it); leave depositRate at 0.6.
6. Sound: turn on *Sound in Background* (System → Sound) if you alt-tab while waiting.
7. After `/reload`, `/snipe status` keeps the full-scan cooldown (no early scan).

## Tests

`lua5.1 tests/run.lua` runs the pricing maths checks and a simulated client: full scan,
checking deals (gear needs a browse by name first), Buy next for gear and commodities, the quote
check, the cooldown, the test cap, and "no purchase outside a key press".

## Phase 2

- **Browse rounds** between full scans: the whole item list (each item's lowest price), page by
  page, every few seconds while you're at the AH and it's running. A cheap row is only a candidate:
  its real auctions are checked before it's offered. Rounds wait while a full scan's answer is awaited,
  while a purchase is in progress, and for 10 s after your own search. While a round runs, its pages
  can show up in the default Browse list.
- **Filtered rounds** (0.2.11): goods and big gear rounds take turns, 0.25 s apart, with a **rare**
  round (weapons and armour, Rare and above, ~1 s) before each of them (0.2.19): rare, goods, rare, big,
  rare, goods ...
  - **goods**: trade goods and recipes, every quality (cloth, herbs and ore are white);
    every `vendorEvery`-th one is a **vendor** round instead: greys and whites, vendor flips only.
  - the big gear round is **greenHigh** (Uncommon weapons
    and armour from a required level up to 60: disenchant value rises steeply with level).
    greenHigh's starting level moves 5 levels at a time to keep the round near 10 s, and the tuner never
    takes it above 41; `greenLevel` can fix it higher.
  - every `midEvery`-th big round is **greenMid** (when greenHigh starts above 41): greens from 41 up to
    greenHigh's start.
  - every `lowEvery`-th big round is **greenLow**: the greens below 41. greenMid and greenLow each take a
    greenHigh round's place (with 3 and 5: of 15 big rounds, 7 greenHigh, 5 greenMid, 3 greenLow).
  Each deal is still valued by the item itself (its own disenchant result), not by its level range.
  Every full scan still checks all items, greys and whites included. If a round sees more than 5%
  of its rows outside its categories, the server is ignoring the filter: rounds then browse
  everything, and `/snipe status` says so. Only buyouts are used: a browse row's price may be a bid,
  so the item's real auctions are always opened before it is offered.
- **Sale speed:** units sold per day, from the cheap units that disappeared between two full scans
  at most 2 hours apart (needs at least 6 hours of such pairs in the last 7 days; 0.2.26, it was an hour,
  which made 2 sales of a slow item look like 50 a day). Market deals are
  only offered for items selling at least `minSales` a day (1), and buy at most what sells in
  `sellDays` days (3). The queue shows it as "x/day".
- **Disenchant value** (needs SkillRoute 0.38.11 or later, with `SkillRouteAPI`): weapons and
  armour are also valued at the chance-weighted value of their disenchant results, materials priced
  by our market data (else SkillRoute's fresh AH price), after the 5% cut. Items the game won't
  disenchant are skipped (SkillRoute's item-flag list and its tooltip check). Bought at most at
  `dePct` (85%) of that value. `/snipe set disenchant 0` turns it off.

## Phase 2 in-game checklist

1. Install SkillRoute with the `SkillRouteAPI` patch. `/snipe status` should say
   "disenchant values: on (SkillRoute)".
2. Press Start. Between full scans the window shows "browsing", then "browse Ns". Expect a round
   of about 7,000 items in roughly 10 s (`/snipe status`: "last browse round: … items in …s").
3. Search for something yourself while it runs: your results must be yours (the sniper pauses).
4. After two full scans within 2 hours, deals show "x/day" once an item has 6 hours of sales data.
5. **Filter test** (0.2.6): at the AH, `/snipe filtertest`. It sends two browse queries and reads the
   first page of each (cheapest first, so greys and whites would show at once):
   - Uncommon and above only: expect "0 outside the filter … honoured". It waits up to 10 s for item
     qualities to load before judging.
   - Weapons and armour only: expect the same.
   Then press Start and compare `/snipe status`: "last gear round" and "last goods round" should
   each take far fewer pages than the old 58-page round.

## Phase 3: the ledger (0.2.40)

Every purchase is written down (item, its version and name with suffix, units, cost, deal type).
Open your mailbox and the ledger reads the auction mails:
- **Sales**: each "Auction successful" invoice's bid less the AH cut is the sale's net. It is
  matched to the oldest unsold purchases of that item name; their cost gives the profit. Sales of
  things the sniper didn't buy are counted apart.
- **Expiries**: "Auction expired" mails, under the version that came back.
- A mail is counted once, however often the mailbox is opened (matched by what it says and its send
  time); two equal sales are two sales. A sale whose invoice the game hasn't loaded yet is counted on
  a later reading.
- **Sell-through**: per version, sold and expired units give (sold + 1) / (sold + expired + 2), used
  from 3 units on. It scales that version's sale speed, so items you can't sell get smaller caps
  and, under `minSales`, no market deals. `/snipe price` shows it.
- **Ledger window (0.2.50)**: the **Ledger** button in the sniper window (or `/snipe ledger`) opens
  it, docked under the sniper window: it moves, opens and closes with it, and stays open next time
  if you left it open. The top line: profit (and the last 7 days), spent, sold and sales net; the
  second: unsold stock at cost, disenchanted items, sales of items the sniper didn't buy. Then one
  row per item: bought, sold, expired, unsold (or "DE n" once disenchanted), spent, sales net,
  profit (only on units the sniper bought) and sell-through. Click a column title to sort by it,
  again to reverse; the mouse wheel or the scroll bar scrolls; hover a row for its tooltip and details; click it to
  search the AH; shift-click to link it. It reads the ledger only when something changes (a buy,
  the mailbox, a disenchant): about 8 ms for 4500 records.
- `/snipe ledger chat` prints the ledger as text (also in `/snipe report`): totals, the last 7 days (bought, spent, sold, net,
  profit), best items and losses, stock not sold by mail yet (at cost, by deal type) and sell-through.
  Records are kept 60 days. Disenchant and vendor buys stay in "not sold by mail yet": their outcome
  doesn't come by mail. Deposits of auctions posted with Post next count against the profit when they expire or are
  cancelled (0.2.53); a sale returns its deposit.

One reading of a full inbox (50 mails) takes about 0.1 ms.

### Disenchant next (0.2.44)

Bind a key under Key Bindings, AddOns, "Disenchant next (bought gear)", or click the
"Disenchant: <item>" button that takes Post next's place in the ledger window while there is
something to disenchant (0.2.67: it no longer floats on its own).
One press disenchants one item: the sniper's unsold gear buys still in your bags whose disenchant
value beats reselling (the market value after the 5% cut and a lost relist deposit; no trusted
market value counts as no resale), the most valuable first. It needs the Disenchant spell and
SkillRoute's disenchant values.
- The button is a secure macro button ("/cast Disenchant", then "/use bag slot"). Its macro is only
  changed out of combat (in combat it waits until combat ends), and picked again just before each
  press, so it never points at an item that moved.
- A disenchant that follows the press within 10 s takes the item out of the ledger's stock, with its
  disenchant value then. Its materials' sales count on its own ledger row (0.2.76).
- An item whose disenchant failed twice (skill too low, for instance) is skipped.
- The window shows "disenchant next: item (value vs resale)".
- Finding the next item takes about 0.02 ms over 80 bag slots; it runs when your bags change.

Gear deals are named with their random suffix (0.2.54): "Ward Bracers of the Bear" in the window,
the alert, chat, the status line and missed deals, as the game's "You won" message and the mail
name it, so those confirm a purchase whose press got no answer (before, only the base name was
used and they never matched suffixed gear).

### Post next and Cancel next (0.2.53)

Bind keys under Key Bindings, AddOns ("Post next (sniper buys)", "Cancel next (undercut posts)"),
or use the two buttons at the bottom of the ledger window, which also show what a press would do.
One press is one post or one cancel; nothing is posted or cancelled without a press.

- **Post next** offers the sniper's unsold resale buys in your bags, the oldest buy first. It skips
  items Disenchant next would take, vendor buys, soulbound items, and units already on the AH.
  - Price: 1 silver under the cheapest other seller of that exact version. If the cheapest listing
    is your own, it matches it. With nothing else listed, it uses the market value.
  - Floor: never under what the item cost (or its vendor price, if that's higher) plus the
    deposit, after the 5% cut. Under the floor, the item is held for 5 minutes and the next one
    comes up ("held: the cheapest is X, under your floor Y"; with nothing listed, "nothing listed;
    market value X, under your floor Y").
  - Duration: `postDuration` (1 = 2 h, the default since 0.2.106; 2 = 8 h, 3 = 24 h). The deposit comes from the game.
    Commodities post the whole stack at the unit price.
  - The price must be checked in the last 30 s. While the AH is open, the item on offer is
    re-checked every 25 s in the background (one search), so one press is enough. If the game asks
    to confirm a price, the next press confirms it.
- **Cancel next** watches your auctions that Post next posted. Each is checked for undercuts every
  5 minutes when the search queue is idle; the one on offer every 25 s.
  - It offers a cancel only when the repost (1 silver under the new cheapest) still makes
    `cancelMinProfit` (20s) after what the units cost, the deposit this auction loses, and the
    new deposit, and the auction has 30 minutes or more left.
  - The cancelled item comes back by mail. Take it out and Post next offers it again.
  - Post next looks in bags 0–4 and the reagent bag, where the game puts crafting reagents (0.2.57).
- Buy, Post and Cancel wait for each other's answer from the game, so only one is out at a time.
- Ledger: each post is recorded with its deposit. An expiry mail or a cancel counts the deposit as
  lost against that item's profit (shown in the ledger window); a sale returns it. `/snipe report`
  shows posts live, sold, expired and cancelled, and the deposits lost.
- Picking the next post over 80 bag slots and 50 unsold buys: about 0.05 ms.

### False resale deals (0.2.56)

A low listing is only a resale deal if the item really sells near the price it's valued at. Three
checks guard this:

- **Sold price.** Between two full scans at most 2 h apart, the units gone from each cheap price
  level show what buyers actually paid. Each item keeps a 14-day median of those prices, with recent
  days weighing more. Once 5 or more units have been seen sold, a resale is valued at the lower of
  that price and the listed value (from 0.2.68; before, only when under 85% of the listed value).
  - Example: an item listed at 5g whose units go at 2g is worth 2g, so a 2g listing is no deal.
  - The count errs low: a new listing at the same price hides a sale. It never errs on the price.
- **Sitting listing.** A cheapest listing seen unsold for 3x the item's time between sales (4 h
  to `sittingHours`, 12 h; see 0.2.66) is no resale deal.
  - Gear: each auction is noted when a deal check first sees it.
  - Commodities: the scan notes when the cheapest price level last changed (same price, same units).
  - A sitting gear listing still caps the copies above it, because a relist must undercut it. It can
    still be a disenchant or vendor deal.
  - Misses list class: "cheapest listed unsold for hours".
- **Evidence.** A market deal's tooltip shows its sale speed, what units were seen selling for, and
  how long its cheapest listing has been seen. `/snipe price` shows both the sold price and the
  sitting time.
- Saved data: up to 6 cheap price levels per item from the last scan, and auction first-seen times
  for 3 days.
- Scan cost: about 0.01 ms more per item (evaluate 272 → 305 ms on a 250k-row test house).

### Presses and the AH's pacing (0.2.59)

The game answers one AH request at a time. Previously, a press sent while one of the sniper's own
searches was out could be dropped, and after 2 s the addon said "not bought: still listed: press
again". Now:

- A Buy, Post next or Cancel next press sends nothing while the AH is still answering a search. It
  says "the auction house is answering a search: press again in a moment" and holds other searches
  for 3 s, so the next press goes through.
- While the pointer is on a Buy button, only that deal's own re-check is sent. On Post next or
  Cancel next, only their price checks are sent. Other searches wait (up to 10 s) until the pointer
  leaves.
- If the game drops a message while no search of ours is out, that was the press: it says so at once
  ("the game dropped the press"), not after 2 s. If the press went through after all, the purchase
  is still counted.
  - A commodity confirm is left to its own answer, because pressing again there could buy twice.

### Reposts, versions and the deal list (0.2.60)

- **Sales by seller.** A full scan keeps its cheap listings with their sellers, and each seller's
  total units of the item. At the next scan, a unit counts as sold only as far as its seller's total
  fell. So a seller who cancels and reposts (at any price) no longer looks like sales. This makes
  sale speed ("Sells") and the seen-sold price honest about undercutting reposters. Snapshots
  saved before 0.2.60 have no sellers, so the first scan pair after updating counts no sales.
- **Versions priced alike.** A random-suffix version listed within 10% of the cheapest listing of
  3 or more of its item's other versions (from the last full scan) is priced like the item as a
  whole. Its own higher listings are no proof it sells for more. It is a resale deal only if 5 or
  more units of that version were seen sold, and it is valued at what they sold for (never above
  its listings).
  - Example: every Quicksilver Pendant version at about 1g 80s, Tigers listed at 4g+ but never
    seen selling there: no deal. A Bandit belt dumped at 16s 50c with 5 others, whose Bandits sell
    at about 76s: a deal, valued at 76s.
  - The tooltip says so ("3 other versions listed at X-Y: valued at its own sales"), and so does
    `/snipe price`. Misses list class: "priced like its other versions".
- **List order.** Disenchant deals first, then vendor, then resale. Resales with 5 or more units of
  their own seen sold come before those without, then by profit. The Buy next key buys the first.
- **More than 8 deals.** The mouse wheel over the list scrolls it; the Item title shows which are
  shown ("1-8 of 13: scroll for more").

### Blocked by the game (0.2.61)

If the game blocks one of its own UI functions and blames this addon (taint), the addon says so
once per function, with how to find the cause. Earlier versions wrongly said buying by key press
doesn't work, and repeated it each time. `/snipe report` lists the blocked calls of the session.
To trace one: `/console taintLog 1`, play until it happens again, `/reload`, and send
`Logs/taint.log`. From 0.2.65 the addon turns taint logging off at every login and `/reload`
(it slows the game), so turn it on again in each session you want logged.

### Cancels and your own AH use (0.2.62)

- The game sometimes doesn't send its "auction cancelled" message. The addon used to keep that
  auction as live, so Post next left the returned item alone. Now the next list of your auctions
  settles it. A cancel you sent whose auction is gone from the list went through. Post next
  ignores any post that isn't on the AH anymore, so the item is offered again once it's back in
  your bags.
- The "Auction cancelled" mail is read too. A cancel the addon already counted takes its mail
  (within 10 minutes). Otherwise the mail ends the oldest live post of that item sent before it,
  so a cancel made in the game's own window is counted. A later repost is left alone.
- While your pointer is on the game's AH window, the addon sends no searches and starts no full
  scan. The game answers one request at a time, so your own search, post or buy there no longer
  gets "You're doing that too fast" because of the addon's searches.

### Flips, and disenchanting into Post next (0.2.63)

- **Flips.** When cheap units of an item disappear between two full scans and a seller who had
  none of that item before lists it at a higher price, those units count as flips: another
  reseller bought them. Flips are kept apart from sales, so the sale speed and the sold price
  reflect end buyers. An item with at least 2 flips in 7 days, and more flips than sales, is held
  back as a resale deal (shown as "mostly bought by resellers" among the misses). A deal's details
  show its flips, and when its listing is likely another reseller's relist ("likely another
  reseller's: one went at 5g, a new seller listed this 10m ago", for a day). `/snipe price` shows
  the flips and the last relist. The scan keeps the sellers of the last look in memory only, so
  the first scan after a login or reload counts every unit gone as sold, as before. A flipper who
  relists after the next scan isn't caught. Both errors count a flip as a sale, as before 0.2.63.
- **Disenchanted materials go into the ledger.** The materials looted within a minute of a
  Disenchant next cast (only ones that item can give) are recorded at the disenchanted item's
  cost, split by their value. Post next offers them from your bags (reagent bag included), and
  their sales are matched to that cost. They count as stock, not as more spending.
- **Disenchant takes Post next's place.** While the ledger window is open and something waits to
  be disenchanted, the Disenchant button covers Post next and its text, above the windows. Once
  it's disenchanted the button goes and Post next, now offering the materials, shows again. With
  the ledger closed there is no button (from 0.2.67; it used to float), but the key binding still
  works. It can't move, show or hide during combat; it does when combat ends.

### Vendor price of the exact listing (0.2.64)

On Forever an item's link carries bonus IDs (random suffix, item level), so one base item can
sell to a vendor for different prices. The addon took the vendor price from the base item, so a
2g green whose own version sells to a vendor for 55s could look like a vendor flip. A listing's
vendor value is now its own link's sell price, the same as its tooltip. A listing whose item data
hasn't loaded yet has no vendor value until it loads, so the addon never guesses. The base price
is used only for a listing with no link.

### Taint logging off at login (0.2.65)

Taint logging (`/console taintLog 1`) slows the game and fills `Logs/taint.log`. The addon turns
it off at every login and `/reload`, and says so in chat when it was on. A `/reload` ends a
session's log, so a log covers one session: turn logging on, reproduce the problem, then `/reload`.

### Adaptive sitting time, 2-day sale speed, expired posts (0.2.66)

When signals disagree the addon now leans toward not buying: a dud costs gold, a missed deal
doesn't.

- **Sitting time follows sale speed.** A cheapest listing is "sitting" once it has gone unsold for
  3x the item's expected time between sales (24 h / sales per day), between 4 h and
  `sittingHours` (12 h, the upper limit). An item selling 18 a day sits after 4 h; one selling
  6 a day after 12 h. The faster of the 2-day and 7-day speeds sets this, so a burst of sales
  flags a stuck listing sooner.
- **Buying goes by the slower of 2-day and 7-day sale speed.** An item that stops selling drops
  out of deals in 1-2 days instead of 7; a quiet day only skips a deal. The Sells column, the
  price report and pricing keep the 7-day figure. The 2-day figure needs 6 h of watching in those
  2 days; until then the 7-day one is used. The evidence line and `/snipe price` show both, and
  the deal-miss report says "slower in the last 2 days".
- **Your post expired unsold.** Once one of your own posts of an item expires unsold, that item
  gets no resale deals until one of your posts of it sells or it has 3 results. Results older
  than 60 days drop out of the ledger, so the hold also ends then.

### Disenchant only in Post next's place (0.2.67)

The floating Disenchant button is gone. Disenchanting is one spot in the ledger window: while
something waits to be disenchanted, the Disenchant button covers Post next and its text; once it's
done, Post next shows again. With the ledger window closed nothing shows, and the "Disenchant next
(bought gear)" key binding still disenchants. During combat the button can't show, hide or move,
so a ledger window closed in combat leaves it in place until combat ends. Its old saved spot is
dropped from saved data.

### Resale needs its own sales; stale listings hold a version (0.2.68)

Resale deals that sat on the list for dozens of rounds had a market value from their listings
alone. The rules now ask for evidence of sales.

- **Sales gate.** A resale deal needs 5 or more units of its own version (its suffix) seen sold in
  14 days. Without them there's no resale deal; disenchant and vendor values apply as before.
  `/snipe set resaleNeedsSales 0` turns the gate off to compare. Misses list class: "too few of
  its own sales seen". `/snipe gate` counts this realm's versions with a resale value from their
  listings, how many of them pass the gate, and how many are held (next point).
- **Valued at what it sells for.** With 5 or more units seen sold, a resale is worth the lower of
  the sold price and the listed value.
- **A sitting listing holds its version.** When a version's cheapest listing has sat unsold for
  its sitting time (3x its time between sales, 4-12 h, as in 0.2.66), that version gets no resale
  deals until a unit is seen selling under that price, or 14 days pass. A newer, cheaper listing
  of it is no deal meanwhile. Misses list class: "held: its listing sat unsold"; `/snipe price`
  says which price. A sale only lifts the hold when nothing in that scan pair was listed again
  by its seller (the cheap unit might have been the relisted one).
- **Units that weren't sold.**
  - Time left: the full scan now reads each auction's time left (when the client offers it).
    Units gone that had Short time left (under 30 minutes) at the last look likely expired, so
    they don't count as sold.
  - Reposts a scan later: a seller who cancelled and reposted within one scan already netted out.
    Now a pair's sales are held until the next look; units their seller has listed again by then
    are not counted. A seller restocking counts as a relist too, so this errs toward fewer sales.
    Sales are counted one scan later than before (about 15 minutes).
  - A cancel without a relist still looks like a sale; nothing in the scan tells them apart.
  - `/snipe status` shows, for gear versions in the last full scan: units counted as sold,
    units not counted (too little time left, listed again), and how many versions' counts changed.
- **Seen column.** Each resale row shows its evidence: units of its version seen sold, how long
  its listing has been seen unbought, and the sales expected in that time ("9 sold · 3h, ~2
  due"), amber once one was due. The tooltip says the same in words. Both windows are 720 wide
  to fit it.
- **Post next** prices a post by its listings' value when nothing is listed, even while buying
  holds apply (an expired post, a held version, too few sales). Before, an item whose own post
  had expired couldn't be priced when nothing else was listed.

### Deal sounds (0.2.69)

A bell button sits left of the sniper window's X. It opens a small "Deal sounds" window with
Disenchant, Vendor and Resale, each with a dropdown of sounds (raid warning, ready check, alarm
clock, coins, quest complete, level up, auction house, whisper, party invite, map ping, or None).
A new deal plays the sound picked for its type; picking one plays it once so you hear it. A test
deal uses Resale's sound. Every type starts on the raid warning, the one sound before.

- The choices and the window's spot are saved, so they survive a `/reload`.
- The window closes with its X, the bell again, Escape, the sniper window closing, or the AH
  closing.
- `/snipe set sound 0` still turns every alert sound off.
- Without a bell icon in the client, the button shows the speaker icon instead.

### A press never lands on a search (0.2.70)

The game answers one AH request at a time, and there is no way to stop a search it is already
answering. A purchase sent meanwhile can be held or dropped, so a press sends nothing then. The
miss came from the moment a deal is found: the next search went out at once, and your press,
a second or two later, landed on it.

- A new deal now holds other searches for `dealHold` seconds (8, the same as `recheckAge`, how
  long a deal is trusted without a re-check). Your press finds the AH free. Meanwhile only that
  deal's own re-check, Post and Cancel next's checks (your presses) and press probes go. The hold
  ends early when the deal is bought or gone, and leaving a Buy button does not end it. Searching
  pauses at most `dealHold` seconds per new deal; `/snipe set dealHold 0` turns it off.
- A press that still finds the AH busy says about how long the search has left (from the average
  answer time so far), then says "the auction house is free: press now to buy ..." the moment
  it is. Nothing is said if the deal went meanwhile.
- The Deal sounds window has a play button beside each type's dropdown: it plays that type's
  sound without changing it.

### The game's AH window left alone while you use it (0.2.71)

Clicking a row in the game's own AH window after a search could raise a Blizzard error
(`AuctionHouseFrame.lua:686: attempt to index local 'itemKeyInfo'`). The game's click reads its
item-key cache and fails when that item's info is missing. The sniper works the same cache hard
(item-key lookups on browse rows, and the full scan's read of every row), so while you use the
game's window (the pointer on it, or within 10 s of your own search, post or cancel):

- browse rounds read quality from the item cache only, and ask the AH for no key names (they are
  asked in a later round); outside those times the item cache is read first too, so the AH's key
  cache is asked far less;
- a full scan that came in waits to be read until you are done (nothing is lost: the answer stays
  until the next scan).

If the error shows again, press Search in the game's window once more: the rows reload their info.

### Your own search results stay on the game's AH window (0.2.72)

The 0.2.71 error's locals showed the click was on the player's own result (Lil Timmy's
Peashooter, item 13136, level 21). Later screens showed the game's window listing the sniper's
round rows (Bandanas, Wrath gear, materials). The cause: a browse of ours (a round, its next page,
a name lookup) replaces the game's browse results, the list the player is looking at. The row
still drawn on screen then points at results that are gone, and the game's click errors.

- After your own search in the game's window, browses of ours wait while your results are on show
  and you used the window (pointer on it, or a search, post or cancel) in the last 10 s
  (`BROWSE_KEEP`; 30 s in 0.2.117, 60 s before). Leave it alone for 10 s, or close the AH, and the rounds go on.
- Deal checks (item searches) do not touch that list: they keep going, so deals are still checked
  and bought while you browse.
- 0.2.71's pauses stay (they cost nothing outside your own use of the window).

### Memory (0.2.73)

The memory list showed 352 MB, against a 30.7 MB saved file (about 512,000 tables loaded).

- **Browse pages read only their new rows.** A round's later pages now use the rows the game
  sends with `AUCTION_HOUSE_BROWSE_RESULTS_ADDED`. Before, every page copied the whole list again,
  a new table per row and per item key. The whole list is still copied for the first page, or when
  the event comes without its rows. `/snipe mem` says which happened.
- **Past days are compact.** A day two or more days old keeps only what the market value reads:
  median scan price, median seller share, scans, units sold, seconds watched, flips, and the
  sold-price pairs. These go into one flat number list per item instead of a table per day with
  four lists. Today and yesterday stay whole, because the early price uses their scan prices. The
  market value is exactly the same either way (tested on 300 random histories).
- **The saved file holds one string per item** for those days, written at logout. An item's
  string is read only when its value is first needed. A day closes into the string as text, so
  logging in reads nothing extra. Unchanged lists are written back as the same string.
- **The census keeps less.** Browse rounds keep a census only for gear rounds (the others' was
  thrown away), and one table less per item when it has a single level and suffix.
- **Already in place:** days older than 14 are dropped after each full scan, and last-scan
  snapshots hold only items in the latest full scan. Suffix names stay: dropping them would send
  the AH name lookups again.
- `/snipe mem` shows Lua memory before and after a full collect and Forever Sniper's own share.
  The game measures every addon for that, so it runs only on this command. It also counts this
  realm's items, whole and closed days, items not read yet, snapshots, suffix names, and how
  browse pages were read.

Measured outside the game (30,000 items with 10 days each):
- the price history took 242 MB as before, 103 MB as lists, and 63 MB with strings not yet read;
- the saved text for closed days was 11.4 MB;
- the market value for all items took 1.07 s, against 1.90 s as before;
- closing a day as text took 0.87 s for all 30,000 at once (a scan spreads it across its frames);
- writing the strings at logout took 1.2 s the first time, and 0.04 s when nothing changed.

### The sell bar's texts in full (0.2.74)

- Cancel next's text now runs to the window's right edge, and its idle wording is shorter
  ("nothing to cancel (1 post watched)").
- The pointer on Post next, Cancel next or their texts shows the whole text in a tooltip, so a
  long one cut off on the bar can still be read.
- `/snipe mem` says what its whole days are: today, yesterday, and older days that no full scan
  has closed yet (they close at the next full scan).

### The sell bar split in halves (0.2.75)

Cancel next now starts at the middle of the bar, so Post next's text has about 255 px (it had
196) and Cancel next's about the same. A long text wraps onto a second line. Anything longer
still is in the tooltip (0.2.74).

### Clearer disenchanting, vendor sales, gold in the mail, a scroll bar (0.2.76)

Profit now counts everything the sniper's buys earn:

- **Disenchanted gear**: its row shows "DE'd 1" under Unsold, and in purple what its materials
  sold for and their profit. A material's row shows how many came from disenchanting ("+3 DE"
  under Bought) and, in purple, the cost they carry from the items under Spent. A material's
  profit is counted once, on the disenchanted item's row (its tooltip says so), so the Profit
  column adds up to the total. A material the sniper also bought keeps that part's profit on its
  own row; a material's lost deposits stay on its row.
- A third summary line: "Disenchanted 11 for 21g 76s: 12 materials, 9 sold for 24g 12s net,
  profit +1g 45s; 3 unsold (6g at cost)". The old "about X" estimate is in the gear's tooltip.
- **Vendor sales**: an item the ledger holds, right-clicked at a merchant, counts as a sale at its
  vendor price once the money arrives (exactly that amount, within 5 s), so a sale that didn't go
  through isn't counted. A buyback takes it back. Vendor sales don't count toward the AH
  sell-through. The summary shows "to vendors N (gold)".
- **Gold in the mail**: when the game says "A buyer has been found for your auction of X", that
  post counts as sold at its price less the 5% AH cut, before the mail is read (yellow in the
  window, "sold, gold in the mail" in the summary). Reading the mail replaces the estimate with the
  invoice, counted once. Only posts that sell whole: gear, or a single unit (a commodity post can
  sell in parts, so its mail counts it). Sales whose mail you've already read always counted,
  gold collected or not.
- Each row's tooltip says where its numbers come from. `/snipe ledger chat` adds the window's
  Profit, vendor sales, gold in the mail and the disenchanting line.
- **Scroll bar**: at the right of the ledger rows when there are more items than rows: arrows,
  a knob to drag, the track to click. The mouse wheel still scrolls.

### Items no merchant buys: no vendor deals (0.2.77)

Some items have a sell price in their item data but no merchant buys them (Blinding Powder: 25s
listed, unsellable). The game's item data doesn't say so, so vendor deals were offered for them.

- **Learned from your bags**: an item whose bag slot says it has no sell value is noted for good
  ("X can't be sold to a vendor: no more vendor deals for it; Post next offers yours"). No vendor
  deal for it from then on, and no vendor sale is counted for it.
- **Caught before buying**: an item whose AH value (the days' median) stays under its vendor
  price over 4 scans or more is treated the same: sellers would vendor it if they could. A real
  vendor flip is one cheap listing, gone within a scan or two, so it still shows.
- **Post next offers what you already bought**: vendor-deal buys of such an item go to Post next,
  floored at their cost (not the vendor price no merchant pays). The AH deposit is still the
  game's own, worked out from the item's listed sell price, so a deposit can still keep a cheap
  post under its floor.

### The game's tooltip says what a merchant buys (0.2.78)

Forever's own item tooltip leaves the sell price out for items no merchant buys (a "no vendor
value" flag on about 300 items, Blinding Powder among them), though GetItemInfo still gives them
one. Before a vendor deal, the sniper reads that tooltip data (C_TooltipInfo) for the item, once
an item per session: no sell price line, no vendor deal (its resale is still judged). No item
list is built in; it asks the game.

- It trusts a missing line only after it has seen a sell price line on some item, so a client
  whose tooltip data never carries one can't turn every vendor deal off. An item not loaded yet,
  or a tooltip not filled in yet, is asked again later.
- `/snipe price <item>` shows "vendor 25s 00c (no merchant buys it)", or "(game tooltip: not
  known)" when it can't tell yet. Check it on Blinding Powder and on a normal item.
- The bags (0.2.77) and AH prices held under the vendor price stay as further checks.

### A tooltip of a name alone is whole (0.2.79)

Blinding Powder's tooltip can be its name and nothing more; 0.2.78 took a one-line tooltip for one
not filled in yet and never decided ("game tooltip: not known"). Once the item is loaded (its
name known) its tooltip is whole, so one line is enough. When it still can't tell, `/snipe price`
adds what the game's tooltip data holds (its lines' types and texts) and whether a sell price
line has been seen on some item.

### The client's no-vendor-value items, built in (0.2.80)

Forever's item data marks 57 items with a "no vendor value" flag (ItemSparse Flags[1] & 0x1000)
while still giving them a sell price, which GetItemInfo reports (Blinding Powder: 1s 25c, checked
in game). They are every enchanting material (all dusts, essences and shards, Nexus Crystal),
Blinding Powder, Instant Toxin, the Bloated fish, the Bloodsail gear, Creeping Anguish/Pain/
Torment, Elementium Bar and a few legendaries.

- `NoVendor.lua` lists their ids, generated from the client's own data (not another addon's):
  `tools/novendor_lua.py` turns the list the local `novendor.py` writes after a patch into it.
- Their vendor price is 0 for everything that asks what a merchant pays: vendor deals, Post
  next's floor, vendor sales in the ledger. `/snipe price` says "(no merchant buys it)". No item
  load is needed, so it works for items you have never held.
- The AH deposit still uses their listed sell price: checked in game in 0.2.82 (Vision Dust,
  sell price 1c: 20 for 24 h cost 12c).
- Material values for disenchanting come only from AH prices: no vendor value or floor anywhere.
- The tooltip, bag and AH-price checks (0.2.77-0.2.79) stay, for items a later build adds.

### Vendor sales read from events, no hooks (0.2.81)

The ledger used to see a vendor sale by hooking the game's "use a bag item" and "buy back"
functions. A hook on a Blizzard function taints the game code that runs after it, and the
gamepad UI's sell (X Sell) then calls a protected function from there and is blocked:
`ADDON_ACTION_FORBIDDEN ... SetPreferredGamepadInteractTarget()`. Those hooks are gone.

- A sale is now read from two events: the item going onto the merchant's buyback list
  (MERCHANT_UPDATE) and your money rising by exactly its price (PLAYER_MONEY), in either order,
  within 5 seconds. Only an item the ledger holds in stock counts.
- A buyback is the reverse: the entry coming off the list and your money falling by that price.
  It undoes the latest vendor sale of that item at that price and returns the stock.
- The list is compared as a whole, so a full list (12) pushing its oldest entry off is not read
  as a buyback. Money spent elsewhere, or an item taken off with no money out, changes nothing.
- The item's name comes from the list's link, so a suffix ("of the Bear") is kept.
- The AH's own hooks (on C_AuctionHouse queries, posts and cancels, to pause when you use the
  AH yourself) remain. If a similar "tried to call the protected function" error shows at the
  AH, report it.

### Deposits at Forever's post durations (0.2.82)

Forever's post durations are 2, 8 and 24 hours (`postDuration` 1, 2, 3), not 12, 24 and 48.
Measured in game (Vision Dust x20, sell price 1c): 1c, 4c and 12c, so 1/12, 1/3 and 1 of the
24 h deposit (60% of the sell price, also for items no merchant buys).

- Post next's default, `postDuration` 2, posts for 8 hours (as before; only the labels were
  wrong). For 24 hours: `/snipe set postDuration 3`.
- The deposit a failed relist loses (in buy limits and disenchant resale values) now follows
  `postDuration`: at 8 h, a third of what it counted before. Leave `depositRate` at 0.6 (the
  24 h rate); if you had set it to 0.2 for 8 h posts, set it back to 0.6.
- The deposit estimate when the game can't give one uses the same shares.

### A new look, with the game's coins (0.2.83)

The sniper, ledger, report and deal-sounds windows are rebuilt in one flat style: dark panels,
thin borders, one gold accent, the game's Arial Narrow for text (no art or font files shipped).
Every amount shows the game's gold, silver and copper icons in place of g, s and c: in the
windows, tooltips, chat messages and the raid-warning alert. The report keeps the letters, as
its text is for copying.

- Sniper window: three tiles (the next full scan with a countdown bar, the deal round, the last
  full scan), notices under them (deals to check, what holds deals back, disenchant next), the
  deals with their type as a coloured tag and the top deal (what your key buys) marked in gold,
  a line naming your Buy next key, then Stop/Start, the minimum profit, Report and Ledger.
- Ledger window: six tiles (Profit with the last 7 days, Spent, Sold, Unsold, To vendors, In the
  mail; hover Profit, Sold or In the mail for more), the disenchanting strip, tabs (All, Unsold,
  Sold, Disenchanted, Vendor, with counts), a search box, the table (click a title to sort),
  a slim scroll bar, page buttons (a page at a time), and Post next / Cancel next.
- Disenchant next keeps its place over Post next, in the same style.
- A missing character in the game's font would show as a box: report it if you see one.

### Above other windows; icons; coloured amounts (0.2.84)

- The sniper and ledger windows are on the HIGH layer: above action bars, unit frames and
  meters, under the game's popups, Disenchant next and tooltips. Clicking one brings it forward.
- Item icons show in both tables (from the item data the client always holds).
- Coloured amounts (a disenchanted item's materials sold, gold in the mail) show coins too: the
  colour code before them no longer hid them.

### Remove a line from the ledger (0.2.85)

Shift-right-click an item's row in the ledger window: every record of that item (its buys,
disenchanted materials of that name, sales, expiries and posts) comes out, and the totals follow.
A plain right-click does nothing. `/snipe ledger undo` puts the last item taken out back, each
record where it was (this session only). Materials disenchanted from a removed item stay, with
their cost; removing a material keeps those disenchanted from items still in the ledger (0.2.88).

### One place for each amount, and where the units went (0.2.86)

- After Bought, the ledger's columns say what became of those units: **AH** (sold at the auction
  house; amber while its gold is still in the mail), **Vendor** (sold to a vendor), **DE**
  (disenchanted, in purple) and **Unsold** (still held, posted or not). Expired posts come back
  to Unsold; their count is in the row's tooltip.
- Each amount shows once. A disenchanted item's row holds its materials' story: Spent, their
  Sales net (purple) and Profit, that net less its own cost. A material's row shows only its
  own: units the sniper bought, other sales, units still held. Sorting by AH, Vendor or Sales
  net goes by what the column shows.
- A material with nothing of its own left is folded: not in All, still in Disenchanted.
- A disenchanted item with no materials recorded (disenchanted before 0.2.63, or its loot
  wasn't seen within a minute) says "not recorded" under Sales net, instead of a blank.

### Tag headers (0.2.87)

The ledger's DE'd and Vendor column titles are coloured tags, like the deal types in the sniper
window: DE'd in purple, Vendor in amber. Click either to sort; the arrow shows beside the tag.

### Fixes (0.2.88)

- The sniper window's Seen column ends before the Buy button (the columns moved a little left);
  text too long for a cell is cut short with "...", never spilling under the next.
- Items sold by mail that the sniper never bought (the mail gives only a name) get their icon and
  name colour from the item's ID; an item the client doesn't know yet shows a question mark.
- Names that showed white (the item not loaded yet) are loaded and coloured as soon as the game
  has them, without reading the ledger again.
- A row with both its own sales and its materials' sales shows one Sales net, their sum (the
  tooltip splits it), so Sales net less Spent is still its profit; sorting by Sales net follows.
- Shift-right-click on a material's row takes out only its own records. Materials disenchanted
  from items still in the ledger stay, with the units of its sales that were those materials,
  so the disenchanted items' rows don't change. `/snipe ledger undo` puts back trimmed sales whole.

### Fix (0.2.89)

Removing a material's row (shift-right-click) now also keeps the disenchanted part of sales
recorded before 0.2.76, which carry no count of their disenchanted units (the ledger counts all
they matched, as it does for the rows). Before, those sales came out whole, and the disenchanted
items' rows lost their materials' sales.

### Why an item is held (0.2.90)

Post next's tooltip (hover the button or its text) lists each item held under its floor, why, and
when its price is checked again, e.g. "5 x Illusion Dust: the cheapest is 1g 20s, under your
floor 1g 45s; checked again in 4m". The floor is what the item cost (or its vendor price, if
more) plus the deposit, after the AH cut: the lowest price that loses nothing.

### Disenchanted materials sell at the market (0.2.91)

Materials from Disenchant next are no longer held under a floor made of their gear's cost: that
cost is spent whatever the roll gave. Their floor is the deposit and the vendor price only (after
the AH cut), so Post next offers them 1 silver under the cheapest, like anything else. Cancel next
likewise doesn't count their cost against a repost. Their cost still counts in the ledger: the
roll's gain or loss shows on the disenchanted item's row.

### One-material disenchants go first (0.2.92)

When disenchanting an item gives only one material (every outcome the same item, e.g. a Large
Brilliant Shard 100%), and disenchanting it profits at the listing's price (under the disenchant
buy limit, with at least the minimum disenchant profit), the deal is a disenchant deal even if a
resale would be worth more. A listing priced above that still counts as a resale. Disenchant next
agrees: a bought item whose one material is worth more than it cost is disenchanted, not posted.
Items that can give several materials are judged as before (the higher value wins).

### Sold, gold in the mail: from the Auctions tab (0.2.93)

- When the AH's Auctions tab lists one of your auctions as sold (its gold on the way), the ledger
  counts it in the mail at once: the units the game says sold, at the auction's price less the AH
  cut, and in Profit against their cost. This covers posts of several units (a commodity can sell
  in parts: each part splits off its post), posts you made by hand, and sales while you were
  offline. Only items the ledger holds; each sold auction once. Opening the mailbox then replaces
  the estimate with the sale, unit by unit.
- The Buy buttons in the sniper window no longer show a tooltip (the row's own still does), so
  nothing covers the screen while you buy.

### Materials valued at no more than their cheapest listing (0.2.94)

A disenchant value prices each material at its market value (or its early price), but never above
its cheapest listing in the last full scan: what a post of it would have to undercut. A material
whose market value lags above what it is listed for (Illusion Dust valued well over the 13s it
is listed at) no longer makes gear look like a disenchant deal. Disenchant next and the ledger's
disenchant values use the same prices.

### AH header tag (0.2.95)

The ledger's AH column title is a tag in the Resale colours (blue), beside the Vendor (amber) and
DE'd (purple) tags. The Item column is a little narrower to make room for the sort arrow; a name
too long for it is cut short with "...".

### Fixes to gold in the mail (0.2.96)

- A sold entry's price in the Auctions tab is the whole entry's ("Incoming Amount", before the AH
  cut), also for commodities: 0.2.93 took it as the price per unit, so 4 x Junglevine Wine at 44s
  counted as 4 at 44s each. Records made that way take the right price the next time the
  Auctions tab lists them (or their mail replaces them).
- A commodity post that sells in parts lists every part under the post's auction ID: each part
  now counts (0.2.93 counted only the first).
- Units sold with their gold in the mail no longer count as unsold.

## ForeverSniperAPI for SkillRoute (0.2.97)

Other addons (SkillRoute) can read Forever Sniper's auction prices for this realm and faction:

- `ForeverSniperAPI.Price(itemID)` returns `price, seenAt, units, source`, or nothing when there
  is no reading. The price is the cheapest buyout per unit, in copper. `seenAt` is when it was
  seen (`time()`), never in the future. `units` is how many were listed at that price, when
  known. `source` says where the price came from:
  - `"full scan"`: the last full scan (kept between sessions).
  - `"goods round"`: a goods browse round. Used for commodities only, because for an item sold
    one per auction the browse price can be a bid.
  - `"deal check"`: the sniper looked the item up to judge a deal.
  The newest of the three wins. Prices are for the plain item only, never a suffix version
  ("of the Bear"). Price never errors, loads nothing and asks the server nothing (about half a
  microsecond a call).
- `ForeverSniperAPI.Updated()` is a counter that starts at 0 each session. It goes up after
  each full scan and goods round, and when a deal check changes a price, so SkillRoute knows
  when to read prices again.
- Forever Sniper asks SkillRoute for prices with `{ noSniper = true }`, so it never reads its
  own price back through SkillRoute.

To check it in game (Linen Cloth's price, when sniper has seen one):

```
/run print(ForeverSniperAPI.Price(4306))
```

## In the mail tile fits (0.2.98)

The In the mail tile's second line now reads "16 sold, not collected", short enough for the
tile. Hover the tile for where the gold is (your mailbox).

## A vendor paying more is never disenchanted (0.2.99)

Disenchant next compared disenchanting only with a resale on the AH. With no trusted AH price
(Thaumaturgist Staff of the Wolf: "1g 61s vs resale none") disenchanting won, even though a
vendor pays 3g 57s. Now an item whose vendor price is at least its disenchant value is never
disenchanted: the vendor's gold is certain and takes no cast. Sell it to a vendor.

## More deal sounds (0.2.100)

The deal sounds window (the bell beside the sniper window's X) has 12 more sounds to pick from:
Boss emote, Battleground ready, Queue joined, PvP flag, Alarm short, Alarm double, Friend online,
GM message, Repair, Coin pickup, Quest scroll and Bag open. Each is a sound the Classic Era
client's own interface plays. The list stays on screen however long it is.

## Sounds from your other addons (0.2.101)

The deal sounds list (the bell) now has up to three groups, each with a header and its own
column:

- **Game**: the 22 game sounds, as before.
- **EllesmereUI**: its alert sounds (Air Horn, Kaching, Wilhelm, ...), when EllesmereUI is loaded.
- **Shared (LibSharedMedia)**: sounds other addons share, such as "BugSack: Fatality". A sound
  already in EllesmereUI's group isn't listed twice.

The list is built each time it opens, so addons that load later show up. Forever Sniper ships
none of these sounds; it plays what your addons provide. Notes:

- A new deal stops the sound before it, so long sounds don't stack.
- A picked addon sound is kept across reloads. If its addon is disabled, the picker shows
  "(not loaded)" and deals play Raid warning instead, so a deal is never silent (unless you
  pick None).

In game: open the bell window and check the groups; play a few; pick an EllesmereUI sound and
/reload (the choice stays); disable EllesmereUI and /reload ("(not loaded)", Raid warning plays).

## Post next says what isn't in your bags (0.2.102)

Post next only posts what is in your bags. An expired auction comes back by mail, so until you
take it from the mailbox there's nothing to post. The bar now says so: "nothing to post (1 held
under their floor · 2 not in your bags)", and hovering Post next lists each one.

Fixed too: units that sold but whose mail you haven't opened yet were still counted as
postable, so Post next could post more of an item from your bags than the sniper bought.

## ForeverSniperAPI 2: prices per random-suffix version (0.2.103)

SkillRoute can now ask for one version's own price ("of the Bear" and "of the Eagle" sell for
different amounts):

- `ForeverSniperAPI.PriceLink(link)` returns `price, seenAt, units, source, key, versions`, or
  nothing. For gear with a random suffix it answers that version only: from the last full scan,
  or from a deal check's rows whose own link is that version. It never gives the plain item's
  price or another version's, and gear browse prices (maybe bids) are never used. A version with
  no reading returns nothing. `versions` says how many versions of the item have a reading. For
  anything else, it answers as `Price`.
- `ForeverSniperAPI.IsVersioned(itemID)` is true for gear that comes in random-suffix versions,
  so a price pooled over all versions means little for it.
- `version` is now 2. `Price` and `Updated` work as before; `Updated` also goes up when a
  version's price changes.

PriceLink takes about 6 microseconds, loads nothing and asks the server nothing.

To check in game, shift-click a suffix item into each command; both should show the same price:

```
/snipe price <link>
/dump ForeverSniperAPI.PriceLink(<link>)
```

A version not listed today returns nothing.

## Your own buys aren't sales (0.2.104)

Sale speed comes from listings that disappear between two full scans. Listings the sniper itself
bought in that time disappeared too, and were counted as other people's sales: your own buying
raised an item's speed (Sells), which made the next buy of it look safer. Now the units the
ledger shows you bought of that version between the two scans are taken off.

Days already recorded keep their counts; they leave the 7-day speed as new days come in.

## What a merchant really pays (0.2.105)

Forever's server can pay another price than the item data in your client shows. Lich's Index
Finger: the tooltip says 2g 50s, a merchant pays 50s. Vendor deals trusted the item data, so 28
were bought at 1g 83s each and sold for 50s.

Now every sale to a merchant is checked: when the gold you got differs from the item data's
price, the real price is kept (saved) and used for vendor deals from then on, and the chat says
so once. At login the vendor sales already in your ledger are read the same way, so Lich's Index
Finger is known at 50s right away. Gear isn't learned this way: each version's link carries its
own price.

## Post next lists for 2 hours (0.2.106)

Post next now posts for 2 hours by default (it was 8). If your saved setting was the old 8-hour
default, it moves to 2 hours once, and the chat says so; a 24-hour choice is kept. The shorter
post's deposit is a quarter of the 8-hour one, and the deals' profits count that lower deposit
risk. For 8 hours again: `/snipe set postDuration 2`.

## A failed scan's reason fits its tile (0.2.107)

When a full scan fails, the Last full scan tile shows a short reason ("other searches got in its
way") and hovering the tile shows the whole of it.

## Deals sorted by the time shown (0.2.108)

The deal list keeps its type order (disenchant, vendor, resale). Within each type, the deal whose
listing has been up the shortest time (the Seen column) comes first, so the freshest listings
are on top and the ones sitting longest at the bottom; equal times go by profit. The Buy key
still buys the top deal.

## Rows hold still under the cursor; an ignore list (0.2.109)

While the cursor is over a deal (or its Buy), that row and the rows above it keep their deals:
a new deal goes in below them, and a deal that goes (bought by someone else) stays in its place,
greyed and tagged "gone", with its Buy off. The list moves again when the cursor leaves the rows.
A Buy click buys only the deal its row showed when the cursor came onto it; if the row changed,
nothing is bought and the status line says so. Over an empty row nothing is held. The wheel
still scrolls (the row under the cursor is then held anew).

Right-click a deal for "Ignore <name>". Gear is ignored by its name with the ending, so every
roll of "Wolf Staff of the Wolf" goes, and its other endings stay; anything else by item. An
ignored item is never checked in rounds, the full scan or deal checks (no searches spent on it),
and its deal leaves the list at once. The list is saved for the account.

- `/snipe ignored`: what is ignored, with a count.
- `/snipe unignore <name>`: by the name `/snipe ignored` shows (or a shift-clicked link); an
  item id or plain item name takes off all of its endings.
- `/snipe unignore all`: everything back, checked again from the next round.

## A smaller saved file; Post next skips dumps (0.2.110)

Today's and yesterday's price records were saved as about five tables per item and day (370,000
tables in a large file). They are now saved as one line of text per item, like the older days
already were, and read the first time a scan or a lookup needs that item; an item nothing touches
is saved back as the same text, unread. Measured per 10,000 items: the saved text is about a third
of the size, loads 5 times faster at login (21 ms against 107 ms) and holds a fifth of the memory
until it is read. Scan prices are now kept in whole copper and seller shares to 4 decimals, so the
text is exact. The first full scan of a session reads the items it sees (spread over frames, as
before), and the clean-up after a scan now runs over frames too, so a new day's first scan doesn't
stall. `/snipe mem` shows the open days unpacked, the items still packed and the saved size.

Post next no longer matches a dump: other sellers' units under 70% of the 14-day value, while
they are under 10% of the units listed, are skipped, and it undercuts the next seller instead
(flippers buy those within minutes). When the cheap units are a large share, the price really
moved and they count as before. Cancel next ignores the same dumps, so it offers no cancel to chase
them. The sell bar and the posting message say what was skipped ("skipped 2 at 4g 00s: dump").
`/snipe set dumpPct 0` turns it off; `dumpShare` sets the share.

## ForeverSniperAPI 3: the market value (0.2.111)

For SkillRoute's advice: a market value that one high listing, a bid or a dump can't move.
Everything in version 2 is unchanged; `ForeverSniperAPI.version` is 3.

- `ForeverSniperAPI.Market(itemIDOrLink)` returns `value, days, soldPerDay, trusted, lastSeen,
  resale`, or nothing without history.
  - `itemIDOrLink`: an item id, or a link for one random-suffix version. A version with no history
    of its own returns nothing, never the item's or another version's.
  - `value`: the 14-day market value in copper per unit, the one `/snipe price` shows: the
    recency-weighted median of daily medians.
  - `days`: the days of history it rests on. `soldPerDay`: the 7-day sale speed (nil: not watched
    long enough).
  - `trusted`: true when Forever Sniper would buy to resell on it (enough days and sales of its
    own, not mostly resellers', not sitting unsold); false for an early or cautious value.
  - `lastSeen`: the last full scan that listed it, else the start of its newest day of data.
  - `resale`: when trusted, the value a resale is judged at (lower than `value` when units were
    seen selling for less).
- Read-only, loads nothing, asks the server nothing, never errors: about 2 microseconds a call.
- `Updated()` goes up after each full scan, when the day's values change.

```
/dump ForeverSniperAPI.Market(<shift-click an item>)
```

## A bought deal stays until the cursor leaves (0.2.112)

When a buy goes through while the cursor is still on that row's Buy (or the row), the row stays
where it is, showing what you bought, tagged Bought in green with its Buy off. It doesn't turn
into the deal's next copy or another deal under a second click. It goes when the cursor leaves
the rows; then the next copy (if any) or the rest of the list shows. A buy made with the key, with
the cursor elsewhere, changes the list at once as before.

## Rows held by where the cursor is (0.2.113)

The rows under the cursor (0.2.109) and a bought deal staying in its row (0.2.112) were held and
let go by the game's enter and leave messages. Their order between a row and its Buy isn't fixed,
and a Buy turned off under the cursor can send none, so a row could let go while the cursor was
still on Buy and the bought deal vanished. The hold now asks the frames where the cursor is: it
lasts while the cursor is over a held row or its Buy, and ends once it is over none of them.

## Red while a full scan needs the AH (0.2.114)

While a full scan waits for the server's answer or reads its list, the sniper and ledger windows
get a thick red border, a faint red tint and a red banner above them: "FULL SCAN IN PROGRESS: STAY
AT THE AUCTION HOUSE". Leaving the AH then loses the scan, and the server allows the next one only
15 minutes after. The red goes as soon as the list is read; working out the deals afterwards
doesn't need the AH.

## 0.2.115: sales only from units that still had time left

- **Expiring auctions no longer count as sales.** A unit gone between two full scans counts as sold
  only if it had more time left at the first scan than passed before the second.
  - Short time left (under 30 minutes): never counted as sold, as before.
  - Medium time left (30 minutes to 2 hours): now also not counted when the scans are more than
    30 minutes apart. Earlier these were counted as sold, which inflated sales for items posted
    for 2 hours (cloth, cheap gear, recipes).
  - Long and Very Long time left can't run out between scans that are paired (at most 2 hours apart).
- This changes `soldPerDay` in `ForeverSniperAPI.Market` and the sales speed everywhere. The days
  already recorded keep their counts and age out of the 7-day rate within a week.
- Still counted as sales, as nothing in a scan tells them apart: a seller cancelling without
  listing again, and a seller's alt listing the same units cheaper.
- `/snipe status` now says "with too little time left" for the units not counted this way.

## 0.2.116: lost scan answers end sooner; who called

- **A lost full scan answer no longer stops sniping for 10 minutes.** Rounds wait while a full
  scan's answer is awaited (searches during the wait can keep it away). An answer with no rows at
  all after 90 seconds is now taken as lost: rounds resume, and the answer is still read if it
  comes within 10 minutes of the call. On a realm whose answers take longer, the limit grows to
  4 times the median of the last 5 answers' waits. An answer whose rows have started coming is
  always waited for.
- **Full scan calls in `/snipe status` (and `/snipe report`).** The last 20 calls are kept: whose
  call (ours, another addon's by name when the call stack tells it), how long after the call
  before it, and the answer's wait or why none came. With these, a slow server can be told from
  lost answers, and another addon's scan shows up as the reason the next call came too soon.
- **Calls nobody saw.** An addon that kept its own copy of `ReplicateItems` from before this
  addon loaded calls the server without passing the hook. When the scan list changes with no call
  seen, that call now starts the 15-minute cooldown (a call sooner is not answered) and its
  answer is read.
- The client offers no signal for the server's own cooldown that this addon knows of.
- **A slow deal round says what it waits for.** After 5 seconds the round tile shows what keeps
  its next search from going: the full scan's answer, your pointer on the AH window, your own
  search, post or cancel, a purchase, a Buy under the pointer, your own browse results on show,
  searches ahead of it (deal checks), the game's throttle, or the server's answer. Hover for the
  whole line.
- **Sells column** is wider: a disenchant deal's room (items still worth disenchanting / what
  the material's sales allow, e.g. `304/350`) was cut to `304/3...`.

## 0.2.117: your browse results kept 30 s, counted down

- Rounds now wait 30 seconds (was 60) after you last used the game's AH window before their
  browse replaces your own results there.
- The round tile counts that wait down: "waits: your browse results on show (18 s)". The pointer
  on the AH window, or any search, post or cancel not made by this addon, starts it again.

## 0.2.118: your browse results kept 10 s

- Rounds now wait 10 seconds (was 30) after you last used the game's AH window before their
  browse replaces your own results there; the round tile still counts it down.

## 0.2.119: clearer Sells column

- The deal list's Price, Market and Profit columns moved left (the item name is 16 px narrower)
  so Sells has room for a disenchant room such as `3838/3854` and clear gaps on both sides:
  Profit's coins no longer run into it, and the Sells and Seen titles read as two.

## 0.2.120: the full scan waits 5 s after the AH opens

- When a full scan is due and you open the auction house, our scan call waits 5 seconds after
  the window opens (`OPEN_DELAY`); nothing is sent to the server for it before then. Deal rounds
  run meanwhile. The Next full scan tile counts it down ("starts 5 s after the AH opened").
- With the AH already open when the cooldown ends, the scan starts as before, with no delay.
- Another addon's scan call is that addon's own and is not held back.

## 0.2.121: the Next full scan card counts and says what it waits for

- **Waiting for the server:** "waiting 0:45", "for the server · our call · lost at 1:30", with the
  bar filling toward the time a silent answer is taken as lost. Once rows arrive:
  "251,234 rows coming in · read once they stop".
- **Reading:** "reading 45%", "112,000 of 250,018 rows · 0:03", the bar filling. While gear rows
  wait for their links: "gear links loading · pass 1 in 3 s". While you use the game's AH
  window: "waits: your AH use" (reading loads item data the game's window also uses).
- **Evaluating:** "evaluating 60%", "1,800 of 3,015 items".
- **Ready but not called yet:** what holds the call, with seconds left where known: Start, the
  AH to open, the AH opening (5 s), your AH use (8 s), your pointer on the AH window, the
  start-up rounds, this deal round, a purchase, N searches to finish, or the last scan's tidy-up.

## 0.2.122: the scan card's bar under its text

- The status cards are 10 px taller and the Next full scan bar sits 4 px from the bottom, under
  the progress line ("3,296 of 28,176 items") instead of across it.

## 0.2.123: the scan card's bar hangs under its text

- The Next full scan bar is now placed 3 px under the progress line itself, rather than a fixed
  distance from the card's bottom (0.2.122 guessed the font's line height, and the game's is
  taller): it can no longer cross the text, whatever the font or UI scale.

## 0.2.124: random-suffix sales no longer miscounted; the ledger is snipes only

- **Phantom sales on suffix gear, fixed.** When an item's rows came without links in a full scan
  (the game hadn't loaded it yet), every version of it ("Raider's Belt of Power") vanished from
  that look and was counted as sold, then listed "again" the next scan. Your saved data showed
  41,085 of 45,813 suffix versions with sales, e.g. "of Power" belts at 39 "sold" in 8.9 h while
  their 0.91g listings never moved; the plain belt sells for about 0.04g. Now, while any row of an
  item is unread, none of its versions' missing units count as sales (their last look is kept).
- **Old suffix sales cleared once.** The first login after updating takes the sales history out of
  every suffix version (scan prices are kept); it rebuilds over the next days. Resale deals on
  suffix gear wait for that new evidence. This costs about 3 s once, on the loading screen.
- **Ledger: snipes only.** A sale is recorded only for units the sniper bought (or disenchanted
  from what it bought), with their share of the gold; items you looted or crafted are left out.
  Older saved sales lose their non-sniped units the same way.

## 0.2.125: resale confidence that learns, Snipe tooltip line, likely-outcome disenchants, Commands

- **Resale confidence.** Each resale deal shows the chance it resells at about its price within
  sellDays (3): "82% · 9 sold" in the Seen column, green from 70%, amber from 40%, red under.
  It counts every unit that has to sell first: yours, plus the units listed at or under your price.
  It comes from the sale speed seen over the watched scan time, and is less sure after a short
  watch (a negative binomial; capped at 99%). The deal's tooltip says what it rests on.
- **It learns.** Each resale buy keeps its evidence in the ledger: the confidence, market, sale
  speed, units sold and time watched, units ahead, whether it's a suffix version, and how long its
  listing had sat. When its first unit sells, or its window (sellDays + 1 day) runs out, it is
  scored. A hit is a sale at 90% or more of the market price (after the AH cut) within the window.
  A vendor sale, a lower sale or no sale is a miss. Hits and misses are added to a record per
  confidence band (under 40%, 40-70, 70-85, 85-95, 95+). That record outlives the ledger's 60
  days, and it moves later predictions in its band toward what actually happened, more as it
  grows (10 resales weigh as much as the model). /snipe report shows each band's record.
- **minConfidence** (off by default): `/snipe set minConfidence 60` skips resales under 60%.
- **"Snipe: Resale / Vendor / Disenchant"** on the tooltip of items the sniper bought that you
  still hold, above SkillRoute's lines with a blank line between. It uses the game's tooltip
  post-call; no game function is hooked.
- **Disenchant deals must pay in the likely outcome** (`deLikely`, on by default): a disenchant buy
  costs at most what the likeliest result gives (for example 2.5 dust), so an item that is mostly
  dust is not bought for its odd essence. `/snipe set deLikely 0` goes back to the average value.
- **Commands button** (left of Report): every /snipe command; hover for what it does, click to put
  it in the chat box.

## 0.2.126: the Snipe tooltip line, spaced and coloured

- A blank line now separates "Snipe:" from the game's own lines (Sell Price). "Snipe:" is grey,
  and the tag (Resale, Vendor, Disenchant) is in the colour the sniper window's deal rows use.

## 0.2.127: a slow round's wait reason on its own line

- The Deal round card shows what a slow round waits for ("waits: your browse results on show
  (8 s)") on a line of its own under "greenLow · 56 s", instead of cut off at the card's edge.
  The status cards are 10 px taller to fit it.

## 0.2.128: the Snipe tooltip line only on what you hold, and what to do with an unsold one
- **Only items in your bags** (or bank) get the "Snipe:" line: not AH listings, the deal list,
  the mailbox or chat links. It shows once the item is out of the mail, and goes when it leaves
  your bags (posted, sold to a vendor, disenchanted). A copy you got elsewhere gets no line while
  the sniper's units are on the AH.
- **After a post comes back unsold** (an expiry mail), the line says what to do now, with the
  reason beneath it:
  - **Resale**: relist it. It is priced as Post next would (1 silver under the cheapest at the last
    scan, else its usual price). It's worth its chance of selling in sellDays times its net, plus
    the best other way otherwise, less the deposits a relist expects to lose. Relisting wins when
    that is at least the best other way.
  - **Vendor** or **Disenchant**: the best other way (disenchanting only if you know Disenchant).
  - **Hold**: the AH's cheapest is at or under 90% of its usual price, and a relist at the usual
    price would win: wait for it to come back. Also when nothing else pays.

  The chance is the deal list's resale confidence (learned from your resales; your expiries
  already slow its sale speed). The advice is worked out again after each scan, a ledger change or
  a minute.

## 0.2.129: no ledger rows for your own expired posts
- An "Auction expired" mail is recorded only for an item the sniper bought, or a material
  disenchanted from one. Before this, your own posts of anything else (a crate, an essence you
  looted) that came back unsold made an empty row in the ledger. Those saved before are dropped
  when the ledger loads.

## 0.2.130: DE risk slider, disenchants cast by hand, why Disenchant next skips an item
- **DE risk** (`deWorstLoss`, 5g by default), a slider next to Min profit. A disenchant buy pays
  at most its low roll plus this. The low roll is the fewest of its likeliest material, for example
  1 Nexus Crystal of 1-2. At 5g, Warbear Helm at 81g 99s (one crystal: 67g 93s) is no deal; at 15g
  it is. 0: every roll must pay. Greens hardly change (their low dust roll is worth silver).
  A move takes effect at once: disenchant deals over the new cap leave the list, and raising it
  looks at held-back items again.
- **The rolls on a disenchant deal's hover**, and in `/snipe price`: the likeliest result, what its
  fewest and most give after the AH cut, what each makes or loses at the deal's price, and whether
  the low roll's loss is within DE risk.
- **Min profit slider**: 0 to 5g in 25s steps (higher with `/snipe set minProfit`).
- **Disenchants you cast yourself** are recorded like Disenchant next's, when the item is one the
  sniper bought: the item being disenchanted is the one the game locks in your bags as the cast
  starts. Its materials and their sales then show on its ledger row.
- **Post next says why Disenchant next didn't take an item bought to disenchant**: disenchant
  value not known right now, a vendor pays as much, a resale is worth more, it failed twice, or
  you don't know Disenchant.
- **Ironfeather Leggings** (disenchanted by hand on Dec 9) are fixed once in the ledger: the
  disenchant and the Nexus Crystal's sale (67g 68s 75c after the cut) from its mail.

## 0.2.131: ForeverMarketData (Umbral Market) prices, where our own data has none yet

Data by Umbral Market (umbralmarket.com/forever). When its ForeverMarketData addon is
installed, Forever Sniper reads it (read only; no data from it is shipped with Forever Sniper):

- **Warming up** (fewer than `minDays` of our own data): a resale is valued at the lower of our
  own reading and Umbral's 14-day value (lowered to its 30-day median), once Umbral has seen the
  item listed for 5 days. It never raises our own value. Resales still need our own sale speed and
  our own seen sales, as before.
- **Materials** before our own price is trusted: the lower of our early price and Umbral's value;
  Umbral's alone when we have none. Still capped at the cheapest listing of the last full scan.
- **Random-suffix gear** uses that version's own Umbral line ("of the Eagle"), never the item's.
- **Sale speed** from Umbral (TSM, region wide) is shown as a hint, marked "not counted as sales".
- **A deal under 30% of its 30-day median** (items listed 10 days or more) is flagged red in its
  hover. It is not blocked.
- The data is ignored when its snapshot is over 3 days old (said once in chat), or when it is
  another faction's.
- /snipe price and /snipe status show it; `ForeverSniperAPI.Market` (version 4) adds a 7th return,
  `source`: "own", "own+umbral" or "umbral" (no history of ours: Umbral's value, never trusted).
- Each item's line is read the first time it is needed (about 7 µs), then kept (under 1 µs).

## 0.2.132: the market data's credit in the Commands window only

The credit, "Market data by Umbral Market (umbralmarket.com/forever)", is shown at the foot of the
Commands window, and only while ForeverMarketData is loaded. Tooltips, the status, /snipe price and
the other windows say "market data" and carry no credit.

## 0.2.133: Amy's Blanket's disenchant by hand added to the ledger

Amy's Blanket was disenchanted by hand before 0.2.130 recorded hand casts, so its Large Glimmering
Shard's sale (1g 30s) was left out and the blanket showed as unsold. On load, once, its disenchant
and the shard's sale are added (each such repair now runs once on its own, so this one runs even
though 0.2.130's Ironfeather repair already did).

## 0.2.134: market data checks on resales (only ever lower)

With ForeverMarketData loaded, two checks apply to resales after warm-up too. Both can only lower
a number, never raise one or make a deal:

- **Speed check** (`speedCheck`, default 5; 0: off): the sniper counts units gone between scans,
  which also takes in cancels and relists. When that is over 5x the region's sale speed (items the
  market data has seen listed 5 days or more, sold/day above 0), buying goes by the region's speed:
  confidence, how many units, and the minSales gate. The speed shown stays ours.
- **Price check** (`priceCheck`, default 1; 0: off): a resale is valued at no more than the market
  data's 14-day value (lowered to its 30-day median; a version by its own line). Post next still
  prices a relist from our own data.
- The deal hover and /snipe price say what a check changed ("speed check: ...", "price check: ...").

## 0.2.135: items you listed by hand count as on the AH

Post next counted only its own posts as on the AH. Units of a sniped item you listed yourself (for
example after Post next held them under their floor) showed as "not in your bags". Now any of your
own active auctions of an item the ledger holds counts as on the AH, from the AH's list of your
auctions.

## 0.2.136: the In the mail tile says "~" for "about"

The ledger's In the mail tile reads "~19g 30s" instead of "about 19g 30s", so the amount fits.

## 0.2.137: after an unsold post, the buttons follow the Snipe tooltip

Once a post of an item came back unsold, its Snipe tooltip line weighs a relist at today's price
(and its chance to sell) against disenchanting and the vendor. Disenchant next judged it only by a
resale the sniper would buy for, which an unsold post rules out, so it offered to disenchant what
the tooltip said to relist. Now Disenchant next and Post next go by the tooltip's advice for such
items: Disenchant only when it says Disenchant; Relist means Post next offers it; Hold means
neither disenchants it. Before any unsold post, the rule is as before.

## 0.2.138: disenchants cast by hand found from the bags too

0.2.130 recognised a Disenchant you cast yourself only when the item showed locked as the cast
started; when the game locks it later, the cast went unrecorded (the item stayed unsold and its
materials weren't offered by Post next). Now, when no locked item is seen, the sniper counts its
unsold gear in the bags at the start and again after the cast succeeds: the one that went is
recorded as disenchanted, and its materials (loot that arrives first is held until then) go into
the ledger at its cost. Nothing is recorded if none of the sniper's gear leaves the bags within
10 s, or if the cast fails.

## 0.2.139: a purchase the AH refuses ("min bid") ends the wait

When the game answered a Buy press only with "You must meet the min bid." (a red message, no AH
error event), the sniper waited for an answer that never came ("waiting for the last purchase to
finish"). Now that message ends the wait at once, says so, and that auction is left out of every
deal for the session (it would refuse again); the deal's next copy shows. Not counted as missed.

## 0.2.140: the Dec 10 Ironfeather Leggings' disenchant added; its crystal ready for Post next

Those leggings were disenchanted by hand before 0.2.138 could see it, so they showed unsold and
their Nexus Crystal wasn't offered. On load, once, they are recorded as disenchanted and the crystal
goes into the ledger unsold at their cost (53g 99s), so Post next offers it.

## 0.2.141: the ledger opens again after 0.2.140's repair

0.2.140's repair recorded the leggings' disenchant without a value for it, and the ledger's
totals added that missing value, an error that left the Ledger window empty. A disenchant
without a known value now counts as none in the totals.

## Not yet

Nothing planned beyond these; tell me what's missing in game.
