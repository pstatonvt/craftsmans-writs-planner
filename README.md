![Craftsman's Writs Planner](assets/banner.png)

Hover or click a **Craftsman's Writ** and see which other writs deliver on the same continent, so you can buy a batch on the auction house and hand them all in on one trip. For WoW Forever.

## Features

- **Writ tooltips** (auction house, bags, chat links): who the customer is and where they stand (zone and coordinates), the item they want with its Auctionator price and how many you already have, your faction's reputation reward, and how many other writs deliver on the same continent, with the same-zone ones named.
- **Trip planner**: click a writ in the auction house list (or Alt-click one) and the planner opens beside the auction house. It lists the other writs for that continent, same zone first, each with the writ's price plus the item's price. Tick writs to build a trip and see its total cost.
- **Scan writs**: one click searches the whole auction house for writs (whatever category or filters you have selected) and remembers which are listed and at what price. Searches you do yourself are remembered too. A scan that's interrupted or doesn't finish never marks writs as sold out.
- **Hard-to-reach customers are skipped**: writs whose customer stands in a town of the other faction aren't recommended to you (their tooltip still says where they are). Towns are found from flight masters and innkeepers only one faction can use; neutral hubs like Gadgetzan don't count. No customer known today is in one.
- **Waypoints**: one TomTom waypoint per customer on your trip (a map pin for the first stop if you don't use TomTom), and the stops listed in chat.
- **Auctionator shopping list** for your trip: the writs you don't have yet plus the items they ask for, minus what you own.
- **Done today**: writs are daily quests, so each character can hand each one in once a day. Writs you've already handed in today on this character are marked "done today" in the planner and tooltips, sorted to the bottom of their zone, can't be added to a trip, and are left out of waypoints and the shopping list until the daily reset.
- **Clear about what it's planning around**: the box at the top of Plan a trip is labelled "Planning around"; click any other writ to switch, or the small x to clear it.
- **My writs**: every writ in your bags, by zone, with what's still to buy, plus the writs your other characters carry.
- **Learns as you go**: nobody's data has how many items each writ wants, and Questie lacks 13 customers. When you read a writ (right-click it), the addon takes the count and the map marker from your quest log; when you hand one in, it records exactly where the customer stands. All of it is remembered account-wide. Until a count is known, the item shows as `x?` and costs are marked `+?` (priced as one item).

## Usage

| Action | What it does |
| --- | --- |
| Hover a writ | Customer, item, price, reward and nearby writs |
| Click a writ in the auction house list | Plan a trip around it |
| Alt-click a writ (chat, or bags away from the AH) | Plan a trip around it |
| In the planner: click a row | Plan around that writ instead |
| In the planner: the x on the Planning around box | Stop planning around that writ |
| Right-click a row, or tick its box | Add to or remove from your trip |
| Shift-click a row | Search the auction house for that writ (in Auctionator's Shopping tab if you use it) |
| Ctrl-click a row | Search the auction house for the item it wants |

Slash commands (`/writs`, also `/cwp`):

- `/writs`: open or close the planner
- `/writs mine`: the My writs page
- `/writs scan`: search the auction house for writs (at the auction house)
- `/writs waypoints`: waypoints for your trip (or for the writs in your bags)
- `/writs shop`: Auctionator shopping list for your trip
- `/writs learn`: read item counts and customers from your quest log (also done at login)
- `/writs list`: print the writs in your bags and where they go
- `/writs options`, `/writs status`, `/writs minimap`, `/writs reset`, `/writs help`

Options are in the planner (Options button), on the minimap button (right-click), and under Esc → Options → AddOns.

## Works with

- **Auctionator** (optional): item prices and the shopping list. Without it, item prices show as "no price".
- **TomTom** (optional): waypoints for every stop.
- **Questie** (optional): exact zone maps for waypoints.

## Installation

Unzip into `World of Warcraft\_forever_\Interface\AddOns\` so that you have `AddOns\CraftsmansWritsPlanner\CraftsmansWritsPlanner.toc`, then restart the game.

## Data

Writs, items, customer locations and faction towns come from the QuestieDB addon, extracted by `tools/gen_data.py` into `Data.lua`. Run it again after a Questie update to pick up customers Questie didn't know before.

English game clients only for now: the writ search and continent names are in English.

## Development

- `python tools/gen_data.py`: rebuild `Data.lua` from the installed QuestieDB
- `python tests/test_craftsmanswritsplanner.py`: feature tests on a fake WoW client (needs `lupa`)
- `python tools/make_art.py`: redraw the logo, banner and icon (needs Pillow)

## License

MIT

## Support

Enjoying it? [Buy me a coffee](https://buymeacoffee.com/pstaton)
