-- Phantom Postal configuration. Edit, then `restart phantompostal`
-- in the server console. Most of the map itself is made in the
-- game with /postaleditor (admins), not here.
-- Created by BlckPhantom
Config = {
    -- Other Phantom scripts. None is needed, this one works on its own.
    -- true: work with it when it's on the server. false: ignore it.
    phantom_scripts = {
        inventory = true,    -- a GPS item (see `gps` below)
        doorlock = true,     -- its lockpick alerts may ask for a postal
    },

    -- Small HUD top-right showing nearest postal, distance and zone.
    dial_default = true,
    -- "phantom" = the radar HUD: postals around you, your heading,
    -- the code and how far (default; falls back to the text dial if
    -- the web page can't run).
    -- "dial" = small coloured text dial.
    ui_style = "phantom",
    -- How often the HUD checks position (milliseconds).
    update_ms = 500,
    -- /postal marker clears itself within this many metres.
    arrive_radius = 100,
    -- Map marker kind for /postal. "next" gives a checkpoint beam.
    -- Used when the GPS route is off or not available.
    marker_kind = "next",
    -- /postal sets a real GPS route to the code (build 196+).
    gps_route = true,

    -- Postal numbers on the game's own map (build 196+).
    map_numbers = true,
    map_numbers_label = "Postal",
    -- What each player's map shows to start with. They change their
    -- own with /postalmap. "zone" (only the postals of the region
    -- they're in; it switches as they enter the next one, and shows
    -- what is near when they're in none), "all", "near" (within
    -- near_radius metres) or "off".
    map_mode = "zone",
    near_radius = 1500,
    -- How far apart numbers are when the map is zoomed right out, so
    -- it isn't a wall of numbers. 0 shows all of them at any zoom.
    map_numbers_spread = 300,

    -- "Entering <zone>" banner when a player crosses into a zone.
    zone_banner = true,

    -- Who may use the editor besides server admins (permissions.txt).
    admin_ace = "phantompostal.admin",

    -- Making postals by themselves.
    auto = {
        -- Learn where players go: a sample of each moving player
        -- every few seconds, kept as a coarse grid of places (no
        -- names, no times). The editor turns it into postals.
        learn = true,
        learn_every = 4,
        -- A place must have been passed this often to get a postal.
        min_visits = 2,
        -- Metres between postals made by any of the three ways.
        spacing = 180,
        -- First code for new and renumbered postals.
        start_code = 100,
        -- Zones made by the editor: square size in metres, and the
        -- fewest postals a zone keeps (smaller ones join a neighbour).
        zone_size = 1500,
        zone_min = 4,
        -- New postals join the zone of their nearest older postal.
        zones_after = true,
    },

    -- With Phantom Inventory running: a GPS item players can carry and
    -- wear in the Gadget slot. Using it shows the nearest postal.
    gps = {
        item = "gps",          -- nil: no item
        label = "GPS", weight = 250, rarity = "rare",
        -- true: the HUD, the numbers on the map, /postal and
        -- /nearestpostal only work for players who carry one. Without
        -- Phantom Inventory everyone has them, whatever this says.
        needed = false,
    },

    -- Valid postal code range.
    code_min = 1,
    code_max = 99999,

    -- Seed default_postals into the saved map on first run.
    use_default_postals = true,
    -- Format: { code = 1042, x = 123.4, y = -567.8, z = 10 }
    -- Admins build the map in game, export with /postalexport, and
    -- shared maps can land here.
    default_postals = {
    },

    -- Texts players read. Translate freely. %s is filled in.
    text = {
        postal = "POSTAL",
        no_map = "NO MAP YET",
        target = "TARGET",
        entering = "Entering",
        nearest = "Nearest postal",
        arrived = "Arrived at postal %s.",
        need_gps = "You need a GPS for that.",
    },
}
