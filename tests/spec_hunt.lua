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
ok(MOCKM.saw("Buy 200 for"), "watch: the line under the buttons says what a click buys")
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
H.SetItem(GEAR); H.SetMaxPrice(20000)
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
H.SetItem(CLOTH); H.SetMaxPrice(500)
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

eq(#MOCKM.errors, 0, "no errors from events or timers")

print(string.format("RESULT (hunt): %d passed, %d failed", passed, failed))
TEST_FAILED = failed
