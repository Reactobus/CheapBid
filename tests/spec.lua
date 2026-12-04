-- Unit tests for CheapBids internal logic (loaded via the CheapBidsTest hook).
-- Run with: node tests/run.js

local fn        = CheapBidsTest.fn
local set, get  = CheapBidsTest.set, CheapBidsTest.get

local passed, failed = 0, 0
local function ok(cond, msg)
    if cond then passed = passed + 1
    else failed = failed + 1; print("  FAIL: " .. tostring(msg)) end
end
local function eq(a, b, msg)
    ok(a == b, (msg or "") .. "  (got " .. tostring(a) .. ", want " .. tostring(b) .. ")")
end

local OUTBID_FILTER = { bidMin = 1, bidMax = 99, buyMin = nil, buyMax = nil,
                        quality = nil, times = { [1] = true, [2] = true, [3] = true, [4] = true } }

-- The status lines only exist once the UI is built. Stand-ins make every message really
-- get formatted in the tests (the paths that skipped it hid ERR-0009).
local function textLine()
    return setmetatable({ SetText = function(self, t) self.text = t end },
                        { __index = function() return function() end end })
end
local statusLine = textLine()
set("statusFS", statusLine); set("actFS", textLine())

-- helper: build a bidder list and (re)read it into myBids
local function setBidder(list) MOCK.auctions.bidder = list end
local function lot(name, id, high, tl, owner)
    return { name = name, itemID = id, cnt = 1, buyout = 100, minBid = 10, minInc = 1,
             bidAmt = 20, high = high, timeLeft = tl, owner = owner or ("s" .. id) }
end

-- ===== CalcBid =====
eq(fn.CalcBid(100, 5, 0),  100, "CalcBid: no current bid -> minBid")
eq(fn.CalcBid(100, 5, 80), 85,  "CalcBid: current bid -> bid + increment")

-- ===== PassesFilter / TimeShown =====
set("filter", OUTBID_FILTER)
ok(fn.PassesFilter(50, 0)  == true,  "PassesFilter: 50c inside [1,99]")
ok(fn.PassesFilter(150, 0) == false, "PassesFilter: 150c above max 99")
ok(fn.PassesFilter(0, 0)   == false, "PassesFilter: 0c below min 1")
eq(fn.TimeShown(1), true, "TimeShown: bucket 1 enabled")
set("filter", { bidMin = 1, bidMax = 99, quality = nil, times = { [1] = false, [2] = true, [3] = true, [4] = true } })
eq(fn.TimeShown(1), false, "TimeShown: bucket 1 disabled")
set("filter", OUTBID_FILTER)

-- ===== my-bids: order (reds on top, shortest time first) + red auto-target =====
set("viewMode", "bids"); set("alwaysRedTarget", true); set("autoScanBids", true)
set("bidsDismissed", {}); set("selectedItem", nil)
setBidder({
    lot("A", 1, false, 4),   -- red, >12h
    lot("B", 2, true,  1),   -- green, <30m
    lot("C", 3, false, 1),   -- red, <30m
    lot("D", 4, false, 2),   -- red, 30m-2h
})
fn.ReadMyBids()
local mb = get("myBids")
eq(#mb, 4, "ReadMyBids: count")
eq(mb[1].name, "C", "order: red <30m on top")
eq(mb[2].name, "D", "order: red 30m-2h next")
eq(mb[3].name, "A", "order: red >12h next")
eq(mb[4].name, "B", "order: green last")
ok(get("selectedItem") and get("selectedItem").name == "C", "alwaysRedTarget: top red selected")

-- ===== dismissed lots stay hidden across refresh =====
local dis = {}; dis["3:1:100"] = true             -- C's key (itemID:cnt:buyout, no owner)
set("bidsDismissed", dis)
fn.ReadMyBids()
mb = get("myBids")
eq(#mb, 3, "dismissed: C skipped")
local seenC = false
for _, it in ipairs(mb) do if it.name == "C" then seenC = true end end
ok(not seenC, "dismissed: C absent from list")
set("bidsDismissed", {})

-- ===== selection preserved by _key across refresh =====
fn.ReadMyBids()                                   -- C,D,A,B again; selected C
set("selectedItem", get("myBids")[2])             -- D
fn.ReadMyBids()
ok(get("selectedItem") and get("selectedItem").name == "D", "selection preserved across refresh")

-- ===== RebidBidder: bid a red -> PlaceAuctionBid(bidder), remove, advance to next red =====
set("selectedItem", get("myBids")[1])             -- C (top red)
MOCK.bids = {}; MOCK.gt = MOCK.gt + 1
fn.RebidBidder(nil)
eq(#MOCK.bids, 1, "RebidBidder: one bid placed")
eq(MOCK.bids[1].listType, "bidder", "RebidBidder: bids the bidder list")
mb = get("myBids")
eq(#mb, 3, "RebidBidder: bid row removed")
ok(get("selectedItem") and get("selectedItem").name == "D", "RebidBidder: advanced to next red D")

-- ===== RebidBidder: alwaysRedTarget ON + green selected -> bids a RED, not the green =====
setBidder({ lot("C", 3, false, 1), lot("B", 2, true, 1) })   -- one red (C), one green (B)
fn.ReadMyBids()
set("selectedItem", get("myBids")[2])             -- B (green)
MOCK.bids = {}; MOCK.gt = MOCK.gt + 1
fn.RebidBidder(nil)
eq(#MOCK.bids, 1, "green selected + alwaysRedTarget: still bids a red")
mb = get("myBids")
local greenStill = false
for _, it in ipairs(mb) do if it.name == "B" then greenStill = true end end
ok(greenStill, "green B not consumed when a red exists")

-- ===== RebidBidder: alwaysRedTarget OFF + green selected -> no bid, no remove =====
set("alwaysRedTarget", false)
setBidder({ lot("B", 2, true, 1) })               -- only a green
fn.ReadMyBids()
set("selectedItem", get("myBids")[1])             -- B green
MOCK.bids = {}; MOCK.gt = MOCK.gt + 1
fn.RebidBidder(nil)
eq(#MOCK.bids, 0, "green + alwaysRedTarget OFF: no bid placed")
eq(#get("myBids"), 1, "green not removed on a no-op bid")
set("alwaysRedTarget", true)

-- ===== RejectBidderBid: internal auction error keeps the lot (restores from bidder list) =====
set("viewMode", "bids"); set("alwaysRedTarget", true); set("bidsDismissed", {})
setBidder({ lot("C", 3, false, 1) })              -- a still-outbid lot in the live bidder list
fn.ReadMyBids()
set("selectedItem", get("myBids")[1])
MOCK.bids = {}; MOCK.gt = MOCK.gt + 5
fn.RebidBidder(nil)
eq(#MOCK.bids, 1, "RebidBidder: bid placed")
eq(#get("myBids"), 0, "RebidBidder: row optimistically removed")
fn.RejectBidderBid()
eq(#get("myBids"), 1, "RejectBidderBid: still-outbid lot restored (not lost on error)")

-- ===== DismissRow (my-bids): marks dismissed + removes =====
set("viewMode", "bids"); set("bidsDismissed", {})
setBidder({ lot("C", 3, false, 1), lot("D", 4, false, 2) })
fn.ReadMyBids()
local target = get("myBids")[1]
fn.DismissRow(target)
ok(get("bidsDismissed")[target._key] == true, "DismissRow(bids): key marked dismissed")
eq(#get("myBids"), 1, "DismissRow(bids): row removed")

-- ===== >5g re-bid needs confirmation: no immediate bid, popup commit places it =====
set("viewMode", "bids"); set("alwaysRedTarget", true); set("bidsDismissed", {})
-- a red lot whose required re-bid is > 5g (bidAmt 6g + 1 inc = 6g 1c)
setBidder({ { name = "BIG", itemID = 99, cnt = 1, buyout = 100, minBid = 10, minInc = 1,
             bidAmt = 1500000, high = false, timeLeft = 1, owner = "s99" } })
fn.ReadMyBids()
set("selectedItem", get("myBids")[1])
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.RebidBidder(nil)
eq(#MOCK.bids, 0, ">5g re-bid: NOT placed immediately")
eq(#MOCK.popups, 1, ">5g re-bid: confirmation popup shown")
local p = MOCK.popups[1]
if p and p.data and p.data.commit then p.data.commit() end   -- player presses Accept
eq(#MOCK.bids, 1, ">5g re-bid: placed after confirm")
eq(MOCK.bids[1] and MOCK.bids[1].amount, 1500001, ">5g re-bid: bids the full required amount")

-- ===== <=5g re-bid still places immediately (no popup) =====
setBidder({ lot("C", 3, false, 1) })            -- eff = 20 + 1 = 21c, well under 5g
fn.ReadMyBids()
set("selectedItem", get("myBids")[1])
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.RebidBidder(nil)
eq(#MOCK.popups, 0, "small re-bid: no confirmation popup")
eq(#MOCK.bids, 1, "small re-bid: placed immediately")

-- ===== auto-target NEVER lands on a >5g lot (my bids): FirstRed + alwaysRedTarget =====
set("viewMode", "bids"); set("alwaysRedTarget", true); set("bidsDismissed", {}); set("selectedItem", nil)
setBidder({
    { name = "BIGRED",   itemID = 70, cnt = 1, buyout = 100, minBid = 10, minInc = 1, bidAmt = 1500000, high = false, timeLeft = 1, owner = "s70" }, -- red <30m, >5g
    { name = "SMALLRED", itemID = 71, cnt = 1, buyout = 100, minBid = 10, minInc = 1, bidAmt = 20,    high = false, timeLeft = 2, owner = "s71" }, -- red 30m-2h, cheap
})
fn.ReadMyBids()
ok(fn.FirstRed() and fn.FirstRed().name == "SMALLRED", "FirstRed: skips the >5g red, returns the cheap red")
ok(get("selectedItem") and get("selectedItem").name == "SMALLRED", "alwaysRedTarget: auto-select skips the >5g red")

-- ===== all reds >5g: nothing auto-targeted; manual pick still goes through confirm =====
set("selectedItem", nil)
setBidder({ { name = "BIG1", itemID = 72, cnt = 1, buyout = 100, minBid = 10, minInc = 1, bidAmt = 1500000, high = false, timeLeft = 1, owner = "s72" } })
fn.ReadMyBids()
ok(fn.FirstRed() == nil, "FirstRed: nil when every red is >5g (none auto-targetable)")
ok(get("selectedItem") == nil, "alwaysRedTarget: no auto-select when all reds are >5g")
set("selectedItem", get("myBids")[1])             -- manual pick of the big red
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.RebidBidder(nil)
eq(#MOCK.bids, 0, "manual >5g pick: not placed immediately")
eq(#MOCK.popups, 1, "manual >5g pick: confirmation popup shown")

-- ===== SCAN view: a >5g bid asks to confirm, never auto-places (regression: 7g) =====
set("viewMode", "scan")
set("filter", { bidMin = 1, bidMax = nil, buyMin = nil, buyMax = nil, quality = nil,
                times = { [1] = true, [2] = true, [3] = true, [4] = true } })
-- live snapshot lot whose effective bid is 7g; cheapItems entry points at idx 1
MOCK.auctions.list = { { name = "GOLD7", itemID = 200, cnt = 1, buyout = 0, minBid = 1500000, minInc = 1, bidAmt = 0, high = false } }
local scanItem = { name = "GOLD7", itemID = 200, cnt = 1, buyout = 0, bid = 1500000, idx = 1 }
set("cheapItems", { scanItem })
set("selectedItem", scanItem)
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.BidItem(scanItem)
eq(#MOCK.bids, 0, "scan >5g: NOT placed immediately (no money spent)")
eq(#MOCK.popups, 1, "scan >5g: confirmation popup shown")
local sp = MOCK.popups[1]
if sp and sp.data and sp.data.commit then sp.data.commit() end   -- player presses Accept
eq(#MOCK.bids, 1, "scan >5g: placed only after confirm")
eq(MOCK.bids[1] and MOCK.bids[1].listType, "list", "scan >5g: bids the live snapshot list")
eq(MOCK.bids[1] and MOCK.bids[1].amount, 1500000, "scan >5g: amount = 7g")

-- ===== SCAN view: a cheap bid still places immediately (no popup) =====
MOCK.auctions.list = { { name = "CHEAP", itemID = 201, cnt = 1, buyout = 0, minBid = 50, minInc = 1, bidAmt = 0, high = false } }
local smallItem = { name = "CHEAP", itemID = 201, cnt = 1, buyout = 0, bid = 50, idx = 1 }
set("cheapItems", { smallItem })
set("selectedItem", smallItem)
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.BidItem(smallItem)
eq(#MOCK.popups, 0, "scan small: no confirmation popup")
eq(#MOCK.bids, 1, "scan small: placed immediately")

-- ===== Price protection OFF: >5g bids place immediately, no popup; >5g red targetable =====
set("priceProtect", false)
-- scan path: 7g bid places with no confirmation
set("viewMode", "scan")
set("filter", { bidMin = 1, bidMax = nil, buyMin = nil, buyMax = nil, quality = nil,
                times = { [1] = true, [2] = true, [3] = true, [4] = true } })
MOCK.auctions.list = { { name = "GOLD7", itemID = 200, cnt = 1, buyout = 0, minBid = 1500000, minInc = 1, bidAmt = 0, high = false } }
local bigItem = { name = "GOLD7", itemID = 200, cnt = 1, buyout = 0, bid = 1500000, idx = 1 }
set("cheapItems", { bigItem }); set("selectedItem", bigItem)
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.BidItem(bigItem)
eq(#MOCK.popups, 0, "protection OFF: >5g scan bid shows NO popup")
eq(#MOCK.bids, 1, "protection OFF: >5g scan bid placed immediately")
-- my-bids path: a >5g red is now auto-targetable
set("viewMode", "bids"); set("alwaysRedTarget", true); set("bidsDismissed", {})
setBidder({ { name = "BIGRED", itemID = 70, cnt = 1, buyout = 100, minBid = 10, minInc = 1, bidAmt = 1500000, high = false, timeLeft = 1, owner = "s70" } })
fn.ReadMyBids()
ok(fn.FirstRed() and fn.FirstRed().name == "BIGRED", "protection OFF: a >5g red IS auto-targetable")
set("priceProtect", true)   -- restore the default for any later tests

-- ===== market-based price protection (ProtectThreshold / IsBig / NeedsConfirm) =====
set("priceProtect", true); set("priceDB", {}); set("priceCount", {})
-- unpriced item -> flat 100g fallback
eq(fn.ProtectThreshold({ itemID = 700, cnt = 1 }), 100 * 10000, "protect: unpriced -> 100g fallback")
ok(fn.NeedsConfirm({ itemID = 700, cnt = 1 }, 101 * 10000) == true,  "protect: 101g on unpriced -> confirm")
ok(fn.NeedsConfirm({ itemID = 700, cnt = 1 }, 99 * 10000) == false,  "protect: 99g on unpriced -> no confirm")
-- priced with >=2 lots: ceiling = 70% of unit * stack
set("priceDB", { [800] = 10000 }); set("priceCount", { [800] = 3 })   -- 1g/unit, 3 lots -> reliable
eq(fn.ProtectThreshold({ itemID = 800, cnt = 2 }), 0.70 * 10000 * 2, "protect: 70% of unit*stack (2 items)")
ok(fn.NeedsConfirm({ itemID = 800, cnt = 1 }, 8000) == true,  "protect: 80c > 70c (70% of 1g) -> confirm")
ok(fn.NeedsConfirm({ itemID = 800, cnt = 1 }, 6000) == false, "protect: 60c < 70c -> no confirm")
ok(fn.IsBig({ itemID = 800, cnt = 1, bid = 8000 }) == true,   "protect: IsBig above market ceiling")
ok(fn.IsBig({ itemID = 800, cnt = 1, bid = 6000 }) == false,  "protect: not big below market ceiling")
-- priced but only ONE lot -> cannot estimate -> 100g fallback (not 70%)
set("priceDB", { [900] = 10000 }); set("priceCount", { [900] = 1 })
eq(fn.ProtectThreshold({ itemID = 900, cnt = 1 }), 100 * 10000, "protect: single lot -> 100g fallback, not 70%")
-- protection OFF -> never confirms, never big, whatever the amount
set("priceProtect", false)
ok(fn.NeedsConfirm({ itemID = 700, cnt = 1 }, 500 * 10000) == false, "protect OFF: never confirms")
ok(fn.IsBig({ itemID = 700, cnt = 1, bid = 500 * 10000 }) == false,  "protect OFF: never big")
set("priceProtect", true); set("priceDB", {}); set("priceCount", {})

-- ===== rarity sort: highest quality on top (descending) =====
set("viewMode", "scan")
set("sortKey", "rarity"); set("sortAsc", false)
set("cheapItems", {
    { name = "common", q = 1, bid = 1, buyout = 1 },
    { name = "epic",   q = 4, bid = 1, buyout = 1 },
    { name = "rare",   q = 3, bid = 1, buyout = 1 },
})
fn.SortItems()
local rs = fn.ActiveList()
eq(rs[1].name, "epic",   "rarity: epic on top (descending)")
eq(rs[2].name, "rare",   "rarity: rare in the middle")
eq(rs[3].name, "common", "rarity: common last")

-- ===== ItemLink: a real chat-insertable hyperlink (shift-click), or nil =====
local LNK = "|cffff0000|Hitem:555|h[Boom]|h|r"
eq(fn.ItemLink({ link = LNK }), LNK, "ItemLink: uses an existing it.link")
ok(fn.ItemLink({ itemID = 123 }) and fn.ItemLink({ itemID = 123 }):find("Hitem:123"),
   "ItemLink: resolves a link from itemID")
eq(fn.ItemLink({ name = "x" }), nil, "ItemLink: nil when only a name (no link/itemID)")

-- ===== Auc min price DB + Perfect sort + price tooltip =====
set("priceDB", {}); set("scanPriceDB", {})
MOCK.auctions.list = {
    { name = "A", itemID = 500, cnt = 1, buyout = 1000, minBid = 1, bidAmt = 0 },   -- unit 1000
    { name = "B", itemID = 500, cnt = 5, buyout = 2500, minBid = 1, bidAmt = 0 },   -- unit 500  (min)
    { name = "C", itemID = 500, cnt = 2, buyout = 3000, minBid = 1, bidAmt = 0 },   -- unit 1500
    { name = "D", itemID = 600, cnt = 1, buyout = 0,    minBid = 1, bidAmt = 0 },   -- no buyout -> skip
}
local pcache = {}
for i = 1, 4 do fn.ReadIndexInto(pcache, i, true) end
local pdb = get("scanPriceDB")
eq(pdb[500], 500, "priceDB: lowest per-unit buyout for item 500")
eq(pdb[600], nil, "priceDB: buyout=0 lot not recorded")
-- scan-only accumulation: a page read (no storeIdx) must NOT touch the market DB
set("scanPriceDB", {})
fn.ReadIndexInto({}, 1)
eq(next(get("scanPriceDB")), nil, "priceDB: page scan (no storeIdx) records nothing")

set("priceDB", pdb)
eq(fn.AucUnit({ itemID = 500 }), 500, "AucUnit: per-unit market price from DB")
eq(fn.AucUnit({ itemID = 999 }), nil, "AucUnit: unknown item -> nil")

-- price tooltip: Auctionator-style double line (gold label left, price right);
-- per-item by default, whole stack while SHIFT is held
local function priceTip(id, stack)
    local t = { lines = {} }
    function t:GetItem() return "x", "|Hitem:" .. id .. ":0|h[x]|h" end
    function t:AddDoubleLine(l, r) self.lines[#self.lines + 1] = { l = l, r = r } end
    function t:Show() end
    t.cbStack = stack
    return t
end
MOCK.shift = false
local tp = priceTip(500)
fn.PriceTip(tp)
eq(#tp.lines, 1, "priceTip: one double line for a known item")
eq(tp.lines[1].l, "Auc min", "priceTip: plain label without shift")
ok(tp.lines[1].r and tp.lines[1].r:find("5"), "priceTip: price on the right side (500c -> 5s)")
fn.PriceTip(tp)
eq(#tp.lines, 1, "priceTip: guard prevents a duplicate line")
local tpU = priceTip(999)
fn.PriceTip(tpU)
eq(#tpU.lines, 0, "priceTip: unknown item shows nothing")
-- DEFAULT (no Shift) = per unit, even with a context count; SHIFT = the context stack
MOCK.shift = false
local tpDef = priceTip(500, 4)
fn.PriceTip(tpDef)
eq(tpDef.lines[1].l, "Auc min", "priceTip: DEFAULT is per-unit even with a context count")
ok(tpDef.lines[1].r:find("5", 1, true) and not tpDef.lines[1].r:find("20", 1, true),
   "priceTip: default amount = unit price (5s)")
MOCK.shift = true
local tpS = priceTip(500, 4)
fn.PriceTip(tpS)
ok(tpS.lines[1].l:find("|cff8080ff x4|r", 1, true), "priceTip: SHIFT shows the context count (blue x4)")
ok(tpS.lines[1].r:find("20", 1, true), "priceTip: SHIFT amount = unit x context (20s)")
-- SHIFT with a context count of 1 (recipe needs 1) -> no multiplier, just the unit price
local tp1 = priceTip(500, 1)
fn.PriceTip(tp1)
eq(tp1.lines[1].l, "Auc min", "priceTip: SHIFT with count 1 -> no x1 multiplier")
ok(tp1.lines[1].r:find("5", 1, true) and not tp1.lines[1].r:find("100", 1, true),
   "priceTip: count-1 amount is the unit price")
MOCK.shift = false

-- context-count extractors: what "x N" means per tooltip source (the crafting bug:
-- a recipe reagent must use the RECIPE count, like Auctionator's "x4")
_G.GetTradeSkillReagentInfo = function(skill, i) return "Bolt of Mageweave", "t", 4, 18 end
eq(fn.STACK_FROM.SetTradeSkillItem(1, 2), 4, "stack: tradeskill reagent -> recipe count")
eq(fn.STACK_FROM.SetTradeSkillItem(1, nil), nil, "stack: crafted item itself -> no forced count")
_G.GetCraftReagentInfo = function(c, i) return "Strange Dust", "t", 2, 9 end
eq(fn.STACK_FROM.SetCraftItem(1, 3), 2, "stack: craft reagent -> recipe count")
MOCK.auctions.list = { { name = "x", itemID = 500, cnt = 7, buyout = 1, minBid = 1, minInc = 1, bidAmt = 0 } }
eq(fn.STACK_FROM.SetAuctionItem("list", 1), 7, "stack: auction row -> lot size")
_G.GetTradeSkillReagentInfo = nil; _G.GetCraftReagentInfo = nil
ok(tpS.lines[1].r:find("20"), "priceTip: SHIFT prices the whole stack (500c x 4 = 20s)")
MOCK.shift = false
CheapBidsDB = CheapBidsDB or {}; CheapBidsDB.aucTip = false
local tpOff = priceTip(500)
fn.PriceTip(tpOff)
eq(#tpOff.lines, 0, "priceTip: options toggle off -> nothing")
CheapBidsDB.aucTip = nil

-- coin text: Auctionator's format (12px icons, space before icon, zero-padded under gold)
local ct = fn.AucCoinText(19125)                 -- 1g 91s 25c
ok(ct:find("UI-GoldIcon:12:12:0:0", 1, true), "coin: gold icon 12px, no offset")
ok(ct:find("1 |T", 1, true) == 1, "coin: space between number and icon")
ok(ct:find("91 |T", 1, true), "coin: silver kept two-digit")
ok(ct:find("25 |T", 1, true), "coin: copper kept two-digit")
local ct2 = fn.AucCoinText(10002)                -- 1g 00s 02c: zero-padding under gold
ok(ct2:find("00 |T", 1, true) and ct2:find("02 |T", 1, true), "coin: silver/copper zero-padded under gold")
local ct3 = fn.AucCoinText(25)                   -- bare copper: no padding, no silver segment
ok(ct3:find("25 |T", 1, true) == 1 and not ct3:find("SilverIcon", 1, true), "coin: bare copper stays unpadded, no silver")

-- Auc min column sorts by the displayed LOT value (unit x stack), not the per-unit price
set("viewMode", "scan")
set("priceDB", { [500] = 500, [600] = 1000 }); set("priceCount", { [500] = 3, [600] = 3 })
set("sortKey", "aucmin"); set("sortAsc", false)
set("cheapItems", {
    { name = "unit1000x1", itemID = 600, cnt = 1,  bid = 1, buyout = 0 },   -- lot value 1000
    { name = "unit500x20", itemID = 500, cnt = 20, bid = 1, buyout = 0 },   -- lot value 10000 -> top
    { name = "nodata",     itemID = 999, cnt = 20, bid = 1, buyout = 0 },   -- unpriced -> bottom
})
fn.SortItems()
local ams = fn.ActiveList()
eq(ams[1].name, "unit500x20", "aucmin sort: 20-stack of a cheaper unit outranks one pricier unit")
eq(ams[2].name, "unit1000x1", "aucmin sort: single pricier unit second")
eq(ams[3].name, "nodata",     "aucmin sort: unpriced item sinks to the bottom")
set("priceDB", {}); set("priceCount", {})

-- ===== Dis. loot + buy: buyout < reagent EV minus the 5% cut -> profitable; buy = bid mechanism at buyout =====
-- fake Disenchant-module bridge: 800 -> EV 50s, 801 -> EV 1s, 802 -> known not DE-able,
-- 999 -> item info not cached yet (known=false, must NOT memoize a verdict)
CheapBidsPublic.DisenchantValue = function(id)
    if id == 999 then return nil, false end
    local EV = { [800] = 5000, [801] = 100 }
    return EV[id], true
end
eq(fn.DisProfit({ itemID = 800, cnt = 1, buyout = 2000 }), 2750, "disprofit: EV 50s - 5% cut - buyout 20s = 27s50c")
eq(fn.DisProfit({ itemID = 800, cnt = 2, buyout = 2000 }), 7500, "disprofit: EV and cut scale with the stack")
eq(fn.DisProfit({ itemID = 800, cnt = 1, buyout = 4750 }), 0, "disprofit: buyout = 95% of EV only breaks even")
eq(fn.DisProfit({ itemID = 800, cnt = 1, buyout = 4900 }), -150, "disprofit: cheaper than EV but a loss after the cut")
eq(fn.DisProfit({ itemID = 801, cnt = 1, buyout = 90 }), 5, "disprofit: EV 1s -> cut 5c")
CheapBidsPublic.DisenchantValue = function() return 1019, true end
eq(fn.DisProfit({ itemID = 803, cnt = 1, buyout = 900 }), 69, "disprofit: the cut rounds down (50.95c -> 50c)")
CheapBidsPublic.DisenchantValue = function(id)
    if id == 999 then return nil, false end
    local EV = { [800] = 5000, [801] = 100 }
    return EV[id], true
end
eq(fn.DisProfit({ itemID = 801, cnt = 1, buyout = 2000 }), -1905, "disprofit: negative when EV below buyout")
eq(fn.DisProfit({ itemID = 802, cnt = 1, buyout = 100 }), nil, "disprofit: not disenchantable -> nil")
eq(fn.DisProfit({ itemID = 800, cnt = 1, buyout = 0 }), nil, "disprofit: no buyout -> nil")
local uncached = { itemID = 999, cnt = 1, buyout = 100 }
eq(fn.DisProfit(uncached), nil, "disprofit: uncached item -> nil for now")
eq(uncached._dev, nil, "disprofit: uncached verdict NOT memoized (retry later)")

set("viewMode", "scan")
set("filter", { bidMin = 1, bidMax = 99, buyMin = nil, buyMax = nil, quality = nil,
                times = { [1] = true, [2] = true, [3] = true, [4] = true } })
local win  = { name = "win",  itemID = 800, cnt = 1, bid = 10, buyout = 2000, timeLeft = 4 }
local win2 = { name = "win2", itemID = 800, cnt = 1, bid = 10, buyout = 4700, timeLeft = 4 }  -- profit 50c
local thin = { name = "thin", itemID = 800, cnt = 1, bid = 10, buyout = 4900, timeLeft = 4 }  -- the cut eats the margin
local win3 = { name = "win3", itemID = 800, cnt = 2, bid = 10, buyout = 9000, timeLeft = 4 }  -- EV 2x5000, profit 5s
set("scanCache", {
    win,
    { name = "lose", itemID = 801, cnt = 1, bid = 10, buyout = 2000, timeLeft = 4 },
    { name = "none", itemID = 802, cnt = 1, bid = 10, buyout = 100,  timeLeft = 4 },
    win2,
    thin,
    win3,
    { name = "nobuy", itemID = 800, cnt = 1, bid = 10, buyout = 0,   timeLeft = 4 },
})
fn.ApplyDisLoot()                                  -- the button's path (not an auto re-apply)
local dl = fn.ActiveList()
eq(statusLine.text, "Dis. loot: 3 profitable of 7 (after the 5% auction cut).", "disloot: status line")
eq(#dl, 3, "disloot: only profitable lots listed")
eq(dl[1].name, "win",  "disloot: biggest profit on top")
eq(dl[2].name, "win3", "disloot: middle profit second")
eq(dl[3].name, "win2", "disloot: smallest profit last")

-- in the dis-loot view the "Bid" column IS the Dis. price: its sort ranks by EV x stack
set("sortKey", "bid"); set("sortAsc", false)
fn.SortItems()
dl = fn.ActiveList()
eq(dl[1].name, "win3", "disloot bid-column sort: 2-stack EV (1g) on top")
ok(dl[2].name == "win" and dl[3].name == "win2", "disloot bid-column sort: equal EVs tie-break by name")

-- and the "Auc min" column IS the Dis. profit: its sort ranks by EV x stack - buyout
set("sortKey", "aucmin"); set("sortAsc", false)
fn.SortItems()
dl = fn.ActiveList()
eq(dl[1].name, "win",  "disloot profit-column sort: 27s50c profit on top")
eq(dl[2].name, "win3", "disloot profit-column sort: 5s profit second")
eq(dl[3].name, "win2", "disloot profit-column sort: 50c profit last")

-- regression: the confirm-time walk-down advance must use BUY logic in this view.
-- A reagent-covered lot with a big BID used to be skipped by the bid-based IsBig,
-- while NextBuyable still targeted it -> the highlight hopped down and back up.
set("priceProtect", true)
set("priceDB", { [800] = 100 }); set("priceCount", { [800] = 5 })   -- market ceiling 70c: a 50s bid is "big"
local hopA = { name = "hopA", itemID = 800, cnt = 1, bid = 10,   buyout = 2000, timeLeft = 4 }
local hopB = { name = "hopB", itemID = 800, cnt = 1, bid = 5000, buyout = 2000, timeLeft = 4 }
local hopC = { name = "hopC", itemID = 800, cnt = 1, bid = 10,   buyout = 4700, timeLeft = 4 }
set("scanCache", { hopA, hopB, hopC })
fn.ApplyDisLoot(true)
eq(fn.ActiveList()[1].name, "hopA", "hop: profit order puts hopA first")
set("selectedItem", fn.ActiveList()[1])
fn.DismissRow(fn.ActiveList()[1])                   -- RemoveItem path = same advance as a confirmed buy
ok(get("selectedItem") and get("selectedItem").name == "hopB",
   "hop: advance lands on the big-bid but reagent-covered lot (no skip, no hopping)")
set("priceDB", {}); set("priceCount", {})

-- buy the top lot: same path as bid, amount = buyout, NO popup (reagents cover it).
-- the live lot's own bid is over the filter's 99c cap - buys must ignore the bid filter
MOCK.auctions.list = { { name = "win", itemID = 800, cnt = 1, buyout = 2000, minBid = 50000, minInc = 1, bidAmt = 0, high = false } }
win.idx = 1
set("selectedItem", win)
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.BuyItem(win)
eq(#MOCK.popups, 0, "buy: profitable lot buys with no popup")
eq(#MOCK.bids, 1, "buy: placed immediately")
eq(MOCK.bids[1] and MOCK.bids[1].amount, 2000, "buy: amount = the lot's buyout")
eq(MOCK.bids[1] and MOCK.bids[1].listType, "list", "buy: placed on the live list")

-- the player-facing case: reagents 10g, buyout 9g70s. Looked like +30s before the cut was
-- counted and was bought with no popup; it is a 20s loss, so the protection must ask
CheapBidsPublic.DisenchantValue = function() return 100000, true end
set("priceProtect", true); set("priceDB", {}); set("priceCount", {})
local savedDB = CheapBidsDB
CheapBidsDB = { protectFallback = 50000 }          -- no market price: ask above 5g
MOCK.auctions.list = { { name = "thin", itemID = 804, cnt = 1, buyout = 97000, minBid = 10, minInc = 1, bidAmt = 0, high = false } }
local thinBuy = { name = "thin", itemID = 804, cnt = 1, bid = 11, buyout = 97000, idx = 1, timeLeft = 4 }
eq(fn.DisProfit(thinBuy), -2000, "buy: 10g reagents, 9g70s buyout = 20s loss")
set("cheapItems", { thinBuy }); set("selectedItem", thinBuy)
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.BuyItem(thinBuy)
eq(#MOCK.bids, 0, "buy: thin-margin lot is not bought without asking (no money spent)")
eq(#MOCK.popups, 1, "buy: thin-margin lot goes through the normal price protection")
CheapBidsDB = savedDB
CheapBidsPublic.DisenchantValue = function(id)
    local EV = { [800] = 5000, [801] = 100 }
    return EV[id], true
end

-- an expensive lot with NO reagent cover asks for confirmation (protection ON)
set("priceProtect", true); set("priceDB", {}); set("priceCount", {})
MOCK.auctions.list = { { name = "big", itemID = 802, cnt = 1, buyout = 1500000, minBid = 10, minInc = 1, bidAmt = 0, high = false } }
local bigBuy = { name = "big", itemID = 802, cnt = 1, bid = 11, buyout = 1500000, idx = 1, timeLeft = 4 }
set("cheapItems", { bigBuy }); set("selectedItem", bigBuy)
MOCK.bids = {}; MOCK.popups = {}; MOCK.gt = MOCK.gt + 5
fn.BuyItem(bigBuy)
eq(#MOCK.bids, 0, "buy: guarded lot NOT bought immediately (no money spent)")
eq(#MOCK.popups, 1, "buy: confirmation popup shown")
local bp = MOCK.popups[1]
if bp and bp.data and bp.data.commit then bp.data.commit() end
eq(#MOCK.bids, 1, "buy: bought after confirm")
eq(MOCK.bids[1] and MOCK.bids[1].amount, 1500000, "buy: confirmed amount = buyout")
CheapBidsPublic.DisenchantValue = nil

-- ===== options panel: tunables validate + persist to CheapBidsDB, read back live =====
CheapBidsDB = {}
eq(fn.OptPct(), 70, "options: default protection cap 70%")
eq(fn.OptFallback(), 100, "options: default fallback 100g")
fn.SetPct(55); eq(CheapBidsDB.protectFraction, 0.55, "options: set cap 55% -> 0.55 fraction")
eq(fn.OptPct(), 55, "options: reads cap back as 55")
fn.SetPct(150); eq(CheapBidsDB.protectFraction, 1.0, "options: cap clamps to 100%")
fn.SetPct(0);   eq(CheapBidsDB.protectFraction, 0.01, "options: cap clamps up to 1%")
fn.SetPct("abc"); eq(CheapBidsDB.protectFraction, 0.01, "options: non-number cap ignored")
fn.SetFallback(250); eq(CheapBidsDB.protectFallback, 250 * 10000, "options: fallback gold -> copper")
-- and the protection math actually uses the tuned values
set("priceProtect", true); set("priceDB", { [321] = 10000 }); set("priceCount", { [321] = 4 })
CheapBidsDB.protectFraction = 0.50
eq(fn.ProtectThreshold({ itemID = 321, cnt = 1 }), 0.50 * 10000, "options: ProtectThreshold uses tuned 50% cap")
CheapBidsDB = {}; set("priceDB", {}); set("priceCount", {})

-- ===== summary =====
print(string.format("\nRESULT: %d passed, %d failed", passed, failed))
TEST_FAILED = failed
