-- ===========================================================================
-- CheapBids - Hunt tab (WoW Forever only)
-- ---------------------------------------------------------------------------
-- Listed in CheapBids_Camelot.toc only. The player picks one item, a maximum
-- price per unit and a maximum quantity. While "watching", the tab re-reads that
-- item's auctions on the server and shows what is at or below the price.
--
-- Buying: ONE click = at most ONE purchase, never above the player's price.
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

-- Blizzard allows 100 searches a minute. Each gap is picked at random in this range,
-- i.e. a pace of 89-95 a minute (less when the server answers slowly).
local GAP_MIN          = 60 / 95
local GAP_MAX          = 60 / 89
local TICK             = 0.02
local REDRAW_GAP       = 0.1
local ANSWER_TIMEOUT   = 4      -- no results after this long: ask again
local DEAL_MAX_AGE     = 5      -- never buy from results older than this
local CLICK_GAP        = 0.5
local CONFIRM_RETRY    = 1.5    -- no result this long after confirming: the button confirms again
local PURCHASE_TIMEOUT = 15
local ALERT_GAP        = 3
local DEFAULT_QTY      = 200
local ROWS             = 15
local SORTS = { { sortOrder = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0, reverseSort = false } }

H.watching = false
H.rows = nil                    -- { {price, qty, auctionID?, total?}, ... } cheapest first
H.matches = nil                 -- name search results { {itemID, name, price, qty}, ... }
H.kind = nil                    -- "commodity" | "item", known after the first answer
H.deal = nil                    -- what the next click would buy
H.buy = nil                     -- commodity purchase in progress
H.status = ""

local lastSent, awaiting, lastClick, lastAlert = 0, nil, 0, 0
local nextGap, lastDraw = GAP_MAX, 0
local tickToken = 0

-- ===== saved target =========================================================
local function Saved()
    CheapBidsDB = CheapBidsDB or {}
    CheapBidsDB.hunt = CheapBidsDB.hunt or {}
    local s = CheapBidsDB.hunt
    s.prices = s.prices or {}   -- per item: a price set for one item never applies to another
    s.qty = s.qty or DEFAULT_QTY
    return s
end

function H.ItemID() return Saved().itemID end
function H.MaxPrice() local s = Saved(); return (s.itemID and s.prices[s.itemID]) or 0 end
function H.MaxQty() return Saved().qty end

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

local function NeedsConfirmClick()
    local b = H.buy
    return b ~= nil and b.state == "confirming" and GetTime() - b.confirmedAt >= CONFIRM_RETRY
end

-- the small button: its label, and whether a click would do something now
function H.ButtonText() return NeedsConfirmClick() and "confirm" or "buy" end
function H.CanPress()
    if H.buy then return NeedsConfirmClick() end
    return (H.watching and H.deal) and true or false
end

-- the line under the buttons: what a click buys
function H.OfferText()
    local b = H.buy
    if b then
        if b.state == "quoting" then return "Checking price..." end
        if NeedsConfirmClick() then return "Press confirm: " .. b.qty .. " for " .. Coins(b.expected) end
        return "Buying..."
    end
    if H.deal then return "Buy " .. H.deal.qty .. " for " .. Coins(H.deal.total) end
    if H.watching then return "Watching: nothing at your price yet." end
    return ""
end

-- ===== watching =============================================================
local function Query()
    local id = H.ItemID()
    local key = CAH.MakeItemKey(id)
    local ok
    if H.kind and CAH.HasSearchResults and CAH.HasSearchResults(key) then
        if H.kind == "commodity" then ok = pcall(CAH.RefreshCommoditySearchResults, id)
        else ok = pcall(CAH.RefreshItemSearchResults, key) end
    else
        ok = pcall(CAH.SendSearchQuery, key, SORTS, false)
    end
    lastSent = GetTime()
    nextGap = GAP_MIN + math.random() * (GAP_MAX - GAP_MIN)
    if ok then awaiting = lastSent end
end

local function EndPurchase(msg)
    H.buy, H.deal = nil, nil
    awaiting = nil                       -- ask for fresh results at the next turn
    if msg then Say(msg) end
end

local function Tick(token)
    if token ~= tickToken or not H.watching then return end
    local now = GetTime()
    if H.buy then
        if now - H.buy.started > PURCHASE_TIMEOUT then
            Log("timeout in state " .. H.buy.state)
            pcall(CAH.CancelCommoditiesPurchase)
            EndPurchase("No answer from the server. Check your mail before buying again.")
        end
    else
        if H.deal and now - H.deal.seen > DEAL_MAX_AGE then H.deal = nil end
        if awaiting and now - awaiting > ANSWER_TIMEOUT then awaiting, H.kind = nil, nil end
        if not awaiting and now - lastSent >= nextGap
           and not (CAH.IsThrottledMessageSystemReady and not CAH.IsThrottledMessageSystemReady()) then
            Query()
        end
    end
    if now - lastDraw >= REDRAW_GAP then
        lastDraw = now
        Refresh()
    end
    C_Timer.After(TICK, function() Tick(token) end)
end

function H.Start()
    if H.watching then return end
    if not (AuctionHouseFrame and AuctionHouseFrame:IsShown()) then return Say("Open the auction house first.") end
    if not H.ItemID() then return Say("Choose an item first.") end
    if H.MaxPrice() <= 0 then return Say("Set the max price for this item first.") end
    H.watching = true
    H.rows, H.matches, H.deal, H.kind, H.finding = nil, nil, nil, nil, nil
    awaiting, lastAlert, lastDraw = nil, 0, 0     -- lastSent stays: restarting never beats the pace
    M.paused = true                       -- the lot lookup of the CheapBids tab shares the search limit
    tickToken = tickToken + 1
    Say("Watching " .. NameOf(H.ItemID()) .. " for " .. Coins(H.MaxPrice()) .. " or less.")
    Tick(tickToken)
end

function H.Stop(msg)
    if H.buy then pcall(CAH.CancelCommoditiesPurchase) end
    H.watching, H.buy, H.deal = false, nil, nil
    awaiting = nil
    M.paused = false
    tickToken = tickToken + 1
    if msg then H.status = msg end
    Refresh()
end

local function OnResults(rows, kind)
    awaiting = nil
    H.kind, H.rows = kind, rows
    if H.buy then return Refresh() end     -- the click's price is fixed until the purchase ends
    local deal
    if kind == "commodity" then deal = H.CommodityDeal(rows, H.MaxPrice(), H.MaxQty(), GetMoney())
    else deal = H.ItemDeal(rows, H.MaxPrice(), GetMoney()) end
    if deal then
        deal.seen = GetTime()
        if not H.deal and deal.seen - lastAlert >= ALERT_GAP then
            lastAlert = deal.seen
            if PlaySound and SOUNDKIT then pcall(PlaySound, SOUNDKIT.RAID_WARNING, "Master") end
        end
    end
    H.deal = deal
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
            b.confirmedAt = now
            CAH.ConfirmCommoditiesPurchase(b.itemID, b.qty)
            Log("confirm from click")
        end
        return
    end
    local deal = H.deal
    if not (H.watching and deal) then return end
    if now - lastClick < CLICK_GAP or now - deal.seen > DEAL_MAX_AGE then return end
    if deal.total > GetMoney() then return Say("Not enough money.") end
    lastClick = now
    H.deal = nil                           -- spent: the next purchase needs new results
    if deal.auctionID then
        CAH.PlaceBid(deal.auctionID, deal.total)
        Log("PlaceBid auction=" .. deal.auctionID .. " amount=" .. deal.total)
        EndPurchase("Buyout sent: " .. deal.qty .. " x " .. NameOf(H.ItemID()) .. " for " .. Coins(deal.total))
    else
        local ready = not CAH.IsThrottledMessageSystemReady or CAH.IsThrottledMessageSystemReady()
        local b = { itemID = H.ItemID(), qty = deal.qty, expected = deal.total, state = "quoting", started = now }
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
    if not total or total > b.expected or total > GetMoney() then
        pcall(CAH.CancelCommoditiesPurchase)
        Log("cancelled: the quote is above what the click showed")
        return EndPurchase("Someone was faster: the price went up. Nothing bought.")
    end
    b.total = total
    if b.state == "quoting" then
        b.state, b.confirmedAt = "confirming", GetTime()
        CAH.ConfirmCommoditiesPurchase(b.itemID, b.qty)
        Log("confirm sent")
        Refresh()
    end
end

-- ===== choosing the item ====================================================
function H.SetItem(itemID)
    if not itemID then return end
    H.Stop()
    Saved().itemID = itemID
    H.rows, H.matches, H.kind, H.finding = nil, nil, nil, nil
    if H.ShowInputs then H.ShowInputs() end
    Say(H.MaxPrice() > 0 and "Press start." or "Set the max price, then press start.")
end

function H.SetMaxPrice(copper)
    local s = Saved()
    if not s.itemID then return end
    s.prices[s.itemID] = math.max(0, math.floor(copper or 0))
    H.deal = nil                           -- computed with the old price
end

function H.SetMaxQty(n)
    Saved().qty = math.max(0, math.floor(n or 0))
    H.deal = nil
end

-- name search, like the Buy tab's search box
function H.Find(text)
    text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return end
    H.Stop()
    H.finding, H.rows, H.matches = true, nil, {}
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
    Say(#out > 0 and "Click an item on the right." or "Nothing found by that name.")
end

-- ===== events ===============================================================
local ev = CreateFrame("Frame")
for _, e in ipairs({ "COMMODITY_SEARCH_RESULTS_UPDATED", "COMMODITY_SEARCH_RESULTS_ADDED",
                     "COMMODITY_SEARCH_RESULTS_RECEIVED", "ITEM_SEARCH_RESULTS_UPDATED",
                     "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE",
                     "COMMODITY_PURCHASE_SUCCEEDED", "COMMODITY_PURCHASE_FAILED",
                     "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED", "ITEM_KEY_ITEM_INFO_RECEIVED",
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
        if H.watching and a1 == H.ItemID() then OnResults(H.ReadCommodity(a1), "commodity") end
    elseif event == "COMMODITY_SEARCH_RESULTS_RECEIVED" then
        if H.watching and H.kind == "commodity" and awaiting then OnResults(H.ReadCommodity(H.ItemID()), "commodity") end
    elseif event == "ITEM_SEARCH_RESULTS_UPDATED" then
        if H.watching and a1 and a1.itemID == H.ItemID() then OnResults(H.ReadItem(a1), "item") end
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
    elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
        ReadMatches()
    elseif event == "ITEM_KEY_ITEM_INFO_RECEIVED" then
        if H.matches and #H.matches > 0 then ReadMatches() end      -- a name arrived late
    elseif event == "GET_ITEM_INFO_RECEIVED" then
        if H.panel and H.panel:IsShown() and a1 == H.ItemID() then Refresh() end
    elseif event == "AUCTION_HOUSE_CLOSED" then
        H.finding = nil
        H.Stop("")
    end
end)

-- ===== the tab ==============================================================
local function Label(parent, font, point, x, y, text, width)
    local fs = parent:CreateFontString(nil, "OVERLAY", font)
    fs:SetPoint(point, parent, point, x, y)
    if width then fs:SetWidth(width); fs:SetJustifyH("LEFT") end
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

local function Panel(parent)
    local f = CreateFrame("Frame", nil, parent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    if f.SetBackdrop then
        f:SetBackdrop({ bgFile = "Interface/Tooltips/UI-Tooltip-Background",
                        edgeFile = "Interface/Tooltips/UI-Tooltip-Border",
                        tile = true, tileSize = 16, edgeSize = 16,
                        insets = { left = 4, right = 4, top = 4, bottom = 4 } })
        f:SetBackdropColor(0.04, 0.04, 0.045, 1)
        f:SetBackdropBorderColor(0.45, 0.45, 0.45)
    end
    return f
end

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

    local nameFS = Label(left, "GameFontHighlightLarge", "TOPLEFT", 62, -26, nil, 255)
    Label(left, "GameFontNormalSmall", "TOPLEFT", 14, -64, "Drag an item onto the square, or type its name:")
    local nameBox = Box("CheapBidsHuntName", left, 20, -80, 232, 60)
    local findBtn = CreateFrame("Button", nil, left, "UIPanelButtonTemplate")
    findBtn:SetSize(60, 22); findBtn:SetPoint("LEFT", nameBox, "RIGHT", 6, 0); findBtn:SetText("find")
    findBtn:SetScript("OnClick", function() H.Find(nameBox:GetText()) end)
    nameBox:SetScript("OnEnterPressed", function(self) self:ClearFocus(); H.Find(self:GetText()) end)

    Label(left, "GameFontNormal", "TOPLEFT", 14, -116, "Max price each:")
    local g = Box("CheapBidsHuntGold", left, 136, -113, 46, 6, true)
    local s = Box("CheapBidsHuntSilver", left, 208, -113, 26, 2, true)
    local c = Box("CheapBidsHuntCopper", left, 260, -113, 26, 2, true)
    for _, coin in ipairs({ { g, "Gold" }, { s, "Silver" }, { c, "Copper" } }) do
        local t = left:CreateTexture(nil, "OVERLAY")
        t:SetSize(13, 13)
        t:SetTexture("Interface/MoneyFrame/UI-" .. coin[2] .. "Icon")
        t:SetPoint("LEFT", coin[1], "RIGHT", 2, 0)
    end
    Label(left, "GameFontNormal", "TOPLEFT", 14, -144, "Max quantity per buy:")
    local qty = Box("CheapBidsHuntQty", left, 172, -141, 60, 5, true)
    local scanFS = Label(left, "GameFontNormalSmall", "TOPLEFT", 14, -168, nil, 300)

    local filling = false
    local function Typed()
        if filling then return end
        if not H.ItemID() then return Say("Choose the item first: each item keeps its own price.") end
        H.SetMaxPrice((tonumber(g:GetText()) or 0) * 10000 + (tonumber(s:GetText()) or 0) * 100
                      + (tonumber(c:GetText()) or 0))
    end
    g:SetScript("OnTextChanged", Typed); s:SetScript("OnTextChanged", Typed); c:SetScript("OnTextChanged", Typed)
    qty:SetScript("OnTextChanged", function(self)
        if not filling then H.SetMaxQty(tonumber(self:GetText()) or 0) end
    end)
    function H.ShowInputs()
        filling = true
        local v = H.MaxPrice()
        g:SetText(v >= 10000 and tostring(math.floor(v / 10000)) or "")
        s:SetText(v >= 100 and tostring(math.floor(v % 10000 / 100)) or "")
        c:SetText(v > 0 and tostring(v % 100) or "")
        qty:SetText(tostring(H.MaxQty()))
        filling = false
    end

    local watchBtn = CreateFrame("Button", "CheapBidsHuntWatch", left, "UIPanelButtonTemplate")
    watchBtn:SetSize(75, 24); watchBtn:SetPoint("TOPLEFT", left, "TOPLEFT", 12, -186)
    watchBtn:SetScript("OnClick", function()
        if H.watching then H.Stop("Stopped.") else H.Start() end
    end)

    local buyBtn = CreateFrame("Button", "CheapBidsHuntBuy", left, "UIPanelButtonTemplate")
    buyBtn:SetSize(75, 24); buyBtn:SetPoint("LEFT", watchBtn, "RIGHT", 4, 0)
    buyBtn:SetScript("OnClick", function() H.Press() end)
    H.buyButton = buyBtn

    local offerFS = Label(left, "GameFontNormal", "TOPLEFT", 14, -218, nil, 300)
    local statusFS = Label(left, "GameFontHighlightSmall", "TOPLEFT", 14, -244, nil, 300)
    local hint = Label(left, "GameFontDisableSmall", "BOTTOMLEFT", 14, 12,
        "One click buys once, never above your price.\nHotkey: make a macro /click CheapBidsHuntBuy", 300)

    local right = Panel(p)
    right:SetPoint("TOPLEFT", left, "TOPRIGHT", 4, 0)
    right:SetPoint("BOTTOMRIGHT", p, "BOTTOMRIGHT", -4, 4)
    local headL = Label(right, "GameFontNormal", "TOPLEFT", 12, -10)
    local headR = Label(right, "GameFontNormal", "TOPRIGHT", -12, -10)
    local rows = {}
    for i = 1, ROWS do
        local row = CreateFrame("Button", nil, right)
        row:SetHeight(22)
        row:SetPoint("TOPLEFT", right, "TOPLEFT", 8, -8 - i * 22)
        row:SetPoint("TOPRIGHT", right, "TOPRIGHT", -8, -8 - i * 22)
        row.back = row:CreateTexture(nil, "BACKGROUND")
        row.back:SetAllPoints()
        row.l = Label(row, "GameFontHighlight", "LEFT", 4, 0)
        row.r = Label(row, "GameFontHighlight", "RIGHT", -4, 0)
        row:SetScript("OnClick", function(self) if self.itemID then H.SetItem(self.itemID) end end)
        rows[i] = row
    end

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
        local max = H.MaxPrice()
        headL:SetText(H.matches and "Item" or "Price each")
        headR:SetText(H.matches and "Cheapest" or "Available")
        for i = 1, ROWS do
            local row = rows[i]
            local m = H.matches and H.matches[i]
            local r = not H.matches and H.rows and H.rows[i]
            row.itemID = m and m.itemID or nil
            if m then
                row.l:SetText(m.name); row.r:SetText(Coins(m.price))
                row.back:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0.08)
            elseif r then
                row.l:SetText(Coins(r.price)); row.r:SetText(tostring(r.qty))
                if max > 0 and r.price <= max then row.back:SetColorTexture(0.1, 0.55, 0.1, 0.55)
                else row.back:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0.08) end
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

-- shift-click an item while the tab is open picks it
if HandleModifiedItemClick then
    hooksecurefunc("HandleModifiedItemClick", function(link)
        if not (H.panel and H.panel:IsShown() and link and IsShiftKeyDown()) then return end
        local id = tonumber(string.match(link, "item:(%d+)"))
        if id then H.SetItem(id) end
    end)
end
