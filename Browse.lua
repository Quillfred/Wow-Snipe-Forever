-- Browse rounds between full scans: the item list (one row per item key with its lowest
-- price), page by page, again and again. A row's price may be a bid, so a cheap row only
-- makes a candidate: Deals checks its real auctions (buyouts) before offering it.
-- Rounds use the AH's own filters so they need fewer pages. Gear and goods take turns:
--   rare      weapons and armour, Rare and above: about 1 s, before each of the other rounds
--             (goods, vendor and big gear rounds alike)
--   greenHigh Uncommon weapons and armour from required level B.level up: disenchanting pays
--             most there (dust and essence value rises with level). B.level moves 5 levels at
--             a time so this round takes about 10 s, and the tuner never takes it above 41
--             (the greenLevel setting can fix it higher, up to 56).
--   greenMid  Uncommon weapons and armour from 41 up to B.level - 1 (only when B.level > 41):
--             every midEvery-th big gear round
--   greenLow  Uncommon weapons and armour below 41 (below B.level, if that is lower): every
--             lowEvery-th big gear round
--   band      /snipe census levels: Uncommon weapons and armour in one 5-level band (41-45 ...
--             56-60), to measure each band's rows, pages and time with the AH's own level filter
--   goods     trade goods and recipes, every quality (cloth, herbs and ore are white)
--   vendor    greys and whites, in place of every vendorEvery-th goods round, vendor flips only
-- Every full scan still checks all items.
local _, ns = ...
local A, V, D, P = ns.AH, ns.Value, ns.Data, ns.Pricing
local B = {}
ns.Browse = B

B.GAP = 0.25 -- seconds between rounds (the game's throttle paces every page anyway)
B.RECHECK = 3600 -- an item checked at the same lowest price is not checked again for an hour
B.MONEY_RECHECK = 300 -- ...unless it failed only on gold or the spend cap: then after 5 min, or once gold rises
-- (a cheap browse row that isn't a deal is usually a bid: it stays one until its price changes)
B.IGNORED_SHARE = 0.05 -- more rows than this outside a round's categories: the server ignores the filter
B.IGNORED_MIN = 20 -- rows with a known category needed before judging that

B.TARGET = { 7, 12 } -- seconds: a greenHigh round outside this moves B.level by 5
B.LEVELS = { 11, 41 } -- the tuner keeps B.level within these
B.MID = 41 -- greenMid starts here; greenLow is everything below it
B.PRIORITY_PER_PAGE = 2
B.LOW_GREENS = 20 -- greens up to this level are measured in greenLow rounds (disenchant for little)
B.lowGreens = { rounds = 0, rows = 0, known = 0, low = 0, pages = 0, secs = 0 }
B.vendorRows = { rounds = 0, rows = 0, pages = 0, secs = 0, grey = 0, white = 0, other = 0, unknown = 0 }
B.BANDS = { { 41, 45 }, { 46, 50 }, { 51, 55 }, { 56, 60 } } -- /snipe census levels
B.BAND_TRIES = 3 -- a band round cut short is tried again this many times

local UNCOMMON_UP = { "UncommonQuality", "RareQuality", "EpicQuality", "LegendaryQuality", "ArtifactQuality" }
local RARE_UP = { "RareQuality", "EpicQuality", "LegendaryQuality", "ArtifactQuality" }
local UNCOMMON = { "UncommonQuality" }
local POOR_COMMON = { "PoorQuality", "CommonQuality" }
local GEAR = { 2, 4 }

-- name -> { classes = { classID, ... } or nil, quality = { filter names } or nil,
--   levels = "high" | "low" (required level from / below B.level), vendorOnly, gear }
B.KIND_ORDER = { "rare", "goods", "vendor", "greenHigh", "greenMid", "greenLow", "greens", "band", "all" }
B.KINDS = {
    rare = { classes = GEAR, quality = RARE_UP, gear = true },
    greenHigh = { classes = GEAR, quality = UNCOMMON, levels = "high", gear = true },
    greenMid = { classes = GEAR, quality = UNCOMMON, levels = "mid", gear = true },
    greenLow = { classes = GEAR, quality = UNCOMMON, levels = "low", gear = true },
    band = { classes = GEAR, quality = UNCOMMON, levels = "band" },
    greens = { classes = GEAR, quality = UNCOMMON, gear = true }, -- when level filters are ignored
    goods = { classes = { 7, 9 } },
    vendor = { quality = POOR_COMMON, vendorOnly = true },
    all = { gear = true },
}
B.level = 41 -- greenHigh starts here (from the census: disenchant value rises steeply from 41)

local round -- the round in progress: { id, kind, seen, started, items, found, ... }
local nextRound = 0
local nextId = 0
local turn, goodsTurn, bigTurn = 0, 0, 0 -- rounds started, for the cycle
local midDue = false -- a greenMid round is owed (its turn fell on a greenLow round)
local recent = {} -- item id -> { price, at } of the last candidate made from a round

B.last = nil -- the last full round: { kind, secs, items, ids, pages, found, queueWait, answerWait, at }
B.lastBy = {} -- kind -> the same, per kind
B.ignored = nil -- why the server was found to ignore the filters (rounds then go unfiltered)
B.levelsIgnored = nil -- why the level filter seems ignored (greens then go in one round)
B.censusBy = {} -- gear round kind -> its census (/snipe census)
B.bands = nil -- /snipe census levels: { queue = { band, ... }, results = { [i] = {...} }, started, done, report }

local function gt()
    return GetTime()
end

-- Not taken from a round at this price within B.RECHECK (or B.MONEY_RECHECK, B.forget).
function B.fresh(id, price)
    local last = recent[id]
    return not last or last.price ~= price or time() - last.at > B.RECHECK
        or (last.money ~= nil and (time() - last.at > B.MONEY_RECHECK or GetMoney() > last.money))
end

-- Forget every "taken at this price" (a lower minimum profit makes them worth checking again).
function B.forgetAll()
    recent = {}
end

function B.remember(id, price)
    recent[id] = { price = price, at = time() }
end

-- A browse row is a candidate when its value (V.limit, as the deal check judges) leaves the
-- minimum profit at its price; vendor rounds take vendor flips only. Returns true when taken.
local function judgeRow(id, key, pk, price, kindName, day, listed)
    if ns.ignored(id, pk) then
        return false -- the player ignores it (0.2.109)
    end
    local val = pk and V.of(id, day, pk) or V.cheapestVersion(id, day) or V.of(id, day, id .. ":?")
    local limit, reason, worth, cap = V.limit(val)
    if (reason == "vendor" or not B.KINDS[kindName].vendorOnly)
        and V.mayPay(id, price, limit, reason, worth, cap, listed)
        and (V.single(id) or not V.depthTooThin(id, price, listed, limit, reason, worth, cap)) then
        if B.fresh(id, price) then
            B.remember(id, price)
            ns.Deals.candidate(id, key, price, worth - price, kindName) -- just this row's key
            return true
        end
    end
    return false
end

-- A check of this item failed only on gold or the spend cap (Deals): the item may be taken again
-- after B.MONEY_RECHECK, or as soon as the player's gold rises above `money`.
function B.forget(id, money)
    local last = recent[id]
    if last then
        last.money = money
    end
end

-- Rows whose item was not loaded (no vendor price yet): held for HOLD_SECS and judged again when
-- the game's item data arrives, so a valuable grey is not passed over the first time it is seen.
-- At most HOLD_MAX at a time (each is an item load).
B.HOLD_SECS = 30
B.HOLD_KINDS = { vendor = true, goods = true, all = true } -- rounds with greys and whites (vendor flips)
B.HOLD_MAX = 500
B.holdCount = 0
B.holdStats = { held = 0, judged = 0, found = 0, expired = 0 }
local held = {} -- [id] = { key, pk, price, kind, at }

function B.onItemLoaded(id)
    local h = held[id]
    if not h then
        return
    end
    held[id] = nil
    B.holdCount = B.holdCount - 1
    if gt() - h.at > B.HOLD_SECS or ns.vendorPrice(id) == nil then
        B.holdStats.expired = B.holdStats.expired + 1
        return
    end
    B.holdStats.judged = B.holdStats.judged + 1
    if judgeRow(id, h.key, h.pk, h.price, h.kind, D.today(), h.listed) then
        B.holdStats.found = B.holdStats.found + 1
    end
end

-- Drop holds whose load never came.
local function expireHeld()
    for id, h in pairs(held) do
        if gt() - h.at > B.HOLD_SECS then
            held[id] = nil
            B.holdCount = B.holdCount - 1
            B.holdStats.expired = B.holdStats.expired + 1
        end
    end
end

function B.running()
    return round ~= nil
end

-- Start: a Rare+ round and a greenHigh round run before the full scan is called, so deals come
-- in seconds rather than after the scan. They count as done when they end in any way, and after
-- STARTUP_MAX seconds the scan stops waiting for them (rounds that can't run never hold it up).
B.STARTUP_MAX = 60
local startupKinds, startupLeft, startupAt = {}, 0, 0
local roundsSinceStart = 0
function B.onStart()
    roundsSinceStart = 0
    -- round frequency and the cycle in progress count from Start (a stop would pad them)
    B.kindSeen, B.cycleNow = {}, nil
    startupAt = gt()
    if ns.db.settings.browseFilters == 1 and not B.ignored then
        startupKinds, startupLeft = { "rare", "greenHigh" }, 2
        if turn % 2 == 1 then
            turn = turn - 1 -- the cycle goes on with a Rare+ round after the start-up greenHigh
        end
    else
        startupKinds, startupLeft = {}, 0
    end
end

-- Candidates that need a name browse (gear whose keys aren't learned) are checked between rounds,
-- one per gap, so rounds and checks take turns. With no round for CHECK_IDLE seconds (rounds
-- can't run), checks go on without waiting for one.
B.CHECK_IDLE = 5
local checkSlot, lastRoundEnd = false, 0
function B.takeCheckSlot()
    if checkSlot or (not round and gt() - lastRoundEnd > B.CHECK_IDLE) then
        checkSlot = false
        return true
    end
    return false
end

-- While a start-up round runs: which (1 or 2) and how many.
function B.startupRound()
    if round and round.startup then
        return 2 - #startupKinds, 2
    end
end

-- Whether the full scan should still wait for the start-up rounds.
function B.startupPending()
    return startupLeft > 0 and gt() - startupAt < B.STARTUP_MAX
end

-- Called on login: the saved greenHigh level.
function B.load()
    local l = ns.db.greenLevel
    if type(l) == "number" and l >= B.LEVELS[1] and l <= B.LEVELS[2] and (l - 1) % 5 == 0 then
        B.level = l
    end
    -- The cycle goes on where it was (saved when each round ends): a reload mid-cycle doesn't put
    -- off the rounds that come once a cycle. A round cut off by the reload runs again.
    local c = ns.db.cycle
    local function count(x)
        return type(x) == "number" and x >= 0 and x < 2 ^ 31 and x == math.floor(x)
    end
    if type(c) == "table" and count(c.turn) and count(c.goods) and count(c.big) and type(c.mid) == "boolean" then
        turn, goodsTurn, bigTurn, midDue = c.turn, c.goods, c.big, c.mid
    else
        ns.db.cycle = nil
    end
end

-- Items seen, seconds so far and kind of the round in progress, or nil.
function B.progress()
    if round then
        return round.items, gt() - round.started, round.kind
    end
end

-- The AH's filter values for quality names this client has (some may be missing).
local function qualityFilters(names)
    local F = Enum and Enum.AuctionHouseFilter
    local out = {}
    if F then
        for _, n in ipairs(names or {}) do
            if F[n] ~= nil then
                out[#out + 1] = F[n]
            end
        end
    end
    return out
end

local function classFilters(classes)
    local out = {}
    for i, c in ipairs(classes or {}) do
        out[i] = { classID = c }
    end
    return out
end

local function classOf(id)
    local get = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
    if get then
        local _, _, _, _, _, c = get(id)
        return c
    end
end

-- The gear census (/snipe census): rows per item and the versions it is listed under. Gear rounds
-- only (the others' census is never kept). One level and one suffix are kept as plain fields, a set
-- only once a second shows up (0.2.73: a table less per item).
local function noteCensus(round, id, key)
    local census = round.census
    if not census then
        return
    end
    local c = census[id]
    local lv, sf = key.itemLevel or 0, key.itemSuffix or 0
    if not c then
        -- a green round's rows are Uncommon and within its level range, loaded or not
        c = { rows = 0, lv = lv, sf = sf, key = key,
            green = round.kind == "greenHigh" or round.kind == "greenMid" or round.kind == "greenLow"
                or round.kind == "greens",
            rareUp = round.kind == "rare", -- the rare round's filter: Rare and above
            range = (round.minLv or round.maxLv) and ((round.minLv or 1) .. "-" .. (round.maxLv or 60)) or nil }
        census[id] = c
    end
    c.rows = c.rows + 1
    if c.levels then
        c.levels[lv] = true
    elseif lv ~= c.lv then
        c.levels = { [c.lv] = true, [lv] = true }
    end
    if c.suffixes then
        c.suffixes[sf] = true
    elseif sf ~= c.sf then
        c.suffixes = { [c.sf] = true, [sf] = true }
    end
end
B.noteCensus = noteCensus

-- A new round's census: gear rounds only.
function B.newCensus(kind)
    return B.KINDS[kind].gear and {} or nil
end

-- Quality from the item cache, else the AH's own item key cache; nil when not loaded yet.
-- The AH's cache is asked only when the item cache has nothing, and never while the player uses
-- the game's AH window (0.2.71: its row clicks read that cache).
local function qualityOf(key)
    local q = C_Item and C_Item.GetItemQualityByID and C_Item.GetItemQualityByID(key.itemID)
    if q or ns.AH.playerActive() then
        return q
    end
    local AH = C_AuctionHouse
    local info = AH and AH.GetItemKeyInfo and AH.GetItemKeyInfo(key)
    return info and info.quality
end

-- The next round's kind: gear and goods in turn, vendor every vendorEvery-th round.
local function nextKind()
    local s = ns.db.settings
    if s.browseFilters ~= 1 or B.ignored then
        return "all"
    end
    if B.bands and B.bands.queue[1] and not B.levelsIgnored then
        return "band" -- the level census runs before the cycle goes on
    end
    if startupKinds[1] then
        local k = table.remove(startupKinds, 1)
        return (k == "greenHigh" and B.levelsIgnored) and "greens" or k, true
    end
    -- rare, goods, rare, big gear, rare, goods ...: a Rare+ round before each of the others
    turn = turn + 1
    if turn % 2 == 1 then
        return "rare"
    end
    if turn % 4 == 2 then
        goodsTurn = goodsTurn + 1
        if s.vendorEvery > 0 and goodsTurn % s.vendorEvery == 0 then
            return "vendor"
        end
        return "goods"
    end
    if B.levelsIgnored then
        return "greens"
    end
    bigTurn = bigTurn + 1
    if s.midEvery > 0 and bigTurn % s.midEvery == 0 then
        midDue = true
    end
    if s.lowEvery > 0 and bigTurn % s.lowEvery == 0 then
        return "greenLow"
    end
    if midDue then
        midDue = false
        if B.level > B.MID then
            return "greenMid"
        end
    end
    return "greenHigh"
end

-- Where the current (or last) round is in the full cycle, and the cycle's length: the round
-- order repeats every 4 x lcm(vendorEvery, midEvery, lowEvery) rounds (each 4: two Rare+, one
-- goods or vendor, one big gear round), so every kind of round runs once a cycle. nil while
-- the filters are off or no round has started.
function B.cycle()
    local s = ns.db.settings
    if s.browseFilters ~= 1 or B.ignored or turn == 0 then
        return nil
    end
    local function gcd(a, b)
        while b > 0 do
            a, b = b, a % b
        end
        return a
    end
    local n = 1
    for _, k in ipairs({ s.vendorEvery, s.midEvery, s.lowEvery }) do
        k = math.floor(k)
        if k > 0 then
            n = n / gcd(n, k) * k
        end
    end
    n = 4 * n
    return (turn - 1) % n + 1, n
end

-- After a full greenHigh round: keep it near 10 s by moving its lowest level 5 at a time
-- (unless the greenLevel setting fixes it).
local function tuneLevel(secs)
    local fixed = ns.db.settings.greenLevel
    if fixed > 0 then
        B.level = fixed
        return
    end
    if secs > B.TARGET[2] and B.level < B.LEVELS[2] then
        B.level = B.level + 5
    elseif secs < B.TARGET[1] and B.level > B.LEVELS[1] then
        B.level = B.level - 5
    end
    ns.db.greenLevel = B.level
end
B.tuneLevel = tuneLevel

-- The required level range of a round kind: minLevel, maxLevel (nil: open).
local function levelsOf(kind)
    local l = B.KINDS[kind].levels
    if l == "high" then
        return B.level, nil
    elseif l == "mid" then
        return B.MID, B.level - 1
    elseif l == "low" then
        local from = ns.db.settings.greenLowFrom or 1
        return from > 1 and from or nil, math.min(B.level, B.MID) - 1
    elseif l == "band" then
        local b = B.bands.queue[1]
        return b[1], b[2]
    end
end
B.levelsOf = levelsOf

-- Rounds wait for: Start, the open AH, no full-scan answer awaited (searches then can stop it
-- coming), no purchase or quote, no other search queued, and a fresh top deal (keeping it fresh
-- comes first). Candidates from a full scan don't hold rounds up: they are checked between
-- pages and between rounds. While the answer is read, rounds run unless a read was ever spoiled.
local function canStart()
    if not (ns.running and A.open) or gt() < nextRound or ns.Buy.busy() then
        return false
    end
    local st = ns.Scan.state
    if st == "waiting" or (st == "reading" and ns.db.noBrowseWhileReading) then
        return false
    end
    if A.pending() > 0 then
        return false
    end
    local top = ns.Deals.top()
    return not top or ns.Deals.age(top) <= ns.Deals.topInterval()
end

local function stop(why, full)
    if round then
        if round.cycleAfter then
            ns.db.cycle = round.cycleAfter -- the cycle position this round leaves (B.load)
        end
        checkSlot, lastRoundEnd = true, gt()
        if round.startup then
            startupLeft = math.max(0, startupLeft - 1)
        end
        roundsSinceStart = roundsSinceStart + 1
        if roundsSinceStart == 1 then
            ns.startupMark("round 1 done", round.kind .. (full and "" or (", stopped: " .. tostring(why))))
        elseif roundsSinceStart == 2 then
            ns.startupMark("round 2 done", round.kind .. (full and "" or (", stopped: " .. tostring(why))))
        end
    end
    if round and full and round.kind == "goods" then
        ns.API.bump() -- ForeverSniperAPI: a goods round's prices
    end
    if round and full then
        B.last = { kind = round.kind, secs = gt() - round.started, items = round.items, found = round.found,
            at = time(), pages = round.pages, ids = round.nIds, queueWait = round.queueWait,
            answerWait = round.answerWait, throttleWait = round.throttleWait,
            keyLookups = V.lookups.key - round.keyAt, keyMisses = V.lookups.keyMiss - round.keyMissAt,
            loads = ns.loads.asked - round.loadsAt }
        if B.KINDS[round.kind].gear then
            B.censusBy[round.kind] = { rows = round.census, total = round.items, pages = round.pages,
                secs = B.last.secs, at = time(), level = round.level }
        end
        if round.kind == "vendor" and full then
            -- Greys in vendor rounds: their share of rows (so roughly of pages and time).
            local g, q = B.vendorRows, round.vq or {}
            g.rounds, g.rows, g.pages, g.secs = g.rounds + 1, g.rows + round.items, g.pages + round.pages, g.secs + B.last.secs
            for _, b in ipairs({ "grey", "white", "other", "unknown" }) do
                g[b] = g[b] + (q[b] or 0)
            end
            g.greysAsked = ns.db.settings.vendorGreys == 1
        end
        if round.kind == "greenLow" and full then
            -- Greens at levels 1-20 (cached items only): their share of the round's rows, and so
            -- roughly of its pages and time (/snipe report).
            local g = B.lowGreens
            g.rounds, g.rows, g.known = g.rounds + 1, g.rows + round.items, g.known + round.lvKnown
            g.low, g.pages, g.secs = g.low + (round.lowRows or 0), g.pages + round.pages, g.secs + B.last.secs
        end
        if round.kind == "greenHigh" then
            tuneLevel(B.last.secs)
        end
        if round.kind == "band" and B.bands then
            local b = table.remove(B.bands.queue, 1)
            B.bands.results[#B.bands.results + 1] = { lo = b[1], hi = b[2], rows = round.items, items = round.nIds,
                pages = round.pages, secs = B.last.secs, throttle = round.throttleWait }
            B.bands.tries = 0
            if not B.bands.queue[1] then
                B.bands.done = time()
                if B.bands.report then
                    B.bandReport(B.bands.report)
                end
            end
        end
        B.lastBy[round.kind] = B.last
        B.rounds = (B.rounds or 0) + 1
    elseif round then
        -- A round that ended early: why, and how far it got (shown in the window and /snipe status).
        B.lastStop = { kind = round.kind, why = why or "?", items = round.items, secs = gt() - round.started, at = time() }
        B.stopped = (B.stopped or 0) + 1
        if round.kind == "band" and B.bands then
            -- cut short (your own search, a closed AH ...): the same band again, a few times at most
            B.bands.tries = (B.bands.tries or 0) + 1
            if B.bands.tries >= B.BAND_TRIES or why == "level filter ignored" or why == "filters ignored" then
                B.bands.failed = why or "?"
                B.bands.queue = {}
                if B.bands.report then
                    B.bands.report("level census stopped: " .. B.bands.failed)
                end
            end
        end
    end
    round = nil
    nextRound = gt() + B.GAP
end

local function onPage(res, why, req)
    if not round then
        return
    end
    -- Where the round's time goes: waiting to send each page, and waiting for its answer.
    if req and req.sentAt then
        round.pages = round.pages + 1
        round.queueWait = round.queueWait + (req.sentAt - req.queuedAt)
        round.throttleWait = round.throttleWait + (req.throttled or 0)
        round.answerWait = round.answerWait + (req.answeredAt - req.sentAt)
    end
    if not res then
        return stop(why)
    end
    local day = D.today()
    local s = ns.db.settings
    local kind = B.KINDS[round.kind]
    local inClass
    if kind.classes then
        inClass = {}
        for _, c in ipairs(kind.classes) do
            inClass[c] = true
        end
    end
    for _, r in ipairs(res.new) do
        local key = r.itemKey
        local id = key and key.itemID
        local price = r.minPrice
        if id and price and price > 0 then
            round.items = round.items + 1
            if not round.ids[id] then
                round.ids[id] = true
                round.nIds = round.nIds + 1
            end
            if (key.itemLevel or 0) > 0 then
                ns.Deals.learnKey(id, key)
            end
            if round.kind == "vendor" then
                local q = qualityOf(key)
                round.vq = round.vq or { grey = 0, white = 0, other = 0, unknown = 0 }
                local b = q == 0 and "grey" or q == 1 and "white" or q and "other" or "unknown"
                round.vq[b] = round.vq[b] + 1
            end
            -- The gear census (/snipe census): rows per item and the versions it is listed under.
            noteCensus(round, id, key)
            if round.minLv or round.maxLv then
                -- Is the server honouring the level filter? Only items already in the client's
                -- cache: asking about any other item would send a request to the server.
                local cached = C_Item and C_Item.IsItemDataCachedByID
                local name, req
                if cached and cached(id) then
                    local get = C_Item.GetItemInfo or GetItemInfo
                    V.lookups.info = V.lookups.info + 1
                    name, _, _, _, req = get(id)
                end
                if name and req then
                    round.lvKnown = round.lvKnown + 1
                    if req <= B.LOW_GREENS then
                        round.lowRows = (round.lowRows or 0) + 1
                    end
                    if (round.minLv and req < round.minLv) or (round.maxLv and req > round.maxLv) then
                        round.lvOutside = round.lvOutside + 1
                    end
                end
            end
            if inClass then
                -- Is the server honouring the category filter? (instant: no item load needed)
                local c = classOf(id)
                if c then
                    round.known = round.known + 1
                    if not inClass[c] then
                        round.outside = round.outside + 1
                    end
                end
            end
            -- A gear version: priced by its suffix's name. A version not named yet is judged against
            -- the item's cheapest priced version, else only by its vendor and disenchant value.
            local pk = V.browseKey(key)
            if pk then
                B.suffixKnown = (B.suffixKnown or 0) + (pk ~= id and 1 or 0)
            else
                B.suffixUnknown = (B.suffixUnknown or 0) + 1
            end
            local listed = type(r.totalQuantity) == "number" and r.totalQuantity > 0 and r.totalQuantity or nil
            if round.kind == "goods" then
                ns.API.noteBrowse(id, price) -- ForeverSniperAPI (commodities only)
            end
            if judgeRow(id, key, pk, price, round.kind, day, listed) then
                round.found = round.found + 1
            elseif B.HOLD_KINDS[round.kind] and ns.db.vendor[id] == nil and B.holdCount < B.HOLD_MAX then
                -- Not loaded yet, so no vendor price (nor quality): judged again when it loads.
                if not held[id] then
                    B.holdCount, B.holdStats.held = B.holdCount + 1, B.holdStats.held + 1
                end
                held[id] = { key = key, pk = pk, price = price, kind = round.kind, at = gt(), listed = listed }
                ns.requestLoad(id)
            end
        end
    end
    round.seen = res.total
    if round.known >= B.IGNORED_MIN and round.outside > round.known * B.IGNORED_SHARE then
        -- The filter came back ignored: rounds go unfiltered (the whole house) from now on.
        B.ignored = ("%d of %d rows outside %s"):format(round.outside, round.known, round.kind)
        ns.print("browse filters seem to be ignored by the server (" .. B.ignored .. "): browsing everything")
        return stop("filters ignored")
    end
    if round.lvKnown >= B.IGNORED_MIN and round.lvOutside > round.lvKnown * B.IGNORED_SHARE then
        B.levelsIgnored = ("%d of %d rows outside levels %s-%s"):format(round.lvOutside, round.lvKnown,
            round.minLv or 1, round.maxLv or 60)
        ns.print("browse level filter seems ignored (" .. B.levelsIgnored .. "): greens go in one round")
        return stop("level filter ignored")
    end
    if res.full then
        return stop(nil, true)
    end
    A.request({ more = true, purpose = "browse", round = round.id, seen = round.seen, cb = onPage }, true)
    -- A round can outlast the top deal's freshness (recheckAge): its re-check goes in before the
    -- next page, so a Buy next press never waits for one.
    -- Otherwise one waiting candidate from the full scan, best profit first.
    -- Priority candidates (Rare+ or greenHigh rounds, high expected profit) go before the next
    -- page, up to PRIORITY_PER_PAGE of them; otherwise one candidate, best profit first.
    local due = ns.Deals.topDue()
    if due then
        ns.Deals.checkTop(due)
    end
    local n = 0
    while n < B.PRIORITY_PER_PAGE and ns.Deals.checkQuick(true) do
        n = n + 1
    end
    if n == 0 and not due then
        ns.Deals.checkQuick()
    end
end

-- How often each kind of round actually starts: [kind] = { n, first, last } (GetTime).
B.kindSeen = {}
-- The request counters at the start of this cycle (round 1 of N) and the last full cycle's totals.
B.cycleNow, B.lastCycle = nil, nil

local function counters()
    local c = A.counters()
    c.keyNames = V.lookups.key
    c.loads = ns.loads.asked
    c.fullScans = ns.Scan.calls or 0
    c.skipped = ns.Deals.skipped or 0
    c.topChecks = ns.Deals.topChecks
    return c
end

local function minus(a, b)
    local d = {}
    for k, v in pairs(a) do
        d[k] = v - (b[k] or 0)
    end
    return d
end

-- What a cycle cost: { at, rounds, sum } (sum: counter differences), now or for the last one.
function B.cycleCost()
    local now
    if B.cycleNow then
        now = { secs = gt() - B.cycleNow.at, rounds = B.cycleNow.rounds, sum = minus(counters(), B.cycleNow.c) }
    end
    return B.lastCycle, now
end

local function noteRound(kind, startup)
    local ks = B.kindSeen[kind]
    if not ks then
        ks = { n = 0, first = gt() }
        B.kindSeen[kind] = ks
    end
    ks.n, ks.last = ks.n + 1, gt()
    local pos = not startup and B.cycle()
    if pos == 1 then
        local c = counters()
        if B.cycleNow then
            B.lastCycle = { secs = gt() - B.cycleNow.at, rounds = B.cycleNow.rounds, sum = minus(c, B.cycleNow.c) }
        end
        B.cycleNow = { at = gt(), c = c, rounds = 0 }
    end
    if B.cycleNow then
        B.cycleNow.rounds = B.cycleNow.rounds + 1
    end
end

function B.step()
    if B.holdCount > 0 then
        expireHeld()
    end
    if round or not canStart() then
        return
    end
    nextId = nextId + 1
    local kind, startup = nextKind()
    local after = not startup and { turn = turn, goods = goodsTurn, big = bigTurn, mid = midDue } or nil
    local k = B.KINDS[kind]
    local fixed = ns.db.settings.greenLevel
    if fixed > 0 then
        B.level = fixed
    end
    local minLv, maxLv = levelsOf(kind)
    round = { id = nextId, kind = kind, seen = 0, started = gt(), items = 0, found = 0, pages = 0, ids = {},
        nIds = 0, queueWait = 0, answerWait = 0, throttleWait = 0, known = 0, outside = 0,
        census = B.newCensus(kind),
        keyAt = V.lookups.key, keyMissAt = V.lookups.keyMiss, loadsAt = ns.loads.asked,
        minLv = minLv, maxLv = maxLv, lvKnown = 0, lvOutside = 0, level = minLv or maxLv, startup = startup,
        cycleAfter = after }
    ns.startupMark("round 1 started", kind)
    noteRound(kind, startup)
    local quality = k.quality
    if kind == "vendor" and ns.db.settings.vendorGreys == 0 then
        quality = { "CommonQuality" } -- greys left to the full scan
    end
    A.request({ all = true, purpose = "browse", round = round.id, seen = 0, filters = qualityFilters(quality),
        classes = classFilters(k.classes), minLevel = minLv, maxLevel = maxLv, cb = onPage })
end

-- /snipe filtertest: does the server honour the browse filters? Two queries, the first page
-- of each (cheapest first, so greys and whites would show at once):
--   1. Uncommon and above only: no grey or white rows may come back.
--   2. Weapons and armour only: no other category may come back.
function B.filterTest(report)
    local tests = {}
    local q = qualityFilters(UNCOMMON_UP)
    if #q == 0 then
        report("filter test: this client has no Enum.AuctionHouseFilter quality values")
    else
        tests[#tests + 1] = { name = "Uncommon and above only", filters = q, minQ = 2 }
    end
    tests[#tests + 1] = { name = "weapons and armour only", classes = { 2, 4 } }
    local i = 0
    local function nextTest()
        i = i + 1
        local t = tests[i]
        if not t then
            return
        end
        A.request({ all = true, purpose = "filter test", round = "filtertest", seen = 0, filters = t.filters or {},
            classes = classFilters(t.classes), cb = function(res, why)
                if not res then
                    report(("filter test, %s: %s"):format(t.name, tostring(why)))
                    return nextTest()
                end
                local ids = {}
                for _, r in ipairs(res.new) do
                    if r.itemKey and r.itemKey.itemID then
                        ids[#ids + 1] = r.itemKey
                    end
                end
                -- Item qualities may not be loaded yet: ask for them and count again (5 tries, 2 s apart).
                local tries = 0
                local function tally()
                    tries = tries + 1
                    local n, bad, unknown, worst = #ids, 0, 0, nil
                    local inClass = {}
                    for _, c in ipairs(t.classes or {}) do
                        inClass[c] = true
                    end
                    for _, key in ipairs(ids) do
                        local v
                        if t.minQ then
                            v = qualityOf(key)
                            if v and v < t.minQ then
                                bad = bad + 1
                                worst = worst or key.itemID
                            end
                        else
                            v = classOf(key.itemID)
                            if v and not inClass[v] then
                                bad = bad + 1
                                worst = worst or key.itemID
                            end
                        end
                        if not v then
                            unknown = unknown + 1
                            ns.requestLoad(key.itemID, true)
                        end
                    end
                    local known = n - unknown
                    if bad == 0 and n > 0 and known < n * 0.9 and tries < 5 and C_Timer and C_Timer.After then
                        return C_Timer.After(2, tally) -- too few known to judge yet
                    end
                    local verdict = n == 0 and "|cffffcc00no rows: can't tell|r"
                        or bad > 0 and ("|cffff4040IGNORED|r (first offender: item %d)"):format(worst)
                        or known >= n * 0.5 and "|cff40ff40honoured|r"
                        or "|cffffcc00too few items known to tell: run it again in a minute|r"
                    report(("filter test, %s: %d rows on the first page, %d outside the filter, %d not known: %s")
                        :format(t.name, n, bad, unknown, verdict))
                end
                tally()
                nextTest()
            end }, true)
    end
    nextTest()
end

-- A census entry's levels or suffixes as a set (one is kept as a plain field: see the round).
local function setOf(e, one, many)
    return e[many] or { [e[one]] = true }
end

-- /snipe census: the last gear round's rows by quality and, for greens, by required level,
-- with each group's page count and time at the round's own pace, and the median disenchant
-- value of the greens in each level range. Also how one item's versions differ (item level,
-- random suffix). Items not loaded yet are asked for: run it again a few seconds later.
-- The gear census: the latest round of each gear kind merged (the split rounds together
-- cover all Uncommon-and-above gear), else the latest unfiltered round.
function B.mergedCensus()
    local kinds = { "rare", "greenHigh", "greenMid", "greenLow", "greens" }
    local c, names = { rows = {}, total = 0, pages = 0, secs = 0 }, {}
    for _, kind in ipairs(kinds) do
        local k = B.censusBy[kind]
        if k then
            names[#names + 1] = kind
            for id, e in pairs(k.rows) do
                local m = c.rows[id]
                if not m then
                    m = { rows = 0, levels = {}, suffixes = {}, key = e.key, green = e.green, range = e.range,
                        rareUp = e.rareUp }
                    c.rows[id] = m
                end
                m.rows = m.rows + e.rows
                for l in pairs(setOf(e, "lv", "levels")) do
                    m.levels[l] = true
                end
                for x in pairs(setOf(e, "sf", "suffixes")) do
                    m.suffixes[x] = true
                end
            end
            c.total, c.pages, c.secs = c.total + k.total, c.pages + k.pages, c.secs + k.secs
        end
    end
    if #names == 0 then
        local k = B.censusBy.all
        if not k then
            return nil
        end
        names[1] = "all"
        c = { rows = k.rows, total = k.total, pages = k.pages, secs = k.secs }
    end
    c.kind = table.concat(names, " + ")
    return c
end

function B.censusReport(report)
    local c = B.mergedCensus()
    if not c then
        return report("census: no gear round has finished yet this session (press Start and wait for one)")
    end
    local perPage = c.total / math.max(1, c.pages)
    local secPage = c.secs / math.max(1, c.pages)
    local function cost(rows)
        local pages = math.ceil(rows / perPage)
        return ("%d rows, %d pages, ~%.0fs"):format(rows, pages, pages * secPage)
    end
    local get = C_Item and C_Item.GetItemInfo or GetItemInfo
    local day = D.today()
    local byQ = { 0, 0, 0 } -- uncommon, rare, epic and above
    local greens = {} -- level range start -> { rows, items, de = { values } }
    local unknownRows, unknownItems, items, multiLevel, multiSuffix = 0, 0, 0, 0, 0
    local byRange, notLoaded = {}, 0 -- greens not loaded yet, by their round's level range
    local rareUpRows, rareUpItems = 0, 0 -- Rare and above (the rare round's filter), quality not loaded
    local examples = {}
    for id, e in pairs(c.rows) do
        items = items + 1
        local nl, ns_ = 0, 0
        for _ in pairs(setOf(e, "lv", "levels")) do
            nl = nl + 1
        end
        for _ in pairs(setOf(e, "sf", "suffixes")) do
            ns_ = ns_ + 1
        end
        if ns_ > 1 then
            multiSuffix = multiSuffix + 1
        end
        local name, _, q, _, req = get(id)
        local ki = e.key and C_AuctionHouse and C_AuctionHouse.GetItemKeyInfo and C_AuctionHouse.GetItemKeyInfo(e.key)
        q = q or (ki and ki.quality) -- the AH's own cache often knows the quality first
        if nl > 1 then
            multiLevel = multiLevel + 1
            if #examples < 3 then
                local lv = {}
                for l in pairs(setOf(e, "lv", "levels")) do
                    lv[#lv + 1] = l
                end
                table.sort(lv)
                examples[#examples + 1] = (name or ("item " .. id)) .. ": " .. table.concat(lv, "/")
            end
        end
        if e.green then
            q = 2 -- the round's quality filter says so
        end
        if q == 2 and not req and e.range then
            -- not loaded: counted under its round's level range
            local g = byRange[e.range]
            if not g then
                g = { rows = 0, items = 0, de = {} }
                byRange[e.range] = g
            end
            g.rows, g.items = g.rows + e.rows, g.items + 1
            byQ[1] = byQ[1] + e.rows
            local v = V.de(id, day)
            if v then
                g.de[#g.de + 1] = v
            end
            notLoaded = notLoaded + 1
            ns.requestLoad(id)
        elseif not q and e.rareUp then
            -- the round's filter says Rare or above; which one needs the item (not asked: a load
            -- is a server request, and the split adds nothing the round's own count doesn't give)
            rareUpRows, rareUpItems = rareUpRows + e.rows, rareUpItems + 1
        elseif not q or (q == 2 and not req) then
            unknownRows, unknownItems = unknownRows + e.rows, unknownItems + 1
            ns.requestLoad(id)
        elseif q >= 2 then
            local qi = math.min(q, 4) - 1
            byQ[qi] = byQ[qi] + e.rows
            if q == 2 then
                req = req or 0
                local start = req <= 10 and 1 or math.floor((req - 1) / 5) * 5 + 1
                local g = greens[start]
                if not g then
                    g = { rows = 0, items = 0, de = {} }
                    greens[start] = g
                end
                g.rows, g.items = g.rows + e.rows, g.items + 1
                local v = V.de(id, day)
                if v then
                    g.de[#g.de + 1] = v
                end
            end
        end
    end
    report(("census of the last %s rounds: %d rows, %d items, %d pages in %.1fs (%.0f rows and %.2fs per page)")
        :format(c.kind, c.total, items, c.pages, c.secs, perPage, secPage))
    if unknownItems > 0 then
        report(("  %d items (%d rows) not loaded yet (asked the game for them)"):format(unknownItems, unknownRows))
    end
    report("  Uncommon: " .. cost(byQ[1]))
    local split = rareUpRows > 0 and (" (+%d rows of %d items Rare or above, quality not loaded)"):format(rareUpRows,
        rareUpItems) or ""
    report("  Rare: " .. cost(byQ[2]) .. split)
    report("  Epic and above: " .. cost(byQ[3]) .. split)
    report("  Rare and above: " .. cost(byQ[2] + byQ[3] + rareUpRows) .. (rareUpRows > 0
        and " (from the rare round's own filter)" or ""))
    local starts = {}
    for st in pairs(greens) do
        starts[#starts + 1] = st
    end
    table.sort(starts)
    report("  Uncommon by required level (rows, pages, time; median disenchant value of priced items):")
    for _, st in ipairs(starts) do
        local g = greens[st]
        local med = ns.Pricing.median(g.de)
        report(("    %d-%d: %s; %d items, DE %s (%d priced)%s"):format(st, st == 1 and 10 or st + 4, cost(g.rows),
            g.items, med and ns.money(med) or "-", #g.de, st == B.level and "  <- greenHigh starts here" or ""))
    end
    for range, g in pairs(byRange) do
        local med = ns.Pricing.median(g.de)
        report(("    %s (items not loaded yet, level from the round's filter): %s; %d items, DE %s (%d priced)")
            :format(range, cost(g.rows), g.items, med and ns.money(med) or "-", #g.de))
    end
    report(("  versions: %d of %d items listed with several random suffixes, %d with several item levels%s"):format(
        multiSuffix, items, multiLevel, #examples > 0 and (" (e.g. " .. table.concat(examples, "; ") .. ")") or ""))
    return unknownItems + notLoaded
end

-- /snipe census levels: one browse round per 5-level band of Uncommon weapons and armour
-- (41-45 ... 56-60), with the AH's own level filter, so each band's rows, pages and time are
-- measured, loaded items or not. The rounds run next, while the cycle waits (about 20-30 s).
function B.bandCensus(report)
    if ns.db.settings.browseFilters ~= 1 or B.ignored or B.levelsIgnored then
        return report("level census needs the browse filters (browseFilters 1, honoured by the server)")
    end
    local queue = {}
    for i, b in ipairs(B.BANDS) do
        queue[i] = { b[1], b[2] }
    end
    B.bands = { queue = queue, results = {}, started = time(), tries = 0, report = report }
    report("level census: 4 browse rounds (greens 41-45, 46-50, 51-55, 56-60) start next"
        .. (ns.running and A.open and "" or " once the AH is open and the sniper is started")
        .. "; results here and in /snipe report")
end

-- The level census's results, and the greenHigh round time each starting level would give.
function B.bandReport(report)
    local b = B.bands
    if not b then
        return report("level census: not run this session (/snipe census levels)")
    end
    local r = b.results
    if not b.done then
        return report(("level census: %d of %d bands measured%s"):format(#r, #r + #b.queue,
            b.failed and (", stopped: " .. b.failed) or ", the rest still to come"))
    end
    report(("level census of Uncommon weapons and armour by required level (AH level filter, %s ago):")
        :format(ns.ago and ns.ago(time() - b.done) or (time() - b.done .. "s")))
    for _, x in ipairs(r) do
        report(("  %d-%d: %d rows (%d items), %d pages, %.1fs (%.2fs per page)"):format(x.lo, x.hi, x.rows, x.items,
            x.pages, x.secs, x.secs / math.max(1, x.pages)))
    end
    -- greenHigh from each band's start up to 60, greenMid the bands below it
    for i, x in ipairs(r) do
        local hi, mid, rows = 0, 0, 0
        for j, y in ipairs(r) do
            if j >= i then
                hi, rows = hi + y.secs, rows + y.rows
            else
                mid = mid + y.secs
            end
        end
        report(("  greenHigh from %d: %d rows, ~%.0fs%s%s"):format(x.lo, rows, hi,
            i > 1 and ("; greenMid 41-" .. (x.lo - 1) .. " ~" .. ("%.0f"):format(mid) .. "s") or "",
            x.lo == B.level and "  <- now" or ""))
    end
end

function B.onClose()
    if round and round.startup then
        startupLeft = math.max(0, startupLeft - 1)
    end
    round = nil
end

B.qualityOf = qualityOf -- for tests

return B
