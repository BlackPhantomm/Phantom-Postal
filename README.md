# Phantom Postal

Created by BlckPhantom

![Phantom Postal 2.0](docs/showcase.jpg)

Postals, zones and blips for FasterMP servers, all in one map editor. Place
them by hand, or let the server make them for you. Players get a radar HUD,
postal numbers on the game's own map, an "Entering ..." banner when they cross
into a new region, and /nearestpostal.

Concept ported from DevBlocky's nearest-postal for FiveM (MIT). The code is
written for the FasterMP API.

Free (MIT).

## What's in it

- **Map editor** (`/postaleditor`, admins). Postals, zones and blips on one map.
  Click to add, drag to move, drag a box to select many, hold to delete.
- **Postals made for you.** Three ways, and each keeps postals one space apart
  without touching the ones you have:
  - *From player traffic.* The server notes where players drive (a coarse grid
    of places, with no names or times) and puts postals on the roads people use
    most. The more people play, the better it gets.
  - *Drive mode.* Drive around, and a postal drops every block. Your game names
    its street.
  - *Street sweep.* Your game reads the street names around you, and every
    street gets postals, crossings first.
  - Undo takes back the last batch.
- **Regions (zones).** Made for you from the postals, or drawn by hand, each
  with its own colour. Renumber the map in rows, or a hundred per region.
- **Regions on the map.** By default each player's map shows only the postals
  of the region they're in, and switches as they enter the next one. Outside
  every region it shows the nearby ones. Zoomed out, the numbers are spread
  out; the closer you zoom, the more show. Players can pick `all`, `zone`,
  `near` or `off` with `/postalmap`.
- **"Entering ..." banner** when a player crosses into a region.
- **Blips.** The game's own icons and colours on everyone's map, from the same
  editor. Up to 99.
- **Radar HUD.** Postals around you, your heading, the nearest code, how far
  and which way. It turns amber when you've set a target with `/postal`.
- **/nearestpostal.** A card with the code, distance, direction, region, and
  the street and cross street.
- **Your own map picture** under the editor (see below).

## Install

1. Copy the `phantompostal` folder into your server's `resources/`.
2. In the server console: `refresh`, then `start phantompostal`.
3. In game, as an admin: `/postaleditor`.
4. Tune `phantompostal/config.luau` if you like, then `restart phantompostal`.

Server admins can use the editor. To let others in, give them the
`phantompostal.admin` permission (`admin_ace` in the config).

## A map picture under the editor

The editor can show a picture of the map under the postals. Phantom Postal
doesn't ship one: use your own, such as a screenshot of the pause map.

1. Save it as `phantompostal/ui/map.jpg` (or `map.png`), north up.
2. Add it to `files` in `phantompostal/resource.toml`:
   `files = ["ui/index.html", "ui/style.css", "ui/app.js", "ui/map.jpg"]`
3. `restart phantompostal`, open the editor, then go to **Settings → Map picture**.
4. Line it up. Either:
   - stand on a spot you can find on the picture, press **Pin where I stand**,
     and click that spot on the picture. Do the same at a second spot far
     away (close the editor to walk there). Or
   - press **By hand**, drag the picture into place, use the wheel to size it,
     and press **Save**.

The placement is saved on the server, so every admin sees it lined up. Only
the editor shows the picture; players' maps are the game's own.

## Commands

| Command | What it does |
|---|---|
| /postal <code> | GPS route to that code; clears when you arrive |
| /postal clear | Takes the route off |
| /nearestpostal | Card with your nearest postal, distance, direction, region and street |
| /whereami | Nearest postal, distance and direction, as text |
| /zone | The region you're in |
| /postalmap all, zone, near or off | What your map shows |
| /postalhide, /postalshow | HUD off or on |
| /postallist | Postals near you |
| /postaleditor | The map editor (admins) |
| /postaladd <code> | A postal where you stand (admins) |
| /postalremove <code> | Removes a postal (admins) |
| /postalsurvey on [spacing], /postalsurvey off | Drive mode without the editor (admins) |
| /postalgenerate [spacing] [min visits] | Postals from player traffic (admins) |
| /postalexport | Prints the map to share or merge (admins) |
| /postalreset | Back to the config's postals (admins) |
| /postalhelp | Command list |

## Config

`phantompostal/config.luau` has:

- the HUD (on by default, `ui_style`, update speed);
- the map numbers (`map_mode`, `map_numbers_spread`, `near_radius`);
- the zone banner;
- the GPS route;
- the `auto` block: traffic learning, spacing, first code, zone size;
- the code range;
- `gps`: with Phantom Inventory, a GPS item. Using it shows the nearest postal.
  `needed = true` makes the HUD, the numbers on the map, /postal and
  /nearestpostal work only for players who carry one;
- the texts players read, to translate them.

Settings changed in the editor's Settings tab are saved on the server and win
over the config.

## Other Phantom scripts

None of them is needed. This one works on its own, and works with the others
when they are on the same server. `phantom_scripts` at the top of the config has
a yes or no for each:

| Script | What you get together |
|---|---|
| `inventory` | A GPS item. It can be required (`gps.needed`) |
| `doorlock` | Its lockpick alerts say the nearest postal |

`true` works with it when it runs, `false` ignores it. Start order doesn't matter.

## For other scripts

```lua
call("phantompostal", "postal_coords", 1042)   --> {code, x, y, z} or nil
call("phantompostal", "nearest_postal", x, y)  --> {code, distance, x, y, z, zone?} or nil (zone: its name)
call("phantompostal", "zone_at", x, y)         --> the region's name, or nil
```

## Testing status

v2.1.1.

**Checked:**

- Server, on a real FasterMP p11.202 server with scripted test players
  (`tests/postal.test.mjs`, 8 tests):
  - only editors can change the map;
  - /nearestpostal gives the right code, distance and direction;
  - drive mode, and only its admin can name a street;
  - postals from traffic, with idling not counted;
  - auto zones and renumbering;
  - the blip icon list and cap;
  - the map picture placement;
  - saving across a restart;
  - the GPS item, with Phantom Inventory alone and with XEL.
- The page, in a browser:
  - every editor tab, the HUD, banner and card;
  - an empty map;
  - lining up the picture with two pins.

**Not checked in the game yet:** the HUD and radar on screen, the map numbers
switching by region, the banner, the street names from drive mode and the
street sweep, and the editor's mouse and keyboard focus. Screenshot any
F9/console errors and they'll get fixed.

## Changelog

- **v2.1.1.** A yes or no for each other Phantom script (`phantom_scripts`).
- **v2.1.0.** The GPS item for Phantom Inventory. The HUD steps aside while the
  inventory is open.
- **v2.0.0.**
  - The map editor, with postals, zones and blips.
  - Postals made from traffic, drive mode or a street sweep.
  - Regions, with the "Entering ..." banner, and region-by-region map numbers
    (the new default).
  - /nearestpostal, the radar HUD, and the owner's map picture under the editor.
  - Fixed: directions in /whereami were wrong (Luau's `math.atan` ignores a
    second argument; it now uses `math.atan2`).
- **v1.2.1.** Checked on build 197. If the game refuses the GPS route, /postal
  falls back to the checkpoint marker.
- **v1.2.0.** Map numbers and the GPS route (build 196).
- **v1.1.0.** The Phantom HUD.
- **v1.0.0.** First release.

## Runner notes

Phantom Postal runs on FasterMP, whichever runner a player uses (Vodka,
LarpCity or another). The HUD is a web page overlay. If a player's setup can't
show web pages, it falls back to a plain text dial by itself.

## License

Free under MIT. Created by BlckPhantom.
Original concept: DevBlocky's nearest-postal (MIT).
