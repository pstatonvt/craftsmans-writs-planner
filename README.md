![Craftsman's Writs Planner](assets/banner.png)

Hover or click a **Craftsman's Writ** and see which other writs deliver on the same continent, so you can buy a batch on the auction house and hand them all in on one trip. For WoW Forever.

## Features

- **Writ tooltips** (auction house, bags, chat links): who the customer is and where they stand (zone and coordinates), the item they want with its Auctionator price and how many you already have, the reputation reward, and how many other writs deliver on the same continent, with the same-zone ones named.
- **Trip planner**: click a writ in the auction house list (or Alt-click any writ) and the planner opens beside the auction house. It lists the other writs for that continent, same zone first, each with the writ's price plus the item's price. Tick writs to build a trip and see its total cost.
- **Scan writs**: one click searches the auction house for every writ and remembers which are listed and at what price. Searches you do yourself are remembered too.
- **Hard-to-reach customers are skipped**: writs whose customer stands in a town of the other faction aren't recommended to you (their tooltip still says where they are).
- **Waypoints**: one TomTom waypoint per customer on your trip (a map pin for the first stop if you don't use TomTom), and the stops listed in chat.
- **Auctionator shopping list** for your trip: the writs you don't have yet plus the items they ask for, minus what you own.
- **My writs**: every writ in your bags, by zone, with what's still to buy, plus the writs your other characters carry.
- **Learns as you go**: Questie doesn't know every writ's item count or customer. When you read a writ (right-click it), the addon takes the count and the map marker from your quest log and remembers them account-wide.

## Usage

| Action | What it does |
| --- | --- |
| Hover a writ | Customer, item, price, reward and nearby writs |
| Click a writ in the auction house list | Plan a trip around it |
| Alt-click a writ (bags, chat, AH) | Plan a trip around it |
| In the planner: click a row | Plan around that writ instead |
| Right-click a row, or tick its box | Add to or remove from your trip |
| Shift-click a row | Search the auction house for that writ |
| Ctrl-click a row | Search the auction house for the item it wants |

Slash commands (`/writs`, also `/cwp`):

- `/writs`: open or close the planner
- `/writs mine`: the My writs page
- `/writs scan`: search the auction house for writs (at the auction house)
- `/writs waypoints`: waypoints for your trip (or for the writs in your bags)
- `/writs shop`: Auctionator shopping list for your trip
- `/writs learn`: read item counts and customers from your quest log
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

Writs, items and customer locations come from the QuestieDB addon, extracted by `tools/gen_data.py`. Run it again after a Questie update to pick up customers Questie didn't know before. Faction towns used for the hard-to-reach check are in `Towns.lua`.

## Development

- `python tools/gen_data.py`: rebuild `Data.lua` from the installed QuestieDB
- `python tests/test_craftsmanswritsplanner.py`: feature tests on a fake WoW client (needs `lupa`)
- `python tools/make_art.py`: redraw the logo, banner and icon (needs Pillow)

## License

MIT
