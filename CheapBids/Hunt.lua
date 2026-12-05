-- ===========================================================================
-- CheapBids - Hunt tab (WoW Forever only)
-- ---------------------------------------------------------------------------
-- Listed in CheapBids_Camelot.toc only. The player keeps a short watch list,
-- each item with its own maximum price per unit and maximum quantity. While
-- "watching", one request (SearchForItemKeys) asks the server for the lowest price
-- of every listed item at once; only an item that is at or below its price has its
-- auctions read in full, and is then offered. With one item, or if the combined
-- request gets no answer, the items' auctions are read one by one.
--
-- Buying: ONE click = at most ONE purchase (of the one item the button's line
-- names), never above the player's price and never taking the bags below the
-- gold the player wants to keep.
-- Nothing is ever bought from a timer: the purchase calls start in Press(),
-- which only runs from a click. (The game requires a click for them anyway.)
--   commodity: click -> StartCommoditiesPurchase -> the server quotes a price ->
--              confirmed only if the total is not above what the click showed
--   item:      click -> PlaceBid(auctionID, buyout)
--
-- License: GNU GPL v2 or later, see LICENSE.
-- ===========================================================================

local M = CheapBidsModern
local CAH = C_AuctionHouse
if not (M and CAH and CAH.StartCommoditiesPurchase and CAH.ConfirmCommoditiesPurchase) then return end

local H = {}
CheapBidsHunt = H

-- Blizzard allows 100 searches a minute, shared by the whole list. Each gap is picked
-- at random in this range, i.e. a pace of 89-95 a minute (less when the server is slow).
local GAP_MIN          = 60 / 95
local GAP_MAX          = 60 / 89
local TICK             = 0.02
local REDRAW_GAP       = 0.1
local ANSWER_TIMEOUT   = 4      -- no results after this long: ask again
local DEAL_MAX_AGE     = 5      -- never buy from results older than this (longer lists: two rounds)
local CLICK_GAP        = 0.5
local SWITCH_GUARD     = 0.4    -- the offer moved to another item: ignore clicks this long
local CONFIRM_RETRY    = 1.5    -- no result this long after confirming: the button confirms again
local PURCHASE_TIMEOUT = 15
local ALERT_GAP        = 3
local DEFAULT_QTY      = 200
local MAX_ITEMS        = 20
local LIST_ROWS        = 10     -- visible at once; the mouse wheel scrolls
local LADDER_EVERY     = 20     -- every 20th request or so refreshes the selected item's price list
local GROUP_FAILS      = 2      -- unanswered combined requests before going one by one
local ROWS             = 10     -- price rows / name search matches
local SORTS = { { sortOrder = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0, reverseSort = false } }

H.watching = false
H.matches = nil                 -- name search results { {itemID, name, price, qty}, ... }
H.deal = nil                    -- what the next click would buy { itemID, qty, total, auctionID?, seen }
H.buy = nil                     -- commodity purchase in progress
H.status = ""

local results = {}              -- [itemID] = { rows, kind, seen, used, hadDeal, min, checked }
local awaiting = nil            -- the search in flight { id, time }; id "all" = the combined one
local groupFails, groupBroken, sinceLadder = 0, false, 0
local burst = false             -- an item just got cheap: read it now, out of turn
local lastQueried, urgent, turn = nil, nil, 0
local lastSent, lastClick, lastAlert = 0, 0, 0
local offeredID, offeredAt, guardUntil = nil, 0, 0
local nextGap, lastDraw = GAP_MAX, 0
local tickToken = 0

-- ===== saved list ===========================================================
-- list: the watched item ids in order; prices/qtys: per item, remembered also after
-- an item is removed; itemID: the one shown in the fields; reserve: one for all.
local function Saved()
    CheapBidsDB = CheapBidsDB or {}
    CheapBidsDB.hunt = CheapBidsDB.hunt or {}
    local s = CheapBidsDB.hunt
    s.prices = s.prices or {}
    s.qtys = s.qtys or {}
    if not s.list then                              -- from the one-item version
        s.list = {}
        if s.itemID then
            s.list[1] = s.itemID
            s.qtys[s.itemID] = s.qty
        end
    end
    s.qty = nil
    return s
end

local function InList(id)
    for i, v in ipairs(Saved().list) do
        if v == id then return i end
    end
end

function H.List() return Saved().list end
function H.ItemID() return Saved().itemID end
function H.MaxPrice(id) local s = Saved(); id = id or s.itemID; return (id and s.prices[id]) or 0 end
function H.MaxQty(id) local s = Saved(); id = id or s.itemID; return (id and s.qtys[id]) or DEFAULT_QTY end
function H.Reserve() return Saved().reserve or 0 end
-- what a purchase may cost: our money minus the gold to keep in the bags
function H.Spendable() return math.max(0, GetMoney() - H.Reserve()) end

-- items that are really watched: a price and a quantity are set
local function Active()
    local out = {}
    for _, id in ipairs(H.List()) do
        if H.MaxPrice(id) > 0 and H.MaxQty(id) > 0 then out[#out + 1] = id end
    end
    return out
end

-- ===== pure deal math =======================================================
-- Commodities fill from the cheapest unit up, so a purchase of `qty` takes the cheapest rows.
function H.CommodityDeal(rows, maxPrice, maxQty, money)
    if not maxPrice or maxPrice <= 0 or not maxQty or maxQty <= 0 then return nil end
    local qty, total = 0, 0
    for _, r in ipairs(rows) do
        if r.price > maxPrice or qty >= maxQty then break end
        local take = math.min(r.qty, maxQty - qty)
        if total + take * r.price > money then take = math.floor((money - total) / r.price) end
        if take <= 0 then break end
        qty, total = qty + take, total + take * r.price
    end
    if qty > 0 then return { qty = qty, total = total } end
end

-- Items are bought one auction at a time: the cheapest per unit that we can pay.
function H.ItemDeal(rows, maxPrice, money)
    if not maxPrice or maxPrice <= 0 then return nil end
    for _, r in ipairs(rows) do
        if r.price > maxPrice then break end
        if r.auctionID and r.total <= money then
            return { auctionID = r.auctionID, qty = r.qty, total = r.total }
        end
    end
end

local function ByPrice(a, b) return a.price < b.price end

function H.ReadCommodity(id)
    local rows = {}
    for i = 1, CAH.GetNumCommoditySearchResults(id) or 0 do
        local r = CAH.GetCommoditySearchResultInfo(id, i)
        if r and r.unitPrice and r.unitPrice > 0 then
            local qty = (r.quantity or 0) - (r.numOwnerItems or 0)      -- our own units are not for sale to us
            if qty > 0 then rows[#rows + 1] = { price = r.unitPrice, qty = qty } end
        end
    end
    table.sort(rows, ByPrice)
    return rows
end

function H.ReadItem(key)
    local rows = {}
    for i = 1, CAH.GetNumItemSearchResults(key) or 0 do
        local r = CAH.GetItemSearchResultInfo(key, i)
        if r and r.auctionID and (r.buyoutAmount or 0) > 0 and not r.containsOwnerItem and not r.containsAccountItem then
            local qty = r.quantity or 1
            rows[#rows + 1] = { price = r.buyoutAmount / qty, qty = qty, total = r.buyoutAmount, auctionID = r.auctionID }
        end
    end
    table.sort(rows, ByPrice)
    return rows
end

-- ===== purchase log =========================================================
-- Kept in SavedVariables (written on /reload): what happened to each purchase,
-- including which function the game refused. Last 80 lines.
local LOG_SIZE = 80
local function Log(msg)
    CheapBidsDB = CheapBidsDB or {}
    local log = CheapBidsDB.huntLog or {}
    CheapBidsDB.huntLog = log
    log[#log + 1] = string.format("%.2f %s", GetTime(), msg)
    while #log > LOG_SIZE do table.remove(log, 1) end
end

-- ===== text helpers =========================================================
local function Coins(v)
    v = math.floor(v or 0)
    if CheapBidsPublic and CheapBidsPublic.CoinText then return CheapBidsPublic.CoinText(v) end
    return tostring(v) .. "c"
end

local function NameOf(id)
    if not id then return nil end
    local name = M.ItemInfo(id)
    return name or ("item " .. id)
end

local function Refresh() if H.Redraw then H.Redraw() end end

local function Say(msg)
    H.status = msg
    Refresh()
end

local function KeepText() return "you keep " .. Coins(H.Reserve()) .. " in your bags" end

-- one combined request for the whole list?
local function Grouped() return not groupBroken and CAH.SearchForItemKeys ~= nil and #Active() > 1 end

-- the lowest price last seen is within the player's price
local function Cheap(id)
    local m = results[id] and results[id].min
    return m ~= nil and m <= H.MaxPrice(id)
end

-- worth reading in full: cheap enough, or the combined request cannot tell
local function Hot(id) return Cheap(id) or (results[id] ~= nil and results[id].unknown == true) end

local function IsCommodity(id)
    local ok, info = pcall(CAH.GetItemKeyInfo, CAH.MakeItemKey(id))
    return ok and info ~= nil and info.isCommodity == true
end

-- ===== the offer ============================================================
-- one by one, a long list takes longer to come round
local function MaxAge()
    if Grouped() then return DEAL_MAX_AGE end
    return math.max(DEAL_MAX_AGE, 2 * #Active() * GAP_MAX)
end

-- what one purchase of this item would take now, from its last results
local function DealFor(id, now)
    local r = results[id]
    if not r or not r.rows or r.used or now - r.seen > MaxAge() then return nil end
    local price, qty = H.MaxPrice(id), H.MaxQty(id)
    if price <= 0 or qty <= 0 then return nil end
    local d
    if r.kind == "commodity" then d = H.CommodityDeal(r.rows, price, qty, H.Spendable())
    else d = H.ItemDeal(r.rows, price, H.Spendable()) end
    if d then d.itemID, d.seen = id, r.seen end
    return d
end

-- The button stays on one item while that item has a deal; otherwise the first in the
-- list that has one. Returns true when what the line says has changed.
local function UpdateOffer()
    local before, deal = H.deal, nil
    if H.watching and not H.buy then
        local now = GetTime()
        deal = before and DealFor(before.itemID, now)
        if not deal then
            for _, id in ipairs(H.List()) do
                deal = DealFor(id, now)
                if deal then break end
            end
        end
        if deal then
            if offeredID and deal.itemID ~= offeredID and now - offeredAt < 1 then guardUntil = now + SWITCH_GUARD end
            offeredID, offeredAt = deal.itemID, now
        end
    end
    H.deal = deal
    if not (before and deal) then return before ~= deal end
    return before.itemID ~= deal.itemID or before.qty ~= deal.qty or before.total ~= deal.total
end

-- something is on sale at our price, but we may not pay for it
local function CannotPay()
    for _, id in ipairs(Active()) do
        local r = results[id] and results[id].rows and results[id].rows[1]
        if r and r.price <= H.MaxPrice(id) and (r.total or r.price) > H.Spendable() then return true end
    end
    return false
end

local function NeedsConfirmClick()
    local b = H.buy
    return b ~= nil and b.state == "confirming" and GetTime() - b.confirmedAt >= CONFIRM_RETRY
end

-- the small button: its label, and whether a click would do something now
function H.ButtonText() return NeedsConfirmClick() and "confirm" or "buy" end
function H.CanPress()
    if H.buy then return NeedsConfirmClick() end
    return (H.watching and H.deal and GetTime() >= guardUntil) and true or false
end

local function What(deal) return deal.qty .. " x " .. NameOf(deal.itemID) end

-- the line under the buttons: what a click buys
function H.OfferText()
    local b = H.buy
    if b then
        if b.state == "quoting" then return "Checking price..." end
        if NeedsConfirmClick() then
            return "Press confirm: " .. b.qty .. " x " .. NameOf(b.itemID) .. " for " .. Coins(b.expected)
        end
        return "Buying..."
    end
    if H.deal then return "Buy " .. What(H.deal) .. " for " .. Coins(H.deal.total) end
    if H.watching and CannotPay() then
        return H.Reserve() > 0 and ("Cannot buy: " .. KeepText() .. ".") or "Cannot buy: not enough money."
    end
    if H.watching then return "Watching: nothing at your prices yet." end
    return ""
end

-- ===== watching =============================================================
-- What to ask for next: an item id, or "all" for the combined request.
--   combined: every other turn reads one item in full when there is a reason to
--             (the offered item, or one that is cheap enough; now and then the
--             selected one, for the price list), otherwise "all" again
--   one by one: the offered item every other turn, the other turns go round
local function NextTarget()
    local active = Active()
    if #active == 0 then return nil end
    if urgent then
        local id = urgent
        urgent = nil
        if InList(id) then return id end              -- priced or not: its list is shown
    end
    if Grouped() then
        sinceLadder = sinceLadder + 1
        if lastQueried ~= "all" then return "all" end
        local selected = H.ItemID()
        if sinceLadder >= LADDER_EVERY and selected then
            sinceLadder = 0
            return selected
        end
        if H.deal then return H.deal.itemID end
        local hot = {}
        for _, id in ipairs(active) do
            if Hot(id) then hot[#hot + 1] = id end
        end
        if #hot == 0 then return "all" end
        turn = turn % #hot + 1
        return hot[turn]
    end
    if H.deal and lastQueried ~= H.deal.itemID then return H.deal.itemID end
    turn = turn % #active + 1
    return active[turn]
end

local function GroupFailed()
    groupFails = groupFails + 1
    if groupFails >= GROUP_FAILS and not groupBroken then
        groupBroken = true
        Log("the combined request got no answer: reading items one by one")
        Say("No answer to the combined request; checking items one by one.")
    end
end

local function Query()
    local id = NextTarget()
    if not id then return end
    local ok
    if id == "all" then
        local keys = {}
        for _, v in ipairs(Active()) do keys[#keys + 1] = CAH.MakeItemKey(v) end
        ok = pcall(CAH.SearchForItemKeys, keys, SORTS)
        if not ok then GroupFailed() end
    else
        local key = CAH.MakeItemKey(id)
        local kind = results[id] and results[id].kind
        if kind and CAH.HasSearchResults and CAH.HasSearchResults(key) then
            if kind == "commodity" then ok = pcall(CAH.RefreshCommoditySearchResults, id)
            else ok = pcall(CAH.RefreshItemSearchResults, key) end
        else
            ok = pcall(CAH.SendSearchQuery, key, SORTS, false)
        end
    end
    lastSent, lastQueried = GetTime(), id
    nextGap = GAP_MIN + math.random() * (GAP_MAX - GAP_MIN)
    if burst then nextGap, burst = 2 * nextGap, false end    -- sent early: skip a turn, same average pace
    if ok then awaiting = { id = id, time = lastSent } end
end

local function EndPurchase(msg)
    local b = H.buy
    if b then
        if results[b.itemID] then results[b.itemID].used = true end    -- needs new results
        urgent = b.itemID
    end
    H.buy, H.deal = nil, nil
    awaiting, burst = nil, false         -- ask for fresh results at the next turn
    if msg then Say(msg) end
end

local function Tick(token)
    if token ~= tickToken or not H.watching then return end
    local now = GetTime()
    local changed = false
    if H.buy then
        if now - H.buy.started > PURCHASE_TIMEOUT then
            Log("timeout in state " .. H.buy.state)
            pcall(CAH.CancelCommoditiesPurchase)
            EndPurchase("No answer from the server. Check your mail before buying again.")
        end
    else
        changed = UpdateOffer()
        if awaiting and now - awaiting.time > ANSWER_TIMEOUT then
            if awaiting.id == "all" then GroupFailed()
            elseif results[awaiting.id] then results[awaiting.id].kind = nil end
            awaiting = nil
        end
        if not awaiting and (burst or now - lastSent >= nextGap)
           and not (CAH.IsThrottledMessageSystemReady and not CAH.IsThrottledMessageSystemReady()) then
            Query()
        end
    end
    if changed or now - lastDraw >= REDRAW_GAP then
        lastDraw = now
        Refresh()
    end
    C_Timer.After(TICK, function() Tick(token) end)
end

function H.Start()
    if H.watching then return end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return Say("Open the auction house first.") end
    if #H.List() == 0 then return Say("Choose an item first.") end
    local active = #Active()
    if active == 0 then return Say("Set the max price (and quantity) first.") end
    H.watching = true
    results, H.matches, H.finding, H.deal = {}, nil, nil, nil
    awaiting, turn, lastQueried = nil, 0, nil
    urgent = H.ItemID()                   -- fill the price list first
    groupFails, groupBroken, sinceLadder, burst = 0, false, 0, false
    offeredID, guardUntil, lastAlert, lastDraw = nil, 0, 0, 0     -- lastSent stays: restarting never beats the pace
    M.paused = true                       -- the lot lookup of the CheapBids tab shares the search limit
    tickToken = tickToken + 1
    local skipped = #H.List() - active
    Say("Watching " .. active .. (active == 1 and " item." or " items.")
        .. (skipped > 0 and (" " .. skipped .. " without a price or quantity skipped.") or ""))
    Tick(tickToken)
end

function H.Stop(msg)
    if H.buy then pcall(CAH.CancelCommoditiesPurchase) end
    H.watching, H.buy, H.deal = false, nil, nil
    awaiting, urgent, burst = nil, nil, false
    M.paused = false
    tickToken = tickToken + 1
    if msg then H.status = msg end
    Refresh()
end

local function OnResults(id, rows, kind)
    if awaiting and awaiting.id == id then awaiting = nil end
    local r = results[id] or {}
    results[id] = r
    r.rows, r.kind, r.seen = rows, kind, GetTime()
    r.min, r.checked = rows[1] and rows[1].price, true
    if H.buy then return Refresh() end     -- the click's price is fixed until the purchase ends
    r.used = false
    local deal = DealFor(id, r.seen)
    if deal and not r.hadDeal and r.seen - lastAlert >= ALERT_GAP then
        lastAlert = r.seen
        if PlaySound and SOUNDKIT then pcall(PlaySound, SOUNDKIT.RAID_WARNING, "Master") end
    end
    r.hadDeal = deal ~= nil
    UpdateOffer()
    Refresh()
end

-- The answer to the combined request: lowest price per item, no price list.
local function OnGroup()
    if not (H.watching and awaiting and awaiting.id == "all") then return end
    awaiting, groupFails = nil, 0
    local found = {}
    for _, b in ipairs(CAH.GetBrowseResults() or {}) do
        local id = b.itemKey and b.itemKey.itemID
        local price = b.minPrice or 0
        if id and (b.totalQuantity or 0) > 0 and price > 0 and (not found[id] or price < found[id]) then
            found[id] = price
        end
    end
    local full = not CAH.HasFullBrowseResults or CAH.HasFullBrowseResults()
    local dropped                              -- first item that has only now become cheap
    for _, id in ipairs(Active()) do
        if found[id] or full then              -- absent from a partial answer says nothing
            local r = results[id] or {}
            results[id] = r
            if not found[id] and not IsCommodity(id) then
                r.unknown = true               -- gear may be listed under other item keys: read it itself
            else
                local was = Cheap(id)
                r.min, r.checked, r.unknown = found[id], true, false
                if not Cheap(id) then r.used, r.hadDeal = true, false    -- no longer on sale at our price
                elseif not was then dropped = dropped or id end
            end
        end
    end
    UpdateOffer()
    -- the button cannot light up before the item itself is read: do not wait for the turn
    if dropped and not H.deal and not H.buy then urgent, burst = dropped, true end
    Refresh()
end

-- ===== buying (hardware event only: the button, or /click CheapBidsHuntBuy) ==
function H.Press()
    if not (H.panel and H.panel:IsShown()) then return end
    local now = GetTime()
    local b = H.buy
    if b then
        -- the automatic confirm got no answer: this click confirms the same quote
        if b.state == "confirming" and now - b.confirmedAt >= CONFIRM_RETRY then
            if b.total > H.Spendable() then
                pcall(CAH.CancelCommoditiesPurchase)
                Log("not confirmed again: below the reserve")
                return EndPurchase("Not confirmed again: " .. KeepText() .. ". Check your mail.")
            end
            b.confirmedAt = now
            CAH.ConfirmCommoditiesPurchase(b.itemID, b.qty)
            Log("confirm from click")
        end
        return
    end
    local deal = H.deal
    if not (H.watching and deal) then return end
    if now < guardUntil or now - lastClick < CLICK_GAP or now - deal.seen > MaxAge() then return end
    local id = deal.itemID
    H.deal = nil                           -- spent: this item needs new results
    results[id].used = true
    if deal.total > H.Spendable() then return Say("Not bought: " .. KeepText() .. ".") end
    lastClick = now
    if deal.auctionID then
        CAH.PlaceBid(deal.auctionID, deal.total)
        urgent = id
        Log("PlaceBid item=" .. id .. " auction=" .. deal.auctionID .. " amount=" .. deal.total)
        EndPurchase("Buyout sent: " .. What(deal) .. " for " .. Coins(deal.total))
    else
        local ready = not CAH.IsThrottledMessageSystemReady or CAH.IsThrottledMessageSystemReady()
        b = { itemID = id, qty = deal.qty, expected = deal.total, state = "quoting", started = now }
        H.buy = b
        Log("start item=" .. b.itemID .. " qty=" .. b.qty .. " expected=" .. b.expected .. " throttleReady=" .. tostring(ready))
        -- first thing, straight from the click; Blizzard's own buy button also passes the unit price
        CAH.StartCommoditiesPurchase(b.itemID, b.qty, math.ceil(b.expected / b.qty))
        if H.buy == b then Say("Checking the price of " .. b.qty .. " x " .. NameOf(b.itemID) .. "...") end
    end
end

-- The server's price for the quantity we asked for. Buy only if it did not go up.
local function OnQuote(unit, total)
    local b = H.buy
    if not b then return end
    Log("quote unit=" .. tostring(unit) .. " total=" .. tostring(total) .. " expected=" .. b.expected)
    if not total or total > b.expected then
        pcall(CAH.CancelCommoditiesPurchase)
        Log("cancelled: the quote is above what the click showed")
        return EndPurchase("Someone was faster: the price went up. Nothing bought.")
    end
    if total > H.Spendable() then
        pcall(CAH.CancelCommoditiesPurchase)
        Log("cancelled: the quote would go below the reserve")
        return EndPurchase("Nothing bought: " .. KeepText() .. ".")
    end
    b.total = total
    if b.state == "quoting" then
        b.state, b.confirmedAt = "confirming", GetTime()
        CAH.ConfirmCommoditiesPurchase(b.itemID, b.qty)
        Log("confirm sent")
        Refresh()
    end
end

-- ===== the list and its settings ============================================
-- show an item in the fields, adding it to the list if it is not there yet
function H.SetItem(itemID)
    if not itemID then return end
    local s = Saved()
    if not InList(itemID) then
        if #s.list >= MAX_ITEMS then
            return Say("The list is full (" .. MAX_ITEMS .. " items). Remove one with x first.")
        end
        s.list[#s.list + 1] = itemID
    end
    s.itemID = itemID
    H.matches, H.finding = nil, nil
    if not H.watching then M.paused = false end
    if H.ShowInputs then H.ShowInputs() end
    if H.ShowRow then H.ShowRow(InList(itemID)) end
    if H.watching then urgent = itemID end             -- show its price list now
    if H.MaxPrice() <= 0 then Say("Set the max price for " .. NameOf(itemID) .. ".")
    else Say(H.watching and "" or "Press start.") end
end

function H.Remove(itemID)
    local s = Saved()
    local i = InList(itemID)
    if not i then return end
    if H.buy and H.buy.itemID == itemID then return Say("Wait for the purchase to finish.") end
    table.remove(s.list, i)
    results[itemID] = nil
    if H.deal and H.deal.itemID == itemID then H.deal = nil end
    if awaiting and awaiting.id == itemID then awaiting = nil end
    if s.itemID == itemID then s.itemID = s.list[math.min(i, #s.list)] end
    if H.ShowInputs then H.ShowInputs() end
    if H.watching and #Active() == 0 then return H.Stop("Nothing left to watch.") end
    UpdateOffer()
    Refresh()
end

function H.SetMaxPrice(copper)
    local s = Saved()
    local id = s.itemID
    if not id then return end
    s.prices[id] = math.max(0, math.floor(copper or 0))
    if results[id] then results[id].used = true end      -- offered again from the next results
    if H.deal and H.deal.itemID == id then H.deal = nil end
end

function H.SetMaxQty(n)
    local s = Saved()
    local id = s.itemID
    if not id then return end
    s.qtys[id] = math.max(0, math.floor(n or 0))
    if results[id] then results[id].used = true end
    if H.deal and H.deal.itemID == id then H.deal = nil end
end

function H.SetReserve(copper)
    Saved().reserve = math.max(0, math.floor(copper or 0))
    for _, r in pairs(results) do r.used = true end
    H.deal = nil                           -- computed with the old reserve
end

-- name search, like the Buy tab's search box
function H.Find(text)
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return end
    H.Stop()
    H.finding, H.matches = true, {}
    M.paused = true
    Say("Searching for \"" .. text .. "\"...")
    CAH.SendBrowseQuery({ searchString = text, sorts = SORTS, filters = {}, itemClassFilters = {} })
end

local function ReadMatches()
    if not H.finding then return end
    local out = {}
    for _, r in ipairs(CAH.GetBrowseResults() or {}) do
        if #out >= ROWS then break end
        local id = r.itemKey and r.itemKey.itemID
        if id and (r.totalQuantity or 0) > 0 then
            local ok, info = pcall(CAH.GetItemKeyInfo, r.itemKey)
            out[#out + 1] = { itemID = id, name = ok and info and info.itemName or NameOf(id),
                              price = r.minPrice or 0, qty = r.totalQuantity }
        end
    end
    H.matches = out
    M.paused = false
    Say(#out > 0 and "Click an item on the right to add it." or "Nothing found by that name.")
end

-- ===== events ===============================================================
local ev = CreateFrame("Frame")
for _, e in ipairs({ "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED",
                     "COMMODITY_SEARCH_RESULTS_RECEIVED", "ITEM_SEARCH_RESULTS_UPDATED",
                     "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE",
                     "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
                     "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "AUCTION_HOUSE_BROWSE_RESULTS_ADDED",
                     "ITEM_KEY_ITEM_INFO_RECEIVED",
                     "GET_ITEM_INFO_RECEIVED", "AUCTION_HOUSE_CLOSED",
                     "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "UI_ERROR_MESSAGE",
                     "AUCTION_HOUSE_SHOW_ERROR", "AUCTION_HOUSE_THROTTLED_MESSAGE_SENT",
                     "AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
                     "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED" }) do
    pcall(ev.RegisterEvent, ev, e)
end
local function OnBlocked(event, addon, func)
    local ours = string.find(tostring(addon), "^CheapBids") ~= nil
    if not (ours or H.buy) then return end
    func = tostring(func)
    Log(event .. " addon=" .. tostring(addon) .. " func=" .. func)
    local msg = "The game blocked " .. func .. " (" .. tostring(addon) .. ")."
    print("|cffff5555[CheapBids]|r " .. msg)
    if ours and H.buy and string.find(func, "StartCommoditiesPurchase", 1, true) then
        EndPurchase(msg .. " Nothing bought.")
    else
        Say(msg)
    end
end

local function Watched(id) return H.watching and id and InList(id) end

ev:SetScript("OnEvent", function(_, event, a1, a2)
    if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
        return OnBlocked(event, a1, a2)
    elseif event == "UI_ERROR_MESSAGE" or event == "AUCTION_HOUSE_SHOW_ERROR"
        or string.find(event, "^AUCTION_HOUSE_THROTTLED") then
        if H.buy then Log(event .. " " .. tostring(a1) .. " " .. tostring(a2)) end
        return
    end
    if H.buy and string.find(event, "^COMMODITY_P") then Log(event) end
    if event == "COMMODITY_SEARCH_RESULTS_UPDATED" or event == "COMMODITY_SEARCH_RESULTS_ADDED" then
        if Watched(a1) then OnResults(a1, H.ReadCommodity(a1), "commodity") end
    elseif event == "COMMODITY_SEARCH_RESULTS_RECEIVED" then
        local id = H.watching and awaiting and awaiting.id
        if id and results[id] and results[id].kind == "commodity" then
            OnResults(id, H.ReadCommodity(id), "commodity")
        end
    elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
        if a1 and Watched(a1.itemID) then OnResults(a1.itemID, H.ReadItem(a1), "item") end
    elseif event == "COMMODITY_PRICE_UPDATED" then
        OnQuote(a1, a2)
    elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
        if H.buy then
            pcall(CAH.CancelCommoditiesPurchase)
            EndPurchase("Already bought by someone else. Nothing bought.")
        end
    elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
        local b = H.buy
        if b then
            local msg = "Bought " .. b.qty .. " x " .. NameOf(b.itemID) .. " for " .. Coins(b.total or b.expected)
            print("|cff00cc00[CheapBids]|r " .. msg)
            EndPurchase(msg)
        end
    elseif event == "COMMODITY_PURCHASE_FAILED" then
        if H.buy then EndPurchase("The purchase failed. Nothing bought.") end
    elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" or event == "AUCTION_HOUSE_BROWSE_RESULTS_ADDED" then
        ReadMatches()
        OnGroup()
    elseif event == "ITEM_KEY_ITEM_INFO_RECEIVED" then
        if H.matches and #H.matches > 0 then ReadMatches() end      -- a name arrived late
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        if H.panel and H.panel:IsShown() and a1 and InList(a1) then Refresh() end
    elseif event == "AUCTION_HOUSE_CLOSED" then
        H.finding = nil
        H.Stop("")
    end
end)

-- ===== the tab ==============================================================
local function Label(parent, font, point, x, y, text, width, justify)
    local fs = parent:CreateFontString(nil, "OVERLAY", font)
    fs:SetPoint(point, parent, point, x, y)
    if width then fs:SetWidth(width); fs:SetJustifyH(justify or "LEFT") end
    if text then fs:SetText(text) end
    return fs
end

local function Box(name, parent, x, y, width, letters, numeric)
    local e = CreateFrame("EditBox", name, parent, "InputBoxTemplate")
    e:SetSize(width, 18)
    e:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    e:SetAutoFocus(false)
    e:SetMaxLetters(letters)
    if numeric then e:SetNumeric(true) end
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    e:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    return e
end

local function Backdrop(f)
    if f.SetBackdrop then
        f:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background",
                        edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
                        tile = true, tileSize = 16, edgeSize = 16,
                        insets = { left = 4, right = 4, top = 4, bottom = 4 } })
        f:SetBackdropColor(0.04, 0.04, 0.045, 1)
        f:SetBackdropBorderColor(0.45, 0.45, 0.45)
    end
end

local function Panel(parent)
    local f = CreateFrame("Frame", nil, parent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    Backdrop(f)
    return f
end

-- a full-width row of the right panel
local function Row(name, parent, y)
    local row = CreateFrame("Button", name, parent)
    row:SetHeight(20)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 8, y)
    row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -8, y)
    row.back = row:CreateTexture(nil, "BACKGROUND")
    row.back:SetAllPoints()
    return row
end

local function Stripe(row, i) row.back:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0.08) end

local function BuildPanel()
    local host = M.Host()
    if H.panel or not host then return end
    local p = CreateFrame("Frame", "CheapBidsHuntPanel", host)
    p:SetPoint("TOPLEFT", host, "TOPLEFT", 8, -22)
    p:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -2, 28)
    local lvl = host:GetFrameLevel()
    if type(lvl) == "number" then p:SetFrameLevel(lvl + 10) end
    p:EnableMouse(true)
    local bg = p:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(); bg:SetColorTexture(0.07, 0.07, 0.08, 1)
    p:Hide()
    H.panel = p

    local left = Panel(p)
    left:SetPoint("TOPLEFT", p, "TOPLEFT", 4, -6)
    left:SetPoint("BOTTOMLEFT", p, "BOTTOMLEFT", 4, 4)
    left:SetWidth(330)

    local slot = CreateFrame("Button", "CheapBidsHuntSlot", left)
    slot:SetSize(40, 40)
    slot:SetPoint("TOPLEFT", left, "TOPLEFT", 14, -14)
    local slotBg = slot:CreateTexture(nil, "BACKGROUND")
    slotBg:SetAllPoints(); slotBg:SetColorTexture(0.2, 0.2, 0.22, 1)
    local icon = slot:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints()
    local function TakeCursor()
        local kind, itemID = GetCursorInfo()
        if kind == "item" and itemID then ClearCursor(); H.SetItem(itemID) end
    end
    slot:SetScript("OnReceiveDrag", TakeCursor)
    slot:SetScript("OnClick", TakeCursor)
    slot:SetHighlightTexture("Interface/Buttons/ButtonHilight-Square", "ADD")
    slot:SetScript("OnEnter", function(self)
        local id = H.ItemID()
        if not id then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetHyperlink("item:" .. id)       -- the game's own item tooltip
        GameTooltip:Show()
    end)
    slot:SetScript("OnLeave", function() GameTooltip:Hide() end)

    local nameFS = Label(left, "GameFontHighlightLarge", "TOPLEFT", 62, -26, nil, 255)
    Label(left, "GameFontNormalSmall", "TOPLEFT", 14, -64, "Add items: drag onto the square, or type a name:")
    local nameBox = Box("CheapBidsHuntName", left, 20, -80, 232, 60)
    local findBtn = CreateFrame("Button", nil, left, "UIPanelButtonTemplate")
    findBtn:SetSize(60, 22); findBtn:SetPoint("LEFT", nameBox, "RIGHT", 6, 0); findBtn:SetText("find")
    findBtn:SetScript("OnClick", function() H.Find(nameBox:GetText()) end)
    nameBox:SetScript("OnEnterPressed", function(self) self:ClearFocus(); H.Find(self:GetText()) end)

    local filling = false
    -- gold / silver / copper boxes with coin icons
    local function MoneyRow(prefix, y, onTyped)
        local g = Box(prefix .. "Gold", left, 136, y, 46, 6, true)
        local s = Box(prefix .. "Silver", left, 208, y, 26, 2, true)
        local c = Box(prefix .. "Copper", left, 260, y, 26, 2, true)
        for _, coin in ipairs({ { g, "Gold" }, { s, "Silver" }, { c, "Copper" } }) do
            local t = left:CreateTexture(nil, "OVERLAY")
            t:SetSize(13, 13)
            t:SetTexture("Interface/MoneyFrame/UI-" .. coin[2] .. "Icon")
            t:SetPoint("LEFT", coin[1], "RIGHT", 2, 0)
        end
        local function Typed()
            if filling then return end
            onTyped((tonumber(g:GetText()) or 0) * 10000 + (tonumber(s:GetText()) or 0) * 100
                    + (tonumber(c:GetText()) or 0))
        end
        g:SetScript("OnTextChanged", Typed); s:SetScript("OnTextChanged", Typed); c:SetScript("OnTextChanged", Typed)
        return function(v)
            g:SetText(v >= 10000 and tostring(math.floor(v / 10000)) or "")
            s:SetText(v >= 100 and tostring(math.floor(v % 10000 / 100)) or "")
            c:SetText(v > 0 and tostring(v % 100) or "")
        end
    end

    Label(left, "GameFontNormal", "TOPLEFT", 14, -116, "Max price each:")
    local fillPrice = MoneyRow("CheapBidsHunt", -113, function(v)
        if not H.ItemID() then return Say("Choose the item first: each item keeps its own price.") end
        H.SetMaxPrice(v)
        Refresh()
    end)
    Label(left, "GameFontNormal", "TOPLEFT", 14, -144, "Max quantity per buy:")
    local qty = Box("CheapBidsHuntQty", left, 172, -141, 60, 5, true)
    Label(left, "GameFontNormal", "TOPLEFT", 14, -172, "Keep in bags:")
    local fillReserve = MoneyRow("CheapBidsHuntKeep", -169, H.SetReserve)
    local scanFS = Label(left, "GameFontNormalSmall", "TOPLEFT", 14, -196, nil, 300)

    qty:SetScript("OnTextChanged", function(self)
        if not filling then H.SetMaxQty(tonumber(self:GetText()) or 0); Refresh() end
    end)
    function H.ShowInputs()
        filling = true
        fillPrice(H.MaxPrice())
        fillReserve(H.Reserve())
        qty:SetText(H.ItemID() and tostring(H.MaxQty()) or "")
        filling = false
    end

    local watchBtn = CreateFrame("Button", "CheapBidsHuntWatch", left, "UIPanelButtonTemplate")
    watchBtn:SetSize(75, 24); watchBtn:SetPoint("TOPLEFT", left, "TOPLEFT", 12, -214)
    watchBtn:SetScript("OnClick", function()
        if H.watching then H.Stop("Stopped.") else H.Start() end
    end)

    local buyBtn = CreateFrame("Button", "CheapBidsHuntBuy", left, "UIPanelButtonTemplate")
    buyBtn:SetSize(75, 24); buyBtn:SetPoint("LEFT", watchBtn, "RIGHT", 4, 0)
    buyBtn:SetScript("OnClick", function() H.Press() end)
    H.buyButton = buyBtn

    local offerFS = Label(left, "GameFontNormal", "TOPLEFT", 14, -246, nil, 300)
    local statusFS = Label(left, "GameFontHighlightSmall", "TOPLEFT", 14, -284, nil, 300)
    Label(left, "GameFontDisableSmall", "BOTTOMLEFT", 14, 12,
        "One click buys once, never above your price.\nHotkey: make a macro /click CheapBidsHuntBuy", 300)

    local right = CreateFrame("Frame", "CheapBidsHuntList", p, BackdropTemplateMixin and "BackdropTemplate" or nil)
    Backdrop(right)
    right:SetPoint("TOPLEFT", left, "TOPRIGHT", 4, 0)
    right:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -4, 4)

    -- top: the watch list
    local titleFS = Label(right, "GameFontNormal", "TOPLEFT", 12, -10)
    Label(right, "GameFontNormalSmall", "TOPRIGHT", -178, -12, "Max each")
    Label(right, "GameFontNormalSmall", "TOPRIGHT", -138, -12, "Qty")
    Label(right, "GameFontNormalSmall", "TOPRIGHT", -34, -12, "Cheapest now")
    local listRows, offset = {}, 0              -- offset: items scrolled past
    local thumb = right:CreateTexture(nil, "OVERLAY")
    thumb:SetColorTexture(0.7, 0.6, 0.2, 0.9)
    thumb:SetWidth(3)
    local function ClampOffset()
        offset = math.max(0, math.min(offset, #H.List() - LIST_ROWS))
    end
    for i = 1, LIST_ROWS do
        local name = "CheapBidsHuntItem" .. i
        local row = Row(name, right, -28 - (i - 1) * 20)
        row.name = Label(row, "GameFontHighlightSmall", "LEFT", 4, 0, nil, 150)
        row.name:SetWordWrap(false)
        row.price = Label(row, "GameFontHighlightSmall", "RIGHT", -170, 0, nil, 90, "RIGHT")
        row.qty = Label(row, "GameFontHighlightSmall", "RIGHT", -130, 0, nil, 36, "RIGHT")
        row.now = Label(row, "GameFontHighlightSmall", "RIGHT", -26, 0, nil, 100, "RIGHT")
        row:SetScript("OnClick", function(self) if self.itemID then H.SetItem(self.itemID) end end)
        local x = CreateFrame("Button", name .. "Remove", row, "UIPanelButtonTemplate")
        x:SetSize(20, 18); x:SetPoint("RIGHT", row, "RIGHT", -1, 0); x:SetText("x")
        x:SetScript("OnClick", function() if row.itemID then H.Remove(row.itemID) end end)
        row.remove = x
        listRows[i] = row
    end

    -- bottom: the selected item's auctions, or the name search matches
    local bottom = -28 - LIST_ROWS * 20 - 10
    local headL = Label(right, "GameFontNormal", "TOPLEFT", 12, bottom)
    local headR = Label(right, "GameFontNormal", "TOPRIGHT", -12, bottom)
    local rows = {}
    for i = 1, ROWS do
        local row = Row(nil, right, bottom - 18 - (i - 1) * 20)
        row.l = Label(row, "GameFontHighlightSmall", "LEFT", 4, 0)
        row.r = Label(row, "GameFontHighlightSmall", "RIGHT", -4, 0)
        row:SetScript("OnClick", function(self) if self.itemID then H.SetItem(self.itemID) end end)
        rows[i] = row
    end

    local function DrawList()
        local list, selected, now = H.List(), H.ItemID(), GetTime()
        ClampOffset()
        local scrolls = #list > LIST_ROWS
        titleFS:SetText(scrolls and ("Watch list " .. (offset + 1) .. "-" .. (offset + LIST_ROWS) .. " of " .. #list)
                        or "Watch list")
        if scrolls then
            local track = LIST_ROWS * 20
            thumb:ClearAllPoints()
            thumb:SetPoint("TOPRIGHT", right, "TOPRIGHT", -4, -28 - track * offset / #list)
            thumb:SetHeight(track * LIST_ROWS / #list)
        end
        thumb:SetShown(scrolls)
        for i = 1, LIST_ROWS do
            local row, id = listRows[i], list[offset + i]
            row.itemID = id
            row.remove:SetShown(id ~= nil)
            if id then
                local price = H.MaxPrice(id)
                local r = results[id]
                row.name:SetText(NameOf(id))
                row.price:SetText(price > 0 and Coins(price) or "|cffff5555set price|r")
                row.qty:SetText(tostring(H.MaxQty(id)))
                if r and r.checked then row.now:SetText(r.min and Coins(r.min) or "none")
                else row.now:SetText((H.watching and price > 0) and "..." or "-") end
                if H.watching and price > 0 and (Cheap(id) or DealFor(id, now)) then
                    row.back:SetColorTexture(0.1, 0.55, 0.1, (H.deal and H.deal.itemID == id) and 0.8 or 0.45)
                elseif id == selected then row.back:SetColorTexture(0.25, 0.35, 0.65, 0.6)
                else Stripe(row, i) end
                row.name:SetTextColor(1, id == selected and 0.82 or 1, id == selected and 0 or 1)
            elseif i == 1 then
                row.name:SetText("The list is empty.")
                row.price:SetText(""); row.qty:SetText(""); row.now:SetText("")
                Stripe(row, i)
            end
            row:SetShown(id ~= nil or (i == 1 and #list == 0))
        end
    end

    -- bring the item at this list position into view
    function H.ShowRow(index)
        if not index then return end
        if index <= offset then offset = index - 1
        elseif index > offset + LIST_ROWS then offset = index - LIST_ROWS end
    end
    right:EnableMouseWheel(true)
    right:SetScript("OnMouseWheel", function(_, delta)
        offset = offset - delta * 2
        ClampOffset()
        H.Redraw()
    end)

    function H.Redraw()
        if not p:IsShown() then return end
        local id = H.ItemID()
        nameFS:SetText(id and NameOf(id) or "No item chosen")
        icon:SetTexture(id and select(5, M.ItemInfoInstant(id)) or nil)
        local last = id and CheapBidsPublic and CheapBidsPublic.UnitPrice and CheapBidsPublic.UnitPrice(id)
        scanFS:SetText(last and ("Cheapest at your last full scan: " .. Coins(last)) or "")
        watchBtn:SetText(H.watching and "stop" or "start")
        buyBtn:SetText(H.ButtonText())
        buyBtn:SetEnabled(H.CanPress())
        offerFS:SetText(H.OfferText())
        statusFS:SetText(H.status or "")
        DrawList()
        local max = H.MaxPrice()
        headL:SetText(H.matches and "Found (click to add)" or (id and ("Price each: " .. NameOf(id)) or "Price each"))
        headR:SetText(H.matches and "Cheapest" or "Available")
        local prices = id and results[id] and results[id].rows
        for i = 1, ROWS do
            local row = rows[i]
            local m = H.matches and H.matches[i]
            local r = not H.matches and prices and prices[i]
            row.itemID = m and m.itemID or nil
            if m then
                row.l:SetText(m.name); row.r:SetText(Coins(m.price))
                Stripe(row, i)
            elseif r then
                row.l:SetText(Coins(r.price)); row.r:SetText(tostring(r.qty))
                if max > 0 and r.price <= max then row.back:SetColorTexture(0.1, 0.55, 0.1, 0.55)
                else Stripe(row, i) end
            end
            row:SetShown((m or r) and true or false)
        end
    end
    H.ShowInputs()
end

local function ShowPanel()
    if not H.panel then return end
    M.HideOthers("CheapBids Hunt")
    H.panel:Show()
    H.Redraw()
    C_Timer.After(0, function()
        if H.panel:IsShown() then M.HideOthers("CheapBids Hunt") end
    end)
end

local function HidePanel()
    if not (H.panel and H.panel:IsShown()) then return end
    H.finding = nil
    H.Stop("")
    H.panel:Hide()
end

-- called by Modern.lua once the CheapBids tab exists (so ours sits right after it)
function M.AfterMainTab()
    BuildPanel()
    if H.panel then M.AddTab("CheapBidsHuntTab", "CB Hunt", ShowPanel, HidePanel) end
end

-- shift-click an item while the tab is open adds it
if HandleModifiedItemClick then
    hooksecurefunc("HandleModifiedItemClick", function(link)
        if not (H.panel and H.panel:IsShown() and link and IsShiftKeyDown()) then return end
        local id = tonumber(string.match(link, "item:(%d+)"))
        if id then H.SetItem(id) end
    end)
end
