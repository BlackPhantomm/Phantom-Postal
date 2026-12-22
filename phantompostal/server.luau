-- Phantom Postal server: the postal map, zones, blips, the map
-- editor, and making postals by themselves.
-- Created by BlckPhantom
-- Concept ported from DevBlocky's nearest-postal (FiveM, MIT).
-- Code rewritten for the FasterMP API.
--
-- The server owns everything here. Clients get a copy to draw the
-- HUD, the map numbers and the blips. Edits come from admins only
-- and are checked here, then pushed to everyone.
--
-- Postals can be made three ways besides by hand:
--   traffic  the server notes where players move (a coarse grid of
--            places, no names) and lays postals along those routes
--   drive    an admin drives; a postal drops every `spacing` metres
--   sweep    an admin's game reads street names around them and
--            sends the spots that are on a street

local cfg = Config or {}
local AUTO = cfg.auto or {}
local EVENT = "phantompostal:"

local MAX_POSTALS = 2000      -- FasterMP draws up to 2,000 map numbers
local MAX_BLIPS = 99          -- 100 map marks per resource, one kept for /postal
local MAX_ZONES = 200
local HEAT_CELL = 50          -- metres, one traffic sample cell
local MAX_HEAT = 30000

----------------------------------------------------------------------
-- Small helpers
----------------------------------------------------------------------

local function log_console(text)
    print("[phantompostal] " .. text)
end

local function num(v, lo, hi)
    local n = tonumber(v)
    if not n or n ~= n or n == math.huge or n == -math.huge then return nil end
    if (lo and n < lo) or (hi and n > hi) then return nil end
    return n
end

local function int(v, lo, hi)
    local n = num(v, lo, hi)
    if not n or n % 1 ~= 0 then return nil end
    return n
end

local function text(v, max)
    if type(v) ~= "string" then return nil end
    local s = v:gsub("[%c]", ""):match("^%s*(.-)%s*$")
    if s == "" then return nil end
    return s:sub(1, max)
end

local function xyz(pos)
    if type(pos) ~= "table" then return nil end
    local x = num(pos.x or pos[1], -100000, 100000)
    local y = num(pos.y or pos[2], -100000, 100000)
    local z = num(pos.z or pos[3], -100000, 100000) or 0
    if not x or not y then return nil end
    return x, y, z
end

local function round(v, step)
    return math.floor(v / step + 0.5) * step
end

local function dist2d(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

-- Heading words: 0 = north (+y), east is +x.
local function compass(dx, dy)
    local dirs = { "north", "northeast", "east", "southeast",
        "south", "southwest", "west", "northwest" }
    local ang = math.deg(math.atan2(dx, dy)) % 360
    return dirs[math.floor((ang + 22.5) / 45) % 8 + 1]
end

----------------------------------------------------------------------
-- Stored data
----------------------------------------------------------------------

-- postal = {code, x, y, z, zone?, street?}
-- zone   = {id, name, color}
-- blip   = {id, x, y, z, label, icon, colour, listed}
-- heat   = {["gx,gy"] = {x, y, z, n}}   running average of samples
local postals = store.get("postals")
local zones = store.get("zones") or {}
local blips = store.get("blips") or {}
local heat = store.get("heat") or {}
local settings = store.get("settings") or {}
local next_zone = store.get("next_zone") or 1
local next_blip = store.get("next_blip") or 1
local last_batch = {}         -- codes made by the last generate, for undo

local heat_count = 0
for _ in pairs(heat) do heat_count += 1 end

local function code_ok(code)
    return code ~= nil and code == math.floor(code)
        and code >= (cfg.code_min or 1)
        and code <= (cfg.code_max or 99999)
end

local function save_postals() pcall(store.set, "postals", postals) end
local function save_zones()
    pcall(store.set, "zones", zones)
    pcall(store.set, "next_zone", next_zone)
end
local function save_blips()
    pcall(store.set, "blips", blips)
    pcall(store.set, "next_blip", next_blip)
end
local function save_settings() pcall(store.set, "settings", settings) end

local function seed()
    postals = {}
    if cfg.use_default_postals ~= false then
        for _, p in ipairs(cfg.default_postals or {}) do
            local x, y, z = xyz(p)
            local code = type(p) == "table" and int(p.code)
            if code and code_ok(code) and x then
                postals[#postals + 1] = { code = code, x = x, y = y, z = z }
            end
        end
    end
    save_postals()
end

if type(postals) ~= "table" then seed() end

-- Settings an admin can change in the editor, over the config.
local function setting(key)
    local v = settings[key]
    if v ~= nil then return v end
    if key == "map_mode" then return cfg.map_mode or "zone" end
    if key == "spread" then return cfg.map_numbers_spread or 300 end
    if key == "near_radius" then return cfg.near_radius or 1500 end
    if key == "zone_banner" then return cfg.zone_banner ~= false end
    if key == "spacing" then return AUTO.spacing or 180 end
    if key == "start" then return AUTO.start_code or 100 end
    return nil
end

----------------------------------------------------------------------
-- Lookups
----------------------------------------------------------------------

local by_code = {}
local zone_by_id = {}

local function reindex()
    table.clear(by_code)
    for i, p in ipairs(postals) do by_code[p.code] = i end
    table.clear(zone_by_id)
    for _, z in ipairs(zones) do zone_by_id[z.id] = z end
    -- A postal whose zone is gone has none.
    for _, p in ipairs(postals) do
        if p.zone and not zone_by_id[p.zone] then p.zone = nil end
    end
end
reindex()

local function find(code)
    local i = code and by_code[code]
    return i and postals[i] or nil, i
end

local function nearest(x, y, skip)
    local best, best_d = nil, nil
    for _, p in ipairs(postals) do
        if p ~= skip then
            local d = dist2d(p.x, p.y, x, y)
            if not best_d or d < best_d then best, best_d = p, d end
        end
    end
    return best, best_d
end

-- The lowest free code at or after `from`.
local function free_code(from)
    local c = math.max(from or setting("start"), cfg.code_min or 1)
    while by_code[c] do c += 1 end
    if not code_ok(c) then return nil end
    return c
end

local function next_code()
    local top = setting("start") - 1
    for _, p in ipairs(postals) do
        if p.code > top then top = p.code end
    end
    return free_code(top + 1)
end

----------------------------------------------------------------------
-- Sending
----------------------------------------------------------------------

local function zone_list()
    local out = {}
    for _, z in ipairs(zones) do out[#out + 1] = { z.id, z.name, z.color } end
    return out
end

local function blip_list()
    local out = {}
    for _, b in ipairs(blips) do
        out[#out + 1] = {
            id = b.id, x = b.x, y = b.y, z = b.z, label = b.label,
            icon = b.icon, colour = b.colour, listed = b.listed == true,
        }
    end
    return out
end

local function client_settings()
    return {
        dial_default = cfg.dial_default ~= false,
        ui_style = cfg.ui_style or "phantom",
        update_ms = cfg.update_ms or 500,
        arrive_radius = cfg.arrive_radius or 100,
        marker_kind = cfg.marker_kind or "next",
        map_numbers = cfg.map_numbers ~= false,
        map_numbers_label = cfg.map_numbers_label or "Postal",
        map_mode = setting("map_mode"),
        spread = setting("spread"),
        near_radius = setting("near_radius"),
        zone_banner = setting("zone_banner"),
        gps_route = cfg.gps_route ~= false,
        text = cfg.text or {},
        need_gps = type(cfg.gps) == "table" and cfg.gps.item ~= nil and cfg.gps.needed == true
            and not (type(cfg.phantom_scripts) == "table" and cfg.phantom_scripts.inventory == false),
    }
end

----------------------------------------------------------------------
-- The GPS item (Phantom Inventory, optional)
----------------------------------------------------------------------

local INV = "phantominventory"
-- No GPS item at all with the inventory switched off in the config.
local WITH = type(cfg.phantom_scripts) == "table" and cfg.phantom_scripts or {}
local GPS = WITH.inventory ~= false and type(cfg.gps) == "table" and cfg.gps.item and cfg.gps or nil
local told_gps = {}       -- source -> what their game was last told

local function has_gps(source)
    if source == 0 or not GPS or not GPS.needed or not call then return true end
    -- nil: no inventory here. While it loads, nobody has one yet.
    if call(INV, "isReady") == nil then return true end
    return call(INV, "hasItem", source, GPS.item) == true
end

local function push_gps(source, again)
    if not GPS or not GPS.needed then return end
    local has = has_gps(source)
    if told_gps[source] == has and not again then return end
    told_gps[source] = has
    net.emit(source, EVENT .. "gps", has)
end

-- The map goes in chunks (a net message is capped at 1 MiB).
local CHUNK = 400
local function push_map(id)
    local total = math.max(1, math.ceil(#postals / CHUNK))
    for c = 1, total do
        local items = {}
        for i = (c - 1) * CHUNK + 1, math.min(c * CHUNK, #postals) do
            local p = postals[i]
            items[#items + 1] = { p.code, round(p.x, 0.1), round(p.y, 0.1), round(p.z or 0, 0.1), p.zone or 0 }
        end
        local data = { chunk = c, total = total, items = items }
        if c == 1 then
            data.settings = client_settings()
            data.zones = zone_list()
            data.blips = blip_list()
        end
        net.emit(id, EVENT .. "map", data)
    end
end

local function push_all()
    for _, p in ipairs(players() or {}) do push_map(p.id) end
end

local function reply(id, msg)
    if id == 0 then log_console(msg) else notice(id, msg) end
end

local function panel(id, title, lines)
    if id == 0 then
        log_console(title)
        for _, line in ipairs(lines) do log_console(line) end
    else
        net.emit(id, EVENT .. "panel", title, lines, 25)
    end
end

on("player_joined", function(p)
    push_gps(p.id, true)
    push_map(p.id)
end)

-- For commands: true, or tells them they need one.
local function gps_or_say(source)
    if has_gps(source) then return true end
    reply(source, cfg.text and cfg.text.need_gps or "You need a GPS for that.")
    return false
end

----------------------------------------------------------------------
-- Who may edit
----------------------------------------------------------------------

local function is_editor(source)
    if source == 0 then return true end
    if is_admin and is_admin(source) then return true end
    if cfg.admin_ace and permission and permission.allowed then
        local ok, yes = pcall(permission.allowed, source, cfg.admin_ace)
        if ok and yes == true then return true end
    end
    return false
end

----------------------------------------------------------------------
-- Making postals
----------------------------------------------------------------------

-- Adds postals at candidate spots, best first, keeping `spacing`
-- metres from every postal (old and new). Returns how many.
local function lay(candidates, spacing, street_of)
    spacing = num(spacing, 25, 2000) or setting("spacing")
    table.sort(candidates, function(a, b) return (a.w or 1) > (b.w or 1) end)
    local cell = spacing
    local grid = {}
    local function key(x, y) return math.floor(x / cell) .. "," .. math.floor(y / cell) end
    local function put(x, y)
        local k = key(x, y)
        grid[k] = grid[k] or {}
        table.insert(grid[k], { x, y })
    end
    local function clear_of(x, y)
        local gx, gy = math.floor(x / cell), math.floor(y / cell)
        for ix = gx - 1, gx + 1 do
            for iy = gy - 1, gy + 1 do
                for _, q in ipairs(grid[ix .. "," .. iy] or {}) do
                    if dist2d(q[1], q[2], x, y) < spacing then return false end
                end
            end
        end
        return true
    end
    for _, p in ipairs(postals) do put(p.x, p.y) end
    local made = {}
    local code = next_code()
    for _, c in ipairs(candidates) do
        if #postals >= MAX_POSTALS or not code then break end
        if clear_of(c.x, c.y) then
            local p = { code = code, x = round(c.x, 0.1), y = round(c.y, 0.1), z = round(c.z or 0, 0.1) }
            local street = c.street or (street_of and street_of(c))
            if street then p.street = text(street, 48) end
            postals[#postals + 1] = p
            by_code[code] = #postals
            put(p.x, p.y)
            made[#made + 1] = code
            code = free_code(code + 1)
        end
    end
    return made
end

-- Traffic: one sample per moving player every few seconds.
local last_seen = {}

local function sample()
    if AUTO.learn == false then return end
    for _, pl in ipairs(players() or {}) do
        local x, y, z = xyz(pl.pos)
        local was = last_seen[pl.id]
        if x then
            local k = math.floor(x / HEAT_CELL) .. "," .. math.floor(y / HEAT_CELL)
            last_seen[pl.id] = { x, y, k }
            -- Only players on the move count, and once per pass through a
            -- cell: someone standing still, or idling around one spot,
            -- says nothing about where the roads are.
            if was and was[3] ~= k and dist2d(was[1], was[2], x, y) >= 3 then
                local h = heat[k]
                if h then
                    h[4] += 1
                    local n = math.min(h[4], 50)
                    h[1] += (x - h[1]) / n
                    h[2] += (y - h[2]) / n
                    h[3] += (z - h[3]) / n
                elseif heat_count < MAX_HEAT then
                    heat[k] = { x, y, z, 1 }
                    heat_count += 1
                end
            end
        end
    end
end

set_interval(math.max(1000, (num(AUTO.learn_every, 1, 60) or 4) * 1000), sample)
set_interval(60000, function() pcall(store.set, "heat", heat) end)

-- Postals from traffic. Busier cells win, so postals sit on the
-- roads people use most.
local function from_traffic(spacing, min_visits)
    local cands = {}
    min_visits = int(min_visits, 1, 1000) or AUTO.min_visits or 2
    for _, h in pairs(heat) do
        if h[4] >= min_visits then
            cands[#cands + 1] = { x = h[1], y = h[2], z = h[3], w = h[4] }
        end
    end
    return lay(cands, spacing)
end

----------------------------------------------------------------------
-- Zones
----------------------------------------------------------------------

local PALETTE = 12

local function zone_named(name)
    for _, z in ipairs(zones) do
        if z.name:lower() == name:lower() then return z end
    end
    return nil
end

local function unique_name(name)
    if not zone_named(name) then return name end
    for i = 2, 99 do
        local n = name .. " " .. i
        if not zone_named(n) then return n end
    end
    return name .. " " .. next_zone
end

local function new_zone(name, color)
    if #zones >= MAX_ZONES then return nil end
    local z = {
        id = next_zone,
        name = unique_name(text(name, 32) or ("Zone " .. next_zone)),
        color = int(color, 1, PALETTE) or ((next_zone - 1) % PALETTE + 1),
    }
    next_zone += 1
    zones[#zones + 1] = z
    zone_by_id[z.id] = z
    return z
end

-- Zones by area: postals grouped in squares of `size` metres; small
-- groups join the nearest big one. Named after their most common
-- street when the postals know one.
local function auto_zones(size)
    size = num(size, 300, 10000) or AUTO.zone_size or 1500
    local groups, order = {}, {}
    for _, p in ipairs(postals) do
        local k = math.floor(p.x / size) .. "," .. math.floor(p.y / size)
        if not groups[k] then
            groups[k] = { list = {}, x = 0, y = 0 }
            order[#order + 1] = k
        end
        table.insert(groups[k].list, p)
    end
    for _, k in ipairs(order) do
        local g = groups[k]
        for _, p in ipairs(g.list) do
            g.x += p.x / #g.list
            g.y += p.y / #g.list
        end
    end
    local small = math.max(1, int(AUTO.zone_min, 1, 50) or 4)
    local big = {}
    for _, k in ipairs(order) do
        if #groups[k].list >= small then big[#big + 1] = groups[k] end
    end
    if #big == 0 then
        -- Too few postals for that size: one zone for them all.
        big[1] = { list = {}, x = 0, y = 0 }
        for _, k in ipairs(order) do
            for _, p in ipairs(groups[k].list) do table.insert(big[1].list, p) end
        end
    else
        for _, k in ipairs(order) do
            local g = groups[k]
            if #g.list < small then
                local best, bd = nil, nil
                for _, b in ipairs(big) do
                    local d = dist2d(b.x, b.y, g.x, g.y)
                    if not bd or d < bd then best, bd = b, d end
                end
                for _, p in ipairs(g.list) do table.insert(best.list, p) end
            end
        end
    end
    -- Start again: old zones go.
    zones = {}
    table.clear(zone_by_id)
    -- South to north, west to east, so zone numbers read like a map.
    for _, b in ipairs(big) do
        b.cx, b.cy = 0, 0
        for _, p in ipairs(b.list) do
            b.cx += p.x / #b.list
            b.cy += p.y / #b.list
        end
    end
    table.sort(big, function(a, b)
        local ra, rb = math.floor(a.cy / size), math.floor(b.cy / size)
        if ra ~= rb then return ra < rb end
        return a.cx < b.cx
    end)
    for _, b in ipairs(big) do
        local count, top, best = {}, 0, nil
        for _, p in ipairs(b.list) do
            if p.street then
                count[p.street] = (count[p.street] or 0) + 1
                if count[p.street] > top then top, best = count[p.street], p.street end
            end
        end
        local z = new_zone(best)
        if not z then break end
        for _, p in ipairs(b.list) do p.zone = z.id end
    end
    return #zones
end

----------------------------------------------------------------------
-- Numbering
----------------------------------------------------------------------

-- "rows": a snake across the map from the south, as the usual
-- postal maps are numbered. "zones": each zone gets its own hundred.
local function renumber(style, start)
    start = int(start, cfg.code_min or 1, cfg.code_max or 99999) or setting("start")
    local band = math.max(200, setting("spacing") * 2)
    local function snake(list)
        table.sort(list, function(a, b)
            local ra, rb = math.floor(a.y / band), math.floor(b.y / band)
            if ra ~= rb then return ra < rb end
            if ra % 2 == 0 then return a.x < b.x end
            return a.x > b.x
        end)
    end
    local order = {}
    if style == "zones" and #zones > 0 then
        local per = {}
        for _, z in ipairs(zones) do per[z.id] = {} end
        local loose = {}
        for _, p in ipairs(postals) do
            if p.zone and per[p.zone] then table.insert(per[p.zone], p) else loose[#loose + 1] = p end
        end
        local code = start
        for _, z in ipairs(zones) do
            local list = per[z.id]
            snake(list)
            for _, p in ipairs(list) do
                order[#order + 1] = { p, code }
                code += 1
            end
            -- Next zone starts on the next hundred.
            code = math.floor((code + 99) / 100) * 100
        end
        snake(loose)
        for _, p in ipairs(loose) do
            order[#order + 1] = { p, code }
            code += 1
        end
    else
        local all = table.clone(postals)
        snake(all)
        for i, p in ipairs(all) do order[#order + 1] = { p, start + i - 1 } end
    end
    for _, o in ipairs(order) do
        if not code_ok(o[2]) then return false, "Codes would go past " .. (cfg.code_max or 99999) .. "." end
    end
    for _, o in ipairs(order) do o[1].code = o[2] end
    table.sort(postals, function(a, b) return a.code < b.code end)
    reindex()
    last_batch = {}
    return true
end

----------------------------------------------------------------------
-- Blips
----------------------------------------------------------------------

local ICONS = {
    blip_ambient_atm = true, blip_ambient_bar = true, blip_ambient_bus_stop = true,
    blip_ambient_charge_station = true, blip_car = true, blip_location_train_station = true,
    blip_store_bar = true, blip_store_barber = true, blip_store_clothes = true,
    blip_store_convenience = true, blip_store_electronics = true, blip_store_food = true,
    blip_store_gas_station = true, blip_store_gun = true, blip_store_pawn = true,
    blip_store_tattoo = true,
}
local PIN = { white = true, black = true, blue = true, green = true, pink = true,
    purple = true, red = true, teal = true, yellow = true }
local SMALL = { white = true, blue = true, green = true, grey = true, pink = true,
    purple = true, red = true, teal = true, yellow = true }

local function clean_blip(data, old)
    if type(data) ~= "table" then return nil, "Bad blip." end
    local x, y, z = xyz(data)
    if not x then return nil, "A blip needs a place." end
    local label = text(data.label, 32)
    if not label then return nil, "Give the blip a name." end
    -- No icon is a plain point; a name the game doesn't have is refused.
    local icon = nil
    if type(data.icon) == "string" and data.icon ~= "" then
        if not ICONS[data.icon] then return nil, "The game has no icon called " .. text(data.icon, 40) .. "." end
        icon = data.icon
    end
    local colour = type(data.colour) == "string" and data.colour or nil
    -- Small icons (blip_ambient_*) colour themselves; the others sit on a pin.
    local small = icon and icon:find("^blip_ambient_") ~= nil
    if colour and not (small and SMALL[colour] or (not small and PIN[colour])) then colour = nil end
    return {
        id = old and old.id or nil, x = round(x, 0.1), y = round(y, 0.1), z = round(z, 0.1),
        label = label, icon = icon, colour = colour, listed = data.listed == true,
    }
end

----------------------------------------------------------------------
-- The editor
----------------------------------------------------------------------

local function editor_payload()
    local items = {}
    for _, p in ipairs(postals) do
        items[#items + 1] = { p.code, round(p.x, 0.1), round(p.y, 0.1), round(p.z or 0, 0.1), p.zone or 0, p.street }
    end
    local hot = {}
    for _, h in pairs(heat) do
        if h[4] >= 2 then hot[#hot + 1] = { round(h[1], 1), round(h[2], 1), h[4] } end
        if #hot >= 6000 then break end
    end
    return {
        postals = items, zones = zone_list(), blips = blip_list(), heat = hot,
        heat_cells = heat_count, max_postals = MAX_POSTALS, max_blips = MAX_BLIPS,
        undo = #last_batch,
        settings = {
            map_mode = setting("map_mode"), spread = setting("spread"),
            near_radius = setting("near_radius"), zone_banner = setting("zone_banner"),
            spacing = setting("spacing"), start = setting("start"),
            code_min = cfg.code_min or 1, code_max = cfg.code_max or 99999,
            learn = AUTO.learn ~= false,
            map_image = settings.map_image,
        },
    }
end

local function editor_reply(source, ok, msg, extra)
    net.emit(source, EVENT .. "editor", editor_payload(), ok and "ok" or "error", msg, extra)
end

local function changed(what)
    if what.postals then reindex() save_postals() end
    if what.zones then save_zones() end
    if what.blips then save_blips() end
    if what.settings then save_settings() end
    push_all()
end

local A = {}

function A.open(source)
    net.emit(source, EVENT .. "editor", editor_payload(), "open")
end

-- A postal at a place, with a code or the next free one.
function A.add(source, data)
    if type(data) ~= "table" then return end
    local x, y, z = xyz(data)
    if not x then return editor_reply(source, false, "Pick a place on the map.") end
    if #postals >= MAX_POSTALS then return editor_reply(source, false, "The map holds at most " .. MAX_POSTALS .. " postals.") end
    local code = int(data.code)
    if code ~= nil and not code_ok(code) then return editor_reply(source, false, "That code is outside the range.") end
    if code and find(code) then return editor_reply(source, false, "Postal " .. code .. " already exists.") end
    code = code or next_code()
    if not code then return editor_reply(source, false, "No free codes left.") end
    local p = { code = code, x = round(x, 0.1), y = round(y, 0.1), z = round(z, 0.1), street = text(data.street, 48) }
    local zid = int(data.zone, 1)
    if zid and zone_by_id[zid] then
        p.zone = zid
    else
        -- A new postal joins the zone of the postal nearest to it.
        local near = nearest(p.x, p.y)
        p.zone = near and near.zone or nil
    end
    postals[#postals + 1] = p
    changed({ postals = true })
    editor_reply(source, true, "Postal " .. code .. " added.", { select = code })
end

function A.edit(source, code, data)
    local p = find(int(code))
    if not p or type(data) ~= "table" then return editor_reply(source, false, "That postal is gone.") end
    local new = int(data.code)
    if new and new ~= p.code then
        if not code_ok(new) then return editor_reply(source, false, "That code is outside the range.") end
        if find(new) then return editor_reply(source, false, "Postal " .. new .. " already exists.") end
        p.code = new
    end
    local x, y, z = xyz(data)
    if x then p.x, p.y, p.z = round(x, 0.1), round(y, 0.1), round(z, 0.1) end
    if data.zone ~= nil then
        local zid = int(data.zone, 0)
        p.zone = zid and zone_by_id[zid] and zid or nil
    end
    if data.street ~= nil then p.street = text(data.street, 48) end
    changed({ postals = true })
    editor_reply(source, true, "Postal " .. p.code .. " saved.", { select = p.code })
end

local function code_list(v)
    local out = {}
    if type(v) ~= "table" then return out end
    for _, c in ipairs(v) do
        local code = int(c)
        if code and by_code[code] then out[#out + 1] = code end
        if #out >= MAX_POSTALS then break end
    end
    return out
end

function A.remove(source, codes)
    local gone = {}
    for _, c in ipairs(code_list(codes)) do gone[c] = true end
    local n, keep = 0, {}
    for _, p in ipairs(postals) do
        if gone[p.code] then n += 1 else keep[#keep + 1] = p end
    end
    postals = keep
    changed({ postals = true })
    editor_reply(source, true, n == 1 and "Postal removed." or (n .. " postals removed."))
end

function A.assign(source, codes, zone)
    local zid = int(zone, 0)
    if zid and zid ~= 0 and not zone_by_id[zid] then return editor_reply(source, false, "That zone is gone.") end
    local list = code_list(codes)
    for _, c in ipairs(list) do postals[by_code[c]].zone = (zid ~= 0) and zid or nil end
    changed({ postals = true })
    editor_reply(source, true, #list .. " postals moved to " .. (zid and zid ~= 0 and zone_by_id[zid].name or "no zone") .. ".")
end

function A.zone_new(source, name, codes)
    local z = new_zone(name)
    if not z then return editor_reply(source, false, "At most " .. MAX_ZONES .. " zones.") end
    local list = code_list(codes)
    for _, c in ipairs(list) do postals[by_code[c]].zone = z.id end
    changed({ postals = true, zones = true })
    editor_reply(source, true, "Zone " .. z.name .. " made with " .. #list .. " postals.", { zone = z.id })
end

function A.zone_edit(source, id, data)
    local z = zone_by_id[int(id) or -1]
    if not z or type(data) ~= "table" then return editor_reply(source, false, "That zone is gone.") end
    local name = text(data.name, 32)
    if name and name:lower() ~= z.name:lower() then
        if zone_named(name) then return editor_reply(source, false, "Another zone is called that.") end
        z.name = name
    end
    z.color = int(data.color, 1, PALETTE) or z.color
    changed({ zones = true })
    editor_reply(source, true, "Zone saved.", { zone = z.id })
end

function A.zone_delete(source, id)
    local z = zone_by_id[int(id) or -1]
    if not z then return editor_reply(source, false, "That zone is gone.") end
    for i, e in ipairs(zones) do
        if e == z then table.remove(zones, i) break end
    end
    reindex()
    changed({ postals = true, zones = true })
    editor_reply(source, true, "Zone " .. z.name .. " deleted. Its postals have no zone now.")
end

function A.auto_zones(source, size)
    if #postals == 0 then return editor_reply(source, false, "Make some postals first.") end
    local n = auto_zones(size)
    changed({ postals = true, zones = true })
    editor_reply(source, true, n .. " zones made.")
end

function A.renumber(source, style, start)
    if style ~= "rows" and style ~= "zones" then return end
    local ok, why = renumber(style, start)
    if not ok then return editor_reply(source, false, why) end
    changed({ postals = true })
    editor_reply(source, true, "Renumbered " .. #postals .. " postals.")
end

function A.blip_save(source, data)
    local old = nil
    if type(data) == "table" and data.id then
        for _, b in ipairs(blips) do
            if b.id == int(data.id) then old = b end
        end
        if not old then return editor_reply(source, false, "That blip is gone.") end
    elseif #blips >= MAX_BLIPS then
        return editor_reply(source, false, "At most " .. MAX_BLIPS .. " blips (FasterMP draws 100 marks per resource).")
    end
    local b, why = clean_blip(data, old)
    if not b then return editor_reply(source, false, why) end
    if old then
        for i, e in ipairs(blips) do
            if e == old then blips[i] = b end
        end
    else
        b.id = next_blip
        next_blip += 1
        blips[#blips + 1] = b
    end
    changed({ blips = true })
    editor_reply(source, true, "Blip " .. b.label .. " saved.", { blip = b.id })
end

function A.blip_delete(source, id)
    for i, b in ipairs(blips) do
        if b.id == int(id) then
            table.remove(blips, i)
            changed({ blips = true })
            return editor_reply(source, true, "Blip deleted.")
        end
    end
    editor_reply(source, false, "That blip is gone.")
end

local function after_generate(source, made, how)
    last_batch = made
    if #made > 0 and AUTO.zones_after ~= false and #zones > 0 then
        -- New postals join the zone of their nearest older postal.
        for _, code in ipairs(made) do
            local p = find(code)
            local near = nearest(p.x, p.y, p)
            if near and near.zone then p.zone = near.zone end
        end
    end
    changed({ postals = true })
    log_console(#made .. " postals made from " .. how .. ".")
    editor_reply(source, true, #made == 0 and ("No new postals: " .. (how == "traffic"
        and "not enough traffic yet, or the area is covered." or "the area is already covered."))
        or (#made .. " postals made from " .. how .. "."), { made = made })
end

function A.generate(source, spacing, min_visits)
    if heat_count == 0 then
        return editor_reply(source, false, "No traffic learned yet. Drive around for a while, or use Drive mode or Street sweep.")
    end
    after_generate(source, from_traffic(spacing, min_visits), "traffic")
end

-- Spots the admin's game found on streets around them.
function A.sweep(source, points, spacing)
    if type(points) ~= "table" then return end
    local cands = {}
    for _, pt in ipairs(points) do
        if #cands >= 5000 then break end
        local x, y, z = xyz(pt)
        if x then
            cands[#cands + 1] = { x = x, y = y, z = z, w = pt.cross and 2 or 1, street = text(pt.street, 48) }
        end
    end
    after_generate(source, lay(cands, spacing), "the street sweep")
end

function A.undo(source)
    if #last_batch == 0 then return editor_reply(source, false, "Nothing to undo.") end
    local gone = {}
    for _, c in ipairs(last_batch) do gone[c] = true end
    local keep = {}
    for _, p in ipairs(postals) do
        if not gone[p.code] then keep[#keep + 1] = p end
    end
    local n = #postals - #keep
    postals = keep
    last_batch = {}
    changed({ postals = true })
    editor_reply(source, true, n .. " postals taken back.")
end

local survey = {}             -- source -> {spacing}

function A.drive(source, on, spacing)
    if on then
        survey[source] = { spacing = num(spacing, 25, 2000) or setting("spacing"), made = {} }
        editor_reply(source, true, "Drive mode on: a postal drops every " .. survey[source].spacing .. " m you go.", { drive = true })
    else
        local s = survey[source]
        survey[source] = nil
        if s then last_batch = s.made end
        editor_reply(source, true, "Drive mode off." .. (s and (" " .. #s.made .. " postals made.") or ""), { drive = false })
    end
end

function A.settings(source, data)
    if type(data) ~= "table" then return end
    local mode = data.map_mode
    if mode == "all" or mode == "zone" or mode == "near" or mode == "off" then settings.map_mode = mode end
    settings.spread = int(data.spread, 0, 5000) or settings.spread
    settings.near_radius = int(data.near_radius, 200, 10000) or settings.near_radius
    if data.zone_banner ~= nil then settings.zone_banner = data.zone_banner == true end
    settings.spacing = int(data.spacing, 25, 2000) or settings.spacing
    settings.start = int(data.start, cfg.code_min or 1, cfg.code_max or 99999) or settings.start
    changed({ settings = true })
    editor_reply(source, true, "Settings saved.")
end

-- Where the owner's own map picture (ui/map.jpg) sits in the world: the
-- world place of its top-left pixel and metres per pixel, north up.
-- Lined up in the editor; nil takes it off.
function A.map_image(source, data)
    if not data then
        settings.map_image = nil
        changed({ settings = true })
        return editor_reply(source, true, "Map picture unpinned.")
    end
    if type(data) ~= "table" then return end
    local x0, y0, m = num(data.x0, -100000, 100000), num(data.y0, -100000, 100000), num(data.m, 0.01, 100)
    if not (x0 and y0 and m) then return editor_reply(source, false, "That doesn't line up: try two spots further apart.") end
    settings.map_image = { x0 = round(x0, 0.01), y0 = round(y0, 0.01), m = math.floor(m * 100000 + 0.5) / 100000 }
    changed({ settings = true })
    editor_reply(source, true, "Map picture lined up.")
end

function A.forget_traffic(source)
    heat = {}
    heat_count = 0
    pcall(store.set, "heat", heat)
    editor_reply(source, true, "Learned traffic cleared.")
end

function A.clear(source)
    postals = {}
    last_batch = {}
    changed({ postals = true })
    editor_reply(source, true, "Every postal removed.")
end

if net.limit then
    pcall(net.limit, EVENT .. "editor", 40, 10000)
    pcall(net.limit, EVENT .. "street", 20, 10000)
end

net.on(EVENT .. "editor", function(source, action, ...)
    if not is_editor(source) then
        notice(source, "Only admins can edit the postal map.")
        return
    end
    local fn = type(action) == "string" and A[action]
    if fn then fn(source, ...) end
end)

-- Drive mode: every second, a postal where the admin is when no
-- postal is within `spacing`. Their game names the street.
local street_wait = {}

set_interval(1000, function()
    for source, s in pairs(survey) do
        local rec = player(source)
        local x, y, z = nil, nil, nil
        if rec then x, y, z = xyz(rec.pos) end
        if not rec then
            survey[source] = nil
        elseif x and #postals < MAX_POSTALS then
            local _, d = nearest(x, y)
            if not d or d >= s.spacing then
                local code = next_code()
                if code then
                    postals[#postals + 1] = { code = code, x = round(x, 0.1), y = round(y, 0.1), z = round(z, 0.1) }
                    by_code[code] = #postals
                    local near = nearest(x, y, postals[#postals])
                    postals[#postals].zone = near and near.zone or nil
                    s.made[#s.made + 1] = code
                    street_wait[code] = source
                    net.emit(source, EVENT .. "street", code, x, y, z)
                    save_postals()
                    push_all()
                    net.emit(source, EVENT .. "dropped", code)
                end
            end
        end
    end
end)

-- The admin's game answers with the street name of a dropped postal.
net.on(EVENT .. "street", function(source, code, street)
    code = int(code)
    if not code or street_wait[code] ~= source then return end
    street_wait[code] = nil
    local p = find(code)
    if p then
        p.street = text(street, 48)
        save_postals()
    end
end)

----------------------------------------------------------------------
-- Player commands
----------------------------------------------------------------------

local function where(source)
    local rec = player(source)
    if not rec then return nil end
    return xyz(rec.pos)
end

local function nearest_line(source)
    local x, y = where(source)
    if not x then return nil, "Could not read your position." end
    local best, d = nearest(x, y)
    if not best then return nil, "No postal codes on this server yet." end
    local z = best.zone and zone_by_id[best.zone]
    return best, math.floor(d + 0.5) .. "m " .. compass(best.x - x, best.y - y)
        .. (z and (" · " .. z.name) or ""), d, z
end

local function say_nearest(source)
    local best, line = nearest_line(source)
    if not best then return reply(source, line) end
    reply(source, "Nearest postal " .. best.code .. ", " .. line .. ".")
end

-- /nearestpostal: a notification card in the player's game (their
-- game adds the street it is on).
local function nearest_card(source)
    local best, line, d, z = nearest_line(source)
    if not best then return reply(source, line) end
    local x, y = where(source)
    net.emit(source, EVENT .. "nearest", {
        code = best.code, distance = math.floor(d + 0.5),
        dir = compass(best.x - x, best.y - y), zone = z and z.name or nil,
        color = z and z.color or nil,
    })
end

register_command("nearestpostal", function(source)
    if source == 0 then return reply(0, "Players only.") end
    if gps_or_say(source) then nearest_card(source) end
end, { help = "Your nearest postal, as a notification" })

register_command("postal", function(source, args)
    local arg = string.lower(args[1] or "")
    if arg == "" or arg == "clear" then
        if source ~= 0 then net.emit(source, EVENT .. "goto", nil) end
        reply(source, "Postal route cleared.")
        return
    end
    if not gps_or_say(source) then return end
    if arg == "nearest" then return say_nearest(source) end
    local code = tonumber(arg)
    if not code_ok(code) then
        reply(source, "Usage: /postal <code> | /postal nearest | /postal clear")
        return
    end
    local p = find(code)
    if not p then
        reply(source, "Postal " .. code .. " is not on the map yet.")
        return
    end
    if source ~= 0 then
        net.emit(source, EVENT .. "goto", { code = p.code, x = p.x, y = p.y, z = p.z })
    end
    reply(source, (cfg.gps_route ~= false and "Route set: postal " or "Marker set: postal ") .. code .. ".")
end, { help = "GPS route to a postal code, or nearest/clear",
       usage = "/postal <code> | nearest | clear" })

register_command("whereami", function(source) if gps_or_say(source) then say_nearest(source) end end,
    { help = "Nearest postal code and distance" })

register_command("zone", function(source)
    local best, line, _, z = nearest_line(source)
    if not best then return reply(source, line) end
    reply(source, z and ("You're in " .. z.name .. ", near postal " .. best.code .. ".")
        or ("No zone here. Nearest postal " .. best.code .. "."))
end, { help = "The zone you're in" })

register_command("postalhide", function(source)
    if source ~= 0 then net.emit(source, EVENT .. "dial", false) end
    reply(source, "Postal HUD hidden. /postalshow brings it back.")
end, { help = "Hide the postal HUD" })

register_command("postalshow", function(source)
    if source ~= 0 then net.emit(source, EVENT .. "dial", true) end
    reply(source, "Postal HUD shown.")
end, { help = "Show the postal HUD" })

-- Each player picks how busy their own map is.
register_command("postalmap", function(source, args)
    local mode = string.lower(args[1] or "")
    if mode ~= "all" and mode ~= "zone" and mode ~= "near" and mode ~= "off" then
        reply(source, "Usage: /postalmap all | zone | near | off")
        return
    end
    if source ~= 0 then net.emit(source, EVENT .. "mapmode", mode) end
    local words = {
        all = "every postal", zone = "only your zone's postals",
        near = "only postals near you", off = "no postals",
    }
    reply(source, "Your map shows " .. words[mode] .. ".")
end, { help = "How many postals your map shows",
       usage = "/postalmap all | zone | near | off" })

register_command("postallist", function(source)
    if #postals == 0 then
        reply(source, "No postal codes yet. Admins build the map with /postaleditor.")
        return
    end
    local x, y = where(source)
    local sorted = {}
    for _, e in ipairs(postals) do
        sorted[#sorted + 1] = { code = e.code, d = x and dist2d(e.x, e.y, x, y) or nil }
    end
    table.sort(sorted, function(a, b)
        if a.d and b.d then return a.d < b.d end
        return a.code < b.code
    end)
    local lines = {}
    for i = 1, math.min(15, #sorted) do
        local s = sorted[i]
        lines[#lines + 1] = "Postal " .. s.code .. (s.d and (" - " .. math.floor(s.d + 0.5) .. "m") or "")
    end
    if #sorted > 15 then lines[#lines + 1] = "...and " .. (#sorted - 15) .. " more" end
    panel(source, "Postal codes (" .. #postals .. " total)", lines)
end, { help = "List postal codes (nearest first)" })

----------------------------------------------------------------------
-- Admin commands
----------------------------------------------------------------------

register_command("postaleditor", function(source)
    if source == 0 then return reply(0, "Open it in the game.") end
    if not is_editor(source) then return reply(source, "Only admins can edit the postal map.") end
    A.open(source)
end, { help = "The postal map editor (admin)" })

register_command("postaladd", function(source, args)
    local code = tonumber(args[1])
    if not code_ok(code) then
        reply(source, "Usage: /postaladd <code> (" .. (cfg.code_min or 1) .. "-" .. (cfg.code_max or 99999) .. ")")
        return
    end
    local x, y, z = where(source)
    if not x then return reply(source, "Could not read your position.") end
    local existing = find(code)
    if existing then
        existing.x, existing.y, existing.z = round(x, 0.1), round(y, 0.1), round(z, 0.1)
        changed({ postals = true })
        reply(source, "Postal " .. code .. " moved to your position.")
    elseif #postals >= MAX_POSTALS then
        reply(source, "The map holds at most " .. MAX_POSTALS .. " postals.")
    else
        local p = { code = code, x = round(x, 0.1), y = round(y, 0.1), z = round(z, 0.1) }
        local near = nearest(x, y)
        p.zone = near and near.zone or nil
        postals[#postals + 1] = p
        changed({ postals = true })
        reply(source, "Postal " .. code .. " added. Map now has " .. #postals .. " codes.")
    end
end, { help = "Add/move a postal code here (admin)", restricted = true, usage = "/postaladd <code>" })

register_command("postalremove", function(source, args)
    local code = tonumber(args[1])
    local _, i = find(code)
    if not i then
        reply(source, "Postal " .. tostring(args[1]) .. " not found.")
        return
    end
    table.remove(postals, i)
    changed({ postals = true })
    reply(source, "Postal " .. code .. " removed. Map now has " .. #postals .. " codes.")
end, { help = "Remove a postal code (admin)", restricted = true, usage = "/postalremove <code>" })

register_command("postalsurvey", function(source, args)
    if source == 0 then return reply(0, "Drive mode needs a player.") end
    local way = string.lower(args[1] or "")
    if way ~= "on" and way ~= "off" then
        return reply(source, "Usage: /postalsurvey on [spacing] | off")
    end
    local on = way == "on"
    if on then
        survey[source] = { spacing = num(args[2], 25, 2000) or setting("spacing"), made = {} }
        reply(source, "Drive mode on: a postal drops every " .. survey[source].spacing .. " m you go. /postalsurvey off to stop.")
    else
        local s = survey[source]
        survey[source] = nil
        if s then last_batch = s.made end
        reply(source, "Drive mode off." .. (s and (" " .. #s.made .. " postals made.") or ""))
    end
end, { help = "Drive mode: drop postals as you drive (admin)", restricted = true,
       usage = "/postalsurvey on [spacing] | off" })

register_command("postalgenerate", function(source, args)
    -- On a new server nothing has been learned yet: say how to get there.
    if heat_count == 0 then
        return reply(source, "No traffic learned yet. It learns from players driving around (a sample every "
            .. (num(AUTO.learn_every, 1, 60) or 4) .. " s), so try again after some play. Or make postals now with "
            .. "drive mode (/postalsurvey on) or the street sweep in /postaleditor.")
    end
    local made = from_traffic(num(args[1], 25, 2000), args[2])
    last_batch = made
    changed({ postals = true })
    if #made == 0 then
        return reply(source, "No new postals: " .. heat_count .. " places learned, but none passed often enough"
            .. " yet, or the roads there are already covered. Try /postalgenerate [spacing] 1.")
    end
    reply(source, #made .. " postals made from traffic (" .. heat_count .. " places learned).")
end, { help = "Make postals from where players go (admin)", restricted = true,
       usage = "/postalgenerate [spacing] [min visits]" })

register_command("postalexport", function(source)
    local sorted = table.clone(postals)
    table.sort(sorted, function(a, b) return a.code < b.code end)
    local lines = { "-- Phantom Postal export: " .. #sorted .. " codes" }
    for _, p in ipairs(sorted) do
        lines[#lines + 1] = string.format("{ code = %d, x = %.1f, y = %.1f, z = %.1f },", p.code, p.x, p.y, p.z or 0)
    end
    for _, line in ipairs(lines) do log_console(line) end
    if source ~= 0 then
        panel(source, "Postal export (" .. #sorted .. " codes)", lines)
        reply(source, "Export printed to server console and your F9.")
    end
end, { help = "Print the postal map for sharing (admin)", restricted = true })

register_command("postalreset", function(source)
    seed()
    reindex()
    last_batch = {}
    push_all()
    reply(source, "Postal map reset to config defaults: " .. #postals .. " codes.")
end, { help = "Reset postal map to config defaults (admin)", restricted = true })

register_command("postalhelp", function(source)
    -- The panel cuts lines off at about 44 characters: keep them short.
    panel(source, "Phantom Postal commands", {
        "/postal <code> - GPS route there",
        "/postal clear - take the route off",
        "/nearestpostal - nearest, as a card",
        "/whereami - nearest, in chat",
        "/zone - the region you're in",
        "/postallist - codes near you",
        "/postalmap zone|all|near|off",
        "/postalhide, /postalshow - HUD",
        "Admins:",
        "/postaleditor - the map editor",
        "/postaladd, /postalremove <code>",
        "/postalsurvey on|off - drive mode",
        "/postalgenerate - from traffic",
        "/postalexport, /postalreset",
        "Created by BlckPhantom",
    })
end, { help = "Phantom Postal commands" })

----------------------------------------------------------------------
-- Exports for other resources
----------------------------------------------------------------------

-- Functions for other scripts answer a Phantom script that is switched off
-- in the config as if this one wasn't running.
local OFF = {}
for name, on_ in pairs(type(cfg.phantom_scripts) == "table" and cfg.phantom_scripts or {}) do
    if on_ == false then OFF["phantom" .. tostring(name)] = true end
end
local provide_to_all = provide
local function provide(name, fn)
    provide_to_all(name, function(...)
        if invoking and OFF[invoking() or ""] then return nil, "off" end
        return fn(...)
    end)
end

provide("postal_coords", function(code)
    local p = find(tonumber(code))
    if not p then return nil end
    return { code = p.code, x = p.x, y = p.y, z = p.z }
end)

provide("nearest_postal", function(x, y)
    x, y = tonumber(x), tonumber(y)
    if not x or not y then return nil end
    local best, d = nearest(x, y)
    if not best then return nil end
    local z = best.zone and zone_by_id[best.zone]
    return { code = best.code, distance = d, x = best.x, y = best.y, z = best.z, zone = z and z.name or nil }
end)

provide("zone_at", function(x, y)
    x, y = tonumber(x), tonumber(y)
    if not x or not y then return nil end
    local best = nearest(x, y)
    local z = best and best.zone and zone_by_id[best.zone]
    return z and z.name or nil
end)

on("player_left", function(p)
    local id = p and p.id
    if not id then return end
    survey[id] = nil
    last_seen[id] = nil
    told_gps[id] = nil
end)

----------------------------------------------------------------------
-- Phantom Inventory
----------------------------------------------------------------------

if GPS then
    local function join_inventory()
        call(INV, "registerItem", GPS.item, {
            label = GPS.label or "GPS", weight = GPS.weight or 250, art = "gps",
            rarity = GPS.rarity, gear = "gadget", info = "Shows the nearest postal.", fallback = true,
        })
        call(INV, "onUse", GPS.item, function(source)
            -- The card would be behind the inventory.
            call(INV, "close", source)
            nearest_card(source)
            return false
        end)
        for _, p in ipairs(players() or {}) do push_gps(p.id) end
    end
    on("phantominventory:ready", join_inventory)
    if call and call(INV, "isReady") then join_inventory() end
    if GPS.needed then
        on("phantominventory:changed", function(source) push_gps(source) end)
        -- The inventory can start or stop without a word.
        set_interval(5000, function()
            for _, p in ipairs(players() or {}) do push_gps(p.id) end
        end)
    end
end

log_console("Phantom Postal v2.1.1 ready. Created by BlckPhantom. " .. #postals .. " postal code(s), "
    .. #zones .. " zone(s), " .. #blips .. " blip(s)")
