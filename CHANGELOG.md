# v2.4.0

WoW Forever only:

- CB Hunt now watches up to 20 items, each with its own max price and quantity. They share one `start` and one `buy` button, and one click still makes one purchase.
- One request checks the lowest price of the whole list, so a long list is checked about as often as a single item. While something on it is cheap, that drops to about every 1.3 seconds.
- New `Keep in bags` field. No purchase takes your money below that amount.
- Hovering the item icon shows the item's tooltip.

# v2.3.0

WoW Forever only:

- New CB Hunt tab. Pick an item, set the most you'll pay for one and press `start`. The tab keeps re-reading that item's auctions and plays a sound when something is at or below your price. One click on `buy` checks the price and buys. If the price has gone up, nothing is bought.
- Commodities are now recognised when the addon looks up lots to bid on.

# v2.2.1

- Fixed a Lua error when pressing `dis. loot`.

# v2.2.0

- `dis. loot` now subtracts the 5% auction house cut from the profit. Lots whose margin the cut eats are no longer listed, and buying them goes through the usual price protection.
- Experimental WoW Forever support for the new auction house.
- The CheapBids tab has a solid background, so other addons' panels no longer show through it.
- The progress bar keeps moving while the server prepares the full scan.
- New `/cb stats` command prints what the last scan contained.

# v2.1.1

- Auctionator can stay enabled while you bid, so the in-game reminders now only mention Auctioneer.

# v2.1.0

First public release, for TBC Classic Anniversary 2.5.6.

- Full auction house scan with bid, buyout and time-left filters.
- Manual bidding and buyout from a sortable table, with price protection.
- "my bids" view that highlights outbid lots and lets you re-bid them.
- "Auc min" lowest-buyout price in the table and on item tooltips.
- "dis. loot" view of lots worth buying out and disenchanting.
- Optional modules: Disenchant, Prospect and CompactBrowse.
