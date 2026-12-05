-- Unit tests for the Hunt tab (WoW Forever): CheapBids/Hunt.lua.
-- Own Lua state (see tests/run.js). The money rules matter most here:
--   * nothing is ever bought by a timer or an event - only by a click;
--   * one click buys at most once;
--   * never above the player's price, never on stale results.

local H = CheapBidsHunt
local M = CheapBidsModern
local fire, advance = MOCKM.fire, MOCKM.advance

local passed, failed = 0, 0
local function ok(cond, msg)
    if cond then passed = passed + 1
    else failed = failed + 1; print("  FAIL (hunt): " .. tostring(msg)) end
end
local function eq(a, b, msg)
    ok(a == b, (msg or "") .. "  (got " .. tostring(a) .. ", want " .. tostring(b) .. ")")
end
local function wait(seconds)
    for _ = 1, math.floor(seconds * 10 + 0.5) do advance(0.1) end
end
local function status(part) return string.find(H.status or "", part, 1, true) ~= nil end

local CLOTH, GEAR = 14047, 5000
MOCKM.commodity[CLOTH] = true
local function cloth(...)               -- rows as { unitPrice, quantity, ownUnits }
    local rows = {}
    for _, r in ipairs({ ... }) do
        rows[#rows + 1] = { itemID = CLOTH, unitPrice = r[1], quantity = r[2], numOwnerItems = r[3] or 0, auctionID = #rows + 1 }
    end
    MOCKM.commodityResults[CLOTH] = rows
end
local function answer() fire("COMMODITY_SEARCH_RESULTS_UPDATED", CLOTH) end
local function buys() return #MOCKM.starts + #MOCKM.placeBids end

-- ===== pure math (the player's screenshot: Runecloth) =======================
ok(H ~= nil, "load: CheapBidsHunt published")
local rows = { { price = 497, qty = 198 }, { price = 498, qty = 35 }, { price = 500, qty = 271 }, { price = 502, qty = 958 } }
local d = H.CommodityDeal(rows, 500, 200, 10000000)
eq(d.qty, 200, "commodity deal: capped by max quantity")
eq(d.total, 198 * 497 + 2 * 498, "commodity deal: total fills from the cheapest")
d = H.CommodityDeal(rows, 497, 1000, 10000000)
eq(d.qty, 198, "commodity deal: only rows at or below the price")
eq(H.CommodityDeal(rows, 400, 200, 10000000), nil, "commodity deal: nothing that cheap")
eq(H.CommodityDeal(rows, 0, 200, 10000000), nil, "commodity deal: no price set -> never buy")
eq(H.CommodityDeal(rows, 500, 0, 10000000), nil, "commodity deal: no quantity -> never buy")
d = H.CommodityDeal(rows, 500, 200, 1000)
eq(d.qty, 2, "commodity deal: limited by the money we have")
eq(d.total, 994, "commodity deal: affordable total")
local lots = { { price = 100, qty = 1, total = 100, auctionID = 1 }, { price = 200, qty = 1, total = 200, auctionID = 2 } }
eq(H.ItemDeal(lots, 150, 1000).auctionID, 1, "item deal: the cheapest within the price")
eq(H.ItemDeal(lots, 50, 1000), nil, "item deal: too expensive")
eq(H.ItemDeal(lots, 150, 50), nil, "item deal: not enough money")
eq(H.ItemDeal(lots, 0, 1000), nil, "item deal: no price set")

-- ===== tabs =================================================================
fire("ADDON_LOADED", "CheapBids")
MOCKM.throttleReady = true
fire("AUCTION_HOUSE_SHOW")
local mainTab, tab = _G.CheapBidsAHTab, _G.CheapBidsHuntTab
ok(mainTab ~= nil and tab ~= nil, "tabs: CheapBids and Hunt tabs created")
eq(tab and tab._text, "CB Hunt", "tabs: Hunt labelled")
local panel, content = _G.CheapBidsHuntPanel, _G.CheapBidsContent
ok(panel and not panel:IsShown(), "tabs: Hunt panel starts hidden")
tab:Click()
ok(panel:IsShown() and not content:IsShown(), "tabs: Hunt shown, the scan panel hidden")
mainTab:Click()
ok(content:IsShown() and not panel:IsShown(), "tabs: back to the scan panel hides Hunt")
tab:Click()
ok(panel:IsShown() and not content:IsShown(), "tabs: Hunt again")
local buyButton, watchButton = _G.CheapBidsHuntBuy, _G.CheapBidsHuntWatch

-- ===== choosing the target ==================================================
watchButton:Click()
ok(not H.watching and status("Choose an item"), "start: refused without an item")
MOCKM.cursor = { "item", CLOTH }
_G.CheapBidsHuntSlot:Click()
eq(H.ItemID(), CLOTH, "target: dropped item chosen")
eq(MOCKM.cursor, nil, "target: cursor cleared")
watchButton:Click()
ok(not H.watching and status("max price"), "start: refused without a price")
eq(#MOCKM.searches, 0, "start: nothing sent while refused")
-- typing in the fields is what sets the price and the quantity
local function typed(name, text)
    local e = _G[name]
    e:SetText(text)
    e:GetScript("OnTextChanged")(e, true)
end
typed("CheapBidsHuntGold", "1"); typed("CheapBidsHuntSilver", "2"); typed("CheapBidsHuntCopper", "3")
eq(H.MaxPrice(), 10203, "fields: 1g 2s 3c typed")
typed("CheapBidsHuntGold", ""); typed("CheapBidsHuntSilver", "5"); typed("CheapBidsHuntCopper", "")
eq(H.MaxPrice(), 500, "fields: 5s typed")
typed("CheapBidsHuntQty", "46")
eq(H.MaxQty(), 46, "fields: quantity typed")
typed("CheapBidsHuntQty", "200")
eq(H.MaxQty(), 200, "target: default max quantity 200")

-- ===== watching: queries only, never a purchase ==============================
cloth({ 497, 198 }, { 498, 35 }, { 500, 271 }, { 502, 958 })
watchButton:Click()
ok(H.watching and M.paused == true, "watch: started, background lot lookup paused")
eq(#MOCKM.searches, 1, "watch: first search sent")
eq(MOCKM.searches[1].itemID, CLOTH, "watch: for the chosen item")
eq(buyButton._text, "buy", "watch: the button is just 'buy'")
eq(buyButton:IsEnabled(), false, "watch: disabled while nothing is at our price")
answer()
ok(H.deal and H.deal.qty == 200, "watch: deal found")
eq(buyButton:IsEnabled(), true, "watch: enabled once there is a deal")
ok(MOCKM.saw("Buy 200 x Item14047 for"), "watch: the line under the buttons says what a click buys")
fire("COMMODITY_SEARCH_RESULTS_ADDED", CLOTH)
local sent = #MOCKM.searches + #MOCKM.refreshes
local times, seen = {}, sent
for _ = 1, 6000 do                                    -- one minute, server answers at once
    advance(0.01); answer()
    local now = #MOCKM.searches + #MOCKM.refreshes
    if now > seen then seen = now; times[#times + 1] = GetTime() end
end
local perMinute = #MOCKM.searches + #MOCKM.refreshes - sent
ok(perMinute <= 95 and perMinute >= 85, "watch: about 90 a minute, under the 100/min limit: " .. perMinute)
local shortest, longest = 99, 0
for i = 2, #times do
    local gap = times[i] - times[i - 1]
    shortest, longest = math.min(shortest, gap), math.max(longest, gap)
end
ok(shortest >= 60 / 95 - 0.001, "watch: never faster than 95 a minute: " .. shortest)
ok(longest - shortest > 0.015, "watch: the gaps vary: " .. shortest .. " .. " .. longest)
ok(#MOCKM.refreshes > 0, "watch: later queries refresh the known results")
eq(buys(), 0, "watch: a minute of deals bought NOTHING without a click")
eq(#MOCKM.confirms, 0, "watch: nothing confirmed either")

-- ===== one click: check the price, then buy ==================================
buyButton:Click()
eq(#MOCKM.starts, 1, "click: purchase started")
eq(MOCKM.starts[1].qty, 200, "click: for the offered quantity")
eq(MOCKM.starts[1].unit, math.ceil((198 * 497 + 2 * 498) / 200), "click: with the unit price, as Blizzard's button does")
eq(buyButton:IsEnabled(), false, "click: disabled while the price is checked")
eq(H.OfferText(), "Checking price...", "click: waiting for the quote")
buyButton:Click(); advance(0.6); buyButton:Click()
eq(#MOCKM.starts, 1, "click: spamming does not start a second purchase")
local before = #MOCKM.searches + #MOCKM.refreshes
wait(2)
eq(#MOCKM.searches + #MOCKM.refreshes, before, "click: no searches while the purchase is open")
fire("COMMODITY_PRICE_UPDATED", 497, 198 * 497 + 2 * 498)
eq(#MOCKM.confirms, 1, "quote: same price -> confirmed by itself")
eq(MOCKM.confirms[1].qty, 200, "quote: confirmed quantity")
fire("COMMODITY_PURCHASE_SUCCEEDED")
ok(H.buy == nil and status("Bought 200"), "quote: bought")
buyButton:Click()
eq(#MOCKM.starts, 1, "after buying: no new purchase until new results arrive")
wait(0.2)
ok(#MOCKM.searches + #MOCKM.refreshes > before, "after buying: watching resumes")

-- ===== someone was faster ====================================================
answer(); advance(0.6)
local c, conf = MOCKM.cancels, #MOCKM.confirms
buyButton:Click()
eq(#MOCKM.starts, 2, "faster: started")
fire("COMMODITY_PRICE_UPDATED", 502, 502 * 200)
eq(#MOCKM.confirms, conf, "faster: higher quote is NOT confirmed")
eq(MOCKM.cancels, c + 1, "faster: purchase cancelled")
ok(H.watching and H.buy == nil and status("Nothing bought"), "faster: back to watching")
wait(0.2); answer(); advance(0.6)
buyButton:Click()
fire("COMMODITY_PRICE_UNAVAILABLE")
eq(#MOCKM.confirms, conf, "gone: nothing confirmed")
ok(H.buy == nil and status("Nothing bought"), "gone: reported")

-- ===== the automatic confirm gets no answer: the button confirms =============
wait(0.2); answer(); advance(0.6)
buyButton:Click()
conf = #MOCKM.confirms
fire("COMMODITY_PRICE_UPDATED", 497, H.buy.expected)
eq(#MOCKM.confirms, conf + 1, "fallback: first confirm")
buyButton:Click()
eq(#MOCKM.confirms, conf + 1, "fallback: an immediate click does not confirm twice")
wait(2)
eq(buyButton._text, "confirm", "fallback: button asks to confirm")
eq(buyButton:IsEnabled(), true, "fallback: and is enabled")
buyButton:Click()
eq(#MOCKM.confirms, conf + 2, "fallback: the click confirms")
c = MOCKM.cancels
wait(15)
ok(H.buy == nil and MOCKM.cancels == c + 1 and status("Check your mail"), "fallback: gives up after the timeout")

-- ===== stale results are never bought =======================================
wait(0.2); answer()
MOCKM.throttleReady = false
wait(6)
local n = buys()
buyButton:Click()
eq(buys(), n, "stale: results older than 5 s are not bought")
MOCKM.throttleReady = true

-- ===== price changes and own auctions ========================================
wait(5); answer()
ok(H.deal ~= nil, "price: deal present")
H.SetMaxPrice(400)
n = buys(); advance(0.6); buyButton:Click()
eq(buys(), n, "price: lowering the price drops the old deal")
H.SetMaxPrice(500)
cloth({ 400, 50, 50 }, { 497, 10 })
answer()
eq(H.deal.qty, 10, "own: our own units are not offered")

-- ===== leaving the tab or the auction house stops everything =================
answer()
AuctionHouseFrame:SetDisplayMode({ "blizzard tab" })
ok(not panel:IsShown() and not H.watching and M.paused == false, "leave: a Blizzard tab stops watching")
n = buys(); before = #MOCKM.searches + #MOCKM.refreshes
advance(0.6); buyButton:Click(); wait(5)
eq(buys(), n, "leave: the hidden button buys nothing")
eq(#MOCKM.searches + #MOCKM.refreshes, before, "leave: no more queries")
tab:Click(); watchButton:Click(); answer(); advance(0.6); buyButton:Click()
c = MOCKM.cancels
fire("AUCTION_HOUSE_CLOSED")
ok(not H.watching and H.buy == nil and MOCKM.cancels == c + 1, "close: open purchase cancelled")

-- ===== an ordinary item: one click, one buyout ===============================
fire("AUCTION_HOUSE_SHOW")
tab:Click()
H.SetItem(GEAR)
eq(H.MaxPrice(), 0, "switch: the price of another item is NOT carried over")
H.SetItem(CLOTH)
eq(H.MaxPrice(), 500, "switch: each item remembers its own price")
H.SetItem(GEAR); H.SetMaxPrice(20000); H.Remove(CLOTH)
local function lot(aid, buyout, mine)
    return { auctionID = aid, quantity = 1, buyoutAmount = buyout, containsOwnerItem = mine or false }
end
MOCKM.results[GEAR] = { pages = { { lot(1, 5000, true), lot(2, 15000), lot(3, 0), lot(4, 90000) } } }
watchButton:Click()
wait(1)                                              -- the search goes out at the next turn
fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = GEAR })
eq(H.deal and H.deal.auctionID, 2, "item: own and bid-only lots skipped")
advance(0.6)
local placed = #MOCKM.placeBids
buyButton:Click()
eq(#MOCKM.placeBids, placed + 1, "item: bought out with one click")
eq(MOCKM.placeBids[#MOCKM.placeBids].aid, 2, "item: that auction")
eq(MOCKM.placeBids[#MOCKM.placeBids].amount, 15000, "item: at its buyout")
advance(0.6); buyButton:Click()
eq(#MOCKM.placeBids, placed + 1, "item: the next click waits for new results")
H.Stop()

-- ===== find by name ==========================================================
H.Find("  runecloth ")
eq(MOCKM.browses[#MOCKM.browses].searchString, "runecloth", "find: trimmed name sent")
MOCKM.names[CLOTH] = "Runecloth"
MOCKM.browseResults = { { itemKey = { itemID = CLOTH }, totalQuantity = 9000, minPrice = 497 },
                        { itemKey = { itemID = 777 }, totalQuantity = 0, minPrice = 0 } }
fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
eq(#H.matches, 1, "find: only items on sale listed")
eq(H.matches[1].name, "Runecloth", "find: named")
ok(MOCKM.saw("Runecloth"), "find: shown in the list")
H.SetItem(H.matches[1].itemID)
ok(H.ItemID() == CLOTH and H.matches == nil, "find: choosing a match sets the target")

-- ===== the game refuses a call: said at once, and logged =====================
H.SetItem(CLOTH); H.SetMaxPrice(500); H.Remove(GEAR)
cloth({ 497, 50 })
watchButton:Click(); answer(); advance(0.6)
CheapBidsDB.huntLog = nil
buyButton:Click()
fire("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")
fire("ADDON_ACTION_BLOCKED", "CheapBids", "C_AuctionHouse.StartCommoditiesPurchase()")
ok(H.buy == nil and status("blocked C_AuctionHouse.StartCommoditiesPurchase"), "blocked: reported, purchase ended")
local log = table.concat(CheapBidsDB.huntLog or {}, " | ")
ok(log:find("start item=14047", 1, true) and log:find("ADDON_ACTION_BLOCKED", 1, true)
   and log:find("THROTTLED_MESSAGE_DROPPED", 1, true), "blocked: the log shows what happened")
fire("ADDON_ACTION_BLOCKED", "SomeOtherAddon", "Foo()")
ok(not status("Foo()"), "blocked: other addons' blocks are ignored when we are not buying")
H.Stop()

-- ===== gold kept in the bags ==================================================
fire("AUCTION_HOUSE_SHOW")
tab:Click()
H.SetItem(CLOTH); H.SetMaxPrice(500); H.SetMaxQty(200)
local money = MOCKM.money
MOCKM.money = 100000
eq(H.Reserve(), 0, "reserve: nothing kept by default")
typed("CheapBidsHuntKeepGold", "9"); typed("CheapBidsHuntKeepSilver", "90"); typed("CheapBidsHuntKeepCopper", "")
eq(H.Reserve(), 99000, "reserve: typed in the fields")
eq(H.MaxPrice(), 500, "reserve: the price fields are separate")
H.SetItem(GEAR)
eq(H.Reserve(), 99000, "reserve: the same for every item")
eq(_G.CheapBidsHuntKeepSilver:GetText(), "90", "reserve: shown again after switching")
H.SetItem(CLOTH); H.Remove(GEAR)
cloth({ 497, 198 })
local function look() wait(1); answer(); advance(0.6) end
watchButton:Click(); look()
eq(H.deal and H.deal.qty, 2, "reserve: only what the money above it pays for")
H.SetReserve(100000)
eq(H.deal, nil, "reserve: changing it drops the old deal")
look()
eq(H.deal, nil, "reserve: nothing to spend, nothing offered")
ok(string.find(H.OfferText(), "Cannot buy: you keep", 1, true), "reserve: says why: " .. H.OfferText())
eq(buyButton:IsEnabled(), false, "reserve: button disabled")
local n = buys()
buyButton:Click()
eq(buys(), n, "reserve: the click buys nothing")

H.SetReserve(99000); look()
MOCKM.money = 99500                                    -- money spent elsewhere after the offer
n = buys(); buyButton:Click()
eq(buys(), n, "reserve: checked again at the click")
ok(status("Not bought: you keep"), "reserve: and reported")

MOCKM.money = 100000; look()
local conf, c = #MOCKM.confirms, MOCKM.cancels
buyButton:Click()
MOCKM.money = 99500                                    -- ... or between the click and the quote
fire("COMMODITY_PRICE_UPDATED", 497, 994)
eq(#MOCKM.confirms, conf, "reserve: a quote below it is not confirmed")
eq(MOCKM.cancels, c + 1, "reserve: purchase cancelled")
ok(status("Nothing bought: you keep"), "reserve: quote reported")

MOCKM.money = 100000; look()
buyButton:Click()
fire("COMMODITY_PRICE_UPDATED", 497, 994)
eq(#MOCKM.confirms, conf + 1, "reserve: exactly down to the reserve is allowed")
wait(2)
MOCKM.money = 99006
buyButton:Click()
eq(#MOCKM.confirms, conf + 1, "reserve: the confirm button respects it too")
ok(H.buy == nil and status("Check your mail"), "reserve: asks to check the mail")
H.Stop()

H.SetItem(GEAR); H.SetMaxPrice(20000); H.SetReserve(86000); H.Remove(CLOTH)
MOCKM.money = 100000
watchButton:Click(); wait(1)
fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = GEAR })
eq(H.deal, nil, "reserve: an item dearer than the spare money is not offered")
H.SetReserve(85000)
fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = GEAR })
eq(H.deal and H.deal.auctionID, 2, "reserve: offered when it fits")
H.Stop(); H.SetReserve(0)
MOCKM.money = money

-- ===== a list of items ========================================================
local LINEN, SILK, WOOL = 2589, 4306, 2592
for _, id in ipairs({ LINEN, SILK, WOOL }) do MOCKM.commodity[id] = true end
local function stock(id, price, qty)
    MOCKM.commodityResults[id] = { { itemID = id, unitPrice = price, quantity = qty, numOwnerItems = 0, auctionID = 1 } }
end
local function got(id) fire("COMMODITY_SEARCH_RESULTS_UPDATED", id) end
local function listText() return table.concat(H.List(), ",") end

H.Stop()
CheapBidsDB.hunt = { itemID = CLOTH, qty = 46, prices = { [CLOTH] = 500, [SILK] = 7 } }
eq(listText(), tostring(CLOTH), "migrate: the one watched item becomes the list")
eq(H.MaxQty(), 46, "migrate: its quantity kept")
eq(H.MaxPrice(), 500, "migrate: its price kept")

H.SetItem(LINEN)
eq(H.MaxPrice(), 0, "list: a new item has no price")
eq(H.MaxQty(), 200, "list: default quantity")
H.SetMaxPrice(100); H.SetMaxQty(20)
H.SetItem(SILK)
eq(H.MaxPrice(), 7, "list: a remembered price comes back")
H.SetMaxPrice(0)
eq(listText(), CLOTH .. "," .. LINEN .. "," .. SILK, "list: in the order added")
eq(H.MaxPrice(CLOTH), 500, "list: each item its own price")
eq(H.MaxQty(CLOTH), 46, "list: and its own quantity")
eq(H.MaxQty(LINEN), 20, "list: and its own quantity (2)")

-- the watch goes round the items that have a price, at the same total pace
local function sentIds(from)
    local out = {}
    for i = from + 1, #MOCKM.searches do out[#out + 1] = MOCKM.searches[i].itemID end
    return out
end
stock(CLOTH, 900, 10); stock(LINEN, 300, 10); stock(SILK, 1, 10)
local groupsAnswered = #(MOCKM.groups or {})
local function answerGroup(ids)
    local out = {}
    for _, id in ipairs(ids) do
        local r = MOCKM.commodityResults[id] and MOCKM.commodityResults[id][1]
        if r then out[#out + 1] = { itemKey = { itemID = id }, minPrice = r.unitPrice, totalQuantity = r.quantity } end
    end
    MOCKM.browseResults = out
    fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
end
local function serve(seconds, seen)              -- the server answers every request at once
    local s, r = #MOCKM.searches, #MOCKM.refreshes
    groupsAnswered = #(MOCKM.groups or {})
    for _ = 1, math.floor(seconds * 100 + 0.5) do
        advance(0.01)
        while s < #MOCKM.searches do s = s + 1; local id = MOCKM.searches[s].itemID; if seen then seen[#seen + 1] = id end; got(id) end
        while r < #MOCKM.refreshes do r = r + 1; local id = MOCKM.refreshes[r]; if seen then seen[#seen + 1] = id end; got(id) end
        while groupsAnswered < #(MOCKM.groups or {}) do
            groupsAnswered = groupsAnswered + 1
            if seen then seen[#seen + 1] = "all" end
            answerGroup(MOCKM.groups[groupsAnswered])
        end
    end
end
local function tally(seen)
    return setmetatable({}, { __call = nil, __index = function(_, key)
        local n = 0
        for _, v in ipairs(seen) do if v == key then n = n + 1 end end
        return n
    end })
end
local seen = {}
H.SetItem(CLOTH)
watchButton:Click()
ok(status("Watching 2 items") and status("1 without"), "list: says what is watched: " .. H.status)
serve(60, seen)
local count = tally(seen)
ok(#seen >= 85 and #seen <= 95, "list: one shared pace under the limit: " .. #seen)
ok(count["all"] >= 70, "list: nearly every request checks the whole list: " .. count["all"] .. "/" .. #seen)
eq(table.concat(MOCKM.groups[#MOCKM.groups], ","), CLOTH .. "," .. LINEN, "list: all priced items in one request")
eq(count[SILK], 0, "list: the item without a price is not asked about")
eq(count[LINEN], 0, "list: nothing cheap, no item read in full")
ok(count[H.ItemID()] >= 3, "list: the selected item's price list is refreshed now and then: " .. count[H.ItemID()])
eq(H.deal, nil, "list: nothing at either price")
eq(H.OfferText(), "Watching: nothing at your prices yet.", "list: said so")

-- one item's price never buys another
stock(LINEN, 400, 10)                            -- under CLOTH's 500, over LINEN's 100
serve(2)
eq(H.deal, nil, "list: another item's price is not used")

-- two items on sale: the button stays on the first one found
stock(LINEN, 90, 1000); serve(2)
eq(H.deal and H.deal.itemID, LINEN, "offer: the item that is on sale")
eq(H.deal.qty, 20, "offer: its own quantity")
ok(string.find(H.OfferText(), "Buy 20 x Item2589", 1, true), "offer: named: " .. H.OfferText())
stock(CLOTH, 450, 1000); seen = {}; serve(10, seen)
eq(H.deal.itemID, LINEN, "offer: does not jump to another item while it lasts")
count = tally(seen)
ok(count[LINEN] >= 5 and count["all"] >= 6, "offer: offered item re-read often, list still checked: "
   .. count[LINEN] .. "/" .. count["all"])
local starts = #MOCKM.starts
serve(30)
eq(#MOCKM.starts, starts, "list: deals on two items bought NOTHING without a click")

-- one click, one purchase; the offer then moves on, but not under the same double click
buyButton:Click()
eq(#MOCKM.starts, starts + 1, "buy: one purchase")
eq(MOCKM.starts[#MOCKM.starts].id, LINEN, "buy: of the item on the line")
eq(MOCKM.starts[#MOCKM.starts].qty, 20, "buy: its quantity")
H.Remove(LINEN)
ok(H.buy and status("Wait for the purchase"), "buy: the item being bought cannot be removed")
fire("COMMODITY_PRICE_UPDATED", 90, 1800)
advance(0.45)
fire("COMMODITY_PURCHASE_SUCCEEDED")
got(CLOTH)
eq(H.deal and H.deal.itemID, CLOTH, "next: the other item is offered")
eq(buyButton:IsEnabled(), false, "next: just switched, not clickable yet")
buyButton:Click()
eq(#MOCKM.starts, starts + 1, "next: an immediate click buys nothing")
advance(0.45); got(CLOTH)
buyButton:Click()
eq(#MOCKM.starts, starts + 2, "next: a moment later it does")
eq(MOCKM.starts[#MOCKM.starts].id, CLOTH, "next: that item")
eq(MOCKM.starts[#MOCKM.starts].qty, 46, "next: with its own quantity")
fire("COMMODITY_PURCHASE_FAILED")

-- removing and the list's limit
_G.CheapBidsHuntItem2:Click()
eq(H.ItemID(), LINEN, "rows: clicking one shows its settings")
eq(_G.CheapBidsHuntQty:GetText(), "20", "rows: its quantity in the field")
ok(H.watching, "rows: looking at an item does not stop the watch")
_G.CheapBidsHuntItem2Remove:Click()
eq(listText(), CLOTH .. "," .. SILK, "rows: x removes it")
seen = {}; serve(3, seen)
eq(tally(seen)[LINEN], 0, "rows: a removed item is not read")
for _, id in ipairs(seen) do ok(id == CLOTH, "rows: one item left, it is read directly: " .. tostring(id)) end
ok(H.deal == nil or H.deal.itemID == CLOTH, "rows: nor offered")
H.Remove(CLOTH)
ok(not H.watching and status("Nothing left"), "remove: nothing left to watch stops")

-- ===== the combined request ===================================================
for _, id in ipairs({ table.unpack(H.List()) }) do H.Remove(id) end
local trio = { CLOTH, LINEN, WOOL }
for _, id in ipairs(trio) do H.SetItem(id); H.SetMaxPrice(100); H.SetMaxQty(5) end
H.SetItem(CLOTH)
stock(CLOTH, 900, 10); stock(LINEN, 900, 10); stock(WOOL, 900, 10)
watchButton:Click(); serve(2)
eq(H.deal, nil, "group: nothing cheap")
ok(MOCKM.saw("900c") or MOCKM.saw("CopperIcon"), "group: lowest prices shown")
stock(WOOL, 80, 10)                              -- the third item drops
seen = {}; serve(1.6, seen)
eq(H.deal and H.deal.itemID, WOOL, "group: a drop is noticed and offered within a second or two")
eq(H.deal and H.deal.total, 400, "group: priced from the item's full list")
stock(WOOL, 900, 10)
local before = #MOCKM.starts
serve(1.6)
eq(H.deal, nil, "group: the offer is withdrawn when the lowest price goes back up")
serve(0.6); buyButton:Click()
eq(#MOCKM.starts, before, "group: and cannot be bought")
stock(WOOL, 80, 10); serve(1.6)
eq(H.deal and H.deal.itemID, WOOL, "group: offered again when it drops again")
local n = #MOCKM.groups
for _ = 1, 500 do                                -- up to the next combined request
    advance(0.01)
    if #MOCKM.groups > n then break end
    got(WOOL); got(CLOTH)
end
MOCKM.browseResults = {}
local full = C_AuctionHouse.HasFullBrowseResults
C_AuctionHouse.HasFullBrowseResults = function() return false end
fire("AUCTION_HOUSE_BROWSE_RESULTS_ADDED", {})
eq(H.deal and H.deal.itemID, WOOL, "group: a partial answer does not drop what it leaves out")
C_AuctionHouse.HasFullBrowseResults = full
H.Stop()

-- an item without a price: choosing it shows its prices, so a price can be picked
H.SetItem(SILK); H.SetMaxPrice(0)
stock(SILK, 55, 3)
watchButton:Click(); seen = {}; serve(3, seen)
ok(tally(seen)[SILK] >= 1, "unpriced: the chosen item's list is read")
ok(H.deal == nil or H.deal.itemID ~= SILK, "unpriced: but never offered")
eq(table.concat(MOCKM.groups[#MOCKM.groups], ","), CLOTH .. "," .. LINEN .. "," .. WOOL, "unpriced: not in the combined request")
H.Stop(); H.Remove(SILK); H.SetItem(CLOTH)

-- a drop is read at once, not at the next turn - and the pace stays under the limit
stock(CLOTH, 900, 10); stock(LINEN, 900, 10); stock(WOOL, 900, 10)
watchButton:Click(); serve(3)
eq(H.deal, nil, "burst: nothing cheap to begin with")
local function untilOffered(price)
    stock(WOOL, price, 10)
    local g, s2, r2 = #MOCKM.groups, #MOCKM.searches, #MOCKM.refreshes
    local noticed
    for _ = 1, 400 do
        advance(0.01)
        while s2 < #MOCKM.searches do s2 = s2 + 1; got(MOCKM.searches[s2].itemID) end
        while r2 < #MOCKM.refreshes do r2 = r2 + 1; got(MOCKM.refreshes[r2]) end
        while g < #MOCKM.groups do g = g + 1; noticed = noticed or GetTime(); answerGroup(MOCKM.groups[g]) end
        if H.deal then return GetTime() - (noticed or GetTime()), noticed end
    end
end
local lag, noticed = untilOffered(80)
ok(noticed ~= nil and lag <= 0.05, "burst: offered as soon as the combined answer shows the drop: " .. tostring(lag))
eq(H.deal and H.deal.itemID, WOOL, "burst: that item")
eq(buyButton:IsEnabled(), true, "burst: the button is lit")
local from, sent3 = GetTime(), {}
for i = 1, 40 do                                  -- an item that keeps dropping and recovering
    stock(WOOL, i % 2 == 0 and 80 or 900, 10)
    serve(1.5, sent3)
end
local rate = #sent3 / (GetTime() - from) * 60
ok(rate <= 95, "burst: still under the limit when prices keep flapping: " .. rate)
stock(WOOL, 900, 10); H.Stop()

-- gear the combined answer leaves out is read by itself
for _, id in ipairs({ table.unpack(H.List()) }) do H.Remove(id) end
H.SetItem(CLOTH); H.SetMaxPrice(100); H.SetItem(GEAR); H.SetMaxPrice(20000); H.SetItem(CLOTH)
stock(CLOTH, 900, 10)
watchButton:Click()
local gearReads, s1, r1, g1 = 0, 0, 0, 0
s1, r1, g1 = #MOCKM.searches - 1, #MOCKM.refreshes, #(MOCKM.groups or {})
for _ = 1, 600 do
    advance(0.01)
    local asked = {}
    while s1 < #MOCKM.searches do s1 = s1 + 1; asked[#asked + 1] = MOCKM.searches[s1].itemID end
    while r1 < #MOCKM.refreshes do r1 = r1 + 1; asked[#asked + 1] = MOCKM.refreshes[r1] end
    for _, id in ipairs(asked) do
        if id == GEAR then gearReads = gearReads + 1; fire("ITEM_SEARCH_RESULTS_UPDATED", { itemID = GEAR })
        else got(id) end
    end
    while g1 < #MOCKM.groups do g1 = g1 + 1; answerGroup(MOCKM.groups[g1]) end
end
ok(gearReads >= 3, "gear: read by itself when the combined answer leaves it out: " .. gearReads)
eq(H.deal and H.deal.itemID, GEAR, "gear: and offered")
H.Stop()
for _, id in ipairs({ table.unpack(H.List()) }) do H.Remove(id) end
for _, id in ipairs({ CLOTH, LINEN, WOOL }) do H.SetItem(id); H.SetMaxPrice(100) end
H.SetItem(CLOTH); stock(CLOTH, 900, 10); stock(LINEN, 900, 10); stock(WOOL, 900, 10)

-- no answer to the combined request: one by one, and say so
watchButton:Click()
local sentGroups = #MOCKM.groups
wait(12)                                          -- nobody answers
eq(#MOCKM.groups, sentGroups + 2, "fallback: given up after two unanswered requests")
ok(CheapBidsDB.huntLog[#CheapBidsDB.huntLog] ~= nil, "fallback: logged")
stock(LINEN, 70, 10)
local s0, r0 = #MOCKM.searches, #MOCKM.refreshes
groupsAnswered = #MOCKM.groups
serve(4)
ok(#MOCKM.searches + #MOCKM.refreshes > s0 + r0 + 3, "fallback: items read one by one")
eq(H.deal and H.deal.itemID, LINEN, "fallback: still finds the deal")
eq(#MOCKM.groups, sentGroups + 2, "fallback: no more combined requests")
H.Stop()
watchButton:Click(); serve(6)
ok(#MOCKM.groups > sentGroups + 2, "fallback: a new start tries the combined request again")
H.Stop()
for id = 1001, 1022 do H.SetItem(id) end
eq(#H.List(), 20, "limit: twenty items")
ok(status("full"), "limit: said so")
for _, id in ipairs({ table.unpack(H.List()) }) do H.Remove(id) end
eq(#H.List(), 0, "limit: list emptied")
eq(H.ItemID(), nil, "empty: nothing selected")
ok(MOCKM.saw("The list is empty."), "empty: shown")
watchButton:Click()
ok(not H.watching and status("Choose an item"), "empty: start refused")

-- ===== twenty items: scrolling ================================================
local wheel = _G.CheapBidsHuntList:GetScript("OnMouseWheel")
local function rowName(i) return _G["CheapBidsHuntItem" .. i].name:GetText() end
for id = 2001, 2010 do H.SetItem(id); H.SetMaxPrice(100) end
eq(rowName(1), "Item2001", "scroll: ten fit without scrolling")
ok(_G.CheapBidsHuntItem11 == nil, "scroll: only ten rows exist")
H.SetItem(2011)
eq(rowName(10), "Item2011", "scroll: a new item is scrolled into view")
for id = 2012, 2020 do H.SetItem(id) end
for id = 2011, 2020 do H.SetItem(id); H.SetMaxPrice(100) end
ok(MOCKM.saw("Watch list 11-20 of 20"), "scroll: the title says what is shown")
for _ = 1, 20 do wheel(nil, 1) end
eq(rowName(1), "Item2001", "scroll: wheel up stops at the top")
wheel(nil, -1)
eq(rowName(1), "Item2003", "scroll: wheel down moves")
_G.CheapBidsHuntItem1:Click()
eq(H.ItemID(), 2003, "scroll: a click picks the item shown in that row")
eq(rowName(1), "Item2003", "scroll: picking a visible row does not jump")
_G.CheapBidsHuntItem2Remove:Click()
ok(rowName(2) == "Item2005" and #H.List() == 19, "scroll: x removes the item shown in that row")
for _ = 1, 20 do wheel(nil, -1) end
eq(rowName(10), "Item2020", "scroll: wheel down stops at the end")
for id = 2001, 2020 do MOCKM.commodity[id] = true; stock(id, 900, 10) end
H.SetItem(2004); H.SetMaxPrice(100)
watchButton:Click()
local twenty = {}
serve(30, twenty)
eq(#MOCKM.groups[#MOCKM.groups], 20, "twenty: all in one request")
ok(tally(twenty)["all"] / 30 > 1.3, "twenty: the list is checked as often as a short one: " .. tally(twenty)["all"])
stock(2017, 80, 10); serve(1.6)
eq(H.deal and H.deal.itemID, 2017, "twenty: a drop far down the list is offered just as fast")
H.Stop()
for _, id in ipairs({ table.unpack(H.List()) }) do H.Remove(id) end
eq(rowName(1), "The list is empty.", "scroll: back to the top when emptied")

-- ===== hovering the icon shows the item ======================================
local tip = { shown = false }
GameTooltip = { SetOwner = function(_, owner) tip.owner = owner end,
                SetHyperlink = function(_, link) tip.link = link end,
                Show = function() tip.shown = true end, Hide = function() tip.shown = false end }
local slot = _G.CheapBidsHuntSlot
slot:GetScript("OnEnter")(slot)
eq(tip.shown, false, "tooltip: nothing without an item")
H.SetItem(CLOTH)
slot:GetScript("OnEnter")(slot)
ok(tip.shown and tip.owner == slot, "tooltip: shown at the icon")
eq(tip.link, "item:14047", "tooltip: of the chosen item")
slot:GetScript("OnLeave")(slot)
eq(tip.shown, false, "tooltip: hidden on leaving")

eq(#MOCKM.errors, 0, "no errors from events or timers")

print(string.format("RESULT (hunt): %d passed, %d failed", passed, failed))
TEST_FAILED = failed
