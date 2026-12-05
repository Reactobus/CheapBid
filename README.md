# CheapBids

An auction house addon for World of Warcraft **TBC Classic Anniversary 2.5.6** and
**WoW Forever** (experimental).

It scans the whole auction house, lists the cheapest bids (1-99 copper by default),
and lets you bid or buy out from a fast sortable table. Every bid and buyout is a
click of yours. CheapBids is **not** a bot and never buys anything on its own.

## Install

Install it through CurseForge, or copy these folders into
`World of Warcraft\_anniversary_\Interface\AddOns\` and restart the game:

- `CheapBids` (required)
- `CheapBids_Disenchant` (optional)
- `CheapBids_Prospect` (optional)
- `CheapBids_CompactBrowse` (optional, TBC only)

On WoW Forever use `World of Warcraft\_forever_\Interface\AddOns\` instead. Forever has the
modern auction house: after a scan CheapBids looks up each cheap lot on the server in the
background, and a lot that has not been found yet needs a second click to bid.

> **Important:** disable Auctioneer while bidding. It overwrites the shared auction
> list, so bids hit stale data. Auctionator works fine alongside CheapBids.

## Use

1. Open the auction house and pick the **CheapBids** tab.
2. Press `scan auc` for a full scan (server cooldown is about 15 minutes).
3. Set the **Bid**, **Buyout** and **Time left** filters, then press `search`.
4. Click a row, then press `bid` or `buy` (or double-click the row to bid). Bid soon
   after scanning, because scan results go stale.

Other buttons:

- `my bids` shows your bids, outbid lots first in red, so you can re-bid them.
- `dis. loot` lists lots worth buying out and disenchanting (needs the Disenchant module).
  `Dis. profit` is what is left after the 5% auction house cut and the buyout.

## CB Hunt (WoW Forever only)

For catching underpriced listings of up to 20 items:

1. Open the **CB Hunt** tab. Add items by dragging them onto the square, or type a name and press `find`.
2. For each item, click its row and set the most you will pay for one and the most to buy in one click.
   `Keep in bags` is the gold that stays with you: no purchase takes your money below it.
3. Press `start`. One request checks the lowest price of the whole list; a row turns green when it is on sale at your price.
4. `buy` lights up when there is something to buy; the line under it says which item, how many and
   for how much. One click buys that once, never above your price. `x` takes an item off the list, and the mouse wheel scrolls it when there are more than 10.

With several items the whole list is checked about every 0.7 seconds, or every 1.3 while something
on it is cheap enough to be read in full.

Nothing is bought without a click: the game requires one, and CheapBids is not a bot.
To use a key instead of the mouse, bind a macro with `/click CheapBidsHuntBuy`.

Slash commands: `/cb` opens the tab, `/cbde` toggles the disenchant tooltip, `/cbpr` the
prospecting tooltip, `/cbrowse` the compact Browse tab. A bid hotkey and all options are
in the game settings (Key Bindings, and Interface -> AddOns -> CheapBids).

## Limits

- Bids must come from a real click or key press. This is a Blizzard restriction, so
  bulk auto-bidding is not possible.
- The client reports only four time-left buckets (`<30m`, `30m-2h`, `2-12h`, `>12h`), so
  12, 24 and 48 hour auctions look the same to buyers.

## Credits and license

CheapBids is free software under the [GNU GPL v2 or later](LICENSE).

- `CheapBids_Disenchant` and `CheapBids_Prospect` use data and logic from
  [Enchantrix](http://enchantrix.org/) by Norganna's AddOns (GPL v2 or later).
- `CheapBids_CompactBrowse` is derived from Auc-Util-CompactUI, part of
  [Auctioneer](http://auctioneeraddon.com/) by Norganna's AddOns (GPL v2 or later).

Design notes for contributors are in `CLAUDE.md`, and releasing is covered in
`docs/CURSEFORGE.md`.
